"""Extract external combat commands and their ordered checkpoints from recorder events."""

from __future__ import annotations

import json
from decimal import Decimal
from pathlib import Path
from typing import Any

if __package__:
    from . import protocol, protocol_projection, protocol_restore, recording
else:
    import protocol
    import protocol_projection
    import protocol_restore
    import recording

Record = dict[str, Any]


def context(path: Path | None = None) -> Record:
    header = json.loads(next(recording.recording_lines(path), b"{}")) if path is not None else {}
    return {"version_metadata": header.get("version_metadata"), "inputs": [], "rng_audit": [],
            "checkpoints": {}, "checkpoint_issues": [], "complete": False}


def _audit(snapshot: Record, seq: int, previous: Record, events: list) -> None:
    groups = [("run", snapshot["run_state"]["run_rng_set"]["rngs"])]
    groups.extend((f"player:{p['net_id']}", p["player_rng_set"]) for p in snapshot["run_state"]["players"])
    for creature in snapshot["combat_state"]["creatures"]:
        monster = creature.get("monster")
        if monster and monster.get("rng"):
            groups.append((f"monster:{creature['combat_id']}", {monster["entry"]: monster["rng"]}))
    for scope, streams in groups:
        for stream, value in streams.items():
            key = (scope, stream)
            if key in previous and previous[key] != value:
                before, after = previous[key]["counter"], value["counter"]
                events.append({"seq": seq, "stream": stream, "scope": scope, "before": before,
                               "after": after, "source": "snapshot", "counter_delta": after - before})
            previous[key] = value


def _alive_player_ids(snapshot: Record) -> set[int]:
    cs = snapshot["combat_state"]
    alive_creatures = {c["combat_id"] for c in cs["creatures"]
                       if c["side"].lower() == "player" and c["current_hp"] > 0}
    return {int(p["player_net_id"]) for p in cs["players"]
            if p["creature_combat_id"] in alive_creatures}


def _command(action: Record) -> Record:
    # Queue execution, not receipt, decides when a choice takes effect.
    command = protocol.action_input(action)
    del command["choices"]
    return command


