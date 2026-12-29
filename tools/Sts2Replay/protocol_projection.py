"""Project observed combat and single-play boundaries for comparison, never worker input."""

from __future__ import annotations

from typing import Any

if __package__:
    from . import protocol
else:
    import protocol

Record = dict[str, Any]


def _relic_state(relic: Record) -> Record:
    state = {k: relic[k] for k in ("entry", "display_amount", "status", "is_used_up", "is_melted", "is_wax")}
    private = relic.get("custom_fields") or {}
    if private.get("isActivating") and relic["entry"] in protocol.PLAY_COUNTERS:
        key, threshold = protocol.PLAY_COUNTERS[relic["entry"]]
        if state["display_amount"] != threshold or state["status"] != "Normal":
            raise ValueError(f"inconsistent activation display: {relic['entry']}")
        count = private[key] % threshold
        state.update(display_amount=count, status="Active" if count == threshold - 1 else "Normal")
    return state


def _powers(c: Record) -> list[Record]:
    result = []
    for power, name, kind, applier, target in protocol.power_instances(c):
        item = {"amount": power["amount"], "entry": name}
        if kind != "None":
            item.update(instanceType=kind, applierId=applier, targetId=target)
        protocol.power_payload(power, item)
        result.append(item)
    return result


def _card_state(c: Record) -> Record:
    energy, star = c["energy_cost"], c["star_cost"]
    enchant, affliction = c.get("enchantment"), c.get("affliction")
    return {"entry": c["entry"], "upgrade": c["current_upgrade_level"],
            "energy": [energy["base"], energy["costs_x"], [protocol.local_cost(m) for m in energy["local_modifiers"]]],
            "star": [star["base"], star["costs_x"], [protocol.star_cost(m) for m in star["temporary_star_costs"]]],
            "keywords": sorted(protocol.KEYWORDS[k.lower()] for k in c["keywords"]),
            "tags": sorted(protocol.TAGS[k.lower()] for k in c["tags"]),
            "enchantment": None if enchant is None else [protocol.entry(enchant["id"], "ENCHANTMENT"),
                enchant["amount"], enchant.get("status") == "Disabled", protocol.momentum_damage(enchant) if enchant["id"] == "ENCHANTMENT.MOMENTUM" else None],
            "affliction": None if affliction is None else protocol.entry(affliction["id"], "AFFLICTION"),
            "replay": [c["base_replay_count"], c["extra_replay_this_turn"]],
            "single_turn_sly": c["has_single_turn_sly"],
            "exhaust_on_next_play": c["exhaust_on_next_play"]}


def _card_indices(cs: Record) -> dict[int, int | None]:
    cards = {}
    for player in cs["players"]:
        for pile in player["piles"].values():
            for card in pile:
                iid = card["instance_id"]
                cards[iid] = card["combat_card_index"] if type(iid) is int and iid not in cards else None
    return cards


def _card_index(cards: dict[int, int | None], iid: int, name: str) -> int:
    index = cards.get(iid)
    if type(index) is not int or not 0 <= index < 2**32:
        raise ValueError(f"unresolved {name} card:{iid}")
    return index


def _card_values(name: str, field: str, data: Record, cards: dict[int, int | None]) -> Record:
    values = data.pop(field, None)
    if not isinstance(values, dict):
        raise ValueError(f"missing or invalid {name}.{field}")
    result = {}
    for key, value in values.items():
        if not key.startswith("card:") or not key[5:].isdecimal():
            raise ValueError(f"unresolved {name} card {key}")
        index = str(_card_index(cards, int(key[5:]), name))
        if index in result or type(value) is not int:
            raise ValueError(f"invalid {name}.{field} entry for {key}")
        result[index] = value
    return result


# DampenPower.cs:29–35,58–68 keeps the original CardModel even after a transform.
# NetCombatCardDb.cs:33–49,102–123 never reassigns its index within the fight.
DampenCards = dict[tuple[int, int], dict[int, int]]


def remember_dampened_cards(cs: Record, history: DampenCards) -> None:
    for creature in cs["creatures"]:
        for power in creature["powers"]:
            if power["entry"] != "DAMPEN_POWER":
                continue
            levels = (power.get("internal_data") or {}).get("downgradedCardsToOldUpgradeLevels")
            if not isinstance(levels, dict) or not levels:
                continue
            saved = history.setdefault((creature["combat_id"], power["instance_id"]), {})
            cards = _card_indices(cs)
            for iid in cards:
                if f"card:{iid}" in levels:
                    index = _card_index(cards, iid, power["entry"])
                    if saved.setdefault(iid, index) != index:
                        raise ValueError(f"ambiguous DAMPEN_POWER card:{iid}")
            by_index = {index: iid for iid, index in saved.items()}
            if len(by_index) != len(saved) or any(
                    index in by_index and by_index[index] != iid for iid, index in cards.items()):
                raise ValueError("ambiguous DAMPEN_POWER combat card index")


