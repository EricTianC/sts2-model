"""Player input language: identity, compact grids and UI session boundaries."""

import unittest

from . import run_decisions, run_script
from .test_run_replay import decisions


class DecisionTests(unittest.TestCase):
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
