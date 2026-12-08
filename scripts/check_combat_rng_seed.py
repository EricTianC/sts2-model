"""Check native combat energy, run and player RNG seeds against fixed source words."""
from pathlib import Path
from subprocess import check_output
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
CASES = (
    ("COMBAT_COST_SEED\t0", "5056441935615883832"),
    ("COMBAT_COST_SEED\t18446744073709551615", "7434108189465028363"),
    ("NATIVE_RUN_STREAMS\t43\t0",
     "4073764357126072168,8344910492570841741,10991702707054192975,11695514476721177597,16813918553209918911,"
     "12050454585985099769,9570156349704413801,13382881241750029009,7221453795724210310,15509216512088253239,"
     "17813226874495625624,1646269858960463929,4960161603395422227,15653193294529985873,13870520263632160082,8895438243808933539"),
    ("NATIVE_RUN_STREAMS\t18446744073709551615\t0",
     "636285102499846322,9573656593572608976,17413586483987305469,1546367908083302671,8413490255946189228,"
     "8528206454739807460,7434108189465028363,6562433443177916144,11814466004376938889,8226184297238922849,"
     "6714299378321608767,5060137957332407167,9264759060106216580,1914220729777685180,11648254980999667822,15701756504415891831"),
    ("NATIVE_RUN_STREAMS\t18446744073709551615\t1",
     "636285102499846322,9573656593572608976,17413586483987305469,1546367908083302671,8413490255946189228,"
     "8528206454739807460,7434108189465028363,6562433443177916144,11814466004376938889,8226184297238922849,"
     "6714299378321608767,5060137957332407167,10385144778748160861,14110772946349554713,14689845808807669512,8825349242005179549"),
)


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vector = Path(tmp) / "native_rng.tsv"
        vector.write_text("".join(f"{case}\n" for case, _ in CASES), encoding="utf-8")
        for name, command in (
            ("Lean", [ROOT / ".lake/build/bin/sts2sim"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll"]),
        ):
            actual = check_output([*command, "--diff", vector], text=True).splitlines()
            if len(actual) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} vectors, got {len(actual)}")
            for (case, expected), result in zip(CASES, actual, strict=True):
                if result != expected:
                    raise SystemExit(f"{name}: {case!r}: expected {expected!r}, got {result!r}")
            print(f"{name}: {len(CASES)} native stream seed vectors PASS")


if __name__ == "__main__":
    main()
