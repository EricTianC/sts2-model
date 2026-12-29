"""Match scripted and plugin actions and choose legal built-in policy steps."""

from __future__ import annotations

import random
from typing import Any

if __package__:
    from . import headless
else:
    import headless

Record = dict[str, Any]


def try_execute_script_step(
    client: headless.HeadlessOracleClient,
    res: Record,
    step_spec: Record,
    *,
    timeout_sec: float | None = None,
) -> tuple[Record, str] | None:
    """Attempt to match a guided action_script step against current legal_actions()."""
    acts = res["legal_actions"]["actions"]
    kind = step_spec["kind"]

    if kind == "answer_choice":
        choices = [a for a in acts if a["kind"] == "answer_choice"]
        if not choices:
            return None
        c = choices[0]["choice"]
        if step_spec.get("skip"):
            if c["min_select"] > 0:
                return None
            return client.step("answer_choice", skip=True, timeout_sec=timeout_sec), "script:answer_choice:skip"
        opt_indices = step_spec.get("option_indices")
        if isinstance(opt_indices, list):
            valid = [i for i in opt_indices if isinstance(i, int) and 0 <= i < len(c["options"])]
            if len(valid) < c["min_select"] or len(valid) > c["max_select"]:
                return None
            if c["is_combat_pile_choice"]:
                ccis = [c["options"][i]["combat_card_index"] for i in valid]
                return client.step("answer_choice", combat_card_indices=ccis, timeout_sec=timeout_sec), f"script:answer_choice:{ccis}"
            return client.step("answer_choice", option_indices=valid, timeout_sec=timeout_sec), f"script:answer_choice:{valid}"
        return None

    if kind == "play_card":
        entry_want = str(step_spec.get("entry") or "").strip().upper()
        plays = [a for a in acts if a["kind"] == "play_card"]
        pick = next((p for p in plays if not entry_want or p["entry"] == entry_want), None)
        if pick is None:
            return None
        kwargs: Record = {"combat_card_index": pick["combat_card_index"]}
        if pick["valid_targets"]:
            t_idx = int(step_spec.get("target_index", 0))
            if not (0 <= t_idx < len(pick["valid_targets"])):
                t_idx = 0
            kwargs["target_id"] = pick["valid_targets"][t_idx]
        return client.step("play_card", timeout_sec=timeout_sec, **kwargs), f"script:play_card:{pick['entry']}@{pick['combat_card_index']}"

    if kind == "use_potion":
        entry_want = str(step_spec.get("entry") or "").strip().upper()
        slot_want = step_spec.get("slot")
        pots = [a for a in acts if a["kind"] == "use_potion"]
        pick = next(
            (
                p for p in pots
                if (slot_want is None or p["slot"] == slot_want)
                and (not entry_want or p["entry"] == entry_want)
            ),
            None,
        )
        if pick is None:
            return None
        kwargs = {"slot": pick["slot"]}
        if pick["valid_targets"]:
            t_idx = int(step_spec.get("target_index", 0))
            if not (0 <= t_idx < len(pick["valid_targets"])):
                t_idx = 0
            kwargs["target_id"] = pick["valid_targets"][t_idx]
        return client.step("use_potion", timeout_sec=timeout_sec, **kwargs), f"script:use_potion:{pick['entry']}@{pick['slot']}"

    if kind == "discard_potion":
        slot_want = step_spec.get("slot")
        pots = [a for a in acts if a["kind"] == "discard_potion"]
        pick = next((p for p in pots if slot_want is None or p["slot"] == slot_want), None)
        if pick is None:
            return None
        return client.step("discard_potion", slot=pick["slot"], timeout_sec=timeout_sec), f"script:discard_potion:{pick['entry']}@{pick['slot']}"

    if kind == "end_turn":
        if any(a["kind"] == "end_turn" for a in acts):
            return client.step("end_turn", timeout_sec=timeout_sec), "script:end_turn"
        return None

    return None


def _select_lowest_hp_target(valid_targets: list[int], combat_state: Record | None) -> int:
    if len(valid_targets) <= 1 or not isinstance(combat_state, dict):
        return valid_targets[0]
    hp_by_id: dict[int, int] = {}
    for cr in combat_state.get("creatures") or []:
        cid = cr.get("combat_id")
        if cid is not None and cr.get("is_alive", True):
            hp_by_id[int(cid)] = int(cr.get("current_hp") or 0)
    return min(valid_targets, key=lambda tid: (hp_by_id.get(int(tid), 10**9), int(tid)))


