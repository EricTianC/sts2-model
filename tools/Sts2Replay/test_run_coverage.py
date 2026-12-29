"""Exercise the trace fold and evidence boundary separately; no worker required."""

from dataclasses import replace
import json
from pathlib import Path
import unittest

if __package__:
    from . import run_coverage as cov
else:
    import run_coverage as cov


def combat(*, amount=None, blocked=False, relic=0, turn=1, index=1, hp=12):
    powers = [] if amount is None else [{'entry': 'VULNERABLE_POWER', 'amount': amount}]
    return {'phase': 'combat', 'combat_index': index, 'state': {
        'round_number': turn,
        'players': {'1': {'relics': [{'entry': 'AKABEKO', 'display_amount': relic}],
                          'potions': ['FIRE_POTION'], 'piles': {'Hand': [[5, 'BASH', 0]]}}},
        'creatures': {'2': {'current_hp': hp, 'block': 4 if blocked else 0, 'model': 'BYRDONIS',
                            'monster': {'next_move_id': 'SWOOP_MOVE'}, 'powers': powers}}}}


def card(upgrade=0, target=2, stage='Finished'):
    return {'entry_type': f'CardPlay{stage}Entry', 'card_play': {
        'card_id': 'CARD.BASH', 'card_upgrade_level': upgrade, 'combat_card_index': 5,
        'target_combat_id': target, 'target_model_id': 'MONSTER.BYRDONIS'}}


PLAY = {'kind': 'play_card', 'entry': 'BASH', 'hand_index': 0, 'combat_card_index': 5, 'target_id': 2}


def step(scan, seq, before, after, action, *history, predicted=None):
    scan.transition({'seq': seq, 'observed': after, 'action': action, 'differences': [],
                     'predicted': after if predicted is None else predicted}, before,
                    [(i, item) for i, item in enumerate(history, seq - len(history))])


def source(scan, name='r'):
    return cov._Source('run', 'identity', name, name * 64, 'MATCH', tuple(sorted(scan.facts.items())))


