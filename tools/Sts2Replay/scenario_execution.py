"""Drive one scenario through setup, exploration, completion and trace export."""

from __future__ import annotations

import copy
import hashlib
import random
import time
from pathlib import Path
from typing import Any

if __package__:
    from . import headless, plugin_loader, scenario_policy, scenario_spec
else:
    import headless
    import plugin_loader
    import scenario_policy
    import scenario_spec

Record = dict[str, Any]

_FINISH_PLAYS_PER_TURN = 3


def _resolve_plugin_choose_action(plugin_path: str, cache: dict[str, Any]) -> Any:
    if plugin_path in cache:
        return cache[plugin_path]
    loaded = plugin_loader.load_plugin(Path(plugin_path))
    cache[plugin_path] = loaded.choose_action
    return loaded.choose_action


def _scenario_rng(spec: Record) -> random.Random:
    digest = hashlib.sha256(f"{spec['id']}|{spec['seed']}".encode("utf-8")).digest()
    return random.Random(int.from_bytes(digest[:8], "big"))


def _remaining_timeout(deadline: float | None, sid: str, total_sec: float | None) -> float | None:
    if deadline is None:
        return None
    rem = deadline - time.monotonic()
    if rem <= 0:
        raise headless.HeadlessOracleTimeoutError(
            f"{sid}: exceeded scenario timeout ({total_sec:.1f}s)"
        )
    return rem


