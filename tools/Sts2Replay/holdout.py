"""Precommit the execution pair and sampling rule, draw once, then retain every outcome."""
from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import json
from pathlib import Path
import secrets
import sys

from . import (batch_oracle, campaign_store as store, differential, headless, party_coverage,
               replay_worker, run_batch, run_coverage, run_evidence, scenario_fuzz, scenario_spec)
from .run_evidence import _equal, _require


_LIMIT = 2500
_RATIO = 0.25


def identity() -> dict:
    """Pin the actual binaries as well as the decision, sampling and comparison code."""
    with headless.HeadlessOracleClient() as client:
        caps = client.describe_capabilities()
    pair = party_coverage.identities(caps)
    game = Path(caps['runtime']['dll_path']).parent
    root = headless.ROOT
    host = headless.ORACLE_PROJECT.parent / 'bin/Debug/net9.0'
    paths = [root / name for name in ('lean-toolchain', 'lakefile.toml', 'lake-manifest.json',
                                       'Sts2Model.lean', 'docs/model_behavior_inventory.json')]
    for directory in ('Sts2Model', 'Sts2Sim'):
        paths.extend((root / directory).rglob('*.lean'))
    for directory in ('Sts2HeadlessOracle', 'Sts2CoreExtractor'):
        base = root / 'tools' / directory
        paths.extend(base.glob('*.csproj'))
        paths.extend(p for p in base.rglob('*.cs') if not {'bin', 'obj'}.intersection(p.relative_to(base).parts))
        paths.append(host / f'{directory}.dll')
    for pattern in ('batch_*.py', 'scenario_*.py', 'run_*.py', 'party_coverage.py', 'headless.py',
                    'campaign_store.py', 'holdout.py', 'plugin_loader.py'):
        paths.extend(Path(__file__).parent.glob(pattern))
    return dict(pair=pair, verifier=run_evidence.verifier_identity(), python=sys.version,
                libraries={name: store.digest(game / name) for name in ('0Harmony.dll', 'GodotSharp.dll')},
                files={str(p.relative_to(root)): store.digest(p) for p in sorted(paths)})


def _publish(path: Path, data: dict) -> str:
    with path.open('x', encoding='utf-8') as stream:
        json.dump(data, stream, ensure_ascii=False, allow_nan=False, sort_keys=True, separators=(',', ':'))
        stream.write('\n')
    return store.digest(path)


def freeze(root: Path, battles: int, runs: int) -> str:
    _require(min(battles, runs) > 0, 'both populations must be nonempty')
    root.mkdir(parents=True)
    design = dict(schema='sts2.holdout.v1', identity=identity(), frozen=store.utc_now(), battles=battles,
                  runs=runs, natural_ratio=_RATIO, round_size=runs, decision_limit=_LIMIT)
    return _publish(root / 'design.json', design)


def _design(root: Path, expected: str) -> dict:
    path = root / 'design.json'
    _equal(store.digest(path), expected, 'published design digest')
    design = store.read_json(path)
    _equal(design['identity'], identity(), 'frozen identity')
    return design


def _plan(design: dict, seed: int) -> dict:
    specs = scenario_fuzz.generate_fuzz_specs(scenario_spec.load_catalog(), count=design['battles'],
                                              fuzz_seed=seed, natural_ratio=design['natural_ratio'])
    runs = run_batch.schedule(seed, design['runs'])
    seeds = [s['seed'] for s in specs] + [c['config']['seed'] for c in runs]
    _require(len(set(seeds)) == len(seeds), 'duplicate seed in draw; do not redraw')
    return dict(battles=specs, runs=runs)


def draw(root: Path, expected: str) -> str:
    design = _design(root, expected)
    # Reserve before requesting entropy. A crash or rejected sample is not a redraw opportunity.
    with (root / 'draw.json').open('x', encoding='utf-8') as stream:
        seed = secrets.randbits(64)
        json.dump(dict(design=expected, seed=seed, drawn=store.utc_now()), stream)
    return _publish(root / 'inputs.json', dict(draw=store.digest(root / 'draw.json'), **_plan(design, seed)))