def _power_state(p: Record, arrows: dict[int, int], cards: dict[int, int | None],
                 dampened: DampenCards | None) -> Record:
    data = dict(p.get("internal_data") or {})
    data.pop("_type", None)
    state = {"skip": p["skip_next_duration_tick"]}
    name = p["entry"]
    if name == "IMPALED_POWER":
        state["impaled"] = {"slots": [arrows[a["instance_id"]] for a in data.pop("arrowSources")],
                            "hitCounter": p["display_amount"]}
    elif name == "LULLABY_POWER":
        state["paidCompletions"] = sorted(data.pop("paidCompletions"))
    elif name in ("CACOPHONY_POWER", "PANACHE_POWER", "WITHERING_PRESENCE_POWER"):
        state["cardsLeft"] = p["display_amount"]
    elif name in ("AIM_POWER", "VIGOR_POWER", "QUIETUS_POWER", "DISLIKE_YOU_POWER", "GIGANTIFICATION_POWER"):
        state["pendingAttack"] = data.pop("commandToModify") is not None
    elif name in ("POSSESS_STRENGTH_POWER", "POSSESS_SPEED_POWER"):
        field = "stolenStrength" if name == "POSSESS_STRENGTH_POWER" else "stolenDexterity"
        stolen = {}
        for key, value in data.pop(field).items():
            if not key.startswith("creature:") or not key[9:].isdecimal():
                raise ValueError(f"unresolved {name} target {key}")
            # Possess{Strength,Speed}Power.cs:45–65 accumulates negative deltas;
            # Lean stores the positive amount to refund on death.
            stolen[key[9:]] = list(protocol.decimal_magnitude(value, field, negative=True))
        state["stolen"] = stolen
    elif name == "DAMPEN_POWER":
        state["casters"] = sorted(c["combat_id"] for c in data.pop("casters"))
        if dampened is not None:
            cards = dampened.get((p["owner_combat_id"], p["instance_id"]), {})
        state["levels"] = _card_values(name, "downgradedCardsToOldUpgradeLevels", data, cards)
    elif name in ("AFTERIMAGE_POWER", "CALAMITY_POWER", "GRAVITY_POWER", "MONOLOGUE_POWER",
                  "OBLIVION_POWER", "SERPENT_FORM_POWER", "STORM_POWER", "STRANGLE_POWER", "SUBROUTINE_POWER"):
        # CardModel.cs:2123–2163: choices can pause between capture and AfterCardPlayed.
        state["amountsForPlayedCards"] = _card_values(name, "amountsForPlayedCards", data, cards)
    elif name == "RUPTURE_POWER":
        state["playedCards"] = _card_values(name, "playedCards", data, cards)
    elif name == "INTERCEPT_POWER":
        state["coveredCreatures"] = [c["combat_id"] for c in data.pop("coveredCreatures")]
    elif name == "NIGHTMARE_POWER":
        selected = data.pop("selectedCard")
        state["selectedCard"] = None if selected is None else [protocol.entry(selected["id"], "CARD"), selected["upgrade_level"]]
    elif name == "HARDENED_SHELL_POWER":
        amount, scale = protocol.decimal_magnitude(data.pop("damageReceivedThisTurn"), name)
        if scale:
            raise ValueError("non-integral unblocked damage")
        state["damageReceivedThisTurn"] = amount
    elif name == "STRETCH_POWER":
        state["hasPlay"] = data.pop("cardPlay") is not None
    elif name == "SHOW_OFF_POWER":
        state["pendingAttack"] = data.pop("shotCommand") is not None
        state["shotSource"] = data.pop("shotSource") is not None
    elif name == "CURL_UP_POWER":
        state["playedCard"] = data.pop("playedCard") is not None
    elif name == "JUGGLING_POWER":
        state["cardToClone"] = data.pop("cardToClone") is not None
    elif name == "ENCORE_POWER":
        state["cardsBeingPlayed"] = [_card_index(cards, c["instance_id"], name) for c in data.pop("cardsBeingPlayed")]
    # Other transient references still require an independent worker projection.
    for key, value in data.items():
        if key in ("amountsForPlayedCards", "playedCards", "autoPlayingCards", "cardsAndClones"):
            if value not in ([], {}):
                raise ValueError(f"unresolved {name}.{key} at checkpoint")
        else:
            state[key] = value
    return state


