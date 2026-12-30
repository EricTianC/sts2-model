"""Directed constructed-combat inputs for batch_oracle --specs (no oracle results)."""

from __future__ import annotations

import argparse
import json
from collections.abc import Iterator, Sequence
from itertools import chain
from pathlib import Path

from . import protocol, scenario_spec
from .scenario_spec import Record

# A trailing + selects an upgraded deck instance. Scripts identify plays by entry,
# (entry, target_index) aims a play, and an integer selects a choice option.
Step = str | tuple[str, int] | int
END = "end"
STRIKE, DEFEND = "STRIKE_IRONCLAD", "DEFEND_IRONCLAD"
BEETLE = "SHRINKER_BEETLE_WEAK"
GIANT = "WATERFALL_GIANT_BOSS"
KNOWLEDGE = "KNOWLEDGE_DEMON_BOSS"
INSATIABLE = "THE_INSATIABLE_BOSS"
DESTINY = ("DIVINE_DESTINY",)
BATON = ("CONDUCTORS_BATON",)


def _card(name: str) -> Record:
    return dict(entry=name.removesuffix("+"), upgraded=name.endswith("+"))


def _science(rider: str, upgraded: bool) -> Record:
    return dict(entry="MAD_SCIENCE", upgraded=upgraded, tinker_time_rider=rider)


def _action(step: Step, potions: Sequence[str]) -> Record:
    if isinstance(step, int):
        return dict(kind="answer_choice", option_indices=[step])
    if isinstance(step, tuple):
        entry, target = step
        return dict(kind="play_card", entry=entry, target_index=target)
    if step == END:
        return dict(kind="end_turn")
    if step in potions:
        return dict(kind="use_potion", entry=step)
    return dict(kind="play_card", entry=step.removesuffix("+"))


def _probe(
    name: str, opening: Sequence[str | Record], steps: Sequence[Step], *,
    character: str = "IRONCLAD", encounter: str = BEETLE, hp: int = 42,
    ascension: int = 0, gold: int = 30, relics: Sequence[str] = (),
    potions: Sequence[str] = (), fill: str | None = "BLUDGEON+", fixed_draw: bool = True,
) -> Record:
    deck = [_card(c) if isinstance(c, str) else c for c in opening]
    if fill:
        deck.extend(_card(fill) for _ in range(10 - len(deck)))
    spec = dict(
        schema=scenario_spec.SPEC_SCHEMA, id=name, mode="constructed_combat", seed="CARDS155",
        character=character, encounter=encounter, ascension=ascension, hp=hp, max_hp=max(80, hp),
        gold=gold, deck=deck, keep_starting_relics=False, relics=list(relics), potions=list(potions),
        strict_script=True, action_script=[_action(s, potions) for s in steps],
        explore_steps=len(steps), max_steps=70,
    )
    if fixed_draw:
        spec["draw_order"] = deck
    return spec


def _variants() -> Iterator[Record]:
    for upgrade, suffix in (("", "base"), ("+", "plus")):
        for card in ("ROYAL_GAMBLE", "DEVASTATE", "DECISIONS_DECISIONS"):
            hand = [card + upgrade] + ["DEFEND_REGENT"] * 2 + ["STRIKE_REGENT"] * 2
            steps = [card, 0] if card == "DECISIONS_DECISIONS" else [card]
            yield _probe(f"{card.lower()}_{suffix}", hand, steps, character="REGENT", relics=DESTINY)
        hand = ["PRODUCTION+", "DOUBLE_ENERGY+", "BANSHEES_CRY" + upgrade]
        yield _probe(f"banshees_cry_{suffix}", hand, hand, character="NECROBINDER")
    for card in ("ALIGNMENT", "COMET", "CRESCENT_SPEAR", "DYING_STAR", "NEUTRON_AEGIS",
                 "RESONANCE", "SEVEN_STARS", "THE_SMITH"):
        hand = [card + "+", "FALLING_STAR", "VENERATE", "DEFEND_REGENT", "STRIKE_REGENT"]
        yield _probe(card.lower() + "_plus", hand, [card], character="REGENT", relics=DESTINY)
    for card, char in (("BURY", "NECROBINDER"), ("METEOR_STRIKE", "DEFECT"),
                       ("ZAP", "DEFECT"), ("EXPERTISE", "SILENT")):
        hand = ["PRODUCTION", card + "+", "STRIKE_" + char] + ["DEFEND_" + char] * 2
        yield _probe(card.lower() + "_plus", hand, hand[:2], character=char)
    yield _probe("mythic_form_base", ["MYTHIC_FORM"] + ["WOUND"] * 4, ["MYTHIC_FORM", END], character="FOOL")


