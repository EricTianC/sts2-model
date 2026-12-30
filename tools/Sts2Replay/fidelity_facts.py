"""Supplemental facts within a fully revalidated solo prefix. Never infer activation from inventory."""
from __future__ import annotations

from functools import cache
import re

from . import monster_moves, protocol, run_coverage as cov, scenario_spec
from .card_facets import CardFacets
from .power_facets import PowerFacets


@cache
def catalog() -> dict:
    return scenario_spec.load_catalog()


@cache
def _modifiers() -> set[str]:
    hook = scenario_spec.ROOT / 'reference/sts2/MegaCrit.Sts2.Core.Hooks/Hook.cs'
    return set(re.findall(r'public static async Task (AfterModifying\w+)\(', hook.read_text(encoding='utf-8')))


_SIGNALS = {'RELIC': ('relics', {'flash', 'obtained'}), 'CARD': ('cards', {'hand_end'}),
            'POWER': ('powers', {'flash', 'applied', 'stacked', 'amount_changed', 'removed'})}


class Facts:
    """Every reference is a native sequence number. Drop the object if admission fails."""

    def __init__(self):
        self.first: dict[cov._Fact, int] = {}
        self.encounters: dict[str, int] = {}
        self.moves = monster_moves.MoveLedger()
        self.riders: dict[int, str] = {}
        self.cards = CardFacets()
        self.powers = PowerFacets()

    def _mark(self, family: str, entry: str, kind: str, value: str, seq: int):
        if entry not in catalog()[family]:
            raise ValueError(f'unknown {family} entry: {entry!r}')
        self.first.setdefault(cov._Fact(family, entry, kind, value), seq)

    def _signal(self, item: dict, seq: int):
        category, entry = item['model'].split('.')
        family, allowed = _SIGNALS[category]
        name = item['signal']
        if name not in allowed and name not in _modifiers():
            raise ValueError(f'unrecognized {category} signal {name}')
        self._mark(family, entry, 'signals', name, seq)
        if name == 'obtained' and scenario_spec.overrides(catalog()[family][entry], 'AfterObtained'):
            self._mark(family, entry, 'signals', 'AfterObtained', seq)

    def row(self, row: dict):
        seq, kind = row['seq'], row['event_kind']
        self.cards.row(row)
        self.powers.row(row)
        for item in row.get('model_signals', ()):
            self._signal(item, seq)
        if kind == 'combat_setup':
            self.moves = monster_moves.MoveLedger()
            self.riders.clear()
            self.encounters.setdefault(protocol.entry(row['payload']['encounter_id'], 'ENCOUNTER'), seq)
        if kind != 'combat_history_entry':
            return
        payload = row['payload']
        self.moves.observe(payload)
        item = payload['history_entry']
        event = item['entry_type']
        if event == 'MonsterPerformedMoveEntry':
            move = self.moves.performed[-1]
            if move.previous:
                self._mark('monsters', move.monster, 'edges', f'{move.previous}>{move.move}', seq)
        elif event == 'PowerReceivedEntry' and item['amount'] != 0:
            self._mark('powers', protocol.entry(item['power_id'], 'POWER'), 'signals', 'nonzero_received', seq)
        elif event in ('CardPlayStartedEntry', 'CardPlayFinishedEntry'):
            play = item['card_play']
            name = protocol.entry(play['card_id'], 'CARD')
            if event == 'CardPlayFinishedEntry':
                level = play['card_upgrade_level']
                if type(level) is not int or level < 0:
                    raise ValueError('invalid finished play level')
                self._mark('cards', name, 'levels_played', str(level), seq)
                if name == 'MAD_SCIENCE' and (rider := self.riders.get(play['card_instance_id'])):
                    self._mark('cards', name, 'riders', f'{rider}:{level}', seq)
            elif name == 'MAD_SCIENCE':
                # Bind the rider to the played instance, not the recipe or another copy in hand.
                iid = play['card_instance_id']
                for player in row['state_snapshot']['combat_state']['players']:
                    for pile in player['piles'].values():
                        for card in pile:
                            if card['instance_id'] == iid:
                                if card['entry'] != name:
                                    raise ValueError('MAD_SCIENCE instance identity changed')
                                self.riders[iid] = protocol.tinker_rider(card)

    def frames(self, frames: list[dict], *, battle: bool):
        self.cards.finish(frames, battle=battle)
        for family, data in (('cards', self.cards), ('powers', self.powers)):
            for (entry, branch), seq in data.first.items():
                self._mark(family, entry, 'mechanisms', branch, seq)
        for frame in frames:
            view = frame['observed']
            if battle:
                view = {'state': view}
            player = cov._player(view)
            seq = frame['seq']
            for relic in player.get('relics', ()):
                self._mark('relics', relic['entry'], 'presence', 'held', seq)
            for card in player.get('deck', player.get('master_deck', ())):
                self._mark('cards', card['entry'], 'presence', 'deck', seq)
            for _, name, _ in player.get('piles', {}).get('Hand', ()):
                self._mark('cards', name, 'presence', 'hand', seq)
            for creature in view['state'].get('creatures', {}).values():
                for power in creature.get('powers', ()):
                    self._mark('powers', power['entry'], 'presence', 'visible', seq)


