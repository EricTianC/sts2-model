"""Compare a fresh native 2–4 seat lobby with a seeded Lean party, one decision at a time."""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
from contextlib import contextmanager
from itertools import islice
from pathlib import Path
from typing import Callable, TextIO
from uuid import uuid4

if __package__:
    from . import (campaign_store, headless, replay_compare, replay_worker, run_decisions,
                   run_differential, run_evidence, run_policy, run_views)
else:
    import campaign_store
    import headless
    import replay_compare
    import replay_worker
    import run_decisions
    import run_differential
    import run_evidence
    import run_policy
    import run_views

SCHEMA = "sts2.party-differential.v1"
TERMINAL = ("victory", "defeat")


class Untrusted(ValueError):
    """Native peer evidence is incomplete or inconsistent."""


@contextmanager
def oracle(dll: Path | None, stderr: Path | None):
    """Use a new worker (including its client peers) for every invocation."""
    if dll is None:
        with headless.HeadlessOracleClient(stderr_path=stderr) as client:
            yield client
        return
    # Allow an isolated prebuilt oracle without changing the default build.
    client = headless.HeadlessOracleClient()
    if stderr is not None:
        stderr.parent.mkdir(parents=True, exist_ok=True)
        client._stderr_file = stderr.open("w", encoding="utf-8")
    try:
        client._proc = subprocess.Popen(["dotnet", str(dll.resolve()), "--worker"], cwd=headless.ROOT,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0,
                                        stderr=client._stderr_file or subprocess.DEVNULL)
        yield client
    finally:
        client.__exit__()


def _nat(n: int, label: str) -> int:
    if type(n) is not int or n < 0:
        raise Untrusted(f"invalid {label}: {n!r}")
    return n


def _peers(o: dict, count: int) -> list[int]:
    sync = o["sync"]
    ids = list(range(1, count + 1))
    if sync["net_type"] != "Host" or sync["net_ids"] != ids or len(o["players"]) != count:
        raise Untrusted("expected the full host lobby in slot order")
    if sync["combat_sync_enabled"] is not True or _nat(sync["connected_peers"], "connected peers") != count - 1:
        raise Untrusted("disabled combat synchronization or disconnected peer")
    for i, p in enumerate(o["players"]):
        if _nat(p["seat"], "seat") != i or _nat(p["net_id"], "net_id") != ids[i]:
            raise Untrusted("native player order changed")
    if len(sync["health"]) != count or any(h["healthy"] is not True for h in sync["health"]):
        raise Untrusted("missing or unhealthy native seat")
    checksums = sync["checksums"]
    expected = count if o["combat"] is not None else 0
    if len(checksums) != expected or any(_nat(n, "checksum") > 0xffffffff for n in checksums):
        raise Untrusted("missing or invalid peer combat checksums")
    if len(set(checksums)) > 1:
        raise Untrusted("native combat checksums disagree")
    return checksums


def _domain(raw: dict) -> dict:
    # PartyLocalActions has already expanded legal targets to single rows.
    kind = raw["kind"]
    if kind in ("use_potion", "play_card"):
        targets = [_nat(raw["target_id"], "target")] if "target_id" in raw else []
        raw = {**raw, "valid_targets": targets}
    action, = run_decisions.native_domains([raw])
    if kind == "rest" and action["option"] == "MEND":
        action["target_seat"] = _nat(raw["target_seat"], "Mend target")
    if kind == "take_treasure" and action["index"] is not None:
        action["entry"] = raw["entry"]
    return action


def _cards(cards: list[dict], index: str) -> list:
    result = []
    for i, c in enumerate(cards):
        position = _nat(c[index], index)
        level = _nat(c["upgrade_level"], "upgrade level")
        if c["upgraded"] is not (level > 0):
            raise Untrusted("inconsistent card upgrade")
        row = [c["entry"], level]
        if index == "combat_card_index":
            row.insert(0, position)
        elif i != position:
            raise Untrusted(f"noncontiguous {index}")
        result.append(row)
    return result


