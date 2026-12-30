"""Regression guards for native instance, prompt and action boundaries."""
import unittest

from .card_facets import CardFacets


def _card(name, iid, *keywords):
    return dict(entry=name, instance_id=iid, keywords=keywords, should_retain_this_turn='Retain' in keywords,
                energy_cost={'amount_to_spend': 0}, star_cost={'current': -1})


def _row(seq, kind, *, deck=(), gold=0, energy=3, turn=1, side='Player', signals=(),
         history=None, payload=None, audit=None, powers=(), **piles):
    player = dict(turn_number=turn, creature_combat_id=0, energy=energy,
                  piles={'Hand': [], 'Play': [], 'Draw': [], 'Exhaust': [], 'Discard': [], **piles})
    combat = dict(players=[player], creatures=[dict(is_player=True, powers=powers)], current_side=side,
                  encounter_id='ENCOUNTER.KNOWLEDGE_DEMON_BOSS', ending_player_turn_phase_one=True)
    run = dict(game_mode='Standard', players=[dict(master_deck=deck, gold=gold)])
    if history:
        payload = {'history_entry': dict(current_side=side, **history)}
        kind = 'combat_history_entry'
    return dict(seq=seq, event_kind=kind, payload=payload, oracle_audit=audit,
                state_snapshot=dict(combat_state=combat, run_state=run), model_signals=signals)


def _choice(seq, slot, side):
    return _row(seq, 'player_choice_received', side=side, payload=dict(choice_type='Index', indexes=[slot]),
                audit=dict(source='FromChooseACardScreen', selected=[slot], options=2))


def _power(name, amount):
    return dict(entry_type='PowerReceivedEntry', power_id='POWER.' + name + '_POWER', amount=amount,
                applier_combat_id=0, actor=dict(combat_id=0, is_player=True))


def _decision(seq, phase, action=None, *, deck=(), gold=0, relics=(), event=None, act=0, legal=()):
    player = dict(deck=[dict(entry=n) for n in deck], gold=gold, relics=[dict(entry=n) for n in relics])
    return dict(seq=seq, action=action,
                observed=dict(phase=phase, act=act, event=event, legal=legal, state={'player': player}))


