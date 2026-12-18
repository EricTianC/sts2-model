"""Multi-process batch ScenarioSpec runner, structured fuzzer, and semantic coverage reporter."""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import random
import re
import shutil
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, headless, protocol, recording
else:
    import differential
    import headless
    import protocol
    import recording

ROOT = Path(__file__).resolve().parents[2]
INVENTORY_PATH = ROOT / "docs" / "model_behavior_inventory.json"
ENCOUNTERS_DIR = ROOT / "Sts2Model" / "Content" / "Encounters"
SPEC_SCHEMA = "sts2.scenario-spec.v1"
ALL_CHARACTERS = headless.ALL_CHARACTERS
VALID_ACT1 = ("OVERGROWTH", "UNDERDOCKS")
Record = dict[str, Any]

STARTER_FILLERS: dict[str, list[str]] = {
    "IRONCLAD": ["STRIKE_IRONCLAD", "DEFEND_IRONCLAD"],
    "SILENT": ["STRIKE_SILENT", "DEFEND_SILENT"],
    "DEFECT": ["STRIKE_DEFECT", "DEFEND_DEFECT"],
    "NECROBINDER": ["STRIKE_NECROBINDER", "DEFEND_NECROBINDER"],
    "REGENT": ["STRIKE_REGENT", "DEFEND_REGENT"],
    "FOOL": ["STRIKE_FOOL", "DEFEND_FOOL"],
}

_ENCOUNTER_RE = re.compile(
    r'\{\s*id\s*:=\s*"([A-Z0-9_]+)"\s*,\s*roomType\s*:=\s*\.([a-zA-Z]+).*?possibleMonsters\s*:=\s*\[([^\]]*)\]',
    re.DOTALL,
)


def load_catalog(root: Path = ROOT) -> Record:
    """Load canonical v0.115.0 item definitions from model_behavior_inventory.json and Encounters/*.lean."""
    inv_path = root / "docs" / "model_behavior_inventory.json"
    inv = json.loads(inv_path.read_text(encoding="utf-8"))
    by_kind: dict[str, dict[str, Record]] = {
        "cards": {},
        "relics": {},
        "powers": {},
        "potions": {},
        "monsters": {},
    }
    kind_map = {
        "Card": "cards",
        "Relic": "relics",
        "Power": "powers",
        "Potion": "potions",
        "Monster": "monsters",
    }
    for d in inv.get("definitions", []):
        bucket = kind_map.get(d.get("kind"))
        if bucket is not None:
            by_kind[bucket][d["id"]] = d

    encounters: dict[str, Record] = {}
    enc_dir = root / "Sts2Model" / "Content" / "Encounters"
    for act_file in ("Overgrowth.lean", "Underdocks.lean", "Hive.lean", "Glory.lean"):
        p = enc_dir / act_file
        if not p.exists():
            continue
        act_name = p.stem.upper()
        text = p.read_text(encoding="utf-8")
        for m in _ENCOUNTER_RE.finditer(text):
            enc_id, room_type, mons_raw = m.group(1), m.group(2), m.group(3)
            monsters = re.findall(r'"([A-Z0-9_]+)"', mons_raw)
            encounters[enc_id] = {
                "id": enc_id,
                "act": act_name,
                "room_type": room_type,
                "monsters": monsters,
                "is_weak": enc_id.endswith("_WEAK"),
            }

    return {
        "assembly_info": inv.get("assemblyInfo"),
        "source_fingerprint": inv.get("sourceFingerprint"),
        **by_kind,
        "encounters": encounters,
    }


def _card_is_multiplayer_only(defn: Record) -> bool:
    return any(ov.get("name") == "MultiplayerConstraint" for ov in defn.get("overrides", []))


def _card_has_on_play(defn: Record) -> bool:
    return any(ov.get("name") == "OnPlay" for ov in defn.get("overrides", []))


def _normalize_deck_item(item: Any, idx: int, field_name: str) -> tuple[str, bool | None]:
    if isinstance(item, str):
        name = item.strip().upper()
        if not name:
            raise ValueError(f"{field_name}[{idx}] must be a non-empty card ID")
        return name, None
    if isinstance(item, dict):
        raw_entry = item.get("entry")
        if not isinstance(raw_entry, str) or not raw_entry.strip():
            raise ValueError(f"{field_name}[{idx}].entry must be a non-empty string")
        upg = item.get("upgraded")
        if upg is not None and not isinstance(upg, bool):
            raise ValueError(f"{field_name}[{idx}].upgraded must be boolean")
        return raw_entry.strip().upper(), upg
    raise ValueError(f"{field_name}[{idx}] must be string or {{entry, upgraded}} object")


