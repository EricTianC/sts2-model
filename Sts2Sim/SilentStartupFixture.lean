import Sts2Model.Run.SilentStartup
import Sts2Model.Replay.Timeline

open Sts2Model.Core Sts2Model.Run

private def idSignature (ids : List String) : String :=
  let hash := (String.intercalate "," ids).foldl
    (fun h c => Sts2Model.Replay.fnv1aByte h (UInt8.ofNat c.toNat)) Sts2Model.Replay.fnvOffsetBasis
  s!"{ids.length}:{hash}"

private def bagSignature (b : RelicGrabBag) : String :=
  idSignature ((b.common ++ b.uncommon ++ b.rare ++ b.shop ++ b.event ++ b.ancient).map (·.entry))

private def project (seed : UInt64) (r c : Nat) : Except String String := do
  let relics : SilentRelicUnlocks := {
    relic1 := r.testBit 0, relic2 := r.testBit 1, relic3 := r.testBit 2, relic4 := r.testBit 3
    relic5 := r.testBit 4, silent3 := r.testBit 5, silent6 := r.testBit 6 }
  let colorless : ColorlessShopUnlocks := {
    colorless1 := c.testBit 0, colorless2 := c.testBit 1, colorless3 := c.testBit 2
    colorless4 := c.testBit 3, colorless5 := c.testBit 4 }
  let bags ← initializeSilentRelicBags relics (RunRngSet.fromNativeSeed seed).upfront
  let cards := (unlockedColorlessShopCards colorless).map Prod.fst
  return s!"{bagSignature bags.shared}|{bagSignature bags.personal}|{bags.upfront.counter}|{idSignature cards}"

private def evalLine (line : String) : Except String String := do
  let ["SILENT_STARTUP", seed, relic, colorless] := line.trimAscii.toString.splitOn "\t"
    | throw "expected startup vector"
  let (some s, some r, some c) := (seed.toNat?, relic.toNat?, colorless.toNat?)
    | throw "invalid startup vector"
  unless s < 2 ^ 64 && r < 128 && c < 32 do throw "invalid seed or epoch mask"
  project (UInt64.ofNat s) r c

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected path to startup vectors")
  for line in ← IO.FS.lines path do
    if line.isEmpty then continue
    match evalLine line with
    | .ok out => IO.println out
    | .error reason => throw (IO.userError reason)
