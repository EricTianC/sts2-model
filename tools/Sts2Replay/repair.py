"""Offline evidence for repairs. A signature groups symptoms, never proves a shared cause."""

from __future__ import annotations

import hashlib
import json
import re
import shlex
from pathlib import Path
from typing import Any

if __package__:
    from . import batch_evidence
else:
    import batch_evidence

ROOT = Path(__file__).resolve().parents[2]
Record = dict[str, Any]
FAILURES = ("DIVERGED", "UNSUPPORTED", "LEAN_TIMEOUT")
MODEL_LAYERS = ("content", "shared_rule", "lifecycle", "structural_gap")
OTHER_LAYERS = ("protocol", "oracle", "scenario", "timeout", "unknown")


def diagnosis_prompt(sid: str, hits: int, revision: int = 0) -> list[str]:
    template = {"sig_id": sid, "hit_count": hits, "revision": revision,
                "layer": "", "cause": "", "finding": "", "plan": ""}
    return [
        "## 只输出一个 JSON 对象，不改源码。签名是症状，不等于根因。",
        json.dumps(template, ensure_ascii=False),
        f"layer 选 {' / '.join(MODEL_LAYERS + OTHER_LAYERS)}。cause 用稳定的小写 snake_case 根因名；"
        "finding 写首个错误检查点、观测/预测或错误证据；plan 写验证或证伪办法。不要把后续报错当首因。",
        "核对全组。证据缺失或组内根因不同选 unknown，列出拆分依据；协议恢复、非法构造、宿主或超时不得归给模型。",
        "模型归因还须提供 native（reference/sts2/下的完整仓库相对 .cs:行号）、transition（触发条件、时序、写入）、"
        "change 和 retain（两个 JSON 对象，键为 Sts2Model/...lean:行号，值为迁移或保留理由；无保留入口可用空对象）、"
        "positive（另一入口/内容的正例）、negative（不应触发的反例）。",
        "单项数值用 content，已有共享入口用 shared_rule，阶段/续体用 lifecycle。"
        "原版集中、Lean 分散补同一副作用或有旁路时必须选 structural_gap，另填 primitive 描述最小统一原语，"
        "确须新建模块时用 new_module 指定新文件路径，交主控裁决。",
    ]


def _require_text(obj: Record, *names: str) -> None:
    for name in names:
        if not isinstance(obj.get(name), str) or not obj[name].strip():
            raise ValueError(f"Missing text: {name}")


def _source(location: str, *, native: bool = False, check_line: bool = False) -> str:
    pattern = r"reference/sts2/(?:[\w.]+/)*[\w.]+\.cs" if native else r"Sts2Model/(?:\w+/)*\w+\.lean"
    match = re.fullmatch(f"({pattern}):([1-9][0-9]*)", location)
    if not match or ".." in Path(match[1]).parts:
        raise ValueError(f"Invalid source location: {location}")
    if check_line:
        path = ROOT / match[1]
        if path.resolve() != path or not path.is_file():
            raise ValueError(f"Missing source: {location}")
        with path.open("rb") as stream:
            if not any(i == int(match[2]) for i, _ in enumerate(stream, 1)):
                raise ValueError(f"Missing source line: {location}")
    return match[1]


