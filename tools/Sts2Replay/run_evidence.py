"""Bind a continuous report to original native events and, on admission, a fresh Lean run."""

from __future__ import annotations

from datetime import date
import json
from pathlib import Path
import re
import zlib

if __package__:
    from . import campaign_store, differential, oracle_audit, recording, replay_compare, replay_worker, run_views
else:
    import campaign_store
    import differential
    import oracle_audit
    import recording
    import replay_compare
    import replay_worker
    import run_views


_SOURCES = ('run_decisions.py', 'run_script.py', 'run_policy.py', 'run_views.py', 'run_differential.py',
            'run_evidence.py', 'oracle_audit.py')
_EVENTS = frozenset('''
    run_initialized_new run_started act_entered room_entered room_exited run_decision
    run_ended run_cleanup run_initialized_from_save
    event_began event_vote_changed event_option_chosen map_vote_changed
    rewards_set_began rewards_set_skipped reward_selected reward_resolved card_reward_rerolled
    combat_creatures_changed combat_setup combat_began combat_won combat_ended combat_history_entry
    turn_started turn_ended player_ended_turn player_unended_turn about_to_switch_to_enemy_turn
    player_choice_reserved player_choice_received action_enqueued action_before_execute
    action_just_before_finished action_after_execute action_cancelled action_paused_for_player_choice
    action_resumed_in_queue action_ready_to_resume_after_choice action_resumed_after_choice queued_play_diagnostic
'''.split())


def verifier_identity() -> dict:
    identity = differential.verifier_identity()
    for name in _SOURCES:
        identity['processing_sha256'][name] = campaign_store.digest(Path(__file__).with_name(name))
    return identity


def _require(ok: bool, issue: str) -> None:
    if not ok:
        raise ValueError(issue)


def _equal(left, right, label: str) -> None:
    # Plain Python equality conflates false, 0 and 0.0, even inside nested lists.
    if type(left) is type(right) and not isinstance(left, (dict, list)) and left == right:
        return
    diff = next(replay_compare.differences(left, right), None)
    if diff is not None:
        raise ValueError(f'{label} mismatch: {diff["path"] or "value"}')


def event_selection(action: dict, receipts: list[dict]) -> dict | None:
    """One player choice, or the complete automatic victory dialogue (not a branch)."""
    if action['kind'] == 'confirm_victory':
        # TheArchitect.cs:161–171,330–367. There may be no dialogue before PROCEED.
        _require(receipts, 'missing Architect confirmation')
        for i, row in enumerate(receipts):
            label = 'PROCEED' if i + 1 == len(receipts) else f'THE_ARCHITECT.dialogue.{i}'
            _equal([row['event_id'], row['player_net_id'], row['chosen_option_index'], row['text_key']],
                   ['EVENT.THE_ARCHITECT', '1', 0, label], f'Architect option {i}')
        return None
    _require(action['kind'] == 'choose_event_option' and len(receipts) == 1, 'expected one native event selection')
    row, = receipts
    _equal([row['player_net_id'], row['chosen_option_index']], ['1', action['index']], 'event selection')
    return row


def _historical_identity(identity: dict) -> None:
    # Only for previously admitted, content-addressed reports. Do not open an
    # executable or source path supplied by the archive, or require the old build.
    sources = identity['processing_sha256']
    _require(identity['schema'] == 'sts2.verifier-identity.v1' and isinstance(sources, dict)
             and set(_SOURCES) <= sources.keys() and all(oracle_audit._text(identity[k]) for k in (
                 'executable', 'replay_input_schema', 'step_input_schema', 'differential_schema', 'witness_schema')),
             'incomplete archived verifier identity')
    for digest in (identity['executable_sha256'], identity['protocol_sha256'], identity['differential_sha256'],
                   *sources.values()):
        _require(re.fullmatch('[0-9a-f]{64}', digest), 'invalid archived verifier digest')