def _hand_card_info(combat_state: Record | None) -> dict[int, Record]:
    info: dict[int, Record] = {}
    if not isinstance(combat_state, dict):
        return info
    for pl in combat_state.get("players") or []:
        for card in (pl.get("piles") or {}).get("Hand") or []:
            cci = card.get("combat_card_index")
            if cci is not None:
                info[int(cci)] = card
    return info


def basic_combat_step(
    client: headless.HeadlessOracleClient,
    res: Record,
    *,
    prefer_entries: tuple[str, ...],
    use_potions: bool,
    finish_plays_left: int | None = None,
    timeout_sec: float | None = None,
) -> tuple[Record, str]:
    """Deterministic survival baseline: honor prefer_entries, play Powers, block incoming attacks, use potions, focus low-HP attacks."""
    acts = res["legal_actions"]["actions"]
    obs = res.get("observation") or {}
    snap = obs.get("state_snapshot") if isinstance(obs, dict) else None
    cs = snap.get("combat_state") if isinstance(snap, dict) else None

    choices = [a for a in acts if a["kind"] == "answer_choice"]
    if choices:
        c = choices[0]["choice"]
        opts = c["options"]
        count = min(c["min_select"], len(opts))
        chosen_idxs: list[int] = []
        if count > 0 and prefer_entries:
            for want in prefer_entries:
                for idx, opt in enumerate(opts):
                    if idx in chosen_idxs:
                        continue
                    opt_entry = str(opt.get("entry") or opt.get("id") or "").removeprefix("CARD.").upper()
                    if opt_entry == want:
                        chosen_idxs.append(idx)
                        if len(chosen_idxs) >= count:
                            break
                if len(chosen_idxs) >= count:
                    break
        for idx in range(len(opts)):
            if len(chosen_idxs) >= count:
                break
            if idx not in chosen_idxs:
                chosen_idxs.append(idx)
        if count == 0:
            return client.step("answer_choice", skip=True, timeout_sec=timeout_sec), "answer_choice:skip"
        if c["is_combat_pile_choice"]:
            ccis = [opts[i]["combat_card_index"] for i in chosen_idxs]
            return client.step("answer_choice", combat_card_indices=ccis, timeout_sec=timeout_sec), f"answer_choice:{ccis}"
        return client.step("answer_choice", option_indices=chosen_idxs, timeout_sec=timeout_sec), f"answer_choice:{chosen_idxs}"

    plays = [a for a in acts if a["kind"] == "play_card"]
    pots = [a for a in acts if a["kind"] == "use_potion"] if use_potions else []

    def exec_play(pick: Record) -> tuple[Record, str]:
        kwargs: Record = {"combat_card_index": pick["combat_card_index"]}
        if pick["valid_targets"]:
            kwargs["target_id"] = _select_lowest_hp_target(pick["valid_targets"], cs)
        return client.step("play_card", timeout_sec=timeout_sec, **kwargs), f"play_card:{pick['entry']}@{pick['combat_card_index']}"

    def exec_pot(pick: Record) -> tuple[Record, str]:
        kwargs: Record = {"slot": pick["slot"]}
        if pick["valid_targets"]:
            kwargs["target_id"] = _select_lowest_hp_target(pick["valid_targets"], cs)
        return client.step("use_potion", timeout_sec=timeout_sec, **kwargs), f"use_potion:{pick['entry']}@{pick['slot']}"

    if finish_plays_left is not None:
        # Choices above take priority, even on the final step.
        if finish_plays_left > 0:
            hand = _hand_card_info(cs)
            for play in plays:
                if hand[int(play["combat_card_index"])]["type"] == "Attack":
                    return exec_play(play)
            if pots:
                return exec_pot(pots[0])
        return client.step("end_turn", timeout_sec=timeout_sec), "end_turn"

    # 1. Always prioritize explicit test targets first (cards or potions in prefer_entries order).
    for entry_name in prefer_entries:
        p_pot = next((p for p in pots if p["entry"] == entry_name), None)
        if p_pot is not None:
            return exec_pot(p_pot)
        p_card = next((p for p in plays if p["entry"] == entry_name), None)
        if p_card is not None:
            return exec_play(p_card)

    hand_info = _hand_card_info(cs)
    incoming_attack = False
    player_block = 0
    if isinstance(cs, dict):
        for cr in cs.get("creatures") or []:
            if cr.get("is_player"):
                player_block = int(cr.get("block") or 0)
            elif not cr.get("is_pet") and cr.get("is_alive", True):
                if (cr.get("monster") or {}).get("intends_to_attack"):
                    incoming_attack = True

    def card_type(p: Record) -> str:
        ci = hand_info.get(int(p["combat_card_index"])) or {}
        return str(ci.get("type") or "")

    def card_gains_block(p: Record) -> bool:
        ci = hand_info.get(int(p["combat_card_index"])) or {}
        return bool(ci.get("gains_block"))

    # 2. Powers first so passive hooks come online early.
    powers = [p for p in plays if card_type(p) == "Power"]
    if powers:
        return exec_play(powers[0])

    # 3. Defensive block when an enemy intends to attack and block is low.
    if incoming_attack and player_block < 12:
        blockers = [p for p in plays if card_gains_block(p)] or [p for p in plays if card_type(p) == "Skill"]
        if blockers:
            return exec_play(blockers[0])

    # 4. Combat potions when enabled.
    if pots:
        return exec_pot(pots[0])

    # 5. Attacks (focusing lowest-HP target), then any remaining playable card.
    attacks = [p for p in plays if card_type(p) == "Attack"]
    if attacks:
        return exec_play(attacks[0])
    if plays:
        return exec_play(plays[0])

    if any(a["kind"] == "end_turn" for a in acts):
        return client.step("end_turn", timeout_sec=timeout_sec), "end_turn"

    ev_opts = [a for a in acts if a["kind"] == "choose_event_option"]
    if ev_opts:
        proceed = [a for a in ev_opts if a.get("is_proceed")]
        pick = proceed[0] if proceed else ev_opts[0]
        return client.step("choose_event_option", index=pick["index"], timeout_sec=timeout_sec), f"event:{pick['index']}"

    map_opts = [a for a in acts if a["kind"] == "select_map_node"]
    if map_opts:
        m = map_opts[0]
        return client.step("select_map_node", col=m["col"], row=m["row"], timeout_sec=timeout_sec), f"map:{m['col']},{m['row']}"

    raise headless.HeadlessOracleError(f"No selectable action from legal_actions={acts}")


