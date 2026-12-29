"""Read solo run observations from full recorder rows, never as simulation inputs."""

if __package__:
    from . import protocol
else:
    import protocol


def _rng(streams: dict) -> dict:
    return {name: protocol.rng_state(state, name) for name, state in streams.items()}


def _card(card: dict) -> dict:
    enchant = card.get("enchantment")
    if enchant is not None:
        name = protocol.entry(enchant["id"], "ENCHANTMENT")
        enchant = [name, enchant["amount"], enchant["status"] == "Disabled",
                   protocol.momentum_damage(enchant) if name == "MOMENTUM" else None]
    return {"entry": card["entry"], "upgrade": card["current_upgrade_level"], "enchantment": enchant}


def _relic(relic: dict, run: dict) -> dict:
    return {"entry": relic["entry"], "counter": protocol.relic_counter(relic, relic["display_amount"], run),
            "is_used_up": relic["is_used_up"], "is_melted": relic["is_melted"], "is_wax": relic["is_wax"]}


def _player(player: dict, run: dict) -> dict:
    odds = player["player_odds_set"]
    return {"character": protocol.entry(player["character_id"], "CHARACTER"), "hp": player["current_hp"],
            "max_hp": player["max_hp"], "gold": player["gold"], "deck": [_card(c) for c in player["master_deck"]],
            "relics": [_relic(r, run) for r in player["relics"]],
            "potions": [s["entry"] if s["has_potion"] else None for s in player["potion_slots"]],
            "rarity_bits": odds["card_rarity_odds"]["f32_bits"], "potion_bits": odds["potion_reward_odds"]["f32_bits"],
            "rng": _rng(player["player_rng_set"])}


def _bag(bag: dict) -> dict:
    # RelicGrabBag.cs:69–92: personal deques only contain standard rarities.
    return {name: [protocol.entry(mid, "RELIC") for mid in ids] for name, ids in bag.items()}


def _reward(reward: dict) -> dict:
    if reward["successfully_selected"]:
        raise ValueError("expected unresolved combat rewards")
    kind = reward["reward_type"]
    if kind == "Gold":
        return {"gold": reward["amount"]}
    if kind == "Potion":
        return {"potion": protocol.entry(reward["potion_id"], "POTION")}
    if kind == "Relic":
        wax = reward.get("is_wax")
        # Only live menus can contain Toy Box's open offer. Earlier recorder
        # combat rows carry no kind and predate IsWax extraction.
        if ("kind" in reward or "is_wax" in reward) and type(wax) is not bool:
            raise ValueError("missing or invalid reward relic wax flag")
        return {"wax_relic" if wax else "relic": protocol.entry(reward["relic_id"], "RELIC")}
    if kind == "RemoveCard":
        return {"remove": True}
    if kind == "SpecialCard":
        return {"special_card": _card(reward["card"])}
    if kind == "Card":
        return {"cards": [_card(c) for c in reward["cards"]]}
    raise ValueError(f"unsupported combat reward: {kind}")


def observed(event: dict, kind: str) -> dict:
    """Project recorder fields available at the corresponding PartyRun boundary."""
    run = event["state_snapshot"]["run_state"]
    # The full recorder rows expose the route, not the unexplored map graph.
    result = {"act": protocol.entry(run["act_id"], "ACT"), "act_index": run["current_act_index"],
              "floor": run["total_floor"], "act_floor": run["act_floor"], "coord": run["current_map_coord"],
              "point_type": run["current_map_point_type"], "visited": run["visited_map_coords"]}
    player, = run["players"]
    streams = run["run_rng_set"]
    result.update(player=_player(player, run), rng=_rng(streams["rngs"]), seed_u64=streams["seed_u64"],
                  ascension_level=run["ascension_level"], game_mode=run["game_mode"])
    if kind == "travel":
        snapshot = event["state_snapshot"]
        combat = snapshot["combat_state"]
        seat, = combat["players"]
        versions = {c["instance_id"]: i for i, c in enumerate(player["master_deck"])}
        result["encounter"] = protocol.entry(event["payload"]["encounter_id"], "ENCOUNTER")
        result["draw"] = [[c["combat_card_index"], versions[c["deck_version_id"]], _card(c)]
                          for c in seat["piles"]["Draw"]]
        result["enemies"] = [[c["combat_id"], c["monster"]["entry"], c["current_hp"], c["max_hp"]]
                             for c in combat["creatures"] if c["side"] == "Enemy"]
        # ReserveChoiceId creates the solo slot lazily on the first choice.
        ids = snapshot["synchronizer_ids"]["choice_ids"]
        result["next_choice"], = ids if ids else [0]
        return result
    if kind == "start":
        visit, = event["payload"]["player_events"]
        result["ancient"] = protocol.entry(event["payload"]["event_id"], "EVENT")
        result["offers"] = [protocol.entry(opt["relic_id"], "RELIC") for opt in visit["options"]]
        result["shared_relic_grab_bag"] = _bag(run["shared_relic_grab_bag"])
        result["relic_grab_bag"] = {"Event": [], "Ancient": [], **_bag(player["relic_grab_bag"])}
        return result
    if kind == "event":
        # BeginEvent precedes RunManager.MarkRoomVisited, just like combat_setup.
        result["event"] = protocol.entry(event["payload"]["event_id"], "EVENT")
        return result
    result["room_cursors"] = run["room_cursors"]
    if kind == "rewards":
        result["rewards"] = [_reward(r) for r in event["payload"]["rewards"]]
    elif kind == "shop":
        inventory, = event["payload"]["inventories"]
        if inventory["player_net_id"] != player["net_id"]:
            raise ValueError("wrong merchant inventory owner")
        result["stock"] = [{"id": e["entry_id"], "cost": e["cost"],
                            "entry": e["model_id"].split(".", 1)[1] if e.get("model_id") else None}
                           for e in inventory["entries"]]
    elif kind == "treasure":
        result["treasure"] = [protocol.entry(mid, "RELIC") for mid in event["payload"]["relic_ids"]]
    elif kind == "final":
        result["event"] = protocol.entry(event["payload"]["event_id"], "EVENT")
    elif kind == "ended":
        result["victory"] = event["payload"]["is_victory"]
    elif kind not in ("ancient", "claim", "cleanup", "option", "rest", "take", "buy", "advance", "load"):
        raise ValueError(f"unknown run checkpoint: {kind}")
    return result