def validate_config(config: dict, *, party: bool = False) -> int:
    """Validate a complete reset for the selected protocol; return the seat count."""
    _require(isinstance(config, dict), 'invalid natural run configuration')
    mode = config.get('game_mode')
    if 'ui_unlock_state' in config:
        _require(not party, 'solo profile cannot stand in for party accounts')
        ui = config['ui_unlock_state']
        required = {'number_of_runs', 'wongo_points', 'unlocked_epochs', 'encounters_seen'}
        _require(isinstance(ui, dict) and required <= ui.keys() <= required | {'discovered_acts'}
                 and oracle_audit._nat(ui['number_of_runs']) and oracle_audit._nat(ui['wongo_points']),
                 'invalid account progress')
        for key in ('unlocked_epochs', 'encounters_seen', 'discovered_acts'):
            entries = ui.get(key, [])
            _require(isinstance(entries, list) and all(map(oracle_audit._text, entries))
                     and len(set(entries)) == len(entries), 'invalid profile ' + key)
        if not ui['number_of_runs']:
            _require('discovered_acts' in ui and not any(ui.values()), 'new account already has progress')
    keys = config.keys() - {'ui_unlock_state'}
    if mode == 'Daily':
        seats = config.get('player_count') if party else 1
        expected = {'game_mode', 'daily_date'} | ({'player_count'} if party else set())
        _require(keys == expected and isinstance(config['daily_date'], str)
                 and date.fromisoformat(config['daily_date']).isoformat() == config['daily_date']
                 and (not party or type(seats) is int and 2 <= seats <= 4),
                 'expected Daily date and, for a party, only the player count')
        return seats
    custom = config.get('is_custom', False)
    if party:
        roster = config.get('characters')
        _require(isinstance(roster, list) and 2 <= len(roster) <= 4 and all(map(oracle_audit._text, roster)),
                 'expected 2–4 ordered characters')
        _require(('is_custom' not in config and 'modifiers' not in config)
                 or (custom is True and 'modifiers' in config), 'incomplete custom lobby')
        seats = len(roster)
    else:
        _require(oracle_audit._text(config.get('character')), 'expected a character')
        seats = 1
    required = {'seed', 'characters' if party else 'character', 'ascension', 'game_mode'}
    _require(required <= keys <= required | {'is_custom', 'modifiers'} and type(custom) is bool
             and oracle_audit._text(config['seed'])
             and mode in ('Standard', 'Dread', 'Blitz') and oracle_audit._nat(config['ascension'])
             and config['ascension'] <= (5 if mode == 'Blitz' else 10)
             and (mode != 'Dread' or config['ascension'] == 10), 'invalid natural run configuration')
    if 'modifiers' in config:
        rows = config['modifiers']
        _require(custom and isinstance(rows, list), 'modifiers require a custom run')
        found = set()
        for row in rows:
            _require(isinstance(row, dict) and {'id'} <= row.keys() <= {'id', 'character'}
                     and all(map(oracle_audit._text, row.values()))
                     and ('character' in row) == (row['id'] == 'CHARACTER_CARDS'), 'invalid modifier')
            key = row['id'], row.get('character')
            _require(key not in found, 'duplicate modifier')
            found.add(key)
    return seats


def _modifier_key(row: dict) -> tuple:
    return row['id'], row.get('character', '')


def _header(report: dict, path: Path, *, live: bool, historical: bool) -> None:
    _require(report['schema'] == 'sts2.run-differential.v1' and oracle_audit._text(report['id'])
             and oracle_audit._text(report['policy']) and type(report['policy_seed']) is int
             and re.fullmatch('[0-9a-f]{32}', report['capture_id']), 'invalid report identity')
    _require(report['status'] in ('MATCH', 'DIVERGED', 'TRUNCATED', 'UNSUPPORTED'), 'untrusted report status')
    if not live:
        _require(report['audit']['trusted'] is True and report['audit']['issues'] == [], 'untrusted audit')
    _require(isinstance(report['actions'], list) and isinstance(report['frames'], list)
             and len(report['frames']) == len(report['actions']) + 1, 'incomplete decision prefix')
    config = report['config']
    validate_config(config)
    _require(oracle_audit._text(report['trace_path']) and path.suffix == '.sts2rec'
             and campaign_store.digest(path) == report['trace_sha256'], 'native trace digest mismatch')
    if historical:
        _historical_identity(report['verifier'])
    else:
        _equal(report['verifier'], verifier_identity(), 'current verifier')


def _launch(row: dict, config: dict) -> None:
    player, = row['payload']['players']
    _require(player['player_net_id'] == '1' and oracle_audit._nat(player['number_of_runs'])
             and (player['number_of_runs'] > 0 or 'ui_unlock_state' in config), 'invalid solo launch')
    for key in ('unlocked_epoch_ids', 'encounters_seen'):
        values = player[key]
        _require(isinstance(values, list) and all(map(oracle_audit._text, values))
                 and len(values) == len(set(values)), 'invalid launch unlocks')
    if 'ui_unlock_state' not in config:
        _require('oracle_audit' not in row, 'unrequested UI launch')
        return
    ui = config['ui_unlock_state']
    profile = {'ui_unlock_state': True, 'wongo_points': ui['wongo_points']}
    if 'discovered_acts' in ui:
        profile['discovered_acts'] = sorted(ui['discovered_acts'])
    _equal(row['oracle_audit'], profile, 'UI launch')
    _equal(ui['number_of_runs'], player['number_of_runs'], 'run count')
    _equal(sorted(ui['unlocked_epochs']), sorted(player['unlocked_epoch_ids']), 'unlocked epochs')
    _equal(sorted(ui['encounters_seen']), sorted(player['encounters_seen']), 'seen encounters')


def _site(run: dict) -> tuple:
    # WinRun kills the player after OnEnded. Compare location, not pre/post HP.
    return run['current_act_index'], run['total_floor'], run['current_map_coord'], run['room_stack'][-1]['model_id']