def validate_scenario_spec(spec: Any, catalog: Record) -> tuple[bool, list[str], Record | None]:
    """Strictly validate a sts2.scenario-spec.v1 object against the v0.115.0 catalog."""
    errors: list[str] = []
    if not isinstance(spec, dict):
        return False, ["spec must be a JSON object"], None

    schema = spec.get("schema", SPEC_SCHEMA)
    if schema != SPEC_SCHEMA:
        errors.append(f"unsupported schema '{schema}' (expected '{SPEC_SCHEMA}')")

    sid = spec.get("id")
    if not isinstance(sid, str) or not sid.strip():
        errors.append("missing or invalid 'id'")
    elif not re.fullmatch(r"[A-Za-z0-9._-]{1,120}", sid):
        errors.append(f"id '{sid}' must match [A-Za-z0-9._-]{{1,120}}")

    mode = spec.get("mode")
    if mode not in ("natural_run", "constructed_combat"):
        errors.append(f"invalid mode '{mode}' (expected 'natural_run' or 'constructed_combat')")

    char = spec.get("character")
    if not isinstance(char, str) or char.strip().upper() not in ALL_CHARACTERS:
        errors.append(f"invalid character '{char}' (expected one of {ALL_CHARACTERS})")
    else:
        char = char.strip().upper()

    seed = spec.get("seed")
    if not isinstance(seed, str) or not seed.strip():
        errors.append("missing or invalid 'seed'")

    asc = spec.get("ascension", 0)
    if type(asc) is not int or not (0 <= asc <= 10):
        errors.append(f"ascension must be int in 0..10 (got {asc!r})")

    act1 = spec.get("act1")
    if act1 is not None:
        if not isinstance(act1, str) or act1.strip().upper() not in VALID_ACT1:
            errors.append(f"act1 must be one of {VALID_ACT1} (got {act1!r})")
        else:
            act1 = act1.strip().upper()

    for num_field, lo in (("max_hp", 1), ("hp", 1), ("gold", 0)):
        val = spec.get(num_field)
        if val is not None and (type(val) is not int or val < lo):
            errors.append(f"{num_field} must be int >= {lo} (got {val!r})")
    if (
        type(spec.get("hp")) is int
        and type(spec.get("max_hp")) is int
        and spec["hp"] > spec["max_hp"]
    ):
        errors.append(f"hp ({spec['hp']}) cannot exceed max_hp ({spec['max_hp']})")

    keep_starting_relics = spec.get("keep_starting_relics", True)
    if not isinstance(keep_starting_relics, bool):
        errors.append("keep_starting_relics must be boolean")

    encounter = spec.get("encounter")
    if encounter is not None:
        if mode != "constructed_combat":
            errors.append("'encounter' is only allowed in constructed_combat mode")
        elif not isinstance(encounter, str) or encounter.strip().upper() not in catalog["encounters"]:
            errors.append(f"unknown encounter '{encounter}'")
        else:
            encounter = encounter.strip().upper()

    deck_norm: list[Record] | None = None
    deck_counts: dict[tuple[str, bool], int] = {}
    deck_entry_counts: dict[str, int] = {}
    if spec.get("deck") is not None:
        if mode != "constructed_combat":
            errors.append("'deck' is only allowed in constructed_combat mode")
        elif not isinstance(spec["deck"], list) or len(spec["deck"]) == 0:
            errors.append("'deck' must be a non-empty list")
        else:
            deck_norm = []
            for idx, item in enumerate(spec["deck"]):
                try:
                    c_entry, upg = _normalize_deck_item(item, idx, "deck")
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if c_entry not in catalog["cards"]:
                    errors.append(f"unknown card in deck[{idx}]: '{c_entry}'")
                    continue
                upg_bool = bool(upg)
                deck_norm.append({"entry": c_entry, "upgraded": upg_bool})
                deck_counts[(c_entry, upg_bool)] = deck_counts.get((c_entry, upg_bool), 0) + 1
                deck_entry_counts[c_entry] = deck_entry_counts.get(c_entry, 0) + 1

    draw_order_norm: list[Record] | None = None
    if spec.get("draw_order") is not None:
        if mode != "constructed_combat":
            errors.append("'draw_order' is only allowed in constructed_combat mode")
        elif not isinstance(spec["draw_order"], list):
            errors.append("'draw_order' must be a list")
        else:
            draw_order_norm = []
            used_exact: dict[tuple[str, bool], int] = {}
            used_any: dict[str, int] = {}
            for idx, item in enumerate(spec["draw_order"]):
                try:
                    c_entry, upg = _normalize_deck_item(item, idx, "draw_order")
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if c_entry not in catalog["cards"]:
                    errors.append(f"unknown card in draw_order[{idx}]: '{c_entry}'")
                    continue
                if deck_norm is not None:
                    if upg is not None:
                        used_exact[(c_entry, upg)] = used_exact.get((c_entry, upg), 0) + 1
                        if used_exact[(c_entry, upg)] > deck_counts.get((c_entry, upg), 0):
                            errors.append(f"draw_order[{idx}] ({c_entry}, upgraded={upg}) exceeds count in deck")
                    used_any[c_entry] = used_any.get(c_entry, 0) + 1
                    if used_any[c_entry] > deck_entry_counts.get(c_entry, 0):
                        errors.append(f"draw_order[{idx}] ({c_entry}) exceeds count in deck")
                out_item: Record = {"entry": c_entry}
                if upg is not None:
                    out_item["upgraded"] = upg
                draw_order_norm.append(out_item)

    relics_norm: list[str] | None = None
    if spec.get("relics") is not None:
        if mode != "constructed_combat":
            errors.append("'relics' is only allowed in constructed_combat mode")
        elif not isinstance(spec["relics"], list):
            errors.append("'relics' must be a list")
        else:
            relics_norm = []
            for idx, r in enumerate(spec["relics"]):
                if not isinstance(r, str) or r.strip().upper() not in catalog["relics"]:
                    errors.append(f"unknown relic in relics[{idx}]: {r!r}")
                else:
                    relics_norm.append(r.strip().upper())

    potions_norm: list[str] | None = None
    if spec.get("potions") is not None:
        if mode != "constructed_combat":
            errors.append("'potions' is only allowed in constructed_combat mode")
        elif not isinstance(spec["potions"], list):
            errors.append("'potions' must be a list")
        else:
            potions_norm = []
            for idx, pot in enumerate(spec["potions"]):
                if not isinstance(pot, str) or pot.strip().upper() not in catalog["potions"]:
                    errors.append(f"unknown potion in potions[{idx}]: {pot!r}")
                else:
                    potions_norm.append(pot.strip().upper())

    action_script = spec.get("action_script")
    if action_script is not None:
        if not isinstance(action_script, list):
            errors.append("'action_script' must be a list")
        else:
            allowed_kinds = {"play_card", "use_potion", "discard_potion", "end_turn", "answer_choice"}
            for idx, st in enumerate(action_script):
                if not isinstance(st, dict) or st.get("kind") not in allowed_kinds:
                    errors.append(f"action_script[{idx}] invalid kind (expected one of {sorted(allowed_kinds)})")

    max_steps = spec.get("max_steps", 80)
    if type(max_steps) is not int or not (1 <= max_steps <= 250):
        errors.append(f"max_steps must be int in 1..250 (got {max_steps!r})")

    prefer_entries_raw = spec.get("prefer_entries", [])
    if not isinstance(prefer_entries_raw, list) or not all(isinstance(x, str) for x in prefer_entries_raw):
        errors.append("prefer_entries must be list[str]")
    prefer_entries = [x.strip().upper() for x in prefer_entries_raw] if isinstance(prefer_entries_raw, list) else []

    use_potions_policy = spec.get("use_potions_policy", True)
    if not isinstance(use_potions_policy, bool):
        errors.append("use_potions_policy must be boolean")

    strict_script = spec.get("strict_script", False)
    if not isinstance(strict_script, bool):
        errors.append("strict_script must be boolean")

    if errors:
        return False, errors, None

    normalized: Record = {
        "schema": SPEC_SCHEMA,
        "id": sid,
        "mode": mode,
        "character": char,
        "seed": seed,
        "ascension": asc,
        "max_steps": max_steps,
        "prefer_entries": prefer_entries,
        "use_potions_policy": use_potions_policy,
        "strict_script": strict_script,
    }
    for key, val in (
        ("act1", act1),
        ("encounter", encounter),
        ("max_hp", spec.get("max_hp")),
        ("hp", spec.get("hp")),
        ("gold", spec.get("gold")),
        ("deck", deck_norm),
        ("draw_order", draw_order_norm),
        ("relics", relics_norm),
        ("potions", potions_norm),
        ("action_script", action_script),
        ("tags", spec.get("tags")),
        ("rationale", spec.get("rationale")),
    ):
        if val is not None:
            normalized[key] = val
    if not keep_starting_relics:
        normalized["keep_starting_relics"] = False
    return True, [], normalized


