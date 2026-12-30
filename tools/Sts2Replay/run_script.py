"""Convert UI input.v2 into player decisions, not simulated states or recorder checkpoints."""

from __future__ import annotations

from itertools import chain
from pathlib import Path
from typing import Callable, Iterable, Iterator

if __package__:
    from . import calibration, protocol, run_decisions, run_replay
else:
    import calibration
    import protocol
    import run_decisions
    import run_replay


def recording_script(path: Path, resume: Path | None = None) -> tuple[dict, list[dict]]:
    request, _ = run_replay.prepare(path, resume)
    rows = calibration._rows(path)
    start = calibration._reset(next(rows))
    config = {k: start[k] for k in ("seed", "character", "ascension", "ui_unlock_state")}
    config["game_mode"] = request["gameMode"]
    timing = _play_timing(rows)
    if resume is not None:
        timing = chain(timing, _play_timing(calibration._rows(resume)))
    return config, list(_queues(decisions(request), timing))


def _play(step: dict) -> dict:
    spec = {"kind": "play_card", "combat_card_index": step["card"], "entry": step["entry"]}
    if step.get("target") is not None:
        spec["target_id"] = step["target"]
    return spec


Timing = tuple[dict, int, int | None, int | None]


def _play_timing(rows: Iterable[dict]) -> Iterator[Timing]:
    """Join clicks by action identity. A cancelled End has no execution step:
    preserve its position within the active play, never a predicted result."""
    pending = {}
    starts = {}
    endings = {}
    plays: list[Timing] = []
    for row in rows:
        kind = row["event_kind"]
        if kind not in ("action_enqueued", "action_before_execute", "action_cancelled"):
            continue
        action = row["payload"]["action"]
        action_id = action["action_id"]
        key = (row["combat_index"], action_id, action.get("instance_id"))
        if action["action_class"] == "EndPlayerTurnAction":
            if kind == "action_enqueued" and row.get("active_action_class") == "PlayCardAction":
                origin = (row["combat_index"], row["active_action_id"])
                if origin in starts:
                    pos, start = starts[origin]
                    endings[key] = pos, row["combat_step_idx"] - start
            elif kind == "action_cancelled" and key in endings:
                pos, ordinal = endings.pop(key)
                spec, play_id, active, prior = plays[pos]
                if prior is not None or ordinal < 1:
                    raise ValueError("ambiguous in-play end turn timing")
                plays[pos] = spec, play_id, active, ordinal
            continue
        if action["action_class"] != "PlayCardAction" or kind == "action_cancelled":
            continue
        if kind == "action_enqueued":
            active = row.get("active_action_id")
            if active is not None and row.get("active_action_class") == "PlayCardAction":
                pending[key] = (active, _play(protocol.action_input(action)))
        elif action.get("state") != "ReadyToResumeExecuting":
            spec = _play(protocol.action_input(action))
            active, enqueued = pending.pop(key, (None, spec))
            if enqueued != spec:
                raise ValueError(f"seq {row['seq']}: queued play identity changed")
            starts[key[:2]] = len(plays), row.get("combat_step_idx")
            plays.append((spec, action_id, active, None))
    yield from plays


def _composition(plays: list[dict], end_turn_after: int | None = None) -> dict:
    if end_turn_after is not None:
        return {"kind": "play_cards", "plays": plays, "end_turn_after": end_turn_after}
    return plays[0] if len(plays) == 1 else {"kind": "play_cards", "plays": plays}


def _queues(specs: Iterable[dict], timing: Iterator[Timing]) -> Iterator[dict]:
    """Keep only contiguous execution-order overlaps. Choices and reloads break a queue."""
    plays = []
    ids = set()
    for spec in specs:
        if spec["kind"] == "play_card":
            event = next(timing, None)
            if event is None or event[0] != spec:
                raise ValueError(f"recorded play execution does not match step: {spec}")
            _, action_id, active, end_turn_after = event
            if active not in ids and plays:
                yield _composition(plays)
                plays = []
                ids.clear()
            plays.append(spec)
            ids.add(action_id)
            if end_turn_after is not None:
                yield _composition(plays, end_turn_after)
                plays = []
                ids.clear()
        else:
            if plays:
                yield _composition(plays)
                plays = []
                ids.clear()
            yield spec
    if plays:
        yield _composition(plays)
    if next(timing, None) is not None:
        raise ValueError("recorded play execution without a step")


def _selection(choice: dict) -> dict:
    return {"kind": "answer_choice", "choice_id": choice["choice"], "deck": choice["deck"]}


def _ancient(visit: dict) -> Iterator[dict]:
    yield {"kind": "choose_event_option", "index": visit["option"]}
    if visit.get("choice") is not None:
        yield _selection(visit)


def _claims(offers: dict) -> Iterator[dict]:
    if "rewardsSeq" not in offers:
        if offers.get("claims"):
            raise ValueError("claim without a reward screen")
        return
    for claim in offers["claims"]:
        action = {"kind": "claim_reward", "reward_index": claim["reward"]}
        if claim.get("choice") is not None:
            action.update(card_index=claim["index"], expected_choice=claim["choice"])
        yield action
    # NRewardsScreen closes a nonterminal offer on its last successful
    # selection. Only the combat screen then waits for an explicit Proceed.
    if "steps" in offers:
        yield {"kind": "proceed_rewards"}


def _answer(step: dict) -> dict:
    action = {"kind": "answer_choice", "choice_id": step["choice"]}
    result = step["result"]
    match result["type"]:
        case "cards":
            action["combat_cards"] = result["ids"]
        case "index":
            action["option_indices"] = [result["index"]]
        case "skipped":
            action["option_indices"] = []
        case kind:
            raise ValueError(f"unsupported recorded choice: {kind}")
    return action