def _terminal(obs: dict, snap: dict, won: bool, action: dict, legal: dict) -> None:
    progress, audit = obs['run_progress'], obs['oracle_audit']
    proof, queue = progress['proof'], snap['action_queues']
    _require(proof['win'] is won and proof['was_abandoned'] is False and proof['save_deleted'] is True
             and proof['combat_stopped'] is True and proof['healthy'] is True and progress['has_run_save'] is False
             and progress['can_reload_room'] is False and progress['is_victory_room'] is won
             and (action['kind'] == 'confirm_victory') == won and progress['hp'] == 0,
             'missing native termination proof')
    _equal(proof['health'], audit['health'], 'terminal health')
    _require(audit['rewards_complete'] is True and audit['pending_operations'] == audit['reward_depth'] == 0
             and obs['pending_choice'] is None and obs['rewards'] == [] and legal['actions'] == []
             and snap['synchronizer_ids']['pending_choices'] == [] and snap['is_combat_in_progress'] is False
             and queue['is_empty'] is True and queue['executor_is_running'] is False
             and queue['currently_running_action'] is None, 'unfinished native operations at terminal')
    _equal(proof['killed_by_encounter'], None if won else obs['encounter'], 'terminal encounter')
    _equal(proof['killed_by_event'], None if won else obs['event_id'], 'terminal event')


def _reward_identity(set_id: int, rewards: list[dict]) -> list:
    _require(oracle_audit._nat(set_id) and any(r['successfully_selected'] is False for r in rewards),
             'no unclaimed room rewards')
    return [set_id, [[r['reward_instance_id'], r['successfully_selected']] for r in rewards]]


