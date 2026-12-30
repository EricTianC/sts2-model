"""False-positive guards for the cross-origin evidence ledger."""
import csv
from io import StringIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from . import fidelity, fidelity_facts as facts, run_coverage as cov


def _history(i, event, **data):
    return dict(seq=10*i, event_kind='combat_history_entry', payload=dict(combat_index=1, combat_step_idx=i,
                history_entry=dict(entry_type=event, history_index=i-1, **data)))


class FidelityTests(unittest.TestCase):
    def test_non_overriding_pickup_is_not_an_activation(self):
        collector = facts.Facts()
        for n, entry in enumerate(('BURNING_BLOOD', 'STRAWBERRY')):
            collector.row(dict(event_kind='run_started', seq=n+1,
                               model_signals=[dict(model='RELIC.'+entry, signal='obtained')]))
        result = {name: {} for name in ('BURNING_BLOOD', 'STRAWBERRY')}
        for fact, seq in collector.first.items():
            result[fact.entry].setdefault(fact.kind, {})[fact.branch] = seq
        self.assertEqual(facts.relic_evidence(result['BURNING_BLOOD']), set())
        self.assertEqual(facts.relic_evidence(result['STRAWBERRY']), {'AfterObtained'})
        self.assertEqual(facts.relic_evidence({'matched': {'pickup': 3}, 'presence': {'held': 1}}), set())
        self.assertEqual(facts.relic_evidence({'signals': {'AfterModifyingDamageAmount': 1}}), {'modifier'})
        with self.assertRaisesRegex(ValueError, 'unrecognized'):
            collector.row(dict(seq=3, event_kind='combat_won', model_signals=[dict(model='RELIC.ANCHOR', signal='applied')]))

    def test_only_finished_instance_contributes_its_own_rider_and_grade(self):
        def card(i, rider):
            return dict(instance_id=i, entry='MAD_SCIENCE', type='Attack',
                        custom_fields=dict(tinkerTimeRider=rider, tinkerTimeType='Attack'))
        collector = facts.Facts()
        play = dict(card_id='CARD.MAD_SCIENCE', card_instance_id=2, card_upgrade_level=1)
        start = _history(1, 'CardPlayStartedEntry', card_play=play)
        start['state_snapshot'] = dict(combat_state=dict(players=[dict(piles=dict(Hand=[card(3, 'Sapping')],
                                                                                   Play=[card(2, 'Violence')]))]))
        collector.row(start)
        self.assertFalse(collector.first)
        collector.row(_history(2, 'CardPlayFinishedEntry', card_play=play))
        self.assertEqual({f.branch: seq for f, seq in collector.first.items() if f.kind == 'riders'}, {'VIOLENCE:1': 20})

    def test_zero_reception_and_stacks_are_not_interchangeable(self):
        collector = facts.Facts()
        for i, n in enumerate((0, -1), 1):
            collector.row(_history(i, 'PowerReceivedEntry', power_id='POWER.STRENGTH_POWER', amount=n))
        self.assertEqual(collector.first, {cov._Fact('powers', 'STRENGTH_POWER', 'signals', 'nonzero_received'): 20})

    def test_party_delta_cannot_cross_source_owner_or_combat_boundary(self):
        def view(amount, actor=4, hp=3):
            powers = [] if not amount else [dict(entry='STRENGTH_POWER', amount=amount)]
            player = dict(character='SILENT', hp=hp, combat=dict(combat_id=actor, powers=powers))
            return dict(players=[player], combat=dict(round=1, enemies=[]))
        collector = facts.PartyFacts(2)
        collector.observe(0, 0, view(1))
        for i, state in enumerate((view(2), {'combat': None}, view(3), view(4, actor=5), view(8, actor=5, hp=0))):
            collector.observe(1, i, state)
        self.assertFalse([f for f in collector.facts[1] if f.kind == 'matched'])
        collector.observe(1, 5, view(1))
        collector.observe(1, 6, view(2))
        self.assertEqual(collector.facts[1][cov._Fact('powers', 'STRENGTH_POWER', 'matched', 'stack')], 6)

    def test_party_replay_uses_resolved_tutor_not_the_grant_or_an_earlier_grade(self):
        collector = facts.PartyFacts(1)
        play = dict(step=4, source=0, resumed=8, upgrade=1, teammates=[{'seat': 1}])
        collector.plays({'cards': {'TUTOR': {'plays': [play]}}, 'events': []})
        source = cov._Source('party', 'id', 'test', 'hash', 'TRUNCATED', tuple(collector.facts[0].items()))
        result = cov._render((source,))
        item = result['items']['cards']['TUTOR']
        self.assertEqual(item['matched']['upgraded'], ['hash', 8])
        self.assertNotIn('base', item['matched'])
        self.assertNotIn('L6', item['levels'])
        self.assertIn('L5', item['levels'])

    def test_scroll_requires_a_committed_selection_or_skip(self):
        collector = facts.PartyFacts(1)
        choice = dict(kind='MASSIVE_SCROLL', step=3, source=0)
        collector.plays(dict(cards={}, events=[choice]))
        self.assertEqual(collector.facts[0], {})
        collector.plays(dict(cards={}, events=[dict(choice, resolved=4, picked=[]),
                                               dict(choice, resolved=6, picked=[['FADE', 0]])]))
        self.assertEqual({f.branch: n for f, n in collector.facts[0].items()}, {'scroll_skip': 4, 'scroll_pick': 6})

    def test_public_index_keeps_party_step_and_isolated_claims_distinct(self):
        report = dict(traces={'hash': dict(origin='party', path='/private/game')},
                      items=dict(relics={'CIRCLET': dict(levels=['L0', 'L1'], marker_probe=dict(copies=2)),
                                         'MASSIVE_SCROLL': dict(levels=['L0', 'L1'], party={'scroll_pick': ['hash', 7]})}),
                      missing_branches=dict(relics={'CIRCLET': ['state_change']}))
        output = StringIO()
        fidelity._matrix(report, output)
        self.assertNotIn('/private', output.getvalue())
        marker, scroll = csv.DictReader(output.getvalue().splitlines(), dialect='excel-tab')
        self.assertEqual((marker['isolated'], marker['missing'], marker['example']), ('passives', 'state_change', ''))
        self.assertEqual((scroll['example'], scroll['origin'], scroll['sha256#position']),
                         ('party:scroll_pick', 'party', 'hash#7'))

    def test_stale_or_incomplete_batches_are_not_smaller_successes(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            native = fidelity.store._extract_oracle_identity({'oracle_version': 'v'})
            header = dict(schema='sts2.batch-oracle-summary.v1', keep_traces='all', oracle=native, verifier={'version': 1},
                          total_scenarios=2, valid_scenarios=2)
            (root/'summary.json').write_text(json.dumps(header))
            row = dict(id='a', status='MATCH', trace_path='traces/a.sts2rec', frames_total=1, frames_matched=1,
                       spec=dict(strict_script=True, action_script=[{'kind': 'end_turn'}]), script_matched=1, script_skipped=0)
            for data, identity, issue in (([row], {'version': 2}, 'verifier'), ([row], header['verifier'], 'missing results'),
                                          ([row]*2, header['verifier'], 'duplicate'),
                                          ([dict(row, script_matched=0)], header['verifier'], 'strict script')):
                (root/'results.jsonl').write_text(''.join(json.dumps(r)+'\n' for r in data))
                with self.assertRaisesRegex(ValueError, issue):
                    list(fidelity._rows(root, native, identity))
