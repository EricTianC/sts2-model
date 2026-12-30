"""Counterexamples for the four independent native evidence axes."""

import copy
import tempfile
import unittest
from pathlib import Path

from . import calibration as cal, oracle_audit, ui_alignment
from .ui_decisions import Decisions
from .ui_rules import Rules


def _row(kind, step=0, **payload):
    def streams(names):
        return {k: dict(counter=3, s0="1", s1="2", s2="3", s3="4") for k in names}

    state = {"run_state": {"run_rng_set": {"rngs": streams(oracle_audit._RUN_RNG)},
                           "players": [{"current_hp": 20, "player_rng_set": streams(oracle_audit._PLAYER_RNG)}]},
             "combat_state": {"combat_id": 4, "player_actions_disabled": False,
                              "creatures": [{"combat_id": 1, "monster": {}}]},
             "synchronizer_ids": {"next_checksum_id": 0},
             "action_queues": {"next_action_id": 3, "currently_running_action": None,
                               "player_queues": [{"queued_actions": []}]}}
    return dict(combat_index=1, event_kind=kind, payload=payload, combat_step_idx=step, state_snapshot=state)


def _history(index=0, damage=5):
    return _row("combat_history_entry", index + 1, history_entry={"history_index": index,
                "entry_type": "DamageReceivedEntry", "actor": {"combat_id": 1}, "amount": damage})


def _rows(rows):
    return (dict(copy.deepcopy(r), seq=i) for i, r in enumerate(rows, 1))


def _audit(ui, native):
    rules, episodes = Rules({}), ui_alignment.Episodes()
    runtime = {"recorder_schema": "sts2_ideal.recorder.v2"}

    def observe(slot, left, right):
        episodes.observe(slot, left, right)
        rules.observe(left, right)

    cal._compare(_rows(ui), _rows(native), runtime, observe=observe)
    episodes.close()
    return runtime, episodes.segments, *rules.finish()


