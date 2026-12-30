"""Strict combat scripts and v0.115.0 relic responses for re-admitted native traces.

Run specs() through batch_oracle with all traces retained. The fidelity caller
owns replay, native/verifier identity and FRM2 audit. No policy action after
the scripted prefix is used for attribution.
"""

from . import relic_pairs as pairs, replay_compare, scenario_spec
from .fidelity_probes import DEFEND, END, STRIKE, _probe


# Shared controls, opening draw order, strict decisions, additional relics.
# Gambling Chip itself supplies the opening discard for the last two arms.
_CHIP = 'GAMBLING_CHIP'
_GROUPS = (
    ('guard', [DEFEND, DEFEND, STRIKE, DEFEND, 'WOUND'], [DEFEND, DEFEND, END],
     ['DIVINE_RIGHT', 'SWORD_OF_JADE', 'GHOST_SEED', 'PARRYING_SHIELD']),
    ('wind', ['WHIRLWIND'], ['WHIRLWIND'], ['CHEMICAL_X']),
    ('stars', ['ROYAL_GAMBLE'] * 2, ['ROYAL_GAMBLE'] * 2, ['GALACTIC_DUST', 'MINI_REGENT']),
    ('ink', ['BLADE_OF_INK'], ['BLADE_OF_INK', 'SHIV'], ['MYSTIC_LIGHTER']),
    ('power', ['INFLAME', STRIKE] + ['WOUND'] * 3, ['INFLAME', STRIKE], ['MUMMIFIED_HAND']),
    ('poison', ['DEADLY_POISON'], ['DEADLY_POISON'], ['SNECKO_SKULL']),
    ('empty', ['DEFLECT'] * 5, ['DEFLECT'] * 5 + [END], ['SCREAMING_FLAGON', 'UNCEASING_TOP']),
    (_CHIP, [STRIKE, DEFEND] + ['WOUND'] * 3, [0], ['TINGSHA', 'TOUGH_BANDAGES']),
)


def specs() -> list[dict]:
    catalog = scenario_spec.load_catalog()
    result = []
    for group, cards, steps, entries in _GROUPS:
        base = {'stars': ['DIVINE_DESTINY'], _CHIP: [_CHIP]}.get(group, [])
        for entry in [None, *entries]:
            raw = _probe('combat_' + (entry or group), cards, steps, encounter='FUZZY_WURM_CRAWLER_WEAK',
                         relics=base + ([entry] if entry else []))
            valid, errors, spec = scenario_spec.validate_scenario_spec(raw, catalog)
            if not valid or spec is None:
                raise ValueError(f"{raw['id']}: {'; '.join(errors)}")
            result.append(spec)
    return result


def _player(state):
    return state['players']['1']


def _require(condition, message):
    if not condition:
        raise ValueError(message)


def _discard(before, after, action):
    """Only the Chip is present in the reference opening; no card was played."""
    hand = _player(before)['piles']['Hand']
    _require(_player(before)['turn_number'] == 1 and hand[0][1:] == [STRIKE, 0]
             and action['kind'] == 'choice' and action['player'] == 1 and action['choice'] == 0
             and pairs._equal(action['result'], {'type': 'cards', 'ids': [hand[0][0]]}),
             'expected opening choice of the first Strike')
    for key in ('piles', 'card_state'):
        old, new = _player(before)[key], _player(after)[key]
        _require(not old['Discard'] and old['Draw'] and pairs._equal(new, dict(old, Discard=old['Hand'][:1],
                 Hand=old['Hand'][1:] + old['Draw'][:1], Draw=old['Draw'][1:])), 'expected discard and replacement')


def _checked(spec, row, report, request):
    script = spec['action_script']
    _require(pairs._equal(row['spec'], spec) and row['script_matched'] == len(script) and row['script_skipped'] == 0,
             'wrong spec or incomplete script')
    oracle = pairs._oracle(report)
    _require(oracle[0] == 'headless_native_sts2_dll' and oracle[2:4] == ['v0.115.0', '5b7e59a8'],
             'wrong native version')
    if _CHIP in spec['relics']:
        # ScenarioSpec uses option indices, FRM2 uses card IDs and the worker
        # calls the same input an answer. Bind the exact option before comparing
        # all arguments and sequences via the shared replay checker.
        first, second = report['frames'][:2]
        choice, *rest = report['inputs']
        _require(script == [{'kind': 'answer_choice', 'option_indices': [0]}] and second['label'] == 'answer',
                 'wrong discard script')
        _discard(first['observed'], second['observed'], choice)
        spec = dict(spec, action_script=[{'kind': 'answer'}])
        row = dict(row, spec=spec)
        report = dict(report, inputs=[dict(choice, kind='answer'), *rest])
    return pairs._checked(spec, row, report, request)


