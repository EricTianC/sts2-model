"""Per-entity move histories and native state-machine declarations."""

import unittest

from . import monster_moves as moves


def performance(index, cid, move, monster='MONSTER.INKLET'):
    return dict(combat_index=1, combat_step_idx=index + 1, history_entry=dict(
        history_index=index, entry_type='MonsterPerformedMoveEntry', round_number=index + 1,
        monster_id=monster, monster_combat_id=cid,
        actor=dict(combat_id=cid, model_id=monster, side='Enemy', is_player=False),
        move=dict(id=move, is_move=True, follow_up_state_id='RAND')))


class MoveTests(unittest.TestCase):
    def test_interleaved_twins_replacement_and_repeat(self):
        ledger = moves.MoveLedger()
        for payload in (
            performance(0, 1, 'JAB_MOVE'), performance(1, 2, 'WHIRLWIND_MOVE'),
            dict(combat_index=1, combat_step_idx=3, history_entry=dict(
                history_index=2, entry_type='DamageReceivedEntry', next_move_id='PIERCING_GAZE_MOVE')),
            performance(3, 1, 'STUNNED'), performance(4, 3, 'JAB_MOVE'), performance(5, 1, 'STUNNED'),
        ):
            ledger.observe(payload)
        self.assertEqual(ledger.edges, {('INKLET', 'JAB_MOVE', 'STUNNED'), ('INKLET', 'STUNNED', 'STUNNED')})
        self.assertEqual(ledger.moves, {('INKLET', m) for m in ('JAB_MOVE', 'WHIRLWIND_MOVE', 'STUNNED')})
        self.assertEqual(ledger.performed[2], moves.Performed(3, 4, 1, 'INKLET', 'STUNNED', 'JAB_MOVE'))

    def test_never_bridge_a_gap_or_ambiguous_identity(self):
        ledger = moves.MoveLedger()
        ledger.observe(performance(0, 1, 'JAB_MOVE'))
        mismatch = performance(1, 1, 'WHIRLWIND_MOVE')
        mismatch['history_entry']['actor']['combat_id'] = 2
        for invalid in (mismatch, performance(1, True, 'STUNNED'), performance(1, None, 'STUNNED'),
                        performance(1, 1, 'BITE_MOVE', 'MONSTER.TOUGH_EGG'),
                        dict(performance(1, 1, 'STUNNED'), combat_index=2),
                        performance(0, 1, 'JAB_MOVE'), performance(2, 1, 'STUNNED')):
            with self.subTest(payload=invalid), self.assertRaises(ValueError):
                ledger.observe(invalid)
        self.assertFalse(ledger.edges)

    def test_nested_branches_and_late_follow_up_assignment(self):
        machine = moves._machine('Example.cs', '''
	protected override MonsterMoveStateMachine GenerateMoveStateMachine()
	{
		MoveState a = new MoveState("SLAM", SlamMove);
		MoveState b = new MoveState("BUFF", BuffMove);
		ConditionalBranchState c = (ConditionalBranchState)(a.FollowUpState = (b.FollowUpState = new ConditionalBranchState("CHECK")));
		RandomBranchState r = new RandomBranchState("RAND");
		c.AddState(r, () => CanSummon);
		r.AddBranch(a, MoveRepeatType.CannotRepeat);
		r.AddBranch(b, 3, MoveRepeatType.UseOnlyOnce);
		b.FollowUpState = a;
	}''')
        self.assertEqual(machine.moves, {'SLAM': 4, 'BUFF': 5})
        self.assertEqual(machine.branches['CHECK'], [('RAND', '() => CanSummon')])
        self.assertEqual(machine.candidates(), {('SLAM', 'SLAM'), ('SLAM', 'BUFF'), ('BUFF', 'SLAM')})
