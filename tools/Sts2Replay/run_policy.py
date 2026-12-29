"""Deterministic solo run policies. Only the engines decide which actions exist."""

from __future__ import annotations

from collections.abc import Callable, Iterator
from copy import deepcopy
from math import perm
import random

if __package__:
    from .run_decisions import ordered, resolve
else:
    from run_decisions import ordered, resolve

POLICIES = ("scripted", "random_legal", "survival", "coverage_guided", "adversarial", "search")


class PolicyError(ValueError):
    """No valid command can be selected from this decision point."""


def _fields(row: dict, *keys: str) -> dict:
    # Never pass through a nested object, even inside an otherwise public field.
    if not isinstance(row, dict):
        raise PolicyError("expected an observation record")
    result = {}
    for key in keys:
        if key in row:
            if type(row[key]) not in (str, int, float, bool, type(None)):
                raise PolicyError(f"non-scalar {key}")
            result[key] = row[key]
    return result


def _preview(item: dict, name: str) -> int | None:
    # StateSnapshotExtractor.ExtractDynamicVarSet only emits initialized
    # variables. DynamicVar.ShownValue truncates the preview for display.
    variables = item.get("dynamic_vars") or {}
    if name in variables:
        values = _fields(variables[name], "preview", "enchanted", "base")
        return next((int(v) for v in values.values() if v is not None), None)
    return None


def _card(card: dict) -> dict:
    info = _fields(card, "entry", "type", "rarity", "combat_card_index", "current_upgrade_level", "upgrade",
                   "gains_block", "base_replay_count", "extra_replay_this_turn", "exhaust_on_next_play")
    info["energy_cost"] = _fields(card.get("energy_cost") or {}, "amount_to_spend", "costs_x", "base")
    info["star_cost"] = _fields(card.get("star_cost") or {}, "current", "costs_x")
    info["Damage"] = _preview(card, "Damage")
    info["Block"] = _preview(card, "Block")
    return info


def _creature(c: dict) -> dict:
    info = _fields(c, "combat_id", "current_hp", "max_hp", "block", "side", "is_alive", "is_player", "is_pet")
    info["powers"] = [_fields(p, "entry", "display_amount") for p in c.get("powers", []) if p.get("is_visible")]
    monster = c.get("monster") or {}
    info.update(_fields(monster, "entry", "intends_to_attack"))
    info["intents"] = [_fields(i, "intent_type", "repeats") for i in (monster.get("next_move") or {}).get("intents", [])]
    return info


def visible(observation: dict) -> dict:
    """Project HeadlessSession.Observe by allowlist, not by deleting known secrets.

    Only the current hand, current intents, revealed offers and public player data
    are relevant. Never traverse draw order, future move IDs, room pools or RNGs.
    The canonical domains separately supply visible targets, map exits and options.
    """
    view = _fields(observation, "room_kind", "in_combat", "event_id", "encounter")
    snapshot = observation.get("state_snapshot") or {}
    combat = snapshot.get("combat_state") or {}
    players = (snapshot.get("run_state") or {}).get("players", [])
    seats = combat.get("players", [])
    if len(players) > 1 or len(seats) > 1:
        raise PolicyError("solo policy requires a single seat")
    player = players[0] if players else {}
    seat = seats[0] if seats else {}
    view.update(_fields(player, "current_hp", "max_hp", "gold"))
    view.update(_fields(seat, "energy", "stars"))
    view["hand"] = [_card(c) for c in seat.get("piles", {}).get("Hand", [])]
    view["creatures"] = [_creature(c) for c in combat.get("creatures", [])]
    view["potions"] = [dict(_fields(p, "slot_index", "entry"), Damage=_preview(p, "Damage"), Block=_preview(p, "Block"))
                       for p in player.get("potion_slots", []) if p.get("has_potion")]
    view["belt_full"] = "potion_slots" in player and len(view["potions"]) == len(player["potion_slots"])
    view["choice"] = _fields(observation.get("pending_choice") or {}, "source")
    view["event_options"] = [_fields(o, "index", "is_proceed", "entry") for o in observation.get("event_options") or []]
    room = observation.get("room_view") or {}
    view["stock"] = [_fields(e, "entry_id", "category", "entry", "cost", "upgrade_level") for e in room.get("entries", [])]
    view["treasure"] = [_fields(r, "index", "entry") for r in room.get("relics", [])] if room.get("opened") else []
    rewards = []
    for r in observation.get("rewards") or []:
        offer = _fields(r, "reward_index", "kind", "entry", "amount", "pending")
        offer["cards"] = [_card(c) for c in r.get("cards") or []]
        offer["alternatives"] = [_fields(a, "card_index", "alternative") for a in r.get("alternatives") or []]
        rewards.append(offer)
    view["rewards"] = rewards
    return view


