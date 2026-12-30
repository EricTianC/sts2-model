"""Extra observations for cards without an OnPlay override (validated solo prefixes only).

Native history, signals and instance deltas are evidence *within* the prefix, not
additional Lean checkpoints. In particular an end turn isn't a rejected play,
and discarding an inert card isn't a positive trigger. Only run decisions expose
matched legal menus. No constructed deck or requested script is evidence.
"""
from __future__ import annotations

from itertools import pairwise


_ETHEREAL = {'ASCENDERS_BANE', 'CLUMSY', 'DAZED', 'FOLLY', 'VOID'}
_RETAIN = {'POOR_SLEEP', 'SADNESS'}
_INERT = {'CURSE_OF_THE_BELL', 'GREED', 'INJURY', 'SOOT', 'WOUND'}
_DAMAGE = {'BAD_LUCK', 'BECKON', 'BURN', 'DECAY', 'INFECTION', 'REGRET', 'TOXIC', 'WITHER'}
_DEBUFF = {'POWER.FRAIL_POWER': 'SHAME', 'POWER.WEAK_POWER': 'DOUBT'}
_PAID = {'BECKON': (1, 'Discard'), 'ENTHRALLED': (2, 'Discard'),
         'SPORE_MIND': (1, 'Exhaust'), 'TOXIC': (1, 'Exhaust')}
# KnowledgeDemon.cs:45–62, ChooseCurse; KnowledgeDemonDominion.cs:26–40;
# Content/Cards/Tokens.lean:11–29. Amnesia is NOT one of the boss offers.
_OTHER = (('MIND_ROT', 1), ('SLOTH', 3), ('WASTE_AWAY', 1))
_DOMINION = 'DOMINION.KNOWLEDGE_DEMON_DOMINION'


def _key(card):
    return card['entry'], card['instance_id']


def _contains(cards, key):
    return any(c['instance_id'] == key[1] and c['entry'] == key[0] for c in cards)


def _deck(row):
    return row['state_snapshot']['run_state']['players'][0]['master_deck']


def _count(items, name):
    return sum(c['entry'] == name for c in items)


