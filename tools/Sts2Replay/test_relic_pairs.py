"""Exercise the paired comparison boundary independently of the native worker."""

from copy import deepcopy
import unittest

if __package__:
    from . import relic_pairs as rp
else:
    import relic_pairs as rp


def duel(entry=None):
    """Small projected frame fixture. Extra native events shift the treated seqs."""
    spec = next(s for s in rp.specs() if s['id'] == 'passive_duel_' + (entry or 'base'))
    draw = [dict(modelEntry=c['entry'], upgradeLevel=int(c['upgraded'])) for c in spec['draw_order']]
    player = dict(characterEntry='DEFECT', draw=draw, relics=[dict(modelEntry=r) for r in spec['relics']])
    initial = dict(players=[player], allies=[dict(currentHp=35)], encounterEntry=spec['encounter'], seed=123)
    steps, inputs, frames = [], [], []
    actions = [{'kind': 'begin'}, *spec['action_script'], {'kind': 'play_card', 'entry': 'STRIKE_DEFECT'}]
    actions.insert(4, {'kind': 'advance_turn'})
    for i, command in enumerate(actions, 1):
        seq = i * 10 + (1 if entry else 0)
        if command['kind'] == 'play_card':
            command = dict(command, target=1, card=i)
        if command['kind'] not in ('begin', 'advance_turn'):
            inputs.append(dict(command, seq=seq - 1))
        steps.append(dict(command, stepId=i, observe=True, checkpointSeq=seq))
        hp = (56, 53, 45, 45, 45, 21 if entry == 'PAPER_PHROG' else 25, 9, 0)[i - 1]
        powers = [{'entry': 'VULNERABLE_POWER', 'amount': 1}] if i == 5 else []
        relics = [dict(entry=r, display_amount=i) for r in spec['relics']]
        state = dict(outcome='ongoing' if hp else 'victory', rng={'Shuffle': {'counter': 3}},
                     players={'1': dict(relics=relics, energy=3)},
                     creatures={'0': dict(current_hp=35), '1': dict(current_hp=hp, powers=powers)})
        label = 'before_flush' if i == 4 else command['kind']
        frames.append(dict(seq=seq, label=label, observed=state, predicted=deepcopy(state), differences=[]))
    meta = dict(oracle_kind='native', oracle_version='1', patch_ledger={'hash': 'ledger'},
                runtime=dict(game_version='v0.115.0', game_commit='5b7e59a8', assembly_sha256='binary'))
    report = dict(schema=rp.differential.DIFFERENTIAL_SCHEMA, frames=frames, inputs=inputs, version_metadata=meta,
                  combat_index=1, source_file=spec['id'] + '.sts2rec', status='match', error=None,
                  checkpoint_issues=[], first_divergence=None)
    audit = dict(version=2, trusted=True, oracle='VALID', recording='COMPLETE', scenario='SATISFIED', issues=[])
    row = dict(spec=spec, id=spec['id'], mode=spec['mode'], character='DEFECT', seed=spec['seed'], status='MATCH',
               trace_path=report['source_file'], error=None, first_divergence=None, stop_reason='terminal',
               combat_finished=True, frames_matched=len(frames), frames_total=len(frames), audit=audit)
    request = dict(schema=rp.protocol.REPLAY_INPUT_SCHEMA, mode='combat', initial=initial, steps=steps)
    return spec, row, report, request


class RelicPairsTests(unittest.TestCase):
    def test_missing_control(self):
        with self.assertRaises(ValueError):
            rp.pairs({})

    def test_requires_complete_trusted_match_and_recovered_frame(self):
        for change in ('untrusted', 'diverged', 'stale', 'wrong_relic', 'wrong_card', 'extra_input'):
            with self.subTest(change=change), self.assertRaises(ValueError):
                spec, row, report, request = duel('PAPER_PHROG')
                if change == 'untrusted':
                    row['audit']['trusted'] = False
                elif change == 'diverged':
                    report['status'] = 'diverged'
                elif change == 'stale':
                    report['frames'][5]['predicted']['creatures']['1']['current_hp'] = 25
                elif change == 'wrong_relic':
                    request['initial']['players'][0]['relics'][0]['modelEntry'] = 'STRIKE_DUMMY'
                elif change == 'wrong_card':
                    request['initial']['players'][0]['draw'][7]['upgradeLevel'] = 0
                else:
                    report['inputs'].append({'kind': 'end_turn', 'seq': 90})
                rp._checked(spec, row, report, request)

    def test_first_effect_has_independent_seqs_and_common_before(self):
        base = rp._checked(*duel())
        variant = rp._checked(*duel('PAPER_PHROG'))
        variant[2][-1]['target'] = 2  # diverging later policy cannot affect frame six
        item = rp._compare('PAPER_PHROG', base, variant)
        self.assertEqual((item['control_seq'], item['treatment_seq'], item['field']), (60, 61, 'creatures.1.current_hp'))
        self.assertEqual((item['common_before'], item['without'], item['with']), (45, 25, 21))
        self.assertEqual(item['common_steps'][-1]['entry'], 'TWIN_STRIKE')

    def test_changed_setup_or_oracle_rejected(self):
        base = rp._checked(*duel())
        for change in ('seed', 'assembly'):
            variant = rp._checked(*duel('PAPER_PHROG'))
            if change == 'seed':
                variant[0]['seed'] += 1
            else:
                variant[1]['version_metadata']['runtime']['assembly_sha256'] = 'other'
            with self.assertRaises(ValueError):
                rp._compare('PAPER_PHROG', base, variant)

    def test_no_credit_after_different_decision_or_rng(self):
        for change in ('target', 'card', 'earlier_rng', 'same_frame_rng', 'absent_power'):
            with self.subTest(change=change):
                base, variant = rp._checked(*duel()), rp._checked(*duel('PAPER_PHROG'))
                if change in ('target', 'card'):
                    variant[2][5][change] += 1
                elif change == 'absent_power':
                    for trace in (base, variant):
                        trace[1]['frames'][4]['observed']['creatures']['1']['powers'] = []
                else:
                    index = 4 if change == 'earlier_rng' else 5
                    variant[1]['frames'][index]['observed']['rng']['Shuffle']['counter'] += 1
                self.assertNotIn('field', rp._compare('PAPER_PHROG', base, variant))

    def test_pyramid_must_retain_the_same_instances(self):
        def state(hand, discard):
            piles = dict(Hand=hand, Discard=discard)
            return {'players': {'1': {'piles': piles, 'card_state': deepcopy(piles)}}}

        held = [[1, 'STRIKE_DEFECT', 0]]
        drawn = [[2, 'STRIKE_DEFECT', 0]]
        prior, control = state(held, []), state(drawn, held)
        self.assertTrue(rp._hand_move('RUNIC_PYRAMID', prior, control, state(held + drawn, [])))
        self.assertFalse(rp._hand_move('RUNIC_PYRAMID', prior, control, state(drawn + held, [])))

    def test_inventory_presentation_and_wrong_effect_do_not_count(self):
        base = rp._checked(*duel())
        variant = rp._checked(*duel('MYSTIC_LIGHTER'))
        self.assertNotIn('field', rp._compare('MYSTIC_LIGHTER', base, variant))
        variant[1]['frames'][0]['observed']['players']['1']['energy'] += 1
        self.assertNotIn('field', rp._compare('MYSTIC_LIGHTER', base, variant))


if __name__ == '__main__':
    unittest.main()
