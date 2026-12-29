"""Harness-agnostic adapter and Phase B verification CLI for Sts2HeadlessOracle."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import select
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, oracle_audit, protocol, recording
else:
    import differential
    import oracle_audit
    import protocol
    import recording

ROOT = Path(__file__).resolve().parents[2]
ORACLE_PROJECT = ROOT / "tools" / "Sts2HeadlessOracle" / "Sts2HeadlessOracle.csproj"
ALL_CHARACTERS = ("IRONCLAD", "SILENT", "DEFECT", "NECROBINDER", "REGENT", "FOOL")
Record = dict[str, Any]


class HeadlessOracleError(RuntimeError):
    """Raised when Sts2HeadlessOracle returns ok=false or terminates unexpectedly."""


class HeadlessOracleTimeoutError(HeadlessOracleError):
    """Raised when Sts2HeadlessOracle does not respond within the configured deadline."""


class HeadlessOracleClient:
    """Persistent JSON-lines client for tools/Sts2HeadlessOracle --worker."""

    def __init__(
        self,
        data_dir: str | None = None,
        stderr_path: Path | None = None,
        default_timeout_sec: float | None = 30.0,
    ) -> None:
        self._data_dir = data_dir
        self._stderr_path = stderr_path
        self._default_timeout_sec = default_timeout_sec
        self._stderr_file: Any = None
        self._proc: subprocess.Popen[bytes] | None = None
        self._stdout_buf = bytearray()
        self._req_seq = 0

    def __enter__(self) -> HeadlessOracleClient:
        cmd = ["dotnet", "run", "--no-build", "--project", str(ORACLE_PROJECT), "--"]
        if self._data_dir:
            cmd.extend(["--data-dir", self._data_dir])
        cmd.append("--worker")
        if self._stderr_path is not None:
            self._stderr_path.parent.mkdir(parents=True, exist_ok=True)
            self._stderr_file = open(self._stderr_path, "w", encoding="utf-8")
            stderr_target: Any = self._stderr_file
        else:
            stderr_target = subprocess.DEVNULL
        self._stdout_buf.clear()
        self._proc = subprocess.Popen(
            cmd,
            cwd=str(ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=stderr_target,
            bufsize=0,
        )
        return self

    def _force_kill(self) -> None:
        if self._proc is None:
            return
        try:
            if self._proc.poll() is None:
                self._proc.kill()
                self._proc.wait(timeout=3)
        except Exception:
            pass

    def __exit__(self, *_: Any) -> None:
        try:
            if self._proc is not None and self._proc.poll() is None:
                try:
                    self._call({"cmd": "close"}, timeout_sec=3.0)
                except Exception:
                    pass
                try:
                    self._proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self._force_kill()
        finally:
            if self._proc is not None:
                for stream in (self._proc.stdin, self._proc.stdout):
                    if stream is not None:
                        try:
                            stream.close()
                        except Exception:
                            pass
            if self._stderr_file is not None:
                self._stderr_file.close()
                self._stderr_file = None
            self._stdout_buf.clear()
            self._proc = None

    def _readline_with_timeout(self, timeout_sec: float | None, cmd_name: str) -> bytes:
        assert self._proc is not None and self._proc.stdout is not None
        fd = self._proc.stdout.fileno()
        deadline = (time.monotonic() + timeout_sec) if timeout_sec is not None else None

        while True:
            nl = self._stdout_buf.find(b"\n")
            if nl != -1:
                line = bytes(self._stdout_buf[: nl + 1])
                del self._stdout_buf[: nl + 1]
                return line

            remaining: float | None = None
            if deadline is not None:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    self._force_kill()
                    raise HeadlessOracleTimeoutError(
                        f"HeadlessOracle worker timed out after {timeout_sec:.1f}s on cmd={cmd_name}"
                    )

            ready, _, _ = select.select([fd], [], [], remaining)
            if not ready:
                self._force_kill()
                raise HeadlessOracleTimeoutError(
                    f"HeadlessOracle worker timed out after {timeout_sec:.1f}s on cmd={cmd_name}"
                )

            chunk = os.read(fd, 65536)
            if not chunk:
                tail = bytes(self._stdout_buf)
                self._stdout_buf.clear()
                return tail
            self._stdout_buf.extend(chunk)

    def _call(self, payload: Record, timeout_sec: float | None = None) -> Record:
        if self._proc is None or self._proc.stdin is None or self._proc.stdout is None:
            raise HeadlessOracleError("HeadlessOracleClient is not open.")
        self._req_seq += 1
        req = {"id": str(self._req_seq), **payload}
        raw_req = (json.dumps(req, ensure_ascii=False) + "\n").encode("utf-8")
        try:
            self._proc.stdin.write(raw_req)
            self._proc.stdin.flush()
        except BrokenPipeError as exc:
            code = self._proc.poll()
            raise HeadlessOracleError(f"HeadlessOracle worker pipe closed (code={code}).") from exc

        eff_timeout = self._default_timeout_sec if timeout_sec is None else timeout_sec
        line_bytes = self._readline_with_timeout(eff_timeout, str(payload.get("cmd") or "?"))
        if not line_bytes:
            code = self._proc.poll()
            raise HeadlessOracleError(f"HeadlessOracle worker exited unexpectedly (code={code}).")
        resp = json.loads(line_bytes.decode("utf-8"))
        if not resp.get("ok"):
            raise HeadlessOracleError(f"{resp.get('error_type')}: {resp.get('error')}")
        return resp

    def describe_capabilities(self, *, timeout_sec: float | None = None) -> Record:
        return self._call({"cmd": "describe_capabilities"}, timeout_sec=timeout_sec)["capabilities"]

    def reset(self, *, timeout_sec: float | None = None, **kwargs: Any) -> Record:
        return self._call({"cmd": "reset", **kwargs}, timeout_sec=timeout_sec)

    def observe(self, *, timeout_sec: float | None = None) -> Record:
        return self._call({"cmd": "observe"}, timeout_sec=timeout_sec)["observation"]

    def legal_actions(self, *, timeout_sec: float | None = None) -> list[Record]:
        return self._call({"cmd": "legal_actions"}, timeout_sec=timeout_sec)["legal_actions"]["actions"]

    def step(self, kind: str, *, timeout_sec: float | None = None, **kwargs: Any) -> Record:
        return self._call({"cmd": "step", "kind": kind, **kwargs}, timeout_sec=timeout_sec)

    def export_trace(
        self,
        path: Path | None = None,
        fmt: str = "sts2rec",
        inline: bool = False,
        *,
        timeout_sec: float | None = None,
    ) -> Record:
        req: Record = {"cmd": "export_trace", "format": fmt, "inline": inline}
        if path is not None:
            req["path"] = str(path)
        return self._call(req, timeout_sec=timeout_sec)

    def invoke_probe(self, input_line: str, *, timeout_sec: float | None = None) -> Record:
        return self._call({"cmd": "invoke_probe", "input": input_line}, timeout_sec=timeout_sec)


def _deterministic_policy_step(client: HeadlessOracleClient, res: Record, prefer_entries: tuple[str, ...] = ()) -> tuple[Record, str]:
    """Advance one deterministic step using legal_actions()."""
    acts = res["legal_actions"]["actions"]
    choices = [a for a in acts if a["kind"] == "answer_choice"]
    if choices:
        c = choices[0]["choice"]
        count = min(c["min_select"], len(c["options"]))
        if c["is_combat_pile_choice"]:
            ccis = [c["options"][i]["combat_card_index"] for i in range(count)]
            return client.step("answer_choice", combat_card_indices=ccis), f"answer_choice:{ccis}"
        return client.step("answer_choice", option_indices=list(range(count))), f"answer_choice:0..{count}"

    plays = [a for a in acts if a["kind"] == "play_card"]
    if plays:
        pick = None
        for entry_name in prefer_entries:
            pick = next((p for p in plays if p["entry"] == entry_name), None)
            if pick is not None:
                break
        if pick is None:
            pick = plays[0]
        kwargs: Record = {"combat_card_index": pick["combat_card_index"]}
        if pick["valid_targets"]:
            kwargs["target_id"] = pick["valid_targets"][0]
        return client.step("play_card", **kwargs), f"play_card:{pick['entry']}@{pick['combat_card_index']}"

    end_turns = [a for a in acts if a["kind"] == "end_turn"]
    if end_turns:
        return client.step("end_turn"), "end_turn"

    ev_opts = [a for a in acts if a["kind"] == "choose_event_option"]
    if ev_opts:
        proceed = [a for a in ev_opts if a.get("is_proceed")]
        pick = proceed[0] if proceed else ev_opts[0]
        return client.step("choose_event_option", index=pick["index"]), f"event:{pick['index']}"

    map_opts = [a for a in acts if a["kind"] == "select_map_node"]
    if map_opts:
        m = map_opts[0]
        return client.step("select_map_node", col=m["col"], row=m["row"]), f"map:{m['col']},{m['row']}"

    raise HeadlessOracleError(f"No selectable deterministic action from legal_actions={acts}")


def _canonical_digest(snapshot: Record, *, strip_process_combat_id: bool = False) -> str:
    payload = snapshot
    if strip_process_combat_id and isinstance(snapshot.get("combat_state"), dict):
        payload = {
            **snapshot,
            "combat_state": {k: v for k, v in snapshot["combat_state"].items() if k != "combat_id"},
        }
    return hashlib.sha256(
        json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
    ).hexdigest()


def enter_first_combat(res: Record, advance: Callable[[Record], Record]) -> tuple[Record, int]:
    """Resolve navigation and pickup choices without spending the combat script or its step budget."""
    moves = choices = 0
    while True:
        obs = res["observation"]
        if obs["in_combat"] or obs.get("combat_ended"):
            return res, moves + choices
        if obs["pending_choice"] is not None:
            if choices == 32:
                raise HeadlessOracleError("precombat choice limit exceeded")
            choices += 1
        else:
            if obs.get("combat_index"):
                raise HeadlessOracleError("combat setup did not reach a decision or combat_ended")
            if moves == 8:
                raise HeadlessOracleError(f"failed to enter combat after {moves} moves (room={obs['room_type']})")
            moves += 1
        res = advance(res)


def run_first_combat(
    client: HeadlessOracleClient,
    *,
    character: str,
    seed: str,
    mode: str = "natural_run",
    extra_reset: Record | None = None,
    prefer_entries: tuple[str, ...] = (),
    max_combat_steps: int = 120,
    trace_path: Path | None = None,
) -> Record:
    """Run into combat #1 and play deterministically until combat ends or max_combat_steps."""
    req: Record = {"mode": mode, "character": character, "seed": seed}
    if extra_reset:
        req.update(extra_reset)
    res, nav_steps = enter_first_combat(
        client.reset(**req), lambda state: _deterministic_policy_step(client, state)[0])
    obs = res["observation"]

    actions_taken: list[str] = []
    for _ in range(max_combat_steps):
        if obs["combat_ended"] or (not obs["in_combat"] and obs["pending_choice"] is None):
            break
        res, desc = _deterministic_policy_step(client, res, prefer_entries=prefer_entries)
        actions_taken.append(desc)
        obs = res["observation"]

    exported = client.export_trace(path=trace_path) if trace_path is not None else None
    final_snap = obs["state_snapshot"]
    return {
        "request": req,
        "character": character,
        "seed": seed,
        "mode": mode,
        "state_origin": obs["state_origin"],
        "nav_steps": nav_steps,
        "combat_steps": len(actions_taken),
        "actions_taken": actions_taken,
        "combat_finished": obs["combat_ended"],
        "run_ended": obs["run_ended"],
        "recorded_events": obs["recorded_events"],
        "final_snapshot_raw_sha256": _canonical_digest(final_snap, strip_process_combat_id=False),
        "final_snapshot_state_sha256": _canonical_digest(final_snap, strip_process_combat_id=True),
        "trace_path": str(trace_path) if trace_path else None,
        "exported_events": exported["event_count"] if exported else None,
    }