def _bounds(action: dict) -> tuple[int, int]:
    low, high = action["min_select"], action["max_select"]
    if (type(low) is not int or type(high) is not int or not isinstance(action["options"], list)
            or not 0 <= low <= min(high, len(action["options"]))):
        raise PolicyError("invalid choice domain")
    return low, min(high, len(action["options"]))


def _answer(action: dict, indices: list[int]) -> dict:
    return {"kind": "answer_choice", "choice_id": action["choice_id"], "option_indices": indices}


def _buckets(actions: list[dict]) -> Iterator[tuple[dict, int, int]]:
    # Order matters: the selector returns the cards in submission order. There
    # are n!/(n-k)! distinct replies of size k, including exactly one skip.
    for action in actions:
        if action["kind"] != "answer_choice":
            yield action, 0, 1
            continue
        low, high = _bounds(action)
        if low and action.get("cancelable"):
            yield action, 0, 1
        n = len(action["options"])
        count = perm(n, low)
        for k in range(low, high + 1):
            yield action, k, count
            count *= n - k


def _random(actions: list[dict], rng: random.Random) -> dict:
    ticket = rng.randrange(sum(weight for _, _, weight in _buckets(actions)))
    for action, k, weight in _buckets(actions):
        if ticket < weight:
            if action["kind"] == "answer_choice":
                return _answer(action, rng.sample(range(len(action["options"])), k))
            return action
        ticket -= weight
    raise PolicyError("empty action domain")


def _weight(coverage: dict, category: str, entry: str | None, default: int = 0) -> int:
    if entry is None or category not in coverage:
        return 0
    value = coverage[category].get(entry, default)
    if type(value) is not int or value < 0:
        raise PolicyError(f"invalid novelty weight for {category}:{entry}")
    return value


def _card_weight(coverage: dict, card: dict) -> int:
    entry = card["entry"]
    upgraded = card.get("upgrade", card.get("current_upgrade_level", card.get("upgrade_level")))
    branch = "cards_upgraded" if upgraded else "cards_base"
    return _weight(coverage, "cards", entry) + _weight(coverage, branch, entry)


def _choose_cards(action: dict, view: dict, coverage: dict, adversarial: bool) -> dict:
    low, high = _bounds(action)
    options = action["options"]
    if adversarial:
        return _answer(action, list(range(len(options) - 1, len(options) - high - 1, -1)))
    source = view["choice"].get("source")
    deck = any(o.get("deck_index") is not None for o in options)
    remove = deck and source in ("FromDeckGeneric", "FromDeckForTransformation")

    def rank(index: int) -> tuple:
        option = options[index]
        basic = option["entry"].startswith(("STRIKE_", "DEFEND_"))
        return (_card_weight(coverage, option), basic == remove, not option.get("upgrade"))

    indices = sorted(range(len(options)), key=rank, reverse=True)
    # Canceling a voluntary upgrade/removal may return to the same enabled
    # button. Commit a real selection by option position, not by deck ID.
    count = max(low, int(deck), sum(_card_weight(coverage, o) > 0 for o in options) if coverage else 0)
    return _answer(action, indices[:min(high, count)])


def _find(rows: list[dict], field: str, value: int) -> dict:
    return next((row for row in rows if row[field] == value), {})


def _pressure(creatures: list[dict]) -> int:
    # The snapshot exposes intent type and repeats, NOT the attack's damage
    # delegate. Budget six block per announced hit as a heuristic, not a rule.
    hits = 0
    for c in creatures:
        if c.get("is_player") or c.get("is_pet") or not c.get("is_alive", True) or c.get("side") == "Player":
            continue
        attacks = sum(max(1, i.get("repeats") or 0) for i in c["intents"] if i["intent_type"] == "Attack")
        hits += attacks or int(bool(c.get("intends_to_attack")))
    return 6 * hits


