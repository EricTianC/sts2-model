"""Offline mutations of headless envelopes; no Oracle process or replay worker."""

from __future__ import annotations

import hashlib
import json
import tempfile
import unittest
from copy import deepcopy
from pathlib import Path

from tools.Sts2Replay import oracle_audit, recording


_SPEC = {"mode": "constructed_combat", "character": "IRONCLAD", "seed": "AUDIT", "ascension": 0,
         "act1": "OVERGROWTH", "encounter": "SHRINKER_BEETLE_WEAK", "hp": 47, "max_hp": 60, "gold": 17,
         "deck": ["STRIKE_IRONCLAD", {"entry": "BASH", "upgraded": True}], "draw_order": ["BASH"],
         "relics": ["PANDORAS_BOX"], "potions": ["FORTIFIER"]}
_RNG = {"counter": 0, "s0": "1", "s1": "2", "s2": "3", "s3": "4"}
_KEY = {"player_net_id": "1", "choice_id": 0}


def _trace(*, natural=False, automatic=False) -> list[dict]:
    patch = "observer-FromChooseACardScreen-4-Postfix_ObserveSelection"
    target = "MegaCrit.Sts2.Core.Commands.CardSelectCmd::FromChooseACardScreen"
    ledger = {"hash": hashlib.sha256(f"{patch}|{target}|postfix|Instrumentation\n".encode()).hexdigest(),
              "total": 1, "behaviour_count": 0,
              "entries": [{"id": patch, "target": target, "kind": "postfix", "category": "Instrumentation"}],
              "by_category": dict(Plumbing=0, Scheduling=0, Instrumentation=1, Fidelity=0, Behaviour=0)}
    meta = {"oracle_kind": "headless_native_sts2_dll", "disk_il_patched": False, "real_godot_sharp_loaded": True,
            "test_mode_is_on": True, "network_attempts": 0, "off_thread_continuations": 0,
            "deferred_calls_dropped": 0, "post_boot_native_godot_calls": {}, "failed_harmony_patches": [],
            "runtime": {"game_version": "v0.115.0", "game_commit": "5b7e59a8", "assembly_mvid": "native-id",
                        "assembly_sha256": "a" * 64}, "patch_ledger": ledger, "applied_harmony_patches": [patch],
            "schema_health": {"ok": True, "failed_hooks": [], "missing_members": [], "missing_types": []}}
    cards = [{"entry": "BASH", "is_upgraded": True, "instance_id": 2},
             {"entry": "CLEAVE", "is_upgraded": False, "instance_id": 3}]
    p = {"net_id": "1", "character_id": "CHARACTER.IRONCLAD", "current_hp": 47, "max_hp": 60, "gold": 17,
         "master_deck": cards, "relics": [{"entry": "BURNING_BLOOD", "instance_id": 1}],
         "potion_slots": [{"has_potion": True, "entry": "FORTIFIER", "instance_id": 4}],
         "player_rng_set": {key: _RNG for key in ("Rewards", "Shops", "Transformations", "NonCombatGeneration")}}
    streams = ("UpFront", "Shuffle", "UnknownMapPoint", "CombatCardGeneration", "CombatPotionGeneration",
               "CombatCardSelection", "CombatEnergyCosts", "CombatTargets", "MonsterAi", "Niche", "CombatOrbs",
               "TreasureRoomRelics")
    run = {"game_mode": "Standard", "ascension_level": 0, "act_id": "ACT.OVERGROWTH", "players": [p],
           "run_rng_set": {"string_seed": "AUDIT", "rngs": {key: _RNG for key in streams}}}
    piles = {"Draw": [{**c, "deck_version_id": c["instance_id"], "instance_id": i + 5,
                       "combat_card_index": i, "owner_net_id": "1"} for i, c in enumerate(cards)],
             "Hand": [], "Exhaust": [], "Discard": [], "Play": []}
    combat = {"encounter_id": "ENCOUNTER.SHRINKER_BEETLE_WEAK", "next_combat_card_index": 2,
              "players": [{"player_net_id": "1", "character_id": p["character_id"], "piles": piles,
                           "creature_combat_id": 0}],
              "creatures": [{"combat_id": 0, "is_monster": False, "player_net_id": "1"},
                            {"combat_id": 1, "is_monster": True, "monster": {"rng": _RNG}}]}
    sync = {"reward_ids": [0], "pending_choices": [], "choice_ids": []}
    snapshot = {"run_state": run, "synchronizer_ids": sync, "is_combat_in_progress": False}
    rows = []
    step = 0

    def emit(kind, **extra):
        rows.append({"seq": len(rows) + 1, "schema": "sts2_ideal.recorder.v2", "session_id": "headless_ironclad_AUDIT",
                     "combat_index": int("combat_state" in snapshot), "combat_step_idx": step,
                     "event_kind": kind, "state_snapshot": deepcopy(snapshot), **extra})

    emit("run_started", version_metadata=meta)
    sync["choice_ids"] = [1]
    emit("player_choice_reserved", payload=dict(_KEY))
    if not automatic:
        emit("player_choice_received", payload={**_KEY, "choice_type": "Index", "indexes": [0]},
             oracle_audit={"min": 1, "max": 1, "options": 3, "selected": [0], "source": "FromSimpleGrid"})
    setup = {"version": 2, "mode": "natural_run" if natural else "constructed_combat", "rewards_complete": True,
             "automatic_choices": [dict(_KEY)] if automatic else []}
    if not natural:
        setup.update(deck=[{"entry": "STRIKE_IRONCLAD", "upgraded": False}, {"entry": "BASH", "upgraded": True}],
                     draw_order=[{"entry": "BASH", "upgraded": True}], starting_relics=["BURNING_BLOOD"],
                     relics=["PANDORAS_BOX"], potions=["FORTIFIER"], hp=47, max_hp=60, gold=17)
    snapshot["combat_state"] = combat
    combat.update(is_starting=True, is_in_progress=False)
    run["run_state_mode"] = "full"
    emit("combat_setup", payload={"encounter_id": combat["encounter_id"], "encounter_rng": _RNG}, oracle_audit=setup)
    combat.update(is_starting=False, is_in_progress=True)
    snapshot["is_combat_in_progress"] = True
    emit("combat_began")
    step = 1
    piles["Hand"].append(piles["Draw"].pop(0))
    emit("combat_history_entry", payload={"combat_step_idx": 1, "history_entry": {"history_index": 0}})
    emit("turn_started")
    combat["is_in_progress"] = snapshot["is_combat_in_progress"] = False
    p["current_hp"] = 0
    health = dict(healthy=True, network_attempts=0, off_thread_continuations=0, deferred_calls_dropped=0,
                  game_errors_logged=0, unobserved_task_exceptions=0, native_godot_calls={})
    emit("combat_ended", oracle_audit={"version": 2, "healthy": True, "health": health, "automatic_choices": []})
    return rows


