"""Verify source-derived solo Silent startup against both independent engines."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent

# Seed, Relic1–5/Silent3/Silent6 mask, Colorless1–5 mask, source witness.
# Witness: shared count/hash, personal count/hash, UpFront draws, colorless count/hash.
CASES = (
    (43, 0, 0, "103:3675361768441338083|101:973764758452388437|10|39:12078315374218312148"),
    (43, 127, 31, "118:3294653419071728169|122:16155460981204042920|10|54:4845764440522520200"),
    (43, 1, 1, "106:12738231051315992475|104:8690933101992842447|10|42:10748540183968785618"),
    (43, 2, 2, "106:7941016407577317554|104:6166623168977936600|10|42:5363193932644846610"),
    (43, 4, 4, "106:18067467677863834797|104:2923527456556685871|10|42:3597839498085662667"),
    (43, 8, 8, "106:16168831605281778373|104:1151975466603457103|10|42:13274542076048453992"),
    (43, 16, 16, "106:6822637029018566390|104:18151754784861845250|10|42:287810575770217471"),
    (43, 32, 0, "103:3675361768441338083|104:14090920517082141196|10|39:12078315374218312148"),
    (43, 64, 0, "103:3675361768441338083|104:17670325532536590403|10|39:12078315374218312148"),
    (43, 53, 21, "112:9120550585852990274|113:13919609538696612943|10|48:1307809094372582284"),
    (18446744073709551615, 127, 31, "118:284205174054262731|122:4685771651601408602|10|54:4845764440522520200"),
    # The UpFront seed wraps to zero exactly.
    (16534267426030469504, 85, 18, "112:2684116839976322038|113:17860417463159594884|10|45:4778249380834294057"),
)


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vectors = Path(tmp) / "silent_startup.tsv"
        inputs = [f"SILENT_STARTUP\t{seed}\t{relic}\t{colorless}" for seed, relic, colorless, _ in CASES]
        vectors.write_text("\n".join(inputs) + "\n", encoding="utf-8")
        for name, command in (
            ("Lean", ["lake", "env", "lean", "--run", "Sts2Sim/SilentStartupFixture.lean"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll", "--diff"]),
        ):
            results = run([*command, vectors], cwd=ROOT, check=True, capture_output=True, text=True).stdout.splitlines()
            if len(results) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} results, got {len(results)}")
            for vector, actual, (*_, expected) in zip(inputs, results, CASES, strict=True):
                if actual != expected:
                    raise SystemExit(f"{name}: {vector}: expected {expected!r}, got {actual!r}")
            print(f"{name}: Silent startup {len(CASES)} source witnesses PASS")


if __name__ == "__main__":
    main()
