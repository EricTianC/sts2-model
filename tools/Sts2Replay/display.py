"""Pure display summaries for recorded events and snapshots (no model prediction)."""

from __future__ import annotations

from typing import Any

if __package__:
    from . import recording
else:
    import recording

Record = dict[str, Any]


def resolve_snapshot(event: Record, base_run_state: Record | None = None) -> Record:
    snapshot = event.get("state_snapshot") or {}
    if not isinstance(snapshot, dict):
        return {}
    run = snapshot.get("run_state")
    if not isinstance(run, dict) or run.get("run_state_mode") != "combat_dynamic":
        return snapshot
    if base_run_state is None:
        return snapshot
    return recording.merge_compact_snapshot(snapshot, base_run_state)


def summarize_event(event: Record, base_run_state: Record | None = None) -> Record:
    kind = event.get("event_kind")
    payload = event.get("payload") or {}
    snapshot = resolve_snapshot(event, base_run_state)
    cs = snapshot.get("combat_state") or {}
    run = snapshot.get("run_state") or {}
    summary: Record = {
        "seq": event.get("seq"),
        "combat_index": event.get("combat_index"),
        "event_kind": kind,
        "active_action_id": event.get("active_action_id"),
        "active_action_class": event.get("active_action_class"),
        "round_number": cs.get("round_number"),
        "current_side": cs.get("current_side"),
        "act_index": run.get("current_act_index"),
        "floor": run.get("total_floor"),
    }
    action = payload.get("action")
    if isinstance(action, dict):
        summary["action"] = {
            "action_id": action.get("action_id"),
            "action_class": action.get("action_class"),
            "owner_id": action.get("owner_id"),
            "state": action.get("state"),
            "card_model_id": action.get("card_model_id"),
            "combat_card_index": action.get("combat_card_index"),
            "target_id": action.get("target_id"),
            "potion_index": action.get("potion_index"),
        }
    if kind == "combat_setup":
        setup = payload if isinstance(payload, dict) else {}
        summary["encounter_id"] = setup.get("encounter_id") or cs.get("encounter_id")
        summary["is_weak"] = setup.get("is_weak")
        summary["spawns"] = len(setup.get("spawns") or [])
    elif kind in ("player_choice_received", "player_choice_reserved"):
        summary["choice"] = {
            "player_net_id": payload.get("player_net_id"),
            "choice_id": payload.get("choice_id"),
            "choice_type": payload.get("choice_type"),
            "indexes": payload.get("indexes"),
        }
    elif kind in ("reward_selected", "reward_resolved", "rewards_set_began"):
        summary["reward_set"] = payload.get("set_id") or payload.get("set_instance_id")
        summary["reward"] = payload.get("reward")
        summary["player_net_id"] = payload.get("player_net_id")
    elif kind.startswith("merchant_"):
        summary["merchant"] = {k: payload.get(k) for k in
                               ("player_net_id", "entry_class", "entry_id", "success", "cost", "gold") if k in payload}
    elif kind.startswith("rest_site_"):
        summary["rest_site"] = {k: payload.get(k) for k in
                                ("player_net_id", "option_class", "option_id", "success") if k in payload}
    elif kind.startswith("treasure_"):
        summary["treasure"] = {k: payload.get(k) for k in
                               ("round_index", "relic_ids", "results", "is_last_round") if k in payload}
    return summary


def summarize_queues(snapshot: Record) -> Record:
    queues = (snapshot or {}).get("action_queues") or {}
    players = queues.get("player_queues") or queues.get("queues") or []
    if isinstance(players, dict):
        players = list(players.values())
    rows = []
    for queue in players if isinstance(players, list) else []:
        if not isinstance(queue, dict):
            continue
        actions = queue.get("actions") or []
        rows.append({
            "owner_id": queue.get("owner_id"),
            "is_paused": queue.get("is_paused"),
            "actions": [
                {"action_id": a.get("action_id") or a.get("id"),
                 "action_class": a.get("action_class") or a.get("class"),
                 "state": a.get("state")}
                for a in actions if isinstance(a, dict)
            ],
        })
    return {
        "next_action_id": queues.get("next_action_id"),
        "current_action": queues.get("currently_running_action"),
        "queues": rows,
    }


def frame_view(event: Record, base_run_state: Record | None = None) -> Record:
    snapshot = resolve_snapshot(event, base_run_state)
    return {
        "seq": event.get("seq"),
        "event": summarize_event(event, base_run_state),
        "queues": summarize_queues(snapshot) if snapshot else {},
    }
