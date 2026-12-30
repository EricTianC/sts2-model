"""One-relic controls for constructed combats, not pickup or Flash evidence.

Run specs() with batch_oracle.run_batch(..., keep_traces='all'). The audit
caller owns FRM2 recovery, verifier identity and the shared replay worker;
pairs() only compares its independently recovered full MATCH traces.
"""

from pathlib import Path

if __package__:
    from . import batch_evidence, differential, protocol, protocol_projection, replay_compare, scenario_spec
else:
    import batch_evidence
    import differential
    import protocol
    import protocol_projection
    import replay_compare
    import scenario_spec


# Defect with no starter, one FuzzyWurmCrawler. The last two Strikes are
# the common finishing plays in the unmodified fight, not assumed inputs.
_DECK = ('NEUTRALIZE', 'BASH') + ('STRIKE_DEFECT',) * 5 + ('TWIN_STRIKE', 'MINION_STRIKE') + ('STRIKE_DEFECT',) * 3
_HAND = 'players.1.piles.Hand'
_HP = 'creatures.0.current_hp'
_ENEMY = 'creatures.1.current_hp'
_ENERGY = 'players.1.energy'
_STARS = 'players.1.stars'
_ORBS = 'players.1.orb_queue.orbs'

# Allowed FIRST checkpoint (1-based), field and concrete transition. Values
# are guards, never replay inputs. Opening effects do not certify later hooks
# (e.g. Sozu.cs:17-29: energy, not the veto on procuring a potion).
_OPEN = {
    'SOZU': (1, _ENERGY, 3, 4),
    'PRISMATIC_GEM': (1, _ENERGY, 3, 4),
    'SPIKED_GAUNTLETS': (1, _ENERGY, 3, 4),
    'VELVET_CHOKER': (1, _ENERGY, 3, 4),
    'BREAD': (1, _ENERGY, 3, 1),
    'BLOOD_VIAL': (1, _HP, 35, 37),
    'FAKE_BLOOD_VIAL': (1, _HP, 35, 36),
    'DIVINE_DESTINY': (1, _STARS, 0, 7),
    'BAG_OF_PREPARATION': (1, _HAND, _DECK[:5], _DECK[:7]),
    'RING_OF_THE_SNAKE': (1, _HAND, _DECK[:5], _DECK[:7]),
    'RING_OF_THE_DRAKE': (1, _HAND, _DECK[:5], _DECK[:7]),
    'PAELS_BLOOD': (1, _HAND, _DECK[:5], _DECK[:6]),
    'RADIANT_PEARL': (1, _HAND, _DECK[:5], ('LUMINESCE',) + _DECK[:5]),
    'FENCING_MANUAL': (1, _HAND, _DECK[:5], _DECK[:5] + ('SOVEREIGN_BLADE',)),
    'CRACKED_CORE': (1, _ORBS, [], [['LIGHTNING_ORB', 3, 8]]),
    'INFUSED_CORE': (1, _ORBS, [], [['LIGHTNING_ORB', 4, 9]] * 3),
    'SYMBIOTIC_VIRUS': (1, _ORBS, [], [['DARK_ORB', 6, 6]]),
    'BOUND_PHYLACTERY': (1, 'creatures.2', None, ['OSTY', 1]),
    'PHYLACTERY_UNBOUND': (1, 'creatures.2', None, ['OSTY', 7]),
}

