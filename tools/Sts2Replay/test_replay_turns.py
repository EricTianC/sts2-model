"""Turn checkpoints, queue execution and reserved, paused or resumed choices."""

from __future__ import annotations

import copy
import tempfile
import unittest
from pathlib import Path

from . import combat_steps, differential, protocol, replay_compare
from .replay_fixtures import WorkerTestCase, event, make_snapshot, request_from_snapshot, write_tmp_recording


class TurnReplayTest(WorkerTestCase):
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
        states = replay_compare.states(response)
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
            request = combat_steps.extract(path, 1, combat_steps.context(path))
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        powers = replay_compare.states(response)[7]["creatures"]["0"]["powers"]
        self.assertIn({"entry": "DISINTEGRATION_POWER", "amount": 6}, powers)
        request["steps"][-1]["choices"][0]["choice"] = 8
        self.assertIn("invalid player choice", self.call_worker(request)["error"])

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
                steps, checkpoints = combat_steps.for_run(path, 1)
                self.assertEqual(list(checkpoints), [2, 5, 9] if side == "Enemy" else [2, 7])
                self.assertEqual(checkpoints[n + 3]["observed"]["outcome"], "defeat")
                states = replay_compare.states(self.call_worker(request_from_snapshot(snap, steps)))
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
        states = replay_compare.states(result)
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
            context = combat_steps.context(path)
            request = combat_steps.extract(path, 1, context)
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
            context = combat_steps.context(path)
            request = combat_steps.extract(path, 1, context)
        self.assertEqual(context["inputs"], [])
        self.assertEqual([(s["kind"], s["checkpointSeq"]) for s in request["steps"]],
                         [("begin", 3), ("advance_turn", 8)])
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        states = replay_compare.states(response)
        self.assertEqual(states[3]["players"]["1"]["piles"]["Hand"], [[1, "DAZED", 0]])
        self.assertEqual(states[8]["round_number"], 2)
        self.assertEqual(states[8]["players"]["1"]["piles"]["Exhaust"], [[1, "DAZED", 0]])

    def test_forced_setup_pick_observes_the_side_of_turn_started_that_really_ran(self):
        snap = make_snapshot(players=[{"draw": ["STRIKE_SILENT"], "relics": ["TOASTY_MITTENS"]}])
        setup = copy.deepcopy(snap)
        setup["combat_state"]["players"][0]["phase"] = "Start"
        hook = {"action": {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1"}}
        resumed = {"action": {**hook["action"], "action_id": 3}}
        for early in (True, False):
            with self.subTest(early=early), tempfile.TemporaryDirectory() as temp:
                rows = [event(1, "combat_setup", {}, setup),
                        event(2, "player_choice_reserved", {"player_net_id": "1", "choice_id": 7}, setup),
                        event(3, "action_before_execute", hook, setup),
                        event(4, "action_paused_for_player_choice", hook, setup)]
                if not early:
                    rows.append(event(5, "turn_started", {}, setup))
                n = len(rows) + 1
                rows.extend([event(n, "action_resumed_in_queue", {"resumed_action_id": 2, "new_action_id": 3}, setup),
                             event(n + 1, "action_before_execute", resumed, setup),
                             event(n + 2, "action_after_execute", resumed, snap)])
                if early:
                    rows.append(event(8, "turn_started", {}, snap))
                path = write_tmp_recording(Path(temp), rows)
                ctx = combat_steps.context(path)
                request = combat_steps.extract(path, 1, ctx)
                self.assertEqual(ctx["inputs"], [])
                states = replay_compare.states(self.call_worker(request))
                self.assertEqual(sorted(states), [8] if early else [5, 8])
                if not early:
                    self.assertEqual(states[5]["players"]["1"]["piles"]["Hand"], [[0, "STRIKE_SILENT", 0]])
                self.assertEqual(states[8]["players"]["1"]["piles"]["Exhaust"], [[0, "STRIKE_SILENT", 0]])
                self.assertIn({"entry": "STRENGTH_POWER", "amount": 1}, states[8]["creatures"]["0"]["powers"])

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
            context = combat_steps.context(path)
            request = combat_steps.extract(path, 1, context)
        self.assertEqual([i["kind"] for i in context["inputs"]], ["play_card", "end_turn"])
        self.assertEqual([(s["kind"], s["checkpointSeq"]) for s in request["steps"][-3:]],
                         [("end_turn", 8), ("resume_auto", 14), ("advance_turn", 15)])
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        states = replay_compare.states(response)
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
            req = combat_steps.extract(path, 1, combat_steps.context(path))
        self.assertEqual([(s["kind"], s.get("checkpointSeq")) for s in req["steps"]],
                         [("begin", 2), ("end_turn", 5), ("answer", 12), ("advance_turn", 13)])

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
            context = combat_steps.context(path)
            request = combat_steps.extract(path, 1, context)
            self.assertNotIn(6, context["checkpoints"])
            self.assertIn(7, context["checkpoints"])
            self.assertEqual(request["schema"], protocol.REPLAY_INPUT_SCHEMA)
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
            hook_context = combat_steps.context(hook_path)
            hook_request = combat_steps.extract(hook_path, 1, hook_context)
            self.assertIn("answer", [s["kind"] for s in hook_request["steps"]])
            self.assertTrue(any(s.get("observe") for s in hook_request["steps"]))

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
            context = combat_steps.context(path)
            combat_steps.extract(path, 1, context)
            self.assertNotIn(7, context["checkpoints"])
            self.assertIn(10, context["checkpoints"])
            self.assertIn(15, context["checkpoints"])
            self.assertIn(17, context["checkpoints"])


if __name__ == "__main__":
    unittest.main()
