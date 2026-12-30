"""Decision-boundary receipts: never count a targeting intent or a paused card as a completed play."""

import unittest

from . import party_coverage as coverage


def _seat(seat, combat_id, **state):
    combat = dict(combat_id=combat_id, energy=3, stars=0, hand=[], draw=[], discard=[], exhaust=[], play=[],
                  powers=[], orbs=[], pets=[], ready=False)
    combat.update(state)
    return dict(seat=seat, hp=40, block=0, legal=[], combat=combat)


def _frame(n, *players):
    return dict(sync=dict(next_action_id=n), combat=dict(round=1), players=players)


class PartyReceiptTests(unittest.TestCase):
    def test_ally_selection_requires_the_actual_instance_to_finish(self):
        card = dict(target_type='AnyAlly', card_type='Skill')
        action = dict(seat=1, target_id=7, entry='BELIEVE_IN_YOU', hand_index=1, combat_card_index=4)
        left, right = [3, action['entry'], 0], [4, action['entry'], 1]
        before = _frame(2, _seat(0, 7), _seat(1, 8, hand=[left, right]))
        for after in (_frame(3, _seat(0, 7), _seat(1, 8, hand=[right], discard=[left])),
                      _frame(3, _seat(0, 7), _seat(1, 8, hand=[left], play=[right]))):
            self.assertIsNone(coverage._play(card, action, before, after))
        after = _frame(3, _seat(0, 7, energy=4), _seat(1, 8, hand=[left], discard=[right]))
        with self.assertRaises(ValueError):
            coverage._play(card, dict(action, target_id=8), before, after)
        result = coverage._play(card, action, before, after)
        self.assertEqual(result['upgrade'], 1)
        self.assertEqual(result['target_seat'], 0)
        self.assertEqual(result['teammates'], [dict(seat=0, gains={'energy': [3, 4]}, effects={})])

    def test_post_play_upgrade_on_a_transferred_card_is_not_retroactive(self):
        card = dict(target_type='AnyEnemy', card_type='Attack')
        action = dict(seat=0, target_id=2, entry='THE_BALL', hand_index=0, combat_card_index=5)
        before = _frame(3, _seat(0, 0, hand=[[5, 'THE_BALL', 0]]), _seat(1, 1))
        after = _frame(4, _seat(0, 0), _seat(1, 1, draw=[[5, 'THE_BALL', 1]]))
        for view, hp in ((before, 40), (after, 30)):
            view['combat']['enemies'] = [dict(combat_id=2, hp=hp, block=0, powers=[])]
        play = coverage._play(card, action, before, after)
        self.assertEqual((play['upgrade'], play['result_seat']), (0, 1))

    def test_power_disappearance_and_teammate_effect_are_distinct(self):
        card = dict(target_type='AnyAlly', card_type='Power')
        action = dict(seat=0, target_id=3, entry='SOULBOUND', hand_index=0, combat_card_index=6)
        before = _frame(1, _seat(0, 2, hand=[[6, 'SOULBOUND', 0]]), _seat(1, 3))
        after = _frame(2, _seat(0, 2), _seat(1, 3))
        self.assertIsNone(coverage._play(card, action, before, after))
        after['players'][1]['combat']['powers'].append(dict(entry='SOULBOUND_POWER', amount=1))
        result = coverage._play(card, action, before, after)
        self.assertEqual(result['amounts'], [[0, 0], [0, 1]])
        self.assertEqual(result['teammates'][0]['gains'], {})

    def test_scroll_counts_the_committed_deck_not_the_offer(self):
        entries = ['FADE', 'HUDDLE_UP', 'COORDINATE']
        ledger = coverage.Ledger(dict.fromkeys(entries), 0)
        choose = dict(kind='choose_event_option', seat=0, index=0)
        reply = dict(kind='answer_choice', seat=0, choice_id=0, option_indices=[2])
        old = dict(seat=0, legal=[choose], event=dict(shared=False, options=['MASSIVE_SCROLL']), relics=[], deck=[])
        menu = dict(kind='answer_choice', choice_id=0, min_select=0, max_select=1,
                    options=[dict(entry=entry, upgrade=0) for entry in entries])
        waiting = dict(seat=0, legal=[menu], choice=dict(source='FromChooseACardScreen'), relics=['MASSIVE_SCROLL'])
        pending = dict(players=[waiting], combat=None)
        ledger._step(1, choose, pending, dict(players=[old], combat=None), pending)
        self.assertNotIn('picked', ledger.events[0])
        wrong = dict(players=[dict(seat=0, legal=[], relics=['MASSIVE_SCROLL'], deck=[['FADE', 0]])], combat=None)
        with self.assertRaisesRegex(ValueError, 'committed deck'):
            ledger._step(2, reply, wrong, pending, wrong)
        self.assertNotIn('picked', ledger.events[0])

    def test_mend_during_smith_separates_intermediate_hp_from_committed_reply(self):
        ledger = coverage.Ledger({}, 0)
        menu = dict(kind='answer_choice', choice_id=2, options=[dict(combat_card_index=None)])
        target = dict(seat=0, legal=[menu], next_choice_id=3)
        other = dict(seat=1, legal=[], hp=73, next_choice_id=1)
        paused = dict(combat=None, players=[target, other])

        def native(hp):
            return dict(observation=dict(players=[dict(hp=hp), other]))

        ledger.frame(0, None, native(63), paused)
        ledger.frame(1, dict(kind='rest', seat=1, option='MEND', target_seat=0), native(66), paused)
        event, = ledger.events
        self.assertEqual(event['native_hp'], [63, 66])
        self.assertNotIn('hp', event)
        self.assertNotIn('resolved', event)
        resolved = dict(combat=None, players=[dict(target, legal=[], hp=66), other])
        ledger.frame(2, dict(kind='answer_choice', seat=0, choice_id=2, option_indices=[0]), native(66), resolved)
        self.assertEqual((event['kind'], event['resolved'], event['committed_hp']), ('mend_while_paused', 2, 66))

    def test_remote_choice_waits_for_the_receiver_and_the_selected_instance(self):
        tutor, draw = [19, 'TUTOR', 1], [14, 'CHARGE_BATTERY', 0]
        act = dict(kind='play_card', seat=1, target_id=2, entry=tutor[1], hand_index=0, combat_card_index=tutor[0])
        reply = dict(kind='answer_choice', seat=0, choice_id=1, option_indices=[0])
        before = _frame(3, _seat(0, 2, draw=[draw]), _seat(1, 3, hand=[tutor]))
        waiting = _frame(5, _seat(0, 2, draw=[draw]), _seat(1, 3, discard=[tutor]))
        waiting['players'][0]['legal'] = [dict(kind='answer_choice', choice_id=1, options=[dict(combat_card_index=14)])]
        for received in (14, 15):
            ledger = coverage.Ledger({'TUTOR': dict(target_type='AnyAlly', card_type='Skill', plays=[])}, 0)
            ledger._step(9, act, {}, before, waiting)
            plays = ledger.cards['TUTOR']['plays']
            self.assertFalse(plays)
            after = _frame(6, _seat(0, 2, hand=[[received, draw[1], 0]]), _seat(1, 3, discard=[tutor]))
            ledger._step(10, reply, {}, waiting, after)
            self.assertEqual([(p['received'], p['upgrade']) for p in plays], [([14], 1)] if received == 14 else [])
