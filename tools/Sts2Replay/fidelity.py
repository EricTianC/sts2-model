"""Re-admit retained traces against one local execution pair; reject stale or partial batch claims."""
from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import csv
from dataclasses import replace
from itertools import islice
import json
from pathlib import Path
import subprocess

from . import (campaign_store as store, differential, fidelity_facts as facts, headless, party_coverage,
               relic_combat, relic_pairs, replay_worker, run_coverage as cov, run_evidence, scenario_spec)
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


def _battle(row: dict, root: Path, oracle: dict, run, controls: dict | None = None):
    path = root / row['trace_path']
    report, request = cov._replay_battle(row, path, run)
    _equal(store._extract_oracle_identity(report['version_metadata']), oracle, 'battle native identity')
    frames = report['frames']
    extra = facts.Facts()
    found = cov._scan(path, frames, battle=True, on_row=extra.row)
    extra.frames(frames, battle=True)
    if controls is not None:
        controls[row['id']] = row, report, request
    source = cov._Source('battle', '', row['id'], store.digest(path), row['status'], (*found, *extra.first.items()))
    return source, len(frames), path, extra.encounters, dict(mode=row['mode'])


def _chunk(args):
    root, rows, oracle = args
    with replay_worker.driver() as run:
        return [_battle(row, root, oracle, run) for row in rows]


def _one(args):
    path, oracle = args
    report, source, encounters = _solo(path, oracle)
    return source, len(report['frames']), path, encounters, dict(outcome=report['outcome'])


def _native(command: str, schema: str, oracle: dict) -> dict:
    result = subprocess.run(['dotnet', 'run', '--no-build', '--project', str(headless.ORACLE_PROJECT), '--', command],
                            check=True, stdout=subprocess.PIPE, cwd=headless.ROOT, timeout=120)
    data = json.loads(result.stdout)
    _equal(data['schema'], schema, 'probe schema')
    _equal(store._extract_oracle_identity(data['identity']), oracle, 'probe oracle')
    return data


def _native_probes(items: dict, oracle: dict) -> dict:
    # Execute the probes locally. An externally supplied positive summary is not evidence.
    relics = _native('--probe-run-relics', 'sts2.run-relic-probes.v1', oracle)
    powers = _native('--probe-ungranted-powers', 'sts2.ungranted-powers.v1', oracle)
    for index, probe in enumerate(relics['probes']):
        name = probe['entry']
        row = items['relics'][name]
        _require('native_probe' not in row and probe['control'] != probe['treatment']
                 and probe['health']['healthy'] is True and scenario_spec.overrides(facts.catalog()['relics'][name],
                                                                                 probe['hook']),
                 f'{name}: invalid isolated relic evidence')
        row['native_probe'] = dict(index=index, hook=probe['hook'])
    _require(powers['health']['healthy'] is True and powers['probes'], 'unhealthy isolated power probes')
    for name, result in powers['probes'].items():
        items['powers'][name]['native_probe'] = result
    passive = _native('--probe-passives', 'sts2.passive-probes.v1', oracle)
    _require(passive['health']['healthy'] is True and passive['cards'], 'unhealthy isolated passive probes')
    for name, result in passive['cards'].items():
        items['cards'][name]['native_probe'] = result
    markers = passive['markers']
    _equal(set(markers['obtained']), _MARKERS, 'marker acquisition set')
    for name in _MARKERS:
        items['relics'][name]['marker_probe'] = dict(copies=markers['obtained'].count(name),
                                                  personal=name in markers['personal'], shared=name in markers['shared'])
    return dict(relics=relics, powers=powers, passive=passive)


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
                             unseen_in_hand=sorted(n for n in passive if 'hand' not in items.get(n, {}).get('presence', {})),
                             no_mechanism=sorted(n for n in passive if not items[n].get('mechanisms')),
                             mechanisms=Counter(k for n in passive for k in items[n].get('mechanisms', {})))
    return result


