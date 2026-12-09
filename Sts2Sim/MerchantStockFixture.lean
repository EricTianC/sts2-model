import Sts2Sim.MerchantSampling

open Sts2Model.Core Sts2Model.Run Sts2Sim.MerchantSampling

private def evalLine (line : String) : Except String String := do
  let ["NATIVE_MERCHANT", mode, seed, pity] := line.trimAscii.toString.splitOn "\t"
    | throw "expected a native merchant vector"
  let (some seed, some pity) := (seed.toNat?, pity.toNat?) | throw "invalid seed or pity"
  unless seed < 2 ^ 64 && pity < 2 ^ 32 do throw "merchant vector out of range"
  unless mode == "twice" || mode == "empty" do throw "invalid merchant fixture mode"
  let odds : CardRarityOddsF32 := { currentValue := Float32.ofBits pity.toUInt32 }
  let rng := (PlayerRngSet.fromNativeSeed seed.toUInt64).shops
  let personal := if mode == "empty" then {} else bags
  let (first, personal, shared, after) ← rollStandardMerchantStock pool odds personal bags rng
  let out := project first personal after.counter
  if mode == "empty" then return out
  let (second, personal, _, after) ← rollStandardMerchantStock pool odds personal shared after
  return out ++ "~" ++ project second personal after.counter

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected path to merchant vectors")
  for line in ← IO.FS.lines path do
    if line.isEmpty then continue
    match evalLine line with
    | .ok out => IO.println out
    | .error reason => throw (IO.userError reason)