def verify_determinism(
    *,
    repeats: int = 3,
    seed: str = "PHASEB_DET_001",
    characters: tuple[str, ...] = ALL_CHARACTERS,
    data_dir: str | None = None,
) -> Record:
    """Verify (1) within-process reset() isolation across all characters x repeats and
    (2) cross-process bit-exact raw snapshot identity (zero fields excluded)."""
    results: list[Record] = []
    nondeterministic = 0
    with HeadlessOracleClient(data_dir=data_dir) as client:
        caps = client.describe_capabilities()
        for char in characters:
            state_digests: list[str] = []
            event_counts: list[int] = []
            action_seqs: list[tuple[str, ...]] = []
            for _ in range(repeats):
                run = run_first_combat(client, character=char, seed=seed, max_combat_steps=40)
                state_digests.append(run["final_snapshot_state_sha256"])
                event_counts.append(run["recorded_events"])
                action_seqs.append(tuple(run["actions_taken"]))
            det = len(set(state_digests)) == 1 and len(set(event_counts)) == 1 and len(set(action_seqs)) == 1
            if not det:
                nondeterministic += 1
            results.append({
                "character": char,
                "seed": seed,
                "repeats": repeats,
                "deterministic": det,
                "combat_steps": len(action_seqs[0]),
                "recorded_events": event_counts[0],
                "final_snapshot_state_sha256": state_digests[0],
            })

    # Cross-process raw check (no fields stripped, including process-monotonic combat_state.combat_id).
    cross_raw: list[str] = []
    for _ in range(2):
        with HeadlessOracleClient(data_dir=data_dir) as client:
            run = run_first_combat(client, character="FOOL", seed=seed, max_combat_steps=40)
            cross_raw.append(run["final_snapshot_raw_sha256"])
    cross_process_det = len(set(cross_raw)) == 1
    if not cross_process_det:
        nondeterministic += 1

    return {
        "schema": "sts2.headless-determinism.v1",
        "oracle_version": caps["runtime"]["game_version"],
        "oracle_commit": caps["runtime"]["game_commit"],
        "failed_harmony_patches": caps["failed_harmony_patches"],
        "nondeterministic_count": nondeterministic,
        "within_process_excluded_fields": ["combat_state.combat_id (process-global CombatTurnState._sequenceCounter)"],
        "cross_process_raw_deterministic": cross_process_det,
        "cross_process_raw_sha256": cross_raw[0],
        "results": results,
    }