# Neutralize then Bash leaves 1 energy and 3 cards. FIRST_ACID_GOOP
# deals floor(4 * .75) vs floor(4 * .60) (WeakPower, PaperKrane).
# At 45 HP with Vulnerable, TwinStrike+ does 2 * floor(7 * 1.5),
# vs a 1.75 multiplier, +3/+1 per hit, or an extra hit (Thumbscrew).
_DUEL = {
    'RAZOR_TOOTH': (2, 'players.1.piles.Discard', [['NEUTRALIZE', 0]], [['NEUTRALIZE', 1]]),
    'PAPER_KRANE': (5, _HP, 32, 33),
    'ICE_CREAM': (5, _ENERGY, 3, 4),
    'RUNIC_PYRAMID': (5, _HAND, _DECK[5:10], _DECK[2:10]),
    'LUNAR_PASTRY': (5, _STARS, 0, 1),
    'SELF_FORMING_CLAY': (5, 'creatures.0.block', 0, 3),
    'PAPER_PHROG': (6, _ENEMY, 25, 21),
    'STRIKE_DUMMY': (6, _ENEMY, 25, 15),
    'FAKE_STRIKE_DUMMY': (6, _ENEMY, 25, 21),
    'MINIATURE_CANNON': (6, _ENEMY, 25, 15),
    'THUMBSCREW': (6, _ENEMY, 25, 15),
    'VITRUVIAN_MINION': (7, _ENEMY, 16, 7),
    'MEAT_ON_THE_BONE': (9, _HP, 32, 44),
    'MYSTIC_LIGHTER': None,  # Negative control: no enchanted attack.
}


def specs() -> list[dict]:
    """Normalized ScenarioSpecs. Each group shares one no-relic control."""
    result = []
    for group, probes in (('open', _OPEN), ('duel', _DUEL)):
        plays = ('NEUTRALIZE',) if group == 'open' else ('NEUTRALIZE', 'BASH', None, 'TWIN_STRIKE', 'MINION_STRIKE')
        for entry in (None, *probes):
            deck = [{'entry': c, 'upgraded': c == 'TWIN_STRIKE'} for c in _DECK]
            result.append(dict(schema=scenario_spec.SPEC_SCHEMA, id=f'passive_{group}_{entry or "base"}',
                               mode='constructed_combat', character='DEFECT', seed='W15PASSIVE', ascension=0,
                               act1='OVERGROWTH', encounter='FUZZY_WURM_CRAWLER_WEAK', hp=35, max_hp=75,
                               deck=deck, draw_order=[c.copy() for c in deck], keep_starting_relics=False,
                               relics=[entry] if entry else [], potions=[], strict_script=True,
                               action_script=[{'kind': 'play_card', 'entry': c} if c else {'kind': 'end_turn'}
                                              for c in plays], max_steps=80, explore_steps=80,
                               prefer_entries=[], use_potions_policy=True))
    return result


def _equal(a, b):
    return next(replay_compare.differences(a, b), None) is None


