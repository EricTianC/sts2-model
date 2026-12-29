"""Multi-process batch ScenarioSpec runner, structured fuzzer, and semantic coverage reporter."""

from __future__ import annotations

import argparse
import concurrent.futures
import copy
import hashlib
import json
import os
import random
import re
import shutil
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path
from typing import Any

if __package__:
    from . import differential, headless, oracle_audit, protocol, recording
else:
    import differential
    import headless
    import oracle_audit
    import protocol
    import recording

ROOT = Path(__file__).resolve().parents[2]
INVENTORY_PATH = ROOT / "docs" / "model_behavior_inventory.json"
ENCOUNTERS_DIR = ROOT / "Sts2Model" / "Content" / "Encounters"
SPEC_SCHEMA = "sts2.scenario-spec.v1"
ALL_CHARACTERS = headless.ALL_CHARACTERS
VALID_ACT1 = ("OVERGROWTH", "UNDERDOCKS")
BUILTIN_POLICIES = ("basic_combat", "seeded_random")
_FUZZ_EXPLORE_STEPS = 12
_FINISH_PLAYS_PER_TURN = 3
# HP paid by AfterObtained, before the constructed combat starts.
_PICKUP_DAMAGE = {"FRAGRANT_MUSHROOM": 15, "PRECARIOUS_SHEARS": 16}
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
Record = dict[str, Any]

STARTER_FILLERS: dict[str, list[str]] = {
    "IRONCLAD": ["STRIKE_IRONCLAD", "DEFEND_IRONCLAD"],
    "SILENT": ["STRIKE_SILENT", "DEFEND_SILENT"],
    "DEFECT": ["STRIKE_DEFECT", "DEFEND_DEFECT"],
    "NECROBINDER": ["STRIKE_NECROBINDER", "DEFEND_NECROBINDER"],
    "REGENT": ["STRIKE_REGENT", "DEFEND_REGENT"],
    "FOOL": ["STRIKE_FOOL", "DEFEND_FOOL"],
}