def diagnosis(root: Path, rec: Record, *, check_lines: bool = False) -> Record:
    sid = rec["sig_id"]
    data = json.loads((root / "triage" / "reports" / f"{sid}.json").read_bytes())
    if (not isinstance(data, dict) or data.get("sig_id") != sid or type(data.get("hit_count")) is not int
            or type(data.get("revision")) is not int or data["revision"] != rec.get("revision", 0)
            or data["hit_count"] != rec["hit_count"]):
        raise ValueError(f"Wrong signature or stale sample count: {sid}")
    _require_text(data, "layer", "cause", "finding", "plan")
    if not re.fullmatch(r"[a-z][a-z0-9_]*", data["cause"]) or data["layer"] not in MODEL_LAYERS + OTHER_LAYERS:
        raise ValueError(f"Invalid cause or layer: {sid}")
    if data["layer"] in OTHER_LAYERS:
        return data
    if rec["kind"] not in ("DIVERGED", "UNSUPPORTED"):
        raise ValueError(f"Not a Lean replay failure: {sid}")
    _require_text(data, "native", "transition", "positive", "negative")
    _source(data["native"], native=True, check_line=check_lines)
    if data["positive"].strip() == data["negative"].strip():
        raise ValueError("Positive and negative witnesses must differ")
    for key in ("change", "retain"):
        sites = data.get(key)
        if not isinstance(sites, dict) or (key == "change" and not sites):
            raise ValueError(f"Expected source mapping: {key}")
        _require_text(sites, *sites)
        for site in sites:
            _source(site, check_line=check_lines)
    if data["change"].keys() & data["retain"].keys():
        raise ValueError("Conflicting migration and retention")
    if data["layer"] == "content" and (len(data["change"]) != 1 or
                                       not next(iter(data["change"])).startswith("Sts2Model/Content/")):
        raise ValueError("Content repairs require one content site; review shared rules or lifecycle")
    if data["layer"] == "structural_gap":
        _require_text(data, "primitive")
    if "new_module" in data:
        _require_text(data, "new_module")
        module = data["new_module"]
        if data["layer"] != "structural_gap" or not re.fullmatch(r"Sts2Model/(?:\w+/)*\w+\.lean", module):
            raise ValueError("New modules require a structural plan and an explicit Lean path")
        if check_lines and (ROOT / module).exists():
            raise ValueError(f"Already exists; cite an existing change site: {module}")
    return data


def sync_report(root: Path, rec: Record) -> bool:
    """A report is a hypothesis, never implementation permission."""
    if rec["status"] == "FIXED" and rec.get("review"):
        return False
    try:
        data = diagnosis(root, rec)
    except (OSError, ValueError) as exc:
        fields = {"status": "OPEN", "report_path": None, "layer": None, "cause": None,
                  "report_error": "missing report" if isinstance(exc, FileNotFoundError) else str(exc)}
    else:
        fields = {"status": "TRIAGED", "report_path": f"triage/reports/{rec['sig_id']}.json",
                  "layer": data["layer"], "cause": data["cause"], "report_error": None}
    changed = any(rec.get(k) != v for k, v in fields.items())
    rec.update(fields)
    return changed


def reopen(rec: Record) -> None:
    if rec["status"] == "FIXED":
        rec["revision"] = rec.get("revision", 0) + 1
    rec["status"] = "OPEN"
    for key in ("fixed_at_utc", "review", "assignment", "last_check"):
        rec.pop(key, None)


def sample(row: Record, path: str | None) -> Record:
    fd = row.get("first_divergence") or {}
    return {"id": row["id"], "trace_path": path, "status": row["status"],
            "audit": row.get("audit"), "stop_reason": row.get("stop_reason"),
            "signature": row.get("signature"), "seq": fd.get("seq"),
            "character": row.get("character"), "encounter": (row.get("spec") or {}).get("encounter")}


def has_evidence(root: Path, case: Record) -> bool:
    if not batch_evidence.trusted(case) or not case.get("trace_path") or not case.get("trace_sha256"):
        return False
    with (root / case["trace_path"]).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == case["trace_sha256"]


def historical_results(root: Path, entry: Record) -> Path:
    # A copied archive may still name the original directory in campaign.json.
    source = Path(entry["source_batch_dir"])
    if "rounds" in source.parts:
        local = root.joinpath(*source.parts[source.parts.index("rounds"):]) / "results.jsonl"
        if local.is_file():
            return local
    return source / "results.jsonl"


def samples(root: Path, meta: Record, sigs: dict[str, Record]) -> dict[str, list[Record]]:
    """Index all retained cases, including pre-index campaigns and downstream failures."""
    groups: dict[str, list[Record]] = {}
    for entry in meta["rounds"]:
        if "sample_index" in entry:
            rows = json.loads((root / entry["sample_index"]).read_bytes())
        else:
            rows = []
            with historical_results(root, entry).open(encoding="utf-8") as stream:
                for line in stream:
                    if not line.strip():
                        continue
                    row = json.loads(line)
                    rel = f"corpus/traces/{entry['round_label']}__{row['id']}.sts2rec"
                    if row["status"] in FAILURES or (root / rel).is_file():
                        rows.append(sample(row, rel))
            if len(rows) < entry["traces_kept"]:
                raise ValueError(f"Missing retained traces in legacy round {entry['round_label']}")
        for case in rows:
            eligible = "evidence_counts" not in entry or batch_evidence.trusted(case)
            key = case["signature"] if eligible and case["status"] in FAILURES else ""
            groups.setdefault(key, []).append(case)
    for rec in sigs.values():
        group = groups.setdefault(rec["signature"], [])
        group.extend(rec.get("discovered_samples", []))
        if rec["kind"] in FAILURES and len(group) < rec["hit_count"]:
            raise ValueError(f"Incomplete sample index for {rec['sig_id']}; restore original batch results")
    return groups


