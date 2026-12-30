"""Offline corruption checks for continuous native evidence, without starting either engine."""

from copy import deepcopy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from tools.Sts2Replay import campaign_store, recording, run_campaign, run_evidence, run_views
from tools.Sts2Replay.test_oracle_audit import _trace


def _events() -> list[dict]:
    # Reuse the native RNG, ledger and health fixtures. The continuous stream
    # starts before Launch; a stopped decision is *not* a completed game.
    battle = _trace(natural=True)
    meta = battle[0]['version_metadata']
    meta.update(oracle_version='test', game_errors_logged=0, unobserved_task_exceptions=0)
    ledger = meta['patch_ledger']
    observer = 'observer-OnEnded-1-RecordRunEnded'
    meta['applied_harmony_patches'].append(observer)
    ledger['entries'].append(dict(id=observer, target='RunManager::OnEnded', kind='postfix', category='Instrumentation'))
    ledger['total'] += 1
    ledger['by_category']['Instrumentation'] += 1
    ledger['hash'] = hashlib.sha256(''.join('{id}|{target}|{kind}|{category}\n'.format(**e)
                                            for e in ledger['entries']).encode()).hexdigest()
    snapshot = battle[0]['state_snapshot']
    snapshot.update(is_run_in_progress=True, is_combat_ending=False, is_combat_starting=False,
                    action_queues=dict(is_empty=True, executor_is_running=False, currently_running_action=None))
    run = snapshot['run_state']
    run.update(run_state_mode='full', current_act_index=0, total_floor=0, act_floor=0, current_map_coord=None,
               visited_map_coords=[], room_stack=[], room_cursors={}, current_map_point_type=None,
               modifiers=[], is_custom_game=False)
    run['run_rng_set']['seed_u64'] = '100'
    player, = run['players']
    player.update(relics=[], master_deck=[], player_odds_set={'card_rarity_odds': {'f32_bits': 0},
                                                             'potion_reward_odds': {'f32_bits': 0}})
    session = battle[0]['session_id']
    rows = []

    def emit(kind, **extra):
        rows.append(dict(schema='sts2_ideal.recorder.v2', session_id=session, seq=len(rows) + 1,
                         combat_index=0, combat_step_idx=0, event_kind=kind, state_snapshot=deepcopy(snapshot), **extra))

    emit('run_initialized_new', version_metadata=meta)
    emit('run_started', payload={'players': [dict(player_net_id='1', unlocked_epoch_ids=['NEOW_EPOCH'],
                                                  encounters_seen=[], number_of_runs=10)]})
    coord = {'row': 0, 'col': 3}
    run.update(total_floor=1, act_floor=1, visited_map_coords=[coord], current_map_coord=coord,
               current_map_point_type='Ancient', room_stack=[dict(room_class='EventRoom', room_type='Event',
                                                                  model_id='EVENT.NEOW')])
    emit('event_began', payload={'event_id': 'EVENT.NEOW'})
    emit('room_entered')
    emit('act_entered')
    config = dict(mode='natural_run', continuous=True, seed='AUDIT', character='IRONCLAD', game_mode='Standard', ascension=0)
    audit = dict(version=2, mode='natural_run', health=battle[-1]['oracle_audit']['health'], healthy=True,
                 reward_depth=0, rewards_complete=True, pending_choice_id=None, pending_operations=0)
    progress = dict(game_mode='Standard', ascension=0, act=0, act_id='OVERGROWTH', floor=1, act_floor=1,
                    seed='AUDIT', character='IRONCLAD', is_custom=False, modifiers=[], daily_date=None,
                    current=coord, dominion=None, hp=player['current_hp'], reloads=0, room_id='NEOW',
                    has_run_ended=False, is_game_over=False, terminal=None, proof=None, is_victory_room=False,
                    has_run_save=True, can_reload_room=True)
    obs = dict(continuous=True, session_id=session, capture_id='a' * 32, state_origin='natural', combat_index=0,
               recorded_events=len(rows) + 1, run_progress=progress, oracle_audit=audit, pending_choice=None,
               in_combat=False, combat_ended=False, reward_set_id=None, rewards=[], room_view=None,
               run_ended=False, event_id='NEOW', ancient_offers=['SCROLL_BOXES'], encounter=None,
               room_type='EventRoom', room_kind='Event')
    choose = dict(kind='choose_event_option', index=0)
    emit('run_decision', oracle_audit=audit, payload=dict(action=None, config=config, observation=deepcopy(obs),
                                                         legal_actions={'actions': [choose]}))
    emit('event_option_chosen', payload=dict(chosen_option_index=0, event_id='EVENT.NEOW', player_net_id='1'))
    obs['recorded_events'] = len(rows) + 1
    vote = dict(kind='select_map_node', col=1, row=1, point_type='Monster')
    emit('run_decision', oracle_audit=deepcopy(audit), payload=dict(action=choose.copy(), observation=obs,
                                                                   legal_actions={'actions': [vote]}))
    return rows


class RunEvidenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / 'prefix.sts2rec'
        self.rows = _events()
        self.write_trace()
        frames = []
        for step, row in enumerate((self.rows[5], self.rows[7])):
            payload = row['payload']
            obs = dict(payload['observation'], state_snapshot=row['state_snapshot'])
            view = run_views.observed(obs, payload['legal_actions'])
            frames.append(dict(step=step, seq=row['seq'], action=deepcopy(payload['action']), observed=view,
                               predicted=deepcopy(view), differences=[]))
        config = {k: v for k, v in self.rows[5]['payload']['config'].items() if k not in ('mode', 'continuous')}
        verifier = dict(schema='sts2.verifier-identity.v1', executable='/unavailable/archived/worker',
                        executable_sha256='1' * 64, protocol_sha256='2' * 64, differential_sha256='3' * 64,
                        processing_sha256=dict.fromkeys(run_evidence._SOURCES, '4' * 64),
                        replay_input_schema='sts2.replay-input.v1', step_input_schema='sts2.step-input.v1',
                        differential_schema='sts2.differential.v2', witness_schema='sts2.witness.v2')
        self.report = dict(schema='sts2.run-differential.v1', id='prefix', config=config, capture_id=obs['capture_id'],
                           policy='scripted', policy_seed=0, status='TRUNCATED', outcome=None, error=None,
                           actions=[deepcopy(frames[-1]['action'])], frames=frames, first_divergence=None,
                           oracle=campaign_store._extract_oracle_identity(self.rows[0]['version_metadata']),
                           verifier=verifier, audit=dict(trusted=True, issues=[]), trace_path=str(self.path),
                           trace_sha256=campaign_store.digest(self.path))

    def write_trace(self):
        with self.path.open('wb') as stream:
            recording.write_v2_stream(((json.dumps(row, separators=(',', ':')) + '\n').encode() for row in self.rows), stream)

    def check(self, problem=None):
        issues = run_evidence.validate(self.report, self.path, historical=True)
        if problem:
            self.assertIn(problem, ' '.join(issues))
        else:
            self.assertEqual(issues, [])

    def repack(self):
        self.write_trace()
        self.report['trace_sha256'] = campaign_store.digest(self.path)

    def test_only_victory_groups_dialogue_buttons_and_requires_the_final_proceed(self):
        def receipt(label):
            return dict(event_id='EVENT.THE_ARCHITECT', player_net_id='1', chosen_option_index=0, text_key=label)

        confirm = dict(kind='confirm_victory')
        first, second, end = map(receipt, ['THE_ARCHITECT.dialogue.0', 'THE_ARCHITECT.dialogue.1', 'PROCEED'])
        self.assertIsNone(run_evidence.event_selection(confirm, [first, second, end]))
        self.assertIsNone(run_evidence.event_selection(confirm, [end]))
        for rows in ([], [first], [second, end], [end, end], [first, dict(end, event_id='EVENT.NEOW')],
                     [first, dict(second, chosen_option_index=1), end], [first, dict(end, player_net_id='2')]):
            with self.subTest(rows=rows), self.assertRaisesRegex(ValueError, 'Architect'):
                run_evidence.event_selection(confirm, rows)
        with self.assertRaisesRegex(ValueError, 'one native event selection'):
            run_evidence.event_selection(dict(kind='choose_event_option', index=0), [first, end])

    def test_unclaimed_combat_reward_is_skipped_after_vote_before_room_exit(self):
        reward = dict(reward_instance_id=12, successfully_selected=False)
        audit = dict(reward_depth=1, pending_operations=0, rewards_complete=False)
        offer = dict(oracle_audit=audit, pending_choice=None, room_type='CombatRoom', in_combat=False,
                     reward_set_id=0, rewards=[reward])
        hidden = dict(offer, oracle_audit=dict(audit, reward_depth=0, room_exit_reward_id=0),
                      reward_set_id=None, rewards=[])
        proceed = dict(kind='proceed_rewards')
        move = dict(kind='select_map_node', col=1, row=2)
        travel = dict(actions=[move, dict(kind='discard_potion')])
        vote = dict(kind='map_vote_changed', payload=dict(player_net_id='1', new_vote=dict(coord=dict(col=1, row=2))))
        skip = dict(kind='rewards_set_skipped', payload=dict(player_net_id='1', set_id=0, rewards=[reward],
                                                            disallow_skipping=False))
        exit_room = dict(kind='room_exited')

        def waiting():
            trace = run_evidence._Trace(self.report)
            trace._rewards(offer, dict(actions=[proceed]), None)
            trace._rewards(hidden, travel, proceed)
            return trace

        trace = waiting()
        trace.inputs = [vote, skip, exit_room]
        trace._command(move)
        self.assertIsNone(trace.exit_reward)
        wrong = dict(skip, payload=dict(skip['payload'], rewards=[dict(reward, reward_instance_id=13)]))
        for events in ([vote, exit_room], [skip, vote, exit_room], [vote, exit_room, skip],
                       [vote, skip, skip, exit_room], [vote, wrong, exit_room]):
            with self.subTest(events=events), self.assertRaises(ValueError):
                trace = waiting()
                trace.inputs = events
                trace._command(move)
        with self.assertRaisesRegex(ValueError, 'missing visible'):
            run_evidence._Trace(self.report)._rewards(hidden, travel, proceed)
        with self.assertRaisesRegex(ValueError, 'invalid room exit'):
            waiting()._rewards(hidden, dict(actions=[proceed]), dict(kind='discard_potion'))
        with self.assertRaisesRegex(ValueError, 'lost pending'):
            closed = dict(hidden, oracle_audit=dict(audit, rewards_complete=True, reward_depth=0))
            waiting()._rewards(closed, travel, dict(kind='discard_potion'))

    def test_missing_setup_is_not_a_trusted_standard_run(self):
        del self.rows[-1]['payload']['observation']['run_progress']['seed']
        self.repack()
        self.check('seed')

    def test_event_subroom_uses_top_of_native_room_stack(self):
        snap = self.rows[-1]['state_snapshot']['run_state']
        parent = dict(room_class='EventRoom', room_type='Event', model_id='EVENT.DENSE_VEGETATION')
        snap['room_stack'].insert(0, parent)
        self.repack()
        self.check()
        snap['room_stack'].reverse()
        self.repack()
        self.check('room model')

    def test_diagnostic_cannot_hide_a_missing_room_snapshot(self):
        row = self.rows[6]
        row['event_kind'] = 'queued_play_diagnostic'
        del row['state_snapshot']
        self.repack()
        self.check('unexpected queue diagnostic')

    def test_new_account_requires_witnessed_discovery_and_cannot_inherit_progress(self):
        profile = dict(number_of_runs=0, unlocked_epochs=[], wongo_points=0, encounters_seen=[], discovered_acts=[])
        self.report['config']['ui_unlock_state'] = profile
        self.rows[5]['payload']['config']['ui_unlock_state'] = profile
        self.rows[1]['payload']['players'][0].update(number_of_runs=0, unlocked_epoch_ids=[])
        self.rows[1]['oracle_audit'] = dict(ui_unlock_state=True, wongo_points=0, discovered_acts=['ACT.UNDERDOCKS'])
        self.repack()
        self.check('UI launch mismatch')
        profile['discovered_acts'] = ['ACT.UNDERDOCKS']
        self.repack()
        self.check('new account already has progress')

    def test_lobby_rejects_mixed_dates_invalid_levels_and_broken_character_choices(self):
        custom = dict(self.report['config'], is_custom=True)
        cards = dict(id='CHARACTER_CARDS', character='FOOL')
        for bad in [dict(game_mode='Daily', daily_date='2026-02-29'),
                    dict(game_mode='Daily', daily_date='2024-02-29', seed='EXTRA'),
                    dict(custom, game_mode='Dread', ascension=9), dict(custom, game_mode='Blitz', ascension=6),
                    dict(custom, modifiers=[dict(id='CHARACTER_CARDS')]), dict(custom, modifiers=[cards, cards]),
                    dict(custom, modifiers=[dict(id='DRAFT', character='FOOL')])]:
            with self.subTest(config=bad), self.assertRaises(ValueError):
                run_evidence.validate_config(bad)

    def test_modifier_ids_cannot_attest_to_a_different_character_pool(self):
        mods = [dict(id='CHARACTER_CARDS', character='REGENT')]
        self.report['config'].update(is_custom=True, modifiers=mods)
        self.rows[5]['payload']['config'].update(is_custom=True, modifiers=mods)
        self.report['frames'][0]['observed']['setup'] = dict(is_custom=True, character='IRONCLAD', ascension=0,
                                                            modifiers=[dict(id='CHARACTER_CARDS', character='FOOL')])
        self.repack()
        self.check('custom modifiers mismatch')
    def test_projection_change_preserves_only_the_sealed_input_contract(self):
        newer = deepcopy(self.report['verifier'])
        newer['processing_sha256']['run_views.py'] = 'e' * 64
        frame = self.report['frames'][-1]
        # This archive predates the current player projection.
        for side in ('observed', 'predicted'):
            frame[side]['state'] = {'old_player_view': {'coins': 3}}
        self.assertEqual(run_evidence.inspect_archive(self.report, self.path, newer), [])
        current = self.report['verifier']
        changed_counter = dict(current, protocol_sha256='a' * 64)
        self.assertEqual(run_evidence.inspect_archive(self.report, self.path, changed_counter), [])
        self.assertIn('observed mismatch', ' '.join(run_evidence.inspect_archive(self.report, self.path, current)))
        broken = {**self.report, 'verifier': {'processing_sha256': None}}
        self.assertIn('report:', ' '.join(run_evidence.inspect_archive(broken, self.path, newer)))
        self.check('observed mismatch')
        frame['observed']['floor'] += 1
        self.assertIn('boundary floor', ' '.join(run_evidence.inspect_archive(self.report, self.path, newer)))
        frame['observed']['floor'] -= 1
        self.report['actions'][0]['index'] += 1
        self.assertIn('submitted command', ' '.join(run_evidence.inspect_archive(self.report, self.path, newer)))

    def test_recheck_compares_current_view_of_original_trace_not_stale_counter(self):
        old = deepcopy(self.report)
        old['verifier']['protocol_sha256'] = 'b' * 64
        old['status'] = 'DIVERGED'
        frame = old['frames'][-1]
        frame['observed']['state'] = {'old_counter': 0}
        frame['predicted']['state'] = {'old_counter': 1}
        frame['differences'] = [dict(path='state.old_counter', observed=0, predicted=1)]
        old['first_divergence'] = run_views.first(frame['step'], frame['differences'])
        root = self.path.parent / 'archive'
        campaign_store.init_campaign(root, offline_identity=old['oracle'])
        archive = run_campaign._Archive(root, self.report['verifier'])
        archive.store_trace(old, self.path.parent)
        archive.validate(old, historical=True)
        self.path.unlink()  # Never follow a path inside the old report.
        fresh = dict(self.report, id='fresh', capture_id='d' * 32, trace_sha256='5' * 64)
        self.assertEqual(run_campaign._verdict(archive, old, fresh), 'PREFIX_VERIFIED')
        fresh['frames'][-1]['observed']['state']['player']['hp'] -= 1
        self.assertEqual(run_campaign._verdict(archive, old, fresh), 'NATIVE_CHANGED')
        self.assertEqual(frame['observed']['state'], {'old_counter': 0})

    def test_archived_prefix_cannot_be_promoted_or_shortened(self):
        self.check()
        self.report.update(status='MATCH', outcome='victory')
        self.check('outcome')
        self.report.update(status='TRUNCATED', outcome=None, actions=[], frames=self.report['frames'][:1])
        self.check('unreported native events')

    def test_rehashed_trace_still_requires_runtime_and_healthy_per_decision_counters(self):
        self.rows[0]['version_metadata']['runtime']['assembly_sha256'] = 'b' * 64
        self.repack()
        self.check('oracle identity')
        self.rows[0]['version_metadata']['runtime']['assembly_sha256'] = self.report['oracle']['assembly_sha256']
        for value in (self.rows[-1], self.rows[-1]['payload']['observation']):
            value['oracle_audit']['health']['game_errors_logged'] = 1
        self.repack()
        self.check('game_errors_logged')

    def test_illegal_command_even_if_report_and_recording_agree(self):
        self.rows[-1]['payload']['action']['index'] = self.rows[-2]['payload']['chosen_option_index'] = 1
        self.report['frames'][-1]['action']['index'] = self.report['actions'][0]['index'] = 1
        self.repack()
        self.check('illegal')

    def test_native_view_and_first_difference_remain_type_sensitive(self):
        tail = self.report['frames'][-1]
        tail['predicted']['act'] = False
        delta = dict(path='act', observed=0, predicted=False)
        tail['differences'] = [delta]
        first = run_views.first(1, [delta])
        self.report.update(status='DIVERGED', first_divergence=first)
        self.check()
        self.report['first_divergence']['category'] = 'legality'
        self.check('first divergence')
        tail['observed']['act'] = False
        self.check('observed mismatch: act')

    def test_terminal_labels_do_not_replace_the_native_callback(self):
        obs = self.rows[-1]['payload']['observation']
        obs['run_ended'] = True
        obs['run_progress'].update(terminal='defeat', has_run_ended=True, is_game_over=True)
        self.repack()
        self.check('run_ended callback')

    def test_decision_after_onended_requires_save_and_queue_cleanup(self):
        tail = self.rows[-1]
        snap = tail['state_snapshot']
        snap['run_state']['players'][0]['current_hp'] = 0
        self.rows.insert(-1, dict(tail, event_kind='run_ended', payload={'is_victory': False}))
        tail['seq'] += 1
        obs = tail['payload']['observation']
        tail['payload']['legal_actions']['actions'].clear()
        obs.update(recorded_events=tail['seq'], run_ended=True)
        proof = dict(win=False, block=0, was_abandoned=False, killed_by_event='NEOW', killed_by_encounter=None,
                     save_deleted=True, combat_stopped=True, healthy=True, health=tail['oracle_audit']['health'])
        obs['run_progress'].update(hp=0, terminal='defeat', has_run_ended=True, is_game_over=True,
                                   has_run_save=False, can_reload_room=False, proof=proof)
        view = run_views.observed(dict(obs, state_snapshot=snap), tail['payload']['legal_actions'])
        self.report['frames'][-1].update(seq=tail['seq'], observed=view, predicted=deepcopy(view))
        self.report.update(status='MATCH', outcome='defeat')
        self.repack()
        self.check()
        self.rows[-2]['state_snapshot'] = deepcopy(snap)
        self.rows[-2]['state_snapshot']['run_state']['total_floor'] += 1
        self.repack()
        self.check('moved after OnEnded')
        self.rows[-2]['state_snapshot'] = snap
        proof['block'] = 15
        self.repack()
        self.check('observed mismatch: terminal_block')
        proof['block'] = 0
        proof['save_deleted'] = False
        self.repack()
        self.check('termination proof')
        proof['save_deleted'] = True
        snap['action_queues']['is_empty'] = False
        self.repack()
        self.check('unfinished native operations')

    def test_missing_or_malformed_data_returns_diagnostics(self):
        self.path.write_bytes(self.path.read_bytes()[:-1])
        self.report['trace_sha256'] = campaign_store.digest(self.path)
        self.assertTrue(run_evidence.validate(self.report, self.path, historical=True))
        for malformed in (None, [], {}, dict(self.report, actions=False), dict(self.report, verifier=None)):
            self.assertTrue(run_evidence.validate(malformed, self.path, historical=True))