class _Combat:
    """Fold a combat's execution events into commands and separate checkpoint observations."""

    def __init__(self, context: Record):
        self.context = context
        self.steps: list[Record] = []
        self.previous: dict[Any, Any] = {}
        self.dampened: protocol_projection.DampenCards = {}
        self.opening_emitted = False
        self.opening_victory = protocol.OpeningVictory()
        self.in_flight: dict[int, Record] = {}
        self.paused: dict[int, Record] = {}
        self.resumed_ids: dict[int, int] = {}
        self.queued_answers: dict[tuple[int, int], Record] = {}
        self.ready_players: set[int] = set()
        self.ready_round = 0
        self.turn_started_round = 0
        self.turn_start_checkpoint = None
        self.pending_turn_step: Record | None = None
        self.awaiting_ready = False
        # Hook choice IDs are local to a chooser. An automatic pick has a
        # reservation and queue resume but no player_choice_received event.
        self.auto_phase_slots: dict[int, int] = {}
        self.enemy_turn = False
        self.flush_queued = False
        self.won = False

    def emit(self, kind: str, fields: Record | None = None) -> Record:
        step = {"stepId": len(self.steps) + 1, "kind": kind, "observe": False}
        if fields:
            step.update(fields)
        self.steps.append(step)
        return step

    def ensure_begin(self) -> None:
        if not self.opening_emitted:
            self.pending_turn_step = self.emit("begin")
            self.opening_emitted = True

    def mark_observe(self, step: Record, seq: int, snapshot: Record, outcome: str, label: str) -> None:
        observed = protocol_projection.observed(snapshot, outcome, dampened=self.dampened)
        self.context["checkpoints"][seq] = {"label": label, "observed": observed}
        if not step["observe"]:
            step["observe"] = True
            step["checkpointSeq"] = seq
            return
        # The worker projects TurnStarted before a forced end. Other actions
        # expose a single boundary, not an independent post-cleanup state.
        prior = step["checkpointSeq"]
        if outcome != "ongoing" and prior == self.turn_start_checkpoint:
            step["afterTurnSeq"] = seq
        else:
            self.context["checkpoint_issues"].append(
                f"cannot observe seq {seq} after {step['kind']} checkpoint seq {prior} on the same step")

    def _before_action(self, seq: int, action: Record, cs: Record | None, category: str) -> None:
        action_id = action["action_id"]
        instance_id = action.get("instance_id")
        if category not in ("hook", "external"):
            return
        resumed_old = self.resumed_ids.pop(action_id, None)
        if resumed_old is None and instance_id is not None:
            for old_id, meta in self.paused.items():
                if meta.get("instance_id") == instance_id:
                    resumed_old = old_id
                    break
        if category == "hook":
            self.ensure_begin()
            if resumed_old is not None:
                suspended = self.paused.pop(resumed_old, None)
                if suspended is not None:
                    player = int(action["owner_id"])
                    slot = suspended.get("auto_slot")
                    if slot is not None:
                        resumed = self.emit("resume_auto", {"player": player, "choice": slot})
                        # CombatManager.cs:805–865: a forced setup pick may
                        # finish before TurnStarted. Observe the resumed state,
                        # not the suspended draw at begin/advance_turn.
                        if self.pending_turn_step is not None:
                            self.pending_turn_step = resumed
            self.in_flight[action_id] = {"kind": "hook", "class": action["action_class"],
                                         "owner": int(action["owner_id"]), "instance_id": instance_id}
            return

        input_key = _command(action)
        if resumed_old is None and action.get("state") == "ReadyToResumeExecuting":
            matches = [old_id for old_id, meta in self.paused.items() if meta.get("input") == input_key]
            if len(matches) == 1:
                resumed_old = matches[0]
        if resumed_old is not None and resumed_old in self.paused:
            meta = self.paused.pop(resumed_old)
            reservation = meta.pop("reservation", None)
            if reservation in self.queued_answers:
                meta["step"] = self.emit("answer", self.queued_answers.pop(reservation))
            self.in_flight[action_id] = meta
            return
        self.ensure_begin()
        self.pending_turn_step = None
        step = self.emit(input_key["kind"], input_key)
        if step["kind"] == "play_card":
            step["queued"] = True
        self.context["inputs"].append({"seq": seq, "action_id": action_id, **input_key})
        self.in_flight[action_id] = {"kind": step["kind"], "class": action["action_class"],
                                     "owner": step["player"], "instance_id": instance_id,
                                     "input": input_key, "step": step}
        if step["kind"] in ("end_turn", "undo_end_turn"):
            cur_round = cs["round_number"] if cs else self.turn_started_round
            if cur_round != self.ready_round:
                self.ready_players.clear()
                self.ready_round = cur_round
            if step["kind"] == "end_turn":
                self.ready_players.add(step["player"])
            else:
                self.ready_players.discard(step["player"])

    def _cancel(self, seq: int, action: Record, cs: Record | None, snapshot: Record | None) -> None:
        action_id = action.get("action_id")
        instance_id = action.get("instance_id")
        # A queued card rechecks CanPlay during execution (PlayCardAction.cs:85–89).
        # Compare the resulting state, without telling the simulator whether it succeeded.
        executing = self.in_flight.get(action_id)
        if (executing and executing["kind"] == "play_card" and executing["instance_id"] == instance_id
                and cs and not executing["step"]["observe"]):
            self.mark_observe(executing["step"], seq, snapshot, "ongoing", "cancelled_play")
        if action_id is not None:
            self.in_flight.pop(action_id, None)
            self.paused.pop(action_id, None)
        if instance_id is not None:
            for bucket in (self.in_flight, self.paused):
                for key, value in list(bucket.items()):
                    if value.get("instance_id") == instance_id:
                        bucket.pop(key, None)

    def _pause(self, action: Record) -> None:
        action_id = action.get("action_id")
        if action_id is None:
            return
        meta = self.in_flight.pop(action_id, None)
        if meta is None:
            meta = {"kind": "external" if action.get("action_class") in protocol.ACTIONS else "hook",
                    "class": action.get("action_class"), "owner": action.get("owner_id"),
                    "instance_id": action.get("instance_id")}
            if action.get("action_class") in protocol.ACTIONS:
                meta["input"] = _command(action)
        meta["instance_id"] = action.get("instance_id", meta.get("instance_id"))
        if meta["kind"] == "hook":
            meta["auto_slot"] = self.auto_phase_slots.pop(int(meta["owner"]), None)
        self.paused[action_id] = meta

    def _choice(self, seq: int, payload: Record, cs: Record | None, snapshot: Record | None) -> None:
        self.ensure_begin()
        choice = protocol.choice_input(payload)
        if self.auto_phase_slots.get(choice["player"]) == choice["choice"]:
            del self.auto_phase_slots[choice["player"]]
        for meta in self.paused.values():
            if meta.get("auto_slot") == choice["choice"] and int(meta["owner"]) == choice["player"]:
                del meta["auto_slot"]
        # CardSelectCmd.cs:668–705. A real answer arrives while the
        # action is paused. It takes effect at queue execution, not at
        # receipt; an automatic pick reserves a slot but sends nothing.
        key = (choice["player"], choice["choice"])
        waiting = next((m for m in self.paused.values() if m.get("reservation") == key), None)
        if waiting is not None:
            if key in self.queued_answers:
                raise ValueError(f"seq {seq}: duplicate choice {key}")
            if cs and not self.in_flight and waiting["step"] is self.steps[-1]:
                self.mark_observe(self.steps[-1], seq, snapshot, "ongoing", "before_choice")
            self.queued_answers[key] = choice
        elif self.pending_turn_step is not None and self.enemy_turn and not self.paused:
            # A BlockingPlayerChoiceContext completes inside the enemy move.
            self.pending_turn_step.setdefault("choices", []).append(choice)
        else:
            self.emit("answer", choice)
        self.context["inputs"].append({"seq": seq, "kind": "choice", **choice})

    def _after_action(self, seq: int, action: Record, cs: Record | None, snapshot: Record | None) -> None:
        action_id = action["action_id"]
        meta = self.in_flight.pop(action_id, None)
        if meta is None:
            instance_id = action.get("instance_id")
            if instance_id is not None:
                for key, value in self.in_flight.items():
                    if value.get("instance_id") == instance_id:
                        meta = self.in_flight.pop(key)
                        break
        if meta is None:
            return
        if cs and (cs.get("is_ending") or not cs.get("is_in_progress")):
            return
        if self.flush_queued and not self.in_flight and not self.paused:
            if cs and self.steps and not self.steps[-1]["observe"]:
                self.mark_observe(self.steps[-1], seq, snapshot, "ongoing", "before_flush")
            self.pending_turn_step = self.emit("advance_turn")
            self.awaiting_ready = False
            self.flush_queued = False
            return
        if meta.get("kind") == "end_turn":
            alive = _alive_player_ids(snapshot)
            post_play = cs and any(p["phase"] == "AutoPostPlay" for p in cs["players"])
            if alive and alive.issubset(self.ready_players) and not post_play and not self.paused:
                # CombatManager.cs:1565–1569,1693–1737. Ethereal and
                # other phase-one effects can finish asynchronously, or
                # end combat before the ready action is ever enqueued.
                self.awaiting_ready = True
                return
        if (cs and not self.in_flight and not self.paused and
                self.turn_started_round >= cs["round_number"] and self.steps):
            last = self.steps[-1]
            if not last.get("observe"):
                self.mark_observe(last, seq, snapshot, "ongoing", last["kind"])

    def _turn_started(self, seq: int, cs: Record | None, snapshot: Record | None) -> None:
        if not cs or cs["current_side"] != "Player":
            return
        round_number = cs["round_number"]
        self.ensure_begin()
        if round_number > self.turn_started_round:
            if self.pending_turn_step is not None:
                self.mark_observe(self.pending_turn_step, seq, snapshot, "ongoing", self.pending_turn_step["kind"])
                self.turn_start_checkpoint = seq
            self.pending_turn_step = None
            if self.ready_round < round_number:
                self.ready_players.clear()
                self.ready_round = round_number
            self.turn_started_round = round_number

    def _end(self, seq: int, cs: Record | None, snapshot: Record | None) -> None:
        if not self.steps and self.opening_victory.complete:
            self.ensure_begin()
        if not cs or not self.steps:
            raise ValueError(f"seq {seq}: no matching terminal transition")
        outcome = "victory" if self.won else "defeat"
        if not self.won and any(c["is_player"] and c["current_hp"] > 0 for c in cs["creatures"]):
            raise ValueError("combat ended without a win or player defeat")
        last_step = self.steps[-1]
        self.mark_observe(last_step, seq, snapshot, outcome, last_step["kind"])
        self.context["complete"] = True

    def accept(self, row: Record, payload: Record, snapshot: Record | None) -> None:
        seq, kind = row["seq"], row["event_kind"]
        category = protocol.classify(row)
        if category == "rng":
            self.context["rng_audit"].append({**payload, "seq": seq, "source": "call",
                                              "action_id": row.get("active_action_id"),
                                              "action_class": row.get("active_action_class")})
            return
        cs = snapshot.get("combat_state") if snapshot else None
        if not self.steps:
            self.opening_victory.observe(row)
        if cs:
            self.enemy_turn = cs["current_side"] == "Enemy"
            _audit(snapshot, seq, self.previous, self.context["rng_audit"])
            protocol_projection.remember_dampened_cards(cs, self.dampened)
        # Older recordings can go straight from the last ready player to
        # the next side/round, without recording the ready action itself.
        if self.awaiting_ready and (kind == "about_to_switch_to_enemy_turn" or
                                    (cs and (self.enemy_turn or cs["round_number"] > self.ready_round))):
            self.pending_turn_step = self.emit("advance_turn")
            self.awaiting_ready = False
        if category == "unknown_action":
            raise ValueError(f"seq {seq}: unsupported action {payload['action']['action_class']}")
        if kind == "action_before_execute":
            self._before_action(seq, payload["action"], cs, category)
        elif kind == "player_choice_reserved":
            player = int(payload["player_net_id"])
            meta = self.in_flight.get(row.get("active_action_id"))
            if meta and meta["kind"] in ("play_card", "use_potion"):
                meta["reservation"] = (player, payload["choice_id"])
            elif cs and cs["current_side"] == "Player" and any(
                    p["phase"] in ("Start", "AutoPrePlay", "AutoPostPlay") for p in cs["players"]):
                self.auto_phase_slots[player] = payload["choice_id"]
        elif kind == "about_to_switch_to_enemy_turn" and self.flush_queued:
            # AutoPrePlay can end a turn without an external action returning.
            if self.in_flight or self.paused:
                raise ValueError(f"seq {seq}: turn switch with unfinished actions")
            if self.pending_turn_step is None:
                self.pending_turn_step = self.emit("advance_turn")
            self.flush_queued = False
        elif kind == "player_unended_turn":
            # CardSelectCmd.UndoEndTurnIfNecessary can revoke readiness
            # inside EndPlayerTurnAction before the hook starts executing.
            self.ready_players.discard(int(payload["player_net_id"]))
            self.awaiting_ready = False
        elif kind == "action_enqueued" and (payload.get("action") or {}).get("action_class") == "ReadyToBeginEnemyTurnAction":
            # BeforeFlush has finished. The triggering action can be a card,
            # not just EndPlayerTurnAction. Never inject a player input for it.
            if self.awaiting_ready and not self.in_flight and not self.paused:
                if cs and not self.steps[-1]["observe"]:
                    self.mark_observe(self.steps[-1], seq, snapshot, "ongoing", "before_flush")
                self.pending_turn_step = self.emit("advance_turn")
                self.awaiting_ready = False
            else:
                self.flush_queued = True
        elif kind == "action_cancelled":
            self._cancel(seq, payload.get("action") or {}, cs, snapshot)
        elif kind == "action_paused_for_player_choice":
            self._pause(payload.get("action") or {})
        elif kind == "action_resumed_in_queue":
            old_id = payload.get("resumed_action_id")
            new_id = payload.get("new_action_id")
            if old_id is not None and new_id is not None:
                self.resumed_ids[int(new_id)] = int(old_id)
        elif kind == "player_choice_received":
            self._choice(seq, payload, cs, snapshot)
        elif kind == "combat_won":
            self.won = True
        elif kind == "action_after_execute":
            self._after_action(seq, payload["action"], cs, snapshot)
        elif kind == "turn_started":
            self._turn_started(seq, cs, snapshot)
        elif kind == "combat_ended":
            self._end(seq, cs, snapshot)
        elif category == "external":
            raise ValueError(f"seq {seq}: unsupported in-combat input {kind}")


