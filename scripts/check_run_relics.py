"""Compare resolved room rules, encounter members and run relics with source expectations."""
from pathlib import Path
from subprocess import PIPE, run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
DECK = "1@-,2@-,7@-,3@-,4@-,5@-,6@-,8@SWIFT:2"


def pickup(entry: str, deck: str, gold: int = 69, shuffles: bool = False) -> str:
    rng = "8:9600361134598540522" if shuffles else "7:12966619160104079557"
    return f"RING_OF_THE_SNAKE,{entry}|PAELS_BLOOD|{gold}|{rng}|{deck}"


CASES = {
    "obtain\tclaw": pickup("PAELS_CLAW", "1@-,2@GOOPY:1!,7@-,3@GOOPY:1!,4@-,5@GOOPY:1!,6@-,8@SWIFT:2,9@GOOPY:1!"),
    "obtain\tbracelet": pickup("BEAUTIFUL_BRACELET", "1@SWIFT:2,2@-,7@-,3@SWIFT:2,4@SWIFT:2,5@SWIFT:2,6@-,8@SWIFT:2", shuffles=True),
    "obtain\tbracelet-empty": pickup("BEAUTIFUL_BRACELET", "", shuffles=True),
    "obtain\tbracelet-missing": "ERR:missing player non-combat generation RNG",
    "obtain\tkifuda": pickup("KIFUDA", "1@-,2@ADROIT:3,7@-,3@-,4@-,5@-,6@ADROIT:3,8@SWIFT:2"),
    "obtain\tduplicate": "ERR:invalid deck enchantment selection",
    "obtain\tpearl": pickup("GOLDEN_PEARL", DECK, gold=219),
    "obtain\ttress": pickup("SILKEN_TRESS", DECK, gold=0),
    "visit\tactive": "0:1:3:0,0:1:3:0,1:2:3:0",
    "visit\tmelted": "1:0:3:0,1:0:3:0,1:0:3:0",
    "visit\tinactive": "1:0:3:1,1:0:3:1,1:0:3:1",
    "ancient\teligibility": "70,62,70|1010100|100",
    "encounter\tnative": "41,44|162|45|4",
    "encounter\toverlap": "42,43,42|3",
}


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vectors = Path(tmp) / "run_relics.tsv"
        vectors.write_text("\n".join(f"RUN_RELICS\t{case}" for case in CASES) + "\n", encoding="utf-8")
        for name, command in (
            ("Lean", ["lake", "env", "lean", "--run", "Sts2Sim/RunRelicsFixture.lean"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll", "--diff"]),
        ):
            result = run([*command, vectors], cwd=ROOT, stdout=PIPE, text=True)
            if result.returncode:
                raise SystemExit(f"{name}: exited with {result.returncode}\n{result.stdout}")
            rows = result.stdout.splitlines()
            if len(rows) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} results, got {len(rows)}")
            for (case, expected), actual in zip(CASES.items(), rows, strict=True):
                if expected != actual:
                    raise SystemExit(f"{name}: {case}: expected {expected!r}, got {actual!r}")
            print(f"{name}: resolved rooms and relics {len(CASES)} source witnesses PASS")


if __name__ == "__main__":
    main()
