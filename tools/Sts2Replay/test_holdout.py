from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from . import holdout


class Holdout(unittest.TestCase):
    def test_no_training_feedback_or_missing_character_policy_cell(self):
        plan = holdout._plan(dict(battles=8, runs=330, natural_ratio=.25), 2**64 - 1)
        cells = {(c['config']['character'], c['config']['ascension'], c['policy']) for c in plan['runs']}
        self.assertEqual(cells, {(char, asc, policy) for char in holdout.headless.ALL_CHARACTERS
                                for asc in range(11) for policy in holdout.run_batch._POLICIES})
        self.assertEqual(sum(s['mode'] == 'natural_run' for s in plan['battles']), 2)
        batches = dict(cases=plan['runs'], round_size=16)
        with self.assertRaisesRegex(ValueError, 'feedback'):
            holdout._bindings(plan, batches, [])

    def test_reordered_replaced_and_missing_cases_are_not_admitted(self):
        inputs = holdout._plan(dict(battles=4, runs=2, natural_ratio=.25), 20261227)
        cases = inputs['runs']
        plan = dict(cases=cases, round_size=2)
        specs, errors = holdout.batch_oracle._partition_specs([(x['id'], x) for x in inputs['battles']],
                                                             holdout.scenario_spec.load_catalog())
        self.assertFalse(errors)
        rows = [dict(spec=s) for s in specs]
        for changed in (rows[:-1], rows[::-1], rows + [rows[0]],
                        [dict(spec=dict(specs[0], seed='NEWSEED')), *rows[1:]]):
            with self.subTest(ids=[r['spec']['id'] for r in changed]), self.assertRaisesRegex(ValueError, 'battle schedule'):
                holdout._bindings(inputs, plan, changed)
        with self.assertRaisesRegex(ValueError, 'run schedule'):
            holdout._bindings(inputs, dict(plan, cases=[cases[1]] * 2), rows)

    def test_reuse_crash_resume_and_unpublished_design_rejected(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            holdout._publish(root / 'design.json', {'battles': 4})
            with self.assertRaisesRegex(ValueError, 'published design'):
                holdout.draw(root, '0' * 64)
            self.assertFalse((root / 'draw.json').exists())
            (root / 'runs').mkdir()
            with self.assertRaises(FileExistsError):
                holdout._start(root, 'first', 2)
            (root / 'runs').rmdir()
            with self.assertRaises(FileExistsError):
                holdout._start(root, 'replacement', 2)
            self.assertEqual(holdout.store.read_json(root / 'attempt.json')['inputs'], 'first')