def _checked(spec, row, report, request):
    sid = spec['id']
    if not (batch_evidence.trusted(row) and row['audit']['issues'] == [] and row.get('combat_finished') is True
            and row.get('status') == 'MATCH' and row.get('trace_path') and row['error'] is row['first_divergence'] is None
            and _equal(row['spec'], spec) and all(row[k] == spec[k] for k in ('id', 'mode', 'seed', 'character'))
            and report['source_file'] == Path(row['trace_path']).name == sid + '.sts2rec'
            and report['schema'] == differential.DIFFERENTIAL_SCHEMA and report['combat_index'] == 1
            and batch_evidence.classify_status(report) == 'MATCH' and report['checkpoint_issues'] == []
            and report['error'] is None and report['first_divergence'] is None
            and request['schema'] == protocol.REPLAY_INPUT_SCHEMA and request['mode'] == 'combat'):
        raise ValueError(f'{sid}: expected trusted retained MATCH and its independent combat replay')
    initial = request['initial']
    player, = initial['players']
    draw = [[c['modelEntry'], c['upgradeLevel']] for c in player['draw']]
    if ([r['modelEntry'] for r in player['relics']] != spec['relics'] or player['characterEntry'] != spec['character']
            or not _equal(draw, [[c['entry'], int(c['upgraded'])] for c in spec['draw_order']])
            or initial['encounterEntry'] != spec['encounter'] or initial['allies'][0]['currentHp'] != spec['hp']):
        raise ValueError(f'{sid}: wrong combat_setup')
    # combatId is the host's monotonically allocated battle number. Keep
    # all other setup fields including card identities, choice IDs and RNG.
    setup = {k: v for k, v in initial.items() if k != 'combatId'}
    setup['players'] = [{**player, 'relics': []}]
    frames = report['frames']
    if not (frames and len(frames) == row['frames_total'] == row['frames_matched'] == len(request['steps'])
            and frames[-1]['observed']['outcome'] in ('victory', 'defeat')):
        raise ValueError(f'{sid}: incomplete campaign replay')
    previous = 0
    inputs = iter(report['inputs'])
    for index, (frame, step) in enumerate(zip(frames, request['steps']), 1):
        if step['kind'] not in ('begin', 'advance_turn'):
            action = next(inputs, None)
            command = {k: v for k, v in step.items() if k not in ('stepId', 'checkpointSeq', 'observe', 'queued')}
            if not (action and previous < action['seq'] <= frame['seq']
                    and _equal(command, {k: v for k, v in action.items() if k not in ('seq', 'action_id')})):
                raise ValueError(f'{sid}: input not bound to checkpoint')
        label = 'before_flush' if step['kind'] == 'end_turn' else step['kind']
        if not (frame['label'] == label and step['observe'] is True and index == step['stepId']
                and previous < frame['seq'] == step['checkpointSeq']
                and frame['differences'] == [] and not replay_compare.compare_frame(frame, frame['predicted'])
                and [r['entry'] for r in frame['observed']['players']['1']['relics']] == spec['relics']):
            raise ValueError(f'{sid}: unverified or misaligned checkpoint')
        previous = frame['seq']
    script = spec['action_script']
    decisions = [{k: v for k, v in a.items() if k in ('kind', 'entry')} for a in report['inputs'][:len(script)]]
    if next(inputs, None) is not None or not _equal(decisions, script) or request['steps'][0]['kind'] != 'begin':
        raise ValueError(f'{sid}: unexpected campaign inputs')
    return setup, report, request['steps']


def _outcome(state, field):
    if field == 'creatures.2':
        pet = state['creatures'].get('2')
        return None if pet is None else [pet['model'], pet['current_hp']]
    value = state
    for name in field.split('.'):
        value = value[name]
    if field == _HAND:
        return tuple(card[1] for card in value)
    if field == 'players.1.piles.Discard':
        return [card[1:] for card in value]
    return value


def _hand_move(entry, prior, left, right):
    # Equal card names are not enough for retention: account for existing
    # combat indices and card state on both sides of each pile movement.
    for key in ('piles', 'card_state'):
        a, b = left['players']['1'][key], right['players']['1'][key]
        if entry == 'RUNIC_PYRAMID':
            kept = prior['players']['1'][key]['Hand']
            if not (_equal(b['Hand'], kept + a['Hand']) and _equal(a['Discard'], b['Discard'] + kept)):
                return False
        elif entry in ('FENCING_MANUAL', 'RADIANT_PEARL'):
            existing = b['Hand'][:-1] if entry == 'FENCING_MANUAL' else b['Hand'][1:]
            if not _equal(a['Hand'], existing):
                return False
        elif not _equal(a['Hand'] + a['Draw'], b['Hand'] + b['Draw']):
            return False
    return True


