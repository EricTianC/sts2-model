"""Instance-level observations inside an admitted native replay prefix.

PowerCmd.Apply logs *after* installation, ModifyAmount logs *before* SetAmount.
Require both the receipt and the corresponding snapshot/signal, not a difference
between decisions. A receipt does not identify the card or the caller of ModifyAmount.
"""
from __future__ import annotations

from functools import cache

from . import scenario_spec


# Only these AfterSideTurnEnd(Enemy) implementations call TickDownDuration.
_DURATION = {'WEAK_POWER', 'VULNERABLE_POWER', 'FRAIL_POWER'}
_Key = tuple[int, str, int]  # combat owner, power entry, mutable instance


@cache
def _temporary_stats() -> dict[str, str]:
    bases = {f'Temporary{stat}Power': stat.upper() + '_POWER'
             for stat in ('Strength', 'Dexterity', 'Focus', 'Thorns')}
    return {name: bases[p['directBase']] for name, p in scenario_spec.load_catalog()['powers'].items()
            if p['directBase'] in bases}


def _living(creatures, owner):
    return next((c for c in creatures if c['combat_id'] == owner and c['is_alive']), None)


def _power(actor, name, iid):
    return next((p for p in actor['powers'] if p['instance_id'] == iid and p['entry'] == name
                 and p['owner_combat_id'] == actor['combat_id']), None)


def _signal(row, name, signal):
    model = 'POWER.' + name
    return any(s['model'] == model and s['signal'] == signal for s in row.get('model_signals', ()))


