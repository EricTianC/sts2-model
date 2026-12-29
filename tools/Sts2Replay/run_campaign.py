"""Archive continuous native/Lean runs under an existing campaign's version lock.

Only whole_runs/index.json is mutable. Publish immutable objects first and replace
that one index atomically under a writer lock. Interrupted writes can leave
unreferenced objects, never a half-ingested run. A pending recheck invalidates
prior results until a new replay has actually been admitted.
"""

from __future__ import annotations

import argparse
from collections import Counter
from contextlib import contextmanager
from copy import deepcopy
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
from typing import Any, Iterator
from uuid import uuid4

if __package__:
    from . import campaign_store, run_decisions, run_evidence, run_reduction
else:
    import campaign_store
    import run_decisions
    import run_evidence
    import run_reduction

Record = dict[str, Any]
_STATUSES = ("MATCH", "DIVERGED", "TRUNCATED", "UNSUPPORTED", "ORACLE_ERROR", "UNTRUSTED")
_INDEX = "sts2.run-campaign.v1"


def _encode(value: Any) -> bytes:
    return run_decisions.key(value).encode("utf-8")


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _path(root: Path, name: str) -> Path:
    path = root / name
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError(f"not a regular campaign file: {path}")
    return path


def _source(raw: str, source_dir: Path | None) -> Path:
    if not isinstance(raw, str):
        raise ValueError("missing native trace path")
    path = Path(raw)
    if ".." in path.parts or path.suffix != ".sts2rec":
        raise ValueError("invalid native trace path")
    if source_dir is not None or not path.is_absolute():
        base = (source_dir or Path.cwd()).resolve(strict=True)
        path = base / path
        if not path.is_relative_to(base):
            raise ValueError("native trace escapes source directory")
    if path.resolve(strict=True) != path or not path.is_file():
        raise ValueError("expected a regular native trace, not a link")
    return path


