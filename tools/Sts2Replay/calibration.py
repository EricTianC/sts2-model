"""Replay original solo RecorderMod decisions and compare the two native event streams."""

from __future__ import annotations

import json
import lzma
import re
import tempfile
import zlib
from collections import Counter
from collections.abc import Callable, Iterator
from decimal import Decimal
from itertools import chain, zip_longest
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, oracle_audit, protocol, recording
else:
    import differential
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
    "run_initialized_new", "run_ended", "run_cleanup", "map_changed", "map_vote_changed",
    "event_began", "event_vote_changed", "event_option_chosen", "card_select_cmd_choice",
    "action_just_before_finished", "checksum_generated", "rng_consumed",
    "rewards_set_began", "rewards_skipped_during_room_exit",
}
_SHARED = {
    "run_started", "act_entered", "room_entered", "room_exited", "combat_creatures_changed",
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
            if not isinstance(session, str) or not session or schema not in differential.SUPPORTED_SCHEMAS:
                raise ValueError("invalid recorder session or schema")
        if (_nat(row["seq"], "seq") != seq or row["session_id"] != session or row["schema"] != schema
                or (seq != 1 and "version_metadata" in row)):
            raise ValueError(f"unexpected sequence, session or schema at seq {seq}")
        yield row
        if combats is not None and row["event_kind"] == "combat_ended" and row["combat_index"] == combats:
            return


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
    return {"mode": "natural_run", "seed": seed, "ascension": _nat(run["ascension_level"], "ascension_level"),
            "character": protocol.entry(player["character_id"], "CHARACTER")}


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
    elif kind in _SHARED or kind in _UI_ONLY:
        return None
    else:
        # In particular, proceeding from the rewards screen is NOT picking,
        # rerolling or skipping a reward. There is no worker API for those.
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


def _drive(client: Any, rows: Iterator[Record], result: Record) -> None:
    reset = result["reset"]
    response = client.reset(**reset)
    if response["state_origin"] != "natural":
        raise ValueError("expected natural Oracle reset")
    started = active = began = False
    vote = None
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
        step = _step(row, response)
        if step is None:
            continue
        if step["kind"] == "select_map_node":
            if vote is not None:
                raise Unsupported("unresolved UI map vote")
            vote = (step["col"], step["row"])
        if active and kind in ("action_before_execute", "player_choice_received"):
            battles[-1]["choices" if kind == "player_choice_received" else "actions"] += 1
        result["inputs"].append({"seq": seq, "combat_index": row["combat_index"], **step})
        response = client.step(**step)
    obs = response["observation"]
    if obs["pending_choice"] is not None or vote is not None:
        raise Unsupported("missing UI choice or map execution")
    if not battles or active or obs["combat_index"] != len(battles) or obs["combat_ended"] is not True:
        raise Unsupported("missing completed battle or different Oracle combat count")


def _normalize_action(action: Record, offset: int) -> None:
    # GameAction.ToString embeds process-local object hashes. All structured
    # action, network and card fields are still compared.
    action.pop("summary", None)
    if not offset:
        return
    action["action_id"] = _nat(action["action_id"] - offset, "relative action ID")
    fields = action.get("fields")
    if fields and "Id" in fields:
        fields["Id"] = _nat(fields["Id"] - offset, "relative fields.Id")


def _normalize_queue(snapshot: Record, offset: int) -> None:
    # MapSelectionSynchronizer.cs:123,277 queues a vote and a move; the
    # worker invokes EnterMapCoord directly. Account only for observed IDs.
    queue = snapshot["action_queues"]
    queue["next_action_id"] -= offset
    current = queue["currently_running_action"]
    player, = queue["player_queues"]
    actions = player["queued_actions"]
    if current and current["action_class"] in _MAP_ACTIONS:
        if len(actions) != 1 or actions[0]["action_id"] != current["action_id"]:
            raise Unsupported("overlapping map and combat actions")
        actions.clear()
        queue.update(currently_running_action=None, is_empty=True, executor_is_running=False)
    elif current:
        _normalize_action(current, offset)
    for action in actions:
        _normalize_action(action, offset)
    if player["action_cancelling_play_card_id"] is not None:
        player["action_cancelling_play_card_id"] -= offset
    for item in queue["actions_waiting_for_resumption"]:
        item["old_id"] -= offset
        item["new_id"] -= offset


def _frames(rows: Iterator[Record], ui_only: Counter | None = None) -> Iterator[tuple[int, Record]]:
    base = None
    offset = checksums = 0
    for row in rows:
        seq, kind = row["seq"], row["event_kind"]
        p = row.get("payload", {})
        action = p.get("action")
        if ui_only is not None:
            if kind == "checksum_generated":
                if _nat(p["checksum_id"], "checksum_id") != checksums:
                    raise ValueError(f"out-of-sequence checksum at seq {seq}")
                checksums += 1
            if action and action["action_class"] in _MAP_ACTIONS:
                if kind == "action_enqueued":
                    offset += 1
                ui_only[action["action_class"]] += 1
                continue
            if kind in _UI_ONLY:
                ui_only[kind] += 1
                continue
        elif kind == "combat_ended":
            issues = oracle_audit.terminal_health_issues(row["oracle_audit"])
            if issues:
                raise RuntimeError(f"unhealthy Oracle combat {row['combat_index']}: {issues}")
        if kind not in _SHARED:
            raise Unsupported(f"unknown native event {kind} at seq {seq}")
        snapshot = row["state_snapshot"]
        run = snapshot["run_state"]
        if kind == "combat_setup":
            base = None  # Never let an earlier battle supply this battle's master deck.
        if run.get("run_state_mode", "full") == "full":
            base = run
        snapshot = protocol.normalize_snapshot(snapshot, base)
        snapshot.pop("fnv1a_checksum_hex", None)
        snapshot.pop("fnv1a_checksum_u64", None)
        snapshot["run_state"].pop("canonical_serializable_run", None)
        snapshot["run_state"].pop("run_state_mode", None)
        # RunManager.cs:526 disables ChecksumTracker in TestMode. Verify each
        # local cursor against its own event stream, never equate FNV and XXH32.
        if _nat(snapshot["synchronizer_ids"].pop("next_checksum_id"), "next_checksum_id") != checksums:
            raise ValueError(f"inconsistent checksum cursor at seq {seq}")
        _normalize_queue(snapshot, offset)
        if action:
            _normalize_action(action, offset)
        if kind == "action_resumed_in_queue":
            p["resumed_action_id"] -= offset
            p["new_action_id"] -= offset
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

    def difference(self, ui: Any, native: Any, path: str = "") -> Record | None:
        if type(ui) is type(native):
            if isinstance(ui, dict):
                if ui.keys() != native.keys():
                    return {"path": path, "ui_only_keys": sorted(ui.keys() - native.keys()),
                            "oracle_only_keys": sorted(native.keys() - ui.keys())}
                for key, value in ui.items():
                    diff = self.difference(value, native[key], f"{path}.{key}" if path else key)
                    if diff:
                        return diff
                return None
            if isinstance(ui, list):
                if len(ui) != len(native):
                    return {"path": path, "ui_length": len(ui), "oracle_length": len(native)}
                for index, (left, right) in enumerate(zip(ui, native)):
                    diff = self.difference(left, right, f"{path}[{index}]")
                    if diff:
                        return diff
                return None
            if ui is not None and path.endswith((".instance_id", "_instance_id", ".play_id", ".clone_of_id", ".deck_version_id")):
                forward, reverse = self.instances
            elif ui is not None and path == "state_snapshot.combat_state.combat_id":
                forward, reverse = self.combat_ids
            elif ui == native:
                return None
            else:
                return {"path": path, "ui": str(ui), "oracle": str(native)}
            if forward.setdefault(ui, native) == native and reverse.setdefault(native, ui) == ui:
                return None
        return {"path": path, "ui": repr(ui)[:200], "oracle": repr(native)[:200],
                "ui_type": type(ui).__name__, "oracle_type": type(native).__name__}


def _compare(ui: Iterator[Record], native: Iterator[Record], result: Record) -> None:
    comparison = _Comparison()
    counts = Counter()
    result.update(frames_matched=0, frames_total=0, ui_only_events=counts, first_divergence=None)
    for left, right in zip_longest(_frames(ui, counts), _frames(native)):
        result["frames_total"] += 1
        if left and right:
            a, b = left[1], right[1]
            if a["event_kind"] == b["event_kind"] == "run_started":
                # The fixed veteran profile cannot be overwritten by reset.
                # Report the actual run counts separately; compare unlock sets.
                for label, frame in (("ui", a), ("oracle", b)):
                    player, = frame["payload"]["players"]
                    result[f"{label}_number_of_runs"] = player.pop("number_of_runs")
                    player["encounters_seen"].sort()
            if result["recorder_schema"] == _V1:
                ui_combat = a["state_snapshot"].get("combat_state")
                if ui_combat and "next_combat_card_index" not in ui_combat:
                    b["state_snapshot"].get("combat_state", {}).pop("next_combat_card_index", None)
                    counts["v1_missing_next_combat_card_index"] += 1
            diff = comparison.difference(a, b)
            if not diff:
                result["frames_matched"] += 1
                continue
        else:
            diff = {"path": "missing UI frame" if not left else "missing Oracle frame"}
        if result["first_divergence"] is None:
            result["first_divergence"] = {
                "ui_seq": left[0] if left else None, "oracle_seq": right[0] if right else None,
                "combat_index": (left or right)[1]["combat_index"], "event_kind": (left or right)[1]["event_kind"], **diff}


def _replay(path: Path, open_client: Callable, result: Record, combats: int | None) -> None:
    rows = _rows(path, combats)
    first = next(rows, None)
    if not first:
        raise ValueError("empty recording")
    meta = first["version_metadata"]
    if "oracle_kind" in meta or "recorder_version" not in meta or first["session_id"].startswith("headless_"):
        raise Unsupported("requires original RecorderMod UI evidence, not a headless export")
    players = first["state_snapshot"]["run_state"]["players"]
    result.update(recorder_schema=first["schema"], recorder_version=meta["recorder_version"], runtime=meta["runtime"],
                  player_count=len(players), characters=[p["character_id"] for p in players])
    if len(players) != 1:
        raise Unsupported(f"requires solo UI recording, got {len(players)} players")
    if first["schema"] != _V1 and meta["schema_health"]["ok"] is not True:
        raise Unsupported("unhealthy RecorderMod schema")
    result.update(reset=_reset(first), inputs=[], combats=[], version_match=False)
    with open_client() as client, tempfile.TemporaryDirectory(prefix="sts2-calibration-") as directory:
        caps = client.describe_capabilities()
        result.update(oracle_runtime=caps["runtime"], patch_ledger_hash=caps["patch_ledger"]["hash"])
        _identity(meta["runtime"], caps["runtime"])
        result["version_match"] = True
        if (caps["schema_health"]["ok"] is not True or caps["failed_harmony_patches"] != []
                or not oracle_audit._valid_ledger(caps)):
            raise RuntimeError("unhealthy Oracle schema or patches")
        try:
            _drive(client, chain([first], rows), result)
        except Unsupported as exc:
            result.update(status="unsupported", error=str(exc))
            if not any("end_seq" in battle for battle in result["combats"]):
                return
        trace = Path(directory) / "oracle.ndjson"
        export = client.export_trace(path=trace, fmt="ndjson")
        if combats is not None and result.get("status") != "unsupported" and len(result["combats"]) != combats:
            raise Unsupported(f"recording ended before requested combat {combats}")
        original = _rows(path, combats)
        if result.get("status") == "unsupported":
            # Preserve evidence for a completed prefix, never promote it to a match.
            original = (row for row in original if row["seq"] < result["ui_seq"])
        _compare(original, _rows(trace), result)
        if result.get("status") != "unsupported":
            if export["combat_count"] != len(result["combats"]) or not result["frames_total"]:
                raise ValueError("incomplete Oracle export")
            result["status"] = "diverged" if result["first_divergence"] else "match"


def calibrate(rec_dir: Path, open_client: Callable, combats: int | None = None) -> Record:
    entries = []
    for path in sorted(rec_dir.iterdir()):
        if not path.is_file() or not path.name.endswith(recording.ARCHIVE_SUFFIXES):
            continue
        entry = {"file": path.name}
        try:
            _replay(path, open_client, entry, combats)
        except Unsupported as exc:
            entry.update(status="unsupported", error=str(exc))
        except (ValueError, TypeError, AttributeError, LookupError, EOFError, lzma.LZMAError, zlib.error) as exc:
            entry.update(status="invalid", error=f"{type(exc).__name__}: {exc}")
        except (RuntimeError, OSError) as exc:
            entry.update(status="error", error=str(exc))
        entries.append(entry)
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
