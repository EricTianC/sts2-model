"""Join desktop input witnesses to *pre-command* native offers, never to selected answers."""

from __future__ import annotations

from collections import Counter
from collections.abc import Iterator

from . import calibration as cal, run_decisions
from .ui_rules import Measure

_COMBAT = {"play_card", "use_potion", "discard_potion", "end_turn"}
_OPTION = ("option_index", "entry", "upgrade_level", "combat_card_index", "deck_index", "pile")


def _menu(actions: list, unknown: set) -> list:
    result = []
    for action in actions:
        kind = action["kind"]
        if kind not in _COMBAT:
            raise ValueError(f"unexpected combat offer: {kind}")
        if kind in unknown:
            continue
        if kind in ("play_card", "use_potion"):
            targets = [cal._nat(t, "target") for t in action["valid_targets"]]
            if len(set(targets)) != len(targets):
                raise ValueError("duplicate combat target")
            action = dict(action, valid_targets=sorted(targets))
        result.append(action)
    return run_decisions.ordered(result)


def _choice(choice: dict, unknown: set) -> dict:
    source = choice["source"]
    view = dict(source=source, choice_id=cal._nat(choice["choice_id"], "choice_id"))
    if "bounds" not in unknown:
        lo, hi = (cal._nat(choice[key], key) for key in ("min_select", "max_select"))
        if type(choice["cancelable"]) is not bool or lo > hi:
            raise ValueError("invalid choice bounds")
        view.update(min_select=lo, max_select=hi, cancelable=choice["cancelable"])
    if "options" not in unknown:
        options = [{key: card[key] for key in _OPTION} for card in choice["options"]]
        for i, card in enumerate(options):
            if cal._nat(card["option_index"], "option index") != i:
                raise ValueError("noncontiguous choice options")
        if source == "FromCombatPile":
            # CardSelectCmd.cs:322-343 sends mutable card IDs, not the localized
            # sort positions. Index-based grids (lines 180,250) stay ordered.
            for card in options:
                del card["option_index"]
            options.sort(key=lambda c: cal._nat(c["combat_card_index"], "combat card index"))
            if len({c["combat_card_index"] for c in options}) != len(options):
                raise ValueError("duplicate combat pile identity")
        if "bounds" not in unknown:
            view["max_select"] = min(view["max_select"], len(options))
            if view["min_select"] > view["max_select"]:
                raise ValueError("unsatisfiable choice")
        view["options"] = options
    return view


def _difference(witness: dict, offer: list) -> tuple[str, dict]:
    domain = witness["domain"]
    unknown = set(witness["unknown"])
    if not unknown <= (_COMBAT if domain == "combat" else {"bounds", "options"}):
        raise ValueError(f"invalid unknown fields for {domain}")
    if domain == "combat":
        ui, native = _menu(witness["actions"], unknown), _menu(offer, unknown)
    else:
        action, = offer
        ui, native = _choice(witness["choice"], unknown), _choice(action["choice"], unknown)
    diff = next(cal._Comparison().differences(ui, native, domain), None)
    if diff:
        return "different", diff
    if unknown:
        return "unknown", dict(reason="partial desktop domain", missing=sorted(unknown))
    return "match", {}


def _resources(row: dict) -> dict:
    """Same fields as DesktopResources.Read, from the pre-command snapshot, not the ensuing enqueue."""
    snapshot = row["state_snapshot"]
    run = snapshot["run_state"]
    player, = run["players"]
    view = {k: run[k] for k in ("current_act_index", "total_floor")}
    view.update({k: player[k] for k in ("current_hp", "max_hp", "gold")})
    view["potion_slots"] = [dict(entry=p["entry"], is_queued=p["is_queued"]) if p["has_potion"] else None
                            for p in player["potion_slots"]]
    view["combat"] = None
    if row["payload"]["observation"]["in_combat"]:
        battle = snapshot["combat_state"]
        seat, = battle["players"]
        combat = {k: battle[k] for k in ("round_number", "current_side", "player_actions_disabled")}
        combat.update({k: seat[k] for k in ("turn_number", "phase", "energy", "stars")})
        combat["hand"] = [{k: c[k] for k in ("combat_card_index", "entry", "current_upgrade_level")}
                          for c in seat["piles"]["Hand"]]
        combat["creatures"] = [
            {**{k: c[k] for k in ("combat_id", "model_id", "current_hp", "max_hp", "block")},
             "powers": [dict(entry=p["entry"], amount=p["amount"]) for p in c["powers"]]}
            for c in battle["creatures"]]
        view["combat"] = combat
    return view


def _resources_difference(witness: dict, native: dict) -> tuple[str, dict]:
    if witness.get("resources") is None:
        return "unknown", dict(reason="no desktop decision resources")
    missing = None
    for diff in cal._Comparison().differences(witness["resources"], native, "resources"):
        if "ui_only_keys" not in diff:
            return "different", diff
        missing = missing or diff
    if missing:
        return "unknown", dict(reason="incomplete decision resources", **missing)
    return "match", {}


def _key(epoch: int, row: dict, domain: str, owner: str, number: int) -> tuple:
    if owner != "1" or domain not in ("combat", "choice"):
        raise ValueError("expected solo combat or choice witness")
    return domain, epoch, cal._nat(row["combat_index"], "combat_index"), owner, cal._nat(number, "input ID")