def _cost(card: dict, view: dict) -> int:
    energy, stars = card["energy_cost"], card["star_cost"]
    amount = energy.get("amount_to_spend")
    if amount is None:
        amount = view["energy"] if energy.get("costs_x") else energy["base"]
    star = view["stars"] if stars.get("costs_x") else stars.get("current")
    return max(0, amount) + max(0, star or 0)


def _combat_rank(action: dict, view: dict, coverage: dict, adversarial: bool, low_hp: bool, gap: int) -> tuple:
    target = _find(view["creatures"], "combat_id", action["target_id"]) if "target_id" in action else {}
    hp = target.get("current_hp", 0) + target.get("block", 0)
    potion = action["kind"] == "use_potion"
    entry = action["entry"]
    if potion:
        novelty = _weight(coverage, "potions", entry)
    else:
        card = view["hand"][action["hand_index"]]
        if card["combat_card_index"] != action["combat_card_index"] or card["entry"] != entry:
            raise PolicyError("hand identity disagrees with the action domain")
        novelty = _card_weight(coverage, card)
    if target.get("entry"):
        category = "potions" if potion else "cards"
        model = target["entry"]
        novelty += _weight(coverage, "targeted", f"{category}:{entry}:{model}", 1)
        novelty += _weight(coverage, "monsters", model)
        novelty += sum(_weight(coverage, "powers", p["entry"]) for p in target["powers"])
    if potion:
        item = _find(view["potions"], "slot_index", action["slot"])
        if item.get("Block") and gap <= 0 and not adversarial:
            return novelty, 0
        if 0 < hp <= (item.get("Damage") or 0):
            return novelty, 95, -hp
        return novelty, 85 if adversarial or low_hp else 35 if gap > 0 else 5, -hp

    cost = _cost(card, view)
    x = card["energy_cost"].get("costs_x") or card["star_cost"].get("costs_x")
    attack = card["type"] == "Attack"
    block = card.get("gains_block") or card.get("Block")
    damage = card.get("Damage") or 0
    if adversarial:
        # Push resource boundaries and compose hooks on already affected
        # targets. Replay and delayed exhaustion are visible card properties.
        hooks = bool(card.get("base_replay_count") or card.get("extra_replay_this_turn") or card.get("exhaust_on_next_play"))
        return (0, 100 if x or hooks or damage == hp > 0 else 90 if card["type"] == "Power" else 80,
                len(target.get("powers", [])), cost, hp)
    if x and not cost:
        return novelty, 0
    if attack and 0 < hp <= damage:
        return novelty, 100, -cost, -hp
    if gap > 0 and block:
        return novelty, 80, min(gap, card.get("Block") or 0), -cost, attack, -hp
    if card["type"] == "Power":
        return novelty, 70, -cost
    if attack:
        return novelty, 60, -hp, -cost, damage
    return novelty, 20 if block else 40, -cost


