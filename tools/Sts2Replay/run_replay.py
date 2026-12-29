"""Translate one continuous, new solo run. Only decisions go to Lean."""

import json
from decimal import Decimal
from pathlib import Path

if __package__:
    from . import combat_steps, protocol, recording, run_projection
else:
    import combat_steps
    import protocol
    import recording
    import run_projection


# Combat actions and their scheduling are handled by the same extractor as
# single-combat replay. Map actions execute the vote, not another decision.
_EVENTS = {"run_initialized_new", "run_initialized_from_save", "run_started", "event_began", "event_option_chosen",
           "map_vote_changed", "combat_setup", "combat_ended", "rewards_set_began",
           "reward_selected", "player_choice_received", "reward_resolved", "run_cleanup",
           "rest_site_began", "rest_site_option_before", "rest_site_option_after", "merchant_entered",
           "merchant_entry_purchased", "treasure_votes_changed", "treasure_relics_awarded", "event_vote_changed"}


def _events(path: Path, *, resumed=False):
    session = None
    combat = None
    for seq, line in enumerate(recording.recording_lines(path), 1):
        row = json.loads(line, parse_float=Decimal)
        kind = row["event_kind"]
        if seq == 1:
            session = row["session_id"]
            meta = row["version_metadata"]
            initial = "run_initialized_from_save" if resumed else "run_initialized_new"
            if (kind != initial or not meta["schema_health"]["ok"]
                    or not meta["version_match"] or not meta["assembly_match"]
                    or meta["runtime"]["game_version"] != "v0.115.0"):
                raise ValueError(f"expected healthy, version-matched v0.115.0 {initial}")
        if (row["seq"] != seq or row["session_id"] != session
                or row["schema"] != "sts2_ideal.recorder.v2"):
            raise ValueError(f"seq {seq}: recorder session, sequence or schema changed")
        if kind == "run_cleanup":
            yield row
            continue
        if combat is not None:
            if row["combat_index"] != combat or kind == "combat_setup":
                raise ValueError(f"seq {seq}: discontinuous combat")
            if kind != "combat_ended":
                continue
            combat = None
        elif kind == "combat_setup":
            combat = row["combat_index"]
        if kind in _EVENTS:
            yield row
        elif kind == "action_before_execute":
            action = row["payload"]["action"]["action_class"]
            if action == "VoteToMoveToNextActAction":
                yield {**row, "event_kind": "next_act"}
            elif action not in ("VoteForMapCoordAction", "MoveToMapCoordAction", "PickRelicAction"):
                raise ValueError(f"seq {seq}: unsupported room action {action}")
        elif kind == "act_entered" and row["state_snapshot"]["run_state"]["current_act_index"] > 0:
            yield row
        elif kind == "run_ended":
            yield row
        elif kind == "rewards_set_skipped":
            # SkipUnclaimedRewards runs during room exit after the map vote.
            if row["payload"]["disallow_skipping"]:
                raise ValueError(f"seq {seq}: skipped mandatory rewards")
        elif protocol.classify(row) == "external" or (row.get("payload") or {}).get("input_kind"):
            raise ValueError(f"seq {seq}: unsupported room input {kind}")


def _start(row: dict) -> dict:
    run = row["state_snapshot"]["run_state"]
    player, = run["players"]
    profile, = row["payload"]["players"]
    mode, level = protocol.run_config(run)
    if (player["net_id"] != "1" or profile["player_net_id"] != player["net_id"]
            or mode not in ("Standard", "Dread")):
        raise ValueError("run replay requires solo Standard or Dread")
    return {"schema": "sts2.run-input.v2", "mode": "run", "seed": run["run_rng_set"]["string_seed"],
            "gameMode": mode, "ascension": level,
            "character": protocol.entry(player["character_id"], "CHARACTER"),
            "epochs": profile["unlocked_epoch_ids"], "runs": profile["number_of_runs"],
            "seen": [protocol.entry(mid, "ENCOUNTER") for mid in profile["encounters_seen"]], "rooms": []}


def _deck(choice):
    if choice["choice_type"] != "DeckCard":
        raise ValueError("expected a permanent deck selection")
    return {"choice": choice["choice_id"], "deck": [c["DeckIndex"] for c in choice["deck_cards"]]}