def _audit(rows, spec=_SPEC):
    trace = oracle_audit.TraceAudit(spec)
    for row in rows:
        trace.observe(row)
    return trace.finish()


class OracleAuditTests(unittest.TestCase):
    def test_mad_science_rider_must_survive_deck_copy_and_draw_order(self):
        rows = _trace()
        setup = rows[3]
        card = {"entry": "MAD_SCIENCE", "upgraded": True, "tinker_time_rider": "WISDOM"}
        spec = {**_SPEC, "deck": ["STRIKE_IRONCLAD", card], "draw_order": [card]}
        for key in ("deck", "draw_order"):
            setup["oracle_audit"][key][-1] = {**card, "tinker_time_type": "Skill"}
        snap = setup["state_snapshot"]
        master = snap["run_state"]["players"][0]["master_deck"][0]
        draw = snap["combat_state"]["players"][0]["piles"]["Draw"][0]
        for instance in (master, draw):
            instance.update(entry="MAD_SCIENCE", type="Skill",
                            custom_fields={"tinkerTimeType": "Skill", "tinkerTimeRider": "Wisdom"})
        self.assertTrue(_audit(rows, spec)["trusted"])
        draw["custom_fields"]["tinkerTimeRider"] = "Chaos"
        issues = _audit(rows, spec)["issues"]
        self.assertIn("recording:tinker_time_rider", issues)
        self.assertIn("scenario:draw_order", issues)

    def test_unconfigured_science_is_not_a_missing_setup(self):
        rows = _trace()
        setup = rows[3]
        bare = {"entry": "MAD_SCIENCE", "upgraded": True}
        spec = {**_SPEC, "deck": ["STRIKE_IRONCLAD", bare], "draw_order": [bare]}
        for key in ("deck", "draw_order"):
            setup["oracle_audit"][key][-1] = bare
        snap = setup["state_snapshot"]
        for instance in (snap["run_state"]["players"][0]["master_deck"][0],
                         snap["combat_state"]["players"][0]["piles"]["Draw"][0]):
            instance.update(entry="MAD_SCIENCE", type="None",
                            custom_fields={"tinkerTimeType": "None", "tinkerTimeRider": "None"})
        result = _audit(rows, spec)
        self.assertFalse(result["trusted"])
        self.assertEqual(result["scenario"], "INVALID")
        self.assertCountEqual(result["issues"], ["recording:tinker_time_rider", "scenario:deck", "scenario:draw_order"])

    def test_pre_pickup_deck_not_post_transform_deck(self):
        rows = _trace()
        self.assertTrue(_audit(rows)["trusted"])
        for change in ({"deck": ["CLEAVE", "BASH"]}, {"deck": ["STRIKE_IRONCLAD", "BASH"]},
                       {"draw_order": [{"entry": "BASH", "upgraded": False}]}, {"hp": 48}, {"gold": 19},
                       {"keep_starting_relics": False}, {"relics": []}, {"potions": []}, {"seed": "OTHER"},
                       {"character": "SILENT"}, {"encounter": "OTHER"}, {"ascension": 1}, {"act1": "UNDERDOCKS"}):
            with self.subTest(change=change):
                result = _audit(rows, {**_SPEC, **change})
                self.assertEqual(result["scenario"], "INVALID")
                self.assertFalse(result["trusted"])
        self.assertEqual(_audit(rows, None)["scenario"], "UNKNOWN")

    def test_missing_reward_and_missing_evidence_are_distinct(self):
        rows = _trace()
        evidence = rows[3]["oracle_audit"]
        evidence["rewards_complete"] = False
        self.assertEqual(_audit(rows)["oracle"], "INVALID")
        del evidence["rewards_complete"]
        self.assertEqual(_audit(rows)["oracle"], "UNKNOWN")
        evidence["rewards_complete"] = True
        del evidence["deck"]
        self.assertEqual(_audit(rows)["scenario"], "UNKNOWN")

    def test_required_skip_and_duplicate_reply(self):
        for answer in ([-1], [3], [0, 0]):
            rows = _trace()
            rows[2]["payload"]["indexes"] = answer
            self.assertEqual(_audit(rows)["oracle"], "INVALID")
        rows = _trace()
        rows.insert(3, deepcopy(rows[2]))
        for i, row in enumerate(rows, 1):
            row["seq"] = i
        self.assertIn("oracle:duplicate_reply", _audit(rows)["issues"])

    def test_choice_indices_are_not_option_offsets(self):
        rows = _trace()
        reply = rows[2]
        reply["payload"] = {**_KEY, "choice_type": "DeckCard", "deck_cards": [{"DeckIndex": 1, "card_instance_id": 3}]}
        reply["oracle_audit"]["options"] = 1
        reply["oracle_audit"]["source"] = "FromDeckGeneric"
        self.assertTrue(_audit(rows)["trusted"])
        reply["payload"]["deck_cards"] = []
        reply["oracle_audit"]["selected"] = []
        self.assertEqual(_audit(rows)["oracle"], "INVALID")
        reply["oracle_audit"]["min"] = 0
        self.assertTrue(_audit(rows)["trusted"])
        del reply["oracle_audit"]
        self.assertEqual(_audit(rows)["oracle"], "UNKNOWN")

    def test_grid_selection_is_not_a_scalar_or_a_candidate_pile(self):
        for source in ("FromSimpleGrid", "FromSimpleGridForRewards"):
            for indices in ([], [0], [2, 0]):
                rows = _trace()
                reply = rows[2]
                reply["oracle_audit"].update(source=source, min=0, max=3, selected=indices)
                reply["payload"]["indexes"] = indices
                self.assertTrue(_audit(rows)["trusted"], (source, indices))
                for bad in ([-1], [3], [1, 1], [True], indices[:1] if len(indices) > 1 else [2]):
                    reply["payload"]["indexes"] = bad
                    self.assertEqual(_audit(rows)["oracle"], "INVALID", (indices, bad))
                reply["payload"].update(choice_type="CombatCard", combat_cards=[])
                self.assertEqual(_audit(rows)["oracle"], "INVALID")

    def test_native_reward_cannot_bypass_bounds_and_only_optional_offer_uses_negative_one(self):
        rows = _trace()
        reply = rows[2]
        reply["oracle_audit"] = {"native": True}
        self.assertEqual(_audit(rows)["oracle"], "UNKNOWN")
        reply["oracle_audit"] = dict(source="CardReward", min=0, max=1, options=2, selected=[])
        reply["payload"]["indexes"] = []
        self.assertTrue(_audit(rows)["trusted"])
        reply["payload"]["indexes"] = [-1]
        self.assertEqual(_audit(rows)["oracle"], "INVALID")
        reply["oracle_audit"]["source"] = "FromChooseACardScreen"
        self.assertTrue(_audit(rows)["trusted"])
        reply["oracle_audit"]["min"] = 1
        self.assertEqual(_audit(rows)["oracle"], "INVALID")

    def test_mandatory_draft_reward_requires_exactly_one_offered_position(self):
        rows = _trace()
        reply = rows[2]
        for selected in ([2], [], [-1], [3], [0, 2]):
            reply["oracle_audit"] = dict(source="CardReward", min=1, max=1, options=3, selected=selected)
            reply["payload"]["indexes"] = selected
            self.assertEqual(_audit(rows)["trusted"], selected == [2], selected)
        reply["oracle_audit"]["max"] = 2
        self.assertEqual(_audit(rows)["oracle"], "INVALID")

    def test_scroll_boxes_syncs_the_selected_bundle_not_the_first_card(self):
        rows = _trace()
        reply = rows[2]
        reply["oracle_audit"] = dict(source="FromChooseABundleScreen", min=1, max=1, options=2, selected=[1])
        reply["payload"]["indexes"] = [1]
        self.assertTrue(_audit(rows)["trusted"])
        for selected, synced in (([1], [0]), ([], [-1]), ([2], [2]), ([0, 1], [0, 1])):
            reply["oracle_audit"]["selected"] = selected
            reply["payload"]["indexes"] = synced
            self.assertEqual(_audit(rows)["oracle"], "INVALID")

    def test_terminal_counters_and_patch_integrity_override_claimed_health(self):
        for field in ("game_errors_logged", "unobserved_task_exceptions", "network_attempts",
                      "off_thread_continuations", "deferred_calls_dropped"):
            rows = _trace()
            counters = rows[-1]["oracle_audit"]["health"]
            counters[field] = 1
            self.assertEqual(_audit(rows)["oracle"], "INVALID", field)
            del counters[field]
            self.assertEqual(_audit(rows)["oracle"], "UNKNOWN", field)
        rows = _trace()
        calls = rows[-1]["oracle_audit"]["health"]["native_godot_calls"]
        calls["godotsharp_string_new_with_utf16_chars"] = 7
        self.assertFalse(_audit(rows)["trusted"])
        calls["godotsharp_string_name_new_from_string"] = 7
        self.assertTrue(_audit(rows)["trusted"])
        calls["godotsharp_randf"] = 1
        self.assertFalse(_audit(rows)["trusted"])
        rows = _trace()
        rows[0]["version_metadata"]["patch_ledger"]["entries"][0]["target"] = "unlisted-method"
        self.assertEqual(_audit(rows)["oracle"], "INVALID")
        rows = _trace()
        rows[-1]["oracle_audit"] = dict(version=1, healthy=True, automatic_choices=[])
        self.assertEqual(_audit(rows)["oracle"], "UNKNOWN")

    def test_automatic_requires_matching_native_evidence(self):
        spec = {"mode": "natural_run", "character": "IRONCLAD", "seed": "AUDIT"}
        rows = _trace(natural=True, automatic=True)
        self.assertTrue(_audit(rows, spec)["trusted"])
        rows[2]["oracle_audit"]["automatic_choices"][0]["choice_id"] = 1
        self.assertEqual(_audit(rows, spec)["oracle"], "INVALID")
        del rows[2]["oracle_audit"], rows[-1]["oracle_audit"]
        for cursor, reason in ((0, "unresolved_choice"), (1, "unresolved_reward_choice")):
            rows[1]["state_snapshot"]["synchronizer_ids"]["reward_ids"] = [cursor]
            result = _audit(rows, spec)
            self.assertEqual(result["oracle"], "UNKNOWN")
            self.assertIn("oracle:" + reason, result["issues"])
            self.assertFalse(result["trusted"])

    def test_native_health_cannot_be_overridden_by_terminal_success(self):
        rows = _trace()
        rows[0]["version_metadata"]["patch_ledger"]["behaviour_count"] = 1
        self.assertEqual(_audit(rows)["oracle"], "INVALID")
        rows = _trace()
        rows[-1]["oracle_audit"]["healthy"] = False
        self.assertEqual(_audit(rows)["oracle"], "INVALID")

    @staticmethod
    def _opening_win():
        rows = _trace()
        rows[-2]["event_kind"] = "combat_won"
        for row in rows[-4:]:
            snap = row["state_snapshot"]
            cs = snap["combat_state"]
            active = row["event_kind"] in ("combat_began", "combat_history_entry")
            cs.update(round_number=1, current_side="Player", is_in_progress=active,
                      is_ending=row["event_kind"] == "combat_history_entry")
            cs["players"][0]["phase"] = "AutoPrePlay" if cs["is_ending"] else "None"
            snap["is_combat_in_progress"] = active
            snap["run_state"]["players"][0]["current_hp"] = 47
            if row["event_kind"] != "combat_began":
                cs["creatures"] = cs["creatures"][:1]
        return rows

    def test_ui_unlock_evidence_cannot_certify_a_campaign_spec(self):
        rows = _trace(natural=True)
        rows[0]["oracle_audit"] = {"ui_unlock_state": True, "wongo_points": 64}
        report = _audit(rows, {"mode": "natural_run", "character": "IRONCLAD", "seed": "AUDIT"})
        self.assertFalse(report["trusted"])
        self.assertIn("scenario:ui_unlock_state_outside_scenario_spec", report["issues"])

    def test_move_finishing_before_combat_began_is_not_play(self):
        rows = self._opening_win()
        move = deepcopy(rows[3])
        move.pop("oracle_audit")
        action = dict(action_class="MoveToMapCoordAction", action_type="NonCombat", state="Finished")
        move.update(event_kind="action_after_execute", payload={"action": action})
        rows.insert(4, move)
        for seq, row in enumerate(rows, 1):
            row["seq"] = seq
        self.assertTrue(_audit(rows)["trusted"])
        action.update(action_class="PlayCardAction", action_type="CombatPlayPhaseOnly")
        self.assertIn("recording:missing_turn_started", _audit(rows)["issues"])

    def test_opening_victory_without_play_phase(self):
        rows = self._opening_win()
        self.assertTrue(_audit(rows)["trusted"])
        rows[-1]["oracle_audit"]["healthy"] = False
        self.assertIn("oracle:healthy", _audit(rows)["issues"])
        self.assertFalse(_audit(rows)["trusted"])

    def test_win_does_not_replace_missing_turn_evidence(self):
        for change in ({"is_ending": False}, {"current_side": "Enemy"}, {"round_number": 2}):
            with self.subTest(change=change):
                rows = self._opening_win()
                rows[-3]["state_snapshot"]["combat_state"].update(change)
                self.assertIn("recording:missing_turn_started", _audit(rows)["issues"])

    def test_missing_turn_after_play_is_not_an_opening_win(self):
        rows = self._opening_win()
        rows[-3]["state_snapshot"]["combat_state"]["players"][0]["phase"] = "Play"
        self.assertIn("recording:missing_turn_started", _audit(rows)["issues"])

    def test_checkpoint_identity_rng_and_terminal_invariants(self):
        rows = _trace()
        first_turn = rows[-2]["state_snapshot"]
        del first_turn["run_state"]["run_rng_set"]["rngs"]["Shuffle"]
        piles = first_turn["combat_state"]["players"][0]["piles"]
        piles["Hand"][0]["instance_id"] = piles["Draw"][0]["instance_id"]
        rows[-1]["state_snapshot"]["run_state"]["players"][0]["current_hp"] = 1
        issues = _audit(rows)["issues"]
        for reason in ("run_rng", "card_identity", "terminal_outcome"):
            self.assertIn("recording:" + reason, issues)
        rows = _trace()
        rows[4], rows[6] = rows[6], rows[4]
        self.assertEqual(_audit(rows)["recording"], "INVALID")

    def test_terminal_inside_action_allows_only_its_own_completion(self):
        rows = _trace()
        rows[-1]["active_action_id"] = 4
        rows.append({**rows[-1], "seq": len(rows) + 1, "event_kind": "action_after_execute"})
        self.assertTrue(_audit(rows)["trusted"])
        rows[-1]["active_action_id"] = 5
        self.assertIn("recording:phase_order", _audit(rows)["issues"])

    def test_strict_stream_requires_crc_and_terminal_event(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "test.sts2rec"
            with path.open("wb") as stream:
                lines = ((json.dumps(row, separators=(",", ":")) + "\n").encode() for row in _trace())
                recording.write_v2_stream(lines, stream)
            self.assertTrue(oracle_audit.audit_trace(path, _SPEC)["trusted"])
            data = path.read_bytes()
            for damaged in (data[:-1], data[:-1] + bytes([data[-1] ^ 1]), data + b"FRM"):
                path.write_bytes(damaged)
                result = oracle_audit.audit_trace(path, _SPEC)
                self.assertFalse(result["trusted"])
                self.assertEqual(result["recording"], "INVALID")
            self.assertIn("recording:missing_combat_ended", _audit(_trace()[:-1])["issues"])


if __name__ == "__main__":
    unittest.main()
