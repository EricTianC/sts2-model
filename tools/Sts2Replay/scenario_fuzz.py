"""Seeded natural and constructed scenario generation, optionally guided by trusted coverage."""

from __future__ import annotations

import random
from typing import Any

if __package__:
    from . import headless, protocol, scenario_spec
else:
    import headless
    import protocol
    import scenario_spec

Record = dict[str, Any]

# HP paid by AfterObtained, before the constructed combat starts.
_PICKUP_DAMAGE = {"FRAGRANT_MUSHROOM": 15, "PRECARIOUS_SHEARS": 16}

STARTER_FILLERS: dict[str, list[str]] = {
    "IRONCLAD": ["STRIKE_IRONCLAD", "DEFEND_IRONCLAD"],
    "SILENT": ["STRIKE_SILENT", "DEFEND_SILENT"],
    "DEFECT": ["STRIKE_DEFECT", "DEFEND_DEFECT"],
    "NECROBINDER": ["STRIKE_NECROBINDER", "DEFEND_NECROBINDER"],
    "REGENT": ["STRIKE_REGENT", "DEFEND_REGENT"],
    "FOOL": ["STRIKE_FOOL", "DEFEND_FOOL"],
}

# ArchaicTooth.cs:25–53,147–150: the transform consumes a real starter.
_TRANSCENDENCE_STARTERS = {
    "IRONCLAD": "BASH", "SILENT": "NEUTRALIZE", "DEFECT": "DUALCAST",
    "NECROBINDER": "UNLEASH", "REGENT": "FALLING_STAR", "FOOL": "FOOLISH_SHOT",
}