class CardFacetTests(unittest.TestCase):
    def test_end_hand_identity_not_another_copy_or_a_non_ethereal_exhaust(self):
        c = CardFacets()
        keep = _card('SADNESS', 1, 'Retain')
        wound = _card('WOUND', 2, 'Unplayable')
        dazed = _card('DAZED', 3, 'Ethereal')
        c.row(_row(1, 'player_ended_turn', Hand=[keep, wound, dazed]))
        exhaust = dict(entry_type='CardExhaustedEntry', card=dazed)
        c.row(_row(2, '', history=exhaust, Exhaust=[_card('DAZED', 4, 'Ethereal')]))
        self.assertFalse(c.first)
        c.row(_row(3, '', history=exhaust, Exhaust=[dazed]))
        c.row(_row(4, 'turn_ended', side='Enemy', Hand=[_card('SADNESS', 5, 'Retain')], Discard=[wound]))
        self.assertEqual(c.first, {('DAZED', 'ethereal_end_exhaust'): 3, ('WOUND', 'discarded_at_switch'): 4})
        c.row(_row(5, 'player_ended_turn', Hand=[keep]))
        c.row(_row(6, 'turn_ended', side='Enemy', Hand=[keep]))
        self.assertEqual(c.first['SADNESS', 'retained_at_switch'], 6)

    def test_innate_requires_advancement_and_void_requires_an_adjacent_loss(self):
        c = CardFacets()
        a, b, v = _card('WRITHE', 1, 'Innate'), _card('FOLLY', 2, 'Innate'), _card('VOID', 3, 'Ethereal')
        c.row(_row(1, 'combat_setup', Draw=[a, v, b]))
        for i, card in enumerate([a, b, v], 2):
            c.row(_row(i, '', Hand=[card], history=dict(entry_type='CardDrawnEntry', card=card,
                                                        from_hand_draw=True, round_number=1)))
        c.row(_row(5, 'turn_started', Hand=[v]))
        c.row(_row(6, 'action_after_execute', energy=2, Hand=[v]))
        self.assertEqual(c.first, {('FOLLY', 'innate_draw_advanced'): 3})

    def test_boss_choice_needs_the_correct_cycle_amount_and_following_move(self):
        c = CardFacets()
        move = dict(entry_type='MonsterPerformedMoveEntry', monster_id='MONSTER.KNOWLEDGE_DEMON',
                    move=dict(id='CURSE_OF_KNOWLEDGE_MOVE'))
        c.row(_choice(1, 0, 'Enemy'))
        c.row(_row(2, '', side='Enemy', history=_power('DISINTEGRATION', 7)))
        c.row(_row(3, '', side='Enemy', history=move))
        c.row(_choice(4, 1, 'Enemy'))
        c.row(_row(5, '', side='Enemy', history=_power('SLOTH', 3)))
        self.assertFalse(c.first)
        c.row(_row(6, '', side='Enemy', history=move))
        self.assertEqual(c.first, {('SLOTH', 'boss_choice_2'): 6})

    def test_amnesia_bound_to_dominion_resume_not_an_unrelated_prompt(self):
        c = CardFacets()
        dominion = 'DOMINION.KNOWLEDGE_DEMON_DOMINION'
        for seq, source in ((1, 'CARD.OTHER'), (4, dominion)):
            choice = _choice(seq, 1, 'Player')
            choice['state_snapshot']['combat_state']['dominion_id'] = dominion
            c.row(choice)
            c.row(_row(seq + 1, 'action_resumed_after_choice', payload=dict(action=dict(last_involved_model=source))))
            c.row(_row(seq + 2, '', history=_power('AMNESIA', 1)))
        self.assertEqual(c.first, {('AMNESIA', 'dominion_choice'): 6})

    def test_result_pile_and_payment_alone_do_not_prove_actual_routing(self):
        c = CardFacets()
        card = _card('SPORE_MIND', 2, 'Exhaust')
        play = dict(card_id='CARD.SPORE_MIND', card_instance_id=2, resources=dict(energy_spent=1),
                    result_pile='Exhaust', is_auto_play=False)
        for seq, iid in ((1, 3), (3, 2)):
            c.row(_row(seq, '', Play=[card], history=dict(entry_type='CardPlayFinishedEntry', card_play=play)))
            c.row(_row(seq + 1, 'action_after_execute', Exhaust=[_card('SPORE_MIND', iid, 'Exhaust')]))
        self.assertEqual(c.first, {('SPORE_MIND', 'paid_to_exhaust'): 4})

    def test_three_starts_not_two_plus_previous_turn_or_a_veto_claim(self):
        c = CardFacets()
        hand = [_card('NORMALITY', 2, 'Unplayable'), _card('SLICE', 3)]
        for i in range(1, 10):
            if i in (2, 5, 9):
                c.row(_row(i, 'player_ended_turn', Hand=hand))
            else:
                c.row(_row(i, '', history=dict(entry_type='CardPlayStartedEntry')))
        self.assertEqual(c.first, {('NORMALITY', 'end_after_three_zero_cost_left'): 9})

    def test_legal_menu_change_needs_a_surviving_peer_in_the_same_combat(self):
        play = dict(kind='play_card', entry='ENTHRALLED', combat_card_index=2)
        peer = dict(kind='play_card', entry='STRIKE_IRONCLAD', combat_card_index=3)

        def frame(seq, combat, action, offer, hand):
            player = dict(turn_number=1, piles=dict(Hand=hand))
            return dict(seq=seq, action=action, observed=dict(phase='combat', combat_index=combat,
                        legal=[offer, dict(kind='end_turn')], state={'players': {'1': player}}))

        hand = [(3, 'STRIKE_IRONCLAD', 0)]
        start = frame(1, 1, None, play, [(2, 'ENTHRALLED', 0), *hand])
        c = CardFacets()
        c.finish([start, frame(2, 2, play, peer, hand)], battle=False)
        self.assertFalse(c.first)
        c.finish([start, frame(2, 1, play, peer, hand)], battle=False)
        self.assertEqual(c.first, {('ENTHRALLED', 'only_self_then_peer_legal'): 2})

    def test_regret_uses_pre_flush_size_and_debt_requires_a_debit(self):
        c = CardFacets()
        regret = _card('REGRET', 1, 'Unplayable')
        hand = [regret, _card('DEBT', 2, 'Unplayable')]
        damage = dict(entry_type='DamageReceivedEntry', receiver_combat_id=0, card_source_id='CARD.REGRET',
                      card_source_instance_id=1, damage_result={'unblocked_damage': 2})
        signal = [dict(model='CARD.DEBT', signal='hand_end')]
        c.row(_row(1, 'player_ended_turn', gold=3, Hand=hand))
        c.row(_row(2, '', gold=3, history=damage, Play=[regret], signals=signal))
        self.assertEqual(c.first, {('REGRET', 'self_damage'): 2, ('REGRET', 'initial_hand_damage'): 2})
        c.row(_row(3, 'player_ended_turn', gold=3, Hand=hand))
        c.row(_row(4, 'action_after_execute', gold=0, signals=signal))
        self.assertEqual(c.first['DEBT', 'lost_remainder'], 4)

    def test_eternal_pool_checks_survivors_not_just_the_option_count(self):
        c = CardFacets()
        eternal = _card('GREED', 1, 'Eternal')
        selection = dict(choice_type='DeckCard', deck_cards=[dict(card_id='CARD.WOUND', card_instance_id=2)])
        for seq, remaining in ((1, [_card('GREED', 3, 'Eternal')]), (3, [eternal])):
            c.row(_row(seq, 'player_choice_received', deck=[eternal, _card('WOUND', 2)], payload=selection,
                       audit=dict(source='FromDeckGeneric', options=1)))
            c.row(_row(seq + 1, 'combat_creatures_changed', deck=remaining,
                       signals=[dict(model='RELIC.EMPTY_CAGE', signal='obtained')]))
        self.assertEqual(c.first, {('GREED', 'eternal_removal_pool'): 4})

    def test_guilty_counter_is_per_deck_instance(self):
        c = CardFacets()
        def guilty(iid, n):
            return dict(entry='GUILTY', instance_id=iid, custom_fields=dict(combatsSeen=n))
        c.row(_row(1, 'combat_setup', deck=[guilty(1, 3)]))
        c.row(_row(2, 'combat_won', deck=[guilty(2, 4)]))
        self.assertFalse(c.first)
        c.row(_row(3, 'combat_setup', deck=[guilty(2, 4)]))
        c.row(_row(4, 'combat_won'))
        self.assertEqual(c.first, {('GUILTY', 'gone_after_fifth'): 4})

    def test_native_quest_marker_is_bound_to_the_preceding_decision(self):
        c = CardFacets()
        dowsing = dict(entry='DOWSING', custom_fields=dict(roomsEntered=3))
        spoils = dict(entry='SPOILS_MAP', custom_fields=dict(spoilsActIndex=1, SpoilsCoord=dict(col=2, row=8)))
        for seq, kind, card in ((1, 'Event', dowsing), (5, 'Treasure', spoils)):
            c.row(_row(seq, 'run_decision', deck=[card], payload=dict(observation=dict(in_combat=False, room_kind=kind))))
        c.finish([_decision(1, 'map', deck=['DOWSING']),
                  _decision(2, 'event', dict(kind='select_map_node', point_type='Unknown'), deck=['ABUNDANCE'])],
                 battle=False)
        for seq in (3, 5):
            before = _decision(seq, 'treasure', deck=['SPOILS_MAP'], act=1)
            before['observed']['coord'] = dict(col=2, row=8)
            c.finish([before, _decision(seq + 1, 'treasure', dict(kind='open_chest'), act=1, gold=635)], battle=False)
        self.assertEqual(c.first['DOWSING', 'fourth_unknown_transform'], 2)
        self.assertEqual(c.first['SPOILS_MAP', 'spent_chest_gain_ge600'], 4)
        self.assertEqual(c.first['SPOILS_MAP', 'spent_at_mark'], 6)

    def test_quest_rewards_require_adjacent_decisions_and_net_deck_changes(self):
        c = CardFacets()
        hatch = dict(kind='rest', option='HATCH')
        unknown = dict(kind='select_map_node', point_type='Unknown')
        c.finish([_decision(1, 'map', deck=['BYRDONIS_EGG']),
                  _decision(2, 'rest', dict(kind='select_map_node', point_type='RestSite'),
                            deck=['BYRDONIS_EGG'], legal=[hatch]),
                  _decision(3, 'rest', hatch, relics=['BYRDPIP'])], battle=False)
        c.finish([_decision(4, 'map', deck=['DOWSING', 'ABUNDANCE']),
                  _decision(5, 'event', unknown, deck=['ABUNDANCE'])], battle=False)
        c.finish([_decision(6, 'treasure', deck=['SPOILS_MAP'], act=1, gold=50),
                  _decision(7, 'treasure', dict(kind='open_chest'), act=1, gold=635)], battle=False)
        c.finish([_decision(8, 'map', act=2, deck=['LANTERN_KEY']),
                  _decision(9, 'event', unknown, act=2, event='WAR_HISTORIAN_REPY', deck=['LANTERN_KEY']),
                  _decision(10, 'map', dict(kind='choose_event_option', index=0), act=2)], battle=False)
        self.assertEqual(c.first, {('BYRDONIS_EGG', 'hatch_offered'): 2, ('BYRDONIS_EGG', 'hatched_byrdpip'): 3,
                                   ('LANTERN_KEY', 'unknown_to_repy'): 9, ('LANTERN_KEY', 'spent_at_repy'): 10})


if __name__ == '__main__':
    unittest.main()
