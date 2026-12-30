"""Negative controls for the directed battle response guards."""

from copy import deepcopy
import unittest

from . import relic_combat as rc


def _state(hand, draw=(), discard=()):
    piles = dict(Hand=hand, Draw=list(draw), Discard=list(discard))
    return {'players': {'1': dict(piles=piles, card_state=deepcopy(piles), turn_number=1)}}


class CombatRelicTests(unittest.TestCase):
    def test_chip_needs_the_chosen_instance_and_top_card(self):
        strike, other = [7, rc.STRIKE, 0], [4, rc.STRIKE, 0]
        top, next_card = [2, 'BLUDGEON', 1], [3, 'BLUDGEON', 1]
        before = _state([strike, other], [top, next_card])
        choice = dict(kind='choice', player=1, choice=0, result=dict(type='cards', ids=[7]))
        for after in (_state([other, next_card], [top], [strike]), _state([strike, top], [next_card], [other]),
                      _state([other, top], [next_card])):
            with self.assertRaisesRegex(ValueError, 'discard and replacement'):
                rc._discard(before, after, choice)

    def test_top_needs_an_empty_hand_and_one_draw_not_a_reshuffle(self):
        end = [0, 'DEFLECT', 0]
        first, second = [1, 'BLUDGEON', 1], [3, 'BLUDGEON', 1]
        before = _state([end], [first, second])
        base = _state([], [first, second], [end])
        for after in (_state([second], [first], [end]), _state([first, second], [], [end]), base):
            with self.assertRaisesRegex(ValueError, 'top card'):
                rc._response('UNCEASING_TOP', before, base, after, dict(card=0))

    def test_lighter_requires_the_played_shiv_to_be_enchanted(self):
        before = _state([[10, 'SHIV', 0], [11, 'SHIV', 0]])
        rc._player(before)['card_state']['Hand'] = [dict(enchantment=None), dict(enchantment=['INKY', 1, False, None])]
        base, after = _state([]), _state([])
        for state, hp in ((before, 56), (base, 52), (after, 43)):
            state['creatures'] = {'1': dict(current_hp=hp, block=0)}
        with self.assertRaisesRegex(ValueError, 'not enchanted'):
            rc._response('MYSTIC_LIGHTER', before, base, after, dict(card=10))
        self.assertEqual(rc._response('MYSTIC_LIGHTER', before, base, after, dict(card=11)), ['creatures.1.current_hp'])

    def test_seed_rejects_unchanged_cards_and_collateral_keywords(self):
        base = _state([])
        original = [dict(entry=e, keywords=[]) for e in (rc.DEFEND, rc.DEFEND, rc.STRIKE, rc.DEFEND, 'WOUND')]
        rc._player(base)['card_state']['Hand'] = original
        for count in (0, 3, 5):
            after = deepcopy(base)
            for card in rc._player(after)['card_state']['Hand'][:count]:
                card['keywords'] = ['ethereal']
            with self.assertRaisesRegex(ValueError, 'Ethereal'):
                rc._response('GHOST_SEED', None, base, after, {})

    def test_other_power_is_not_strength(self):
        base, after = _state([]), _state([])
        base['creatures'] = {'0': dict(powers=[])}
        after['creatures'] = {'0': dict(powers=[dict(entry='DEXTERITY_POWER', amount=3)])}
        with self.assertRaisesRegex(ValueError, 'Strength'):
            rc._response('SWORD_OF_JADE', None, base, after, {})

    def test_chip_rejects_different_script_before_translating_choice(self):
        spec = dict(relics=['GAMBLING_CHIP'], action_script=[dict(kind='answer_choice', option_indices=[0])])
        changed = deepcopy(spec)
        changed['action_script'][0]['option_indices'] = [1]
        with self.assertRaisesRegex(ValueError, 'wrong spec'):
            rc._checked(spec, dict(spec=changed, script_matched=1, script_skipped=0), {}, {})


if __name__ == '__main__':
    unittest.main()
