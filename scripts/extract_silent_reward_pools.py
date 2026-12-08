#!/usr/bin/env python3
"""Extract ordered Silent reward and colorless shop pool data from the decompiled C# sources."""
from __future__ import annotations

import argparse
import re

from extract_catalog import CATALOG_DIR, REF_DIR, slugify, to_lean_ctor

OUTPUT = CATALOG_DIR / "SilentRewardPoolData.lean"
CARD_EPOCHS = (("Silent2Epoch", 1 << 0), ("Silent5Epoch", 1 << 2), ("Silent7Epoch", 1 << 3))
COLORLESS_CARD_EPOCHS = tuple((f"Colorless{i + 1}Epoch", 1 << i) for i in range(5))
SILENT_POTION_EPOCH = "Silent4Epoch"
SILENT_POTION_BIT = 1 << 1
SHARED_POTION_EPOCHS = (("Potion1Epoch", 1 << 4), ("Potion2Epoch", 1 << 5))


def read_source(folder: str, name: str) -> str:
    return (REF_DIR / f"MegaCrit.Sts2.Core.{folder}" / f"{name}.cs").read_text(encoding="utf-8")


def only_match(pattern: str, source: str, label: str) -> re.Match[str]:
    matches = list(re.finditer(pattern, source))
    if len(matches) != 1:
        raise ValueError(f"{label}: expected one match, found {len(matches)}")
    return matches[0]


def validate_names(names: list[str], count: int, label: str) -> None:
    if len(names) != count:
        raise ValueError(f"{label}: expected {count} names, found {len(names)}")
    if len(set(names)) != count:
        raise ValueError(f"{label}: duplicate model names")
    if len({slugify(name) for name in names}) != count:
        raise ValueError(f"{label}: duplicate model IDs")


def model_lookup(kind: str) -> str:
    return rf"ModelDb\.{kind}<([A-Za-z_][A-Za-z0-9_]*)>\(\)"


def pool_names(pool: str, kind: str, count: int) -> list[str]:
    source = read_source(f"Models.{kind}Pools", pool)
    array = only_match(
        rf"\bGenerateAll{kind}s\(\)\s*\{{\s*return\s+"
        rf"(?:new\s+\w+<{kind}Model>\s*\(\s*)?"
        rf"new\s+{kind}Model\[(\d+)\]\s*\{{([^{{}}]*)\}}",
        source,
        f"{pool}.GenerateAll{kind}s array",
    )
    if int(array[1]) != count:
        raise ValueError(f"{pool}: expected array size {count}, found {array[1]}")
    names = []
    for entry in array[2].strip().removesuffix(",").split(","):
        match = re.fullmatch(model_lookup(kind), entry.strip())
        if match is None:
            raise ValueError(f"{pool}: unexpected array entry {entry.strip()!r}")
        names.append(match[1])
    validate_names(names, count, pool)
    return names


def epoch_names(epoch: str, kind: str) -> list[str]:
    getter = only_match(
        rf"\bpublic static List<{kind}Model>\s+{kind}s\s*\{{\s*get\s*\{{([^{{}}]*)\}}\s*\}}",
        read_source("Timeline.Epochs", epoch),
        f"{epoch}.{kind}s getter",
    )[1]
    names = re.findall(model_lookup(kind), getter)
    validate_names(names, 3, epoch)
    return names


def epoch_bits(kind: str, names: list[str], epochs: tuple[tuple[str, int], ...]) -> dict[str, int]:
    pool = set(names)
    bits: dict[str, int] = {}
    for epoch, bit in epochs:
        for name in epoch_names(epoch, kind):
            if name not in pool:
                raise ValueError(f"{epoch}: {name} is not in its {kind.lower()} pool")
            if name in bits:
                raise ValueError(f"{epoch}: {name} is already assigned to another epoch")
            bits[name] = bit
    return bits


def item_source(kind: str, name: str) -> str:
    source = read_source(f"Models.{kind}s", name)
    only_match(rf"\bclass\s+{name}\s*:\s*{kind}Model\b", source, f"{name} class declaration")
    return source


