"""Restore worker inputs only at combat setup or the start of a standalone play."""

from __future__ import annotations

from itertools import count
from typing import Any

if __package__:
    from . import protocol
else:
    import protocol

Record = dict[str, Any]
_RELIC_USE_FLAGS = {"MAW_BANK": "HasItemBeenBought", "WONGOS_MYSTERY_TICKET": "GaveRelic", "SILKEN_TRESS": "IsUsed"}


def _wire_card(card: Record, owner: int, instance: int, deck_ids: dict[int, int] | None = None,
               map_deck_version: bool = True) -> Record:
    if card.get("affliction"):
        raise ValueError(f"unsupported initial affliction on {card.get('id')}")
    name = card.get("entry") or protocol.entry(card.get("id"), "CARD")
    out: Record = {
        "instanceId": instance,
        "ownerId": owner,
        "modelEntry": name,
        "upgradeLevel": int(card.get("current_upgrade_level", 0)),
    }
    if name == "GUILTY":
        seen = (card.get("saved_properties") or {}).get("ints", {}).get("CombatsSeen")
        if type(seen) is not int or seen < 0:
            raise ValueError("missing or invalid GUILTY CombatsSeen")
        out["guiltyCombats"] = seen
    if name == "MAD_SCIENCE":
        out["tinkerTimeRider"] = protocol.tinker_rider(card)
        out["cardType"] = card["type"].lower()
    if "deck_version_id" in card:
        dv = card["deck_version_id"]
        if dv is None:
            out["deckVersionId"] = None
        elif map_deck_version:
            if deck_ids is None or int(dv) not in deck_ids:
                raise ValueError(f"unknown deck_version_id {dv} on card {name}")
            out["deckVersionId"] = deck_ids[int(dv)]
    energy = card.get("energy_cost")
    if isinstance(energy, dict):
        if "base" in energy:
            out["baseCost"] = int(energy["base"])
        if "costs_x" in energy:
            out["costsX"] = bool(energy["costs_x"])
        if "canonical" in energy:
            out["canonicalCost"] = int(energy["canonical"])
        local = energy.get("local_modifiers") or []
        if local:
            out["energyCostModifiers"] = [protocol.local_cost(m) for m in local]
        elif energy.get("has_local_modifiers"):
            out["energyCostModifiers"] = []
    stars = card.get("star_cost")
    if isinstance(stars, dict):
        if "base" in stars:
            out["starCost"] = int(stars["base"])
        if "costs_x" in stars:
            out["starCostX"] = bool(stars["costs_x"])
        temps = stars.get("temporary_star_costs") or []
        if temps:
            out["temporaryStarCosts"] = [protocol.star_cost(t) for t in temps]
    for key, wire in (("base_replay_count", "baseReplayCount"), ("extra_replay_this_turn", "extraReplayThisTurn")):
        if key in card:
            out[wire] = int(card[key])
    if "has_single_turn_sly" in card:
        out["singleTurnSly"] = bool(card["has_single_turn_sly"])
    if "keywords" in card:
        kws = []
        for kw in card.get("keywords") or []:
            lowered = str(kw).lower()
            if lowered not in protocol.KEYWORDS:
                raise ValueError(f"unknown card keyword: {kw}")
            kws.append(protocol.KEYWORDS[lowered])
        out["keywords"] = kws
    if "tags" in card:
        tags = []
        for tag in card.get("tags") or []:
            lowered = str(tag).lower()
            if lowered not in protocol.TAGS:
                raise ValueError(f"unknown card tag: {tag}")
            tags.append(protocol.TAGS[lowered])
        out["tags"] = tags
    ench = card.get("enchantment")
    if ench is not None:
        if not isinstance(ench, dict):
            raise ValueError("invalid enchantment snapshot")
        raw_id = ench.get("id") or ench.get("modelId") or ench.get("modelEntry")
        if not isinstance(raw_id, str):
            raise ValueError("missing enchantment id")
        model_entry = raw_id.removeprefix("ENCHANTMENT.")
        amount = ench.get("amount") or 0
        disabled = ench.get("status") == "Disabled" or bool(ench.get("disabled", False))
        item: Record = {"modelEntry": model_entry, "amount": int(amount), "disabled": disabled}
        if model_entry == "MOMENTUM":
            item["momentumDamage"] = protocol.momentum_damage(ench)
        out["enchantment"] = item
    return out