class NativeRulesTest(unittest.TestCase):
    def test_queued_before_history_preserves_effects_not_runtime_or_a_changed_target(self):
        action = dict(action_class="PlayCardAction", owner_id="1", action_id=2, target_id=1, instance_id=104)
        queued = _row("action_enqueued", action=action)
        before = _row("action_before_execute", 1, action=action)
        history = _history()
        ui = [history, dict(queued, combat_step_idx=1), before]
        host = [queued, history, before]
        runtime, segments, rule, _ = _audit(ui, host)
        self.assertEqual(runtime["unexplained_frames"], 2)
        self.assertEqual([s["signal"] for s in segments], ["notification_timing"])
        self.assertEqual(rule["order"]["counts"], {"match": 2})
        self.assertEqual(rule["events"]["counts"], {"match": 3})
        host[0] = _row("action_enqueued", action=dict(action, target_id=2))
        events = _audit(ui, host)[2]["events"]
        self.assertEqual(events["first"]["different"]["path"], "payload.action.target_id")

    def test_command_crossing_turn_is_not_cleared_by_same_history_or_later_convergence(self):
        turn = _row("turn_started")
        action = _row("action_before_execute", action={"instance_id": 4, "input_kind": "use_potion"})
        ui, host = [action, turn, _history()], [turn, action, _history()]
        _, segments, rule, _ = _audit(ui, host)
        self.assertEqual(rule["events"]["counts"], {"match": 3})
        self.assertEqual(rule["order"]["counts"], {"different": 2, "match": 1})
        self.assertEqual(segments[0]["signal"], "effect_order")
        # Equal event counts are also insufficient within the same kind.
        _, _, rule, _ = _audit([_history(), _history(1, 7)], [_history(0, 7), _history(1)])
        self.assertEqual(rule["events"]["counts"], {"different": 2})

    def test_notification_cannot_cross_its_own_execution(self):
        action = dict(action_class="PlayCardAction", instance_id=4, action_id=2)
        a, b = _row("action_enqueued", action=action), _row("action_before_execute", action=action)
        rule = _audit([a, b], [b, a])[2]
        self.assertEqual(rule["events"]["first"]["different"]["path"], "action_predecessor")

    def test_rng_drift_inside_a_hit_survives_equal_turn_end_and_payloads(self):
        for monster in (False, True):
            hit = _history()
            state = hit["state_snapshot"]
            if monster:
                state["combat_state"]["creatures"][0]["monster"]["rng"] = {"counter": 0}
            else:
                state["run_state"]["run_rng_set"]["rngs"]["Shuffle"]["counter"] += 1
            _, _, rule, _ = _audit([hit, _row("turn_ended", 1)], [_history(), _row("turn_ended", 1)])
            self.assertEqual(rule["history_rng"]["counts"], {"different": 1})
            self.assertEqual(rule["boundaries"]["counts"], {"match": 1})
        incomplete = _history()
        del incomplete["state_snapshot"]["run_state"]["run_rng_set"]["rngs"]["Shuffle"]
        self.assertEqual(_audit([incomplete], [incomplete])[2]["history_rng"]["status"], "unknown")

    def test_permission_is_not_presentation_and_missing_wax_is_not_false(self):
        ui = [_row("combat_began"), _row("reward_selected", reward={"relic_id": "RELIC.A"})]
        host = copy.deepcopy(ui)
        host[0]["state_snapshot"]["combat_state"]["player_actions_disabled"] = True
        host[1]["payload"]["reward"]["is_wax"] = False
        _, _, rule, _ = _audit(ui, host)
        self.assertEqual(rule["events"]["counts"], {"match": 1, "unknown": 1})
        self.assertEqual(rule["boundaries"]["by_kind"]["combat_began"], {"different": 1})
        host[1]["payload"]["reward"]["relic_id"] = "RELIC.B"
        self.assertEqual(_audit(ui, host)[2]["events"]["status"], "different")

    def test_preview_is_separate_from_instance_bijection_across_payload_and_state(self):
        card = dict(instance_id=12, dynamic_vars={"Block": {"preview": 3, "base": 3}})
        ui = [_row("action_enqueued", action={"instance_id": 4, "card_snapshot": card}), _row("turn_ended")]
        ui[1]["state_snapshot"]["run_state"]["players"][0]["master_deck"] = [{"instance_id": 12}]
        host = copy.deepcopy(ui)
        other = host[0]["payload"]["action"]["card_snapshot"]
        other["instance_id"] = 18
        other["dynamic_vars"]["Block"]["preview"] = 5
        runtime, _, rule, _ = _audit(ui, host)
        self.assertEqual(runtime["presentation_only_frames"], 1)
        self.assertEqual(rule["events"]["status"], "match")
        self.assertIn("instance_id", rule["boundaries"]["first"]["different"]["path"])

    def test_interruption_is_neither_loss_nor_a_second_win_and_run_exit_needs_both_sides(self):
        setup = _row("combat_setup", encounter_id="ENCOUNTER.A")
        rows = [setup, _row("run_cleanup"), _row("run_initialized_from_save"),
                dict(setup, combat_index=2), dict(_row("combat_won"), combat_index=2),
                dict(_row("combat_ended"), combat_index=2), dict(_row("run_ended", is_victory=True), combat_index=2)]
        rows[1]["interrupted"] = True
        rows[1]["payload"]["interrupted"] = True
        rows[-2]["oracle_audit"] = {"version": 2, "healthy": True, "health": {"healthy": True,
            "game_errors_logged": 0, "unobserved_task_exceptions": 0, "network_attempts": 0,
            "off_thread_continuations": 0, "deferred_calls_dropped": 0, "native_godot_calls": {}}}
        desktop = copy.deepcopy(rows)
        del desktop[-2]["oracle_audit"]
        for end in (desktop, desktop[:-1]):
            result = _audit(end, rows[:-1])[3]
            self.assertEqual(result["combats"]["counts"], {"unknown": 1, "match": 1})
            self.assertEqual(result["run"]["status"], "unknown")
        self.assertEqual(_audit(desktop, rows)[3]["run"]["status"], "match")
        rows[-1]["state_snapshot"]["run_state"]["players"][0]["current_hp"] -= 1
        self.assertEqual(_audit(desktop, rows)[3]["run"]["status"], "different")
        # Missing defeat evidence must not erase an observed endpoint difference.
        loss = [desktop[0], desktop[-2]]
        loss[1]["combat_index"] = 1
        host = copy.deepcopy(loss)
        host[-1]["oracle_audit"] = rows[-2]["oracle_audit"]
        host[-1]["state_snapshot"]["run_state"]["players"][0]["current_hp"] -= 2
        rules, outcomes = _audit(loss, host)[2:]
        self.assertEqual(outcomes["combats"]["counts"], {"different": 1})
        self.assertEqual(rules["boundaries"]["findings"][0]["fields"], ["state_snapshot.run_state.players[].current_hp"])

    def test_missing_or_replaced_evidence_cannot_be_promoted(self):
        with tempfile.TemporaryDirectory() as folder:
            raw = Path(folder) / "frames.jsonl"
            raw.write_bytes(b"one")
            descriptor = ui_alignment.ui_fidelity._digest(raw)
            raw.write_bytes(b"two")
            with self.assertRaisesRegex(ValueError, "content digest"):
                ui_alignment._bound(raw, descriptor)