def _pickup_loss_smoke(client: HeadlessOracleClient, seed: str, path: Path) -> Record:
    """Exercise reset during a pickup, consecutive deck choices, and native pending-loss cleanup."""
    req = dict(mode="constructed_combat", character="SILENT", seed=seed, hp=1,
               encounter="SHRINKER_BEETLE_WEAK", deck=["STRIKE_SILENT"] * 5,
               relics=["CLAWS", "GNARLED_HAMMER"], draw_order=["MAUL", "MAUL"])
    client.reset(**req)  # Abandon a suspended acquisition in this same worker.
    res = client.reset(**req)
    for choice_id, indices in enumerate(([0, 1], [])):
        obs = res["observation"]
        choice = obs["pending_choice"]
        if obs["combat_index"] or obs["in_combat"] or not choice or choice["choice_id"] != choice_id:
            raise HeadlessOracleError(f"expected precombat deck choice {choice_id} before room entry")
        if choice_id == 0:
            try:
                client.step("answer_choice", option_indices=[0, 0])
            except HeadlessOracleError as exc:
                if "same card" not in str(exc):
                    raise
            else:
                raise HeadlessOracleError("duplicate deck selection accepted")
        res = client.step("answer_choice", option_indices=indices)
    obs = res["observation"]
    if not obs["in_combat"] or obs["combat_index"] != 1:
        raise HeadlessOracleError("room not entered after pickups")
    for _ in range(2):  # Shrinker, then lethal Chomp. Do not play any cards.
        obs = client.step("end_turn")["observation"]
    client.export_trace(path=path)
    lo, hi = recording.combat_bounds(path, 1)
    opening = [json.loads(row) for row in recording.recording_range(path, 1, lo)]
    answers = [e["payload"] for e in opening if e["event_kind"] == "player_choice_received"]
    if [(a["choice_id"], a["choice_type"], len(a["deck_cards"])) for a in answers] != [
            (0, "DeckCard", 2), (1, "DeckCard", 0)]:
        raise HeadlessOracleError("pickup selections not recorded exactly once before combat_setup")
    setup = opening[-1]["state_snapshot"]
    draw = setup["combat_state"]["players"][0]["piles"]["Draw"]
    if setup["run_state"]["total_floor"] != 1 or [c["entry"] for c in draw[:2]] != ["MAUL", "MAUL"]:
        raise HeadlessOracleError("constructed room missing history or post-pickup draw order")
    last = json.loads(next(recording.recording_range(path, hi, hi)))
    if not obs["combat_ended"] or not obs["run_ended"] or last["event_kind"] != "combat_ended":
        raise HeadlessOracleError("missing native loss settlement")
    return _summarize_diff_case("constructed:PICKUP_LOSS", {
        "request": req,
        "state_origin": obs["state_origin"], "combat_finished": obs["combat_ended"], "combat_steps": 2,
        "actions_taken": ["end_turn", "end_turn"], "recorded_events": obs["recorded_events"],
        "trace_path": str(path)}, differential.analyze(path, 1))


