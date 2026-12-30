"""Spawn-safe worker: reuse the Oracle and Lean driver across a chunk of validated specs."""

from __future__ import annotations

import json
import shutil
import time
from pathlib import Path
from typing import Any

if __package__:
    from . import (
        batch_coverage,
        batch_evidence,
        differential,
        replay_worker,
        headless,
        oracle_audit,
        scenario_execution,
    )
else:
    import batch_coverage
    import batch_evidence
    import differential
    import replay_worker
    import headless
    import oracle_audit
    import scenario_execution

Record = dict[str, Any]


def _close_process(process: Any) -> None:
    # Cleanup must not mask the original worker failure or prevent the other
    # process from closing. Invalid-audit shutdown on the success path is strict.
    try:
        process.__exit__(None, None, None)
    except Exception:
        pass


def run_chunk(task: Record) -> Record:
    """Run a chunk of validated specs using one persistent HeadlessOracle + one persistent sts2sim worker."""
    specs: list[Record] = task["specs"]
    out_dir = Path(task["out_dir"])
    traces_dir = out_dir / "traces"
    div_dir = out_dir / "divergences"
    traces_dir.mkdir(parents=True, exist_ok=True)
    div_dir.mkdir(parents=True, exist_ok=True)
    data_dir: str | None = task["data_dir"]
    keep_traces: str = task["keep_traces"]
    worker_id: int = task["worker_id"]
    scenario_timeout_sec: float | None = task.get("scenario_timeout_sec", 30.0)

    results: list[Record] = []
    caps: Record | None = None
    plugin_cache: dict[str, Any] = {}

    def open_oracle() -> headless.HeadlessOracleClient:
        c = headless.HeadlessOracleClient(data_dir=data_dir, default_timeout_sec=scenario_timeout_sec)
        c.__enter__()
        return c

    oracle: headless.HeadlessOracleClient | None = None
    driver_cm: Any = None
    run_lean: Any = None

    try:
        oracle = open_oracle()
        caps = oracle.describe_capabilities(timeout_sec=max(30.0, float(scenario_timeout_sec or 30.0)))
        driver_cm = replay_worker.driver(timeout_sec=scenario_timeout_sec)
        run_lean = driver_cm.__enter__()

        for spec in specs:
            if oracle is None:
                oracle = open_oracle()
            sid = spec["id"]
            t0 = time.monotonic()
            tmp_trace = traces_dir / f".tmp_w{worker_id}_{sid}.sts2rec"
            status = "ORACLE_ERROR"
            stop_reason = "oracle_error"
            error: str | None = None
            exec_info: Record | None = None
            diff_report: Record | None = None
            cov: Record | None = None
            reached_cov: Record | None = None
            verified_cov: Record | None = None
            sig: str | None = None
            kept_trace: str | None = None
            diff_json_path: str | None = None
            observer = oracle_audit.TraceAudit(spec)
            audit = None

            try:
                exec_info = scenario_execution.execute_scenario(
                    oracle,
                    spec,
                    tmp_trace,
                    scenario_timeout_sec=scenario_timeout_sec,
                    plugin_cache=plugin_cache,
                )
                diff_report, _ = differential.analyze_with_worker(tmp_trace, 1, run_lean)
                layers = batch_coverage.trace_coverage_layers(tmp_trace, diff_report, spec=spec, audit=observer)
                audit = observer.finish()
                cov = layers["coverage"]
                reached_cov = layers["reached_coverage"]
                verified_cov = layers["verified_coverage"]
                status = batch_evidence.classify_status(diff_report)
                error = diff_report.get("error")
                sig = batch_evidence.divergence_signature(status, diff_report, error)
                if audit["oracle"] != "VALID":
                    oracle.__exit__(None, None, None)
                    oracle = None
            except TimeoutError as exc:
                status = "LEAN_TIMEOUT"
                error = str(exc) or f"Lean replay timed out after {scenario_timeout_sec}s"
                sig = batch_evidence.divergence_signature(status, None, error)
                _close_process(driver_cm)
                driver_cm = replay_worker.driver(timeout_sec=scenario_timeout_sec)
                run_lean = driver_cm.__enter__()
            except headless.HeadlessOracleError as exc:
                if isinstance(exc, headless.HeadlessOracleTimeoutError):
                    stop_reason = "oracle_timeout"
                status = "ORACLE_ERROR"
                error = str(exc)
                sig = batch_evidence.divergence_signature(status, None, error)
                # Restart oracle process cleanly on error/timeout to prevent state contamination.
                _close_process(oracle)
                oracle = open_oracle()
            except Exception as exc:
                status = "ORACLE_ERROR"
                error = f"{type(exc).__name__}: {exc}"
                sig = batch_evidence.divergence_signature(status, None, error)
                _close_process(oracle)
                oracle = open_oracle()
                _close_process(driver_cm)
                driver_cm = replay_worker.driver(timeout_sec=scenario_timeout_sec)
                run_lean = driver_cm.__enter__()

            if cov is None and tmp_trace.exists():
                # A failed comparison does not invalidate a complete capture,
                # nor should a malformed trace take down the whole worker.
                audit = oracle_audit.audit_trace(tmp_trace, spec)
                if audit["recording"] == "COMPLETE":
                    layers = batch_coverage.trace_coverage_layers(tmp_trace, diff_report, spec=spec)
                    cov = layers["coverage"]
                    reached_cov = layers["reached_coverage"]
                    verified_cov = layers["verified_coverage"]
            if reached_cov is None:
                reached_cov = batch_coverage.empty_coverage()
            if verified_cov is None:
                verified_cov = batch_coverage.empty_coverage()

            if exec_info is not None and cov is not None:
                if exec_info["pending_choice"]:
                    stop_reason = "pending_choice"
                elif exec_info["in_combat"]:
                    stop_reason = "max_steps"
                else:
                    # Leaving the action loop alone is not evidence of settlement.
                    stop_reason = "terminal" if exec_info["combat_finished"] and cov["combat_ended"] else "missing_terminal"

            elapsed_ms = int((time.monotonic() - t0) * 1000)

            if tmp_trace.exists():
                # The coordinator can judge novelty only after restoring input order.
                if (
                    keep_traces == "all"
                    or bool(spec.get("red_team"))
                    or not batch_evidence.trusted({"audit": audit, "stop_reason": stop_reason})
                    or status == "LEAN_TIMEOUT"
                    or keep_traces == "diverged_and_novel"
                    or (keep_traces == "diverged" and status in ("DIVERGED", "UNSUPPORTED", "INCOMPLETE"))
                ):
                    final_trace = traces_dir / f"{sid}.sts2rec"
                    shutil.move(str(tmp_trace), str(final_trace))
                    kept_trace = str(final_trace.relative_to(out_dir))
                else:
                    tmp_trace.unlink(missing_ok=True)

            first_div_summary = None
            frames_matched = 0
            frames_total = 0
            if diff_report is not None:
                frames = diff_report.get("frames") or []
                frames_total = len(frames)
                frames_matched = sum(1 for f in frames if not f.get("differences"))
                fd = diff_report.get("first_divergence")
                if fd is not None:
                    first_div_summary = {
                        "seq": fd["seq"],
                        "label": fd["label"],
                        "differences": (fd.get("differences") or [])[:12],
                    }
                if status in ("DIVERGED", "UNSUPPORTED"):
                    dp = div_dir / f"{sid}.diff.json"
                    dp.write_text(
                        json.dumps(
                            {
                                "id": sid,
                                "status": status,
                                "audit": audit,
                                "signature": sig,
                                "spec": spec,
                                "trace_path": kept_trace,
                                "error": error,
                                "frames_matched": frames_matched,
                                "frames_total": frames_total,
                                "first_divergence": first_div_summary,
                                "coverage": cov,
                            },
                            indent=2,
                            ensure_ascii=False,
                        )
                        + "\n",
                        encoding="utf-8",
                    )
                    diff_json_path = str(dp.relative_to(out_dir))

            results.append(
                {
                    "id": sid,
                    "mode": spec["mode"],
                    "character": spec["character"],
                    "seed": spec["seed"],
                    "status": status,
                    "audit": audit,
                    "signature": sig,
                    "elapsed_ms": elapsed_ms,
                    "stop_reason": stop_reason,
                    "nav_steps": exec_info["nav_steps"] if exec_info else 0,
                    "finish_steps": exec_info["finish_steps"] if exec_info else 0,
                    "combat_finished": stop_reason == "terminal",
                    "combat_steps": exec_info["combat_steps"] if exec_info else 0,
                    "script_matched": exec_info["script_matched"] if exec_info else 0,
                    "script_skipped": exec_info["script_skipped"] if exec_info else 0,
                    "recorded_events": exec_info["recorded_events"] if exec_info else 0,
                    "frames_matched": frames_matched,
                    "frames_total": frames_total,
                    "error": error,
                    "first_divergence": first_div_summary,
                    "coverage": cov,
                    "reached_coverage": reached_cov,
                    "verified_coverage": verified_cov,
                    "trace_path": kept_trace,
                    "diff_json_path": diff_json_path,
                    "generator": spec.get("generator"),
                    "red_team": bool(spec.get("red_team", False)),
                    "policy_mode": exec_info.get("policy_mode") if exec_info else None,
                    "plugin_fallbacks": exec_info.get("plugin_fallbacks", 0) if exec_info else 0,
                    "plugin_errors": exec_info.get("plugin_errors") if exec_info else None,
                    "tags": spec.get("tags") or [],
                    "spec": spec,
                }
            )
    finally:
        if driver_cm is not None:
            _close_process(driver_cm)
        if oracle is not None:
            _close_process(oracle)

    return {"worker_id": worker_id, "oracle_capabilities": caps, "results": results}