def seeded_random_step(
    client: headless.HeadlessOracleClient,
    res: Record,
    *,
    rng: random.Random,
    use_potions: bool,
    pass_prob: float = 0.10,
    timeout_sec: float | None = None,
) -> tuple[Record, str]:
    """Deterministic seeded-random policy over all legal actions, targets, choice subsets, and legal skips."""
    acts = res["legal_actions"]["actions"]
    choices = [a for a in acts if a["kind"] == "answer_choice"]
    if choices:
        c = choices[0]["choice"]
        opts = c["options"]
        lo = min(int(c["min_select"]), len(opts))
        hi = min(int(c["max_select"]), len(opts))
        k = rng.randint(lo, max(lo, hi))
        if k == 0:
            return client.step("answer_choice", skip=True, timeout_sec=timeout_sec), "rand:answer_choice:skip"
        chosen = sorted(rng.sample(range(len(opts)), k))
        if c["is_combat_pile_choice"]:
            ccis = [opts[i]["combat_card_index"] for i in chosen]
            return client.step("answer_choice", combat_card_indices=ccis, timeout_sec=timeout_sec), f"rand:answer_choice:{ccis}"
        return client.step("answer_choice", option_indices=chosen, timeout_sec=timeout_sec), f"rand:answer_choice:{chosen}"

    candidates = [a for a in acts if a["kind"] == "play_card"]
    if use_potions:
        candidates.extend(a for a in acts if a["kind"] == "use_potion")
    has_end_turn = any(a["kind"] == "end_turn" for a in acts)

    if candidates and not (has_end_turn and pass_prob > 0.0 and rng.random() < pass_prob):
        pick = rng.choice(candidates)
        if pick["kind"] == "play_card":
            kwargs: Record = {"combat_card_index": pick["combat_card_index"]}
            if pick["valid_targets"]:
                kwargs["target_id"] = rng.choice(pick["valid_targets"])
            return client.step("play_card", timeout_sec=timeout_sec, **kwargs), f"rand:play_card:{pick['entry']}@{pick['combat_card_index']}"
        kwargs = {"slot": pick["slot"]}
        if pick["valid_targets"]:
            kwargs["target_id"] = rng.choice(pick["valid_targets"])
        return client.step("use_potion", timeout_sec=timeout_sec, **kwargs), f"rand:use_potion:{pick['entry']}@{pick['slot']}"

    if has_end_turn:
        return client.step("end_turn", timeout_sec=timeout_sec), "rand:end_turn"

    return basic_combat_step(client, res, prefer_entries=(), use_potions=use_potions, timeout_sec=timeout_sec)


