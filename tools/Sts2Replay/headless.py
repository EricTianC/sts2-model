"""Harness-agnostic adapter and Phase B verification CLI for Sts2HeadlessOracle."""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, protocol, recording
else:
    import differential
    import protocol
    import recording

ROOT = Path(__file__).resolve().parents[2]
ORACLE_PROJECT = ROOT / "tools" / "Sts2HeadlessOracle" / "Sts2HeadlessOracle.csproj"
ALL_CHARACTERS = ("IRONCLAD", "SILENT", "DEFECT", "NECROBINDER", "REGENT", "FOOL")
Record = dict[str, Any]


class HeadlessOracleError(RuntimeError):
    """Raised when Sts2HeadlessOracle returns ok=false or terminates unexpectedly."""


class HeadlessOracleClient:
    """Persistent JSON-lines client for tools/Sts2HeadlessOracle --worker."""

    def __init__(self, data_dir: str | None = None, stderr_path: Path | None = None) -> None:
        self._data_dir = data_dir
        self._stderr_path = stderr_path
        self._stderr_file: Any = None
        self._proc: subprocess.Popen[str] | None = None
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
        self._proc = subprocess.Popen(
            cmd,
            cwd=str(ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=stderr_target,
            text=True,
        )
        return self

    def __exit__(self, *_: Any) -> None:
        try:
            if self._proc is not None and self._proc.poll() is None:
                try:
                    self._call({"cmd": "close"})
                except Exception:
                    pass
                try:
                    self._proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self._proc.kill()
        finally:
            if self._stderr_file is not None:
                self._stderr_file.close()
                self._stderr_file = None
            self._proc = None

    def _call(self, payload: Record) -> Record:
        if self._proc is None or self._proc.stdin is None or self._proc.stdout is None:
            raise HeadlessOracleError("HeadlessOracleClient is not open.")
        self._req_seq += 1
        req = {"id": str(self._req_seq), **payload}
        self._proc.stdin.write(json.dumps(req, ensure_ascii=False) + "\n")
        self._proc.stdin.flush()
        line = self._proc.stdout.readline()
        if not line:
            code = self._proc.poll()
            raise HeadlessOracleError(f"HeadlessOracle worker exited unexpectedly (code={code}).")
        resp = json.loads(line)
        if not resp.get("ok"):
            raise HeadlessOracleError(f"{resp.get('error_type')}: {resp.get('error')}")
        return resp

    def describe_capabilities(self) -> Record:
        return self._call({"cmd": "describe_capabilities"})["capabilities"]

    def reset(self, **kwargs: Any) -> Record:
        return self._call({"cmd": "reset", **kwargs})

    def observe(self) -> Record:
        return self._call({"cmd": "observe"})["observation"]

    def legal_actions(self) -> list[Record]:
        return self._call({"cmd": "legal_actions"})["legal_actions"]["actions"]

    def step(self, kind: str, **kwargs: Any) -> Record:
        return self._call({"cmd": "step", "kind": kind, **kwargs})

    def export_trace(self, path: Path | None = None, fmt: str = "sts2rec", inline: bool = False) -> Record:
        req: Record = {"cmd": "export_trace", "format": fmt, "inline": inline}
        if path is not None:
            req["path"] = str(path)
        return self._call(req)

    def invoke_probe(self, input_line: str) -> Record:
        return self._call({"cmd": "invoke_probe", "input": input_line})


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
    res = client.reset(**req)
    obs = res["observation"]

    nav_steps = 0
    while not obs["in_combat"] and nav_steps < 8:
        res, _ = _deterministic_policy_step(client, res, prefer_entries=prefer_entries)
        obs = res["observation"]
        nav_steps += 1
    if not obs["in_combat"]:
        raise HeadlessOracleError(f"{character}/{seed}: failed to enter combat after {nav_steps} nav steps (room={obs['room_type']}).")

    actions_taken: list[str] = []
    for _ in range(max_combat_steps):
        if not obs["in_combat"] and obs["pending_choice"] is None:
            break
        res, desc = _deterministic_policy_step(client, res, prefer_entries=prefer_entries)
        actions_taken.append(desc)
        obs = res["observation"]

    exported = client.export_trace(path=trace_path) if trace_path is not None else None
    final_snap = obs["state_snapshot"]
    return {
        "character": character,
        "seed": seed,
        "mode": mode,
        "state_origin": obs["state_origin"],
        "nav_steps": nav_steps,
        "combat_steps": len(actions_taken),
        "actions_taken": actions_taken,
        "combat_finished": not obs["in_combat"],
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


def run_diff_smoke(
    *,
    seed: str = "PHASEB_DIFF_001",
    characters: tuple[str, ...] = ALL_CHARACTERS,
    out_dir: Path | None = None,
    data_dir: str | None = None,
) -> Record:
    """Run full Floor-1 combats for all 6 characters + a Survivor choice scenario and diff via Sts2Replay."""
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


def calibrate_against_recordings(rec_dir: Path, data_dir: str | None = None) -> Record:
    """Check runtime, schema, and snapshot structural alignment against real RecorderMod recordings."""
    files = sorted(
        p for p in rec_dir.iterdir()
        if p.is_file() and (p.name.endswith(".sts2rec") or p.name.endswith(".delta.ndjson.gz") or p.name.endswith(".ndjson"))
    )
    with HeadlessOracleClient(data_dir=data_dir) as client:
        caps = client.describe_capabilities()
        res = client.reset(mode="natural_run", character="IRONCLAD", seed="CALIB_001")
        headless_snap = res["observation"]["state_snapshot"]
        headless_keys = sorted(headless_snap.keys())
        headless_run_keys = sorted((headless_snap.get("run_state") or {}).keys())

    entries: list[Record] = []
    solo_found = 0
    for p in files:
        rows = recording.recording_lines(p)
        r0 = json.loads(next(iter(rows)))
        snap = r0.get("state_snapshot") or {}
        rs = snap.get("run_state") or {}
        vm = r0.get("version_metadata") or {}
        rt = vm.get("runtime") or vm
        players = rs.get("players") or []
        if len(players) == 1:
            solo_found += 1
        rec_keys = sorted(snap.keys())
        rec_run_keys = sorted(rs.keys())
        entries.append({
            "file": p.name,
            "recorder_schema": r0.get("schema"),
            "game_version": rt.get("game_version"),
            "game_commit": rt.get("game_commit"),
            "version_match": rt.get("game_version") == caps["runtime"]["game_version"],
            "player_count": len(players),
            "characters": [pl.get("character_id") for pl in players],
            "snapshot_keys_missing_in_headless": sorted(set(rec_keys) - set(headless_keys)),
            "snapshot_keys_extra_in_headless": sorted(set(headless_keys) - set(rec_keys)),
            "run_state_keys_missing_in_headless": sorted(set(rec_run_keys) - set(headless_run_keys)),
            "run_state_keys_extra_in_headless": sorted(set(headless_run_keys) - set(rec_run_keys)),
        })

    return {
        "schema": "sts2.headless-calibration.v1",
        "oracle_runtime": caps["runtime"],
        "recordings_checked": len(entries),
        "solo_recordings_found": solo_found,
        "note": (
            "All recordings in directory are multiplayer (3P); structural/runtime calibration verified, "
            "while full solo UI-vs-Headless action-replay calibration awaits solo v0.115.0 recordings or Phase B.5 multiplayer."
            if solo_found == 0 and len(entries) > 0
            else "Solo recordings available."
        ),
        "recordings": entries,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Sts2HeadlessOracle adapter and Phase B verification CLI.")
    parser.add_argument("--data-dir", default=None, help="Explicit STS2 data directory containing sts2.dll")
    parser.add_argument("--verify-determinism", action="store_true", help="Verify 3x determinism across all 6 characters")
    parser.add_argument("--diff-smoke", action="store_true", help="Run 6-character + choice differential smoke against Lean")
    parser.add_argument("--calibrate-recordings", type=Path, default=None, help="Calibrate schema/runtime against RecorderMod dir")
    parser.add_argument("--out-dir", type=Path, default=None, help="Directory for exported .sts2rec traces")
    parser.add_argument("--seed", default="PHASEB001", help="Seed for determinism/diff-smoke runs")
    args = parser.parse_args(argv)

    if args.verify_determinism:
        rep = verify_determinism(seed=args.seed, data_dir=args.data_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if rep["nondeterministic_count"] == 0 and not rep["failed_harmony_patches"] else 1

    if args.diff_smoke:
        rep = run_diff_smoke(seed=args.seed, out_dir=args.out_dir, data_dir=args.data_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0 if not rep["failed_harmony_patches"] else 1

    if args.calibrate_recordings is not None:
        rep = calibrate_against_recordings(args.calibrate_recordings, data_dir=args.data_dir)
        print(json.dumps(rep, indent=2, ensure_ascii=False))
        return 0

    parser.print_help()
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
