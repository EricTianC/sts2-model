"""Collect natural mode probes or re-admit recorded comparisons and index their witnesses.

    uv run python -m tools.Sts2Replay.mode_matrix collect --seed ABC122 --out-dir NEW
    uv run python -m tools.Sts2Replay.mode_matrix audit NEW/*.json --out matrix.json

Party input is the existing party_differential --out/--trace pair (same stem).
A budget-limited comparison can witness a transition but never a run outcome.
"""

from __future__ import annotations

import argparse
from collections import Counter
from functools import cache
import json
from pathlib import Path
import re

from . import party_coverage, replay_worker, run_differential, run_evidence, scenario_spec


# ModelDb.cs:146,391–420 and NCustomRunModifiersList.GetAllModifiers. This is
# checkbox order, not click order and NOT ModifierModel.Pick2Good1Bad order.
_CHARACTERS = ('IRONCLAD', 'SILENT', 'REGENT', 'NECROBINDER', 'DEFECT', 'FOOL')
_GOOD = ('DRAFT', 'SEALED_DECK', 'HOARDER', 'SPECIALIZED', 'INSANITY', 'ALL_STAR',
         'FLIGHT', 'VINTAGE', 'CHARACTER_CARDS')
_BAD = ('DEADLY_EVENTS', 'CURSED_RUN', 'BIG_GAME_HUNTER', 'MIDAS', 'MURDEROUS', 'NIGHT_TERRORS', 'TERMINAL')
_CLEAR = {'DRAFT', 'SEALED_DECK', 'INSANITY'}
_LEVELS = {'Standard': range(11), 'Dread': (10,), 'Blitz': range(6)}


def _require(ok: bool, message: str) -> None:
    if not ok:
        raise ValueError(message)


def _menu(modifiers: list[dict]) -> list[dict]:
    """Sort valid tickboxes; don't silently let the last of conflicting inputs win."""
    selected = {(m['id'], m.get('character')) for m in modifiers}
    _require(len(_CLEAR.intersection(m['id'] for m in modifiers)) <= 1, 'mutually exclusive deck replacements')
    ordered = []
    for entry in _GOOD + _BAD:
        if entry == 'CHARACTER_CARDS':
            ordered.extend({'id': entry, 'character': c} for c in _CHARACTERS if (entry, c) in selected)
        elif (entry, None) in selected:
            ordered.append({'id': entry})
    _require(len(ordered) == len(modifiers), 'unknown or duplicate modifier checkbox')
    return ordered


def _check_config(config: dict, *, party: bool = False) -> int:
    seats = run_evidence.validate_config(config, party=party)
    mode = config['game_mode']
    if mode == 'Daily':
        _require('ui_unlock_state' not in config, 'Daily matrix requires only date and seat count')
        return seats
    roster = config['characters'] if party else [config['character']]
    _require(all(c in _CHARACTERS for c in roster), 'unknown character')
    _menu(config.get('modifiers', []))
    if 'ui_unlock_state' in config:
        # The launch protocol checks concrete epoch/encounter IDs. Also require
        # explicit discovery: the veteran fallback is not a first-visit probe.
        ui = config['ui_unlock_state']
        char = config['character']
        _require('discovered_acts' in ui, 'explicit account needs discovered acts')
        acts = set(ui['discovered_acts'])
        epochs = set(ui['unlocked_epochs'])
        required = set()
        if char != 'IRONCLAD':
            required.add(char + '1_EPOCH')
        if config.get('is_custom'):
            required.update(('CUSTOM_AND_SEEDS_EPOCH', 'NEOW_EPOCH'))
        if mode != 'Standard':
            required.update((mode.upper() + '_EPOCH', 'NEOW_EPOCH'))
        elif config['ascension']:
            required.add(char + '4_EPOCH')
        if 'ACT.UNDERDOCKS' in acts:
            required.add('UNDERDOCKS_EPOCH')
        if 'UNDERDOCKS_EPOCH' in epochs:
            required.update(('NEOW_EPOCH', 'COLORLESS1_EPOCH'))
        _require(required <= epochs, f'locked profile: {sorted(required - epochs)}')
    return seats


