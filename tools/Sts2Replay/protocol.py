"""Recorder v1/v2 -> Lean wire initial state and external commands, separate from observations."""

from __future__ import annotations

from decimal import Decimal
from itertools import count
from typing import Any

if __package__:
    from . import recording
else:
    import recording

Record = dict[str, Any]
STEP_INPUT_SCHEMA = "sts2.step-input.v3"
# TinkerTime.cs:115–136: every selectable rider uniquely determines the card type.
TINKER_RIDERS = {
    "SAPPING": "Attack", "VIOLENCE": "Attack", "CHOKING": "Attack",
    "ENERGIZED": "Skill", "WISDOM": "Skill", "CHAOS": "Skill",
    "EXPERTISE": "Power", "CURIOUS": "Power", "IMPROVEMENT": "Power",
}
PILES = ("Hand", "Draw", "Discard", "Exhaust", "Play")
STREAMS = {
    "Shuffle": "shuffleRng", "MonsterAi": "monsterAiRng", "CombatTargets": "rng",
    "CombatEnergyCosts": "combatEnergyCostsRng", "CombatCardSelection": "combatCardSelectionRng",
    "CombatCardGeneration": "combatCardGenerationRng", "CombatPotionGeneration": "combatPotionGenerationRng",
    "CombatOrbs": "combatOrbsRng", "Niche": "nicheRng",
}
ACTIONS = {
    "PlayCardAction": "play_card", "UsePotionAction": "use_potion",
    "DiscardPotionGameAction": "discard_potion", "EndPlayerTurnAction": "end_turn",
    "UndoEndPlayerTurnAction": "undo_end_turn",
}
KEYWORDS = {
    "none": "none", "exhaust": "exhaust", "ethereal": "ethereal", "innate": "innate",
    "unplayable": "unplayable", "retain": "retain", "sly": "sly", "eternal": "eternal",
}
TAGS = {
    "none": "none", "strike": "strike", "defend": "defend", "minion": "minion",
    "ostyattack": "ostyAttack", "shiv": "shiv", "wah": "wah", "cho": "cho",
    "ki": "ki", "shoot": "shoot",
}
_RELIC_USE_FLAGS = {"MAW_BANK": "HasItemBeenBought", "WONGOS_MYSTERY_TICKET": "GaveRelic", "SILKEN_TRESS": "IsUsed"}


def entry(model: Any, category: str) -> str:
    if not isinstance(model, str):
        raise ValueError(f"missing {category} id")
    prefix, sep, name = model.partition(".")
    if prefix != category or not sep or not name:
        raise ValueError(f"invalid {category} id: {model}")
    return name


def classify(record: Record) -> str:
    """Classify execution once, never treat both enqueue and execution as player inputs."""
    kind = record["event_kind"]
    if kind == "action_before_execute":
        action = record["payload"]["action"]
        if action["action_class"] == "ReadyToBeginEnemyTurnAction":
            return "synchronization"
        if action["action_class"] == "GenericHookGameAction":
            return "hook"
        if action["action_class"] in ACTIONS:
            return "external"
        return "unknown_action"
    if kind in {"player_choice_received", "event_option_chosen", "event_vote_changed", "map_vote_changed",
                "reward_selected", "card_reward_rerolled", "rewards_set_skipped", "rest_site_option_before",
                "treasure_votes_changed"}:
        return "external"
    if kind in {"player_choice_reserved", "action_ready_to_resume_after_choice", "action_resumed_in_queue",
                "action_resumed_after_choice", "action_enqueued", "action_cancelled"}:
        return "synchronization"
    if kind == "rng_consumed":
        return "rng"
    return "observation"