def _load(root: Path, expected: str) -> tuple[dict, int, dict]:
    _equal(store.digest(root / 'inputs.json'), expected, 'published input digest')
    inputs = store.read_json(root / 'inputs.json')
    _equal(store.digest(root / 'draw.json'), inputs['draw'], 'original draw')
    draw = store.read_json(root / 'draw.json')
    design = _design(root, draw['design'])
    _equal(inputs, dict(draw=inputs['draw'], **_plan(design, draw['seed'])), 'draw regeneration')
    return design, draw['seed'], inputs


def _files(root: Path) -> dict:
    return {str(p.relative_to(root)): store.digest(p) for name in ('battles', 'runs')
            for p in sorted((root / name).rglob('*')) if p.is_file()}


def _start(root: Path, expected: str, workers: int) -> None:
    _require(workers > 0, 'invalid worker count')
    _publish(root / 'attempt.json', dict(inputs=expected, started=store.utc_now(), workers=workers))
    # run_batch normally accepts resumptions. A holdout must never inherit earlier results.
    for name in ('runs', 'battles'):
        (root / name).mkdir()


def execute(root: Path, expected: str, workers: int) -> dict:
    design, seed, inputs = _load(root, expected)
    _start(root, expected, workers)
    batch, _ = batch_oracle.run_batch([(s['id'], s) for s in inputs['battles']], out_dir=root / 'battles',
                                      keep_traces='all', workers=workers)
    print(json.dumps({'battles': batch['status_counts']}), flush=True)
    runs = run_batch.batch(root / 'runs', seed=seed, count=design['runs'], round_size=design['round_size'],
                           limit=design['decision_limit'], workers=workers)
    after = identity()
    results = dict(inputs=expected, attempt=store.digest(root / 'attempt.json'), finished=store.utc_now(),
                   files=_files(root), battles=batch['status_counts'], runs=runs['totals']['statuses'],
                   identity_unchanged=after == design['identity'])
    digest = _publish(root / 'results.json', results)
    return dict(results_sha256=digest, battles=results['battles'], runs=results['runs'],
                complete=results['identity_unchanged'] and batch['trusted_status_counts'].get('MATCH', 0) == design['battles']
                and runs['totals']['statuses']['MATCH'] == design['runs'])


def _battle_lane(rows: list[dict], directory: Path, oracle: dict) -> int:
    frames = 0
    with replay_worker.driver() as run:
        for row in rows:
            _require(row['status'] == 'MATCH' and row['stop_reason'] == 'terminal'
                     and row['trace_path'] == f"traces/{row['id']}.sts2rec" and row['frames_matched'] > 0
                     and row['frames_total'] == row['frames_matched'] and not row['plugin_fallbacks'],
                     f"{row['id']}: not a trusted terminal match")
            report, _ = run_coverage._replay_battle(row, directory / row['trace_path'], run)
            _equal(store._extract_oracle_identity(report['version_metadata']), oracle, 'battle oracle')
            frames += len(report['frames'])
    return frames


def _run(case: dict, directory: Path, frozen: dict) -> dict:
    report = store.read_json(directory / 'runs' / (case['id'] + '.json'))
    _equal({k: report[k] for k in case}, case, 'run input')
    _equal(report['oracle'], frozen['pair']['oracle'], 'run oracle')
    _equal(report['verifier'], frozen['verifier'], 'run verifier')
    path = Path(report['trace_path']).resolve()
    _require(path.is_relative_to(directory / 'captures') and report['status'] == 'MATCH'
             and report['outcome'] in ('victory', 'defeat') and len(report['actions']) <= _LIMIT
             and report['audit']['trusted'] is True and not report['audit']['issues'],
             f"{case['id']}: not a trusted terminal run")
    _equal(run_evidence.validate(report, path), [], f"{case['id']}: run evidence")
    return run_batch._row(report)


