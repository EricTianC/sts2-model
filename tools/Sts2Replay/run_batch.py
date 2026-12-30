"""Run deterministic natural games. Feed only validated earlier rounds into exploration."""

from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from contextlib import ExitStack
import json
import os
from pathlib import Path
import random
import tempfile

if __package__:
    from . import (campaign_store, headless, replay_compare, run_campaign, run_coverage,
                   run_differential, run_evidence, run_reduction)
else:
    import campaign_store
    import headless
    import replay_compare
    import run_campaign
    import run_coverage
    import run_differential
    import run_evidence
    import run_reduction


_POLICIES = ('survival', 'coverage_guided', 'search', 'adversarial', 'random_legal')


def schedule(seed: int, count: int, *, policy: str | None = None) -> list[dict]:
    """One 66-run cycle covers the full character × ascension product."""
    if count < 1 or (policy and policy not in _POLICIES):
        raise ValueError('expected at least one game and an automatic policy')
    result = []
    for i in range(count):
        rng = random.Random(f'{seed}:{i}')
        text = ''.join(rng.choices('0123456789ABCDEFGHJKLMNPQRSTUVWXYZ', k=12))
        character = headless.ALL_CHARACTERS[i % len(headless.ALL_CHARACTERS)]
        config = run_differential.seeded(text, character, i % 11)
        result.append(dict(id=f'run_{seed}_{i:05d}', config=config, policy=policy or _POLICIES[i % len(_POLICIES)],
                           policy_seed=rng.getrandbits(64)))
    return result


def _row(report: dict) -> dict:
    row = run_differential.summary(report)
    row.update(config=report['config'], policy=report['policy'])
    if report['status'] == 'DIVERGED':
        row['signature'] = run_reduction.signature(report)
    phases = Counter()
    bosses = []
    if report['audit']['trusted']:
        for frame in report['frames']:
            if frame['predicted'] is None or frame['differences']:
                break
            action = frame['action']
            if action is None:  # The initial observation has no submitted decision.
                continue
            view = frame['observed']
            phases[view['phase']] += 1
            if (action['kind'] == 'select_map_node' and action['point_type'] == 'Boss'
                    and view['act'] == 2 and view['phase'] == 'combat'):
                bosses.append(view['encounter'])
    return dict(row, matched_phases=dict(phases), final_bosses=bosses)


def _totals(rows: list[dict]) -> dict:
    statuses = Counter({s: 0 for s in run_differential.STATUSES})
    outcomes, phases, signatures = Counter(), Counter(), Counter()
    for row in rows:
        statuses[row['status']] += 1
        if row['status'] == 'MATCH' and row['audit']['trusted']:
            outcomes[row['outcome']] += 1
        phases.update(row['matched_phases'])
        if 'signature' in row:
            signatures[row['signature']] += 1
    return dict(total=len(rows), statuses=dict(statuses), terminal=dict(outcomes), matched_phases=dict(phases),
                matched_decisions=sum(phases.values()), signatures=dict(signatures),
                last_act=dict(Counter(str(r['act']) for r in rows)), policies=dict(Counter(r['policy'] for r in rows)),
                characters=dict(Counter(r['config']['character'] for r in rows)),
                ascensions=dict(Counter(str(r['config']['ascension']) for r in rows)),
                double_boss=[r['id'] for r in rows if len(set(r['final_bosses'])) == 2])


def _lane(root: Path, cases: list[dict], plan: dict, priorities: dict, campaign: Path | None) -> tuple[list[dict], dict]:
    rows = []
    with ExitStack() as stack:
        pair = None

        def validated():
            nonlocal pair
            for case in cases:
                name = case['id']
                path = root / 'runs' / (name + '.json')
                if path.exists():
                    report = campaign_store.read_json(path)
                else:
                    if pair is None:
                        pair = stack.enter_context(run_differential.runner())
                        if pair.oracle != plan['oracle'] or pair.verifier != plan['verifier']:
                            raise ValueError('execution pair changed during the batch')
                    # Publish only a complete report. A crash leaves the partial
                    # attempt on disk and cannot turn it into a finished game.
                    attempt = Path(tempfile.mkdtemp(dir=root / 'captures', prefix=name + '.'))
                    report = pair.play(case['config'], attempt, run_id=name, limit=plan['limit'],
                                       policy=case['policy'], policy_seed=case['policy_seed'], coverage=priorities)
                    os.link(attempt / path.name, path)
                    if not report['audit']['trusted']:
                        stack.close()
                        pair = None
                if (any(report[k] != value for k, value in case.items()) or report['verifier'] != plan['verifier']
                        or report['oracle'] != plan['oracle'] or len(report['actions']) > plan['limit']):
                    raise ValueError(f'{name}: stored result does not belong to this plan')
                if report['trace_path'] and not Path(report['trace_path']).resolve().is_relative_to(root / 'captures'):
                    raise ValueError(f'{name}: trace outside batch')
                if report['audit']['trusted'] is not (report['status'] not in ('ORACLE_ERROR', 'UNTRUSTED')):
                    raise ValueError(f'{name}: verdict and audit disagree')
                if campaign:
                    evidence = run_campaign.ingest_batch(campaign, report, source_dir=root / 'captures')
                    if evidence is not None:
                        yield evidence
                elif report['audit']['trusted']:
                    yield run_coverage.collect(report)
                rows.append(_row(report))
        coverage = run_coverage.merge(validated())
    return rows, coverage