# ArchaicTooth.cs:25–53,147–150: the transform consumes a real starter.
_TRANSCENDENCE_STARTERS = {
    "IRONCLAD": "BASH", "SILENT": "NEUTRALIZE", "DEFECT": "DUALCAST",
    "NECROBINDER": "UNLEASH", "REGENT": "FALLING_STAR", "FOOL": "FOOLISH_SHOT",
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


def _overrides(defn: Record, name: str) -> bool:
    return any(ov.get("name") == name for ov in defn.get("overrides", []))


def _card_is_multiplayer_only(defn: Record) -> bool:
    return _overrides(defn, "MultiplayerConstraint")


def _card_has_on_play(defn: Record) -> bool:
    return _overrides(defn, "OnPlay")


def _card_can_upgrade(defn: Record) -> bool:
    # v0.115.0 CardModel.cs:887 defaults to one upgrade. Among MaxUpgradeLevel
    # overrides only the repeatable upgrade also implements OnUpgrade; the rest cap at zero.
    return not _overrides(defn, "MaxUpgradeLevel") or _overrides(defn, "OnUpgrade")


def _normalize_deck_item(item: Any, idx: int, field_name: str) -> tuple[str, bool | None, str | None]:
    if isinstance(item, str):
        item = {"entry": item}
    where = f"{field_name}[{idx}]"
    if not isinstance(item, dict) or not isinstance(item.get("entry"), str) or not item["entry"].strip():
        raise ValueError(f"{where}.entry must be a non-empty string")
    name = item["entry"].strip().upper()
    upg = item.get("upgraded")
    if upg is not None and not isinstance(upg, bool):
        raise ValueError(f"{where}.upgraded must be boolean")
    rider = item.get("tinker_time_rider")
    if name == "MAD_SCIENCE":
        if not isinstance(rider, str) or rider.upper() not in protocol.TINKER_RIDERS:
            raise ValueError(f"{where}: MAD_SCIENCE requires a valid tinker_time_rider")
        rider = rider.upper()
    elif "tinker_time_rider" in item:
        raise ValueError(f"{where}: tinker_time_rider requires MAD_SCIENCE")
    return name, upg, rider


def _explore_steps(spec: Record, max_steps: int) -> int:
    """Reserve part of a generator's existing hard budget; leave targeted specs alone."""
    if "explore_steps" in spec:
        return spec["explore_steps"]
    policy = spec.get("policy")
    plugin = isinstance(policy, dict) and policy.get("mode") == "plugin"
    if not spec.get("red_team") and (spec.get("generator") or plugin):
        return min(_FUZZ_EXPLORE_STEPS, (max_steps + 1) // 2)
    return max_steps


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
    deck_counts: Counter[tuple[str, str | None, bool]] = Counter()
    deck_entry_counts: Counter[tuple[str, str | None]] = Counter()
    if spec.get("deck") is not None:
        if mode != "constructed_combat":
            errors.append("'deck' is only allowed in constructed_combat mode")
        elif not isinstance(spec["deck"], list) or len(spec["deck"]) == 0:
            errors.append("'deck' must be a non-empty list")
        else:
            deck_norm = []
            for idx, item in enumerate(spec["deck"]):
                try:
                    c_entry, upg, rider = _normalize_deck_item(item, idx, "deck")
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if c_entry not in catalog["cards"]:
                    errors.append(f"unknown card in deck[{idx}]: '{c_entry}'")
                    continue
                upg_bool = bool(upg)
                deck_norm.append({"entry": c_entry, "upgraded": upg_bool})
                if rider:
                    deck_norm[-1]["tinker_time_rider"] = rider
                deck_counts[c_entry, rider, upg_bool] += 1
                deck_entry_counts[c_entry, rider] += 1

    draw_order_norm: list[Record] | None = None
    if spec.get("draw_order") is not None:
        if mode != "constructed_combat":
            errors.append("'draw_order' is only allowed in constructed_combat mode")
        elif not isinstance(spec["draw_order"], list):
            errors.append("'draw_order' must be a list")
        else:
            draw_order_norm = []
            used_exact: Counter[tuple[str, str | None, bool]] = Counter()
            used_any: Counter[tuple[str, str | None]] = Counter()
            for idx, item in enumerate(spec["draw_order"]):
                try:
                    c_entry, upg, rider = _normalize_deck_item(item, idx, "draw_order")
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
                if c_entry not in catalog["cards"]:
                    errors.append(f"unknown card in draw_order[{idx}]: '{c_entry}'")
                    continue
                if deck_norm is not None:
                    if upg is not None:
                        used_exact[c_entry, rider, upg] += 1
                        if used_exact[c_entry, rider, upg] > deck_counts[c_entry, rider, upg]:
                            errors.append(f"draw_order[{idx}] ({c_entry}, upgraded={upg}) exceeds count in deck")
                    used_any[c_entry, rider] += 1
                    if used_any[c_entry, rider] > deck_entry_counts[c_entry, rider]:
                        errors.append(f"draw_order[{idx}] ({c_entry}) exceeds count in deck")
                out_item: Record = {"entry": c_entry}
                if rider:
                    out_item["tinker_time_rider"] = rider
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

    sea_glass = spec.get("sea_glass_character")
    if "SEA_GLASS" in (relics_norm or []):
        if not isinstance(sea_glass, str) or sea_glass.strip().upper() not in ALL_CHARACTERS:
            errors.append("SEA_GLASS requires a valid sea_glass_character")
        else:
            sea_glass = sea_glass.strip().upper()
    elif "sea_glass_character" in spec:
        errors.append("sea_glass_character requires SEA_GLASS")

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
    elif "explore_steps" in spec:
        explore = spec["explore_steps"]
        if type(explore) is not int or not (0 <= explore <= max_steps):
            errors.append(f"explore_steps must be int in 0..max_steps (got {explore!r})")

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

    policy_norm: str | Record | None = None
    raw_policy = spec.get("policy")
    if raw_policy is not None:
        if isinstance(raw_policy, str):
            p_mode = raw_policy.strip()
            if p_mode not in BUILTIN_POLICIES:
                errors.append(f"invalid policy '{raw_policy}' (expected one of {BUILTIN_POLICIES} or dict)")
            else:
                policy_norm = p_mode
        elif isinstance(raw_policy, dict):
            p_mode = str(raw_policy.get("mode") or "").strip()
            if p_mode not in (*BUILTIN_POLICIES, "plugin"):
                errors.append(f"invalid policy.mode '{p_mode}' (expected one of {(*BUILTIN_POLICIES, 'plugin')})")
            else:
                p_clean: Record = {"mode": p_mode}
                if "pass_prob" in raw_policy:
                    pp = raw_policy["pass_prob"]
                    if not isinstance(pp, (int, float)) or isinstance(pp, bool) or not (0.0 <= float(pp) <= 0.5):
                        errors.append(f"policy.pass_prob must be number in [0.0, 0.5] (got {pp!r})")
                    else:
                        p_clean["pass_prob"] = float(pp)
                if p_mode == "plugin":
                    plug = raw_policy.get("plugin")
                    if not isinstance(plug, str) or not plug.strip():
                        errors.append("policy with mode='plugin' requires non-empty string 'plugin' path")
                    else:
                        p_clean["plugin"] = plug.strip()
                policy_norm = p_clean
        else:
            errors.append("policy must be string or object")

    generator_meta = spec.get("generator")
    if generator_meta is not None and (not isinstance(generator_meta, str) or not generator_meta.strip()):
        errors.append("generator must be a non-empty string")

    red_team_meta = spec.get("red_team")
    if red_team_meta is not None and not isinstance(red_team_meta, bool):
        errors.append("red_team must be boolean")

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
        ("sea_glass_character", sea_glass),
        ("potions", potions_norm),
        ("action_script", action_script),
        ("explore_steps", spec.get("explore_steps")),
        ("policy", policy_norm),
        ("generator", generator_meta.strip() if isinstance(generator_meta, str) else None),
        ("red_team", red_team_meta),
        ("tags", spec.get("tags")),
        ("rationale", spec.get("rationale")),
    ):
        if val is not None:
            normalized[key] = val
    if not keep_starting_relics:
        normalized["keep_starting_relics"] = False
    normalized["explore_steps"] = _explore_steps(normalized, max_steps)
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


def _basic_combat_step(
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


def _seeded_random_step(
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

    return _basic_combat_step(client, res, prefer_entries=(), use_potions=use_potions, timeout_sec=timeout_sec)


def _try_execute_plugin_action(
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


def _resolve_plugin_choose_action(plugin_path: str, cache: dict[str, Any]) -> Any:
    if plugin_path in cache:
        return cache[plugin_path]
    if __package__:
        from . import plugin_loader as _pl
    else:
        import plugin_loader as _pl
    loaded = _pl.load_plugin(Path(plugin_path))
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
        return _basic_combat_step(client, current, prefer_entries=(), use_potions=False, timeout_sec=t_rem)[0]

    res, nav_steps = headless.enter_first_combat(res, advance_setup)
    obs = res["observation"]

    prefer_entries = tuple(spec.get("prefer_entries") or ())
    use_potions = bool(spec.get("use_potions_policy", True))
    max_steps = int(spec.get("max_steps", 80))
    script = spec.get("action_script") or []
    explore_steps = max(len(script), _explore_steps(spec, max_steps))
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
            stepped = _basic_combat_step(
                client, res, prefer_entries=(), use_potions=use_potions,
                finish_plays_left=plays_left, timeout_sec=t_rem,
            )
            if obs["pending_choice"] is None:
                finish_plays += 1
        elif script_idx < len(script):
            stepped = _try_execute_script_step(client, res, script[script_idx], timeout_sec=t_rem)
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
                stepped = _try_execute_plugin_action(client, res, chosen, timeout_sec=t_rem)
            if stepped is None:
                plugin_fallbacks += 1

        if stepped is None:
            if policy_mode == "seeded_random":
                stepped = _seeded_random_step(
                    client,
                    res,
                    rng=rng,
                    use_potions=use_potions,
                    pass_prob=pass_prob,
                    timeout_sec=t_rem,
                )
            else:
                stepped = _basic_combat_step(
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


def _choice_is_empty(payload: Record) -> bool:
    for key in ("combat_cards", "canonical_cards", "deck_cards", "mutable_cards"):
        vals = payload.get(key)
        if isinstance(vals, list) and len(vals) > 0:
            return False
    idxs = payload.get("indexes")
    if isinstance(idxs, list) and len(idxs) > 0 and idxs != [-1]:
        return False
    return True


_COVERAGE_LIST_KEYS = (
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


def _empty_coverage() -> Record:
    out: Record = {k: [] for k in _COVERAGE_LIST_KEYS}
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
    frames: list[Record] = []
    if isinstance(frames_raw, list):
        for frame in frames_raw:
            if not isinstance(frame, dict) or isinstance(frame.get("seq"), bool) or not isinstance(frame.get("seq"), int):
                break
            frames.append(frame)
    reached_seq = frames[-1]["seq"] if frames else None
    verified_seq = None
    for frame in frames:
        if frame.get("differences"):
            break
        verified_seq = frame["seq"]
    cutoffs = {seq for seq in (reached_seq, verified_seq) if seq is not None and seq > 0}
    full, snapshots = _scan_trace_coverage(trace_path, 1, spec=spec, cutoffs=cutoffs, audit=audit)

    def layer(seq: int | None) -> Record:
        if seq is None or seq <= 0:
            return _empty_coverage()
        return snapshots.get(seq, _empty_coverage())

    return {
        "coverage": full,
        "reached_coverage": layer(reached_seq),
        "verified_coverage": layer(verified_seq),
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


def trusted(row: Record) -> bool:
    audit = row.get("audit") or {}
    return (audit.get("version") == 2 and audit.get("trusted") is True
            and audit.get("scenario") == "SATISFIED" and audit.get("oracle") == "VALID"
            and audit.get("recording") == "COMPLETE" and row.get("stop_reason") == "terminal")


def evidence_label(row: Record) -> str:
    if trusted(row):
        return "TRUSTED"
    audit = row.get("audit")
    if not audit:
        return "UNKNOWN" if row.get("trace_path") else "NO_TRACE"
    return "INVALID" if any(audit.get(k) == "INVALID" for k in ("scenario", "oracle", "recording")) else "UNKNOWN"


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
    scenario_timeout_sec: float | None = task.get("scenario_timeout_sec", 30.0)

    results: list[Record] = []
    caps: Record | None = None
    plugin_cache: dict[str, Any] = {}

    def open_oracle() -> headless.HeadlessOracleClient:
        c = headless.HeadlessOracleClient(data_dir=data_dir, default_timeout_sec=scenario_timeout_sec)
        c.__enter__()
        return c

    oracle: headless.HeadlessOracleClient | None = None
    driver_cm: Any = None
    run_lean: Any = None

    try:
        oracle = open_oracle()
        caps = oracle.describe_capabilities(timeout_sec=max(30.0, float(scenario_timeout_sec or 30.0)))
        driver_cm = differential._driver(timeout_sec=scenario_timeout_sec)
        run_lean = driver_cm.__enter__()

        for spec in specs:
            if oracle is None:
                oracle = open_oracle()
            sid = spec["id"]
            t0 = time.monotonic()
            tmp_trace = traces_dir / f".tmp_w{worker_id}_{sid}.sts2rec"
            final_trace = traces_dir / f"{sid}.sts2rec"
            status = "ORACLE_ERROR"
            stop_reason = "oracle_error"
            error: str | None = None
            exec_info: Record | None = None
            diff_report: Record | None = None
            cov: Record | None = None
            reached_cov: Record | None = None
            verified_cov: Record | None = None
            sig: str | None = None
            kept_trace: str | None = None
            diff_json_path: str | None = None
            observer = oracle_audit.TraceAudit(spec)
            audit = None

            try:
                exec_info = execute_scenario(
                    oracle,
                    spec,
                    tmp_trace,
                    scenario_timeout_sec=scenario_timeout_sec,
                    plugin_cache=plugin_cache,
                )
                diff_report, _ = differential._analyze(tmp_trace, 1, run_lean)
                layers = trace_coverage_layers(tmp_trace, diff_report, spec=spec, audit=observer)
                audit = observer.finish()
                cov = layers["coverage"]
                reached_cov = layers["reached_coverage"]
                verified_cov = layers["verified_coverage"]
                status = _classify_status(diff_report)
                error = diff_report.get("error")
                sig = divergence_signature(status, diff_report, error)
                if audit["oracle"] != "VALID":
                    oracle.__exit__(None, None, None)
                    oracle = None
            except TimeoutError as exc:
                status = "LEAN_TIMEOUT"
                error = str(exc) or f"Lean replay timed out after {scenario_timeout_sec}s"
                sig = divergence_signature(status, None, error)
                try:
                    driver_cm.__exit__(None, None, None)
                except Exception:
                    pass
                driver_cm = differential._driver(timeout_sec=scenario_timeout_sec)
                run_lean = driver_cm.__enter__()
            except headless.HeadlessOracleError as exc:
                if isinstance(exc, headless.HeadlessOracleTimeoutError):
                    stop_reason = "oracle_timeout"
                status = "ORACLE_ERROR"
                error = str(exc)
                sig = divergence_signature(status, None, error)
                # Restart oracle process cleanly on error/timeout to prevent state contamination.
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
                driver_cm = differential._driver(timeout_sec=scenario_timeout_sec)
                run_lean = driver_cm.__enter__()

            if tmp_trace.exists() and cov is None:
                # A failed comparison does not invalidate a complete capture,
                # nor should a malformed trace take down the whole worker.
                audit = oracle_audit.audit_trace(tmp_trace, spec)
                if audit["recording"] == "COMPLETE":
                    layers = trace_coverage_layers(tmp_trace, diff_report, spec=spec)
                    cov = layers["coverage"]
                    reached_cov = layers["reached_coverage"]
                    verified_cov = layers["verified_coverage"]
            if reached_cov is None:
                reached_cov = _empty_coverage()
            if verified_cov is None:
                verified_cov = _empty_coverage()

            if exec_info is not None and cov is not None:
                if exec_info["pending_choice"]:
                    stop_reason = "pending_choice"
                elif exec_info["in_combat"]:
                    stop_reason = "max_steps"
                else:
                    # Leaving the action loop alone is not evidence of settlement.
                    stop_reason = "terminal" if exec_info["combat_finished"] and cov["combat_ended"] else "missing_terminal"

            elapsed_ms = int((time.monotonic() - t0) * 1000)

            should_keep_trace = (
                tmp_trace.exists()
                and (
                    keep_traces == "all"
                    or bool(spec.get("red_team"))
                    or not trusted({"audit": audit, "stop_reason": stop_reason})
                    or status == "LEAN_TIMEOUT"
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
                                "audit": audit,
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
                    "audit": audit,
                    "signature": sig,
                    "elapsed_ms": elapsed_ms,
                    "stop_reason": stop_reason,
                    "nav_steps": exec_info["nav_steps"] if exec_info else 0,
                    "finish_steps": exec_info["finish_steps"] if exec_info else 0,
                    "combat_finished": stop_reason == "terminal",
                    "combat_steps": exec_info["combat_steps"] if exec_info else 0,
                    "recorded_events": exec_info["recorded_events"] if exec_info else 0,
                    "frames_matched": frames_matched,
                    "frames_total": frames_total,
                    "error": error,
                    "first_divergence": first_div_summary,
                    "coverage": cov,
                    "reached_coverage": reached_cov,
                    "verified_coverage": verified_cov,
                    "trace_path": kept_trace,
                    "diff_json_path": diff_json_path,
                    "generator": spec.get("generator"),
                    "red_team": bool(spec.get("red_team", False)),
                    "policy_mode": exec_info.get("policy_mode") if exec_info else None,
                    "plugin_fallbacks": exec_info.get("plugin_fallbacks", 0) if exec_info else 0,
                    "plugin_errors": exec_info.get("plugin_errors") if exec_info else None,
                    "tags": spec.get("tags") or [],
                    "spec": spec,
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

    if coverage_report and "tiers" in coverage_report:
        coverage_report = coverage_report["tiers"].get("trusted")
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
    riders = tuple(protocol.TINKER_RIDERS)
    rider_cursor = fuzz_seed

    for i in range(count):
        char = ALL_CHARACTERS[i % len(ALL_CHARACTERS)]
        seed_str = f"FUZZ_{fuzz_seed}_{i:04d}"
        # Rotate policies on each visit to a character, counting visits per mode.
        lap, slot = divmod(i if i < natural_count else i - natural_count, len(ALL_CHARACTERS))
        pol = BUILTIN_POLICIES[(slot + lap) % len(BUILTIN_POLICIES)]
        if i < natural_count:
            # Alternate acts too, reversing the pairing each policy cycle.
            # Stagger adjacent pairs of characters so even a short run sees both pairings.
            phase = slot // len(BUILTIN_POLICIES) + lap // len(BUILTIN_POLICIES)
            act1 = VALID_ACT1[(slot + lap + phase) % len(VALID_ACT1)]
            specs.append(
                {
                    "schema": SPEC_SCHEMA,
                    "id": f"fuzz_nat_{i:04d}_{char.lower()}",
                    "mode": "natural_run",
                    "character": char,
                    "seed": seed_str,
                    "act1": act1,
                    "ascension": rng.choice([0, 0, 0, 1, 5, 10]),
                    "policy": pol,
                    "max_steps": 80,
                    "explore_steps": _FUZZ_EXPLORE_STEPS,
                    "tags": ["fuzz", "natural_run", act1.lower(), pol],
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
            upg = rng.random() < 0.35 and _card_can_upgrade(catalog["cards"][c_id])
            target_cards.append({"entry": c_id, "upgraded": upg})
            if c_id == "MAD_SCIENCE":
                target_cards[-1]["tinker_time_rider"] = riders[rider_cursor % len(riders)]
                rider_cursor += 1
            prefer_entries.append(c_id)

        fillers = STARTER_FILLERS[char]
        deck = target_cards + [
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[0], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
            {"entry": fillers[1], "upgraded": False},
        ]

        relics: list[str] = []
        for _ in range(rng.choice([0, 1, 1, 2])):
            if priority_relics:
                r_id = priority_relics[relic_cursor % len(priority_relics)]
                relic_cursor += 1
            else:
                r_id = rng.choice(all_relics)
            # MassiveScroll.cs:19–31 requires a multiplayer-only reward pool.
            # Keep its catalog entry and coverage gap, not a fabricated solo reward.
            if r_id != "MASSIVE_SCROLL" and r_id not in relics:
                relics.append(r_id)
        if "ARCHAIC_TOOTH" in relics and not any(
            c["entry"] in _TRANSCENDENCE_STARTERS.values() for c in target_cards
        ):
            deck[-1]["entry"] = _TRANSCENDENCE_STARTERS[char]

        potions: list[str] = []
        if rng.random() < 0.65:
            if priority_potions:
                p_id = priority_potions[potion_cursor % len(priority_potions)]
                potion_cursor += 1
            else:
                p_id = rng.choice(all_potions)
            # Sozu blocks procurement after pickup. Consume the candidate as usual
            # so this constraint does not shift later seeded scenarios.
            if "SOZU" not in relics:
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
            "prefer_entries": prefer_entries,
            "use_potions_policy": True,
            "policy": pol,
            "max_steps": 60,
            "explore_steps": _FUZZ_EXPLORE_STEPS,
            "tags": ["fuzz", "constructed_combat", pol],
        }
        # RelicCmd.Obtain awaits AfterObtained before Player.PopulateCombatState
        # copies the deck. A pickup can remove, transform or upgrade any target.
        # In that case use native shuffle and keep the policy's requested entries.
        if not any(_overrides(catalog["relics"][rid], "AfterObtained") for rid in relics):
            spec["draw_order"] = deck[:len(target_cards) + 1]
        if relics:
            spec["relics"] = relics
            if "SEA_GLASS" in relics:
                spec["sea_glass_character"] = rng.choice(ALL_CHARACTERS)
        if potions:
            spec["potions"] = potions
        if rng.random() < 0.2:
            spec["max_hp"] = 80
            # Both the low and middle rolls can be lethal with two pickups.
            damage = sum(_PICKUP_DAMAGE.get(relic, 0) for relic in relics)
            spec["hp"] = max(rng.choice([12, 25, 80]), damage + 1)
        specs.append(spec)

    return specs


def _coverage_report_section(results: list[Record], catalog: Record, field: str) -> Record:
    agg = {
        "cards_played_base": set(),
        "cards_played_upgraded": set(),
        "potions_used": set(),
        "relics_present": set(),
        "relics_counter_changed": set(),
        "powers_observed": set(),
        "monsters_encountered": set(),
        "monster_moves_executed": set(),
        "encounters_seen": set(),
        "rng_streams_consumed": set(),
        "boundary_flags": set(),
    }
    unplayed_counts: dict[str, int] = {}
    choice_total = 0
    for r in results:
        cov = r.get(field)
        if not isinstance(cov, dict):
            continue
        for k in agg:
            agg[k].update(cov.get(k) or [])
        for ut in cov.get("unplayed_targets") or []:
            unplayed_counts[ut] = unplayed_counts.get(ut, 0) + 1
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
        "metrics": {
            "cards_played_any": {"covered": len(cards_any), "total": len(all_cards), "pct": ratio(len(cards_any), len(all_cards))},
            "cards_played_base": {"covered": len(agg["cards_played_base"]), "total": len(all_cards), "pct": ratio(len(agg["cards_played_base"]), len(all_cards))},
            "cards_played_upgraded": {"covered": len(agg["cards_played_upgraded"]), "total": len(all_cards), "pct": ratio(len(agg["cards_played_upgraded"]), len(all_cards))},
            "potions_used": {"covered": len(agg["potions_used"]), "total": len(all_potions), "pct": ratio(len(agg["potions_used"]), len(all_potions))},
            "relics_present": {"covered": len(agg["relics_present"]), "total": len(all_relics), "pct": ratio(len(agg["relics_present"]), len(all_relics))},
            "relics_counter_changed": len(agg["relics_counter_changed"]),
            "powers_observed": {"covered": len(agg["powers_observed"]), "total": len(all_powers), "pct": ratio(len(agg["powers_observed"]), len(all_powers))},
            "monsters_encountered": {"covered": len(agg["monsters_encountered"]), "total": len(all_monsters), "pct": ratio(len(agg["monsters_encountered"]), len(all_monsters))},
            "monster_moves_executed": len(agg["monster_moves_executed"]),
            "encounters_seen": {"covered": len(agg["encounters_seen"]), "total": len(all_encounters), "pct": ratio(len(agg["encounters_seen"]), len(all_encounters))},
            "boundary_flags": {"covered": len(agg["boundary_flags"]), "total": len(BOUNDARY_FLAGS), "pct": ratio(len(agg["boundary_flags"]), len(BOUNDARY_FLAGS))},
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
            "boundary_flags": [f for f in BOUNDARY_FLAGS if f not in agg["boundary_flags"]],
        },
        "unplayed_targets": dict(sorted(unplayed_counts.items(), key=lambda kv: (-kv[1], kv[0]))),
    }


def build_coverage_report(results: list[Record], catalog: Record) -> Record:
    """Aggregate Oracle, reached-prefix, and verified-prefix semantic coverage and uncovered gaps."""
    oracle = _coverage_report_section(results, catalog, "coverage")
    reached = _coverage_report_section(results, catalog, "reached_coverage")
    verified = _coverage_report_section(results, catalog, "verified_coverage")
    accepted = _coverage_report_section([r for r in results if trusted(r)], catalog, "verified_coverage")
    return {
        "schema": "sts2.semantic-coverage.v1",
        **oracle,
        "tiers": {
            "reached": reached,
            "verified": verified,
            "trusted": accepted,
        },
    }


def run_batch(
    raw_specs: list[tuple[str, Any]],
    *,
    out_dir: Path,
    workers: int = 2,
    keep_traces: str = "diverged",
    data_dir: str | None = None,
    catalog: Record | None = None,
    scenario_timeout_sec: float | None = 30.0,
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
            "scenario_timeout_sec": scenario_timeout_sec,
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

    # For diverged_and_novel: retain MATCH traces that add brand-new coverage in any tier or are red_team.
    if keep_traces == "diverged_and_novel":
        novelty_keys = (
            "cards_played_base",
            "cards_played_upgraded",
            "potions_used",
            "relics_counter_changed",
            "powers_observed",
            "monsters_encountered",
            "monster_moves_executed",
            "boundary_flags",
        )
        seen_cov: dict[str, dict[str, set[str]]] = {
            tier: {k: set() for k in novelty_keys}
            for tier in ("coverage", "reached_coverage", "verified_coverage")
        }
        for r in exec_results:
            if not trusted(r):
                r["novel_coverage"] = False
                continue
            novel = False
            for tier, seen in seen_cov.items():
                cov = r.get(tier)
                if not isinstance(cov, dict):
                    continue
                for k, bucket in seen.items():
                    vals = set(cov.get(k) or [])
                    if vals - bucket:
                        novel = True
                        bucket.update(vals)
            r["novel_coverage"] = novel
            if r["status"] == "MATCH" and not novel and not r.get("red_team") and r.get("trace_path"):
                tp = out_dir / r["trace_path"]
                tp.unlink(missing_ok=True)
                r["trace_path"] = None

    all_results = exec_results + invalid_results
    elapsed_sec = round(time.monotonic() - t_start, 3)

    status_counts: dict[str, int] = {}
    stop_reason_counts: dict[str, int] = {}
    clusters: dict[str, Record] = {}
    total_frames = 0
    matched_frames = 0
    for r in all_results:
        st = r["status"]
        status_counts[st] = status_counts.get(st, 0) + 1
        if st == "INVALID_SCENARIO":
            r["stop_reason"] = "invalid_scenario"
        reason = r["stop_reason"]
        stop_reason_counts[reason] = stop_reason_counts.get(reason, 0) + 1
        total_frames += int(r.get("frames_total") or 0)
        matched_frames += int(r.get("frames_matched") or 0)
        sig = r.get("signature")
        if sig and (trusted(r) or st == "ORACLE_ERROR"):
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

    verifier = differential.verifier_identity() if valid_specs else None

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
        "verifier": verifier,
        "workers": effective_workers,
        "keep_traces": keep_traces,
        "total_scenarios": len(all_results),
        "valid_scenarios": len(valid_specs),
        "elapsed_sec": elapsed_sec,
        "throughput_scenarios_per_sec": round(len(valid_specs) / elapsed_sec, 2) if elapsed_sec > 0 else 0.0,
        "status_counts": status_counts,
        "evidence_counts": dict(Counter(evidence_label(r) for r in all_results)),
        "trusted_status_counts": dict(Counter(r["status"] for r in all_results if trusted(r))),
        "stop_reason_counts": stop_reason_counts,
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
    parser.add_argument("--scenario-timeout", type=float, default=30.0, help="Per-scenario wall-clock timeout in seconds")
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
        scenario_timeout_sec=args.scenario_timeout,
    )
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    failing = ("ORACLE_ERROR", "LEAN_TIMEOUT")
    return int(bool(summary["evidence_counts"].get("INVALID") or any(summary["status_counts"].get(st, 0) for st in failing)))


if __name__ == "__main__":
    raise SystemExit(main())