class CoverageTests(unittest.TestCase):
    def test_inventory_and_missing_obligations_are_not_positive_evidence(self):
        empty = cov.merge([])
        for family in cov.CATEGORIES:
            metrics = empty['metrics'][family]
            self.assertGreater(metrics['L1'], 0)
            self.assertLessEqual(metrics['L1'], metrics['L0'])
            self.assertEqual([metrics[f'L{i}'] for i in range(2, 7)], [0] * 5)
        missing = empty['missing_branches']
        self.assertIn('base:enemy:blocked', missing['cards']['BASH'])
        self.assertIn('upgraded:enemy:open', missing['cards']['BASH'])
        self.assertIn('move:PECK_MOVE', missing['monsters']['BYRDONIS'])
        self.assertIn('move:WHIP_SLAP_MOVE', missing['monsters']['CORPSE_SLUG'])
        self.assertIn('decrease:turn', missing['powers']['VULNERABLE_POWER'])
        self.assertIn('NEOW', missing['events'])
        self.assertIn('DENSE_VEGETATION', missing['events'])
        self.assertNotIn('stack', missing['powers']['BARRICADE_POWER'])

    def test_presence_intent_and_aborted_action_do_not_become_matches(self):
        scan = cov._Scan()
        state = combat(amount=1)
        step(scan, 2, {}, state, None)
        step(scan, 4, state, state, {'kind': 'discard_potion', 'entry': 'FIRE_POTION'})
        step(scan, 6, state, state, PLAY, card(stage='Started'))
        result = cov._render((source(scan),))
        self.assertEqual(result['metrics']['cards']['L2'], 1)
        self.assertEqual(result['metrics']['cards']['L3'], 0)
        for category in ('monsters', 'powers', 'relics', 'potions'):
            self.assertEqual(result['metrics'][category]['L2'], 0)

    def test_first_difference_closes_prefix_even_if_report_omits_delta(self):
        scan = cov._Scan()
        before, after = combat(), combat(amount=2, relic=1)
        step(scan, 5, before, after, PLAY, card())
        # Type-sensitive comparison, not Python's True == 1.
        step(scan, 9, after, combat(amount=1), PLAY, card(1), predicted=combat(amount=True))
        step(scan, 12, combat(amount=1), combat(), {'kind': 'use_potion', 'entry': 'FIRE_POTION'},
             {'entry_type': 'PotionUsedEntry', 'potion_id': 'POTION.FIRE_POTION', 'target_combat_id': 2})
        report = cov._render((source(scan),))
        bash = report['items']['cards']['BASH']
        self.assertIn('L5', bash['levels'])
        self.assertIn('relics:AKABEKO:state_change', bash['interactions'])
        self.assertIn('powers:VULNERABLE_POWER:apply', bash['interactions'])
        self.assertEqual(bash['matched']['base'][1], 4)
        self.assertIn('upgraded', bash['native'])
        self.assertNotIn('upgraded', bash['matched'])
        self.assertNotIn('remove', report['items']['powers']['VULNERABLE_POWER']['matched'])
        self.assertEqual(report['metrics']['potions']['L2'], 1)
        self.assertEqual(report['metrics']['potions']['L3'], 0)
        self.assertEqual(report['metrics']['cards']['L6'], 0)

    def test_qualified_merges_do_not_cross_product_upgrade_and_target(self):
        def play(name, blocked, upgraded, target=2):
            scan = cov._Scan()
            step(scan, 3, combat(blocked=blocked), combat(), PLAY, card(upgraded, target))
            return cov._render((source(scan, name),))
        a, b = play('a', False, 0), play('b', True, 1)
        partial = cov.merge([a, b, a, play('c', False, 1, target=3)])
        self.assertEqual(partial['missing_branches']['cards']['BASH'],
                         ['base:enemy:blocked', 'upgraded:enemy:open'])
        self.assertNotIn('L4', partial['items']['cards']['BASH']['levels'])
        full = cov.merge([partial, play('d', True, 0), play('e', False, 1)])
        self.assertIn('L4', full['items']['cards']['BASH']['levels'])
        self.assertNotIn('L5', full['items']['cards']['BASH']['levels'])
        self.assertNotIn('BASH', full['missing_branches']['cards'])
        hints = cov.priorities(full)
        self.assertLess(hints['cards']['BASH'], hints['cards']['DEFEND_IRONCLAD'])
        self.assertEqual(hints['targeted']['cards:BASH:BYRDONIS'], 0)
        self.assertEqual(hints['cards_upgraded']['BASH'], 0)
        base = cov.priorities(a)
        self.assertGreater(base['cards_upgraded']['BASH'], base['cards_base']['BASH'])
        self.assertEqual(cov.merge([a, b, a]), cov.merge([b, a]))

    def test_power_lifecycle_excludes_death_cleanup_and_reused_creature_ids(self):
        active = combat(amount=2)
        for other in (combat(hp=0), combat(index=2), {'state': {}}):
            self.assertNotIn(('powers', 'VULNERABLE_POWER', 'remove'), list(cov._effects(active, other)))
        scan = cov._Scan()
        step(scan, 4, combat(), active, {'kind': 'end_turn'},
             {'entry_type': 'MonsterPerformedMoveEntry', 'monster_id': 'MONSTER.BYRDONIS',
              'monster_combat_id': 2, 'move': {'id': 'PECK_MOVE'}},
             {'entry_type': 'PowerReceivedEntry', 'power_id': 'POWER.VULNERABLE_POWER', 'applier_combat_id': 2})
        step(scan, 5, active, combat(amount=3), PLAY)
        step(scan, 6, combat(amount=3), combat(amount=2, turn=2), {'kind': 'end_turn'})
        step(scan, 7, combat(amount=2, turn=2), combat(turn=2), {'kind': 'end_turn'})
        result = cov._render((source(scan),))
        self.assertIn('L4', result['items']['powers']['VULNERABLE_POWER']['levels'])
        monster = result['items']['monsters']['BYRDONIS']
        self.assertIn('L5', monster['levels'])
        self.assertNotIn('move:SWOOP_MOVE', monster['matched'])

    def test_event_path_is_not_an_alternative_and_pickup_is_not_activation(self):
        scan = cov._Scan()
        event = {'phase': 'event', 'coord': {'col': 1, 'row': 2}, 'event': 'DENSE_VEGETATION',
                 'legal': [{'kind': 'choose_event_option', 'index': i} for i in range(2)],
                 'state': {'player': {'relics': []}}}
        step(scan, 1, {'coord': None, 'state': {}}, event,
             {'kind': 'select_map_node', 'col': 1, 'row': 2, 'point_type': 'Unknown'})
        step(scan, 2, event, event, event['legal'][1])
        step(scan, 3, event, {'state': {'player': {'relics': [{'entry': 'ANCHOR'}]}}}, event['legal'][0])
        result = cov._render((source(scan),))
        self.assertIn('state_change', result['missing_branches']['relics']['ANCHOR'])
        self.assertIn('L5', result['items']['relics']['ANCHOR']['levels'])
        self.assertIn('resolved:combat', result['missing_branches']['rooms']['Unknown'])
        self.assertIn('option:0', result['missing_branches']['events']['DENSE_VEGETATION'])
        self.assertIn('option:1/0', result['items']['events']['DENSE_VEGETATION']['matched'])
        self.assertNotIn('L4', result['items']['events']['DENSE_VEGETATION']['levels'])
        options = cov.priorities(result)['event_options']
        self.assertNotIn('DENSE_VEGETATION:0', options)
        self.assertEqual(options['DENSE_VEGETATION:1'], 0)

    def test_battle_victory_cleanup_does_not_verify_power_removal(self):
        before = combat(amount=2)
        actual = {**combat()['state'], 'outcome': 'victory'}
        predicted = {**before['state'], 'outcome': 'victory'}
        frame = cov._battle_frame({'observed': actual, 'predicted': predicted,
                                   'seq': 11, 'differences': []}, before, [PLAY])
        scan = cov._Scan()
        scan.transition(frame, before, [(10, card())])
        result = cov._render((source(scan),))
        self.assertEqual(result['metrics']['cards']['L3'], 1)
        self.assertEqual(result['metrics']['powers']['L3'], 0)
        self.assertEqual(result['metrics']['cards']['L5'], 0)

    def test_witness_requires_fresh_capture_and_same_effects_not_just_actions(self):
        scan = cov._Scan()
        step(scan, 2, combat(), combat(amount=2), PLAY, card())
        first, second = source(scan, 'a'), source(scan, 'b')
        report = {'capture_id': 'a', 'config': {'seed': 'RUN'}, 'actions': [PLAY], 'outcome': 'defeat',
                  'frames': [{'step': 1, 'action': PLAY, 'observed': combat(amount=2), 'predicted': combat(amount=2)}]}
        replay = {**report, 'capture_id': 'b'}
        changed = {**replay, 'frames': [{**replay['frames'][0], 'observed': combat(amount=3)}]}
        for alternate, evidence in ((report, second), (changed, second), (replay, first),
                                    (replay, replace(second, identity='stale')),
                                    (replay, replace(second, digest=first.digest)),
                                    (replay, replace(second, status='TRUNCATED')),
                                    (replay, replace(second, facts=()))):
            with self.assertRaises(cov.CoverageError):
                cov._verify_witness(report, alternate, first, evidence)
        cov._verify_witness(report, replay, first, second)
        stable = cov._render((replace(first, witnesses=((second.run_id, second.digest),)),))
        self.assertEqual(stable['metrics']['cards']['L6'], 1)
        self.assertEqual(stable['metrics']['cards']['L4'], 0)
        self.assertEqual(stable['metrics']['relics']['L6'], 0)

    def test_rejects_specs_and_aggregate_forgery_and_mixed_sources(self):
        spec = {'mode': 'constructed_combat', 'draw_order': ['BASH'], 'trace_path': 'absent',
                'verified_coverage': {'cards_played_base': ['BASH']}}
        with self.assertRaises(cov.CoverageError):
            cov.collect(spec)
        with self.assertRaises(cov.CoverageError):
            cov.collect_battle(spec, trace_path=Path('absent'))
        empty = cov.merge([])
        empty['metrics']['cards']['L6'] = 1
        self.assertEqual(cov.merge([empty])['metrics']['cards']['L6'], 0)
        with self.assertRaises(cov.CoverageError):
            cov.merge([json.loads(json.dumps(empty))])
        run = source(cov._Scan())
        for other in (replace(run, identity='stale'), replace(run, origin='battle')):
            with self.assertRaises(cov.CoverageError):
                cov.merge([cov._render((run,)), cov._render((other,))])


if __name__ == '__main__':
    unittest.main()
