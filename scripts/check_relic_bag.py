"""Check RelicGrabBag.Remove against the decompiled behavior on each engine."""
from pathlib import Path
from subprocess import PIPE, run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    expected = "B,H,B;C;;D;E;F|A,B|A|B|E,F|B:B,H:D"
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vector = Path(tmp) / "relic_bag.tsv"
        vector.write_text("RELIC_BAG_REMOVE\n", encoding="utf-8")
        for name, command in (
            ("Lean", [ROOT / ".lake/build/bin/sts2sim"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll"]),
        ):
            actual = run([*command, "--diff", vector], check=True, stdout=PIPE, text=True).stdout.rstrip("\n")
            if actual != expected:
                raise SystemExit(f"{name}: expected {expected!r}, got {actual!r}")
            print(f"{name}: relic removal, fallback, and filtered back pull PASS")


if __name__ == "__main__":
    main()