def _profiles():
    # Controlled UnlockState inputs, not fabricated save files or claims about
    # score, achievements, character win histories or progression writes.
    fresh = dict(number_of_runs=0, wongo_points=0, unlocked_epochs=[], encounters_seen=[], discovered_acts=[])
    yield 'tutorial', 'IRONCLAD', fresh
    first = dict(fresh, number_of_runs=1, unlocked_epochs=['NEOW_EPOCH'], discovered_acts=['ACT.OVERGROWTH'],
                 encounters_seen=['ENCOUNTER.NIBBITS_WEAK'])
    yield 'neow', 'IRONCLAD', first
    # Neow expands Silent1 and Colorless1; Colorless1 expands Underdocks.
    epochs = ['NEOW_EPOCH', 'SILENT1_EPOCH', 'COLORLESS1_EPOCH', 'RELIC1_EPOCH', 'POTION1_EPOCH']
    seen = ['ENCOUNTER.' + e for e in ('NIBBITS_WEAK', 'SLIMES_WEAK', 'SHRINKER_BEETLE_WEAK',
                                      'INKLETS_NORMAL', 'MAWLER_NORMAL', 'VANTOM_BOSS')]
    partial = dict(first, number_of_runs=3, unlocked_epochs=epochs, encounters_seen=seen)
    yield 'partial', 'IRONCLAD', partial
    yield 'silent', 'SILENT', partial
    yield 'card-unlock', 'IRONCLAD', dict(partial, unlocked_epochs=epochs + ['IRONCLAD2_EPOCH'])
    unlocked = dict(partial, unlocked_epochs=epochs + ['UNDERDOCKS_EPOCH'])
    yield 'first-visit', 'IRONCLAD', unlocked
    yield 'revisit', 'IRONCLAD', dict(unlocked, discovered_acts=['ACT.OVERGROWTH', 'ACT.UNDERDOCKS'])


def cases(seed: str, group: str, day: str) -> dict[str, dict]:
    """Generate same-seed controls and interactions; no rolled Daily fields."""
    result = {}
    base = run_differential.seeded(seed, 'IRONCLAD')
    if group in ('all', 'levels'):
        for mode, levels in _LEVELS.items():
            for level in levels:
                result[f'{mode}-{level}'] = dict(base, game_mode=mode, ascension=level)
        result['Daily'] = dict(game_mode='Daily', daily_date=day)
    if group in ('all', 'profiles'):
        for name, character, profile in _profiles():
            result[name] = dict(base, character=character, ui_unlock_state=profile)
    if group in ('all', 'custom'):
        # Deliberately request in non-menu order. Include empty-custom, each
        # replacement, additive starts, nested selections and multi-pool ticks.
        def custom(name, *entries, mode='Standard', level=0, character='IRONCLAD'):
            modifiers = [{'id': 'CHARACTER_CARDS', 'character': e} if e in _CHARACTERS else {'id': e}
                         for e in entries]
            result[name] = dict(base, character=character, game_mode=mode, ascension=level,
                                is_custom=True, modifiers=modifiers)

        custom('plain')
        custom('insanity', 'ALL_STAR', 'INSANITY', 'SPECIALIZED', level=5)
        custom('draft', 'CURSED_RUN', 'HOARDER', 'DRAFT', 'FOOL', 'ALL_STAR')
        custom('sealed', 'VINTAGE', 'FLIGHT', 'SPECIALIZED', 'SEALED_DECK', level=10, character='DEFECT')
        custom('dread', 'VINTAGE', 'FLIGHT', 'SPECIALIZED', 'SEALED_DECK', mode='Dread', level=10, character='DEFECT')
        custom('blitz', 'ALL_STAR', 'SEALED_DECK', 'SPECIALIZED', mode='Blitz', level=5)
        custom('rest', 'NIGHT_TERRORS', 'MIDAS')
        custom('powers', 'TERMINAL', 'MURDEROUS')
        custom('map', 'BIG_GAME_HUNTER', 'VINTAGE', 'DEADLY_EVENTS', 'FLIGHT')
        custom('pools', *_CHARACTERS[::-1], 'SEALED_DECK')
        for other in _CHARACTERS:
            custom('pool-' + other, other, 'SEALED_DECK', character='SILENT' if other == 'IRONCLAD' else 'IRONCLAD')
    _require(bool(result), 'empty matrix')
    for config in result.values():
        _check_config(config)
    return result


def _collect(args) -> int:
    plan = cases(args.seed, args.group, args.daily_date)
    root = args.out_dir
    root.mkdir(parents=True, exist_ok=False)
    failures = 0
    with run_differential.runner(stderr=root / 'native.log') as session:
        for name, config in plan.items():
            report = session.play(config, root, run_id=name, limit=args.limit)
            print(json.dumps(run_differential.summary(report), ensure_ascii=False), flush=True)
            failures += report['status'] not in ('MATCH', 'TRUNCATED')
    return int(failures > 0)


