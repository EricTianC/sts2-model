"""Differential clustering and fail-closed classification of recorded batch evidence."""

from __future__ import annotations

import re
from typing import Any

Record = dict[str, Any]


def normalize_diff_path(path: str) -> str:
    """Collapse numeric creature/index IDs so identical structural bugs cluster cleanly."""
    p = re.sub(r"creatures\.\d+", "creatures.*", path)
    p = re.sub(r"players\.\d+", "players.*", p)
    p = re.sub(r"\[\d+\]", "[*]", p)
    return p


def divergence_signature(status: str, diff_report: Record | None, error: str | None) -> str | None:
    if status == "MATCH":
        return None
    if diff_report and diff_report.get("first_divergence"):
        fd = diff_report["first_divergence"]
        label = fd.get("label", "?")
        paths = sorted({normalize_diff_path(d["path"]) for d in (fd.get("differences") or [])[:6]})
        return f"DIVERGED:{label}:{'|'.join(paths)}"
    msg = (error or (diff_report.get("error") if diff_report else None) or "unknown").strip()
    msg_norm = re.sub(r"seq \d+", "seq *", msg)
    msg_norm = re.sub(r"\b\d+\b", "*", msg_norm)[:140]
    return f"{status}:{msg_norm}"


def classify_status(diff_report: Record) -> str:
    st = str(diff_report.get("status") or "").lower()
    return {
        "match": "MATCH",
        "diverged": "DIVERGED",
        "incomplete": "INCOMPLETE",
        "unsupported": "UNSUPPORTED",
    }.get(st, "UNSUPPORTED")


def trusted(row: Record) -> bool:
    audit = row.get("audit") or {}
    return (audit.get("version") == 2 and audit.get("trusted") is True
            and audit.get("scenario") == "SATISFIED" and audit.get("oracle") == "VALID"
            and audit.get("recording") == "COMPLETE" and row.get("stop_reason") == "terminal")


def evidence_label(row: Record) -> str:
    if trusted(row):
        return "TRUSTED"
    audit = row.get("audit")
    if not audit:
        return "UNKNOWN" if row.get("trace_path") else "NO_TRACE"
    return "INVALID" if any(audit.get(k) == "INVALID" for k in ("scenario", "oracle", "recording")) else "UNKNOWN"
