"""Shared recorder fields, action classification and validation for replay inputs and observations."""

from __future__ import annotations

from decimal import Decimal
from typing import Any

if __package__:
    from . import recording
else:
    import recording

Record = dict[str, Any]
SUPPORTED_SCHEMAS = frozenset(("sts2_ideal.full_recorder.v1", "sts2_ideal.recorder.v2"))
REPLAY_INPUT_SCHEMA = "sts2.replay-input.v4"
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
RUN_PLAYER_STREAMS = ("Rewards", "Shops", "Transformations")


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


def rng_state(s: Record, name: str) -> Record:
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
    return {name: rng_state(raw[name], name) for name in STREAMS}


def wire_streams(snapshot: Record) -> Record:
    rng = streams(snapshot)
    return {field: rng[name] for name, field in STREAMS.items()}


def local_cost(mod: Record) -> Record:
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


def star_cost(t: Record) -> Record:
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


def momentum_damage(ench: Record) -> int:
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


def decimal_magnitude(base: Any, label: str, *, negative: bool = False) -> tuple[int, int]:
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


def power_payload(power: Record, item: Record) -> None:
    name = power["entry"]
    if name not in ("THE_BOMB_POWER", "TORIC_TOUGHNESS_POWER"):
        return
    key = "Damage" if name == "THE_BOMB_POWER" else "Block"
    base = ((power.get("dynamic_vars") or {}).get(key) or {}).get("base")
    mantissa, scale = decimal_magnitude(base, f"{name} {key}.base")
    if key == "Damage":
        if scale:
            raise ValueError("non-integral bombDamage")
        item["bombDamage"] = mantissa
    else:
        item["toricBlock"] = [mantissa, scale]


def power_instances(c: Record):
    """Keep hook order; local instance IDs check identity but never cross the comparison boundary."""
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
        yield power, name, kind, applier, target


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
PLAY_COUNTERS = {
    "KUNAI": ("attacksPlayedThisTurn", 3), "KUSARIGAMA": ("attacksPlayedThisTurn", 3),
    "SHURIKEN": ("attacksPlayedThisTurn", 3), "ORNAMENTAL_FAN": ("attacksPlayedThisTurn", 3),
    "LETTER_OPENER": ("skillsPlayedThisTurn", 3), "NUNCHAKU": ("attacksPlayed", 10),
    "IRON_CLUB": ("cardsPlayed", 4),
}


def relic_counter(relic: Record, display: int, run: Record) -> int:
    if relic["entry"] == "LAVA_ROCK":
        triggered = ((relic.get("saved_properties") or {}).get("bools") or {}).get("HasTriggered")
        if type(triggered) is not bool:
            raise ValueError("missing or invalid LAVA_ROCK HasTriggered")
        return int(triggered)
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
    if relic["entry"] in PLAY_COUNTERS:
        field, _ = PLAY_COUNTERS[relic["entry"]]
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
