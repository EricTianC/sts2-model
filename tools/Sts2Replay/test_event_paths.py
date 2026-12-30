"""Event trace fold tests; the public collector always requires live re-admission."""
import unittest

if __package__:
    from . import event_paths as ep
else:
    import event_paths as ep


def frame(step, phase, action=None, *, hp=60, **view):
    player = dict(character='IRONCLAD', gold=100, hp=hp, max_hp=80, deck=[], relics=[], potions=[])
    return dict(step=step, seq=10 * step + 1, action=action,
                observed=dict(phase=phase, floor=3, act=1, terminal=None,
                              state=dict(player=player, act='HIVE', room_cursors={'events': 1}), **view))


def native(*options, chosen=None, locked=()):
    page = [dict(index=i, text_key=name, is_locked=i in locked, relic_id=None) for i, name in enumerate(options)]
    actions = [dict(kind='choose_event_option', event_id='E', index=o['index'], text_key=o['text_key'], entry=None)
               for o in page if not o['is_locked']]
    obs = dict(room_view=None, event_id='E', event_options=page)
    receipt = (dict(event_id='EVENT.E', chosen_option_index=chosen[0], text_key=chosen[1], relic_id=None)
               if chosen else None)
    return dict(observation=obs, legal_actions=dict(actions=actions)), receipt, 'EVENT.E'


class EventPathTests(unittest.TestCase):
    def test_locked_gap_and_nested_same_index_require_matching_native_receipts(self):
        start = frame(0, 'event', event='E')
        turn = frame(1, 'event', dict(kind='choose_event_option', index=1), event='E')
        end = frame(2, 'map', dict(kind='choose_event_option', index=1), hp=49)
        first = native('BLOCKED', 'RISK', locked=(0,))
        second = native('EXIT', 'CONTINUE', chosen=(1, 'RISK'))
        last = native(chosen=(1, 'CONTINUE'))
        self.assertEqual(ep._extract([start, turn], [first, second]), [])
        visit, = ep._extract([start, turn, end], [first, second, last])
        self.assertEqual(visit['path'], ['RISK', 'CONTINUE'])
        self.assertEqual(visit['delta'], {'hp': -11})
        self.assertEqual(ep._forks([{'report': 'x', 'visits': [visit]}]),
                         [dict(report='x', step=1, index=0, text_key='EXIT')])
        with self.assertRaisesRegex(ValueError, 'selection'):
            ep._extract([start, turn, end], [first, second, native(chosen=(1, 'RISK'))])

    def test_additional_choice_and_distinct_results_only_after_commit(self):
        domain = dict(kind='answer_choice', options=[dict(entry='STRIKE', deck_index=i) for i in range(2)])
        start = frame(0, 'ancient', event='E')
        pending = frame(1, 'choice', dict(kind='choose_event_option', index=0), legal=[domain])
        answer = dict(kind='answer_choice', choice_id=7, option_indices=[1])
        rows = [native('RELIC'), native(chosen=(0, 'RELIC')), native()]
        self.assertEqual(ep._extract([start, pending], rows[:2]), [])
        visits = [ep._extract([start, pending, frame(2, 'map', answer, hp=hp)], rows)[0] for hp in (60, 65)]
        self.assertEqual(visits[0]['answers'][0]['picked'], [dict(entry='STRIKE', deck_index=1)])
        summary = ep._summary([dict(status='TRUNCATED', identity='pair', matched_options={}, visits=visits)], {'E': {}})
        self.assertEqual(summary['events']['E'], dict(matched_options=0, settled_paths=1, multiple_outcomes=1))

    def test_event_shop_is_not_an_option_and_entry_alone_is_not_a_purchase(self):
        row = native()
        row[0]['observation']['room_view'] = {'kind': 'Event'}
        opening = frame(0, 'shop', stock=[dict(entry_id=4)])
        leave = dict(kind='leave_room')
        self.assertEqual(ep._extract([opening, frame(1, 'map', leave)], [row, native()]), [])
        sale = frame(1, 'shop', dict(kind='buy', entry_id=4, entry='FAKE_ANCHOR', cost=45), stock=[])
        end = frame(2, 'map', leave)
        with self.assertRaisesRegex(ValueError, 'purchase'):
            ep._extract([opening, sale, end], [row, row, native()])
        for f in (sale, end):
            f['observed']['state']['player'].update(gold=55, relics=[dict(entry='FAKE_ANCHOR')])
        visit, = ep._extract([opening, sale, end], [row, row, native()])
        self.assertEqual(visit['path'], ['buy:FAKE_ANCHOR'])
        self.assertEqual(visit['pages'], [])

    def test_alternative_then_card_uses_each_preceding_native_menu(self):
        start = frame(0, 'ancient', event='E')
        card = {'entry': 'CLAW', 'upgrade': 0}
        rewards = [dict(cards=[card])]
        offer = frame(1, 'rewards', dict(kind='choose_event_option', index=0), rewards=rewards)
        skip = frame(2, 'rewards', dict(kind='claim_reward', reward_index=0, card_index=1), rewards=rewards)
        take = frame(3, 'map', dict(kind='claim_reward', reward_index=0, card_index=0))
        menu = native(chosen=(0, 'CARDS'))
        alt = dict(card_index=1, alternative='Skip')
        menu[0]['observation']['rewards'] = [dict(alternatives=[alt])]
        menu[0]['legal_actions']['actions'] = [dict(kind='claim_reward', reward_index=0, **alt)]
        rows = [native('CARDS'), menu, native(), native()]
        visit, = ep._extract([start, offer, skip, take], rows)
        self.assertEqual(visit['claims'], [{'step': 2, 'picked': {'alternative': 'Skip'}},
                                           {'step': 3, 'picked': {'card': card}}])
        alt['alternative'] = 'REROLL'
        with self.assertRaisesRegex(ValueError, 'reward alternative'):
            ep._extract([start, offer, skip, take], rows)

    def test_claimed_audit_cannot_promote_untrusted_reports(self):
        with self.assertRaisesRegex(ep.run_coverage.CoverageError, 'untrusted run'):
            ep._collect({'status': 'TRUNCATED', 'trace_path': 'fake.sts2rec', 'audit': {'trusted': True}}, 'fake')


if __name__ == '__main__':
    unittest.main()
