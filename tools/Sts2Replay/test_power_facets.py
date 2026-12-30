"""The lifecycle ledger must not upgrade ambiguous observations into a stack."""
import unittest

from .power_facets import PowerFacets


STRENGTH = 'STRENGTH_POWER'
WEAK = 'WEAK_POWER'
BOMB = 'THE_BOMB_POWER'
POISON = 'POISON_POWER'


def _power(amount, name=STRENGTH, iid=7, *, owner=0, mode='None', skip=False, applier=0):
    return dict(entry=name, instance_id=iid, owner_combat_id=owner, amount=amount, type='Buff',
                instance_type=mode, applier_combat_id=applier, skip_next_duration_tick=skip)


class PowerFacetTests(unittest.TestCase):
    def setUp(self):
        self.facts = PowerFacets()
        self.seq = 0

    def observe(self, *powers, change=None, signals=(), name=STRENGTH, applier=0, owner=0,
                hp=20, ending=False, kind='turn_started', side='Player', turn=1, damage=None, combat='1'):
        self.seq += 1
        actor = dict(combat_id=owner, is_alive=hp > 0, current_hp=hp, side='Player', powers=powers)
        cs = dict(combat_id=combat, creatures=[actor], is_in_progress=True, is_ending=ending,
                  current_side=side, round_number=turn)
        row = dict(seq=self.seq, event_kind=kind, state_snapshot=dict(combat_state=cs),
                   model_signals=[dict(model='POWER.' + name, signal=s) for s in signals])
        if change is not None:
            p = powers[-1]
            damage = dict(entry_type='PowerReceivedEntry', power_id='POWER.' + p['entry'],
                          power_instance_id=p['instance_id'], power_current_amount=p['amount'], amount=change,
                          actor=dict(combat_id=owner), applier_combat_id=applier, current_side=side)
        if damage:
            row.update(event_kind='combat_history_entry', payload=dict(history_entry=damage))
        self.facts.row(row)

    def install(self, p, *others):
        self.observe(*others, p, change=p['amount'], signals=['applied'], name=p['entry'], owner=p['owner_combat_id'])

    def test_only_receipt_then_exact_same_instance_growth_counts(self):
        self.install(_power(2))
        self.observe(_power(4), signals=['stacked'])  # direct SetAmount
        self.observe(_power(4), change=0)
        self.observe(_power(4), change=2)
        self.observe(_power(7), signals=['stacked'])  # wrong offset; no later rescue
        self.observe(_power(6), signals=['stacked'])
        self.observe(_power(6), change=2)
        self.observe(_power(8, iid=8), signals=['stacked'])
        self.observe(_power(6), change=2)
        self.assertEqual(self.facts.first, {(STRENGTH, 'installed'): 1})
        self.observe(_power(8), signals=['stacked'], change=2)
        self.observe(_power(10), signals=['stacked'])
        self.assertEqual(self.facts.first[STRENGTH, 'same_instance_gain'], 10)

    def test_per_applier_increase_is_not_instanced_growth(self):
        for mode, name in [('InstancedPerApplier', 'STRANGLE_POWER'), ('Instanced', 'SANDPIT_POWER')]:
            p = _power(2, name, mode=mode)
            self.install(p)
            self.observe(p, change=1, applier=4)
            self.observe(dict(p, amount=3), signals=['stacked'], name=name)
            self.assertNotIn((name, 'same_instance_gain'), self.facts.first)
            self.observe(dict(p, amount=3), change=1)
            self.observe(dict(p, amount=4), signals=['stacked'], name=name)
        self.assertIn(('STRANGLE_POWER', 'same_instance_gain'), self.facts.first)
        self.assertIn(('SANDPIT_POWER', 'instanced_growth'), self.facts.first)
        self.assertNotIn(('SANDPIT_POWER', 'same_instance_gain'), self.facts.first)

    def test_one_of_two_instances_survives_then_last_is_replaced(self):
        a, b, c = [_power(3, BOMB, iid=i, mode='Instanced') for i in (8, 9, 10)]
        self.install(a)
        self.install(b, a)
        self.observe(b, name=BOMB, signals=['removed'])
        self.observe(name=BOMB, signals=['removed'])
        self.install(c)
        self.assertEqual(self.facts.first, {(BOMB, 'installed'): 1, (BOMB, 'parallel_instance'): 2,
                                           (BOMB, 'sibling_survives'): 3, (BOMB, 'reapplied'): 5})

    def test_owner_death_cleanup_and_next_combat_are_not_reapplications(self):
        for kwargs in ({'hp': 0}, {'owner': 2}, {'ending': True}, {'kind': 'combat_ended'}, {'combat': '2'}):
            with self.subTest(**kwargs):
                self.facts = PowerFacets()
                self.install(_power(1))
                self.observe(_power(1), change=-1, applier=None)
                self.observe(signals=['amount_changed', 'removed'], **kwargs)
                self.install(_power(1, iid=8))
                self.observe(signals=['removed'])
                self.observe(kind='combat_setup')
                self.install(_power(1, iid=9))
                self.assertEqual(set(self.facts.first), {(STRENGTH, 'installed')})

    def test_negative_stack_recovery_zero_and_sign_crossing(self):
        self.install(_power(-2))
        for old, delta, new, signal in ((-2, -2, -4, 'stacked'), (-4, 3, -1, 'amount_changed'),
                                         (-1, 3, 2, 'amount_changed'), (2, -4, -2, 'amount_changed')):
            self.observe(_power(old), change=delta)
            self.observe(_power(new), signals=[signal])
        self.observe(_power(-2), change=2)
        self.observe(signals=['amount_changed', 'removed'])
        self.assertEqual({k[1] for k in self.facts.first}, {'installed', 'negative_stack', 'negative_recovery',
                                                          'sign_flip', 'zero_from_negative'})

    def test_duration_skip_survives_stack_but_is_not_renewed(self):
        p = _power(1, WEAK)
        self.install(p)
        self.observe(dict(p, skip_next_duration_tick=True), change=1, applier=None)
        self.observe(dict(p, amount=2, skip_next_duration_tick=True), signals=['stacked'], name=WEAK)
        self.observe(dict(p, amount=2), kind='turn_ended', turn=2)
        self.observe(dict(p, amount=2), change=1, turn=2)
        self.observe(dict(p, amount=3), signals=['stacked'], name=WEAK, turn=2)
        self.observe(dict(p, amount=3), change=-1, applier=None, turn=2, side='Enemy')
        self.observe(dict(p, amount=2), signals=['amount_changed'], name=WEAK, turn=3, kind='turn_ended')
        self.assertEqual({k[1]: seq for k, seq in self.facts.first.items() if k[1].startswith('duration')},
                         dict(duration_armed=2, duration_skip=4, duration_stack_unarmed=6, duration_tick=8))

    def test_expiration_requires_zero_and_removal_not_just_a_decrement(self):
        p = _power(1, WEAK)
        self.install(p)
        self.observe(p, change=-1, applier=None, side='Enemy')
        self.observe(name=WEAK, signals=['amount_changed'])
        self.assertNotIn((WEAK, 'duration_expire'), self.facts.first)
        self.install(dict(p, instance_id=9))
        self.observe(dict(p, instance_id=9), change=-1, applier=None, side='Enemy')
        self.observe(name=WEAK, signals=['amount_changed', 'removed'])
        self.assertEqual(self.facts.first[WEAK, 'duration_expire'], 6)

    def test_charge_reaches_zero_with_its_own_completed_modifier(self):
        p = _power(1, 'ARTIFACT_POWER')
        self.install(p)
        self.observe(p, change=-1, applier=None)
        self.observe(name=p['entry'], signals=['amount_changed', 'removed', 'AfterModifyingPowerAmountReceived'])
        self.assertEqual(self.facts.first[p['entry'], 'spent:AfterModifyingPowerAmountReceived'], 3)
        self.assertIn((p['entry'], 'zero_from_positive'), self.facts.first)

    def test_temporary_flash_and_removal_require_exact_stat_reversal(self):
        self.install(_power(5))
        wrapper = _power(5, 'FLEX_POTION_POWER', 9)
        self.install(wrapper, _power(5))
        self.observe(_power(5), change=-5, name=wrapper['entry'], signals=['flash', 'removed'])
        self.assertNotIn((wrapper['entry'], 'temporary_reversal'), self.facts.first)
        self.observe(signals=['amount_changed', 'removed'])
        self.assertEqual(self.facts.first[wrapper['entry'], 'temporary_reversal'], 4)

    def test_poison_damage_cannot_spend_a_dead_owners_stack(self):
        p = _power(4, POISON)
        hit = dict(entry_type='DamageReceivedEntry', receiver_combat_id=0, dealer_combat_id=None,
                   card_source_id=None, damage_result=dict(value_props_int=6, intended_hp_loss=4))
        self.install(p)
        self.observe(p, hp=3)
        self.observe(p, hp=0, damage=hit)
        self.assertIn((POISON, 'lethal_hit_at_poison_amount'), self.facts.first)
        self.assertNotIn((POISON, 'decrement'), self.facts.first)
        self.observe(kind='combat_setup')
        self.install(p)
        self.observe(p, hp=16, damage=hit)
        self.observe(p, hp=16, change=-1, applier=None)
        self.observe(dict(p, amount=3), hp=16, name=POISON, signals=['amount_changed'])
        self.assertEqual(self.facts.first[POISON, 'poison_hit_decrement'], 8)