def _powers(c: Record, ids) -> list[Record]:
    result = []
    for power, name, _, applier, target in protocol.power_instances(c):
        item = {"amount": power["amount"], "skipNextDurationTick": power["skip_next_duration_tick"],
                "instanceId": next(ids), "modelEntry": name, "powerType": power["type"].lower(),
                "stackType": power["stack_type"].lower(), "allowNegative": power["allow_negative"],
                "applierId": applier, "targetId": target}
        protocol.power_payload(power, item)
        result.append(item)
    return result


def _creature(c: Record, ids: Any = None, *, status_fields: bool = False) -> Record:
    category, name = c["model_id"].split(".", 1)
    result = {"id": c["combat_id"], "modelCategory": category, "modelEntry": name,
              "side": c["side"].lower(), "currentHp": c["current_hp"], "maxHp": c["max_hp"],
              "block": c["block"], "powers": []}
    if c["is_player"]:
        result["playerId"] = int(c["player_net_id"])
    elif c["is_pet"]:
        result["petOwnerId"] = int(c["pet_owner_net_id"])
    elif c["is_monster"]:
        machine = c["monster"]["move_state_machine"]
        if machine["performed_first_move"]:
            raise ValueError("already-running monster state at combat_setup")
        # Formation is an input to the opening roll, not an already planned move.
        result["monsterSlotName"] = c.get("slot_name") or ""
        result["monsterMoveId"] = machine["current_state_id"]
        if name == "AEONGLASS":
            # Aeonglass.cs:161–165 increments the two counters on either side
            # of card generation. Only a settled pair fits Lean's single counter.
            fields = c["monster"].get("custom_fields")
            if not isinstance(fields, dict):
                raise ValueError("missing Aeonglass escalation counters")
            strength = fields.get("additionalStrength")
            wither = fields.get("witherUpgradeCount")
            if type(strength) is not int or type(wither) is not int or strength < 0 or strength != wither:
                raise ValueError("invalid or unsettled Aeonglass escalation counters")
            result["monsterEscalation"] = strength
        if status_fields:
            monster = c["monster"]
            result.update(
                monsterStateLog=machine.get("state_log") or [],
                monsterNextMoveId=(monster.get("next_move") or {}).get("id"),
                monsterIntendsToAttack=bool(monster.get("intends_to_attack", False)),
                monsterSpawnedThisTurn=bool(monster.get("spawned_this_turn", False)),
            )
            if result["monsterNextMoveId"] is None:
                result.pop("monsterNextMoveId")
    if c.get("powers"):
        if ids is None:
            raise ValueError("expected pre-hook combat_setup, not an active combat with powers")
        result["powers"] = _powers(c, ids)
    return result


def _base_max_energy(combat_player: Record, run_player: Record) -> int:
    value = combat_player.get("base_max_energy")
    if value is None:
        value = run_player.get("max_energy")
    if type(value) is not int:
        raise ValueError("missing or invalid player base_max_energy")
    return value


