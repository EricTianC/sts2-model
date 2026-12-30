"""Desktop vs native host, after recorder normalization. No model or simulated inputs."""

from __future__ import annotations

from collections import Counter, defaultdict, deque

from . import calibration as cal, oracle_audit

Frame = tuple[int, dict]

# A queue receipt and the completion notification can straddle a history flush
# (ActionExecutor.cs:139-157). Their ordered payloads are still obligations.
_NOTIFICATIONS = {"action_enqueued", "action_after_execute"}
# Compare the entire normalized state at these cuts, not just a list of resources.
# In particular the permission, queue, allocator and RNG fields are NOT cosmetic.
_BOUNDARIES = {
    "run_initialized_new", "run_initialized_from_save", "run_started", "run_ended",
    "act_entered", "room_entered", "room_exited", "map_vote_changed", "event_began",
    "event_vote_changed", "event_option_chosen", "rewards_set_began", "reward_selected",
    "reward_resolved", "rewards_set_skipped", "combat_setup", "combat_began", "turn_started",
    "turn_ended", "player_choice_reserved", "player_choice_received", "action_paused_for_player_choice",
    "action_resumed_after_choice", "action_cancelled", "combat_won", "combat_ended",
}


def verdict(counts: dict) -> str:
    if counts.get("different"):
        return "different"
    if counts.get("unknown") or not counts.get("match"):
        return "unknown"
    return "match"


class Measure:
    def __init__(self, *, details: bool = False):
        self.counts = Counter()
        self.by_kind = defaultdict(Counter)
        self.first = {}
        self.findings = [] if details else None

    def add(self, kind: str, status: str, **evidence) -> None:
        self.counts[status] += 1
        self.by_kind[kind][status] += 1
        if status != "match" and (self.findings is not None or status not in self.first):
            finding = dict(kind=kind, status=status, **evidence)
            self.first.setdefault(status, finding)
            if self.findings is not None:
                self.findings.append(finding)

    def report(self) -> dict:
        report = dict(status=verdict(self.counts), counts=self.counts, by_kind=self.by_kind, first=self.first)
        if self.findings is not None:
            report["findings"] = self.findings
        return report


def _boundary(event: dict) -> bool:
    kind = event["event_kind"]
    return kind in _BOUNDARIES or (kind == "action_before_execute" and "input_kind" in event["payload"]["action"])


def _compare(mapping: cal._Comparison, left: dict, right: dict, path: str, pristine: dict) -> tuple[str, dict]:
    # Exhaust the generator even after a difference: later references share this bijection.
    first = missing = None
    fields = None
    for diff in mapping.differences(left[path], right[path], path):
        if cal._presentation(diff, left, right, pristine):
            continue
        if fields is None:
            fields = set()
        fields.add(cal._field_path(diff["path"]))
        if "ui_only_keys" in diff:
            missing = missing or diff
        else:
            first = first or diff
    if first or missing:
        # A one-sided field such as IsWax or reload metadata isn't a default value.
        return ("different" if first else "unknown"), dict(first or missing, fields=sorted(fields))
    return "match", {}


def _history_rng(snapshot: dict) -> dict:
    run = snapshot["run_state"]
    combat = snapshot["combat_state"]
    return {"run": run["run_rng_set"], "players": [p["player_rng_set"] for p in run["players"]],
            # ExtractMonsterDetails only emits the optional per-monster stream
            # once the game has materialized it. Absence and null are distinct.
            "monsters": [{"id": c["combat_id"], "rng": c["monster"]["rng"]}
                         for c in combat["creatures"] if "rng" in (c.get("monster") or {})]}


def _complete_rng(view: dict) -> bool:
    # An equal pair of partial dictionaries cannot establish stream equality.
    return (all(oracle_audit._rng(view["run"]["rngs"].get(k)) for k in oracle_audit._RUN_RNG)
            and len(view["players"]) == 1
            and all(oracle_audit._rng(view["players"][0].get(k)) for k in oracle_audit._PLAYER_RNG)
            and all(oracle_audit._rng(m["rng"]) for m in view["monsters"]))