def _sea_glass_smoke(client: HeadlessOracleClient, seed: str, path: Path, indexes: list[int]) -> Record:
    req = dict(mode="constructed_combat", character="SILENT", seed=seed, hp=1,
               encounter="SHRINKER_BEETLE_WEAK", deck=["STRIKE_SILENT"] * 5,
               relics=["SEA_GLASS"], sea_glass_character="IRONCLAD")
    prompt = client.reset(**req)["observation"]["pending_choice"]
    if not prompt or prompt["source"] != "FromSimpleGridForRewards" or prompt["is_combat_pile_choice"]:
        raise HeadlessOracleError("SEA_GLASS did not enter the native reward grid")
    client.step("answer_choice", option_indices=indexes)
    for _ in range(2):
        obs = client.step("end_turn")["observation"]
    client.export_trace(path=path)
    lo, _ = recording.combat_bounds(path, 1)
    opening = [json.loads(row) for row in recording.recording_range(path, 1, lo)]
    replies = [e["payload"] for e in opening if e["event_kind"] == "player_choice_received"]
    if len(replies) != 1 or replies[0]["choice_type"] != "Index" or replies[0]["indexes"] != indexes:
        raise HeadlessOracleError(f"SEA_GLASS lost selected indices {indexes}")
    deck = opening[-1]["state_snapshot"]["run_state"]["players"][0]["master_deck"]
    added = [prompt["options"][i]["id"].removeprefix("CARD.") for i in indexes]
    if [card["entry"] for card in deck] != req["deck"] + added:
        raise HeadlessOracleError(f"SEA_GLASS master deck differs from selected cards: {added}")
    return _summarize_diff_case(f"constructed:SEA_GLASS:{len(added)}", {
        "request": req, "state_origin": obs["state_origin"], "combat_finished": obs["combat_ended"],
        "combat_steps": 2, "actions_taken": [f"answer_choice:{indexes}", "end_turn", "end_turn"],
        "recorded_events": obs["recorded_events"], "trace_path": str(path)}, differential.analyze(path, 1))


