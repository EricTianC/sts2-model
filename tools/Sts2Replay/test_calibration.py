"""RecorderMod input translation and native-frame calibration contracts."""

import copy
import json
from pathlib import Path
import tempfile
import unittest

from . import calibration as cal


class CalibrationTest(unittest.TestCase):
    def test_choice_identity_order_skip_and_duplicate_rejection(self):
        pending = {"choice_id": 4, "source": "FromSimpleGrid", "min_select": 0, "max_select": 2,
                   "options": [{"option_index": 0, "deck_index": 5, "id": "CARD.A", "combat_card_index": 7},
                               {"option_index": 1, "deck_index": 2, "id": "CARD.B", "combat_card_index": 8}]}
        ui = {"choice_id": 4, "player_net_id": "1", "choice_type": "Index"}
        for values in ([], [1], [1, 0]):
            self.assertEqual(cal._answer(dict(ui, indexes=values), pending),
                             {"kind": "answer_choice", "option_indices": values})
        for values in ([-1], [1, 1], [True], [2]):
            with self.assertRaises(ValueError):
                cal._answer(dict(ui, indexes=values), pending)
        pending["source"] = "FromChooseACardScreen"
        self.assertEqual(cal._answer(dict(ui, indexes=[-1]), pending), {"kind": "answer_choice", "skip": True})
        pending["source"] = "FromDeckForUpgrade"
        answer = dict(ui, choice_type="DeckCard", deck_cards=[{"DeckIndex": 2, "card_id": "CARD.B"}])
        self.assertEqual(cal._answer(answer, pending)["option_indices"], [1])
        pending["source"] = "FromHand"
        answer = dict(ui, choice_type="CombatCard", combat_cards=[{"combat_card_index": 8}])
        self.assertEqual(cal._answer(answer, pending)["combat_card_indices"], [8])
        with self.assertRaises(cal.Unsupported):
            cal._answer(dict(answer, choice_id=5), pending)

    def test_legal_card_target_and_resume(self):
        action = {"action_class": "PlayCardAction", "owner_id": "1", "state": "WaitingForExecution",
                  "combat_card_index": 23, "card_model_id": "CARD.STRIKE_SILENT", "target_id": 2}
        row = {"event_kind": "action_before_execute", "payload": {"action": action}}
        response = {"observation": {"pending_choice": None}, "legal_actions": {"actions": [
            {"kind": "play_card", "combat_card_index": 23, "entry": "STRIKE_SILENT", "valid_targets": [1, 2]}]}}
        self.assertEqual(cal._step(row, response), {"kind": "play_card", "combat_card_index": 23, "target_id": 2})
        action["target_id"] = 3
        with self.assertRaises(cal.Unsupported):
            cal._step(row, response)
        action["state"] = "ReadyToResumeExecuting"
        self.assertIsNone(cal._step(row, response))

    def test_shared_frames_ignore_only_local_metadata_and_keep_first_mismatch(self):
        def frame(seq, actor, offset, hp):
            queue = {"next_action_id": offset + 1, "currently_running_action": None,
                     "player_queues": [{"queued_actions": [], "action_cancelling_play_card_id": None}],
                     "actions_waiting_for_resumption": []}
            action = {"instance_id": actor, "action_id": offset, "action_class": "EndPlayerTurnAction",
                      "fields": {"Id": offset}, "summary": str(actor)}
            return {"seq": seq, "combat_index": 1, "event_kind": "action_before_execute", "combat_step_idx": 0,
                    "payload": {"action": action}, "state_snapshot": {"run_state": {"hp": hp}, "action_queues": queue,
                    "synchronizer_ids": {"next_checksum_id": 0}}}

        ui = [{"seq": 1, "event_kind": "action_enqueued", "payload": {"action": {"action_class": "MoveToMapCoordAction"}}},
              frame(2, 42, 1, 5), frame(3, 42, 1, 3)]
        ui[1]["state_snapshot"].update(fnv1a_checksum_hex="00", fnv1a_checksum_u64="0")
        ui[1]["state_snapshot"]["run_state"].update(run_state_mode="full", canonical_serializable_run={})
        native = [frame(1, 7, 0, 5), frame(2, 7, 0, 3)]
        result = {"recorder_schema": "sts2_ideal.recorder.v2"}
        cal._compare(copy.deepcopy(ui), copy.deepcopy(native), result)
        self.assertEqual((result["frames_matched"], result["first_divergence"]), (2, None))
        native[1]["state_snapshot"]["run_state"]["hp"] = 2
        cal._compare(copy.deepcopy(ui), copy.deepcopy(native), result)
        self.assertEqual(result["first_divergence"]["path"], "state_snapshot.run_state.hp")
        self.assertEqual(result["first_divergence"]["ui_seq"], 3)
        native[0]["state_snapshot"]["run_state"]["hp"] = True
        cal._compare(ui, native, result)
        self.assertEqual(result["first_divergence"]["ui_seq"], 2)

    def test_multiplayer_is_unknown_and_oracle_exports_are_not_ui(self):
        row = {"seq": 1, "schema": "sts2_ideal.recorder.v2", "session_id": "ui",
               "version_metadata": {"recorder_version": "2", "runtime": {}},
               "state_snapshot": {"run_state": {"players": [{"character_id": "CHARACTER.FOOL"}] * 3}}}
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            path = folder / "recording.ndjson"
            path.write_text(json.dumps(row) + "\n")
            result = cal.calibrate(folder, self.fail)
            self.assertEqual((result["status"], result["solo_recordings_found"]), ("unknown", 0))
            row["session_id"] = "headless_session"
            path.write_text(json.dumps(row) + "\n")
            rejected = cal.calibrate(folder, self.fail)
            self.assertEqual(rejected["status"], "failed")
            self.assertIn("original RecorderMod", rejected["recordings"][0]["error"])

    def test_requested_prefix_stops_at_exact_combat_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "ui.ndjson"
            path.write_text("".join(json.dumps({"schema": "sts2_ideal.recorder.v2", "session_id": "ui", "seq": seq,
                                                "combat_index": index, "event_kind": kind}) + "\n"
                                    for seq, (kind, index) in enumerate([("combat_ended", 1), ("reward_selected", 1),
                                                                         ("combat_ended", 2)], 1)))
            self.assertEqual([r["seq"] for r in cal._rows(path, 1)], [1])
            self.assertEqual([r["seq"] for r in cal._rows(path, 2)], [1, 2, 3])