def load_specs_from_path(path: Path) -> list[tuple[str, Any]]:
    """Load specs from a single .json/.jsonl file or recursively from a directory."""
    files: list[Path] = []
    if path.is_dir():
        files = sorted(
            p for p in path.rglob("*")
            if p.is_file() and p.suffix.lower() in (".json", ".jsonl")
        )
    elif path.is_file():
        files = [path]
    else:
        raise FileNotFoundError(f"Specs path not found: {path}")

    items: list[tuple[str, Any]] = []
    for f in files:
        text = f.read_text(encoding="utf-8").strip()
        if not text:
            continue
        if f.suffix.lower() == ".jsonl":
            for lineno, line in enumerate(text.splitlines(), 1):
                s = line.strip()
                if not s or s.startswith("#") or s.startswith("```"):
                    continue
                try:
                    items.append((f"{f.name}:{lineno}", json.loads(s)))
                except json.JSONDecodeError as exc:
                    items.append((f"{f.name}:{lineno}", {"_parse_error": str(exc), "_raw": s[:200]}))
        else:
            try:
                parsed = json.loads(text)
            except json.JSONDecodeError as exc:
                items.append((f.name, {"_parse_error": str(exc), "_raw": text[:200]}))
                continue
            if isinstance(parsed, list):
                for idx, obj in enumerate(parsed):
                    items.append((f"{f.name}[{idx}]", obj))
            elif isinstance(parsed, dict) and isinstance(parsed.get("scenarios"), list):
                for idx, obj in enumerate(parsed["scenarios"]):
                    items.append((f"{f.name}.scenarios[{idx}]", obj))
            else:
                items.append((f.name, parsed))
    return items


