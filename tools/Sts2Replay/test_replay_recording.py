"""Recorder storage, recovery, migration, compact snapshots and viewer interoperation."""

from __future__ import annotations

import copy
import gzip
import json
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from . import (
    differential, display, migrate_v1, protocol, protocol_projection, protocol_restore, recording, replay_compare, server,
)
from .replay_fixtures import (
    WorkerTestCase, card_snapshot, compact_snapshot, csharp_test_runner, encode_v2_bytes, event, make_snapshot,
    v2_record, write_tmp_recording,
)


class RecordingTest(unittest.TestCase):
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
        self.assertEqual(protocol_projection.observed(compact, "ongoing", full["run_state"]),
                         protocol_projection.observed(full, "ongoing"))
        old = copy.deepcopy(compact)
        del old["run_state"]["players"][0]["master_deck"]
        with self.assertRaisesRegex(ValueError, "master_deck"):
            protocol_projection.observed(old, "ongoing", full["run_state"])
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
        self.assertEqual(protocol_restore.step_request(before_compact, step_snapshot["run_state"]),
                         protocol_restore.step_request(before_full))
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


class CompactReplayTest(WorkerTestCase):
    def test_v2_compact_end_to_end_differential_step_and_viewer(self):
        setup_snap = make_snapshot()
        setup_snap["combat_state"]["players"][0]["energy"] = 0
        setup_snap["combat_state"]["players"][0]["turn_number"] = 0
        # Build post-draw hand matching Lean's beginCombatResumable draw order.
        init_req = {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat",
                    "initial": protocol_restore.initial(setup_snap, {"is_weak": False}),
                    "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 2}]}
        opened = self.call_worker(init_req)
        self.assertNotIn("error", opened)
        opened_state = replay_compare.states(opened)[2]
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
            report, _ = differential.analyze_with_worker(path, 1, self.call_worker)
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


if __name__ == "__main__":
    unittest.main()
