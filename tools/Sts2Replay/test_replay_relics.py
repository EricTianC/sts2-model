"""Relic activation, hidden counters, ownership and persistent settlement effects."""

from __future__ import annotations

import unittest

from . import protocol, protocol_projection, protocol_restore, replay_compare
from .replay_fixtures import (
    RNG, WorkerTestCase, compact_snapshot, event, make_snapshot, opening_steps, request_from_snapshot,
)


class RelicReplayTest(WorkerTestCase):
    def test_attack_relic_status_tracks_arming_and_consumption(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"] * 2,
                                      "relics": ["THROWING_AXE", "KUSARIGAMA", "ART_OF_WAR"]}])
        steps = opening_steps()[:1] + [{"stepId": i + 2, "kind": "play_card", "player": 1, "card": i,
                                        "entry": "STRIKE_SILENT", "target": 1, "checkpointSeq": 9 + i}
                                       for i in range(2)]
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual([r["status"] for r in frames[3]["players"]["1"]["relics"]], ["Active"] * 6)
        self.assertEqual([(r["status"], r["display_amount"]) for r in frames[4]["players"]["1"]["relics"]],
                         [("Normal", 0)] * 6)
        snap["combat_state"]["creatures"][1]["current_hp"] = 12
        win = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps[:3])))[3]
        self.assertEqual(win["outcome"], "victory")
        self.assertEqual([r["status"] for r in win["players"]["1"]["relics"]], ["Active"] * 3 + ["Normal"] * 3)

    def test_byrdpip_arms_on_the_sixth_swoop_and_survives_victory(self):
        snap = make_snapshot(players=[{"draw": ["BYRD_SWOOP", "STRIKE_SILENT"], "relics": ["BYRDPIP"]}])
        snap["run_state"]["players"][0]["relics"][0]["saved_properties"] = {"ints": {"SwoopsPlayed": 5}}
        snap["combat_state"]["creatures"][1]["current_hp"] = 1
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "BYRD_SWOOP", "target": 1}]
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[2]["outcome"], "victory")
        relics = [frames[i]["players"]["1"]["relics"][0] for i in (1, 2)]
        self.assertEqual([(r["display_amount"], r["status"]) for r in relics], [(5, "Normal"), (6, "Active")])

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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(response)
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[2]["creatures"]["0"]["current_hp"], 35)
        self.assertEqual([[r["status"] for r in frames[i]["players"]["1"]["relics"]] for i in (1, 2, 4)],
                         [["Normal"] * 3, ["Active"] * 3, ["Active", "Active", "Normal"]])
        snap["combat_state"]["creatures"][1]["current_hp"] = 10
        win = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps[:2])))[2]
        self.assertEqual(win["creatures"]["0"]["current_hp"], 47)
        self.assertEqual([r["status"] for r in win["players"]["1"]["relics"]], ["Normal"] * 3)

    def test_belt_buckle_waits_for_the_last_potion_choice(self):
        for result in ({"type": "skipped"}, {"type": "index", "index": 2}):
            with self.subTest(result=result):
                snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"], "relics": ["BELT_BUCKLE"],
                                               "potions": ["POWER_POTION"]}])
                steps = [{"stepId": 1, "kind": "begin"},
                         {"stepId": 2, "kind": "use_potion", "player": 1, "slot": 0, "target": 0},
                         {"stepId": 3, "kind": "answer", "player": 1, "choice": 7, "result": result}]
                frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
                self.assertEqual(frames[2]["players"]["1"]["potions"], [None])
                self.assertEqual([frames[i]["players"]["1"]["relics"][0]["status"] for i in (1, 2, 3)],
                                 ["Normal", "Normal", "Active"])
                self.assertEqual([frames[i]["creatures"]["0"]["powers"] for i in (2, 3)],
                                 [[], [{"entry": "DEXTERITY_POWER", "amount": 2}]])

    def test_pending_loss_retains_armed_relics_but_lethal_hit_does_not_arm_chip(self):
        steps = [{"stepId": 1, "kind": "begin"}, {"stepId": 2, "kind": "end_turn", "player": 1},
                 {"stepId": 3, "kind": "advance_turn"}]
        for hp, enemies, chip in ((4, [1], "Normal"), (5, [1, 2], "Active")):
            snap = make_snapshot(players=[{"hp": hp, "draw": ["STRIKE_SILENT"], "potions": [None],
                                          "relics": ["POCKETWATCH", "BELT_BUCKLE", "EMOTION_CHIP"]}], enemies=enemies)
            end = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))[3]
            self.assertEqual(end["outcome"], "defeat")
            self.assertEqual([r["status"] for r in end["players"]["1"]["relics"]], ["Active", "Active", chip])

    def test_lava_rock_reward_and_live_status_have_separate_lifetimes(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["LAVA_ROCK"]}])
        rock, = snap["run_state"]["players"][0]["relics"]
        for triggered, status in ((False, "Normal"), (True, "Disabled"), (True, "Normal")):
            rock.update(saved_properties={"bools": {"HasTriggered": triggered}}, status=status)
            request = request_from_snapshot(snap, opening_steps()[:1])
            self.assertEqual(request["initial"]["players"][0]["relics"][0]["counter"], int(triggered))
            live, = replay_compare.states(self.call_worker(request))[8]["players"]["1"]["relics"]
            self.assertEqual((live["display_amount"], live["status"], live["is_used_up"]), (0, status, False))
        for invalid in (None, 1, "true"):
            rock["saved_properties"]["bools"]["HasTriggered"] = invalid
            with self.assertRaisesRegex(ValueError, "HasTriggered"):
                protocol_restore.initial(snap)
        rock.update(saved_properties={"bools": {"HasTriggered": False}}, status="Disabled")
        with self.assertRaisesRegex(ValueError, "inconsistent LAVA_ROCK"):
            protocol_restore.initial(snap)

    def test_candle_uses_live_kindle_count_after_exhaustion_and_rekindling(self):
        for count, status, energy in ((1, "Normal", 4), (0, "Disabled", 3), (5, "Normal", 4)):
            with self.subTest(count=count):
                snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["PUMPKIN_CANDLE"]}])
                candle, = snap["run_state"]["players"][0]["relics"]
                candle["saved_properties"] = {"ints": {"KindleCount": count}}
                response = self.call_worker(request_from_snapshot(snap, opening_steps()[:1]))
                player = replay_compare.states(response)[8]["players"]["1"]
                relic, = player["relics"]
                self.assertEqual((relic["display_amount"], relic["status"], relic["is_used_up"], player["energy"]),
                                 (count, status, False, energy))

    def test_wuppy_zero_hp_disables_without_spending(self):
        for hp, status in ((0, "Disabled"), (1, "Normal")):
            snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["WUPPY"]}])
            snap["run_state"]["players"][0]["relics"][0]["saved_properties"] = {"ints": {"CurrentHp": hp, "MaxHp": 60}}
            opened = replay_compare.states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        self.assertEqual(replay_compare.states(response)[7]["players"]["1"]["relics"][0]["display_amount"], 6)
        self.assertIn("card cannot be played: DEFEND_SILENT", response["error"])
        steps[-1]["queued"] = True
        replay = self.call_worker(request_from_snapshot(snap, steps))
        self.assertIsNone(replay.get("error"))
        frames = replay_compare.states(replay)
        self.assertEqual(frames[8], frames[7])

    def test_activation_display_does_not_hide_subsequent_plays(self):
        relic = {"entry": "LETTER_OPENER", "status": "Normal", "display_amount": 3,
                 "is_used_up": False, "is_wax": False, "is_melted": False,
                 "custom_fields": {"isActivating": True, "skillsPlayedThisTurn": 8}}
        state = protocol_projection._relic_state(relic)
        self.assertEqual((state["display_amount"], state["status"]), (2, "Active"))
        with self.assertRaisesRegex(ValueError, "inconsistent activation"):
            protocol_projection._relic_state(dict(relic, display_amount=2))

    def test_global_keywords_apply_to_combat_copies_without_duplicates(self):
        snap = make_snapshot(players=[{"draw": ["PHANTOM_BLADES", "SHIV", "SHIV"],
                                      "card_over": {"SHIV": {"tags": ["Shiv"]}}}])
        snap["combat_state"]["players"][0]["piles"]["Draw"][2]["keywords"] = ["Retain"]
        steps = opening_steps()[:1] + [{"stepId": 2, "kind": "play_card", "player": 1,
                                        "card": 0, "entry": "PHANTOM_BLADES", "checkpointSeq": 9}]
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
        self.assertEqual(frames[3]["outcome"], "victory")
        for seq, values in ((1, [4, 9]), (2, [6, 11]), (3, [3, 8])):
            self.assertEqual(frames[seq]["players"]["1"]["orb_queue"]["orbs"], [["LIGHTNING_ORB", *values]] * 3)

    def test_infused_core_is_owner_and_lightning_specific(self):
        snap = make_snapshot(players=[{"character": "DEFECT", "relics": ["INFUSED_CORE"],
                                       "orb_capacity": 4, "draw": ["COLD_SNAP"]},
                                      {"character": "DEFECT", "relics": ["CRACKED_CORE"], "draw": ["STRIKE_DEFECT"]}])
        steps = [{"stepId": 1, "kind": "begin"},
                 {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "COLD_SNAP", "target": 2}]
        players = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))[2]["players"]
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
        initial = protocol_restore.initial(snapshot, {"is_weak": False})
        ench = [c.get("enchantment", {}).get("modelEntry") for c in initial["players"][0]["draw"]]
        self.assertIn("CLONE", ench)
        self.assertIn("NIMBLE", ench)
        request = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial,
                   "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8}]}
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        self.assertEqual(len(response["frames"]), 1)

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
            self.assertEqual(replay_compare.states(response)[8]["creatures"]["1"]["current_hp"], hp)
        run["current_map_coord"] = {"col": 2, "row": 1}
        piles = snapshot["combat_state"]["players"][0]["piles"]
        piles["Hand"], piles["Draw"] = piles["Draw"], []
        before = event(1, "action_before_execute", {"action": {"owner_id": "1", "combat_card_index": 0,
                       "card_model_id": "CARD.DEFEND_SILENT", "target_id": None}}, compact_snapshot(snapshot))
        request = protocol_restore.step_request(before, run)
        self.assertEqual(request["state"]["players"][0]["relics"][0]["counter"], 1)

    def test_fur_coat_unset_is_not_missing_or_corrupt(self):
        snapshot = make_snapshot(players=[{"relics": ["FUR_COAT"]}])
        run = snapshot["run_state"]
        relic = run["players"][0]["relics"][0]
        relic["display_amount"] = 1
        saved = relic["saved_properties"] = {"bools": {"FurCoatCoordsSet": False}}
        self.assertEqual(protocol_restore.initial(snapshot)["players"][0]["relics"][0]["counter"], 0)
        del saved["bools"]["FurCoatCoordsSet"]
        with self.assertRaisesRegex(ValueError, "FUR_COAT"):
            protocol_restore.initial(snapshot)
        saved["bools"]["FurCoatCoordsSet"] = True
        saved["intArrays"] = {"FurCoatCoordCols": [2], "FurCoatCoordRows": [1]}
        run.pop("current_map_coord", None)
        with self.assertRaisesRegex(ValueError, "FUR_COAT"):
            protocol_restore.initial(snapshot)
        run["current_map_coord"] = {"col": 2, "row": 1}
        for rows in ([], [True], [1, None]):
            saved["intArrays"]["FurCoatCoordRows"] = rows
            with self.assertRaisesRegex(ValueError, "FUR_COAT"):
                protocol_restore.initial(snapshot)

    def test_before_combat_uses_saved_charges_and_empty_potion_slots(self):
        snapshot = make_snapshot(players=[{"relics": ["TEA_OF_DISCOURTESY", "DELICATE_FROND"],
                                           "potions": ["FIRE_POTION", None], "draw": ["DEFEND_SILENT"]}])
        snapshot["run_state"]["players"][0]["relics"][0]["saved_properties"] = {"ints": {"CombatsLeft": 1}}
        response = self.call_worker(request_from_snapshot(snapshot, opening_steps()[:1]))
        self.assertNotIn("error", response)
        opened = replay_compare.states(response)[8]["players"]["1"]
        self.assertEqual([c[1] for c in opened["piles"]["Hand"]].count("DAZED"), 2)
        self.assertEqual(opened["potions"][0], "FIRE_POTION")
        self.assertIsNotNone(opened["potions"][1])

    def test_room_entry_before_first_draw_uses_live_gold_hooks(self):
        snap = make_snapshot(players=[{"draw": ["DEFEND_SILENT"],
                                       "relics": ["MAW_BANK", "BOWLER_HAT", "DRAGON_FRUIT", "PLANISPHERE"]},
                                      {"draw": ["STRIKE_SILENT"], "relics": ["MAW_BANK", "ECTOPLASM"]}])
        run = snap["run_state"]
        run["current_map_point_type"] = "Unknown"
        for nested, expected in ((False, (114, 66, 71)), (True, (99, 60, 70))):
            if nested:
                run["room_stack"].insert(0, {"room_type": "Event"})
            frame = replay_compare.states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
            hero = frame["creatures"]["0"]
            self.assertEqual((frame["players"]["1"]["gold"], hero["current_hp"], hero["max_hp"]), expected)
            self.assertEqual(frame["players"]["2"]["gold"], 99)

    def test_bank_stops_after_purchase_or_melt(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["MAW_BANK"]}])
        bank, = snap["run_state"]["players"][0]["relics"]
        for bought in (True, False):
            bank.update(is_used_up=bought, is_melted=not bought, is_wax=not bought,
                        saved_properties={"bools": {"HasItemBeenBought": bought}})
            player = replay_compare.states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]["players"]["1"]
            self.assertEqual((player["gold"], player["relics"][0]["status"]), (99, "Disabled"))
        bank["is_used_up"] = True
        with self.assertRaisesRegex(ValueError, "MAW_BANK"):
            protocol_restore.initial(snap)

    def _opening_win(self, snap):
        snap["combat_state"]["creatures"][-1]["current_hp"] = 3
        result = replay_compare.states(self.call_worker(request_from_snapshot(snap, opening_steps()[:1])))[8]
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

    def test_melted_wax_listener_can_still_reset_its_status_on_that_victory(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"],
                                       "relics": ["TOY_BOX", "PENDULUM", "MERCURY_HOURGLASS"]}])
        box, clock, _ = snap["run_state"]["players"][0]["relics"]
        box.update(saved_properties={"ints": {"CombatsSeen": 2}})
        clock.update(is_wax=True, saved_properties={"ints": {"TurnsSeen": 1}})
        melted = self._opening_win(snap)["players"]["1"]["relics"][1]
        self.assertEqual((melted["is_melted"], melted["status"]), (True, "Normal"))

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
        # Nine previously saved additions plus the returned card: one heal, HUD wraps to zero.
        self.assertEqual(owner["relics"][1]["display_amount"], 0)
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
                protocol_restore.initial(snap)

    def test_pending_loss_never_settles_victory_relics(self):
        snap = make_snapshot(players=[{"hp": 1, "draw": ["VOID_FORM", "BURN"],
                                       "card_over": {"BURN": {"keywords": ["Unplayable"]}},
                                       "relics": ["WHISPERING_EARRING", "FISHING_ROD", "WONGOS_MYSTERY_TICKET", "TOY_BOX"]}])
        snap["run_state"]["players"][0]["relics"][2]["display_amount"] = 5
        steps = [{"stepId": 1, "kind": "begin", "checkpointSeq": 3, "afterTurnSeq": 4}]
        frames = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        state = replay_compare.states(self.call_worker(request))[8]["players"]["1"]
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
        relics = protocol_restore.initial(snap)["players"][0]["relics"]
        keys = ("counter", "jossPaperEtherealCount", "pocketwatchPlayedLastTurn",
                "treasureRoomsEntered", "attackToDoubleCardId")
        self.assertEqual([r[k] for k, r in zip(keys, relics)], [8, 2, 4, 2, 19])
        nib["custom_fields"]["attackToDouble"]["instance_id"] = 999
        with self.assertRaisesRegex(ValueError, "PEN_NIB"):
            protocol_restore.initial(snap)


if __name__ == "__main__":
    unittest.main()