def _decisions(ui, host):
    d = Decisions()
    for stream in (d.desktop(_rows(ui)), d.native(_rows(host))):
        for _ in stream:
            pass
    return d.finish()


def _decision(actions, choice=None):
    row = _row("run_decision", observation=dict(in_combat=True, pending_choice=choice,
               run_progress={"terminal": None}), legal_actions={"actions": actions})
    run, battle = (row["state_snapshot"][k] for k in ("run_state", "combat_state"))
    run.update(current_act_index=0, total_floor=2)
    run["players"][0].update(max_hp=70, gold=21, potion_slots=[{"has_potion": False}])
    seat = dict(phase="Play", turn_number=1, energy=2, stars=0, piles={"Hand": []})
    battle.update(players=[seat], current_side="Player", round_number=1)
    battle["creatures"][0].update(model_id="CHARACTER.SILENT", current_hp=20, max_hp=70, block=1, powers=[])
    return row


def _resources():
    return dict(current_act_index=0, total_floor=2, current_hp=20, max_hp=70, gold=21, potion_slots=[None],
                combat=dict(phase="Play", turn_number=1, energy=2, stars=0, current_side="Player", round_number=1,
                            player_actions_disabled=False, hand=[], creatures=[dict(combat_id=1,
                                model_id="CHARACTER.SILENT", current_hp=20, max_hp=70, block=1, powers=[])]))


