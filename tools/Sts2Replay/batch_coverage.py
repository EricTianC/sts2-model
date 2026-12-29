"""Single-pass semantic trace coverage with reached and verified prefix snapshots."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

if __package__:
    from . import oracle_audit, protocol, recording
else:
    import oracle_audit
    import protocol
    import recording

Record = dict[str, Any]

BOUNDARY_FLAGS: tuple[str, ...] = (
    "hand_full_10",
    "deck_reshuffled",
    "card_exhausted",
    "card_discarded",
    "card_generated",
    "choice_executed",
    "choice_skipped",
    "block_broken",
    "player_low_hp",
    "player_died",
    "death_prevented",
    "osty_died_or_revived",
    "enemy_spawned",
    "negative_power",
    "multi_turn_5plus",
)

OBSERVED_BUCKETS = (
    "cards_played_base",
    "cards_played_upgraded",
    "potions_used",
    "relics_present",
    "relics_counter_changed",
    "powers_observed",
    "monsters_encountered",
    "monster_moves_executed",
    "encounters_seen",
    "rng_streams_consumed",
    "boundary_flags",
)


def _choice_is_empty(payload: Record) -> bool:
    for key in ("combat_cards", "canonical_cards", "deck_cards", "mutable_cards"):
        vals = payload.get(key)
        if isinstance(vals, list) and len(vals) > 0:
            return False
    idxs = payload.get("indexes")
    if isinstance(idxs, list) and len(idxs) > 0 and idxs != [-1]:
        return False
    return True


def empty_coverage() -> Record:
    out: Record = {k: [] for k in OBSERVED_BUCKETS}
    out["unplayed_targets"] = []
    out["choice_steps_executed"] = 0
    out["combat_ended"] = False
    return out


def _scan_trace_coverage(
    trace_path: Path,
    combat_index: int = 1,
    *,
    spec: Record | None = None,
    cutoffs: set[int] | None = None,
    audit: oracle_audit.TraceAudit | None = None,
) -> tuple[Record, dict[int, Record]]:
    """Extract semantic coverage in one trace pass, snapshotting at requested row cutoffs."""
    cards_played_base: set[str] = set()
    cards_played_upgraded: set[str] = set()
    potions_used: set[str] = set()
    relics_present: set[str] = set()
    relics_counter_changed: set[str] = set()
    powers_observed: set[str] = set()
    monsters_encountered: set[str] = set()
    monster_moves_executed: set[str] = set()
    encounters_seen: set[str] = set()
    rng_streams_consumed: set[str] = set()
    boundary_flags: set[str] = set()
    choice_steps_executed = 0

    initial_rng: dict[str, int] = {}
    initial_relic_state: dict[str, tuple[Any, Any, Any]] = {}
    initial_enemy_ids: set[int] | None = None
    combat_started_seen = False
    combat_ended = False
    prev_pile_counts: dict[str, tuple[int, int]] = {}
    prev_player_hp: dict[int, int] = {}
    prev_osty_alive: dict[str, bool] = {}
    base_run_state: Record | None = None
    requested: set[str] = set()
    if isinstance(spec, dict):
        for item in spec.get("draw_order") or []:
            if isinstance(item, str) and item.strip():
                requested.add(item.strip().upper())
            elif isinstance(item, dict) and item.get("entry"):
                requested.add(str(item["entry"]).strip().upper())
        for item in spec.get("prefer_entries") or []:
            if isinstance(item, str) and item.strip():
                requested.add(item.strip().upper())

    def snapshot() -> Record:
        executed = cards_played_base | cards_played_upgraded | potions_used
        out: Record = {
            "cards_played_base": sorted(cards_played_base),
            "cards_played_upgraded": sorted(cards_played_upgraded),
            "potions_used": sorted(potions_used),
            "relics_present": sorted(relics_present),
            "relics_counter_changed": sorted(relics_counter_changed),
            "powers_observed": sorted(powers_observed),
            "monsters_encountered": sorted(monsters_encountered),
            "monster_moves_executed": sorted(monster_moves_executed),
            "encounters_seen": sorted(encounters_seen),
            "rng_streams_consumed": sorted(rng_streams_consumed),
            "boundary_flags": sorted(boundary_flags),
            "unplayed_targets": sorted(requested - executed),
            "choice_steps_executed": choice_steps_executed,
            "combat_ended": combat_ended,
        }
        return out

    pending_cutoffs = sorted(
        c for c in (cutoffs or ()) if isinstance(c, int) and not isinstance(c, bool) and c > 0
    )
    snapshots: dict[int, Record] = {}
    cutoff_idx = 0
    last_seq = 0
    first, last = recording.combat_bounds(trace_path, combat_index)

    # The combat prefix is the comparison domain, not the evidence domain:
    # pre-combat choices and trailing recording errors must also be observed.
    lines = (recording.recording_lines(trace_path) if audit is not None
             else recording.recording_range(trace_path, first, last))
    for raw in lines:
        row = json.loads(raw)
        if audit is not None:
            audit.observe(row)
            if not first <= row["seq"] <= last:
                continue
        row_seq = row.get("seq")
        if isinstance(row_seq, bool) or not isinstance(row_seq, int):
            row_seq = last_seq + 1
        last_seq = row_seq
        while cutoff_idx < len(pending_cutoffs) and pending_cutoffs[cutoff_idx] < row_seq:
            snapshots[pending_cutoffs[cutoff_idx]] = snapshot()
            cutoff_idx += 1
        kind = row["event_kind"]
        if kind == "combat_ended":
            combat_ended = True
        payload = row.get("payload") or {}
        snap = row.get("state_snapshot")
        if isinstance(snap, dict):
            rs = snap.get("run_state")
            if isinstance(rs, dict):
                if rs.get("run_state_mode") in (None, "full"):
                    base_run_state = rs
                else:
                    snap = protocol.normalize_snapshot(snap, base_run_state)

        if kind in ("combat_began", "turn_started") and not combat_started_seen and isinstance(snap, dict):
            cs_start = snap.get("combat_state")
            if isinstance(cs_start, dict):
                initial_enemy_ids = {
                    int(cr["combat_id"])
                    for cr in cs_start.get("creatures", [])
                    if cr.get("combat_id") is not None and not cr.get("is_player") and not cr.get("is_pet")
                }
                combat_started_seen = True

        if kind == "combat_setup":
            enc_id = payload.get("encounter_id") or payload.get("id")
            if isinstance(enc_id, str) and enc_id:
                encounters_seen.add(enc_id.removeprefix("ENCOUNTER."))
            if isinstance(snap, dict):
                for p in snap.get("run_state", {}).get("players", []):
                    for r in p.get("relics", []):
                        r_entry = r.get("entry") or str(r.get("id", "")).removeprefix("RELIC.")
                        if r_entry:
                            relics_present.add(r_entry)
                            initial_relic_state[r_entry] = (
                                r.get("display_amount"),
                                r.get("is_used_up"),
                                r.get("status"),
                            )
                rngs = snap.get("run_state", {}).get("run_rng_set", {}).get("rngs", {})
                for name, st in rngs.items():
                    if isinstance(st, dict) and "counter" in st:
                        initial_rng[name] = int(st["counter"])
                cs0 = snap.get("combat_state")
                if isinstance(cs0, dict) and initial_enemy_ids is None:
                    eids0 = {
                        int(cr["combat_id"])
                        for cr in cs0.get("creatures", [])
                        if cr.get("combat_id") is not None and not cr.get("is_player") and not cr.get("is_pet")
                    }
                    if eids0:
                        initial_enemy_ids = eids0

        if kind == "action_before_execute":
            action = payload.get("action") or {}
            cls = action.get("action_class")
            if cls == "PlayCardAction":
                c_entry = str(action.get("card_model_id", "")).removeprefix("CARD.")
                upg = int(action.get("card_upgrade_level") or 0)
                if not upg and isinstance(action.get("card_snapshot"), dict):
                    upg = int(action["card_snapshot"].get("current_upgrade_level") or 0)
                if not upg and isinstance(snap, dict):
                    cci = action.get("combat_card_index")
                    for pl in snap.get("combat_state", {}).get("players", []):
                        for c in pl.get("piles", {}).get("Hand", []):
                            if c.get("combat_card_index") == cci:
                                upg = int(c.get("current_upgrade_level") or 0)
                                break
                if c_entry:
                    if upg > 0:
                        cards_played_upgraded.add(c_entry)
                    else:
                        cards_played_base.add(c_entry)
            elif cls == "UsePotionAction":
                p_entry = str(action.get("potion_model_id") or "").removeprefix("POTION.")
                if not p_entry and isinstance(snap, dict):
                    slot = action.get("potion_index")
                    for rp in snap.get("run_state", {}).get("players", []):
                        slots = rp.get("potion_slots") or []
                        if isinstance(slot, int) and 0 <= slot < len(slots):
                            p_entry = str(slots[slot].get("entry") or slots[slot].get("id") or "").removeprefix("POTION.")
                if p_entry:
                    potions_used.add(p_entry)

        elif kind == "player_choice_received":
            choice_steps_executed += 1
            if _choice_is_empty(payload):
                boundary_flags.add("choice_skipped")
            else:
                boundary_flags.add("choice_executed")

        elif kind == "combat_history_entry":
            he = payload.get("history_entry") or {}
            etype = he.get("entry_type")
            p_id = he.get("power_id")
            if isinstance(p_id, str) and p_id:
                powers_observed.add(p_id.removeprefix("POWER."))
            if etype == "CardPlayStartedEntry":
                cp = he.get("card_play") or {}
                c_entry = str(cp.get("card_id") or "").removeprefix("CARD.")
                if c_entry:
                    if int(cp.get("card_upgrade_level") or 0) > 0:
                        cards_played_upgraded.add(c_entry)
                    else:
                        cards_played_base.add(c_entry)
            elif etype == "PotionUsedEntry":
                p_entry = str(he.get("potion_id") or "").removeprefix("POTION.")
                if p_entry:
                    potions_used.add(p_entry)
            elif etype == "MonsterPerformedMoveEntry":
                m_entry = str(he.get("monster_id") or "").removeprefix("MONSTER.")
                mv_id = str((he.get("move") or {}).get("id") or "")
                if m_entry and mv_id:
                    monster_moves_executed.add(f"{m_entry}:{mv_id}")
            elif etype == "CardExhaustedEntry":
                boundary_flags.add("card_exhausted")
            elif etype == "CardDiscardedEntry":
                boundary_flags.add("card_discarded")
            elif etype == "CardGeneratedEntry":
                boundary_flags.add("card_generated")
            elif etype == "DamageReceivedEntry":
                dr = he.get("damage_result") or {}
                if dr.get("was_block_broken"):
                    boundary_flags.add("block_broken")
                rcid = he.get("receiver_combat_id")
                unblocked = int(dr.get("unblocked_damage") or 0)
                if rcid is not None and int(rcid) in prev_player_hp and unblocked >= prev_player_hp[int(rcid)] > 0:
                    cs_now = snap.get("combat_state") if isinstance(snap, dict) else None
                    if isinstance(cs_now, dict):
                        for cr in cs_now.get("creatures", []):
                            if cr.get("combat_id") == rcid and cr.get("is_player") and cr.get("is_alive") and int(cr.get("current_hp") or 0) > 0:
                                boundary_flags.add("death_prevented")
            elif etype == "CreatureAttackedEntry":
                for dr in he.get("damage_results") or []:
                    if isinstance(dr, dict) and dr.get("was_block_broken"):
                        boundary_flags.add("block_broken")

        if isinstance(snap, dict):
            for rp in snap.get("run_state", {}).get("players", []):
                for r in rp.get("relics", []):
                    r_entry = r.get("entry") or str(r.get("id", "")).removeprefix("RELIC.")
                    if not r_entry:
                        continue
                    relics_present.add(r_entry)
                    cur_r_st = (r.get("display_amount"), r.get("is_used_up"), r.get("status"))
                    if r_entry in initial_relic_state and cur_r_st != initial_relic_state[r_entry]:
                        relics_counter_changed.add(r_entry)

            cs = snap.get("combat_state")
            if isinstance(cs, dict):
                round_num = int(cs.get("round_number") or 0)
                if round_num >= 5:
                    boundary_flags.add("multi_turn_5plus")
                for cr in cs.get("creatures", []):
                    mid = str(cr.get("model_id", ""))
                    if mid.startswith("MONSTER."):
                        monsters_encountered.add(mid.removeprefix("MONSTER."))
                    mon = cr.get("monster")
                    if isinstance(mon, dict) and mon.get("spawned_this_turn") and round_num >= 2:
                        boundary_flags.add("enemy_spawned")
                    if (
                        initial_enemy_ids is not None
                        and cr.get("combat_id") is not None
                        and not cr.get("is_player")
                        and not cr.get("is_pet")
                        and int(cr["combat_id"]) not in initial_enemy_ids
                    ):
                        boundary_flags.add("enemy_spawned")
                    if cr.get("is_player"):
                        cur_hp = int(cr.get("current_hp") or 0)
                        max_hp = int(cr.get("max_hp") or 0)
                        cid = cr.get("combat_id")
                        if not cr.get("is_alive", True) or cur_hp <= 0:
                            boundary_flags.add("player_died")
                        elif max_hp > 0 and cur_hp * 4 <= max_hp:
                            boundary_flags.add("player_low_hp")
                        if cid is not None:
                            if int(cid) in prev_player_hp and prev_player_hp[int(cid)] <= 0 and cur_hp > 0 and cr.get("is_alive"):
                                boundary_flags.add("death_prevented")
                            prev_player_hp[int(cid)] = cur_hp
                    elif cr.get("is_pet") and not cr.get("is_alive", True):
                        boundary_flags.add("osty_died_or_revived")
                    for pw in cr.get("powers", []):
                        pe = pw.get("entry") or str(pw.get("id", "")).removeprefix("POWER.")
                        if pe:
                            powers_observed.add(pe)
                        amt = pw.get("amount")
                        if isinstance(amt, int) and amt < 0:
                            boundary_flags.add("negative_power")

                for pl in cs.get("players", []):
                    pid_key = str(pl.get("player_net_id") or pl.get("slot_index") or "0")
                    piles = pl.get("piles") or {}
                    hand_len = len(piles.get("Hand") or [])
                    draw_len = len(piles.get("Draw") or [])
                    disc_len = len(piles.get("Discard") or [])
                    exh_len = len(piles.get("Exhaust") or [])
                    if hand_len >= 10:
                        boundary_flags.add("hand_full_10")
                    if exh_len > 0:
                        boundary_flags.add("card_exhausted")
                    if pid_key in prev_pile_counts:
                        prev_draw, prev_disc = prev_pile_counts[pid_key]
                        if prev_disc > 0 and disc_len == 0 and draw_len > prev_draw:
                            boundary_flags.add("deck_reshuffled")
                    prev_pile_counts[pid_key] = (draw_len, disc_len)
                    if pl.get("osty_combat_id") is not None or pid_key in prev_osty_alive:
                        cur_osty = bool(pl.get("is_osty_alive"))
                        if pid_key in prev_osty_alive and prev_osty_alive[pid_key] != cur_osty:
                            boundary_flags.add("osty_died_or_revived")
                        prev_osty_alive[pid_key] = cur_osty

            rngs = snap.get("run_state", {}).get("run_rng_set", {}).get("rngs", {})
            for name, st in rngs.items():
                if isinstance(st, dict) and name in initial_rng and int(st.get("counter", 0)) > initial_rng[name]:
                    rng_streams_consumed.add(name)

        while cutoff_idx < len(pending_cutoffs) and pending_cutoffs[cutoff_idx] <= row_seq:
            snapshots[pending_cutoffs[cutoff_idx]] = snapshot()
            cutoff_idx += 1

    while cutoff_idx < len(pending_cutoffs):
        snapshots[pending_cutoffs[cutoff_idx]] = snapshot()
        cutoff_idx += 1
    return snapshot(), snapshots


def extract_trace_coverage(
    trace_path: Path,
    combat_index: int = 1,
    *,
    spec: Record | None = None,
) -> Record:
    """Extract observed semantic execution coverage, monster moves, relic counter changes, and 15 boundary flags."""
    coverage, _ = _scan_trace_coverage(trace_path, combat_index, spec=spec)
    return coverage


def trace_coverage_layers(
    trace_path: Path,
    diff_report: Record | None,
    *,
    spec: Record | None = None,
    audit: oracle_audit.TraceAudit | None = None,
) -> Record:
    """Return Oracle, last-compared (reached), and consecutive-verified prefix coverage from one trace pass."""
    frames_raw = diff_report.get("frames") if isinstance(diff_report, dict) else None
    reached_seq = verified_seq = None
    verified_prefix = True
    if isinstance(frames_raw, list):
        for frame in frames_raw:
            if not isinstance(frame, dict) or isinstance(frame.get("seq"), bool) or not isinstance(frame.get("seq"), int):
                break
            reached_seq = frame["seq"]
            if verified_prefix:
                if frame.get("differences"):
                    verified_prefix = False
                else:
                    verified_seq = reached_seq
    cutoffs = {seq for seq in (reached_seq, verified_seq) if seq is not None and seq > 0}
    full, snapshots = _scan_trace_coverage(trace_path, 1, spec=spec, cutoffs=cutoffs, audit=audit)

    def layer(seq: int | None) -> Record:
        if seq is None or seq <= 0:
            return empty_coverage()
        return snapshots[seq] if seq in snapshots else empty_coverage()

    return {
        "coverage": full,
        "reached_coverage": layer(reached_seq),
        "verified_coverage": layer(verified_seq),
    }
