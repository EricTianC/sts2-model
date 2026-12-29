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
        self.assertEqual(totals['signatures'], {'last': 1})
        self.assertEqual(totals['double_boss'], [])
        self.assertEqual(set(totals['statuses'].values()), {1})