def _room_rank(a: dict, view: dict, coverage: dict, adversarial: bool, low_hp: bool) -> tuple:
    kind = a["kind"]
    if kind == "select_map_node":
        point = a["point_type"]
        safe = {"Treasure": 90, "RestSite": 95 if low_hp else 80, "Shop": 70 if view.get("gold", 0) >= 50 else 20,
                "Unknown": 60, "Monster": 40, "Elite": 100 if adversarial else 10, "Boss": 5, "Ancient": 90}
        return _weight(coverage, "rooms", point), safe[point]
    if kind == "rest":
        return 0, {"HEAL": 95 if low_hp else 30, "SMITH": 80}.get(a["option"], 85 if adversarial else 60)
    if kind == "choose_event_option":
        i = a["index"]
        option = _find(view["event_options"], "index", i)
        if option.get("is_proceed"):
            return float("inf"), 90
        event = view.get("event_id")
        score = _weight(coverage, "event_options", f"{event}:{i}", 1) if event else 0
        # Locked rows can leave gaps in the event indices. Use the relic on
        # the displayed option, never index into a compressed generator list.
        score += _weight(coverage, "relics", option.get("entry"))
        return score, 60, i if adversarial else -i
    if kind == "take_treasure":
        if a["index"] is None:
            return 0, 5
        relic = _find(view["treasure"], "index", a["index"])
        return _weight(coverage, "relics", relic.get("entry")), 80
    if kind == "buy":
        item = _find(view["stock"], "entry_id", a["entry_id"])
        if a["entry"] in (None, "CARD_REMOVAL"):
            return 0, 95 if adversarial else 70, -a["cost"]
        category = item.get("category")
        if category == "Card":
            return _card_weight(coverage, item), 60, -a["cost"]
        if category == "Relic":
            return _weight(coverage, "relics", a["entry"]), 80, -a["cost"]
        if category == "Potion":
            return _weight(coverage, "potions", a["entry"]), 50, -a["cost"]
        return 0, 40, -a["cost"]
    if kind == "claim_reward":
        offer = _find(view["rewards"], "reward_index", a["reward_index"])
        if offer.get("kind") == "PotionReward" and view["belt_full"]:
            # TooFull does not consume this offer. Do not retry it forever.
            return 0, 0
        if "card_index" in a:
            i = a["card_index"]
            if i >= len(offer["cards"]):
                # Skip can reopen the same offer; prefer a card or proceed.
                alt = _find(offer["alternatives"], "card_index", i)["alternative"]
                return 0, 90 if adversarial and alt == "REROLL" else 0
            card = offer["cards"][i]
            return (_card_weight(coverage, card), 60, bool(card.get("upgrade") or card.get("current_upgrade_level")),
                    card.get("type") == "Attack", bool(card.get("gains_block")))
        category = {"PotionReward": "potions", "RelicReward": "relics", "SpecialCardReward": "cards"}.get(offer.get("kind"))
        return _weight(coverage, category, offer.get("entry")) if category else 0, 80
    if kind in ("open_chest", "advance_act", "confirm_victory"):
        return 0, 90
    if kind in ("leave_room", "proceed_rewards", "end_turn"):
        return 0, 10
    if kind in ("discard_potion", "undo_end_turn"):
        return 0, -1
    raise PolicyError(f"unsupported action: {kind}")


def _ranked(actions: list[dict], view: dict, coverage: dict, adversarial: bool) -> dict:
    player = next((c for c in view["creatures"] if c.get("is_player")), view)
    low_hp = "current_hp" in player and 2 * player["current_hp"] <= player["max_hp"]
    gap = _pressure(view["creatures"]) - player.get("block", 0)

    def rank(a: dict) -> tuple:
        if a["kind"] == "answer_choice":
            return float("inf"), 100
        if a["kind"] in ("play_card", "use_potion"):
            return _combat_rank(a, view, coverage, adversarial, low_hp, gap)
        return _room_rank(a, view, coverage, adversarial, low_hp)

    best = max(actions, key=rank)
    if best["kind"] == "answer_choice":
        return _choose_cards(best, view, coverage, adversarial)
    return best


def choose(policy: str, observation: dict, actions: list[dict], *, rng: random.Random,
           scripted: dict | None = None, coverage: dict | None = None,
           search: Callable[[list[dict]], dict] | None = None) -> dict:
    """Choose one canonical command, never step either engine.

    `coverage` is run_coverage.priorities(...). A search callback gets an
    isolated, ordered domain list (not the observation) and returns a proposal;
    any omniscient lookahead must be supplied separately by the caller.
    """
    if policy not in POLICIES:
        raise PolicyError(f"unknown run policy: {policy!r}")
    if not isinstance(actions, list) or not all(isinstance(a, dict) for a in actions):
        raise PolicyError("expected a list of decision domains")
    try:
        domains = ordered([a for a in actions if policy == "scripted" or a["kind"] != "reload_room"])
        if not domains:
            raise PolicyError("no legal action")
        if policy == "scripted":
            proposed = scripted
        elif policy == "search":
            if not callable(search):
                raise PolicyError("search requires a solver callback")
            proposed = search(deepcopy(domains))
        elif policy == "random_legal":
            proposed = _random(domains, rng)
        else:
            priorities = coverage if policy == "coverage_guided" and coverage is not None else {}
            if not isinstance(priorities, dict):
                raise PolicyError("expected run coverage priorities")
            proposed = _ranked(domains, visible(observation), priorities, policy == "adversarial")
        return resolve(domains, proposed)
    except PolicyError:
        raise
    except (KeyError, IndexError, ValueError, TypeError, AttributeError) as exc:
        raise PolicyError(f"{policy}: {exc}") from exc