class _Trace:
    """The native run spans multiple fights and can interrupt one by loading a real save."""

    def __init__(self, report: dict):
        self.report = report
        self.config = report['config']
        custom = self.config.get('is_custom', False)
        self.modifiers = []
        if custom or self.config['game_mode'] == 'Daily':
            setup = report['frames'][0]['observed']['setup']
            _equal(setup['is_custom'], custom, 'custom mode')
            self.modifiers = setup['modifiers']
        if self.config['game_mode'] == 'Daily':
            self.seed = '_'.join(reversed(self.config['daily_date'].split('-'))) + '_1P'
            self.character = setup['character']
            self.level = setup['ascension']
            _require(len(self.modifiers) == 3, 'incomplete daily roll')
        else:
            self.seed = self.config['seed']
            self.character = self.config['character'].strip().upper()
            self.level = self.config['ascension']
            if custom:
                self.seed = self.seed.strip().upper().replace('O', '0').replace('I', '1')
                expected = self.config.get('modifiers', [])
                _equal(sorted(self.modifiers, key=_modifier_key), sorted(expected, key=_modifier_key), 'custom modifiers')
        self.session = f'headless_{self.character.lower()}_{self.seed}'
        self.pending = None
        self.seq = self.step = self.combat = self.history = self.reloads = 0
        self.act = -1
        self.room_entered = False
        self.expect = 'run_initialized_new'
        self.ended: bool | None = None
        self.end_site = None
        self.inputs: list[dict] = []
        self.reward_page = self.exit_reward = None
        self.play_start = self.timed_end = None
        self.cancelled = self.finishing = None
        self.audit = self._audit()

    def _audit(self) -> oracle_audit.TraceAudit:
        # Reuse the battle auditor's validators, not its one-combat phase machine.
        audit = oracle_audit.TraceAudit(self.config)
        audit.player = '1'
        return audit

    def _metadata(self, meta: dict) -> None:
        self.audit._health(meta)
        _require(oracle_audit._text(meta['oracle_version']) and any(
            entry['target'].endswith('RunManager::OnEnded') and entry['kind'] == 'postfix'
            and entry['category'] == 'Instrumentation' for entry in meta['patch_ledger']['entries']),
            'missing native run observer')
        for field in ('network_attempts', 'off_thread_continuations', 'deferred_calls_dropped',
                      'game_errors_logged', 'unobserved_task_exceptions'):
            _equal(meta[field], 0, field)
        _equal(campaign_store._extract_oracle_identity(meta), self.report['oracle'], 'oracle identity')

    def _lifecycle(self, row: dict, kind: str, run: dict, player: dict) -> None:
        if self.expect:
            _require(kind == self.expect, f'expected {self.expect}')
        if kind == 'run_initialized_new':
            _require(self.seq == 1 and run['total_floor'] == 0 and run['current_act_index'] == 0
                     and run['visited_map_coords'] == [] and run['room_stack'] == [], 'invalid new run')
            self._metadata(row['version_metadata'])
            self.expect = 'run_started'
        elif kind == 'run_cleanup':
            _require(row['payload']['interrupted'] is True and self.ended is None and self.step > 0
                     and self.report['actions'][self.step - 1]['kind'] == 'reload_room'
                     and self.report['frames'][self.step - 1]['seq'] == self.seq - 1, 'unexpected native cleanup')
            self.expect = 'run_initialized_from_save'
        elif kind == 'run_initialized_from_save':
            _require(self.expect == kind, 'unpaired save load')
            self.reloads += 1
            _equal(row['payload']['reloads'], self.reloads, 'native reload count')
            self.history = 0
            self.audit = self._audit()
            self.expect = 'run_started'
        elif kind == 'run_started':
            _require(self.expect == kind, 'duplicate launch')
            _launch(row, self.config)
            self.expect = None
        elif kind == 'room_entered':
            self.room_entered = True
        elif kind == 'act_entered':
            self.act += 1
            _equal(run['current_act_index'], self.act, 'act order')
        elif kind == 'run_ended':
            won = row['payload']['is_victory']
            _require(self.ended is None and type(won) is bool and oracle_audit._nat(player['current_hp'])
                     and (player['current_hp'] > 0) == won and self.step == len(self.report['actions']),
                     'invalid native run_ended')
            self.ended = won
            self.end_site = _site(run)

    def _battle(self, row: dict, kind: str, snap: dict, player: dict) -> None:
        audit = self.audit
        sync = snap['synchronizer_ids']
        if kind == 'combat_setup':
            _require(not audit.setup and self.ended is None and row['oracle_audit']['mode'] == 'natural_run'
                     and row['oracle_audit'].keys() == {'mode', 'version', 'automatic_choices', 'rewards_complete'}
                     and oracle_audit._rng(row['payload']['encounter_rng']), 'invalid combat setup')
            self.combat += 1
            self.history = audit.card_cursor = 0
            audit.card_instances.clear()
            audit.card_indexes.clear()
            audit.setup, audit.won = True, False
            audit.encounter = row['payload']['encounter_id']
        elif kind == 'combat_began':
            _require(audit.setup and not audit.began, 'combat start out of order')
            audit.began = True
        elif kind == 'combat_history_entry':
            self.history += 1
            payload = row['payload']
            _require(audit.setup, 'history outside combat')
            _equal(payload['combat_index'], self.combat, 'history combat')
            _equal(payload['combat_step_idx'], self.history, 'history cursor')
            _equal(payload['history_entry']['history_index'], self.history - 1, 'history index')
        elif kind == 'combat_won':
            _require(audit.began and not audit.won, 'combat victory out of order')
            audit.won = True
        elif kind == 'combat_ended':
            _require(audit.began and (audit.won or self.ended is False), 'combat end out of order')
            audit.setup = audit.began = False
        elif kind in ('player_choice_reserved', 'player_choice_received'):
            audit._choice(row, sync)
        if kind in ('combat_setup', 'combat_ended'):
            audit._boundary(row, sync, kind == 'combat_setup')
        if kind in ('combat_setup', 'combat_began', 'combat_won', 'combat_ended') or (
                kind == 'run_decision' and audit.began):
            audit._combat(snap, kind, player)

    def _queue_diagnostic(self, row: dict) -> None:
        """Only the TestMode diagnostic between cancellation and completion lacks a snapshot."""
        action = self.cancelled
        _require(self.audit.began and action and action['action_class'] == 'PlayCardAction'
                 and action['state'] == 'Canceled' and 'state_snapshot' not in row
                 and any(a.get('action_id') == action['action_id'] and a.get('input_kind') == 'play_card'
                         for a in self.inputs), 'unexpected queue diagnostic')
        _equal(row['active_action_id'], action['action_id'], 'cancelled action')
        _equal(row['active_action_class'], action['action_class'], 'cancelled action class')
        _equal(row['combat_index'], self.combat, 'cancelled combat')
        _equal(row['combat_step_idx'], self.history, 'cancelled step')
        _equal(row['payload'], {
            'action_id': action['action_id'],
            'message': f"GameAction {action['summary']} finished execution, but was in state Canceled! "
                       'The task probably kept executing in a paused state without properly resuming.'
        }, 'cancelled play diagnostic')
        self.finishing = action
        self.cancelled = None

    def observe(self, row: dict) -> None:
        self.seq += 1
        kind = row['event_kind']
        _require(row['schema'] == 'sts2_ideal.recorder.v2' and row['session_id'] == self.session
                 and kind in _EVENTS and ('version_metadata' in row) == (self.seq == 1),
                 'invalid envelope identity')
        _equal(row['seq'], self.seq, 'event sequence')
        if self.finishing is not None:
            _require(kind == 'action_after_execute', 'missing completion after cancelled play')
            finished = row['payload']['action']
            for field in ('instance_id', 'action_id', 'action_class', 'owner_id'):
                _equal(finished[field], self.finishing[field], 'cancelled play identity')
            _equal(finished['state'], 'Finished', 'cancelled play completion')
            self.finishing = None
        if kind == 'queued_play_diagnostic':
            self._queue_diagnostic(row)
            return
        self.cancelled = row['payload']['action'] if kind == 'action_cancelled' else None
        snap = row['state_snapshot']
        run = snap['run_state']
        player, = run['players']
        _require(snap['is_run_in_progress'] is True and player['net_id'] == '1'
                 and player['character_id'] == 'CHARACTER.' + self.character
                 and run['run_rng_set']['string_seed'] == self.seed
                 and run['game_mode'] == self.config['game_mode'], 'run identity')
        _equal(run['ascension_level'], self.level, 'ascension')
        if run['run_state_mode'] == 'full':
            _equal(run['is_custom_game'], self.config.get('is_custom', False), 'run mode')
            _equal(run['modifiers'], ['MODIFIER.' + m['id'] for m in self.modifiers], 'run modifiers')
        else:
            _require(run['run_state_mode'] == 'combat_dynamic' and self.audit.setup and kind not in (
                'run_decision', 'combat_ended', 'run_cleanup', 'run_ended'), 'missing full snapshot')
        self._lifecycle(row, kind, run, player)
        self._battle(row, kind, snap, player)
        _require(not self.audit.issues, ', '.join(self.audit.issues))
        _equal(row['combat_index'], self.combat, 'combat counter')
        _equal(row['combat_step_idx'], self.history, 'combat step')
        if kind == 'action_before_execute' and row['payload']['action']['action_class'] == 'PlayCardAction':
            self.play_start = (row['payload']['action']['action_id'], self.history)
        if kind == 'action_enqueued' and 'input_kind' in row['payload']['action']:
            item = row['payload']['action']
            self.inputs.append(item)
            if item['input_kind'] == 'end_turn' and self.play_start and row['active_action_id'] == self.play_start[0]:
                self.timed_end = (self.play_start[0], self.history - self.play_start[1])
        elif kind in ('map_vote_changed', 'event_option_chosen', 'player_choice_received', 'run_cleanup'):
            self.inputs.append({'kind': kind, 'payload': row['payload'], 'audit': row.get('oracle_audit')})
        elif self.exit_reward is not None and kind in ('rewards_set_skipped', 'room_exited'):
            self.inputs.append({'kind': kind, 'payload': row.get('payload')})

    def _command(self, action: dict) -> None:
        kind = action['kind']
        if kind in ('play_card', 'play_cards', 'use_potion', 'discard_potion', 'end_turn', 'undo_end_turn'):
            plays = action['plays'] if kind == 'play_cards' else [action]
            if 'end_turn_after' in action:
                ids = [item['action_id'] for item in self.inputs if item.get('input_kind') == 'play_card']
                _require(kind == 'play_cards' and ids and self.timed_end is not None, 'missing timed end turn')
                _equal(list(self.timed_end), [ids[-1], action['end_turn_after']], 'end turn timing')
                plays = [*plays, {'kind': 'end_turn'}]
            self.play_start = self.timed_end = None
            queued = (item for item in self.inputs if 'input_kind' in item)
            for item, command in zip(queued, plays, strict=True):
                _require(item['input_kind'] == command['kind'] and item['owner_id'] == '1', 'wrong native action')
                if command['kind'] == 'play_card':
                    _equal(item['combat_card_index'], command['combat_card_index'], 'queued card')
                    _equal(item['card_model_id'], 'CARD.' + command['entry'], 'queued card model')
                if 'slot' in command:
                    _equal(item['potion_index'], command['slot'], 'queued potion')
                if command['kind'] in ('play_card', 'use_potion'):
                    _equal(item['target_id'], command.get('target_id'), 'queued target')
        elif kind in ('select_map_node', 'choose_event_option', 'answer_choice', 'reload_room', 'confirm_victory'):
            expected = {'select_map_node': 'map_vote_changed', 'choose_event_option': 'event_option_chosen',
                        'answer_choice': 'player_choice_received', 'reload_room': 'run_cleanup',
                        'confirm_victory': 'event_option_chosen'}[kind]
            _require(self.inputs and self.inputs[0].get('kind') == expected, f'missing native {expected}')
            event = self.inputs[0]
            payload = event['payload']
            if kind in ('select_map_node', 'answer_choice'):
                _require(payload['player_net_id'] == '1', 'wrong command owner')
            if kind == 'select_map_node':
                coord = payload['new_vote']['coord']
                _equal([coord['col'], coord['row']], [action['col'], action['row']], 'map vote')
            elif kind in ('choose_event_option', 'confirm_victory'):
                event_selection(action, [item['payload'] for item in self.inputs if item.get('kind') == expected])
            elif kind == 'answer_choice':
                _require(self.pending is not None, 'answer without a pending choice')
                _equal(payload['choice_id'], action['choice_id'], 'choice reply')
                evidence = event['audit']
                if self.pending['source'] in ('CardReward', 'FromChooseABundleScreen'):
                    _equal([evidence[k] for k in ('source', 'min', 'max', 'options')],
                           [self.pending['source'], self.pending['min_select'], self.pending['max_select'],
                            len(self.pending['options'])], 'offer bounds')
                _equal(evidence['selected'], action['option_indices'], 'choice selection')
        if self.exit_reward is not None:
            self._check_departure(kind)
        self.inputs.clear()

    def _check_departure(self, kind: str) -> None:
        # _command already required a map vote as the first input for map travel.
        events = [e for e in self.inputs if e.get('kind') in ('room_exited', 'rewards_set_skipped')]
        if kind in ('discard_potion', 'reload_room'):
            _require(not events, 'premature reward skip')
            if kind == 'reload_room':
                self.exit_reward = None
            return
        _require(kind in ('select_map_node', 'advance_act')
                 and [e['kind'] for e in events[:2]] == ['rewards_set_skipped', 'room_exited']
                 and all(e['kind'] == 'room_exited' for e in events[2:]), 'missing or misordered room reward skip')
        payload = events[0]['payload']
        _require(payload['player_net_id'] == '1' and payload['disallow_skipping'] is False, 'illegal room reward skip')
        _equal(_reward_identity(payload['set_id'], payload['rewards']), self.exit_reward, 'skipped reward set')
        self.exit_reward = None

    def _rewards(self, obs: dict, legal: dict, action: dict | None) -> None:
        audit, pending = obs['oracle_audit'], obs['pending_choice']
        depth, offers = audit['reward_depth'], obs['rewards']
        _require(oracle_audit._nat(depth) and oracle_audit._nat(audit['pending_operations'])
                 and (depth > 0) == (obs['reward_set_id'] is not None)
                 and type(audit['rewards_complete']) is bool and isinstance(offers, list),
                 'invalid reward or pending operation counters')
        if 'room_exit_reward_id' in audit:
            # A hidden combat offer is not an arbitrary incomplete operation.
            # Bind it to the previous visible set, then to the actual skip on exit.
            if self.exit_reward is None:
                _require(action is not None and action['kind'] == 'proceed_rewards' and self.reward_page is not None,
                         'missing visible combat reward set')
                self.exit_reward = self.reward_page
            _equal(audit['room_exit_reward_id'], self.exit_reward[0], 'room exit reward id')
            kinds = {a['kind'] for a in legal['actions']}
            _require(not depth and not offers and not audit['rewards_complete'] and not audit['pending_operations']
                     and pending is None and obs['room_type'] == 'CombatRoom' and not obs['in_combat']
                     and (kinds == {'advance_act'} or kinds - {'discard_potion'} == {'select_map_node'}),
                     'invalid room exit reward boundary')
        else:
            _require(self.exit_reward is None, 'lost pending room reward')
            if not depth:
                _require(audit['rewards_complete'] and not offers
                         and (pending is not None or obs.get('crystal_sphere') is not None or not audit['pending_operations']),
                         'unresolved native operation')
        self.reward_page = None
        if depth == 1 and obs['room_type'] == 'CombatRoom' and not audit['rewards_complete']:
            self.reward_page = _reward_identity(obs['reward_set_id'], offers)

    def decision(self, row: dict) -> tuple[dict, dict]:
        payload, snap = row['payload'], row['state_snapshot']
        obs, legal = payload['observation'], payload['legal_actions']
        audit, progress = row['oracle_audit'], obs['run_progress']
        run = snap['run_state']
        player, = run['players']
        if not self.step:
            _equal(payload['config'], dict(self.config, mode='natural_run', continuous=True), 'reset config')
            _require(payload['action'] is None and self.act == 0 and self.room_entered, 'missing natural reset')
        else:
            _require('config' not in payload, 'unexpected reset')
            _equal(payload['action'], self.report['actions'][self.step - 1], 'submitted command')
            self._command(payload['action'])
        _require('state_snapshot' not in obs and obs['continuous'] is True and obs['state_origin'] == 'natural'
                 and obs['session_id'] == self.session and obs['capture_id'] == self.report['capture_id'],
                 'decision capture identity')
        _equal(obs['recorded_events'], self.seq, 'decision sequence')
        _equal(obs['combat_index'], self.combat, 'decision combat')
        _equal(obs['oracle_audit'], audit, 'native decision audit')
        issues = oracle_audit.terminal_health_issues(audit)
        _require(not issues and audit['mode'] == 'natural_run', 'unhealthy decision: ' + ', '.join(issues))
        pending = obs['pending_choice']
        self.pending = pending
        _equal(audit['pending_choice_id'], pending['choice_id'] if pending is not None else None, 'pending selection')
        if pending is not None:
            _require(('1', pending['choice_id']) in self.audit.pending, 'unreserved selection')
            _equal(legal['actions'], [{'kind': 'answer_choice', 'choice': pending}], 'choice domain')
            if pending['source'] == 'CardReward':
                _require({'id': 'DRAFT'} in self.modifiers and not pending['cancelable']
                         and pending['min_select'] == pending['max_select'] == 1, 'missing mandatory draft pick')
            if pending['source'] == 'FromChooseABundleScreen':
                _require(pending['cancelable'] is False and pending['min_select'] == pending['max_select'] == 1,
                         'missing mandatory bundle pick')
        self._rewards(obs, legal, payload['action'])
        choices = snap['synchronizer_ids']['choice_ids']
        if choices or self.audit.reserved:
            _equal(choices, [len(self.audit.reserved)], 'choice cursor')
        _require(all(oracle_audit._rng(run['run_rng_set']['rngs'][k]) for k in oracle_audit._RUN_RNG)
                 and all(oracle_audit._rng(player['player_rng_set'][k]) for k in oracle_audit._PLAYER_RNG),
                 'incomplete run RNG state')
        _require(obs['in_combat'] is (snap['is_combat_in_progress'] and not snap['is_combat_ending'])
                 and obs['combat_ended'] is (self.combat > 0 and not self.audit.setup)
                 and (not obs['in_combat'] or self.audit.began), 'combat lifecycle')
        for key, expected in (('act', self.act), ('floor', run['total_floor']), ('act_floor', run['act_floor']),
                              ('current', run['current_map_coord']), ('act_id', run['act_id'].split('.', 1)[1]),
                              ('game_mode', run['game_mode']), ('ascension', run['ascension_level']),
                              ('hp', player['current_hp']), ('reloads', self.reloads)):
            _equal(progress[key], expected, 'run progress ' + key)
        for key, expected in (('seed', self.seed), ('character', self.character),
                              ('is_custom', self.config.get('is_custom', False)),
                              ('modifiers', self.modifiers), ('daily_date', self.config.get('daily_date'))):
            _equal(progress[key], expected, 'run setup ' + key)
        _equal(run['current_act_index'], self.act, 'current act')
        # RunState.CurrentRoom is _currentRooms.LastOrDefault (RunState.cs:178).
        room = run['room_stack'][-1]
        _equal([room['room_class'], room['room_type']], [obs['room_type'], obs['room_kind']], 'current room')
        model = room['model_id']
        _equal(progress['room_id'], model.split('.', 1)[1] if model else None, 'room model')
        finished = self.ended is not None
        _require(obs['run_ended'] is finished and progress['has_run_ended'] is finished
                 and progress['is_game_over'] is finished, 'run_ended callback mismatch')
        if finished:
            _require(not self.audit.setup and not self.audit.pending, 'incomplete native cleanup')
            _require(self.end_site == _site(run), 'run moved after OnEnded')
            if obs['room_type'] == 'CombatRoom':
                _require(self.combat > 0 and not self.audit.won and model == 'ENCOUNTER.' + obs['encounter'],
                         'missing losing battle')
            elif obs['room_type'] == 'EventRoom':
                _require(model == 'EVENT.' + obs['event_id'], 'terminal event identity')
            _equal(progress['terminal'], 'victory' if self.ended else 'defeat', 'run outcome')
            _terminal(obs, snap, self.ended, payload['action'], legal)
        else:
            _require(progress['proof'] is None and progress['terminal'] is None, 'premature terminal claim')
        self.step += 1
        obs['state_snapshot'] = snap
        return obs, legal


