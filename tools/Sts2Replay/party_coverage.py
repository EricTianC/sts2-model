"""Recheck native party traces against a fresh Lean replay and index completed multiplayer interactions."""

from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
from typing import Callable

from . import campaign_store, oracle_audit, party_differential as party, replay_worker, run_decisions, run_evidence, scenario_spec
from .run_evidence import _equal, _require

_HEALTH = ('network_attempts', 'off_thread_continuations', 'deferred_calls_dropped',
           'game_errors_logged', 'unobserved_task_exceptions')


def identities(caps: dict | None = None) -> dict:
    """Use a known local oracle and worker, never an executable or digest selected by a report."""
    if caps is None:
        with party.oracle(None, None) as client:
            caps = client.describe_capabilities()
    native = campaign_store._extract_oracle_identity(caps)
    _require(caps['multiplayer_supported'] is True and caps['oracle_kind'] == 'headless_native_sts2_dll'
             and caps['disk_il_patched'] is False and caps['real_godot_sharp_loaded'] is True
             and caps['schema_health']['ok'] is True and not caps['failed_harmony_patches']
             and caps['test_mode_is_on'] is True and oracle_audit._valid_ledger(caps)
             and all(party._nat(caps[k], k) == 0 for k in _HEALTH)
             and oracle_audit._safe_native_calls(caps['post_boot_native_godot_calls'])
             and all(native.values()) and native['game_version'] == 'v0.115.0' and native['game_commit'] == '5b7e59a8',
             'expected a healthy native v0.115.0 party oracle')
    return dict(oracle=native, worker_sha256=campaign_store.digest(replay_worker.executable_path()),
                adapter_sha256=campaign_store.digest(Path(party.__file__)))


def _frame(step: int, view: dict, sync: dict, action: dict | None, previous: dict | None) -> dict:
    frame = {k: view[k] for k in ('phase', 'act', 'floor', 'room', 'room_id')}
    frame.update(step=step, checksums=sync['checksums'], legal_counts=[len(p['legal']) for p in view['players']],
                 sha256=hashlib.sha256(run_decisions.key(view).encode()).hexdigest())
    frame['native_sync'] = {k: sync[k] for k in ('connected_peers', 'packets_sent', 'packets_received',
                                                'map_generation', 'map_rng', 'combat_state')}
    receipt = sync['mend_target_bridge']
    if action and action.get('option') == 'MEND':
        seat = action['seat']
        _require(action['target_seat'] != seat and bool(receipt), 'missing teammate targeting receipt')
        _equal([receipt['seat'], receipt['target_seat'], receipt['choice_id']],
               [seat, action['target_seat'], previous['players'][seat]['next_choice_id']], 'Mend targeting receipt')
        frame['mend_target_bridge'] = receipt
    else:
        _require(receipt is None, 'unexpected Mend targeting receipt')
    return frame


