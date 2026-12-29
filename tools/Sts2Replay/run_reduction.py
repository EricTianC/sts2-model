"""Reduce and re-certify a divergent continuous run from its real starting seed."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import tempfile
import uuid
import zlib
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, replay_compare, replay_worker
    from .run_decisions import key as _json
else:
    import differential
    import replay_compare
    import replay_worker
    from run_decisions import key as _json

Record = dict[str, Any]
WITNESS_SCHEMA = "sts2.run-witness.v1"


def _executors():
    # Clustering archived runs doesn't need the live differential driver.
    if __package__:
        from . import run_differential, run_evidence
    else:
        import run_differential
        import run_evidence
    return run_differential.replay, run_evidence.validate


def _digest(value: Any) -> str:
    return hashlib.sha256(_json(value).encode()).hexdigest()


def _first(report: Record) -> int:
    if report.get("status") != "DIVERGED":
        raise ValueError("a DIVERGED run is required, not " + str(report.get("status")))
    first = report.get("first_divergence")
    if not isinstance(first, dict) or type(first.get("step")) is not int or not first.get("category"):
        raise ValueError("missing first divergence")
    for step, frame in enumerate(report["frames"]):
        action = report["actions"][step - 1] if step else None
        if type(frame["step"]) is not int or frame["step"] != step or _json(frame["action"]) != _json(action):
            raise ValueError("non-contiguous action evidence")
        if frame["differences"]:
            if first["step"] != step or any(_json(first[k]) != _json(frame["differences"][0][k])
                                            for k in ("path", "observed", "predicted")):
                raise ValueError("declared mismatch is not the first difference")
            return step
    raise ValueError("no divergent checkpoint")


def _site(view: Record, path: str) -> Record:
    # A power slot, creature ID, offer index or legal-list length alone is not an identity.
    site = {k: view[k] for k in ("phase", "encounter", "event", "offers", "rewards", "stock", "treasure")
            if k in view}
    state = view["state"]
    site["actors"] = {cid: [c["model"], c.get("monster", {}).get("next_move_id"),
                            [p["entry"] for p in c.get("powers", [])]]
                      for cid, c in state.get("creatures", {}).items()}
    if path.startswith("legal") or any(a["kind"] == "answer_choice" for a in view["legal"]):
        site["legal"] = view["legal"]
    # Include ancestors of the divergent field, e.g. a relic's entry when its
    # counter is wrong, not the whole unrelated deck or seed-dependent state.
    item = view
    parents = []
    for part in path.replace("[", ".").replace("]", "").split("."):
        if isinstance(item, dict) and part in item:
            item = item[part]
        elif isinstance(item, list) and part.isdigit() and int(part) < len(item):
            item = item[int(part)]
            if isinstance(item, list):
                parents.append(item)
        else:
            break
        if isinstance(item, dict) and "entry" in item:
            parents.append({k: item[k] for k in ("entry", "upgrade", "applierId", "targetId") if k in item})
    site["parents"] = parents
    return site


def _trigger(frames: list[Record], step: int) -> list:
    # A choice can resume another choice. Pin its originating command too.
    start = step
    while start and frames[start]["action"]["kind"] == "answer_choice":
        start -= 1
    return [f["action"] for f in frames[start:step + 1]]


def signature(report: Record) -> str:
    """Cluster first failures independently of recording, seed and absolute step."""
    try:
        step = _first(report)
        frames = report["frames"]
        first = report["first_divergence"]
        delta = {k: first[k] for k in ("category", "path", "observed", "predicted")}
        sites = [_site(frames[i]["observed"], first["path"]) for i in range(max(0, step - 1), step + 1)]
        sites.append(_site(frames[step]["predicted"], first["path"]))
        config = report["config"]
        setup = frames[0]["observed"].get("setup", config)
        profile = [setup["character"], config["game_mode"], setup["ascension"]]
        if "modifiers" in setup:
            profile.append(setup["modifiers"])
        return _digest([profile, delta, _trigger(frames, step), sites])
    except (KeyError, IndexError, TypeError, AttributeError) as exc:
        raise ValueError(f"malformed first divergence: {exc}") from exc


def _branch(view: Record) -> Record:
    state = view["state"]
    return {
        "location": {k: view[k] for k in ("act", "floor", "coord", "combat_index", "phase", "terminal",
                                          "setup", "encounter", "event", "grant", "choices_remaining", "offers", "stock", "treasure", "rewards") if k in view},
        "choices": [a for a in view["legal"] if a["kind"] == "answer_choice"],
        "run": {k: state[k] for k in ("rng", "seed_u64", "room_cursors", "visited", "round_number", "current_side")
                if k in state},
        "player": {k: state["player"][k] for k in ("rng", "rarity_bits", "potion_bits") if k in state.get("player", {})},
        "players": {pid: p["player_rng_set"] for pid, p in state.get("players", {}).items()},
        "monsters": {cid: [c["model"], c.get("monster")] for cid, c in state.get("creatures", {}).items()},
    }


def _cause(frames: list[Record], step: int) -> str:
    # Every predecessor matched. Preserve the ordered stream/branch transitions
    # *and their consumers*, even if counters later reconverge. Only stuttering
    # actions may disappear. At the trigger require both complete views exactly.
    route = []
    previous = None
    for i in range(step + 1):
        frame = frames[i]
        branch = _digest(_branch(frame["observed"]))
        if previous != branch:
            route.append((frame["action"], branch))
            previous = branch
    closing = [[frames[i]["observed"], frames[i]["predicted"]] for i in range(max(0, step - 1), step + 1)]
    return _digest([route, _trigger(frames, step), closing])


def _binding(report: Record, trace: Path, validate) -> Record:
    issues = validate(report, trace)
    if issues or report["audit"].get("trusted") is not True:
        raise ValueError(f"untrusted native evidence: {issues}")
    root = signature(report)
    first = report["first_divergence"]
    step = first["step"]
    frames = report["frames"]
    prefix = hashlib.sha256()
    for i in range(step + 1):
        # Do not bind session-specific recorder seqs, timings or local paths.
        prefix.update(_json([frames[i][k] for k in ("action", "observed", "predicted", "differences")]).encode())
    return {"config": report["config"], "actions": report["actions"][:step], "first_divergence": first,
            "signature": root, "cause_sha256": _cause(frames, step), "frames_sha256": prefix.hexdigest(),
            "oracle": report["oracle"], "verifier": {k: v for k, v in report["verifier"].items() if k != "executable"}}


def _replay(target: Record, actions: list[Record], out_dir: Path, executors) -> tuple[Record, Record]:
    replay, validate = executors
    run_id = "reduce-" + uuid.uuid4().hex
    report = replay(target["config"], actions, out_dir, run_id=run_id)
    if report["status"] != "DIVERGED":
        raise ValueError(f"prefix replay returned {report['status']}: {report.get('error')}")
    actual = _binding(report, Path(report["trace_path"]), validate)
    if report["id"] != run_id or _json(actual["actions"]) != _json(actions):
        raise ValueError("replay did not execute the requested prefix exactly")
    for key in ("config", "oracle", "verifier", "signature", "cause_sha256"):
        if _json(actual[key]) != _json(target[key]):
            raise ValueError(f"first mismatch changed: {key}")
    return actual, report


def _minimize(target: Record, out_dir: Path, budget: int, executors) -> tuple[Record, Record]:
    # The last command is part of the causal signature. Try deleting every
    # preceding command at once, then ddmin complements down to singletons.
    initial = len(target["actions"])
    attempts = 0
    tried = set()
    granularity = 1
    minimal = initial <= 1
    while not minimal and attempts < budget:
        actions = target["actions"]
        n = len(actions) - 1
        for part in range(granularity):
            if attempts == budget:
                break
            lo, hi = n * part // granularity, n * (part + 1) // granularity
            trial = actions[:lo] + actions[hi:]
            candidate = _digest(trial)
            if candidate in tried:
                continue
            tried.add(candidate)
            attempts += 1
            with tempfile.TemporaryDirectory(dir=out_dir) as tmp:
                try:
                    target, _ = _replay(target, trial, Path(tmp), executors)
                except ValueError:
                    # An invalid script, different root, partial or failed replay
                    # never counts as a reproduction.
                    continue
            minimal = len(trial) == 1
            granularity = min(len(trial) - 1, max(1, granularity - 1))
            break
        else:
            minimal = granularity == n
            granularity = min(n, granularity * 2)
    return target, {"prefix_steps": initial, "deleted": initial - len(target["actions"]),
                    "deletion_trials": attempts, "budget": budget, "one_minimal": minimal}


def _combat_case(report: Record) -> Record:
    frame = report["frames"][-1]
    index = frame["observed"]["combat_index"]
    trace = Path(report["trace_path"])
    request, context = differential.prepare(trace, index)
    checkpoints = context["checkpoints"]
    seq = next(reversed(checkpoints))
    expected = dict(frame["differences"][0])
    expected["path"] = expected["path"].removeprefix("state.")
    if _json(checkpoints[seq]["observed"]) != _json(frame["observed"]["state"]):
        raise ValueError("last isolated checkpoint is not the divergent native decision")

    with replay_worker.driver() as run:
        def pinned(candidate):
            # The legacy witness reducer compares to a frozen observation; do
            # not let it delete commands that weren't deleted on the native end.
            if len(candidate["steps"]) != len(request["steps"]) or _json(candidate) != _json(request):
                raise ValueError("unverified standalone deletion")
            response = run(candidate)
            states = replay_compare.states(response)
            if response.get("error") or list(states) != list(checkpoints):
                raise ValueError("incomplete standalone checkpoint sequence")
            for at, state in states.items():
                if at != seq and replay_compare.compare_frame(checkpoints[at], state):
                    raise ValueError("earlier divergence in standalone combat")
            if _json(states[seq]) != _json(frame["predicted"]["state"]):
                raise ValueError("different standalone model transition")
            return response

        case = differential.witness_with_worker(trace, index, pinned)
    if case["seq"] != seq or _json(case["difference"]) != _json(expected):
        raise ValueError("different first standalone field")
    # Each replay exports its own uniquely named recording. The standalone
    # input, observations and verifier do not depend on that path.
    case.pop("source_file", None)
    return case


def _rooted(report: Record, reason: str) -> Record:
    frames = report["frames"]
    start = next((f["step"] for f in reversed(frames) if f["action"] and
                  f["action"]["kind"] in ("select_map_node", "reload_room", "advance_act")), 0)
    return {"status": "UNSUPPORTED", "kind": frames[-1]["observed"]["phase"], "reason": reason,
            "rooted_boundary_step": start, "boundary_sha256": _digest(frames[start]["observed"])}


def _isolate(report: Record) -> Record:
    if report["frames"][-1]["observed"]["phase"] != "combat":
        return _rooted(report, "room state cannot be restored independently; replay the seed through the recorded boundary")
    if not report["first_divergence"]["path"].startswith("state."):
        return _rooted(report, "the standalone combat protocol does not compare run decisions")
    try:
        return {"status": "ISOLATED", "kind": "combat", "case": _combat_case(report)}
    except (ValueError, KeyError, IndexError, TypeError, RuntimeError, OSError, EOFError, zlib.error) as exc:
        return _rooted(report, f"cannot certify a standalone combat: {exc}")


def _certify(target: Record, out_dir: Path, executors, reduction: Record) -> Record:
    certificates = []
    isolation = None
    for _ in range(2):
        actual, report = _replay(target, target["actions"], out_dir, executors)
        if _json(actual) != _json(target):
            raise ValueError("non-reproducible first divergence or matched prefix")
        extracted = _isolate(report)
        if isolation is not None and _json(extracted) != _json(isolation):
            extracted = _rooted(report, "standalone extraction differed between independent executions")
        isolation = extracted
        with (out_dir / (report["id"] + ".json")).open("rb") as saved:
            digest = hashlib.file_digest(saved, "sha256").hexdigest()
        certificates.append({"id": report["id"], "report_sha256": digest, "trace_sha256": report["trace_sha256"]})
    body = {"schema": WITNESS_SCHEMA, **target, "replay": "seed_prefix", "reduction": reduction,
            "certifications": certificates, "isolation": isolation}
    return {**body, "witness_sha256": _digest(body)}


def reduce(report: Record, out_dir: Path, *, trace_path: Path | None = None, budget: int = 32) -> Record:
    """Budget counts deletion trials only. Final dual executions are mandatory."""
    if type(budget) is not int or budget < 0:
        raise ValueError("deletion budget must be a nonnegative integer")
    if report.get("status") != "DIVERGED" or not (trace_path or report.get("trace_path")):
        raise ValueError("expected a DIVERGED run with native trace evidence")
    executors = _executors()
    target = _binding(report, trace_path or Path(report["trace_path"]), executors[1])
    out_dir.mkdir(parents=True, exist_ok=True)
    if budget and len(target["actions"]) > 1:
        with tempfile.TemporaryDirectory(dir=out_dir) as tmp:
            actual, _ = _replay(target, target["actions"], Path(tmp), executors)
            if _json(actual) != _json(target):
                raise ValueError("original prefix did not reproduce")
    target, reduction = _minimize(target, out_dir, budget, executors)
    reduction["source_trace_sha256"] = report["trace_sha256"]
    return _certify(target, out_dir, executors, reduction)


def verify(witness: Record, out_dir: Path) -> Record:
    """Rebuild evidence from the seed, never from a supplied observation or request."""
    body = dict(witness)
    if body.pop("witness_sha256", None) != _digest(body) or body.pop("schema", None) != WITNESS_SCHEMA:
        raise ValueError("invalid run witness schema or digest")
    certificates = body.pop("certifications")
    if (body.pop("replay") != "seed_prefix" or len(certificates) != 2
            or certificates[0]["id"] == certificates[1]["id"]):
        raise ValueError("expected a twice-certified seed prefix")
    isolation = body.pop("isolation")
    reduction = body.pop("reduction")
    out_dir.mkdir(parents=True, exist_ok=True)
    certified = _certify(body, out_dir, _executors(), reduction)
    if isolation["status"] == "ISOLATED" and _json(certified["isolation"]) != _json(isolation):
        raise ValueError("standalone witness did not reproduce")
    return certified


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    cmds = parser.add_subparsers(dest="command", required=True)
    for name in ("reduce", "verify"):
        sub = cmds.add_parser(name)
        sub.add_argument("input", type=Path, metavar="REPORT" if name == "reduce" else "WITNESS")
        sub.add_argument("--out", type=Path, required=True, help="directory for new evidence and witness.json")
        if name == "reduce":
            sub.add_argument("--trace", type=Path, help="relocated source recording")
            sub.add_argument("--budget", type=int, default=32, help="maximum dual replay deletion attempts")
    args = parser.parse_args()
    try:
        path = args.out / "witness.json"
        if path.exists():
            raise ValueError(f"refusing to overwrite {path}")
        source = json.loads(args.input.read_bytes())
        if not isinstance(source, dict):
            raise ValueError("expected a JSON object")
        if args.command == "reduce":
            witness = reduce(source, args.out, trace_path=args.trace, budget=args.budget)
        else:
            witness = verify(source, args.out)
        with path.open("x", encoding="utf-8") as dest:
            dest.write(_json(witness))
        isolation = witness["isolation"]
        if isolation["status"] == "ISOLATED":
            with (args.out / "combat.json").open("x", encoding="utf-8") as dest:
                dest.write(_json(isolation["case"]))
        print(_json({"witness": str(path), "signature": witness["signature"], "reduction": witness["reduction"],
                     "isolation": isolation["status"], "reason": isolation.get("reason")}))
        return 0
    except (ValueError, TypeError, KeyError, IndexError, RuntimeError, OSError, EOFError, zlib.error) as exc:
        print(exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
