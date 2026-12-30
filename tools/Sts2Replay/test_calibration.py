"""RecorderMod input translation and native-frame calibration contracts."""

import copy
import json
from decimal import Decimal
from pathlib import Path
import tempfile
import unittest

from . import calibration as cal
from . import ui_fidelity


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

    def test_card_reward_uses_native_set_and_reserved_alternative_index(self):
        selected = {"player_net_id": "1", "set_id": 7, "reward_index": 0, "reward": {"reward_type": "Card"}}
        choice = {"player_net_id": "1", "choice_id": 12, "choice_type": "Index", "indexes": [3]}
        action = {"kind": "claim_reward", "set_id": 7, "reward_index": 0, "card_index": 3}
        response = {"observation": {"reward_set_id": 7, "pending_choice": None,
                    "rewards": [{"reward_type": "Card", "pending": True}],
                    "state_snapshot": {"synchronizer_ids": {"choice_ids": [12]}}},
                    "legal_actions": {"actions": [dict(action, alternative="SKIP"), dict(action, card_index=2)]}}
        self.assertEqual(cal._claim(selected, response, choice), action)
        for bad in (dict(choice, choice_id=11), dict(choice, indexes=[4]), dict(choice, indexes=[True])):
            with self.assertRaises(ValueError):
                cal._claim(selected, response, bad)
        with self.assertRaises(cal.Unsupported):
            cal._claim(dict(selected, set_id=6), response, choice)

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

    @staticmethod
    def _frame(kind, **payload):
        queue = {"next_action_id": 2, "currently_running_action": None, "player_queues": [{"queued_actions": []}]}
        return {"seq": 1, "combat_index": 1, "event_kind": kind, "combat_step_idx": 0, "payload": payload,
                "state_snapshot": {"run_state": {}, "action_queues": queue, "synchronizer_ids": {"next_checksum_id": 0}}}

    @staticmethod
    def _report(ui, native):
        result = {"recorder_schema": "sts2_ideal.recorder.v2"}
        cal._compare(map(copy.deepcopy, ui), map(copy.deepcopy, native), result)
        return result

    def test_opening_save_is_input_not_generated_output(self):
        unlocks = dict(number_of_runs=81, wongo_points=64, unlocked_epochs=["A"], encounters_seen=["ENCOUNTER.B"])
        run = {"players": [{"net_id": "1", "slot_index": 0, "character_id": "CHARACTER.SILENT",
                            "extra_fields": {"WongoPoints": 0}}], "current_act_index": 0, "total_floor": 0,
               "game_mode": "Standard", "is_custom_game": False, "modifiers": [], "ascension_level": 0,
               "run_rng_set": {"string_seed": "A"}, "act_id": "ACT.HIVE",
               "canonical_serializable_run": {"players": [{"unlock_state": unlocks}], "rooms": ["generated"]}}
        row = {"event_kind": "run_initialized_new", "state_snapshot": {"run_state": run}}
        reset = cal._reset(row)
        self.assertEqual(reset["ui_unlock_state"], unlocks)
        self.assertNotIn("act1", reset)
        for change in ({"number_of_runs": False}, {"wongo_points": -1}, {"encounters_seen": ["A", "A"]}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                cal._unlocks({"canonical_serializable_run": {"players": [{"unlock_state": {**unlocks, **change}}]}})
        del run["canonical_serializable_run"]
        with self.assertRaises(cal.Unsupported):
            cal._reset(row)

    def test_unlocks_are_checked_against_native_run_started(self):
        ui = self._frame("run_started", players=[dict(number_of_runs=81, encounters_seen=["B", "A"])])
        native = copy.deepcopy(ui)
        unlocks = dict(number_of_runs=81, wongo_points=64, unlocked_epochs=[], encounters_seen=["A", "B"])
        ui["state_snapshot"]["run_state"]["canonical_serializable_run"] = {"players": [{"unlock_state": unlocks}]}
        native["oracle_audit"] = {"ui_unlock_state": True, "wongo_points": 64}
        player = native["payload"]["players"][0]
        player["encounters_seen"].reverse()
        self.assertEqual(self._report([ui], [native])["frames_matched"], 1)
        for obj, key, value in ((player, "number_of_runs", 12), (player, "encounters_seen", ["A", "C"]),
                                (native["oracle_audit"], "wongo_points", 0)):
            old, obj[key] = obj[key], value
            self.assertIn(key, self._report([ui], [native])["first_divergence"]["path"])
            obj[key] = old

    def test_map_queue_ids_and_entry_order_are_literal(self):
        move = self._frame("action_enqueued", action={"action_class": "MoveToMapCoordAction", "action_id": 1})
        entered, began = self._frame("room_entered"), self._frame("combat_began")
        ui = [move, entered, began]
        self.assertEqual(self._report(ui, ui)["frames_matched"], 3)
        self.assertEqual(self._report(ui, [move, began, entered])["first_divergence"]["path"], "event_kind")
        changed = copy.deepcopy(ui)
        changed[0]["payload"]["action"]["action_id"] = 0
        self.assertEqual(self._report(ui, changed)["first_divergence"]["path"], "payload.action.action_id")

    def test_compact_cannot_certify_full_ui_state(self):
        setup, end = self._frame("combat_setup"), self._frame("combat_won")
        end["state_snapshot"]["run_state"] = {"run_state_mode": "combat_dynamic", "players": []}
        with self.assertRaises(cal.Unsupported):
            self._report([setup, end], [setup, end])

    def test_preview_never_hides_damage_or_instance_mismatch(self):
        ui = self._frame("action_before_execute", action={"card_snapshot": {
            "dynamic_vars": {"CalculatedDamage": {"preview": 11, "base": 13}}, "instance_id": 24}})
        native = copy.deepcopy(ui)
        card = native["payload"]["action"]["card_snapshot"]
        damage = card["dynamic_vars"]["CalculatedDamage"]
        damage["preview"] = 13
        card["instance_id"] = 5
        report = self._report([ui], [native])
        self.assertEqual((report["frames_matched"], report["presentation_only_frames"]), (0, 1))
        self.assertTrue(report["first_divergence"]["path"].endswith(".preview"))
        damage["base"] = 12
        self.assertTrue(self._report([ui], [native])["first_unexplained_divergence"]["path"].endswith(".base"))
        damage["base"] = 13
        next_ui, other = copy.deepcopy(ui), copy.deepcopy(native)
        next_ui["seq"] = other["seq"] = 2
        other["payload"]["action"]["card_snapshot"]["instance_id"] = 6
        report = self._report([ui, next_ui], [native, other])
        self.assertEqual(report["first_unexplained_divergence"]["ui_seq"], 2)
        self.assertTrue(report["first_unexplained_divergence"]["path"].endswith(".instance_id"))

    def test_potion_cache_requires_all_native_values_and_identical_slot_model(self):
        vars_ = {"StrengthPower": {"base": 2, "enchanted": 2, "preview": 2}}
        slot = {"id": "POTION.STRENGTH_POTION", "slot_index": 0, "has_potion": True, "dynamic_vars": None}
        source = self._frame("combat_began")

        def compare(values, native):
            ui, worker = copy.deepcopy(source), copy.deepcopy(source)
            ui["state_snapshot"]["run_state"]["players"] = [{"potion_slots": [dict(slot, dynamic_vars=values)]}]
            worker["state_snapshot"]["run_state"]["players"] = [{"potion_slots": [native]}]
            report = {"recorder_schema": "sts2_ideal.recorder.v2", "pristine_potion_vars": {slot["id"]: vars_}}
            cal._compare(iter([ui]), iter([worker]), report)
            return report

        claim = compare(vars_, slot)
        self.assertEqual((claim["frames_matched"], claim["presentation"]["pristine_potion_cache"]["frames"]), (0, 1))
        for changed in ({"base": 3}, {"enchanted": 3}, {"preview": 3}, {"base": True}):
            values = {"StrengthPower": {**vars_["StrengthPower"], **changed}}
            self.assertEqual(compare(values, slot)["unexplained_frames"], 1)
        self.assertNotIn("pristine_potion_cache", compare(vars_, dict(slot, id="POTION.ENERGY_POTION"))["presentation"])

    def test_episodes_distinguish_order_from_loss_without_realignment(self):
        start = self._frame("turn_started")
        end = self._frame("turn_ended")
        late = dict(start, combat_step_idx=1)
        changed = self._frame("turn_started", side="Enemy")
        report = self._report([start, end, start, late, end, changed, end],
                              [end, start, start, start, end, start])
        self.assertEqual((report["frames_matched"], report["unexplained_frames"]), (2, 4))
        self.assertEqual(report["unexplained_episodes"], {
            "lengths": {"1": 2, "2": 1},
            "positions": {"same_positions": 1, "reordered_positions": 1, "same_events_different_positions": 1},
            "followed_by": {"frames_matched": 2, "missing_oracle_frames": 1},
        })
        tail = self._report([end, end], [start, start])["unexplained_episodes"]
        self.assertEqual(tail["positions"], {"different_events": 1})
        self.assertEqual(tail["followed_by"], {"end_of_trace": 1})

    def test_same_position_drift_includes_secondary_fields_not_repeated_indices(self):
        ui = self._frame("action_after_execute")
        ui["state_snapshot"]["run_state"]["players"] = [
            {"relics": ["B"], "relic_grab_bag": {"Common": ["A", "C", "D"]}}]
        native = copy.deepcopy(ui)
        player = native["state_snapshot"]["run_state"]["players"][0]
        player["relics"].clear()
        player["relic_grab_bag"]["Common"].insert(1, "B")
        report, slots = {"recorder_schema": "sts2_ideal.recorder.v2"}, []
        cal._compare(map(copy.deepcopy, [ui, dict(ui, seq=2)]),
                     map(copy.deepcopy, [native, dict(native, seq=2, combat_step_idx=1)]), report, slots.append)
        fields = ["state_snapshot.run_state.players[]." + name for name in
                  ("relic_grab_bag.Common", "relic_grab_bag.Common[]", "relics")]
        self.assertEqual(slots[0]["same_position_state_fields"], fields)
        self.assertNotIn("same_position_state_fields", slots[1])
        self.assertEqual(report["unexplained_frames"], 2)
        report["status"] = "diverged"
        totals = ui_fidelity._totals([report, dict(report, status="unsupported")])
        self.assertEqual(totals["ignoring_presentation"]["same_position_state_fields"], dict.fromkeys(fields, 1))

    def test_route_has_one_denominator_even_on_reload_and_invalid_prefix_stays_out(self):
        ui = self._frame("turn_started")
        late = dict(self._frame("turn_started"), seq=2, combat_step_idx=1)
        report = self._report([ui, late], [late])
        report.update(route=True, status="diverged", sources=[{"sha256": "a"}, {"sha256": "b"}],
                      trace={"sha256": "trace"}, ledger={"sha256": "ledger"},
                      runtime=dict(game_version="v1", game_commit="abc", assembly_sha256="app"),
                      oracle_version="one", patch_ledger_hash="patch")
        short = dict(report, route=False, status="unsupported", sources=[{"sha256": "c"}])
        summary = ui_fidelity._summary([short, report])
        self.assertEqual(summary["total"]["statuses"], {"diverged": 1, "unsupported": 1})
        self.assertEqual(summary["total"]["strict"]["frames_total"], 2)
        self.assertEqual(summary["routes"]["strict"]["missing_oracle_frames"], 1)
        self.assertEqual(summary["total"]["unexplained_episodes"]["lengths"], {"1": 1})
        self.assertEqual(summary["total"]["ignoring_presentation"]["by_ui_event"]["turn_started"]["paired"], 1)
        self.assertFalse(summary["short"]["strict"])
        with self.assertRaisesRegex(ValueError, "duplicate UI"):
            ui_fidelity._summary([report, dict(short, sources=[{"sha256": "b"}])])
        with self.assertRaisesRegex(ValueError, "different native"):
            ui_fidelity._summary([report, dict(short, status="diverged", patch_ledger_hash="other")])

    def test_fractional_preview_mixed_with_rng_and_missing_terminal_event(self):
        card = {"dynamic_vars": {"Block": {"base": 5, "preview": Decimal("3.75")}}}
        turn = self._frame("action_before_execute", action={"card_snapshot": card})
        turn["state_snapshot"]["combat_state"] = {"creatures": [{"monster": {"rng": {"counter": 12}}}]}
        after = copy.deepcopy(turn)
        after["seq"] = 2
        native = copy.deepcopy([turn, after])
        for row in native:
            row["payload"]["action"]["card_snapshot"]["dynamic_vars"]["Block"]["preview"] = 5
        native[1]["state_snapshot"]["combat_state"]["creatures"][0]["monster"]["rng"]["counter"] += 1
        native[1]["combat_step_idx"] += 1
        end = dict(self._frame("run_ended", is_victory=False), seq=3)
        report, slots = {"recorder_schema": "sts2_ideal.recorder.v2"}, []
        cal._compare(iter([turn, after, end]), iter(native), report, slots.append)
        self.assertEqual([s["bucket"] for s in slots],
                         ["presentation_only_frames", "unexplained_frames", "missing_oracle_frames"])
        self.assertEqual(report["frames_matched"], 0)
        self.assertEqual(report["presentation"]["card_preview"]["frames"], 2)
        self.assertEqual(report["unexplained_by_category"]["rng"]["frames"], 1)
        self.assertEqual(report["unexplained_by_category"]["rng_at_different_position"]["first"]["ui_seq"], 2)
        self.assertEqual(report["missing_oracle_events"], {"run_ended": 1})
        self.assertEqual(report["first_unexplained_divergence"]["path"], "combat_step_idx")

    def test_payload_shape_and_changed_action_result_are_not_state_or_strict_matches(self):
        first = self._frame("reward_resolved", success=True)
        second = copy.deepcopy(first)
        second["seq"] = 2
        native = [dict(row, payload={"reward_index": 1, "success": row["seq"] == 1}) for row in (first, second)]
        report = self._report([first, second], native)
        measured = report["ignoring_presentation"]["by_ui_event"]["reward_resolved"]
        self.assertEqual(report["frames_matched"], 0)
        self.assertEqual((measured["payload_only"], measured["payload_keys_only"]), (2, 1))
        self.assertEqual((measured["same_position_state_and_rng_equal"], measured["same_position_payload_equal"]), (2, 0))

    def test_animation_track_does_not_hide_monster_damage(self):
        setup = self._frame("combat_setup")
        fields = {"pressureBuildupIdx": 2, "steamEruptionDamage": 9}
        setup["state_snapshot"]["combat_state"] = {"creatures": [
            {"model_id": "MONSTER.WATERFALL_GIANT", "combat_id": 1, "monster": {"custom_fields": fields}}]}
        oracle = copy.deepcopy(setup)
        fields["pressureBuildupIdx"] += 1
        self.assertEqual(self._report([setup], [oracle])["presentation_only_frames"], 1)
        fields["steamEruptionDamage"] += 1
        report = self._report([setup], [oracle])
        self.assertEqual(report["presentation_only_frames"], 0)
        self.assertTrue(report["first_unexplained_divergence"]["path"].endswith(".steamEruptionDamage"))
        fields["steamEruptionDamage"] -= 1
        for frame in (setup, oracle):
            frame["state_snapshot"]["combat_state"]["creatures"][0]["model_id"] = "MONSTER.OTHER"
        self.assertEqual(self._report([setup], [oracle])["unexplained_frames"], 1)

    def test_counter_flash_requires_equal_gameplay_counter_and_valid_display(self):
        frame = self._frame("combat_history_entry", history_entry={})
        relic = {"id": "RELIC.LETTER_OPENER", "instance_id": 17, "status": "Normal", "display_amount": 3,
                 "dynamic_vars": {"Cards": {"base": 3}}, "custom_fields": {"skillsPlayedThisTurn": 8, "isActivating": True}}
        frame["state_snapshot"]["run_state"]["players"] = [{"relics": [relic]}]
        oracle = copy.deepcopy(frame)
        other = oracle["state_snapshot"]["run_state"]["players"][0]["relics"][0]
        other.update(instance_id=42, status="Active", display_amount=2)
        other["custom_fields"]["isActivating"] = False
        report = self._report([frame], [oracle])
        self.assertEqual((report["frames_matched"], report["presentation_only_frames"]), (0, 1))
        other["status"] = "Normal"
        self.assertEqual(self._report([frame], [oracle])["presentation"], {})
        other["status"] = "Active"
        other["custom_fields"]["skillsPlayedThisTurn"] = 5
        self.assertEqual(self._report([frame], [oracle])["presentation"], {})

    def test_intent_animation_does_not_mask_repeats_or_missing_fields(self):
        ui = self._frame("combat_history_entry", history_entry={"move": {"intents": [
            {"fields": {"cachedAnimationName": "attack"}, "repeats": 4}]}})
        native = copy.deepcopy(ui)
        intent = native["payload"]["history_entry"]["move"]["intents"][0]
        intent["fields"]["cachedAnimationName"] = None
        self.assertEqual(self._report([ui], [native])["presentation_only_frames"], 1)
        intent["repeats"] = 1
        self.assertTrue(self._report([ui], [native])["first_unexplained_divergence"]["path"].endswith(".repeats"))
        intent["fields"].clear()
        self.assertTrue(self._report([ui], [native])["first_unexplained_divergence"]["path"].endswith(".fields"))

    def test_attack_text_requires_native_template_and_same_actor(self):
        def frame(name):
            return self._frame("combat_history_entry", history_entry=dict(
                entry_type="CreatureAttackedEntry", actor={"combat_id": 1}, round_number=2, current_side="Enemy",
                description=f"{name} attacked", human_readable=f"Rd 2 (Enemy turn): {name} attacked."))
        ui, native = frame("海洋混混"), frame("SEAPUNK.name")
        report = self._report([ui], [native])
        self.assertEqual(report["presentation"]["localized_attack_text"]["differences"], 2)
        entry = native["payload"]["history_entry"]
        for key, value in (("actor", {"combat_id": 2}), ("human_readable", "missing")):
            old, entry[key] = entry[key], value
            self.assertEqual(self._report([ui], [native])["presentation"], {})
            entry[key] = old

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

        ui = [frame(2, 42, 1, 5), frame(3, 42, 1, 3)]
        ui[0]["state_snapshot"].update(fnv1a_checksum_hex="00", fnv1a_checksum_u64="0")
        ui[0]["state_snapshot"]["run_state"].update(run_state_mode="full", canonical_serializable_run={})
        native = [frame(1, 7, 1, 5), frame(2, 7, 1, 3)]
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
