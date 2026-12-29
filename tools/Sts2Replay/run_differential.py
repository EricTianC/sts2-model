"""Play a complete natural run, comparing both engines before every decision."""

from __future__ import annotations

import argparse
from collections.abc import Callable, Iterable
from contextlib import contextmanager
import json
from pathlib import Path
import random
from uuid import uuid4

if __package__:
    from . import (campaign_store, headless, replay_compare, replay_worker, run_evidence,
                   run_policy, run_script, run_views)
else:
    import campaign_store
    import headless
    import replay_compare
    import replay_worker
    import run_evidence
    import run_policy
    import run_script
    import run_views

SCHEMA = "sts2.run-differential.v1"
STATUSES = ("MATCH", "DIVERGED", "UNSUPPORTED", "ORACLE_ERROR", "TRUNCATED", "UNTRUSTED")


def standard(seed: str, character: str, ascension: int = 0, game_mode: str = "Standard") -> dict:
    seed = seed.strip().upper().replace("O", "0").replace("I", "1")
    if not seed or type(ascension) is not int or not 0 <= ascension <= 10:
        raise ValueError("expected a seed and A0–A10")
    return {"seed": seed, "character": character.strip().upper(), "ascension": ascension, "game_mode": game_mode}


def _frame(report: dict, response: dict, run: Callable, action: dict | None) -> bool:
    observation = response["observation"]
    step = len(report["frames"])
    if not step:
        report["capture_id"] = observation["capture_id"]
    observed = run_views.observed(observation, response["legal_actions"])
    frame = {"step": step, "seq": observation["recorded_events"], "action": action, "observed": observed,
             "predicted": None, "differences": []}
    report["frames"].append(frame)
    report["outcome"] = observed["terminal"]
    try:
        predicted = run_views.predict(run, report["config"] if action is None else None, action)
    except ValueError as exc:
        report.update(status="UNSUPPORTED", error=str(exc))
        return False
    frame["predicted"] = predicted
    diffs = list(replay_compare.differences(observed, predicted))
    if diffs:
        frame["differences"] = diffs
        report.update(status="DIVERGED", first_divergence=run_views.first(step, diffs))
        return False
    if observed["terminal"] is not None:
        report["status"] = "MATCH"  # provisional until the recorded lifecycle is audited
        return False
    return True


def _play(report: dict, client, run: Callable, *, limit: int, script: Iterable[dict] | None,
          recording: bool, coverage: dict | None, search: Callable | None) -> None:
    rng = random.Random(report["policy_seed"])
    config = report["config"]
    response = client.reset(mode="natural_run", continuous=True, **config)
    action = None
    view = None
    pending = (run_script.bound_recording(script, lambda: view) if recording else iter(script)) if script is not None else None
    while _frame(report, response, run, action):
        if len(report["actions"]) >= limit:
            return
        view = report["frames"][-1]["observed"]
        try:
            if pending is not None:
                action = next(pending)
            else:
                obs = response["observation"]
                obs["event_options"] = [a for a in response["legal_actions"]["actions"]
                                         if a["kind"] == "choose_event_option"]
                action = run_policy.choose(report["policy"], obs, view["legal"], rng=rng,
                                           coverage=coverage, search=search)
            run_views.check_action(view, action)
        except StopIteration:
            return
        except ValueError as exc:
            report.update(status="UNSUPPORTED", error=str(exc))
            return
        response = client.step(**action)
        report["actions"].append(action)
    if pending is not None and report["status"] == "MATCH" and next(pending, None) is not None:
        report.update(status="UNSUPPORTED", error="script continued past the terminal decision")