def _frames(trace: _Trace, path: Path, *, sealed_inputs: bool) -> None:
    report = trace.report
    frames = report['frames']
    previous = first = None
    for line in recording.recording_lines(path):
        _require(line.endswith(b'\n'), 'unterminated native record')
        row = json.loads(line)
        step = trace.step
        _require(step < len(frames), 'unreported native events')
        trace.observe(row)
        if row['event_kind'] != 'run_decision':
            continue
        obs, legal = trace.decision(row)
        frame = frames[step]
        if sealed_inputs:
            # The old verifier owned the state projection. Only its immutable
            # input boundary can be reconstructed across a projection change.
            view = frame['observed']
            for key, value in run_views.boundary(obs, legal).items():
                _equal(view[key], value, f'decision {step} boundary {key}')
        else:
            view = run_views.observed(obs, legal)
            _equal(frame['observed'], view, f'decision {step} observed')
        action = row['payload']['action']
        if step:
            run_views.check_action(previous, action)
        previous = view
        predicted = frame['predicted']
        if predicted is None:
            _require(report['status'] == 'UNSUPPORTED', 'missing Lean prediction')
            delta = []
        else:
            _require(isinstance(predicted, dict), 'invalid prediction')
            delta = list(replay_compare.differences(view, predicted))
        _require(frame.keys() == {'step', 'seq', 'action', 'observed', 'predicted', 'differences'}, 'invalid frame')
        for key, value in (('step', step), ('seq', trace.seq), ('action', action),
                           ('differences', delta)):
            _equal(frame[key], value, f'decision {step} {key}')
        first = run_views.first(step, delta)
        if first is not None or predicted is None or trace.ended is not None:
            _require(step + 1 == len(frames), 'decisions after first failure or terminal')
    _require(trace.step == len(frames), 'missing native decisions')
    _equal(report['first_divergence'], first, 'first divergence')
    _equal(report['outcome'], previous['terminal'], 'reported outcome')
    if first is not None:
        expected = 'DIVERGED'
    elif frames[-1]['predicted'] is None or report['status'] == 'UNSUPPORTED':
        # A script may also fail *between* calls, including past a terminal decision.
        _require(trace.ended is None or frames[-1]['predicted'] is None or report['policy'] == 'scripted',
                 'unexpected terminal policy failure')
        expected = 'UNSUPPORTED'
    else:
        expected = 'MATCH' if trace.ended is not None else 'TRUNCATED'
    _equal(report['status'], expected, 'verdict')
    _require(oracle_audit._text(report['error']) if expected == 'UNSUPPORTED' else report['error'] is None,
             'invalid verdict error')