def _try_execute_script_step(
    client: headless.HeadlessOracleClient,
    res: Record,
    step_spec: Record,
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
            return client.step("answer_choice", skip=True), "script:answer_choice:skip"
        opt_indices = step_spec.get("option_indices")
        if isinstance(opt_indices, list):
            valid = [i for i in opt_indices if isinstance(i, int) and 0 <= i < len(c["options"])]
            if len(valid) < c["min_select"] or len(valid) > c["max_select"]:
                return None
            if c["is_combat_pile_choice"]:
                ccis = [c["options"][i]["combat_card_index"] for i in valid]
                return client.step("answer_choice", combat_card_indices=ccis), f"script:answer_choice:{ccis}"
            return client.step("answer_choice", option_indices=valid), f"script:answer_choice:{valid}"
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
        return client.step("play_card", **kwargs), f"script:play_card:{pick['entry']}@{pick['combat_card_index']}"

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
        return client.step("use_potion", **kwargs), f"script:use_potion:{pick['entry']}@{pick['slot']}"

    if kind == "discard_potion":
        slot_want = step_spec.get("slot")
        pots = [a for a in acts if a["kind"] == "discard_potion"]
        pick = next((p for p in pots if slot_want is None or p["slot"] == slot_want), None)
        if pick is None:
            return None
        return client.step("discard_potion", slot=pick["slot"]), f"script:discard_potion:{pick['entry']}@{pick['slot']}"

    if kind == "end_turn":
        if any(a["kind"] == "end_turn" for a in acts):
            return client.step("end_turn"), "script:end_turn"
        return None

    return None


def _policy_step(
    client: headless.HeadlessOracleClient,
    res: Record,
    *,
    prefer_entries: tuple[str, ...],
    use_potions: bool,
) -> tuple[Record, str]:
    """Deterministic fallback policy that also exercises potions when requested."""
    acts = res["legal_actions"]["actions"]
    choices = [a for a in acts if a["kind"] == "answer_choice"]
    if choices:
        c = choices[0]["choice"]
        count = min(c["min_select"], len(c["options"]))
        if c["is_combat_pile_choice"]:
            ccis = [c["options"][i]["combat_card_index"] for i in range(count)]
            return client.step("answer_choice", combat_card_indices=ccis), f"answer_choice:{ccis}"
        return client.step("answer_choice", option_indices=list(range(count))), f"answer_choice:0..{count}"

    if use_potions:
        pots = [a for a in acts if a["kind"] == "use_potion"]
        if pots:
            pick = None
            for entry_name in prefer_entries:
                pick = next((p for p in pots if p["entry"] == entry_name), None)
                if pick is not None:
                    break
            if pick is None:
                pick = pots[0]
            kwargs: Record = {"slot": pick["slot"]}
            if pick["valid_targets"]:
                kwargs["target_id"] = pick["valid_targets"][0]
            return client.step("use_potion", **kwargs), f"use_potion:{pick['entry']}@{pick['slot']}"

    return headless._deterministic_policy_step(client, res, prefer_entries=prefer_entries)


def execute_scenario(
    client: headless.HeadlessOracleClient,
    spec: Record,
    trace_path: Path,
) -> Record:
    """Execute one validated ScenarioSpec in HeadlessOracle and export its .sts2rec trace."""
    reset_req: Record = {
        "mode": spec["mode"],
        "character": spec["character"],
        "seed": spec["seed"],
        "ascension": spec.get("ascension", 0),
    }
    for k in ("act1", "encounter", "max_hp", "hp", "gold", "deck", "draw_order", "relics", "potions", "keep_starting_relics"):
        if k in spec:
            reset_req[k] = spec[k]

    res = client.reset(**reset_req)
    obs = res["observation"]

    nav_steps = 0
    while not obs["in_combat"] and nav_steps < 8:
        res, _ = headless._deterministic_policy_step(client, res)
        obs = res["observation"]
        nav_steps += 1
    if not obs["in_combat"]:
        raise headless.HeadlessOracleError(
            f"{spec['id']}: failed to enter combat after {nav_steps} nav steps (room={obs['room_type']})"
        )

    prefer_entries = tuple(spec.get("prefer_entries") or ())
    use_potions = bool(spec.get("use_potions_policy", True))
    max_steps = int(spec.get("max_steps", 80))
    script = list(spec.get("action_script") or [])
    strict_script = bool(spec.get("strict_script", False))

    actions_taken: list[str] = []
    script_idx = 0
    script_matched = 0
    script_skipped = 0

    for _ in range(max_steps):
        if not obs["in_combat"] and obs["pending_choice"] is None:
            break
        stepped = None
        if script_idx < len(script):
            stepped = _try_execute_script_step(client, res, script[script_idx])
            if stepped is not None:
                script_idx += 1
                script_matched += 1
            elif strict_script:
                raise headless.HeadlessOracleError(
                    f"{spec['id']}: strict action_script[{script_idx}] not legal ({script[script_idx]})"
                )
            else:
                script_idx += 1
                script_skipped += 1
        if stepped is None:
            stepped = _policy_step(client, res, prefer_entries=prefer_entries, use_potions=use_potions)
        res, desc = stepped
        actions_taken.append(desc)
        obs = res["observation"]

    exported = client.export_trace(path=trace_path)
    return {
        "nav_steps": nav_steps,
        "combat_steps": len(actions_taken),
        "actions_taken": actions_taken,
        "script_matched": script_matched,
        "script_skipped": script_skipped,
        "combat_finished": not obs["in_combat"],
        "run_ended": obs["run_ended"],
        "recorded_events": exported["event_count"],
        "state_origin": obs["state_origin"],
    }


def extract_trace_coverage(trace_path: Path, combat_index: int = 1) -> Record:
    """Extract observed semantic execution coverage directly from a recorded .sts2rec trace."""
    cards_played_base: set[str] = set()
    cards_played_upgraded: set[str] = set()
    potions_used: set[str] = set()
    relics_present: set[str] = set()
    powers_observed: set[str] = set()
    monsters_encountered: set[str] = set()
    encounters_seen: set[str] = set()
    rng_streams_consumed: set[str] = set()
    choice_steps_executed = 0

    initial_rng: dict[str, int] = {}
    base_run_state: Record | None = None
    first, last = recording.combat_bounds(trace_path, combat_index)

    for raw in recording.recording_range(trace_path, first, last):
        row = json.loads(raw)
        kind = row["event_kind"]
        payload = row.get("payload") or {}
        snap = row.get("state_snapshot")
        if isinstance(snap, dict):
            rs = snap.get("run_state")
            if isinstance(rs, dict):
                if rs.get("run_state_mode") in (None, "full"):
                    base_run_state = rs
                else:
                    snap = protocol.normalize_snapshot(snap, base_run_state)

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
                rngs = snap.get("run_state", {}).get("run_rng_set", {}).get("rngs", {})
                for name, st in rngs.items():
                    if isinstance(st, dict) and "counter" in st:
                        initial_rng[name] = int(st["counter"])

        if kind == "action_before_execute":
            action = payload.get("action") or {}
            cls = action.get("action_class")
            if cls == "PlayCardAction":
                c_entry = str(action.get("card_model_id", "")).removeprefix("CARD.")
                upg = int(action.get("card_upgrade_level") or 0)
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

        elif kind == "combat_history_entry":
            he = payload.get("history_entry") or {}
            p_id = he.get("power_id")
            if isinstance(p_id, str) and p_id:
                powers_observed.add(p_id.removeprefix("POWER."))

        if isinstance(snap, dict):
            cs = snap.get("combat_state")
            if isinstance(cs, dict):
                for cr in cs.get("creatures", []):
                    mid = str(cr.get("model_id", ""))
                    if mid.startswith("MONSTER."):
                        monsters_encountered.add(mid.removeprefix("MONSTER."))
                    for pw in cr.get("powers", []):
                        pe = pw.get("entry") or str(pw.get("id", "")).removeprefix("POWER.")
                        if pe:
                            powers_observed.add(pe)
            rngs = snap.get("run_state", {}).get("run_rng_set", {}).get("rngs", {})
            for name, st in rngs.items():
                if isinstance(st, dict) and name in initial_rng and int(st.get("counter", 0)) > initial_rng[name]:
                    rng_streams_consumed.add(name)

    return {
        "cards_played_base": sorted(cards_played_base),
        "cards_played_upgraded": sorted(cards_played_upgraded),
        "potions_used": sorted(potions_used),
        "relics_present": sorted(relics_present),
        "powers_observed": sorted(powers_observed),
        "monsters_encountered": sorted(monsters_encountered),
        "encounters_seen": sorted(encounters_seen),
        "rng_streams_consumed": sorted(rng_streams_consumed),
        "choice_steps_executed": choice_steps_executed,
    }


def normalize_diff_path(path: str) -> str:
    """Collapse numeric creature/index IDs so identical structural bugs cluster cleanly."""
    p = re.sub(r"creatures\.\d+", "creatures.*", path)
    p = re.sub(r"players\.\d+", "players.*", p)
    p = re.sub(r"\[\d+\]", "[*]", p)
    return p


def divergence_signature(status: str, diff_report: Record | None, error: str | None) -> str | None:
    if status == "MATCH":
        return None
    if diff_report and diff_report.get("first_divergence"):
        fd = diff_report["first_divergence"]
        label = fd.get("label", "?")
        paths = sorted({normalize_diff_path(d["path"]) for d in (fd.get("differences") or [])[:6]})
        return f"DIVERGED:{label}:{'|'.join(paths)}"
    msg = (error or (diff_report.get("error") if diff_report else None) or "unknown").strip()
    msg_norm = re.sub(r"seq \d+", "seq *", msg)
    msg_norm = re.sub(r"\b\d+\b", "*", msg_norm)[:140]
    return f"{status}:{msg_norm}"


def _classify_status(diff_report: Record) -> str:
    st = str(diff_report.get("status") or "").lower()
    return {
        "match": "MATCH",
        "diverged": "DIVERGED",
        "incomplete": "INCOMPLETE",
        "unsupported": "UNSUPPORTED",
    }.get(st, "UNSUPPORTED")


def _worker_chunk(task: Record) -> Record:
    """Run a chunk of validated specs using one persistent HeadlessOracle + one persistent sts2sim worker."""
    specs: list[Record] = task["specs"]
    out_dir = Path(task["out_dir"])
    traces_dir = out_dir / "traces"
    div_dir = out_dir / "divergences"
    traces_dir.mkdir(parents=True, exist_ok=True)
    div_dir.mkdir(parents=True, exist_ok=True)
    data_dir: str | None = task["data_dir"]
    keep_traces: str = task["keep_traces"]
    worker_id: int = task["worker_id"]

    results: list[Record] = []
    caps: Record | None = None

    def open_oracle() -> headless.HeadlessOracleClient:
        c = headless.HeadlessOracleClient(data_dir=data_dir)
        c.__enter__()
        return c

    oracle: headless.HeadlessOracleClient | None = None
    driver_cm: Any = None
    run_lean: Any = None

    try:
        oracle = open_oracle()
        caps = oracle.describe_capabilities()
        driver_cm = differential._driver()
        run_lean = driver_cm.__enter__()

        for spec in specs:
            sid = spec["id"]
            t0 = time.monotonic()
            tmp_trace = traces_dir / f".tmp_w{worker_id}_{sid}.sts2rec"
            final_trace = traces_dir / f"{sid}.sts2rec"
            status = "ORACLE_ERROR"
            error: str | None = None
            exec_info: Record | None = None
            diff_report: Record | None = None
            cov: Record | None = None
            sig: str | None = None
            kept_trace: str | None = None
            diff_json_path: str | None = None

            try:
                exec_info = execute_scenario(oracle, spec, tmp_trace)
                cov = extract_trace_coverage(tmp_trace, 1)
                diff_report, _ = differential._analyze(tmp_trace, 1, run_lean)
                status = _classify_status(diff_report)
                error = diff_report.get("error")
                sig = divergence_signature(status, diff_report, error)
            except headless.HeadlessOracleError as exc:
                status = "ORACLE_ERROR"
                error = str(exc)
                sig = divergence_signature(status, None, error)
                # Restart oracle process cleanly on error to prevent state contamination.
                try:
                    oracle.__exit__(None, None, None)
                except Exception:
                    pass
                oracle = open_oracle()
            except Exception as exc:
                status = "ORACLE_ERROR"
                error = f"{type(exc).__name__}: {exc}"
                sig = divergence_signature(status, None, error)
                try:
                    oracle.__exit__(None, None, None)
                except Exception:
                    pass
                oracle = open_oracle()
                try:
                    driver_cm.__exit__(None, None, None)
                except Exception:
                    pass
                driver_cm = differential._driver()
                run_lean = driver_cm.__enter__()

            elapsed_ms = int((time.monotonic() - t0) * 1000)

            should_keep_trace = (
                tmp_trace.exists()
                and (
                    keep_traces == "all"
                    or (keep_traces in ("diverged", "diverged_and_novel") and status in ("DIVERGED", "UNSUPPORTED", "INCOMPLETE"))
                )
            )
            if should_keep_trace:
                shutil.move(str(tmp_trace), str(final_trace))
                kept_trace = str(final_trace.relative_to(out_dir))
            elif tmp_trace.exists():
                if keep_traces == "diverged_and_novel":
                    # Move to final path temporarily; coordinator prunes non-novel matches after merging coverage.
                    shutil.move(str(tmp_trace), str(final_trace))
                    kept_trace = str(final_trace.relative_to(out_dir))
                else:
                    tmp_trace.unlink(missing_ok=True)

            first_div_summary = None
            frames_matched = 0
            frames_total = 0
            if diff_report is not None:
                frames = diff_report.get("frames") or []
                frames_total = len(frames)
                frames_matched = sum(1 for f in frames if not f.get("differences"))
                fd = diff_report.get("first_divergence")
                if fd is not None:
                    first_div_summary = {
                        "seq": fd["seq"],
                        "label": fd["label"],
                        "differences": (fd.get("differences") or [])[:12],
                    }
                if status in ("DIVERGED", "UNSUPPORTED"):
                    dp = div_dir / f"{sid}.diff.json"
                    dp.write_text(
                        json.dumps(
                            {
                                "id": sid,
                                "status": status,
                                "signature": sig,
                                "spec": spec,
                                "trace_path": kept_trace,
                                "error": error,
                                "frames_matched": frames_matched,
                                "frames_total": frames_total,
                                "first_divergence": first_div_summary,
                                "coverage": cov,
                            },
                            indent=2,
                            ensure_ascii=False,
                        )
                        + "\n",
                        encoding="utf-8",
                    )
                    diff_json_path = str(dp.relative_to(out_dir))

            results.append(
                {
                    "id": sid,
                    "mode": spec["mode"],
                    "character": spec["character"],
                    "seed": spec["seed"],
                    "status": status,
                    "signature": sig,
                    "elapsed_ms": elapsed_ms,
                    "combat_finished": exec_info["combat_finished"] if exec_info else False,
                    "combat_steps": exec_info["combat_steps"] if exec_info else 0,
                    "recorded_events": exec_info["recorded_events"] if exec_info else 0,
                    "frames_matched": frames_matched,
                    "frames_total": frames_total,
                    "error": error,
                    "first_divergence": first_div_summary,
                    "coverage": cov,
                    "trace_path": kept_trace,
                    "diff_json_path": diff_json_path,
                    "tags": spec.get("tags") or [],
                }
            )
    finally:
        if driver_cm is not None:
            try:
                driver_cm.__exit__(None, None, None)
            except Exception:
                pass
        if oracle is not None:
            try:
                oracle.__exit__(None, None, None)
            except Exception:
                pass

    return {"worker_id": worker_id, "oracle_capabilities": caps, "results": results}


def generate_fuzz_specs(
    catalog: Record,
    *,
    count: int,
    fuzz_seed: int = 20260401,
    coverage_report: Record | None = None,
    natural_ratio: float = 0.25,
) -> list[Record]:
    """Zero-LLM deterministic structured fuzzer targeting diverse characters, cards, relics, potions, and encounters."""
    rng = random.Random(fuzz_seed)

    solo_playable_cards = sorted(
        cid
        for cid, d in catalog["cards"].items()
        if not _card_is_multiplayer_only(d) and _card_has_on_play(d)
    )
    all_relics = sorted(catalog["relics"].keys())
    all_potions = sorted(catalog["potions"].keys())
    all_encounters = sorted(catalog["encounters"].keys())
    weak_encounters = [e for e in all_encounters if catalog["encounters"][e]["is_weak"]]
    normal_encounters = [e for e in all_encounters if not catalog["encounters"][e]["is_weak"]]

    if coverage_report and isinstance(coverage_report.get("uncovered"), dict):
        uncov = coverage_report["uncovered"]
        priority_cards = [c for c in uncov.get("cards_played_base", []) if c in solo_playable_cards]
        priority_potions = [p for p in uncov.get("potions_used", []) if p in catalog["potions"]]
        priority_relics = [r for r in uncov.get("relics_present", []) if r in catalog["relics"]]
        priority_encounters = [e for e in uncov.get("encounters_seen", []) if e in catalog["encounters"]]
    else:
        priority_cards = list(solo_playable_cards)
        priority_potions = list(all_potions)
        priority_relics = list(all_relics)
        priority_encounters = list(all_encounters)

    rng.shuffle(priority_cards)
    rng.shuffle(priority_potions)
    rng.shuffle(priority_relics)
    rng.shuffle(priority_encounters)

    specs: list[Record] = []
    natural_count = max(0, int(round(count * natural_ratio)))
    card_cursor = 0
    relic_cursor = 0
    potion_cursor = 0
    enc_cursor = 0

    for i in range(count):
        char = ALL_CHARACTERS[i % len(ALL_CHARACTERS)]
        seed_str = f"FUZZ_{fuzz_seed}_{i:04d}"
        if i < natural_count:
            act1 = VALID_ACT1[i % len(VALID_ACT1)]
            specs.append(
                {
                    "schema": SPEC_SCHEMA,
                    "id": f"fuzz_nat_{i:04d}_{char.lower()}",
                    "mode": "natural_run",
                    "character": char,
                    "seed": seed_str,
                    "act1": act1,
                    "ascension": rng.choice([0, 0, 0, 1, 5, 10]),
                    "max_steps": 80,
                    "tags": ["fuzz", "natural_run", act1.lower()],
                }
            )
            continue

        # Pick 2-3 target cards (preferring uncovered) + starter fillers so energy & combat play smoothly.
        target_cards: list[Record] = []
        prefer_entries: list[str] = []
        for _ in range(rng.choice([2, 3])):
            if priority_cards:
                c_id = priority_cards[card_cursor % len(priority_cards)]
                card_cursor += 1
            else:
                c_id = rng.choice(solo_playable_cards)
            upg = rng.random() < 0.35
            target_cards.append({"entry": c_id, "upgraded": upg})
            prefer_entries.append(c_id)

        fillers = STARTER_FILLERS[char]
        deck = list(target_cards) + [
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
        ]
        draw_order = list(target_cards) + [{"entry": fillers[0], "upgraded": False}]

        relics: list[str] = []
        for _ in range(rng.choice([0, 1, 1, 2])):
            if priority_relics:
                r_id = priority_relics[relic_cursor % len(priority_relics)]
                relic_cursor += 1
            else:
                r_id = rng.choice(all_relics)
            if r_id not in relics:
                relics.append(r_id)

        potions: list[str] = []
        if rng.random() < 0.65:
            if priority_potions:
                p_id = priority_potions[potion_cursor % len(priority_potions)]
                potion_cursor += 1
            else:
                p_id = rng.choice(all_potions)
            potions.append(p_id)
            prefer_entries.insert(0, p_id)

        if priority_encounters and rng.random() < 0.7:
            enc_id = priority_encounters[enc_cursor % len(priority_encounters)]
            enc_cursor += 1
        else:
            enc_id = rng.choice(weak_encounters if rng.random() < 0.5 else normal_encounters)

        spec: Record = {
            "schema": SPEC_SCHEMA,
            "id": f"fuzz_con_{i:04d}_{char.lower()}",
            "mode": "constructed_combat",
            "character": char,
            "seed": seed_str,
            "encounter": enc_id,
            "deck": deck,
            "draw_order": draw_order,
            "prefer_entries": prefer_entries,
            "use_potions_policy": True,
            "max_steps": 60,
            "tags": ["fuzz", "constructed_combat"],
        }
        if relics:
            spec["relics"] = relics
        if potions:
            spec["potions"] = potions
        if rng.random() < 0.2:
            spec["max_hp"] = 80
            spec["hp"] = rng.choice([12, 25, 80])
        specs.append(spec)

    return specs


def build_coverage_report(results: list[Record], catalog: Record) -> Record:
    """Aggregate observed semantic coverage across all executed scenarios and compute uncovered gaps."""
    agg = {
        "cards_played_base": set(),
        "cards_played_upgraded": set(),
        "potions_used": set(),
        "relics_present": set(),
        "powers_observed": set(),
        "monsters_encountered": set(),
        "encounters_seen": set(),
        "rng_streams_consumed": set(),
    }
    choice_total = 0
    for r in results:
        cov = r.get("coverage")
        if not isinstance(cov, dict):
            continue
        for k in agg:
            agg[k].update(cov.get(k) or [])
        choice_total += int(cov.get("choice_steps_executed") or 0)

    cards_any = agg["cards_played_base"] | agg["cards_played_upgraded"]
    all_cards = sorted(catalog["cards"].keys())
    all_relics = sorted(catalog["relics"].keys())
    all_potions = sorted(catalog["potions"].keys())
    all_powers = sorted(catalog["powers"].keys())
    all_monsters = sorted(catalog["monsters"].keys())
    all_encounters = sorted(catalog["encounters"].keys())

    def ratio(done: int, total: int) -> float:
        return round((done / total) * 100.0, 2) if total > 0 else 0.0

    return {
        "schema": "sts2.semantic-coverage.v1",
        "metrics": {
            "cards_played_any": {"covered": len(cards_any), "total": len(all_cards), "pct": ratio(len(cards_any), len(all_cards))},
            "cards_played_base": {"covered": len(agg["cards_played_base"]), "total": len(all_cards), "pct": ratio(len(agg["cards_played_base"]), len(all_cards))},
            "cards_played_upgraded": {"covered": len(agg["cards_played_upgraded"]), "total": len(all_cards), "pct": ratio(len(agg["cards_played_upgraded"]), len(all_cards))},
            "potions_used": {"covered": len(agg["potions_used"]), "total": len(all_potions), "pct": ratio(len(agg["potions_used"]), len(all_potions))},
            "relics_present": {"covered": len(agg["relics_present"]), "total": len(all_relics), "pct": ratio(len(agg["relics_present"]), len(all_relics))},
            "powers_observed": {"covered": len(agg["powers_observed"]), "total": len(all_powers), "pct": ratio(len(agg["powers_observed"]), len(all_powers))},
            "monsters_encountered": {"covered": len(agg["monsters_encountered"]), "total": len(all_monsters), "pct": ratio(len(agg["monsters_encountered"]), len(all_monsters))},
            "encounters_seen": {"covered": len(agg["encounters_seen"]), "total": len(all_encounters), "pct": ratio(len(agg["encounters_seen"]), len(all_encounters))},
            "rng_streams_consumed": sorted(agg["rng_streams_consumed"]),
            "choice_steps_executed": choice_total,
        },
        "covered": {k: sorted(v) for k, v in agg.items()},
        "uncovered": {
            "cards_played_base": [c for c in all_cards if c not in agg["cards_played_base"]],
            "cards_played_upgraded": [c for c in all_cards if c not in agg["cards_played_upgraded"]],
            "potions_used": [p for p in all_potions if p not in agg["potions_used"]],
            "relics_present": [r for r in all_relics if r not in agg["relics_present"]],
            "powers_observed": [p for p in all_powers if p not in agg["powers_observed"]],
            "monsters_encountered": [m for m in all_monsters if m not in agg["monsters_encountered"]],
            "encounters_seen": [e for e in all_encounters if e not in agg["encounters_seen"]],
        },
    }


def run_batch(
    raw_specs: list[tuple[str, Any]],
    *,
    out_dir: Path,
    workers: int = 4,
    keep_traces: str = "diverged",
    data_dir: str | None = None,
    catalog: Record | None = None,
) -> tuple[Record, Record]:
    """Validate, execute in parallel, diff, deduplicate divergences, and emit summary + coverage reports."""
    t_start = time.monotonic()
    cat = catalog or load_catalog()
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "traces").mkdir(parents=True, exist_ok=True)
    (out_dir / "divergences").mkdir(parents=True, exist_ok=True)

    valid_specs: list[Record] = []
    seen_ids: set[str] = set()
    invalid_results: list[Record] = []

    for origin, obj in raw_specs:
        if isinstance(obj, dict) and "_parse_error" in obj:
            invalid_results.append(
                {
                    "id": f"parse_error_{len(invalid_results)}",
                    "origin": origin,
                    "status": "INVALID_SCENARIO",
                    "signature": "INVALID_SCENARIO:json_parse_error",
                    "error": obj["_parse_error"],
                }
            )
            continue
        ok, errs, norm = validate_scenario_spec(obj, cat)
        if not ok or norm is None:
            invalid_results.append(
                {
                    "id": str(obj.get("id")) if isinstance(obj, dict) and obj.get("id") else f"invalid_{len(invalid_results)}",
                    "origin": origin,
                    "status": "INVALID_SCENARIO",
                    "signature": "INVALID_SCENARIO:schema_or_catalog",
                    "error": "; ".join(errs),
                }
            )
            continue
        if norm["id"] in seen_ids:
            invalid_results.append(
                {
                    "id": norm["id"],
                    "origin": origin,
                    "status": "INVALID_SCENARIO",
                    "signature": "INVALID_SCENARIO:duplicate_id",
                    "error": f"duplicate scenario id '{norm['id']}'",
                }
            )
            continue
        seen_ids.add(norm["id"])
        valid_specs.append(norm)

    effective_workers = max(1, min(workers, len(valid_specs))) if valid_specs else 1
    chunks: list[list[Record]] = [[] for _ in range(effective_workers)]
    for idx, spec in enumerate(valid_specs):
        chunks[idx % effective_workers].append(spec)

    tasks = [
        {
            "worker_id": wid,
            "specs": chunk,
            "out_dir": str(out_dir),
            "data_dir": data_dir,
            "keep_traces": keep_traces,
        }
        for wid, chunk in enumerate(chunks)
        if chunk
    ]

    oracle_caps: Record | None = None
    exec_results: list[Record] = []

    if len(tasks) == 1:
        wres = _worker_chunk(tasks[0])
        oracle_caps = wres["oracle_capabilities"]
        exec_results.extend(wres["results"])
    elif len(tasks) > 1:
        with concurrent.futures.ProcessPoolExecutor(max_workers=len(tasks)) as pool:
            futs = [pool.submit(_worker_chunk, t) for t in tasks]
            for fut in concurrent.futures.as_completed(futs):
                wres = fut.result()
                if oracle_caps is None and wres["oracle_capabilities"] is not None:
                    oracle_caps = wres["oracle_capabilities"]
                exec_results.extend(wres["results"])

    # Preserve deterministic input order by spec id.
    id_order = {s["id"]: i for i, s in enumerate(valid_specs)}
    exec_results.sort(key=lambda r: id_order.get(r["id"], 10**9))

    # For diverged_and_novel: retain MATCH traces only when they add brand-new observed coverage.
    if keep_traces == "diverged_and_novel":
        seen_cov: dict[str, set[str]] = {
            k: set()
            for k in ("cards_played_base", "cards_played_upgraded", "potions_used", "powers_observed", "monsters_encountered")
        }
        for r in exec_results:
            cov = r.get("coverage") or {}
            novel = False
            for k, bucket in seen_cov.items():
                vals = set(cov.get(k) or [])
                if vals - bucket:
                    novel = True
                    bucket.update(vals)
            r["novel_coverage"] = novel
            if r["status"] == "MATCH" and not novel and r.get("trace_path"):
                tp = out_dir / r["trace_path"]
                tp.unlink(missing_ok=True)
                r["trace_path"] = None

    all_results = exec_results + invalid_results
    elapsed_sec = round(time.monotonic() - t_start, 3)

    status_counts: dict[str, int] = {}
    clusters: dict[str, Record] = {}
    total_frames = 0
    matched_frames = 0
    for r in all_results:
        st = r["status"]
        status_counts[st] = status_counts.get(st, 0) + 1
        total_frames += int(r.get("frames_total") or 0)
        matched_frames += int(r.get("frames_matched") or 0)
        sig = r.get("signature")
        if sig:
            c = clusters.get(sig)
            if c is None:
                clusters[sig] = {
                    "signature": sig,
                    "status": st,
                    "count": 1,
                    "example_ids": [r["id"]],
                    "example_diff_json": r.get("diff_json_path"),
                    "example_trace": r.get("trace_path"),
                    "sample_error": r.get("error"),
                }
            else:
                c["count"] += 1
                if len(c["example_ids"]) < 8:
                    c["example_ids"].append(r["id"])

    sorted_clusters = sorted(clusters.values(), key=lambda x: (-x["count"], x["signature"]))
    coverage_report = build_coverage_report(exec_results, cat)

    oracle_summary = None
    if oracle_caps is not None:
        rt = oracle_caps.get("runtime") or {}
        pl = oracle_caps.get("patch_ledger") or {}
        oracle_summary = {
            "oracle_kind": oracle_caps.get("oracle_kind"),
            "oracle_version": oracle_caps.get("oracle_version"),
            "game_version": rt.get("game_version"),
            "game_commit": rt.get("game_commit"),
            "assembly_sha256": rt.get("assembly_sha256"),
            "patch_ledger_hash": pl.get("hash"),
            "behaviour_patch_count": pl.get("behaviour_count"),
            "failed_harmony_patches": oracle_caps.get("failed_harmony_patches"),
        }

    summary: Record = {
        "schema": "sts2.batch-oracle-summary.v1",
        "oracle": oracle_summary,
        "workers": effective_workers,
        "keep_traces": keep_traces,
        "total_scenarios": len(all_results),
        "valid_scenarios": len(valid_specs),
        "elapsed_sec": elapsed_sec,
        "throughput_scenarios_per_sec": round(len(valid_specs) / elapsed_sec, 2) if elapsed_sec > 0 else 0.0,
        "status_counts": status_counts,
        "frames_matched": matched_frames,
        "frames_total": total_frames,
        "checkpoint_match_pct": round((matched_frames / total_frames) * 100.0, 2) if total_frames > 0 else 0.0,
        "coverage_summary": {
            k: v for k, v in coverage_report["metrics"].items()
            if k != "rng_streams_consumed"
        },
        "divergence_clusters": sorted_clusters,
    }

    with open(out_dir / "results.jsonl", "w", encoding="utf-8") as fh:
        for r in all_results:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    (out_dir / "coverage_report.json").write_text(
        json.dumps(coverage_report, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return summary, coverage_report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Multi-process HeadlessOracle batch ScenarioSpec runner and zero-LLM structured fuzzer."
    )
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--specs", type=Path, help="Path to ScenarioSpec .json, .jsonl, or directory")
    src.add_argument("--fuzz", type=int, metavar="COUNT", help="Generate and run COUNT deterministic fuzz scenarios")
    parser.add_argument("--fuzz-seed", type=int, default=20260401, help="Seed for structured fuzzer")
    parser.add_argument("--coverage-in", type=Path, default=None, help="Prior coverage_report.json to prioritize uncovered gaps")
    parser.add_argument("--natural-ratio", type=float, default=0.25, help="Fraction of natural_run scenarios in fuzz mode")
    parser.add_argument("--workers", type=int, default=min(2, os.cpu_count() or 2), help="Parallel oracle+Lean worker processes (increase on >=16GB hosts)")
    parser.add_argument(
        "--keep-traces",
        choices=("diverged", "diverged_and_novel", "all"),
        default="diverged",
        help="Trace retention policy",
    )
    parser.add_argument("--out-dir", type=Path, required=True, help="Output directory for summary, coverage, traces, divergences")
    parser.add_argument("--data-dir", default=None, help="Optional STS2 data dir containing sts2.dll")
    args = parser.parse_args(argv)

    catalog = load_catalog()
    if args.specs is not None:
        raw_specs = load_specs_from_path(args.specs)
    else:
        prior_cov = json.loads(args.coverage_in.read_text(encoding="utf-8")) if args.coverage_in else None
        specs = generate_fuzz_specs(
            catalog,
            count=args.fuzz,
            fuzz_seed=args.fuzz_seed,
            coverage_report=prior_cov,
            natural_ratio=args.natural_ratio,
        )
        args.out_dir.mkdir(parents=True, exist_ok=True)
        with open(args.out_dir / "generated_specs.jsonl", "w", encoding="utf-8") as fh:
            for s in specs:
                fh.write(json.dumps(s, ensure_ascii=False) + "\n")
        raw_specs = [(f"fuzz:{s['id']}", s) for s in specs]

    summary, _ = run_batch(
        raw_specs,
        out_dir=args.out_dir,
        workers=args.workers,
        keep_traces=args.keep_traces,
        data_dir=args.data_dir,
        catalog=catalog,
    )
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    return 0 if summary["status_counts"].get("ORACLE_ERROR", 0) == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
