"""Check the two engines against fixed native combat energy cost stream seeds."""
from pathlib import Path
from subprocess import check_output
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
CASES = ((0, "5056441935615883832"), (2**64 - 1, "7434108189465028363"))


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vector = Path(tmp) / "cost_rng.tsv"
        vector.write_text("".join(f"COMBAT_COST_SEED\t{seed}\n" for seed, _ in CASES), encoding="utf-8")
        for name, command in (
            ("Lean", [ROOT / ".lake/build/bin/sts2sim"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll"]),
        ):
            actual = check_output([*command, "--diff", vector], text=True).splitlines()
            if actual != [word for _, word in CASES]:
                raise SystemExit(f"{name}: native seed first-word mismatch: {actual!r}")
            print(f"{name}: CombatEnergyCosts seed 0 and UInt64 wrap PASS")


if __name__ == "__main__":
    main()