def check_fight(run, actions: list[dict]) -> dict:
    """Only the real solo driver may certify a nonempty, complete winning line."""
    _require(isinstance(actions, list) and bool(actions), 'empty battle certificate')
    answer = run({'mode': 'decision', 'op': 'check', 'actions': actions})
    if 'error' in answer:
        raise ValueError(answer['error'])
    _require(answer['status'] == 'verified' and answer['outcome'] == 'victory'
             and answer['steps'] == len(actions), 'invalid battle certificate')
    return answer


def _fight_roots(report: dict) -> dict[int, dict]:
    if report['policy'] != 'search':
        _require('search' not in report, 'unbound search claims')
        return {}
    search = report['search']
    _require(search['outside_combat'] == search['on_incomplete'] == 'survival', 'invalid search policy')
    limits = search['limits']
    _require(all(oracle_audit._nat(limits[k]) for k in ('max_depth', 'max_nodes')), 'invalid search limits')
    roots = {}
    previous = -1
    for fight in search['fights']:
        step = fight['step']
        _require(oracle_audit._nat(step) and step < len(report['frames']) and step not in roots, 'invalid search root')
        frame = report['frames'][step]
        view = frame['observed']
        _require(view['phase'] == 'combat' and previous < fight['index'] == view['combat_index']
                 and frame['predicted'] is not None and not frame['differences'], 'unmatched combat root')
        previous = fight['index']
        _require(oracle_audit._nat(fight['stats']['nodes']) and fight['stats']['nodes'] <= limits['max_nodes']
                 and oracle_audit._nat(fight['stats']['deepest']) and fight['stats']['deepest'] <= limits['max_depth'],
                 'search exceeded budget')
        if fight['status'] == 'won':
            xs = fight['actions']
            _require(isinstance(xs, list) and 0 < len(xs) <= limits['max_depth'], 'invalid witness length')
            prefix = report['actions'][step:step + len(xs)]
            _equal(prefix, xs[:len(prefix)], 'played witness prefix')
            if report['status'] == 'MATCH':
                _require(len(prefix) == len(xs), 'truncated witness in a complete run')
        else:
            _require(fight['status'] == 'incomplete' and 'actions' not in fight and 'certificate' not in fight
                     and fight['reason'] in ('node_limit', 'depth_limit', 'execution_error', 'no_decisions', 'exhausted'),
                     'invalid incomplete search result')
        roots[step] = fight
    return roots