def _sync_dir(path: Path) -> None:
    fd = os.open(path, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _publish(path: Path, data: bytes | Path, *, digest: str | None = None) -> None:
    """Only the index (no digest) may be replaced. Never link to the input file."""
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            if isinstance(data, Path):
                with data.open("rb") as src:
                    shutil.copyfileobj(src, out)
            else:
                out.write(data)
            out.flush()
            os.fsync(out.fileno())
            if digest is None:
                tmp.replace(path)
            else:
                if isinstance(data, Path) and campaign_store.digest(tmp) != digest:
                    raise ValueError("native trace digest mismatch")
                tmp.chmod(0o444)
                try:
                    os.link(tmp, path)
                except FileExistsError:
                    if campaign_store.digest(path) != digest:
                        raise ValueError(f"corrupt immutable object {path}")
            _sync_dir(path.parent)
        finally:
            tmp.unlink(missing_ok=True)


class _Archive:
    def __init__(self, root: Path, verifier: Record):
        self.verifier = verifier
        meta = campaign_store.read_json(_path(root, "campaign.json"))
        if meta.get("schema") != "sts2.campaign.v1":
            raise ValueError("not an initialized campaign")
        self.oracle = meta["oracle"]
        campaign_store.assert_identity_match(self.oracle, self.oracle)
        self.base = root / "whole_runs"
        if self.base.is_symlink():
            raise ValueError("linked whole-run archive")
        self.base.mkdir(exist_ok=True)
        self.index = _path(self.base, "index.json")
        self.runs: Record = {}
        if self.index.exists():
            doc = campaign_store.read_json(self.index)
            checksum = doc.pop("sha256")
            if (checksum != _sha(_encode(doc)) or doc["schema"] != _INDEX
                    or doc["oracle"] != self.oracle):
                raise ValueError("corrupt or incompatible whole-run index")
            self.runs = doc["runs"]
        else:
            if any(p.is_dir() for p in self.base.iterdir()):
                raise ValueError("missing whole-run index")
            self.commit()
            _sync_dir(root)

    def commit(self) -> None:
        doc = {"schema": _INDEX, "oracle": self.oracle, "runs": self.runs}
        _publish(self.index, _encode({**doc, "sha256": _sha(_encode(doc))}))

    def path(self, kind: str, digest: str) -> Path:
        if not isinstance(digest, str) or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("invalid whole-run object digest")
        directory = self.base / kind
        if directory.is_symlink():
            raise ValueError(f"linked {kind} directory")
        if not directory.exists():
            directory.mkdir()
            _sync_dir(self.base)
        return _path(directory, digest + (".sts2rec" if kind == "traces" else ".json"))

    def put(self, kind: str, value: Record) -> str:
        data = _encode(value)
        digest = _sha(data)
        _publish(self.path(kind, digest), data, digest=digest)
        return digest

    def get(self, kind: str, digest: str) -> Record:
        data = self.path(kind, digest).read_bytes()
        if _sha(data) != digest:
            raise ValueError(f"corrupt {kind} object: {digest}")
        return json.loads(data)

    def trace(self, report: Record) -> Path | None:
        if report["trace_sha256"] is None:
            return None
        return self.path("traces", report["trace_sha256"])

    def check_oracle(self, oracle: Record) -> None:
        if not isinstance(oracle, dict):
            raise ValueError("missing oracle identity")
        campaign_store.assert_identity_match(self.oracle, oracle)
        if any(v is not None and oracle.get(k) != v for k, v in self.oracle.items()):
            raise ValueError("campaign oracle identity mismatch")

    def check_header(self, report: Record) -> None:
        name = report.get("id")
        if (report.get("schema") != "sts2.run-differential.v1" or report.get("status") not in _STATUSES
                or not isinstance(name, str) or not name.strip() or Path(name).name != name or name == ".."
                or not isinstance(report.get("verifier"), dict)):
            raise ValueError("invalid whole-run report")
        oracle = report.get("oracle")
        if oracle or report["status"] != "ORACLE_ERROR":
            self.check_oracle(oracle)
        if (report.get("trace_sha256") is None) != (report.get("trace_path") is None):
            raise ValueError("incomplete native trace reference")
        if not _trusted(report) and report["status"] in ("MATCH", "DIVERGED"):
            raise ValueError("cannot admit an unaudited match or divergence")

    def validate(self, report: Record, *, historical: bool = False) -> None:
        trace = self.trace(report)
        if _trusted(report):
            if trace is None:
                raise ValueError("missing trusted native trace")
            issues = (run_evidence.inspect_archive(report, trace, self.verifier) if historical
                      else run_evidence.validate(report, trace))
            if issues != []:
                raise ValueError(f"invalid native evidence: {issues}")
        elif trace is not None and campaign_store.digest(trace) != report["trace_sha256"]:
            raise ValueError("corrupt quarantined trace")

    def observations(self, report: Record) -> Iterator[Record]:
        # Compare both recordings in one vocabulary, without editing historical
        # frames or accepting them as current Lean predictions.
        if run_evidence.projection_changed(report["verifier"], self.verifier):
            yield from run_evidence.reproject(self.trace(report))
        else:
            for frame in report["frames"]:
                yield frame["observed"]

    def store_trace(self, report: Record, source_dir: Path | None) -> None:
        trace = self.trace(report)
        if trace is not None:
            source = _source(report["trace_path"], source_dir)
            _publish(trace, source, digest=report["trace_sha256"])

    def admit(self, report: Record, source_dir: Path | None) -> str:
        self.store_trace(report, source_dir)
        self.validate(report)
        return self.put("reports", report)

    def load(self, digest: str, *, archived: bool = False) -> Record:
        report = self.get("reports", digest)
        self.check_header(report)
        self.validate(report, historical=archived or report["verifier"] != self.verifier)
        return report

    def existing(self, report: Record) -> str | None:
        self.check_header(report)
        if report["verifier"] != self.verifier:
            raise ValueError("stale run verifier")
        prior = self.runs.get(report["id"])
        if prior is not None:
            if prior["original"] != _sha(_encode(report)):
                raise ValueError(f"run ID already used: {report['id']}")
            return prior["original"]
        if _trusted(report) and any(r["capture_id"] == report["capture_id"] for r in self.runs.values()):
            raise ValueError("native capture already ingested under another ID")
        return None

    def ingest(self, report: Record, source_dir: Path | None) -> Record:
        prior = self.existing(report)
        if prior is not None:
            return {**_detail(self.load(prior), prior), "already_ingested": True}
        return self.register(report, self.admit(report, source_dir))

    def register(self, report: Record, digest: str) -> Record:
        detail = _detail(report, digest)
        self.runs[report["id"]] = {"original": digest, "capture_id": report.get("capture_id"),
                                   "checks": [], "promotions": {}, "pending": False}
        self.commit()
        return detail


@contextmanager
def _locked(root: Path) -> Iterator[_Archive]:
    fd = os.open(root, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield _Archive(root, run_evidence.verifier_identity())
    finally:
        os.close(fd)


def _trusted(report: Record) -> bool:
    return (report["status"] not in ("UNTRUSTED", "ORACLE_ERROR")
            and report["audit"]["trusted"] is True)


def _signature(report: Record) -> str | None:
    if report["status"] != "DIVERGED":
        return None
    return run_reduction.signature(report)


def _detail(report: Record, digest: str) -> Record:
    trace = report["trace_sha256"]
    return {"id": report["id"], "status": report["status"], "trusted": _trusted(report),
            "signature": _signature(report), "outcome": report.get("outcome"),
            "report_sha256": digest, "report_path": f"whole_runs/reports/{digest}.json",
            "trace_sha256": trace, "trace_path": f"whole_runs/traces/{trace}.sts2rec" if trace else None}


def ingest(root: Path, report: Record, *, source_dir: Path | None = None) -> Record:
    """Admit a scheduler result. Confine external input with source_dir as the CLI does."""
    with _locked(root) as archive:
        return archive.ingest(report, source_dir)


def ingest_batch(root: Path, report: Record, *, source_dir: Path) -> Record | None:
    """One independent replay per trusted batch result, outside the index lock."""
    if not _trusted(report):
        ingest(root, report, source_dir=source_dir)
        return None
    if __package__:
        from . import run_coverage
    else:
        import run_coverage

    # collect checks the live verifier, trace digest and independent Lean replay.
    # Another lane may publish this ID or capture while the replay is running.
    source = _source(report["trace_path"], source_dir)
    coverage = run_coverage.collect(report, trace_path=source)
    with _locked(root) as archive:
        prior = archive.existing(report)
        if prior is None:
            # Publication hashes the copied bytes again before linking them.
            archive.store_trace(report, source_dir)
            archive.register(report, archive.put("reports", report))
        elif (campaign_store.digest(archive.path("reports", prior)) != prior
              or campaign_store.digest(archive.trace(report)) != report["trace_sha256"]):
            raise ValueError(f"corrupt archived run: {report['id']}")
    return coverage


def _verdict(archive: _Archive, original: Record, replay: Record) -> str:
    if not _trusted(replay):
        return "QUARANTINED"
    if any(replay[k] == original[k] for k in ("id", "capture_id", "trace_sha256")):
        raise ValueError("recheck reused native evidence")
    if (replay["oracle"] != original["oracle"] or _encode(replay["config"]) != _encode(original["config"])
            or _encode(replay["actions"]) != _encode(original["actions"][:len(replay["actions"])])):
        raise ValueError("recheck changed the pinned oracle, configuration or script")
    old, new = original["frames"], replay["frames"]
    matched = 0
    for a, b in zip(archive.observations(original), archive.observations(replay)):
        if _encode(a) != _encode(b):
            return "NATIVE_CHANGED"
        matched += 1
    if matched != min(len(old), len(new)):
        raise ValueError("missing archived native decisions")
    same_end = len(old) == len(new) and len(replay["actions"]) == len(original["actions"])
    if replay["status"] == "DIVERGED":
        if (same_end and original["status"] == "DIVERGED" and _signature(original) == _signature(replay)
                and _encode(original["first_divergence"]) == _encode(replay["first_divergence"])):
            return "REPRODUCED"
        return "NEW_DIVERGENCE"
    if same_end and replay["status"] == "MATCH":
        return "MATCH"
    if (same_end and original["status"] == "DIVERGED" and replay["status"] == "TRUNCATED"
            and all(f["predicted"] is not None and not f["differences"] for f in new)):
        return "PREFIX_VERIFIED"
    return "INCOMPLETE"


def _original(archive: _Archive, run_id: str, *, archived: bool = False) -> Record:
    if run_id not in archive.runs:
        raise ValueError(f"unknown archived run: {run_id}")
    entry = archive.runs[run_id]
    original = archive.load(entry["original"], archived=archived)
    if original["id"] != run_id or original.get("capture_id") != entry["capture_id"]:
        raise ValueError("wrong report for indexed run")
    return original


def _check(archive: _Archive, original: Record) -> tuple[Record, Record]:
    if __package__:
        from . import run_differential
    else:
        import run_differential
    if not _trusted(original):
        raise ValueError("quarantined runs cannot be rechecked")
    entry = archive.runs[original["id"]]
    check_id = "check_" + uuid4().hex
    with run_differential.runner() as session, tempfile.TemporaryDirectory(dir=archive.base.resolve()) as tmp:
        # Refusing the wrong installation is not an interrupted attempt.
        # Preflight the very processes that will execute the recheck.
        archive.check_oracle(session.oracle)
        if session.verifier != archive.verifier:
            raise ValueError("stale recheck identity")
        entry["pending"] = True
        archive.commit()
        replay = session.play(deepcopy(original["config"]), Path(tmp), run_id=check_id,
                              policy="scripted", script=deepcopy(original["actions"]), limit=len(original["actions"]))
        archive.check_header(replay)
        if replay["id"] != check_id or replay["verifier"] != archive.verifier:
            raise ValueError("stale recheck identity")
        digest = archive.admit(replay, Path(tmp))
        detail = {**_detail(replay, digest), "original_id": original["id"], "verdict": _verdict(archive, original, replay)}
    entry["checks"].append(digest)
    entry["pending"] = False
    archive.commit()
    return replay, detail


def recheck(root: Path, run_id: str | None = None) -> Record:
    """Replay the exact saved decisions against both engines, not the historical verifier."""
    with _locked(root) as archive:
        if run_id is not None:
            return _check(archive, _original(archive, run_id))[1]
        results = []
        for name in archive.runs:
            original = _original(archive, name)
            results.append(_check(archive, original)[1] if _trusted(original)
                           else {"original_id": name, "verdict": "QUARANTINED"})
        return {"results": results, "verdicts": dict(Counter(r["verdict"] for r in results))}


def _eligible(archive: _Archive, original: Record, checked: Record, verifier: Record) -> str:
    if original["status"] not in ("MATCH", "DIVERGED") or checked["verifier"] != verifier:
        raise ValueError("promotion requires a current independent recheck of a match or divergence")
    verdict = _verdict(archive, original, checked)
    if verdict not in ("MATCH", "REPRODUCED", "PREFIX_VERIFIED"):
        raise ValueError(f"ineligible recheck: {verdict}")
    return verdict


def _witness(archive: _Archive, entry: Record, original: Record, first: Record, second: Record,
             verifier: Record) -> Record:
    verdict = _eligible(archive, original, first, verifier)
    if (_eligible(archive, original, second, verifier) != verdict
            or any(first[k] == second[k] for k in ("id", "capture_id", "trace_sha256"))
            or first["outcome"] != second["outcome"]
            or any(_encode(a[k]) != _encode(b[k]) for a, b in zip(first["frames"], second["frames"], strict=True)
                   for k in ("predicted", "differences"))):
        raise ValueError("independent replays were not deterministic")
    return {"schema": "sts2.run-regression.v1", "id": original["id"], "verdict": verdict,
            "original_report": entry["original"], "signature": _signature(original),
            "config": first["config"], "actions": first["actions"], "oracle": first["oracle"],
            "verifier": verifier, "status": first["status"], "first_divergence": first["first_divergence"],
            "outcome": first["outcome"], "reports": entry["checks"][-2:],
            "traces": [first["trace_sha256"], second["trace_sha256"]],
            "captures": [first["capture_id"], second["capture_id"]]}


def promote(root: Path, run_id: str) -> Record:
    """Certify a pinned, rechecked counterexample or match via another independent replay."""
    with _locked(root) as archive:
        original = _original(archive, run_id)
        entry = archive.runs[run_id]
        if entry["pending"] or not entry["checks"]:
            raise ValueError("a completed recheck is required before promotion")
        first = archive.load(entry["checks"][-1])
        _eligible(archive, original, first, archive.verifier)
        second, detail = _check(archive, original)
        witness = _witness(archive, entry, original, first, second, archive.verifier)
        digest = archive.put("witnesses", witness)
        entry["promotions"][detail["report_sha256"]] = digest
        archive.commit()
        return {**witness, "witness_path": f"whole_runs/witnesses/{digest}.json"}


def _cluster(groups: Record, report: Record, name: str) -> None:
    signature = _signature(report)
    if signature:
        group = groups.setdefault(signature, {"first_divergence": report["first_divergence"], "ids": []})
        group["ids"].append(name)


def _latest(archive: _Archive, original: Record, row: Record) -> tuple[Record | None, list]:
    entry = archive.runs[original["id"]]
    if entry["pending"]:
        row["verdict"] = "PENDING"
        return None, []
    current = original
    witnesses = []
    if entry["checks"]:
        digest = entry["checks"][-1]
        current = archive.load(digest, archived=True)
        row["check"] = _detail(current, digest)
        row["verdict"] = _verdict(archive, original, current)
        witness_digest = entry["promotions"].get(digest)
        if witness_digest:
            witness = archive.get("witnesses", witness_digest)
            first = archive.load(entry["checks"][-2], archived=True)
            expected = _witness(archive, entry, original, first, current, current["verifier"])
            if _encode(witness) != _encode(expected):
                raise ValueError("invalid promotion evidence")
            if current["verifier"] == archive.verifier:
                row["witness_path"] = f"whole_runs/witnesses/{witness_digest}.json"
                if current["status"] == "MATCH":
                    witnesses.append((first, archive.trace(first)))
    if current["verifier"] != archive.verifier:
        row["verdict"] = "STALE"
        return None, []
    return current, witnesses


def _summary(archive: _Archive, coverage: bool) -> Record:
    groups, current_groups, rows = {}, {}, []
    counts = Counter({s: 0 for s in _STATUSES})
    current_counts = counts.copy()
    totals = Counter(runs=len(archive.runs), trusted_match=0, trusted_partial=0, quarantined=0,
                     victory=0, defeat=0, promoted=0, stale=0, pending=0)

    def collect() -> Iterator[Record]:
        for name, entry in archive.runs.items():
            # Inspect sealed evidence offline. collect() below separately runs
            # the live verifier for every source of current coverage.
            original = _original(archive, name, archived=True)
            row = _detail(original, entry["original"])
            rows.append(row)
            counts[original["status"]] += 1
            if not _trusted(original):
                totals["quarantined"] += 1
            elif original["status"] == "MATCH":
                totals["trusted_match"] += 1
                totals[original["outcome"]] += 1
            else:
                totals["trusted_partial"] += 1
            _cluster(groups, original, name)
            current, witnesses = _latest(archive, original, row)
            if current is None:
                totals[row["verdict"].lower()] += 1
                continue
            current_counts[current["status"]] += 1
            if _trusted(current):
                totals["promoted"] += int("witness_path" in row)
                _cluster(current_groups, current, name)
                if coverage:
                    yield run_coverage.collect(current, trace_path=archive.trace(current), witnesses=witnesses)

    result = {"schema": "sts2.run-campaign-summary.v1", "oracle": archive.oracle, "verifier": archive.verifier,
              "runs": rows, "signatures": groups, "current_signatures": current_groups}
    if coverage:
        if __package__:
            from . import run_coverage
        else:
            import run_coverage
        result["coverage"] = run_coverage.merge(collect())
        result["priorities"] = run_coverage.priorities(result["coverage"])
    else:
        list(collect())
    totals.update({name.lower(): n for name, n in counts.items()})
    return {**result, "totals": dict(totals), "status_counts": dict(counts),
            "current_status_counts": dict(current_counts)}


def summary(root: Path, *, coverage: bool = True) -> Record:
    """Keep ingest totals immutable; current roots and coverage use only the live verifier."""
    with _locked(root) as archive:
        return _summary(archive, coverage)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="cmd", required=True)
    for cmd in ("ingest", "recheck", "summary", "promote"):
        p = commands.add_parser(cmd)
        p.add_argument("--dir", required=True, type=Path)
        if cmd == "ingest":
            p.add_argument("--report", required=True, type=Path)
            p.add_argument("--source-dir", type=Path, help="trace root (default: report directory)")
        elif cmd == "summary":
            p.add_argument("--no-coverage", action="store_true")
        elif cmd == "recheck":
            target = p.add_mutually_exclusive_group(required=True)
            target.add_argument("--all", action="store_true")
            target.add_argument("--id")
        else:
            p.add_argument("--id", required=True)
    args = parser.parse_args(argv)
    try:
        if args.cmd == "ingest":
            result = ingest(args.dir, campaign_store.read_json(args.report), source_dir=args.source_dir or args.report.parent)
        elif args.cmd == "summary":
            result = summary(args.dir, coverage=not args.no_coverage)
        elif args.cmd == "recheck":
            result = recheck(args.dir, args.id)
        else:
            result = promote(args.dir, args.id)
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, EOFError) as exc:
        print(f"whole-run campaign: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
