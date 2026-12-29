"""Archive admission and change scoping without launching either engine."""
from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from tools.Sts2Replay import campaign_store, recording, version_impact as impact
from tools.Sts2Replay.test_oracle_audit import _SPEC, _trace


def _diff(*keys):
    def identity(commit, digest):
        return {'schemaVersion': 2, 'versions': {'AssemblyInformationalVersion': '0.1.0+' + commit},
                'sourceFiles': 3934, 'sourceSha256': digest * 64}

    old = identity('5b7e59a8', '1')
    return {'schema': 'sts2.version-diff.v1', 'legacy': False, 'old': old,
            'new': identity('01234567', '2') if keys else old, 'widen': [],
            'changes': [{'area': 'Body', 'key': key, 'changeType': 'changed'} for key in keys]}


class VersionImpactTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / 'campaign'
        self.batch = self.root / 'rounds' / 'one'
        self.batch.mkdir(parents=True)
        meta = campaign_store.init_campaign(self.root, offline_identity=_trace()[0]['version_metadata'])
        self.rows = []
        self.round = {'round_label': 'one', 'source_batch_dir': str(self.batch)}
        meta['rounds'] = [self.round]
        self.meta = meta

    def add_battle(self, name, stage, *, claimed=None):
        events = _trace()
        history = events[5]['payload']['history_entry']
        history.update(entry_type=f'CardPlay{stage}Entry', card_play={'card_id': 'CARD.BASH', 'card_upgrade_level': 1})
        trace = self.batch / (name + '.sts2rec')
        with trace.open('wb') as out:
            recording.write_v2_stream(((json.dumps(e, separators=(',', ':')) + '\n').encode() for e in events), out)
        spec = dict(_SPEC, id=name)
        self.rows.append({**{k: spec[k] for k in ('id', 'character', 'mode', 'seed')}, 'spec': spec,
                          'status': 'MATCH', 'stop_reason': 'terminal', 'coverage': claimed or {}, 'trace_path': trace.name})
        return trace

    def publish(self):
        results = self.batch / 'results.jsonl'
        results.write_text(''.join(json.dumps(r) + '\n' for r in self.rows), encoding='utf-8')
        self.round.update(batch_id=campaign_store.digest(results), scenarios=len(self.rows))
        campaign_store.write_json(self.root / 'campaign.json', self.meta)

    def test_finished_play_not_deck_or_aborted_play_is_execution(self):
        self.add_battle('started', 'Started')
        self.add_battle('finished', 'Finished')
        self.publish()
        files = {p: campaign_store.digest(p) for p in self.root.rglob('*') if p.is_file()}
        plan = impact.assess(_diff('Card:BASH', 'Card:STRIKE_IRONCLAD'), self.root)
        self.assertEqual(plan['missing_execution'], ['Card:STRIKE_IRONCLAD'])
        finished, started = plan['selected']
        self.assertEqual((finished['id'], finished['execution']['Card:BASH']['play']), ('finished', 6))
        self.assertEqual((started['id'], started['execution']), ('started', {}))
        self.assertTrue(plan['stale_for_target'])
        self.assertFalse(plan['stale_baseline'])
        self.assertEqual(files, {p: campaign_store.digest(p) for p in self.root.rglob('*') if p.is_file()})

    def test_no_change_does_not_require_corpus_and_unknown_engine_change_does(self):
        trace = self.add_battle('played', 'Finished')
        self.publish()
        change = _diff('Card:ANGER')
        self.assertEqual(impact.assess(change, self.root)['selected'], [])
        change['changes'].append({'area': 'Unmapped', 'key': 'Hook.cs', 'changeType': 'changed'})
        wide = impact.assess(change, self.root)
        self.assertEqual([s['id'] for s in wide['selected']], ['played'])
        self.assertTrue(any(i.get('origin') == 'run' for i in wide['issues']))
        trace.unlink()
        self.assertEqual(impact.assess(_diff(), self.root)['status'], 'NO_CHANGE_DETECTED')
        missing = impact.assess(change, self.root)
        self.assertEqual(missing['status'], 'INCOMPLETE')
        self.assertTrue(any(i.get('id') == 'played' for i in missing['issues']))

    def test_claimed_coverage_cannot_override_evidence_or_version_lock(self):
        self.add_battle('claimed', 'Finished', claimed={'cards_played_base': ['ANGER']})
        self.publish()
        plan = impact.assess(_diff('Card:ANGER'), self.root)
        self.assertEqual(plan['selected'], [])
        self.assertEqual(plan['missing_execution'], ['Card:ANGER'])
        self.meta['oracle']['game_commit'] = '89abcdef'
        self.publish()
        stale = impact.assess(_diff('Card:BASH'), self.root)
        self.assertTrue(stale['stale_baseline'])
        self.assertEqual(stale['selected'], [])
        self.assertTrue(any('version lock' in i['error'] for i in stale['issues']))

    def test_move_substitution_and_upgrade_drift_do_not_revalidate_the_original_branch(self):
        old = {'Card:BASH': {'play': 9, 'upgraded': 9}, 'Monster:BEETLE': {'move:BLOCK': 12},
               'Power:STRENGTH_POWER': {'received': 13}}
        matched = {'Card:BASH': {'play': 10, 'base': 10}, 'Monster:BEETLE': {'move:BITE': 12},
                   'Power:STRENGTH_POWER': {'stack': 14}}
        self.assertEqual(impact._lost(old, matched), ['Card:BASH', 'Monster:BEETLE'])

    def test_output_cannot_be_inside_archive_or_overwrite_an_existing_directory(self):
        self.publish()
        with self.assertRaisesRegex(ValueError, 'outside'):
            impact.assess(_diff(), self.root, out_dir=self.root / 'new')
        with self.assertRaises(FileExistsError):
            impact.assess(_diff(), self.root, out_dir=self.root.parent)
        with self.assertRaisesRegex(ValueError, 'target source tree'):
            impact.assess(_diff('Power:VULNERABLE_POWER'), self.root,
                          manifest={'schemaVersion': 1, 'sourceFiles': 3934, 'sourceSha256': '1' * 64})


if __name__ == '__main__':
    unittest.main()