def _wire_relic(r: Record, run: Record, card_ids: dict[int, int], owner: int) -> Record:
    name = r["entry"]
    saved = r.get("saved_properties") or {}
    ints, flags = saved.get("ints") or {}, saved.get("bools") or {}
    private = r.get("custom_fields") or {}
    used = r["is_used_up"]
    use_key = _RELIC_USE_FLAGS.get(name, "WasUsed")
    if type(used) is not bool or (use_key in flags and flags[use_key] is not used):
        raise ValueError(f"inconsistent {name} use state")
    out = {"modelEntry": name, "rarity": r["rarity"].lower(), "isMelted": r["is_melted"],
           "isUsedUp": used, "isWax": r["is_wax"], "counter": protocol.relic_counter(r, r["display_amount"], run)}
    if name == "PAELS_TOOTH":
        cards = (saved.get("cardArrays") or {}).get("SerializableCards")
        if not isinstance(cards, list) or len(cards) != out["counter"]:
            raise ValueError("missing or inconsistent PAELS_TOOTH SerializableCards")
        stored = []
        for c in cards:
            if (not isinstance(c, dict) or c.get("type") != "SerializableCard" or
                    type(c.get("instance_id")) is not int or type(c.get("upgrade_level")) is not int or
                    c["upgrade_level"] < 0 or c.get("enchantment") or c.get("props")):
                raise ValueError("invalid or unsupported PAELS_TOOTH saved card")
            stored.append({"modelEntry": protocol.entry(c.get("id"), "CARD"), "ownerId": owner,
                           "instanceId": c["instance_id"], "upgradeLevel": c["upgrade_level"]})
        out["storedCards"] = stored
    elif name == "LAVA_ROCK":
        # A live snapshot can be on either side of a native save/load, even
        # when HasTriggered is true. Status itself is not a saved property.
        disabled = r["status"] == "Disabled"
        if used or r["status"] not in ("Normal", "Disabled") or (disabled and not (out["counter"] or r["is_melted"])):
            raise ValueError("inconsistent LAVA_ROCK status")
        out["disabledUntilReload"] = disabled and not r["is_melted"]
    elif name == "SILVER_CRUCIBLE":
        out["treasureRoomsEntered"] = ints.get("TreasureRoomsEntered", 0)
    elif name == "JOSS_PAPER":
        out["jossPaperEtherealCount"] = private.get("etherealCount", 0)
    elif name == "POCKETWATCH":
        out["pocketwatchPlayedLastTurn"] = private.get("cardsPlayedLastTurn", 0)
    elif name == "PEN_NIB" and private.get("attackToDouble") is not None:
        card = private["attackToDouble"]
        if not isinstance(card, dict) or card.get("instance_id") not in card_ids:
            raise ValueError("unresolved PEN_NIB attackToDouble")
        out["attackToDoubleCardId"] = card_ids[card["instance_id"]]
    elif name in ("VENERABLE_TEA_SET", "FAKE_VENERABLE_TEA_SET"):
        out["teaSetArmed"] = flags.get("GainEnergyInNextCombat", r["status"] == "Active")
    elif name == "WUPPY":
        out["wuppyMaxHp"] = ints["MaxHp"]
    return out


def _combat_context(run: Record, combat: Record) -> Record:
    mode, level = protocol.run_config(run)
    dominion = combat.get("dominion_id")
    if dominion is not None and mode != "Dread":
        raise ValueError("dominion requires Dread mode")
    return {"gameMode": mode, "ascensionLevel": level, "actIndex": run["current_act_index"],
            "dominionEntry": protocol.entry(dominion, "DOMINION") if dominion is not None else None}