def _passives() -> Iterator[Record]:
    for name, hand in (
        ("ethereal", ["CLUMSY", "DAZED", "ASCENDERS_BANE", "FOLLY", "VOID"]),
        ("curse_harm", ["BAD_LUCK", "DECAY", "REGRET", "DEBT", "BURN"]),
        ("status_harm", ["INFECTION", "WITHER", "TOXIC", "BECKON", "WOUND"]),
    ):
        yield _probe(name, hand, [END])
    yield _probe("curse_duration", ["SHAME", "DOUBT"] * 2 + ["INJURY"], [END] * 3, fill=DEFEND)
    yield _probe("retain", ["POOR_SLEEP", "SADNESS", "WOUND", "SOOT", "CURSE_OF_THE_BELL"], [END])
    plays = ["SPORE_MIND", "BECKON", "TOXIC"]
    yield _probe("inherits_play", plays + ["WOUND", "SOOT"], plays)
    yield _probe("enthralled", ["ENTHRALLED", STRIKE, DEFEND], ["ENTHRALLED", STRIKE])
    yield _probe("normality", ["NORMALITY"] + ["SLICE"] * 4, ["SLICE"] * 3 + [END])
    yield _probe("writhe", [DEFEND] * 5 + ["WRITHE", "FOLLY"], [END])
    yield _probe("greed", ["CURSE_OF_THE_BELL", "GREED", "GUILTY", "SOOT", "INJURY"], [END])
    plays = ["DEBRIS", "SLIMED", "DEPRECATED_CARD", "TOXIC"]
    yield _probe("status_plays", plays + ["WOUND"], plays)
    yield _probe("frantic", ["FRANTIC_ESCAPE", "WOUND"], ["FRANTIC_ESCAPE", END],
                 encounter=INSATIABLE, hp=22, fill=DEFEND)
    for option in (0, 1):
        steps = [END, option] + ([END] * 4 + [option]) * 2 + [END]
        yield _probe(f"knowledge{option}", [DEFEND] * 10, steps, encounter=KNOWLEDGE, hp=240)
    plays = ["NEUTRALIZE"] * 2 + ["DEADLY_POISON"] * 2
    yield _probe("weak", plays + ["WOUND"], plays + [END, END], fill=DEFEND)
    plays = ["STRANGLE", "STRANGLE", DEFEND]
    yield _probe("strangle", plays + ["WOUND"] * 2, plays + [END])
    plays = ["SHIV", "SHIV", "DEFEND_SILENT"]
    yield _probe("helical", plays + ["WOUND"] * 2, plays + [END], character="SILENT", relics=["HELICAL_DART"])
    yield _probe("split_bombs", ["THE_BOMB", "THE_BOMB+"] + ["WOUND"] * 3, ["THE_BOMB"] * 2 + [END] * 3,
                 encounter=GIANT, hp=96, fill=DEFEND, relics=["LANTERN"])
    plays = [STRIKE, "SLICE", "THE_HUNT+"]
    yield _probe("hunt", plays, plays, encounter="TOADPOLES_WEAK")
    yield _probe("melody", ["WAH_CHO_KI", "CODA+"], ["WAH_CHO_KI", "CODA"], character="FOOL", relics=BATON)
    yield _probe("nemesis", ["BLUDGEON+"] * 10, [], encounter="TEST_SUBJECT_BOSS", hp=260)


