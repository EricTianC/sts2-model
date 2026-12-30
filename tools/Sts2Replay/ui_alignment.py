"""Reassess a local ui_fidelity capture directory. Never start a worker or alter its evidence."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path

from . import calibration as cal, campaign_store, oracle_audit, run_decisions, ui_fidelity
from .ui_decisions import Decisions
from .ui_rules import Frame, Rules, verdict, _NOTIFICATIONS


class Episodes:
    """Explain strict runs without stretching them to the next matching event."""

    def __init__(self):
        self.segments = []
        self._slots = []
        self._actions = set()

    def observe(self, slot: dict, left: Frame | None, right: Frame | None) -> None:
        if slot["bucket"] != "unexplained_frames":
            self.close()
            return
        self._slots.append(slot)
        for _, event in (left, right):
            action = event["payload"].get("action")
            if action and "action_class" in action:
                self._actions.add(action["action_class"])

    def close(self) -> None:
        if not self._slots:
            return
        slots = self._slots
        ui = [(s["event_kind"], s["combat_index"], s["ui_step"]) for s in slots]
        host = [(s["oracle_event_kind"], s["oracle_combat_index"], s["oracle_step"]) for s in slots]
        fields = sorted({field for s in slots for field in s.get("same_position_state_fields", ())})
        keys = sorted({k for s in slots for side in ("ui_only_keys", "oracle_only_keys")
                       for k in s["first_unexplained"].get(side, ())})
        if ui != host:
            effects = [[p for p in positions if p[0] not in _NOTIFICATIONS] for positions in (ui, host)]
            cause = "effect_order" if effects[0] != effects[1] else "notification_timing"
        elif fields:
            cause = "same_position_state"
        elif keys and all("payload_values" not in s["categories"] for s in slots):
            cause = "payload_keys"
        else:
            cause = "payload_values"
        self.segments.append(dict(ui_seq=slots[0]["ui_seq"], oracle_seq=slots[0]["oracle_seq"], slots=len(slots),
                                  signal=cause, actions=sorted(self._actions), fields=fields, missing_keys=keys,
                                  ui=ui, oracle=host))
        slots.clear()
        self._actions.clear()


def _equal(actual, expected, name: str) -> None:
    if run_decisions.key(actual) != run_decisions.key(expected):
        raise ValueError(f"inconsistent {name}")


def _bound(path: Path, descriptor: dict) -> Path:
    if campaign_store.digest(path) != descriptor["sha256"]:
        raise ValueError(f"content digest changed: {path}")
    return path


def _headers(paths: list[Path], trace: Path, report: dict) -> dict:
    meta = next(cal._rows(trace))["version_metadata"]
    cal._identity(report["oracle_runtime"], meta["runtime"])
    _equal(meta["patch_ledger"]["hash"], report["patch_ledger_hash"], "patch identity")
    _equal(meta["oracle_version"], report["oracle_version"], "host version")
    if report["version_match"] is not True or oracle_audit.terminal_health_issues(report["export"]["oracle_audit"]):
        raise ValueError("unhealthy native export")
    if len(paths) not in (1, 2) or (len(paths) == 2 and report["route"] is not True):
        raise ValueError("expected one recording and at most one route continuation")
    for index, path in enumerate(paths):
        first = next(cal._rows(path))
        desktop = first["version_metadata"]
        if ("oracle_kind" in desktop or first["session_id"].startswith("headless_")
                or first["schema"] != "sts2_ideal.recorder.v2" or desktop["schema_health"]["ok"] is not True
                or desktop["version_match"] is not True or desktop["assembly_match"] is not True):
            raise ValueError("expected healthy original RecorderMod v2 source")
        _equal(first["session_id"], report["resume_session" if index else "ui_session"], "desktop identity")
        _equal(desktop["recorder_version"], report["recorder_version"], "recorder version")
        cal._identity(desktop["runtime"], report["runtime"])
        cal._identity(desktop["runtime"], meta["runtime"])
        if not index:
            _equal(cal._reset(first), report["reset"], "launch inputs")
        elif first["event_kind"] != "run_initialized_from_save":
            raise ValueError("expected continuation from save")
    return meta


def _capture(path: Path, report: dict) -> dict:
    if report["schema"] != "sts2.ui-fidelity.v1" or report["recorder_schema"] != "sts2_ideal.recorder.v2":
        raise ValueError("unsupported capture schema")
    sources = [_bound(Path(item["path"]), item) for item in report["sources"]]
    trace = _bound(path.with_name("oracle.ndjson"), report["trace"])
    _bound(path.with_name("frames.jsonl"), report["ledger"])
    meta = _headers(sources, trace, report)
    replay = {k: report[k] for k in ("reset", "inputs", "capture_id", "export", "pristine_potion_vars", "recorder_schema")}
    replay["combats"] = []
    original = cal._route_rows(sources[0], sources[1] if len(sources) == 2 else None, replay)
    native = cal._native_rows(trace, replay, meta, None)
    rules, decisions, episodes = Rules(report["pristine_potion_vars"]), Decisions(), Episodes()
    ledger = hashlib.sha256()

    def observe(slot, ui, host):
        # Same byte encoding as ui_fidelity. Even one changed strict slot invalidates the pair.
        ledger.update((json.dumps(slot, ensure_ascii=False) + "\n").encode())
        episodes.observe(slot, ui, host)
        rules.observe(ui, host)

    cal._compare(decisions.desktop(original), decisions.native(native), replay, observe=observe)
    episodes.close()
    _equal(ledger.hexdigest(), report["ledger"]["sha256"], "strict ledger")
    _equal("diverged" if replay["first_divergence"] else "match", report["status"], "runtime status")
    _equal(replay.get("resume"), report.get("resume"), "reload offsets")
    _equal(len(replay["combats"]), report["export"]["combat_count"], "combat count")
    # Short-run reports also have translation counters, not part of the
    # setup/end timeline. The native auditor checks actual commands above.
    timeline = report["combats"]
    if not report["route"]:
        timeline = [{k: v for k, v in b.items() if k not in ("actions", "choices")} for b in timeline]
    _equal(replay["combats"], timeline, "combat timeline")
    for key in ("native_decisions", "frames_total", "frames_matched", "unexplained_frames", "missing_ui_frames",
                "missing_oracle_frames", "presentation_only_frames", "unexplained_episodes", "ui_only_events",
                "oracle_only_events", "ui_shared_events", "oracle_shared_events", "ignoring_presentation"):
        _equal(replay[key], report[key], key)
    rule, outcome = rules.finish()
    if report["route"]:
        _equal(outcome["run"]["oracle"], report["terminal"], "route terminal")
    decision = decisions.finish()
    _equal(sum(decision["counts"].values()) + decision["terminal_observations"],
           len(replay["native_decisions"]), "native decision denominator")
    runtime = {"status": "match" if report["status"] == "match" else "different",
               "strict": ui_fidelity._totals([report])["strict"]}
    result = dict(route=report["route"], sources=[s["sha256"] for s in report["sources"]],
                  trace=report["trace"]["sha256"], ledger=ledger.hexdigest(), report=campaign_store.digest(path),
                  runtime=runtime, decision=decision, episodes=episodes.segments)
    for axis, parts in (("rule", rule), ("outcome", outcome)):
        result[axis] = dict(status=verdict(Counter(m["status"] for m in parts.values())), **parts)
    return result


def _total(cases: list[dict]) -> dict:
    result = {}
    for axis in ("runtime", "rule", "decision", "outcome"):
        statuses = Counter(case[axis]["status"] for case in cases)
        result[axis] = dict(status=verdict(statuses), captures=statuses)
    result["runtime"]["strict"] = Counter()
    for case in cases:
        result["runtime"]["strict"].update(case["runtime"]["strict"])
    for axis, parts in (("rule", ("events", "order", "boundaries", "history_rng")),
                        ("outcome", ("combats", "run")), ("decision", (None, "menus", "resources"))):
        for part in parts:
            counts, by_kind = Counter(), defaultdict(Counter)
            for case in cases:
                measure = case[axis][part] if part else case[axis]
                counts.update(measure["counts"])
                for kind, values in measure["by_kind"].items():
                    by_kind[kind].update(values)
            target = result[axis].setdefault(part, {}) if part else result[axis]
            target.update(counts=counts, by_kind=by_kind)
    for key in ("unpaired_desktop", "reasons"):
        result["decision"][key] = sum((Counter(c["decision"][key]) for c in cases), Counter())
    result["decision"]["terminal_observations"] = sum(c["decision"]["terminal_observations"] for c in cases)
    result["episodes"] = Counter(e["signal"] for c in cases for e in c["episodes"])
    return result


def analyze(directory: Path) -> dict:
    paths = sorted(directory.glob("*/report.json"), key=lambda p: int(p.parent.name.split("-", 1)[0]))
    reports = [campaign_store.read_json(p) for p in paths]
    for report in reports:
        if report["status"] in ("match", "diverged") and (
                "unexplained_episodes" not in report
                or "same_position_state_fields" not in report["ignoring_presentation"]):
            raise ValueError("incomplete strict ledger; capture with the current ui_fidelity")
    summary = ui_fidelity._summary(reports)  # rejects reused sources and pooled runtime identities
    _equal(summary, campaign_store.read_json(directory / "summary.json"), "capture manifest")
    cases, excluded = [], Counter()
    for path, report in zip(paths, reports):
        if report["status"] not in ("match", "diverged"):
            excluded[report["status"]] += 1
            continue
        cases.append(_capture(path, report))
    return dict(schema="sts2.ui-alignment.v1", identity=summary["identity"], excluded=excluded,
                total=_total(cases), captures=cases)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Original ui_fidelity --output directory")
    parser.add_argument("--output", type=Path, required=True, help="New JSON report; never overwrites evidence")
    args = parser.parse_args()
    report = analyze(args.directory)
    with args.output.open("x", encoding="utf-8") as out:
        json.dump(report, out, ensure_ascii=False, indent=2)
    total = report["total"]
    axes = {name: total[name]["status"] for name in ("runtime", "rule", "decision", "outcome")}
    print(json.dumps(dict(captures=len(report["captures"]), excluded=report["excluded"], **axes)))
    return int(bool(report["excluded"]) or any(status != "match" for status in axes.values()))


if __name__ == "__main__":
    raise SystemExit(main())