# Rarity/stackability only. Paper Krane and Paper Phrog instead act through other models.
_MARKERS = {'CIRCLET', 'DEPRECATED_RELIC', 'FAKE_MERCHANTS_RUG', 'WONGO_CUSTOMER_APPRECIATION_BADGE'}


def _relics(items: dict) -> dict:
    tags = {name: facts.relic_evidence(items.get(name, {})) for name in facts.catalog()['relics']}
    for name, kinds in tags.items():
        items[name]['evidence'] = sorted(kinds)
    for name in _MARKERS:
        _require(not tags[name], f'{name}: unexpected activation of a marker relic')
    return dict(held=sum('held' in row.get('presence', {}) for row in items.values()),
                evidence=Counter(tag for kinds in tags.values() for tag in kinds),
                any_evidence=sum(bool(kinds) for kinds in tags.values()), markers=sorted(_MARKERS),
                isolated_only=sorted(k for k, v in tags.items() if v == {'native_probe'}),
                missing=sorted(k for k, v in tags.items() if not v and k not in _MARKERS))


def _powers(items: dict) -> dict:
    powers = set(facts.catalog()['powers'])
    received = {n for n, row in items.items() if 'nonzero_received' in row.get('signals', {})}
    party = {n for n, row in items.items() if 'apply' in row.get('party', {})}
    isolated = {n for n, row in items.items() if row.get('native_probe')}
    return dict(nonzero_received=len(received), party_application=len(party), union=len(received | party),
                missing=sorted(powers - received - party), party_only=sorted(party - received),
                isolated_only=sorted(isolated - received - party), unseen=sorted(powers - received - party - isolated),
                mechanisms=Counter(k for row in items.values() for k in row.get('mechanisms', {})),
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
        self.effects = []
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

    def batch(self, root: Path, run, *, paired=False, combat=False):
        traces = {} if paired or combat else None
        digests = {}
        for row in _rows(root, self.oracle, self.verifier):
            source, count, path, encounters, meta = _battle(row, root, self.oracle, run, traces)
            self.add(source, count, path, encounters, **meta)
            if traces is not None:
                digests[row['id']] = source.digest
        if paired:
            for pair in relic_pairs.pairs(traces):
                self.pairs.append(dict(pair, control=digests[pair['control_id']], treatment=digests[pair['treatment_id']]))
        if combat:
            for effect in relic_combat.effects(traces):
                if 'control_id' in effect:
                    effect['control'] = digests[effect['control_id']]
                self.effects.append(dict(effect, treatment=digests[effect['id']]))

    def parallel(self, batches: list[Path], reports: list[Path], workers: int):
        # The parent owns attribution and chooses the first witness in input order.
        def chunks():
            for root in batches:
                rows = _rows(root, self.oracle, self.verifier)
                while group := list(islice(rows, 24)):
                    yield root, group, self.oracle

        with ProcessPoolExecutor(max_workers=workers) as pool:
            for chunk in pool.map(_chunk, chunks()):
                for source, count, path, encounters, meta in chunk:
                    self.add(source, count, path, encounters, **meta)
            for source, count, path, encounters, meta in pool.map(_one, ((p, self.oracle) for p in reports)):
                self.add(source, count, path, encounters, **meta)

    def multiplayer(self, pairs, run):
        observations = facts.PartyFacts(len(pairs))
        self.party = party_coverage.audit(pairs, self.identity, run, on_view=observations.observe)
        observations.plays(self.party)
        for row, claims in zip(self.party['sources'], observations.facts, strict=True):
            source = cov._Source('party', '', row['id'], row['trace_sha256'], row['status'], tuple(claims.items()))
            self.add(source, row['matched_frames'], Path(row['report_path']), {}, outcome=row['outcome'])

    def render(self, *, native_probes=False) -> dict:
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
        for effect in self.effects:
            items['relics'][effect['entry']]['combat_probe'] = [effect['treatment'], effect['seq']]
        native = _native_probes(items, self.oracle) if native_probes else None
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
                    combat_probes=self.effects, native_probes=native,
                    witnesses={s.digest: dict(s.witnesses) for s in self.sources if s.witnesses})