def _witness(entry, index, prior, left, right, changes):
    expected = _OPEN.get(entry) or _DUEL[entry]
    if not expected or index != expected[0]:
        return None
    _, field, without, with_relic = expected
    if entry in ('PAPER_KRANE', 'PAPER_PHROG'):
        power = 'WEAK_POWER' if entry == 'PAPER_KRANE' else 'VULNERABLE_POWER'
        if not any(p['entry'] == power and p['amount'] > 0 for p in prior['creatures']['1']['powers']):
            return None
    a, b = _outcome(left, field), _outcome(right, field)
    if not (_equal(a, without) and _equal(b, with_relic)):
        return None
    # A changed hand also moves cards from Draw or prevents the flush to
    # Discard. No differences in other piles, RNG or unrelated fields.
    allowed = [field]
    if '.piles.' in field:
        if entry == 'RUNIC_PYRAMID':
            allowed.append('players.1.piles.Discard')
        elif field == _HAND and entry not in ('RADIANT_PEARL', 'FENCING_MANUAL'):
            allowed.append('players.1.piles.Draw')
        allowed += [p.replace('.piles.', '.card_state.') for p in allowed]
    if any(not any(path == p or path.startswith((p + '.', p + '[')) for p in allowed) for path in changes):
        return None
    result = {'without': a, 'with': b}
    if prior is not None:
        result['common_before'] = _outcome(prior, field)
    if field == _HAND:
        if not _hand_move(entry, prior, left, right):
            return None
        result = {k: list(v) for k, v in result.items()}
        field += '[*].entry'
    elif field == 'players.1.piles.Discard':
        field += '[*].(entry,upgrade)'
    elif field == 'creatures.2':
        field += '.(model,current_hp)'
    return dict(result, field=field)


def _oracle(report):
    # Same identity as run_coverage.collect_battle. Per-capture health
    # counters (e.g. native string allocations) belong to the trace audit.
    meta = report['version_metadata']
    runtime = meta['runtime']
    return [meta['oracle_kind'], meta['oracle_version'], runtime['game_version'], runtime['game_commit'],
            runtime['assembly_sha256'], meta['patch_ledger']['hash']]


def _compare(entry, control, treatment):
    setup, left, commands = control
    other, right, actions = treatment
    if not _equal(setup, other) or not _equal(_oracle(left), _oracle(right)):
        raise ValueError(f'{entry}: different setup or oracle identity')
    prefix = []
    prior = None
    for index, (a, b, cmd, act) in enumerate(zip(left['frames'], right['frames'], commands, actions), 1):
        # Compare every argument including target, card identity and choices.
        # Recorder sequence numbers can shift when a hook emits extra events.
        x = {k: v for k, v in cmd.items() if k != 'checkpointSeq'}
        y = {k: v for k, v in act.items() if k != 'checkpointSeq'}
        if not _equal(x, y) or a['label'] != b['label']:
            return {'reason': 'different input or checkpoint'}
        prefix.append(x)
        baseline, variant = (protocol_projection.terminal(f['observed']) for f in (a, b))
        changes = [d['path'] for d in replay_compare.differences(baseline, variant)
                   if d['path'] != 'players.1.relics.length']
        if not changes:
            prior = baseline
            continue
        effect = _witness(entry, index, prior, baseline, variant, changes)
        boundary = dict(frame=index, control_seq=a['seq'], treatment_seq=b['seq'], label=a['label'])
        if not effect:
            return dict(boundary, reason='unexpected first state difference', fields=changes)
        return dict(boundary, **effect, common_steps=prefix, phase='opening' if index == 1 else baseline['outcome'])
    return {'reason': 'no effect in common prefix'}


def pairs(traces: dict[str, tuple[dict, dict, dict]]) -> list[dict]:
    """Consume {spec_id: (batch row, recovered report, recovered request)}.

    Supply only the campaign, after re-auditing the retained FRM2 against
    the spec and calling differential.analyze_with_worker(path, 1, run).
    A positive is one common-prefix witness, never a whole-relic claim.
    """
    campaign = specs()
    if traces.keys() != {s['id'] for s in campaign}:
        raise ValueError('expected exactly the relic control campaign')
    result = []
    for spec in campaign:
        sid = spec['id']
        try:
            trace = _checked(spec, *traces[sid])
            if not spec['relics']:
                base, control = sid, trace
                continue
            entry, = spec['relics']
            detail = _compare(entry, control, trace)
        except (KeyError, TypeError, IndexError, AttributeError) as exc:
            raise ValueError(f'{sid}: malformed relic comparison: {exc}') from exc
        positive = 'field' in detail
        result.append(dict(entry=entry, mode=spec['mode'], control_id=base, treatment_id=sid,
                           status='positive' if positive else 'inconclusive', witness_count=int(positive), **detail))
    return result
