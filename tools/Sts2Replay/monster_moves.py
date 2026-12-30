"""Native monster declarations and per-combat execution evidence, kept separate.

Feed MoveLedger every combat_history_entry payload from one combat, not snapshots
or a filtered stream. Consume its output only after the enclosing trace passes
native evidence checks. This module never infers a move from an intent.
"""

from __future__ import annotations

import re
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

if __package__:
    from . import scenario_spec
else:
    import scenario_spec


def encounter_monsters(root: Path = scenario_spec.ROOT) -> set[str]:
    """Possible monsters of the four act rosters, including summons, not just starters."""
    catalog = scenario_spec.load_catalog(root)
    return {m for enc in catalog['encounters'].values() for m in enc['monsters']}


@dataclass(frozen=True)
class Machine:
    source: str
    moves: dict[str, int]  # MoveState ID -> declaration line
    follow_up: dict[str, str]
    branches: dict[str, list[tuple[str, str]]]  # node -> (target, raw condition or random args)

    def candidates(self) -> set[tuple[str, str]]:
        """Structural follow-ups only. Do not assert predicate truth or RNG eligibility."""
        def destinations(state: str) -> set[str]:
            if state in self.moves:
                return {state}
            return {move for target, _ in self.branches[state] for move in destinations(target)}

        return {(move, dest) for move, state in self.follow_up.items() for dest in destinations(state)}


def _machine(source: str, text: str) -> Machine:
    """Read the v0.115.0 decompiler's constructor and assignment forms in order."""
    start = text.index(' GenerateMoveStateMachine()')
    body = text[start:text.index('\n\t}', start)]
    names: dict[str, str] = {}
    moves: dict[str, int] = {}
    follow = {}
    branches = defaultdict(list)
    for number, line in enumerate(body.splitlines(), text.count('\n', 0, start) + 1):
        init = re.match(r'\s*(?:\w+ )?(\w+) = .*new (Move|ConditionalBranch|RandomBranch)State\("(\w+)"', line)
        if init:
            variable, kind, name = init.groups()
            names[variable] = name
            if kind == 'Move':
                moves[name] = number
            # Chained assignments inside a cast, e.g. TwoTailedRat.cs:124.
            for origin in re.findall(r'(\w+)\.FollowUpState = ', line):
                follow[origin] = variable
        elif link := re.search(r'(\w+)\.FollowUpState = (\w+);', line):
            # Later writes override chained defaults (Inklet.cs).
            follow[link[1]] = link[2]
        elif branch := re.search(r'(\w+)\.Add(?:State|Branch)\((\w+), (.*)\);', line):
            branches[names[branch[1]]].append((names[branch[2]], branch[3]))
        elif any(token in line for token in ('.FollowUpState', '.AddBranch(', '.AddState(')):
            raise ValueError(f'{source}:{number}: unsupported transition')
    if not moves or len(moves) != body.count('new MoveState('):
        raise ValueError(f'{source}: missing, duplicate or nonliteral MoveState declaration')
    return Machine(source, moves, {names[k]: names[v] for k, v in follow.items()}, dict(branches))


def declared_machines(root: Path = scenario_spec.ROOT) -> dict[str, Machine]:
    """Read native machines, including inherited definitions and branch arguments."""
    result = {}
    for monster, definition in scenario_spec.load_catalog(root)['monsters'].items():
        path = root / definition['source']
        # The three Decimillipede segments and MysteriousKnight inherit the
        # implementation from their direct base in the same namespace.
        if not scenario_spec.overrides(definition, 'GenerateMoveStateMachine'):
            path = path.with_name(definition['directBase'] + '.cs')
        result[monster] = _machine(str(path.relative_to(root)), path.read_text(encoding='utf-8'))
    return result


def declared_moves(root: Path = scenario_spec.ROOT) -> dict[str, set[str]]:
    """Declaration inventory, not a reachability claim. Creature.StunInternal and
    IllusionPower.AfterDeath inject states outside these machines."""
    return {monster: set(machine.moves) for monster, machine in declared_machines(root).items()}


@dataclass(frozen=True, slots=True)
class Performed:
    history_index: int
    round_number: int
    monster_combat_id: int
    monster: str
    move: str
    previous: str | None


class MoveLedger:
    """Ordered performances plus distinct moves and consecutive same-entity edges."""

    def __init__(self) -> None:
        self.performed: list[Performed] = []
        self.moves: set[tuple[str, str]] = set()
        self.edges: set[tuple[str, str, str]] = set()
        self._last: dict[int, Performed] = {}
        self._index = 0
        self._combat: int | None = None

    def observe(self, payload: dict) -> None:
        entry = payload.get('history_entry')
        combat = payload.get('combat_index')
        step = payload.get('combat_step_idx')
        if (not isinstance(entry, dict) or type(combat) is not int or combat < 1
                or self._combat not in (None, combat) or type(step) is not int or step != self._index + 1
                or type(entry.get('history_index')) is not int or entry['history_index'] != self._index
                or not isinstance(entry.get('entry_type'), str) or not entry['entry_type']):
            raise ValueError(f'invalid or discontinuous combat history at index {self._index}')
        if entry['entry_type'] == 'MonsterPerformedMoveEntry':
            self._record(entry)
        self._combat = combat
        self._index += 1

    def _record(self, entry: dict) -> None:
        # MonsterModel.PerformMove records the local move after its effects, even
        # when a hook has already changed NextMove (MonsterModel.cs:448-456).
        actor = entry.get('actor')
        cid = entry.get('monster_combat_id')
        model = entry.get('monster_id')
        move = entry.get('move')
        turn = entry.get('round_number')
        if (type(cid) is not int or cid < 0 or type(turn) is not int or turn < 1
                or not isinstance(model, str) or not re.fullmatch(r'MONSTER\.[A-Z0-9_]+', model)
                or not isinstance(actor, dict) or type(actor.get('combat_id')) is not int
                or actor['combat_id'] != cid or actor.get('model_id') != model
                or actor.get('side') != 'Enemy' or actor.get('is_player') is not False
                or not isinstance(move, dict) or move.get('is_move') is not True
                or not isinstance(move.get('id'), str) or not move['id'].strip()):
            raise ValueError(f'invalid monster performance at index {self._index}')
        monster, name = model.removeprefix('MONSTER.'), move['id']
        prior = self._last.get(cid)
        if prior and (prior.monster != monster or prior.round_number > turn):
            raise ValueError(f'inconsistent monster history for combat ID {cid} at index {self._index}')
        event = Performed(self._index, turn, cid, monster, name, prior.move if prior else None)
        self._last[cid] = event
        self.performed.append(event)
        self.moves.add((monster, name))
        if prior:
            self.edges.add((monster, prior.move, name))
