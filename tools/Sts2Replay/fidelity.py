"""Re-admit retained traces against one local execution pair; reject stale or partial batch claims."""
from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import replace
import json
from pathlib import Path

from . import (campaign_store as store, differential, fidelity_facts as facts, party_coverage,
               relic_pairs, replay_worker, run_coverage as cov, run_evidence, scenario_spec)
from .run_evidence import _equal, _require


def _solo(path: Path, oracle: dict):
    report = store.read_json(path)
    _require(report['status'] in ('MATCH', 'TRUNCATED'), f'{path}: no complete matched prefix')
    _equal(report['oracle'], oracle, 'native run identity')
    extra = facts.Facts()
    source = cov._validated(report, Path(report['trace_path']), on_row=extra.row)
    extra.frames(report['frames'], battle=False)
    return report, replace(source, facts=tuple(sorted((*source.facts, *extra.first.items())))), extra.encounters


def _rows(root: Path, oracle: dict, verifier: dict):
    header = store.read_json(root / 'summary.json')
    _equal(header['verifier'], verifier, 'batch verifier')
    _equal(store._extract_oracle_identity(header['oracle']), oracle, 'batch native identity')
    _require(header['schema'] == 'sts2.batch-oracle-summary.v1' and header['keep_traces'] == 'all',
             f'{root}: expected a complete retained batch')
    seen = set()
    with (root / 'results.jsonl').open(encoding='utf-8') as stream:
        for line in stream:
            row = json.loads(line)
            sid = row['id']
            _require(sid not in seen and sid and Path(sid).name == sid and row['status'] == 'MATCH'
                     and row['trace_path'] == f'traces/{sid}.sts2rec' and row['frames_total'] > 0
                     and row['frames_matched'] == row['frames_total'], f'{root}/{sid}: invalid or duplicate battle')
            if row['spec']['strict_script']:
                _require(row['script_matched'] == len(row['spec'].get('action_script', ())) and row['script_skipped'] == 0,
                         f'{sid}: strict script not completed')
            seen.add(sid)
            yield row
    _require(seen and len(seen) == header['total_scenarios'] == header['valid_scenarios'], f'{root}: missing results')


def _cards(items: dict) -> dict:
    cards = facts.catalog()['cards']
    result = {}
    for key, mp in (('solo', False), ('party', True)):
        playable = {name for name, card in cards.items() if scenario_spec.card_has_on_play(card)
                    and scenario_spec.card_is_multiplayer_only(card) == mp}
        upgrades = {name for name in playable if scenario_spec.card_can_upgrade(cards[name])}
        grades = {}
        for grade, targets in (('base', playable), ('upgraded', upgrades)):
            missed = sorted(name for name in targets if grade not in items.get(name, {}).get('matched', {}))
            grades[grade] = dict(required=len(targets), played=len(targets) - len(missed), missing=missed)
        result[key] = grades
    passive = {name for name, card in cards.items() if not scenario_spec.card_has_on_play(card)}
    end = {name for name in passive if scenario_spec.overrides(cards[name], 'OnTurnEndInHand')}
    result['passive'] = dict(entries=sorted(passive), hand_end=sorted(end),
                             missing_hand_end=sorted(n for n in end if 'hand_end' not in items.get(n, {}).get('signals', {})),
                             unseen_in_hand=sorted(n for n in passive if 'hand' not in items.get(n, {}).get('presence', {})))
    return result


def _relics(items: dict) -> dict:
    tags = {name: facts.relic_evidence(items.get(name, {})) for name in facts.catalog()['relics']}
    for name, kinds in tags.items():
        items[name]['evidence'] = sorted(kinds)
    return dict(held=sum('held' in row.get('presence', {}) for row in items.values()),
                evidence=Counter(tag for kinds in tags.values() for tag in kinds),
                any_evidence=sum(bool(kinds) for kinds in tags.values()),
                missing=sorted(k for k, v in tags.items() if not v))


def _powers(items: dict) -> dict:
    powers = set(facts.catalog()['powers'])
    received = {n for n, row in items.items() if 'nonzero_received' in row.get('signals', {})}
    party = {n for n, row in items.items() if 'apply' in row.get('party', {})}
    return dict(nonzero_received=len(received), party_application=len(party), union=len(received | party),
                missing=sorted(powers - received - party), party_only=sorted(party - received),
                signals=Counter(k for row in items.values() for k in row.get('signals', {})),
                deltas=Counter(k for row in items.values() for k in row.get('matched', {})))


