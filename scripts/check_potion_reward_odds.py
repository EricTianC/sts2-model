"""Check Float32 potion reward pity transitions on both engines."""
from pathlib import Path
from subprocess import check_output
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    # The representable float before, at, and after both initial thresholds.
    samples = "1053609164,1053609165,1053609166,1057384037,1057384038,1057384039"
    expected = (
        "1,1050253722:1,1050253722|0,1056964608:1,1050253722|0,1056964608:1,1050253722|"
        "0,1056964608:1,1050253722|0,1056964608:0,1056964608|0,1056964608:0,1056964608\n"
    )
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vector = Path(tmp) / "potion_odds.tsv"
        vector.write_text(f"POTION_REWARD_ODDS\t{samples}\n", encoding="utf-8")
        for name, command in (
            ("Lean", [ROOT / ".lake/build/bin/sts2sim"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll"]),
        ):
            actual = check_output([*command, "--diff", vector], text=True)
            if actual != expected:
                raise SystemExit(f"{name}: expected {expected!r}, got {actual!r}")
            print(f"{name}: 6 native potion reward threshold and pity cases PASS")


if __name__ == "__main__":
    main()