def verdict(case: Record, result: Record) -> str:
    """A later error is downstream only if the old checkpoint was actually compared."""
    if result["status"] in ("MISSING", "LEAN_TIMEOUT", "READ_ERROR"):
        return "BLOCKED"
    old = case["seq"]
    new = (result.get("first_divergence") or {}).get("seq")
    if old is not None:
        if old not in result["matched_seqs"]:
            if new != old:
                return "BLOCKED"
            return "STILL_FAILING" if result["signature"] == case["signature"] else "CHANGED"
        if new is not None:
            return "UNMASKED" if new > old else "BLOCKED"
    if result["status"] == "MATCH":
        return "VERIFIED"
    if result["status"] == "INCOMPLETE":
        return "PARTIAL"
    if result["signature"] == case["signature"]:
        return "STILL_FAILING"
    return "CHANGED"


def repro(path: Path) -> str:
    return shlex.join(["uv", "run", "python", "-m", "tools.Sts2Replay.differential", str(path), "--combat", "1"])


def make_task(root: Path, sigs: dict[str, Record], groups: dict[str, list[Record]],
              selected: list[str], files: list[str], *, approve_structure: bool = False) -> Record:
    """Only the controller selects the root-cause group and exact edit grants."""
    if not selected or not files:
        raise ValueError("repair requires --sig and --allow-file (repeat for a shared root cause)")
    for name in files:
        if name != "Sts2Model.lean" and not re.fullmatch(r"(?:Sts2Model|Sts2Proofs|Sts2Tests)/(?:\w+/)*\w+\.lean", name):
            raise ValueError(f"Not an explicit Lean source file: {name}")
        path = ROOT / name
        if path.resolve() != path or name.startswith("Sts2Tests/Data/"):
            raise ValueError(f"Disallowed repair path: {name}")
    selected = sorted(set(selected))
    files = sorted(set(files))
    reports = {}
    for sid in selected:
        if sid not in sigs or sigs[sid]["status"] != "TRIAGED":
            raise ValueError(f"Not triaged: {sid}")
        report = diagnosis(root, sigs[sid], check_lines=True)
        if report["layer"] not in MODEL_LAYERS:
            raise ValueError(f"Not a Lean repair: {sid} ({report['layer']})")
        reports[sid] = report
    first = reports[selected[0]]
    contract = ("layer", "cause", "native", "primitive", "new_module")
    if any(any(r.get(k) != first.get(k) for k in contract) for r in reports.values()):
        raise ValueError("Cannot combine different layers, causes or native/primitive contracts")
    if first["layer"] == "structural_gap" and not approve_structure:
        raise ValueError("Review the unified primitive first; requires --approve-structure")
    changed = {site for r in reports.values() for site in r["change"]}
    retained = {site for r in reports.values() for site in r["retain"]}
    if changed & retained:
        raise ValueError("Conflicting migration and retention across reports")
    if first["layer"] == "content" and len(changed) != 1:
        raise ValueError("Multiple content writes require separate causes or a shared rule")
    model_files = {site.split(":")[0] for site in changed}
    if "new_module" in first:
        model_files.update((first["new_module"], "Sts2Model.lean"))
    if {p for p in files if p.startswith("Sts2Model")} != model_files:
        raise ValueError("Model grants must match the reviewed change sites exactly")
    lines = [f"# Lean 修复候选：{first['cause']} ({first['layer']})", "先读 AGENTS.md、docs/collaboration.md、docs/omp_repair_runbook.md。",
             "仅改以下明确授权文件（清单不是操作系统沙箱）：", *(f"- `{p}`" for p in files),
             "核对本机 v0.115.0 C# 行号和全部样本；报告仅是假设。先解释根因、时序与不变量，再最小修改并补回归见证。",
             "动手前列出原版状态转换 → Lean 写入入口、触发与不触发条件，判断是内容差异、共享规则错误还是缺失原语。",
             "若原版集中而 Lean 分散、存在旁路或需多处手动补同一副作用，先停手向 `agent://Main` 提交入口清单、最小统一方案与反例，获裁决后再改。不可逐点补丁。",
             "不得改比较器、协议、Oracle、原始语料、档案或已有断言，不得提交。禁止按场景特判、吞错或放宽比较。",
             "证据冲突、需要越界、核心生命周期有歧义或两次尝试仍失败时，向 `agent://Main` 发普通消息，附行号、证据、方案和具体问题。无通信时停止并报告阻塞。",
             "交付改动文件、依据、迁移与保留入口及理由、跨入口见证和反例、相关定理、已运行的检查与剩余风险。",
             "主控独立检查旁路、构建与复验。录像一致不等于修复验收，子代理不得标记 FIXED。"]
    for sid in selected:
        rec = sigs[sid]
        lines.extend([f"## {sid}: `{rec['signature']}`", "```json",
                      json.dumps(reports[sid], ensure_ascii=False, sort_keys=True, indent=2), "```",
                      f"- 证据包：`{root / 'triage' / 'clusters' / (sid + '.json')}`"])
        if not groups[rec["signature"]] or len(groups[rec["signature"]]) != rec["hit_count"]:
            raise ValueError(f"Incomplete sample set: {sid}")
        for case in groups[rec["signature"]]:
            if not case["trace_path"] or not (root / case["trace_path"]).is_file():
                raise ValueError(f"Missing trace: {case['id']}")
            if not has_evidence(root, case):
                raise ValueError(f"Unverified Oracle evidence: {case['id']}; recapture before Lean repair")
            lines.append(f"- `{case['id']}` seq={case['seq']}: `{repro(root / case['trace_path'])}`")
    body = "\n".join(lines) + "\n"
    task_id = "repair_" + hashlib.sha256(body.encode()).hexdigest()[:16]
    prompt = root / "tasks" / "repair" / f"{task_id}.md"
    prompt.parent.mkdir(parents=True, exist_ok=True)
    prompt.write_text(body, encoding="utf-8")
    for sid in selected:
        rec = sigs[sid]
        rec["assignment"] = {"task_id": task_id, "signatures": selected, "report": reports[sid],
                             "allowed_files": files}
        rec.pop("last_check", None)
    return {"schema": "sts2.campaign-tasks.v1", "mode": "repair", "tasks_created": 1,
            "tasks": [{"task_id": task_id, "prompt_md": str(prompt), "allowed_files": files}]}


