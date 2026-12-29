"""Plan or replay native witnesses for a Sts2VersionAudit --diff --json result.

Pipe the diff on stdin (use -) or save it as JSON. Plans are read-only. With
--execute, a fresh directory receives traces, two-engine reports and a summary;
never ingest the results into the old version lock. Built-in battle policies
are rerun, not assumed deterministic: compare their actual commands as well.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from contextlib import ExitStack
from dataclasses import dataclass
from functools import cache
from pathlib import Path
from typing import Any

if __package__:
    from . import (batch_coverage, batch_evidence, campaign_store, combat_steps, differential, headless,
                   oracle_audit, recording, repair, replay_compare, replay_worker, run_coverage,
                   run_decisions, scenario_execution, scenario_spec)
else:
    import batch_coverage
    import batch_evidence
    import campaign_store
    import combat_steps
    import differential
    import headless
    import oracle_audit
    import recording
    import repair
    import replay_compare
    import replay_worker
    import run_coverage
    import run_decisions
    import scenario_execution
    import scenario_spec

Record = dict[str, Any]
_ERRORS = (OSError, EOFError, ValueError, KeyError, IndexError, TypeError, AttributeError, RuntimeError)
_MODELS = {kind: kind[:-1].title() for kind in run_coverage.CATEGORIES[:5]}


def _require(ok: bool, message: str) -> None:
    if not ok:
        raise ValueError(message)


def _commit(identity: Record) -> str:
    version = identity['versions']['AssemblyInformationalVersion']
    suffix = version.partition('+')[2]
    return suffix.lower() if re.fullmatch('[0-9a-fA-F]{8,40}', suffix) else ''


def _matches(commit: str, oracle: Record) -> bool:
    value = oracle.get('game_commit')
    return isinstance(value, str) and len(value) >= 8 and commit.startswith(value.lower())


def _scope(diff: Record) -> tuple[set[str], set[str]]:
    _require(diff['schema'] == 'sts2.version-diff.v1', 'expected Sts2VersionAudit --diff --json output')
    targets, widen = set(), set(diff['widen'])
    for change in diff['changes']:
        area, key = change['area'], change['key']
        if area in ('Body', 'ModelSource', 'Definition') and key.partition(':')[0] in _MODELS.values():
            targets.add(key)
            if change['changeType'] != 'changed':
                widen.add('ModelPool')
        elif area != 'Version':
            widen.add(area)
    if diff['legacy'] and diff['changes']:
        widen.add('LegacyInventory')
    if not targets and not widen and (diff['changes'] or diff['old'] != diff['new']):
        widen.add('Unlocalized')
    return targets, widen


def _inside(root: Path, path: Path) -> Path:
    _require(path.resolve().is_relative_to(root), f'file outside campaign: {path}')
    return path


def _object(root: Path, kind: str, digest: str) -> Path:
    _require(bool(re.fullmatch('[a-f0-9]{64}', digest)), 'invalid archive digest')
    suffix = '.sts2rec' if kind == 'traces' else '.json'
    path = _inside(root, root / 'whole_runs' / kind / (digest + suffix))
    _require(campaign_store.digest(path) == digest, f'corrupt {kind} object: {digest}')
    return path


def _facts(trace: Path, frames: list[Record], targets: set[str], *, battle=False, matched=False) -> Record:
    # Historical native execution is a selection hint, never a current Lean pass.
    hits = {}
    if targets:
        for fact, seq in run_coverage._scan(trace, frames, battle=battle):
            if fact.category not in _MODELS or fact.kind != ('matched' if matched else 'native'):
                continue
            key = f'{_MODELS[fact.category]}:{fact.entry}'
            if key in targets and fact.branch != 'started':
                hits.setdefault(key, {})[fact.branch] = seq
    return hits


def _run_context(frames: list[Record], targets: set[str]) -> list[str]:
    # Include passive relics, active powers and enemy AI even when no counter
    # changed. Their presence is context, not a verified trigger.
    keys = set()
    for frame in frames:
        state = frame['observed']['state']
        player = run_coverage._player(frame['observed'])
        keys.update('Relic:' + item['entry'] for item in player.get('relics', ()))
        for creature in state.get('creatures', {}).values():
            if 'monster' in creature:
                keys.add('Monster:' + creature['model'])
            keys.update('Power:' + item['entry'] for item in creature.get('powers', ()))
    return sorted(keys & targets)


def _buckets(coverage: Record, targets: set[str]) -> list[str]:
    # Presence and attempted plays can justify a recheck but cannot fill an execution gap.
    keys = set()
    for bucket, kind in (('cards_played_base', 'Card'), ('cards_played_upgraded', 'Card'),
                         ('relics_present', 'Relic'), ('relics_counter_changed', 'Relic'),
                         ('powers_observed', 'Power'), ('potions_used', 'Potion'),
                         ('monsters_encountered', 'Monster'), ('monster_moves_executed', 'Monster')):
        for value in coverage.get(bucket, ()):
            key = f'{kind}:{value.partition(":")[0]}'
            if key in targets:
                keys.add(key)
    return sorted(keys)


@dataclass
class _Case:
    row: Record
    trace: Path
    request: Path | Record


def _runs(root: Path, oracle: Record, targets: set[str], broad: bool, issues: list):
    base = root / 'whole_runs'
    if not base.exists():
        return
    # run_campaign's writer opens/initializes directories; this path must never do that.
    index = campaign_store.read_json(_inside(root, base / 'index.json'))
    checksum = index.pop('sha256')
    _require(index['schema'] == 'sts2.run-campaign.v1' and index['oracle'] == oracle
             and checksum == hashlib.sha256(run_decisions.key(index).encode()).hexdigest(), 'invalid run index')
    if not index['runs']:
        return
    if __package__:
        from . import run_evidence
    else:
        import run_evidence
    verifier = _verifier(run_evidence, issues)
    for name, entry in sorted(index['runs'].items()):
        try:
            path = _object(root, 'reports', entry['original'])
            report = campaign_store.read_json(path)
            trace = _object(root, 'traces', report['trace_sha256'])
            _require(report['id'] == name and report['capture_id'] == entry['capture_id']
                     and report['audit']['trusted'] is True and not report['audit']['issues']
                     and all(report['oracle'].get(k) == v for k, v in oracle.items()), 'invalid archived run identity')
            errors = run_evidence.validate(report, trace, historical=True)
            _require(errors == [], f'run audit failed: {errors}')
            hits = _facts(trace, report['frames'], targets)
            context = _run_context(report['frames'], targets) if targets else []
            if hits or context or broad:
                yield _Case({'origin': 'run', 'id': name, 'status': report['status'], 'execution': hits, 'observed': context,
                             'report_sha256': entry['original'], 'trace_sha256': report['trace_sha256'],
                             'stale_verifier': report['verifier'] != verifier}, trace, path)
        except _ERRORS as exc:
            issues.append({'origin': 'run', 'id': name, 'error': str(exc)})


def _verifier(module, issues: list) -> Record | None:
    try:
        return module.verifier_identity()
    except RuntimeError as exc:
        # Planning remains useful on machines without a built Lean worker.
        issues.append({'error': str(exc)})
        return None


def _oracle(trace: Path) -> Record:
    header = json.loads(next(recording.recording_lines(trace), b'{}'))
    return campaign_store._extract_oracle_identity(header['version_metadata'])


def _battles(root: Path, entry: Record, oracle: Record, targets: set[str], broad: bool,
             verifier: Record | None, issues: list, counts: Record):
    label = entry['round_label']
    source = _inside(root, repair.historical_results(root, entry))
    if entry.get('batch_id'):
        _require(campaign_store.digest(source) == entry['batch_id'], 'results digest mismatch')
    samples = {}
    if entry.get('sample_index'):
        samples = {s['id']: s for s in campaign_store.read_json(_inside(root, root / entry['sample_index']))}
    seen = set()
    with source.open(encoding='utf-8') as stream:
        for line in stream:
            if not line.strip():
                continue
            row = json.loads(line)
            name = row['id']
            _require(name not in seen and Path(name).name == name, 'duplicate or invalid battle id')
            seen.add(name)
            sample = samples.get(name, {})
            trace = _inside(root, root / 'corpus/traces' / f'{label}__{name}.sts2rec')
            if not trace.is_file() and not sample.get('trace_path') and row.get('trace_path'):
                trace = _inside(root, source.parent / row['trace_path'])
            hints = _buckets(row.get('coverage') or {}, targets)
            if not trace.is_file() and not sample.get('trace_path') and not row.get('trace_path'):
                counts['unretained'] += 1
                counts['unretained_candidates'] += int(bool(hints) or broad)
                continue
            try:
                digest = campaign_store.digest(trace)
                if sample.get('trace_sha256'):
                    _require(digest == sample['trace_sha256'], 'trace digest mismatch')
                spec = row['spec']
                _require(all(spec[k] == row[k] for k in ('id', 'character', 'seed', 'mode')), 'battle request mismatch')
                observer = oracle_audit.TraceAudit(spec)
                cov = batch_coverage.trace_coverage_layers(trace, None, spec=spec, audit=observer)['coverage']
                observed = _buckets(cov, targets)
                hits = _facts(trace, [], targets, battle=True)
                if not broad and not observed and not hints and not hits:
                    continue
                audit = observer.finish()
                if row.get('audit') is not None:
                    _require(batch_evidence.trusted(row), 'archived battle failed its original audit')
                _require(batch_evidence.trusted({'audit': audit, 'stop_reason': row['stop_reason']})
                         and cov['combat_ended'], f'untrusted battle: {audit["issues"]}')
                _require(_oracle(trace) == oracle, 'battle version lock mismatch')
                for relic in cov['relics_counter_changed']:
                    if f'Relic:{relic}' in targets:
                        hits[f'Relic:{relic}'] = {'state_change': None}
                _require(broad or observed or hits, 'coverage claim missing from trace')
                yield _Case({'origin': 'battle', 'round': label, 'id': name, 'status': row['status'],
                             'execution': hits, 'observed': observed, 'trace_sha256': digest,
                             'stale_verifier': not verifier or entry.get('verifier') != verifier}, trace, spec)
            except _ERRORS as exc:
                issues.append({'origin': 'battle', 'round': label, 'id': name, 'error': str(exc)})
    _require(len(seen) == entry['scenarios'] and samples.keys() <= seen, 'incomplete battle results')


def _first(old: Any, new: Any) -> Record | None:
    return next(replay_compare.differences(old, new, fields=('path', 'old', 'new')), None)


def _battle_views(trace: Path) -> tuple[list, list]:
    context = combat_steps.context(trace)
    combat_steps.extract(trace, 1, context, steps_only=True)
    _require(context['complete'] and not context['checkpoint_issues'], 'incomplete battle checkpoints')
    return ([{k: v for k, v in cmd.items() if k not in ('seq', 'action_id')} for cmd in context['inputs']],
            list(context['checkpoints'].values()))


def _run_check(case: _Case, out: Path, targets: set[str]) -> Record:
    if __package__:
        from . import run_differential, run_evidence
    else:
        import run_differential
        import run_evidence
    _require(campaign_store.digest(case.request) == case.row['report_sha256'], 'original run changed')
    original = campaign_store.read_json(case.request)
    fresh = run_differential.replay(original['config'], original['actions'], out, run_id='report')
    _require(bool(fresh['trace_path']), f'no fresh run capture: {fresh["error"]}')
    trace = Path(fresh['trace_path'])
    issues = run_evidence.validate(fresh, trace)
    _require(issues == [] and fresh['audit']['trusted'] is True and fresh['capture_id'] != original['capture_id'],
             f'invalid fresh capture: {issues}')
    _require(_first(original['config'], fresh['config']) is None, 'run config drift')
    return {'status': fresh['status'], 'oracle': fresh['oracle'], 'trace_sha256': fresh['trace_sha256'],
            'input_drift': _first(original['actions'], fresh['actions']),
            'native_drift': _first([f['observed'] for f in original['frames']], [f['observed'] for f in fresh['frames']]),
            'matched': _facts(trace, fresh['frames'], targets, matched=True)}


def _battle_check(case: _Case, out: Path, targets: set[str], workers) -> Record:
    client, lean, catalog, verifier = workers()
    valid, errors, spec = scenario_spec.validate_scenario_spec(case.request, catalog)
    _require(valid and _first(case.request, spec) is None, f'invalid or renormalized request: {errors}')
    policy = spec.get('policy')
    _require(not isinstance(policy, dict) or policy['mode'] != 'plugin', 'cannot execute an archived plugin')
    trace = out / 'battle.sts2rec'
    info = scenario_execution.execute_scenario(client, spec, trace, scenario_timeout_sec=30.0)
    audit = oracle_audit.audit_trace(trace, spec)
    _require(info['combat_finished'] and audit['trusted'] is True, f'incomplete or untrusted battle: {audit}')
    report, _ = differential.analyze_with_worker(trace, 1, lean)
    campaign_store.write_json(out / 'report.json', {'spec': spec, 'execution': info, 'audit': audit,
                                                   'verifier': verifier, 'report': report})
    commands, views = _battle_views(case.trace)
    new_commands, new_views = _battle_views(trace)
    return {'status': batch_evidence.classify_status(report), 'oracle': _oracle(trace),
            'trace_sha256': campaign_store.digest(trace), 'input_drift': _first(commands, new_commands),
            'native_drift': _first(views, new_views),
            'matched': _facts(trace, report['frames'], targets, battle=True, matched=True)}


def _lost(before: Record, matched: Record) -> list[str]:
    # A different move or card grade is not the same regression witness. Native
    # PowerReceived is the exception: on the comparison side the evidence is a
    # matched application/amount delta, not a second native receipt.
    return sorted(key for key, branches in before.items()
                  if key not in matched or branches.keys() - matched[key].keys() - {'received'})


def _execute(cases: list[_Case], out: Path, targets: set[str], commit: str, expected: Record,
             baseline: Record, limit: int | None) -> list:
    results = []
    with ExitStack() as stack:
        @cache
        def workers():
            return (stack.enter_context(headless.HeadlessOracleClient()), stack.enter_context(replay_worker.driver()),
                    scenario_spec.load_catalog(), differential.verifier_identity())

        identity = None
        for index, case in enumerate(cases):
            if limit is not None and index >= limit:
                break
            directory = out / f'{index:06d}'
            directory.mkdir()
            row = {'index': index, 'directory': directory.name, 'verdict': 'BLOCKED'}
            results.append(row)
            try:
                _require(campaign_store.digest(case.trace) == case.row['trace_sha256'], 'original trace changed')
                if case.row['origin'] == 'run':
                    row.update(_run_check(case, directory, targets))
                else:
                    row.update(_battle_check(case, directory, targets, workers))
                oracle = row['oracle']
                row['oracle_changes'] = sorted(k for k, v in baseline.items() if oracle.get(k) != v)
                row['lost_execution'] = _lost(case.row['execution'], row['matched'])
                _require(row['trace_sha256'] != case.row['trace_sha256'], 'reused trace')
                _require(_matches(commit, oracle) and all(oracle[k] == v for k, v in expected.items()),
                         'target runtime does not match the inventory')
                if identity is None:
                    identity = oracle
                _require(identity == oracle, 'mixed target oracle identities')
                if row['status'] != 'MATCH':
                    row['verdict'] = row['status']
                elif row['input_drift']:
                    row['verdict'] = 'INPUT_DRIFT'
                elif row['lost_execution']:
                    row['verdict'] = 'LOST_EXECUTION'
                elif row['native_drift']:
                    row['verdict'] = 'NATIVE_DRIFT'
                else:
                    row['verdict'] = 'RECHECKED'
            except _ERRORS as exc:
                row['error'] = str(exc)
    return results


def assess(diff: Record, root: Path, *, out_dir: Path | None = None, manifest: Record | None = None,
           limit: int | None = None) -> Record:
    """Return a deterministic plan, optionally running it in a new sibling tree."""
    root = root.resolve(strict=True)
    targets, widen = _scope(diff)
    meta = campaign_store.read_json(_inside(root, root / 'campaign.json'))
    _require(meta['schema'] == 'sts2.campaign.v1', 'not an initialized campaign')
    oracle = meta['oracle']
    campaign_store.assert_identity_match(oracle, oracle)
    old, new = _commit(diff['old']), _commit(diff['new'])
    expected = {}
    if manifest is not None:
        _require(manifest['schemaVersion'] == 1 and manifest['sourceFiles'] == diff['new']['sourceFiles']
                 and manifest['sourceSha256'] == diff['new']['sourceSha256'], 'target source tree mismatch')
        expected = {'assembly_sha256': manifest['gameFilesSha256']['sts2.dll'], 'game_version': manifest['gameVersion'],
                    'game_commit': manifest['gameCommit']}
        _require(_matches(new, expected), 'target commit mismatch')
    stale = not _matches(old, oracle)
    target_stale = not _matches(new, oracle) or any(oracle.get(k) != v for k, v in expected.items())
    issues, cases = [], []
    counts = {'unretained': 0, 'unretained_candidates': 0}
    if stale:
        issues.append({'error': 'campaign does not match baseline commit'})
        widen.add('StaleBaseline')
    if targets or widen:
        if not new:
            issues.append({'error': 'unknown target commit'})
        if diff['changes'] and not diff['legacy'] and diff['old']['sourceSha256'] == diff['new']['sourceSha256']:
            issues.append({'error': 'changed inventory with unchanged source tree'})
        if expected and diff['changes'] and oracle['assembly_sha256'] == expected['assembly_sha256']:
            issues.append({'error': 'changed inventory with unchanged target DLL'})
        verifier = _verifier(differential, issues) if meta['rounds'] else {}
        try:
            cases.extend(_runs(root, oracle, targets, bool(widen), issues))
        except _ERRORS as exc:
            issues.append({'origin': 'run', 'error': str(exc)})
        for entry in meta['rounds']:
            try:
                cases.extend(_battles(root, entry, oracle, targets, bool(widen), verifier, issues, counts))
            except _ERRORS as exc:
                issues.append({'origin': 'battle', 'round': entry['round_label'], 'error': str(exc)})
        if widen:
            for origin in sorted({'run', 'battle'} - {case.row['origin'] for case in cases}):
                issues.append({'origin': origin, 'error': 'no usable witnesses for broad recheck'})
        elif not cases:
            issues.append({'error': 'no usable archived evidence'})
    cases.sort(key=lambda c: (not c.row['execution'], c.row['origin'], c.row.get('round', ''), c.row['id']))
    missing = sorted(targets - {k for c in cases for k in c.row['execution']})
    result = {'schema': 'sts2.version-impact.v1', 'diff': diff, 'oracle': oracle, 'stale_baseline': stale,
              'stale_for_target': target_stale, 'target_runtime': expected, 'targets': sorted(targets),
              'widen': sorted(widen), 'issues': issues, 'missing_execution': missing, **counts,
              'selected': [case.row for case in cases], 'status': 'PLANNED' if cases else 'NO_CHANGE_DETECTED'}
    if out_dir is not None:
        out = out_dir.resolve()
        _require(not out.is_relative_to(root), 'output must be outside the original campaign')
        _require(limit is None or limit > 0, 'limit must be positive')
        out.mkdir(parents=True, exist_ok=False)
        if cases:
            if not expected:
                issues.append({'error': 'target DLL unbound: supply --target-manifest for certification'})
            checks = result['results'] = _execute(cases, out, targets, new, expected, oracle, limit)
            if any(c.get('oracle_changes') for c in checks):
                result['stale_for_target'] = True
            result['status'] = ('RECHECKED' if len(checks) == len(cases)
                                and all(c['verdict'] == 'RECHECKED' for c in checks) else 'REVIEW_REQUIRED')
    if issues or missing or diff['legacy']:
        result['status'] = 'INCOMPLETE'
    if out_dir is not None:
        campaign_store.write_json(out / 'impact.json', result)
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('diff', help='--diff --json output or - for stdin')
    parser.add_argument('campaign', type=Path)
    parser.add_argument('--execute', type=Path, metavar='NEW_DIR', help='rerun selected witnesses into a new directory')
    parser.add_argument('--target-manifest', type=Path, help='target decompilation.json binding source tree to DLL')
    parser.add_argument('--limit', type=int, help='maximum rechecks; partial execution cannot pass')
    args = parser.parse_args(argv)
    if args.limit is not None and not args.execute:
        parser.error('--limit requires --execute')
    try:
        diff = json.load(sys.stdin) if args.diff == '-' else campaign_store.read_json(Path(args.diff))
        manifest = campaign_store.read_json(args.target_manifest) if args.target_manifest else None
        result = assess(diff, args.campaign, out_dir=args.execute, manifest=manifest, limit=args.limit)
    except _ERRORS as exc:
        parser.error(str(exc))
    print(run_decisions.key(result))
    return int(result['status'] in ('INCOMPLETE', 'REVIEW_REQUIRED'))


if __name__ == '__main__':
    raise SystemExit(main())