def extract(path: Path, combat_index: int, context: Record, *, steps_only=False) -> Record:
    first, last = recording.combat_bounds(path, combat_index)
    combat = _Combat(context)
    initial = None
    session = None
    base_run_state: Record | None = None
    for expected, raw in enumerate(recording.recording_range(path, first, last), first):
        row = json.loads(raw, parse_float=Decimal)
        seq, kind = row["seq"], row["event_kind"]
        if seq != expected or row.get("schema") not in protocol.SUPPORTED_SCHEMAS or row["combat_index"] != combat_index:
            raise ValueError(f"unexpected recorder schema, sequence or combat at seq {seq}")
        payload = row.get("payload") or {}
        snapshot = row.get("state_snapshot")
        if isinstance(snapshot, dict):
            run_state = snapshot.get("run_state")
            if isinstance(run_state, dict):
                mode = run_state.get("run_state_mode")
                if mode in (None, "full"):
                    base_run_state = run_state
                else:
                    snapshot = protocol.normalize_snapshot(snapshot, base_run_state)
        if seq == first:
            if kind != "combat_setup":
                raise ValueError("missing combat_setup")
            session = row["session_id"]
            if not steps_only:
                initial = protocol_restore.initial(snapshot, payload)
        if row["session_id"] != session:
            raise ValueError("session changed mid-combat")
        combat.accept(row, payload, snapshot)

    steps = combat.steps
    if combat.queued_answers:
        raise ValueError(f"choice {next(iter(combat.queued_answers))} never resumed")
    if session is None or not steps or not any(step.get("observe") for step in steps):
        raise ValueError("no complete player-turn checkpoints")
    if steps_only:
        return {"steps": steps}
    return {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial, "steps": steps}


def checkpoint_seqs(step: Record):
    if step.get("observe"):
        yield step.get("checkpointSeq", step.get("stepId"))
        if "afterTurnSeq" in step:
            yield step["afterTurnSeq"]


def for_run(path: Path, number: int, *, interrupted=False) -> tuple[list[Record], dict[int, Record]]:
    tracking = context()
    steps = extract(path, number, tracking, steps_only=True)["steps"]
    expected = [seq for step in steps for seq in checkpoint_seqs(step)]
    if tracking["checkpoint_issues"]:
        raise ValueError("; ".join(tracking["checkpoint_issues"]))
    if tracking["complete"] == interrupted or expected != list(tracking["checkpoints"]):
        raise ValueError(f"combat {number}: incomplete checkpoint sequence")
    return steps, tracking["checkpoints"]