def verify(report_path: Path, trace_path: Path, run: Callable, identity: dict, on_frame: Callable | None = None) -> dict:
    """Rebuild all decisions and both views. Only use callback results after successful return."""
    report = campaign_store.read_json(report_path)
    count = run_evidence.validate_config(report['config'], party=True)
    _require(report['schema'] == party.SCHEMA and re.fullmatch('[0-9a-f]{32}', report['id'])
             and report['policy'] in ('script', 'pass', 'attack'), 'invalid party report')
    _equal({k: report[k] for k in ('oracle', 'worker_sha256', 'adapter_sha256')}, identity, 'party identity')
    _require(report['trace_path'] == str(trace_path.resolve()) and report['trace_sha256'] == campaign_store.digest(trace_path),
             'party trace path or digest mismatch')
    actions, frames = report['actions'], report['frames']
    _require(isinstance(actions, list) and isinstance(frames, list) and len(frames) == len(actions) + 1,
             'incomplete party decision prefix')
    previous = None
    undo = True
    combat = battles = rewards = 0
    with trace_path.open(encoding='utf-8') as stream:
        for step, (line, frame) in enumerate(zip(stream, frames, strict=True)):
            row = json.loads(line)
            native, action = row['native'], row['action']
            _require(native['ok'] is True and native['id'] == str(step + 2) and row['id'] == report['id']
                     and party._nat(row['step'], 'step') == step, f'unbound native frame {step}')
            if step == 0:
                _require(action is None, 'expected a party reset')
            else:
                spec = actions[step - 1]
                if report['policy'] != 'script':
                    spec = party._choose(previous, bindings, report['policy'], undo)
                resolved, _ = party._bind(previous, bindings, spec)
                _equal(actions[step - 1], resolved, f'report action {step}')
                _equal(action, resolved, f'trace action {step}')
                if action['kind'] == 'undo_end_turn':
                    undo = False
            view, bindings = party.observed(native, count)
            for health in native['observation']['sync']['health']:
                _require(oracle_audit._safe_native_calls(health['native_godot_calls'])
                         and all(party._nat(health[k], k) == 0 for k in _HEALTH), f'unhealthy seat at {step}')
            for _, offer, raw in bindings:
                if offer['kind'] == 'answer_choice':
                    _equal(offer['choice_id'], raw['choice_id'], f'local selector at {step}')
            _equal(row['observed'], view, f'native projection {step}')
            predicted = party._predict(run, report['config'], action)
            _equal(row['predicted'], predicted, f'Lean projection {step}')
            _equal(view, predicted, f'party comparison {step}')
            _equal(frame, _frame(step, view, native['observation']['sync'], action, previous), f'frame {step}')
            if view['combat'] is not None:
                combat += 1
                battles += int(not previous or previous['combat'] is None)
            if view['phase'] == 'rewards' and (not previous or previous['phase'] != 'rewards'):
                rewards += 1
            terminal = view['phase'] in party.TERMINAL
            if terminal:
                _require(step == len(actions) and not bindings and combat > 0 and step > 0, 'invalid terminal frame')
            else:
                _require(bindings and view['phase'] != 'unsupported', 'missing party decision')
            if on_frame:
                on_frame(step, action, native, view)
            previous = view
    outcome = view['phase'] if terminal else None
    expected = dict(status='MATCH' if terminal else 'TRUNCATED', outcome=outcome, native_outcome=outcome,
                    lean_outcome=outcome, first_divergence=None, error=None, matched_steps=step, matched_frames=step + 1,
                    combat_frames=combat, battles_entered=battles, reward_screens=rewards,
                    last={k: view[k] for k in ('phase', 'act', 'floor', 'room', 'room_id')})
    _equal({k: report[k] for k in expected}, expected, 'party summary')
    _require(('stop' not in report) if terminal else (report['stop'] == 'budget' or
             (report['stop'] == 'script' and report['policy'] == 'script')), 'invalid party stopping condition')
    return report


def multiplayer_cards() -> dict:
    """Use the Roslyn IDs, but check the actual constraint and constructor in the reference."""
    cards = {}
    for entry, card in scenario_spec.load_catalog()['cards'].items():
        if not scenario_spec.card_is_multiplayer_only(card):
            continue
        source = (scenario_spec.ROOT / card['source']).read_text(encoding='utf-8')
        _require('MultiplayerConstraint => CardMultiplayerConstraint.MultiplayerOnly;' in source,
                 f'unexpected constraint for {entry}')
        ctor = re.search(r': base\([^,]+, CardType\.(\w+), CardRarity\.\w+, TargetType\.(\w+)\)', source)
        _require(ctor is not None, f'unknown target type for {entry}')
        cards[entry] = dict(source=card['source'], line=card['line'], card_type=ctor[1], target_type=ctor[2], plays=[])
    _require(len(cards) == 43, 'incomplete v0.115.0 multiplayer card inventory')
    return cards


def _recipient(before: dict, after: dict) -> dict:
    """Separate measurable benefits from effects whose value depends on the deck or another trigger."""
    gains = {}
    for key in ('hp', 'block'):
        if before[key] < after[key]:
            gains[key] = [before[key], after[key]]
    a, b = before['combat'], after['combat']
    for key in ('energy', 'stars'):
        if a[key] < b[key]:
            gains[key] = [a[key], b[key]]
    effects = {key: [a[key], b[key]] for key in ('powers', 'orbs', 'pets') if a[key] != b[key]}
    for pile in ('hand', 'draw', 'discard'):
        added = [c for c in b[pile] if c not in a[pile]]
        if added:
            effects[pile] = added
    return dict(seat=after['seat'], gains=gains, effects=effects) if gains or effects else {}