def _pin(path: Path, expected: dict) -> None:
    if not path.exists():
        campaign_store.write_json(path, expected)
    elif next(replay_compare.differences(campaign_store.read_json(path), expected), None) is not None:
        raise ValueError(f'{path}: configuration, evidence identity or policy feedback changed')


def batch(root: Path, *, count: int, seed: int, workers: int, round_size: int = 32,
          limit: int = 2500, policy: str | None = None, campaign: Path | None = None) -> dict:
    if min(workers, round_size) < 1 or limit < 0:
        raise ValueError('invalid worker count, round size or decision limit')
    cases = schedule(seed, count, policy=policy)
    root = root.resolve()
    for name in ('runs', 'captures'):
        (root / name).mkdir(parents=True, exist_ok=True)
    with headless.HeadlessOracleClient() as client:
        oracle = campaign_store._extract_oracle_identity(client.describe_capabilities())
    plan = dict(schema='sts2.run-batch.v1', seed=seed, cases=cases, round_size=round_size, limit=limit, oracle=oracle,
                verifier=run_evidence.verifier_identity(),
                scheduler=campaign_store.digest(Path(__file__)), feedback=campaign_store.digest(Path(run_coverage.__file__)))
    _pin(root / 'plan.json', plan)
    if campaign:
        campaign_store.init_campaign(campaign, exist_ok=True)
    rows = []
    coverage = run_coverage.merge([])
    with ProcessPoolExecutor(max_workers=min(workers, count, round_size)) as pool:
        for offset in range(0, count, round_size):
            # Advance only at a barrier: worker completion order must not affect decisions.
            group = cases[offset:offset + round_size]
            priorities = run_coverage.priorities(coverage)
            # This exact input can drive a single --coverage rerun after a model change.
            _pin(root / 'feedback' / f'{offset}.json', priorities)
            width = min(workers, len(group))
            jobs = [pool.submit(_lane, root, group[i::width], plan, priorities, campaign) for i in range(width)]
            parts = [job.result() for job in jobs]
            coverage = run_coverage.merge([coverage, *(c for _, c in parts)])
            finished = sorted((r for results, _ in parts for r in results), key=lambda r: r['id'])
            rows.extend(finished)
            summary = dict(schema='sts2.run-batch-summary.v1', complete=len(rows) == count, totals=_totals(rows),
                           coverage=coverage['metrics'], runs=rows)
            campaign_store.write_json(root / 'summary.json', summary)
            print(json.dumps({'games': len(rows), 'statuses': summary['totals']['statuses']}), flush=True)
    campaign_store.write_json(root / 'coverage.json', coverage)
    campaign_store.write_json(root / 'priorities.json', run_coverage.priorities(coverage))
    return summary


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out-dir', type=Path, required=True)
    p.add_argument('--seed', required=True, type=int)
    p.add_argument('--count', required=True, type=int)
    p.add_argument('--workers', default=1, type=int)
    p.add_argument('--round-size', default=32, type=int)
    p.add_argument('--limit', default=2500, type=int)
    p.add_argument('--policy', choices=sorted(set(_POLICIES)))
    p.add_argument('--campaign', type=Path)
    a = p.parse_args()
    report = batch(a.out_dir, count=a.count, seed=a.seed, workers=a.workers, round_size=a.round_size,
                   limit=a.limit, policy=a.policy, campaign=a.campaign)
    return int(report['totals']['statuses']['MATCH'] != a.count)


if __name__ == '__main__':
    raise SystemExit(main())