class OpeningVictory:
    """CombatManager.cs:633,843–865,1441–1450: victory can precede TurnStarted.

    Require the live ending transition, not just an absent turn or a win flag.
    A normal turn, action or phase change rules out this path permanently.
    """

    def __init__(self):
        self._stage = "waiting"

    @property
    def complete(self) -> bool:
        return self._stage == "complete"

    def observe(self, row: Record) -> None:
        if self._stage in ("excluded", "complete"):
            return
        kind = row["event_kind"]
        cs = (row.get("state_snapshot") or {}).get("combat_state")
        # StartCombatInternal waits for the map move that entered this room
        # (CombatManager.cs:615–618). Its completion isn't a combat action.
        if self._stage == "waiting" and kind == "action_after_execute" and cs and cs.get("is_starting") is True:
            action = row["payload"]["action"]
            if (action["action_class"] == "MoveToMapCoordAction" and action["state"] == "Finished"
                    and action["action_type"] == "NonCombat" and cs.get("is_in_progress") is False):
                return
        if kind in ("turn_started", "turn_ended", "action_before_execute", "action_after_execute",
                    "player_ended_turn", "about_to_switch_to_enemy_turn"):
            self._stage = "excluded"
            return
        if self._stage == "waiting" and kind != "combat_began":
            return
        if not cs and kind not in ("combat_began", "combat_won", "combat_ended"):
            return
        if not cs or cs.get("round_number") != 1 or cs.get("current_side") != "Player":
            self._stage = "excluded"
        elif kind == "combat_began":
            self._stage = "active" if self._stage == "waiting" and cs.get("is_in_progress") is True else "excluded"
        elif kind == "combat_won":
            self._stage = "won" if self._stage == "ending" and cs.get("is_in_progress") is False else "excluded"
        elif kind == "combat_ended":
            self._stage = "complete" if self._stage == "won" and cs.get("is_in_progress") is False else "excluded"
        elif cs.get("is_in_progress") is True:
            players = cs.get("players")
            if (self._stage == "won" or not players or
                    any(p.get("phase") not in ("None", "Start", "AutoPrePlay") for p in players)):
                self._stage = "excluded"
            elif cs.get("is_ending") is True and any(p["phase"] in ("Start", "AutoPrePlay") for p in players):
                self._stage = "ending"
            else:
                self._stage = "active"


def action_input(action: Record) -> Record:
    kind = ACTIONS[action["action_class"]]
    if "input_kind" in action and action["input_kind"] != kind:
        raise ValueError(f"inconsistent input_kind for {action['action_class']}")
    result = {"kind": kind, "player": int(action["owner_id"]), "choices": []}
    if kind == "play_card":
        result.update(card=int(action["combat_card_index"]), entry=action["card_model_id"].removeprefix("CARD."),
                      target=action["target_id"])
    elif kind in ("use_potion", "discard_potion"):
        result["slot"] = int(action["potion_index"])
        if kind == "use_potion":
            result["target"] = action["target_id"]
    return result


def choice_input(payload: Record) -> Record:
    kind = payload["choice_type"]
    if kind == "CombatCard":
        result = {"type": "cards", "ids": [int(c["combat_card_index"]) for c in payload["combat_cards"]]}
    elif kind == "Index" and len(payload["indexes"]) == 1:
        index = payload["indexes"][0]
        result = {"type": "skipped"} if index == -1 else {"type": "index", "index": index}
    elif kind in ("Creature", "Player") or payload.get("target_combat_id") is not None:
        target = payload.get("target_combat_id")
        if target is None:
            target = payload.get("target_player_id")
        if target is None:
            raise ValueError(f"missing creature target for choice: {kind}")
        result = {"type": "creature", "creatureId": int(target)}
    else:
        raise ValueError(f"unsupported choice: {kind}")
    return {"player": int(payload["player_net_id"]), "choice": payload["choice_id"], "result": result}


def _rng_state(s: Record, name: str) -> Record:
    fields = {"counter": s["counter"]}
    for key in ("s0", "s1", "s2", "s3"):
        word = s[key]
        if not isinstance(word, str) or not word.isdecimal() or not 0 <= int(word) < 2**64:
            raise ValueError(f"invalid {name}.{key} RNG word")
        fields[key] = word
    return fields


def streams(snapshot: Record) -> Record:
    raw = snapshot["run_state"]["run_rng_set"]["rngs"]
    for name in STREAMS:
        if name not in raw:
            raise ValueError(f"missing RNG: {name}")
    return {name: _rng_state(raw[name], name) for name in STREAMS}


def wire_streams(snapshot: Record) -> Record:
    rng = streams(snapshot)
    return {field: rng[name] for name, field in STREAMS.items()}