def _ancient_pickup_smoke(client: HeadlessOracleClient, seed: str, path: Path) -> Record:
    req = dict(encounter="SHRINKER_BEETLE_WEAK", deck=["STRIKE_SILENT"] * 5,
               relics=["FRAGRANT_MUSHROOM", "DUSTY_TOME", "SOZU"])
    try:
        client.reset(mode="constructed_combat", character="SILENT", seed=seed, hp=15, **req)
    except HeadlessOracleError as exc:
        if "died obtaining FRAGRANT_MUSHROOM" not in str(exc):
            raise
    else:
        raise HeadlessOracleError("lethal pickup allowed combat entry")
    run = run_first_combat(client, character="SILENT", seed=seed, mode="constructed_combat",
                           extra_reset={**req, "hp": 16}, trace_path=path)
    player = recording.combat_setup_snapshot(path, 1)["run_state"]["players"][0]
    deck = player["master_deck"]
    if (player["current_hp"] != 1 or [c["entry"] for c in deck] != req["deck"] + ["WRAITH_FORM"]
            or not deck[-1]["is_upgraded"] or sum(c["is_upgraded"] for c in deck[:-1]) != 2):
        raise HeadlessOracleError("unexpected HP or upgraded deck after FRAGRANT_MUSHROOM and DUSTY_TOME")
    return _summarize_diff_case("constructed:ANCIENT_PICKUP", run, differential.analyze(path, 1))