def _play(card: dict, action: dict, before: dict, after: dict) -> dict | None:
    # CardModel.cs:2159–2213. An input, or a card stranded in Play, isn't a result.
    seat, index, entry = action['seat'], action['combat_card_index'], action['entry']
    # In-combat upgrades can differ from the deck, and a post-play upgrade
    # (Razor Tooth) didn't apply to the play that triggered it.
    instance = before['players'][seat]['combat']['hand'][action['hand_index']]
    _equal(instance[:2], [index, entry], 'played instance')
    result = dict(combat_card_index=index, hand_index=action['hand_index'], upgrade=instance[2])
    if card['target_type'] == 'AnyAlly':
        target, = (p for p in before['players'] if p['combat']['combat_id'] == action['target_id'])
        _require(target['seat'] != seat and target['hp'] > 0, 'invalid teammate target')
        result.update(target_id=action['target_id'], target_seat=target['seat'])
    elif card['target_type'] == 'AnyEnemy':
        _require(any(e['combat_id'] == action['target_id'] for e in before['combat']['enemies']), 'invalid enemy target')
        result['target_id'] = action['target_id']
    else:
        _require('target_id' not in action, 'unexpected manual target')
    if (not after['combat'] or before['combat']['round'] != after['combat']['round']
            or after['sync']['next_action_id'] <= before['sync']['next_action_id']):
        return None
    places = [(p['seat'], pile, c[1]) for p in after['players'] for pile in ('hand', 'draw', 'discard', 'exhaust', 'play')
              for c in p['combat'][pile] if c[0] == index]
    if places:
        (owner, pile, name), = places
        if name != entry or pile not in ('draw', 'discard', 'exhaust'):
            return None
        result.update(result_seat=owner, result_pile=pile)
    elif card['card_type'] == 'Power':
        # Power cards leave combat instead of entering a result pile. Require the applied power too.
        power = entry + '_POWER'

        def amounts(view):
            return [sum(x['amount'] for x in p['combat']['powers'] if x['entry'] == power) for p in view['players']]
        old, new = amounts(before), amounts(after)
        if not any(x > y for x, y in zip(new, old, strict=True)):
            return None
        result.update(power=power, amounts=[old, new])
    else:
        return None
    actor = _recipient(before['players'][seat], after['players'][seat])
    if actor:
        result['actor'] = actor
    if card['target_type'] == 'AnyEnemy':
        def target_state(view):
            return next(({k: enemy[k] for k in ('hp', 'block', 'powers')} for enemy in view['combat']['enemies']
                         if enemy['combat_id'] == action['target_id']), None)
        result['enemy'] = [target_state(before), target_state(after)]
    pairs = zip(before['players'], after['players'], strict=True)
    result['teammates'] = [changes for p, q in pairs if p['seat'] != seat and (changes := _recipient(p, q))]
    return result


def _choices(view: dict) -> dict:
    return {p['seat']: a for p in view['players'] for a in p['legal'] if a['kind'] == 'answer_choice'}


