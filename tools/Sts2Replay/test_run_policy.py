"""Policy tests use decision domains and public fields, not a simulated game."""

from collections import Counter
from copy import deepcopy
from itertools import permutations
import random
import unittest

from .run_policy import PolicyError, choose, visible


END = {"kind": "end_turn"}
PASS = {"kind": "proceed_rewards"}
LEAVE = {"kind": "leave_room"}


def play(index, entry, target=None):
    action = {"kind": "play_card", "hand_index": index, "combat_card_index": 10 + index, "entry": entry}
    if target is not None:
        action["target_id"] = target
    return action


def combat():
    hand = [{"entry": "STRIKE_IRONCLAD", "combat_card_index": 10, "type": "Attack", "energy_cost": {"amount_to_spend": 1},
             "dynamic_vars": {"Damage": {"preview": 6}}},
            {"entry": "DEFEND_IRONCLAD", "combat_card_index": 11, "type": "Skill", "gains_block": True,
             "energy_cost": {"amount_to_spend": 1}, "dynamic_vars": {"Block": {"base": 5}}}]
    creatures = [{"combat_id": 0, "is_player": True, "current_hp": 62, "max_hp": 80, "block": 8},
                 {"combat_id": 1, "side": "Enemy", "current_hp": 34, "block": 3,
                  "monster": {"entry": "A", "intends_to_attack": True,
                              "next_move": {"intents": [{"intent_type": "Attack", "repeats": 2}]}}},
                 {"combat_id": 2, "side": "Enemy", "current_hp": 9, "block": 0, "monster": {"entry": "B"}}]
    return {"state_snapshot": {"combat_state": {"creatures": creatures,
            "players": [{"energy": 3, "stars": 2, "piles": {"Hand": hand}}]}}}


def choice(n, low=0, high=1):
    return {"kind": "answer_choice", "choice_id": 7, "min_select": low, "max_select": high,
            "options": [{"entry": f"C{i}", "upgrade": 0, "combat_card_index": None, "deck_index": None} for i in range(n)]}