@cache
def _card_ids() -> dict[str, str]:
    return {row['className']: entry for entry, row in scenario_spec.load_catalog()['cards'].items()}


@cache
def _tutorial_deals() -> dict[int, list[str]]:
    source = (scenario_spec.ROOT / 'reference/sts2/MegaCrit.Sts2.Core.Rewards/RewardsSet.cs').read_text(encoding='utf-8')
    table = source.split(' GetTutorialMonsterRewards(Player player, int index)', 1)[1]
    deals = {int(i) + 1: [_card_ids()[c] for c in re.findall(r'CreateCard<(\w+)>', body)]
             for i, body in re.findall(r'(\d+) => \(new CardModel\[3\]\s*\{([^}]+)\}', table)}
    _require(deals and all(len(hand) == 3 for hand in deals.values()), 'invalid reference tutorial rewards')
    return deals


@cache
def _pools() -> dict[str, set[str]]:
    """Resolve C# pool members by audited class name, including nontrivial model IDs."""
    ids = _card_ids()
    root = scenario_spec.ROOT / 'reference/sts2/MegaCrit.Sts2.Core.Models.CardPools'
    result = {}
    for name in (*_CHARACTERS, 'COLORLESS', 'CURSE'):
        source = (root / f'{name.title()}CardPool.cs').read_text(encoding='utf-8')
        body = source.split('GenerateAllCards()', 1)[1].split('};', 1)[0]
        result[name] = {ids[c] for c in re.findall(r'ModelDb\.Card<(\w+)>\(\)', body)}
        _require(bool(result[name]), 'empty reference pool ' + name)
    return result


def _deck(view: dict) -> list[str]:
    return [card['entry'] for card in view['state']['player']['deck']]


def _grants(frames: list[dict], setup: dict, effects: dict) -> None:
    """Neow.cs:218–343. Follow the command through all suspended selectors to commit."""
    modifiers = setup['modifiers']
    names = [m['id'] for m in modifiers]
    copies = 3 if 'HOARDER' in names else 1
    expected = (['BLITZ'] if setup['game_mode'] == 'Blitz' else [])
    expected.extend(m for m in names if m in _CLEAR | {'SPECIALIZED', 'ALL_STAR'})
    grid = {'DRAFT': (10, 3, 1), 'SEALED_DECK': (1, 30, 10), 'BLITZ': (1, 10, 3)}
    index = 0
    for grant in expected:
        start = frames[index]['observed']
        _require(start.get('grant') == grant, f'wrong Neow grant order at {index}, expected {grant}')
        index += 1
        if index == len(frames):
            return
        _require(frames[index]['action']['kind'] == 'choose_event_option', 'unselected Neow grant')
        picked = []
        if grant in grid:
            count, offered, required = grid[grant]
            for _ in range(count):
                view = frames[index]['observed']
                choice, = [a for a in view['legal'] if a['kind'] == 'answer_choice']
                _require(len(choice['options']) == offered and choice['min_select'] == choice['max_select'] == required,
                         f'wrong {grant} selector at {index}')
                index += 1
                if index == len(frames):
                    return
                reply = frames[index]['action']
                _require(reply['kind'] == 'answer_choice' and reply['choice_id'] == choice['choice_id'],
                         'unbound Neow choice')
                picked.extend(choice['options'][i]['entry'] for i in reply['option_indices'])
        before, after = _deck(start), _deck(frames[index]['observed'])
        added = after[len(before):]
        _require(after[:len(before)] == before, f'{grant} changed existing cards')
        if picked:
            _require(Counter(added) == Counter(picked * copies), f'{grant} selection did not enter deck')
        else:
            count = 30 if grant == 'INSANITY' else 5
            _require(len(added) == count * copies, f'wrong {grant} deck delta')
            if grant == 'SPECIALIZED':
                _require(len(set(added)) == 1, 'specialized copies differ')
            if grant == 'ALL_STAR':
                _require(set(added) <= _pools()['COLORLESS'], 'non-colorless All Star grant')
        effects[grant] = index
        if copies == 3 and all(added[i:i+3] == [added[i]] * 3 for i in range(0, len(added), 3)):
            effects.setdefault('HOARDER', index)
        for modifier in modifiers:
            if modifier['id'] == 'CHARACTER_CARDS':
                other = modifier['character']
                if set(added) & (_pools()[other] - _pools()[setup['characters'][0]]):
                    effects.setdefault('CHARACTER_CARDS:' + other, index)


