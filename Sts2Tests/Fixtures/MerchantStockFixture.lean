import Sts2Tests.Fixtures.MerchantSampling

namespace Sts2Tests.Fixtures.MerchantStockFixture

open Sts2Model.Core Sts2Model.Run Sts2Tests.Fixtures.MerchantSampling

def evalLine (line : String) : Except String String := do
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

end Sts2Tests.Fixtures.MerchantStockFixture
