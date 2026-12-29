"""Solo Standard A0, v0.115.0 UI recording HG165GWXRH4F. No game files required."""

import unittest

from . import differential


def decisions():
    # Neow filters Kaleidoscope using the other characters' unlocks too.
    epochs = ["NEOW_EPOCH", "UNDERDOCKS_EPOCH", "OROBAS_EPOCH", "DARV_EPOCH", "ACT2_B_EPOCH", "ACT3_B_EPOCH"]
    for character in ("SILENT", "DEFECT", "REGENT", "NECROBINDER", "FOOL"):
        epochs.extend(f"{character}{i}_EPOCH" for i in range(1, 8))
    for group, start, end in (("IRONCLAD", 2, 7), ("EVENT", 1, 3), ("COLORLESS", 1, 5),
                              ("RELIC", 1, 5), ("POTION", 1, 2)):
        epochs.extend(f"{group}{i}_EPOCH" for i in range(start, end + 1))
    bosses = ("VANTOM THE_INSATIABLE CEREMONIAL_BEAST KNOWLEDGE_DEMON THE_KIN KAISER_CRAB "
              "QUEEN TEST_SUBJECT WATERFALL_GIANT AEONGLASS SOUL_FYSH LAGAVULIN_MATRIARCH")

    def steps(seq, turns):
        actions = [{"kind": "begin"}]
        for turn, plays in enumerate(turns):
            if turn:
                actions.extend(({"kind": "end_turn", "player": 1, "observe": False}, {"kind": "advance_turn"}))
            for index, entry in plays:
                target = 1 if entry in ("BASH", "STRIKE_IRONCLAD") else None
                actions.append({"kind": "play_card", "player": 1, "card": index, "entry": entry, "target": target})
        return [dict(action, stepId=i) for i, action in enumerate(actions, seq)]

    strike, defend = "STRIKE_IRONCLAD", "DEFEND_IRONCLAD"
    return {"mode": "run", "schema": "sts2.run-input.v2", "gameMode": "Standard", "seed": "HG165GWXRH4F", "character": "IRONCLAD",
            "runs": 86, "ascension": 0, "epochs": epochs, "seen": [name + "_BOSS" for name in bosses.split()], "startSeq": 4,
            "ancient": {"seq": 11, "option": 1, "choice": 0, "deck": [8]}, "cleanupSeq": 377,
            "rooms": [{"seq": 23, "col": 4, "row": 1, "rewardsSeq": 153,
                       "steps": steps(34, [[(0, "BASH"), (2, strike)], [(2, strike), (8, strike), (7, strike)], [(0, "BASH")]]),
                       "claims": [{"seq": 155, "reward": 0}, {"seq": 159, "reward": 1, "choice": 1, "index": 1}]},
                      {"seq": 172, "col": 3, "row": 2, "rewardsSeq": 368,
                       "steps": steps(183, [[(4, "SHRUG_IT_OFF"), (3, strike), (1, strike)], [(6, "BASH"), (9, strike)],
                                            [(1, strike), (5, defend), (0, defend)], [(6, "BASH"), (3, strike)]]),
                       "claims": [{"seq": 370, "reward": 0}, {"seq": 372, "reward": 1},
                                  {"seq": 376, "reward": 2, "choice": 2, "index": 3}]}]}


class ContinuousReplayTest(unittest.TestCase):
    def test_reward_carries_into_next_shuffle_and_skip_does_not_add_a_card(self):
        with differential._driver() as run:
            result = run(decisions())
        self.assertIsNone(result.get("error"))
        states = {frame["seq"]: frame["state"] for frame in result["frames"]}
        self.assertEqual(states[172]["draw"][4][:2], [4, 9])
        self.assertEqual(states[153]["player"]["hp"], 79)  # Burning Blood exactly once
        self.assertEqual(states[183]["players"]["1"]["piles"]["Hand"][4], [4, "SHRUG_IT_OFF", 0])
        self.assertFalse(states[376]["success"])
        final = states[377]["player"]
        self.assertEqual((final["gold"], final["hp"], len(final["deck"])), (130, 80, 10))
        self.assertIn("GAMBLERS_BREW", final["potions"])
        self.assertEqual(final["rng"]["Rewards"]["counter"], 24)

    def test_reentering_combat_resets_choices_without_a_second_travel_or_shuffle(self):
        request = decisions()
        room, second = request["rooms"]
        room["restart"] = {"seq": 12, "loadSeq": 20, "steps": [
            dict(step, stepId=i) for i, step in enumerate(room["steps"][:3], 13)]}
        room["claims"][1]["choice"] = 0
        second["claims"][2]["choice"] = 1
        with differential._driver() as run:
            result = run(request)
        self.assertIsNone(result.get("error"))
        states = {f["seq"]: f["state"] for f in result["frames"]}
        self.assertEqual(states[12]["next_choice"], 1)
        self.assertEqual(states[23], dict(states[12], next_choice=0))
        self.assertEqual(states[20]["visited"], states[23]["visited"])
        self.assertEqual(states[20]["floor"] + 1, states[23]["floor"])
        self.assertEqual(states[20]["rng"]["Shuffle"]["counter"] + 1, states[23]["rng"]["Shuffle"]["counter"])
        self.assertEqual(states[377]["player"]["gold"], 130)

    def test_cannot_rewind_a_settled_combat(self):
        request = decisions()
        room = request["rooms"][0]
        room["restart"] = {"seq": 12, "loadSeq": 22, "steps": room["steps"]}
        with differential._driver() as run:
            result = run(request)
        self.assertIn("cannot restart a completed battle", result["error"])

    def test_changing_the_first_pick_invalidates_the_second_combat_play(self):
        request = decisions()
        request["rooms"][0]["claims"][1]["index"] = 0
        with differential._driver() as run:
            result = run(request)
        self.assertIn("expected SHRUG_IT_OFF, found IRON_WAVE", result["error"])
        self.assertEqual(result["frames"][-1]["seq"], 183)
        self.assertEqual(result["frames"][-1]["state"]["players"]["1"]["master_deck"][-1]["entry"], "IRON_WAVE")
