"""High-signal tests for tools.Sts2Replay. Run after `lake build sts2sim`."""

from __future__ import annotations

import copy
import gzip
import hashlib
import io
import json
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import ExitStack
from decimal import Decimal
from pathlib import Path
from unittest import mock

from . import differential, display, migrate_v1, protocol, recording, server

RNG = {"counter": 0, "s0": "1", "s1": "2", "s2": "3", "s3": "4"}
STREAM_NAMES = ("Shuffle", "MonsterAi", "CombatTargets", "CombatEnergyCosts", "CombatCardSelection",
                "CombatCardGeneration", "CombatPotionGeneration", "CombatOrbs", "Niche")


def card_snapshot(entry, index, owner, combat_card_index=None, upgrade=0, **over):
    card = {
        "index": index, "instance_id": 1000 + index, "owner_net_id": str(owner),
        "deck_version_id": None, "clone_of_id": None, "combat_card_index": combat_card_index,
        "gains_block": entry.startswith("DEFEND"), "id": f"CARD.{entry}", "entry": entry,
        "type": "Skill" if entry.startswith("DEFEND") or entry == "SURVIVOR" else "Attack",
        "rarity": "Basic", "target_type": "Self" if entry.startswith("DEFEND") or entry == "SURVIVOR" else "AnyEnemy",
        "current_upgrade_level": upgrade, "max_upgrade_level": 1, "is_upgraded": upgrade > 0,
        "base_replay_count": 0, "extra_replay_this_turn": 0, "exhaust_on_next_play": False,
        "should_retain_this_turn": False, "has_single_turn_retain": False, "is_sly_this_turn": False,
        "has_single_turn_sly": False, "is_dupe": False, "floor_added_to_deck": 1,
        "energy_cost": {"canonical": 1, "base": 1, "costs_x": False, "captured_x_value": None,
                        "has_local_modifiers": False, "amount_to_spend": 1, "local_modifiers": []},
        "star_cost": {"canonical": -1, "base": -1, "current": -1, "costs_x": False,
                      "last_stars_spent": 0, "temporary_star_costs": []},
        "keywords": [], "tags": ["Defend"] if entry.startswith("DEFEND") else [],
    }
    card.update(over)
    return card


def creature_snapshot(cid, model_id, side, hp, max_hp, *, is_player=False, player_net_id=None,
                      is_pet=False, pet_owner_net_id=None, powers=None, monster=None):
    return {
        "combat_id": cid, "model_id": model_id, "side": side, "current_hp": hp, "max_hp": max_hp,
        "block": 0, "powers": powers or [], "is_player": is_player, "is_pet": is_pet,
        "is_monster": not is_player and not is_pet, "player_net_id": None if player_net_id is None else str(player_net_id),
        "pet_owner_net_id": None if pet_owner_net_id is None else str(pet_owner_net_id), "monster": monster,
    }


def monster_snapshot():
    return {"entry": "FUZZY_WURM_CRAWLER", "move_state_machine": {"performed_first_move": False, "current_state_id": "FIRST_ACID_GOOP",
                                   "state_log": []},
            "rng": dict(RNG), "next_move": {"id": "UNSET_MOVE", "intents": []}, "intends_to_attack": False, "spawned_this_turn": False}


def make_snapshot(*, game_mode="Standard", is_custom=False, players=None, run_models=None,
                  dominion_id=None, choice_ids=None, enemies=None):
    if players is None:
        players = [{"pid": 1, "character": "SILENT", "draw": ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT",
                                                              "DEFEND_SILENT", "STRIKE_SILENT"],
                    "relics": [], "arrows": [], "potions": [], "card_base": 0}]
    if enemies is None:
        enemies = [len(players)]
    run_players = []
    combat_players = []
    creatures = []
    for slot, spec in enumerate(players):
        pid = spec.get("pid", slot + 1)
        character = spec.get("character", "SILENT")
        base = spec.get("card_base", slot * 100)
        draw = [card_snapshot(entry, i, pid, base + i, **spec.get("card_over", {}).get(entry, {}))
                for i, entry in enumerate(spec.get("draw", []))]
        master = [card_snapshot("STRIKE_SILENT", 0, pid, None, 0)]
        relics = []
        for r in spec.get("relics", []):
            relics.append({"index": len(relics), "instance_id": 2000 + len(relics), "id": f"RELIC.{r}",
                           "entry": r, "rarity": "Starter", "status": "Normal", "stack_count": 1,
                           "show_counter": False, "display_amount": 0, "is_used_up": False,
                           "is_wax": False, "is_melted": False})
        potions = spec.get("potions", [])
        slots = [{"slot_index": i, "has_potion": True, "id": f"POTION.{name}"}
                 if name else {"slot_index": i, "has_potion": False, "id": None} for i, name in enumerate(potions)]
        run_players.append({
            "slot_index": slot, "net_id": str(pid), "character_id": f"CHARACTER.{character}",
            "current_hp": spec.get("hp", 60), "max_hp": 70, "gold": 99, "max_energy": 3,
            "master_deck": master, "relics": relics, "potion_slots": slots,
            "player_rng_set": {"NonCombatGeneration": dict(RNG), "Rewards": dict(RNG),
                               "Shops": dict(RNG), "Transformations": dict(RNG)},
            "is_active_for_hooks": True,
        })
        combat_players.append({
            "player_net_id": str(pid), "creature_combat_id": slot, "character_id": f"CHARACTER.{character}",
            "energy": spec.get("energy", 3), "max_energy": 3, "stars": spec.get("stars", 0),
            "turn_number": 1, "phase": "Play",
            "piles": {"Hand": [], "Draw": draw, "Discard": [], "Exhaust": [], "Play": []},
            "orb_queue": {"capacity": spec.get("orb_capacity", 3), "orbs": []},
            "arrows": spec.get("arrows", []), "pets": [],
        })
        monsters = spec.get("pets", [])
        for pet_entry, pet_id in monsters:
            creatures.append(creature_snapshot(pet_id, f"MONSTER.{pet_entry}", "Player", 60, 60,
                                               is_pet=True, pet_owner_net_id=pid, powers=[]))
        creatures.append(creature_snapshot(slot, f"CHARACTER.{character}", "Player", spec.get("hp", 60), 70,
                                           is_player=True, player_net_id=pid))
    for eid in enemies:
        creatures.append(creature_snapshot(eid, "MONSTER.FUZZY_WURM_CRAWLER", "Enemy", 55, 55,
                                           monster=monster_snapshot()))
    rngs = {name: dict(RNG) for name in STREAM_NAMES}
    snapshot = {
        "run_state": {
            "current_act_index": 0, "act_id": "ACT.OVERGROWTH", "act_floor": 1, "total_floor": 1,
            "ascension_level": 0, "game_mode": game_mode, "is_custom_game": is_custom,
            "run_models": run_models or [], "room_stack": [{"room_type": "Monster"}],
            "run_rng_set": {"seed_u64": "1", "string_seed": "TEST", "rngs": rngs},
            "players": run_players,
        },
        "combat_state": {
            "combat_id": 1, "round_number": 1, "current_side": "Player", "is_in_progress": True,
            "is_ending": False, "encounter_id": "ENCOUNTER.FUZZY_WURM_CRAWLER_WEAK", "dominion_id": dominion_id,
            "next_creature_id": max([c["combat_id"] for c in creatures], default=-1) + 1,
            "players": combat_players, "creatures": creatures, "escaped_creatures": [],
        },
        "synchronizer_ids": {"choice_ids": choice_ids if choice_ids is not None else [7] * len(players)},
    }
    return snapshot


def request_from_snapshot(snapshot, steps):
    initial = protocol.initial(snapshot, {"is_weak": False})
    return {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial, "steps": steps}


