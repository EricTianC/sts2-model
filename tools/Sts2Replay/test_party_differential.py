"""Party protocol edge cases: local choice IDs, concrete targets and peer evidence."""

import argparse
import unittest

from . import party_differential as party


class PartyProtocolTests(unittest.TestCase):
    def test_lobby_date_owns_every_roll_but_not_the_number_of_peers(self):
        parser = argparse.ArgumentParser()
        party.run_differential.lobby_options(parser)
        parser.add_argument("--characters", nargs="+")
        parser.add_argument("--player-count", type=int)

        def lobby(*args):
            return party.run_differential.lobby_input(parser.parse_args(args), party=True)

        daily = ("--daily-date", "2024-02-29", "--player-count", "3")
        self.assertEqual(lobby(*daily), dict(game_mode="Daily", daily_date="2024-02-29", player_count=3))
        pair = ("--seed", "PLAY", "--characters", "DEFECT", "DEFECT")
        mods = ("--modifier", "character_cards:silent")
        self.assertEqual(lobby(*pair, "--game-mode", "Blitz", "--ascension", "5", *mods),
                         dict(seed="PLAY", game_mode="Blitz", ascension=5, characters=["DEFECT", "DEFECT"],
                              is_custom=True, modifiers=[dict(id="CHARACTER_CARDS", character="SILENT")]))
        for invalid in [daily[:2], (*daily, *mods), (*daily, "--ascension", "0"), (*daily, *pair[2:]),
                        (*pair, *daily[2:]), (*pair, "--game-mode", "Blitz", "--ascension", "6"),
                        (*pair, *mods, *mods), (*pair, "--game-mode", "Dread", "--ascension", "0")]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                lobby(*invalid)
    def test_wax_and_returned_cards_keep_their_kind_until_claimed(self):
        offer = dict(kind="RelicReward", entry="POTION_BELT", pending=True)
        with self.assertRaises(party.Untrusted):
            party._reward(offer)
        self.assertEqual(party._reward(dict(offer, is_wax=True)), {"wax_relic": "POTION_BELT"})
        self.assertEqual(party._reward(dict(offer, is_wax=False)), {"relic": "POTION_BELT"})
        self.assertIsNone(party._reward(dict(offer, pending=False)))
        returned = dict(kind="SpecialCardReward", pending=True, entry="ZAP", upgrade_level=1)
        self.assertEqual(party._reward(returned), {"special_card": ["ZAP", 1]})

    def test_attack_exits_an_escalating_event_instead_of_killing_a_seat(self):
        actor = {"event": {"entry": "ABYSSAL_BATHS", "options": ["LINGER", "EXIT_BATHS"], "vote": None}}
        actions = [(0, {"kind": "choose_event_option", "index": i}, {}) for i in range(2)]
        selected = party._choose({"players": [actor]}, actions, "attack", False)
        self.assertEqual(selected, {"seat": 0, "kind": "choose_event_option", "index": 1})
    def test_simultaneous_choice_zero_is_scoped_to_the_owner(self):
        def choice(seat, cards):
            options = [{"entry": "STRIKE_IRONCLAD", "upgrade_level": 0, "option_index": i,
                        "deck_index": None, "combat_card_index": n} for i, n in enumerate(cards)]
            return {"seat": seat, "kind": "answer_choice", "choice": {
                "choice_id": 0, "min_select": 1, "max_select": 2, "options": options}}

        rows = [choice(0, [2, 3]), choice(1, [12, 16, 18])]
        bindings = [(row["seat"], party._domain(row), row) for row in rows]
        view = {"players": [{"legal": [domain]} for _, domain, _ in bindings]}
        spec = {"seat": 1, "kind": "answer_choice", "choice_id": 0, "option_indices": [2, 0]}
        action, command = party._bind(view, bindings, spec)
        self.assertEqual(command, {**rows[1], "option_indices": [2, 0]})
        self.assertEqual(action, spec)
        for bad in (dict(spec, seat=0), dict(spec, choice_id=1), dict(spec, option_indices=[0, 0])):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                party._bind(view, bindings, bad)

    def test_mend_and_card_targets_are_not_interchangeable(self):
        raw = {"seat": 1, "kind": "rest", "option": "MEND", "index": 2}
        rows = [{**raw, "target_seat": i} for i in (0, 2)]
        bindings = [(1, party._domain(row), row) for row in rows]
        view = {"players": [{"legal": []}, {"legal": [a for _, a, _ in bindings]}, {"legal": []}]}
        spec = {"seat": 1, "kind": "rest", "option": "MEND"}
        _, command = party._bind(view, bindings, dict(spec, target_seat=0))
        self.assertEqual(command, rows[0])
        for bad in (spec, dict(spec, target_id=2), dict(spec, target_seat=False), dict(spec, target_seat=1)):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                party._bind(view, bindings, bad)

    def test_missing_or_desynchronized_client_cannot_count_as_a_match(self):
        sync = {"net_type": "Host", "combat_sync_enabled": True, "net_ids": [1, 2, 3], "connected_peers": 2,
                "health": [{"healthy": True}] * 3, "checksums": [7, 7, 7]}
        players = [{"seat": i, "net_id": i + 1} for i in range(3)]
        for bad in ({"checksums": []}, {"checksums": [7, 7]}, {"checksums": [7, 7, 8]},
                    {"combat_sync_enabled": False}, {"connected_peers": 1},
                    {"health": [{"healthy": True}, {"healthy": False}, {"healthy": True}]}):
            with self.subTest(bad=bad), self.assertRaises(party.Untrusted):
                party._peers({"sync": {**sync, **bad}, "players": players, "combat": {"round": 2}}, 3)
