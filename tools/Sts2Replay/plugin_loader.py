"""Quality-gated loader and verifier for LLM-authored scenario/policy plugins.

Plugins are regular Python modules (loaded via importlib with full stdlib access)
exposing:
  - generate(rng: random.Random, catalog: dict, n: int) -> list[dict]
  - choose_action(rng: random.Random, obs: dict, legal_actions: list[dict], mem: dict) -> dict | None  (optional)
  - GENERATOR_NAME: str  (optional; defaults to file stem)
  - RATIONALE: str       (optional)

Quality gates enforced by verify_plugin():
  1. Interface check (generate callable; optional choose_action callable).
  2. 2x determinism check with identical rng seed and isolated catalog copies.
  3. Strict ScenarioSpec schema + v0.115.0 catalog validation on every sample spec.
"""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import random
import re
import sys
import traceback
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

if __package__:
    from . import scenario_spec
else:
    import scenario_spec

Record = dict[str, Any]
_NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,80}$")


class PluginLoadError(RuntimeError):
    """Raised when a generator/policy plugin fails to import or satisfy the interface."""


@dataclass(frozen=True)
class LoadedPlugin:
    name: str
    rationale: str
    path: Path
    sha256: str
    generate: Callable[[random.Random, Record, int], list[Record]]
    choose_action: Callable[[random.Random, Record, list[Record], Record], Record | None] | None


def _file_sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_plugin(path: Path) -> LoadedPlugin:
    """Import a plugin module via importlib and verify its required entrypoints."""
    resolved = path.resolve()
    if not resolved.is_file():
        raise PluginLoadError(f"Plugin file not found: {resolved}")

    sha = _file_sha256(resolved)
    mod_name = f"_sts2_gen_plugin_{resolved.stem}_{sha[:12]}"
    parent_str = str(resolved.parent)
    added_sys_path = False
    if parent_str not in sys.path:
        sys.path.insert(0, parent_str)
        added_sys_path = True

    try:
        spec = importlib.util.spec_from_file_location(mod_name, str(resolved))
        if spec is None or spec.loader is None:
            raise PluginLoadError(f"Unable to create import spec for {resolved}")
        module = importlib.util.module_from_spec(spec)
        sys.modules[mod_name] = module
        try:
            spec.loader.exec_module(module)
        except Exception as exc:
            sys.modules.pop(mod_name, None)
            tb = traceback.format_exc(limit=6)
            raise PluginLoadError(f"Failed to import plugin {resolved.name}: {exc}\n{tb}") from exc
    finally:
        if added_sys_path:
            try:
                sys.path.remove(parent_str)
            except ValueError:
                pass

    gen_fn = getattr(module, "generate", None)
    if not callable(gen_fn):
        raise PluginLoadError(f"Plugin {resolved.name} must define a callable generate(rng, catalog, n)")

    choose_fn = getattr(module, "choose_action", None)
    if choose_fn is not None and not callable(choose_fn):
        raise PluginLoadError(f"Plugin {resolved.name} defines non-callable choose_action")

    raw_name = getattr(module, "GENERATOR_NAME", None)
    name = str(raw_name).strip() if isinstance(raw_name, str) and raw_name.strip() else resolved.stem
    if not _NAME_RE.fullmatch(name):
        raise PluginLoadError(f"Invalid GENERATOR_NAME '{name}' (must match [A-Za-z0-9._-]{{1,80}})")

    raw_rationale = getattr(module, "RATIONALE", "")
    rationale = str(raw_rationale).strip() if raw_rationale is not None else ""

    return LoadedPlugin(
        name=name,
        rationale=rationale,
        path=resolved,
        sha256=sha,
        generate=gen_fn,
        choose_action=choose_fn,
    )


def make_catalog_view(catalog: Record) -> Record:
    """Return a clean deep copy of the catalog so a plugin cannot mutate shared state."""
    return copy.deepcopy(catalog)


def _canonical_json(obj: Any) -> str:
    return json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def verify_plugin(
    path: Path,
    catalog: Record,
    *,
    sample_n: int = 5,
    seed: int = 0,
) -> Record:
    """Run all 3 quality gates: interface check, 2x determinism check, and sample spec validation."""
    errors: list[str] = []
    try:
        plugin = load_plugin(path)
    except PluginLoadError as exc:
        return {
            "ok": False,
            "path": str(path.resolve()),
            "name": path.stem,
            "rationale": "",
            "sha256": _file_sha256(path) if path.is_file() else None,
            "has_choose_action": False,
            "sample_count": 0,
            "valid_count": 0,
            "deterministic": False,
            "errors": [str(exc)],
            "sample_specs": [],
        }

    runs: list[Any] = []
    for run_idx in range(2):
        try:
            out = plugin.generate(random.Random(seed), make_catalog_view(catalog), sample_n)
        except Exception as exc:
            errors.append(f"generate() raised on run {run_idx + 1}: {type(exc).__name__}: {exc}")
            runs.append(None)
            continue
        if not isinstance(out, list):
            errors.append(f"generate() must return list[dict] (got {type(out).__name__})")
            runs.append(None)
            continue
        runs.append(out)

    deterministic = False
    if runs[0] is not None and runs[1] is not None:
        try:
            c0 = _canonical_json(runs[0])
            c1 = _canonical_json(runs[1])
            deterministic = c0 == c1
            if not deterministic:
                errors.append("generate() is not deterministic across two identical RNG runs (check set order / global random)")
        except TypeError as exc:
            errors.append(f"generate() returned non-JSON-serializable value: {exc}")

    sample_specs: list[Record] = []
    valid_specs: list[Record] = []
    seen_ids: set[str] = set()
    if isinstance(runs[0], list):
        sample_specs = runs[0]
        if len(sample_specs) == 0:
            errors.append(f"generate(rng, catalog, {sample_n}) returned 0 specs")
        for idx, raw in enumerate(sample_specs):
            ok, spec_errs, norm = scenario_spec.validate_scenario_spec(raw, catalog)
            if not ok or norm is None:
                errors.append(f"sample[{idx}]: {'; '.join(spec_errs)}")
                continue
            if norm["id"] in seen_ids:
                errors.append(f"sample[{idx}]: duplicate id '{norm['id']}'")
                continue
            seen_ids.add(norm["id"])
            valid_specs.append(norm)

    return {
        "ok": len(errors) == 0 and deterministic and len(valid_specs) > 0,
        "path": str(plugin.path),
        "name": plugin.name,
        "rationale": plugin.rationale,
        "sha256": plugin.sha256,
        "has_choose_action": plugin.choose_action is not None,
        "sample_count": len(sample_specs),
        "valid_count": len(valid_specs),
        "deterministic": deterministic,
        "errors": errors,
        "sample_specs": valid_specs,
    }