def opening_steps():
    return [
        {"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8},
        {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR",
         "target": None, "observe": False},
        {"stepId": 3, "kind": "answer", "player": 1, "choice": 7,
         "result": {"type": "cards", "ids": [1]}, "observe": True, "checkpointSeq": 15},
        {"stepId": 4, "kind": "play_card", "player": 1, "card": 4, "entry": "STRIKE_SILENT",
         "target": 1, "observe": True, "checkpointSeq": 25},
    ]


def event(seq, kind, payload=None, snapshot=None, combat_index=1, active_id=None, active_class=None):
    row = {"schema": "sts2_ideal.full_recorder.v1", "session_id": "TEST", "seq": seq,
           "combat_index": combat_index, "combat_step_idx": seq, "active_action_id": active_id,
           "active_action_class": active_class, "event_kind": kind}
    if payload is not None:
        row["payload"] = payload
    if snapshot is not None:
        row["state_snapshot"] = snapshot
    return row


def write_tmp_recording(directory: Path, events: list[dict], name="test.full.ndjson") -> Path:
    path = directory / name
    with path.open("w", encoding="utf-8") as out:
        for row in events:
            out.write(json.dumps(row, separators=(",", ":")) + "\n")
    return path


ROOT = Path(__file__).resolve().parents[2]


def csharp_test_runner() -> list[str]:
    base = ROOT / "tools" / "Sts2StateRecorderMod.Tests" / "bin" / "Release" / "net9.0"
    executable = base / "Sts2StateRecorderMod.Tests"
    dll = base / "Sts2StateRecorderMod.Tests.dll"
    dotnet = shutil.which("dotnet")
    if dll.exists() and dotnet:
        return [dotnet, str(dll)]
    if executable.exists():
        return [str(executable)]
    raise RuntimeError(
        "C# test project is not built; run `dotnet build tools/Sts2StateRecorderMod.Tests/Sts2StateRecorderMod.Tests.csproj -c Release`"
    )


def v2_record(seq, kind, snapshot=None, payload=None, combat_index=1):
    row = {
        "schema": "sts2_ideal.recorder.v2", "session_id": "TEST", "seq": seq,
        "combat_index": combat_index, "event_kind": kind,
    }
    if payload is not None:
        row["payload"] = payload
    if snapshot is not None:
        row["state_snapshot"] = snapshot
    return (json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8")


def encode_v2_bytes(lines):
    out = io.BytesIO()
    recording.write_v2_stream(iter(lines), out)
    return out.getvalue()


def compact_snapshot(full):
    run = full["run_state"]
    keys = ("current_act_index", "act_floor", "total_floor", "ascension_level", "game_mode",
            "run_models", "run_rng_set")
    dynamic = {key: run[key] for key in keys if key in run}
    dynamic["run_state_mode"] = "combat_dynamic"
    dynamic["players"] = []
    for player in run["players"]:
        keep = ("slot_index", "net_id", "character_id", "current_hp", "max_hp", "gold",
                "master_deck", "player_rng_set", "relics", "potion_slots")
        dynamic["players"].append({key: player[key] for key in keep if key in player})
    result = {"run_state": dynamic, "combat_state": full["combat_state"],
              "synchronizer_ids": full.get("synchronizer_ids")}
    return result


class ReplayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.stack = ExitStack()
        cls.call_worker = staticmethod(cls.stack.enter_context(differential._driver()))

    @classmethod
    def tearDownClass(cls):
        cls.stack.close()

    def test_mad_science_restores_skill_and_rider_from_the_recording(self):
        fields = {"tinkerTimeType": "Skill", "tinkerTimeRider": "Energized"}
        snap = make_snapshot(players=[{"draw": ["MAD_SCIENCE", "STRIKE_SILENT"], "card_over": {
            "MAD_SCIENCE": {"type": "Skill", "target_type": "Self", "custom_fields": fields}}}])
        steps = [{"stepId": 1, "kind": "begin", "observe": False},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "MAD_SCIENCE",
                  "target": None, "observe": True, "checkpointSeq": 10}]
        state = differential._states(self.call_worker(request_from_snapshot(snap, steps)))[10]
        self.assertEqual(state["players"]["1"]["energy"], 4)
        self.assertEqual(state["creatures"]["0"]["block"], 8)
        for invalid in ("None", "Violence"):
            fields["tinkerTimeRider"] = invalid
            with self.assertRaisesRegex(ValueError, "MAD_SCIENCE"):
                request_from_snapshot(snap, steps)

    def test_selected_instance_not_first_equal_card(self):
        response = self.call_worker(request_from_snapshot(make_snapshot(), opening_steps()))
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[15]["players"]["1"]["piles"]["Hand"],
                         [[2, "DEFEND_SILENT", 0], [3, "DEFEND_SILENT", 0], [4, "STRIKE_SILENT", 0]])
        self.assertEqual(states[25]["creatures"]["1"]["current_hp"], 49)
        self.assertEqual(states[25]["players"]["1"]["energy"], 1)

    def test_first_pile_entry_not_power_allocation_assigns_card_index(self):
        snapshot = make_snapshot(players=[{"draw": ["ACCURACY", "BLADE_DANCE", "SURVIVOR"]}])
        steps = [{"stepId": 1, "kind": "begin", "observe": False}]
        for step, index, entry in [(2, 0, "ACCURACY"), (3, 1, "BLADE_DANCE"), (4, 2, "SURVIVOR")]:
            steps.append({"stepId": step, "kind": "play_card", "player": 1, "card": index,
                          "entry": entry, "target": None, "observe": False})
        steps.extend([
            {"stepId": 5, "kind": "answer", "player": 1, "choice": 7,
             "result": {"type": "cards", "ids": [4]}, "observe": False},
            {"stepId": 6, "kind": "play_card", "player": 1, "card": 3, "entry": "SHIV",
             "target": 1, "observe": True, "checkpointSeq": 30},
        ])
        response = self.call_worker(request_from_snapshot(snapshot, steps))
        self.assertNotIn("error", response)
        piles = differential._states(response)[30]["players"]["1"]["piles"]
        self.assertEqual(piles["Hand"], [[5, "SHIV", 0]])
        self.assertIn([4, "SHIV", 0], piles["Discard"])
        self.assertIn([3, "SHIV", 0], piles["Exhaust"])

    def test_cannot_play_discarded_instance(self):
        steps = opening_steps()
        steps[-1]["card"] = 1
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("card 1 not in hand", response["error"])
        self.assertEqual(list(differential._states(response)), [8, 15])

    def test_no_fabricated_choice(self):
        steps = opening_steps()
        steps[2]["result"] = {"type": "cards", "ids": [1]}
        steps[2]["choice"] = 8
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("invalid choice 8", response["error"])
        steps = opening_steps()
        del steps[2]
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("missing choice 7", response["error"])

    def test_unknown_monster_and_missing_rng_are_not_neutral(self):
        snapshot = make_snapshot()
        initial = protocol.initial(snapshot, {"is_weak": False})
        initial["enemies"][0]["modelEntry"] = "NOT_IN_CATALOG"
        request = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": opening_steps()[:1]}
        self.assertIn("unmodeled enemy", self.call_worker(request)["error"])
        initial = protocol.initial(make_snapshot(), {"is_weak": False})
        del initial["combatOrbsRng"]
        request = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": opening_steps()[:1]}
        self.assertIn("missing RNG: CombatOrbs", self.call_worker(request)["error"])

    def test_aeonglass_requires_settled_escalation_counters(self):
        snapshot = make_snapshot()
        snapshot["combat_state"]["encounter_id"] = "ENCOUNTER.AEONGLASS_BOSS"
        enemy = next(c for c in snapshot["combat_state"]["creatures"] if c["is_monster"])
        enemy["model_id"] = "MONSTER.AEONGLASS"
        monster = enemy["monster"]
        monster["move_state_machine"]["current_state_id"] = "EBB_MOVE"
        monster["custom_fields"] = {"additionalStrength": 0, "witherUpgradeCount": 0}
        response = self.call_worker(request_from_snapshot(snapshot, opening_steps()[:1]))
        self.assertNotIn("error", response)
        self.assertIn({"entry": "ARTIFACT_POWER", "amount": 3}, differential._states(response)[8]["creatures"]["1"]["powers"])
        for fields in (None, {"additionalStrength": 1}, {"additionalStrength": 1, "witherUpgradeCount": 2},
                       {"additionalStrength": 0, "witherUpgradeCount": False}):
            monster["custom_fields"] = fields
            with self.assertRaisesRegex(ValueError, "Aeonglass escalation"):
                protocol.initial(snapshot, {"is_weak": False})

    def test_formation_controls_opening_and_next_intent_rolls(self):
        snapshot = make_snapshot(enemies=[1, 2, 3])
        snapshot["combat_state"]["encounter_id"] = "ENCOUNTER.EXOSKELETONS_NORMAL"
        enemies = [c for c in snapshot["combat_state"]["creatures"] if c["is_monster"]]
        for enemy, slot in zip(enemies, ("first", "second", "third"), strict=True):
            enemy.update(model_id="MONSTER.EXOSKELETON", slot_name=slot)
            enemy["monster"]["move_state_machine"]["current_state_id"] = "INIT_MOVE"
            enemy["monster"]["next_move"]["id"] = "UNSET_MOVE"
        steps = opening_steps()[:1] + [
            {"stepId": 2, "kind": "end_turn", "player": 1, "observe": True, "checkpointSeq": 10},
            {"stepId": 3, "kind": "advance_turn", "observe": True, "checkpointSeq": 12}]
        response = self.call_worker(request_from_snapshot(snapshot, steps))
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[8]["rng"]["MonsterAi"]["counter"], 0)
        self.assertEqual(states[10]["rng"]["MonsterAi"], states[8]["rng"]["MonsterAi"])
        self.assertEqual(states[10]["players"]["1"]["piles"]["Hand"], states[8]["players"]["1"]["piles"]["Hand"])
        self.assertEqual(states[12]["rng"]["MonsterAi"]["counter"], 2)
        self.assertEqual(states[12]["creatures"]["0"]["current_hp"], 49)

        enemies[2]["slot_name"] = "fourth"
        response = self.call_worker(request_from_snapshot(snapshot, steps[:1]))
        self.assertNotIn("error", response)
        self.assertEqual(differential._states(response)[8]["rng"]["MonsterAi"]["counter"], 1)
        del enemies[2]["slot_name"]
        response = self.call_worker(request_from_snapshot(snapshot, steps[:1]))
        self.assertIn("invalid monster move state: EXOSKELETON", response["error"])
        snapshot["combat_state"]["encounter_id"] = "ENCOUNTER.UNKNOWN"
        response = self.call_worker(request_from_snapshot(snapshot, steps[:1]))
        self.assertIn("unknown encounter: UNKNOWN", response["error"])

    def test_summon_needs_a_roll_but_summoner_keeps_its_last_move_on_defeat(self):
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"}]
        for hp in (5, 6):
            snap = make_snapshot(players=[{"hp": hp, "draw": ["DEFEND_SILENT"]}])
            cs = snap["combat_state"]
            cs["encounter_id"] = "ENCOUNTER.LIVING_FOG_NORMAL"
            fog = cs["creatures"][1]
            fog.update(model_id="MONSTER.LIVING_FOG", slot_name="livingFog")
            fog["monster"]["move_state_machine"]["current_state_id"] = "BLOAT_MOVE"
            frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
            end = frames[3]
            bomb = end["creatures"]["2"]["monster"]
            if hp == 5:
                self.assertEqual(end["outcome"], "defeat")
                self.assertEqual(end["creatures"]["1"]["monster"]["next_move_id"], "BLOAT_MOVE")
                self.assertEqual((bomb["next_move_id"], bomb["intends_to_attack"], bomb["intents"]),
                                 ("UNSET_MOVE", False, []))
            else:
                self.assertEqual(end["outcome"], "ongoing")
                self.assertEqual((bomb["next_move_id"], bomb["intends_to_attack"], bomb["intents"]),
                                 ("EXPLODE_MOVE", True, ["DeathBlow"]))

    def test_unrolled_rat_branch_is_not_a_performed_move(self):
        snap = make_snapshot(players=[{"hp": 8, "draw": ["DEFEND_SILENT"]}], enemies=[1, 2])
        cs = snap["combat_state"]
        cs["encounter_id"] = "ENCOUNTER.TWO_TAILED_RATS_NORMAL"
        for rat, slot, move in zip(cs["creatures"][1:], ("first", "second"),
                                   ("CALL_FOR_BACKUP_MOVE", "SCRATCH_MOVE"), strict=True):
            rat.update(model_id="MONSTER.TWO_TAILED_RAT", slot_name=slot)
            rat["monster"]["move_state_machine"]["current_state_id"] = move
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[3]["outcome"], "defeat")
        self.assertEqual([frames[3]["creatures"][i]["monster"]["next_move_id"] for i in ("1", "2", "3")],
                         ["CALL_FOR_BACKUP_MOVE", "SCRATCH_MOVE", "UNSET_MOVE"])

    def test_momentum_restores_native_damage_and_accumulates_on_play(self):
        enchant = {"id": "ENCHANTMENT.MOMENTUM", "amount": 5, "status": "Normal",
                   "custom_fields": {"extraDamage": 5}}
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"],
                                      "card_over": {"STRIKE_SILENT": {"enchantment": enchant}}}])
        steps = opening_steps()[:1] + [{"stepId": 2, "kind": "play_card", "player": 1,
                                        "card": 0, "entry": "STRIKE_SILENT", "target": 1, "checkpointSeq": 9}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[9]["creatures"]["1"]["current_hp"], 44)
        self.assertEqual(frames[9]["players"]["1"]["card_state"]["Discard"][0]["enchantment"],
                         ["MOMENTUM", 5, False, 10])
        enchant["custom_fields"]["extraDamage"] = 0
        observed = protocol.observed(snap, "ongoing")["players"]["1"]
        self.assertEqual(observed["card_state"]["Draw"][0]["enchantment"], ["MOMENTUM", 5, False, 0])
        enchant["custom_fields"].clear()
        with self.assertRaisesRegex(ValueError, "MOMENTUM"):
            protocol.initial(snap)

    def test_attack_relic_status_tracks_arming_and_consumption(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"] * 2,
                                      "relics": ["THROWING_AXE", "KUSARIGAMA", "ART_OF_WAR"]}])
        steps = opening_steps()[:1] + [{"stepId": i + 2, "kind": "play_card", "player": 1, "card": i,
                                        "entry": "STRIKE_SILENT", "target": 1, "checkpointSeq": 9 + i}
                                       for i in range(2)]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        statuses = [[r["status"] for r in frames[seq]["players"]["1"]["relics"]] for seq in (8, 9, 10)]
        self.assertEqual(statuses, [["Active", "Normal", "Active"], ["Normal", "Active", "Normal"],
                                    ["Normal", "Normal", "Normal"]])

    def test_active_flowers_reset_on_victory_not_at_counter_wrap_only(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["HAPPY_FLOWER", "FAKE_HAPPY_FLOWER",
                                                                             "BURNING_STICKS"]}])
        for relic, seen in zip(snap["run_state"]["players"][0]["relics"], (1, 3)):
            relic["saved_properties"] = {"ints": {"TurnsSeen": seen}}
        snap["combat_state"]["creatures"][1]["current_hp"] = 6
        steps = opening_steps()[:1] + [{"stepId": 2, "kind": "play_card", "player": 1,
                                        "card": 0, "entry": "STRIKE_SILENT", "target": 1, "checkpointSeq": 9}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[9]["outcome"], "victory")
        for seq, status in ((8, "Active"), (9, "Normal")):
            relics = frames[seq]["players"]["1"]["relics"]
            self.assertEqual([(r["display_amount"], r["status"]) for r in relics], [(n, status) for n in (2, 4, 0)])

    def test_persistent_attack_thresholds_survive_victory_not_turn_bonuses(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"] * 3,
                                      "relics": ["PEN_NIB", "NUNCHAKU", "IRON_CLUB", "KUNAI", "SHURIKEN", "ORNAMENTAL_FAN"]}])
        for relic, prop, n in zip(snap["run_state"]["players"][0]["relics"],
                                  ("AttacksPlayed", "AttacksPlayed", "CardsPlayed"), (7, 7, 1)):
            relic["saved_properties"] = {"ints": {prop: n}}
        steps = [{"stepId": 1, "kind": "begin"}] + [
            {"stepId": i + 2, "kind": "play_card", "player": 1, "card": i, "entry": "STRIKE_SILENT", "target": 1}
            for i in range(3)]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([r["status"] for r in frames[3]["players"]["1"]["relics"]], ["Active"] * 6)
        self.assertEqual([(r["status"], r["display_amount"]) for r in frames[4]["players"]["1"]["relics"]],
                         [("Normal", 0)] * 6)
        snap["combat_state"]["creatures"][1]["current_hp"] = 12
        win = differential._states(self.call_worker(request_from_snapshot(snap, steps[:3])))[3]
        self.assertEqual(win["outcome"], "victory")
        self.assertEqual([r["status"] for r in win["players"]["1"]["relics"]], ["Active"] * 3 + ["Normal"] * 3)

    def test_skill_and_exhaust_counters_arm_independently(self):
        snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"] * 3 + ["SHIV"] * 2,
                                      "relics": ["LETTER_OPENER", "TUNING_FORK", "JOSS_PAPER"]}])
        _, fork, paper = snap["run_state"]["players"][0]["relics"]
        fork["saved_properties"] = {"ints": {"SkillsPlayed": 7}}
        paper["saved_properties"] = {"ints": {"CardsExhausted": 3}}
        for card in snap["combat_state"]["players"][0]["piles"]["Draw"][3:]:
            card["keywords"] = ["Exhaust"]
            card["energy_cost"]["base"] = 0
        steps = [{"stepId": 1, "kind": "begin"}] + [
            {"stepId": i + 2, "kind": "play_card", "player": 1, "card": i,
             "entry": "DEFEND_SILENT" if i < 3 else "SHIV", "target": None if i < 3 else 1} for i in range(5)]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([[r["entry"] for r in frames[i]["players"]["1"]["relics"] if r["status"] == "Active"]
                          for i in (3, 4, 5, 6)], [["LETTER_OPENER", "TUNING_FORK"], [], ["JOSS_PAPER"], []])

    def test_relic_status_at_choice_and_before_flush(self):
        snap = make_snapshot(players=[{"draw": ["SURVIVOR", "DEFEND_SILENT", "STRIKE_SILENT"],
                                      "relics": ["PAELS_EYE", "RIPPLE_BASIN", "VAMBRACE"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR"},
                 {"stepId": 3, "kind": "answer", "player": 1, "choice": 7, "result": {"type": "cards", "ids": [1]}},
                 {"stepId": 4, "kind": "end_turn", "player": 1}, {"stepId": 5, "kind": "advance_turn"}]
        response = self.call_worker(request_from_snapshot(snap, steps))
        self.assertNotIn("error", response)
        frames = differential._states(response)
        self.assertEqual([[r["status"] for r in frames[i]["players"]["1"]["relics"]] for i in (1, 2, 4, 5)],
                         [["Active"] * 3, ["Normal", "Active", "Normal"], ["Normal"] * 3,
                          ["Active", "Active", "Normal"]])

    def test_paels_eye_extra_turn_consumes_activation_only_for_owner(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["PAELS_EYE"]},
                                      {"draw": ["STRIKE_SILENT"], "relics": ["PAELS_EYE"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 2, "card": 100, "entry": "STRIKE_SILENT", "target": 2},
                 {"stepId": 3, "kind": "end_turn", "player": 1}, {"stepId": 4, "kind": "end_turn", "player": 2},
                 {"stepId": 5, "kind": "advance_turn"}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([[frames[i]["players"][pid]["relics"][0]["status"] for pid in ("1", "2")] for i in (2, 5)],
                         [["Active", "Normal"], ["Normal", "Normal"]])
        self.assertEqual([frames[5]["players"][pid]["turn_number"] for pid in ("1", "2")], [2, 1])

    def test_block_debuff_and_rainbow_relics_consume_different_plays(self):
        snap = make_snapshot(players=[{"draw": ["NEUTRALIZE", "DEFEND_SILENT", "INFLAME"],
                                      "card_over": {"INFLAME": {"type": "Power", "target_type": "Self"}},
                                      "relics": ["UNSETTLING_LAMP", "PAELS_LEGION", "RAINBOW_RING", "RIPPLE_BASIN"]}])
        steps = [{"stepId": 1, "kind": "begin"}] + [
            {"stepId": i + 2, "kind": "play_card", "player": 1, "card": i, "entry": name, "target": 1 if not i else None}
            for i, name in enumerate(("NEUTRALIZE", "DEFEND_SILENT", "INFLAME"))]
        steps.extend([{"stepId": 5, "kind": "end_turn", "player": 1}, {"stepId": 6, "kind": "advance_turn"},
                      {"stepId": 7, "kind": "end_turn", "player": 1}, {"stepId": 8, "kind": "advance_turn"}])
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([[r["entry"] for r in frames[i]["players"]["1"]["relics"] if r["status"] == "Active"]
                          for i in (1, 2, 3, 4, 6, 8)], [["UNSETTLING_LAMP", "PAELS_LEGION", "RIPPLE_BASIN"],
                          ["PAELS_LEGION"], [], ["RAINBOW_RING"], ["RIPPLE_BASIN"], ["PAELS_LEGION", "RIPPLE_BASIN"]])

    def test_turn_thresholds_and_hidden_calendar_counter(self):
        snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"],
                                      "relics": ["PENDULUM", "POLLINOUS_CORE", "PAELS_FLESH", "STONE_CALENDAR"]}])
        steps = [{"stepId": 1, "kind": "begin"}]
        for i in range(2, 14, 2):
            steps.extend([{"stepId": i, "kind": "end_turn", "player": 1}, {"stepId": i+1, "kind": "advance_turn"}])
        steps.append({"stepId": 14, "kind": "end_turn", "player": 1})
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([[r["entry"] for r in frames[i]["players"]["1"]["relics"] if r["status"] == "Active"]
                          for i in (3, 5, 7)], [["PENDULUM"], ["POLLINOUS_CORE", "PAELS_FLESH"], ["PAELS_FLESH"]])
        self.assertEqual([(r["status"], r["display_amount"]) for i in (13, 14)
                          for r in [frames[i]["players"]["1"]["relics"][-1]]], [("Active", -1), ("Normal", -1)])
        self.assertEqual(frames[14]["creatures"]["1"]["current_hp"], 3)

    def test_half_hp_and_emotion_chip_clear_on_different_boundaries(self):
        snap = make_snapshot(players=[{"hp": 37, "draw": ["HEMOKINESIS"],
                                      "relics": ["MEAT_ON_THE_BONE", "RED_SKULL", "EMOTION_CHIP"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "HEMOKINESIS", "target": 1},
                 {"stepId": 3, "kind": "end_turn", "player": 1}, {"stepId": 4, "kind": "advance_turn"}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[2]["creatures"]["0"]["current_hp"], 35)
        self.assertEqual([[r["status"] for r in frames[i]["players"]["1"]["relics"]] for i in (1, 2, 4)],
                         [["Normal"] * 3, ["Active"] * 3, ["Active", "Active", "Normal"]])
        snap["combat_state"]["creatures"][1]["current_hp"] = 10
        win = differential._states(self.call_worker(request_from_snapshot(snap, steps[:2])))[2]
        self.assertEqual(win["creatures"]["0"]["current_hp"], 47)
        self.assertEqual([r["status"] for r in win["players"]["1"]["relics"]], ["Normal"] * 3)

    def test_pending_loss_retains_armed_relics_but_lethal_hit_does_not_arm_chip(self):
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"}]
        for hp, enemies, chip in ((4, [1], "Normal"), (5, [1, 2], "Active")):
            snap = make_snapshot(players=[{"hp": hp, "draw": ["STRIKE_SILENT"], "potions": [None],
                                          "relics": ["POCKETWATCH", "BELT_BUCKLE", "EMOTION_CHIP"]}], enemies=enemies)
            end = differential._states(self.call_worker(request_from_snapshot(snap, steps)))[3]
            self.assertEqual(end["outcome"], "defeat")
            self.assertEqual([r["status"] for r in end["players"]["1"]["relics"]], ["Active", "Active", chip])

    def test_wuppy_zero_hp_disables_without_spending(self):
        for hp, status in ((0, "Disabled"), (1, "Normal")):
            snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["WUPPY"]}])
            snap["run_state"]["players"][0]["relics"][0]["saved_properties"] = {"ints": {"CurrentHp": hp, "MaxHp": 60}}
            opened = differential._states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
            pet, = opened["players"]["1"]["relics"]
            self.assertEqual((pet["display_amount"], pet["status"], pet["is_used_up"]), (hp, status, False))

    def test_velvet_choker_counts_started_plays_by_owner_across_a_pause(self):
        snap = make_snapshot(players=[{"draw": ["SURVIVOR", "DEFEND_SILENT", "STRIKE_SILENT"], "relics": ["VELVET_CHOKER"]},
                                      {"draw": ["STRIKE_SILENT"], "relics": ["VELVET_CHOKER"]}])
        steps = [{"stepId": 1, "kind": "begin"},
            {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR"},
            {"stepId": 3, "kind": "play_card", "player": 2, "card": 100, "entry": "STRIKE_SILENT", "target": 2},
            {"stepId": 4, "kind": "answer", "player": 1, "choice": 7, "result": {"type": "cards", "ids": [1]}},
            {"stepId": 5, "kind": "end_turn", "player": 1}, {"stepId": 6, "kind": "end_turn", "player": 2},
            {"stepId": 7, "kind": "advance_turn"}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([[frames[i]["players"][p]["relics"][0]["display_amount"] for p in ("1", "2")]
                          for i in (2, 3, 4, 7)], [[1, 0], [1, 1], [1, 1], [0, 0]])

    def test_velvet_choker_display_and_play_limit_agree(self):
        snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"] * 7,
                                      "relics": ["VELVET_CHOKER", "BAG_OF_PREPARATION"]}])
        for card in snap["combat_state"]["players"][0]["piles"]["Draw"]:
            card["energy_cost"]["base"] = 0
        steps = [{"stepId": 1, "kind": "begin"}] + [
            {"stepId": 2 + i, "kind": "play_card", "player": 1, "card": i, "entry": "DEFEND_SILENT"}
            for i in range(7)]
        response = self.call_worker(request_from_snapshot(snap, steps))
        self.assertEqual(differential._states(response)[7]["players"]["1"]["relics"][0]["display_amount"], 6)
        self.assertIn("card cannot be played: DEFEND_SILENT", response["error"])
        steps[-1]["queued"] = True
        replay = self.call_worker(request_from_snapshot(snap, steps))
        self.assertIsNone(replay.get("error"))
        frames = differential._states(replay)
        self.assertEqual(frames[8], frames[7])

    def test_activation_display_does_not_hide_subsequent_plays(self):
        relic = {"entry": "LETTER_OPENER", "status": "Normal", "display_amount": 3,
                 "is_used_up": False, "is_wax": False, "is_melted": False,
                 "custom_fields": {"isActivating": True, "skillsPlayedThisTurn": 8}}
        state = protocol._relic_state(relic)
        self.assertEqual((state["display_amount"], state["status"]), (2, "Active"))
        with self.assertRaisesRegex(ValueError, "inconsistent activation"):
            protocol._relic_state(dict(relic, display_amount=2))

    def test_global_keywords_apply_to_combat_copies_without_duplicates(self):
        snap = make_snapshot(players=[{"draw": ["PHANTOM_BLADES", "SHIV", "SHIV"],
                                      "card_over": {"SHIV": {"tags": ["Shiv"]}}}])
        snap["combat_state"]["players"][0]["piles"]["Draw"][2]["keywords"] = ["Retain"]
        steps = opening_steps()[:1] + [{"stepId": 2, "kind": "play_card", "player": 1,
                                        "card": 0, "entry": "PHANTOM_BLADES", "checkpointSeq": 9}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        for seq, expected in ((8, [[], ["retain"]]), (9, [["retain"], ["retain"]])):
            hand = frames[seq]["players"]["1"]["card_state"]["Hand"]
            self.assertEqual([c["keywords"] for c in hand if c["entry"] == "SHIV"], expected)

    def test_victory_keeps_frost_but_removes_focus(self):
        snap = make_snapshot(players=[{"character": "DEFECT", "draw": ["COLD_SNAP", "STRIKE_DEFECT"],
                                      "potions": ["FOCUS_POTION"]}])
        snap["combat_state"]["creatures"][1]["current_hp"] = 12
        steps = opening_steps()[:1] + [
            {"stepId": 2, "kind": "use_potion", "player": 1, "slot": 0, "target": 0, "observe": False},
            {"stepId": 3, "kind": "play_card", "player": 1, "card": 0, "entry": "COLD_SNAP", "target": 1, "checkpointSeq": 9},
            {"stepId": 4, "kind": "play_card", "player": 1, "card": 1, "entry": "STRIKE_DEFECT", "target": 1, "checkpointSeq": 10}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[10]["outcome"], "victory")
        for seq, values in ((9, [4, 7]), (10, [2, 5])):
            self.assertEqual(frames[seq]["players"]["1"]["orb_queue"]["orbs"], [["FROST_ORB", *values]])

    def test_infused_core_stacks_with_focus_until_combat_ends(self):
        snap = make_snapshot(players=[{"character": "DEFECT", "draw": ["STRIKE_DEFECT"],
                                      "potions": ["FOCUS_POTION"], "relics": ["INFUSED_CORE"]}])
        snap["combat_state"]["creatures"][1]["current_hp"] = 6
        steps = [{"stepId": 1, "kind": "begin"},
            {"stepId": 2, "kind": "use_potion", "player": 1, "slot": 0, "target": 0},
            {"stepId": 3, "kind": "play_card", "player": 1, "card": 0, "entry": "STRIKE_DEFECT", "target": 1}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[3]["outcome"], "victory")
        for seq, values in ((1, [4, 9]), (2, [6, 11]), (3, [3, 8])):
            self.assertEqual(frames[seq]["players"]["1"]["orb_queue"]["orbs"], [["LIGHTNING_ORB", *values]] * 3)

    def test_infused_core_is_owner_and_lightning_specific(self):
        snap = make_snapshot(players=[{"character": "DEFECT", "relics": ["INFUSED_CORE"],
                                       "orb_capacity": 4, "draw": ["COLD_SNAP"]},
                                      {"character": "DEFECT", "relics": ["CRACKED_CORE"], "draw": ["STRIKE_DEFECT"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "COLD_SNAP", "target": 2}]
        players = differential._states(self.call_worker(request_from_snapshot(snap, steps)))[2]["players"]
        self.assertEqual(players["1"]["orb_queue"]["orbs"], [["LIGHTNING_ORB", 4, 9]] * 3 + [["FROST_ORB", 2, 5]])
        self.assertEqual(players["2"]["orb_queue"]["orbs"], [["LIGHTNING_ORB", 3, 8]])

    def test_pure_run_relic_and_modeled_enchantments(self):
        snapshot = make_snapshot(players=[{
            "pid": 1, "character": "SILENT",
            "draw": ["STRIKE_SILENT", "DEFEND_SILENT", "SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT"],
            "relics": ["PHIAL_HOLSTER"],
            "card_over": {"STRIKE_SILENT": {"enchantment": {"id": "ENCHANTMENT.CLONE", "amount": 0, "status": "Normal"}},
                          "DEFEND_SILENT": {"enchantment": {"id": "ENCHANTMENT.NIMBLE", "amount": 2,
                                                            "status": "Normal"}}},
        }])
        initial = protocol.initial(snapshot, {"is_weak": False})
        ench = [c.get("enchantment", {}).get("modelEntry") for c in initial["players"][0]["draw"]]
        self.assertIn("CLONE", ench)
        self.assertIn("NIMBLE", ench)
        request = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8}]}
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        self.assertEqual(len(response["frames"]), 1)

    def test_multiplayer_interleaved_pause_reverse_resume(self):
        snapshot = make_snapshot(players=[
            {"pid": 1, "character": "SILENT", "card_base": 0,
             "draw": ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"]},
            {"pid": 2, "character": "SILENT", "card_base": 10,
             "draw": ["STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT", "SURVIVOR"]},
        ], choice_ids=[0, 0])
        steps = [
            {"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 10},
            {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR",
             "target": None, "observe": False},
            {"stepId": 3, "kind": "play_card", "player": 2, "card": 10, "entry": "STRIKE_SILENT",
             "target": 2, "observe": False},
            {"stepId": 4, "kind": "answer", "player": 1, "choice": 0,
             "result": {"type": "cards", "ids": [1]}, "observe": True, "checkpointSeq": 20},
        ]
        response = self.call_worker(request_from_snapshot(snapshot, steps))
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[20]["creatures"]["2"]["current_hp"], 49)
        self.assertEqual(states[20]["players"]["1"]["piles"]["Hand"],
                         [[2, "DEFEND_SILENT", 0], [3, "DEFEND_SILENT", 0], [4, "STRIKE_SILENT", 0]])
        self.assertEqual(states[20]["players"]["2"]["piles"]["Hand"][0], [11, "DEFEND_SILENT", 0])

    def test_blocking_enemy_choice_consumed_before_turn_checkpoint(self):
        snapshot = make_snapshot()
        combat = snapshot["combat_state"]
        combat["encounter_id"] = "ENCOUNTER.KNOWLEDGE_DEMON_BOSS"
        demon = next(c for c in combat["creatures"] if c["is_monster"])
        demon["model_id"] = "MONSTER.KNOWLEDGE_DEMON"
        demon["monster"]["move_state_machine"]["current_state_id"] = "CURSE_OF_KNOWLEDGE_MOVE"
        enemy = copy.deepcopy(snapshot)
        enemy["combat_state"]["current_side"] = "Enemy"
        following = copy.deepcopy(snapshot)
        following["combat_state"]["round_number"] = 2
        action = {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                  "input_kind": "end_turn"}
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {}, snapshot),
                event(2, "turn_started", {}, snapshot),
                event(3, "action_before_execute", {"action": action}, snapshot),
                event(4, "action_after_execute", {"action": action}, snapshot),
                event(5, "turn_started", {}, enemy),
                event(6, "player_choice_received",
                      {"player_net_id": "1", "choice_id": 7, "choice_type": "Index", "indexes": [0]}),
                event(7, "turn_started", {}, following),
            ])
            request = differential._extract(path, 1, differential._context(path))
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        powers = differential._states(response)[7]["creatures"]["0"]["powers"]
        self.assertIn({"entry": "DISINTEGRATION_POWER", "amount": 6}, powers)
        request["steps"][-1]["choices"][0]["choice"] = 8
        self.assertIn("invalid player choice", self.call_worker(request)["error"])

    def test_ordered_power_instances_survive_step_and_detect_payload_swaps(self):
        snapshot = make_snapshot(players=[{"draw": ["THE_BOMB"]}])
        cs = snapshot["combat_state"]
        piles = cs["players"][0]["piles"]
        piles["Hand"], piles["Draw"] = piles["Draw"], []
        bomb = {"entry": "THE_BOMB_POWER", "id": "POWER.THE_BOMB_POWER", "amount": 3,
                "skip_next_duration_tick": False, "type": "Buff", "stack_type": "Counter", "allow_negative": False,
                "instance_type": "Instanced", "instance_id": 87, "owner_combat_id": 0,
                "applier_combat_id": 0, "target_combat_id": None,
                "dynamic_vars": {"Damage": {"base": 50, "preview": 40}}}
        toric = dict(bomb, entry="TORIC_TOUGHNESS_POWER", id="POWER.TORIC_TOUGHNESS_POWER",
                     amount=2, instance_id=10, dynamic_vars={"Block": {"base": 3.75}})
        powers = cs["creatures"][0]["powers"] = [bomb, toric, dict(toric, instance_id=11,
                                                                 dynamic_vars={"Block": {"base": 0}})]
        before = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 0,
            "card_model_id": "CARD.THE_BOMB", "target_id": None, "state": "WaitingForExecution"}}, snapshot)
        request = protocol.step_request(before)
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        predicted = response["prediction"]["creatures"]["0"]["powers"]
        powers.append(dict(bomb, instance_id=12, dynamic_vars={"Damage": {"base": 40}}))
        observed = protocol.observed(snapshot, "ongoing")["creatures"]["0"]["powers"]
        self.assertEqual([p.get("toricBlock") for p in observed[1:3]], [[375, 2], [0, 0]])
        self.assertEqual(predicted, observed)
        powers[0], powers[3] = powers[3], powers[0]
        swapped = protocol.step_observed({"state_snapshot": snapshot})["creatures"]["0"]["powers"]
        self.assertEqual([d["field"] for d in differential._step_differences(swapped, predicted)],
                         ["[0].bombDamage", "[3].bombDamage"])
        self.assertTrue(list(differential.differences(swapped, predicted)))
        del request["state"]["allies"][0]["powers"][1]["toricBlock"]
        self.assertIn("instance payload", self.call_worker(request)["error"])
        del bomb["dynamic_vars"]["Damage"]["base"]
        with self.assertRaisesRegex(ValueError, "Damage.base"):
            protocol.observed(snapshot, "ongoing")

    def test_power_stacking_keys_do_not_use_target_or_private_id(self):
        snapshot = make_snapshot()
        first = {"entry": "IMPALED_POWER", "id": "POWER.IMPALED_POWER", "amount": 1,
                 "display_amount": 3, "internal_data": {"arrowSources": []},
                 "skip_next_duration_tick": False, "owner_combat_id": 1, "instance_type": "InstancedPerApplier", "instance_id": 9,
                 "applier_combat_id": None, "target_combat_id": None}
        second = dict(first, instance_id=8, applier_combat_id=0)
        snapshot["combat_state"]["creatures"][1]["powers"] = [first, second]
        actual = protocol.observed(snapshot, "ongoing")["creatures"]["1"]["powers"]
        self.assertEqual([p["applierId"] for p in actual], [None, 0])
        second.update(applier_combat_id=None, target_combat_id=0)
        for mode in ("InstancedPerApplier", "None", "unknown"):
            first["instance_type"] = second["instance_type"] = mode
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                protocol.observed(snapshot, "ongoing")
        first["instance_type"] = second["instance_type"] = "Instanced"
        second["instance_id"] = first["instance_id"]
        with self.assertRaisesRegex(ValueError, "instance_id"):
            protocol.observed(snapshot, "ongoing")

    def test_fur_coat_uses_paired_saved_coordinates_not_hud_or_act(self):
        snapshot = make_snapshot(players=[{"draw": ["DEFEND_SILENT"], "relics": ["FUR_COAT"]}])
        run = snapshot["run_state"]
        relic = run["players"][0]["relics"][0]
        saved = relic["saved_properties"] = {"ints": {"FurCoatActIndex": 9}, "bools": {"FurCoatCoordsSet": True},
            "intArrays": {"FurCoatCoordCols": [2, 3], "FurCoatCoordRows": [1, 4]}}
        for col, row, hp in ((2, 1, 1), (3, 4, 1), (2, 4, 55)):
            run["current_map_coord"] = {"col": col, "row": row}
            relic["display_amount"] = int(hp == 55)
            response = self.call_worker(request_from_snapshot(snapshot, opening_steps()[:1]))
            self.assertNotIn("error", response)
            self.assertEqual(differential._states(response)[8]["creatures"]["1"]["current_hp"], hp)
        run["current_map_coord"] = {"col": 2, "row": 1}
        piles = snapshot["combat_state"]["players"][0]["piles"]
        piles["Hand"], piles["Draw"] = piles["Draw"], []
        before = event(1, "action_before_execute", {"action": {"owner_id": "1", "combat_card_index": 0,
                       "card_model_id": "CARD.DEFEND_SILENT", "target_id": None}}, compact_snapshot(snapshot))
        request = protocol.step_request(before, run)
        self.assertEqual(request["state"]["players"][0]["relics"][0]["counter"], 1)

    def test_fur_coat_unset_is_not_missing_or_corrupt(self):
        snapshot = make_snapshot(players=[{"relics": ["FUR_COAT"]}])
        run = snapshot["run_state"]
        relic = run["players"][0]["relics"][0]
        relic["display_amount"] = 1
        saved = relic["saved_properties"] = {"bools": {"FurCoatCoordsSet": False}}
        self.assertEqual(protocol.initial(snapshot)["players"][0]["relics"][0]["counter"], 0)
        del saved["bools"]["FurCoatCoordsSet"]
        with self.assertRaisesRegex(ValueError, "FUR_COAT"):
            protocol.initial(snapshot)
        saved["bools"]["FurCoatCoordsSet"] = True
        saved["intArrays"] = {"FurCoatCoordCols": [2], "FurCoatCoordRows": [1]}
        run.pop("current_map_coord", None)
        with self.assertRaisesRegex(ValueError, "FUR_COAT"):
            protocol.initial(snapshot)
        run["current_map_coord"] = {"col": 2, "row": 1}
        for rows in ([], [True], [1, None]):
            saved["intArrays"]["FurCoatCoordRows"] = rows
            with self.assertRaisesRegex(ValueError, "FUR_COAT"):
                protocol.initial(snapshot)

    def test_before_combat_uses_saved_charges_and_empty_potion_slots(self):
        snapshot = make_snapshot(players=[{"relics": ["TEA_OF_DISCOURTESY", "DELICATE_FROND"],
                                           "potions": ["FIRE_POTION", None], "draw": ["DEFEND_SILENT"]}])
        snapshot["run_state"]["players"][0]["relics"][0]["saved_properties"] = {"ints": {"CombatsLeft": 1}}
        response = self.call_worker(request_from_snapshot(snapshot, opening_steps()[:1]))
        self.assertNotIn("error", response)
        opened = differential._states(response)[8]["players"]["1"]
        self.assertEqual([c[1] for c in opened["piles"]["Hand"]].count("DAZED"), 2)
        self.assertEqual(opened["potions"][0], "FIRE_POTION")
        self.assertIsNotNone(opened["potions"][1])

    def test_delayed_phase_one_and_pending_loss(self):
        end = {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1"}}
        ready = {"action": {"action_class": "ReadyToBeginEnemyTurnAction"}}
        for card, side in (("ASCENDERS_BANE", "Enemy"), ("BURN", "Player")):
            with self.subTest(card=card), tempfile.TemporaryDirectory() as temp:
                keywords = ["Unplayable", "Ethereal"] if side == "Enemy" else ["Unplayable"]
                snap = make_snapshot(players=[{"hp": 1, "draw": [card, "DEFEND_SILENT"],
                                               "card_over": {card: {"keywords": keywords}}}])
                snap["run_state"]["ascension_level"] = 10
                terminal = copy.deepcopy(snap)
                terminal["combat_state"].update(is_in_progress=False, current_side=side)
                terminal["combat_state"]["creatures"][0]["current_hp"] = 0
                rows = [event(1, "combat_setup", {}, snap), event(2, "turn_started", {}, snap),
                        event(3, "action_before_execute", end, snap), event(4, "action_after_execute", end, snap)]
                if side == "Enemy":
                    rows.extend([event(5, "action_enqueued", ready, snap),
                                 event(6, "about_to_switch_to_enemy_turn", {}, snap)])
                n = len(rows)
                rows.extend([event(n + 1, "run_ended", {"is_victory": False}, terminal),
                             event(n + 2, "combat_history_entry"), event(n + 3, "combat_ended", {}, terminal)])
                path = write_tmp_recording(Path(temp), rows)
                steps, checkpoints = differential._run_combat_steps(path, 1)
                self.assertEqual(list(checkpoints), [2, 5, 9] if side == "Enemy" else [2, 7])
                self.assertEqual(checkpoints[n + 3]["observed"]["outcome"], "defeat")
                states = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
                if side == "Enemy":
                    self.assertEqual(states[5]["players"]["1"]["piles"]["Exhaust"], [[0, card, 0]])
                self.assertEqual((states[n + 3]["outcome"], states[n + 3]["current_side"]), ("defeat", side))

    def test_automatic_discard_reserves_a_slot_without_an_answer(self):
        snap = make_snapshot(players=[{"draw": ["NEUTRALIZE", "SURVIVOR", "DEFEND_SILENT"]}])
        following = copy.deepcopy(snap)
        following["combat_state"]["round_number"] = 2
        play = {"action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 1,
                "card_model_id": "CARD.SURVIVOR", "target_id": None}
        attack = {"action": {**play, "action_id": 1, "combat_card_index": 0,
                             "card_model_id": "CARD.NEUTRALIZE", "target_id": 1}}
        end = {"action": {"action_id": 4, "action_class": "EndPlayerTurnAction", "owner_id": "1"}}
        rows = [event(1, "combat_setup", {}, snap), event(2, "turn_started", {}, snap),
                event(3, "action_before_execute", attack, snap), event(4, "action_after_execute", attack, snap)]
        for action_id, slot, state in ((2, 7, snap), (6, 8, following)):
            action = {"action": {**play, "action_id": action_id}}
            resumed = {"action": {**play, "action_id": action_id + 1, "state": "ReadyToResumeExecuting"}}
            choice = {"player_net_id": "1", "choice_id": slot}
            n = len(rows)
            rows.extend([event(n + 1, "action_before_execute", action, state),
                         event(n + 2, "player_choice_reserved", choice, state, active_id=action_id),
                         event(n + 3, "action_paused_for_player_choice", action, state)])
            if slot == 8:
                rows.append(event(n + 4, "player_choice_received", {**choice, "choice_type": "CombatCard",
                                  "combat_cards": [{"combat_card_index": 2}]}, state))
            n = len(rows)
            rows.extend([event(n + 1, "action_resumed_in_queue", {"resumed_action_id": action_id,
                                                                "new_action_id": action_id + 1}, state),
                         event(n + 2, "action_before_execute", resumed, state),
                         event(n + 3, "action_after_execute", resumed, state)])
            if slot == 7:
                rows.extend([event(11, "action_before_execute", end, snap), event(12, "action_after_execute", end, snap),
                             event(13, "turn_started", {}, following)])
        with tempfile.TemporaryDirectory() as temp:
            request, _ = differential.prepare(write_tmp_recording(Path(temp), rows), 1)
        self.assertEqual([s["choice"] for s in request["steps"] if s["kind"] == "answer"], [8])
        result = self.call_worker(request)
        self.assertNotIn("error", result)
        states = differential._states(result)
        self.assertEqual(states[10]["players"]["1"]["piles"]["Hand"], [])
        self.assertEqual(states[17]["players"]["1"]["piles"]["Play"], [[1, "SURVIVOR", 0]])
        self.assertEqual(states[20]["players"]["1"]["piles"]["Hand"], [[0, "NEUTRALIZE", 0]])

    def test_forced_turn_keeps_both_flush_and_next_round_checkpoints(self):
        snapshot = make_snapshot()
        following = copy.deepcopy(snapshot)
        following["combat_state"]["round_number"] = 2
        action = {"action_id": 1, "action_class": "PlayCardAction", "owner_id": "1",
                  "combat_card_index": 4, "card_model_id": "CARD.VOID_FORM", "target_id": None}
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, snapshot),
                event(2, "turn_started", {}, snapshot),
                event(3, "action_before_execute", {"action": action}, snapshot),
                event(4, "player_ended_turn", {"player_net_id": "1", "can_unend": False}, snapshot),
                event(5, "action_enqueued", {"action": {"action_class": "ReadyToBeginEnemyTurnAction"}}, snapshot),
                event(6, "action_after_execute", {"action": action}, snapshot),
                event(7, "turn_started", {}, following),
            ])
            context = differential._context(path)
            request = differential._extract(path, 1, context)
            self.assertEqual([(s["kind"], s["checkpointSeq"]) for s in request["steps"]],
                             [("begin", 2), ("play_card", 6), ("advance_turn", 7)])
            self.assertEqual([i["kind"] for i in context["inputs"]], ["play_card"])

    def test_auto_pre_end_advances_once_after_turn_started(self):
        snap = make_snapshot(players=[{"relics": ["WHISPERING_EARRING"], "draw": ["VOID_FORM", "DAZED"],
                                      "card_over": {"DAZED": {"keywords": ["Ethereal", "Unplayable"]}}}])
        pre, following = copy.deepcopy(snap), copy.deepcopy(snap)
        pre["combat_state"]["players"][0]["phase"] = "AutoPrePlay"
        following["combat_state"]["round_number"] = 2
        ready = {"action": {"action_class": "ReadyToBeginEnemyTurnAction", "action_id": 4, "owner_id": "1"}}
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {}, snap),
                event(2, "player_ended_turn", {"player_net_id": "1", "can_unend": False}, pre),
                event(3, "turn_started", {}, snap), event(4, "action_enqueued", ready, snap),
                event(5, "action_before_execute", ready, snap), event(6, "action_after_execute", ready, snap),
                event(7, "about_to_switch_to_enemy_turn", {}, snap), event(8, "turn_started", {}, following)])
            context = differential._context(path)
            request = differential._extract(path, 1, context)
        self.assertEqual(context["inputs"], [])
        self.assertEqual([(s["kind"], s["checkpointSeq"]) for s in request["steps"]],
                         [("begin", 3), ("advance_turn", 8)])
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[3]["players"]["1"]["piles"]["Hand"], [[1, "DAZED", 0]])
        self.assertEqual(states[8]["round_number"], 2)
        self.assertEqual(states[8]["players"]["1"]["piles"]["Exhaust"], [[1, "DAZED", 0]])

    def test_auto_post_resume_uses_original_slot_without_external_answer(self):
        snap = make_snapshot(players=[{"draw": ["SIMPLETON", "THE_HERMIT", "WOUND"],
                                      "card_over": {"WOUND": {"keywords": ["Unplayable"]},
                                                    "THE_HERMIT": {"keywords": ["Exhaust"]}}}])
        post, following = copy.deepcopy(snap), copy.deepcopy(snap)
        post["combat_state"]["players"][0]["phase"] = "AutoPostPlay"
        following["combat_state"]["round_number"] = 2
        play = {"action": {"action_id": 0, "action_class": "PlayCardAction", "owner_id": "1",
                           "combat_card_index": 0, "card_model_id": "CARD.SIMPLETON", "target_id": None}}
        end = {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1"}}
        hook = {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1"}
        resumed = {"action": {**hook, "action_id": 3}}
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {}, snap), event(2, "turn_started", {}, snap),
                event(3, "action_before_execute", play, snap), event(4, "action_after_execute", play, snap),
                event(5, "action_before_execute", end, snap),
                event(6, "player_unended_turn", {"player_net_id": "1"}, post),
                event(7, "player_choice_reserved", {"player_net_id": "1", "choice_id": 7}, post),
                event(8, "action_after_execute", end, post),
                event(9, "action_before_execute", {"action": hook}, post),
                event(10, "action_paused_for_player_choice", {"action": hook}, post),
                event(11, "action_resumed_in_queue", {"resumed_action_id": 2, "new_action_id": 3}, post),
                event(12, "action_before_execute", resumed, post),
                event(13, "action_enqueued", {"action": {"action_class": "ReadyToBeginEnemyTurnAction"}}, snap),
                event(14, "action_after_execute", resumed, snap), event(15, "turn_started", {}, following)])
            context = differential._context(path)
            request = differential._extract(path, 1, context)
        self.assertEqual([i["kind"] for i in context["inputs"]], ["play_card", "end_turn"])
        self.assertEqual([(s["kind"], s["checkpointSeq"]) for s in request["steps"][-3:]],
                         [("end_turn", 8), ("resume_auto", 14), ("advance_turn", 15)])
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[8]["players"]["1"]["piles"]["Play"], [[1, "THE_HERMIT", 0]])
        self.assertEqual(states[14]["players"]["1"]["piles"]["Play"], [])
        self.assertEqual(states[15]["round_number"], 2)
        request["steps"][-2]["choice"] = 8
        self.assertIn("invalid choice 8", self.call_worker(request)["error"])

    def test_auto_post_choice_precedes_turn_switch(self):
        snapshot = make_snapshot()
        post = copy.deepcopy(snapshot)
        post["combat_state"]["players"][0]["phase"] = "AutoPostPlay"
        following = copy.deepcopy(snapshot)
        following["combat_state"]["round_number"] = 2
        end = {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1"}
        hook = {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1"}
        resumed = {**hook, "action_id": 3}
        with tempfile.TemporaryDirectory() as tmp:
            path = write_tmp_recording(Path(tmp), [
                event(1, "combat_setup", {}, snapshot), event(2, "turn_started", {}, snapshot),
                event(3, "action_before_execute", {"action": end}, snapshot),
                event(4, "player_unended_turn", {"player_net_id": "1"}, post),
                event(5, "action_after_execute", {"action": end}, post),
                event(6, "action_before_execute", {"action": hook}, post),
                event(7, "action_paused_for_player_choice", {"action": hook}, post),
                event(8, "player_choice_received", {"player_net_id": "1", "choice_id": 7,
                                                 "choice_type": "Index", "indexes": [0]}, post),
                event(9, "action_resumed_in_queue", {"resumed_action_id": 2, "new_action_id": 3}, post),
                event(10, "action_before_execute", {"action": resumed}, post),
                event(11, "action_enqueued", {"action": {"action_class": "ReadyToBeginEnemyTurnAction"}}, snapshot),
                event(12, "action_after_execute", {"action": resumed}, snapshot),
                event(13, "turn_started", {}, following),
            ])
            req = differential._extract(path, 1, differential._context(path))
        self.assertEqual([(s["kind"], s.get("checkpointSeq")) for s in req["steps"]],
                         [("begin", 2), ("end_turn", 5), ("answer", 12), ("advance_turn", 13)])

    @staticmethod
    def _opening_victory_events(snap=None):
        if snap is None:
            snap = make_snapshot()
        snap["combat_state"]["players"][0]["phase"] = "None"
        ending = copy.deepcopy(snap)
        ending["combat_state"]["players"][0]["phase"] = "AutoPrePlay"
        ending["combat_state"]["is_ending"] = True
        ending["combat_state"]["creatures"].pop()
        terminal = copy.deepcopy(ending)
        terminal["combat_state"].update(is_in_progress=False, is_ending=False)
        return [event(1, "combat_setup", {"is_weak": False}, snap),
                event(2, "combat_began", {}, snap),
                event(3, "combat_creatures_changed", {}, ending),
                event(4, "combat_won", {}, terminal),
                event(5, "combat_ended", {}, terminal)]

    def test_opening_victory_compares_the_end_not_a_synthetic_turn(self):
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), self._opening_victory_events())
            report, request = differential._analyze(path, 1, self.call_worker)
        self.assertEqual(request["steps"], [{"kind": "begin", "stepId": 1, "observe": True, "checkpointSeq": 5}])
        self.assertEqual(report["inputs"], [])
        # An ordinary hand cannot cause this victory. The worker must expose the mismatch.
        self.assertEqual(report["status"], "diverged")
        self.assertEqual(report["first_divergence"]["seq"], 5)

    def test_room_entry_before_first_draw_uses_live_gold_hooks(self):
        snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"],
                                       "relics": ["MAW_BANK", "BOWLER_HAT", "DRAGON_FRUIT", "PLANISPHERE"]},
                                      {"draw": ["STRIKE_SILENT"], "relics": ["MAW_BANK", "ECTOPLASM"]}])
        run = snap["run_state"]
        run["current_map_point_type"] = "Unknown"
        for nested, expected in ((False, (114, 66, 71)), (True, (99, 60, 70))):
            if nested:
                run["room_stack"].insert(0, {"room_type": "Event"})
            frame = differential._states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
            hero = frame["creatures"]["0"]
            self.assertEqual((frame["players"]["1"]["gold"], hero["current_hp"], hero["max_hp"]), expected)
            self.assertEqual(frame["players"]["2"]["gold"], 99)

    def test_bank_stops_after_purchase_or_melt(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["MAW_BANK"]}])
        bank, = snap["run_state"]["players"][0]["relics"]
        for bought in (True, False):
            bank.update(is_used_up=bought, is_melted=not bought, is_wax=not bought,
                        saved_properties={"bools": {"HasItemBeenBought": bought}})
            player = differential._states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]["players"]["1"]
            self.assertEqual((player["gold"], player["relics"][0]["status"]), (99, "Disabled"))
        bank["is_used_up"] = True
        with self.assertRaisesRegex(ValueError, "MAW_BANK"):
            protocol.initial(snap)

    def _opening_win(self, snap):
        snap["combat_state"]["creatures"][-1]["current_hp"] = 3
        result = differential._states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
        self.assertEqual(result["outcome"], "victory")
        return result

    def test_fishing_rod_samples_only_eligible_cards_every_third_normal_victory(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["FISHING_ROD", "MERCURY_HOURGLASS"]}])
        run = snap["run_state"]
        owner = run["players"][0]
        owner["relics"][0]["saved_properties"] = {"ints": {"CombatsSeen": 5}}
        for room, level, expected in (("Elite", 0, (2, 0, 0)), ("Monster", 0, (0, 1, 1)), ("Monster", 1, (0, 1, 0))):
            run["room_stack"][0]["room_type"] = room
            owner["master_deck"][0]["current_upgrade_level"] = level
            p = self._opening_win(snap)["players"]["1"]
            self.assertEqual((p["relics"][0]["display_amount"], p["master_deck"][0]["upgrade"],
                              p["player_rng_set"]["NonCombatGeneration"]["counter"]), expected)
            self.assertEqual(p["player_rng_set"]["Rewards"], RNG)

    def test_toy_box_melts_first_live_wax_relic_at_last_threshold_then_stops(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": [
            "TOY_BOX", "BOWLER_HAT", "LUCKY_FYSH", "DRAGON_FRUIT", "MERCURY_HOURGLASS"]}])
        relics = snap["run_state"]["players"][0]["relics"]
        for wax in relics[1:4]:
            wax["is_wax"] = True
        relics[1]["is_melted"] = True
        for seen in (14, 15):
            relics[0].update(saved_properties={"ints": {"CombatsSeen": seen}}, is_used_up=seen == 15)
            box, old, first, last, _ = self._opening_win(snap)["players"]["1"]["relics"]
            self.assertEqual((box["display_amount"], box["is_used_up"], box["status"]), (0, True, "Disabled"))
            self.assertEqual([x["is_melted"] for x in (old, first, last)], [True, seen == 14, False])

    def test_ticket_counts_victory_even_after_redemption_without_rolling_rewards(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"],
                                       "relics": ["WONGOS_MYSTERY_TICKET", "MERCURY_HOURGLASS"]}])
        ticket = snap["run_state"]["players"][0]["relics"][0]
        for seen in (4, 5):
            ticket.update(is_used_up=seen == 5, saved_properties={"ints": {"CombatsFinished": seen},
                                                                 "bools": {"GaveRelic": seen == 5}})
            p = self._opening_win(snap)["players"]["1"]
            result = p["relics"][0]
            self.assertEqual((result["display_amount"], result["is_used_up"]), (4 - seen, seen == 5))
            self.assertEqual(p["player_rng_set"]["Rewards"], RNG)

    def test_tooth_returns_last_card_via_owner_deck_hooks_and_rewards_stream(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["MERCURY_HOURGLASS"]},
                                      {"hp": 30, "draw": ["DEFEND_SILENT"],
                                       "relics": ["PAELS_TOOTH", "BOOK_OF_FIVE_RINGS", "LUCKY_FYSH"]}])
        tooth, book, _ = snap["run_state"]["players"][1]["relics"]
        saved = {"type": "SerializableCard", "instance_id": 23, "id": "CARD.DEFEND_SILENT", "upgrade_level": 0}
        tooth.update(display_amount=1, saved_properties={"cardArrays": {"SerializableCards": [saved]}})
        book["saved_properties"] = {"ints": {"CardsAdded": 9}}
        result = self._opening_win(snap)
        owner = result["players"]["2"]
        self.assertEqual([(c["entry"], c["upgrade"]) for c in owner["master_deck"]],
                         [("STRIKE_SILENT", 0), ("DEFEND_SILENT", 1)])
        self.assertEqual((owner["gold"], result["creatures"]["1"]["current_hp"]), (114, 50))
        empty = owner["relics"][0]
        self.assertEqual((empty["display_amount"], empty["status"], empty["is_used_up"]), (0, "Disabled", False))
        self.assertEqual(owner["player_rng_set"]["Rewards"]["counter"], 1)
        self.assertEqual(owner["player_rng_set"]["NonCombatGeneration"], RNG)
        self.assertEqual(result["players"]["1"]["player_rng_set"]["Rewards"], RNG)

    def test_tooth_rejects_missing_or_inconsistent_storage_at_setup(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["PAELS_TOOTH"]}])
        tooth, = snap["run_state"]["players"][0]["relics"]
        tooth["display_amount"] = 1
        for arrays in ({}, {"SerializableCards": []}, {"SerializableCards": [{"id": "CARD.DEFEND_SILENT"}]}):
            tooth["saved_properties"] = {"cardArrays": arrays}
            with self.assertRaisesRegex(ValueError, "PAELS_TOOTH"):
                protocol.initial(snap)

    def test_pending_loss_never_settles_victory_relics(self):
        snap = make_snapshot(players=[{"hp": 1, "draw": ["VOID_FORM", "BURN"],
                                       "card_over": {"BURN": {"keywords": ["Unplayable"]}},
                                       "relics": ["WHISPERING_EARRING", "FISHING_ROD", "WONGOS_MYSTERY_TICKET", "TOY_BOX"]}])
        snap["run_state"]["players"][0]["relics"][2]["display_amount"] = 5
        steps = [{"stepId": 1, "kind": "begin", "checkpointSeq": 3, "afterTurnSeq": 4}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[4]["outcome"], "defeat")
        for seq in (3, 4):
            self.assertEqual([r["display_amount"] for r in frames[seq]["players"]["1"]["relics"][1:]], [0, 5, 0])

    def test_persistent_state_and_snapshot_removals_at_opening(self):
        snap = make_snapshot(players=[{"pid": 1, "character": "SILENT", "draw": ["SHIV"],
                                       "relics": ["LIZARD_TAIL", "VENERABLE_TEA_SET", "IRON_CLUB"]}])
        player = snap["run_state"]["players"][0]
        tail, tea, club = player["relics"]
        tail.update(is_used_up=True, status="Disabled", saved_properties={"bools": {"WasUsed": True}})
        tea.update(status="Active", saved_properties={"bools": {"GainEnergyInNextCombat": True}})
        club["saved_properties"] = {"ints": {"CardsPlayed": 32}}
        request = request_from_snapshot(snap, opening_steps()[:1])
        self.assertEqual(request["initial"]["players"][0]["relics"][2]["counter"], 32)
        state = differential._states(self.call_worker(request))[8]["players"]["1"]
        self.assertEqual(state["energy"], 5)
        self.assertTrue(state["relics"][0]["is_used_up"])
        self.assertEqual(state["relics"][0]["status"], "Disabled")
        self.assertEqual(state["relics"][2]["display_amount"], 0)
        shiv, = state["card_state"]["Hand"]
        self.assertEqual((shiv["keywords"], shiv["tags"]), ([], []))

    def test_saved_relic_counters_and_active_card_identity(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "card_base": 19, "relics": [
            "TOY_BOX", "JOSS_PAPER", "POCKETWATCH", "SILVER_CRUCIBLE", "PEN_NIB"]}])
        toy, paper, watch, crucible, nib = snap["run_state"]["players"][0]["relics"]
        toy["saved_properties"] = {"ints": {"CombatsSeen": 8}}
        paper["custom_fields"] = {"etherealCount": 2}
        watch["custom_fields"] = {"cardsPlayedLastTurn": 4}
        crucible["saved_properties"] = {"ints": {"TreasureRoomsEntered": 2, "TimesUsed": 1}}
        nib["custom_fields"] = {"attackToDouble": {"instance_id": 1000}}
        relics = protocol.initial(snap)["players"][0]["relics"]
        keys = ("waxCombats", "jossPaperEtherealCount", "pocketwatchPlayedLastTurn",
                "treasureRoomsEntered", "attackToDoubleCardId")
        self.assertEqual([r[k] for k, r in zip(keys, relics)], [8, 2, 4, 2, 19])
        nib["custom_fields"]["attackToDouble"]["instance_id"] = 999
        with self.assertRaisesRegex(ValueError, "PEN_NIB"):
            protocol.initial(snap)

    def test_possession_compares_refunds_without_rounding_or_accepting_gains(self):
        snap = make_snapshot()
        for name, field in (("POSSESS_STRENGTH_POWER", "stolenStrength"), ("POSSESS_SPEED_POWER", "stolenDexterity")):
            losses = {"creature:0": Decimal("-7.9228162514264337593543950335")}
            snap["combat_state"]["creatures"][1]["powers"] = [{
                "entry": name, "id": f"POWER.{name}", "amount": 1, "instance_id": 1, "owner_combat_id": 1,
                "instance_type": "None", "skip_next_duration_tick": False, "applier_combat_id": None,
                "target_combat_id": None, "internal_data": {field: losses}}]
            power, = protocol.observed(snap, "ongoing")["creatures"]["1"]["power_state"]
            self.assertEqual(power["stolen"], {"0": [2**96 - 1, 28]})
            for bad in (2, 0, True, -(2**96), Decimal("-1e-29")):
                losses["creature:0"] = bad
                with self.assertRaisesRegex(ValueError, field):
                    protocol.observed(snap, "ongoing")

    def test_possession_refunds_only_the_dead_monsters_stat(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"]}], enemies=[1, 2])
        cs = snap["combat_state"]
        cs["encounter_id"] = "ENCOUNTER.THE_LOST_AND_FORGOTTEN_NORMAL"
        lost, forgotten = cs["creatures"][1:]
        lost.update(model_id="MONSTER.THE_LOST", current_hp=4)
        lost["monster"]["move_state_machine"]["current_state_id"] = "DEBILITATING_SMOG"
        forgotten["model_id"] = "MONSTER.THE_FORGOTTEN"
        forgotten["monster"]["move_state_machine"]["current_state_id"] = "MIASMA"
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"},
                 {"stepId": 4, "kind": "play_card", "player": 1, "card": 0, "entry": "STRIKE_SILENT", "target": 1}]
        frames = differential._states(self.call_worker(request_from_snapshot(snap, steps)))
        for cid in ("1", "2"):
            self.assertEqual(frames[1]["creatures"][cid]["power_state"][0]["stolen"], {})
            self.assertEqual(frames[3]["creatures"][cid]["power_state"][0]["stolen"], {"0": [2, 0]})
        self.assertEqual(frames[4]["creatures"]["0"]["powers"], [{"entry": "DEXTERITY_POWER", "amount": -2}])

    def test_power_state_and_intent_deltas_do_not_require_hp_or_amount_changes(self):
        snap = make_snapshot()
        enemy = snap["combat_state"]["creatures"][1]
        move = enemy["monster"]["next_move"]
        move.update(id="SHRINKER_MOVE", intents=[{"intent_type": "DebuffStrong"}])
        power = {"entry": "ORBIT_POWER", "id": "POWER.ORBIT_POWER", "amount": 1, "instance_id": 17,
                 "skip_next_duration_tick": False, "owner_combat_id": 1, "instance_type": "None",
                 "applier_combat_id": None, "target_combat_id": None,
                 "internal_data": {"_type": "Data", "energySpent": 4, "triggerCount": 1}}
        enemy["powers"] = [power]
        first = protocol.observed(snap, "ongoing")
        move["intents"][0]["intent_type"] = "Debuff"
        power["internal_data"]["energySpent"] += 1
        power["skip_next_duration_tick"] = True
        second = protocol.observed(snap, "ongoing")
        self.assertEqual([d["path"] for d in differential.differences(first, second)], [
            "creatures.1.monster.intents[0]", "creatures.1.power_state[0].energySpent", "creatures.1.power_state[0].skip"])

    def test_defeat_keeps_dead_seats_and_victory_keeps_run_changes(self):
        snap = make_snapshot()
        observed = protocol.observed(snap, "defeat")
        observed["creatures"]["0"]["current_hp"] = 0
        self.assertIn("0", protocol.terminal(observed)["creatures"])
        observed["outcome"] = "victory"
        terminal = protocol.terminal(observed)
        for key in ("gold", "master_deck", "relics", "orb_queue", "arrows", "player_rng_set"):
            other = copy.deepcopy(observed)
            other["players"]["1"][key] = None
            self.assertTrue(list(differential.differences(terminal, protocol.terminal(other))), key)

    def test_terminal_witness_compares_only_shared_fields_even_for_full_observations(self):
        # Mercury Hourglass kills the last enemy during setup. Introduce a
        # one-HP discrepancy, then correct the input without changing the target.
        snap = make_snapshot(players=[{"hp": 59, "relics": ["MERCURY_HOURGLASS"], "draw": ["STRIKE_SILENT"]}])
        snap["combat_state"]["creatures"][1]["current_hp"] = 3
        rows = self._opening_victory_events(snap)
        terminal = rows[-1]["state_snapshot"]
        terminal["combat_state"]["creatures"][0]["current_hp"] = 60
        terminal["run_state"]["players"][0]["current_hp"] = 60
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), rows)
            case = differential._witness(path, 1, self.call_worker)
        real = {"path": "creatures.0.current_hp", "observed": 60, "predicted": 59}
        self.assertEqual(case["difference"], real)
        self.assertEqual(case["observed"], protocol.observed(terminal, "victory"))
        self.assertEqual(differential._verify(case, self.call_worker),
                         {"seq": 5, "reproduced": True, "differences": [real]})
        case["request"]["initial"]["allies"][0]["currentHp"] = 60
        fixed = {"seq": 5, "reproduced": False, "differences": []}
        self.assertEqual(differential._verify(case, self.call_worker), fixed)
        case["difference"] = {"path": "current_side", "observed": "Player", "predicted": None}
        self.assertEqual(differential._verify(case, self.call_worker), fixed)
        case["observed"] = protocol.terminal(case["observed"])
        self.assertEqual(differential._verify(case, self.call_worker), fixed)

    def test_forced_opening_end_observes_both_sides_of_the_transition(self):
        # Whispering Earring plays Void Form, then Burn kills the player at turn end.
        snap = make_snapshot(players=[{"hp": 1, "relics": ["WHISPERING_EARRING"], "draw": ["VOID_FORM", "BURN"],
                                      "card_over": {"BURN": {"keywords": ["Unplayable"]}}}])
        pre, terminal = copy.deepcopy(snap), copy.deepcopy(snap)
        pre["combat_state"]["players"][0]["phase"] = "AutoPrePlay"
        terminal["combat_state"]["is_in_progress"] = False
        terminal["combat_state"]["creatures"][0]["current_hp"] = 0
        terminal["run_state"]["players"][0]["current_hp"] = 0
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {}, snap),
                event(2, "player_ended_turn", {"player_net_id": "1", "can_unend": False}, pre),
                event(3, "turn_started", {}, snap), event(4, "combat_ended", {}, terminal)])
            report, request = differential._analyze(path, 1, self.call_worker)
        self.assertEqual(request["steps"], [{"kind": "begin", "stepId": 1, "observe": True,
                                             "checkpointSeq": 3, "afterTurnSeq": 4}])
        self.assertEqual(report["inputs"], [])
        self.assertEqual(report["checkpoint_issues"], [])
        self.assertIsNone(report["error"])
        self.assertEqual([(f["seq"], f["predicted"]["outcome"], f["predicted"]["creatures"]["0"]["current_hp"])
                          for f in report["frames"]], [(3, "ongoing", 1), (4, "defeat", 0)])

    def test_incomplete_opening_cannot_supply_terminal_step(self):
        for index in (1, 2, 3):
            with self.subTest(index=index), tempfile.TemporaryDirectory() as temp:
                rows = self._opening_victory_events()
                rows[index]["event_kind"] = "room_entered"
                if index == 2:
                    rows[index]["state_snapshot"] = rows[1]["state_snapshot"]
                path = write_tmp_recording(Path(temp), rows)
                with self.assertRaisesRegex(ValueError, "no matching terminal transition"):
                    differential._extract(path, 1, differential._context(path))

    def test_opening_win_does_not_duplicate_begin_on_normal_turn(self):
        rows = self._opening_victory_events()
        rows[2]["event_kind"] = "turn_started"
        rows[2]["state_snapshot"] = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), rows)
            request, context = differential.prepare(path, 1)
            report, _ = differential._analyze(path, 1, self.call_worker)
        self.assertEqual([s["kind"] for s in request["steps"]], ["begin"])
        self.assertEqual(context["checkpoints"][3]["observed"]["outcome"], "ongoing")
        self.assertEqual(context["checkpoints"][5]["observed"]["outcome"], "victory")
        self.assertEqual([f["seq"] for f in report["frames"]], [3])
        self.assertNotEqual(report["status"], "match")
        self.assertIn("seq 5: no automatic turn end after seq 3", report["error"])
        self.assertIn("missing checkpoint seq 5", report["checkpoint_issues"])

    def test_mad_science_rejects_preview_and_malformed_fields(self):
        for fields in (None, "Wisdom", {"tinkerTimeType": "None", "tinkerTimeRider": "None"}):
            with self.subTest(fields=fields):
                snap = make_snapshot(players=[{"draw": ["MAD_SCIENCE"], "card_over": {
                    "MAD_SCIENCE": {"type": "None", "custom_fields": fields}}}])
                with self.assertRaisesRegex(ValueError, "MAD_SCIENCE"):
                    request_from_snapshot(snap, opening_steps())

    def test_async_turn_started_and_generic_hook_extraction(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, snapshot),
                event(2, "turn_started", {}, snapshot),
                event(3, "action_before_execute",
                      {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                                  "state": "WaitingForExecution", "input_kind": "end_turn"}}, snapshot),
                event(4, "action_after_execute",
                      {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                                  "state": "Finished", "input_kind": "end_turn"}}, snapshot),
                event(5, "action_before_execute",
                      {"action": {"action_id": 2, "action_class": "PlayCardAction", "owner_id": "1",
                                  "state": "WaitingForExecution", "combat_card_index": 4,
                                  "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1}},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(6, "turn_started", {},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(7, "action_after_execute",
                      {"action": {"action_id": 2, "action_class": "PlayCardAction", "owner_id": "1",
                                  "state": "Finished"}},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(8, "combat_won", {}, snapshot),
                event(9, "combat_ended", {}, snapshot),
            ])
            context = differential._context(path)
            request = differential._extract(path, 1, context)
            self.assertNotIn(6, context["checkpoints"])
            self.assertIn(7, context["checkpoints"])
            self.assertEqual(request["schema"], differential.REPLAY_INPUT_SCHEMA)
            # GenericHookGameAction pause/choice/resume is not an unknown action.
            hook_snapshot = make_snapshot()
            hook_path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, hook_snapshot),
                event(2, "turn_started", {}, hook_snapshot),
                event(3, "action_before_execute",
                      {"action": {"action_id": 1, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "WaitingForExecution"}}, hook_snapshot),
                event(4, "action_paused_for_player_choice",
                      {"action": {"action_id": 1, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "Executing"}}, hook_snapshot),
                event(5, "player_choice_received",
                      {"player_net_id": "1", "choice_id": 0, "choice_type": "Index", "indexes": [0]}, hook_snapshot),
                event(6, "action_resumed_in_queue", {"resumed_action_id": 1, "new_action_id": 2}, hook_snapshot),
                event(7, "action_before_execute",
                      {"action": {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "ReadyToResumeExecuting"}}, hook_snapshot),
                event(8, "action_after_execute",
                      {"action": {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "Finished"}}, hook_snapshot),
            ], name="hook.full.ndjson")
            hook_context = differential._context(hook_path)
            hook_request = differential._extract(hook_path, 1, hook_context)
            self.assertIn("answer", [s["kind"] for s in hook_request["steps"]])
            self.assertTrue(any(s.get("observe") for s in hook_request["steps"]))

    def test_arrow_v01150_and_affliction_rejected(self):
        arrow_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "FOOL", "draw": ["STRIKE_SILENT"],
            "arrows": [{"index": 0, "instance_id": 1, "status": "Retrieved", "is_available": True}],
        }])
        arrow_initial = protocol.initial(arrow_snapshot, {"is_weak": False})
        self.assertEqual(arrow_initial["players"][0]["arrows"], [{"status": "retrieved"}])
        afflict_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "SILENT", "draw": ["STRIKE_SILENT"],
            "card_over": {"STRIKE_SILENT": {"affliction": {"id": "AFFLICTION.BOUND", "amount": 1}}},
        }])
        with self.assertRaisesRegex(ValueError, "unsupported initial affliction"):
            protocol.initial(afflict_snapshot, {"is_weak": False})

    def test_combat_mode_controls_spawn_and_attack_thresholds(self):
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"}]
        for mode, level, hp, damage in (("Standard", 3, 7, 5), ("Blitz", 3, 8, 5),
                                        ("Blitz", 4, 8, 6), ("Daily", 4, 7, 5), ("Dread", 10, 8, 6)):
            with self.subTest(mode=mode, level=level):
                snap = make_snapshot(game_mode=mode)
                snap["run_state"]["ascension_level"] = level
                combat = snap["combat_state"]
                combat["encounter_id"] = "ENCOUNTER.LIVING_FOG_NORMAL"
                fog = combat["creatures"][1]
                fog.update(model_id="MONSTER.LIVING_FOG", slot_name="livingFog")
                fog["monster"]["move_state_machine"]["current_state_id"] = "BLOAT_MOVE"
                request = request_from_snapshot(snap, steps)
                self.assertEqual(request["initial"]["gameMode"], mode)
                creatures = differential._states(self.call_worker(request))[3]["creatures"]
                self.assertEqual((creatures["2"]["max_hp"], creatures["0"]["current_hp"]), (hp, 60 - damage))
        with self.assertRaisesRegex(ValueError, "inconsistent Standard run model"):
            protocol.initial(make_snapshot(run_models=["RUN.DREAD_RUN_MODEL"]))
        with self.assertRaisesRegex(ValueError, "dominion requires Dread"):
            protocol.initial(make_snapshot(game_mode="Blitz", dominion_id="DOMINION.KIN_DOMINION"))
        with self.assertRaisesRegex(ValueError, "unsupported Daily modifiers"):
            snap = make_snapshot(game_mode="Daily")
            snap["run_state"]["modifiers"] = ["MODIFIER.BIG_GAME_HUNTER"]
            protocol.initial(snap)
        request = request_from_snapshot(make_snapshot(game_mode="Blitz"), steps)
        request["initial"]["ascensionLevel"] = 6
        self.assertIn("invalid Blitz ascension", self.call_worker(request)["error"])

    def test_dread_and_orb_capacity_pass_through(self):
        snapshot = make_snapshot(game_mode="Dread", run_models=["RUN.DREAD_RUN_MODEL"],
                                 dominion_id="DOMINION.KIN_DOMINION")
        snapshot["run_state"]["ascension_level"] = 10
        snapshot["combat_state"]["players"][0]["orb_queue"]["capacity"] = 4
        initial = protocol.initial(snapshot, {"is_weak": True})
        self.assertEqual(initial["gameMode"], "Dread")
        self.assertEqual(initial["dominionEntry"], "KIN_DOMINION")
        self.assertEqual(initial["players"][0]["orbCapacity"], 4)
        self.assertTrue(initial["encounterIsWeak"])
        request = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8}]}
        response = self.call_worker(request)
        self.assertNotIn("error", response)

    def test_step_mode_prediction(self):
        snapshot = make_snapshot()
        snapshot["combat_state"]["players"][0]["piles"]["Draw"] = []
        snapshot["combat_state"]["players"][0]["piles"]["Hand"] = [
            card_snapshot(entry, i, 1, i) for i, entry in enumerate(
                ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"])]
        before = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 4,
            "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1, "state": "WaitingForExecution"}}, snapshot)
        after_snapshot = copy.deepcopy(snapshot)
        after_snapshot["combat_state"]["players"][0]["energy"] = 2
        after_snapshot["combat_state"]["players"][0]["piles"]["Hand"] = [
            card_snapshot(entry, i, 1, i)
            for i, entry in enumerate(["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT"])]
        after_snapshot["combat_state"]["players"][0]["piles"]["Discard"] = [
            card_snapshot("STRIKE_SILENT", 4, 1, 4)]
        after_snapshot["combat_state"]["creatures"][1]["current_hp"] = 49
        after = event(2, "action_after_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 4,
            "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1, "state": "Finished"}}, after_snapshot)
        request = protocol.step_request(before)
        self.assertEqual(request["schema"], "sts2.step-input.v3")
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        self.assertEqual(response["prediction"]["creatures"]["1"]["hp"], 49)
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [before, after])
            reports, code = differential.run_step_mode(path, 1)
            self.assertEqual(reports[0]["status"], "match")
            self.assertEqual(code, 0)

    def test_step_uses_network_cursor_after_card_removal(self):
        snapshot = make_snapshot(players=[{"draw": ["BLADE_DANCE"]}])
        combat = snapshot["combat_state"]
        piles = combat["players"][0]["piles"]
        piles["Hand"], piles["Draw"] = piles["Draw"], []
        action = {"action_id": 1, "action_class": "PlayCardAction", "owner_id": "1",
                  "combat_card_index": 0, "card_model_id": "CARD.BLADE_DANCE", "target_id": None,
                  "state": "WaitingForExecution"}
        def predict():
            before = event(1, "action_before_execute", {"action": action}, snapshot)
            return self.call_worker(protocol.step_request(before))
        self.assertIn("missing next combat card index", predict()["error"])
        combat["next_combat_card_index"] = 9
        self.assertEqual(predict()["prediction"]["hand"], [[i, "SHIV", 0] for i in (9, 10, 11)])
        combat["next_combat_card_index"] = 0
        with self.assertRaisesRegex(ValueError, "invalid next combat card index"):
            predict()

    def test_v2_csharp_python_interop(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            subprocess.run(csharp_test_runner() + ["--emit", temp], check=True, capture_output=True, text=True)
            expected = (directory / "fixture.ndjson").read_bytes().splitlines(keepends=True)
            fixture = directory / "fixture.sts2rec"
            self.assertEqual(list(recording.recording_lines(fixture)), expected)
            baseline_size = (directory / "baseline.sts2rec").stat().st_size
            audit_size = fixture.stat().st_size
            self.assertLessEqual(audit_size, baseline_size * 1.5)
            index = recording.recording_index(fixture)
            self.assertEqual(index.last, 600)
            self.assertEqual(list(recording.recording_range(fixture, 250, 260)), expected[249:260])
            self.assertEqual(list(recording.recording_range(fixture, 600, 600)), expected[599:600])
            repacked = directory / "repacked.sts2rec"
            result = migrate_v1.migrate(fixture, repacked, repack=True)
            self.assertTrue(result["verified_sha256"])
            self.assertEqual(list(recording.recording_lines(repacked)), expected)

    def test_v2_truncation_and_recovery(self):
        snapshot = make_snapshot()
        lines = [
            v2_record(1, "combat_setup", snapshot, {"is_weak": False}),
            v2_record(2, "combat_history_entry", snapshot, {"step": 1}),
            v2_record(3, "rng_consumed", None, {"scope": "run", "stream": "Shuffle"}),
            v2_record(4, "combat_ended", snapshot, {}),
        ]
        full = encode_v2_bytes(lines)
        first = encode_v2_bytes(lines[:1])
        self.assertTrue(full.startswith(first))
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            cases = [
                ("truncated.sts2rec", full[:-1], len(lines) - 1, b"".join(lines[:-1])),
                ("header.sts2rec", full[:len(first) + 10], 1, lines[0]),
            ]
            for name, data, expected_count, expected_bytes in cases:
                path = directory / name
                path.write_bytes(data)
                with self.assertRaises(EOFError):
                    list(recording.recording_lines(path))
                failed_out = directory / (name + ".fail.ndjson")
                with self.assertRaises(EOFError):
                    recording.export_ndjson(path, failed_out, recover=False)
                self.assertFalse(failed_out.exists())
                recovered = directory / (name + ".recover.ndjson")
                count = recording.export_ndjson(path, recovered, recover=True)
                self.assertEqual(count, expected_count)
                self.assertEqual(recovered.read_bytes(), expected_bytes)
            corrupt = directory / "corrupt.sts2rec"
            damaged = bytearray(full)
            damaged[-1] ^= 0xFF
            corrupt.write_bytes(damaged)
            with self.assertRaises(ValueError):
                list(recording.recording_lines(corrupt))

    def test_v2_repack_blk2_seek_and_export(self):
        snapshot = {"run_state": {"run_state_mode": "full", "players": [],
                                   "room_stack": [{"room_type": "Monster"}]},
                    "combat_state": {"round_number": 1},
                    "pad": "x" * 400}
        lines = [v2_record(i, "combat_history_entry", snapshot, {"step": i}) for i in range(1, 131)]
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            source = directory / "source.sts2rec"
            source.write_bytes(encode_v2_bytes(lines))
            packed = directory / "packed.sts2rec"
            stats = recording.repack_v2(source, packed)
            self.assertGreaterEqual(stats["blocks"], 2)
            index = recording.recording_index(packed)
            self.assertGreaterEqual(len(index.blocks), 2)
            self.assertEqual(index.last, 130)
            for start, end in ((1, 1), (64, 70), (127, 130)):
                self.assertEqual(list(recording.recording_range(packed, start, end)), lines[start - 1:end])
            exported = directory / "exported.ndjson"
            self.assertEqual(recording.export_ndjson(packed, exported), 130)
            self.assertEqual(exported.read_bytes(), b"".join(lines))

    def test_v2_compact_snapshot_protocol_and_display(self):
        full = make_snapshot()
        compact = compact_snapshot(full)
        merged = protocol.normalize_snapshot(compact, full["run_state"])
        self.assertEqual(merged["run_state"]["run_state_mode"], "full")
        self.assertEqual(protocol.normalize_snapshot(merged), merged)
        self.assertEqual(merged["run_state"]["players"][0]["master_deck"],
                         full["run_state"]["players"][0]["master_deck"])
        self.assertEqual(protocol.observed(compact, "ongoing", full["run_state"]),
                         protocol.observed(full, "ongoing"))
        old = copy.deepcopy(compact)
        del old["run_state"]["players"][0]["master_deck"]
        with self.assertRaisesRegex(ValueError, "master_deck"):
            protocol.observed(old, "ongoing", full["run_state"])
        compact_event = event(2, "combat_history_entry", {}, compact, active_id=1)
        full_event = event(2, "combat_history_entry", {}, full, active_id=1)
        self.assertEqual(display.frame_view(compact_event, full["run_state"]),
                         display.frame_view(full_event))
        with self.assertRaisesRegex(ValueError, "requires a full run_state base"):
            protocol.normalize_snapshot(compact)
        step_snapshot = make_snapshot()
        step_snapshot["combat_state"]["players"][0]["piles"]["Draw"] = []
        step_snapshot["combat_state"]["players"][0]["piles"]["Hand"] = [
            card_snapshot(entry, i, 1, i) for i, entry in enumerate(
                ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"])]
        step_compact = compact_snapshot(step_snapshot)
        before_full = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 4,
            "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1, "state": "WaitingForExecution"}}, step_snapshot)
        before_compact = event(1, "action_before_execute", before_full["payload"], step_compact)
        self.assertEqual(protocol.step_request(before_compact, step_snapshot["run_state"]),
                         protocol.step_request(before_full))
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            path = directory / "compact.sts2rec"
            lines = [
                v2_record(1, "combat_setup", step_snapshot, {"is_weak": False}),
                v2_record(2, "combat_history_entry", step_compact, {"step": 1}),
            ]
            path.write_bytes(encode_v2_bytes(lines))
            later = json.loads(next(recording.recording_range(path, 2, 2)))
            resolved = protocol.snapshot_from_recording(path, later)
            self.assertEqual(resolved["run_state"]["players"][0]["master_deck"],
                             step_snapshot["run_state"]["players"][0]["master_deck"])

    def test_v2_10k_frame_index_under_100ms(self):
        lines = [v2_record(i, "rng_consumed", None, {"n": i}, combat_index=0)
                 for i in range(1, 10001)]
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "index.sts2rec"
            with path.open("wb") as out:
                recording.write_v2_stream(iter(lines), out)
            start = time.perf_counter()
            with path.open("rb") as stream:
                index = recording._index_v2_scan(path, stream, path.stat().st_size, path.stat().st_size)
            elapsed = time.perf_counter() - start
            self.assertEqual(index.last, 10000)
            self.assertLess(elapsed, 0.100)

    def test_migrate_v1_lossless(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            source = write_tmp_recording(directory, [
                event(1, "combat_setup", {"is_weak": False}, snapshot),
                event(2, "combat_history_entry", {"step": 1}, snapshot),
                event(3, "combat_ended", {}, snapshot),
            ])
            expected = list(recording.recording_lines(source))
            for repack in (False, True):
                destination = directory / f"migrated-{repack}.sts2rec"
                result = migrate_v1.migrate(source, destination, repack=repack)
                self.assertTrue(result["verified_sha256"])
                self.assertEqual(result["events"], 3)
                self.assertEqual(list(recording.recording_lines(destination)), expected)
                self.assertEqual(recording.recording_index(destination).last, 3)

    def test_recording_index_header_and_seek_growth(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "test.delta.ndjson.gz"
            first = event(1, "combat_setup", {"is_weak": False}, snapshot).copy()
            first["seq"] = 1
            line1 = json.dumps(first, separators=(",", ":")).encode() + b"\n"
            path.write_bytes(gzip.compress(line1))
            self.assertEqual(recording.combat_bounds(path, 1), (1, 1))
            header = recording.recording_index(path).header
            self.assertEqual(header["players"], ["SILENT"])
            self.assertEqual(header["combats_meta"][0]["combat_index"], 1)
            second = event(2, "combat_ended", {}, snapshot)
            second["seq"] = 2
            line2 = json.dumps(second, separators=(",", ":")).encode() + b"\n"
            with path.open("ab") as output:
                output.write(gzip.compress(line2))
            self.assertEqual(recording.combat_bounds(path, 1), (1, 2))
            self.assertEqual(list(recording.recording_range(path, 2, 2)), [line2])
            path.write_bytes(path.read_bytes()[:-1])
            with self.assertRaises(EOFError):
                list(recording.recording_range(path, 2, 2))

    def test_v2_compact_end_to_end_differential_step_and_viewer(self):
        setup_snap = make_snapshot()
        setup_snap["combat_state"]["players"][0]["energy"] = 0
        setup_snap["combat_state"]["players"][0]["turn_number"] = 0
        # Build post-draw hand matching Lean's beginCombatResumable draw order.
        init_req = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat",
                    "initial": protocol.initial(setup_snap, {"is_weak": False}),
                    "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 2}]}
        opened = self.call_worker(init_req)
        self.assertNotIn("error", opened)
        opened_state = differential._states(opened)[2]
        opened_hand = opened_state["players"]["1"]["piles"]["Hand"]
        opened_draw = opened_state["players"]["1"]["piles"]["Draw"]
        cards = {c["combat_card_index"]: c for c in setup_snap["combat_state"]["players"][0]["piles"]["Draw"]}
        turn_snap = copy.deepcopy(setup_snap)
        turn_snap["combat_state"]["creatures"][1]["monster"].update(
            next_move={"id": "FIRST_ACID_GOOP", "intents": [{"intent_type": "Attack"}]}, intends_to_attack=True)
        turn_snap["combat_state"]["players"][0]["energy"] = opened_state["players"]["1"]["energy"]
        turn_snap["combat_state"]["players"][0]["turn_number"] = opened_state["players"]["1"]["turn_number"]
        turn_snap["combat_state"]["players"][0]["piles"]["Hand"] = [
            copy.deepcopy(cards[i]) for i, _, _ in opened_hand]
        turn_snap["combat_state"]["players"][0]["piles"]["Draw"] = [
            copy.deepcopy(cards[i]) for i, _, _ in opened_draw]
        for name, rng in opened_state["rng"].items():
            turn_snap["run_state"]["run_rng_set"]["rngs"][name] = dict(rng)
        strike = next(c for c in turn_snap["combat_state"]["players"][0]["piles"]["Hand"]
                      if c["entry"] == "STRIKE_SILENT")
        after_snap = copy.deepcopy(turn_snap)
        after_snap["combat_state"]["players"][0]["energy"] -= 1
        after_snap["combat_state"]["players"][0]["piles"]["Hand"] = [
            c for c in after_snap["combat_state"]["players"][0]["piles"]["Hand"]
            if c["combat_card_index"] != strike["combat_card_index"]]
        after_snap["combat_state"]["players"][0]["piles"]["Discard"].append(copy.deepcopy(strike))
        after_snap["combat_state"]["creatures"][1]["current_hp"] -= 6
        action_before = {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1",
            "combat_card_index": strike["combat_card_index"], "card_model_id": "CARD.STRIKE_SILENT",
            "target_id": 1, "state": "WaitingForExecution"}}
        action_after = {"action": {**action_before["action"], "state": "Finished"}}
        lines = [
            v2_record(1, "combat_setup", setup_snap, {"is_weak": False}),
            v2_record(2, "turn_started", compact_snapshot(turn_snap), {}),
            v2_record(3, "action_before_execute", compact_snapshot(turn_snap), action_before),
            v2_record(4, "action_after_execute", compact_snapshot(after_snap), action_after),
        ]
        with tempfile.TemporaryDirectory() as temp:
            sub = Path(temp) / "archive_v2"
            sub.mkdir()
            path = sub / "compact_e2e.sts2rec"
            path.write_bytes(encode_v2_bytes(lines))
            report, _ = differential._analyze(path, 1, self.call_worker)
            self.assertEqual(report["status"], "incomplete", report)
            self.assertIsNone(report["error"])
            self.assertEqual(len(report["frames"]), 2)
            self.assertTrue(all(not f["differences"] for f in report["frames"]))
            step_reports, step_code = differential.run_step_mode(path, 1)
            self.assertEqual(step_code, 0, step_reports)
            self.assertEqual(step_reports[0]["status"], "match")
            viewer = server.ViewerState([Path(temp)])
            try:
                listed = [item["id"] for item in viewer.list_recordings()]
                self.assertIn("compact_e2e.sts2rec", listed)
                cview = viewer.combat_view("compact_e2e.sts2rec", 1)
                self.assertEqual(len(cview["steps"]), 4)
                sview = viewer.step_view("compact_e2e.sts2rec", 4)
                self.assertEqual(sview["seq"], 4)
                self.assertEqual(sview["event"]["combat_index"], 1)
            finally:
                viewer.workers._close()

    def test_repack_v2_gapped_seq_and_combat_boundary(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            source = write_tmp_recording(directory, [
                event(1, "run_started", {"players": []}, snapshot, combat_index=0),
                event(4, "combat_setup", {"is_weak": False}, snapshot, combat_index=1),
                event(7, "combat_ended", {}, snapshot, combat_index=1),
            ])
            expected = list(recording.recording_lines(source))
            destination = directory / "gapped.sts2rec"
            result = migrate_v1.migrate(source, destination, repack=True)
            self.assertTrue(result["verified_sha256"])
            self.assertEqual(result["events"], 3)
            self.assertEqual(result["blocks"], 2)
            self.assertEqual(list(recording.recording_lines(destination)), expected)
            self.assertEqual(list(recording.recording_range(destination, 4, 7)), expected[1:])

    def test_v2_block_hash_delta_compresses_multi_edit_lines(self):
        # Mirror real recorder events: header (seq/ts) changes at start, combat_state changes at end
        # and in the middle, while large interior sections stay identical.
        filler_a = "".join(f'"k{i:04d}":"val_{i:04d}_abcdef",' for i in range(400))
        filler_b = "".join(f'"m{i:04d}":"val_{i:04d}_ghijkl",' for i in range(400))
        base = (f'{{"schema":"sts2_ideal.recorder.v2","seq":1,"ts":"00:00:01","combat_index":1,'
                f'"event_kind":"turn_started","state_snapshot":{{{filler_a}"hp":50,{filler_b}"end":1}}}}\n'
                ).encode("utf-8")
        nxt = (f'{{"schema":"sts2_ideal.recorder.v2","seq":2,"ts":"00:00:02","combat_index":1,'
               f'"event_kind":"action_after_execute","state_snapshot":{{{filler_a}"hp":44,{filler_b}"end":2}}}}\n'
               ).encode("utf-8")
        patch_raw = recording._make_delta_v2(nxt, base, 2, 1)
        self.assertIsNotNone(patch_raw)
        assert patch_raw is not None
        patch = json.loads(patch_raw)
        copy_ops = [op for op in patch[5:] if isinstance(op, list)]
        self.assertGreaterEqual(len(copy_ops), 2)
        self.assertLess(len(patch_raw), len(nxt) // 20)
        reconstructed = recording._apply_delta_v2(patch_raw, 2, (1, base), (1, base))
        self.assertEqual(reconstructed, nxt)
        # Verify full FRM2 stream round-trip uses delta compression rather than literals.
        with tempfile.TemporaryDirectory() as temp:
            out_path = Path(temp) / "stream.sts2rec"
            with out_path.open("wb") as out:
                count = recording.write_v2_stream(iter([base, nxt]), out)
            self.assertEqual(count, 2)
            self.assertEqual(list(recording.recording_lines(out_path)), [base, nxt])
            self.assertLess(out_path.stat().st_size, len(base) // 4)

    def test_base_max_energy_not_double_counted_with_ectoplasm(self):
        snapshot = make_snapshot(players=[{
            "pid": 1, "character": "IRONCLAD",
            "draw": ["STRIKE_IRONCLAD", "DEFEND_IRONCLAD", "BASH", "STRIKE_IRONCLAD", "DEFEND_IRONCLAD"],
            "relics": ["ECTOPLASM"],
        }])
        # Native Player.MaxEnergy is 3 (base_max_energy / run_state.max_energy), while
        # PlayerCombatState.MaxEnergy is 4 after Hook.ModifyMaxEnergy applies ECTOPLASM.
        snapshot["run_state"]["players"][0]["max_energy"] = 3
        snapshot["combat_state"]["players"][0]["base_max_energy"] = 3
        snapshot["combat_state"]["players"][0]["max_energy"] = 4
        snapshot["combat_state"]["players"][0]["energy"] = 0
        snapshot["combat_state"]["players"][0]["turn_number"] = 0
        initial = protocol.initial(snapshot, {"is_weak": False})
        self.assertEqual(initial["players"][0]["baseMaxEnergy"], 3)
        res = self.call_worker({
            "schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
            "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 2}],
        })
        self.assertNotIn("error", res)
        self.assertEqual(differential._states(res)[2]["players"]["1"]["energy"], 4)
        # Also verify step_request uses base_max_energy rather than post-hook max_energy.
        step_snap = copy.deepcopy(snapshot)
        step_snap["combat_state"]["players"][0]["energy"] = 4
        step_snap["combat_state"]["players"][0]["turn_number"] = 1
        step_snap["combat_state"]["players"][0]["piles"]["Hand"] = step_snap["combat_state"]["players"][0]["piles"]["Draw"]
        step_snap["combat_state"]["players"][0]["piles"]["Draw"] = []
        before = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 0,
            "card_model_id": "CARD.STRIKE_IRONCLAD", "target_id": 1, "state": "WaitingForExecution"}}, step_snap)
        self.assertEqual(protocol.step_request(before)["state"]["players"][0]["baseMaxEnergy"], 3)

    def test_multiplayer_paused_checkpoint_and_ready_players_round_reset(self):
        snap_r1 = make_snapshot(players=[
            {"pid": 1, "character": "SILENT", "card_base": 0,
             "draw": ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"]},
            {"pid": 2, "character": "SILENT", "card_base": 10,
             "draw": ["DEFEND_SILENT", "STRIKE_SILENT", "DEFEND_SILENT", "STRIKE_SILENT", "SURVIVOR"]},
        ], choice_ids=[0, 0])
        snap_r2 = copy.deepcopy(snap_r1)
        snap_r2["combat_state"]["round_number"] = 2
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, snap_r1),
                event(2, "turn_started", {}, snap_r1),
                # P1 plays SURVIVOR and pauses for choice; P2 finishes DEFEND before P1 resumes.
                event(3, "action_before_execute", {"action": {
                    "action_id": 1, "instance_id": 101, "action_class": "PlayCardAction", "owner_id": "1",
                    "combat_card_index": 0, "card_model_id": "CARD.SURVIVOR", "target_id": None,
                    "state": "WaitingForExecution"}}, snap_r1),
                event(4, "action_paused_for_player_choice", {"action": {
                    "action_id": 1, "instance_id": 101, "action_class": "PlayCardAction", "owner_id": "1",
                    "combat_card_index": 0, "card_model_id": "CARD.SURVIVOR", "target_id": None,
                    "state": "Executing"}}, snap_r1),
                event(5, "player_choice_received", {
                    "player_net_id": "1", "choice_id": 0, "choice_type": "CombatCard",
                    "combat_cards": [{"combat_card_index": 1}]}, snap_r1),
                event(6, "action_before_execute", {"action": {
                    "action_id": 2, "instance_id": 102, "action_class": "PlayCardAction", "owner_id": "2",
                    "combat_card_index": 10, "card_model_id": "CARD.DEFEND_SILENT", "target_id": None,
                    "state": "WaitingForExecution"}}, snap_r1),
                # P2 finishes while P1's SURVIVOR is still paused -> must NOT emit checkpoint here!
                event(7, "action_after_execute", {"action": {
                    "action_id": 2, "instance_id": 102, "action_class": "PlayCardAction", "owner_id": "2",
                    "state": "Finished"}}, snap_r1),
                event(8, "action_resumed_in_queue", {"resumed_action_id": 1, "new_action_id": 3}, snap_r1),
                event(9, "action_before_execute", {"action": {
                    "action_id": 3, "instance_id": 101, "action_class": "PlayCardAction", "owner_id": "1",
                    "combat_card_index": 0, "card_model_id": "CARD.SURVIVOR", "target_id": None,
                    "state": "ReadyToResumeExecuting"}}, snap_r1),
                # Now SURVIVOR finishes and paused is empty -> checkpoint allowed here (seq 10).
                event(10, "action_after_execute", {"action": {
                    "action_id": 3, "instance_id": 101, "action_class": "PlayCardAction", "owner_id": "1",
                    "state": "Finished"}}, snap_r1),
                # Round 1: both players end turn -> round 2 starts -> ready_players MUST clear.
                event(11, "action_before_execute", {"action": {
                    "action_id": 4, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                    "state": "WaitingForExecution"}}, snap_r1),
                event(12, "action_after_execute", {"action": {
                    "action_id": 4, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                    "state": "Finished"}}, snap_r1),
                event(13, "action_before_execute", {"action": {
                    "action_id": 5, "action_class": "EndPlayerTurnAction", "owner_id": "2",
                    "state": "WaitingForExecution"}}, snap_r1),
                event(14, "action_after_execute", {"action": {
                    "action_id": 5, "action_class": "EndPlayerTurnAction", "owner_id": "2",
                    "state": "Finished"}}, snap_r1),
                event(15, "turn_started", {}, snap_r2),
                # Round 2: ONLY P1 ends turn -> must observe at seq 17 (NOT treat as full-party turn end!).
                event(16, "action_before_execute", {"action": {
                    "action_id": 6, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                    "state": "WaitingForExecution"}}, snap_r2),
                event(17, "action_after_execute", {"action": {
                    "action_id": 6, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                    "state": "Finished"}}, snap_r2),
            ])
            context = differential._context(path)
            differential._extract(path, 1, context)
            self.assertNotIn(7, context["checkpoints"])
            self.assertIn(10, context["checkpoints"])
            self.assertIn(15, context["checkpoints"])
            self.assertIn(17, context["checkpoints"])


class DifferentialContractTest(unittest.TestCase):
    @staticmethod
    def install_worker(root: Path, body: str) -> Path:
        worker = root / ".lake" / "build" / "bin" / "sts2sim"
        worker.parent.mkdir(parents=True, exist_ok=True)
        worker.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        worker.chmod(0o755)
        return worker

    @staticmethod
    def checkpoint_recording(directory: Path, *, already_observed=False) -> tuple[Path, dict]:
        snapshot = make_snapshot()
        after = copy.deepcopy(snapshot)
        after["combat_state"]["is_ending"] = not already_observed
        terminal = copy.deepcopy(snapshot)
        terminal["combat_state"]["is_in_progress"] = False
        terminal["combat_state"]["creatures"][1]["current_hp"] = 0
        play = lambda action_id, card: {"action": {
            "action_id": action_id, "action_class": "PlayCardAction", "owner_id": "1",
            "combat_card_index": card, "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1,
            "state": "WaitingForExecution"}}
        finished = lambda action_id, card: {"action": {
            "action_id": action_id, "action_class": "PlayCardAction", "owner_id": "1",
            "combat_card_index": card, "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1,
            "state": "Finished"}}
        path = write_tmp_recording(directory, [
            event(1, "combat_setup", {"is_weak": False}, snapshot),
            event(2, "turn_started", {}, snapshot),
            event(3, "action_before_execute", play(1, 4), snapshot),
            event(4, "action_after_execute", finished(1, 4), snapshot),
            event(5, "action_before_execute", play(2, 3), snapshot),
            event(6, "action_after_execute", finished(2, 3), after),
            event(7, "combat_won", {}, terminal),
            event(8, "combat_ended", {}, terminal),
        ])
        context = differential._context(path)
        request = differential._extract(path, 1, context)
        return path, {"context": context, "request": request}

    def analyze_fixture(self, path: Path, context: dict, response: dict) -> dict:
        report, _ = differential._analyze(path, 1, lambda _request: response)
        return report

    @staticmethod
    def frame(context: dict, seq: int, state: dict | None = None) -> dict:
        return {"seq": seq, "state": copy.deepcopy(
            state if state is not None else context["checkpoints"][seq]["observed"])}

    def test_combat_and_witness_deltas_are_type_strict(self):
        observed = protocol.observed(make_snapshot(), "ongoing")
        predicted = copy.deepcopy(observed)
        predicted["players"]["1"].update(turn_number=True, stars=False, energy=3.0)
        expected = ["players.1.energy", "players.1.stars", "players.1.turn_number"]
        delta = list(differential.differences(observed, predicted))
        self.assertEqual([d["path"] for d in delta], expected)
        self.assertEqual([d["field"] for d in differential._step_differences(observed, predicted)], expected)
        case = {"schema": differential.WITNESS_SCHEMA, "seq": 2, "request": {}, "observed": observed,
                "difference": {"path": "players.1.turn_number", "observed": 1, "predicted": True}}
        def run(_request):
            return {"frames": [{"seq": 2, "state": predicted}]}
        self.assertTrue(differential._verify(case, run)["reproduced"])
        case["difference"]["predicted"] = 1
        self.assertFalse(differential._verify(case, run)["reproduced"])

    def test_action_checkpoint_is_not_replaced_by_unobservable_terminal(self):
        with tempfile.TemporaryDirectory() as temp:
            path, fixture = self.checkpoint_recording(Path(temp), already_observed=True)
            context, request = fixture["context"], fixture["request"]
            self.assertEqual(list(context["checkpoints"]), [2, 4, 6, 8])
            self.assertEqual([s["checkpointSeq"] for s in request["steps"]], [2, 4, 6])
            self.assertEqual([s["kind"] for s in request["steps"]], ["begin", "play_card", "play_card"])
            self.assertEqual([i["seq"] for i in context["inputs"]], [3, 5])
            with self.assertRaisesRegex(ValueError, "cannot observe seq 8 after play_card checkpoint seq 6"):
                differential.prepare(path, 1)
            frames = [self.frame(context, seq) for seq in (2, 4, 6)]
            report = self.analyze_fixture(path, context, {"frames": frames})
            self.assertEqual([frame["seq"] for frame in report["frames"]], [2, 4, 6])
            self.assertNotEqual(report["status"], "match")
            self.assertIn("cannot observe seq 8 after play_card checkpoint seq 6", report["checkpoint_issues"][0])
            frames[-1]["state"]["players"]["1"]["energy"] = 0
            report = self.analyze_fixture(path, context, {"frames": frames})
            self.assertEqual(report["first_divergence"]["seq"], 6)
            self.assertEqual(report["first_divergence"]["differences"][0]["path"], "players.1.energy")

    def test_analyze_requires_exact_ordered_contiguous_checkpoint_prefix(self):
        with tempfile.TemporaryDirectory() as temp:
            path, fixture = self.checkpoint_recording(Path(temp))
            context = fixture["context"]
            self.assertEqual(list(context["checkpoints"]), [2, 4, 8])
            self.assertEqual([step["checkpointSeq"] for step in fixture["request"]["steps"]
                              if step.get("observe")], [2, 4, 8])
            frames = [self.frame(context, seq) for seq in (2, 4, 8)]

            report = self.analyze_fixture(path, context, {"frames": copy.deepcopy(frames)})
            self.assertEqual(report["status"], "match", report)
            self.assertEqual([frame["seq"] for frame in report["frames"]], [2, 4, 8])
            self.assertTrue(all(not frame["differences"] for frame in report["frames"]))
            self.assertEqual(report["checkpoint_issues"], [])

            for cases, expected_prefix, fragment in (
                ({"frames": copy.deepcopy(frames[:2])}, [2, 4], "missing checkpoint seq 8"),
                ({"frames": copy.deepcopy([frames[1], frames[0], frames[2]])}, [], "order mismatch"),
                ({"frames": copy.deepcopy([frames[0], frames[0], frames[1], frames[2]])}, [2], "duplicate checkpoint seq 2"),
                ({"frames": copy.deepcopy(frames + [self.frame(context, 99, frames[0]["state"])])},
                 [2, 4, 8], "extra checkpoint seq 99"),
                ({"frames": copy.deepcopy([frames[0], frames[2], frames[1]])}, [2], "order mismatch"),
            ):
                report = self.analyze_fixture(path, context, cases)
                self.assertNotEqual(report["status"], "match", report)
                self.assertEqual([frame["seq"] for frame in report["frames"]], expected_prefix)
                self.assertIn(fragment, report["error"])
                self.assertTrue(report["checkpoint_issues"])

    def test_analyze_preserves_worker_error_and_rejects_malformed_frames(self):
        with tempfile.TemporaryDirectory() as temp:
            path, fixture = self.checkpoint_recording(Path(temp))
            context = fixture["context"]
            frames = [self.frame(context, seq) for seq in (2, 4, 8)]

            report = self.analyze_fixture(path, context, {
                "frames": copy.deepcopy(frames[:2]), "error": "seq 8: worker failure"})
            self.assertNotEqual(report["status"], "match")
            self.assertEqual(report["error"], "seq 8: worker failure")
            self.assertEqual([frame["seq"] for frame in report["frames"]], [2, 4])
            self.assertEqual(report["checkpoint_issues"], [])

            report = self.analyze_fixture(path, context, {
                "frames": copy.deepcopy([frames[0], {"seq": 4}])})
            self.assertNotEqual(report["status"], "match")
            self.assertEqual([frame["seq"] for frame in report["frames"]], [2])
            self.assertIn("malformed checkpoint seq 4: missing state", report["error"])
            self.assertTrue(report["checkpoint_issues"])

            report = self.analyze_fixture(path, context, {
                "frames": copy.deepcopy([frames[0], {"seq": "4", "state": frames[1]["state"]}])})
            self.assertNotEqual(report["status"], "match")
            self.assertIn("seq must be an integer", report["error"])

            report = self.analyze_fixture(path, context, {
                "frames": copy.deepcopy([frames[0], {"seq": 4}]), "error": "worker failed"})
            self.assertEqual(report["error"], "worker failed")
            self.assertEqual([frame["seq"] for frame in report["frames"]], [2])
            self.assertTrue(report["checkpoint_issues"])

    def test_analyze_zero_expected_checkpoints_never_matches(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, snapshot),
                event(2, "action_before_execute", {"action": {
                    "action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                    "state": "WaitingForExecution"}}, snapshot),
            ])
            report = self.analyze_fixture(path, {}, {"frames": []})
            self.assertNotEqual(report["status"], "match")
            self.assertIn("no complete player-turn checkpoints", report["error"])
            self.assertEqual(report["frames"], [])

            context = differential._context(path)
            request = {"schema": differential.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": {}, "steps": []}
            def fake_request(_path, _combat, ctx):
                ctx["complete"] = True
                ctx["checkpoints"] = {}
                return request
            with mock.patch.object(differential, "_request", side_effect=fake_request):
                report, _ = differential._analyze(path, 1, lambda _request: {"frames": []})
            self.assertNotEqual(report["status"], "match")
            self.assertIn("no expected checkpoints", report["error"])
            self.assertEqual(report["frames"], [])

    def test_driver_uses_prebuilt_binary_and_times_out_on_stalls(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with mock.patch.object(differential, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    with differential._driver():
                        pass

            self.install_worker(root, """
import json, sys
for line in sys.stdin.buffer:
    if not line.strip():
        continue
    req = json.loads(line)
    sys.stdout.buffer.write((json.dumps({"echo": req}) + "\\n").encode())
    sys.stdout.buffer.flush()
""")
            with mock.patch.object(differential, "ROOT", root):
                with differential._driver() as run:
                    self.assertEqual(run({"x": 1}), {"echo": {"x": 1}})

            self.install_worker(root, "import time\ntime.sleep(5)\n")
            with mock.patch.object(differential, "ROOT", root):
                started = time.monotonic()
                with self.assertRaises(TimeoutError):
                    with differential._driver(timeout_sec=0.2) as run:
                        run({"x": 1})
                self.assertLess(time.monotonic() - started, 3.0)

                started = time.monotonic()
                with self.assertRaises(TimeoutError):
                    with differential._driver(timeout_sec=0.2) as run:
                        run({"blob": "x" * 2_000_000})
                self.assertLess(time.monotonic() - started, 3.0)

    def test_verifier_identity_hashes_binary_and_sources_without_caching(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            worker = root / ".lake" / "build" / "bin" / "sts2sim"
            worker.parent.mkdir(parents=True)
            with mock.patch.object(differential, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    differential.verifier_identity()

            worker.write_bytes(b"worker-one")
            with mock.patch.object(differential, "ROOT", root):
                first = differential.verifier_identity()
            self.assertEqual(first["executable_sha256"], hashlib.sha256(b"worker-one").hexdigest())
            protocol_path = Path(protocol.__file__).resolve()
            differential_path = Path(differential.__file__).resolve()
            self.assertEqual(first["protocol_sha256"], hashlib.sha256(protocol_path.read_bytes()).hexdigest())
            self.assertEqual(first["differential_sha256"], hashlib.sha256(differential_path.read_bytes()).hexdigest())
            self.assertEqual(first["replay_input_schema"], differential.REPLAY_INPUT_SCHEMA)
            self.assertEqual(first["step_input_schema"], "sts2.step-input.v3")
            self.assertEqual(first["differential_schema"], "sts2.differential.v2")
            self.assertEqual(first["witness_schema"], "sts2.witness.v2")
            json.dumps(first)

            worker.write_bytes(b"worker-two")
            with mock.patch.object(differential, "ROOT", root):
                second = differential.verifier_identity()
            self.assertEqual(second["executable_sha256"], hashlib.sha256(b"worker-two").hexdigest())
            self.assertNotEqual(first["executable_sha256"], second["executable_sha256"])

            worker.unlink()
            with mock.patch.object(differential, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    differential.verifier_identity()


if __name__ == "__main__":
    unittest.main()