def initial(snapshot: Record, setup_payload: Record | None = None,
            base_run_state: Record | None = None) -> Record:
    snapshot = protocol.normalize_snapshot(snapshot, base_run_state)
    run, combat = snapshot["run_state"], snapshot["combat_state"]
    context = _combat_context(run, combat)
    if combat["current_side"] != "Player" or combat["round_number"] != 1:
        raise ValueError("need a fresh combat_setup")
    encounter_is_weak = bool((setup_payload or {}).get("is_weak"))
    creatures = [_creature(c) for c in combat["creatures"]]
    if len({c["id"] for c in creatures}) != len(creatures):
        raise ValueError("duplicate creature ID")
    wire = protocol.wire_streams(snapshot)
    point = run.get("current_map_point_type")
    wire.update(context, combatId=int(combat["combat_id"]), historyStartsAtCombatStart=True,
                encounterEntry=protocol.entry(combat["encounter_id"], "ENCOUNTER"),
                roomType=run["room_stack"][-1]["room_type"].lower(),
                isSubroom=len(run["room_stack"]) > 1,
                mapPointType=point[:1].lower() + point[1:] if point else "unassigned",
                seed=run["run_rng_set"]["seed_u64"], totalFloors=run["total_floor"],
                allies=[c for c in creatures if c["side"] == "player"],
                enemies=[c for c in creatures if c["side"] == "enemy"], players=[], gold=[],
                encounterIsWeak=encounter_is_weak)
    coord = run.get("current_map_coord")
    wire["monsterSeedOffset"] = 0 if coord is None else coord["col"] + coord["row"]
    wire["monsterStreams"] = [[c["combat_id"], c["monster"]["rng"]] for c in combat["creatures"]
                              if c.get("monster")]
    players = {p["net_id"]: p for p in run["players"]}
    choice_ids = snapshot["synchronizer_ids"]["choice_ids"]
    # PlayerChoiceSynchronizer.ReserveChoiceId grows _choiceIds lazily; slots
    # after the recorded tail have not reserved anything and start at zero.
    if len(choice_ids) > len(players):
        raise ValueError("invalid choice synchronizer slot count")
    if choice_ids:
        choice_ids = choice_ids + [0] * (len(players) - len(choice_ids))
    wire["nextChoiceIds"] = [[int(p["net_id"]), i] for p, i in zip(run["players"], choice_ids)]
    # Permanent cards and in-combat network indices are separate namespaces. Old
    # sessions have no deck_version_id; never infer it by matching identical cards.
    deck_ids: dict[int, int] = {}
    deck_id = 1 << 32
    decks = {}
    for player in run["players"]:
        pid = int(player["net_id"])
        decks[pid] = []
        for card in player["master_deck"]:
            decks[pid].append(_wire_card(card, pid, deck_id, map_deck_version=False))
            if card.get("instance_id") is not None:
                deck_ids[card["instance_id"]] = deck_id
            deck_id += 1
    ids = set()
    for p in combat["players"]:
        rp = players[p["player_net_id"]]
        pid = int(rp["net_id"])
        if any(p["piles"][name] for name in protocol.PILES if name != "Draw") or p["orb_queue"]["orbs"]:
            raise ValueError("expected fresh piles and orb queue at combat_setup")
        draw = []
        for card in p["piles"]["Draw"]:
            cid = int(card["combat_card_index"])
            if cid in ids or not 0 <= cid < 2**32:
                raise ValueError(f"invalid combat card index {cid}")
            ids.add(cid)
            item = _wire_card(card, pid, cid, deck_ids=deck_ids, map_deck_version=True)
            draw.append(item)
        wire["gold"].append([pid, rp["gold"]])
        potions = []
        for slot in rp["potion_slots"]:
            if slot.get("has_potion"):
                raw = slot.get("id") or slot.get("entry")
                if not isinstance(raw, str):
                    raise ValueError("missing potion model id")
                potions.append({"modelEntry": raw.removeprefix("POTION.")})
            else:
                potions.append({})
        arrows = [{"status": slot["status"].lower()}
                  for slot in p["arrows"] if slot.get("is_available")]
        if len(arrows) != len(p["arrows"]):
            raise ValueError("unsupported pre-impaled arrows at setup")
        card_ids = {c["instance_id"]: c["combat_card_index"] for c in p["piles"]["Draw"] if "instance_id" in c}
        wire["players"].append({
            "playerId": pid, "creatureId": p["creature_combat_id"], "characterEntry": p["character_id"].split(".")[1],
            "energy": p["energy"], "baseMaxEnergy": _base_max_energy(p, rp), "stars": p["stars"],
            "turnNumber": p["turn_number"],
            "deck": decks[pid], "draw": draw, "nonCombatGenerationRng": rp["player_rng_set"]["NonCombatGeneration"],
            "orbCapacity": p["orb_queue"]["capacity"],
            "relics": [_wire_relic(r, run, card_ids, pid) for r in rp["relics"]],
            "playerStreams": [[name, rp["player_rng_set"][name]] for name in protocol.RUN_PLAYER_STREAMS],
            "potions": potions, "arrows": arrows,
        })
    if not wire["players"] or not wire["enemies"]:
        raise ValueError("incomplete combat_setup")
    # At setup every registered card is still present. Older recordings lack
    # the cursor; only here is it recoverable from the initial piles.
    cursor = combat.get("next_combat_card_index")
    first_free = max(ids, default=-1) + 1
    if cursor is not None and cursor != first_free:
        raise ValueError("inconsistent combat_setup card cursor")
    wire["nextInstanceId"] = first_free
    if combat.get("next_creature_id") is not None:
        wire["nextCreatureId"] = int(combat["next_creature_id"])
    return wire


