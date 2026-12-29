"""Differential report, witness, verifier identity and worker transport contracts."""

from __future__ import annotations

import copy
import hashlib
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from . import combat_steps, differential, protocol, protocol_projection, replay_compare, replay_worker
from .replay_fixtures import event, make_snapshot, write_tmp_recording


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
        context = combat_steps.context(path)
        request = combat_steps.extract(path, 1, context)
        return path, {"context": context, "request": request}

    def analyze_fixture(self, path: Path, context: dict, response: dict) -> dict:
        report, _ = differential.analyze_with_worker(path, 1, lambda _request: response)
        return report

    @staticmethod
    def frame(context: dict, seq: int, state: dict | None = None) -> dict:
        return {"seq": seq, "state": copy.deepcopy(
            state if state is not None else context["checkpoints"][seq]["observed"])}

    def test_combat_and_witness_deltas_are_type_strict(self):
        observed = protocol_projection.observed(make_snapshot(), "ongoing")
        predicted = copy.deepcopy(observed)
        predicted["players"]["1"].update(turn_number=True, stars=False, energy=3.0)
        expected = ["players.1.energy", "players.1.stars", "players.1.turn_number"]
        delta = list(replay_compare.differences(observed, predicted))
        self.assertEqual([d["path"] for d in delta], expected)
        self.assertEqual([d["field"] for d in replay_compare.step_differences(observed, predicted)], expected)
        case = {"schema": differential.WITNESS_SCHEMA, "seq": 2, "request": {}, "observed": observed,
                "difference": {"path": "players.1.turn_number", "observed": 1, "predicted": True}}
        def run(_request):
            return {"frames": [{"seq": 2, "state": predicted}]}
        self.assertTrue(differential.verify_witness(case, run)["reproduced"])
        case["difference"]["predicted"] = 1
        self.assertFalse(differential.verify_witness(case, run)["reproduced"])

    def test_dampen_keeps_only_witnessed_card_indices_after_transform(self):
        setup = make_snapshot()
        before = copy.deepcopy(setup)
        cs = before["combat_state"]
        original = cs["players"][0]["piles"]["Draw"][1]
        key = f"card:{original['instance_id']}"
        cs["creatures"][0]["powers"] = [{
            "entry": "DAMPEN_POWER", "id": "POWER.DAMPEN_POWER", "instance_id": 9, "amount": 1,
            "instance_type": "None", "skip_next_duration_tick": False, "owner_combat_id": 0,
            "applier_combat_id": 1, "target_combat_id": None,
            "internal_data": {"casters": [{"combat_id": 1}], "downgradedCardsToOldUpgradeLevels": {key: 1}}}]
        after = copy.deepcopy(before)
        replacement = after["combat_state"]["players"][0]["piles"]["Draw"][1]
        replacement.update(instance_id=2000, combat_card_index=5)
        with tempfile.TemporaryDirectory() as temp:
            def project(prior):
                rows = [event(1, "combat_setup", {"is_weak": False}, setup),
                        event(2, "combat_history_entry", {}, prior),
                        event(3, "turn_started", {}, after)]
                _, context = differential.prepare(write_tmp_recording(Path(temp), rows), 1)
                return context["checkpoints"][3]["observed"]["creatures"]["0"]["power_state"]
            self.assertEqual(project(before), [{"skip": False, "casters": [1], "levels": {"1": 1}}])
            with self.assertRaisesRegex(ValueError, "unresolved DAMPEN_POWER"):
                project(setup)
            for iid, index in ((2000, 1), (original["instance_id"], 5)):
                replacement.update(instance_id=iid, combat_card_index=index)
                with self.subTest(iid=iid, index=index), self.assertRaisesRegex(ValueError, "ambiguous DAMPEN_POWER"):
                    project(before)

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

            request = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": {}, "steps": []}
            def fake_request(_path, _combat, ctx):
                ctx["complete"] = True
                ctx["checkpoints"] = {}
                return request
            with mock.patch.object(differential, "_request", side_effect=fake_request):
                report, _ = differential.analyze_with_worker(path, 1, lambda _request: {"frames": []})
            self.assertNotEqual(report["status"], "match")
            self.assertIn("no expected checkpoints", report["error"])
            self.assertEqual(report["frames"], [])

    def test_driver_uses_prebuilt_binary_and_times_out_on_stalls(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            with mock.patch.object(replay_worker, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    with replay_worker.driver():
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
            with mock.patch.object(replay_worker, "ROOT", root):
                with replay_worker.driver() as run:
                    self.assertEqual(run({"x": 1}), {"echo": {"x": 1}})
                    large = {"text": "大" * 50_000}
                    self.assertEqual(run(large), {"echo": large})
                    self.assertEqual(run({"x": 2}), {"echo": {"x": 2}})

            self.install_worker(root, "import time\ntime.sleep(5)\n")
            with mock.patch.object(replay_worker, "ROOT", root):
                started = time.monotonic()
                with self.assertRaises(TimeoutError):
                    with replay_worker.driver(timeout_sec=0.2) as run:
                        run({"x": 1})
                self.assertLess(time.monotonic() - started, 3.0)

                started = time.monotonic()
                with self.assertRaises(TimeoutError):
                    with replay_worker.driver(timeout_sec=0.2) as run:
                        run({"blob": "x" * 2_000_000})
                self.assertLess(time.monotonic() - started, 3.0)

    def test_verifier_identity_hashes_binary_and_sources_without_caching(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            worker = root / ".lake" / "build" / "bin" / "sts2sim"
            worker.parent.mkdir(parents=True)
            with mock.patch.object(replay_worker, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    differential.verifier_identity()

            worker.write_bytes(b"worker-one")
            with mock.patch.object(replay_worker, "ROOT", root):
                first = differential.verifier_identity()
            self.assertEqual(first["executable_sha256"], hashlib.sha256(b"worker-one").hexdigest())
            protocol_path = Path(protocol.__file__).resolve()
            differential_path = Path(differential.__file__).resolve()
            self.assertEqual(first["protocol_sha256"], hashlib.sha256(protocol_path.read_bytes()).hexdigest())
            self.assertEqual(first["differential_sha256"], hashlib.sha256(differential_path.read_bytes()).hexdigest())
            self.assertEqual(first["replay_input_schema"], protocol.REPLAY_INPUT_SCHEMA)
            self.assertEqual(first["step_input_schema"], "sts2.step-input.v3")
            self.assertEqual(first["differential_schema"], "sts2.differential.v2")
            self.assertEqual(first["witness_schema"], "sts2.witness.v2")
            json.dumps(first)
            for source in ("combat_steps.py", "protocol_projection.py", "protocol_restore.py", "recording.py",
                           "replay_compare.py", "replay_step.py", "replay_worker.py", "run_projection.py", "run_replay.py"):
                expected = hashlib.sha256(differential_path.with_name(source).read_bytes()).hexdigest()
                self.assertEqual(first["processing_sha256"][source], expected)

            comparator = root / "replay_compare.py"
            with mock.patch.object(replay_worker, "ROOT", root), mock.patch.object(replay_compare, "__file__", str(comparator)):
                comparator.write_bytes(b"changed comparator")
                changed = differential.verifier_identity()
                self.assertNotEqual(first["processing_sha256"], changed["processing_sha256"])
                comparator.unlink()
                with self.assertRaisesRegex(RuntimeError, "replay_compare.py unavailable"):
                    differential.verifier_identity()

            worker.write_bytes(b"worker-two")
            with mock.patch.object(replay_worker, "ROOT", root):
                second = differential.verifier_identity()
            self.assertEqual(second["executable_sha256"], hashlib.sha256(b"worker-two").hexdigest())
            self.assertNotEqual(first["executable_sha256"], second["executable_sha256"])

            worker.unlink()
            with mock.patch.object(replay_worker, "ROOT", root):
                with self.assertRaises(RuntimeError):
                    differential.verifier_identity()


if __name__ == "__main__":
    unittest.main()