def _local_cost(mod: Record) -> Record:
    if not isinstance(mod, dict):
        raise ValueError("invalid local cost modifier")
    def pick(*names: str, default: Any = None) -> Any:
        for name in names:
            if mod.get(name) is not None:
                return mod[name]
        return default
    amount = pick("Amount", "amount")
    if type(amount) is not int:
        raise ValueError("invalid local cost amount")
    raw_type = str(pick("Type", "type", default="None")).lower()
    kind = {"none": "none", "absolute": "absolute", "relative": "relative"}.get(raw_type)
    if kind is None:
        raise ValueError(f"unsupported local cost type: {raw_type}")
    raw_exp = pick("Expiration", "expiration", default="EndOfCombat")
    if isinstance(raw_exp, int):
        end_of_turn = bool(raw_exp & 2)
        when_played = bool(raw_exp & 4)
    else:
        text = str(raw_exp)
        end_of_turn = "EndOfTurn" in text
        when_played = "WhenPlayed" in text
    reduce_only = bool(pick("IsReduceOnly", "reduceOnly", "is_reduce_only", default=False))
    return {"amount": amount, "type": kind, "endOfTurn": end_of_turn, "whenPlayed": when_played,
            "reduceOnly": reduce_only}


def _star_cost(t: Record) -> Record:
    if not isinstance(t, dict):
        raise ValueError("invalid temporary star cost")
    cost = t.get("Cost", t.get("cost"))
    if type(cost) is not int:
        raise ValueError("invalid temporary star cost value")
    return {
        "cost": cost,
        "endOfTurn": bool(t.get("ClearsWhenTurnEnds", t.get("endOfTurn", False))),
        "whenPlayed": bool(t.get("ClearsWhenCardIsPlayed", t.get("whenPlayed", False))),
    }


def _momentum_damage(ench: Record) -> int:
    # Momentum.cs:10–36. The extractor strips the leading underscore from _extraDamage.
    fields = ench.get("custom_fields")
    if not isinstance(fields, dict) or type(fields.get("extraDamage")) is not int:
        raise ValueError("missing or invalid MOMENTUM custom_fields.extraDamage")
    return fields["extraDamage"]


def tinker_rider(card: Record) -> str:
    fields = card.get("custom_fields")
    rider = fields.get("tinkerTimeRider") if isinstance(fields, dict) else None
    if not isinstance(rider, str):
        raise ValueError("missing or inconsistent MAD_SCIENCE TinkerTime configuration")
    rider = rider.upper()
    if (rider not in TINKER_RIDERS or fields.get("tinkerTimeType") != TINKER_RIDERS[rider]
            or card.get("type") != TINKER_RIDERS[rider]):
        raise ValueError("missing or inconsistent MAD_SCIENCE TinkerTime configuration")
    return rider


def _wire_card(card: Record, owner: int, instance: int, deck_ids: dict[int, int] | None = None,
               map_deck_version: bool = True) -> Record:
    if card.get("affliction"):
        raise ValueError(f"unsupported initial affliction on {card.get('id')}")
    name = card.get("entry") or entry(card.get("id"), "CARD")
    out: Record = {
        "instanceId": instance,
        "ownerId": owner,
        "modelEntry": name,
        "upgradeLevel": int(card.get("current_upgrade_level", 0)),
    }
    if name == "MAD_SCIENCE":
        out["tinkerTimeRider"] = tinker_rider(card)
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
            out["energyCostModifiers"] = [_local_cost(m) for m in local]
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
            out["temporaryStarCosts"] = [_star_cost(t) for t in temps]
    for key, wire in (("base_replay_count", "baseReplayCount"), ("extra_replay_this_turn", "extraReplayThisTurn")):
        if key in card:
            out[wire] = int(card[key])
    if "has_single_turn_sly" in card:
        out["singleTurnSly"] = bool(card["has_single_turn_sly"])
    if "keywords" in card:
        kws = []
        for kw in card.get("keywords") or []:
            lowered = str(kw).lower()
            if lowered not in KEYWORDS:
                raise ValueError(f"unknown card keyword: {kw}")
            kws.append(KEYWORDS[lowered])
        out["keywords"] = kws
    if "tags" in card:
        tags = []
        for tag in card.get("tags") or []:
            lowered = str(tag).lower()
            if lowered not in TAGS:
                raise ValueError(f"unknown card tag: {tag}")
            tags.append(TAGS[lowered])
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
            item["momentumDamage"] = _momentum_damage(ench)
        out["enchantment"] = item
    return out


def _power_payload(power: Record, item: Record) -> None:
    name = power["entry"]
    if name not in ("THE_BOMB_POWER", "TORIC_TOUGHNESS_POWER"):
        return
    key = "Damage" if name == "THE_BOMB_POWER" else "Block"
    base = ((power.get("dynamic_vars") or {}).get(key) or {}).get("base")
    mantissa, scale = _decimal_magnitude(base, f"{name} {key}.base")
    if key == "Damage":
        if scale:
            raise ValueError("non-integral bombDamage")
        item["bombDamage"] = mantissa
    else:
        item["toricBlock"] = [mantissa, scale]