class Ledger:
    """Record only changes within a single verified game. Steps are post-action frame numbers."""

    def __init__(self, cards: dict, source: int):
        self.cards = cards
        self.source = source
        self.events = []
        self.scrolls = {}
        self.pending = {}
        self.paused_mends = {}

    def frame(self, step: int, action: dict | None, native: dict, view: dict) -> None:
        if step:
            self._step(step, action, native['observation'], self.previous, view)
        self.previous = view
        self.previous_native = native['observation']

    def _step(self, step: int, action: dict, obs: dict, before: dict, after: dict) -> None:
        seat, kind = action['seat'], action['kind']
        old, new = before['players'][seat], after['players'][seat]
        ref = dict(source=self.source, step=step, seat=seat)
        choices, replies = _choices(before), _choices(after)
        if kind == 'play_card' and action['entry'] in self.cards:
            card = self.cards[action['entry']]
            result = _play(card, action, before, after)
            if result:
                play = {**ref, **result}
                opened = set(replies) - set(choices)
                if not opened:
                    card['plays'].append(play)
                elif len(opened) == 1:
                    chooser, = opened
                    self.pending[chooser, replies[chooser]['choice_id']] = card, play
        if kind == 'answer_choice':
            key = seat, action['choice_id']
            if key in self.pending:
                card, play = self.pending.pop(key)
                indices = action['option_indices']
                selected = [choices[seat]['options'][i]['combat_card_index'] for i in indices]
                # A remote Tutor can already be in discard before its target decides.
                if (selected and new['combat'] and replies.get(seat) != choices[seat]
                        and seat == play.get('target_seat')
                        and all(i is not None and any(c[0] == i for c in old['combat']['draw'])
                                and any(c[0] == i for c in new['combat']['hand']) for i in selected)):
                    play.update(resumed=step, chooser=seat, choice_id=key[1], received=selected)
                    play['teammates'].append(_recipient(old, new))
                    card['plays'].append(play)
            if key in self.paused_mends and seat not in replies:
                for mend in self.paused_mends.pop(key):
                    mend.update(resolved=step, committed_hp=new['hp'])
            if key in self.scrolls:
                scroll, initial = self.scrolls.pop(key)
                taken = [scroll['offer'][i] for i in action['option_indices']]
                _equal(new['deck'], initial['deck'] + taken, 'Massive Scroll committed deck')
                _equal(new['relics'], initial['relics'] + ['MASSIVE_SCROLL'], 'Massive Scroll acquisition')
                scroll.update(resolved=step, picked=taken)
        if kind == 'choose_event_option' and old['event']['options'][action['index']] == 'MASSIVE_SCROLL':
            choice = replies[seat]
            offer = [[o['entry'], o['upgrade']] for o in choice['options']]
            player = obs['players'][seat]
            _require(player['choice']['source'] == 'FromChooseACardScreen' and 'MASSIVE_SCROLL' in player['relics']
                     and len(offer) == 3 and all(entry in self.cards for entry, _ in offer)
                     and (choice['min_select'], choice['max_select']) == (0, 1), 'unexpected Massive Scroll choice')
            scroll = dict(ref, kind='MASSIVE_SCROLL', choice_id=choice['choice_id'], offer=offer)
            self.events.append(scroll)
            self.scrolls[seat, choice['choice_id']] = scroll, old
        if kind == 'rest' and action['option'] == 'MEND':
            target = action['target_seat']
            mend = dict(ref, target_seat=target, choice_id=old['next_choice_id'])
            if target in choices:
                # A suspended room selector deliberately projects only the menu.
                # Do not present the native mid-transaction delta as a Lean checkpoint.
                _equal(replies[target], choices[target], 'MEND changed a paused selector')
                waiting = choices[target]['choice_id']
                hp = [v['players'][target]['hp'] for v in (self.previous_native, obs)]
                mend.update(kind='mend_while_paused', native_hp=hp, paused_choice_id=waiting)
                self.paused_mends.setdefault((target, waiting), []).append(mend)
            else:
                mend.update(kind='mend', hp=[v['players'][target]['hp'] for v in (before, after)])
            self.events.append(mend)
        if len(replies) > 1 and set(replies) - set(choices):
            self.events.append(dict(ref, kind='concurrent_choices', combat=after['combat'] is not None,
                                    selectors=[[s, a['choice_id']] for s, a in replies.items()]))
        if before['combat']:
            for chooser, choice in choices.items():
                if chooser != seat and replies.get(chooser) == choice:
                    self.events.append(dict(ref, kind='while_paused', chooser=chooser,
                                            choice_id=choice['choice_id'], action=kind))
                elif chooser == seat and kind == 'answer_choice' and replies.get(chooser) != choice:
                    self.events.append(dict(ref, kind='combat_reply', choice_id=choice['choice_id'],
                                            indices=action['option_indices']))
            if kind == 'undo_end_turn' and old['combat']['ready'] and not new['combat']['ready']:
                self.events.append(dict(ref, kind='unready'))
        if kind == 'select_map_node':
            votes = [p['map_vote'] for p in before['players']]
            votes[seat] = {k: action[k] for k in ('col', 'row')}
            if all(votes) and after['current'] in votes and after['sync']['map_selection'] > before['sync']['map_selection']:
                self.events.append(dict(ref, kind='map_vote', votes=votes, selected=after['current']))
        elif kind == 'choose_event_option' and old['event']['shared']:
            votes = [p['event']['vote'] for p in before['players']]
            votes[seat] = action['index']
            if None not in votes and after['sync']['event_selection'] > before['sync']['event_selection']:
                self.events.append(dict(ref, kind='event_vote', votes=votes, event=old['event']['entry']))
        elif kind == 'take_treasure':
            votes = [p['treasure_vote'] for p in before['players']]
            votes[seat] = dict(index=action['index'])
            if all(votes) and all(not p.get('treasure_vote') for p in after['players']):
                self.events.append(dict(ref, kind='treasure_vote', votes=votes))