def run_diff_smoke(
    *,
    seed: str = "PHASEB_DIFF_001",
    characters: tuple[str, ...] = ALL_CHARACTERS,
    out_dir: Path | None = None,
    data_dir: str | None = None,
) -> Record:
    """Compare natural starts, combat and precombat choices, and a native defeat."""
    work_dir = out_dir or Path(tempfile.mkdtemp(prefix="sts2_phase_b_"))
    work_dir.mkdir(parents=True, exist_ok=True)
    cases: list[Record] = []

    with HeadlessOracleClient(data_dir=data_dir) as client:
        caps = client.describe_capabilities()

        # 1. Natural Run across all 6 characters
        for char in characters:
            trace = work_dir / f"natural_{char.lower()}_{seed}.sts2rec"
            run = run_first_combat(client, character=char, seed=seed, mode="natural_run", trace_path=trace)
            diff = differential.analyze(trace, 1)
            cases.append(_summarize_diff_case(f"natural:{char}", run, diff))

        # 2. Constructed Scenario exercising Survivor mid-action card selection pause/resume
        trace_choice = work_dir / f"constructed_silent_survivor_{seed}.sts2rec"
        run_choice = run_first_combat(
            client,
            character="SILENT",
            seed=seed,
            mode="constructed_combat",
            extra_reset={
                "encounter": "SHRINKER_BEETLE_WEAK",
                "deck": [
                    {"entry": "SURVIVOR", "upgraded": False},
                    {"entry": "STRIKE_SILENT", "upgraded": False},
                    {"entry": "STRIKE_SILENT", "upgraded": False},
                    {"entry": "STRIKE_SILENT", "upgraded": False},
                    {"entry": "DEFEND_SILENT", "upgraded": False},
                ],
            },
            prefer_entries=("SURVIVOR",),
            max_combat_steps=120,
            trace_path=trace_choice,
        )
        diff_choice = differential.analyze(trace_choice, 1)
        cases.append(_summarize_diff_case("constructed:SILENT_SURVIVOR_CHOICE", run_choice, diff_choice))
        cases.append(_pickup_loss_smoke(client, seed, work_dir / f"constructed_pickup_loss_{seed}.sts2rec"))
        for indices in ([0, 1], []):
            path = work_dir / f"constructed_sea_glass_{len(indices)}_{seed}.sts2rec"
            cases.append(_sea_glass_smoke(client, seed, path, indices))
        cases.append(_ancient_pickup_smoke(client, seed, work_dir / f"constructed_ancient_pickup_{seed}.sts2rec"))

    status_counts: dict[str, int] = {}
    for c in cases:
        s = c["diff_status"]
        status_counts[s] = status_counts.get(s, 0) + 1

    return {
        "schema": "sts2.headless-diff-smoke.v1",
        "oracle_runtime": caps["runtime"],
        "failed_harmony_patches": caps["failed_harmony_patches"],
        "status_counts": status_counts,
        "cases": cases,
    }


