"""Differentially replay recorded combats or single plays against the native worker."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import zlib
from contextlib import contextmanager
from pathlib import Path
from typing import Any

if __package__:
    from . import protocol, recording
else:
    import protocol
    import recording

ROOT = Path(__file__).resolve().parents[2]
Record = dict[str, Any]
SUPPORTED_SCHEMAS = frozenset(("sts2_ideal.full_recorder.v1", "sts2_ideal.recorder.v2"))
PILES = protocol.PILES


def _audit(snapshot: Record, seq: int, previous: Record, events: list) -> None:
    groups = [("run", snapshot["run_state"]["run_rng_set"]["rngs"])]
    groups.extend((f"player:{p['net_id']}", p["player_rng_set"]) for p in snapshot["run_state"]["players"])
    for creature in snapshot["combat_state"]["creatures"]:
        monster = creature.get("monster")
        if monster and monster.get("rng"):
            groups.append((f"monster:{creature['combat_id']}", {monster["entry"]: monster["rng"]}))
    for scope, streams in groups:
        for stream, value in streams.items():
            key = (scope, stream)
            if key in previous and previous[key] != value:
                before, after = previous[key]["counter"], value["counter"]
                events.append({"seq": seq, "stream": stream, "scope": scope, "before": before,
                               "after": after, "source": "snapshot", "counter_delta": after - before})
            previous[key] = value


def _alive_player_ids(snapshot: Record) -> set[int]:
    cs = snapshot["combat_state"]
    alive_creatures = {c["combat_id"] for c in cs["creatures"]
                       if c["side"].lower() == "player" and c["current_hp"] > 0}
    return {int(p["player_net_id"]) for p in cs["players"]
            if p["creature_combat_id"] in alive_creatures}


def _extract(path: Path, combat_index: int, context: Record) -> Record:
    first, last = recording.combat_bounds(path, combat_index)
    steps: list[Record] = []
    checkpoints = context["checkpoints"]
    inputs = context["inputs"]
    previous: dict[Any, Any] = {}
    initial = None
    session = None
    next_step_id = 1
    opening_emitted = False
    in_flight: dict[int, Record] = {}
    paused: dict[int, Record] = {}
    resumed_ids: dict[int, int] = {}
    ready_players: set[int] = set()
    ready_round = 0
    turn_started_round = 0
    pending_turn_step: Record | None = None
    finishing = False
    won = False
    base_run_state: Record | None = None

    def emit(kind: str, fields: Record | None = None) -> Record:
        nonlocal next_step_id
        step = {"stepId": next_step_id, "kind": kind, "observe": False}
        next_step_id += 1
        if fields:
            step.update(fields)
        steps.append(step)
        return step

    def ensure_begin() -> None:
        nonlocal opening_emitted
        if not opening_emitted:
            emit("begin")
            opening_emitted = True

    def mark_observe(step: Record, seq: int, snapshot: Record, outcome: str, label: str) -> None:
        step["observe"] = True
        step["checkpointSeq"] = seq
        checkpoints[seq] = {"label": label, "observed": protocol.observed(snapshot, outcome)}

    for expected, raw in enumerate(recording.recording_range(path, first, last), first):
        row = json.loads(raw)
        seq, kind = row["seq"], row["event_kind"]
        if seq != expected or row.get("schema") not in SUPPORTED_SCHEMAS or row["combat_index"] != combat_index:
            raise ValueError(f"unexpected recorder schema, sequence or combat at seq {seq}")
        payload = row.get("payload") or {}
        snapshot = row.get("state_snapshot")
        if isinstance(snapshot, dict):
            run_state = snapshot.get("run_state")
            if isinstance(run_state, dict):
                mode = run_state.get("run_state_mode")
                if mode in (None, "full"):
                    base_run_state = run_state
                else:
                    snapshot = protocol.normalize_snapshot(snapshot, base_run_state)
        if seq == first:
            if kind != "combat_setup":
                raise ValueError("missing combat_setup")
            session = row["session_id"]
            initial = protocol.initial(snapshot, payload)
        if row["session_id"] != session:
            raise ValueError("session changed mid-combat")
        category = protocol.classify(row)
        if category == "rng":
            context["rng_audit"].append({**payload, "seq": seq, "source": "call",
                                         "action_id": row.get("active_action_id"),
                                         "action_class": row.get("active_action_class")})
            continue
        cs = snapshot.get("combat_state") if snapshot else None
        if cs:
            _audit(snapshot, seq, previous, context["rng_audit"])
        if category == "unknown_action":
            raise ValueError(f"seq {seq}: unsupported action {payload['action']['action_class']}")
        if kind == "action_before_execute":
            action = payload["action"]
            action_id = action["action_id"]
            instance_id = action.get("instance_id")
            if category == "hook":
                resumed_old = resumed_ids.pop(action_id, None)
                if resumed_old is None and instance_id is not None:
                    for old_id, meta in paused.items():
                        if meta.get("instance_id") == instance_id:
                            resumed_old = old_id
                            break
                if resumed_old is not None:
                    paused.pop(resumed_old, None)
                ensure_begin()
                in_flight[action_id] = {"kind": "hook", "class": action["action_class"],
                                        "owner": int(action["owner_id"]), "instance_id": instance_id}
                continue
            if category == "external":
                resumed_old = resumed_ids.pop(action_id, None)
                if resumed_old is None and instance_id is not None:
                    for old_id, meta in paused.items():
                        if meta.get("instance_id") == instance_id:
                            resumed_old = old_id
                            break
                candidate_input = protocol.action_input(action)
                input_key = {k: v for k, v in candidate_input.items() if k != "choices"}
                if resumed_old is None and action.get("state") == "ReadyToResumeExecuting":
                    matches = [old_id for old_id, meta in paused.items() if meta.get("input") == input_key]
                    if len(matches) == 1:
                        resumed_old = matches[0]
                if resumed_old is not None and resumed_old in paused:
                    meta = paused.pop(resumed_old)
                    meta["action_id"] = action_id
                    in_flight[action_id] = meta
                    continue
                ensure_begin()
                pending_turn_step = None
                input_data = candidate_input
                step = emit(input_data["kind"], {k: v for k, v in input_data.items() if k != "choices"})
                inputs.append({"seq": seq, "action_id": action_id,
                               **{k: v for k, v in input_data.items() if k != "choices"}})
                in_flight[action_id] = {"kind": input_data["kind"], "class": action["action_class"],
                                        "owner": input_data["player"], "instance_id": instance_id,
                                        "input": input_key}
                if input_data["kind"] in ("end_turn", "undo_end_turn"):
                    cur_round = cs["round_number"] if cs else turn_started_round
                    if cur_round != ready_round:
                        ready_players.clear()
                        ready_round = cur_round
                    if input_data["kind"] == "end_turn":
                        ready_players.add(input_data["player"])
                    else:
                        ready_players.discard(input_data["player"])
                continue
        elif kind == "action_cancelled":
            action = payload.get("action") or {}
            action_id = action.get("action_id")
            instance_id = action.get("instance_id")
            if action_id is not None:
                in_flight.pop(action_id, None)
                paused.pop(action_id, None)
            if instance_id is not None:
                for bucket in (in_flight, paused):
                    for key, value in list(bucket.items()):
                        if value.get("instance_id") == instance_id:
                            bucket.pop(key, None)
            continue
        elif kind == "action_paused_for_player_choice":
            action = payload.get("action") or {}
            action_id = action.get("action_id")
            if action_id is not None:
                meta = in_flight.pop(action_id, None)
                if meta is None:
                    meta = {"kind": "external" if action.get("action_class") in protocol.ACTIONS else "hook",
                            "class": action.get("action_class"), "owner": action.get("owner_id"),
                            "instance_id": action.get("instance_id")}
                    if action.get("action_class") in protocol.ACTIONS:
                        candidate = protocol.action_input(action)
                        meta["input"] = {k: v for k, v in candidate.items() if k != "choices"}
                meta["instance_id"] = action.get("instance_id", meta.get("instance_id"))
                paused[action_id] = meta
            continue
        elif kind == "action_resumed_in_queue":
            old_id = payload.get("resumed_action_id")
            new_id = payload.get("new_action_id")
            if old_id is not None and new_id is not None:
                resumed_ids[int(new_id)] = int(old_id)
            continue
        elif kind == "player_choice_received":
            ensure_begin()
            choice = protocol.choice_input(payload)
            emit("answer", {"player": choice["player"], "choice": choice["choice"], "result": choice["result"]})
            inputs.append({"seq": seq, "kind": "choice", **choice})
            continue
        elif kind == "combat_won":
            won = True
            continue
        elif kind == "action_after_execute":
            action = payload["action"]
            action_id = action["action_id"]
            meta = in_flight.pop(action_id, None)
            if meta is None:
                instance_id = action.get("instance_id")
                for key, value in list(in_flight.items()):
                    if instance_id is not None and value.get("instance_id") == instance_id:
                        meta = in_flight.pop(key)
                        break
            if meta is None:
                continue
            if cs and (cs.get("is_ending") or not cs.get("is_in_progress")):
                finishing = True
                continue
            if meta.get("kind") == "end_turn":
                alive = _alive_player_ids(snapshot)
                if alive and alive.issubset(ready_players):
                    pending_turn_step = steps[-1] if steps else None
                    continue
            if (cs and not in_flight and not paused and turn_started_round >= cs["round_number"] and steps):
                last = steps[-1]
                if not last.get("observe"):
                    mark_observe(last, seq, snapshot, "ongoing", last["kind"])
            continue
        elif kind == "turn_started":
            if not cs or cs["current_side"] != "Player":
                continue
            round_number = cs["round_number"]
            if not opening_emitted:
                step = emit("begin")
                mark_observe(step, seq, snapshot, "ongoing", "begin")
                opening_emitted = True
                turn_started_round = round_number
                ready_round = round_number
            elif round_number > turn_started_round:
                if pending_turn_step is not None:
                    mark_observe(pending_turn_step, seq, snapshot, "ongoing", pending_turn_step["kind"])
                pending_turn_step = None
                if ready_round < round_number:
                    ready_players.clear()
                    ready_round = round_number
                turn_started_round = round_number
            else:
                turn_started_round = max(turn_started_round, round_number)
            continue
        elif kind == "combat_ended":
            if not cs or not steps:
                raise ValueError(f"seq {seq}: no matching terminal transition")
            outcome = "victory" if won else "defeat"
            if not won and any(c["is_player"] and c["current_hp"] > 0 for c in cs["creatures"]):
                raise ValueError("combat ended without a win or player defeat")
            last_step = steps[-1]
            mark_observe(last_step, seq, snapshot, outcome, last_step["kind"])
            context["complete"] = True
            continue
        if category == "external":
            raise ValueError(f"seq {seq}: unsupported in-combat input {kind}")

    if initial is None or not steps:
        raise ValueError("no complete player-turn checkpoints")
    return {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial, "steps": steps}


def _context(path: Path) -> Record:
    header = json.loads(next(recording.recording_lines(path), b"{}"))
    return {"version_metadata": header.get("version_metadata"), "inputs": [], "rng_audit": [],
            "checkpoints": {}, "complete": False}


def _request(path: Path, combat_index: int, context: Record) -> Record:
    try:
        return _extract(path, combat_index, context)
    except (KeyError, TypeError, IndexError) as exc:
        raise ValueError(f"incomplete recorder fields: {exc}") from exc


def prepare(path: Path, combat_index: int) -> tuple[Record, Record]:
    context = _context(path)
    return _request(path, combat_index, context), context


@contextmanager
def _driver():
    try:
        process = subprocess.Popen(["lake", "exe", "sts2sim", "--worker"], cwd=ROOT,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, encoding="utf-8")
    except OSError as exc:
        raise RuntimeError("cannot start `lake exe sts2sim --worker`; run `lake build sts2sim` first") from exc

    def run(request: Record) -> Record:
        assert process.stdin is not None and process.stdout is not None
        try:
            process.stdin.write(json.dumps(request, ensure_ascii=False, separators=(",", ":")) + "\n")
            process.stdin.flush()
            line = process.stdout.readline()
        except (BrokenPipeError, OSError) as exc:
            raise RuntimeError("Lean replay worker closed unexpectedly") from exc
        if not line:
            stderr = ""
            if process.stderr is not None:
                try:
                    stderr = process.stderr.read().strip()
                except Exception:
                    pass
            raise RuntimeError(f"Lean replay worker unavailable; run `lake build sts2sim` first. {stderr}")
        if not line.startswith("{"):
            raise RuntimeError(f"Lean replay unavailable; build Sts2Sim first. {line.strip()}")
        return json.loads(line)

    try:
        yield run
    finally:
        try:
            if process.stdin is not None:
                process.stdin.close()
        except OSError:
            pass
        try:
            process.wait(timeout=5)
        except Exception:
            process.kill()
            process.wait()
        for stream in (process.stdout, process.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass


def _states(response: Record) -> dict[int, Record]:
    states = {}
    for frame in response.get("frames", []):
        state = frame["state"]
        for stream in state["rng"].values():
            stream.pop("seed", None)
        states[int(frame["seq"])] = state
    return states


def predict(request: Record) -> dict[int, Record]:
    with _driver() as run:
        response = run(request)
    if response.get("error"):
        raise ValueError(response["error"])
    return _states(response)


def differences(observed: Any, predicted: Any, path: str = ""):
    if isinstance(observed, dict) and isinstance(predicted, dict):
        for name in sorted(observed.keys() | predicted.keys()):
            field = f"{path}.{name}" if path else name
            if name in observed and name in predicted:
                yield from differences(observed[name], predicted[name], field)
            else:
                yield {"path": field, "observed": observed.get(name), "predicted": predicted.get(name)}
    elif isinstance(observed, list) and isinstance(predicted, list):
        if len(observed) != len(predicted):
            yield {"path": path + ".length", "observed": len(observed), "predicted": len(predicted)}
        for i, (left, right) in enumerate(zip(observed, predicted)):
            yield from differences(left, right, f"{path}[{i}]")
    elif observed != predicted:
        yield {"path": path, "observed": observed, "predicted": predicted}


def _analyze(path: Path, combat_index: int, run) -> tuple[Record, Record | None]:
    report = {"schema": "sts2.differential.v1", "source_file": path.name, "combat_index": combat_index,
              "version_metadata": None, "inputs": [], "rng_audit": [], "frames": [],
              "first_divergence": None, "status": "unsupported", "error": None}
    context = _context(path)
    for key in ("version_metadata", "inputs", "rng_audit"):
        report[key] = context[key]
    try:
        request = _request(path, combat_index, context)
    except ValueError as exc:
        report["error"] = str(exc)
        return report, None
    response = run(request)
    for seq, predicted in _states(response).items():
        checkpoint = context["checkpoints"].get(seq)
        if checkpoint is None:
            continue
        observed = checkpoint["observed"]
        if observed["outcome"] != "ongoing":
            observed, predicted = protocol.terminal(observed), protocol.terminal(predicted)
        frame = {"seq": seq, "label": checkpoint["label"], "observed": observed, "predicted": predicted,
                 "differences": list(differences(observed, predicted))}
        report["frames"].append(frame)
        if frame["differences"] and report["first_divergence"] is None:
            report["first_divergence"] = frame
    report["error"] = response.get("error")
    if report["first_divergence"]:
        report["status"] = "diverged"
    elif not report["error"]:
        report["status"] = "match" if context["complete"] else "incomplete"
    return report, request


def analyze(path: Path, combat_index: int) -> Record:
    with _driver() as run:
        return _analyze(path, combat_index, run)[0]


def _verify(case: Record, run) -> Record:
    if case["schema"] != "sts2.witness.v1":
        raise ValueError("unsupported witness schema")
    result = run(case["request"])
    if result.get("error"):
        raise ValueError(result["error"])
    predicted = _states(result)[case["seq"]]
    if case["observed"]["outcome"] != "ongoing":
        predicted = protocol.terminal(predicted)
    delta = list(differences(case["observed"], predicted))
    return {"seq": case["seq"], "reproduced": case["difference"] in delta, "differences": delta}


def _witness(path: Path, combat_index: int, run) -> Record:
    report, request = _analyze(path, combat_index, run)
    first = report["first_divergence"]
    if first is None:
        raise ValueError(report["error"] or "no divergent checkpoint")
    steps = request["steps"]
    cutoff = next((i for i, step in enumerate(steps)
                   if step.get("observe") and step.get("checkpointSeq") == first["seq"]), len(steps) - 1)
    steps = [dict(step) for step in steps[:cutoff + 1]]
    case = {"schema": "sts2.witness.v1", "source_file": path.name, "combat_index": combat_index,
            "version_metadata": report["version_metadata"], "seq": first["seq"], "observed": first["observed"],
            "difference": first["differences"][0], "request": {**request, "steps": steps}}
    i = 1
    while i < len(steps) - 1:
        trial = steps[:i] + steps[i + 1:]
        case["request"]["steps"] = trial
        try:
            same = _verify(case, run)["reproduced"]
        except (ValueError, KeyError):
            same = False
        if same:
            steps = trial
            i = 1
        else:
            i += 1
    case["request"]["steps"] = steps
    if not _verify(case, run)["reproduced"]:
        raise ValueError("non-reproducible witness")
    return case


def witness(path: Path, combat_index: int) -> Record:
    """One-deletion-minimal external command sequence for the same first field failure."""
    with _driver() as run:
        return _witness(path, combat_index, run)


def _plays(lines):
    """Pair PlayCardAction before/after events, independent of interleaved enqueue/history lines."""
    pending = {}
    base_run_state: Record | None = None
    for line_no, line in enumerate(lines, 1):
        row = json.loads(line)
        if not isinstance(row, dict) or row.get("schema") not in SUPPORTED_SCHEMAS:
            raise ValueError(f"line {line_no}: expected full_recorder.v1 or recorder.v2")
        snapshot = row.get("state_snapshot")
        if isinstance(snapshot, dict):
            run_state = snapshot.get("run_state")
            if isinstance(run_state, dict) and run_state.get("run_state_mode") in (None, "full"):
                base_run_state = run_state
        kind = row["event_kind"]
        if kind not in ("action_before_execute", "action_after_execute", "action_cancelled",
                        "action_paused_for_player_choice"):
            continue
        action = row["payload"]["action"]
        if not isinstance(action, dict) or action.get("action_class") != "PlayCardAction":
            continue
        key = row["session_id"], row["combat_index"], action.get("action_id")
        if key[2] is None:
            raise ValueError(f"line {line_no}: missing action ID")
        if kind == "action_before_execute":
            if key in pending:
                raise ValueError(f"line {line_no}: duplicate play start")
            pending[key] = (row, base_run_state, False)
        elif kind == "action_paused_for_player_choice":
            if key in pending:
                before_row, before_base, _ = pending[key]
                pending[key] = (before_row, before_base, True)
        elif kind == "action_after_execute" or key in pending:
            before, before_base, paused = pending.pop(key, (None, None, False))
            yield before, before_base, row, base_run_state, paused
    for before, before_base, paused in pending.values():
        yield before, before_base, None, None, paused


def _step_differences(native: Any, lean: Any, path: str = "") -> list[dict]:
    result = []
    if isinstance(native, dict) and isinstance(lean, dict):
        for key in sorted(native.keys() | lean.keys()):
            child = f"{path}.{key}" if path else key
            if key not in native or key not in lean:
                result.append({"field": child, "native": native.get(key), "lean": lean.get(key)})
            else:
                result.extend(_step_differences(native[key], lean[key], child))
    elif isinstance(native, list) and isinstance(lean, list):
        if len(native) != len(lean):
            result.append({"field": f"{path}.length", "native": len(native), "lean": len(lean)})
        for i, (left, right) in enumerate(zip(native, lean)):
            result.extend(_step_differences(left, right, f"{path}[{i}]"))
    elif type(native) is not type(lean) or native != lean:
        result.append({"field": path, "native": native, "lean": lean})
    return result


def run_step_mode(path: Path, limit: int | None) -> tuple[list[Record], int]:
    reports: list[Record] = []
    with _driver() as run:
        count = 0
        for before, before_base, after, after_base, paused in _plays(recording.recording_lines(path)):
            if limit is not None and count >= limit:
                break
            count += 1
            row = before or after
            action = row["payload"]["action"]
            report: Record = {"combat": row["combat_index"], "action": action["action_id"],
                              "seq": row["seq"], "card": action.get("card_model_id")}
            try:
                if before is None or after is None:
                    raise ValueError("missing action boundary")
                end_action = after["payload"]["action"]
                if paused or after["event_kind"] == "action_cancelled" or end_action.get("state") != "Finished":
                    report.update(status="unsupported", reason="interrupted or cancelled action")
                    reports.append(report)
                    continue
                if before["seq"] >= after["seq"] or any(
                        action.get(key) != end_action.get(key)
                        for key in ("owner_id", "combat_card_index", "card_model_id", "target_id")):
                    raise ValueError("inconsistent action boundaries")
                request = protocol.step_request(before, before_base)
                native = protocol.step_observed(after, after_base)
                final = after["state_snapshot"]["combat_state"]
                if (int(final["combat_id"]) != request["state"]["combatId"] or
                        final["players"][0]["player_net_id"] != action["owner_id"]):
                    raise ValueError("post-action combat or player changed")
            except ValueError as exc:
                report.update(status="unsupported", reason=str(exc))
                reports.append(report)
                continue
            except (KeyError, TypeError, IndexError, AttributeError) as exc:
                report.update(status="incomplete", reason=str(exc))
                reports.append(report)
                continue
            response = run(request)
            if "error" in response:
                report.update(status=response.get("status", "unsupported"), reason=response["error"])
                reports.append(report)
                continue
            delta = _step_differences(native, response["prediction"])
            report.update(status="mismatch" if delta else "match")
            if delta:
                report["differences"] = delta
            reports.append(report)
    if any(r["status"] in ("mismatch", "rejected") for r in reports):
        code = 1
    elif any(r["status"] in ("unsupported", "incomplete") for r in reports):
        code = 2
    else:
        code = 0
    return reports, code


def _recording_files(directory: Path) -> list[Path]:
    files = [p for p in directory.iterdir() if p.is_file() and p.name.endswith(recording.ARCHIVE_SUFFIXES)]
    return sorted({p.resolve() for p in files}, key=lambda p: p.name, reverse=True)


def run_batch(directory: Path, max_combats: int, mode: str, limit_steps: int | None) -> tuple[Record, int]:
    files = _recording_files(directory)
    summary: Record = {"schema": "sts2.replay-batch.v1", "directory": str(directory),
                       "files": [], "by_version": {}, "top_errors": {}}
    errors: dict[str, int] = {}
    if mode == "step":
        for path in files:
            reports, _code = run_step_mode(path, limit_steps)
            summary["files"].append({"file": path.name, "step_reports": reports})
        return summary, 0
    with _driver() as run:
        for path in files:
            item: Record = {"file": path.name, "combats": [], "status_counts": {}}
            try:
                index = recording.recording_index(path)
                combats = sorted(int(k) for k in index.combats)
            except Exception as exc:
                item["error"] = str(exc)
                summary["files"].append(item)
                continue
            for combat_index in combats[:max_combats]:
                report, _request_obj = _analyze(path, combat_index, run)
                status = report["status"]
                item["status_counts"][status] = item["status_counts"].get(status, 0) + 1
                version_match = (report.get("version_metadata") or {}).get("version_match")
                group = summary["by_version"].setdefault(str(version_match), {})
                group[status] = group.get(status, 0) + 1
                entry = {"combat_index": combat_index, "status": status}
                if report.get("error"):
                    entry["error"] = report["error"]
                    errors[report["error"]] = errors.get(report["error"], 0) + 1
                if report.get("first_divergence"):
                    first = report["first_divergence"]
                    entry["first_divergence"] = {
                        "seq": first["seq"], "label": first["label"],
                        "differences": first["differences"][:5],
                    }
                item["combats"].append(entry)
            summary["files"].append(item)
    summary["top_errors"] = dict(sorted(errors.items(), key=lambda kv: (-kv[1], kv[0]))[:20])
    return summary, 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, nargs="?")
    parser.add_argument("--combat", type=int, default=1)
    parser.add_argument("--mode", choices=("combat", "step"), default="combat")
    parser.add_argument("--limit", type=int)
    parser.add_argument("--batch", type=Path)
    parser.add_argument("--max-combats-per-file", type=int, default=3)
    parser.add_argument("--out", type=Path, help="new JSON file (default: stdout)")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--witness", action="store_true", help="minimize the first divergence")
    group.add_argument("--verify-witness", action="store_true", help="replay an exported witness without the recording")
    args = parser.parse_args()
    try:
        if args.batch is not None:
            result, code = run_batch(args.batch, args.max_combats_per_file, args.mode, args.limit)
            text = json.dumps(result, ensure_ascii=False, indent=2)
            if args.out:
                with args.out.open("x", encoding="utf-8") as dest:
                    dest.write(text)
                print(f"{args.out}: {code}")
            else:
                print(text)
            return code
        if args.path is None:
            parser.error("path is required unless --batch is used")
        if args.mode == "step":
            reports, code = run_step_mode(args.path, args.limit)
            text = json.dumps(reports, ensure_ascii=False, indent=2)
            if args.out:
                with args.out.open("x", encoding="utf-8") as dest:
                    dest.write(text)
                print(f"{args.out}: {code}")
            else:
                print(text)
            return code
        if args.verify_witness:
            with _driver() as run:
                result = _verify(json.loads(args.path.read_bytes()), run)
            ok = result["reproduced"]
        elif args.witness:
            result = witness(args.path, args.combat)
            ok = True
        else:
            result = analyze(args.path, args.combat)
            ok = result["status"] == "match"
        if args.out:
            with args.out.open("x", encoding="utf-8") as dest:
                json.dump(result, dest, ensure_ascii=False, indent=2)
            print(f"{args.out}: {result.get('status', 'witness')}")
        else:
            print(json.dumps(result, ensure_ascii=False))
        return 0 if ok else 1
    except (ValueError, KeyError, OSError, RuntimeError, EOFError, zlib.error) as exc:
        print(exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