def _combat(steps: list[dict]) -> Iterator[dict]:
    if not steps or steps[0]["kind"] != "begin":
        raise ValueError("expected combat setup")
    for step in steps[1:]:
        kind = step["kind"]
        match kind:
            case "advance_turn":
                # Automatic turns are driven by the engines; only choices cross.
                for choice in step.get("choices", ()):
                    yield _answer(choice)
                continue
            case "resume_auto":
                continue
            case "answer":
                yield _answer(step)
                continue
            case "play_card":
                yield _play(step)
                continue
            case "use_potion" | "discard_potion":
                action = {"kind": kind, "slot": step["slot"]}
            case "end_turn" | "undo_end_turn":
                action = {"kind": kind}
            case _:
                raise ValueError(f"unsupported recorded combat decision: {kind}")
        if step.get("target") is not None:
            action["target_id"] = step["target"]
        yield action


def _room(actions: list[dict]) -> Iterator[dict]:
    for item in actions:
        match item["kind"]:
            case "event":
                if item["option"] is None:
                    yield {"kind": "leave_room"}
                else:
                    yield {"kind": "choose_event_option", "index": item["option"]}
            case "take":
                yield {"kind": "open_chest"}
                yield {"kind": "take_treasure", "index": item["index"]}
            case "buy":
                yield {"kind": "buy", "entry_id": item["entry"]}
            case "rest":
                yield {"kind": "rest", "option": item["option"]}
            case kind:
                raise ValueError(f"unsupported recorded room decision: {kind}")
        if "selection" in item:
            yield _selection(item["selection"])
        if "grid" in item:
            yield {"kind": "answer_choice", "choice_id": item["grid"]["choice"],
                   "option_indices": item["grid"]["indices"]}
        yield from _claims(item)
    if not actions or actions[-1]["kind"] != "event":
        yield {"kind": "leave_room"}


def decisions(request: dict) -> Iterator[dict]:
    """A cleanup without run_ended is not a player victory or a request to abandon."""
    if request["schema"] != "sts2.run-input.v2":
        raise ValueError("expected run-input.v2")
    yield from _ancient(request["ancient"])
    for room in request["rooms"]:
        yield {"kind": "select_map_node", "col": room["col"], "row": room["row"]}
        if "ancient" in room:
            yield from _ancient(room["ancient"])
        elif "actions" in room:
            yield from _room(room["actions"])
        else:
            if "restart" in room:
                yield from _combat(room["restart"]["steps"])
                yield {"kind": "reload_room"}
            yield from _combat(room["steps"])
            yield from _claims(room)
        if "advanceSeq" in room:
            yield {"kind": "advance_act"}
    if "finalSeq" in request:
        yield {"kind": "advance_act"}
        yield {"kind": "confirm_victory"}


def _resolve_plays(view: dict, spec: dict, *, start: int = 0, allow_prefix: bool = False) -> list[dict]:
    plays = spec.get("plays")
    timed = "end_turn_after" in spec
    if timed:
        ordinal = spec["end_turn_after"]
        if type(ordinal) is not int or not 0 < ordinal < 2**31:
            raise ValueError("end_turn_after requires a positive combat history ordinal")
        run_decisions.resolve(view["legal"], {"kind": "end_turn"})
    if spec.keys() - {"kind", "plays", "end_turn_after"} or not isinstance(plays, list) or len(plays) < (1 if timed else 2):
        raise ValueError("play_cards requires two or more actions beginning with a card")
    resolved = []
    ids = set()
    for i in range(start, len(plays)):
        play = plays[i]
        if not isinstance(play, dict) or play.get("kind") != "play_card":
            raise ValueError("only play_card actions can be queued")
        try:
            action = run_decisions.resolve(view["legal"], play)
            card = action["combat_card_index"]
            if card in ids:
                raise ValueError(f"duplicate queued combat_card_index {card}")
        except ValueError:
            if allow_prefix and resolved:
                break
            raise
        ids.add(card)
        resolved.append(action)
    return resolved


def bound_recording(specs: Iterable[dict], view: Callable[[], dict]) -> Iterator[dict]:
    """Read the updated view after each yield. A play may be drawn/generated by its predecessor."""
    for spec in specs:
        if spec["kind"] != "play_cards":
            yield bind(view(), spec)
            continue
        start = 0
        while True:
            prefix = _resolve_plays(view(), spec, start=start, allow_prefix=True)
            start += len(prefix)
            yield _composition(prefix, spec.get("end_turn_after") if start == len(spec["plays"]) else None)
            if start == len(spec["plays"]):
                break


def bind(view: dict, spec: dict) -> dict:
    """Resolve only identities in the current public offer. Never substitute a different card."""
    if spec.get("kind") == "play_cards":
        return _composition(_resolve_plays(view, spec), spec.get("end_turn_after"))
    if spec == {"kind": "reload_room"}:
        if view["phase"] != "combat":
            raise ValueError("cannot restart a settled room")
        return spec
    spec = dict(spec)
    if "expected_choice" in spec and spec.pop("expected_choice") != view["next_choice"]:
        raise ValueError("reward choice ID changed")
    for source, field in (("deck", "deck_index"), ("combat_cards", "combat_card_index")):
        if source not in spec:
            continue
        choice, = (a for a in view["legal"] if a["kind"] == "answer_choice" and a["choice_id"] == spec["choice_id"])
        indices = []
        for wanted in spec.pop(source):
            index, = (i for i, card in enumerate(choice["options"]) if card[field] == wanted)
            indices.append(index)
        spec["option_indices"] = indices
    return run_decisions.resolve(view["legal"], spec)