def _decimal_magnitude(base: Any, label: str, *, negative: bool = False) -> tuple[int, int]:
    if type(base) not in (int, Decimal, float):
        raise ValueError(f"missing or invalid {label}")
    # C# decimal; do not round via float or Decimal.normalize's ambient precision.
    value = Decimal(str(base))
    if (not value.is_finite() or (value < 0) != negative or value.adjusted() > 28
            or value.as_tuple().exponent < -28):
        raise ValueError(f"invalid {label}")
    whole, _, fraction = format(value.copy_abs(), "f").partition(".")
    fraction = fraction.rstrip("0")
    mantissa = int(whole + fraction)
    if mantissa >= 2**96:
        raise ValueError(f"invalid {label}")
    return mantissa, len(fraction)


def _powers(c: Record, ids: Any = None) -> list[Record]:
    """Keep hook order; local instance IDs check identity but never cross the comparison boundary."""
    result = []
    modes = {}
    seen = set()
    instances = set()
    for power in c["powers"]:
        name = entry(power["id"], "POWER")
        kind = power["instance_type"]
        applier, target = power["applier_combat_id"], power["target_combat_id"]
        if power["owner_combat_id"] != c["combat_id"] or name != power["entry"]:
            raise ValueError(f"inconsistent power identity for {name}")
        iid = power["instance_id"]
        if type(iid) is not int or iid in instances:
            raise ValueError(f"invalid or repeated instance_id for {name}")
        instances.add(iid)
        if kind not in ("None", "Instanced", "InstancedPerApplier") or modes.setdefault(name, kind) != kind:
            raise ValueError(f"invalid or conflicting instance_type for {name}")
        if kind != "Instanced":
            key = (name, applier if kind == "InstancedPerApplier" else None)
            if key in seen:
                raise ValueError(f"duplicate {kind} power {name} on creature {c['combat_id']}")
            seen.add(key)
        item = {"amount": power["amount"]}
        if ids is not None:
            item["skipNextDurationTick"] = power["skip_next_duration_tick"]
            item.update(instanceId=next(ids), modelEntry=name, powerType=power["type"].lower(),
                        stackType=power["stack_type"].lower(), allowNegative=power["allow_negative"])
        else:
            item["entry"] = name
            if kind != "None":
                item["instanceType"] = kind
        if ids is not None or kind != "None":
            item.update(applierId=applier, targetId=target)
        _power_payload(power, item)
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


def normalize_snapshot(snapshot: Record, base_run_state: Record | None = None) -> Record:
    """Resolve a compact v2 combat snapshot against the latest full RunState."""
    run = snapshot.get("run_state")
    if not isinstance(run, dict):
        return snapshot
    mode = run.get("run_state_mode")
    if mode in (None, "full"):
        return snapshot
    if mode != "combat_dynamic":
        raise ValueError(f"unknown run_state_mode: {mode}")
    if base_run_state is None:
        raise ValueError("compact combat_dynamic snapshot requires a full run_state base")
    if any("master_deck" not in p for p in run["players"]):
        raise ValueError("compact snapshot lacks current master_deck; record again with full snapshots")
    return recording.merge_compact_snapshot(snapshot, base_run_state)


def snapshot_from_recording(path: Any, event: Record,
                            base_run_state: Record | None = None) -> Record:
    """Load the compact snapshot's static base from combat_setup when needed."""
    snapshot = event.get("state_snapshot")
    if not isinstance(snapshot, dict):
        raise ValueError("event has no state_snapshot")
    run = snapshot.get("run_state")
    if not isinstance(run, dict) or run.get("run_state_mode") != "combat_dynamic":
        return snapshot
    if base_run_state is None:
        combat_index = int(event.get("combat_index") or 0)
        if combat_index < 1:
            raise ValueError("compact combat snapshot outside combat")
        base_run_state = recording.combat_setup_snapshot(path, combat_index).get("run_state")
    return normalize_snapshot(snapshot, base_run_state)


