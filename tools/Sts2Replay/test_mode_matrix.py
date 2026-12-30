import unittest

from . import mode_matrix as modes


class ModeWitnessTests(unittest.TestCase):
    def test_tickboxes_are_not_click_order_or_daily_roll_order(self):
        draft = {'id': 'DRAFT'}
        fool = {'id': 'CHARACTER_CARDS', 'character': 'FOOL'}
        defect = dict(fool, character='DEFECT')
        self.assertEqual(modes._menu([fool, defect, draft]), [draft, defect, fool])
        for invalid in ([draft, {'id': 'INSANITY'}], [draft, {'id': 'SEALED_DECK'}],
                        [defect, defect], [dict(fool, character='RANDOM')], [{'id': 'DEPRECATED_MODIFIER'}]):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                modes._menu(invalid)
        daily = dict(game_mode='Daily', daily_date='2024-02-29')
        opened = dict(game_mode='Daily', ascension=10, is_custom=False, characters=['SILENT'],
                      modifiers=[defect, draft, {'id': 'TERMINAL'}], dominion=None, slots=[2], banes=[1])
        modes._check_opening(daily, opened, False)
        with self.assertRaises(ValueError):
            modes._check_opening(dict(daily, ascension=10), opened, False)
        with self.assertRaises(ValueError):
            modes._check_opening(daily, dict(opened, modifiers=[draft, defect, fool]), False)

    def test_profile_epoch_gates_are_not_the_veteran_defaults(self):
        config = modes.cases('abc', 'profiles', '2024-02-29')['neow']
        for fields in [dict(ascension=1), dict(character='SILENT'), dict(is_custom=True, modifiers=[]),
                       dict(game_mode='Blitz'), dict(game_mode='Dread', ascension=10),
                       dict(ui_unlock_state=dict(config['ui_unlock_state'], discovered_acts=['ACT.UNDERDOCKS']))]:
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                modes._check_config(dict(config, **fields))

    def test_blitz_belt_is_per_seat_and_dread_is_not_standard_ten(self):
        config = dict(game_mode='Blitz', seed='ABC', ascension=2, characters=['SILENT', 'IRONCLAD'])
        opened = dict(game_mode='Blitz', ascension=2, characters=config['characters'], is_custom=False,
                      modifiers=[], dominion=None, hp=[56, 64], max_hp=[70, 80], slots=[2, 2], banes=[0, 0])
        modes._check_opening(config, opened, True)
        with self.assertRaisesRegex(ValueError, 'belt'):
            modes._check_opening(config, dict(opened, slots=[2, 3]), True)
        for mode, dominion in [('Dread', None), ('Standard', 'VANTOM_DOMINION')]:
            with self.assertRaisesRegex(ValueError, 'dominion'):
                modes._check_opening(dict(config, game_mode=mode, ascension=10),
                                     dict(opened, game_mode=mode, ascension=10, dominion=dominion, banes=[1, 1]), True)

    def test_card_alternative_does_not_claim_a_tutorial_deal(self):
        config = modes.cases('abc', 'profiles', '2024-02-29')['tutorial']
        view = {'state': {'player': {'deck': []}, 'point_type': 'Monster'},
                'rewards': [{'cards': [{'entry': c} for c in ('SETUP_STRIKE', 'TREMBLE', 'BLOOD_WALL')]}]}
        skip = dict(kind='claim_reward', reward_index=0, card_index=3)
        frames = [dict(observed=view), dict(action=skip, observed=view)]
        effects = modes._solo_effects(dict(config=config, frames=frames), dict(game_mode='Standard', modifiers=[]))
        self.assertEqual(effects, {})

    def test_offered_grid_is_not_an_acquired_cross_pool_card(self):
        setup = dict(game_mode='Standard', characters=['IRONCLAD'],
                     modifiers=[{'id': 'SEALED_DECK'}, {'id': 'CHARACTER_CARDS', 'character': 'SILENT'}])
        options = [{'entry': 'DAGGER_THROW'}] + [{'entry': 'ANGER'}] * 29
        choice = dict(kind='answer_choice', choice_id=0, min_select=10, max_select=10, options=options)
        frames = [dict(action=None, observed=dict(grant='SEALED_DECK', state={'player': {'deck': []}})),
                  dict(action=dict(kind='choose_event_option'), observed=dict(legal=[choice]))]
        effects = {}
        modes._grants(frames, setup, effects)
        self.assertEqual(effects, {})
        answer = dict(kind='answer_choice', choice_id=0, option_indices=list(range(1, 11)))
        frames.append(dict(action=answer, observed={'state': {'player': {'deck': options[1:11]}}}))
        modes._grants(frames, setup, effects)
        self.assertEqual(effects, {'SEALED_DECK': 2})
        answer['option_indices'] = list(range(10))
        with self.assertRaisesRegex(ValueError, 'did not enter deck'):
            modes._grants(frames, setup, {})
        frames[-1]['observed']['state']['player']['deck'] = options[:10]
        modes._grants(frames, setup, effects)
        self.assertEqual(effects['CHARACTER_CARDS:SILENT'], 2)