def execute_scenario(
    client: headless.HeadlessOracleClient,
    spec: Record,
    trace_path: Path,
    *,
    scenario_timeout_sec: float | None = 30.0,
    plugin_cache: dict[str, Any] | None = None,
) -> Record:
    """Execute one validated ScenarioSpec in HeadlessOracle and export its .sts2rec trace."""
    deadline = (time.monotonic() + scenario_timeout_sec) if scenario_timeout_sec is not None else None
    sid = spec["id"]

    reset_req: Record = {
        "mode": spec["mode"],
        "character": spec["character"],
        "seed": spec["seed"],
        "ascension": spec.get("ascension", 0),
    }
    for k in ("act1", "encounter", "max_hp", "hp", "gold", "deck", "draw_order", "relics", "sea_glass_character", "potions", "keep_starting_relics"):
        if k in spec:
            reset_req[k] = spec[k]

    res = client.reset(timeout_sec=_remaining_timeout(deadline, sid, scenario_timeout_sec), **reset_req)

    def advance_setup(current: Record) -> Record:
        t_rem = _remaining_timeout(deadline, sid, scenario_timeout_sec)
        return scenario_policy.basic_combat_step(client, current, prefer_entries=(), use_potions=False, timeout_sec=t_rem)[0]

    res, nav_steps = headless.enter_first_combat(res, advance_setup)
    obs = res["observation"]

    prefer_entries = tuple(spec.get("prefer_entries") or ())
    use_potions = bool(spec.get("use_potions_policy", True))
    max_steps = int(spec.get("max_steps", 80))
    script = spec.get("action_script") or []
    explore_steps = max(len(script), scenario_spec.explore_steps(spec, max_steps))
    strict_script = bool(spec.get("strict_script", False))

    raw_policy = spec.get("policy")
    if isinstance(raw_policy, str):
        policy_mode = raw_policy
        pass_prob = 0.10
        plugin_path = None
    elif isinstance(raw_policy, dict):
        policy_mode = str(raw_policy.get("mode") or "basic_combat")
        pass_prob = float(raw_policy.get("pass_prob", 0.10))
        plugin_path = raw_policy.get("plugin")
    else:
        policy_mode = "basic_combat"
        pass_prob = 0.10
        plugin_path = None

    choose_fn = None
    plugin_errors: list[str] = []
    plugin_fallbacks = 0
    if policy_mode == "plugin" and plugin_path and explore_steps:
        try:
            choose_fn = _resolve_plugin_choose_action(str(plugin_path), plugin_cache if plugin_cache is not None else {})
        except Exception as exc:
            plugin_errors.append(f"load:{type(exc).__name__}: {exc}")
            choose_fn = None

    rng = _scenario_rng(spec)
    plugin_mem: Record = {}

    actions_taken: list[str] = []
    script_idx = 0
    script_matched = 0
    script_skipped = 0

    finish_turn = None
    finish_plays = 0
    for index in range(max_steps):
        if not obs["in_combat"] and obs["pending_choice"] is None:
            break
        t_rem = _remaining_timeout(deadline, sid, scenario_timeout_sec)
        stepped = None
        if index >= explore_steps:
            if obs["pending_choice"] is None:
                end = next((a for a in res["legal_actions"]["actions"] if a["kind"] == "end_turn"), None)
                if end is None:
                    raise headless.HeadlessOracleError(f"{sid}: no legal end_turn in completion phase")
                if end["turn_number"] != finish_turn:
                    finish_turn = end["turn_number"]
                    finish_plays = 0
            # A fresh play or potion can ask for a choice. Reserve the final
            # action for an answer or end_turn within the same hard budget.
            plays_left = min(_FINISH_PLAYS_PER_TURN - finish_plays, max_steps - index - 1)
            stepped = scenario_policy.basic_combat_step(
                client, res, prefer_entries=(), use_potions=use_potions,
                finish_plays_left=plays_left, timeout_sec=t_rem,
            )
            if obs["pending_choice"] is None:
                finish_plays += 1
        elif script_idx < len(script):
            stepped = scenario_policy.try_execute_action(client, res, script[script_idx], plugin=False, timeout_sec=t_rem)
            if stepped is not None:
                script_idx += 1
                script_matched += 1
            elif strict_script:
                raise headless.HeadlessOracleError(
                    f"{sid}: strict action_script[{script_idx}] not legal ({script[script_idx]})"
                )
            else:
                script_idx += 1
                script_skipped += 1

        if stepped is None and policy_mode == "plugin" and choose_fn is not None:
            try:
                chosen = choose_fn(
                    rng,
                    copy.deepcopy(obs),
                    copy.deepcopy(res["legal_actions"]["actions"]),
                    plugin_mem,
                )
            except Exception as exc:
                if len(plugin_errors) < 5:
                    plugin_errors.append(f"step:{type(exc).__name__}: {exc}")
                chosen = None
            t_rem = _remaining_timeout(deadline, sid, scenario_timeout_sec)
            if chosen is not None:
                stepped = scenario_policy.try_execute_action(client, res, chosen, plugin=True, timeout_sec=t_rem)
            if stepped is None:
                plugin_fallbacks += 1

        if stepped is None:
            if policy_mode == "seeded_random":
                stepped = scenario_policy.seeded_random_step(
                    client,
                    res,
                    rng=rng,
                    use_potions=use_potions,
                    pass_prob=pass_prob,
                    timeout_sec=t_rem,
                )
            else:
                stepped = scenario_policy.basic_combat_step(
                    client,
                    res,
                    prefer_entries=prefer_entries,
                    use_potions=use_potions,
                    timeout_sec=t_rem,
                )

        res, desc = stepped
        actions_taken.append(desc)
        obs = res["observation"]

    exported = client.export_trace(path=trace_path, timeout_sec=_remaining_timeout(deadline, sid, scenario_timeout_sec))
    if strict_script and script_matched != len(script):
        raise headless.HeadlessOracleError(f"{sid}: strict action_script stopped after {script_matched}/{len(script)} steps")
    out: Record = {
        "nav_steps": nav_steps,
        "combat_steps": len(actions_taken),
        "finish_steps": max(0, len(actions_taken) - explore_steps),
        "actions_taken": actions_taken,
        "script_matched": script_matched,
        "script_skipped": script_skipped,
        "in_combat": obs["in_combat"],
        "combat_finished": obs["combat_ended"] and obs["pending_choice"] is None,
        "pending_choice": obs["pending_choice"] is not None,
        "run_ended": obs["run_ended"],
        "recorded_events": exported["event_count"],
        "state_origin": obs["state_origin"],
        "policy_mode": policy_mode,
    }
    if plugin_fallbacks:
        out["plugin_fallbacks"] = plugin_fallbacks
    if plugin_errors:
        out["plugin_errors"] = plugin_errors
    return out
