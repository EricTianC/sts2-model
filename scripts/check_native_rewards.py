"""Verify source-derived A0 combat reward sampling and Silent reward pools on both engines."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent

# Source-derived fixed witnesses:
# 1) RewardsSet order: potion drop decision, gold fill, potion rarity/item, then rarity/item/upgrade per card.
# 2) Inclusive potion rarity boundaries (0.1f / 0.35f) and drop odds edges.
# 3) CardFactory.RollForUpgrade float->decimal boundary per act and rarity.
# 4) Silent card/potion pool membership & order across every unlock Epoch.
# 5) Full Silent combat reward rolls including forced potions, act scaling, last-boss skip, and UInt64 wrap.
CASES = (
    ("NATIVE_REWARD\tnativeRewards\t43\tm0,m0,f0,b0,m1,m2,z2",
     "20:ENERGY_POTION:ACCELERANT,BOUNCING_FLASK,DEADLY_POISON:1050253722:3164854026:13|"
     "11:-:DEADLY_POISON,BACKFLIP,BOUNCING_FLASK:1053609165:1008981770:24|"
     "16:VULNERABLE_POTION:BACKFLIP,DEADLY_POISON,DAGGER_SPRAY:1053609165:1025758986:36|"
     "100:-:CORROSIVE_WAVE,ENVENOM,AFTERIMAGE:1056964608:3175926989:47|"
     "19:-:BOUNCING_FLASK,DAGGER_SPRAY,BUBBLE_BUBBLE:1058642330:3164854026:58|"
     "19:POWDERED_DEMISE:ACCELERANT,DEADLY_POISON+,DAGGER_SPRAY:1056964608:1008981770:71|"
     "-:-:-:1056964608:1008981770:71"),
    ("NATIVE_REWARD\tnativeRewards\t0\tf0,f0,m2,z2",
     "16:BLOCK_POTION:BUBBLE_BUBBLE,BOUNCING_FLASK,DAGGER_SPRAY:1053609165:3164854026:12|"
     "19:BLOCK_POTION:DAGGER_SPRAY,ACCELERANT,BOUNCING_FLASK:1053609165:1008981770:24|"
     "12:BLOCK_POTION:BUBBLE_BUBBLE+,BACKFLIP,DAGGER_SPRAY:1050253722:1025758986:37|"
     "-:-:-:1050253722:1025758986:37"),
    ("NATIVE_REWARD\tnativeRewards\t8\tm0,m1,z2",
     "17:POISON_POTION:BOUNCING_FLASK,DAGGER_SPRAY,BACKFLIP:1050253722:3164854026:13|"
     "13:FRUIT_JUICE:ACCELERANT+,BOUNCING_FLASK,BUBBLE_BUBBLE:1045220558:1008981770:26|"
     "-:-:-:1045220558:1008981770:26"),
    ("NATIVE_REWARD\tnativeRewards\t43\tb1,z2\tthin",
     "100:ENERGY_POTION:ADRENALINE,DAGGER_SPRAY,DEADLY_POISON+:1050253722:3175926989:13|"
     "-:-:-:1050253722:3175926989:13"),
    ("NATIVE_REWARD\tnativePotionEdges\t1036831949,1036831950,1051931443,1051931444,1053609165,1057384037,1057384038",
     "rare:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|"
     "common:1,1050253722:1,1050253722|common:0,1056964608:1,1050253722|common:0,1056964608:1,1050253722|"
     "common:0,1056964608:0,1056964608"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t0\t276662197", "1,1"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t0\t276662198", "0,0"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t1\t1048576001", "1,0"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t1\t1048576002", "0,0"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t2\t1056964608", "1,0"),
    ("NATIVE_REWARD\tnativeRewardUpgrade\t2\t1056964609", "0,0"),
    ("NATIVE_REWARD\tsilentPool\t0", "77:3457340790297032316|39:14968911864033726827"),
    ("NATIVE_REWARD\tsilentPool\t1", "80:11175295392803335105|39:14968911864033726827"),
    ("NATIVE_REWARD\tsilentPool\t2", "77:3457340790297032316|42:765137078314967240"),
    ("NATIVE_REWARD\tsilentPool\t4", "80:2977040549913288682|39:14968911864033726827"),
    ("NATIVE_REWARD\tsilentPool\t8", "80:15293281761230296206|39:14968911864033726827"),
    ("NATIVE_REWARD\tsilentPool\t16", "77:3457340790297032316|42:6207064623678041657"),
    ("NATIVE_REWARD\tsilentPool\t32", "77:3457340790297032316|42:8934086380798127541"),
    ("NATIVE_REWARD\tsilentPool\t63", "86:1830087646393283329|48:3118521594495099238"),
    ("NATIVE_REWARD\tsilentNativeRewards\t43\t0\tm0,m1,m2,z2",
     "20:FIRE_POTION:BACKSTAB,FINISHER,RICOCHET:1050253722:3164854026:13|"
     "11:-:PREDATOR+,DEFLECT,HAZE+:1053609165:1008981770:24|"
     "15:-:PREPARED+,PIERCING_WAIL,MIRAGE+:1056964608:1025758986:35|"
     "-:-:-:1056964608:1025758986:35"),
    ("NATIVE_REWARD\tsilentNativeRewards\t43\t63\tm0,m1,m2,z2",
     "20:EXPLOSIVE_AMPOULE:ACROBATICS,FLECHETTES,SLICE:1050253722:3164854026:13|"
     "11:-:PREPARED+,DEFLECT,HAZE+:1053609165:1008981770:24|"
     "15:-:RICOCHET+,POISONED_STAB,MEMENTO_MORI+:1056964608:1025758986:35|"
     "-:-:-:1056964608:1025758986:35"),
    ("NATIVE_REWARD\tsilentNativeRewards\t0\t18\tf0,b1,z2",
     "16:COLORLESS_POTION:PRECISE_CUT,INFINITE_BLADES,DEADLY_POISON:1053609165:3164854026:12|"
     "100:-:WELL_LAID_PLANS,AFTERIMAGE,FAN_OF_KNIVES:1056964608:3175926989:23|"
     "-:-:-:1056964608:3175926989:23"),
    ("NATIVE_REWARD\tsilentNativeRewards\t18446744073709551615\t63\tm0,b1,m2,z2",
     "20:-:NOXIOUS_FUMES,PREPARED,EXPOSE:1056964608:3164854026:11|"
     "100:-:SHADOWMELD,FAN_OF_KNIVES,ADRENALINE:1058642330:3175926989:22|"
     "14:EXPLOSIVE_AMPOULE:POISONED_STAB,LEADING_STRIKE,BLADE_DANCE+:1056964608:3164854026:35|"
     "-:-:-:1056964608:3164854026:35"),
)


def main() -> None:
    work = ROOT / ".agent_works"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=work) as tmp:
        vectors = Path(tmp) / "native_rewards.tsv"
        inputs = [vector for vector, _ in CASES]
        vectors.write_text("\n".join(inputs) + "\n", encoding="utf-8")
        for name, command in (
            ("Lean", ["lake", "env", "lean", "--run", "Sts2Sim/NativeRewardRollFixture.lean"]),
            ("C#", ["dotnet", ROOT / "DiffTest/Sts2Oracle/bin/Debug/net9.0/Sts2Oracle.dll", "--diff"]),
        ):
            results = run([*command, vectors], cwd=ROOT, check=True, stdout=-1, text=True).stdout.splitlines()
            if len(results) != len(CASES):
                raise SystemExit(f"{name}: expected {len(CASES)} results, got {len(results)}")
            for vector, actual, (_, expected) in zip(inputs, results, CASES, strict=True):
                if actual != expected:
                    raise SystemExit(f"{name}: {vector}: expected {expected!r}, got {actual!r}")
            print(f"{name}: Native combat reward sampling {len(CASES)} source witnesses PASS")


if __name__ == "__main__":
    main()