def validate_review(root: Path, sigs: dict[str, Record], groups: dict[str, list[Record]],
                    review: Record, replay: Record) -> list[str]:
    """Validate the entire assignment before closing any of its signatures."""
    if not isinstance(review, dict):
        raise ValueError("Expected a JSON review object")
    _require_text(review, "task_id", "reviewer", "positive", "negative", "bypass")
    if review["positive"].strip() == review["negative"].strip():
        raise ValueError("Expected distinct positive and negative results")
    selected = sorted(sid for sid, rec in sigs.items()
                      if rec.get("assignment", {}).get("task_id") == review["task_id"])
    if not selected:
        raise ValueError("No current repair assignment")
    if (not replay.get("all_traces") or replay["regressions"] or replay["missing_traces"]
            or replay["unmasked"] or replay["verdicts"].keys() & {"BLOCKED", "CHANGED"}):
        raise ValueError("Need an all-traces replay without regressions, missing, blocked, changed or unmasked cases")
    for sid in selected:
        rec = sigs[sid]
        assignment = rec["assignment"]
        if (rec["status"] != "TRIAGED" or selected != assignment["signatures"]
                or diagnosis(root, rec) != assignment["report"]):
            raise ValueError(f"Stale or incomplete assignment: {sid}")
        if assignment["report"]["layer"] != "content":
            _require_text(review, "proofs")
        check = rec.get("last_check")
        if (not check or check["at"] != replay["at"] or check["verifier"] != replay["verifier"]
                or check["counts"] != {"VERIFIED": rec["hit_count"]} or sid not in replay["verified"]):
            raise ValueError(f"Need fresh verification of every sample: {sid}")
        cases = groups[rec["signature"]]
        if len(cases) != rec["hit_count"] or not all(has_evidence(root, c) for c in cases):
            raise ValueError(f"Unverified Oracle evidence: {sid}")
    return selected