def _solo_effects(report: dict, setup: dict) -> dict:
    frames = report['frames']
    start = frames[0]['observed']
    mods = {m['id'] for m in setup['modifiers']}
    effects = {}
    _grants(frames, setup, effects)
    if 'CURSED_RUN' in mods:
        player = start['state']['player']
        if player['rng']['NonCombatGeneration']['counter'] and _deck(start)[-1] in _pools()['CURSE'] - {'ASCENDERS_BANE'}:
            effects['CURSED_RUN'] = 0
    ui = report['config'].get('ui_unlock_state')
    tutorial = ui is not None and ui['number_of_runs'] == 0
    if ui is not None and 'UNDERDOCKS_EPOCH' in ui['unlocked_epochs'] and 'ACT.UNDERDOCKS' not in ui['discovered_acts']:
        _require(start['state']['act'] == 'UNDERDOCKS', 'skipped undiscovered alternate act')
        effects['first_underdocks'] = 0
    pending_buy = None
    for step in range(1, len(frames)):
        frame = frames[step]
        before, after = frames[step - 1]['observed'], frame['observed']
        action = frame['action']
        kind = action['kind']
        if kind == 'advance_act' and after['act'] > before['act']:
            if setup['game_mode'] == 'Dread':
                _require(after['dominion'] and _deck(after).count('ASCENDERS_BANE') >
                         _deck(before).count('ASCENDERS_BANE'), 'missing new Dread dominion or curse')
                effects.setdefault('dread_act_curse', step)
        if kind == 'select_map_node':
            coord = before['coord']
            if ('FLIGHT' in mods and coord is not None
                    and not any(r['entry'] == 'WINGED_BOOTS' for r in before['state']['player']['relics'])):
                point, = [p for p in before['map'] if all(p[k] == coord[k] for k in ('col', 'row'))]
                if (after['coord'] == {'col': action['col'], 'row': action['row']}
                        and after['coord'] not in point['children'] and after['coord'] != coord):
                    effects.setdefault('FLIGHT', step)
            if after['phase'] == 'combat':
                creatures = after['state']['creatures']
                if 'MURDEROUS' in mods and all({'entry': 'STRENGTH_POWER', 'amount': 3} in c['powers']
                                               for c in creatures.values()):
                    effects.setdefault('MURDEROUS', step)
                if ('TERMINAL' in mods and creatures['0']['max_hp'] == before['state']['player']['max_hp'] - 1
                        and {'entry': 'PLATING_POWER', 'amount': 5} in creatures['0']['powers']):
                    effects.setdefault('TERMINAL', step)
                # MapPointTypeCounts: the unmodified target is 5 (8 with Swarming Elites).
                if ('BIG_GAME_HUNTER' in mods and action['point_type'] == 'Elite'
                        and sum(p['point_type'] == 'Elite' for p in before['map']) > 8):
                    effects.setdefault('BIG_GAME_HUNTER', step)
                if action['point_type'] == 'Unknown' and 'DEADLY_EVENTS' in mods and after['encounter'].endswith('_ELITE'):
                    effects.setdefault('DEADLY_EVENTS', step)
                if tutorial and after['combat_index'] == 1 and after['encounter'] == 'NIBBITS_WEAK':
                    effects['tutorial_opening'] = step
            if (tutorial and action['point_type'] == 'Unknown' and after['phase'] == 'event'
                    and after['state']['rng']['UnknownMapPoint']['counter'] == 0):
                effects.setdefault('tutorial_question', step)
        if kind == 'rest' and action['option'] == 'HEAL':
            if 'MIDAS' in mods and not any(a.get('option') == 'SMITH' for a in before['legal']):
                effects.setdefault('MIDAS', step)
            if 'NIGHT_TERRORS' in mods:
                old, new = before['state']['player'], after['state']['player']
                if new['hp'] == new['max_hp'] == old['max_hp'] - 5:
                    effects.setdefault('NIGHT_TERRORS', step)
        if (tutorial and kind == 'take_treasure' and before['treasure'] == ['GORGET']
                and action['index'] == 0 and not any(r['entry'] == 'GORGET' for r in before['state']['player']['relics'])
                and any(r['entry'] == 'GORGET' for r in after['state']['player']['relics'])):
            effects.setdefault('tutorial_treasure', step)
        if kind == 'claim_reward' and 'player' in after['state'] and 'card_index' in action and ui:
            # IroncladCardPool.cs:124–127 and Ironclad2Epoch.Cards. A card
            # offered is not a pickup, and a pickup outside rewards is not a pool roll.
            offered = [c['entry'] for c in before['rewards'][action['reward_index']]['cards']]
            i = action['card_index']
            # The same domain numbers Skip, Reroll and Sacrifice after the cards.
            if i < len(offered) and _deck(after) == _deck(before) + [offered[i]]:
                number = before['state']['room_cursors']['normal']
                if tutorial and before['act'] == 0 and offered == _tutorial_deals().get(number):
                    effects.setdefault('tutorial_deal', step)
                    effects[f'tutorial_deal_{number}'] = step
                if offered[i] in {'MOLTEN_FIST', 'CRUELTY', 'DOMINATE'} and 'IRONCLAD2_EPOCH' in ui['unlocked_epochs']:
                    effects.setdefault('unlocked_reward', step)
        if kind == 'claim_reward' and before['state']['point_type'] == 'Monster':
            reward = before['rewards'][action['reward_index']]
            if ('MIDAS' in mods and reward.get('gold', 0) > 20 and reward['gold'] % 2 == 0
                    and after['state']['player']['gold'] == before['state']['player']['gold'] + reward['gold']):
                effects.setdefault('midas_gold', step)
            if ('VINTAGE' in mods and 'relic' in reward and not any(r and 'cards' in r for r in before['rewards'])
                    and 'player' in after['state']
                    and any(r['entry'] == reward['relic'] for r in after['state']['player']['relics'])):
                effects.setdefault('VINTAGE', step)
        if kind == 'buy' and 'choices_remaining' in before:
            pending_buy = (before['choices_remaining'], action['entry_id'], step)
        if pending_buy and after['phase'] == 'shop':
            remaining, entry, purchase = pending_buy
            if (step > purchase and after['choices_remaining'] == remaining - 1
                    and all(row['entry_id'] != entry for row in after['stock'])):
                effects.setdefault('blitz_nested_service', step)
            pending_buy = None
    return effects