class RunPolicyTest(unittest.TestCase):
    def setUp(self):
        self.rng = random.Random(726)
        self.attack = play(0, "STRIKE_IRONCLAD", 1)
        self.focus = play(0, "STRIKE_IRONCLAD", 2)
        self.block = play(1, "DEFEND_IRONCLAD")
        self.plays = [self.attack, self.focus, self.block, END]

    def decide(self, actions, obs=None, policy="survival", **kwargs):
        return choose(policy, obs or {}, actions, rng=self.rng, **kwargs)

    def test_script_fails_closed_even_with_a_single_target(self):
        for spec in (None, {"kind": "play_card"}, dict(self.attack, target_id=True), dict(self.attack, slot=0),
                     dict(self.attack, combat_card_index=9), dict(self.attack, target_id=2)):
            with self.subTest(spec=spec), self.assertRaises(PolicyError):
                self.decide([self.attack], policy="scripted", scripted=spec)
        skip = {"kind": "take_treasure", "index": None}
        take = dict(skip, index=0)
        self.assertEqual(self.decide([skip, take], policy="scripted", scripted=skip), skip)
        self.assertEqual(self.decide([skip, take]), take)
        with self.assertRaises(PolicyError):
            self.decide([skip, take], policy="scripted", scripted={"kind": "take_treasure"})

    def test_solver_cannot_mutate_legality_or_invent_a_selection(self):
        domain = choice(3, 1, 2)
        reply = {"kind": "answer_choice", "choice_id": 7, "option_indices": [2, 0]}
        self.assertEqual(self.decide([domain], policy="search", search=lambda actions: reply), reply)
        for indices in ([], [1, 1], [False], [3], [-1], [0, 1, 2]):
            with self.subTest(indices=indices), self.assertRaises(PolicyError):
                self.decide([domain], policy="scripted", scripted=dict(reply, option_indices=indices))

        def solver(actions):
            actions[0]["options"].append({"entry": "NOT_OFFERED"})
            return dict(reply, option_indices=[3])

        with self.assertRaises(PolicyError):
            self.decide([domain], policy="search", search=solver)
        self.assertEqual(domain, choice(3, 1, 2))

    def test_survival_does_not_retry_unconsumed_full_belt_offer(self):
        obs = {"state_snapshot": {"run_state": {"players": [{"potion_slots": [{"has_potion": True}]}]}},
               "rewards": [{"kind": "PotionReward", "reward_index": 1, "entry": "ENERGY_POTION"}]}
        actions = [{"kind": "claim_reward", "reward_index": 1}, PASS]
        self.assertEqual(self.decide(actions, obs), PASS)
        obs["state_snapshot"]["run_state"]["players"][0]["potion_slots"][0]["has_potion"] = False
        self.assertEqual(self.decide(actions, obs), actions[0])

    def test_random_weights_concrete_replies_including_skip_and_order(self):
        # Five ordered replies plus a separate legal action, not three equally
        # likely cardinalities. Fixed seed; a uniform-over-sizes sampler fails.
        domain = choice(2, 0, 2)
        counts = Counter()
        for _ in range(6000):
            picked = self.decide([domain, END], policy="random_legal")
            counts[tuple(picked["option_indices"]) if "option_indices" in picked else None] += 1
        self.assertEqual(set(counts), {None, (), (0,), (1,), *permutations(range(2))})
        for count in counts.values():
            self.assertTrue(850 < count < 1150, counts)
        large = self.decide([choice(100, 80, 80)], policy="random_legal")["option_indices"]
        self.assertEqual(len(set(large)), 80)

    def test_random_domain_order_is_stable_and_reload_is_script_only(self):
        reload = {"kind": "reload_room"}
        actions = [*self.plays, reload, {"kind": "discard_potion", "slot": 2, "entry": "FIRE_POTION"}]
        other = random.Random(726)
        seq = [self.decide(actions, policy="random_legal") for _ in range(80)]
        self.assertEqual(seq, [choose("random_legal", {}, actions[::-1], rng=other) for _ in seq])
        self.assertNotIn(reload, seq)
        self.assertIn(actions[-1], seq)
        self.assertEqual(self.decide([reload], policy="scripted", scripted=reload), reload)

    def test_deck_positions_are_not_option_indices_and_cancel_does_not_loop(self):
        domain = choice(2)
        domain["options"][0].update(entry="STRIKE_IRONCLAD", deck_index=9)
        domain["options"][1].update(entry="BASH", deck_index=4)
        upgrade = {"pending_choice": {"source": "FromDeckForUpgrade"}}
        remove = {"pending_choice": {"source": "FromDeckGeneric"}}
        self.assertEqual(self.decide([domain], upgrade)["option_indices"], [1])
        self.assertEqual(self.decide([domain], remove)["option_indices"], [0])
        self.assertEqual(self.decide([choice(0, 0, 0)])["option_indices"], [])
        self.assertEqual(self.decide([choice(4, 1, 3)], policy="adversarial")["option_indices"], [3, 2, 1])
        selected = self.decide([choice(3, 0, 2)], policy="coverage_guided", coverage={"cards": {"C2": 2, "C0": 1}})
        self.assertEqual(selected["option_indices"], [2, 0])

    def test_public_information_excludes_private_and_future_state(self):
        obs = combat()
        changed = deepcopy(obs)
        changed.update(seed="hidden", map={"future": "hidden"}, room_view={"opened": False, "relics": [{"entry": "hidden"}]})
        snap = changed["state_snapshot"]
        snap["run_state"] = {"run_rng_set": "hidden", "players": [{"player_rng_set": "hidden", "master_deck": ["hidden"]}]}
        cs = snap["combat_state"]
        cs["players"][0]["piles"]["Draw"] = ["hidden"]
        cs["players"][0]["piles"]["Hand"][0]["energy_cost"]["captured_x_value"] = "hidden"
        cs["creatures"][1]["monster"].update(rng="hidden", move_state_machine="hidden")
        cs["creatures"][1]["monster"]["next_move"]["id"] = "hidden"
        cs["creatures"][1]["powers"] = [{"is_visible": False, "entry": "hidden"}]
        self.assertEqual(visible(changed), visible(obs))
        self.assertEqual(self.decide(self.plays, obs), self.decide(self.plays, changed))

    def test_live_intents_actual_block_low_hp_and_potion_slot(self):
        obs = combat()
        creatures = obs["state_snapshot"]["combat_state"]["creatures"]
        self.assertEqual(self.decide(self.plays, obs), self.block)
        creatures[0]["block"] = 15
        creatures.extend([dict(creatures[1], combat_id=3, is_pet=True), dict(creatures[1], combat_id=4, is_alive=False)])
        self.assertEqual(self.decide(self.plays, obs), self.focus)
        creatures[0].update(current_hp=7, block=0)
        pot = {"kind": "use_potion", "entry": "FIRE_POTION", "slot": 2, "target_id": 2}
        actions = self.plays + [dict(pot, target_id=1), pot, {"kind": "discard_potion", "slot": 2, "entry": pot["entry"]}]
        self.assertEqual(self.decide(actions, obs), pot)
        creatures[2]["current_hp"] = 6
        self.assertEqual(self.decide(actions, obs), self.focus)
        obs["state_snapshot"]["run_state"] = {"players": [{"potion_slots": [
            {"slot_index": 2, "entry": "BLOCK_POTION", "has_potion": True, "dynamic_vars": {"Block": {"preview": 12}}}]}]}
        creatures[0]["block"] = 16
        block_pot = {"kind": "use_potion", "slot": 2, "entry": "BLOCK_POTION"}
        self.assertEqual(self.decide([block_pot, END], obs), END)

    def test_x_effective_cost_and_resource_boundaries(self):
        obs = combat()
        seat = obs["state_snapshot"]["combat_state"]["players"][0]
        seat["piles"]["Hand"].append({"entry": "X", "type": "Attack", "combat_card_index": 12,
                                       "energy_cost": {"base": 0, "costs_x": True}})
        x = play(2, "X", 1)
        self.assertEqual(self.decide([x, self.attack], obs), self.attack)
        self.assertEqual(self.decide([x, self.attack], obs, "adversarial"), x)
        seat["energy"] = 0
        self.assertEqual(self.decide([x, END], obs), END)
        seat["piles"]["Hand"][2].update(energy_cost={"amount_to_spend": 0}, star_cost={"costs_x": True})
        self.assertEqual(self.decide([x, END], obs), x)

    def test_novelty_uses_upgrade_and_target_branches(self):
        obs = combat()
        priorities = {"targeted": {"cards:STRIKE_IRONCLAD:B": 0}, "cards_upgraded": {"DEFEND_IRONCLAD": 3}}
        self.assertEqual(self.decide(self.plays, obs, "coverage_guided", coverage=priorities), self.attack)
        obs["state_snapshot"]["combat_state"]["players"][0]["piles"]["Hand"][1]["current_upgrade_level"] = 1
        self.assertEqual(self.decide(self.plays, obs, "coverage_guided", coverage=priorities), self.block)

    def test_navigation_healing_shop_and_progress(self):
        obs = {"state_snapshot": {"run_state": {"players": [{"current_hp": 20, "max_hp": 70, "gold": 100}]}}}
        camp = {"kind": "select_map_node", "col": 2, "row": 3, "point_type": "RestSite"}
        elite = dict(camp, point_type="Elite", col=3)
        self.assertEqual(self.decide([camp, elite], obs), camp)
        self.assertEqual(self.decide([camp, elite], obs, "adversarial"), elite)
        self.assertEqual(self.decide([camp, elite], obs, "coverage_guided", coverage={"rooms": {"Elite": 4}}), elite)
        heal = {"kind": "rest", "option": "HEAL"}
        self.assertEqual(self.decide([heal, dict(heal, option="SMITH"), LEAVE], obs), heal)
        buy = {"kind": "buy", "entry_id": 8, "entry": "BASH", "cost": 45}
        remove = dict(buy, entry_id=9, entry="CARD_REMOVAL", cost=75)
        self.assertEqual(self.decide([LEAVE, buy, remove], obs), remove)
        obs["room_view"] = {"entries": [dict(buy, category="Card", upgrade_level=1)]}
        self.assertEqual(self.decide([LEAVE, buy, remove], obs, "coverage_guided", coverage={"cards_upgraded": {"BASH": 2}}), buy)
        with self.assertRaises(PolicyError):
            self.decide([buy], obs, "scripted", scripted=dict(buy, cost=46))
        first = {"kind": "choose_event_option", "index": 1}
        proceed = dict(first, index=4)
        obs["event_options"] = [dict(first, is_proceed=False), dict(proceed, is_proceed=True)]
        self.assertEqual(self.decide([first, proceed], obs), proceed)
        obs["event_options"][1].update(is_proceed=False, entry="R")
        self.assertEqual(self.decide([first, proceed], obs, "coverage_guided", coverage={"relics": {"R": 2}}), proceed)

    def test_reward_indices_survive_previous_claims_and_skip_does_not_repeat(self):
        obs = {"rewards": [{"kind": "CardReward", "reward_index": 3, "cards": [{"entry": "A"}, {"entry": "B"}],
                            "alternatives": [{"card_index": 2, "alternative": "Skip"}]}]}
        a, b, skip = [{"kind": "claim_reward", "reward_index": 3, "card_index": i} for i in range(3)]
        self.assertEqual(self.decide([PASS, a, b, skip], obs, "coverage_guided", coverage={"cards": {"B": 2}}), b)
        self.assertEqual(self.decide([skip, PASS], obs), PASS)

    def test_unsupported_or_unsatisfiable_decisions_fail_explicitly(self):
        for policy, actions in (("search", [END]), ("survival", []), ("random_legal", [choice(1, 2, 3)]),
                                ("unknown", [END]), ("survival", [END, END])):
            with self.subTest(policy=policy), self.assertRaises(PolicyError):
                self.decide(actions, policy=policy)