def _monster_state(c: Record) -> Record:
    monster = c["monster"]
    move = monster["next_move"]
    return {"rng": protocol.rng_state(monster["rng"], monster["entry"]), "next_move_id": move["id"],
            "intends_to_attack": monster["intends_to_attack"], "intents": [v["intent_type"] for v in move["intents"]]}


def observed(snapshot: Record, outcome: str, base_run_state: Record | None = None, *,
             dampened: DampenCards | None = None) -> Record:
    if base_run_state is not None:
        snapshot = protocol.normalize_snapshot(snapshot, base_run_state)
    cs = snapshot["combat_state"]
    players = {p["net_id"]: p for p in snapshot["run_state"]["players"]}
    result = {"outcome": outcome, "current_side": cs["current_side"], "round_number": cs["round_number"],
              "players": {}, "creatures": {}, "rng": protocol.streams(snapshot)}
    result["escaped_creatures"] = [[c["combat_id"], c["model_id"].split(".")[1], c["current_hp"]]
                                   for c in cs["escaped_creatures"]]
    arrows = {a["instance_id"]: i for p in cs["players"] for i, a in enumerate(p["arrows"])}
    cards = _card_indices(cs)
    for c in cs["creatures"]:
        result["creatures"][str(c["combat_id"])] = {
            "model": c["model_id"].split(".")[1], "block": c["block"], "current_hp": c["current_hp"],
            "max_hp": c["max_hp"], "powers": _powers(c)}
        creature = result["creatures"][str(c["combat_id"])]
        creature["power_state"] = [_power_state(p, arrows, cards, dampened) for p in c["powers"]]
        if c.get("monster"):
            creature["monster"] = _monster_state(c)
    for p in cs["players"]:
        pid = p["player_net_id"]
        player = players[pid]
        queue = p["orb_queue"]
        result["players"][pid] = {
            "gold": player["gold"], "master_deck": [_card_state(c) for c in player["master_deck"]],
            "player_rng_set": {name: protocol.rng_state(player["player_rng_set"][name], name)
                               for name in (*protocol.RUN_PLAYER_STREAMS, "NonCombatGeneration")},
            "orb_queue": {"capacity": queue["capacity"], "orbs": [
                [o["entry"], o["passive_val"], o["evoke_val"]] for o in queue["orbs"]]},
            "arrows": [[a["status"], a["is_available"]] for a in p["arrows"]],
            "relics": [_relic_state(r) for r in player["relics"]],
            "card_state": {k: [_card_state(c) for c in p["piles"][k]] for k in protocol.PILES},
            "turn_number": p["turn_number"], "energy": p["energy"], "stars": p["stars"],
            "potions": [slot.get("entry") for slot in players[pid]["potion_slots"]],
            "piles": {k: [[c["combat_card_index"], c["entry"], c["current_upgrade_level"]]
                          for c in p["piles"][k]] for k in protocol.PILES}}
    return result


def terminal(state: Record) -> Record:
    """PendingLoss does not run victory cleanup (CombatManager.cs:1351–1450)."""
    if state["outcome"] != "victory":
        return state
    result = dict(state)
    result.pop("current_side", None)
    result["creatures"] = {cid: {k: v for k, v in c.items() if k not in ("block", "powers", "power_state")}
                           for cid, c in state["creatures"].items() if c["current_hp"] > 0}
    result["players"] = {pid: {k: v for k, v in p.items() if k not in ("piles", "card_state")}
                         for pid, p in state["players"].items()}
    return result


def step_observed(after: Record, base_run_state: Record | None = None) -> Record:
    snapshot = after["state_snapshot"]
    if base_run_state is not None:
        snapshot = protocol.normalize_snapshot(snapshot, base_run_state)
    combat = snapshot["combat_state"]
    p, = combat["players"]
    result = {"energy": p["energy"], "stars": p["stars"]}
    for pile in protocol.PILES:
        result[pile.lower()] = [[c["combat_card_index"], protocol.entry(c["id"], "CARD"), c["current_upgrade_level"]]
                                for c in p["piles"][pile]]
    result["creatures"] = {
        str(c["combat_id"]): {"model": c["model_id"], "hp": c["current_hp"], "maxHp": c["max_hp"],
                              "block": c["block"],
                              "powers": _powers(c)}
        for c in combat["creatures"]}
    if len(result["creatures"]) != len(combat["creatures"]):
        raise ValueError("duplicate creature ID")
    result["rng"] = protocol.wire_streams(snapshot)
    return result