def _reward(r: dict) -> dict | None:
    if not r["pending"]:
        return None
    kind = r["kind"]
    if kind == "CardReward":
        return {"cards": _cards(r["cards"], "index")}
    if kind == "GoldReward":
        return {"gold": r["amount"]}
    if kind == "PotionReward":
        return {"potion": r["entry"]}
    if kind == "RelicReward":
        if type(r.get("is_wax")) is not bool:
            raise Untrusted("missing or invalid reward relic wax flag")
        return {"wax_relic" if r["is_wax"] else "relic": r["entry"]}
    if kind == "SpecialCardReward":
        return {"special_card": [r["entry"], _nat(r["upgrade_level"], "upgrade level")]}
    if kind == "CardRemovalReward":
        return {"remove": True}
    raise ValueError(f"unsupported native reward: {kind}")


def _event(ev: dict | None) -> dict | None:
    if ev is None or ev["finished"]:
        return None
    options = []
    for i, opt in enumerate(ev["options"]):
        if _nat(opt["index"], "event index") != i:
            raise Untrusted("noncontiguous event options")
        # The native text key, not its localized rendering, carries OptionId.
        key = opt["text_key"].rsplit(".", 1)[-1]
        if ev["entry"] == "THE_ARCHITECT":
            # ConfirmArchitect resolves the whole one-button dialogue.
            key = "confirm_victory"
        options.append(None if opt["locked"] else key)
    return {**{k: ev[k] for k in ("entry", "shared", "vote")}, "options": options}


def _player(p: dict, actions: list[dict]) -> dict:
    result = {k: p[k] for k in ("seat", "net_id", "character", "rng_seed", "next_choice_id", "map_vote")}
    result["legal"] = run_decisions.ordered(actions)
    choice = p["choice"]
    choices = [a for a in actions if a["kind"] == "answer_choice"]
    expected = [] if choice is None else [_domain({"kind": "answer_choice", "choice": choice})]
    if run_decisions.key(choices) != run_decisions.key(expected):
        raise Untrusted("seat selector does not match its legal domain")
    battle = p["combat"]
    if choice is not None and battle is None:
        # Native room effects suspend mid-transaction. Compare committed
        # permanent state on the reply, not a speculative before/after mix.
        return result
    result.update({k: p[k] for k in ("hp", "max_hp", "block", "gold", "relics", "potions", "rng")})
    if battle is not None:
        battle = {**battle, **{k: _cards(battle[k], "combat_card_index")
                               for k in ("hand", "draw", "discard", "exhaust", "play")}}
        orbs = []
        for orb in battle["orbs"]:
            values = [orb["passive"], orb["evoke"]]
            if any(type(n) not in (int, float) or int(n) != n for n in values):
                raise ValueError("non-integral native orb value")
            orbs.append([orb["entry"], *map(int, values)])
        battle["orbs"] = orbs
    rewards = p["rewards"]
    active = None
    for i, reward in enumerate(rewards):
        if reward["set_id"] != p["reward_set_id"] or _nat(reward["reward_index"], "reward index") != i:
            raise Untrusted("unbound reward offer")
        if reward["active"]:
            if active is not None:
                raise Untrusted("multiple active rewards")
            active = i
    panel = p["room_view"]
    result["stock"] = None
    if panel and not panel["left"] and "entries" in panel and p["reward_set_id"] is None:
        result.update(run_views.shop_view(panel))
    vote = None
    if panel and panel["kind"] == "Treasure" and panel["opened"] and not panel["completed"] and panel["voted"]:
        vote = {"index": panel["index"]}
    result.update(deck=_cards(p["deck"], "deck_index"), combat=battle, event=_event(p["event"]),
                  rewards=[_reward(r) for r in rewards], active_reward=active, treasure_vote=vote)
    return result


