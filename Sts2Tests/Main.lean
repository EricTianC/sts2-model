/-
  Standalone Lean test runner (`lake test` / `lake exe sts2test`).
  Also provides `--eval-vectors <tsv>` for `scripts/run_lean_regressions.py`.
-/
import Sts2Model
import Sts2Tests.VanillaTests
import Sts2Tests.TimelineTests
import Sts2Tests.ExpeditionTests
import Sts2Tests.WitnessTests

open Sts2Model.Catalog Sts2Model.Content

private def runAllTests : IO UInt32 := do
  let catalogTests : List (String × Bool) :=
    [ ("catalog_cards_717", allCardDefs.length == 717)
    , ("modeled_card_onplay_589", (allCardDefs.filter (·.onPlay.isSome)).length == 589)
    , ("catalog_relics_316", allRelics.length == 316)
    , ("catalog_powers_304", allPowers.length == 304)
    , ("content_potions_40", allPotionDefs.length == 40)
    , ("content_monsters_28", allMonsterDefs.length == 28) ]
  let suite :=
    Sts2Tests.allVanillaTests ++ catalogTests ++ Sts2Tests.allTimelineTests ++
      Sts2Tests.allExpeditionTests ++ Sts2Tests.WitnessTests.allWitnessTests
  let mut failed : Nat := 0
  for (name, ok) in suite do
    if ok then
      IO.println s!"[PASS] {name}"
    else
      IO.println s!"[FAIL] {name}"
      failed := failed + 1
  IO.println s!"Summary: {suite.length - failed}/{suite.length} tests passed (failed={failed})"
  return if failed == 0 then 0 else 1

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--eval-vectors", path] =>
      let content ← IO.FS.readFile path
      for line in content.splitOn "\n" do
        let t := line.trimAscii.toString
        if !t.isEmpty then
          IO.println (Sts2Tests.VectorEval.evalLine t)
      return 0
  | [] =>
      runAllTests
  | _ =>
      IO.eprintln "Usage: sts2test [--eval-vectors <tsv>]"
      return 2
