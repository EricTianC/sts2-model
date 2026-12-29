"""Combat and step restoration: identities, monster moves, powers and player configuration."""

from __future__ import annotations

import copy
import tempfile
import unittest
from decimal import Decimal
from pathlib import Path

from . import differential, protocol, protocol_projection, protocol_restore, replay_compare
from .replay_fixtures import (
    WorkerTestCase, card_snapshot, event, make_snapshot, opening_steps, request_from_snapshot, write_tmp_recording,
)


class CombatReplayTest(WorkerTestCase):
    def test_reshuffle_keeps_the_older_guilty_ahead_in_the_native_sort(self):
        snap = make_snapshot(players=[{"draw": ["GUILTY"] * 3}])
        copies = snap["combat_state"]["players"][0]["piles"]["Draw"]
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn", "observe": True, "checkpointSeq": 10}]

        def draw(ages):
            for card, age in zip(copies, ages, strict=True):
                card["saved_properties"] = {"ints": {"CombatsSeen": age}}
            result = self.call_worker(request_from_snapshot(snap, steps))
            state = replay_compare.states(result)[10]
            return [i for i, _, _ in state["players"]["1"]["piles"]["Hand"]]

        order = draw([0, 2, 1])
        self.assertCountEqual(order, [0, 1, 2])
        self.assertEqual(draw([2, 0, 1]), [[1, 0, 2][i] for i in order])
        with self.assertRaisesRegex(ValueError, "CombatsSeen"):
            draw([False, 2, 1])

    def test_mad_science_restores_skill_and_rider_from_the_recording(self):
        fields = {"tinkerTimeType": "Skill", "tinkerTimeRider": "Energized"}
        snap = make_snapshot(players=[{"draw": ["MAD_SCIENCE", "STRIKE_SILENT"], "card_over": {
            "MAD_SCIENCE": {"type": "Skill", "target_type": "Self", "custom_fields": fields}}}])
        steps = [{"stepId": 1, "kind": "begin", "observe": False},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "MAD_SCIENCE",
                  "target": None, "observe": True, "checkpointSeq": 10}]
        state = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))[10]
        self.assertEqual(state["players"]["1"]["energy"], 4)
        self.assertEqual(state["creatures"]["0"]["block"], 8)
        for invalid in ("None", "Violence"):
            fields["tinkerTimeRider"] = invalid
            with self.assertRaisesRegex(ValueError, "MAD_SCIENCE"):
                request_from_snapshot(snap, steps)

    def test_selected_instance_not_first_equal_card(self):
        response = self.call_worker(request_from_snapshot(make_snapshot(), opening_steps()))
        self.assertNotIn("error", response)
        states = replay_compare.states(response)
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
        piles = replay_compare.states(response)[30]["players"]["1"]["piles"]
        self.assertEqual(piles["Hand"], [[5, "SHIV", 0]])
        self.assertIn([4, "SHIV", 0], piles["Discard"])
        self.assertIn([3, "SHIV", 0], piles["Exhaust"])

    def test_cannot_play_discarded_instance(self):
        steps = opening_steps()
        steps[-1]["card"] = 1
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("card 1 not in hand", response["error"])
        self.assertEqual(list(replay_compare.states(response)), [8, 15])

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
        initial = protocol_restore.initial(snapshot, {"is_weak": False})
        initial["enemies"][0]["modelEntry"] = "NOT_IN_CATALOG"
        request = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": opening_steps()[:1]}
        self.assertIn("unmodeled enemy", self.call_worker(request)["error"])
        initial = protocol_restore.initial(make_snapshot(), {"is_weak": False})
        del initial["combatOrbsRng"]
        request = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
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
        self.assertIn({"entry": "ARTIFACT_POWER", "amount": 3}, replay_compare.states(response)[8]["creatures"]["1"]["powers"])
        for fields in (None, {"additionalStrength": 1}, {"additionalStrength": 1, "witherUpgradeCount": 2},
                       {"additionalStrength": 0, "witherUpgradeCount": False}):
            monster["custom_fields"] = fields
            with self.assertRaisesRegex(ValueError, "Aeonglass escalation"):
                protocol_restore.initial(snapshot, {"is_weak": False})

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
        states = replay_compare.states(response)
        self.assertEqual(states[8]["rng"]["MonsterAi"]["counter"], 0)
        self.assertEqual(states[10]["rng"]["MonsterAi"], states[8]["rng"]["MonsterAi"])
        self.assertEqual(states[10]["players"]["1"]["piles"]["Hand"], states[8]["players"]["1"]["piles"]["Hand"])
        self.assertEqual(states[12]["rng"]["MonsterAi"]["counter"], 2)
        self.assertEqual(states[12]["creatures"]["0"]["current_hp"], 49)

        enemies[2]["slot_name"] = "fourth"
        response = self.call_worker(request_from_snapshot(snapshot, steps[:1]))
        self.assertNotIn("error", response)
        self.assertEqual(replay_compare.states(response)[8]["rng"]["MonsterAi"]["counter"], 1)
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
            frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[9]["creatures"]["1"]["current_hp"], 44)
        self.assertEqual(frames[9]["players"]["1"]["card_state"]["Discard"][0]["enchantment"],
                         ["MOMENTUM", 5, False, 10])
        enchant["custom_fields"]["extraDamage"] = 0
        observed = protocol_projection.observed(snap, "ongoing")["players"]["1"]
        self.assertEqual(observed["card_state"]["Draw"][0]["enchantment"], ["MOMENTUM", 5, False, 0])
        enchant["custom_fields"].clear()
        with self.assertRaisesRegex(ValueError, "MOMENTUM"):
            protocol_restore.initial(snap)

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
        request = protocol_restore.step_request(before)
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        predicted = response["prediction"]["creatures"]["0"]["powers"]
        powers.append(dict(bomb, instance_id=12, dynamic_vars={"Damage": {"base": 40}}))
        observed = protocol_projection.observed(snapshot, "ongoing")["creatures"]["0"]["powers"]
        self.assertEqual([p.get("toricBlock") for p in observed[1:3]], [[375, 2], [0, 0]])
        self.assertEqual(predicted, observed)
        powers[0], powers[3] = powers[3], powers[0]
        swapped = protocol_projection.step_observed({"state_snapshot": snapshot})["creatures"]["0"]["powers"]
        self.assertEqual([d["field"] for d in replay_compare.step_differences(swapped, predicted)],
                         ["[0].bombDamage", "[3].bombDamage"])
        self.assertTrue(list(replay_compare.differences(swapped, predicted)))
        del request["state"]["allies"][0]["powers"][1]["toricBlock"]
        self.assertIn("instance payload", self.call_worker(request)["error"])
        del bomb["dynamic_vars"]["Damage"]["base"]
        with self.assertRaisesRegex(ValueError, "Damage.base"):
            protocol_projection.observed(snapshot, "ongoing")

    def test_power_stacking_keys_do_not_use_target_or_private_id(self):
        snapshot = make_snapshot()
        first = {"entry": "IMPALED_POWER", "id": "POWER.IMPALED_POWER", "amount": 1,
                 "display_amount": 3, "internal_data": {"arrowSources": []},
                 "skip_next_duration_tick": False, "owner_combat_id": 1, "instance_type": "InstancedPerApplier", "instance_id": 9,
                 "applier_combat_id": None, "target_combat_id": None}
        second = dict(first, instance_id=8, applier_combat_id=0)
        snapshot["combat_state"]["creatures"][1]["powers"] = [first, second]
        actual = protocol_projection.observed(snapshot, "ongoing")["creatures"]["1"]["powers"]
        self.assertEqual([p["applierId"] for p in actual], [None, 0])
        second.update(applier_combat_id=None, target_combat_id=0)
        for mode in ("InstancedPerApplier", "None", "unknown"):
            first["instance_type"] = second["instance_type"] = mode
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                protocol_projection.observed(snapshot, "ongoing")
        first["instance_type"] = second["instance_type"] = "Instanced"
        second["instance_id"] = first["instance_id"]
        with self.assertRaisesRegex(ValueError, "instance_id"):
            protocol_projection.observed(snapshot, "ongoing")

    def test_paused_play_compares_captured_amount_by_card_instance_until_resume(self):
        snap = make_snapshot(players=[{"draw": ["AFTERIMAGE", "SURVIVOR", "SURVIVOR", "DEFEND_SILENT", "STRIKE_SILENT"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "AFTERIMAGE", "target": None},
                 {"stepId": 3, "kind": "play_card", "player": 1, "card": 2, "entry": "SURVIVOR", "target": None},
                 {"stepId": 4, "kind": "answer", "player": 1, "choice": 7, "result": {"type": "cards", "ids": [1]}}]
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        field = "amountsForPlayedCards"
        self.assertEqual([frames[i]["creatures"]["0"]["power_state"][0][field] for i in (2, 3, 4)],
                         [{}, {"2": 1}, {}])

        cs = snap["combat_state"]
        piles = cs["players"][0]["piles"]
        played = piles["Draw"].pop(2)
        piles["Play"].append(played)
        key = f"card:{played['instance_id']}"
        data = {field: {key: 1}}
        cs["creatures"][0]["powers"] = [{
            "entry": "AFTERIMAGE_POWER", "id": "POWER.AFTERIMAGE_POWER", "amount": 2, "instance_id": 77,
            "owner_combat_id": 0, "instance_type": "None", "skip_next_duration_tick": False,
            "applier_combat_id": 0, "target_combat_id": None, "internal_data": data}]
        state, = protocol_projection.observed(snap, "ongoing")["creatures"]["0"]["power_state"]
        self.assertEqual(state[field], frames[3]["creatures"]["0"]["power_state"][0][field])
        for invalid in ({"card:9999": 1}, {"SURVIVOR": 1}, {key: None}, None):
            data[field] = invalid
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                protocol_projection.observed(snap, "ongoing")

    def test_rupture_holds_each_nested_play_until_brand_resumes(self):
        snap = make_snapshot(players=[{"character": "IRONCLAD", "card_over": {"RUPTURE": {"upgrade": 1}},
                                       "draw": ["RUPTURE", "HAVOC", "BRAND", "DEFEND_IRONCLAD", "STRIKE_IRONCLAD", "BRAND"]}])
        # Havoc.cs:21 and Brand.cs:41–49: the inner Brand loses HP before the
        # exhaust choice. The other Brand in hand must not receive its Strength.
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "RUPTURE", "target": None},
                 {"stepId": 3, "kind": "play_card", "player": 1, "card": 1, "entry": "HAVOC", "target": None},
                 {"stepId": 4, "kind": "answer", "player": 1, "choice": 7, "result": {"type": "cards", "ids": [2]}}]
        response = self.call_worker(request_from_snapshot(snap, steps))
        self.assertNotIn("error", response)
        frames = replay_compare.states(response)
        heroes = [frames[i]["creatures"]["0"] for i in (2, 3, 4)]
        self.assertEqual([c["power_state"][0]["playedCards"] for c in heroes], [{}, {"1": 0, "5": 2}, {}])
        self.assertEqual(heroes[1]["powers"], [{"entry": "RUPTURE_POWER", "amount": 2}])
        self.assertEqual(heroes[2]["powers"][-1], {"entry": "STRENGTH_POWER", "amount": 3})

        cs = snap["combat_state"]
        piles = cs["players"][0]["piles"]
        cards = piles["Draw"]
        piles.update(Hand=cards[2:5], Play=[cards[1], cards[5]], Draw=[])
        held = {f"card:{cards[1]['instance_id']}": 0, f"card:{cards[5]['instance_id']}": 2}
        cs["creatures"][0]["powers"] = [{
            "entry": "RUPTURE_POWER", "id": "POWER.RUPTURE_POWER", "amount": 2, "instance_id": 77,
            "owner_combat_id": 0, "instance_type": "None", "skip_next_duration_tick": False,
            "applier_combat_id": 0, "target_combat_id": None, "internal_data": {"playedCards": held}}]
        observed = protocol_projection.observed(snap, "ongoing")["creatures"]["0"]["power_state"]
        self.assertEqual(observed, heroes[1]["power_state"])
        held["card:9999"] = 0
        with self.assertRaisesRegex(ValueError, "unresolved RUPTURE_POWER card:9999"):
            protocol_projection.observed(snap, "ongoing")

    def test_possession_compares_refunds_without_rounding_or_accepting_gains(self):
        snap = make_snapshot()
        for name, field in (("POSSESS_STRENGTH_POWER", "stolenStrength"), ("POSSESS_SPEED_POWER", "stolenDexterity")):
            losses = {"creature:0": Decimal("-7.9228162514264337593543950335")}
            snap["combat_state"]["creatures"][1]["powers"] = [{
                "entry": name, "id": f"POWER.{name}", "amount": 1, "instance_id": 1, "owner_combat_id": 1,
                "instance_type": "None", "skip_next_duration_tick": False, "applier_combat_id": None,
                "target_combat_id": None, "internal_data": {field: losses}}]
            power, = protocol_projection.observed(snap, "ongoing")["creatures"]["1"]["power_state"]
            self.assertEqual(power["stolen"], {"0": [2**96 - 1, 28]})
            for bad in (2, 0, True, -(2**96), Decimal("-1e-29")):
                losses["creature:0"] = bad
                with self.assertRaisesRegex(ValueError, field):
                    protocol_projection.observed(snap, "ongoing")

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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        first = protocol_projection.observed(snap, "ongoing")
        move["intents"][0]["intent_type"] = "Debuff"
        power["internal_data"]["energySpent"] += 1
        power["skip_next_duration_tick"] = True
        second = protocol_projection.observed(snap, "ongoing")
        self.assertEqual([d["path"] for d in replay_compare.differences(first, second)], [
            "creatures.1.monster.intents[0]", "creatures.1.power_state[0].energySpent", "creatures.1.power_state[0].skip"])

    def test_mad_science_rejects_preview_and_malformed_fields(self):
        for fields in (None, "Wisdom", {"tinkerTimeType": "None", "tinkerTimeRider": "None"}):
            with self.subTest(fields=fields):
                snap = make_snapshot(players=[{"draw": ["MAD_SCIENCE"], "card_over": {
                    "MAD_SCIENCE": {"type": "None", "custom_fields": fields}}}])
                with self.assertRaisesRegex(ValueError, "MAD_SCIENCE"):
                    request_from_snapshot(snap, opening_steps())

    def test_arrow_v01150_and_affliction_rejected(self):
        arrow_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "FOOL", "draw": ["STRIKE_SILENT"],
            "arrows": [{"index": 0, "instance_id": 1, "status": "Retrieved", "is_available": True}],
        }])
        arrow_initial = protocol_restore.initial(arrow_snapshot, {"is_weak": False})
        self.assertEqual(arrow_initial["players"][0]["arrows"], [{"status": "retrieved"}])
        afflict_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "SILENT", "draw": ["STRIKE_SILENT"],
            "card_over": {"STRIKE_SILENT": {"affliction": {"id": "AFFLICTION.BOUND", "amount": 1}}},
        }])
        with self.assertRaisesRegex(ValueError, "unsupported initial affliction"):
            protocol_restore.initial(afflict_snapshot, {"is_weak": False})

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
                creatures = replay_compare.states(self.call_worker(request))[3]["creatures"]
                self.assertEqual((creatures["2"]["max_hp"], creatures["0"]["current_hp"]), (hp, 60 - damage))
        with self.assertRaisesRegex(ValueError, "inconsistent Standard run model"):
            protocol_restore.initial(make_snapshot(run_models=["RUN.DREAD_RUN_MODEL"]))
        with self.assertRaisesRegex(ValueError, "dominion requires Dread"):
            protocol_restore.initial(make_snapshot(game_mode="Blitz", dominion_id="DOMINION.KIN_DOMINION"))
        with self.assertRaisesRegex(ValueError, "unsupported Daily modifiers"):
            snap = make_snapshot(game_mode="Daily")
            snap["run_state"]["modifiers"] = ["MODIFIER.BIG_GAME_HUNTER"]
            protocol_restore.initial(snap)
        request = request_from_snapshot(make_snapshot(game_mode="Blitz"), steps)
        request["initial"]["ascensionLevel"] = 6
        self.assertIn("invalid Blitz ascension", self.call_worker(request)["error"])

    def test_dread_and_orb_capacity_pass_through(self):
        snapshot = make_snapshot(game_mode="Dread", run_models=["RUN.DREAD_RUN_MODEL"],
                                 dominion_id="DOMINION.KIN_DOMINION")
        snapshot["run_state"]["ascension_level"] = 10
        snapshot["combat_state"]["players"][0]["orb_queue"]["capacity"] = 4
        initial = protocol_restore.initial(snapshot, {"is_weak": True})
        self.assertEqual(initial["gameMode"], "Dread")
        self.assertEqual(initial["dominionEntry"], "KIN_DOMINION")
        self.assertEqual(initial["players"][0]["orbCapacity"], 4)
        self.assertTrue(initial["encounterIsWeak"])
        request = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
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
        request = protocol_restore.step_request(before)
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
            return self.call_worker(protocol_restore.step_request(before))
        self.assertIn("missing next combat card index", predict()["error"])
        combat["next_combat_card_index"] = 9
        self.assertEqual(predict()["prediction"]["hand"], [[i, "SHIV", 0] for i in (9, 10, 11)])
        combat["next_combat_card_index"] = 0
        with self.assertRaisesRegex(ValueError, "invalid next combat card index"):
            predict()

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
        initial = protocol_restore.initial(snapshot, {"is_weak": False})
        self.assertEqual(initial["players"][0]["baseMaxEnergy"], 3)
        res = self.call_worker({
            "schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
            "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 2}],
        })
        self.assertNotIn("error", res)
        self.assertEqual(replay_compare.states(res)[2]["players"]["1"]["energy"], 4)
        # Also verify step_request uses base_max_energy rather than post-hook max_energy.
        step_snap = copy.deepcopy(snapshot)
        step_snap["combat_state"]["players"][0]["energy"] = 4
        step_snap["combat_state"]["players"][0]["turn_number"] = 1
        step_snap["combat_state"]["players"][0]["piles"]["Hand"] = step_snap["combat_state"]["players"][0]["piles"]["Draw"]
        step_snap["combat_state"]["players"][0]["piles"]["Draw"] = []
        before = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 0,
            "card_model_id": "CARD.STRIKE_IRONCLAD", "target_id": 1, "state": "WaitingForExecution"}}, step_snap)
        self.assertEqual(protocol_restore.step_request(before)["state"]["players"][0]["baseMaxEnergy"], 3)


if __name__ == "__main__":
    unittest.main()