def _upgrades() -> Iterator[Record]:
    for rider in protocol.TINKER_RIDERS:
        for upgraded, suffix in ((False, "base"), (True, "plus")):
            hand = [_science(rider, upgraded), STRIKE, DEFEND, STRIKE, "WOUND"]
            # Keep the same target alive for the full script, including Violence's three hits.
            yield _probe(f"rider_{rider.lower()}_{suffix}", hand, ["MAD_SCIENCE", STRIKE, DEFEND, END],
                         encounter=GIANT, hp=96)
    # Start at +1. Three Armaments fit alongside Dagger and Wound; use potions beyond that.
    for level in (3, 6):
        arms = ["ARMAMENTS+"] * min(3, level - 1)
        potions = ["BLESSING_OF_THE_FORGE"] * max(0, level - 4)
        yield _probe(f"dagger_{level}", ["DINGY_DAGGER+", *arms, "WOUND"],
                     [*arms, *potions, "DINGY_DAGGER"], potions=potions)


# Each character's first group plays twice directly; the second leads with Production+.
_STACKS = (
    ("IRONCLAD",
     "AUTOMATION BATTLE_TRANCE COLOSSUS CRIMSON_MANTLE CRUELTY FASTEN FEEDING_FRENZY FEEL_NO_PAIN "
     "HELLO_WORLD INFERNO JUGGLING MAD_SCIENCE NOSTALGIA ONE_TWO_PUNCH PANACHE PANIC_BUTTON PREP_TIME "
     "REBOUND RUPTURE SETUP_STRIKE STRATAGEM VICIOUS",
     "BARRICADE CALAMITY CORRUPTION DARK_EMBRACE DEMON_FORM FLAME_BARRIER HELLRAISER JUGGERNAUT "
     "MANGLE MAYHEM PYRE ROLLING_BOULDER STAMPEDE THE_BOMB TORIC_TOUGHNESS UNMOVABLE UNRELENTING"),
    ("SILENT",
     "ACCELERANT ACCURACY AFTERIMAGE ANTICIPATE BLUR BURST CORROSIVE_WAVE INFINITE_BLADES NOXIOUS_FUMES "
     "PHANTOM_BLADES PIERCING_WAIL SHADOW_STEP STRANGLE THE_HUNT TOOLS_OF_THE_TRADE",
     "BULLET_TIME ENVENOM FAN_OF_KNIVES MASTER_PLANNER NIGHTMARE SERPENT_FORM SPEEDSTER WELL_LAID_PLANS WRAITH_FORM"),
    ("REGENT",
     "ARSENAL CHILD_OF_THE_STARS CONVERGENCE CRUSH_UNDER FOREGONE_CONCLUSION HIDDEN_CACHE MONOLOGUE "
     "PALE_BLUE_DOT PARRY PILLAR_OF_CREATION REFLECT ROYALTIES SEEKING_EDGE THE_SEALED_THRONE TYRANNY VOID_FORM",
     "GENESIS MONARCHS_GAZE ORBIT SPECTRUM_SHIFT"),
    ("DEFECT",
     "BIASED_COGNITION HOTFIX ITERATION MACHINE_LEARNING SIGNAL_BOOST SMOKESTACK STORM SUBROUTINE "
     "SYNCHRONIZE TRASH_TO_TREASURE",
     "BUFFER CONSUMING_SHADOW CREATIVE_AI ECHO_FORM FERAL"),
    ("NECROBINDER",
     "BORROWED_TIME CALCIFY COUNTDOWN DANSE_MACABRE ENFEEBLING_TOUCH FRIENDSHIP HAUNT NEUROSURGE "
     "OBLIVION PAGESTORM SHROUD SIC_EM SPIRIT_OF_ASH",
     "DEMESNE FORBIDDEN_GRIMOIRE NECRO_MASTERY SENTRY_MODE SLEIGHT_OF_FLESH"),
    ("FOOL",
     "ALL_IS_WELL ARCHERY ENCORE EXPLOSIVE_ARROWS LULLABY QUIETUS SERRATED_ARROWS SHOW_OFF SIMPLETON "
     "SONG_PATH THE_HANGED_MAN VIOLENT_CHORD YAH",
     "ECSTASY HONING LOST_LUTE MOTIF MYTHIC_FORM TUNE"),
)


