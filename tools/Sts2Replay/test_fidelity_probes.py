"""Domain-sensitive differences between directed combat inputs."""

import unittest

from . import fidelity_probes


class FidelityProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cases = {case["id"]: case for case in fidelity_probes.specs()}

    def test_mixed_upgrades_bind_draws_to_the_same_rider(self):
        for rider in ("CURIOUS", "IMPROVEMENT"):
            with self.subTest(rider=rider):
                case = self.cases["stack_mad_science_" + rider.lower()]
                draws = case["draw_order"][:2]
                self.assertEqual(draws, case["deck"][:2])
                self.assertEqual([(c["tinker_time_rider"], c["upgraded"]) for c in draws],
                                 [(rider, False), (rider, True)])

    def test_dagger_upgrades_beyond_opening_hand_use_consumables(self):
        for level in (3, 6):
            case = self.cases[f"dagger_{level}"]
            hand = case["draw_order"][:5]
            self.assertEqual(hand[0], dict(entry="DINGY_DAGGER", upgraded=True))
            steps = case["action_script"]
            self.assertEqual(steps[-1], dict(kind="play_card", entry="DINGY_DAGGER"))
            arms = [c for c in hand if c["entry"] == "ARMAMENTS" and c["upgraded"]]
            self.assertEqual(steps[:-1], [dict(kind="play_card", entry="ARMAMENTS")] * len(arms)
                             + [dict(kind="use_potion", entry=p) for p in case["potions"]])
            self.assertEqual(1 + len(arms) + case["potions"].count("BLESSING_OF_THE_FORGE"), level)

    def test_pickup_changes_and_encounter_generated_cards(self):
        for name in ("eternal_removal", "eternal_transform"):
            self.assertNotIn("draw_order", self.cases[name])
        active = self.cases["sandpit_active"]
        self.assertEqual(active["deck"], self.cases["sandpit_unchanged"]["deck"])
        self.assertEqual([c["entry"] for c in active["draw_order"]], ["DEFEND_IRONCLAD"] * 5)
        self.assertEqual([s.get("entry") for s in active["action_script"]],
                         [None, "FRANTIC_ESCAPE", "FRANTIC_ESCAPE", None])

    def test_zero_choice_is_not_target_zero(self):
        steps = self.cases["stack_nightmare"]["action_script"]
        self.assertEqual([s["option_indices"] for s in steps if s["kind"] == "answer_choice"], [[1], [0]])
        steps = self.cases["cycle_reattach"]["action_script"]
        attacks = [(i, s["target_index"]) for i, s in enumerate(steps) if s["kind"] == "play_card"]
        self.assertEqual(attacks, [(0, 2), (4, 0), (8, 2), (12, 0), (16, 2), (20, 0)])

    def test_empty_prefix_does_not_imply_the_same_exploration_budget(self):
        card, monster = self.cases["nemesis"], self.cases["move_adapt"]
        self.assertEqual(card["action_script"], [])
        self.assertEqual(monster["action_script"], [])
        self.assertEqual(card["explore_steps"], 0)
        self.assertEqual(monster["explore_steps"], monster["max_steps"])
        self.assertNotIn("draw_order", monster)