class Ledger:
    def __init__(self):
        self.identity = party_coverage.identities()
        self.oracle = self.identity['oracle']
        self.verifier = differential.verifier_identity()
        self.run_verifier = run_evidence.verifier_identity()
        self.sources = []
        self.traces = {}
        self.seen = set()
        self.encounters = {}
        self.pairs = []
        self.party = None

    def add(self, source: cov._Source, frames: int, path: Path, encounters: dict, **meta):
        digest = source.digest
        _require(digest not in self.traces, f'{path}: repeated trace')
        self.traces[digest] = dict(id=source.run_id, origin=source.origin, status=source.status,
                                   frames=frames, path=str(path.resolve()), **meta)
        for name, seq in encounters.items():
            self.encounters.setdefault(name, [digest, seq])
        # Preserve the first witness per fact as well as the first observation. Do not keep
        # millions of repeated facts, or reuse an unvalidated serialized summary as input.
        novel = []
        for fact, seq in source.facts:
            key = (fact, bool(source.witnesses))
            if key not in self.seen:
                self.seen.add(key)
                novel.append((fact, seq))
        self.sources.append(replace(source, facts=tuple(novel)))

    def solo(self, path: Path, repeat: Path | None = None):
        report, primary, encounters = _solo(path, self.oracle)
        if repeat is not None:
            replay, second, seen = _solo(repeat, self.oracle)
            cov._verify_witness(report, replay, primary, second)
            primary = replace(primary, witnesses=((second.run_id, second.digest),))
            self.add(second, len(replay['frames']), repeat, seen, repeat_of=primary.digest, outcome=replay['outcome'])
        self.add(primary, len(report['frames']), path, encounters, outcome=report['outcome'])

    def batch(self, root: Path, run, *, paired=False):
        traces = {}
        digests = {}
        for row in _rows(root, self.oracle, self.verifier):
            path = root / row['trace_path']
            report, request = cov._replay_battle(row, path, run)
            _equal(store._extract_oracle_identity(report['version_metadata']), self.oracle, 'battle native identity')
            frames = report['frames']
            extra = facts.Facts()
            found = cov._scan(path, frames, battle=True, on_row=extra.row)
            extra.frames(frames, battle=True)
            digest = store.digest(path)
            if paired:
                traces[row['id']] = row, report, request
                digests[row['id']] = digest
            source = cov._Source('battle', '', row['id'], digest, row['status'], (*found, *extra.first.items()))
            self.add(source, len(frames), path, extra.encounters, mode=row['mode'])
        if paired:
            for pair in relic_pairs.pairs(traces):
                self.pairs.append(dict(pair, control=digests[pair['control_id']], treatment=digests[pair['treatment_id']]))

    def multiplayer(self, pairs, run):
        observations = facts.PartyFacts(len(pairs))
        self.party = party_coverage.audit(pairs, self.identity, run, on_view=observations.observe)
        observations.plays(self.party)
        for row, claims in zip(self.party['sources'], observations.facts, strict=True):
            source = cov._Source('party', '', row['id'], row['trace_sha256'], row['status'], tuple(claims.items()))
            self.add(source, row['matched_frames'], Path(row['report_path']), {}, outcome=row['outcome'])

    def render(self) -> dict:
        _require(self.sources, 'no evidence')
        _equal(self.run_verifier, run_evidence.verifier_identity(), 'verifier changed during audit')
        _equal(self.identity, party_coverage.identities(), 'native or party verifier changed during audit')
        evidence = cov._render(tuple(self.sources))
        items = evidence['items']
        for family, entries in cov._catalog().names.items():
            for name in sorted(entries):
                levels = ['L0'] if name in evidence['unimplemented'][family] else ['L0', 'L1']
                items[family].setdefault(name, dict(levels=levels))
        for pair in self.pairs:
            if pair['status'] == 'positive':
                items['relics'][pair['entry']]['paired'] = [pair['treatment'], pair['treatment_seq']]
        roster = facts.catalog()['encounters'].keys()
        groups = {}
        for row in self.traces.values():
            tag = 'repeat' if 'repeat_of' in row else row['origin']
            counts = groups.setdefault(tag, Counter())
            counts[row['status']] += 1
            counts['frames'] += row['frames']
        return dict(schema='sts2.fidelity.v1', execution=self.identity, verifier=self.run_verifier,
                    groups=groups, traces=self.traces, items=items, metrics=evidence['metrics'],
                    missing_branches=evidence['missing_branches'], unimplemented=evidence['unimplemented'],
                    cards=_cards(items['cards']), powers=_powers(items['powers']), relics=_relics(items['relics']),
                    encounters=self.encounters, missing_encounters=sorted(roster - self.encounters.keys()),
                    machines=facts.machines(items['monsters']), relic_pairs=self.pairs, party=self.party,
                    witnesses={s.digest: dict(s.witnesses) for s in self.sources if s.witnesses})


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--batch', type=Path, action='append', default=[], help='retained results.jsonl directory')
    ap.add_argument('--pairs', type=Path, help='complete controlled relic batch')
    ap.add_argument('--run', type=Path, action='append', default=[], help='report or directory of solo reports')
    ap.add_argument('--repeat', type=Path, nargs=2, action='append', default=[], metavar=('PRIMARY', 'WITNESS'))
    ap.add_argument('--party', type=Path, nargs=2, action='append', default=[], metavar=('REPORT', 'NDJSON'))
    ap.add_argument('--out', type=Path, required=True)
    args = ap.parse_args()
    if args.out.exists():
        ap.error('output already exists')
    ledger = Ledger()
    with replay_worker.driver() as run:
        if args.pairs:
            ledger.batch(args.pairs, run, paired=True)
        if args.party:
            ledger.multiplayer(args.party, run)
        for root in args.batch:
            ledger.batch(root, run)
    for first, second in args.repeat:
        ledger.solo(first, second)
    for path in args.run:
        paths = sorted(path.glob('*.json')) if path.is_dir() else [path]
        _require(paths, f'{path}: no solo reports')
        for report in paths:
            ledger.solo(report)
    result = ledger.render()
    with args.out.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
    print(json.dumps({k: result[k] for k in ('groups', 'metrics', 'cards', 'powers', 'relics')}, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
