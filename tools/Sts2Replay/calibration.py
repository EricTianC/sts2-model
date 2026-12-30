"""Replay original solo RecorderMod decisions and compare the two native event streams."""

from __future__ import annotations

import json
import lzma
import re
import tempfile
import zlib
from collections import Counter
from collections.abc import Callable, Iterator
from contextlib import nullcontext
from decimal import Decimal
from itertools import chain, takewhile, zip_longest
from pathlib import Path
from typing import Any

if __package__:
    from . import campaign_store, oracle_audit, protocol, recording
else:
    import campaign_store
    import oracle_audit
    import protocol
    import recording

Record = dict[str, Any]
_V1 = "sts2_ideal.full_recorder.v1"
_MAP_ACTIONS = {"VoteForMapCoordAction", "MoveToMapCoordAction"}
# RecorderMod-only callbacks. In particular, ActionExecutor.cs:139-157 never
# subscribes to JustBeforeFinished in NonInteractiveMode. These are accounted
# for separately, not matched to an unrelated adjacent headless snapshot.
_UI_ONLY = {
    "map_changed", "card_select_cmd_choice", "rewards_skipped_during_room_exit",
    "action_just_before_finished", "checksum_generated", "rng_consumed", "desktop_decision",
    "rest_site_began", "rest_site_option_before", "rest_site_option_after",
    "merchant_entered", "merchant_entry_purchased", "merchant_exited",
    "treasure_votes_changed", "treasure_relics_awarded",
}
_SHARED = {
    "run_initialized_new", "run_initialized_from_save", "run_ended", "run_cleanup",
    "event_began", "event_vote_changed", "event_option_chosen", "rewards_set_began",
    "reward_selected", "reward_resolved", "rewards_set_skipped",
    "run_started", "act_entered", "map_vote_changed", "room_entered", "room_exited", "combat_creatures_changed",
    "combat_setup", "combat_began", "combat_history_entry", "turn_started", "turn_ended",
    "player_ended_turn", "player_unended_turn", "about_to_switch_to_enemy_turn",
    "action_enqueued", "action_before_execute", "action_paused_for_player_choice",
    "action_ready_to_resume_after_choice", "action_resumed_in_queue", "action_resumed_after_choice",
    "action_after_execute", "action_cancelled", "player_choice_reserved", "player_choice_received",
    "combat_won", "combat_ended",
}


class Unsupported(ValueError):
    """A recorded decision cannot be issued through the native worker."""


def _nat(value: Any, field: str) -> int:
    if type(value) is not int or value < 0:
        raise ValueError(f"invalid {field}: {value!r}")
    return value


def _rows(path: Path, combats: int | None = None) -> Iterator[Record]:
    session = schema = None
    for seq, line in enumerate(recording.recording_lines(path), 1):
        row = json.loads(line, parse_float=Decimal)
        if seq == 1:
            session, schema = row["session_id"], row["schema"]
            if not isinstance(session, str) or not session or schema not in protocol.SUPPORTED_SCHEMAS:
                raise ValueError("invalid recorder session or schema")
        if (_nat(row["seq"], "seq") != seq or row["session_id"] != session or row["schema"] != schema
                or (seq != 1 and "version_metadata" in row)):
            raise ValueError(f"unexpected sequence, session or schema at seq {seq}")
        yield row
        if combats is not None and row["event_kind"] == "combat_ended" and row["combat_index"] == combats:
            return


def _unlocks(run: Record) -> Record:
    # UnlockState.cs:212–220. Lifetime points are NOT ExtraPlayerFields.WongoPoints
    # (points earned this run). Only read inputs, never the save's generated rooms.
    save = run.get("canonical_serializable_run")
    if not save:
        raise Unsupported("requires the original opening save with player unlock_state")
    player, = save["players"]
    unlocks = player["unlock_state"]
    result = {key: _nat(unlocks[key], key) for key in ("number_of_runs", "wongo_points")}
    if not result["number_of_runs"]:
        raise Unsupported("requires a veteran profile")
    for key in ("unlocked_epochs", "encounters_seen"):
        ids = unlocks[key]
        if (not isinstance(ids, list) or not all(isinstance(i, str) and i for i in ids)
                or len(set(ids)) != len(ids)):
            raise ValueError(f"invalid {key}")
        result[key] = sorted(ids)
    return result


def _reset(row: Record) -> Record:
    run = row["state_snapshot"]["run_state"]
    player, = run["players"]
    if (row["event_kind"] not in {"run_initialized_new", "run_started"} or run["total_floor"] != 0
            or run["current_act_index"] != 0 or run.get("run_state_mode", "full") != "full"):
        raise Unsupported("requires a fresh run, not a save or mid-run recording")
    if (run["game_mode"] != "Standard" or run["is_custom_game"] is not False or run["modifiers"] != []
            or player["net_id"] != "1" or player["slot_index"] != 0):
        raise Unsupported("requires Standard solo (net_id 1), no custom game or modifiers")
    seed = run["run_rng_set"]["string_seed"]
    if not isinstance(seed, str) or not seed.strip():
        raise ValueError("missing string_seed")
    # ActModel.GetRandomList is itself under calibration; never force its output via act1.
    return {"mode": "natural_run", "continuous": True, "game_mode": run["game_mode"], "seed": seed,
            "ascension": _nat(run["ascension_level"], "ascension_level"),
            "character": protocol.entry(player["character_id"], "CHARACTER"), "ui_unlock_state": _unlocks(run)}