def _reexecute(report: dict, roots: dict[int, dict]) -> None:
    with replay_worker.driver() as run:
        for step, frame in enumerate(report['frames']):
            try:
                predicted = run_views.predict(run, None if step else report['config'], frame['action'])
            except ValueError as exc:
                if frame['predicted'] is None and str(exc) == report['error']:
                    return
                raise
            _equal(frame['predicted'], predicted, f'Lean prediction at step {step}')
            if step in roots and roots[step]['status'] == 'won':
                fight = roots[step]
                _equal(fight['certificate'], check_fight(run, fight['actions']), f'battle certificate at step {step}')


def projection_changed(previous: dict, current: dict) -> bool:
    if previous == current:
        return False
    source = previous['processing_sha256']
    local = current.get('processing_sha256', {})
    return (current.get('protocol_sha256') != previous['protocol_sha256'] or
            any(not local.get(key) or source.get(key) != local[key]
                for key in ('run_views.py', 'run_projection.py', 'protocol_projection.py')))


def reproject(path: Path):
    """Stream current views from an already inspected, content-addressed native trace."""
    for line in recording.recording_lines(path):
        row = json.loads(line)
        if row['event_kind'] == 'run_decision':
            payload = row['payload']
            obs = payload['observation']
            obs['state_snapshot'] = row['state_snapshot']
            yield run_views.observed(obs, payload['legal_actions'])