class NativeDecisionsTest(unittest.TestCase):
    def test_offer_before_click_not_response_after_click_and_unseen_alternative_matters(self):
        action = dict(kind="play_card", entry="STRIKE", combat_card_index=9, hand_index=2,
                      target_type="AnyEnemy", valid_targets=[1, 2])
        click = _row("action_enqueued", action=dict(instance_id=41, action_id=5, owner_id="1", input_kind="play_card",
                     card_model_id="CARD.STRIKE", combat_card_index=9, target_id=1))
        end = dict(kind="end_turn", turn_number=1)
        ui = _row("desktop_decision", domain="combat", player_net_id="1", action_id=5,
                  actions=[end, dict(action, valid_targets=[2, 1])], unknown=[], resources=_resources())
        native = [_decision([action, end]), click, _decision([end])]
        self.assertEqual(_decisions([click], native)["counts"], {"unknown": 2})
        # No snapshot on the optional witness; it must neither add a strict
        # comparison slot nor be issued as a second command by short replay.
        detached = dict(ui)
        del detached["state_snapshot"]
        runtime = _audit([click, detached], [click])[0]
        self.assertEqual(runtime["frames_matched"], 1)
        self.assertEqual(runtime["ui_only_events"], {"desktop_decision": 1})
        self.assertIsNone(cal._step(detached, {"observation": {}}))
        self.assertEqual(_decisions([click, ui], native)["counts"], {"match": 1, "unknown": 1})
        ui["payload"]["unknown"] = ["use_potion"]
        self.assertEqual(_decisions([click, ui], native)["counts"], {"unknown": 2})
        ui["payload"]["actions"][1]["valid_targets"].remove(2)
        self.assertEqual(_decisions([click, ui], native)["counts"], {"different": 1, "unknown": 1})
        with self.assertRaisesRegex(ValueError, "duplicate desktop decision"):
            _decisions([click, ui, ui], native)

    def test_identical_menu_does_not_certify_a_different_pre_click_state(self):
        end = dict(kind="end_turn", turn_number=1)
        click = _row("action_enqueued", action=dict(action_id=0, owner_id="1", input_kind="end_turn", turn_number=1))
        witness = _row("desktop_decision", domain="combat", player_net_id="1", action_id=0, actions=[end], unknown=[])
        offer = _decision([end])
        host = [offer, click]
        ui = [click, witness]
        missing = _decisions(ui, host)
        self.assertEqual((missing["menus"]["status"], missing["status"]), ("match", "unknown"))
        witness["payload"]["resources"] = _resources()
        # No energy-dependent card in the hand. The discrepancy would be lost
        # if we matched only menus or read back the state on action_enqueued.
        offer["state_snapshot"]["combat_state"]["players"][0]["energy"] = 3
        drift = _decisions(ui, host)
        self.assertEqual(drift["status"], "different")
        self.assertEqual(drift["resources"]["first"]["different"]["path"], "resources.combat.energy")
        del witness["payload"]["resources"]["gold"]
        self.assertEqual(_decisions(ui, host)["status"], "different")
        witness["payload"]["resources"]["gold"] = 21
        witness["payload"]["resources"]["combat"]["energy"] = 3
        self.assertEqual(_decisions(ui, host)["status"], "match")

    def test_batch_cannot_reuse_a_menu_and_continuation_cannot_reuse_an_id(self):
        end = dict(kind="end_turn", turn_number=1)
        def submit(n):
            return _row("action_enqueued", action=dict(action_id=n, owner_id="1", input_kind="end_turn", turn_number=1))

        def witness(n):
            return _row("desktop_decision", domain="combat", player_net_id="1", action_id=n, actions=[end],
                        unknown=[], resources=_resources())

        host = [_decision([end]), submit(3), submit(4)]
        ui = [submit(3), witness(3), submit(4), witness(4)]
        result = _decisions(ui, host)
        self.assertEqual((result["counts"], result["unpaired_desktop"], result["status"]),
                         ({"match": 1}, {"combat": 1}, "unknown"))
        result = _decisions([submit(3), _row("run_initialized_from_save"), submit(3), witness(3)], host)
        self.assertEqual(result["counts"], {"unknown": 1})

    def test_choice_identity_bounds_cancellation_and_index_semantics(self):
        options = [dict(option_index=i, entry="DEFEND", upgrade_level=0, combat_card_index=c,
                        deck_index=None, pile="Draw") for i, c in enumerate([12, 14])]
        choice = dict(choice_id=7, source="FromCombatPile", min_select=1, max_select=3,
                      cancelable=False, options=options)
        host = [_decision([dict(kind="answer_choice", choice=choice)], choice)]
        reserve = _row("player_choice_reserved", player_net_id="1", choice_id=7)
        witness = _row("desktop_decision", domain="choice", player_net_id="1", choice_id=7, unknown=[], resources=_resources(),
                       choice=dict(choice, max_select=2, options=[dict(card, option_index=i)
                                   for i, card in enumerate(reversed(options))]))
        offered = witness["payload"]["choice"]
        self.assertEqual(_decisions([reserve, witness], host)["status"], "match")
        for key, bad in (("cancelable", True), ("min_select", 0), ("max_select", 1)):
            original, offered[key] = offered[key], bad
            self.assertEqual(_decisions([reserve, witness], host)["status"], "different")
            offered[key] = original
        choice["source"] = offered["source"] = "FromSimpleGrid"
        self.assertEqual(_decisions([reserve, witness], host)["status"], "different")
        witness["payload"]["unknown"] = ["options", "bounds"]
        offered.update(options=None, min_select=None, max_select=None)
        self.assertEqual(_decisions([reserve, witness], host)["status"], "unknown")
