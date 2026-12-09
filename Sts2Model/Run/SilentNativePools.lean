import Sts2Model.Run.SilentStartup
import Sts2Model.Run.MerchantStockRoll
import Sts2Model.Run.SilentRewardPools

namespace Sts2Model.Run

open Sts2Model.Core

/-- Already revealed account epochs, not choices or future random outcomes. -/
structure SilentNativeUnlocks where
  rewards : SilentRewardUnlocks := {}
  colorless : ColorlessShopUnlocks := {}
  relics : SilentRelicUnlocks := {}
  deriving Repr, DecidableEq

/-- Colorless candidates before fixed Shop rarity slots. Preserve native order and exclude multiplayer-only cards. -/
def colorlessShopCards (u : ColorlessShopUnlocks) : List MerchantCardCandidate :=
  (unlockedColorlessShopCards u).map fun (entry, kind, rarity) => ⟨⟨ModelId.mkCard entry, rarity, none⟩, kind⟩

private def nativeMerchantRelicPrice : RelicRarity → Option Nat
  | .common => some 175
  | .uncommon => some 225
  | .rare => some 275
  | .shop => some 200
  | _ => none

/-- Standard solo Silent rules: among startup-pool relics, Lasting Candy and Potion
    Belt's internal checks allow this run. The global late floor rule still applies. -/
def silentMerchantRelicRules (u : SilentRelicUnlocks) (totalFloors : Nat) : List MerchantRelicRule :=
  let (shared, character) := unlockedSilentRelics u
  (shared ++ character).filterMap
    fun (id, rarity, _, inShop, lateBanned) =>
      (nativeMerchantRelicPrice rarity).map fun price =>
        ⟨ModelId.mkRelic id, price, !(lateBanned && totalFloors ≥ 41), inShop⟩

def silentMerchantPools (u : SilentNativeUnlocks) (totalFloors : Nat) : Except String StandardMerchantPools := do
  let potions ← silentRewardPotions u.rewards
  return {
    colored := (silentOrderedCards u.rewards).map fun (candidate, kind) => ⟨candidate, kind⟩
    colorless := colorlessShopCards u.colorless
    potions
    relicRules := silentMerchantRelicRules u.relics totalFloors }

end Sts2Model.Run