def _stacks() -> Iterator[Record]:
    cards = ((card, char, prep) for char, direct, costly in _STACKS
             for prep, group in ((False, direct), (True, costly)) for card in group.split())
    for card, char, prep in sorted(cards):
        name = "stack_" + card.lower()
        if card == "MAD_SCIENCE":
            for rider in ("IMPROVEMENT", "CURIOUS"):
                hand = [_science(rider, False), _science(rider, True), DEFEND, STRIKE, "WOUND"]
                yield _probe(f"{name}_{rider.lower()}", hand, [card, card, END])
        elif card == "THE_HUNT":
            yield _probe(name, ["SLICE+", "SLICE+", "THE_HUNT+", "THE_HUNT+", "WOUND"], ["SLICE", card] * 2,
                         character=char, encounter="TOADPOLES_WEAK", relics=["VAJRA"])
        elif card == "VOID_FORM":
            yield _probe(name, [card] + ["WOUND"] * 4 + [card + "+"], [card, card], character=char)
        elif card == "SHADOW_STEP":
            yield _probe(name, [card, "WOUND", "DEFEND_SILENT", "DEFEND_SILENT", "WOUND"],
                         ["DUPLICATOR", card], character=char, potions=["DUPLICATOR"])
        else:
            lead = ["PRODUCTION+"] if prep else []
            hand = lead + [card, card + "+", "DEFEND_" + char, "STRIKE_" + char]
            if not prep:
                hand.append("WOUND")
            plays = [card, 1, card, 0] if card == "NIGHTMARE" else [card, card]
            relics = DESTINY if card in ("REFLECT", "THE_SEALED_THRONE") else ()
            if card == "MANGLE":
                yield _probe(name, hand, lead + plays, character=char, encounter=GIANT, hp=28)
            else:
                yield _probe(name, hand, lead + plays, character=char, relics=relics)


def _reapplications() -> Iterator[Record]:
    plays = ["ZAP+", "SYNCHRONIZE", "SYNCHRONIZE+"]
    yield _probe("orb_focus", plays + ["WOUND"] * 2, plays + [END], character="DEFECT")
    for card, encounter in (("REBOUND", BEETLE), ("UNRELENTING", GIANT)):
        plays = [card, STRIKE, DEFEND]
        yield _probe("replayed_" + card.lower(), plays + ["WOUND"] * 2, ["DUPLICATOR", *plays, END],
                     encounter=encounter, potions=["DUPLICATOR"])
    yield _probe("fatal_twice", ["THE_HUNT+", "THE_HUNT+", "DEFEND_SILENT", "WOUND", "WOUND"],
                 [("THE_HUNT", 2)] * 2, character="SILENT", encounter="SLIMES_NORMAL")
    plays = ["NEUTRALIZE"] * 3 + ["DEADLY_POISON"]
    yield _probe("artifact", plays + ["WOUND"], plays + [END], character="SILENT", encounter="PUNCH_CONSTRUCT_NORMAL")
    plays = ["INFLAME", "SHARED_FATE", "INFLAME+", STRIKE]
    yield _probe("zero_reapply", plays + ["WOUND"], plays)
    plays = ["SHARED_FATE"] * 2 + ["INFLAME"] * 2 + [STRIKE]
    yield _probe("negative_zero", plays, plays)
    hand = [STRIKE, DEFEND] + ["WOUND"] * 3
    potions = ["FLEX_POTION"] * 2
    yield _probe("temporary", hand, [*potions, STRIKE, END], potions=potions)
    potions = ["SHACKLING_POTION"] * 2
    yield _probe("temporary_down", ["WOUND"] * 5, [*potions, END], potions=potions, encounter="PUNCH_CONSTRUCT_NORMAL")
    yield _probe("toxin_nonlethal", ["DEADLY_POISON"] + ["WOUND"] * 4, ["DEADLY_POISON", END],
                 character="SILENT", hp=70, fill="DEFEND_SILENT")
    yield _probe("toxin_lethal", ["DEADLY_POISON+"] * 3 + ["WOUND"] * 2, [("DEADLY_POISON", 2)] * 3 + [END],
                 character="SILENT", encounter="SLIMES_NORMAL")
    for potion in ("BEETLE_JUICE", "CLARITY", "DUPLICATOR", "GIGANTIFICATION_POTION", "MAZALETHS_GIFT",
                   "POWDERED_DEMISE", "RADIANT_TINCTURE", "REGEN_POTION", "SHACKLING_POTION"):
        yield _probe("potion_" + potion.lower(), hand, [potion, potion, STRIKE, END], potions=[potion] * 2)
    yield _probe("snecko", hand, [END], relics=["FAKE_SNECKO_EYE", "SNECKO_EYE"])
    plays = ["PRODUCTION+", "WAH_CHO_KI", "STEADY_CADENCE", "WAH_CHO_KI"]
    yield _probe("baton_twice", plays + ["DEFEND_FOOL"], plays + [END], character="FOOL", relics=BATON)
    yield _probe("step_twice", (["SHADOW_STEP"] + ["WOUND"] * 4) * 2,
                 ["DUPLICATOR", "SHADOW_STEP", END, "SHADOW_STEP", END], character="SILENT", potions=["DUPLICATOR"])