def try_execute_plugin_action(
    client: headless.HeadlessOracleClient,
    res: Record,
    chosen: Any,
    *,
    timeout_sec: float | None = None,
) -> tuple[Record, str] | None:
    """Validate and execute an action dict returned by a plugin choose_action(); returns None if invalid."""
    if not isinstance(chosen, dict):
        return None
    acts = res["legal_actions"]["actions"]
    kind = chosen.get("kind")

    if kind == "answer_choice":
        choices = [a for a in acts if a["kind"] == "answer_choice"]
        if not choices:
            return None
        c = choices[0]["choice"]
        opts = c["options"]
        if chosen.get("skip"):
            if int(c["min_select"]) > 0:
                return None
            return client.step("answer_choice", skip=True, timeout_sec=timeout_sec), "plugin:answer_choice:skip"
        ccis = chosen.get("combat_card_indices")
        if isinstance(ccis, list) and c["is_combat_pile_choice"]:
            legal_ccis = {opt["combat_card_index"] for opt in opts}
            if all(x in legal_ccis for x in ccis) and int(c["min_select"]) <= len(ccis) <= int(c["max_select"]):
                return client.step("answer_choice", combat_card_indices=ccis, timeout_sec=timeout_sec), f"plugin:answer_choice:{ccis}"
            return None
        idxs = chosen.get("option_indices")
        if isinstance(idxs, list):
            if all(isinstance(i, int) and 0 <= i < len(opts) for i in idxs) and int(c["min_select"]) <= len(idxs) <= int(c["max_select"]):
                if c["is_combat_pile_choice"]:
                    mapped = [opts[i]["combat_card_index"] for i in idxs]
                    return client.step("answer_choice", combat_card_indices=mapped, timeout_sec=timeout_sec), f"plugin:answer_choice:{mapped}"
                return client.step("answer_choice", option_indices=idxs, timeout_sec=timeout_sec), f"plugin:answer_choice:{idxs}"
        return None

    if kind == "play_card":
        plays = [a for a in acts if a["kind"] == "play_card"]
        pick = None
        if "combat_card_index" in chosen:
            pick = next((p for p in plays if p["combat_card_index"] == chosen["combat_card_index"]), None)
        elif "hand_index" in chosen:
            pick = next((p for p in plays if p.get("hand_index") == chosen["hand_index"]), None)
        elif "entry" in chosen:
            want = str(chosen["entry"]).strip().upper()
            pick = next((p for p in plays if p["entry"] == want), None)
        if pick is None:
            return None
        kwargs: Record = {"combat_card_index": pick["combat_card_index"]}
        if pick["valid_targets"]:
            tid = chosen.get("target_id")
            if tid in pick["valid_targets"]:
                kwargs["target_id"] = tid
            else:
                kwargs["target_id"] = pick["valid_targets"][0]
        return client.step("play_card", timeout_sec=timeout_sec, **kwargs), f"plugin:play_card:{pick['entry']}@{pick['combat_card_index']}"

    if kind == "use_potion":
        pots = [a for a in acts if a["kind"] == "use_potion"]
        pick = None
        if "slot" in chosen:
            pick = next((p for p in pots if p["slot"] == chosen["slot"]), None)
        elif "entry" in chosen:
            want = str(chosen["entry"]).strip().upper()
            pick = next((p for p in pots if p["entry"] == want), None)
        if pick is None:
            return None
        kwargs = {"slot": pick["slot"]}
        if pick["valid_targets"]:
            tid = chosen.get("target_id")
            kwargs["target_id"] = tid if tid in pick["valid_targets"] else pick["valid_targets"][0]
        return client.step("use_potion", timeout_sec=timeout_sec, **kwargs), f"plugin:use_potion:{pick['entry']}@{pick['slot']}"

    if kind == "discard_potion":
        pots = [a for a in acts if a["kind"] == "discard_potion"]
        pick = next((p for p in pots if chosen.get("slot") is None or p["slot"] == chosen.get("slot")), None)
        if pick is None:
            return None
        return client.step("discard_potion", slot=pick["slot"], timeout_sec=timeout_sec), f"plugin:discard_potion:{pick['entry']}@{pick['slot']}"

    if kind == "end_turn":
        if any(a["kind"] == "end_turn" for a in acts):
            return client.step("end_turn", timeout_sec=timeout_sec), "plugin:end_turn"
        return None

    return None