class PartyFacts:
    """Party observations are at decisions, not per-card CombatHistory events."""

    def __init__(self, count: int):
        self.facts = [{} for _ in range(count)]
        self.previous = None

    def observe(self, source: int, step: int, view: dict):
        # Do not compare powers across combat boundaries or count missing players after victory.
        if not step or view['combat'] is None:
            self.previous = None
        if view['combat'] is None:
            return
        creatures = {}
        for seat in view['players']:
            combat = seat['combat']
            creatures[combat['combat_id']] = dict(model=seat['character'], current_hp=seat['hp'], powers=combat['powers'])
        for enemy in view['combat']['enemies']:
            creatures[enemy['combat_id']] = dict(model=enemy['entry'], current_hp=enemy['hp'], powers=enemy['powers'])
        current = {'state': {'creatures': creatures, 'round_number': view['combat']['round']}}
        facts = self.facts[source]
        for owner in creatures.values():
            for power in owner['powers']:
                facts.setdefault(cov._Fact('powers', power['entry'], 'presence', 'party'), step)
        if self.previous is not None:
            for family, entry, branch in cov._effects(self.previous, current):
                for kind in ('native', 'matched', 'party'):
                    facts.setdefault(cov._Fact(family, entry, kind, branch), step)
        self.previous = current

    def plays(self, report: dict):
        for event in report['events']:
            if event['kind'] == 'MASSIVE_SCROLL' and 'resolved' in event:
                branch = 'scroll_pick' if event['picked'] else 'scroll_skip'
                self.facts[event['source']].setdefault(cov._Fact('relics', 'MASSIVE_SCROLL', 'party', branch),
                                                      event['resolved'])
        for entry, card in report['cards'].items():
            for play in card['plays']:
                facts = self.facts[play['source']]
                step = play.get('resumed', play['step'])
                grade = 'upgraded' if play['upgrade'] else 'base'
                for kind in ('native', 'matched'):
                    for branch in ('play', grade):
                        facts.setdefault(cov._Fact('cards', entry, kind, branch), step)
                facts.setdefault(cov._Fact('cards', entry, 'levels_played', str(play['upgrade'])), step)
                if play['teammates']:
                    facts.setdefault(cov._Fact('cards', entry, 'interactions', 'party:teammate_change'), step)


def relic_evidence(row: dict) -> set[str]:
    """No trigger is inferred from a pickup, passive description or initial counter alone."""
    signals = row.get('signals', {})
    kinds = set(signals) & {'flash', 'AfterObtained'}
    if set(signals) & _modifiers():
        kinds.add('modifier')
    if 'state_change' in row.get('matched', {}):
        kinds.add('state_change')
    if row.get('paired'):
        kinds.add('paired')
    if row.get('combat_probe'):
        kinds.add('combat_probe')
    if row.get('native_probe'):
        kinds.add('native_probe')
    if row.get('party'):
        kinds.add('party')
    return kinds


def machines(items: dict) -> dict:
    roster = monster_moves.encounter_monsters()
    machines = monster_moves.declared_machines()
    result = {}
    for name, machine in machines.items():
        item = items.get(name, {})
        seen = {b[5:] for b in item.get('matched', ()) if b.startswith('move:')}
        edges = set(item.get('edges', ()))
        candidates = {f'{a}>{b}' for a, b in machine.candidates()}
        result[name] = dict(roster=name in roster, declared=machine.moves,
                            missing=sorted(machine.moves.keys() - seen), dynamic=sorted(seen - machine.moves.keys()),
                            candidates=len(candidates), missing_edges=sorted(candidates - edges),
                            other_edges=sorted(edges - candidates))
    return result