_HP = 'creatures.1.current_hp'
_BLOCK = 'creatures.0.block'
_POWER = 'creatures.0.powers'
_HAND = 'players.1.piles.Hand'
_COST = 'players.1.card_state.Hand[0].energy'
# First non-inventory difference (zero-based frame, C# hook, field).
_EXPECTED = {
    'DIVINE_RIGHT': (0, 'AfterRoomEntered', 'players.1.stars'),
    'SWORD_OF_JADE': (0, 'AfterRoomEntered', _POWER),
    'GHOST_SEED': (0, 'AfterRoomEntered', 'players.1.card_state.Hand'),
    'PARRYING_SHIELD': (4, 'AfterSideTurnEnd', _HP),
    'CHEMICAL_X': (1, 'ModifyXValue', _HP),
    'GALACTIC_DUST': (2, 'AfterStarsSpent', _BLOCK),
    'MINI_REGENT': (1, 'AfterStarsSpent', _POWER),
    'MYSTIC_LIGHTER': (2, 'ModifyDamageAdditive', _HP),
    'MUMMIFIED_HAND': (1, 'AfterCardPlayed', _COST),
    'SNECKO_SKULL': (1, 'ModifyPowerAmountGivenAdditive', 'creatures.1.powers'),
    'SCREAMING_FLAGON': (6, 'BeforeSideTurnEnd', _HP),
    'UNCEASING_TOP': (5, 'AfterHandEmptied', _HAND),
    'TINGSHA': (1, 'AfterCardDiscarded', _HP),
    'TOUGH_BANDAGES': (1, 'AfterCardDiscarded', _BLOCK),
}


def _response(entry, prior, left, right, cmd):
    """Return only the field deltas explained by this specific C# hook."""
    _, _, field = _EXPECTED[entry]
    a, b = _player(left), _player(right)
    allowed = [field]
    if field == _HP:
        damage = {'CHEMICAL_X': (15, 25), 'MYSTIC_LIGHTER': (4, 13), 'PARRYING_SHIELD': (0, 6),
                  'SCREAMING_FLAGON': (0, 20), 'TINGSHA': (0, 3)}[entry]
        enemy = prior['creatures']['1']
        _require(enemy['block'] == 0 and (enemy['current_hp'] - left['creatures']['1']['current_hp'],
                 enemy['current_hp'] - right['creatures']['1']['current_hp']) == damage, 'wrong damage')
        if entry == 'PARRYING_SHIELD':
            _require(cmd['kind'] == 'advance_turn' and prior['creatures']['0']['block'] == 10, 'missing block')
        elif entry == 'SCREAMING_FLAGON':
            _require(not _player(prior)['piles']['Hand'], 'hand not empty at end turn')
        elif entry == 'CHEMICAL_X':
            # Whirlwind: three energy, 5 damage per hit. X changes but expenditure does not.
            _require(_player(prior)['energy'] == 3 and b['energy'] == 0, 'wrong Whirlwind cost')
        elif entry == 'MYSTIC_LIGHTER':
            old = _player(prior)
            _require(any(card == [cmd['card'], 'SHIV', 0] and state['enchantment'] == ['INKY', 1, False, None]
                         for card, state in zip(old['piles']['Hand'], old['card_state']['Hand'], strict=True)),
                     'played Shiv was not enchanted')
    elif field == _BLOCK:
        amount = 10 if entry == 'GALACTIC_DUST' else 3
        _require(left['creatures']['0']['block'] == 0 and right['creatures']['0']['block'] == amount, 'wrong block')
    elif field == _POWER:
        amount = 3 if entry == 'SWORD_OF_JADE' else 1
        _require(not left['creatures']['0']['powers'] and pairs._equal(right['creatures']['0']['powers'],
                 [dict(entry='STRENGTH_POWER', amount=amount)]), 'wrong Strength')
        allowed.append('creatures.0.power_state')
    elif entry == 'DIVINE_RIGHT':
        _require((a['stars'], b['stars']) == (0, 3), 'wrong opening stars')
    elif entry == 'SNECKO_SKULL':
        for state, amount in ((left, 5), (right, 6)):
            _require(pairs._equal(state['creatures']['1']['powers'], [dict(entry='POISON_POWER', amount=amount)]),
                     'wrong Deadly Poison amount')
    elif entry == 'GHOST_SEED':
        source = a['card_state']['Hand']
        _require([c['entry'] for c in source] == [DEFEND, DEFEND, STRIKE, DEFEND, 'WOUND']
                 and all(not c['keywords'] for c in source[:4]) and pairs._equal(b['card_state']['Hand'],
                 [dict(c, keywords=['ethereal']) for c in source[:4]] + source[4:]), 'wrong Ethereal assignment')
    elif entry == 'UNCEASING_TOP':
        old = _player(prior)['piles']
        _require(old['Hand'] == [[cmd['card'], 'DEFLECT', 0]] and not a['piles']['Hand']
                 and old['Draw'] == a['piles']['Draw'] and b['piles']['Hand'] == old['Draw'][:1]
                 and len(b['piles']['Hand']) == 1 and pairs._hand_move(entry, prior, left, right),
                 'not the top card drawn on emptying hand')
        allowed.extend(['players.1.piles.Draw', 'players.1.card_state.Hand', 'players.1.card_state.Draw'])
    elif entry == 'MUMMIFIED_HAND':
        old, free = a['card_state']['Hand'][0], b['card_state']['Hand'][0]
        _require(old['entry'] == STRIKE and old['energy'] == [1, False, []] and pairs._equal(free['energy'],
                 [1, False, [dict(amount=0, type='absolute', endOfTurn=True, whenPlayed=True, reduceOnly=False)]])
                 and pairs._equal(free['star'], [-1, False, [dict(cost=0, endOfTurn=True, whenPlayed=True)]]),
                 'Strike not free this turn')
        allowed.append('players.1.card_state.Hand[0].star')
    if entry in ('GALACTIC_DUST', 'MINI_REGENT'):
        # Royal Gamble costs 5 and returns 9. The two spends are in one turn.
        _require((_player(prior)['stars'], b['stars']) == ((11, 15) if entry == 'GALACTIC_DUST' else (7, 11)),
                 'wrong Royal Gamble spend')
        if entry == 'GALACTIC_DUST':
            _require((_player(prior)['relics'][-1]['display_amount'], b['relics'][-1]['display_amount']) == (5, 0),
                     'did not cross ten stars')
    if entry in ('PARRYING_SHIELD', 'TINGSHA', 'MUMMIFIED_HAND'):
        stream = 'CombatCardSelection' if entry == 'MUMMIFIED_HAND' else 'CombatTargets'
        _require(right['rng'][stream]['counter'] == left['rng'][stream]['counter'] + 1, 'wrong random selection')
        allowed.append('rng.' + stream)
    return allowed


