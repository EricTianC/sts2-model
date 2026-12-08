"""Check ordered upgrade metadata against the pinned decompiled card definitions."""
from pathlib import Path
from subprocess import PIPE, run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent

# From MelodicShot.cs:58–62, Graveblast.cs:38–42, Afterimage.cs:29–32,
# Survivor.cs:34–37, Amnesia.cs:14, Acrobatics.cs:31–34, DingyDagger.cs:47/78–81.
CASES = {
    "MELODIC_SHOT": "1|energy:-1,damage:1",
    "GRAVEBLAST": "1|damage:2,remove:exhaust",
    "AFTERIMAGE": "1|add:innate",
    "SURVIVOR": "1|block:3",
    "AMNESIA": "0|",
    "ACROBATICS": "1|",
    "DINGY_DAGGER": "999999999|unsupported",
    "MISSING_UPGRADE_ENTRY": "missing",
}


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vectors = Path(tmp) / "card_upgrade_catalog.tsv"
        vectors.write_text("".join(f"CARD_UPGRADE_SPEC\t{entry}\n" for entry in CASES), encoding="utf-8")
        for name, cli in (
            ("Lean", ["lake", "env", "lean", "--run", "Sts2Sim/CardUpgradeCatalogFixture.lean"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll", "--diff"]),
        ):
            result = run([*cli, vectors], cwd=ROOT, check=True, stdout=PIPE, text=True).stdout.splitlines()
            if len(result) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} results, got {len(result)}")
            for (entry, expected), actual in zip(CASES.items(), result, strict=True):
                if actual != expected:
                    raise SystemExit(f"{name}: {entry}: expected {expected!r}, got {actual!r}")
            print(f"{name}: {len(CASES)} source upgrade specs PASS")


if __name__ == "__main__":
    main()