def step_request(before: Record, base_run_state: Record | None = None) -> Record:
    """Build the step-input object for one completed solo PlayCardAction boundary."""
    action = before["payload"]["action"]
    snapshot = protocol.normalize_snapshot(before["state_snapshot"], base_run_state)
    combat, run = snapshot["combat_state"], snapshot["run_state"]
    if len(combat["players"]) != 1 or len(run["players"]) != 1:
        raise ValueError("requires solo combat")
    context = _combat_context(run, combat)
    p, owner = combat["players"][0], run["players"][0]
    if not (p["player_net_id"] == owner["net_id"] == action["owner_id"] and
            p["character_id"] == owner["character_id"]):
        raise ValueError("inconsistent actor")
    if (combat["current_side"] != "Player" or p["phase"] != "Play" or not combat["is_in_progress"] or
            combat["is_ending"] or p["piles"]["Play"] or p["orb_queue"]["orbs"] or p["pets"] or
            combat["escaped_creatures"] or not owner["is_active_for_hooks"]):
        raise ValueError("not an ordinary solo play boundary")
    pid = int(p["player_net_id"])
    deck_ids: dict[int, int] = {}
    deck = []
    for card in owner["master_deck"]:
        dindex = int(card["index"])
        deck.append(_wire_card(card, pid, dindex, map_deck_version=False))
        if card.get("instance_id") is not None:
            deck_ids[int(card["instance_id"])] = dindex
    player: Record = {
        "playerId": pid, "creatureId": p["creature_combat_id"], "energy": p["energy"],
        "characterEntry": protocol.entry(p["character_id"], "CHARACTER"), "turnNumber": p["turn_number"],
        "baseMaxEnergy": _base_max_energy(p, owner), "stars": p["stars"], "relics": [],
        "deck": deck, "arrows": [], "potions": [],
    }
    for slot in p["arrows"]:
        player["arrows"].append({"status": slot["status"].lower()})
    for t in owner["potion_slots"]:
        player["potions"].append({"modelEntry": protocol.entry(t["id"], "POTION")} if t["has_potion"] else {})
    for r in owner["relics"]:
        if r["status"] != "Normal" or r["is_used_up"] or r["is_wax"] or r["is_melted"] or r["stack_count"] != 1:
            raise ValueError(f"stateful relic {r['id']}")
        player["relics"].append({"modelEntry": protocol.entry(r["id"], "RELIC"), "rarity": r["rarity"].lower(),
                                 "counter": protocol.relic_counter(r, r["display_amount"] if r["show_counter"] else -1, run)})
    indices = []
    for pile in protocol.PILES[:-1]:
        cards = []
        for c in p["piles"][pile]:
            idx = int(c["combat_card_index"])
            indices.append(idx)
            cards.append(_wire_card(c, pid, idx, deck_ids=deck_ids, map_deck_version=True))
        player[pile.lower()] = cards
    if any(i < 0 for i in indices) or len(indices) != len(set(indices)):
        raise ValueError("missing or duplicate combat card index")
    played = action["combat_card_index"]
    if not any(c["combat_card_index"] == played and c["id"] == action["card_model_id"]
               for c in p["piles"]["Hand"]):
        raise ValueError("played instance not in hand")
    ids = count(max(indices + [int(x["index"]) for x in owner["master_deck"]] or [-1]) + 1)
    creatures = [_creature(c, ids, status_fields=True) for c in combat["creatures"]]
    allies = [c for c in creatures if c["side"] == "player"]
    enemies = [c for c in creatures if c["side"] == "enemy"]
    if (len({c["id"] for c in creatures}) != len(creatures) or len(allies) != 1 or
            len(enemies) + 1 != len(creatures) or allies[0]["id"] != player["creatureId"] or
            allies[0]["playerId"] != pid or allies[0]["modelEntry"] != player["characterEntry"]):
        raise ValueError("inconsistent combatants")
    target = action["target_id"]
    if target is not None and not any(c["id"] == target for c in creatures):
        raise ValueError("unknown target")
    state = dict(context, combatId=int(combat["combat_id"]), roundNumber=combat["round_number"],
                 encounterEntry=protocol.entry(combat["encounter_id"], "ENCOUNTER"),
                 nextInstanceId=next(ids), players=[player],
                 allies=allies, enemies=enemies, **protocol.wire_streams(snapshot))
    cursor = combat.get("next_combat_card_index")
    if cursor is not None:
        if cursor <= max(indices, default=-1):
            raise ValueError("invalid next combat card index")
        state["nextCombatCardIndex"] = cursor
    if combat.get("next_creature_id") is not None:
        state["nextCreatureId"] = int(combat["next_creature_id"])
    return {"schema": protocol.STEP_INPUT_SCHEMA, "mode": "step", "state": state,
            "cardId": played, "targetId": target, "gold": owner["gold"],
            "orbCapacity": p["orb_queue"]["capacity"], "totalFloors": run["total_floor"],
            "room": run["room_stack"][-1]["room_type"].lower()}