def _base_max_energy(combat_player: Record, run_player: Record) -> int:
    value = combat_player.get("base_max_energy")
    if value is None:
        value = run_player.get("max_energy")
    if type(value) is not int:
        raise ValueError("missing or invalid player base_max_energy")
    return value


# Save properties are lifetime totals; the HUD may show a modulus or charges remaining.
_RELIC_COUNTERS = {
    "BONE_TEA": "CombatsLeft",
    "BOOK_OF_FIVE_RINGS": "CardsAdded",
    "BYRDPIP": "SwoopsPlayed",
    "EMBER_TEA": "CombatsLeft",
    "FAKE_HAPPY_FLOWER": "TurnsSeen",
    "FISHING_ROD": "CombatsSeen",
    "GALACTIC_DUST": "StarsSpent",
    "GIRYA": "TimesLifted",
    "GOLDEN_COMPASS": "GoldenPathAct",
    "HAPPY_FLOWER": "TurnsSeen",
    "IRON_CLUB": "CardsPlayed",
    "JOSS_PAPER": "CardsExhausted",
    "LASTING_CANDY": "CombatRewardsSeen",
    "NUNCHAKU": "AttacksPlayed",
    "PAELS_WING": "RewardsSacrificed",
    "PEN_NIB": "AttacksPlayed",
    "PENDULUM": "TurnsSeen",
    "POLLINOUS_CORE": "TurnsSeen",
    "PUMPKIN_CANDLE": "KindleCount",
    "SILVER_CRUCIBLE": "TimesUsed",
    "SWORD_OF_STONE": "ElitesDefeated",
    "TOY_BOX": "CombatsSeen",
    "TEA_OF_DISCOURTESY": "CombatsLeft",
    "TUNING_FORK": "SkillsPlayed",
    "WINGED_BOOTS": "TimesUsed",
    "WONGOS_MYSTERY_TICKET": "CombatsFinished",
    "WUPPY": "CurrentHp",
}


# DoActivateVisuals temporarily shows the threshold for one second, even
# when another play already advanced the underlying count (LetterOpener.cs:27–39,73–84,109–135).
_PLAY_COUNTERS = {
    "KUNAI": ("attacksPlayedThisTurn", 3), "KUSARIGAMA": ("attacksPlayedThisTurn", 3),
    "SHURIKEN": ("attacksPlayedThisTurn", 3), "ORNAMENTAL_FAN": ("attacksPlayedThisTurn", 3),
    "LETTER_OPENER": ("skillsPlayedThisTurn", 3), "NUNCHAKU": ("attacksPlayed", 10),
    "IRON_CLUB": ("cardsPlayed", 4),
}


def _relic_state(relic: Record) -> Record:
    state = {k: relic[k] for k in ("entry", "display_amount", "status", "is_used_up", "is_melted", "is_wax")}
    private = relic.get("custom_fields") or {}
    if private.get("isActivating") and relic["entry"] in _PLAY_COUNTERS:
        key, threshold = _PLAY_COUNTERS[relic["entry"]]
        if state["display_amount"] != threshold or state["status"] != "Normal":
            raise ValueError(f"inconsistent activation display: {relic['entry']}")
        count = private[key] % threshold
        state.update(display_amount=count, status="Active" if count == threshold - 1 else "Normal")
    return state