class Rules:
    """Fixed projections, not a search for a matching future frame.

    Content: kth occurrence of a kind within a load epoch and combat. Ordering:
    one independent FIFO of *all* non-notifications, including execution, choice,
    cancellation and history. Success requires both, plus all state cuts.
    """

    def __init__(self, pristine: dict):
        self.pristine = pristine
        self.events, self.boundaries = Measure(details=True), Measure(details=True)
        self.order, self.history_rng = Measure(), Measure()
        self._previous = [{}, {}]
        self._epoch = [0, 0]
        self._ids = defaultdict(cal._Comparison)
        self._pending = [defaultdict(deque), defaultdict(deque)]
        self._order = [deque(), deque()]
        self._combats = [defaultdict(dict), defaultdict(dict)]
        self._terminal = [None, None]

    def observe(self, left: Frame | None, right: Frame | None) -> None:
        for side, item in enumerate((left, right)):
            if item is None:
                continue
            seq, frame = item
            kind, combat = frame["event_kind"], cal._nat(frame["combat_index"], "combat_index")
            step = cal._nat(frame["combat_step_idx"], "combat_step_idx")
            if kind == "run_initialized_from_save":
                self._epoch[side] += 1
            epoch = self._epoch[side]
            if kind not in _NOTIFICATIONS:
                self._order[side].append((seq, (epoch, combat, kind, step)))
            if kind in ("combat_setup", "combat_won", "combat_ended"):
                battle = self._combats[side][epoch, combat]
                if kind in battle:
                    raise ValueError(f"duplicate {kind} at seq {seq}")
                if kind == "combat_setup":
                    battle[kind] = frame["payload"]["encounter_id"]
                else:
                    battle[kind] = item if kind == "combat_ended" else True
            if kind == "run_ended":
                if self._terminal[side] or type(frame["payload"]["is_victory"]) is not bool:
                    raise ValueError(f"invalid run_ended at seq {seq}")
                self._terminal[side] = item
            # Moving a notification past a *different* action is visible in
            # Runtime. Crossing its own execution/choice/cancel is also a rule
            # difference. Instance identity survives reassignment of action_id.
            previous = None
            if kind.startswith("action_") and "action" in frame["payload"]:
                instance = epoch, cal._nat(frame["payload"]["action"]["instance_id"], "action instance")
                previous = self._previous[side].get(instance)
                self._previous[side][instance] = kind
            key = epoch, combat, kind
            other = self._pending[1 - side].get(key)
            if other:
                opposite, prior = other.popleft()
                if side:
                    self._pair(epoch, kind, opposite, item, prior, previous)
                else:
                    self._pair(epoch, kind, item, opposite, previous, prior)
            else:
                self._pending[side][key].append((item, previous))
        while self._order[0] and self._order[1]:
            (ui_seq, ui), (oracle_seq, native) = (q.popleft() for q in self._order)
            self.order.add(ui[2], "match" if ui == native else "different", ui_seq=ui_seq,
                           oracle_seq=oracle_seq, ui=ui, oracle=native)

    def _pair(self, epoch: int, kind: str, left: Frame, right: Frame,
              ui_prior: str | None, native_prior: str | None) -> None:
        (ui_seq, ui), (oracle_seq, native) = left, right
        ids = self._ids[epoch]
        loc = dict(ui_seq=ui_seq, oracle_seq=oracle_seq)
        status, diff = _compare(ids, ui, native, "payload", self.pristine)
        if ui_prior != native_prior:
            status, diff = "different", dict(path="action_predecessor", ui=ui_prior, oracle=native_prior)
        self.events.add(kind, status, **loc, **diff)
        if _boundary(ui) or _boundary(native):
            if ui["combat_step_idx"] != native["combat_step_idx"]:
                self.boundaries.add(kind, "unknown", **loc, reason="different history cursors")
            else:
                status, diff = _compare(ids, ui, native, "state_snapshot", self.pristine)
                self.boundaries.add(kind, status, **loc, **diff)
        if kind == "combat_history_entry":
            if ui["payload"]["history_index"] != native["payload"]["history_index"]:
                self.history_rng.add(kind, "unknown", **loc, reason="different history indices")
            else:
                rng = _history_rng(ui["state_snapshot"])
                diff = next(ids.differences(rng, _history_rng(native["state_snapshot"])), None)
                if diff:
                    self.history_rng.add(kind, "different", **loc, **diff)
                elif not _complete_rng(rng):
                    self.history_rng.add(kind, "unknown", **loc, reason="incomplete RNG state")
                else:
                    self.history_rng.add(kind, "match")

    def _outcome(self) -> dict:
        completed, terminal = Measure(), Measure()
        # Independent endpoint audit. A different history does not itself change
        # the result; a reload interrupted before combat_ended is not a loss.
        ids = defaultdict(cal._Comparison)
        for key in sorted(self._combats[0].keys() | self._combats[1].keys()):
            battles = [side.get(key, {}) for side in self._combats]
            if not all("combat_ended" in b and "combat_setup" in b for b in battles):
                completed.add("combat", "unknown", combat_index=key[1], reason="incomplete combat")
                continue
            (seq, ui), (other, native) = (b["combat_ended"] for b in battles)
            status, diff = _compare(ids[key[0]], ui, native, "state_snapshot", self.pristine)
            result = [(b["combat_setup"], "combat_won" in b) for b in battles]
            if result[0] != result[1]:
                status, diff = "different", dict(ui=result[0], oracle=result[1])
            elif status != "different" and not result[0][1] and not all(t and t[1]["payload"]["is_victory"] is False
                                              and t[1]["combat_index"] == key[1] for t in self._terminal):
                status, diff = "unknown", dict(reason="no paired win or defeat evidence")
            completed.add("combat", status, ui_seq=seq, oracle_seq=other, **diff)
        if not all(self._terminal):
            terminal.add("run", "unknown", reason="missing run_ended", present=[bool(t) for t in self._terminal])
        else:
            (seq, ui), (other, native) = self._terminal
            status, diff = _compare(ids[self._epoch[0]], ui, native, "state_snapshot", self.pristine)
            if (ui["payload"]["is_victory"] != native["payload"]["is_victory"]
                    or ui["combat_index"] != native["combat_index"] or self._epoch[0] != self._epoch[1]):
                status, diff = "different", dict(ui=ui["payload"], oracle=native["payload"],
                                                ui_combat=ui["combat_index"], oracle_combat=native["combat_index"])
            terminal.add("run", status, ui_seq=seq, oracle_seq=other, **diff)
        results = [("victory" if t[1]["payload"]["is_victory"] else "defeat") if t else None for t in self._terminal]
        return {"combats": completed.report(), "run": dict(terminal.report(), ui=results[0], oracle=results[1])}

    def finish(self) -> tuple[dict, dict]:
        for side in (0, 1):
            for (_, _, kind), items in self._pending[side].items():
                for (seq, frame), _ in items:
                    loc = {("ui_seq", "oracle_seq")[side]: seq, "reason": "unpaired occurrence"}
                    self.events.add(kind, "unknown", **loc)
                    if _boundary(frame):
                        self.boundaries.add(kind, "unknown", **loc)
                    if kind == "combat_history_entry":
                        self.history_rng.add(kind, "unknown", **loc)
            for seq, pos in self._order[side]:
                self.order.add(pos[2], "unknown", side=side, seq=seq, reason="unpaired event")
        projections = dict(events=self.events.report(), order=self.order.report(),
                           boundaries=self.boundaries.report(), history_rng=self.history_rng.report())
        return projections, self._outcome()
