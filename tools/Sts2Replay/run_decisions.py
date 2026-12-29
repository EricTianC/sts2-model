"""Public action language for continuous play. Resolve intent before either engine moves."""

from __future__ import annotations

import json
from typing import Any

Record = dict[str, Any]


def key(value: Any) -> str:
    """Type-sensitive JSON equality (in particular 0 and false are different replies)."""
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _nat(value: Any, name: str) -> int:
    if type(value) is not int or value < 0:
        raise ValueError(f"invalid {name}: {value!r}")
    return value


def ordered(actions: list[Record]) -> list[Record]:
    pairs = sorted(((key(a), a) for a in actions), key=lambda item: item[0])
    if any(a[0] == b[0] for a, b in zip(pairs, pairs[1:])):
        raise ValueError("duplicate legal action")
    return [action for _, action in pairs]


def resolve(actions: list[Record], spec: Record) -> Record:
    """Return the unique concrete action, rejecting stale metadata and illegal arguments."""
    if not isinstance(spec, dict) or not isinstance(spec.get("kind"), str):
        raise ValueError("expected a player action")
    answer = spec["kind"] == "answer_choice"
    params = {k: v for k, v in spec.items() if not (answer and k == "option_indices")}
    matches = [a for a in actions if params.keys() <= a.keys()
               and all(type(v) is type(a[k]) and v == a[k] for k, v in params.items())]
    if len(matches) != 1:
        raise ValueError(f"{'ambiguous' if matches else 'illegal'} action: {spec!r}")
    action, = matches
    if not answer:
        if "target_id" in action and "target_id" not in spec:
            raise ValueError("missing target_id")
        return action
    if params.keys() - {"kind", "choice_id"}:
        raise ValueError("a choice response cannot redefine its domain")
    selected = spec.get("option_indices")
    if not isinstance(selected, list) or not (action["min_select"] <= len(selected) <= action["max_select"]
                                              or (not selected and action.get("cancelable") is True)):
        raise ValueError("invalid selection count")
    if any(_nat(i, "option index") >= len(action["options"]) for i in selected) or len(set(selected)) != len(selected):
        raise ValueError("invalid or duplicate option index")
    return {"kind": "answer_choice", "choice_id": action["choice_id"], "option_indices": selected}


# Only these fields cross the action boundary. Names, cards, prices and targets
# participate in equality even when the native command only needs an index.
_FIELDS = {
    "choose_event_option": ("index",), "select_map_node": ("col", "row", "point_type"),
    "play_card": ("hand_index", "combat_card_index", "entry"), "use_potion": ("slot", "entry"),
    "discard_potion": ("slot", "entry"), "end_turn": (), "undo_end_turn": (),
    "sphere_click": ("x", "y"), "sphere_tool": ("tool",),
    "claim_reward": ("reward_index",), "proceed_rewards": (), "buy": ("entry_id", "entry", "cost"),
    "rest": ("option",), "open_chest": (), "take_treasure": ("index",), "leave_room": (),
    "advance_act": (), "confirm_victory": (),
}


def _choice(choice: Record) -> Record:
    options = []
    for index, c in enumerate(choice["options"]):
        if _nat(c["option_index"], "option_index") != index:
            raise ValueError("noncontiguous native options")
        if choice.get("source") == "FromChooseABundleScreen":
            if not c["bundle"]:
                raise ValueError("empty bundle")
            options.append({"bundle": [{"entry": card["entry"], "upgrade": _nat(card["upgrade_level"], "upgrade level")}
                                       for card in c["bundle"]]})
        else:
            options.append({"entry": c["entry"], "upgrade": c["upgrade_level"],
                            "deck_index": c["deck_index"], "combat_card_index": c["combat_card_index"]})
    minimum = _nat(choice["min_select"], "min_select")
    maximum = _nat(choice["max_select"], "max_select")
    if minimum > min(len(options), maximum):
        raise ValueError("unsatisfiable native selection")
    result = {"kind": "answer_choice", "choice_id": _nat(choice["choice_id"], "choice_id"),
              "min_select": minimum, "max_select": min(len(options), maximum), "options": options}
    if minimum and choice.get("cancelable") is True:
        result["cancelable"] = True
    return result


def native_domains(actions: list[Record]) -> list[Record]:
    """Expand single targets, not multi-card choices. Keep original offer and option indices."""
    result = []
    for raw in actions:
        kind = raw["kind"]
        if kind == "answer_choice":
            result.append(_choice(raw["choice"]))
            continue
        if kind not in _FIELDS:
            raise ValueError(f"unsupported native player action: {kind}")
        action = {"kind": kind, **{k: raw[k] for k in _FIELDS[kind]}}
        if kind == "claim_reward" and raw.get("card_index") is not None:
            action["card_index"] = _nat(raw["card_index"], "card_index")
        if kind in ("play_card", "use_potion") and raw["valid_targets"]:
            result.extend({**action, "target_id": _nat(t, "target_id")} for t in raw["valid_targets"])
        else:
            result.append(action)
    return ordered(result)
