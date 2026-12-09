"""Verify source-derived shop stock, discounts, bags and Shops draws on both engines."""
from pathlib import Path
from subprocess import PIPE, run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent

# MerchantInventory constructs relics and potions before cards; SetOnSale rerolls the price.
# Each projection includes all slots, the Shops counter and the remaining personal bag.
CASES = (
    ("NATIVE_MERCHANT\ttwice\t43\t3175926989",
     "DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|"
     "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~"
     "SLICE:48:0,BACKSTAB:38:1,BACKFLIP:48:0,ACROBATICS:73:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|"
     "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|"
     "84|-;-;MANGO,OLD_COIN;-"),
    ("NATIVE_MERCHANT\ttwice\t43\t1053609165",
     "DAGGER_THROW:51:0,DAGGER_SPRAY:50:0,ADRENALINE:143:0,DEADLY_POISON:50:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|"
     "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~"
     "FLECHETTES:72:0,DAGGER_SPRAY:25:1,ACROBATICS:72:0,ADRENALINE:145:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|"
     "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|"
     "84|-;-;MANGO,OLD_COIN;-"),
    ("NATIVE_MERCHANT\tempty\t43\t3175926989",
     "DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "CIRCLET:1,CIRCLET:1,CIRCLET:1|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|42|-;-;-;-"),
)


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vectors = Path(tmp) / "native_merchant.tsv"
        vectors.write_text("\n".join(inp for inp, _ in CASES) + "\n", encoding="utf-8")
        for name, command in (
            ("Lean", ["lake", "env", "lean", "--run", "Sts2Sim/MerchantStockFixture.lean"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll", "--diff"]),
        ):
            results = run([*command, vectors], cwd=ROOT, check=True, stdout=PIPE, text=True).stdout.splitlines()
            if len(results) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} results, got {len(results)}")
            for (vector, expected), actual in zip(CASES, results, strict=True):
                if actual != expected:
                    raise SystemExit(f"{name}: {vector}: expected {expected!r}, got {actual!r}")
            print(f"{name}: native merchant {len(CASES)} source witnesses PASS")


if __name__ == "__main__":
    main()