def _click(action: dict) -> tuple:
    # Include the actual click identity, not only the reusable queue number.
    return tuple(action.get(k) for k in ("input_kind", "card_model_id", "combat_card_index",
                                         "potion_index", "turn_number", "target_id"))


class Decisions:
    def __init__(self):
        self._witnesses = {}
        self._anchors = {}
        self._offers = {}
        self._measure = Measure()
        self._menus = Measure()
        self._resources = Measure()
        self._reasons = Counter()
        self._terminal = 0

    def _unknown(self, domain: str, reason: str, **loc) -> None:
        for measure in (self._measure, self._menus, self._resources):
            measure.add(domain, "unknown", reason=reason, **loc)
        self._reasons[reason] += 1

    def desktop(self, rows: Iterator[dict]) -> Iterator[dict]:
        epoch = 0
        for row in rows:
            kind, p = row["event_kind"], row.get("payload", {})
            if kind == "run_initialized_from_save":
                epoch += 1
            elif kind == "desktop_decision":
                domain = p["domain"]
                number = p["action_id" if domain == "combat" else "choice_id"]
                key = _key(epoch, row, domain, p["player_net_id"], number)
                if key in self._witnesses:
                    raise ValueError(f"duplicate desktop decision {key}")
                self._witnesses[key] = row["seq"], p
            elif kind == "player_choice_reserved" or (kind == "action_enqueued" and p["action"].get("input_kind") in _COMBAT):
                if kind == "player_choice_reserved":
                    key = _key(epoch, row, "choice", p["player_net_id"], p["choice_id"])
                    click = None
                else:
                    action = p["action"]
                    key = _key(epoch, row, "combat", action["owner_id"], action["action_id"])
                    click = _click(action)
                if key in self._anchors:
                    raise ValueError(f"duplicate desktop anchor {key}")
                self._anchors[key] = click
            yield row

    def native(self, rows: Iterator[dict]) -> Iterator[dict]:
        epoch, pending = 0, None
        for row in rows:
            kind, p = row["event_kind"], row.get("payload", {})
            if kind in ("run_decision", "run_initialized_from_save") and pending:
                self._unknown("combat", "no subsequent combat click", oracle_seq=pending[0])
                pending = None
            if kind == "run_initialized_from_save":
                epoch += 1
            elif kind == "run_decision":
                obs, actions = p["observation"], p["legal_actions"]["actions"]
                if obs["run_progress"]["terminal"] is not None:
                    self._terminal += 1
                elif obs["pending_choice"] is not None:
                    key = _key(epoch, row, "choice", "1", obs["pending_choice"]["choice_id"])
                    self._offer(key, row["seq"], actions, None, _resources(row))
                elif obs["in_combat"]:
                    pending = row["seq"], actions, row["combat_index"], _resources(row)
                else:
                    self._unknown("run", "no desktop run menu", oracle_seq=row["seq"])
            elif pending and kind == "action_enqueued" and p["action"].get("input_kind") in _COMBAT:
                # play_cards admits a batch against ONE offer. Later clicks have
                # no intervening native menu; never reuse the previous one.
                action = p["action"]
                key = _key(epoch, row, "combat", action["owner_id"], action["action_id"])
                if key[2] != pending[2]:
                    raise ValueError("combat click belongs to a different encounter")
                self._offer(key, pending[0], pending[1], _click(action), pending[3])
                pending = None
            yield row
        if pending:
            self._unknown("combat", "no subsequent combat click", oracle_seq=pending[0])

    def _offer(self, key: tuple, seq: int, actions: list, click: tuple | None, resources: dict) -> None:
        if key in self._offers:
            raise ValueError(f"duplicate native decision {key}")
        self._offers[key] = seq, actions, click, resources

    def finish(self) -> dict:
        for key, (seq, actions, click, resources) in self._offers.items():
            domain = key[0]
            if key not in self._witnesses:
                self._unknown(domain, "no desktop witness", oracle_seq=seq)
                continue
            ui_seq, p = self._witnesses.pop(key)
            if key not in self._anchors or run_decisions.key(self._anchors[key]) != run_decisions.key(click):
                self._unknown(domain, "unbound or different input", ui_seq=ui_seq, oracle_seq=seq)
                continue
            menu, state = _difference(p, actions), _resources_difference(p, resources)
            loc = dict(ui_seq=ui_seq, oracle_seq=seq)
            self._menus.add(domain, menu[0], **loc, **menu[1])
            self._resources.add(domain, state[0], **loc, **state[1])
            # A measured difference in either channel outranks a gap in the other.
            status, detail = state if state[0] == "different" or menu[0] == "match" else menu
            if status == "unknown":
                self._reasons[detail["reason"]] += 1
            self._measure.add(domain, status, **loc, **detail)
        unpaired = Counter(key[0] for key in self._witnesses)
        report = self._measure.report()
        report.update(menus=self._menus.report(), resources=self._resources.report())
        if unpaired:
            for part in (report, report["menus"], report["resources"]):
                if part["status"] == "match":
                    part["status"] = "unknown"
        report.update(unpaired_desktop=unpaired, reasons=self._reasons, terminal_observations=self._terminal)
        return report
