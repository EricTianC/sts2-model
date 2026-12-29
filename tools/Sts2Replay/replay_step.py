"""Pair recorder play boundaries and compare a standalone worker prediction for each complete play."""

from __future__ import annotations

import json
from decimal import Decimal
from typing import Any

if __package__:
    from . import protocol, protocol_projection, protocol_restore, replay_compare
else:
    import protocol
    import protocol_projection
    import protocol_restore
    import replay_compare

Record = dict[str, Any]


def plays(lines):
    """Pair PlayCardAction before/after events, independent of interleaved enqueue/history lines."""
    pending = {}
    base_run_state: Record | None = None
    for line_no, line in enumerate(lines, 1):
        row = json.loads(line, parse_float=Decimal)
        if not isinstance(row, dict) or row.get("schema") not in protocol.SUPPORTED_SCHEMAS:
            raise ValueError(f"line {line_no}: expected full_recorder.v1 or recorder.v2")
        snapshot = row.get("state_snapshot")
        if isinstance(snapshot, dict):
            run_state = snapshot.get("run_state")
            if isinstance(run_state, dict) and run_state.get("run_state_mode") in (None, "full"):
                base_run_state = run_state
        kind = row["event_kind"]
        if kind not in ("action_before_execute", "action_after_execute", "action_cancelled",
                        "action_paused_for_player_choice"):
            continue
        action = row["payload"]["action"]
        if not isinstance(action, dict) or action.get("action_class") != "PlayCardAction":
            continue
        key = row["session_id"], row["combat_index"], action.get("action_id")
        if key[2] is None:
            raise ValueError(f"line {line_no}: missing action ID")
        if kind == "action_before_execute":
            if key in pending:
                raise ValueError(f"line {line_no}: duplicate play start")
            pending[key] = (row, base_run_state, False)
        elif kind == "action_paused_for_player_choice":
            if key in pending:
                before_row, before_base, _ = pending[key]
                pending[key] = (before_row, before_base, True)
        elif kind == "action_after_execute" or key in pending:
            before, before_base, paused = pending.pop(key, (None, None, False))
            yield before, before_base, row, base_run_state, paused
    for before, before_base, paused in pending.values():
        yield before, before_base, None, None, paused


def compare_play(run, before, before_base, after, after_base, paused) -> Record:
    row = before or after
    action = row["payload"]["action"]
    report: Record = {"combat": row["combat_index"], "action": action["action_id"],
                      "seq": row["seq"], "card": action.get("card_model_id")}
    try:
        if before is None or after is None:
            raise ValueError("missing action boundary")
        end_action = after["payload"]["action"]
        if paused or after["event_kind"] == "action_cancelled" or end_action.get("state") != "Finished":
            report.update(status="unsupported", reason="interrupted or cancelled action")
            return report
        if before["seq"] >= after["seq"] or any(
                action.get(key) != end_action.get(key)
                for key in ("owner_id", "combat_card_index", "card_model_id", "target_id")):
            raise ValueError("inconsistent action boundaries")
        request = protocol_restore.step_request(before, before_base)
        if request.get("schema") != protocol.STEP_INPUT_SCHEMA:
            raise ValueError("unsupported step input schema")
        native = protocol_projection.step_observed(after, after_base)
        final = after["state_snapshot"]["combat_state"]
        if (int(final["combat_id"]) != request["state"]["combatId"] or
                final["players"][0]["player_net_id"] != action["owner_id"]):
            raise ValueError("post-action combat or player changed")
    except ValueError as exc:
        report.update(status="unsupported", reason=str(exc))
        return report
    except (KeyError, TypeError, IndexError, AttributeError) as exc:
        report.update(status="incomplete", reason=str(exc))
        return report
    response = run(request)
    if response.get("error"):
        report.update(status=response.get("status", "unsupported"), reason=response["error"])
        return report
    delta = replay_compare.step_differences(native, response["prediction"])
    report.update(status="mismatch" if delta else "match")
    if delta:
        report["differences"] = delta
    return report
