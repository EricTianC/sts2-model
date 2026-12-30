"""Play a complete natural run, comparing both engines before every decision."""

from __future__ import annotations

import argparse
from collections.abc import Callable, Iterable
from contextlib import contextmanager
import json
import math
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


def seeded(seed: str, character: str, ascension: int = 0, game_mode: str = "Standard") -> dict:
    seed = seed.strip().upper().replace("O", "0").replace("I", "1")
    config = {"seed": seed, "character": character.strip().upper(), "ascension": ascension, "game_mode": game_mode}
    run_evidence.validate_config(config)
    return config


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


def _fight(report: dict, run: Callable, view: dict) -> list[dict]:
    """Try once per battle. No search node or hidden state is sent to the oracle."""
    budget = report["search"]["limits"]
    result = run({"mode": "decision", "op": "solve", **budget})
    if "error" in result:
        raise ValueError(result["error"])
    if result["status"] == "won":
        actions = result["actions"]
        result["certificate"] = run_evidence.check_fight(run, actions)
    elif result["status"] == "incomplete":
        actions = []
    else:
        raise ValueError("invalid combat search result")
    report["search"]["fights"].append({"step": len(report["actions"]), "index": view["combat_index"], **result})
    return actions


def _play(report: dict, client, run: Callable, *, limit: int, script: Iterable[dict] | None,
          recording: bool, coverage: dict | None) -> None:
    rng = random.Random(report["policy_seed"])
    config = report["config"]
    response = client.reset(mode="natural_run", continuous=True, **config)
    action = None
    view = None
    line = iter(())
    planned = None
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
                policy = report["policy"]
                if policy == "search":
                    # Omniscient in combat only. Unsolved fights explicitly use
                    # the same public survival policy as non-combat decisions.
                    if view["phase"] == "combat" and planned != view["combat_index"]:
                        planned = view["combat_index"]
                        line = iter(_fight(report, run, view))
                    move = next(line, None)
                    if move is not None:
                        if planned != view["combat_index"] or view["phase"] != "combat":
                            raise ValueError("combat ended before the checked witness")
                        action = run_policy.choose(policy, obs, view["legal"], rng=rng, search=lambda _: move)
                    else:
                        action = run_policy.choose("survival", obs, view["legal"], rng=rng, history=report["actions"])
                else:
                    action = run_policy.choose(policy, obs, view["legal"], rng=rng, coverage=coverage,
                                               history=report["actions"])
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
             coverage: dict | None = None, max_nodes: int = 1000, max_depth: int = 80) -> dict:
        if not run_id or Path(run_id).name != run_id or run_id in (".", ".."):
            raise ValueError("expected a run identifier, not a path")
        run_evidence.validate_config(config)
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
        if policy == "search":
            if min(max_nodes, max_depth) < 0:
                raise ValueError("negative search budget")
            result["search"] = {"limits": {"max_nodes": max_nodes, "max_depth": max_depth},
                                "outside_combat": "survival", "on_incomplete": "survival", "fights": []}
        issues = []
        try:
            _play(result, self.client, self.run, limit=limit, script=script, recording=recording,
                  coverage=coverage)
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
def runner(*, stderr: Path | None = None, worker_timeout: float = replay_worker.DEFAULT_TIMEOUT_SEC):
    with headless.HeadlessOracleClient(stderr_path=stderr) as client, replay_worker.driver(worker_timeout) as run:
        yield Runner(client, run)


def replay(config: dict, actions: list[dict], out_dir: Path, *, run_id: str) -> dict:
    with runner() as session:
        return session.play(config, out_dir, run_id=run_id, policy="scripted", script=actions, limit=len(actions))


def summary(report: dict) -> dict:
    last = report["frames"][-1]["observed"] if report["frames"] else {}
    return {**{k: report[k] for k in ("id", "status", "outcome", "error", "first_divergence", "audit")},
            "steps": len(report["actions"]), **{k: last.get(k) for k in ("act", "floor", "phase", "combat_index")}}


