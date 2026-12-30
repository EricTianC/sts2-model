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
        self._reasons = Counter()
        self._terminal = 0

    def _unknown(self, domain: str, reason: str, **loc) -> None:
        self._measure.add(domain, "unknown", reason=reason, **loc)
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
                    self._offer(key, row["seq"], actions, None)
                elif obs["in_combat"]:
                    pending = row["seq"], actions, row["combat_index"]
                else:
                    self._unknown("run", "no desktop run menu", oracle_seq=row["seq"])
            elif pending and kind == "action_enqueued" and p["action"].get("input_kind") in _COMBAT:
                # play_cards admits a batch against ONE offer. Later clicks have
                # no intervening native menu; never reuse the previous one.
                action = p["action"]
                key = _key(epoch, row, "combat", action["owner_id"], action["action_id"])
                if key[2] != pending[2]:
                    raise ValueError("combat click belongs to a different encounter")
                self._offer(key, pending[0], pending[1], _click(action))
                pending = None
            yield row
        if pending:
            self._unknown("combat", "no subsequent combat click", oracle_seq=pending[0])

    def _offer(self, key: tuple, seq: int, actions: list, click: tuple | None) -> None:
        if key in self._offers:
            raise ValueError(f"duplicate native decision {key}")
        self._offers[key] = seq, actions, click

    def finish(self) -> dict:
        for key, (seq, actions, click) in self._offers.items():
            domain = key[0]
            if key not in self._witnesses:
                self._unknown(domain, "no desktop witness", oracle_seq=seq)
                continue
            ui_seq, p = self._witnesses.pop(key)
            if key not in self._anchors or run_decisions.key(self._anchors[key]) != run_decisions.key(click):
                self._unknown(domain, "unbound or different input", ui_seq=ui_seq, oracle_seq=seq)
                continue
            status, detail = _difference(p, actions)
            if status == "unknown":
                self._reasons[detail["reason"]] += 1
            self._measure.add(domain, status, ui_seq=ui_seq, oracle_seq=seq, **detail)
        unpaired = Counter(key[0] for key in self._witnesses)
        report = self._measure.report()
        if unpaired and report["status"] == "match":
            report["status"] = "unknown"
        report.update(unpaired_desktop=unpaired, reasons=self._reasons, terminal_observations=self._terminal)
        return report
