"""Opening wins, forced turn ends, defeat and terminal witness boundaries."""

from __future__ import annotations

import copy
import tempfile
import unittest
from pathlib import Path

from . import combat_steps, differential, protocol_projection, replay_compare
from .replay_fixtures import WorkerTestCase, event, make_snapshot, write_tmp_recording


class TerminalReplayTest(WorkerTestCase):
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
            report, request = differential.analyze_with_worker(path, 1, self.call_worker)
        self.assertEqual(request["steps"], [{"kind": "begin", "stepId": 1, "observe": True, "checkpointSeq": 5}])
        self.assertEqual(report["inputs"], [])
        # An ordinary hand cannot cause this victory. The worker must expose the mismatch.
        self.assertEqual(report["status"], "diverged")
        self.assertEqual(report["first_divergence"]["seq"], 5)

    def test_defeat_keeps_dead_seats_and_victory_keeps_run_changes(self):
        snap = make_snapshot()
        observed = protocol_projection.observed(snap, "defeat")
        observed["creatures"]["0"]["current_hp"] = 0
        self.assertIn("0", protocol_projection.terminal(observed)["creatures"])
        observed["outcome"] = "victory"
        terminal = protocol_projection.terminal(observed)
        for key in ("gold", "master_deck", "relics", "orb_queue", "arrows", "player_rng_set"):
            other = copy.deepcopy(observed)
            other["players"]["1"][key] = None
            self.assertTrue(list(replay_compare.differences(terminal, protocol_projection.terminal(other))), key)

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
            case = differential.witness_with_worker(path, 1, self.call_worker)
        real = {"path": "creatures.0.current_hp", "observed": 60, "predicted": 59}
        self.assertEqual(case["difference"], real)
        self.assertEqual(case["observed"], protocol_projection.observed(terminal, "victory"))
        self.assertEqual(differential.verify_witness(case, self.call_worker),
                         {"seq": 5, "reproduced": True, "differences": [real]})
        case["request"]["initial"]["allies"][0]["currentHp"] = 60
        fixed = {"seq": 5, "reproduced": False, "differences": []}
        self.assertEqual(differential.verify_witness(case, self.call_worker), fixed)
        case["difference"] = {"path": "current_side", "observed": "Player", "predicted": None}
        self.assertEqual(differential.verify_witness(case, self.call_worker), fixed)
        case["observed"] = protocol_projection.terminal(case["observed"])
        self.assertEqual(differential.verify_witness(case, self.call_worker), fixed)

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
            report, request = differential.analyze_with_worker(path, 1, self.call_worker)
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
                    combat_steps.extract(path, 1, combat_steps.context(path))

    def test_opening_win_does_not_duplicate_begin_on_normal_turn(self):
        rows = self._opening_victory_events()
        rows[2]["event_kind"] = "turn_started"
        rows[2]["state_snapshot"] = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), rows)
            request, context = differential.prepare(path, 1)
            report, _ = differential.analyze_with_worker(path, 1, self.call_worker)
        self.assertEqual([s["kind"] for s in request["steps"]], ["begin"])
        self.assertEqual(context["checkpoints"][3]["observed"]["outcome"], "ongoing")
        self.assertEqual(context["checkpoints"][5]["observed"]["outcome"], "victory")
        self.assertEqual([f["seq"] for f in report["frames"]], [3])
        self.assertNotEqual(report["status"], "match")
        self.assertIn("seq 5: no automatic turn end after seq 3", report["error"])
        self.assertIn("missing checkpoint seq 5", report["checkpoint_issues"])


if __name__ == "__main__":
    unittest.main()
