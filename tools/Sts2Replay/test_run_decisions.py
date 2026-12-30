"""Player input language: identity, compact grids and UI session boundaries."""

import unittest

from . import run_decisions, run_projection, run_script
from .test_run_replay import decisions


class DecisionTests(unittest.TestCase):
    def test_neow_bundle_preserves_duplicate_cards_and_position(self):
        card = dict(entry="ANGER", upgrade_level=0)
        prompt = dict(source="FromChooseABundleScreen", choice_id=3, min_select=1, max_select=1,
                      options=[dict(option_index=0, bundle=[card, card]),
                               dict(option_index=1, bundle=[dict(card, upgrade_level=1), card])])
        offers = run_decisions.native_domains([dict(kind="answer_choice", choice=prompt)])
        self.assertEqual(offers[0]["options"][1], {"bundle": [dict(entry="ANGER", upgrade=1),
                                                             dict(entry="ANGER", upgrade=0)]})
        for invalid in ([], [0, 1], [2]):
            with self.assertRaises(ValueError):
                run_decisions.resolve(offers, dict(kind="answer_choice", choice_id=3, option_indices=invalid))

    def test_live_wax_identity_and_removal_are_not_plain_relics(self):
        row = dict(successfully_selected=False, reward_type="Relic", kind="RelicReward", relic_id="RELIC.POTION_BELT")
        with self.assertRaises(ValueError):
            run_projection._reward(row)
        self.assertEqual(run_projection._reward(dict(row, is_wax=True)), {"wax_relic": "POTION_BELT"})
        self.assertEqual(run_projection._reward(dict(row, is_wax=False)), {"relic": "POTION_BELT"})
        self.assertEqual(run_projection._reward(dict(successfully_selected=False, reward_type="RemoveCard")),
                         {"remove": True})

    def test_target_identity_and_stale_play(self):
        raw = {"kind": "play_card", "hand_index": 0, "combat_card_index": 11,
               "entry": "BASH", "valid_targets": [3, 1]}
        offers = run_decisions.native_domains([raw])
        intent = {"kind": "play_card", "combat_card_index": 11, "target_id": 1}
        self.assertEqual(run_decisions.resolve(offers, intent), dict(intent, entry="BASH", hand_index=0))
        for bad in (dict(intent, target_id=True), dict(intent, hand_index=2), dict(intent, entry="BASH_PLUS"),
                    dict(intent, combat_card_index=0), {"kind": "play_card"}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                run_decisions.resolve(offers, bad)
        with self.assertRaises(ValueError):
            run_decisions.resolve(offers[:1], {"kind": "play_card"})

    def test_queue_admits_distinct_cards_against_the_same_offer(self):
        first = {"kind": "play_card", "hand_index": 0, "combat_card_index": 8, "entry": "GLACIER"}
        second = {"kind": "play_card", "hand_index": 1, "combat_card_index": 5, "entry": "STRIKE_DEFECT"}
        view = {"legal": run_decisions.native_domains([
            dict(first, valid_targets=[]), dict(second, valid_targets=[1, 3])])}
        strike = dict(second, target_id=3)
        queue = {"kind": "play_cards", "plays": [first, strike]}
        sparse = {"kind": "play_cards", "plays": [{"kind": "play_card", "combat_card_index": 8},
                                                  {"kind": "play_card", "combat_card_index": 5, "target_id": 3}]}
        self.assertEqual(run_script.bind(view, sparse), queue)
        self.assertEqual(run_script.bind(view, queue), queue)
        self.assertEqual(run_script.bind(view, sparse["plays"][1]), strike)
        for plays in ([], [first], [strike, dict(strike, target_id=1)], [first, second],
                      [first, dict(strike, hand_index=0)], [first, dict(strike, entry="ZAP")],
                      [first, dict(strike, target_id=True)], [first, dict(strike, target_id=2)],
                      [dict(first, target_id=1), strike], [first, {"kind": "end_turn"}]):
            with self.subTest(plays=plays), self.assertRaises(ValueError):
                run_script.bind(view, dict(queue, plays=plays))
        with self.assertRaises(ValueError):
            run_script.bind(view, dict(queue, extra=True))

    def test_recording_queue_joins_only_effective_executions_by_action_identity(self):
        glacier = {"kind": "play_card", "entry": "GLACIER", "combat_card_index": 8}
        zap = {"kind": "play_card", "entry": "ZAP", "combat_card_index": 5}

        def event(kind, action_id, play, active=None, state="WaitingForExecution"):
            action = {"action_class": "PlayCardAction", "action_id": action_id, "instance_id": action_id + 100,
                      "state": state, "owner_id": "1", "card_model_id": "CARD." + play["entry"],
                      "combat_card_index": play["combat_card_index"], "target_id": None}
            return {"event_kind": kind, "payload": {"action": action}, "combat_index": 6,
                    "active_action_id": active, "active_action_class": "PlayCardAction" if active else None}

        rows = [event("action_before_execute", 146, glacier), event("action_enqueued", 147, zap, active=146),
                event("action_before_execute", 147, zap),
                event("action_before_execute", 148, zap, state="ReadyToResumeExecuting"),
                event("action_before_execute", 149, glacier), event("action_enqueued", 150, zap, active=149),
                event("action_enqueued", 151, zap), event("action_before_execute", 151, zap)]
        specs = [glacier, zap, {"kind": "end_turn"}, glacier, zap]
        self.assertEqual(list(run_script._queues(specs, run_script._play_timing(rows))),
                         [{"kind": "play_cards", "plays": [glacier, zap]}, *specs[2:]])

    def test_cancelled_end_turn_keeps_the_click_but_does_not_invent_an_execution(self):
        play = {"kind": "play_card", "entry": "POISONED_STAB", "combat_card_index": 25, "target_id": 1}
        card = {"action_class": "PlayCardAction", "action_id": 290, "owner_id": "1",
                "card_model_id": "CARD.POISONED_STAB", "combat_card_index": 25, "target_id": 1}
        end = {"action_class": "EndPlayerTurnAction", "action_id": 291, "instance_id": 399, "owner_id": "1"}
        rows = [dict(event_kind=kind, payload={"action": action}, active_action_class="PlayCardAction",
                     active_action_id=290, combat_index=9, combat_step_idx=step) for kind, action, step in (
                         ("action_before_execute", card, 143), ("action_enqueued", end, 148),
                         ("action_cancelled", end, 151))]
        queue = {"kind": "play_cards", "plays": [play], "end_turn_after": 5}
        self.assertEqual(list(run_script._queues([play], run_script._play_timing(rows))), [queue])
        self.assertEqual(list(run_script._queues([play], run_script._play_timing(rows[:2]))), [play])
        view = {"legal": [dict(play, hand_index=1), {"kind": "end_turn"}]}
        self.assertEqual(list(run_script.bound_recording([queue], lambda: view)),
                         [dict(queue, plays=[dict(play, hand_index=1)])])
        for invalid in [0, True, None, -1, 1.5, 2**31]:
            with self.assertRaises(ValueError):
                run_script.bind(view, dict(queue, end_turn_after=invalid))
        with self.assertRaises(ValueError):
            run_script.bind({"legal": view["legal"][:1]}, queue)

    def test_recorded_overlap_rebinds_generated_cards_without_dropping_inputs(self):
        dance = {"kind": "play_card", "entry": "BLADE_DANCE", "combat_card_index": 1}
        shiv = {"kind": "play_card", "entry": "SHIV", "combat_card_index": 10, "target_id": 3}
        plays = [dance, shiv, dict(shiv, combat_card_index=11)]
        queue = {"kind": "play_cards", "plays": plays}
        view = {"legal": [dict(dance, hand_index=2)]}
        with self.assertRaises(ValueError):
            run_script.bind(view, queue)
        actions = run_script.bound_recording([queue, {"kind": "end_turn"}], lambda: view)
        self.assertEqual(next(actions), dict(dance, hand_index=2))
        view = {"legal": [dict(plays[1], hand_index=0), dict(plays[2], hand_index=1)]}
        self.assertEqual(next(actions), {"kind": "play_cards", "plays": view["legal"]})
        view = {"legal": [{"kind": "end_turn"}]}
        self.assertEqual(list(actions), [{"kind": "end_turn"}])

    def test_ordered_card_grid_preserves_pairs_without_materializing_subsets(self):
        options = [{"option_index": i, "entry": "DEFEND_SILENT", "upgrade_level": 0,
                    "deck_index": i + 10, "combat_card_index": None} for i in range(40)]
        choice = {"choice_id": 3, "min_select": 0, "max_select": 20, "options": options}
        view = {"legal": run_decisions.native_domains([{"kind": "answer_choice", "choice": choice}])}
        spec = {"kind": "answer_choice", "choice_id": 3}
        self.assertEqual(run_script.bind(view, dict(spec, deck=[49, 10, 21])), dict(spec, option_indices=[39, 0, 11]))
        self.assertEqual(run_script.bind(view, dict(spec, deck=[])), dict(spec, option_indices=[]))
        for positions in ([0, 0], [True], [40], [-1], list(range(21))):
            with self.subTest(positions=positions), self.assertRaises(ValueError):
                run_script.bind(view, dict(spec, option_indices=positions))
        with self.assertRaises(ValueError):
            run_script.bind(view, dict(spec, deck=[8]))
        with self.assertRaises(ValueError):
            run_script.bind(view, dict(spec, choice_id=4, option_indices=[2]))

    def test_cancel_does_not_lower_the_minimum_for_a_confirmed_selection(self):
        choice = {"choice_id": 2, "min_select": 2, "max_select": 2, "cancelable": True,
                  "options": [{"option_index": i, "deck_index": i, "entry": "BASH", "upgrade_level": 0,
                               "combat_card_index": None} for i in range(3)]}
        domain = run_decisions.native_domains([{"kind": "answer_choice", "choice": choice}])
        cancel = {"kind": "answer_choice", "choice_id": 2, "option_indices": []}
        self.assertEqual(run_decisions.resolve(domain, cancel), cancel)
        with self.assertRaises(ValueError):
            run_decisions.resolve(domain, dict(cancel, option_indices=[1]))

    def test_restart_replays_only_player_actions_and_retains_skip(self):
        request = decisions()
        first = request["rooms"][0]
        first["restart"] = {"steps": first["steps"][:3]}
        script = list(run_script.decisions(request))
        reload = script.index({"kind": "reload_room"})
        self.assertEqual(script[reload - 2:reload], script[reload + 1:reload + 3])
        self.assertEqual(script[reload - 3], {"kind": "select_map_node", "col": 4, "row": 1})
        self.assertEqual(script[-2:], [{"kind": "claim_reward", "reward_index": 2, "card_index": 3,
                                        "expected_choice": 2}, {"kind": "proceed_rewards"}])
        self.assertFalse({a["kind"] for a in script} & {"begin", "advance_turn", "confirm_victory"})
        with self.assertRaises(ValueError):
            run_script.bind({"phase": "rewards"}, script[reload])
        with self.assertRaises(ValueError):
            run_script.bind({"next_choice": 4}, script[-2])