def _room_actions(begin, room, take, observe):
    actions = room["actions"] = []
    kind = begin["event_kind"]

    def after_selection(action, *allowed):
        row = take("player_choice_received", *allowed)
        if row["event_kind"] == "player_choice_received":
            choice = row["payload"]
            if action["kind"] == "event" and choice["choice_type"] == "Index":
                action["grid"] = {"choice": choice["choice_id"], "indices": choice["indexes"]}
            else:
                action["selection"] = _deck(choice)
            row = take(*allowed)
        return row

    def after_rewards(action, row, *allowed):
        if row["event_kind"] != "rewards_set_began":
            return row
        if row["payload"]["rewards"]:
            action["rewardsSeq"] = observe(row, "rewards")
            action["claims"] = _claims(row, take, observe)
        return take(*allowed)

    if kind == "event_began":
        room["seq"] = observe(begin, "event")
        pages = ("event_vote_changed", "event_option_chosen", "map_vote_changed")
        page = take(*pages)
        if page["event_kind"] == "map_vote_changed":
            visit, = begin["payload"]["player_events"]
            if not visit["is_finished"] or visit["options"]:
                raise ValueError(f"seq {page['seq']}: unfinished event without selection")
            actions.append({"kind": "event", "option": None, "seq": observe(page, "option")})
            return page
        while True:
            if page["event_kind"] == "event_vote_changed":
                page = take("event_option_chosen")
            option = page["payload"]
            if option["event_id"] != begin["payload"]["event_id"]:
                raise ValueError("event changed during selection")
            action = {"kind": "event", "option": option["chosen_option_index"]}
            # GetChosenOption fires before applying the effect, not after.
            page = after_selection(action, "rewards_set_began", *pages)
            page = after_rewards(action, page, *pages)
            action["seq"] = observe(page, "option")
            actions.append(action)
            if page["event_kind"] == "map_vote_changed":
                return page
    if kind == "rest_site_began":
        room["seq"] = observe(begin, "rest")
        row = take("rest_site_option_before", "map_vote_changed")
        while row["event_kind"] == "rest_site_option_before":
            action = {"kind": "rest", "option": row["payload"]["option_id"]}
            result = after_selection(action, "rest_site_option_after", "rewards_set_began")
            result = after_rewards(action, result, "rest_site_option_after")
            cancelled = action["option"] == "SMITH" and action.get("selection", {}).get("deck") == []
            if result["payload"]["option_id"] != action["option"] or result["payload"]["success"] == cancelled:
                raise ValueError(f"seq {result['seq']}: mismatched rest option or outcome")
            action["seq"] = observe(result, "rest")
            actions.append(action)
            row = take("rest_site_option_before", "map_vote_changed")
        return row
    if kind == "merchant_entered":
        room["seq"] = observe(begin, "shop")
        while True:
            action = {"kind": "buy"}
            row = after_selection(action, "merchant_entry_purchased", "map_vote_changed")
            if row["event_kind"] == "map_vote_changed":
                if "selection" in action:
                    raise ValueError("merchant selection without purchase")
                return row
            purchase = row["payload"]
            if purchase["ignore_cost"] or not purchase["success"]:
                raise ValueError("expected a paid purchase")
            action.update(entry=purchase["purchased_entry_id"], seq=observe(row, "buy"))
            actions.append(action)
    # BeginRelicPicking rolls the display before chest gold. Only the vote
    # callback sees both. RelicsAwarded precedes the recipient's pickup.
    first, = begin["payload"]["votes"]
    if first["voteReceived"] or begin["payload"]["round_index"] != 0:
        raise ValueError("missing initial treasure ballot")
    row = take("rewards_set_began", "treasure_votes_changed")
    if row["event_kind"] == "rewards_set_began":
        if row["payload"]["rewards"]:
            raise ValueError(f"seq {row['seq']}: unsupported pre-ballot treasure rewards")
        row = take("treasure_votes_changed")
    ballot, = row["payload"]["votes"]
    if (not ballot["voteReceived"] or row["payload"]["round_index"] != 0
            or row["payload"]["relic_ids"] != begin["payload"]["relic_ids"]):
        raise ValueError("invalid solo treasure ballot")
    room["seq"] = observe(row, "treasure")
    action = {"kind": "take", "index": ballot["index"]}
    if not take("treasure_relics_awarded")["payload"]["is_last_round"]:
        raise ValueError("unexpected extra treasure round")
    result = after_selection(action, "treasure_votes_changed")
    if result["payload"]["round_index"] != 1 or result["payload"]["relic_ids"] is not None:
        raise ValueError("unfinished treasure ballot")
    action["seq"] = observe(result, "take")
    actions.append(action)
    return take("map_vote_changed")


def _claims(rewards, take, observe):
    offers = rewards["payload"]["rewards"]
    claims = []
    for _ in offers:
        selected = take("reward_selected")["payload"]
        i = selected["reward_index"]
        resolution = take("reward_resolved", "player_choice_received")
        claim = {"reward": i, "choice": None, "index": None}
        if resolution["event_kind"] == "player_choice_received":
            choice = resolution["payload"]
            if choice["choice_type"] != "Index":
                raise ValueError("unsupported reward choice")
            index, = choice["indexes"]
            claim.update(choice=choice["choice_id"], index=index)
            resolution = take("reward_resolved")
        for event in (selected, resolution["payload"]):
            if (event["set_id"] != rewards["payload"]["set_id"] or not 0 <= i < len(offers)
                    or event["reward"]["reward_instance_id"] != offers[i]["reward_instance_id"]):
                raise ValueError(f"seq {resolution['seq']}: reward selection identity changed")
        claim["seq"] = observe(resolution, "claim")
        claims.append(claim)
    return claims


