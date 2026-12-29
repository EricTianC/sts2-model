"""Differentially replay recorded runs, combats or single plays against the native worker."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import select
import subprocess
import sys
import time
import zlib
from contextlib import contextmanager
from decimal import Decimal
from pathlib import Path
from typing import Any

if __package__:
    from . import protocol, recording, run_replay
else:
    import protocol
    import recording
    import run_replay

ROOT = Path(__file__).resolve().parents[2]
Record = dict[str, Any]
SUPPORTED_SCHEMAS = frozenset(("sts2_ideal.full_recorder.v1", "sts2_ideal.recorder.v2"))
PILES = protocol.PILES
REPLAY_INPUT_SCHEMA = "sts2.replay-input.v4"
STEP_INPUT_SCHEMA = protocol.STEP_INPUT_SCHEMA
DIFFERENTIAL_SCHEMA = "sts2.differential.v2"
WITNESS_SCHEMA = "sts2.witness.v2"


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


def _extract(path: Path, combat_index: int, context: Record, *, steps_only=False) -> Record:
    first, last = recording.combat_bounds(path, combat_index)
    steps: list[Record] = []
    checkpoints = context["checkpoints"]
    inputs = context["inputs"]
    previous: dict[Any, Any] = {}
    initial = None
    session = None
    next_step_id = 1
    opening_emitted = False
    opening_victory = protocol.OpeningVictory()
    in_flight: dict[int, Record] = {}
    paused: dict[int, Record] = {}
    resumed_ids: dict[int, int] = {}
    queued_answers: dict[tuple[int, int], Record] = {}
    ready_players: set[int] = set()
    ready_round = 0
    turn_started_round = 0
    turn_start_checkpoint = None
    pending_turn_step: Record | None = None
    awaiting_ready = False
    # Hook choice IDs are local to a chooser. An automatic pick has a
    # reservation and queue resume but no player_choice_received event.
    auto_phase_slots: dict[int, int] = {}
    enemy_turn = False
    flush_queued = False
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
        checkpoints[seq] = {"label": label, "observed": protocol.observed(snapshot, outcome)}
        if not step["observe"]:
            step["observe"] = True
            step["checkpointSeq"] = seq
            return
        # The worker projects TurnStarted before a forced end. Other actions
        # expose a single boundary, not an independent post-cleanup state.
        prior = step["checkpointSeq"]
        if outcome != "ongoing" and prior == turn_start_checkpoint:
            step["afterTurnSeq"] = seq
        else:
            context["checkpoint_issues"].append(
                f"cannot observe seq {seq} after {step['kind']} checkpoint seq {prior} on the same step")

    for expected, raw in enumerate(recording.recording_range(path, first, last), first):
        row = json.loads(raw, parse_float=Decimal)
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
            if not steps_only:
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
        if not steps:
            opening_victory.observe(row)
        if cs:
            enemy_turn = cs["current_side"] == "Enemy"
            _audit(snapshot, seq, previous, context["rng_audit"])
        # Older recordings can go straight from the last ready player to
        # the next side/round, without recording the ready action itself.
        if awaiting_ready and (kind == "about_to_switch_to_enemy_turn" or
                               (cs and (enemy_turn or cs["round_number"] > ready_round))):
            pending_turn_step = emit("advance_turn")
            awaiting_ready = False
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
                    suspended = paused.pop(resumed_old, None)
                    if suspended is not None:
                        player = int(action["owner_id"])
                        slot = suspended.get("auto_slot")
                        if slot is not None:
                            emit("resume_auto", {"player": player, "choice": slot})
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
                    reservation = meta.pop("reservation", None)
                    if reservation in queued_answers:
                        meta["step"] = emit("answer", queued_answers.pop(reservation))
                    in_flight[action_id] = meta
                    continue
                ensure_begin()
                pending_turn_step = None
                step = emit(input_key["kind"], input_key)
                if step["kind"] == "play_card":
                    step["queued"] = True
                inputs.append({"seq": seq, "action_id": action_id, **input_key})
                in_flight[action_id] = {"kind": step["kind"], "class": action["action_class"],
                                        "owner": step["player"], "instance_id": instance_id,
                                        "input": input_key, "step": step}
                if step["kind"] in ("end_turn", "undo_end_turn"):
                    cur_round = cs["round_number"] if cs else turn_started_round
                    if cur_round != ready_round:
                        ready_players.clear()
                        ready_round = cur_round
                    if step["kind"] == "end_turn":
                        ready_players.add(step["player"])
                    else:
                        ready_players.discard(step["player"])
                continue
        elif kind == "player_choice_reserved":
            player = int(payload["player_net_id"])
            meta = in_flight.get(row.get("active_action_id"))
            if meta and meta["kind"] in ("play_card", "use_potion"):
                meta["reservation"] = (player, payload["choice_id"])
            elif cs and any(p["phase"] in ("AutoPrePlay", "AutoPostPlay") for p in cs["players"]):
                auto_phase_slots[player] = payload["choice_id"]
            continue
        elif kind == "about_to_switch_to_enemy_turn" and flush_queued:
            # AutoPrePlay can end a turn without an external action returning.
            if in_flight or paused:
                raise ValueError(f"seq {seq}: turn switch with unfinished actions")
            if pending_turn_step is None:
                pending_turn_step = emit("advance_turn")
            flush_queued = False
            continue
        elif kind == "player_unended_turn":
            # CardSelectCmd.UndoEndTurnIfNecessary can revoke readiness
            # inside EndPlayerTurnAction before the hook starts executing.
            ready_players.discard(int(payload["player_net_id"]))
            awaiting_ready = False
            continue
        elif kind == "action_enqueued" and (payload.get("action") or {}).get("action_class") == "ReadyToBeginEnemyTurnAction":
            # BeforeFlush has finished. The triggering action can be a card,
            # not just EndPlayerTurnAction. Never inject a player input for it.
            if awaiting_ready and not in_flight and not paused:
                if cs and not steps[-1]["observe"]:
                    mark_observe(steps[-1], seq, snapshot, "ongoing", "before_flush")
                pending_turn_step = emit("advance_turn")
                awaiting_ready = False
            else:
                flush_queued = True
            continue
        elif kind == "action_cancelled":
            action = payload.get("action") or {}
            action_id = action.get("action_id")
            instance_id = action.get("instance_id")
            # A queued card rechecks CanPlay during execution (PlayCardAction.cs:85–89).
            # Compare the resulting state, without telling the simulator whether it succeeded.
            executing = in_flight.get(action_id)
            if (executing and executing["kind"] == "play_card" and executing["instance_id"] == instance_id
                    and cs and not executing["step"]["observe"]):
                mark_observe(executing["step"], seq, snapshot, "ongoing", "cancelled_play")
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
                if meta["kind"] == "hook":
                    meta["auto_slot"] = auto_phase_slots.pop(int(meta["owner"]), None)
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
            if auto_phase_slots.get(choice["player"]) == choice["choice"]:
                del auto_phase_slots[choice["player"]]
            for meta in paused.values():
                if meta.get("auto_slot") == choice["choice"] and int(meta["owner"]) == choice["player"]:
                    del meta["auto_slot"]
            # CardSelectCmd.cs:668–705. A real answer arrives while the
            # action is paused. It takes effect at queue execution, not at
            # receipt; an automatic pick reserves a slot but sends nothing.
            key = (choice["player"], choice["choice"])
            waiting = next((m for m in paused.values() if m.get("reservation") == key), None)
            if waiting is not None:
                if key in queued_answers:
                    raise ValueError(f"seq {seq}: duplicate choice {key}")
                if cs and not in_flight and waiting["step"] is steps[-1]:
                    mark_observe(steps[-1], seq, snapshot, "ongoing", "before_choice")
                queued_answers[key] = choice
            elif pending_turn_step is not None and enemy_turn and not paused:
                # A BlockingPlayerChoiceContext completes inside the enemy move.
                pending_turn_step.setdefault("choices", []).append(choice)
            else:
                emit("answer", choice)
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
                continue
            if flush_queued and not in_flight and not paused:
                if cs and steps and not steps[-1]["observe"]:
                    mark_observe(steps[-1], seq, snapshot, "ongoing", "before_flush")
                pending_turn_step = emit("advance_turn")
                awaiting_ready = False
                flush_queued = False
                continue
            if meta.get("kind") == "end_turn":
                alive = _alive_player_ids(snapshot)
                post_play = cs and any(p["phase"] == "AutoPostPlay" for p in cs["players"])
                if alive and alive.issubset(ready_players) and not post_play and not paused:
                    # CombatManager.cs:1565–1569,1693–1737. Ethereal and
                    # other phase-one effects can finish asynchronously, or
                    # end combat before the ready action is ever enqueued.
                    awaiting_ready = True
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
                turn_start_checkpoint = seq
                opening_emitted = True
                turn_started_round = round_number
                ready_round = round_number
            elif round_number > turn_started_round:
                if pending_turn_step is not None:
                    mark_observe(pending_turn_step, seq, snapshot, "ongoing", pending_turn_step["kind"])
                    turn_start_checkpoint = seq
                pending_turn_step = None
                if ready_round < round_number:
                    ready_players.clear()
                    ready_round = round_number
                turn_started_round = round_number
            else:
                turn_started_round = max(turn_started_round, round_number)
            continue
        elif kind == "combat_ended":
            if not steps and opening_victory.complete:
                ensure_begin()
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

    if queued_answers:
        raise ValueError(f"choice {next(iter(queued_answers))} never resumed")
    if session is None or not steps or not any(step.get("observe") for step in steps):
        raise ValueError("no complete player-turn checkpoints")
    if steps_only:
        return {"steps": steps}
    return {"schema": REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial, "steps": steps}


def _context(path: Path) -> Record:
    header = json.loads(next(recording.recording_lines(path), b"{}"))
    return {"version_metadata": header.get("version_metadata"), "inputs": [], "rng_audit": [],
            "checkpoints": {}, "checkpoint_issues": [], "complete": False}


def _request(path: Path, combat_index: int, context: Record) -> Record:
    try:
        return _extract(path, combat_index, context)
    except (KeyError, TypeError, IndexError) as exc:
        raise ValueError(f"incomplete recorder fields: {exc}") from exc


def prepare(path: Path, combat_index: int) -> tuple[Record, Record]:
    context = _context(path)
    request = _request(path, combat_index, context)
    if context["checkpoint_issues"]:
        raise ValueError("; ".join(context["checkpoint_issues"]))
    return request, context


def _worker_executable() -> Path:
    return Path(ROOT) / ".lake" / "build" / "bin" / "sts2sim"


def _file_sha256(path: Path, label: str) -> str:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError as exc:
        raise RuntimeError(f"{label} unavailable at {path}: {exc}") from exc


def verifier_identity() -> Record:
    """Hashes of the native executable and verifier sources plus the wire/report schemas."""
    executable = _worker_executable()
    if not executable.is_file():
        raise RuntimeError(f"prebuilt Lean replay worker unavailable at {executable}; run `lake build sts2sim` first")
    protocol_file = getattr(protocol, "__file__", None)
    if not protocol_file:
        raise RuntimeError("protocol.py unavailable for verifier identity")
    return {
        "schema": "sts2.verifier-identity.v1",
        "executable": str(executable.resolve()),
        "executable_sha256": _file_sha256(executable, "Lean replay worker"),
        "protocol_sha256": _file_sha256(Path(protocol_file).resolve(), "protocol.py"),
        "differential_sha256": _file_sha256(Path(__file__).resolve(), "differential.py"),
        "replay_input_schema": REPLAY_INPUT_SCHEMA,
        "step_input_schema": STEP_INPUT_SCHEMA,
        "differential_schema": DIFFERENTIAL_SCHEMA,
        "witness_schema": WITNESS_SCHEMA,
    }


def _terminate(process: subprocess.Popen) -> None:
    try:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=2)
    except Exception:
        pass


def _stderr_text(process: subprocess.Popen, wait: float = 0.2) -> str:
    if process.stderr is None:
        return ""
    fd = process.stderr.fileno()
    chunks: list[bytes] = []
    deadline = time.monotonic() + wait
    try:
        while True:
            remaining = max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([fd], [], [], remaining)
            if not ready:
                break
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
            if time.monotonic() >= deadline:
                break
    except (BlockingIOError, OSError):
        pass
    return b"".join(chunks).decode("utf-8", errors="replace").strip()


@contextmanager
def _driver(timeout_sec: float | None = 30.0):
    """Persistent prebuilt `sts2sim --worker` process with bounded pipe reads/writes."""
    executable = _worker_executable()
    if not executable.is_file():
        raise RuntimeError(f"prebuilt Lean replay worker unavailable at {executable}; run `lake build sts2sim` first")
    try:
        process = subprocess.Popen([str(executable), "--worker"], cwd=ROOT,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, bufsize=0)
    except OSError as exc:
        raise RuntimeError(f"cannot start prebuilt Lean replay worker at {executable}; run `lake build sts2sim` first") from exc
    for stream in (process.stdin, process.stdout, process.stderr):
        if stream is not None:
            try:
                os.set_blocking(stream.fileno(), False)
            except OSError:
                pass
    stdout_buffer = bytearray()

    def remaining(deadline: float | None, operation: str) -> float | None:
        if deadline is None:
            return None
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while {operation}")
        return left

    def write_line(data: bytes, deadline: float | None) -> None:
        assert process.stdin is not None
        fd = process.stdin.fileno()
        view = memoryview(data)
        while view:
            left = remaining(deadline, "writing request")
            _, writable, _ = select.select([], [fd], [], left)
            if not writable:
                raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while writing request")
            try:
                written = os.write(fd, view)
            except BlockingIOError:
                continue
            except (BrokenPipeError, OSError) as exc:
                raise RuntimeError("Lean replay worker closed unexpectedly") from exc
            if written <= 0:
                raise RuntimeError("Lean replay worker closed unexpectedly")
            view = view[written:]

    def read_line(deadline: float | None) -> bytes | None:
        assert process.stdout is not None
        fd = process.stdout.fileno()
        while True:
            newline = stdout_buffer.find(b"\n")
            if newline != -1:
                line = bytes(stdout_buffer[:newline])
                del stdout_buffer[:newline + 1]
                return line
            left = remaining(deadline, "reading response")
            readable, _, _ = select.select([fd], [], [], left)
            if not readable:
                raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while reading response")
            try:
                chunk = os.read(fd, 65536)
            except BlockingIOError:
                continue
            except OSError as exc:
                raise RuntimeError("Lean replay worker closed unexpectedly") from exc
            if not chunk:
                return None
            stdout_buffer.extend(chunk)

    def run(request: Record) -> Record:
        payload = (json.dumps(request, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        deadline = None if timeout_sec is None else time.monotonic() + timeout_sec
        try:
            write_line(payload, deadline)
            raw = read_line(deadline)
        except TimeoutError:
            _terminate(process)
            raise
        except RuntimeError:
            _terminate(process)
            raise
        if raw is None:
            stderr = _stderr_text(process)
            _terminate(process)
            raise RuntimeError(f"Lean replay worker unavailable; run `lake build sts2sim` first. {stderr}".strip())
        line = raw.decode("utf-8", errors="replace").strip()
        if not line.startswith("{"):
            raise RuntimeError(f"Lean replay unavailable; build Sts2Sim first. {line}")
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
            _terminate(process)
        for stream in (process.stdout, process.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass


def _states(response: Record) -> dict[int, Record]:
    states = {}
    for index, frame in enumerate(response.get("frames", [])):
        seq, state, issue = _frame_payload(frame, index)
        if issue is not None:
            raise ValueError(issue)
        if seq in states:
            raise ValueError(f"duplicate checkpoint seq {seq} at frame {index}")
        states[seq] = state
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
    elif type(observed) is not type(predicted) or observed != predicted:
        yield {"path": path, "observed": observed, "predicted": predicted}


def _run_combat_steps(path: Path, number: int, *, interrupted=False) -> tuple[list[Record], dict[int, Record]]:
    context = {"inputs": [], "rng_audit": [], "checkpoints": {}, "checkpoint_issues": [], "complete": False}
    steps = _extract(path, number, context, steps_only=True)["steps"]
    expected = [seq for step in steps for seq in _checkpoint_seqs(step)]
    if context["checkpoint_issues"]:
        raise ValueError("; ".join(context["checkpoint_issues"]))
    if context["complete"] == interrupted or expected != list(context["checkpoints"]):
        raise ValueError(f"combat {number}: incomplete checkpoint sequence")
    return steps, context["checkpoints"]


def _frame_payload(raw_frame: Any, index: int, *, room=False) -> tuple[int | None, Record | None, str | None]:
    if not isinstance(raw_frame, dict):
        return None, None, f"malformed frame {index}: expected an object"
    if "seq" not in raw_frame:
        return None, None, f"malformed frame {index}: missing seq"
    seq = raw_frame["seq"]
    if isinstance(seq, bool) or not isinstance(seq, int):
        return None, None, f"malformed frame {index}: seq must be an integer"
    if "state" not in raw_frame:
        return seq, None, f"malformed checkpoint seq {seq}: missing state"
    state = raw_frame["state"]
    if not isinstance(state, dict):
        return seq, None, f"malformed checkpoint seq {seq}: state must be an object"
    if room:
        return seq, state, None
    missing = [key for key in ("outcome", "round_number", "current_side", "rng", "creatures", "players")
               if key not in state]
    if missing:
        return seq, None, f"malformed checkpoint seq {seq}: missing state field(s) {', '.join(missing)}"
    if not isinstance(state["rng"], dict) or not isinstance(state["creatures"], dict) or not isinstance(state["players"], dict):
        return seq, None, f"malformed checkpoint seq {seq}: rng, creatures and players must be objects"
    for name, stream in state["rng"].items():
        if not isinstance(stream, dict):
            return seq, None, f"malformed checkpoint seq {seq}: rng stream {name} must be an object"
    return seq, state, None


def _compare_frame(checkpoint: Record, predicted: Record) -> list[dict]:
    observed = checkpoint["observed"]
    if checkpoint.get("room"):
        return list(differences(observed, predicted))
    if not isinstance(observed, dict) or "outcome" not in observed:
        raise ValueError("observed checkpoint is malformed")
    if observed["outcome"] != "ongoing":
        observed, predicted = protocol.terminal(observed), protocol.terminal(predicted)
    return list(differences(observed, predicted))


def _checkpoint_seqs(step: Record):
    if step.get("observe"):
        yield step.get("checkpointSeq", step.get("stepId"))
        if "afterTurnSeq" in step:
            yield step["afterTurnSeq"]


def _analyze(path: Path, combat_index: int | None, run, *, resume: Path | None = None) -> tuple[Record, Record | None]:
    report = {"schema": DIFFERENTIAL_SCHEMA, "source_file": path.name, "combat_index": combat_index,
              "version_metadata": None, "inputs": [], "rng_audit": [], "frames": [],
              "first_divergence": None, "status": "unsupported", "error": None, "checkpoint_issues": []}
    context = _context(path)
    report["version_metadata"] = context["version_metadata"]
    try:
        if combat_index is None:
            report["schema"] = "sts2.run-differential.v1"
            request, checkpoints = run_replay.prepare(path, _run_combat_steps, resume)
            if resume:
                restart, = [r["restart"] for r in request["rooms"] if "restart" in r]
                report["continuation"] = {"file": resume.name, "seq_offset": restart["loadSeq"] - 1,
                                          "interrupted_setup": restart["seq"]}
            expected = list(checkpoints)
            if expected != sorted(expected):
                raise ValueError("non-monotonic run checkpoints")
            context.update(checkpoints=checkpoints, complete=True, inputs=request)
            report["combats"] = sum("steps" in room for room in request["rooms"])
            report["attempts"] = report["combats"] + sum("restart" in room for room in request["rooms"])
        else:
            request = _request(path, combat_index, context)
            expected = [seq for step in request["steps"] for seq in _checkpoint_seqs(step)]
    except (ValueError, KeyError, TypeError, IndexError) as exc:
        report["error"] = str(exc)
        return report, None
    report["inputs"] = context["inputs"]
    report["rng_audit"] = context["rng_audit"]
    response = run(request)
    issues: list[str] = context["checkpoint_issues"]
    report["checkpoint_issues"] = issues
    for seq in expected:
        if type(seq) is not int:
            issues.append(f"malformed expected checkpoint seq {seq!r}")
            break
    worker_error = response.get("error") if isinstance(response, dict) else None
    has_worker_error = bool(worker_error)
    if not expected:
        issues.append("no expected checkpoints")
    raw_frames: Any = []
    if not isinstance(response, dict):
        issues.append("worker response must be a JSON object")
    elif "frames" not in response:
        if not has_worker_error:
            issues.append("worker response missing frames")
    elif not isinstance(response["frames"], list):
        issues.append("worker frames must be an array")
    else:
        raw_frames = response["frames"]
    seen: set[int] = set()
    expected_index = 0
    for index, raw_frame in enumerate(raw_frames):
        room = expected_index < len(expected) and context["checkpoints"].get(expected[expected_index], {}).get("room")
        seq, predicted, issue = _frame_payload(raw_frame, index, room=room)
        if issue is not None:
            issues.append(issue)
            break
        assert seq is not None and predicted is not None
        if seq in seen:
            issues.append(f"duplicate checkpoint seq {seq} at frame {index}")
            break
        seen.add(seq)
        if expected_index >= len(expected):
            issues.append(f"extra checkpoint seq {seq} at frame {index}")
            break
        expected_seq = expected[expected_index]
        if seq != expected_seq:
            if seq in expected:
                issues.append(f"checkpoint order mismatch at frame {index}: expected seq {expected_seq}, got seq {seq}")
            else:
                issues.append(f"unexpected checkpoint seq {seq} at frame {index}; expected seq {expected_seq}")
            break
        checkpoint = context["checkpoints"].get(expected_seq)
        if checkpoint is None:
            issues.append(f"missing observed checkpoint state for seq {expected_seq}")
            break
        try:
            frame_differences = _compare_frame(checkpoint, predicted)
        except (KeyError, TypeError, AttributeError, ValueError) as exc:
            issues.append(f"malformed checkpoint seq {seq}: {exc}")
            break
        frame = {"seq": seq, "label": checkpoint["label"], "observed": checkpoint["observed"],
                 "predicted": predicted, "differences": frame_differences}
        if resume:
            continuation = report["continuation"]
            resumed = seq > continuation["seq_offset"]
            frame["source_file"] = continuation["file"] if resumed else path.name
            frame["source_seq"] = seq - continuation["seq_offset"] if resumed else seq
        report["frames"].append(frame)
        if frame_differences and report["first_divergence"] is None:
            report["first_divergence"] = frame
        expected_index += 1
    if expected_index < len(expected) and (
            not has_worker_error or (combat_index is not None and expected[expected_index] == request["steps"][-1].get("afterTurnSeq"))):
        missing = expected[expected_index:]
        more = f" (+{len(missing) - 1} more)" if len(missing) > 1 else ""
        issues.append(f"missing checkpoint seq {missing[0]}{more}")
    if has_worker_error:
        report["error"] = worker_error
    elif issues:
        report["error"] = "; ".join(issues)
    if report["first_divergence"] or issues:
        report["status"] = "diverged"
    elif not report["error"]:
        report["status"] = "match" if context["complete"] else "incomplete"
    return report, request


def analyze(path: Path, combat_index: int) -> Record:
    with _driver() as run:
        return _analyze(path, combat_index, run)[0]


def analyze_run(path: Path, *, resume: Path | None = None) -> Record:
    with _driver() as run:
        return _analyze(path, None, run, resume=resume)[0]


def _verify(case: Record, run) -> Record:
    if case["schema"] != WITNESS_SCHEMA:
        raise ValueError("unsupported witness schema")
    result = run(case["request"])
    if result.get("error"):
        raise ValueError(result["error"])
    if type(case["seq"]) is not int:
        raise ValueError("witness seq must be an integer")
    predicted = _states(result)[case["seq"]]
    delta = _compare_frame(case, predicted)
    # Python's dict equality also conflates true/false with 1/0 in saved deltas.
    target = case["difference"]
    reproduced = any(field["path"] == target["path"] and next(differences(target, field), None) is None
                     for field in delta)
    return {"seq": case["seq"], "reproduced": reproduced, "differences": delta}


def _witness(path: Path, combat_index: int, run) -> Record:
    report, request = _analyze(path, combat_index, run)
    first = report["first_divergence"]
    if first is None:
        raise ValueError(report["error"] or "no divergent checkpoint")
    steps = request["steps"]
    cutoff = next(i for i, step in enumerate(steps) if first["seq"] in _checkpoint_seqs(step))
    steps = [dict(step) for step in steps[:cutoff + 1]]
    if steps[-1].get("checkpointSeq") == first["seq"]:
        steps[-1].pop("afterTurnSeq", None)
    case = {"schema": WITNESS_SCHEMA, "source_file": path.name, "combat_index": combat_index,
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
        row = json.loads(line, parse_float=Decimal)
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
                if request.get("schema") != STEP_INPUT_SCHEMA:
                    raise ValueError("unsupported step input schema")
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
            if response.get("error"):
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
    parser.add_argument("--combat", type=int)
    parser.add_argument("--mode", choices=("combat", "step", "run"), default="combat")
    parser.add_argument("--resume", type=Path, help="continuation after quitting mid-combat (--mode run)")
    parser.add_argument("--limit", type=int)
    parser.add_argument("--batch", type=Path)
    parser.add_argument("--max-combats-per-file", type=int, default=3)
    parser.add_argument("--out", type=Path, help="new JSON file (default: stdout)")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--witness", action="store_true", help="minimize the first divergence")
    group.add_argument("--verify-witness", action="store_true", help="replay an exported witness without the recording")
    args = parser.parse_args()
    if args.resume and args.mode != "run":
        parser.error("--resume requires --mode run")
    if args.mode == "run" and (args.batch or args.combat is not None or args.witness or args.verify_witness
                               or args.limit is not None):
        parser.error("--mode run does not take combat filters, batches or witness flags")
    if args.combat is None:
        args.combat = 1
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
        if args.mode == "run":
            result = analyze_run(args.path, resume=args.resume)
            ok = result["status"] == "match"
        elif args.verify_witness:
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
