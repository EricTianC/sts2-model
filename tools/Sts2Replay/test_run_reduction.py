"""Synthetic decision records; exercise the reducers without game files or workers."""

import json
import tempfile
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import patch

from . import differential, replay_compare, run_reduction


DISCARD = {"kind": "discard_potion", "slot": 0, "entry": "FIRE_POTION"}
ENTER = {"kind": "select_map_node", "col": 2, "row": 1, "point_type": "Unknown"}
PICK = {"kind": "choose_event_option", "index": 0}
PLAY = {"kind": "play_card", "entry": "BASH", "combat_card_index": 2, "hand_index": 0, "target_id": 1}


def view(phase, state):
    return {"phase": phase, "act": 0, "floor": 1, "combat_index": int(phase == "combat"),
            "coord": {"col": 2, "row": 1}, "terminal": None, "legal": [], "state": state}


def record(run_id, actions, observations, prediction):
    frames = []
    for i, observed in enumerate(observations):
        predicted = prediction if i == len(observations) - 1 else observed
        frames.append({"step": i, "action": actions[i - 1] if i else None, "observed": observed,
                       "predicted": predicted, "differences": list(replay_compare.differences(observed, predicted))})
    return {"schema": "sts2.run-differential.v1", "id": run_id, "status": "DIVERGED",
            "config": {"seed": "ROOT", "character": "IRONCLAD", "game_mode": "Standard", "ascension": 0},
            "actions": actions, "frames": frames, "audit": {"trusted": True, "issues": []},
            "oracle": {"game_version": "0.115.0"}, "verifier": {"executable_sha256": "a" * 64},
            "trace_path": run_id + ".sts2rec", "trace_sha256": "b" * 64,
            "first_divergence": {"step": len(frames) - 1, "category": "state", **frames[-1]["differences"][0]}}


def room(run_id, actions, *, counter=0, event="EVENT_A"):
    def state(phase, gold, rng=0):
        result = view(phase, {"player": {"gold": gold, "rng": {"Rewards": {"counter": rng}}}})
        if phase == "event":
            result["event"] = event
        return result

    observations = [state("map", 10)]
    for action in actions:
        if action == ENTER:
            observations.append(state("event", 10))
        elif action == PICK:
            observations.append(state("event", 15))
        else:
            observations.append(state("map", 10, counter))
    return record(run_id, actions, observations, state("event", 14))


def combat(run_id, *, actor="CULTIST"):
    def turn(hp):
        state = {"players": {}, "current_side": "Player", "outcome": "ongoing", "round_number": 1, "rng": {},
                 "creatures": {"1": {"model": actor, "current_hp": hp, "powers": [{"entry": "RITUAL_POWER"}]}}}
        return {**view("combat", state), "encounter": "ENCOUNTER_A"}

    return record(run_id, [ENTER, {"kind": "end_turn"}, PLAY],
                  [view("map", {}), turn(30), turn(29), turn(20)], turn(21))


class RunReductionTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name)
        self.calls = []
        self.result = room

        def replay(config, actions, out_dir, *, run_id):
            self.calls.append((run_id, actions))
            if actions and ENTER not in actions:
                return {"status": "TRUNCATED"}
            report = self.result(run_id, actions)
            (out_dir / (run_id + ".json")).write_text(json.dumps(report), encoding="utf-8")
            return report

        self.enterContext(patch.object(run_reduction, "_executors", return_value=(
            replay, lambda report, trace: report["audit"]["issues"])))

    def test_minimal_rooted_room_witness_survives_relocation_but_not_tampering(self):
        source = room("source", [DISCARD, ENTER, PICK])
        source["actions"].append({"kind": "leave_room"})  # not part of the first failing prefix
        witness = run_reduction.reduce(source, self.out)
        self.assertEqual(witness["actions"], [ENTER, PICK])
        self.assertEqual(witness["first_divergence"]["step"], 2)
        self.assertTrue(witness["reduction"]["one_minimal"])
        self.assertEqual(witness["isolation"]["status"], "UNSUPPORTED")
        self.assertEqual(witness["isolation"]["rooted_boundary_step"], 1)
        self.assertEqual([a for _, a in self.calls[-2:]], [[ENTER, PICK]] * 2)
        self.assertNotEqual(self.calls[-1][0], self.calls[-2][0])
        portable = json.loads(json.dumps(witness))
        fresh = run_reduction.verify(portable, self.out / "moved")
        self.assertEqual(fresh["frames_sha256"], witness["frames_sha256"])
        self.assertNotEqual(fresh["certifications"], witness["certifications"])
        portable["actions"][-1]["index"] = 1
        with self.assertRaisesRegex(ValueError, "digest"):
            run_reduction.verify(portable, self.out)

    def test_reset_divergence_is_a_real_empty_prefix_not_a_truncated_run(self):
        def reset(rid, actions):
            native = {**view("map", {}), "legal": [ENTER]}
            return record(rid, actions, [native], view("map", {}))

        self.result = reset
        source = reset("reset", [])
        witness = run_reduction.reduce(source, self.out)
        self.assertEqual(witness["first_divergence"]["path"], "legal.length")
        self.assertEqual([a for _, a in self.calls], [[], []])
        with self.assertRaisesRegex(ValueError, "DIVERGED"):
            run_reduction.reduce({**source, "status": "TRUNCATED", "trace_path": None}, self.out)

    def test_reconverging_rng_shift_is_not_an_unrelated_deletion(self):
        self.result = lambda rid, actions: room(rid, actions, counter=1)
        source = self.result("source", [DISCARD, ENTER, PICK])
        # The same event, option, gold delta and final RNG are insufficient.
        self.assertEqual(run_reduction.signature(source), run_reduction.signature(room("short", [ENTER, PICK])))
        witness = run_reduction.reduce(source, self.out, budget=2)
        self.assertEqual(witness["actions"], source["actions"])
        self.assertEqual(witness["reduction"]["deletion_trials"], 2)
        self.assertFalse(witness["reduction"]["one_minimal"])

    def test_rejects_wrong_entity_untrusted_or_late_first_mismatch(self):
        source = combat("source")
        self.assertNotEqual(run_reduction.signature(source), run_reduction.signature(combat("other", actor="SLIME")))
        source["audit"]["issues"] = ["trace changed"]
        with self.assertRaisesRegex(ValueError, "untrusted"):
            run_reduction.reduce(source, self.out)
        source["frames"][1]["differences"] = [{"path": "legal.length", "observed": 0, "predicted": 1}]
        with self.assertRaisesRegex(ValueError, "first difference"):
            run_reduction.signature(source)
        self.assertFalse(self.calls)

    def test_second_execution_must_reproduce_same_branch_and_complete_prefix(self):
        source = room("source", [ENTER, PICK])
        for status in ("TRUNCATED", "UNSUPPORTED", "ORACLE_ERROR", "UNTRUSTED", "MATCH", "DIVERGED"):
            with self.subTest(status=status):
                self.calls.clear()

                def unstable(rid, actions):
                    if len(self.calls) == 1:
                        return room(rid, actions)
                    return {**room(rid, actions, event="EVENT_B"), "status": status}

                self.result = unstable
                with self.assertRaisesRegex(ValueError, "returned|first mismatch changed"):
                    run_reduction.reduce(source, self.out, budget=0)
                self.assertEqual(len(self.calls), 2)

    def test_combat_keeps_dually_executed_commands_and_rejects_earlier_isolated_failure(self):
        source = combat("source")
        self.result = lambda rid, actions: combat(rid)
        checkpoints = {frame["step"]: {"label": "action", "observed": frame["observed"]["state"]}
                       for frame in source["frames"][1:]}
        steps = [{"stepId": seq, "observe": True, "kind": kind}
                 for seq, kind in enumerate(("begin", "end_turn", "play_card"), 1)]
        request = {"mode": "combat", "steps": steps}
        output = {"frames": [{"seq": f["step"], "state": f["predicted"]["state"]} for f in source["frames"][1:]]}

        def context(path):
            return {"version_metadata": {}, "inputs": [], "rng_audit": [], "checkpoints": checkpoints,
                    "checkpoint_issues": [], "complete": False}

        def worker(req):
            # Even a shorter request that still matches the frozen final field
            # isn't evidence that both executors saw that command sequence.
            return output

        self.enterContext(patch.object(differential.combat_steps, "context", context))
        self.enterContext(patch.object(differential.combat_steps, "extract", return_value=request))
        self.enterContext(patch.object(differential.replay_worker, "driver", lambda: nullcontext(worker)))
        isolated = run_reduction.reduce(source, self.out, budget=0)["isolation"]
        self.assertEqual(isolated["status"], "ISOLATED")
        case = isolated["case"]
        self.assertEqual(case["request"]["steps"], steps)
        self.assertTrue(differential.verify_witness(case, worker)["reproduced"])
        final = output["frames"].pop()
        missing = run_reduction.reduce(source, self.out, budget=0)["isolation"]
        self.assertEqual(missing["status"], "UNSUPPORTED")
        self.assertIn("incomplete standalone", missing["reason"])
        output["frames"].append(final)
        output["frames"][0]["state"] = {**output["frames"][0]["state"], "round_number": 2}
        unsupported = run_reduction.reduce(source, self.out, budget=0)["isolation"]
        self.assertEqual(unsupported["status"], "UNSUPPORTED")
        self.assertIn("earlier divergence", unsupported["reason"])
