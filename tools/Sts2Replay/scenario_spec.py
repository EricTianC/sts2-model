"""ScenarioSpec catalog, normalization and strict validation for batch and plugin inputs."""

from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path
from typing import Any

if __package__:
    from . import headless, protocol
else:
    import headless
    import protocol

Record = dict[str, Any]

ROOT = Path(__file__).resolve().parents[2]
SPEC_SCHEMA = "sts2.scenario-spec.v1"
VALID_ACT1 = ("OVERGROWTH", "UNDERDOCKS")
BUILTIN_POLICIES = ("basic_combat", "seeded_random")
FUZZ_EXPLORE_STEPS = 12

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


def overrides(defn: Record, name: str) -> bool:
    return any(ov.get("name") == name for ov in defn.get("overrides", []))


def card_is_multiplayer_only(defn: Record) -> bool:
    return overrides(defn, "MultiplayerConstraint")


def card_has_on_play(defn: Record) -> bool:
    return overrides(defn, "OnPlay")


def card_can_upgrade(defn: Record) -> bool:
    # v0.115.0 CardModel.cs:887 defaults to one upgrade. Among MaxUpgradeLevel
    # overrides only the repeatable upgrade also implements OnUpgrade; the rest cap at zero.
    return not overrides(defn, "MaxUpgradeLevel") or overrides(defn, "OnUpgrade")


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


def explore_steps(spec: Record, max_steps: int) -> int:
    """Reserve part of a generator's existing hard budget; leave targeted specs alone."""
    if "explore_steps" in spec:
        return spec["explore_steps"]
    policy = spec.get("policy")
    plugin = isinstance(policy, dict) and policy.get("mode") == "plugin"
    if not spec.get("red_team") and (spec.get("generator") or plugin):
        return min(FUZZ_EXPLORE_STEPS, (max_steps + 1) // 2)
    return max_steps


_SCRIPT_FIELDS = {
    "play_card": {"entry", "target_index"},
    "use_potion": {"entry", "slot", "target_index"},
    "discard_potion": {"entry", "slot"},
    "answer_choice": {"skip", "option_indices"},
    "end_turn": set(),
}


def _script_error(step: Any, catalog: Record) -> str | None:
    kind = step.get("kind") if isinstance(step, dict) else None
    if not isinstance(kind, str) or kind not in _SCRIPT_FIELDS:
        return "invalid kind"
    if step.keys() - _SCRIPT_FIELDS[kind] - {"kind"}:
        return f"unexpected field for {kind}"
    for name in ("slot", "target_index"):
        if name in step and (type(step[name]) is not int or step[name] < 0):
            return f"invalid {name}"
    if "entry" in step:
        pool = "cards" if kind == "play_card" else "potions"
        if not isinstance(step["entry"], str) or step["entry"].strip().upper() not in catalog[pool]:
            return f"unknown {pool} entry"
    if kind == "answer_choice":
        if step.get("skip") is True:
            if "option_indices" in step:
                return "skip cannot select options"
        else:
            indices = step.get("option_indices")
            if (step.get("skip", False) is not False or not isinstance(indices, list)
                    or any(type(i) is not int or i < 0 for i in indices) or len(set(indices)) != len(indices)):
                return "expected distinct nonnegative option_indices or skip"
    return None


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
    if not isinstance(char, str) or char.strip().upper() not in headless.ALL_CHARACTERS:
        errors.append(f"invalid character '{char}' (expected one of {headless.ALL_CHARACTERS})")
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
        if not isinstance(sea_glass, str) or sea_glass.strip().upper() not in headless.ALL_CHARACTERS:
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
            for idx, st in enumerate(action_script):
                if error := _script_error(st, catalog):
                    errors.append(f"action_script[{idx}] {error}")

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
    normalized["explore_steps"] = explore_steps(normalized, max_steps)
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