def _identity(ui: Record, native: Record) -> None:
    for key in ("game_version", "game_commit", "assembly_sha256", "assembly_mvid"):
        value = ui.get(key)
        if not isinstance(value, str) or not value.strip() or value != native.get(key):
            raise Unsupported(f"missing or mismatched runtime.{key}")
    if (not re.fullmatch(r"[a-fA-F0-9]{64}", ui["assembly_sha256"])
            or not re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", ui["assembly_mvid"])):
        raise Unsupported("invalid runtime SHA-256 or MVID")
    if ui.get("main_assembly_hash") is not None and ui["main_assembly_hash"] != native.get("main_assembly_hash"):
        raise Unsupported("mismatched runtime.main_assembly_hash")


def _answer(payload: Record, pending: Record | None) -> Record:
    choice_id = _nat(payload["choice_id"], "choice_id")
    if not pending or pending["choice_id"] != choice_id or payload["player_net_id"] != "1":
        raise Unsupported(f"no matching native pending choice for player/choice 1/{choice_id}")
    source, options, kind = pending["source"], pending["options"], payload["choice_type"]
    key = "option_indices"
    if kind == "Index" and source in {"FromSimpleGrid", "FromSimpleGridForRewards", "FromChooseACardScreen"}:
        values = payload["indexes"]
        if not isinstance(values, list):
            raise ValueError("invalid indexes")
        # CardSelectCmd.cs:110 vs 179,249: only the single offer uses -1.
        if source == "FromChooseACardScreen":
            if len(values) != 1:
                raise ValueError("single offer requires exactly one index or -1")
            if type(values[0]) is int and values[0] == -1 and pending["min_select"] == 0:
                return {"kind": "answer_choice", "skip": True}
        if any(_nat(i, "index") >= len(options) for i in values):
            raise ValueError("choice index outside native offer")
    elif kind == "DeckCard" and source.startswith("FromDeck"):
        # NetDeckCard.DeckIndex is an index into the master deck, not a
        # position in the possibly sorted, filtered selection screen.
        by_deck = {o["deck_index"]: o for o in options}
        values = []
        for card in payload["deck_cards"]:
            opt = by_deck.get(_nat(card["DeckIndex"], "DeckIndex"))
            if not opt or opt["id"] != card["card_id"]:
                raise Unsupported("deck instance missing from native offer")
            values.append(opt["option_index"])
    elif kind == "CombatCard" and source in {"FromCombatPile", "FromHand", "FromHandForUpgrade"}:
        key = "combat_card_indices"
        values = [_nat(c["combat_card_index"], "combat_card_index") for c in payload["combat_cards"]]
        if not set(values).issubset(o["combat_card_index"] for o in options):
            raise Unsupported("combat card missing from native offer")
    else:
        raise Unsupported(f"unsupported choice {kind} for {source}")
    if len(set(values)) != len(values) or not pending["min_select"] <= len(values) <= pending["max_select"]:
        raise ValueError("duplicate choice or count outside native selection bounds")
    return {"kind": "answer_choice", key: values}


def _step(row: Record, response: Record) -> Record | None:
    kind, p = row["event_kind"], row.get("payload", {})
    obs = response["observation"]
    if kind == "player_choice_received":
        return _answer(p, obs["pending_choice"])
    if kind in ("event_option_chosen", "map_vote_changed"):
        if p["player_net_id"] != "1":
            raise ValueError("wrong UI decision owner")
        if kind == "map_vote_changed":
            coord = p["new_vote"]["coord"]
            step = {"kind": "select_map_node", "col": _nat(coord["col"], "col"), "row": _nat(coord["row"], "row")}
            match = step
        else:
            step = {"kind": "choose_event_option", "index": _nat(p["chosen_option_index"], "chosen_option_index")}
            match = {**step, "text_key": p["text_key"]}
    elif kind == "action_before_execute":
        a = p["action"]
        cls = a["action_class"]
        if cls in _MAP_ACTIONS or cls in {"GenericHookGameAction", "ReadyToBeginEnemyTurnAction"}:
            return None
        if cls not in protocol.ACTIONS or cls == "UndoEndPlayerTurnAction":
            raise Unsupported(f"unsupported action {cls}")
        if a["owner_id"] != "1":
            raise ValueError("wrong action owner")
        if a["state"] == "ReadyToResumeExecuting":
            return None  # The original action is already suspended inside the worker.
        if a["state"] != "WaitingForExecution":
            raise Unsupported(f"unexpected action state {a['state']}")
        action = protocol.ACTIONS[cls]
        if a.get("input_kind", action) != action:
            raise ValueError(f"inconsistent input_kind for {cls}")
        step = {"kind": action}
        if action == "play_card":
            step["combat_card_index"] = _nat(a["combat_card_index"], "combat_card_index")
            match = {**step, "entry": protocol.entry(a["card_model_id"], "CARD")}
        elif action == "end_turn":
            match = {**step, "turn_number": _nat(a["turn_number"], "turn_number")}
        else:
            step["slot"] = _nat(a["potion_index"], "potion_index")
            match = step
    elif kind in _SHARED or (kind in _UI_ONLY and not p.get("input_kind")):
        return None
    else:
        raise Unsupported(f"unsupported RecorderMod event/decision {kind}")
    legal = [a for a in response["legal_actions"]["actions"] if all(
        type(a.get(k)) is type(v) and a[k] == v for k, v in match.items())]
    if len(legal) != 1 or obs["pending_choice"] is not None:
        raise Unsupported(f"missing UI answer or no unique native legal action for {match}")
    if step["kind"] in ("play_card", "use_potion"):
        target = p["action"]["target_id"]
        targets = legal[0]["valid_targets"]
        if target is not None:
            step["target_id"] = _nat(target, "target_id")
        if (targets and target not in targets) or (not targets and target is not None):
            raise Unsupported(f"target {target} not legal for {match}")
    return step


def _claim(selected: Record, response: Record, choice: Record | None = None) -> Record:
    """CardReward reserves and resolves its synchronous choice inside claim_reward."""
    obs = response["observation"]
    index = _nat(selected["reward_index"], "reward_index")
    set_id = _nat(selected["set_id"], "set_id")
    if (selected["player_net_id"] != "1" or obs["reward_set_id"] != set_id
            or obs["pending_choice"] is not None or index >= len(obs["rewards"])):
        raise Unsupported("reward set, owner or index not offered")
    reward = selected["reward"]
    offer = obs["rewards"][index]
    if reward["reward_type"] != offer["reward_type"] or offer["pending"] is not True:
        raise Unsupported("reward kind changed or already claimed")
    step = {"kind": "claim_reward", "set_id": set_id, "reward_index": index}
    if choice is not None:
        next_id, = obs["state_snapshot"]["synchronizer_ids"]["choice_ids"] or [0]
        if (choice["player_net_id"] != "1" or _nat(choice["choice_id"], "choice_id") != next_id
                or choice["choice_type"] != "Index"):
            raise Unsupported("wrong reward choice owner, ID or type")
        card, = choice["indexes"]
        step["card_index"] = _nat(card, "card_index")
    legal = [a for a in response["legal_actions"]["actions"]
             if all(type(a.get(k)) is type(v) and a[k] == v for k, v in step.items())
             and ("card_index" in a) == (choice is not None)]
    if len(legal) != 1:
        raise Unsupported("no unique native reward selection")
    return step


def _launch(client: Any, result: Record) -> Record:
    response = client.reset(**result["reset"])
    if response["state_origin"] != "natural":
        raise ValueError("expected natural Oracle reset")
    result["capture_id"] = response["observation"]["capture_id"]
    return response


def _drive(client: Any, rows: Iterator[Record], result: Record) -> None:
    reset = result["reset"]
    response = _launch(client, result)
    started = active = began = claimed = False
    vote = reward = None
    battles = result["combats"]
    for row in rows:
        seq, kind = row["seq"], row["event_kind"]
        result["ui_seq"] = seq
        if "oracle_audit" in row:
            raise Unsupported("Oracle export is not a UI recording")
        if kind == "run_started":
            if started or _reset(row) != reset:
                raise ValueError("duplicate or inconsistent run_started")
            started = True
        elif not started and not (seq == 1 and kind == "run_initialized_new"):
            raise ValueError("missing run_started")
        if kind == "combat_setup":
            if active:
                raise ValueError("missing combat_ended before next setup")
            active, began = True, False
            battles.append({"combat_index": len(battles) + 1, "setup_seq": seq,
                            "encounter_id": row["payload"]["encounter_id"], "actions": 0, "choices": 0})
        if _nat(row["combat_index"], "combat_index") != len(battles):
            raise ValueError("non-contiguous combat_index")
        if kind == "combat_began":
            if not active or began:
                raise ValueError("unexpected combat_began")
            began = True
        if kind == "combat_ended":
            if not active or not began:
                raise ValueError("missing combat_setup or combat_began")
            if not battles[-1]["actions"]:
                raise Unsupported("no recorded player action in combat")
            battles[-1]["end_seq"] = seq
            active = False
        if kind == "action_before_execute":
            action = row["payload"]["action"]
            if action["action_class"] in _MAP_ACTIONS:
                dest = action["destination"]
                if action["action_class"] == "VoteForMapCoordAction":
                    dest = dest["coord"]
                if action["owner_id"] != "1" or vote != (dest["col"], dest["row"]):
                    raise Unsupported("missing or conflicting UI map vote")
                if action["action_class"] == "MoveToMapCoordAction":
                    vote = None
        payload = row.get("payload", {})
        if kind == "map_vote_changed" and response["observation"]["reward_set_id"] is not None:
            # A later vote witnesses Proceed. Cleanup alone is not a request to skip.
            proceed = {"kind": "proceed_rewards", "set_id": response["observation"]["reward_set_id"]}
            if proceed not in response["legal_actions"]["actions"]:
                raise Unsupported("cannot leave native reward screen")
            result["inputs"].append({"seq": seq, "combat_index": row["combat_index"], **proceed})
            response = client.step(**proceed)
        if kind == "reward_selected":
            if reward is not None:
                raise Unsupported("another reward selected before resolution")
            reward = payload
            claimed = reward["reward"]["reward_type"] != "Card"
            if not claimed:
                continue
            step = _claim(reward, response)
        elif kind == "player_choice_received" and reward and not claimed:
            step = _claim(reward, response, payload)
            claimed = True
        elif kind == "reward_resolved":
            if (not reward or any(reward[k] != payload[k] for k in ("player_net_id", "set_id", "set_instance_id"))
                    or reward["reward"]["reward_instance_id"] != payload["reward"]["reward_instance_id"]):
                raise Unsupported("reward resolution identity changed")
            if not claimed:
                raise Unsupported("missing reward choice")
            reward = None
            continue
        else:
            step = _step(row, response)
        if step is None:
            continue
        if step["kind"] == "select_map_node":
            if vote is not None:
                raise Unsupported("unresolved UI map vote")
            vote = (step["col"], step["row"])
        if step["kind"] == "answer_choice":
            step["choice_id"] = payload["choice_id"]
            if "combat_card_indices" in step:
                positions = {o["combat_card_index"]: o["option_index"]
                             for o in response["observation"]["pending_choice"]["options"]}
                step["option_indices"] = [positions[c] for c in step.pop("combat_card_indices")]
            elif step.pop("skip", False):
                step["option_indices"] = []
        elif step["kind"] == "play_card":
            step["entry"] = protocol.entry(payload["action"]["card_model_id"], "CARD")
        if active and kind in ("action_before_execute", "player_choice_received"):
            battles[-1]["choices" if kind == "player_choice_received" else "actions"] += 1
        result["inputs"].append({"seq": seq, "combat_index": row["combat_index"], **step})
        response = client.step(**step)
    obs = response["observation"]
    if obs["pending_choice"] is not None or vote is not None or reward is not None:
        raise Unsupported("missing UI choice, reward resolution or map execution")
    if not battles or active or obs["combat_index"] != len(battles) or obs["combat_ended"] is not True:
        raise Unsupported("missing completed battle or different Oracle combat count")


def _normalize_queue(snapshot: Record) -> None:
    # Only ToString includes process-local hashes. Both sides now execute
    # the native vote and move; all queue contents and IDs must match.
    queue = snapshot["action_queues"]
    current = queue["currently_running_action"]
    if current is not None:
        current.pop("summary", None)
    player, = queue["player_queues"]
    for action in player["queued_actions"]:
        action.pop("summary", None)


def _frames(rows: Iterator[Record], ui_only: Counter | None = None,
            oracle_only: Counter | None = None) -> Iterator[tuple[int, Record]]:
    checksums = 0
    for row in rows:
        seq, kind = row["seq"], row["event_kind"]
        p = row.get("payload", {})
        action = p.get("action")
        if ui_only is not None:
            if "oracle_audit" in row:
                raise Unsupported("Oracle export is not a UI recording")
            if kind == "run_initialized_from_save":
                checksums = 0
            if kind == "checksum_generated":
                if _nat(p["checksum_id"], "checksum_id") != checksums:
                    raise ValueError(f"out-of-sequence checksum at seq {seq}")
                checksums += 1
            # Host cleanup emits a snapshot on reload, not when closing the worker.
            if kind in _UI_ONLY or (kind == "run_cleanup" and not row.get("interrupted")):
                ui_only[kind] += 1
                continue
        else:
            if kind in ("combat_ended", "run_decision"):
                issues = oracle_audit.terminal_health_issues(row["oracle_audit"])
                if issues:
                    raise RuntimeError(f"unhealthy Oracle {kind} at seq {seq}: {issues}")
            if kind in ("run_decision", "queued_play_diagnostic"):
                if oracle_only is not None:
                    oracle_only[kind] += 1
                continue
        if kind not in _SHARED:
            raise Unsupported(f"unknown native event {kind} at seq {seq}")
        snapshot = row["state_snapshot"]
        run = snapshot["run_state"]
        if run.get("run_state_mode", "full") != "full":
            raise Unsupported(f"calibration requires full snapshots at seq {seq}")
        if kind == "run_started":
            player, = p["players"]
            player["encounters_seen"].sort()
            if ui_only is not None:
                player["wongo_points"] = _unlocks(run)["wongo_points"]
            else:
                if row["oracle_audit"]["ui_unlock_state"] is not True:
                    raise ValueError("Oracle did not restore the recorded unlock state")
                player["wongo_points"] = _nat(row["oracle_audit"]["wongo_points"], "wongo_points")
        snapshot.pop("fnv1a_checksum_hex", None)
        snapshot.pop("fnv1a_checksum_u64", None)
        snapshot["run_state"].pop("canonical_serializable_run", None)
        snapshot["run_state"].pop("run_state_mode", None)
        # RunManager.cs:526 disables ChecksumTracker in TestMode. Verify each
        # local cursor against its own event stream, never equate FNV and XXH32.
        if _nat(snapshot["synchronizer_ids"].pop("next_checksum_id"), "next_checksum_id") != checksums:
            raise ValueError(f"inconsistent checksum cursor at seq {seq}")
        _normalize_queue(snapshot)
        if kind == "action_cancelled":
            # The native audit still needs the original summary for its
            # subsequent queued_play_diagnostic cancellation check.
            p = {**p, "action": {k: v for k, v in action.items() if k != "summary"}}
        elif action:
            action.pop("summary", None)
        if kind == "combat_history_entry":
            p = p["history_entry"]  # The UI and worker clear the active observer at different times.
        elif kind == "action_paused_for_player_choice":
            p.pop("cancel_play_card_actions", None)  # UI also expands the flags in options.
        yield seq, {"event_kind": kind, "combat_index": row["combat_index"], "combat_step_idx": row["combat_step_idx"],
                    "state_snapshot": snapshot, "payload": p}


class _Comparison:
    def __init__(self):
        # ReflectionAccessor.InstanceIdOf assigns numbers on first observation.
        # Maintain a bijection across every frame and every combat, including
        # deck references and clones. Creature and combat-card IDs stay literal.
        self.instances = ({}, {})
        self.combat_ids = ({}, {})

    def differences(self, ui: Any, native: Any, path: str = "") -> Iterator[Record]:
        # Continue past display differences, including for the cross-frame ID map.
        if type(ui) is type(native):
            if isinstance(ui, dict):
                if ui.keys() != native.keys():
                    yield {"path": path, "ui_only_keys": sorted(ui.keys() - native.keys()),
                           "oracle_only_keys": sorted(native.keys() - ui.keys())}
                for key, value in ui.items():
                    if key in native:
                        yield from self.differences(value, native[key], f"{path}.{key}" if path else key)
                return
            if isinstance(ui, list):
                if len(ui) != len(native):
                    yield {"path": path, "ui_length": len(ui), "oracle_length": len(native)}
                for index, (left, right) in enumerate(zip(ui, native)):
                    yield from self.differences(left, right, f"{path}[{index}]")
                return
            if ui is not None and path.endswith((".instance_id", "_instance_id", ".play_id", ".clone_of_id", ".deck_version_id")):
                forward, reverse = self.instances
            elif ui is not None and path == "state_snapshot.combat_state.combat_id":
                forward, reverse = self.combat_ids
            elif ui == native:
                return
            else:
                yield {"path": path, "ui": str(ui), "oracle": str(native), "value_type": type(ui).__name__}
                return
            if forward.get(ui, native) == native and reverse.get(native, ui) == ui:
                forward[ui] = native
                reverse[native] = ui
                return
        yield {"path": path, "ui": repr(ui)[:200], "oracle": repr(native)[:200],
               "ui_type": type(ui).__name__, "oracle_type": type(native).__name__}


_POTION_CACHE = re.compile(r"state_snapshot\.run_state\.players\[(\d+)\]\.potion_slots\[(\d+)\]\.dynamic_vars")
_INTENT_CACHE = re.compile(
    r"(?:state_snapshot\.combat_state\.creatures\[\d+\]\.monster\.next_move|payload\.move)"
    r"\.intents\[\d+\]\.fields\.cachedAnimationName")
_PRESSURE_ANIMATION = re.compile(
    r"state_snapshot\.combat_state\.creatures\[(\d+)\]\.monster\.custom_fields\.pressureBuildupIdx")
_CARD_PREVIEW = re.compile(
    r"(?:state_snapshot\.combat_state\.players\[\d+\]\.piles\.\w+\[\d+\]|payload\.card|"
    r"(?:payload\.action|state_snapshot\.action_queues\.(?:currently_running_action|"
    r"player_queues\[\d+\]\.queued_actions\[\d+\]))\.card_snapshot)\.dynamic_vars\.(\w+)\.preview")


_RELIC_FLASH = re.compile(
    r"state_snapshot\.run_state\.players\[(\d+)\]\.relics\[(\d+)\]\.(?:display_amount|status|custom_fields\.isActivating)")
# These models share LetterOpener.cs:27-35,73-84,109-129: a fire-and-forget
# DoActivateVisuals holds the counter at Cards for one second. Neither the
# counter that triggers the effect nor the effect itself is cosmetic.
_FLASH_COUNTER = {
    "RELIC.LETTER_OPENER": "skillsPlayedThisTurn", "RELIC.KUNAI": "attacksPlayedThisTurn",
    "RELIC.KUSARIGAMA": "attacksPlayedThisTurn", "RELIC.NUNCHAKU": "attacksPlayed",
    "RELIC.IRON_CLUB": "cardsPlayed",
}


def _flash_matches(match: re.Match, a: Record, b: Record) -> bool:
    player, index = map(int, match.groups())
    left, right = (frame["state_snapshot"]["run_state"]["players"][player]["relics"][index] for frame in (a, b))
    key = _FLASH_COUNTER.get(left.get("id"))
    if not key or left["id"] != right.get("id"):
        return False
    for relic, flashing in ((left, True), (right, False)):
        fields = relic.get("custom_fields") or {}
        total = fields.get(key)
        period = ((relic.get("dynamic_vars") or {}).get("Cards") or {}).get("base")
        if (fields.get("isActivating") is not flashing or type(total) is not int
                or type(period) is not int or period <= 0 or type(relic.get("display_amount")) is not int):
            return False
        amount = period if flashing else total % period
        if relic["display_amount"] != amount or relic.get("status") != ("Active" if amount == period - 1 else "Normal"):
            return False
    return (left["custom_fields"][key] == right["custom_fields"][key]
            and left["dynamic_vars"]["Cards"]["base"] == right["dynamic_vars"]["Cards"]["base"])


def _presentation(diff: Record, a: Record, b: Record, pristine: Record) -> str | None:
    """Diagnostic labels only. Every difference still fails strict calibration."""
    path = diff["path"]
    # NPotionHolder.cs:283 and PotionModel.cs:47–52,133–143. Hovering
    # materializes the dictionary. Require the *entire* native unmodified
    # base/enchanted/preview set, not just plausible preview values.
    potion = _POTION_CACHE.fullmatch(path)
    if potion and diff.get("ui_type") == "dict" and diff.get("oracle_type") == "NoneType":
        seat, index = map(int, potion.groups())
        left, right = (frame["state_snapshot"]["run_state"]["players"][seat]["potion_slots"][index]
                       for frame in (a, b))
        reference = pristine.get(left.get("id"))
        if (reference and left["id"] == right.get("id") and left.get("slot_index") == right.get("slot_index") == index
                and left.get("has_potion") is right.get("has_potion") is True
                and next(_Comparison().differences(left["dynamic_vars"], reference), None) is None):
            return "pristine_potion_cache"
    # AbstractIntent.GetAnimation caches the prefix when NIntent renders it.
    if (_INTENT_CACHE.fullmatch(path) and diff.get("ui_type") == "str"
            and diff.get("oracle_type") == "NoneType"):
        return "intent_animation_cache"
    # DynamicVar.cs:26-32,70-76,98-101. PreviewValue is display-only, often
    # fractional even when the unmodified value serializes as an integer.
    preview = _CARD_PREVIEW.fullmatch(path)
    if preview and all(diff.get(key, diff.get("value_type")) in ("int", "Decimal")
                       for key in ("ui_type", "oracle_type")):
        return "calculated_damage_preview" if preview[1] == "CalculatedDamage" else "card_preview"
    # WaterfallGiant.cs:170,300,328-342. The TestMode guard suppresses
    # animation track increments, not SteamEruptionDamage or the transition.
    track = _PRESSURE_ANIMATION.fullmatch(path)
    if track and diff.get("value_type") == "int" and int(diff["ui"]) > int(diff["oracle"]) >= 0:
        left, right = (frame["state_snapshot"]["combat_state"]["creatures"][int(track[1])] for frame in (a, b))
        if left["model_id"] == right["model_id"] == "MONSTER.WATERFALL_GIANT" and left["combat_id"] == right["combat_id"]:
            return "monster_animation_track"
    flash = _RELIC_FLASH.fullmatch(path)
    if flash and _flash_matches(flash, a, b):
        return "relic_counter_flash"
    if path not in ("payload.description", "payload.human_readable") or a["event_kind"] != "combat_history_entry":
        return None
    left, right = a["payload"], b["payload"]
    if (left.get("entry_type") != "CreatureAttackedEntry" or right.get("entry_type") != left["entry_type"]
            or not left.get("actor") or left["actor"] != right.get("actor")):
        return None
    # CreatureAttackedEntry.cs:11 and CombatHistoryEntry.HumanReadableString.
    for entry in (left, right):
        text = entry.get("description")
        if (not isinstance(text, str) or not text.endswith(" attacked") or entry.get("human_readable") !=
                f"Rd {entry['round_number']} ({entry['current_side']} turn): {text}."):
            return None
    return "localized_attack_text"


def _field_path(path: str) -> str:
    return re.sub(r"\[\d+\]", "[]", path)


def _categories(diff: Record) -> Iterator[str]:
    path = diff["path"]
    if path in ("event_kind", "combat_index", "combat_step_idx"):
        yield "sequence"
    if path == "state_snapshot" or path.startswith("state_snapshot."):
        yield "state"
        if "." in path:
            yield path.split(".", 2)[1].split("[", 1)[0]
    if path == "payload" or path.startswith("payload."):
        yield "payload"
        yield "payload_keys" if "ui_only_keys" in diff else "payload_values"
    fields = [*diff.get("ui_only_keys", ()), *diff.get("oracle_only_keys", ()), *path.split(".")]
    if any(k in ("run_rng_set", "player_rng_set", "encounter_rng", "rng", "rngs") for k in fields):
        yield "rng"
    if any(k.endswith("_id") or k == "combat_card_index" for k in fields):
        yield "identity"
    if ".potion_slots[" in path and path.endswith(".dynamic_vars"):
        # PotionModel.cs:133-147 initializes on first access. Missing the whole
        # set (including base values) is not just a numeric preview difference.
        yield "potion_dynamic_vars"


def _measure(counts: Counter, bucket: str, categories: dict) -> None:
    """Independent diagnostics on the same strict slots; never resynchronize by action ID."""
    counts["slots"] += 1
    if bucket in ("missing_ui_frames", "missing_oracle_frames"):
        counts[bucket] += 1
        return
    counts["paired"] += 1
    same_position = "sequence" not in categories
    state_rng = "state" not in categories and "rng" not in categories
    payload = "payload" not in categories
    counts["same_position"] += same_position
    counts["state_and_rng_equal"] += state_rng
    counts["same_position_state_and_rng_equal"] += same_position and state_rng
    counts["same_position_payload_equal"] += same_position and payload
    counts["same_position_both_equal"] += same_position and state_rng and payload
    counts["rng_different"] += "rng" in categories
    counts["same_position_rng_different"] += same_position and "rng" in categories
    if same_position and state_rng and not payload:
        counts["payload_only"] += 1
        counts["payload_keys_only"] += "payload_values" not in categories


class _Episodes:
    """Maximal runs of paired, unexplained slots. Never move a frame to find a match."""

    def __init__(self):
        self.counts = dict(lengths=Counter(), positions=Counter(), followed_by=Counter())
        self._length = 0
        self._positions = Counter()
        self._events = Counter()

    def add(self, slot: Record) -> None:
        self._length += 1
        left = slot["combat_index"], slot["ui_step"], slot["event_kind"]
        right = slot["oracle_combat_index"], slot["oracle_step"], slot["oracle_event_kind"]
        if left != right:
            self._positions[left] += 1
            self._positions[right] -= 1
            self._events[left[2]] += 1
            self._events[right[2]] -= 1

    def close(self, following: str) -> None:
        if not self._length:
            return
        if any(self._events.values()):
            kind = "different_events"
        elif any(self._positions.values()):
            kind = "same_events_different_positions"
        elif self._positions:  # zero balances: identical multiset, not identical order
            kind = "reordered_positions"
        else:
            kind = "same_positions"
        self.counts["lengths"][str(self._length)] += 1
        self.counts["positions"][kind] += 1
        self.counts["followed_by"][following] += 1
        self._length = 0
        self._positions.clear()
        self._events.clear()


def _compare(ui: Iterator[Record], native: Iterator[Record], result: Record,
             emit: Callable[[Record], None] | None = None, *,
             observe: Callable[[Record, tuple | None, tuple | None], None] | None = None) -> None:
    comparison = _Comparison()
    episodes = _Episodes()
    counts, extra = Counter(), Counter()
    ui_events, oracle_events = Counter(), Counter()
    totals, by_event = Counter(), {}
    state_counts, state_paths = Counter(), set()
    pristine = result.get("pristine_potion_vars", {})
    result["ignoring_presentation"] = {"all": totals, "by_ui_event": by_event,
                                       "same_position_state_fields": state_counts}
    result.update(frames_matched=0, frames_total=0, ui_only_events=counts, oracle_only_events=extra,
                  first_divergence=None, strict_prefix_frames=0, presentation_only_frames=0,
                  presentation={}, first_unexplained_divergence=None, unexplained_frames=0,
                  missing_ui_frames=0, missing_oracle_frames=0, unexplained_by_category={})
    for left, right in zip_longest(_frames(ui, counts), _frames(native, oracle_only=extra)):
        result["frames_total"] += 1
        frame = (left or right)[1]
        slot = {"ui_seq": left[0] if left else None, "oracle_seq": right[0] if right else None,
                "combat_index": frame["combat_index"], "event_kind": frame["event_kind"],
                "oracle_event_kind": right[1]["event_kind"] if right else None,
                "oracle_combat_index": right[1]["combat_index"] if right else None,
                "ui_step": left[1]["combat_step_idx"] if left else None,
                "oracle_step": right[1]["combat_step_idx"] if right else None}
        if left:
            ui_events[left[1]["event_kind"]] += 1
            resume = result.get("resume")
            if resume and left[0] > resume["seq_offset"]:
                slot.update(ui_file=resume["file"], ui_file_seq=left[0] - resume["seq_offset"])
        if right:
            oracle_events[right[1]["event_kind"]] += 1
        if left and left[1]["event_kind"] == "run_initialized_from_save":
            # A second UI session has its own process-local observation IDs.
            comparison = _Comparison()
        if left and right:
            a, b = left[1], right[1]
            if a["event_kind"] == b["event_kind"] == "run_started":
                for label, start in (("ui", a), ("oracle", b)):
                    result[f"{label}_number_of_runs"] = start["payload"]["players"][0]["number_of_runs"]
            if result["recorder_schema"] == _V1:
                ui_combat = a["state_snapshot"].get("combat_state")
                if ui_combat and "next_combat_card_index" not in ui_combat:
                    (b["state_snapshot"].get("combat_state") or {}).pop("next_combat_card_index", None)
                    counts["v1_missing_next_combat_card_index"] += 1
            diffs = comparison.differences(a, b)
        else:
            diffs = ({"path": "missing UI frame" if not left else "missing Oracle frame"},)
        first = unexplained = None
        categories, labels = {}, set()
        state_paths.clear()
        for diff in diffs:
            first = first or diff
            if result["first_divergence"] is None:
                result["first_divergence"] = {**slot, **diff}
            label = _presentation(diff, left[1], right[1], pristine) if left and right else None
            if label:
                group = result["presentation"].get(label)
                if group is None:
                    group = result["presentation"][label] = {"differences": 0, "frames": 0, "first": {**slot, **diff}}
                group["differences"] += 1
                labels.add(label)
            else:
                unexplained = unexplained or diff
                if result["first_unexplained_divergence"] is None:
                    result["first_unexplained_divergence"] = {**slot, **diff}
                for category in _categories(diff):
                    categories.setdefault(category, diff)
                    if category == "state":
                        state_paths.add(diff["path"])
        # Keep the first example per category, but also expose *all* affected fields.
        # A bag shift may change dozens of slots: count each field once per frame.
        if state_paths and "sequence" not in categories:
            fields = {_field_path(path) for path in state_paths}
            state_counts.update(fields)
            if emit is not None or observe is not None:
                slot["same_position_state_fields"] = sorted(fields)
        if "rng" in categories and "sequence" in categories:
            categories["rng_at_different_position"] = categories["rng"]
        for label in labels:
            result["presentation"][label]["frames"] += 1
        for category, example in categories.items():
            group = result["unexplained_by_category"].get(category)
            if group is None:
                group = result["unexplained_by_category"][category] = {"frames": 0, "first": {**slot, **example}}
            group["frames"] += 1
        if not left or not right:
            bucket = "missing_ui_frames" if not left else "missing_oracle_frames"
        elif unexplained:
            bucket = "unexplained_frames"
        elif first:
            bucket = "presentation_only_frames"
        else:
            bucket = "frames_matched"
            if result["first_divergence"] is None:
                result["strict_prefix_frames"] += 1
        result[bucket] += 1
        if bucket == "unexplained_frames":
            episodes.add(slot)
        else:
            episodes.close(bucket)
        _measure(totals, bucket, categories)
        event = frame["event_kind"] if left else "missing_ui"
        if event not in by_event:
            by_event[event] = Counter()
        _measure(by_event[event], bucket, categories)
        if emit is not None or observe is not None:
            slot.update(bucket=bucket, first=first, first_unexplained=unexplained,
                        presentation=sorted(labels), categories=categories)
            if emit is not None:
                emit(slot)
            if observe is not None:
                observe(slot, left, right)
    episodes.close("end_of_trace")
    result["unexplained_episodes"] = episodes.counts
    # A dropped interior event shifts later strict slots. Report the multiplicity
    # deficit independently; never slide the streams to manufacture matches.
    result.update(ui_shared_events=ui_events, oracle_shared_events=oracle_events,
                  missing_oracle_events=ui_events - oracle_events, missing_ui_events=oracle_events - ui_events)


def _route_rows(path: Path, resume: Path | None, result: Record) -> Iterator[Record]:
    """The host spans reloads; RecorderMod starts both local indices over."""
    seq_offset = combat_offset = 0
    for source in (path, resume) if resume else (path,):
        for row in _rows(source):
            row["seq"] += seq_offset
            row["combat_index"] += combat_offset
            kind = row["event_kind"]
            if kind == "combat_setup":
                result["combats"].append({"combat_index": row["combat_index"], "setup_seq": row["seq"],
                                          "encounter_id": row["payload"]["encounter_id"]})
            elif kind == "combat_ended":
                result["combats"][-1]["end_seq"] = row["seq"]
            elif kind == "run_cleanup" and resume and source == path:
                row["interrupted"] = True
                result["combats"][-1]["interrupted_seq"] = row["seq"]
                result["resume"] = {"file": resume.name, "seq_offset": row["seq"],
                                    "combat_offset": row["combat_index"]}
            yield row
        seq_offset, combat_offset = row["seq"], row["combat_index"]


def _drive_route(client: Any, path: Path, resume: Path | None, result: Record) -> None:
    # The existing converter also joins overlapping queued plays and validates
    # rest/merchant/treasure, nested rewards, interrupted combat and act travel.
    if __package__:
        from . import run_script, run_views
    else:
        import run_script
        import run_views

    config, specs = run_script.recording_script(path, resume)
    reset = result["reset"]
    if config != {k: v for k, v in reset.items() if k not in ("mode", "continuous")}:
        raise ValueError("inconsistent recorded launch")
    response = _launch(client, result)
    actions = run_script.bound_recording(specs, lambda: run_views.boundary(
        response["observation"], response["legal_actions"]))
    for action in actions:
        result["inputs"].append(action)
        response = client.step(**action)
    obs = response["observation"]
    result["terminal"] = obs["run_progress"]["terminal"]
    if result["terminal"] not in ("victory", "defeat"):
        raise Unsupported("recorded route did not reach a native terminal decision")


def _native_rows(path: Path, result: Record, caps: Record, combats: int | None) -> Iterator[Record]:
    """Reuse the native half of continuous evidence validation, never a Lean prediction."""
    if __package__:
        from . import run_evidence
    else:
        import run_evidence

    actions = result["inputs"]
    if actions and "seq" in actions[0]:
        actions = [{k: v for k, v in item.items() if k not in ("seq", "combat_index")} for item in actions]
    frames = result["native_decisions"] = []
    audit = run_evidence._Trace({
        "config": {k: v for k, v in result["reset"].items() if k not in ("mode", "continuous")},
        "actions": actions, "frames": frames, "capture_id": result["capture_id"],
        "oracle": campaign_store._extract_oracle_identity(caps),
    })
    for row in _rows(path, combats):
        audit.observe(row)
        if row["event_kind"] == "run_decision":
            frames.append({"seq": row["seq"]})
            audit.decision(row)
        yield row
    if combats is None and (len(frames) != len(actions) + 1 or frames[-1]["seq"] != result["export"]["event_count"]):
        raise ValueError("incomplete native decision stream")


def _replay(path: Path, open_client: Callable, result: Record, combats: int | None, *,
            output: Path | None = None, emit: Callable[[Record], None] | None = None,
            route: bool = False, resume: Path | None = None) -> None:
    rows = _rows(path, combats)
    first = next(rows, None)
    if not first:
        raise ValueError("empty recording")
    meta = first["version_metadata"]
    if "oracle_kind" in meta or "recorder_version" not in meta or first["session_id"].startswith("headless_"):
        raise Unsupported("requires original RecorderMod UI evidence, not a headless export")
    players = first["state_snapshot"]["run_state"]["players"]
    result.update(ui_session=first["session_id"], recorder_schema=first["schema"],
                  recorder_version=meta["recorder_version"], runtime=meta["runtime"],
                  player_count=len(players), characters=[p["character_id"] for p in players])
    if len(players) != 1:
        raise Unsupported(f"requires solo UI recording, got {len(players)} players")
    if first["schema"] != _V1 and (meta["schema_health"]["ok"] is not True
                                  or meta["version_match"] is not True or meta["assembly_match"] is not True):
        raise Unsupported("unhealthy or mismatched RecorderMod schema or assembly")
    if resume:
        loaded = next(_rows(resume), None)
        if (not loaded or loaded["event_kind"] != "run_initialized_from_save"
                or loaded["session_id"].startswith("headless_")
                or loaded["version_metadata"].get("recorder_version") != meta["recorder_version"]
                or "oracle_kind" in loaded["version_metadata"]):
            raise Unsupported("requires original RecorderMod continuation")
        _identity(loaded["version_metadata"]["runtime"], meta["runtime"])
        result["resume_session"] = loaded["session_id"]
    result.update(reset=_reset(first), inputs=[], combats=[], version_match=False)
    work = nullcontext(output) if output is not None else tempfile.TemporaryDirectory(prefix="sts2-calibration-")
    with open_client() as client, work as directory:
        caps = client.describe_capabilities()
        result.update(oracle_runtime=caps["runtime"], oracle_version=caps["oracle_version"],
                      patch_ledger_hash=caps["patch_ledger"]["hash"])
        _identity(meta["runtime"], caps["runtime"])
        result["version_match"] = True
        if (caps["schema_health"]["ok"] is not True or caps["failed_harmony_patches"] != []
                or not oracle_audit._valid_ledger(caps)):
            raise RuntimeError("unhealthy Oracle schema or patches")
        trace = Path(directory) / "oracle.ndjson"
        try:
            if route:
                _drive_route(client, path, resume, result)
            else:
                _drive(client, chain([first], rows), result)
        except Unsupported as exc:
            result.update(status="unsupported", error=str(exc))
        except (ValueError, RuntimeError, LookupError, TypeError):
            if output is not None and result["inputs"]:
                client.export_trace(path=trace, fmt="ndjson")
            raise
        export = client.export_trace(path=trace, fmt="ndjson")
        result["export"] = {key: export[key] for key in ("session_id", "event_count", "combat_count", "oracle_audit")}
        result["pristine_potion_vars"] = export["pristine_potion_vars"]
        issues = oracle_audit.terminal_health_issues(export["oracle_audit"])
        if issues:
            raise RuntimeError(f"unhealthy Oracle export: {issues}")
        if combats is not None and result.get("status") != "unsupported" and len(result["combats"]) != combats:
            raise Unsupported(f"recording ended before requested combat {combats}")
        original = _route_rows(path, resume, result) if route else _rows(path, combats)
        if result.get("status") == "unsupported" and not route:
            # Preserve evidence for the executable prefix, never promote it to a match.
            original = takewhile(lambda row: row["seq"] < result["ui_seq"], original)
        _compare(original, _native_rows(trace, result, caps, combats), result, emit)
        if result.get("status") != "unsupported":
            if export["combat_count"] != len(result["combats"]) or not result["frames_total"]:
                raise ValueError("incomplete Oracle export")
            result["status"] = "diverged" if result["first_divergence"] else "match"


def _one(path: Path, open_client: Callable, combats: int | None = None, **options: Any) -> Record:
    entry = {"file": path.name}
    try:
        _replay(path, open_client, entry, combats, **options)
    except Unsupported as exc:
        entry.update(status="unsupported", error=str(exc))
    except (ValueError, TypeError, AttributeError, LookupError, EOFError, lzma.LZMAError, zlib.error) as exc:
        entry.update(status="invalid", error=f"{type(exc).__name__}: {exc}")
    except (RuntimeError, OSError) as exc:
        entry.update(status="error", error=str(exc))
    return entry


def calibrate(rec_dir: Path, open_client: Callable, combats: int | None = None) -> Record:
    entries = [_one(path, open_client, combats) for path in sorted(rec_dir.iterdir())
               if path.is_file() and path.name.endswith(recording.ARCHIVE_SUFFIXES)]
    solo = sum(e.get("player_count") == 1 for e in entries)
    statuses = Counter(e["status"] for e in entries)
    # Multiplayer files have no solo evidence; missing/corrupt files must not
    # disappear into the skipped multiplayer count.
    excluded = sum(e.get("player_count", 0) > 1 and e["status"] == "unsupported" for e in entries)
    status = "unknown" if len(entries) == excluded else "match" if statuses["match"] == len(entries) - excluded else "failed"
    return {"schema": "sts2.headless-calibration.v2", "status": status, "recordings_checked": len(entries),
            "scope": "entire_recording" if combats is None else f"through_combat_{combats}",
            "solo_recordings_found": solo, "status_counts": statuses, "recordings": entries,
            "note": "No solo UI recording; calibration is unknown." if status == "unknown" else
                    "Same-input shared native frames only; UI-only callbacks are listed separately."}