class PowerFacets:
    """One collector per trace. Evidence seq is the last row needed for the observation."""

    def __init__(self):
        self.first: dict[tuple[str, str], int] = {}
        self._reset()

    def _reset(self, combat=None):
        self._combat = combat
        self._installed: set[_Key] = set()
        self._vacant: dict[tuple[int, str], int] = {}
        self._armed: dict[_Key, tuple[int, int]] = {}
        self._previous = ()
        self._pending = None
        self._poison_hit = None

    def row(self, row: dict):
        kind = row['event_kind']
        if kind in ('combat_setup', 'combat_ended', 'combat_cleanup', 'room_exited'):
            self._reset()
            return
        cs = (row.get('state_snapshot') or {}).get('combat_state')
        if not cs or not cs.get('creatures') or cs['is_ending'] or not (cs['is_in_progress'] or cs['is_starting']):
            if self._combat is not None:
                self._reset()
            return
        if cs['combat_id'] != self._combat:
            self._reset(cs['combat_id'])
        # Only touch power lists for a receipt, its immediate successor, removal,
        # a duration boundary or a candidate poison hit. Never walk players/piles.
        if self._pending:
            self._confirm(row, cs, *self._pending)
            self._pending = None
        if kind == 'turn_ended' and self._armed and cs['current_side'] == 'Player':
            for (owner, name, iid), (amount, turn) in self._armed.items():
                actor = _living(cs['creatures'], owner)
                p = actor and _power(actor, name, iid)
                if (p and cs['round_number'] == turn + 1 and p['amount'] == amount
                        and not p['skip_next_duration_tick']):
                    self.first.setdefault((name, 'duration_skip'), row['seq'])
            self._armed.clear()
        h = row['payload']['history_entry'] if kind == 'combat_history_entry' else None
        receipt = h if h and h['entry_type'] == 'PowerReceivedEntry' and h['amount'] else None
        reversal = None
        if cs['is_in_progress'] and row.get('model_signals'):
            removed = {s['model'][6:] for s in row['model_signals']
                       if s['signal'] == 'removed' and s['model'].startswith('POWER.')}
            if removed:
                reversal = self._removals(row, cs, removed, receipt)
        if receipt:
            self._receive(row, cs, receipt, reversal)
        self._poison_hit = None
        if h and h['entry_type'] == 'DamageReceivedEntry' and h['dealer_combat_id'] is None:
            self._damage(row, cs, h)
        self._previous = cs['creatures']

    def _removals(self, row, cs, removed, receipt):
        # Signals only name the model. Require disappearance on the same living
        # owner, not death, escape or the end-of-combat sweep.
        reversal = None
        for old in self._previous:
            if not old['is_alive']:
                continue
            owner = old['combat_id']
            surviving = None
            for p in old['powers']:
                name = p['entry']
                if name not in removed:
                    continue
                key = owner, name, p['instance_id']
                if key not in self._installed:
                    continue
                if surviving is None:
                    actor = _living(cs['creatures'], owner)
                    if not actor:
                        break
                    surviving = {(z['entry'], z['instance_id']) for z in actor['powers']}
                if (name, key[2]) in surviving:
                    continue
                self._installed.remove(key)
                self._armed.pop(key, None)
                if any((owner, n, i) in self._installed for n, i in surviving if n == name):
                    self.first.setdefault((name, 'sibling_survives'), row['seq'])
                else:
                    self._vacant[owner, name] = key[2]
                # Temporary*Power.AfterSideTurnEnd flashes, removes the wrapper,
                # then offsets its stat on the same owner with the opposite sign.
                if (receipt and receipt['actor']['combat_id'] == owner == receipt['applier_combat_id']
                        and _signal(row, name, 'flash') and _temporary_stats().get(name) == receipt['power_id'][6:]
                        and receipt['amount'] == (-p['amount'] if p['type'] == 'Buff' else p['amount'])):
                    reversal = name
        return reversal

    def _receive(self, row, cs, h, reversal):
        owner, name, iid = key = h['actor']['combat_id'], h['power_id'][6:], h['power_instance_id']
        actor = _living(cs['creatures'], owner)
        p = actor and _power(actor, name, iid)
        if not p or not p['amount'] or p['amount'] != h['power_current_amount']:
            return
        if key not in self._installed:
            if p['amount'] != h['amount'] or not _signal(row, name, 'applied'):
                return
            self._installed.add(key)
            self.first.setdefault((name, 'installed'), row['seq'])
            retired = self._vacant.pop((owner, name), None)
            if retired is not None and retired != iid:
                self.first.setdefault((name, 'reapplied'), row['seq'])
            for other in actor['powers']:
                if (other['entry'] == name and other['instance_id'] != iid
                        and (owner, name, other['instance_id']) in self._installed):
                    self.first.setdefault((name, 'parallel_instance'), row['seq'])
            if reversal:
                self.first.setdefault((reversal, 'temporary_reversal'), row['seq'])
            if name in _DURATION:
                self._pending = key, p, None, None, False
        elif cs['is_in_progress'] and not _signal(row, name, 'applied'):
            self._pending = key, p, h, reversal, self._poison_hit == key

    def _confirm(self, row, cs, key, old, h, reversal, poison_hit):
        owner, name, iid = key
        actor = _living(cs['creatures'], owner)
        if not actor or not cs['is_in_progress']:
            return
        p = _power(actor, name, iid)
        seq = row['seq']
        if h:
            before, delta = old['amount'], h['amount']
            after = before + delta
            grew = before * delta > 0
            if not _signal(row, name, 'stacked' if grew else 'amount_changed'):
                return
            if after == 0:
                if p or not _signal(row, name, 'removed'):
                    return
                self.first.setdefault((name, 'zero_from_positive' if before > 0 else 'zero_from_negative'), seq)
            elif not p or p['amount'] != after:
                return
            elif grew:
                # Instanced has no automatic stacking (e.g. Frantic Escape
                # directly modifies Sandpit). Per-applier stacking must agree.
                mode = old['instance_type']
                if mode == 'Instanced':
                    self.first.setdefault((name, 'instanced_growth'), seq)
                elif mode == 'None' or (mode == 'InstancedPerApplier'
                                        and old['applier_combat_id'] == h['applier_combat_id']):
                    self.first.setdefault((name, 'same_instance_gain' if delta > 0 else 'negative_stack'), seq)
            elif before * after < 0:
                self.first.setdefault((name, 'sign_flip'), seq)
            elif before < 0:
                self.first.setdefault((name, 'negative_recovery'), seq)
            else:
                self.first.setdefault((name, 'partial_loss'), seq)
            if reversal:
                self.first.setdefault((reversal, 'temporary_reversal'), seq)
            if before > 0 and delta < 0 and h['applier_combat_id'] is None:
                for s in row.get('model_signals', ()):
                    if s['model'] == h['power_id'] and s['signal'].startswith('AfterModifying'):
                        self.first.setdefault((name, 'spent:' + s['signal']), seq)
                if delta == -1:
                    self.first.setdefault((name, 'decrement'), seq)
                    if poison_hit:
                        self.first.setdefault((name, 'poison_hit_decrement'), seq)
                    if name in _DURATION and h['current_side'] == 'Enemy' and not old['skip_next_duration_tick']:
                        self.first.setdefault((name, 'duration_tick' if after else 'duration_expire'), seq)
        if name in _DURATION and p and actor['side'] == 'Player':
            if p['skip_next_duration_tick']:
                self._armed[key] = p['amount'], cs['round_number']
                self.first.setdefault((name, 'duration_armed'), seq)
            elif h and h['amount'] > 0 and not old['skip_next_duration_tick']:
                self.first.setdefault((name, 'duration_stack_unarmed'), seq)

    def _damage(self, row, cs, h):
        # PoisonPower.Trigger: no dealer/card, Unblockable | Unpowered. Restrict
        # to exact, unmodified damage. A lethal snapshot is not proof of removal.
        hit = h['damage_result']
        if h['card_source_id'] is not None or hit['value_props_int'] != 6:
            return
        owner = h['receiver_combat_id']
        old = _living(self._previous, owner)
        if not old or old['side'] != cs['current_side']:
            return
        for p in old['powers']:
            key = owner, 'POISON_POWER', p['instance_id']
            if p['entry'] != key[1] or key not in self._installed or hit['intended_hp_loss'] != p['amount']:
                continue
            actor = next((c for c in cs['creatures'] if c['combat_id'] == owner), None)
            now = actor and _power(actor, key[1], key[2])
            if (now and now['amount'] == p['amount'] and actor['current_hp'] == max(0, old['current_hp'] - p['amount'])):
                if actor['is_alive']:
                    self._poison_hit = key
                else:
                    self.first.setdefault((key[1], 'lethal_hit_at_poison_amount'), row['seq'])