def _example(item: dict, traces: dict) -> tuple[str, str, str]:
    """One locator, not a claim that one frame proves every column."""
    for key in ('combat_probe', 'paired'):
        if key in item:
            digest, seq = item[key]
            return key, traces[digest]['origin'], f'{digest}#{seq}'
    for field in ('mechanisms', 'party', 'signals', 'matched', 'native', 'presence'):
        for label in sorted(item.get(field, {})):
            if label == 'obtained':
                continue  # A base pickup by itself is not a proc.
            digest, seq = item[field][label]
            return f'{field}:{label}', traces[digest]['origin'], f'{digest}#{seq}'
    return '', '', ''


def _matrix(result: dict, stream) -> None:
    """Path-free publication index; only the raw inputs are eligible for re-admission."""
    rows = csv.writer(stream, dialect='excel-tab', lineterminator='\n')
    facets = ('presence', 'matched', 'signals', 'mechanisms', 'party', 'evidence')
    rows.writerow(('family', 'entry', 'levels', *facets, 'isolated', 'missing', 'example', 'origin', 'sha256#position'))
    for family, contents in result['items'].items():
        for name, item in sorted(contents.items()):
            isolated = ''
            if 'marker_probe' in item or (family == 'cards' and 'native_probe' in item):
                isolated = 'passives'
            elif 'native_probe' in item:
                isolated = 'run-relics' if family == 'relics' else 'ungranted-powers'
            # Target identities, adjacent moves, interaction partners and repeat receipts
            # remain in the full ledger. Keep the declared execution contexts here.
            fields = [','.join(k for k in sorted(item.get(f, ())) if not k.startswith('target:')) for f in facets]
            missing = result['missing_branches'][family].get(name, ())
            rows.writerow((family, name, ','.join(item['levels']), *fields, isolated, ','.join(missing),
                           *_example(item, result['traces'])))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--batch', type=Path, action='append', default=[], help='retained results.jsonl directory')
    ap.add_argument('--pairs', type=Path, help='complete controlled relic batch')
    ap.add_argument('--combat-probes', type=Path, help='complete strict combat relic campaign')
    ap.add_argument('--native-probes', action='store_true', help='run isolated native relic, power and card probes')
    ap.add_argument('--workers', type=int, default=1, help='parallel verification of unpaired batches and runs')
    ap.add_argument('--run', type=Path, action='append', default=[], help='report or directory of solo reports')
    ap.add_argument('--repeat', type=Path, nargs=2, action='append', default=[], metavar=('PRIMARY', 'WITNESS'))
    ap.add_argument('--party', type=Path, nargs=2, action='append', default=[], metavar=('REPORT', 'NDJSON'))
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--matrix', type=Path, help='optional new path-free item index (TSV)')
    args = ap.parse_args()
    if args.out.exists() or (args.matrix and (args.matrix.exists() or args.matrix.resolve() == args.out.resolve())):
        ap.error('outputs must be distinct new files')
    if args.workers < 1:
        ap.error('positive --workers required')
    ledger = Ledger()
    with replay_worker.driver() as run:
        if args.pairs:
            ledger.batch(args.pairs, run, paired=True)
        if args.combat_probes:
            ledger.batch(args.combat_probes, run, combat=True)
        if args.party:
            ledger.multiplayer(args.party, run)
        if args.workers == 1:
            for root in args.batch:
                ledger.batch(root, run)
    for first, second in args.repeat:
        ledger.solo(first, second)
    reports = []
    for path in args.run:
        paths = sorted(path.glob('*.json')) if path.is_dir() else [path]
        _require(paths, f'{path}: no solo reports')
        reports.extend(paths)
    if args.workers > 1:
        ledger.parallel(args.batch, reports, args.workers)
    else:
        for report in reports:
            ledger.solo(report)
    result = ledger.render(native_probes=args.native_probes)
    with args.out.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
    if args.matrix:
        with args.matrix.open('x', encoding='utf-8', newline='') as stream:
            _matrix(result, stream)
    print(json.dumps({k: result[k] for k in ('groups', 'metrics', 'cards', 'powers', 'relics')}, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
