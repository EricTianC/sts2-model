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


def expedition(*entries, hp=70, gold=100):
    player = {"current_hp": hp, "max_hp": 80, "gold": gold,
              "master_deck": [{"entry": name, "current_upgrade_level": 0} for name in entries]}
    return {"state_snapshot": {"run_state": {"players": [player]}}}


def grid(*entries, count=1):
    domain = choice(len(entries), count, count)
    for option, entry in zip(domain["options"], entries):
        option["entry"] = entry
    return domain


class RunPolicyTest(unittest.TestCase):
    def setUp(self):
        self.rng = random.Random(726)
        self.attack = play(0, "STRIKE_IRONCLAD", 1)
        self.focus = play(0, "STRIKE_IRONCLAD", 2)
        self.block = play(1, "DEFEND_IRONCLAD")
        self.plays = [self.attack, self.focus, self.block, END]

    def decide(self, actions, obs=None, policy="survival", **kwargs):
        return choose(policy, obs or {}, actions, rng=self.rng, **kwargs)

    def test_divination_uses_public_fog_and_does_not_loop_on_tool_toggles(self):
        board = {"width": 5, "height": 4, "remaining": 2, "cleared": [[0, 0], [1, 1]], "tool": "big",
                 "items": [{"kind": "curse", "revealed": False, "x": 3, "y": 2}]}
        obs = {"crystal_sphere": board}
        center = {"kind": "sphere_click", "x": 3, "y": 2}
        edge = dict(center, x=0, y=3)
        big = {"kind": "sphere_tool", "tool": "big"}
        actions = [edge, center, big, dict(big, tool="small")]
        self.assertNotIn("items", visible(obs)["crystal_sphere"])
        self.assertEqual(self.decide(actions, obs), center)
        board["items"][0].update(x=0, y=3)
        self.assertEqual(self.decide(actions, obs), center)
        self.assertEqual(self.decide(actions, obs, "adversarial"), edge)
        board["tool"] = "small"
        self.assertEqual(self.decide(actions, obs), big)

    def test_bundle_uses_value_of_whole_pack_and_one_position(self):
        obs = {"pending_choice": {"source": "FromChooseABundleScreen"}}
        action = dict(kind="answer_choice", choice_id=11, min_select=1, max_select=1,
                      options=[{"bundle": [{"entry": "ZAP"}, {"entry": "STRIKE_DEFECT"}]},
                               {"bundle": [{"entry": "ZAP"}, {"entry": "GLACIER"}]}])
        self.assertEqual(self.decide([action], obs), dict(kind="answer_choice", choice_id=11, option_indices=[1]))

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

    def test_free_returning_guard_stops_at_pressure_without_disabling_manual_replays(self):
        obs = combat()
        state = obs["state_snapshot"]["combat_state"]
        card = state["players"][0]["piles"]["Hand"][1]
        card.update(entry="PARTICLE_WALL", energy_cost={"amount_to_spend": 0}, star_cost={"current": 0})
        wall = play(1, card["entry"])
        actions = [wall, END]
        history = [dict(wall, hand_index=0), {"kind": "answer_choice", "choice_id": 2, "option_indices": [0]}]
        self.assertEqual(self.decide(actions, obs, history=history), wall)
        state["creatures"][0]["block"] = 17
        for policy in ("survival", "coverage_guided", "adversarial"):
            with self.subTest(policy=policy):
                self.assertEqual(self.decide(actions, obs, policy, history=history), END)
        self.assertEqual(self.decide(actions, obs, "scripted", scripted=wall, history=history), wall)
        self.assertEqual(self.decide(actions, obs, history=[*history, END]), wall)
        self.assertEqual(self.decide(actions, obs, history=[dict(wall, combat_card_index=12)]), wall)
        card["star_cost"]["current"] = 2
        self.assertEqual(self.decide(actions, obs, history=history), wall)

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

    def test_trial_reusable_confirmation_is_not_a_progress_action(self):
        accept, again = (dict(kind="choose_event_option", index=i) for i in range(2))
        obs = dict(event_id="TRIAL", event_options=[
            dict(accept, text_key="TRIAL.pages.REJECT.options.ACCEPT", is_proceed=False),
            dict(again, text_key="TRIAL.pages.REJECT.options.DOUBLE_DOWN", is_proceed=True)])
        for policy in ("survival", "adversarial", "coverage_guided"):
            self.assertEqual(self.decide([again, accept], obs, policy), accept)
        self.assertEqual(self.decide([accept, again], obs, "scripted", scripted=again), again)

    def test_reward_indices_survive_previous_claims_and_skip_does_not_repeat(self):
        obs = {"rewards": [{"kind": "CardReward", "reward_index": 3, "cards": [{"entry": "A"}, {"entry": "B"}],
                            "alternatives": [{"card_index": 2, "alternative": "Skip"}]}]}
        a, b, skip = [{"kind": "claim_reward", "reward_index": 3, "card_index": i} for i in range(3)]
        self.assertEqual(self.decide([PASS, a, b, skip], obs, "coverage_guided", coverage={"cards": {"B": 2}}), b)
        self.assertEqual(self.decide([skip, PASS], obs), PASS)

    def test_plans_through_public_forks_without_resolving_question_marks(self):
        def node(col, row, kind, *children):
            return {"col": col, "row": row, "point_type": kind,
                    "children": [{"col": c, "row": row + 1} for c in children]}

        obs = expedition(hp=18)
        points = [node(0, 1, "Unknown", 0), node(1, 1, "Monster", 1),
                  node(0, 2, "Elite", 1), node(1, 2, "RestSite", 1), node(1, 3, "Boss")]
        obs["run_progress"] = {"map": points}
        a, b = [dict(kind="select_map_node", col=i, row=1, point_type=points[i]["point_type"]) for i in range(2)]
        self.assertEqual(self.decide([a, b], obs), b)
        public = visible(obs)
        points[0].update(event_id="unrevealed", room_kind="RestSite", encounter="unrevealed")
        points[0]["children"][0]["monster"] = "unrevealed"
        obs["state_snapshot"]["run_state"]["room_cursors"] = {"elite": 2}
        self.assertEqual(visible(obs), public)
        obs["run_progress"]["modifiers"] = [{"id": "FLIGHT"}]
        self.assertEqual(self.decide([a, b], obs), a)  # both lead to the camp
        del obs["run_progress"]["modifiers"]
        points[0]["children"], points[1]["children"] = points[1]["children"], points[0]["children"]
        self.assertEqual(self.decide([b, a], obs), a)

    def test_rests_for_a_full_heal_or_an_unavoidable_boss(self):
        heal, smith = ({"kind": "rest", "option": name} for name in ("HEAL", "SMITH"))
        actions = [heal, smith, LEAVE]
        self.assertEqual(self.decide(actions, expedition(hp=53)), heal)
        obs = expedition(hp=64)
        self.assertEqual(self.decide(actions, obs), smith)
        here = {"col": 2, "row": 14}
        boss = {"col": 3, "row": 15}
        obs["run_progress"] = {"current": here, "map": [dict(here, point_type="RestSite", children=[boss]),
                                                         dict(boss, point_type="Boss", children=[])]}
        self.assertEqual(self.decide(actions, obs), heal)
        obs["run_progress"]["map"].append(dict(col=1, row=15, point_type="Shop", children=[]))
        obs["run_progress"]["map"][1]["point_type"] = "Elite"
        self.assertEqual(self.decide(actions, obs), heal)
        obs["run_progress"]["modifiers"] = [{"id": "FLIGHT"}]
        self.assertEqual(self.decide(actions, obs), smith)

    def test_avoids_hp_taxes_and_repeated_decipher_on_real_option_keys(self):
        a, b = [{"kind": "choose_event_option", "index": i} for i in (0, 2)]
        for event, risk, safe in (("TABLET_OF_TRUTH", "DECIPHER", "GIVE_UP"),
                                  ("JUNGLE_MAZE_ADVENTURE", "SOLO_QUEST", "JOIN_FORCES"),
                                  ("TRASH_HEAP", "DIVE_IN", "GRAB"), ("THIS_OR_THAT", "PLAIN", "ORNATE")):
            with self.subTest(event=event):
                obs = expedition(hp=6)
                obs.update(event_id=event, event_options=[
                    {"index": 0, "text_key": f"{event}.pages.INITIAL.options.{risk}"},
                    {"index": 2, "text_key": f"{event}.pages.INITIAL.options.{safe}"}])
                self.assertEqual(self.decide([a, b], obs), b)
        obs.update(event_id="NEOW", event_options=[{"index": 0, "relic_id": "RELIC.CURSED_PEARL"},
                                                   {"index": 2, "relic_id": "RELIC.NUTRITIOUS_OYSTER"}])
        self.assertEqual(self.decide([a, b], obs), b)

    def test_removal_and_upgrade_preserve_the_decks_actual_engine(self):
        cards = ["DEFEND_SILENT", "STRIKE_SILENT", "NEUTRALIZE", "DOUBT", "ACCURACY", "BLADE_DANCE"]
        obs = expedition(*cards)
        domain = grid(*cards)
        for i, option in enumerate(domain["options"]):
            option["deck_index"] = i
        obs["pending_choice"] = {"source": "FromDeckGeneric"}
        self.assertEqual(self.decide([domain], obs)["option_indices"], [3])
        domain["options"].pop(3)
        self.assertEqual(self.decide([domain], obs)["option_indices"], [1])
        obs["pending_choice"]["source"] = "FromDeckForUpgrade"
        self.assertEqual(self.decide([domain], obs)["option_indices"], [2])

    def test_class_payoffs_need_sources_in_draft(self):
        for source, payoff in (("TWIN_STRIKE", "INFLAME"), ("BLADE_DANCE", "ACCURACY"),
                               ("COOLHEADED", "DEFRAGMENT"), ("BODYGUARD", "SIC_EM"),
                               ("WROUGHT_IN_WAR", "CONQUEROR"), ("TWIN_SHOT", "NOCK")):
            with self.subTest(payoff=payoff):
                obs = expedition(source)
                obs["pending_choice"] = {"source": "CardReward"}
                self.assertEqual(self.decide([grid("REFLEX", payoff)], obs)["option_indices"], [1])
        obs = expedition("STRIKE_SILENT")
        obs["pending_choice"] = {"source": "CardReward"}
        self.assertEqual(self.decide([grid("ACCURACY", "BACKFLIP")], obs)["option_indices"], [1])

    def test_sealed_grid_builds_defense_and_then_values_shiv_payoff(self):
        obs = expedition()
        obs["pending_choice"] = {"source": "FromSimpleGridForRewards"}
        domain = grid("ACCURACY", "BLADE_DANCE", "BLADE_DANCE", "BACKFLIP", "REGRET", count=3)
        result = self.decide([domain], obs)
        self.assertEqual({domain["options"][i]["entry"] for i in result["option_indices"]},
                         {"ACCURACY", "BLADE_DANCE", "BACKFLIP"})

    def test_sealed_draw_payoff_uses_visible_base_cost_not_x_or_pile_order(self):
        obs = expedition()
        cards = [dict(entry=name, type="Attack", upgrade_level=0, energy_cost={"base": cost, "costs_x": False})
                 for name, cost in (("CLAW", 0), ("BEAM_CELL", 0), ("SCRAPE", 1), ("RIP_AND_TEAR", 1))]
        obs["pending_choice"] = {"source": "FromSimpleGridForRewards", "options": cards}
        domain = grid(*(c["entry"] for c in cards), count=3)
        self.assertEqual(set(self.decide([domain], obs)["option_indices"]), {0, 1, 2})
        cards[1]["energy_cost"]["costs_x"] = True
        self.assertEqual(set(self.decide([domain], obs)["option_indices"]), {0, 1, 3})
        cards.reverse()
        with self.assertRaises(PolicyError):
            self.decide([domain], obs)

    def test_vintage_changes_healthy_route_without_revealing_unknown_rooms(self):
        obs = expedition()
        fight = {"kind": "select_map_node", "row": 1, "col": 2, "point_type": "Monster"}
        unknown = dict(fight, col=0, point_type="Unknown")
        self.assertEqual(self.decide([fight, unknown], obs), unknown)
        obs["run_progress"] = {"modifiers": [{"id": "VINTAGE"}]}
        self.assertEqual(self.decide([fight, unknown], obs), fight)
        obs["state_snapshot"]["run_state"]["players"][0]["current_hp"] = 3
        self.assertEqual(self.decide([fight, unknown], obs), unknown)

    def test_passes_dilution_after_claiming_gold_but_can_still_take_scaling(self):
        obs = expedition(*(["STRIKE_DEFECT", "DEFEND_DEFECT", "COLD_SNAP"] * 7))
        reward = {"reward_index": 3, "kind": "CardReward", "cards": [{"entry": "REGRET", "type": "Curse"},
                  {"entry": "STRIKE_DEFECT", "type": "Attack"}, {"entry": "BALL_LIGHTNING", "type": "Attack"}],
                  "alternatives": [{"card_index": 3, "alternative": "Skip"}]}
        obs["rewards"] = [reward, {"reward_index": 4, "kind": "GoldReward"}]
        claims = [{"kind": "claim_reward", "reward_index": 3, "card_index": i} for i in range(4)]
        gold = {"kind": "claim_reward", "reward_index": 4}
        self.assertEqual(self.decide([PASS, *claims, gold], obs), gold)
        self.assertEqual(self.decide([*claims, PASS], obs), PASS)
        reward["cards"][2] = {"entry": "DEFRAGMENT", "type": "Power"}
        self.assertEqual(self.decide([*claims, PASS], obs), claims[2])
        reward["cards"][2] = {"entry": "INJURY", "type": "Curse"}
        reward["active"] = True
        self.assertEqual(self.decide(claims, obs), claims[3])

    def test_merchant_saves_gold_and_prioritizes_only_removable_curses(self):
        ops = [{"kind": "buy", "entry_id": i, "entry": name, "cost": price}
               for i, (name, price) in enumerate((("REFLEX", 24), ("CARD_REMOVAL", 75), ("ANCHOR", 160)))]
        for curse, wanted in (("NORMALITY", ops[1]), ("ASCENDERS_BANE", ops[2])):
            obs = expedition(curse, "STRIKE_IRONCLAD", gold=175)
            obs["room_view"] = {"entries": [dict(op, category=category)
                                               for op, category in zip(ops, ("Card", "CardRemoval", "Relic"))]}
            self.assertEqual(self.decide([*ops, LEAVE], obs), wanted)
            self.assertEqual(self.decide([ops[0], LEAVE], obs), LEAVE)

    def test_counterfeit_confusion_needs_a_net_energy_saving(self):
        buy = {"kind": "buy", "entry_id": 0, "entry": "FAKE_SNECKO_EYE", "cost": 47}
        for entries, expected in (([("CLAW", 0), ("SCRAPE", 1)], LEAVE),
                                  ([("BEAM_CELL", 0), ("METEOR_STRIKE", 5)], buy)):
            obs = expedition(*(name for name, _ in entries))
            for card, (_, cost) in zip(obs["state_snapshot"]["run_state"]["players"][0]["master_deck"], entries):
                card["energy_cost"] = {"base": cost, "costs_x": False}
            obs["room_view"] = {"entries": [dict(buy, category="Relic")]}
            self.assertEqual(self.decide([buy, LEAVE], obs), expected)

    def test_blitz_takes_cursed_full_heal_only_for_a_rescue(self):
        ops = [{"kind": "buy", "entry_id": i, "entry": name, "cost": 0}
               for i, name in enumerate(("FullHealAndMaxHp", "Relic"))]
        for hp, wanted in ((20, ops[0]), (80, ops[1])):
            obs = expedition(hp=hp)
            obs["room_view"] = {"entries": [dict(op, category="Blitz", is_cursed=i == 0)
                                               for i, op in enumerate(ops)]}
            self.assertEqual(self.decide([*ops, LEAVE], obs), wanted)

    def test_unsupported_or_unsatisfiable_decisions_fail_explicitly(self):
        for policy, actions in (("search", [END]), ("survival", []), ("random_legal", [choice(1, 2, 3)]),
                                ("unknown", [END]), ("survival", [END, END])):
            with self.subTest(policy=policy), self.assertRaises(PolicyError):
                self.decide(actions, policy=policy)