def lobby_options(parser: argparse.ArgumentParser):
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--seed")
    source.add_argument("--daily-date", help="server date (YYYY-MM-DD); rolls the entire Daily lobby")
    parser.add_argument("--ascension", type=int)
    parser.add_argument("--game-mode", choices=("Standard", "Dread", "Blitz"))
    parser.add_argument("--custom", action="store_true", help="use the custom lobby even with no modifiers")
    parser.add_argument("--modifier", action="append", default=[], metavar="ID[:CHARACTER]")
    return source


def lobby_input(args: argparse.Namespace, *, party: bool = False) -> dict:
    """Translate user defaults once. Neither engine fills in missing wire fields."""
    if args.daily_date is not None:
        if args.ascension is not None or args.game_mode or args.custom or args.modifier or (
                args.characters if party else args.character):
            raise ValueError("Daily determines characters, ascension and modifiers")
        config = {"game_mode": "Daily", "daily_date": args.daily_date}
        if party:
            config["player_count"] = args.player_count
    else:
        mode = args.game_mode or "Standard"
        level = args.ascension if args.ascension is not None else (10 if mode == "Dread" else 0)
        if party:
            if args.player_count is not None:
                raise ValueError("--player-count requires --daily-date")
            config = dict(seed=args.seed, characters=args.characters, game_mode=mode, ascension=level)
        else:
            config = seeded(args.seed, args.character or "IRONCLAD", level, mode)
        if args.custom or args.modifier:
            mods = []
            for entry in args.modifier:
                key, sep, char = entry.upper().partition(":")
                mods.append({"id": key, **({"character": char} if sep else {})})
            config.update(is_custom=True, modifiers=mods)
    run_evidence.validate_config(config, party=party)
    return config


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    src = lobby_options(ap)
    src.add_argument("--recording", type=Path)
    src.add_argument("--replay", type=Path, help="re-execute only the recorded config and concrete actions")
    ap.add_argument("--resume", type=Path, help="continuation of a UI recording")
    ap.add_argument("--character")
    ap.add_argument("--profile", type=Path, help="explicit account unlocks and discovered acts (JSON)")
    ap.add_argument("--policy", choices=tuple(p for p in run_policy.POLICIES if p != "scripted"), default="survival")
    ap.add_argument("--max-nodes", type=int, default=1000, help="search submissions per battle")
    ap.add_argument("--max-depth", type=int, default=80, help="search command depth per battle")
    ap.add_argument("--worker-timeout", type=float, default=replay_worker.DEFAULT_TIMEOUT_SEC,
                    help="seconds per Lean request including combat search (default: %(default)s)")
    ap.add_argument("--policy-seed", type=int, default=0)
    ap.add_argument("--coverage", type=Path, help="priorities produced by run_coverage.priorities")
    ap.add_argument("--limit", type=int, default=2500)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--id", default=uuid4().hex)
    args = ap.parse_args()
    if not math.isfinite(args.worker_timeout) or args.worker_timeout <= 0:
        ap.error("--worker-timeout must be finite and positive")
    if args.resume and not args.recording:
        ap.error("--resume requires --recording")
    if (args.recording or args.replay) and (args.character or args.ascension is not None or args.game_mode
                                           or args.custom or args.modifier):
        ap.error("recorded inputs already include the original lobby")
    if args.profile and (args.recording or args.replay):
        ap.error("recorded inputs already include the original profile")
    if args.recording:
        config, script = run_script.recording_script(args.recording, args.resume)
    elif args.replay:
        original = json.loads(args.replay.read_bytes())
        config, script = original["config"], original["actions"]
    else:
        try:
            config, script = lobby_input(args), None
        except ValueError as exc:
            ap.error(str(exc))
    if args.profile:
        config["ui_unlock_state"] = json.loads(args.profile.read_bytes())
    coverage = json.loads(args.coverage.read_bytes()) if args.coverage else None
    with runner(worker_timeout=args.worker_timeout) as session:
        report = session.play(config, args.out_dir, run_id=args.id, policy="scripted" if script is not None else args.policy,
                              policy_seed=args.policy_seed, limit=args.limit, recording=bool(args.recording),
                              script=script, coverage=coverage, max_nodes=args.max_nodes, max_depth=args.max_depth)
    print(json.dumps(summary(report), ensure_ascii=False))
    return int(report["status"] != "MATCH")


if __name__ == "__main__":
    raise SystemExit(main())