def generate_fuzz_specs(
    catalog: Record,
    *,
    count: int,
    fuzz_seed: int = 20260401,
    coverage_report: Record | None = None,
    natural_ratio: float = 0.25,
) -> list[Record]:
    """Zero-LLM deterministic structured fuzzer targeting diverse characters, cards, relics, potions, and encounters."""
    rng = random.Random(fuzz_seed)

    solo_playable_cards = sorted(
        cid
        for cid, d in catalog["cards"].items()
        if not scenario_spec.card_is_multiplayer_only(d) and scenario_spec.card_has_on_play(d)
    )
    all_relics = sorted(catalog["relics"].keys())
    all_potions = sorted(catalog["potions"].keys())
    all_encounters = sorted(catalog["encounters"].keys())
    weak_encounters = [e for e in all_encounters if catalog["encounters"][e]["is_weak"]]
    normal_encounters = [e for e in all_encounters if not catalog["encounters"][e]["is_weak"]]

    if coverage_report and "tiers" in coverage_report:
        coverage_report = coverage_report["tiers"].get("trusted")
    if coverage_report and isinstance(coverage_report.get("uncovered"), dict):
        uncov = coverage_report["uncovered"]
        priority_cards = [c for c in uncov.get("cards_played_base", []) if c in solo_playable_cards]
        priority_potions = [p for p in uncov.get("potions_used", []) if p in catalog["potions"]]
        priority_relics = [r for r in uncov.get("relics_present", []) if r in catalog["relics"]]
        priority_encounters = [e for e in uncov.get("encounters_seen", []) if e in catalog["encounters"]]
    else:
        priority_cards = list(solo_playable_cards)
        priority_potions = list(all_potions)
        priority_relics = list(all_relics)
        priority_encounters = list(all_encounters)

    rng.shuffle(priority_cards)
    rng.shuffle(priority_potions)
    rng.shuffle(priority_relics)
    rng.shuffle(priority_encounters)

    specs: list[Record] = []
    natural_count = max(0, int(round(count * natural_ratio)))
    card_cursor = 0
    relic_cursor = 0
    potion_cursor = 0
    enc_cursor = 0
    riders = tuple(protocol.TINKER_RIDERS)
    rider_cursor = fuzz_seed

    for i in range(count):
        char = headless.ALL_CHARACTERS[i % len(headless.ALL_CHARACTERS)]
        seed_str = f"FUZZ_{fuzz_seed}_{i:04d}"
        # Rotate policies on each visit to a character, counting visits per mode.
        lap, slot = divmod(i if i < natural_count else i - natural_count, len(headless.ALL_CHARACTERS))
        pol = scenario_spec.BUILTIN_POLICIES[(slot + lap) % len(scenario_spec.BUILTIN_POLICIES)]
        if i < natural_count:
            # Alternate acts too, reversing the pairing each policy cycle.
            # Stagger adjacent pairs of characters so even a short run sees both pairings.
            phase = slot // len(scenario_spec.BUILTIN_POLICIES) + lap // len(scenario_spec.BUILTIN_POLICIES)
            act1 = scenario_spec.VALID_ACT1[(slot + lap + phase) % len(scenario_spec.VALID_ACT1)]
            specs.append(
                {
                    "schema": scenario_spec.SPEC_SCHEMA,
                    "id": f"fuzz_nat_{i:04d}_{char.lower()}",
                    "mode": "natural_run",
                    "character": char,
                    "seed": seed_str,
                    "act1": act1,
                    "ascension": rng.choice([0, 0, 0, 1, 5, 10]),
                    "policy": pol,
                    "max_steps": 80,
                    "explore_steps": scenario_spec.FUZZ_EXPLORE_STEPS,
                    "tags": ["fuzz", "natural_run", act1.lower(), pol],
                }
            )
            continue

        # Pick 2-3 target cards (preferring uncovered) + starter fillers so energy & combat play smoothly.
        target_cards: list[Record] = []
        prefer_entries: list[str] = []
        for _ in range(rng.choice([2, 3])):
            if priority_cards:
                c_id = priority_cards[card_cursor % len(priority_cards)]
                card_cursor += 1
            else:
                c_id = rng.choice(solo_playable_cards)
            upg = rng.random() < 0.35 and scenario_spec.card_can_upgrade(catalog["cards"][c_id])
            target_cards.append({"entry": c_id, "upgraded": upg})
            if c_id == "MAD_SCIENCE":
                target_cards[-1]["tinker_time_rider"] = riders[rider_cursor % len(riders)]
                rider_cursor += 1
            prefer_entries.append(c_id)

        fillers = STARTER_FILLERS[char]
        deck = target_cards + [
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
        ]

        relics: list[str] = []
        for _ in range(rng.choice([0, 1, 1, 2])):
            if priority_relics:
                r_id = priority_relics[relic_cursor % len(priority_relics)]
                relic_cursor += 1
            else:
                r_id = rng.choice(all_relics)
            # MassiveScroll.cs:19–31 requires a multiplayer-only reward pool.
            # Keep its catalog entry and coverage gap, not a fabricated solo reward.
            if r_id != "MASSIVE_SCROLL" and r_id not in relics:
                relics.append(r_id)
        if "ARCHAIC_TOOTH" in relics and not any(
            c["entry"] in _TRANSCENDENCE_STARTERS.values() for c in target_cards
        ):
            deck[-1]["entry"] = _TRANSCENDENCE_STARTERS[char]

        potions: list[str] = []
        if rng.random() < 0.65:
            if priority_potions:
                p_id = priority_potions[potion_cursor % len(priority_potions)]
                potion_cursor += 1
            else:
                p_id = rng.choice(all_potions)
            # Sozu blocks procurement after pickup. Consume the candidate as usual
            # so this constraint does not shift later seeded scenarios.
            if "SOZU" not in relics:
                potions.append(p_id)
                prefer_entries.insert(0, p_id)

        if priority_encounters and rng.random() < 0.7:
            enc_id = priority_encounters[enc_cursor % len(priority_encounters)]
            enc_cursor += 1
        else:
            enc_id = rng.choice(weak_encounters if rng.random() < 0.5 else normal_encounters)

        spec: Record = {
            "schema": scenario_spec.SPEC_SCHEMA,
            "id": f"fuzz_con_{i:04d}_{char.lower()}",
            "mode": "constructed_combat",
            "character": char,
            "seed": seed_str,
            "encounter": enc_id,
            "deck": deck,
            "prefer_entries": prefer_entries,
            "use_potions_policy": True,
            "policy": pol,
            "max_steps": 60,
            "explore_steps": scenario_spec.FUZZ_EXPLORE_STEPS,
            "tags": ["fuzz", "constructed_combat", pol],
        }
        # RelicCmd.Obtain awaits AfterObtained before Player.PopulateCombatState
        # copies the deck. A pickup can remove, transform or upgrade any target.
        # In that case use native shuffle and keep the policy's requested entries.
        if not any(scenario_spec.overrides(catalog["relics"][rid], "AfterObtained") for rid in relics):
            spec["draw_order"] = deck[:len(target_cards) + 1]
        if relics:
            spec["relics"] = relics
            if "SEA_GLASS" in relics:
                spec["sea_glass_character"] = rng.choice(headless.ALL_CHARACTERS)
        if potions:
            spec["potions"] = potions
        if rng.random() < 0.2:
            spec["max_hp"] = 80
            # Both the low and middle rolls can be lethal with two pickups.
            damage = sum(_PICKUP_DAMAGE.get(relic, 0) for relic in relics)
            spec["hp"] = max(rng.choice([12, 25, 80]), damage + 1)
        specs.append(spec)

    return specs
