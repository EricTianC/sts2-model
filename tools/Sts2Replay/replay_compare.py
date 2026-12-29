"""Compare worker frames with independent recorder observations, including terminal projections."""

from __future__ import annotations

from typing import Any

if __package__:
    from . import protocol_projection
else:
    import protocol_projection

Record = dict[str, Any]


def differences(observed: Any, predicted: Any, path: str = "", *, fields=("path", "observed", "predicted")):
    """Compare values and JSON types in path order. Only the report keys vary by mode."""
    key, left, right = fields
    if isinstance(observed, dict) and isinstance(predicted, dict):
        for name in sorted(observed.keys() | predicted.keys()):
            field = f"{path}.{name}" if path else name
            if name in observed and name in predicted:
                yield from differences(observed[name], predicted[name], field, fields=fields)
            else:
                yield {key: field, left: observed.get(name), right: predicted.get(name)}
    elif isinstance(observed, list) and isinstance(predicted, list):
        if len(observed) != len(predicted):
            yield {key: path + ".length", left: len(observed), right: len(predicted)}
        for i, (a, b) in enumerate(zip(observed, predicted)):
            yield from differences(a, b, f"{path}[{i}]", fields=fields)
    elif type(observed) is not type(predicted) or observed != predicted:
        yield {key: path, left: observed, right: predicted}


def step_differences(native: Any, lean: Any, path: str = "") -> list[dict]:
    return list(differences(native, lean, path, fields=("field", "native", "lean")))


def _frame_payload(raw_frame: Any, index: int, *, room=False) -> tuple[int | None, Record | None, str | None]:
    if not isinstance(raw_frame, dict):
        return None, None, f"malformed frame {index}: expected an object"
    if "seq" not in raw_frame:
        return None, None, f"malformed frame {index}: missing seq"
    seq = raw_frame["seq"]
    if isinstance(seq, bool) or not isinstance(seq, int):
        return None, None, f"malformed frame {index}: seq must be an integer"
    if "state" not in raw_frame:
        return seq, None, f"malformed checkpoint seq {seq}: missing state"
    state = raw_frame["state"]
    if not isinstance(state, dict):
        return seq, None, f"malformed checkpoint seq {seq}: state must be an object"
    if room:
        return seq, state, None
    missing = [key for key in ("outcome", "round_number", "current_side", "rng", "creatures", "players")
               if key not in state]
    if missing:
        return seq, None, f"malformed checkpoint seq {seq}: missing state field(s) {', '.join(missing)}"
    if not isinstance(state["rng"], dict) or not isinstance(state["creatures"], dict) or not isinstance(state["players"], dict):
        return seq, None, f"malformed checkpoint seq {seq}: rng, creatures and players must be objects"
    for name, stream in state["rng"].items():
        if not isinstance(stream, dict):
            return seq, None, f"malformed checkpoint seq {seq}: rng stream {name} must be an object"
    return seq, state, None


def states(response: Record) -> dict[int, Record]:
    states = {}
    for index, frame in enumerate(response.get("frames", [])):
        seq, state, issue = _frame_payload(frame, index)
        if issue is not None:
            raise ValueError(issue)
        if seq in states:
            raise ValueError(f"duplicate checkpoint seq {seq} at frame {index}")
        states[seq] = state
    return states


def compare_frame(checkpoint: Record, predicted: Record) -> list[dict]:
    observed = checkpoint["observed"]
    if checkpoint.get("room"):
        return list(differences(observed, predicted))
    if not isinstance(observed, dict) or "outcome" not in observed:
        raise ValueError("observed checkpoint is malformed")
    if observed["outcome"] != "ongoing":
        observed, predicted = protocol_projection.terminal(observed), protocol_projection.terminal(predicted)
    return list(differences(observed, predicted))


def compare_response(report: Record, context: Record, expected: list[int], request: Record, response: Any) -> None:
    """Consume only a well-formed, contiguous prefix. Keep worker errors alongside checkpoint issues."""
    issues: list[str] = context["checkpoint_issues"]
    report["checkpoint_issues"] = issues
    for seq in expected:
        if type(seq) is not int:
            issues.append(f"malformed expected checkpoint seq {seq!r}")
            break
    worker_error = response.get("error") if isinstance(response, dict) else None
    has_worker_error = bool(worker_error)
    if not expected:
        issues.append("no expected checkpoints")
    raw_frames: Any = []
    if not isinstance(response, dict):
        issues.append("worker response must be a JSON object")
    elif "frames" not in response:
        if not has_worker_error:
            issues.append("worker response missing frames")
    elif not isinstance(response["frames"], list):
        issues.append("worker frames must be an array")
    else:
        raw_frames = response["frames"]
    seen: set[int] = set()
    expected_index = 0
    for index, raw_frame in enumerate(raw_frames):
        room = expected_index < len(expected) and context["checkpoints"].get(expected[expected_index], {}).get("room")
        seq, predicted, issue = _frame_payload(raw_frame, index, room=room)
        if issue is not None:
            issues.append(issue)
            break
        assert seq is not None and predicted is not None
        if seq in seen:
            issues.append(f"duplicate checkpoint seq {seq} at frame {index}")
            break
        seen.add(seq)
        if expected_index >= len(expected):
            issues.append(f"extra checkpoint seq {seq} at frame {index}")
            break
        expected_seq = expected[expected_index]
        if seq != expected_seq:
            if seq in expected:
                issues.append(f"checkpoint order mismatch at frame {index}: expected seq {expected_seq}, got seq {seq}")
            else:
                issues.append(f"unexpected checkpoint seq {seq} at frame {index}; expected seq {expected_seq}")
            break
        checkpoint = context["checkpoints"].get(expected_seq)
        if checkpoint is None:
            issues.append(f"missing observed checkpoint state for seq {expected_seq}")
            break
        try:
            frame_differences = compare_frame(checkpoint, predicted)
        except (KeyError, TypeError, AttributeError, ValueError) as exc:
            issues.append(f"malformed checkpoint seq {seq}: {exc}")
            break
        frame = {"seq": seq, "label": checkpoint["label"], "observed": checkpoint["observed"],
                 "predicted": predicted, "differences": frame_differences}
        if "continuation" in report:
            continuation = report["continuation"]
            resumed = seq > continuation["seq_offset"]
            frame["source_file"] = continuation["file"] if resumed else report["source_file"]
            frame["source_seq"] = seq - continuation["seq_offset"] if resumed else seq
        report["frames"].append(frame)
        if frame_differences and report["first_divergence"] is None:
            report["first_divergence"] = frame
        expected_index += 1
    if expected_index < len(expected) and (
            not has_worker_error or (report["combat_index"] is not None and
                                     expected[expected_index] == request["steps"][-1].get("afterTurnSeq"))):
        remaining = len(expected) - expected_index - 1
        more = f" (+{remaining} more)" if remaining else ""
        issues.append(f"missing checkpoint seq {expected[expected_index]}{more}")
    if has_worker_error:
        report["error"] = worker_error
    elif issues:
        report["error"] = "; ".join(issues)
    if report["first_divergence"] or issues:
        report["status"] = "diverged"
    elif not report["error"]:
        report["status"] = "match" if context["complete"] else "incomplete"