def _compare(entry, control, treatment):
    setup, base, commands = control
    other, report, steps = treatment
    _require(pairs._equal(setup, other) and pairs._equal(pairs._oracle(base), pairs._oracle(report)),
             'different setup or oracle')
    index, hook, field = _EXPECTED[entry]
    prior = None
    for i in range(index + 1):
        x, y = commands[i], steps[i]
        _require(pairs._equal(dict(x, checkpointSeq=y['checkpointSeq']), y), 'different input')
        a, b = base['frames'][i], report['frames'][i]
        left, right = a['observed'], b['observed']
        changed = [d['path'] for d in replay_compare.differences(left, right) if d['path'] != 'players.1.relics.length']
        if i < index:
            _require(not changed, 'earlier difference')
            prior = right
            continue
        allowed = _response(entry, prior, left, right, y)
        _require(changed and all(any(p == k or p.startswith((k + '.', k + '[')) for k in allowed) for p in changed),
                 'unexplained or missing response')
        def value(state):
            if field == _COST:
                return _player(state)['card_state']['Hand'][0]['energy']
            if entry == 'GHOST_SEED':
                return [c['keywords'] for c in _player(state)['card_state']['Hand']]
            for part in field.split('.'):
                state = state[part]
            return state

        return dict(seq=b['seq'], hook=hook, control_seq=a['seq'], field=field, fields=changed,
                    without=value(left), **{'with': value(right)})


def effects(traces: dict[str, tuple[dict, dict, dict]]) -> list[dict]:
    """Reject incomplete or inconclusive campaigns rather than credit inventory."""
    campaign = specs()
    _require(traces.keys() == {s['id'] for s in campaign}, 'expected exactly the combat relic campaign')
    results = []
    controls = {group for group, *_ in _GROUPS}
    for spec in campaign:
        sid = spec['id']
        entry = sid.removeprefix('combat_')
        try:
            trace = _checked(spec, *traces[sid])
            if entry in controls:
                base_id, control = sid, trace
                if entry == _CHIP:
                    before, after = trace[1]['frames'][:2]
                    results.append(dict(entry=entry, id=sid, seq=after['seq'], hook='AfterPlayerTurnStart',
                                        field='players.1.piles.Discard', before=_player(before['observed'])['piles']['Discard'],
                                        after=_player(after['observed'])['piles']['Discard']))
                continue
            detail = _compare(entry, control, trace)
            results.append(dict(entry=entry, id=sid, control_id=base_id, **detail))
        except (KeyError, TypeError, ValueError, IndexError, AttributeError) as exc:
            raise ValueError(f'{sid}: {exc}') from exc
    return results