def _controls() -> Iterator[Record]:
    for name, plays in (("sandpit_active", 2), ("sandpit_unchanged", 0)):
        yield _probe(name, [DEFEND] * 5, [END] + ["FRANTIC_ESCAPE"] * plays + [END],
                     encounter=INSATIABLE, hp=76, fill=None)
    for asc in (0, 10):
        yield _probe(f"fake_wither_{asc}", ["WITHER"] + [DEFEND] * 4, [END] * 5,
                     encounter="AEONGLASS_BOSS", hp=275, ascension=asc, fill=None)
    yield _probe("standard_a10", [DEFEND] * 5, [END, "FRANTIC_ESCAPE", END],
                 encounter=INSATIABLE, hp=76, ascension=10, fill=None)
    debt = ["DEBT"] + ["WOUND"] * 4
    yield _probe("short_debt", debt, [END], gold=3)
    yield _probe("control_enthralled", ["WOUND", STRIKE, DEFEND], [STRIKE])
    yield _probe("control_normality", ["WOUND"] + ["SLICE"] * 4, ["SLICE"] * 4 + [END])
    yield _probe("control_debt", debt, [END])
    yield _probe("control_inert", ["SOOT", "WOUND", "INJURY", "CURSE_OF_THE_BELL", "GREED"], [END])
    yield _probe("control_sloth", ["SLICE"] * 10, [END, 1] + [END] * 4 + [1] + ["SLICE"] * 3 + [END],
                 encounter=KNOWLEDGE, hp=125)
    # The relic changes the deck at pickup, before draw order would be applied.
    curses = ["CURSE_OF_THE_BELL", "GREED", "ENTHRALLED", "ASCENDERS_BANE", "FOLLY"]
    yield _probe("eternal_removal", curses + ["INJURY", "NORMALITY", "SOOT", "WOUND", "BLUDGEON+", "BLUDGEON+"],
                 [END], relics=["EMPTY_CAGE"], fixed_draw=False)
    yield _probe("eternal_transform", curses + ["BLUDGEON", STRIKE, DEFEND, "BASH", STRIKE],
                 [END], relics=["ASTROLABE"], fixed_draw=False)
    for name, relics in (("baton", BATON), ("no_baton", ())):
        yield _probe(name, ["WAH_CHO_KI", "CODA+"] + ["WOUND"] * 3, ["WAH_CHO_KI", "CODA", END],
                     character="FOOL", encounter="AEONGLASS_BOSS", hp=80, relics=relics)