def _relic_counter(relic: Record, display: int, run: Record) -> int:
    if relic["entry"] == "FUR_COAT" and not relic["is_melted"]:
        saved = relic.get("saved_properties") or {}
        marked = (saved.get("bools") or {}).get("FurCoatCoordsSet")
        if marked is False:
            return 0
        arrays = saved.get("intArrays") or {}
        cols, rows = arrays.get("FurCoatCoordCols"), arrays.get("FurCoatCoordRows")
        coord = run.get("current_map_coord")
        if (marked is not True or not isinstance(coord, dict) or
                type(coord.get("col")) is not int or type(coord.get("row")) is not int or
                not isinstance(cols, list) or not isinstance(rows, list) or len(cols) != len(rows) or
                any(type(n) is not int for axis in (cols, rows) for n in axis)):
            raise ValueError("missing or invalid FUR_COAT room coordinates")
        # FurCoat.GetMarkedCoords pairs by index. ActIndex gates generation, not combat entry.
        return int((coord["col"], coord["row"]) in zip(cols, rows))
    # Timed relics can suppress their HUD counter while still having charges.
    counters = (relic.get("saved_properties") or {}).get("ints") or {}
    key = _RELIC_COUNTERS.get(relic["entry"])
    if key in counters:
        return counters[key]
    private = relic.get("custom_fields") or {}
    if relic["entry"] in _PLAY_COUNTERS:
        field, _ = _PLAY_COUNTERS[relic["entry"]]
        if field in private:
            return private[field]
    if relic["entry"] == "PERMAFROST" and "activatedThisCombat" in private:
        return int(private["activatedThisCombat"])
    if relic["entry"] == "SILKEN_TRESS":
        return int(relic["is_used_up"])
    if relic["entry"] == "SILVER_CRUCIBLE" or relic["entry"] == "WINGED_BOOTS":
        return 3 - display
    if relic["entry"] == "WONGOS_MYSTERY_TICKET":
        return 5 - display
    return display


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
           "isUsedUp": used, "isWax": r["is_wax"], "counter": _relic_counter(r, r["display_amount"], run)}
    if name == "TOY_BOX":
        out["waxCombats"] = out["counter"]
    elif name == "PAELS_TOOTH":
        cards = (saved.get("cardArrays") or {}).get("SerializableCards")
        if not isinstance(cards, list) or len(cards) != out["counter"]:
            raise ValueError("missing or inconsistent PAELS_TOOTH SerializableCards")
        stored = []
        for c in cards:
            if (not isinstance(c, dict) or c.get("type") != "SerializableCard" or
                    type(c.get("instance_id")) is not int or type(c.get("upgrade_level")) is not int or
                    c["upgrade_level"] < 0 or c.get("enchantment") or c.get("props")):
                raise ValueError("invalid or unsupported PAELS_TOOTH saved card")
            stored.append({"modelEntry": entry(c.get("id"), "CARD"), "ownerId": owner,
                           "instanceId": c["instance_id"], "upgradeLevel": c["upgrade_level"]})
        out["storedCards"] = stored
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


def run_config(run: Record) -> tuple[str, int]:
    # RunState.CreateShared creates the run models from the mode, not vice versa.
    mode = run["game_mode"]
    custom = run["is_custom_game"]
    if mode not in ("Standard", "Dread", "Blitz", "Daily") or custom is not False:
        raise ValueError(f"unsupported game_mode={mode}, custom={custom}")
    if run.get("modifiers"):
        raise ValueError(f"unsupported {mode} modifiers: {run['modifiers']}")
    level = run["ascension_level"]
    if type(level) is not int or not 0 <= level <= (5 if mode == "Blitz" else 10) or (mode == "Dread" and level != 10):
        raise ValueError(f"invalid {mode} ascension: {level}")
    for model in run.get("run_models") or []:
        if model != "RUN.MULTIPLAYER_SCALING_MODEL" and not (
                mode in ("Dread", "Blitz") and model == f"RUN.{mode.upper()}_RUN_MODEL"):
            raise ValueError(f"inconsistent {mode} run model: {model}")
    return mode, level


def _combat_context(run: Record, combat: Record) -> Record:
    mode, level = run_config(run)
    dominion = combat.get("dominion_id")
    if dominion is not None and mode != "Dread":
        raise ValueError("dominion requires Dread mode")
    return {"gameMode": mode, "ascensionLevel": level, "actIndex": run["current_act_index"],
            "dominionEntry": entry(dominion, "DOMINION") if dominion is not None else None}


