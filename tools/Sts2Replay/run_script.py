"""Convert UI input.v2 into player decisions, not simulated states or recorder checkpoints."""

from __future__ import annotations

from pathlib import Path
from typing import Iterator

if __package__:
    from . import calibration, run_decisions, run_replay
else:
    import calibration
    import run_decisions
    import run_replay


def recording_script(path: Path, resume: Path | None = None) -> tuple[dict, list[dict]]:
    request, _ = run_replay.prepare(path, resume)
    start = calibration._reset(next(calibration._rows(path)))
    config = {k: start[k] for k in ("seed", "character", "ascension", "ui_unlock_state")}
    config["game_mode"] = request["gameMode"]
    return config, list(decisions(request))


def _selection(choice: dict) -> dict:
    return {"kind": "answer_choice", "choice_id": choice["choice"], "deck": choice["deck"]}


def _ancient(visit: dict) -> Iterator[dict]:
    yield {"kind": "choose_event_option", "index": visit["option"]}
    if visit.get("choice") is not None:
        yield _selection(visit)


def _claims(offers: dict) -> Iterator[dict]:
    if "rewardsSeq" not in offers:
        if offers.get("claims"):
            raise ValueError("claim without a reward screen")
        return
    for claim in offers["claims"]:
        action = {"kind": "claim_reward", "reward_index": claim["reward"]}
        if claim.get("choice") is not None:
            action.update(card_index=claim["index"], expected_choice=claim["choice"])
        yield action
    # NRewardsScreen closes a nonterminal offer on its last successful
    # selection. Only the combat screen then waits for an explicit Proceed.
    if "steps" in offers:
        yield {"kind": "proceed_rewards"}


def _answer(step: dict) -> dict:
    action = {"kind": "answer_choice", "choice_id": step["choice"]}
    result = step["result"]
    match result["type"]:
        case "cards":
            action["combat_cards"] = result["ids"]
        case "index":
            action["option_indices"] = [result["index"]]
        case "skipped":
            action["option_indices"] = []
        case kind:
            raise ValueError(f"unsupported recorded choice: {kind}")
    return action


def _combat(steps: list[dict]) -> Iterator[dict]:
    if not steps or steps[0]["kind"] != "begin":
        raise ValueError("expected combat setup")
    for step in steps[1:]:
        kind = step["kind"]
        match kind:
            case "advance_turn":
                # Automatic turns are driven by the engines; only choices cross.
                for choice in step.get("choices", ()):
                    yield _answer(choice)
                continue
            case "resume_auto":
                continue
            case "answer":
                yield _answer(step)
                continue
            case "play_card":
                action = {"kind": kind, "combat_card_index": step["card"], "entry": step["entry"]}
            case "use_potion" | "discard_potion":
                action = {"kind": kind, "slot": step["slot"]}
            case "end_turn" | "undo_end_turn":
                action = {"kind": kind}
            case _:
                raise ValueError(f"unsupported recorded combat decision: {kind}")
        if step.get("target") is not None:
            action["target_id"] = step["target"]
        yield action


def _room(actions: list[dict]) -> Iterator[dict]:
    for item in actions:
        match item["kind"]:
            case "event":
                if item["option"] is None:
                    yield {"kind": "leave_room"}
                else:
                    yield {"kind": "choose_event_option", "index": item["option"]}
            case "take":
                yield {"kind": "open_chest"}
                yield {"kind": "take_treasure", "index": item["index"]}
            case "buy":
                yield {"kind": "buy", "entry_id": item["entry"]}
            case "rest":
                yield {"kind": "rest", "option": item["option"]}
            case kind:
                raise ValueError(f"unsupported recorded room decision: {kind}")
        if "selection" in item:
            yield _selection(item["selection"])
        if "grid" in item:
            yield {"kind": "answer_choice", "choice_id": item["grid"]["choice"],
                   "option_indices": item["grid"]["indices"]}
        yield from _claims(item)
    if not actions or actions[-1]["kind"] != "event":
        yield {"kind": "leave_room"}


def decisions(request: dict) -> Iterator[dict]:
    """A cleanup without run_ended is not a player victory or a request to abandon."""
    if request["schema"] != "sts2.run-input.v2":
        raise ValueError("expected run-input.v2")
    yield from _ancient(request["ancient"])
    for room in request["rooms"]:
        yield {"kind": "select_map_node", "col": room["col"], "row": room["row"]}
        if "ancient" in room:
            yield from _ancient(room["ancient"])
        elif "actions" in room:
            yield from _room(room["actions"])
        else:
            if "restart" in room:
                yield from _combat(room["restart"]["steps"])
                yield {"kind": "reload_room"}
            yield from _combat(room["steps"])
            yield from _claims(room)
        if "advanceSeq" in room:
            yield {"kind": "advance_act"}
    if "finalSeq" in request:
        yield {"kind": "advance_act"}
        yield {"kind": "confirm_victory"}


def bind(view: dict, spec: dict) -> dict:
    """Resolve only identities in the current public offer. Never substitute a different card."""
    if spec == {"kind": "reload_room"}:
        if view["phase"] != "combat":
            raise ValueError("cannot restart a settled room")
        return spec
    spec = dict(spec)
    if "expected_choice" in spec and spec.pop("expected_choice") != view["next_choice"]:
        raise ValueError("reward choice ID changed")
    for source, field in (("deck", "deck_index"), ("combat_cards", "combat_card_index")):
        if source not in spec:
            continue
        choice, = (a for a in view["legal"] if a["kind"] == "answer_choice" and a["choice_id"] == spec["choice_id"])
        indices = []
        for wanted in spec.pop(source):
            index, = (i for i, card in enumerate(choice["options"]) if card[field] == wanted)
            indices.append(index)
        spec["option_indices"] = indices
    return run_decisions.resolve(view["legal"], spec)