def card_metadata(name: str) -> tuple[str, str, bool]:
    source = item_source("Card", name)
    card_type, rarity = only_match(
        rf"\b{name}\s*\(\s*\)\s*:\s*base\s*\(\s*-?\d+\s*,\s*CardType\.(\w+)\s*,\s*CardRarity\.(\w+)\s*,",
        source,
        f"{name} constructor type and rarity",
    ).groups()
    # CardModel defaults to None. Fail instead of treating a new getter body as the default.
    prop = r"\bCardMultiplayerConstraint\s+MultiplayerConstraint\b"
    multiplayer_only = False
    if re.search(prop, source):
        constraint = only_match(
            prop + r"\s*=>\s*CardMultiplayerConstraint\.(None|SingleplayerOnly|MultiplayerOnly)\s*;",
            source,
            f"{name}.MultiplayerConstraint expression",
        )[1]
        multiplayer_only = constraint == "MultiplayerOnly"
    return to_lean_ctor(card_type), to_lean_ctor(rarity), multiplayer_only


def potion_rarity(name: str) -> str:
    return only_match(
        r"\bPotionRarity\s+Rarity\s*=>\s*PotionRarity\.(Common|Uncommon|Rare)\s*;",
        item_source("Potion", name),
        f"{name}.Rarity expression",
    )[1].lower()


def render() -> bytes:
    cards = pool_names("SilentCardPool", "Card", 91)
    card_bits = epoch_bits("Card", cards, CARD_EPOCHS)
    colorless_cards = pool_names("ColorlessCardPool", "Card", 66)
    colorless_bits = epoch_bits("Card", colorless_cards, COLORLESS_CARD_EPOCHS)
    only_match(
        rf"\bGenerateAllPotions\(\)\s*\{{\s*return\s+{SILENT_POTION_EPOCH}\.Potions\s*;\s*\}}",
        read_source("Models.PotionPools", "SilentPotionPool"),
        "SilentPotionPool.GenerateAllPotions delegation",
    )
    silent_potions = epoch_names(SILENT_POTION_EPOCH, "Potion")
    shared_potions = pool_names("SharedPotionPool", "Potion", 45)
    # PotionFactory.GetPotionOptions concatenates the character pool before the shared pool.
    potions = silent_potions + shared_potions
    validate_names(potions, 48, "Silent and shared potion pools")
    potion_bits = epoch_bits("Potion", shared_potions, SHARED_POTION_EPOCHS)
    potion_bits.update(dict.fromkeys(silent_potions, SILENT_POTION_BIT))

    lines = [
        "/-",
        "  AUTO-GENERATED by `scripts/extract_silent_reward_pools.py` from `reference/sts2/`.",
        "  Unfiltered Silent cards, colorless shop cards, and character-then-shared potions in game order.",
        "-/",
        "import Sts2Model.Core.Enums",
        "",
        "namespace Sts2Model.Catalog",
        "",
        "open Sts2Model.Core",
        "",
    ]
    for row_name, names, bits in (
        ("silentRewardCardRows", cards, card_bits),
        ("colorlessShopCardRows", colorless_cards, colorless_bits),
    ):
        lines += [
            "/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/",
            f"def {row_name} : List (String × CardType × CardRarity × Nat × Bool) := [",
        ]
        for name in names:
            card_type, rarity, multiplayer_only = card_metadata(name)
            lines.append(
                f'  ("{slugify(name)}", {card_type}, {rarity}, {bits.get(name, 0)}, {str(multiplayer_only).lower()}),'
            )
        lines += ["]", ""]
    lines += [
        "/-- Potion ID, original rarity, and unlock bit (0 if ungated). -/",
        "def silentRewardPotionRows : List (String × String × Nat) := [",
    ]
    for name in potions:
        lines.append(f'  ("{slugify(name)}", "{potion_rarity(name)}", {potion_bits.get(name, 0)}),')
    lines += ["]", "", "end Sts2Model.Catalog", ""]
    return "\n".join(lines).encode("utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="check the generated Lean file without writing it")
    args = parser.parse_args()
    expected = render()
    if args.check:
        if not OUTPUT.is_file() or OUTPUT.read_bytes() != expected:
            raise SystemExit(f"{OUTPUT.name} is missing or stale; run {parser.prog} without --check")
        print(f"{OUTPUT.name} is up to date")
    else:
        OUTPUT.write_bytes(expected)
        print(f"Generated {OUTPUT.name}")


if __name__ == "__main__":
    main()