def _check(report: dict, path: Path, *, live: bool, historical: bool,
           archive_verifier: dict | None = None) -> list[str]:
    trace = None
    try:
        _header(report, path, live=live, historical=historical)
        trace = _Trace(report)
        sealed_inputs = archive_verifier is not None and projection_changed(report['verifier'], archive_verifier)
        _frames(trace, path, sealed_inputs=sealed_inputs)
        roots = _fight_roots(report)
        if not (live or historical):
            _reexecute(report, roots)
    except (KeyError, IndexError, TypeError, AttributeError, ValueError, OverflowError, RuntimeError,
            OSError, EOFError, zlib.error, StopIteration) as exc:
        where = f'seq {trace.seq}' if trace else 'report'
        return [f'{where}: {type(exc).__name__}: {exc}']
    return []


def inspect_archive(report: dict, trace_path: Path, current: dict | None) -> list[str]:
    """Only for digest-checked archive objects. Never admits a run or supplies coverage.

    After a projection change, validate the commands against the original native
    events and legal domains. Old results remain stale until both engines rerun.
    """
    return _check(report, trace_path, live=False, historical=True, archive_verifier=current or {})


def audit_live(report: dict, trace_path: Path) -> list[str]:
    """Check a just-recorded prefix before attaching its audit; Lean already ran inline."""
    return _check(report, trace_path, live=True, historical=False)


def validate(report: dict, trace_path: Path, *, historical: bool = False) -> list[str]:
    """Re-admit against the current verifier, or inspect an already trusted immutable archive."""
    return _check(report, trace_path, live=False, historical=historical)