def _opening(view: dict, party: bool) -> dict:
    state = view if party else view['state']
    setup = view if party else view.get('setup', {})
    players = view['players'] if party else [state['player']]
    return dict(game_mode=state['game_mode'], ascension=state['ascension'] if party else state['ascension_level'],
                is_custom=setup.get('is_custom', False), modifiers=setup.get('modifiers', []),
                characters=[p['character'] for p in players], dominion=view['dominion'],
                first_act=state['acts'][0] if party else state['act'],
                hp=[p['hp'] for p in players], max_hp=[p['max_hp'] for p in players],
                slots=[len(p['potions']) for p in players],
                banes=[sum((c[0] if party else c['entry']) == 'ASCENDERS_BANE' for c in p['deck'])
                       for p in players])


def _check_opening(config: dict, opened: dict, party: bool) -> None:
    seats = _check_config(config, party=party)
    mode = config['game_mode']
    mods = opened['modifiers']
    level = opened['ascension']
    _require(opened['game_mode'] == mode and opened['is_custom'] is config.get('is_custom', False)
             and len(opened['characters']) == seats, 'lobby mismatch')
    if mode == 'Daily':
        _menu(mods)
        _require(len(mods) == 3 and mods[0]['id'] in _GOOD and mods[1]['id'] in _GOOD
                 and mods[0]['id'] != mods[1]['id'] and mods[2]['id'] in _BAD, 'invalid daily roll')
    else:
        roster = config['characters'] if party else [config['character']]
        _require(opened['characters'] == roster and level == config['ascension']
                 and mods == _menu(config.get('modifiers', [])), 'wrong roster, ascension or menu order')
    _require(bool(opened['dominion']) == (mode == 'Dread'), 'wrong starting dominion')
    if not mods and 'ui_unlock_state' not in config:
        # AncientEventModel.BeforeEventStarted resets HP to zero before healing at Neow.
        weary = level >= (1 if mode == 'Blitz' else 2)
        expected = [hp * 4 // 5 if weary else hp for hp in opened['max_hp']]
        _require(opened['hp'] == expected, 'wrong initial heal')
    # AscensionManager.ApplyEffectsTo runs after modifier deck clearing. Blitz
    # reorders cumulative thresholds (AscensionHelper.GetLevelForBlitz).
    _require(opened['slots'] == [2 if level >= (2 if mode == 'Blitz' else 4) else 3] * seats
             and opened['banes'] == [int(level >= 5)] * seats, 'wrong starting belt or bane')


def _dominion_applied(view: dict, party: bool) -> bool:
    """Require side-specific powers, not the shared dominion label or enemy intent."""
    if party:
        allies = [p['combat'] for p in view['players']]
        enemies = view['combat']['enemies']
    else:
        creatures = view['state']['creatures']
        allies = [creatures['0']]
        enemies = [m for m in creatures.values() if 'monster' in m]
    dominion = view['dominion']
    if dominion == 'VANTOM_DOMINION':
        return bool(enemies) and all({'entry': 'SLIPPERY_POWER', 'amount': len(allies)} in m['powers'] for m in enemies)
    if dominion == 'KIN_DOMINION':
        return all({'entry': name, 'amount': 2} in p['powers'] for p in allies for name in ('FRAIL_POWER', 'WEAK_POWER'))
    if dominion == 'LAGAVULIN_MATRIARCH_DOMINION':
        return all({'entry': dominion + '_POWER', 'amount': 1} in p['powers'] for p in allies)
    if dominion == 'CEREMONIAL_BEAST_DOMINION':
        return bool(enemies) and all({'entry': 'RITUAL_POWER', 'amount': 1} in m['powers'] for m in enemies)
    return False


class _Path:
    """Only retain observations needed for the matrix, never entire party traces."""

    def __init__(self, party: bool):
        self.party = party
        self.stages = {}
        self.samples = {}
        self.rooms = set()
        self.bosses = set()
        self.reward_floor = None
        self.turn = None

    def observe(self, step: int, action: dict | None, native: dict | None, view: dict) -> None:
        if not step:
            self.setup = _opening(view, self.party)
        stages = self.stages
        if view['floor'] > 0:
            self.rooms.add((view['act'], view['floor']))
            if len(self.rooms) > 1:
                stages.setdefault('cross_room', step)
        if view['act'] > 0:
            stages.setdefault('cross_act', step)
        if view['act'] == 2:
            stages.setdefault('last_act', step)
        if action and action['kind'] in ('play_card', 'end_turn'):
            stages.setdefault('combat_action', step)
        if self.reward_floor is None and view['phase'] == 'rewards':
            self.reward_floor = view['floor']
        if self.reward_floor is not None and view['floor'] > self.reward_floor:
            stages.setdefault('post_reward_room', step)
        if 'map' in view and view['map'] and 'elites' not in self.samples:
            self.samples['elites'] = sum(p['point_type'] == 'Elite' for p in view['map'])
        if view['phase'] == 'combat':
            encounter = view['room_id'] if self.party else view['encounter']
            if 'first_encounter' not in self.samples:
                self.samples['first_encounter'] = encounter
                if view['dominion'] and _dominion_applied(view, self.party):
                    stages['dominion_applied'] = step
                self.samples['enemy_max_hp'] = ([m['max_hp'] for m in view['combat']['enemies']] if self.party else
                                               [m['max_hp'] for m in view['state']['creatures'].values() if 'monster' in m])
            if encounter.endswith('_BOSS'):
                self.bosses.add((view['act'], encounter))
                if self.setup['game_mode'] == 'Dread' and not view['dominion']:
                    stages.setdefault('dominion_removed', step)
                if len([a for a, _ in self.bosses if a == 2]) > 1:
                    stages.setdefault('second_final_boss', step)
        if self.party:
            return
        # Record a settled round boundary, not damage inferred from the icon.
        if view['phase'] == 'combat' and 'end_turn' not in self.samples:
            state = view['state']
            player = state['creatures']['0']
            if action and action['kind'] == 'end_turn' and self.turn:
                previous, hp, block = self.turn
                if state['round_number'] == previous + 1:
                    self.samples['end_turn'] = dict(step=step, hp=hp, block=block, hp_after=player['current_hp'])
            self.turn = state['round_number'], player['current_hp'], player['block']
        if view['phase'] == 'shop':
            for item in view['stock']:
                if item['entry'] == 'CARD_REMOVAL':
                    self.samples.setdefault('removal_cost', item['cost'])
        if view['phase'] == 'rewards' and view['state']['point_type'] == 'Monster':
            for reward in view['rewards']:
                if reward and 'gold' in reward:
                    self.samples.setdefault('gold_reward', reward['gold'])
                if reward and 'cards' in reward:
                    self.samples.setdefault('rarity_bits', view['state']['player']['rarity_bits'])


def _row(path: Path, report: dict, observed: _Path) -> dict:
    _require(report['status'] in ('MATCH', 'TRUNCATED'), 'not a matched comparison: ' + str(path))
    _check_opening(report['config'], observed.setup, observed.party)
    return dict(report=str(path), trace_sha256=report['trace_sha256'], config=report['config'],
                status=report['status'], outcome=report['outcome'], steps=len(report['actions']),
                setup=observed.setup, stages=observed.stages, samples=observed.samples,
                bosses=sorted(observed.bosses),
                effects={} if observed.party else _solo_effects(report, observed.setup))


def _solo(path: Path) -> tuple[dict, dict]:
    report = json.loads(path.read_bytes())
    issues = run_evidence.validate(report, path.with_suffix('.sts2rec'))
    _require(not issues, f'{path}: {issues}')
    observed = _Path(False)
    for frame in report['frames']:
        observed.observe(frame['step'], frame['action'], None, frame['observed'])
    return report['oracle'], _row(path, report, observed)


def _party(paths: list[Path]):
    identity = party_coverage.identities()
    with replay_worker.driver() as run:
        for path in paths:
            observed = _Path(True)
            report = party_coverage.verify(path, path.with_suffix('.ndjson'), run, identity, observed.observe)
            yield report['oracle'], _row(path, report, observed)


def summarize(paths: list[Path]) -> dict:
    """Recheck evidence before aggregating. A file list is not a trusted plan."""
    party = [path for path in paths if path.with_suffix('.ndjson').exists()]
    solo = [path for path in paths if path not in party]
    rows, identities = [], set()
    oracle = None
    # A profile, custom launch or Daily at A10 cannot stand in for Standard A10.
    cells = {f'{mode}-{seats}-{level}': Counter() for seats in range(1, 5)
             for mode, levels in _LEVELS.items() for level in levels}
    counts = Counter()
    triggers = Counter()
    for source in (map(_solo, solo), _party(party) if party else ()):
        for identity, row in source:
            if oracle is None:
                oracle = identity
                _require(oracle['game_version'] == 'v0.115.0' and oracle['game_commit'] == '5b7e59a8',
                         'wrong native version')
            _require(identity == oracle, 'mixed native oracle identities')
            _require(row['trace_sha256'] not in identities, 'duplicate trace')
            identities.add(row['trace_sha256'])
            rows.append(row)
            stages = ['opened', *row['stages'], row['outcome'] or 'prefix']
            if not row['steps']:
                stages.append('setup_only')
            counts.update(stages)
            triggers.update(row['effects'].keys())
            setup = row['setup']
            if not setup['is_custom'] and setup['game_mode'] != 'Daily' and 'ui_unlock_state' not in row['config']:
                cell = f"{setup['game_mode']}-{len(setup['characters'])}-{setup['ascension']}"
                cells[cell].update(stages)
    _require(bool(rows), 'no reports')
    return dict(schema='sts2.mode-matrix.v1', oracle=oracle, counts=counts, effects=triggers,
                tiers=cells, runs=rows)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    commands = ap.add_subparsers(dest='cmd', required=True)
    collect = commands.add_parser('collect', help='play solo comparisons in one lane')
    collect.add_argument('--seed', required=True)
    collect.add_argument('--group', choices=('all', 'levels', 'profiles', 'custom'), default='all')
    collect.add_argument('--daily-date', default='2024-02-29')
    collect.add_argument('--limit', type=int, default=2500)
    collect.add_argument('--out-dir', type=Path, required=True)
    audit = commands.add_parser('audit', help='verify sibling traces and summarize observed transitions')
    audit.add_argument('reports', type=Path, nargs='+')
    audit.add_argument('--out', type=Path, required=True)
    args = ap.parse_args()
    if args.cmd == 'collect':
        if args.limit < 0:
            ap.error('negative action limit')
        return _collect(args)
    result = summarize(args.reports)
    with args.out.open('x', encoding='utf-8') as stream:
        json.dump(result, stream, indent=2, ensure_ascii=False)
        stream.write('\n')
    print(json.dumps(result['counts']))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