def observed(response: dict, count: int) -> tuple[dict, list[tuple[int, dict, dict]]]:
    """Return independent native observables and a one-to-one command binding."""
    o = response["observation"]
    _peers(o, count)
    result = {k: o[k] for k in ("phase", "seed", "seed_hash", "game_mode", "ascension", "is_custom", "modifiers",
                                "act", "acts", "floor", "act_floor", "current", "room", "room_id", "dominion", "map", "rng")}
    result["sync"] = {k: o["sync"][k] for k in ("map_rng", "map_generation", "map_selection", "event_selection",
                                                  "next_action_id", "next_hook_id")}
    combat = o["combat"]
    if combat is not None and combat["encounter"] != o["room_id"]:
        raise Untrusted("combat room identity mismatch")
    result["combat"] = None if combat is None else {k: combat[k] for k in ("round", "side", "enemies")}
    menus = [[] for _ in range(count)]
    bindings = []
    for raw in response["legal_actions"]["actions"]:
        seat = _nat(raw["seat"], "seat")
        if seat >= count:
            raise Untrusted("action outside lobby")
        action = _domain(raw)
        menus[seat].append(action)
        bindings.append((seat, action, raw))
    result["players"] = [_player(p, actions) for p, actions in zip(o["players"], menus, strict=True)]
    return result, bindings


def _choose(view: dict, bindings: list[tuple[int, dict, dict]], policy: str, undo: bool) -> dict:
    """Deterministic policy. Only the current menus can supply actions."""
    def rank(binding):
        seat, a, raw = binding
        kind = a["kind"]
        p = view["players"][seat]
        if kind == "answer_choice":
            return 0, seat
        if kind == "choose_event_option":
            if p["event"] is not None and p["event"]["vote"] is not None:
                return 13, seat
            event = p["event"]
            risky = event is not None and run_policy.risky_event_option(event["entry"], event["options"][a["index"]])
            preferred = raw.get("entry") in ("GOLDEN_PEARL", "LEAD_PAPERWEIGHT", "POMANDER", "SCROLL_BOX",
                                             "ARCANE_SCROLL", "PRESERVED_FOG", "MASSIVE_SCROLL")
            return 1, risky, not preferred
        if kind == "undo_end_turn" and undo:
            return 2, seat
        if kind == "play_card" and policy != "pass":
            return 3 if "target_id" in a else 4, seat
        if kind == "end_turn":
            return 5, seat
        if kind == "claim_reward":
            return (6 if raw["reward_kind"] != "PotionReward" else 9), seat
        if kind == "proceed_rewards":
            return 7, seat
        if kind == "rest":
            return 8, a["option"] != "HEAL"
        if kind == "open_chest":
            return 8, seat
        if kind == "take_treasure":
            return 9 if p["treasure_vote"] is None else 13, a["index"] != 0
        if kind == "buy" and raw["category"] == "Blitz" and policy != "pass":
            item = next(i for i in p["stock"] if i["entry_id"] == a["entry_id"])
            if not item["is_cursed"]:
                return 9, a["entry_id"]
        if kind in ("leave_room", "advance_act", "confirm_victory"):
            return 10, seat
        if kind == "select_map_node":
            return 11 if p["map_vote"] is None else 13, a["point_type"] != "Monster", abs(a["col"] - seat * 2)
        return 12, seat

    seat, a, _ = min(bindings, key=rank)
    if a["kind"] == "answer_choice":
        n = max(a["min_select"], min(1, a["max_select"]))
        a = {"kind": "answer_choice", "choice_id": a["choice_id"], "option_indices": list(range(n))}
    return {"seat": seat, **a}


def _bind(view: dict, bindings: list[tuple[int, dict, dict]], spec: dict) -> tuple[dict, dict]:
    seat = _nat(spec["seat"], "actor")
    if seat >= len(view["players"]):
        raise ValueError("actor not in party")
    menu = view["players"][seat]["legal"]
    if spec.get("option") == "MEND" and "target_seat" not in spec:
        raise ValueError("Mend requires a target_seat")
    action = run_decisions.resolve(menu, {k: v for k, v in spec.items() if k != "seat"})
    for player, offer, raw in bindings:
        if seat != player:
            continue
        if action["kind"] == "answer_choice":
            if offer["kind"] == "answer_choice" and offer["choice_id"] == action["choice_id"]:
                return {"seat": seat, **action}, {**raw, "option_indices": action["option_indices"]}
        elif offer == action:
            return {"seat": seat, **action}, raw
    raise ValueError("no native command for legal decision")