class Runner:
    """One process pair per lane; each reset builds both worlds anew."""

    def __init__(self, client: headless.HeadlessOracleClient, run: Callable):
        self.client = client
        self.run = run
        self.oracle = campaign_store._extract_oracle_identity(client.describe_capabilities())
        self.verifier = run_evidence.verifier_identity()

    def play(self, config: dict, out_dir: Path, *, run_id: str, policy: str = "survival", policy_seed: int = 0,
             limit: int = 2500, script: Iterable[dict] | None = None, recording: bool = False,
             coverage: dict | None = None, search: Callable | None = None) -> dict:
        if not run_id or Path(run_id).name != run_id or run_id in (".", ".."):
            raise ValueError("expected a run identifier, not a path")
        required = {"seed", "character", "ascension", "game_mode"}
        if not required <= config.keys() <= required | {"ui_unlock_state"}:
            raise ValueError("invalid natural-run configuration")
        if limit < 0 or policy not in run_policy.POLICIES or (script is not None) != (policy == "scripted"):
            raise ValueError("invalid policy, script or step budget")
        out_dir = out_dir.resolve()
        out_dir.mkdir(parents=True, exist_ok=True)
        trace = out_dir / (run_id + ".sts2rec")
        path = out_dir / (run_id + ".json")
        if path.exists() or trace.exists() or trace.is_symlink():
            raise FileExistsError(f"refusing to overwrite run {run_id}")
        result = {"schema": SCHEMA, "id": run_id, "config": config, "policy": policy, "policy_seed": policy_seed,
                  "status": "TRUNCATED", "actions": [], "frames": [], "first_divergence": None,
                  "oracle": self.oracle, "verifier": self.verifier, "capture_id": None,
                  "trace_path": None, "trace_sha256": None, "error": None, "outcome": None}
        issues = []
        try:
            _play(result, self.client, self.run, limit=limit, script=script, recording=recording,
                  coverage=coverage, search=search)
        except headless.HeadlessOracleError as exc:
            result.update(status="ORACLE_ERROR", error=str(exc))
            issues.append(str(exc))
        except (KeyError, TypeError, ValueError, TimeoutError, RuntimeError) as exc:
            result.update(status="UNTRUSTED", error=str(exc))
            issues.append(f"{type(exc).__name__}: {exc}")
        if result["capture_id"] is not None:
            try:
                self.client.export_trace(path=trace)
                result.update(trace_path=str(trace), trace_sha256=campaign_store.digest(trace))
            except headless.HeadlessOracleError as exc:
                issues.append(f"trace export: {exc}")
                if result["error"] is None:
                    result.update(status="ORACLE_ERROR", error=str(exc))
            if not issues:
                issues = run_evidence.audit_live(result, trace)
        elif not issues:
            issues.append("missing capture identity")
        if issues and result["status"] != "ORACLE_ERROR":
            result["status"] = "UNTRUSTED"
        result["audit"] = {"trusted": not issues, "issues": issues}
        with path.open("x", encoding="utf-8") as f:
            json.dump(result, f, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
            f.write("\n")
        return result


@contextmanager
def runner(*, stderr: Path | None = None):
    with headless.HeadlessOracleClient(stderr_path=stderr) as client, replay_worker.driver() as run:
        yield Runner(client, run)


def replay(config: dict, actions: list[dict], out_dir: Path, *, run_id: str) -> dict:
    with runner() as session:
        return session.play(config, out_dir, run_id=run_id, policy="scripted", script=actions, limit=len(actions))


def summary(report: dict) -> dict:
    last = report["frames"][-1]["observed"] if report["frames"] else {}
    return {**{k: report[k] for k in ("id", "status", "outcome", "error", "first_divergence", "audit")},
            "steps": len(report["actions"]), **{k: last.get(k) for k in ("act", "floor", "phase", "combat_index")}}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--seed")
    src.add_argument("--recording", type=Path)
    src.add_argument("--replay", type=Path, help="re-execute only the recorded config and concrete actions")
    ap.add_argument("--resume", type=Path, help="continuation of a UI recording")
    ap.add_argument("--character", default="IRONCLAD")
    ap.add_argument("--ascension", default=0, type=int)
    ap.add_argument("--game-mode", choices=("Standard", "Dread"), default="Standard")
    ap.add_argument("--policy", choices=("survival", "random_legal", "adversarial", "coverage_guided"), default="survival")
    ap.add_argument("--policy-seed", type=int, default=0)
    ap.add_argument("--coverage", type=Path, help="priorities produced by run_coverage.priorities")
    ap.add_argument("--limit", type=int, default=2500)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--id", default=uuid4().hex)
    args = ap.parse_args()
    if args.resume and not args.recording:
        ap.error("--resume requires --recording")
    if args.recording:
        config, script = run_script.recording_script(args.recording, args.resume)
    elif args.replay:
        original = json.loads(args.replay.read_bytes())
        config, script = original["config"], original["actions"]
    else:
        config = standard(args.seed, args.character, args.ascension, args.game_mode)
        script = None
    coverage = json.loads(args.coverage.read_bytes()) if args.coverage else None
    with runner() as session:
        report = session.play(config, args.out_dir, run_id=args.id, policy="scripted" if script is not None else args.policy,
                              policy_seed=args.policy_seed, limit=args.limit, recording=bool(args.recording),
                              script=script, coverage=coverage)
    print(json.dumps(summary(report), ensure_ascii=False))
    return int(report["status"] != "MATCH")


if __name__ == "__main__":
    raise SystemExit(main())