def audit(pairs: list[tuple[Path, Path]], identity: dict, run: Callable, *, on_view: Callable | None = None) -> dict:
    """Optional consumer receives (source index, step, matched view); publish only after all inputs pass."""
    cards = multiplayer_cards()
    sources, events = [], []
    digests, ids = set(), set()
    for report_path, trace_path in pairs:
        ledger = Ledger(cards, len(sources))

        def observe(step, action, native, view):
            ledger.frame(step, action, native, view)
            if on_view is not None:
                on_view(ledger.source, step, view)

        report = verify(report_path, trace_path, run, identity, observe)
        _require(report['trace_sha256'] not in digests and report['id'] not in ids, 'duplicate party evidence')
        digests.add(report['trace_sha256'])
        ids.add(report['id'])
        source = {k: report[k] for k in ('id', 'config', 'status', 'outcome', 'trace_path', 'trace_sha256', 'matched_frames',
                                         'matched_steps', 'combat_frames', 'battles_entered', 'reward_screens')}
        source.update(report_path=str(report_path.resolve()), report_sha256=campaign_store.digest(report_path))
        sources.append(source)
        events.extend(ledger.events)
    missing = sorted(entry for entry, card in cards.items() if not card['plays'])
    plays = [play for card in cards.values() for play in card['plays']]
    base = {entry for entry, card in cards.items() if any(p['upgrade'] == 0 for p in card['plays'])}
    upgraded = {entry for entry, card in cards.items() if any(p['upgrade'] > 0 for p in card['plays'])}
    upgraded_plays = sum(p['upgrade'] > 0 for p in plays)
    scrolls = [e for e in events if e['kind'] == 'MASSIVE_SCROLL']
    summary = dict(reports=len(sources), terminal=sum(s['status'] == 'MATCH' for s in sources),
                   prefixes=sum(s['status'] == 'TRUNCATED' for s in sources),
                   frames=sum(s['matched_frames'] for s in sources), covered=len(cards) - len(missing),
                   missing=missing, plays=len(plays), ally_targets=sum('target_seat' in p for p in plays),
                   base_plays=len(plays) - upgraded_plays, upgraded_plays=upgraded_plays,
                   base_covered=len(base), upgraded_covered=len(upgraded),
                   missing_base=sorted(cards.keys() - base), missing_upgraded=sorted(cards.keys() - upgraded),
                   teammate_changes=sum(bool(p['teammates']) for p in plays),
                   teammate_resource_gains=sum(any(t['gains'] for t in p['teammates']) for p in plays),
                   transfers=sum(p.get('result_seat', p['seat']) != p['seat'] for p in plays),
                   scroll_picks=sum(bool(e.get('picked')) for e in scrolls),
                   scroll_skips=sum(e.get('picked') == [] for e in scrolls),
                   interactions=Counter(e['kind'] for e in events))
    return dict(schema='sts2.party-coverage.v1', identity=identity, summary=summary, sources=sources, cards=cards,
                events=events)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pair', type=Path, nargs=2, action='append', required=True, metavar=('REPORT', 'TRACE'))
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    identity = identities()
    with replay_worker.driver() as run:
        result = audit(args.pair, identity, run)
    with args.out.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, ensure_ascii=False, indent=2)
        print(file=stream)
    print(json.dumps(result['summary']))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
