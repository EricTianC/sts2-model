from itertools import product
from pathlib import Path
import tempfile
import unittest

from tools.Sts2Replay import headless, run_batch


class NaturalBatchTests(unittest.TestCase):
    def test_cycle_extends_without_changing_earlier_games(self):
        cycle = run_batch.schedule(707, 66)
        self.assertEqual(run_batch.schedule(707, 500)[:66], cycle)
        profiles = [(r['config']['character'], r['config']['ascension']) for r in cycle]
        self.assertCountEqual(profiles, product(headless.ALL_CHARACTERS, range(11)))
        self.assertEqual(len({r['config']['seed'] for r in cycle}), 66)
        self.assertNotEqual(cycle[0]['config'], run_batch.schedule(708, 1)[0]['config'])

    def test_resume_refuses_changed_policy_feedback(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / 'feedback.json'
            weights = {'rooms': {'Elite': 1}, 'cards_base': {'CLAW': 4}}
            run_batch._pin(target, weights)
            for value in (2, True, 1.0):
                with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'feedback changed'):
                    run_batch._pin(target, {**weights, 'rooms': {'Elite': value}})
            run_batch._pin(target, dict(reversed(weights.items())))

    def test_decision_counts_start_after_reset_and_stop_before_a_failed_action(self):
        choice = {'kind': 'choose_event_option', 'index': 0}
        enter = {'kind': 'select_map_node', 'point_type': 'Monster'}
        frames = []
        report = dict(id='opening', audit={'trusted': True}, status='TRUNCATED', policy='survival',
                      config={'character': 'REGENT', 'ascension': 4}, actions=[], frames=frames,
                      outcome=None, error=None, first_divergence=None)

        def observe(phase, action, *, supported=True):
            if action is not None:
                report['actions'].append(action)
            view = {'phase': phase, 'act': 0}
            frames.append(dict(action=action, observed=view, predicted=view if supported else None, differences=[]))
            return run_batch._totals([run_batch._row(report)])

        self.assertEqual(observe('ancient', None)['matched_decisions'], 0)
        self.assertEqual(observe('map', choice)['matched_decisions'], 1)
        report.update(status='UNSUPPORTED', error='unknown encounter')
        prefix = observe('combat', enter, supported=False)
        self.assertEqual(prefix['matched_decisions'], 1)
        self.assertEqual(prefix['matched_phases'], {'map': 1})
        self.assertEqual(prefix['terminal'], {})

    def test_failing_final_frame_cannot_claim_a_second_boss_or_win(self):
        rows = []
        for index, status in enumerate(run_batch.run_differential.STATUSES):
            row = dict(id=str(index), status=status, outcome='victory', act=2, policy='survival',
                       audit={'trusted': status not in ('ORACLE_ERROR', 'UNTRUSTED')},
                       matched_phases={'map': 3}, config={'character': 'SILENT', 'ascension': 10}, final_bosses=[])
            if status == 'DIVERGED':
                row['signature'] = 'last'
                row['final_bosses'] = ['FIRST']
            rows.append(row)
        totals = run_batch._totals(rows)
        self.assertEqual(totals['terminal'], {'victory': 1})
        self.assertEqual(totals['ascensions'], {'10': len(rows)})
        self.assertEqual(totals['signatures'], {'last': 1})
        self.assertEqual(totals['double_boss'], [])
        self.assertEqual(set(totals['statuses'].values()), {1})