def _ancient(begin, take, observe):
    option = take("event_option_chosen")["payload"]
    if option["event_id"] != begin["payload"]["event_id"] or option["page_index"] != 0:
        raise ValueError("unexpected ancient choice")
    ancient = {"option": option["chosen_option_index"], "choice": None, "deck": []}
    vote = take("map_vote_changed", "player_choice_received")
    if vote["event_kind"] == "player_choice_received":
        ancient.update(_deck(vote["payload"]))
        vote = take("map_vote_changed")
    ancient["seq"] = observe(vote, "ancient")
    return ancient, vote


def prepare(path: Path, resume: Path | None = None) -> tuple[dict, dict]:
    events = _events(path)
    checkpoints = {}
    offset = 0

    def take(*allowed):
        event = next(events, None)
        if event is None:
            raise ValueError(f"incomplete run: expected {allowed[0]}")
        payload = event.get("payload") or {}
        if event["event_kind"] not in allowed or ("player_net_id" in payload and payload["player_net_id"] != "1"):
            raise ValueError(f"seq {event['seq']}: expected solo {allowed}, got {event['event_kind']}")
        return event

    def observe(event, kind):
        seq = offset + event["seq"]
        state = run_projection.observed(event, kind)
        if kind == "claim":
            state["success"] = event["payload"]["success"]
        checkpoints[seq] = {"label": kind, "observed": state, "room": True}
        return seq

    take("run_initialized_new")
    request = _start(take("run_started"))
    begin = take("event_began")
    request["startSeq"] = observe(begin, "start")
    request["ancient"], vote = _ancient(begin, take, observe)
    number = 0
    while vote["event_kind"] == "map_vote_changed":
        coord = vote["payload"]["new_vote"]["coord"]
        room = {"col": coord["col"], "row": coord["row"]}
        request["rooms"].append(room)
        setup = take("combat_setup", "rest_site_began", "merchant_entered", "event_began", "treasure_votes_changed")
        if setup["event_kind"] == "event_began" and setup["state_snapshot"]["run_state"]["current_map_point_type"] == "Ancient":
            room["seq"] = observe(setup, "start")
            room["ancient"], vote = _ancient(setup, take, observe)
            continue
        if setup["event_kind"] != "combat_setup":
            vote = _room_actions(setup, room, take, observe)
            continue
        number += 1
        if setup["combat_index"] != number:
            raise ValueError(f"expected combat {number}")
        while True:
            room["seq"] = observe(setup, "travel")
            end = take("combat_ended", "run_cleanup")
            interrupted = end["event_kind"] == "run_cleanup"
            steps, combat = combat_steps.for_run(path, number, interrupted=interrupted)
            if not combat or min(combat) <= setup["seq"] or (not interrupted and max(combat) != end["seq"]):
                raise ValueError(f"combat {number}: incorrect checkpoint boundaries")
            if offset:
                for step in steps:
                    for key in ("checkpointSeq", "afterTurnSeq"):
                        if key in step:
                            step[key] += offset
            checkpoints.update((seq + offset, cp) for seq, cp in combat.items())
            if not interrupted:
                room.update(steps=steps, claims=[])
                break
            if resume is None or next(events, None) is not None:
                raise ValueError("interrupted combat requires a continuation recording")
            # RunManager.cs:922–930,974–1003: loading re-enters the saved
            # coordinate. Retain the abandoned attempt but never settle it.
            offset = end["seq"]
            path, resume = resume, None
            events = _events(path, resumed=True)
            loaded = take("run_initialized_from_save")
            profile = _start(take("run_started"))
            if (loaded["session_id"] == end["session_id"]
                    or any(profile[k] != request[k] for k in ("seed", "character", "gameMode", "ascension"))):
                raise ValueError("continuation must be a new session for the same run")
            room["restart"] = {"seq": room["seq"], "steps": steps, "loadSeq": observe(loaded, "load")}
            setup = take("combat_setup")
            number = 1
            if setup["combat_index"] != number:
                raise ValueError("expected first combat after reload")
        rewards = take("rewards_set_began", "run_cleanup")
        if rewards["event_kind"] == "run_cleanup":
            # The worker must independently have reached defeat, not victory.
            vote = rewards
            break
        room["rewardsSeq"] = observe(rewards, "rewards")
        room["claims"] = _claims(rewards, take, observe)
        vote = take("map_vote_changed", "run_cleanup", "next_act")
        if vote["event_kind"] == "next_act":
            entered = take("act_entered", "event_began")
            if entered["event_kind"] == "act_entered":
                room["advanceSeq"] = observe(entered, "advance")
                vote = take("map_vote_changed")
            else:
                request["finalSeq"] = observe(entered, "final")
                choice = take("event_option_chosen")["payload"]
                if (choice["event_id"] != entered["payload"]["event_id"]
                        or choice["text_key"] != "PROCEED" or choice["chosen_option_index"] != 0):
                    raise ValueError("unsupported final dialogue")
                request["endedSeq"] = observe(take("run_ended"), "ended")
                vote = take("run_cleanup")
    if resume is not None:
        raise ValueError("no interrupted combat to resume")
    request["cleanupSeq"] = observe(vote, "cleanup")
    if next(events, None) is not None:
        raise ValueError("unexpected actions after run cleanup")
    return request, checkpoints
