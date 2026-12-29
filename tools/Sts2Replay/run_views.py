"""Independent projections for a live run. Nothing from a native snapshot enters Lean."""

from __future__ import annotations

from typing import Callable

if __package__:
    from . import protocol_projection, run_decisions, run_projection, run_script
else:
    import protocol_projection
    import run_decisions
    import run_projection
    import run_script


def _phase(observation: dict, actions: list[dict]) -> str:
    if observation["run_progress"]["terminal"] is not None:
        return "terminal"
    if observation["in_combat"]:
        return "combat"
    if observation["pending_choice"] is not None:
        return "choice"
    if observation["reward_set_id"] is not None:
        return "rewards"
    if observation.get("crystal_sphere") is not None:
        return "sphere"
    kinds = {action["kind"] for action in actions}
    if "advance_act" in kinds:
        return "next_act"
    if "confirm_victory" in kinds:
        return "final"
    if "select_map_node" in kinds:
        return "map"
    panel = observation["room_view"]
    if panel and not panel["left"]:
        if "entries" in panel:
            return "shop"
        return {"RestSite": "rest", "Treasure": "treasure"}[panel["kind"]]
    if observation["event_id"]:
        return "ancient" if observation["ancient_offers"] else "event"
    raise ValueError("native session stopped outside a decision boundary")


def shop_view(panel: dict) -> dict:
    """Visible stock and, for Blitz, the seat's remaining free services."""
    quotes = []
    result = {"stock": quotes}
    if "choices_remaining" in panel:
        result["choices_remaining"] = panel["choices_remaining"]
    for entry in panel["entries"]:
        if not entry["stocked"]:
            continue
        fields = ("entry_id", "entry", "cost")
        if "choices_remaining" in panel:
            fields += ("is_cursed",)
            if entry["entry"] == "CardEnchant":
                fields += ("enchantment", "amount")
            if entry["entry"] == "PrismaticCardReward":
                fields += ("character",)
        quotes.append({k: entry[k] for k in fields})
    return result


def boundary(observation: dict, legal_actions: dict) -> dict:
    """Stable input contract, independent of the state/reward projection."""
    source = observation["state_snapshot"]
    progress = observation["run_progress"]
    choices = source["synchronizer_ids"]["choice_ids"]
    next_choice, = choices or [0]
    actions = run_decisions.native_domains(legal_actions["actions"])
    phase = _phase(observation, actions)
    result = {"phase": phase, "act": progress["act"], "floor": progress["floor"], "coord": progress["current"],
              "combat_index": observation["combat_index"], "terminal": progress["terminal"], "legal": actions,
              "dominion": progress["dominion"], "next_choice": next_choice}
    if progress.get("is_custom") or progress["game_mode"] == "Daily":
        result["setup"] = {k: progress[k] for k in ("character", "ascension", "is_custom", "modifiers")}
    if phase in ("map", "rest") and progress.get("map") is not None:
        result["map"] = progress["map"]
    return result


def observed(observation: dict, legal_actions: dict) -> dict:
    result = boundary(observation, legal_actions)
    phase = result["phase"]
    source = observation["state_snapshot"]
    if phase == "combat":
        result["state"] = protocol_projection.observed(source, "ongoing")
        result["encounter"] = observation["encounter"]
        return result
    if phase == "choice":
        # A room purchase/pickup can suspend after its first side effect. Its
        # candidates and reservation are comparable now; compare the committed
        # deck, money, relics, and RNG on return from the suspended command.
        run = source["run_state"]
        result["state"] = {"seed_u64": run["run_rng_set"]["seed_u64"], "game_mode": run["game_mode"],
                           "ascension_level": run["ascension_level"]}
        return result
    result["state"] = run_projection.observed(observation, "option")
    if result["terminal"] is not None:
        block = observation["run_progress"]["proof"]["block"]
        if type(block) is not int or block < 0:
            raise ValueError("invalid terminal block")
        result["terminal_block"] = block
    if phase == "sphere":
        result["crystal_sphere"] = observation["crystal_sphere"]
    if phase in ("event", "ancient"):
        result["event"] = observation["event_id"]
        if phase == "ancient":
            result["offers"] = observation["ancient_offers"]
        elif result["event"] == "NEOW":
            item, = (a for a in legal_actions["actions"] if a["kind"] == "choose_event_option")
            result["grant"] = item["text_key"]
    elif phase == "shop":
        result.update(shop_view(observation["room_view"]))
    elif phase == "treasure":
        panel = observation["room_view"]
        result["treasure"] = [] if panel["completed"] else [r["entry"] for r in panel["relics"]]
    elif phase == "rewards":
        result["rewards"] = [run_projection._reward(r) if r["pending"] else None for r in observation["rewards"]]
    return result


def predict(run: Callable, config: dict | None, action: dict | None) -> dict:
    if (action is None) == (config is None):
        raise ValueError("expected reset config or one action")
    command = {"op": "reset", "config": config} if config is not None else {"op": "step", "action": action}
    response = run({"mode": "decision", **command})
    if "error" in response:
        raise ValueError(response["error"])
    view = response["view"]
    view["legal"] = run_decisions.ordered(view["legal"])
    return view


def check_action(view: dict, action: dict) -> None:
    if not isinstance(action, dict) or run_decisions.key(run_script.bind(view, action)) != run_decisions.key(action):
        raise ValueError("expected an exact legal player action")


def first(step: int, diffs: list[dict]) -> dict | None:
    if not diffs:
        return None
    path = diffs[0]["path"]
    root = path.split(".")[0].split("[")[0]
    if root == "legal":
        category = "legality"
    elif ".rng" in path or "_rng_set" in path:
        category = "rng"
    elif root == "state":
        category = "combat" if path.startswith(("state.creatures", "state.players", "state.round_number")) else "run"
    else:
        category = root
    return {"step": step, "category": category, **diffs[0]}
