"""Audit settled event paths and replay alternate native offers from a verified prefix.

    uv run python tools/Sts2Replay/event_paths.py runs/*.json --out ledger.json
    uv run python tools/Sts2Replay/event_paths.py run.json --fork 28:1 --fork-dir fresh --out forks.json

Only MATCH and TRUNCATED reports re-admitted by run_coverage.collect are inputs.
Paths are ordered native text keys, not indices. Outcome variants are observed
player deltas, not proof of distinct RNG branches or attribution to one effect.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import random
import re

if __package__:
    from . import recording, run_coverage, run_decisions, run_differential, run_evidence, run_policy, scenario_spec
else:
    import recording
    import run_coverage
    import run_decisions
    import run_differential
    import run_evidence
    import run_policy
    import scenario_spec


_END = {'map', 'next_act', 'terminal'}


def _catalog() -> dict:
    """Index IsAllowed overrides; null inherits EventModel's unconditional true.

    These are pool predicates, not an assertion that hooks cannot redirect a room.
    """
    models = scenario_spec.ROOT / 'reference/sts2/MegaCrit.Sts2.Core.Models.Events'
    names = {name.replace('_', ''): name for name in run_coverage._catalog().names['events']}
    result = {}
    for path in models.glob('*.cs'):
        name = names.get(path.stem.upper())
        if not name:
            continue
        text = path.read_text(encoding='utf-8')
        source = path.relative_to(scenario_spec.ROOT).as_posix()
        guard = re.search(r'public override bool IsAllowed\(IRunState runState\)\s*\{(.*?)\n\t\}', text, re.S)
        if not guard and 'override bool IsAllowed' in text:
            raise ValueError(f'unrecognized condition in {source}')
        line = text.count('\n', 0, text.index('GenerateInitialOptions()')) + 1
        result[name] = {'ancient': ': AncientEventModel' in text, 'options': f'{source}:{line}',
                        'is_allowed': ' '.join(guard[1].split()) if guard else None}
    if missing := set(names.values()) - result.keys():
        raise ValueError(f'missing native event definitions: {sorted(missing)}')
    return result


def _delta(before: dict, after: dict) -> dict:
    result = {k: after[k] - before[k] for k in ('hp', 'max_hp', 'gold') if before[k] != after[k]}
    for key in ('deck', 'relics', 'potions'):
        previous, current = (Counter(run_decisions.key(item) for item in p[key] if item is not None)
                             for p in (before, after))
        if previous != current:
            result[key] = {'added': [json.loads(x) for x in sorted((current - previous).elements())],
                           'removed': [json.loads(x) for x in sorted((previous - current).elements())]}
    return result


def _decisions(path: Path):
    receipts = []
    for line in recording.recording_lines(path):
        row = json.loads(line)
        if row['event_kind'] == 'event_option_chosen':
            receipts.append(row['payload'])
        elif row['event_kind'] == 'run_decision':
            room = row['state_snapshot']['run_state']['room_stack']
            chosen = run_evidence.event_selection(row['payload']['action'], receipts) if receipts else None
            yield row['payload'], chosen, room[-1]['model_id'] if room else None
            receipts.clear()


def _options(payload: dict, name: str) -> dict:
    """Verify legal rows against the native page, preserving gaps around locked rows."""
    options = payload['observation']['event_options']
    available = {}
    for action in payload['legal_actions']['actions']:
        if action['kind'] != 'choose_event_option':
            continue
        i = action['index']
        option = options[i]
        if (i != option['index'] or option['is_locked'] or action['event_id'] != name
                or not option['text_key'] or action['text_key'] != option['text_key']
                or option['relic_id'] != ('RELIC.' + action['entry'] if action['entry'] else None)):
            raise ValueError(f'inconsistent native offer {name}:{i}')
        available[i] = option
    return available


def _claim(action: dict, previous: dict, menu: dict) -> dict:
    i = action['reward_index']
    reward = previous['rewards'][i]
    if 'card_index' not in action:
        return reward
    j = action['card_index']
    if j < len(reward['cards']):
        return {'card': reward['cards'][j]}
    # HeadlessSession.Rewards.cs:116–121,142–156 appends alternatives after
    # the cards. A Skip or Reroll records an action, not an obtained card.
    choice, = (a for a in menu['legal_actions']['actions'] if a['kind'] == 'claim_reward'
               and a['reward_index'] == i and a['card_index'] == j)
    option, = (a for a in menu['observation']['rewards'][i]['alternatives'] if a['card_index'] == j)
    if not choice.get('alternative') or choice['alternative'] != option['alternative']:
        raise ValueError('inconsistent reward alternative')
    return {'alternative': choice['alternative']}


def _extract(frames: list[dict], native) -> list[dict]:
    visits = []
    visit = None
    offers = {}
    previous = menu = None
    ancients = {}
    for frame, (payload, chosen, room) in zip(frames, native, strict=True):
        step, view, action = frame['step'], frame['observed'], frame['action']
        obs = payload['observation']
        phase = view['phase']
        if visit is not None:
            name = visit['event']
            kind = action['kind']
            if kind == 'choose_event_option':
                offer = offers[action['index']]
                if (not chosen or chosen['event_id'] != 'EVENT.' + name
                        or chosen['chosen_option_index'] != offer['index']
                        or chosen['text_key'] != offer['text_key'] or chosen['relic_id'] != offer['relic_id']):
                    raise ValueError(f'inconsistent native selection {name} at step {step}')
                visit['path'].append(offer['text_key'])
                visit['pages'][-1].update(selected=action['index'], result_seq=frame['seq'])
            elif kind == 'buy' and previous['phase'] == 'shop':
                # FakeMerchant has no event options. A paid purchase, not entry
                # or opening the map, is the separate custom shop witness.
                before, after = previous['state']['player'], view['state']['player']
                old, new = (sum(r['entry'] == action['entry'] for r in p['relics']) for p in (before, after))
                if (new != old + 1 or before['gold'] - after['gold'] != action['cost']
                        or any(item['entry_id'] == action['entry_id'] for item in view['stock'])):
                    raise ValueError('unconfirmed event shop purchase')
                visit['path'].append('buy:' + action['entry'])
            elif kind == 'answer_choice' and previous['phase'] == 'choice':
                domain, = (a for a in previous['legal'] if a['kind'] == kind)
                visit['answers'].append({'step': step, 'choice': action['choice_id'],
                                         'picked': [domain['options'][i] for i in action['option_indices']]})
            elif kind == 'claim_reward':
                visit['claims'].append({'step': step, 'picked': _claim(action, previous, menu)})
            elif kind == 'reload_room':
                raise ValueError('cannot attribute event effects across room reload')
            if phase == 'combat' and previous['phase'] != 'combat':
                visit['combats'].append(view['encounter'])
            if phase in _END:
                if visit['path']:
                    visit.update(end=step, outcome=view['terminal'] or phase,
                                 delta=_delta(start, view['state']['player']))
                    visits.append(visit)
                visit = None
        panel = obs['room_view']
        if phase in ('event', 'ancient') or (phase == 'shop' and panel['kind'] == 'Event'):
            name = obs['event_id']
            if not name or room != 'EVENT.' + name:
                raise ValueError('native room and event disagree')
            if phase == 'ancient':
                ancients[view['act']] = name
            if visit is None:
                start = view['state']['player']
                visit = {'event': name, 'start': step, 'act': view['state']['act'], 'floor': view['floor'],
                         'before': {**{k: start[k] for k in ('hp', 'max_hp', 'gold', 'character', 'potions')},
                                    'relics': [r['entry'] for r in start['relics']],
                                    'deck': [c['entry'] for c in start['deck']]},
                         'ancient': ancients.get(view['act']), 'cursor': view['state']['room_cursors']['events'],
                         'path': [], 'pages': [], 'answers': [], 'claims': [], 'combats': []}
            if visit['event'] != name or view.get('event', name) != name or visit['floor'] != view['floor']:
                raise ValueError('event changed without settlement')
            if phase != 'shop':
                offers = _options(payload, name)
                visit['pages'].append({'step': step, 'seq': frame['seq'], 'selected': None,
                                       'legal': {str(i): o['text_key'] for i, o in offers.items()},
                                       'locked': [o['text_key'] for o in obs['event_options'] if o['is_locked']]})
        previous, menu = view, payload
    return visits


def _collect(report: dict, path: Path) -> dict:
    if report['status'] not in ('MATCH', 'TRUNCATED'):
        raise ValueError(f"{path}: cannot count {report['status']}")
    coverage = run_coverage.collect(report)  # digest, native actions, fresh Lean predictions
    visits = _extract(report['frames'], _decisions(Path(report['trace_path'])))
    settled = {page['result_seq'] for visit in visits for page in visit['pages'] if page['selected'] is not None}
    matched = {}
    for name, item in coverage['items']['events'].items():
        labels = [label for label, (_, seq) in item.get('matched', {}).items() if seq in settled]
        if labels:
            matched[name] = sorted(labels)
    return {'report': str(path), 'config': report['config'], 'status': report['status'], 'identity': coverage['identity'],
            'trace_sha256': report['trace_sha256'], 'visits': visits, 'matched_options': matched}


def collect(path: Path) -> dict:
    return _collect(json.loads(path.read_bytes()), path)


def _forks(runs: list[dict]) -> list[dict]:
    """Shortest observed opportunity per as-yet unexecuted label prefix."""
    seen = set()
    candidates = {}
    for run in runs:
        for visit in run['visits']:
            prefix = (visit['event'],)
            for page in visit['pages']:
                for i, key in page['legal'].items():
                    branch = (*prefix, key)
                    if branch not in candidates or page['step'] < candidates[branch]['step']:
                        candidates[branch] = {'report': run['report'], 'step': page['step'],
                                              'index': int(i), 'text_key': key}
                if page['selected'] is not None:
                    prefix = (*prefix, page['legal'][str(page['selected'])])
                    seen.add(prefix)
    return sorted((v for k, v in candidates.items() if k not in seen), key=lambda v: v['step'])


def _script(client, actions: list[dict], step: int, index: int, key: str):
    """Replay inputs only. Resolve every new choice against the current native offer."""
    for i in range(step):
        yield actions[i]
    rng = random.Random(0)
    history = []
    first = True
    while True:
        raw = client.legal_actions()
        if any(a['kind'] in ('select_map_node', 'advance_act') for a in raw):
            return
        options = [a for a in raw if a['kind'] == 'choose_event_option']
        if first:
            if not any(a['index'] == index and a['text_key'] == key for a in options):
                raise ValueError('fork label unavailable on replay')
            first = False
            yield {'kind': 'choose_event_option', 'index': index}
        else:
            obs = client.observe()
            obs['event_options'] = options
            action = run_policy.choose('survival', obs, run_decisions.native_domains(raw), rng=rng, history=history)
            history.append(action)
            yield action


def _explore(source: dict, row: dict, requests: list[str], directory: Path, limit: int):
    labels = {(p['step'], int(i)): label for v in row['visits'] for p in v['pages']
              for i, label in p['legal'].items() if int(i) != p['selected']}
    plan = {}
    for request in requests:
        step, index = map(int, request.split(':'))
        if (step, index) not in labels:
            raise ValueError(f'expected a different legal option at {request}')
        plan[step, index] = labels[step, index]
    directory.mkdir(parents=True)
    with run_differential.runner(stderr=directory / 'native.log') as session:
        if source['oracle'] != session.oracle or source['verifier'] != session.verifier:
            raise ValueError('source does not match the current execution pair')
        for (step, index), label in plan.items():
            name = f'fork_{step}_{index}'
            script = _script(session.client, source['actions'], step, index, label)
            report = session.play(source['config'], directory, run_id=name, policy='scripted',
                                  script=script, limit=step + limit)
            yield directory / f'{name}.json', step, index, run_differential.summary(report)
            if not report['audit']['trusted']:
                return


def _summary(runs: list[dict], catalog: dict) -> dict:
    routes = defaultdict(lambda: defaultdict(set))
    options = defaultdict(set)
    for run in runs:
        for name, matched in run['matched_options'].items():
            options[name].update(matched)
        for visit in run['visits']:
            outcome = run_decisions.key([visit[k] for k in ('outcome', 'combats', 'delta')])
            routes[visit['event']][tuple(visit['path'])].add(outcome)
    if len({r['identity'] for r in runs}) > 1:
        raise ValueError('incompatible execution pairs')
    if unknown := routes.keys() - catalog.keys():
        raise ValueError(f'unknown event identities: {sorted(unknown)}')
    return {'reports': dict(Counter(r['status'] for r in runs)), 'missing_option_events': sorted(catalog.keys() - options),
            'missing_settled_events': sorted(catalog.keys() - routes),
            'events': {name: {'matched_options': len(options[name]), 'settled_paths': len(routes[name]),
                              'multiple_outcomes': sum(len(v) > 1 for v in routes[name].values())}
                       for name in sorted(catalog)}}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reports', type=Path, nargs='+')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--fork', action='append', metavar='STEP:INDEX',
                        help='replay one report up to STEP, then choose a different option and settle')
    parser.add_argument('--fork-dir', type=Path, help='fresh directory for fork reports and native traces')
    parser.add_argument('--limit', type=int, default=100, help='maximum actions after each fork point')
    args = parser.parse_args()
    if bool(args.fork) != bool(args.fork_dir) or (args.fork and len(args.reports) != 1) or args.limit < 1:
        parser.error('forking requires one source, --fork, --fork-dir and a positive limit')
    catalog = _catalog()
    failures = []
    with args.out.open('x', encoding='utf-8') as output:
        if args.fork:
            path, = args.reports
            source = json.loads(path.read_bytes())
            runs = [_collect(source, path)]
            attempts = list(_explore(source, runs[0], args.fork, args.fork_dir, args.limit))
            for path, step, index, result in attempts:
                if result['status'] not in ('MATCH', 'TRUNCATED'):
                    failures.append(result)
                    continue
                row = collect(path)
                if not any(p['step'] == step and p['selected'] == index for v in row['visits'] for p in v['pages']):
                    failures.append(dict(result, reason='fork did not settle'))
                else:
                    runs.append(row)
        else:
            runs = [collect(path) for path in args.reports]
        summary = _summary(runs, catalog)
        json.dump({'summary': summary, 'catalog': catalog, 'runs': runs,
                   'untried': _forks(runs), 'failures': failures}, output, ensure_ascii=False)
    print(json.dumps(summary))
    return int(bool(failures))


if __name__ == '__main__':
    raise SystemExit(main())
