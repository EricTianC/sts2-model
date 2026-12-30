"""Behavior evidence, not a checklist of scenarios or a proof of rule completeness.

collect(report, *, trace_path=None, witnesses=()) validates a continuous run and
its native recorder file. Each witness is (independent MATCH report, trace Path).
collect_battle(row, *, trace_path) audits and replays a retained batch trace.
merge(iterable_of_collections) unions validated collections from one origin and
one oracle/verifier pair. Serialize the result for display or priorities(result),
not as an alternative to the source reports when certifying a new aggregate.

L0: inventory. L1: corresponding Lean implementation. L2: native execution or
observable effect. L3: same evidence within the consecutive matched prefix.
L4: matched branch obligations (declared and encountered, not all possible game
states). L5: linked effects in a matched transition. L6: the same matched
behavior reproduced in an independent validated run. L4–6 are independent
refinements of L3: reproducing one path doesn't certify all the other paths.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from functools import cache
import hashlib
import json
from pathlib import Path
import re
from typing import NamedTuple

if __package__:
    from . import (batch_evidence, differential, oracle_audit, protocol, protocol_projection,
                   recording, replay_compare, scenario_spec)
else:
    import batch_evidence
    import differential
    import oracle_audit
    import protocol
    import protocol_projection
    import recording
    import replay_compare
    import scenario_spec


class CoverageError(ValueError):
    """The input cannot support a coverage claim."""


SCHEMA = 'sts2.run-coverage.v1'
CATEGORIES = ('cards', 'relics', 'powers', 'potions', 'monsters', 'events', 'rooms')
# Public decision vocabulary for Core.Enums.MapPointType, excluding unassigned.
_ROOM_BRANCHES = {
    'Shop': ('enter', 'buy', 'leave_room'), 'Treasure': ('enter', 'open_chest', 'take_treasure'),
    'RestSite': ('enter', 'rest', 'leave_room'), 'Ancient': ('enter', 'choose_event_option'),
    'Monster': ('enter', 'play_card', 'end_turn'), 'Elite': ('enter', 'play_card', 'end_turn'),
    'Boss': ('enter', 'play_card', 'end_turn'), 'Unknown': ('enter', 'resolved:combat', 'resolved:event'),
}


def _equal(a, b) -> bool:
    return next(replay_compare.differences(a, b), None) is None


def _require(condition, message: str) -> None:
    if not condition:
        raise CoverageError(message)


@dataclass(frozen=True)
class _Catalog:
    names: dict[str, set[str]]
    implemented: dict[str, set[str]]
    branches: dict[tuple[str, str], set[str]]
    targets: dict[tuple[str, str], str]


@cache
def _catalog() -> _Catalog:
    """Intersect the audited DLL inventory with the verified Lean definition lists."""
    inventory = scenario_spec.load_catalog()
    root = scenario_spec.ROOT / 'Sts2Model'
    content = root / 'Content'
    names = {k: set(inventory[k]) for k in CATEGORIES[:5]}
    branches = defaultdict(set)
    targets = {}
    implemented = {k: set() for k in CATEGORIES}
    # Card/Potion/Monster Verify.lean certify the flattened definition lists.
    # Limit parsing to definitions, not strings mentioned in effects or comments.
    for category in ('cards', 'potions', 'monsters', 'events'):
        files = sorted((content / category.title()).glob('*.lean'))
        if category == 'events':
            files.append(content / 'Encounters' / 'Ancients.lean')
        for path in files:
            text = path.read_text(encoding='utf-8')
            if category == 'monsters':
                # Parameterized MonsterDef constructors used by the roster lists.
                implemented[category].update(re.findall(
                    r'^  (?:mkDecimillipedeSegment|battleFriendDef) "([A-Z0-9_]+)"', text, re.M))
            pattern = r'^  (?:[\[,] )?\{ id := "([A-Z0-9_]+)"'
            positions = list(re.finditer(pattern, text, re.M))
            for i, match in enumerate(positions):
                entry = match[1]
                end = positions[i + 1].start() if i + 1 < len(positions) else len(text)
                body = text[match.end():end]
                if category == 'monsters':
                    if not re.match(r'\s*, initialStateId :=', body):
                        continue
                    # Literal move definitions plus move constructors. Dynamically
                    # encountered intentions extend this lower bound at runtime.
                    moves = re.findall(r'(?:moveId :=|attackMove|mercAttack|strike) "([A-Z0-9_]+)"', body)
                    branches[category, entry].update('move:' + m for m in moves)
                elif category in ('cards', 'potions'):
                    target = re.search(r'\btargetType := \.(\w+)', body)
                    if not target or (category == 'cards' and 'onPlay := some' not in body):
                        continue
                    targets[category, entry] = target[1]
                implemented[category].add(entry)
    names['events'] = set(implemented['events'])
    names['rooms'] = set(_ROOM_BRANCHES)
    implemented['rooms'] = set(names['rooms'])
    # Content/Registry.lean and Relics/Run.lean prove the two catalog bijections.
    for category in ('powers', 'relics'):
        text = (root / 'Catalog' / f'{category.title()}.lean').read_text(encoding='utf-8')
        implemented[category].update(re.findall(r'⟨"([A-Z0-9_]+)",', text))
        if category == 'powers':
            counters = set(re.findall(r'⟨"([A-Z0-9_]+)", "\w+", \.\w+, \.counter,', text))
    for category, entries in names.items():
        _require(entries and implemented[category], f'empty catalog: {category}')
        implemented[category].intersection_update(entries)
        for entry in entries:
            required = branches[category, entry]
            if category in ('cards', 'potions'):
                grades = ['base'] if category == 'cards' else ['use']
                if category == 'cards' and scenario_spec.card_can_upgrade(inventory['cards'][entry]):
                    grades.append('upgraded')
                # These are observable execution contexts, not reconstructed
                # OnPlay predicates. A base play never covers an upgraded one.
                target = targets.get((category, entry))
                if target == 'anyEnemy':
                    conditions = ('enemy:blocked', 'enemy:open')
                elif target in ('anyAlly', 'anyPlayer'):
                    conditions = ('ally:blocked', 'ally:open')
                else:
                    conditions = ('untargeted:opening', 'untargeted:later')
                required.update(f'{g}:{c}' for g in grades for c in conditions)
            elif category == 'powers':
                required.update(('apply', 'remove'))
                if entry in counters:
                    required.add('stack')
                    if scenario_spec.overrides(inventory[category][entry], 'AfterSideTurnEnd'):
                        required.add('decrease:turn')
            elif category == 'relics':
                required.update(('pickup', 'state_change'))
            elif category == 'rooms':
                required.update(_ROOM_BRANCHES[entry])
    return _Catalog(names, implemented, dict(branches), targets)


class _Fact(NamedTuple):
    category: str
    entry: str
    kind: str
    branch: str


@dataclass(frozen=True)
class _Source:
    origin: str
    identity: str
    run_id: str
    digest: str
    status: str
    facts: tuple[tuple[_Fact, int], ...]
    witnesses: tuple[tuple[str, str], ...] = ()


class _Collection(dict):
    """Retain immutable validated facts; display edits cannot promote an item."""

    def __init__(self, sources: tuple[_Source, ...], **data):
        super().__init__(schema=SCHEMA, **data)
        self.sources = sources


def _player(view: dict) -> dict:
    state = view.get('state', {})
    if 'players' in state:
        player, = state['players'].values()
        return player
    return state.get('player', {})


def _singletons(items: list[dict], key) -> dict:
    # Do not conflate identical entries belonging to different instances.
    unique = {}
    for item in items:
        name = key(item)
        unique[name] = None if name in unique else item
    return unique


def _power_key(power: dict) -> tuple:
    return tuple(power.get(k) for k in ('entry', 'instanceType', 'applierId', 'targetId'))


def _effects(before: dict, after: dict) -> Iterator[tuple[str, str, str]]:
    """Deltas only across comparable projections of the same persistent object."""
    left, right = _player(before), _player(after)
    if 'relics' in left and 'relics' in right:
        old = _singletons(left['relics'], lambda r: r['entry'])
        new = _singletons(right['relics'], lambda r: r['entry'])
        for entry in new.keys() - old.keys():
            yield 'relics', entry, 'pickup'
        for entry in old.keys() & new.keys():
            a, b = old[entry], new[entry]
            if not a or not b:
                continue
            for field in ('counter', 'display_amount', 'status', 'is_used_up', 'is_melted'):
                if field in a and field in b and not _equal(a[field], b[field]):
                    yield 'relics', entry, 'state_change'
                    yield 'relics', entry, 'changed:' + field
    previous, current = before.get('state', {}), after.get('state', {})
    if before.get('combat_index') != after.get('combat_index'):
        return
    for cid, owner in current.get('creatures', {}).items():
        prior = previous.get('creatures', {}).get(cid)
        if (not prior or owner['model'] != prior['model'] or 'powers' not in prior
                or 'powers' not in owner or min(owner['current_hp'], prior['current_hp']) <= 0):
            continue
        old = _singletons(prior['powers'], _power_key)
        new = _singletons(owner['powers'], _power_key)
        for key in old.keys() - new.keys():
            yield 'powers', key[0], 'remove'
        for key in new.keys() - old.keys():
            yield 'powers', key[0], 'apply'
        for key in old.keys() & new.keys():
            if not old[key] or not new[key]:
                continue
            a, b = old[key]['amount'], new[key]['amount']
            if type(a) is not int or type(b) is not int or a == b:
                continue
            if a * b > 0 and abs(b) > abs(a):
                yield 'powers', key[0], 'stack'
            elif a > b > 0 and previous['round_number'] < current['round_number']:
                yield 'powers', key[0], 'decrease:turn'
            else:
                yield 'powers', key[0], 'amount_change'


def _qualified(category: str, name: str, play: dict, before: dict) -> Iterator[str]:
    grade = 'use'
    if category == 'cards':
        upgrade = play.get('card_upgrade_level')
        if type(upgrade) is not int or upgrade < 0:
            return
        grade = 'upgraded' if upgrade else 'base'
        yield grade
    state = before.get('state', {})
    target_id = play.get('target_combat_id')
    expected = _catalog().targets.get((category, name))
    if expected in ('anyEnemy', 'anyAlly', 'anyPlayer'):
        target = state.get('creatures', {}).get(str(target_id))
        if type(target_id) is not int or not target or target['current_hp'] <= 0:
            return
        model = play.get('target_model_id')
        if model and model.split('.')[-1] != target['model']:
            return
        kind = 'enemy' if 'monster' in target else 'ally'
        yield 'target:' + target['model']
        yield f"{grade}:{kind}:" + ('blocked' if target['block'] > 0 else 'open')
    elif expected and type(state.get('round_number')) is int and state['round_number'] > 0:
        yield f'{grade}:untargeted:' + ('opening' if state['round_number'] == 1 else 'later')


def _history_entry(value, prefix: str) -> str:
    _require(isinstance(value, str) and value.startswith(prefix + '.'), f'invalid native {prefix} ID')
    return value[len(prefix) + 1:]


class _Scan:
    """One scan, recording earliest native sequence numbers per qualified fact."""

    def __init__(self):
        self.facts: dict[_Fact, int] = {}
        self.room = None
        self.route = ''
        self.matched = True
        self.seq = 0

    def mark(self, category: str, entry: str, kind: str, branch: str):
        if entry in _catalog().names[category]:
            self.facts.setdefault(_Fact(category, entry, kind, branch), self.seq)

    def hit(self, category: str, entry: str, branch: str):
        self.mark(category, entry, 'native', branch)
        if self.matched:
            self.mark(category, entry, 'matched', branch)

    def link(self, left: tuple[str, str], right: tuple[str, str], relation: str):
        if (not self.matched or left == right or left[1] not in _catalog().names[left[0]]
                or right[1] not in _catalog().names[right[0]]):
            return
        for source, other in ((left, right), (right, left)):
            self.mark(*source, 'interactions', ':'.join((*other, relation)))

    def opportunities(self, view: dict):
        for creature in view['state'].get('creatures', {}).values():
            monster = creature.get('monster')
            if monster and monster.get('next_move_id'):
                self.mark('monsters', creature['model'], 'opportunities', 'move:' + monster['next_move_id'])
        for action in view.get('legal', ()):
            if action['kind'] == 'choose_event_option' and view.get('event'):
                self.mark('events', view['event'], 'opportunities', self.option(view, action))
            if action['kind'] == 'rest' and self.room == 'RestSite':
                self.mark('rooms', self.room, 'opportunities', 'rest:' + action['option'])

    def option(self, view: dict, action: dict) -> str:
        index = action['index']
        offers = view.get('offers') or []
        label = f':{offers[index]}' if 0 <= index < len(offers) else ''
        return f'option:{self.route}{index}{label}'

    def transition(self, frame: dict, before: dict, history: list[tuple[int, dict]]):
        after = frame['observed']
        action = frame.get('action') or {}
        kind = action.get('kind')
        self.matched = (self.matched and frame.get('differences') == [] and isinstance(frame.get('predicted'), dict)
                        and _equal(after, frame['predicted']))
        played = []
        moves = {}
        applied = []
        for self.seq, item in history:
            event = item['entry_type']
            if event == 'CardPlayStartedEntry':
                card = _history_entry(item['card_play']['card_id'], 'CARD')
                self.mark('cards', card, 'native', 'started')
            elif event in ('CardPlayFinishedEntry', 'PotionUsedEntry'):
                if event == 'CardPlayFinishedEntry':
                    play = item['card_play']
                    key = 'cards', _history_entry(play['card_id'], 'CARD')
                else:
                    play = item
                    key = 'potions', _history_entry(play['potion_id'], 'POTION')
                self.hit(*key, 'play' if key[0] == 'cards' else 'use')
                played.append(key)
                for branch in _qualified(*key, play, before):
                    self.hit(*key, branch)
            elif event == 'MonsterPerformedMoveEntry':
                entry = _history_entry(item['monster_id'], 'MONSTER')
                move = item['move']['id']
                _require(isinstance(move, str) and move, 'empty monster move')
                self.hit('monsters', entry, 'move:' + move)
                actor = item.get('monster_combat_id')
                if type(actor) is int:
                    moves[actor] = entry
            elif event == 'PowerReceivedEntry':
                name = _history_entry(item['power_id'], 'POWER')
                self.mark('powers', name, 'native', 'received')
                applied.append((name, item.get('applier_combat_id')))
        self.seq = frame['seq']
        if kind == 'select_map_node':
            self.room = None
            if after.get('coord') == {'col': action['col'], 'row': action['row']} and before.get('coord') != after['coord']:
                self.room = action['point_type']
                self.hit('rooms', self.room, 'enter')
                self.hit('rooms', self.room, 'resolved:' + after['phase'])
        elif kind and self.room and kind not in ('reload_room', 'advance_act'):
            self.hit('rooms', self.room, kind)
            if kind == 'rest':
                self.hit('rooms', self.room, 'rest:' + action['option'])
        if kind == 'choose_event_option' and before.get('event'):
            self.hit('events', before['event'], self.option(before, action))
            self.route += str(action['index']) + '/'
        if before.get('event') != after.get('event') or kind == 'select_map_node':
            self.route = ''
        if kind in ('advance_act', 'leave_room', 'proceed_rewards'):
            self.room = None
        self.opportunities(after)
        if kind == 'reload_room':
            return
        effects = set(_effects(before, after))
        # Opening powers: a snapshot alone is not execution. Require native
        # reception AND the resulting power on the matched opening checkpoint.
        if not before.get('state', {}).get('creatures'):
            visible = {p['entry'] for c in after['state'].get('creatures', {}).values() for p in c.get('powers', ())}
            effects.update(('powers', n, 'apply') for n, _ in applied if n in visible)
        for category, entry, branch in effects:
            self.hit(category, entry, branch)
            if branch.startswith('changed:'):
                continue
            # A measured co-effect of one explicit operation, not a claim
            # that all objects in the room interact or that a hook caused it.
            if len(played) == 1 and not moves and kind in ('play_card', 'use_potion'):
                primary = ('cards' if kind == 'play_card' else 'potions', action['entry'])
                if primary == played[0]:
                    self.link(primary, (category, entry), branch)
            if category == 'powers' and branch in ('apply', 'stack'):
                for power, actor in applied:
                    if power == entry and type(actor) is int and actor in moves:
                        self.link(('monsters', moves[actor]), (category, entry), branch)
            if branch == 'pickup':
                if kind == 'choose_event_option' and before.get('event'):
                    self.link(('events', before['event']), (category, entry), branch)
                if self.room and kind in ('buy', 'take_treasure', 'choose_event_option'):
                    self.link(('rooms', self.room), (category, entry), branch)


def _battle_frame(frame: dict, before: dict, commands: list[dict]) -> dict:
    # Only compare fields that replay_compare.compare_frame certified. In
    # particular, post-victory cleanup of powers isn't a tested removal.
    def view(state: dict) -> dict:
        if frame['observed']['outcome'] != 'ongoing':
            state = protocol_projection.terminal(state)
        return {'state': state, 'combat_index': 1}

    action = None
    if len(commands) == 1:
        command = commands[0]
        if command['kind'] == 'play_card':
            action = command
        elif command['kind'] == 'use_potion':
            slots = _player(before).get('potions', ())
            index = command['slot']
            if 0 <= index < len(slots) and slots[index]:
                action = {**command, 'entry': slots[index]}
    return {**frame, 'action': action, 'observed': view(frame['observed']), 'predicted': view(frame['predicted'])}


def _scan(path: Path, frames: list[dict], *, battle=False, on_row=None) -> tuple[tuple[_Fact, int], ...]:
    """Expose envelopes only up to the last checkpoint, never the trailing native cleanup."""
    scan = _Scan()
    history, commands = [], []
    pending = iter(frames)
    frame = next(pending, None)
    before = {}
    for line in recording.recording_lines(path):
        row = json.loads(line)
        if on_row is not None and frame is not None:
            on_row(row)
        if row['event_kind'] == 'combat_history_entry':
            history.append((row['seq'], row['payload']['history_entry']))
        if battle and row['event_kind'] == 'action_before_execute' and row['combat_index'] == 1:
            action = row['payload']['action']
            if action['action_class'] in protocol.ACTIONS:
                commands.append(protocol.action_input(action))
        if frame is not None and frame['seq'] == row['seq']:
            if battle:
                frame = _battle_frame(frame, before, commands)
            scan.transition(frame, before, history)
            history.clear()
            commands.clear()
            before = frame['observed']
            frame = next(pending, None)
            if frame is None and not battle:
                break
    _require(frame is None, 'frame outside trace')
    if history and battle:
        # Native tail after a stopped Lean replay is never matched evidence.
        scan.transition({'observed': {'state': {}}, 'seq': history[-1][0]}, before, history)
    return tuple(sorted(scan.facts.items()))


def _digest(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, allow_nan=False, separators=(',', ':')).encode()).hexdigest()


def _validated(report: dict, path: Path, *, on_row=None) -> _Source:
    _require(isinstance(report, dict) and report.get('schema') == 'sts2.run-differential.v1'
             and report.get('status') in ('MATCH', 'TRUNCATED', 'UNSUPPORTED', 'DIVERGED')
             and isinstance(report.get('audit'), dict) and report['audit'].get('trusted') is True
             and report['audit'].get('issues') == [], 'untrusted run')
    if __package__:
        from . import run_evidence
    else:
        import run_evidence
    issues = run_evidence.validate(report, path)
    _require(issues == [], f'invalid run evidence: {issues}')
    _require(all(isinstance(report.get(k), str) and report[k].strip() for k in ('id', 'capture_id', 'trace_sha256'))
             and report.get('oracle') and report.get('verifier'), 'missing run identity')
    facts = _scan(path, report['frames'], on_row=on_row)
    return _Source('run', _digest([report['oracle'], report['verifier']]), report['id'], report['trace_sha256'],
                   report['status'], facts)


def _verify_witness(report: dict, replay: dict, source: _Source, rerun: _Source) -> None:
    _require(source.status == rerun.status == 'MATCH' and source.identity == rerun.identity
             and rerun.run_id != source.run_id and rerun.digest != source.digest
             and replay['capture_id'] != report['capture_id'], 'witness requires a fresh independent MATCH')
    _require(all(_equal(report[k], replay[k]) for k in ('config', 'actions', 'outcome'))
             and len(report['frames']) == len(replay['frames'])
             and all(_equal(a[k], b[k]) for a, b in zip(report['frames'], replay['frames'])
                     for k in ('step', 'action', 'observed', 'predicted'))
             and [f for f, _ in source.facts] == [f for f, _ in rerun.facts], 'witness does not reproduce execution')


def collect(report: dict, *, trace_path: Path | None = None,
            witnesses: Iterable[tuple[dict, Path]] = ()) -> dict:
    """Revalidate the native trace and any independent MATCH reruns before awarding credit."""
    _require(isinstance(report, dict), 'expected run report')
    location = trace_path if trace_path is not None else report.get('trace_path')
    _require(isinstance(location, (str, Path)) and location, 'missing trace path')
    source = _validated(report, Path(location))
    independent = []
    ids, captures, traces = set(), set(), set()
    for replay, path in witnesses:
        rerun = _validated(replay, Path(path))
        _verify_witness(report, replay, source, rerun)
        _require(rerun.run_id not in ids and rerun.digest not in traces and replay['capture_id'] not in captures,
                 'duplicate witness')
        independent.append((rerun.run_id, rerun.digest))
        ids.add(rerun.run_id)
        traces.add(rerun.digest)
        captures.add(replay['capture_id'])
    if independent:
        source = _Source(source.origin, source.identity, source.run_id, source.digest, source.status,
                         source.facts, tuple(sorted(independent)))
    return _render((source,))


def _replay_battle(row: dict, path: Path, run=None) -> tuple[dict, dict | None]:
    _require(isinstance(row, dict) and isinstance(row.get('audit'), dict) and batch_evidence.trusted(row)
             and row.get('combat_finished') is True and isinstance(row.get('spec'), dict), 'untrusted battle')
    spec = row['spec']
    _require(all(k in spec and spec[k] == row.get(k) for k in ('id', 'mode', 'seed', 'character'))
             and spec['mode'] in ('natural_run', 'constructed_combat'), 'battle identity mismatch')
    audit = oracle_audit.audit_trace(path, spec)
    _require(audit['trusted'] is True and _equal(audit, row['audit']), 'battle trace failed audit')
    if run is None:
        report, request = differential.analyze(path, 1), None
    else:
        report, request = differential.analyze_with_worker(path, 1, run)
    frames = report['frames']
    _require(batch_evidence.classify_status(report) == row.get('status')
             and _equal(len(frames), row.get('frames_total'))
             and _equal(sum(f['differences'] == [] for f in frames), row.get('frames_matched')),
             'battle replay does not reproduce batch row')
    return report, request


def collect_battle(row: dict, *, trace_path: Path) -> dict:
    """Import one retained batch trace, never the setup spec or aggregate coverage."""
    path = Path(trace_path)
    report, _ = _replay_battle(row, path)
    meta = report['version_metadata']
    oracle = [meta['oracle_kind'], meta['oracle_version'], meta['runtime']['game_version'],
              meta['runtime']['game_commit'], meta['runtime']['assembly_sha256'], meta['patch_ledger']['hash']]
    with path.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    source = _Source('battle', _digest([oracle, differential.verifier_identity()]), row['id'], digest,
                     row['status'], _scan(path, report['frames'], battle=True))
    return _render((source,))


def merge(collections: Iterable[dict]) -> dict:
    """Union collect/collect_battle results or prior merges; duplicates are idempotent."""
    by_trace = {}
    identities = set()
    for collection in collections:
        _require(isinstance(collection, _Collection), 'merge requires validated collections, not serialized claims')
        for source in collection.sources:
            identities.add((source.origin, source.identity))
            _require(len(identities) == 1, 'cannot mix origins or verifier/oracle identities')
            prior = by_trace.get(source.digest)
            if prior is not None:
                _require(prior.facts == source.facts and prior.status == source.status, 'conflicting trace results')
                witnesses = tuple(sorted(set(prior.witnesses) | set(source.witnesses)))
                source = _Source(source.origin, source.identity, min(prior.run_id, source.run_id),
                                 source.digest, source.status, source.facts, witnesses)
            by_trace[source.digest] = source
    return _render(tuple(by_trace[d] for d in sorted(by_trace)))


def _render(sources: tuple[_Source, ...]) -> dict:
    catalog = _catalog()
    items = {k: {} for k in CATEGORIES}
    missing = {k: {} for k in CATEGORIES}
    metrics = {}
    provenance = {}
    for source in sources:
        provenance[source.digest] = {'id': source.run_id, 'status': source.status, 'witnesses': dict(source.witnesses)}
        for fact, seq in source.facts:
            row = items[fact.category].setdefault(fact.entry, {})
            row.setdefault(fact.kind, {}).setdefault(fact.branch, [source.digest, seq])
            if fact.kind == 'matched' and source.witnesses:
                row.setdefault('witnesses', {}).setdefault(fact.branch, [source.digest, seq])
    for category in CATEGORIES:
        implemented = catalog.implemented[category]
        counts = Counter(L0=len(catalog.names[category]), L1=len(implemented))
        for name in sorted(catalog.names[category]):
            row = items[category].get(name, {})
            matched = row.get('matched', {})
            required = catalog.branches[category, name] | set(row.get('opportunities', ()))
            gaps = required.difference(matched)
            if category == 'events':
                roots = {b for b in matched if '/' not in b}
                if len(roots) < 2:
                    gaps.add('distinct_routes:2')
            if category == 'monsters' and not required:
                gaps.add('move:unresolved')
            if gaps:
                missing[category][name] = sorted(gaps)
            if not row:
                continue
            levels = ['L0']
            if name in implemented:
                levels.append('L1')
            if row.get('native'):
                levels.append('L2')
            if matched:
                levels.append('L3')
                if not gaps and len(required) >= 2:
                    levels.append('L4')
                if row.get('interactions'):
                    levels.append('L5')
                if row.get('witnesses'):
                    levels.append('L6')
            row['levels'] = levels
            counts.update(level for level in levels if level not in ('L0', 'L1'))
        metrics[category] = {f'L{i}': counts[f'L{i}'] for i in range(7)}
    return _Collection(sources, origin=sources[0].origin if sources else None,
                       identity=sources[0].identity if sources else None, sources_by_trace=provenance,
                       metrics=metrics, items=items, missing_branches=missing,
                       unimplemented={k: sorted(catalog.names[k] - catalog.implemented[k]) for k in CATEGORIES})


def priorities(coverage: dict) -> dict:
    """Policy hints: higher = more novel; missing event options and targets default to 1.

    Category weights favor never-matched entries, then missing branch/interaction
    evidence. Add cards_base/cards_upgraded, event_options['ID:index'] and
    targeted['category:ID:model'] as applicable. These hints never award evidence.
    """
    _require(isinstance(coverage, dict) and coverage.get('schema') == SCHEMA, 'expected run coverage')
    out = {k: {} for k in (*CATEGORIES, 'cards_base', 'cards_upgraded', 'event_options', 'targeted')}
    for category in CATEGORIES:
        for name in sorted(_catalog().names[category]):
            row = coverage['items'][category].get(name, {})
            levels = row.get('levels', ())
            matched = row.get('matched', {})
            gaps = coverage['missing_branches'][category].get(name, ())
            out[category][name] = 4 * ('L3' not in levels) + min(2, len(gaps)) + ('L5' not in levels)
            if category == 'cards':
                for grade in ('base', 'upgraded'):
                    gap = any(g.startswith(grade + ':') for g in gaps)
                    out['cards_' + grade][name] = 1 + int(grade not in matched) if gap else 0
            for branch in matched:
                if branch.startswith('target:'):
                    out['targeted'][f"{category}:{name}:{branch[7:]}"] = 0
                if category == 'events' and branch.startswith('option:') and '/' not in branch:
                    index = branch.split(':')[1]
                    out['event_options'][f'{name}:{index}'] = 0
    return out