def initial(snapshot: Record, setup_payload: Record | None = None,
            base_run_state: Record | None = None) -> Record:
    snapshot = normalize_snapshot(snapshot, base_run_state)
    run, combat = snapshot["run_state"], snapshot["combat_state"]
    context = _combat_context(run, combat)
    if combat["current_side"] != "Player" or combat["round_number"] != 1:
        raise ValueError("need a fresh combat_setup")
    encounter_is_weak = bool((setup_payload or {}).get("is_weak"))
    creatures = [_creature(c) for c in combat["creatures"]]
    if len({c["id"] for c in creatures}) != len(creatures):
        raise ValueError("duplicate creature ID")
    rng = streams(snapshot)
    wire = {field: rng[name] for name, field in STREAMS.items()}
    point = run.get("current_map_point_type")
    wire.update(context, combatId=int(combat["combat_id"]), historyStartsAtCombatStart=True,
                encounterEntry=entry(combat["encounter_id"], "ENCOUNTER"),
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
        if any(p["piles"][name] for name in PILES if name != "Draw") or p["orb_queue"]["orbs"]:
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
            "playerStreams": [[name, rp["player_rng_set"][name]] for name in _RUN_PLAYER_STREAMS],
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


_RUN_PLAYER_STREAMS = ("Rewards", "Shops", "Transformations")


def _card_state(c: Record) -> Record:
    energy, star = c["energy_cost"], c["star_cost"]
    enchant, affliction = c.get("enchantment"), c.get("affliction")
    return {"entry": c["entry"], "upgrade": c["current_upgrade_level"],
            "energy": [energy["base"], energy["costs_x"], [_local_cost(m) for m in energy["local_modifiers"]]],
            "star": [star["base"], star["costs_x"], [_star_cost(m) for m in star["temporary_star_costs"]]],
            "keywords": sorted(KEYWORDS[k.lower()] for k in c["keywords"]),
            "tags": sorted(TAGS[k.lower()] for k in c["tags"]),
            "enchantment": None if enchant is None else [entry(enchant["id"], "ENCHANTMENT"),
                enchant["amount"], enchant.get("status") == "Disabled", _momentum_damage(enchant) if enchant["id"] == "ENCHANTMENT.MOMENTUM" else None],
            "affliction": None if affliction is None else entry(affliction["id"], "AFFLICTION"),
            "replay": [c["base_replay_count"], c["extra_replay_this_turn"]],
            "single_turn_sly": c["has_single_turn_sly"],
            "exhaust_on_next_play": c["exhaust_on_next_play"]}


def _power_state(p: Record, arrows: dict[int, int], cards: dict[int, int]) -> Record:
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
            stolen[key[9:]] = list(_decimal_magnitude(value, field, negative=True))
        state["stolen"] = stolen
    elif name == "DAMPEN_POWER":
        state["casters"] = sorted(c["combat_id"] for c in data.pop("casters"))
        levels = {}
        for key, value in data.pop("downgradedCardsToOldUpgradeLevels").items():
            if not key.startswith("card:") or not key[5:].isdecimal():
                raise ValueError(f"unresolved Dampen card {key}")
            levels[str(cards[int(key[5:])])] = value
        state["levels"] = levels
    elif name == "INTERCEPT_POWER":
        state["coveredCreatures"] = [c["combat_id"] for c in data.pop("coveredCreatures")]
    elif name == "NIGHTMARE_POWER":
        selected = data.pop("selectedCard")
        state["selectedCard"] = None if selected is None else [entry(selected["id"], "CARD"), selected["upgrade_level"]]
    elif name == "HARDENED_SHELL_POWER":
        amount, scale = _decimal_magnitude(data.pop("damageReceivedThisTurn"), name)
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
        state["cardsBeingPlayed"] = [cards[c["instance_id"]] for c in data.pop("cardsBeingPlayed")]
    # Dictionary claims exist only inside an unfinished card play. Never trust a
    # checkpoint containing a transient reference we cannot identify independently.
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
    return {"rng": _rng_state(monster["rng"], monster["entry"]), "next_move_id": move["id"],
            "intends_to_attack": monster["intends_to_attack"], "intents": [v["intent_type"] for v in move["intents"]]}


def observed(snapshot: Record, outcome: str, base_run_state: Record | None = None) -> Record:
    if base_run_state is not None:
        snapshot = normalize_snapshot(snapshot, base_run_state)
    cs = snapshot["combat_state"]
    players = {p["net_id"]: p for p in snapshot["run_state"]["players"]}
    result = {"outcome": outcome, "current_side": cs["current_side"], "round_number": cs["round_number"],
              "players": {}, "creatures": {}, "rng": streams(snapshot)}
    result["escaped_creatures"] = [[c["combat_id"], c["model_id"].split(".")[1], c["current_hp"]]
                                   for c in cs["escaped_creatures"]]
    arrows = {a["instance_id"]: i for p in cs["players"] for i, a in enumerate(p["arrows"])}
    cards = {c["instance_id"]: c["combat_card_index"] for p in cs["players"]
             for pile in p["piles"].values() for c in pile}
    for c in cs["creatures"]:
        result["creatures"][str(c["combat_id"])] = {
            "model": c["model_id"].split(".")[1], "block": c["block"], "current_hp": c["current_hp"],
            "max_hp": c["max_hp"], "powers": _powers(c)}
        creature = result["creatures"][str(c["combat_id"])]
        creature["power_state"] = [_power_state(p, arrows, cards) for p in c["powers"]]
        if c.get("monster"):
            creature["monster"] = _monster_state(c)
    for p in cs["players"]:
        pid = p["player_net_id"]
        player = players[pid]
        queue = p["orb_queue"]
        result["players"][pid] = {
            "gold": player["gold"], "master_deck": [_card_state(c) for c in player["master_deck"]],
            "player_rng_set": {name: _rng_state(player["player_rng_set"][name], name)
                               for name in (*_RUN_PLAYER_STREAMS, "NonCombatGeneration")},
            "orb_queue": {"capacity": queue["capacity"], "orbs": [
                [o["entry"], o["passive_val"], o["evoke_val"]] for o in queue["orbs"]]},
            "arrows": [[a["status"], a["is_available"]] for a in p["arrows"]],
            "relics": [_relic_state(r) for r in player["relics"]],
            "card_state": {k: [_card_state(c) for c in p["piles"][k]] for k in PILES},
            "turn_number": p["turn_number"], "energy": p["energy"], "stars": p["stars"],
            "potions": [slot.get("entry") for slot in players[pid]["potion_slots"]],
            "piles": {k: [[c["combat_card_index"], c["entry"], c["current_upgrade_level"]]
                          for c in p["piles"][k]] for k in PILES}}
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


def step_request(before: Record, base_run_state: Record | None = None) -> Record:
    """Build the step-input object for one completed solo PlayCardAction boundary."""
    action = before["payload"]["action"]
    snapshot = normalize_snapshot(before["state_snapshot"], base_run_state)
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
        "characterEntry": entry(p["character_id"], "CHARACTER"), "turnNumber": p["turn_number"],
        "baseMaxEnergy": _base_max_energy(p, owner), "stars": p["stars"], "relics": [],
        "deck": deck, "arrows": [], "potions": [],
    }
    for slot in p["arrows"]:
        player["arrows"].append({"status": slot["status"].lower()})
    for t in owner["potion_slots"]:
        player["potions"].append({"modelEntry": entry(t["id"], "POTION")} if t["has_potion"] else {})
    for r in owner["relics"]:
        if r["status"] != "Normal" or r["is_used_up"] or r["is_wax"] or r["is_melted"] or r["stack_count"] != 1:
            raise ValueError(f"stateful relic {r['id']}")
        player["relics"].append({"modelEntry": entry(r["id"], "RELIC"), "rarity": r["rarity"].lower(),
                                 "counter": _relic_counter(r, r["display_amount"] if r["show_counter"] else -1, run)})
    indices = []
    for pile in PILES[:-1]:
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
                 encounterEntry=entry(combat["encounter_id"], "ENCOUNTER"),
                 nextInstanceId=next(ids), players=[player],
                 allies=allies, enemies=enemies, **wire_streams(snapshot))
    cursor = combat.get("next_combat_card_index")
    if cursor is not None:
        if cursor <= max(indices, default=-1):
            raise ValueError("invalid next combat card index")
        state["nextCombatCardIndex"] = cursor
    if combat.get("next_creature_id") is not None:
        state["nextCreatureId"] = int(combat["next_creature_id"])
    return {"schema": STEP_INPUT_SCHEMA, "mode": "step", "state": state,
            "cardId": played, "targetId": target, "gold": owner["gold"],
            "orbCapacity": p["orb_queue"]["capacity"], "totalFloors": run["total_floor"],
            "room": run["room_stack"][-1]["room_type"].lower()}


def step_observed(after: Record, base_run_state: Record | None = None) -> Record:
    snapshot = after["state_snapshot"]
    if base_run_state is not None:
        snapshot = normalize_snapshot(snapshot, base_run_state)
    combat = snapshot["combat_state"]
    p, = combat["players"]
    result = {"energy": p["energy"], "stars": p["stars"]}
    for pile in PILES:
        result[pile.lower()] = [[c["combat_card_index"], entry(c["id"], "CARD"), c["current_upgrade_level"]]
                                for c in p["piles"][pile]]
    result["creatures"] = {
        str(c["combat_id"]): {"model": c["model_id"], "hp": c["current_hp"], "maxHp": c["max_hp"],
                              "block": c["block"],
                              "powers": _powers(c)}
        for c in combat["creatures"]}
    if len(result["creatures"]) != len(combat["creatures"]):
        raise ValueError("duplicate creature ID")
    result["rng"] = wire_streams(snapshot)
    return result