def _bindings(inputs: dict, plan: dict, rows: list[dict]) -> None:
    _equal(plan['cases'], inputs['runs'], 'ordered run schedule')
    _equal(plan['round_size'], len(inputs['runs']), 'single feedback round')
    specs, invalid = batch_oracle._partition_specs([(s['id'], s) for s in inputs['battles']], scenario_spec.load_catalog())
    _require(not invalid, f'invalid draw: {invalid}')
    _equal([r['spec'] for r in rows], specs, 'ordered battle schedule')


def verify(root: Path, expected: str, workers: int) -> dict:
    """A digest alone is not a verdict. Re-run the verifier over each retained native stream."""
    _equal(store.digest(root / 'results.json'), expected, 'published results digest')
    results = store.read_json(root / 'results.json')
    _equal(store.digest(root / 'attempt.json'), results['attempt'], 'execution attempt')
    _equal(store.read_json(root / 'attempt.json')['inputs'], results['inputs'], 'executed draw')
    design, seed, inputs = _load(root, results['inputs'])
    _require(results['identity_unchanged'] is True, 'execution identity drifted')
    _equal(_files(root), results['files'], 'original evidence')
    battles, runs = root / 'battles', root / 'runs'
    plan = store.read_json(runs / 'plan.json')
    with (battles / 'results.jsonl').open(encoding='utf-8') as stream:
        rows = [json.loads(line) for line in stream]
    _bindings(inputs, plan, rows)
    _equal([plan['seed'], plan['limit']], [seed, design['decision_limit']], 'run plan')
    _equal(store.read_json(runs / 'feedback/0.json'), run_coverage.priorities(run_coverage.merge([])), 'no feedback')
    width = min(len(rows), workers)
    with ProcessPoolExecutor(max_workers=workers) as pool:
        jobs = [pool.submit(_battle_lane, rows[i::width], battles, plan['oracle']) for i in range(width)]
        frames = sum(j.result() for j in jobs)
        games = [pool.submit(_run, case, runs, design['identity']) for case in inputs['runs']]
        totals = run_batch._totals([job.result() for job in games])
    summary = store.read_json(battles / 'summary.json')
    _equal(summary['verifier'], differential.verifier_identity(), 'battle verifier')
    _equal(plan['oracle'], design['identity']['pair']['oracle'], 'batch oracle')
    _equal([summary['frames_total'], summary['frames_matched']], [frames, frames], 'battle frame counts')
    _equal(summary['trusted_status_counts'], {'MATCH': len(rows)}, 'trusted battles')
    _equal(totals, store.read_json(runs / 'summary.json')['totals'], 'run totals')
    _equal(design['identity'], identity(), 'verifier changed during replay')
    return dict(verified=expected, seed=seed, battles=Counter(s['mode'] for s in inputs['battles']),
                battle_frames=frames, runs=totals)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    commands = parser.add_subparsers(dest='stage', required=True)
    p = commands.add_parser('freeze')
    p.add_argument('--battles', type=int, default=2000)
    p.add_argument('--runs', type=int, default=330)
    for stage in ('draw', 'execute', 'verify'):
        p = commands.add_parser(stage)
        p.add_argument('sha256', help='digest published by the preceding stage')
        if stage != 'draw':
            p.add_argument('--workers', type=int, default=2)
    args = parser.parse_args()
    root = args.out.resolve()
    if args.stage == 'freeze':
        print(freeze(root, args.battles, args.runs))
    elif args.stage == 'draw':
        print(draw(root, args.sha256))
    elif args.stage == 'execute':
        result = execute(root, args.sha256, args.workers)
        print(json.dumps(result))
        return int(not result['complete'])
    else:
        print(json.dumps(verify(root, args.sha256, args.workers)))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