def _summarize_diff_case(label: str, run: Record, diff: Record) -> Record:
    frames = diff.get("frames") or []
    matched = sum(1 for f in frames if not f.get("differences"))
    first_div = None
    for f in frames:
        if f.get("differences"):
            first_div = {
                "seq": f["seq"],
                "label": f["label"],
                "differences": f["differences"][:8],
            }
            break
    return {
        "case": label,
        "audit": oracle_audit.audit_trace(Path(run["trace_path"]), run["request"]),
        "state_origin": run["state_origin"],
        "combat_finished": run["combat_finished"],
        "combat_steps": run["combat_steps"],
        "had_choice_step": any(a.startswith("answer_choice:") for a in run["actions_taken"]),
        "recorded_events": run["recorded_events"],
        "diff_status": diff.get("status"),
        "frames_matched": matched,
        "frames_total": len(frames),
        "error": diff.get("error"),
        "first_divergence": first_div,
        "trace_path": run["trace_path"],
    }


def calibrate_against_recordings(rec_dir: Path, data_dir: str | None = None,
                                 combats: int | None = None) -> Record:
    """Replay RecorderMod UI inputs, not the deterministic smoke-test policy."""
    if __package__:
        from . import calibration
    else:
        import calibration
    return calibration.calibrate(rec_dir, lambda: HeadlessOracleClient(data_dir=data_dir), combats)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Sts2HeadlessOracle adapter and Phase B verification CLI.")
    parser.add_argument("--data-dir", default=None, help="Explicit STS2 data directory containing sts2.dll")
    parser.add_argument("--verify-determinism", action="store_true", help="Verify 3x determinism across all 6 characters")
    parser.add_argument("--diff-smoke", action="store_true", help="Run 6-character + choice differential smoke against Lean")
    parser.add_argument("--calibrate-recordings", type=Path, default=None,
                        help="Replay solo RecorderMod actions and compare native frames (nonzero unless matched)")
    parser.add_argument("--calibration-combats", type=int,
                        help="Require an exact UI prefix ending at this combat_ended (default: entire recording)")
    parser.add_argument("--out-dir", type=Path, default=None, help="Directory for exported .sts2rec traces")
    parser.add_argument("--seed", default="PHASEB001", help="Seed for determinism/diff-smoke runs")
    args = parser.parse_args(argv)
    if args.calibration_combats is not None and (args.calibration_combats < 1 or not args.calibrate_recordings):
        parser.error("--calibration-combats requires --calibrate-recordings and a positive combat count")

    if args.verify_determinism:
        rep = verify_determinism(seed=args.seed, data_dir=args.data_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if rep["nondeterministic_count"] == 0 and not rep["failed_harmony_patches"] else 1

    if args.diff_smoke:
        rep = run_diff_smoke(seed=args.seed, out_dir=args.out_dir, data_dir=args.data_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if not rep["failed_harmony_patches"] and all(
            case["audit"]["trusted"] and case["combat_finished"] and case["diff_status"] == "match" for case in rep["cases"]) else 1

    if args.calibrate_recordings is not None:
        rep = calibrate_against_recordings(args.calibrate_recordings, data_dir=args.data_dir, combats=args.calibration_combats)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if rep["status"] == "match" else 1

    parser.print_help()
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
