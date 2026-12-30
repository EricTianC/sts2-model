"""Deterministic solo run policies. Only the engines decide which actions exist."""

from __future__ import annotations

from collections import Counter
from collections.abc import Callable, Iterator, Sequence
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
    info = _fields(card, "entry", "type", "rarity", "combat_card_index", "current_upgrade_level", "upgrade", "upgrade_level",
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

    Use the permanent deck outside combat, never the order of a combat draw pile.
    Map icons and edges are public; unknown rooms stay unknown. Do not inspect
    encounter pools, future move IDs, relic counters, saved state or RNGs.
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
    pending = observation.get("pending_choice") or {}
    view["choice"] = _fields(pending, "source")
    if (sphere := observation.get("crystal_sphere")) is not None:
        # The audit sees all item positions; the player sees only cleared cells.
        view["crystal_sphere"] = dict(_fields(sphere, "width", "height", "remaining", "tool"),
                                      cleared=[tuple(c) for c in sphere["cleared"]])
    view["event_options"] = [_fields(o, "index", "is_proceed", "entry", "text_key", "relic_id")
                             for o in observation.get("event_options") or []]
    if not view.get("in_combat", bool(combat)):
        view["deck"] = [dict(_fields(c, "entry", "current_upgrade_level", "type", "gains_block"),
                             energy_cost=_fields(c.get("energy_cost") or {}, "base", "costs_x"))
                        for c in player.get("master_deck", [])]
        if pending.get("source") in _DRAFT_SOURCES and "options" in pending:
            view["choice"]["cards"] = [_card(c) for c in pending["options"]]
        progress = observation.get("run_progress") or {}
        view["modifiers"] = [m["id"] for m in progress.get("modifiers", [])]
        view["current"] = _fields(progress.get("current") or {}, "col", "row")
        view["map"] = [dict(_fields(p, "col", "row", "point_type"),
                            children=[_fields(c, "col", "row") for c in p["children"]])
                       for p in progress.get("map") or []]
    room = observation.get("room_view") or {}
    view["stock"] = [_fields(e, "entry_id", "category", "entry", "cost", "upgrade_level", "is_cursed")
                     for e in room.get("entries", [])]
    view["treasure"] = [_fields(r, "index", "entry") for r in room.get("relics", [])] if room.get("opened") else []
    rewards = []
    for r in observation.get("rewards") or []:
        offer = _fields(r, "reward_index", "kind", "entry", "amount", "pending", "active")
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
    if options and "bundle" in options[0]:
        def weight(i: int) -> int:
            return sum(_card_weight(coverage, c) for c in options[i]["bundle"])
        return _answer(action, [max(range(len(options)), key=weight)])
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


# v0.115 CurseCardPool. The shop can have a removal button for another card
# even when the only curse is Eternal (notably Ascender's Bane).
_REMOVABLE = {"CLUMSY", "DEBT", "DECAY", "DOUBT", "GUILTY", "INJURY", "NORMALITY",
              "POOR_SLEEP", "REGRET", "SHAME", "SPORE_MIND", "WRITHE"}
_CURSES = _REMOVABLE | {"ASCENDERS_BANE", "BAD_LUCK", "CURSE_OF_THE_BELL", "ENTHRALLED", "FOLLY", "GREED"}

# Grid and shop entries carry names, not descriptions. These are mechanics
# shared by cards, not a table of per-card scores. Each pair links a source
# to an effect that multiplies it (see the respective Card/Power models).
_DRAFT_SOURCES = {"CardReward", "FromSimpleGridForRewards", "FromChooseACardScreen"}
_ZERO_PAYOFFS = {"ALL_FOR_ONE", "SCRAPE"}
_SHIVS = {"BLADE_DANCE", "CLOAK_AND_DAGGER", "INFINITE_BLADES", "HIDDEN_DAGGERS", "LEADING_STRIKE", "STORM_OF_STEEL"}
_MULTI = {"SWORD_BOOMERANG", "TWIN_STRIKE", "WHIRLWIND", "DAGGER_SPRAY", "RIP_AND_TEAR", "CELESTIAL_MIGHT", "TWIN_SHOT"}
_FROST = {"GLACIER", "COOLHEADED", "COLD_SNAP", "CHILL", "ICE_LANCE", "RAINBOW"}
_SUMMON = {"BODYGUARD", "SPUR", "AFTERLIFE", "PULL_AGGRO", "INVOKE", "REANIMATE"}
_OSTY = {"UNLEASH", "SNAP", "FETCH", "SIC_EM"}
_FORGE = {"BULWARK", "WROUGHT_IN_WAR", "SPOILS_OF_BATTLE", "THE_SMITH", "REFINE_BLADE", "FURNACE", "SUMMON_FORTH"}
_STARS = {"VENERATE", "GATHER_LIGHT", "SOLAR_STRIKE", "GLOW", "HIDDEN_CACHE"}
_SHOTS = {"FOOLISH_SHOT", "TRICK_SHOT", "QUICK_SHOT", "TWIN_SHOT", "HEAVY_SHOT", "RAIN_SHOT"}
_SYNERGIES = (
    (_MULTI | _SHIVS, {"INFLAME", "DEMON_FORM"}),
    (_SHIVS, {"ACCURACY"}),
    (_FROST | {"ZAP", "BALL_LIGHTNING"}, {"DEFRAGMENT", "LOOP", "BIASED_COGNITION"}),
    (_SUMMON, _OSTY),
    (_FORGE, {"CONQUEROR", "SEEKING_EDGE"}),
    (_STARS, {"DEVASTATE", "ASTRAL_PULSE", "PARTICLE_WALL", "FALLING_STAR"}),
    (_SHOTS, {"NOCK", "BRACE", "ARROW_STAB"}),
)
_SCALING = {"INFLAME", "DEMON_FORM", "FOOTWORK", "NOXIOUS_FUMES", "DEFRAGMENT", "LOOP", "FURNACE", "HIDDEN_ROOTS"}
_ATTACKS = _MULTI | _SHIVS | _OSTY | _SHOTS | {
    "BASH", "NEUTRALIZE", "BALL_LIGHTNING", "COLD_SNAP", "WROUGHT_IN_WAR", "SOLAR_STRIKE",
    "FALLING_STAR", "DEVASTATE", "ASTRAL_PULSE", "DEATHBRINGER", "SCOURGE", "POISONED_STAB",
}
_GUARDS = _FROST | _SUMMON | {
    "BACKFLIP", "SHRUG_IT_OFF", "ARMAMENTS", "IMPERVIOUS", "SURVIVOR", "LEG_SWEEP", "CLOAK_AND_DAGGER",
    "DEFLECT", "FINESSE", "CHARGE_BATTERY", "DEFY", "BULWARK", "GATHER_LIGHT", "PARTICLE_WALL", "JEST", "CHO_FIRM",
}


def _attack(card: dict) -> bool:
    name = card["entry"]
    return card.get("type") == "Attack" or name.startswith("STRIKE_") or name in _ATTACKS


def _guard(card: dict) -> bool:
    name = card["entry"]
    return bool(card.get("gains_block") or card.get("Block") or name.startswith("DEFEND_") or name in _GUARDS)


class _Deck:
    """Marginal value in the current deck, in heuristic points, not game rules."""

    def __init__(self, cards: list[dict]):
        self.names = Counter()
        self.size = self.attacks = self.guards = self.free_attacks = 0
        self.confusion_savings = 0
        for card in cards:
            self.add(card)

    def add(self, card: dict) -> None:
        self.names[card["entry"]] += 1
        self.size += 1
        self.guards += _guard(card)
        attack = _attack(card)
        self.attacks += attack
        energy = card.get("energy_cost") or {}
        cost = energy.get("base")
        if cost is not None and cost >= 0 and not energy.get("costs_x"):
            self.free_attacks += attack and cost == 0
            # ConfusedPower.cs:31–53 rolls 0..3 on draw. Count half-energy
            # units to compare its expectation with the printed deck costs.
            self.confusion_savings += 2 * cost - 3

    def fit(self, name: str) -> int:
        # Scrape and All for One both distinguish zero from X. Aim for
        # enough repeatable attacks to turn a draw/return into real damage.
        if name in _ZERO_PAYOFFS:
            return 5 if self.free_attacks >= 2 and 5 * self.free_attacks >= self.size else -6
        if name == "CLAW":
            return 2 + 2 * self.names[name]  # each play buffs every copy
        for sources, effects in _SYNERGIES:
            if name in effects and not self.names.keys().isdisjoint(sources):
                return 4
            if name in sources and not self.names.keys().isdisjoint(effects):
                return 3
        if name in {"FOOTWORK", "HIDDEN_ROOTS", "DEEP_STRETCH"} and self.guards >= 3:
            return 3
        return -7 if name == "ACCURACY" else 0

    def value(self, card: dict) -> int:
        """Positive beats passing. Require more than another basic hit as the deck grows."""
        name = card["entry"]
        if name in _CURSES or card.get("type") in ("Curse", "Status"):
            return -100
        if name.startswith(("STRIKE_", "DEFEND_")):
            return -8
        score = self.fit(name) - 2 * self.names[name]
        if _attack(card):
            score += 4 if self.attacks * 5 < self.size * 2 else 1
        if _guard(card):
            score += 4 if self.guards * 3 < self.size else 2
        if name in _SCALING:
            score += 6
        elif card.get("type") == "Power":
            score += 2
        if name in _MULTI or name in _SHIVS or name in _FROST or name in _FORGE:
            score += 2
        if name in {"BACKFLIP", "SHRUG_IT_OFF", "LEG_SWEEP", "DEFY", "TRICK_SHOT", "DEATHBRINGER", "SCOURGE",
                    "BEAM_CELL", "GO_FOR_THE_EYES", "HOLOGRAM"}:
            score += 3  # draw, retrieval or a debuff in addition to attack/defense
        if card.get("upgrade") or card.get("upgrade_level") or card.get("current_upgrade_level"):
            score += 2
        if card.get("rarity") == "Rare":
            score += 2
        energy = card.get("energy_cost") or {}
        cost = energy.get("base")
        if cost is not None and not energy.get("costs_x"):
            if cost > 3:
                score -= 6
            elif cost == 0:
                stars = card.get("star_cost") or {}
                if not stars.get("costs_x") and (stars.get("current") or 0) <= 0:
                    score += 2
            elif (card.get("Damage") or 0) >= 9 * cost or (card.get("Block") or 0) >= 8 * cost:
                score += 2
        # A short deck can use early tempo. Once it takes several turns to
        # cycle, keep space for multipliers and cards that fix a real deficit.
        return score - min(6, max(0, (self.size - 11) // 2))

    def remove(self, card: dict) -> tuple:
        name = card["entry"]
        # Keep enough attacks to end a fight and enough block to cycle safely.
        strike = name.startswith("STRIKE_")
        basic = strike or name.startswith("DEFEND_")
        return (name in _CURSES, basic, not card.get("upgrade"),
                strike == (self.attacks >= self.guards), -self.value(card))

    def upgrade(self, card: dict) -> tuple:
        name = card["entry"]
        # Armaments upgrades the hand; Zap and Dualcast become free. Prefer
        # recurring power/weak/vulnerable benefits before flat basic upgrades.
        engine = name in _SCALING or name in {"ARMAMENTS", "ZAP", "DUALCAST", "NEUTRALIZE", "BASH", "LEG_SWEEP"}
        return (not name.startswith(("STRIKE_", "DEFEND_")), self.fit(name) + 4 * engine,
                _guard(card) and self.guards * 3 < self.size, not card.get("upgrade"))


def _deck_choice(action: dict, view: dict, deck: _Deck) -> dict:
    low, high = _bounds(action)
    options = action["options"]
    source = view["choice"].get("source")
    if options and "bundle" in options[0]:
        def score(i: int) -> int:
            return sum(deck.value(c) for c in options[i]["bundle"])
        return _answer(action, [max(range(len(options)), key=score)])
    if any(o.get("deck_index") is not None for o in options):
        remove = source in ("FromDeckGeneric", "FromDeckForTransformation")
        key = deck.remove if remove else deck.upgrade
        indices = sorted(range(len(options)), key=lambda i: key(options[i]), reverse=True)
        # A cancelable service goes back to the same enabled button on cancel.
        return _answer(action, indices[:min(high, max(1, low))])
    if source not in _DRAFT_SOURCES:
        return _choose_cards(action, view, {}, False)
    if "cards" in view["choice"]:
        faces = view["choice"]["cards"]
        if len(faces) != len(options) or any(
                (a["entry"], a["upgrade_level"]) != (b["entry"], b["upgrade"]) for a, b in zip(faces, options)):
            raise PolicyError("draft faces disagree with the ordered legal options")
        options = faces
    # Draft: one mandatory card. Sealed Deck: score again after each pick,
    # so a ten-card grid can build a balanced deck rather than ten payoffs.
    picked = []
    remaining = list(range(len(options)))
    while len(picked) < high:
        best = max(remaining, key=lambda i: deck.value(options[i]))
        card = options[best]
        if len(picked) >= low and deck.value(card) <= 0:
            break
        picked.append(best)
        remaining.remove(best)
        deck.add(card)
    return _answer(action, picked)


def _successors(view: dict) -> dict:
    # Flight grants free travel on every map row, unlike limited-use boots.
    points = view["map"]
    if "FLIGHT" not in view["modifiers"]:
        return {(p["col"], p["row"]): p["children"] for p in points}
    rows = {}
    for p in points:
        rows.setdefault(p["row"], []).append(p)
    return {(p["col"], p["row"]): rows.get(p["row"] + 1, ()) for p in points}


def _route(exits: list[dict], view: dict, hurt: bool) -> dict:
    """Best discounted suffix per public map coordinate; no room generation."""
    if len(exits) == 1:
        return exits[0]
    gold = view.get("gold", 0)
    values = {"Ancient": 0, "Boss": 0, "Unknown": 1, "Treasure": 22, "RestSite": 32 if hurt else 15,
              "Shop": 18 if gold >= 150 else 9 if gold >= 75 else 0,
              "Monster": -10 if hurt else -3, "Elite": -48 if hurt else -30}
    # Vintage.cs: a normal combat trades the usual card offer for a relic.
    if "VINTAGE" in view["modifiers"] and not hurt:
        values["Monster"] = 12
    # Price in one shopping opportunity with current funds, not a fresh
    # purse at every shop. Replan after each actual purchase, fight or heal.
    suffix = {}
    edges = _successors(view)
    for point in sorted(view["map"], key=lambda p: p["row"], reverse=True):
        shop = point["point_type"] == "Shop"
        value = values[point["point_type"]]
        children = edges[point["col"], point["row"]]
        for spent in (False, True):
            future = max((suffix[c["col"], c["row"], spent or shop] for c in children), default=0)
            suffix[point["col"], point["row"], spent] = (0 if shop and spent else value) + .8 * future
    return max(exits, key=lambda a: suffix.get((a["col"], a["row"], False), values[a["point_type"]]))


def _rest_heal(view: dict) -> bool:
    # HealRestSiteOption.GetBaseHealAmount: 30% of max HP. Allow some
    # overheal before an unavoidable boss or elite, especially a double boss.
    current = view["current"]
    children = _successors(view).get((current.get("col"), current.get("row")))
    danger = False
    if children is not None:
        types = {(p["col"], p["row"]): p["point_type"] for p in view["map"]}
        danger = all(types[c["col"], c["row"]] in ("Elite", "Boss") for c in children)
    return 100 * view.get("current_hp", 1) <= (85 if danger else 70) * view.get("max_hp", 1)


def risky_event_option(event: str | None, label: str) -> bool:
    """Visible actions that can cause escalating harm or force a curse."""
    return (label in {"SOLO_QUEST", "DOUBLE_DOWN", "DECIPHER", "DECIPHER_1", "RESIST", "REACH_INTO_THE_FLESH",
                      "HELP_IMMEDIATELY", "BE_CAUTIOUS", "IMMERSE", "LINGER", "CLIMB", "REJECTION", "DRINK_WATERS",
                      "BEAT_UP", "DIVE_INTO_WATER", "SLOWLY_FIND_AN_EXIT", "HUG", "TAKE_SOME_TIME", "EXAMINE"}
            or label.startswith(("HOLD_ON_", "REACH_DEEPER_"))
            or (event, label) in {("LOST_WISP", "CLAIM"), ("ROOM_FULL_OF_CHEESE", "SEARCH"), ("BRAIN_LEECH", "RIP"),
                                  ("STONE_OF_ALL_TIME", "PUSH"), ("THIS_OR_THAT", "PLAIN")})


def _event(option: dict, view: dict, hurt: bool) -> int:
    if option.get("is_proceed"):
        return 100
    # EventOption.TextKey identifies the displayed decision even on follow-up
    # pages with the same event_id. Never index into a generated ancient pool.
    event = view.get("event_id")
    label = (option.get("text_key") or "").rsplit(".", 1)[-1]
    relic = (option.get("relic_id") or option.get("entry") or "").removeprefix("RELIC.")
    if event == "NEOW":
        if relic in {"NUTRITIOUS_OYSTER", "STONE_HUMIDIFIER", "PHIAL_HOLSTER", "GOLDEN_PEARL"}:
            return 85
        if relic in {"POMANDER", "NEOWS_TALISMAN", "LEAD_PAPERWEIGHT", "SMALL_CAPSULE"}:
            return 75
        if relic in {"CURSED_PEARL", "HEFTY_TABLET", "LEAFY_POULTICE", "NEOWS_BONES", "NEOWS_SACRIFICE",
                     "PRECARIOUS_SHEARS", "SILKEN_TRESS"}:
            return 10
    # An extra energy every turn is worth diluted card pools or losing
    # future income, especially after the starter deck has been improved.
    if relic in {"PRISMATIC_GEM", "ECTOPLASM", "SOZU"}:
        return 80
    if relic in {"FRAGRANT_MUSHROOM", "SERE_TALON", "PRESERVED_FOG", "WHISPERING_EARRING"}:
        return 10
    if risky_event_option(event, label):
        return 10
    if (event, label) in {("DENSE_VEGETATION", "TRUDGE_ON"), ("TRASH_HEAP", "DIVE_IN"),
                          ("ROUND_TEA_PARTY", "PICK_FIGHT"), ("UNREST_SITE", "KILL")}:
        return 10 if hurt or view.get("current_hp", 0) <= 18 else 65
    if event == "MORPHIC_GROVE" and label == "LONER":
        return 80 if hurt or view.get("gold", 0) >= 75 else 20
    if event == "DOORS_OF_LIGHT_AND_DARK" and label == "DARK":
        return 80 if any(c["entry"] in _REMOVABLE for c in view["deck"]) else 20
    if (event, label) in {("SPIRALING_WHIRLPOOL", "DRINK"), ("SAPPHIRE_SEED", "EAT")}:
        return 80 if hurt else 20
    return 50


def _purchase(item: dict, action: dict, deck: _Deck, hurt: bool) -> int:
    entry = action["entry"]
    category = item.get("category")
    curse = not deck.names.keys().isdisjoint(_REMOVABLE)
    if category == "Blitz":
        # FullHealAndMaxHp is itself cursed. Pay that price for a rescue,
        # not merely for a small increase in max HP.
        if entry == "FullHealAndMaxHp" and hurt:
            return 95
        if item.get("is_cursed"):
            return 5
        return {"CardRemoval": 90 if curse else 55, "Relic": 80, "CardUpgrade": 70,
                "RandomUpgrades": 68, "CardEnchant": 65, "RareCardReward": 60}.get(entry, 40)
    if entry in (None, "CARD_REMOVAL"):
        if curse:
            return 95
        return 55 if not deck.size or any(n.startswith(("STRIKE_", "DEFEND_")) for n in deck.names) else 5
    if category == "Relic":
        # The counterfeit applies Confused without Snecko Eye's extra draws.
        if entry == "FAKE_SNECKO_EYE" and deck.confusion_savings <= 0:
            return 0
        if entry in {"VAJRA", "ODDLY_SMOOTH_STONE", "BAG_OF_PREPARATION", "ANCHOR", "HORN_CLEAT",
                     "HAPPY_FLOWER", "BLOOD_VIAL", "MEAT_ON_THE_BONE", "PANTOGRAPH"}:
            return 80
        return 50 if action["cost"] <= 180 else 5
    if category == "Card":
        value = deck.value(item)
        return 60 + value if value >= 4 else 5
    if category == "Potion" and hurt and entry in {"BLOCK_POTION", "FIRE_POTION"}:
        return 45
    return 5


def _reward(action: dict, view: dict, deck: _Deck) -> int:
    offer = _find(view["rewards"], "reward_index", action["reward_index"])
    if "card_index" in action:
        i = action["card_index"]
        if i < len(offer["cards"]):
            value = deck.value(offer["cards"][i])
            return 20 + value if value > 0 else 9 + value
        alt = _find(offer["alternatives"], "card_index", i)["alternative"]
        # After a reroll the card selector is active and Proceed is absent.
        # A single Skip closes it. On the outer screen skip is non-consuming.
        if alt in ("SACRIFICE", "REROLL") or (alt == "Skip" and offer.get("active")):
            return 15
        return -200
    if offer.get("kind") == "PotionReward" and view["belt_full"]:
        return -200
    if offer.get("kind") == "SpecialCardReward" and offer.get("entry") in _CURSES:
        return 5
    return 80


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


def _played_this_turn(index: int, history: Sequence[dict]) -> bool:
    for action in reversed(history):
        if action["kind"] == "play_card":
            if action["combat_card_index"] == index:
                return True
        elif action["kind"] not in ("answer_choice", "use_potion", "discard_potion"):
            break
    return False


def _combat_rank(action: dict, view: dict, coverage: dict, adversarial: bool, low_hp: bool, gap: int,
                 history: Sequence[dict]) -> tuple:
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
    # A free guard can return to hand forever. Its hand slot may change,
    # and rising block makes exact-state cycle detection ineffective.
    if (gap <= 0 and block and not cost and not attack and not damage
            and _played_this_turn(action["combat_card_index"], history)):
        return (float("-inf"),)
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


def _divine(actions: list[dict], board: dict, adversarial: bool) -> dict:
    clicks = [a for a in actions if a["kind"] == "sphere_click"]
    if not clicks:
        raise PolicyError("no hidden divination center")
    if board["tool"] == "small" and not adversarial:
        return next(a for a in actions if a["kind"] == "sphere_tool" and a["tool"] == "big")
    cleared = set(board["cleared"])
    width, height = board["width"], board["height"]

    def area(action: dict) -> int:
        x, y = action["x"], action["y"]
        return sum((i, j) not in cleared for i in range(max(0, x - 1), min(width, x + 2))
                   for j in range(max(0, y - 1), min(height, y + 2)))

    return (min if adversarial else max)(clicks, key=area)


def _ranked(actions: list[dict], view: dict, coverage: dict, adversarial: bool, survival: bool,
            history: Sequence[dict]) -> dict:
    if "crystal_sphere" in view:
        return _divine(actions, view["crystal_sphere"], adversarial)
    deck = None
    if survival and "deck" in view:
        hurt = 10 * view.get("current_hp", 1) <= 7 * view.get("max_hp", 1)
        exits = [a for a in actions if a["kind"] == "select_map_node"]
        if exits:
            return _route(exits, view, hurt)
        deck = _Deck(view["deck"])
    player = next((c for c in view["creatures"] if c.get("is_player")), view)
    low_hp = "current_hp" in player and 2 * player["current_hp"] <= player["max_hp"]
    gap = _pressure(view["creatures"]) - player.get("block", 0)

    def rank(a: dict) -> tuple:
        if a["kind"] == "choose_event_option":
            # Trial.cs:121 marks this reusable modal as IsProceed, but it
            # doesn't advance the page. A scripted click is still legal.
            option = _find(view["event_options"], "index", a["index"])
            if option.get("text_key") == "TRIAL.pages.REJECT.options.DOUBLE_DOWN":
                return (float("-inf"),)
        if a["kind"] == "answer_choice":
            return float("inf"), 100
        if a["kind"] in ("play_card", "use_potion"):
            return _combat_rank(a, view, coverage, adversarial, low_hp, gap, history)
        if deck is not None:
            if a["kind"] == "claim_reward":
                return 0, _reward(a, view, deck)
            if a["kind"] == "buy":
                item = _find(view["stock"], "entry_id", a["entry_id"])
                return 0, _purchase(item, a, deck, hurt), -a["cost"]
            if a["kind"] == "choose_event_option":
                option = _find(view["event_options"], "index", a["index"])
                return 0, _event(option, view, hurt), -a["index"]
            if a["kind"] == "rest":
                if a["option"] == "HEAL":
                    return 0, 95 if _rest_heal(view) else 30
                return 0, {"DIG": 85, "LIFT": 85, "SMITH": 80}.get(a["option"], 60)
        return _room_rank(a, view, coverage, adversarial, low_hp)

    best = max(actions, key=rank)
    if best["kind"] == "answer_choice":
        if deck is not None:
            return _deck_choice(best, view, deck)
        return _choose_cards(best, view, coverage, adversarial)
    return best


def choose(policy: str, observation: dict, actions: list[dict], *, rng: random.Random,
           scripted: dict | None = None, coverage: dict | None = None,
           search: Callable[[list[dict]], dict] | None = None, history: Sequence[dict] = ()) -> dict:
    """Choose one canonical command, never step either engine.

    `history` contains already submitted public commands, not snapshots.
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
            proposed = _ranked(domains, visible(observation), priorities, policy == "adversarial",
                               policy == "survival", history)
        return resolve(domains, proposed)
    except PolicyError:
        raise
    except (KeyError, IndexError, ValueError, TypeError, AttributeError) as exc:
        raise PolicyError(f"{policy}: {exc}") from exc