def _predict(run: Callable, config: dict, action: dict | None) -> dict:
    command = ({"op": "reset", "config": config} if action is None else
               {"op": "step", "seat": action["seat"], "action": {k: v for k, v in action.items() if k != "seat"}})
    result = run({"mode": "party", **command})
    if "error" in result:
        raise ValueError(result["error"])
    view = result["view"]
    for p in view["players"]:
        p["legal"] = run_decisions.ordered(p["legal"])
    return view


def play(client, run: Callable, config: dict, *, limit: int, policy: str = "attack",
         script: list[dict] | None = None, trace: TextIO | None = None) -> dict:
    """A prefix or a one-sided outcome is never a verified run outcome."""
    seats = run_evidence.validate_config(config, party=True)
    if limit < 0 or policy not in ("attack", "pass"):
        raise ValueError("invalid step budget or policy")
    report = {"schema": SCHEMA, "id": uuid4().hex, "config": config, "policy": "script" if script is not None else policy,
              "status": "UNSUPPORTED", "outcome": None, "native_outcome": None, "lean_outcome": None,
              "matched_frames": 0, "matched_steps": 0, "combat_frames": 0, "battles_entered": 0, "reward_screens": 0,
              "actions": [], "frames": [], "first_divergence": None, "error": None}
    try:
        caps = client.describe_capabilities()
        report["oracle"] = campaign_store._extract_oracle_identity(caps)
        if (caps["multiplayer_supported"] is not True or caps["oracle_kind"] != "headless_native_sts2_dll"
                or caps["disk_il_patched"] is not False or caps["real_godot_sharp_loaded"] is not True
                or not caps["schema_health"]["ok"] or caps["failed_harmony_patches"]
                or not all(report["oracle"].values())):
            raise Untrusted("expected a healthy, identified native party oracle")
        response = client._call({"cmd": "party_reset", **config})
        action = None
        previous = None
        undo = True
        for step in range(limit + 1):
            o = response["observation"]
            report["native_outcome"] = o["phase"] if o["phase"] in TERMINAL else None
            report["last"] = {k: o[k] for k in ("phase", "act", "floor", "room", "room_id")}
            if o["phase"] == "unsupported":
                raise ValueError("native party has no supported decision")
            view, bindings = observed(response, seats)
            if step == 0 and view["phase"] in TERMINAL:
                raise Untrusted("reset returned a terminal snapshot")
            receipt = o["sync"]["mend_target_bridge"]
            if action is not None and action.get("option") == "MEND":
                owner = action["seat"]
                if (not receipt or receipt["seat"] != owner or receipt["target_seat"] != action["target_seat"]
                        or receipt["choice_id"] != previous["players"][owner]["next_choice_id"]):
                    raise Untrusted("missing or stale native Mend targeting receipt")
            elif receipt is not None:
                raise Untrusted("unexpected native Mend targeting receipt")
            lean = _predict(run, config, action)
            report["lean_outcome"] = lean["phase"] if lean["phase"] in TERMINAL else None
            diffs = list(islice(replay_compare.differences(view, lean), 16))
            frame = {"step": step, **report["last"], "checksums": o["sync"]["checksums"],
                     "legal_counts": [len(p["legal"]) for p in view["players"]],
                     "sha256": hashlib.sha256(run_decisions.key(view).encode()).hexdigest()}
            frame["native_sync"] = {k: o["sync"][k] for k in ("connected_peers", "packets_sent", "packets_received",
                                                                 "map_generation", "map_rng", "combat_state")}
            if receipt is not None:
                frame["mend_target_bridge"] = receipt
            report["frames"].append(frame)
            if trace is not None:
                print(run_decisions.key({"id": report["id"], "step": step, "action": action, "native": response,
                                         "observed": view, "predicted": lean}), file=trace, flush=True)
            if diffs:
                report.update(status="DIVERGED", first_divergence={"step": step, "differences": diffs})
                break
            report["matched_frames"] += 1
            report["matched_steps"] = step
            if view["combat"] is not None:
                report["combat_frames"] += 1
                if previous is None or previous["combat"] is None:
                    report["battles_entered"] += 1
            if view["phase"] == "rewards" and (previous is None or previous["phase"] != "rewards"):
                report["reward_screens"] += 1
            if view["phase"] in TERMINAL:
                if bindings or not report["combat_frames"]:
                    raise Untrusted("terminal lobby with actions or no continuous combat evidence")
                if script is not None and len(script) > step:
                    raise ValueError("script continues past the terminal frame")
                report.update(status="MATCH", outcome=view["phase"])
                break
            if not bindings:
                raise ValueError("no party input at a nonterminal frame")
            if step == limit or (script is not None and step == len(script)):
                report.update(status="TRUNCATED", stop="budget" if step == limit else "script")
                break
            spec = script[step] if script is not None else _choose(view, bindings, policy, undo)
            action, command = _bind(view, bindings, spec)
            if action["kind"] == "undo_end_turn":
                undo = False
            report["actions"].append(action)
            response = client._call({"cmd": "party_step", **command})
            previous = view
    except headless.HeadlessOracleError as exc:
        report.update(status="ORACLE_ERROR", error=str(exc))
    except Untrusted as exc:
        report.update(status="UNTRUSTED", error=str(exc))
    except (KeyError, TypeError, ValueError, RuntimeError, TimeoutError) as exc:
        report.update(status="UNSUPPORTED", error=f"{type(exc).__name__}: {exc}")
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    run_differential.lobby_options(parser)
    parser.add_argument("--characters", nargs="+", type=str.upper, choices=headless.ALL_CHARACTERS)
    parser.add_argument("--player-count", type=int, choices=range(2, 5), help="number of Daily lobby seats")
    parser.add_argument("--max-steps", type=int, default=5000)
    parser.add_argument("--oracle-dll", type=Path, help="optional isolated native build")
    parser.add_argument("--native-log", type=Path)
    parser.add_argument("--trace", type=Path, help="write raw native and both normalized frames as NDJSON")
    parser.add_argument("--out", type=Path, required=True, help="fresh comparison report, including replayable actions")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--policy", choices=("attack", "pass"), default="attack")
    source.add_argument("--script", type=Path, help="JSON list of actions with seat, or a previous report")
    args = parser.parse_args()
    if args.max_steps < 0:
        parser.error("need a nonnegative step budget")
    try:
        config = run_differential.lobby_input(args, party=True)
    except ValueError as exc:
        parser.error(str(exc))
    script = None
    if args.script:
        script = campaign_store.read_json(args.script)
        if isinstance(script, dict):
            script = script["actions"]
        if not isinstance(script, list):
            parser.error("expected a script array")
    if args.trace:
        args.trace.parent.mkdir(parents=True, exist_ok=True)
    with oracle(args.oracle_dll, args.native_log) as client, replay_worker.driver() as run:
        if args.trace:
            with args.trace.open("x", encoding="utf-8") as trace:
                report = play(client, run, config, limit=args.max_steps, policy=args.policy, script=script, trace=trace)
        else:
            report = play(client, run, config, limit=args.max_steps, policy=args.policy, script=script)
    report["worker_sha256"] = campaign_store.digest(replay_worker.executable_path())
    report["adapter_sha256"] = campaign_store.digest(Path(__file__))
    if args.trace:
        report["trace_path"] = str(args.trace.resolve())
        report["trace_sha256"] = campaign_store.digest(args.trace)
    campaign_store.write_json(args.out, report)
    print(json.dumps({k: v for k, v in report.items() if k not in ("frames", "actions", "oracle")}, ensure_ascii=False))
    return 0 if report["status"] == "MATCH" else 2 if report["status"] == "TRUNCATED" else 1


if __name__ == "__main__":
    raise SystemExit(main())