def _monster(
    name: str, seed: str, encounter: str, ascension: int, hp: int, steps: Sequence[Step], *,
    card: str = "PERFECTED_STRIKE+", copies: int = 22, max_steps: int = 70,
) -> Record:
    # Unlike the card probes, let the game shuffle, retain the starting relic and
    # allow policy exploration for the whole budget, even with an empty prefix.
    return dict(
        schema=scenario_spec.SPEC_SCHEMA, id=name, mode="constructed_combat", seed=seed,
        character="IRONCLAD", encounter=encounter, ascension=ascension, hp=hp, max_hp=hp,
        deck=[_card(card) for _ in range(copies)], strict_script=True,
        action_script=[_action(s, ()) for s in steps], max_steps=max_steps,
    )


def _monsters() -> Iterator[Record]:
    def guard(name: str, ascension: int) -> Record:
        return _monster(name, "PHASEGUARD", "TURRET_OPERATOR_WEAK", ascension, 160,
                        [("BLUDGEON", 1), END] * 3 + [END] * 2, card="BLUDGEON+", copies=5)

    yield guard("move_guard", 8)
    yield _monster("move_throne", "PHASETHRONE", "QUEEN_BOSS", 9, 450, [])
    yield _monster("move_adapt", "PHASEADAPT", "TEST_SUBJECT_BOSS", 10, 450, [])
    for asc in (7, 9):
        yield guard(f"guard_a{asc}", asc)
    first = ("PERFECTED_STRIKE", 0)
    third = ("PERFECTED_STRIKE", 2)
    yield _monster("throne_preempt", "PHASETHRONE", "QUEEN_BOSS", 9, 450, [first, END] * 2 + [END] * 3, copies=35)
    for hits in (2, 3):
        yield _monster(f"slumber_{hits}", "WAKEGATE", "SLUMBERING_BEETLE_NORMAL", 9, 200,
                       [("TWIN_STRIKE", 2)] * hits + [END] * 3, card="TWIN_STRIKE+", copies=5, max_steps=60)
    yield _monster("cycle_half", "LEDGERHALF", "FROG_KNIGHT_NORMAL", 2, 250, [first, END] * 2 + [END] * 6)
    yield _monster("cycle_bomb", "LEDGERBOMB", "KNIGHTS_ELITE", 3, 380, [END] * 7)
    yield _monster("cycle_counter", "LEDGERCOUNTER", KNOWLEDGE, 4, 390, [], card="WOUND", copies=5)
    yield _monster("cycle_escape", "LEDGERESCAPE", "GREMLIN_MERC_NORMAL", 6, 90, [first] + [END] * 4)
    yield _monster("cycle_reattach", "LEDGERREATTACH", "DECIMILLIPEDE_ELITE", 8, 480,
                   ([third] + [END] * 3 + [first] + [END] * 3) * 3)


def specs() -> list[Record]:
    """Return independent, catalog-validated ScenarioSpecs in deterministic batch order."""
    catalog = scenario_spec.load_catalog()
    result = []
    seen = set()
    for raw in chain(_variants(), _passives(), _upgrades(), _stacks(), _reapplications(), _controls(), _monsters()):
        valid, errors, normalized = scenario_spec.validate_scenario_spec(raw, catalog)
        if not valid or normalized is None:
            raise ValueError(f"{raw['id']}: {'; '.join(errors)}")
        if normalized["id"] in seen:
            raise ValueError(f"duplicate scenario id: {normalized['id']}")
        seen.add(normalized["id"])
        result.append(normalized)
    return result


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="New .jsonl file for batch_oracle --specs")
    parser.add_argument("--group", choices=("directed", "relic-pairs", "relic-combat"), default="directed")
    args = parser.parse_args(argv)
    if args.out.suffix.lower() != ".jsonl":
        parser.error("--out must name a .jsonl file")
    if args.group == "directed":
        scenarios = specs()
    else:
        from . import relic_combat, relic_pairs
        scenarios = relic_pairs.specs() if args.group == "relic-pairs" else relic_combat.specs()
    try:
        with args.out.open("x", encoding="utf-8") as stream:
            for scenario in scenarios:
                print(json.dumps(scenario, separators=(",", ":")), file=stream)
    except FileExistsError:
        parser.error(f"refusing to overwrite {args.out}")
    print(f"Wrote {len(scenarios)} scenarios to {args.out}")


if __name__ == "__main__":
    main()