class CardFacets:
    """One collector per trace. Only ``first`` survives a successful admission."""

    def __init__(self):
        self.first: dict[tuple[str, str], int] = {}
        self._pool = None
        self._guilty = {}
        self._thresholds = set()
        self._dowsing_ready = set()
        self._spoils = {}
        self._reset_combat()

    def _reset_combat(self):
        self._opening = {}
        self._draws = 0
        self._cycle = 0
        self._choice = self._curse = None
        self._void = self._debuff = self._paid = None
        self._unlocked_turn = None
        self._starts = 0
        self._play_turn = None
        self._end_hand = {}
        self._gold = None

    def _mark(self, name, label, seq):
        self.first.setdefault((name, label), seq)

    def row(self, row: dict):
        kind, seq = row['event_kind'], row['seq']
        if self._pool:
            self._resolve_pool(row)
        if kind == 'combat_setup':
            self._reset_combat()
            self._guilty = {c['instance_id']: c['custom_fields']['combatsSeen'] for c in _deck(row)
                            if c['entry'] == 'GUILTY'}
        elif kind == 'combat_won' and self._guilty:
            remaining = {c['instance_id']: c['custom_fields']['combatsSeen'] for c in _deck(row)
                         if c['entry'] == 'GUILTY'}
            for iid, prior in self._guilty.items():
                if prior == 4 and iid not in remaining:
                    self._mark('GUILTY', 'gone_after_fifth', seq)
                elif remaining.get(iid) == prior + 1:
                    self._mark('GUILTY', 'counter_increment', seq)
            self._guilty.clear()
        if kind == 'run_decision' and not row['payload']['observation']['in_combat']:
            self._quest_fields(row)
        if kind == 'player_choice_received' and row['payload'].get('choice_type') == 'DeckCard':
            self._deck_choice(row)
            return
        snapshot = row.get('state_snapshot') or {}
        combat = snapshot.get('combat_state')
        if not combat or not combat.get('players'):
            return
        player = combat['players'][0]
        piles = player['piles']
        if self._void:
            key, energy = self._void
            self._void = None
            if player['energy'] == energy - 1 and _contains(piles['Hand'], key):
                self._mark('VOID', 'draw_energy_minus_one', seq)
        if self._debuff:
            self._resolve_debuff(row, combat)
        if self._paid:
            key, pile = self._paid
            self._paid = None
            if _contains(piles[pile], key):
                self._mark(key[0], 'paid_to_' + pile.lower(), seq)
                if key[0] == 'ENTHRALLED':
                    self._unlocked_turn = player['turn_number']
        if self._gold is not None and any(s['model'] == 'CARD.DEBT' and s['signal'] == 'hand_end'
                                          for s in row.get('model_signals', ())):
            after = snapshot['run_state']['players'][0]['gold']
            if self._gold > 0 and after == max(0, self._gold - 10):
                self._mark('DEBT', 'lost_ten' if self._gold >= 10 else 'lost_remainder', seq)
            self._gold = None
        if kind == 'combat_setup':
            self._opening = {_key(c): i for i, c in enumerate(piles['Draw'])
                             if c['entry'] in ('FOLLY', 'WRITHE') and 'Innate' in c['keywords']}
        elif (kind == 'run_decision' and self._starts == 3 and self._play_turn == player['turn_number']
              and any(c['entry'] == 'NORMALITY' for c in piles['Hand'])):
            self._thresholds.add(seq)
        elif kind == 'player_ended_turn':
            hand = piles['Hand']
            self._end_hand = {_key(c): c['should_retain_this_turn'] and 'Retain' in c['keywords'] for c in hand}
            if any(c['entry'] == 'DEBT' for c in hand):
                self._gold = snapshot['run_state']['players'][0]['gold']
            if (self._starts == 3 and self._play_turn == player['turn_number'] and any(c['entry'] == 'NORMALITY' for c in hand)
                    and any('Unplayable' not in c['keywords'] and c['energy_cost']['amount_to_spend'] == 0
                            and c['star_cost']['current'] <= 0 for c in hand)):
                self._mark('NORMALITY', 'end_after_three_zero_cost_left', seq)
            self._starts = 0
            self._unlocked_turn = None
        elif kind == 'turn_ended' and self._end_hand:
            for key, retained in self._end_hand.items():
                if key[0] in _RETAIN and retained and _contains(piles['Hand'], key):
                    self._mark(key[0], 'retained_at_switch', seq)
                if key[0] in _INERT and _contains(piles['Discard'], key):
                    self._mark(key[0], 'discarded_at_switch', seq)
            self._end_hand.clear()
            self._gold = None
        elif kind == 'player_choice_received':
            self._knowledge_choice(row, combat)
        elif kind == 'action_resumed_after_choice' and self._choice and self._choice[0] == 'pending_dominion':
            if row['payload']['action'].get('last_involved_model') == _DOMINION:
                self._choice = 'dominion', *self._choice[1:]
        elif kind == 'combat_history_entry':
            self._history(row, combat, player)

    def _history(self, row, combat, player):
        h, seq = row['payload']['history_entry'], row['seq']
        event, piles = h['entry_type'], player['piles']
        if self._choice or self._curse or event == 'MonsterPerformedMoveEntry':
            self._knowledge_result(h, seq)
        if event == 'CardDrawnEntry':
            self._draws += 1
            card = h['card']
            if not card:
                return
            if card['entry'] == 'VOID' and player['energy'] > 0:
                self._void = _key(card), player['energy']
            if self._opening and h['from_hand_draw'] and h['round_number'] == 1:
                index = self._opening.pop(_key(card), None)
                if index is not None and index >= self._draws and _contains(piles['Hand'], _key(card)):
                    self._mark(card['entry'], 'innate_draw_advanced', seq)
        elif event == 'CardExhaustedEntry':
            card = h['card']
            if (card and card['entry'] in _ETHEREAL and 'Ethereal' in card['keywords']
                    and combat['ending_player_turn_phase_one'] and _key(card) in self._end_hand
                    and _contains(piles['Exhaust'], _key(card))):
                self._mark(card['entry'], 'ethereal_end_exhaust', seq)
        elif event == 'CardPlayStartedEntry' and h.get('current_side') == 'Player':
            if self._play_turn != player['turn_number']:
                self._play_turn = player['turn_number']
                self._starts = 0
            self._starts += 1
        elif event == 'CardPlayFinishedEntry' and h.get('current_side') == 'Player':
            play = h['card_play']
            if play['is_auto_play']:
                return
            name = play['card_id'].removeprefix('CARD.')
            if (self._unlocked_turn == player['turn_number'] and name != 'ENTHRALLED'
                    and not any(c['entry'] == 'ENTHRALLED' for c in piles['Hand'])):
                self._mark('ENTHRALLED', 'other_manual_after_discard', seq)
            if name in _PAID and (play['resources']['energy_spent'], play['result_pile']) == _PAID[name]:
                self._paid = (name, play['card_instance_id']), play['result_pile']
        elif event == 'DamageReceivedEntry' and self._end_hand and h.get('card_source_id'):
            name = h['card_source_id'].removeprefix('CARD.')
            key = name, h['card_source_instance_id']
            if (name in _DAMAGE and key in self._end_hand and _contains(piles['Play'], key)
                    and h['receiver_combat_id'] == player['creature_combat_id']
                    and h['damage_result']['unblocked_damage'] > 0):
                self._mark(name, 'self_damage', seq)
                if name == 'REGRET' and h['damage_result']['unblocked_damage'] == len(self._end_hand):
                    self._mark(name, 'initial_hand_damage', seq)
        elif event == 'PowerReceivedEntry' and h['power_id'] in _DEBUFF and self._end_hand:
            name = _DEBUFF[h['power_id']]
            if (h['amount'] == 1 and h['actor']['is_player'] and h['applier_combat_id'] is None
                    and any(c['entry'] == name and _key(c) in self._end_hand for c in piles['Play'])):
                self._debuff = name, h['power_instance_id']

    def _resolve_debuff(self, row, combat):
        # PowerReceivedEntry precedes both the stack update and SkipNextDurationTick.
        name, iid = self._debuff
        self._debuff = None
        if any(s['model'] == 'CARD.' + name and s['signal'] == 'hand_end' for s in row.get('model_signals', ())):
            for creature in combat['creatures']:
                if creature['is_player']:
                    for p in creature['powers']:
                        if p['instance_id'] == iid and p['skip_next_duration_tick'] and p['amount'] > 0:
                            self._mark(name, 'debuff_skip_set' if p['amount'] == 1 else 'stack_with_skip', row['seq'])

    def _knowledge_choice(self, row, combat):
        self._choice = self._curse = None
        audit, payload = row.get('oracle_audit') or {}, row['payload']
        if (audit.get('source') != 'FromChooseACardScreen' or audit.get('options') != 2
                or payload.get('indexes') not in ([0], [1]) or audit.get('selected') != payload['indexes']):
            return
        slot = payload['indexes'][0]
        if combat['current_side'] == 'Enemy' and combat['encounter_id'] == 'ENCOUNTER.KNOWLEDGE_DEMON_BOSS' and self._cycle < 3:
            dread = row['state_snapshot']['run_state']['game_mode'] == 'Dread'
            offers = (('DISINTEGRATION', (8 if dread else 6) + self._cycle), _OTHER[self._cycle])
            self._choice = 'boss', *offers[slot]
        elif (combat['current_side'] == 'Player' and combat.get('dominion_id') == _DOMINION
              and combat['players'][0]['turn_number'] == 1):
            self._choice = 'pending_dominion', *(('SLOTH', 3), ('AMNESIA', 1))[slot]

    def _knowledge_result(self, h, seq):
        # A choice alone, an unrelated power, or a later identical power isn't OnChosen.
        choice, curse = self._choice, self._curse
        self._choice = self._curse = None
        if (h['entry_type'] == 'MonsterPerformedMoveEntry' and h.get('monster_id') == 'MONSTER.KNOWLEDGE_DEMON'
                and h['move']['id'] == 'CURSE_OF_KNOWLEDGE_MOVE'):
            self._cycle += 1
            if curse:
                self._mark(curse, 'boss_choice_' + str(self._cycle), seq)
        if choice and h['entry_type'] == 'PowerReceivedEntry':
            source, name, amount = choice
            if (h['power_id'] == 'POWER.' + name + '_POWER' and h['amount'] == amount
                    and h['actor']['is_player'] and h['applier_combat_id'] == h['actor']['combat_id']):
                if source == 'boss':
                    self._curse = name
                elif source == 'dominion':
                    self._mark(name, 'dominion_choice', seq)

    def _deck_choice(self, row):
        # CardModel.cs:843–849. The recorder retains option COUNT, not the
        # candidate list. Require the exact complement and actual removals.
        audit = row.get('oracle_audit') or {}
        source = audit.get('source')
        if source not in ('FromDeckGeneric', 'FromDeckForTransformation'):
            return
        deck = _deck(row)
        eternal = {_key(c) for c in deck if 'Eternal' in c['keywords']}
        selected = {(c['card_id'].removeprefix('CARD.'), c['card_instance_id']) for c in row['payload']['deck_cards']}
        if (eternal and selected and audit['options'] == len(deck) - len(eternal)
                and selected <= {_key(c) for c in deck} - eternal):
            self._pool = source, eternal, selected, len(deck)

    def _resolve_pool(self, row):
        source, eternal, selected, size = self._pool
        self._pool = None
        remove = source == 'FromDeckGeneric'
        relic = 'RELIC.EMPTY_CAGE' if remove else 'RELIC.ASTROLABE'
        if not any(s['model'] == relic and s['signal'] == 'obtained' for s in row.get('model_signals', ())):
            return
        after = {_key(c) for c in _deck(row)}
        if len(after) == size - (len(selected) if remove else 0) and eternal <= after and selected.isdisjoint(after):
            for name, _ in eternal:
                self._mark(name, 'eternal_removal_pool' if remove else 'eternal_transform_pool', row['seq'])

    def _quest_fields(self, row):
        # These fields aren't in Lean's deck projection. Join them by native
        # sequence to the exact decision *before* travel / opening the chest.
        for card in _deck(row):
            if card['entry'] == 'DOWSING' and card['custom_fields']['roomsEntered'] == 3:
                self._dowsing_ready.add(row['seq'])
            elif card['entry'] == 'SPOILS_MAP' and row['payload']['observation']['room_kind'] == 'Treasure':
                info = card['custom_fields']
                coord = info.get('SpoilsCoord')
                if coord:
                    self._spoils[row['seq']] = info['spoilsActIndex'], coord['col'], coord['row']

    def _menus(self, before, after, action, seq):
        # A change in legal actions, not a claim about the unique cause of it.
        if (before['phase'] != 'combat' or after['phase'] != 'combat'
                or before['combat_index'] != after['combat_index']
                or not all(any(a['kind'] == 'end_turn' for a in v['legal']) for v in (before, after))):
            return
        left, = before['state']['players'].values()
        right, = after['state']['players'].values()
        if left['turn_number'] != right['turn_number']:
            return
        old = {a['combat_card_index'] for a in before['legal'] if a['kind'] == 'play_card'}
        new = {a['combat_card_index'] for a in after['legal'] if a['kind'] == 'play_card'}
        stayed = {i for i, name, _ in left['piles']['Hand'] if name != 'ENTHRALLED'}
        stayed.intersection_update(i for i, name, _ in right['piles']['Hand'] if name != 'ENTHRALLED')
        if action['entry'] == 'ENTHRALLED' and old == {action['combat_card_index']} and stayed & new:
            self._mark('ENTHRALLED', 'only_self_then_peer_legal', seq)
        if seq in self._thresholds and not new and stayed & old:
            self._mark('NORMALITY', 'third_then_no_legal_play', seq)

    def finish(self, frames: list[dict], *, battle: bool):
        if battle:
            return
        for prev, frame in pairwise(frames):
            before, after = prev['observed'], frame['observed']
            action, seq = frame['action'] or {}, frame['seq']
            kind = action.get('kind')
            if kind == 'play_card' and (seq in self._thresholds or action['entry'] == 'ENTHRALLED'):
                self._menus(before, after, action, seq)
            if kind not in ('rest', 'select_map_node', 'choose_event_option', 'open_chest'):
                continue
            left, right = before['state'].get('player'), after['state'].get('player')
            if not left or not right:
                continue
            old, new = left['deck'], right['deck']
            if after['phase'] == 'rest' and _count(new, 'BYRDONIS_EGG') and any(
                    a['kind'] == 'rest' and a['option'] == 'HATCH' for a in after['legal']):
                self._mark('BYRDONIS_EGG', 'hatch_offered', seq)
            if (kind == 'rest' and action['option'] == 'HATCH' and action in before['legal']
                    and _count(old, 'BYRDONIS_EGG') == _count(new, 'BYRDONIS_EGG') + 1
                    and _count(right['relics'], 'BYRDPIP') == _count(left['relics'], 'BYRDPIP') + 1):
                self._mark('BYRDONIS_EGG', 'hatched_byrdpip', seq)
            elif kind == 'select_map_node' and action['point_type'] == 'Unknown':
                if (_count(old, 'DOWSING') == _count(new, 'DOWSING') + 1
                        and _count(new, 'ABUNDANCE') == _count(old, 'ABUNDANCE') + 1):
                    self._mark('DOWSING', 'unknown_to_abundance', seq)
                    if prev['seq'] in self._dowsing_ready and _count(old, 'DOWSING') == 1:
                        self._mark('DOWSING', 'fourth_unknown_transform', seq)
                if after['act'] == 2 and after.get('event') == 'WAR_HISTORIAN_REPY' and _count(old, 'LANTERN_KEY'):
                    self._mark('LANTERN_KEY', 'unknown_to_repy', seq)
            elif (kind == 'choose_event_option' and before.get('event') == 'WAR_HISTORIAN_REPY'
                  and _count(old, 'LANTERN_KEY') == _count(new, 'LANTERN_KEY') + 1):
                self._mark('LANTERN_KEY', 'spent_at_repy', seq)
            elif (kind == 'open_chest' and before['act'] == 1 and before['phase'] == 'treasure'
                  and _count(old, 'SPOILS_MAP') == _count(new, 'SPOILS_MAP') + 1 and right['gold'] - left['gold'] >= 600):
                # Includes ordinary chest gold; not an isolated +600 delta.
                self._mark('SPOILS_MAP', 'spent_chest_gain_ge600', seq)
                mark = self._spoils.get(prev['seq'])
                if (mark and _count(old, 'SPOILS_MAP') == 1
                        and mark == (before['act'], before['coord']['col'], before['coord']['row'])):
                    self._mark('SPOILS_MAP', 'spent_at_mark', seq)
