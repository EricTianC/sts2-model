import Sts2Model.Catalog.SilentRewardPoolData
import Sts2Model.Run.CombatRewards
import Sts2Model.Run.SilentStartup

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model Sts2Model.Catalog

/-- Revealed epochs relevant to the unmodified single-player Silent reward pools. -/
structure SilentRewardUnlocks where
  silent2 : Bool := false
  silent4 : Bool := false
  silent5 : Bool := false
  silent7 : Bool := false
  potion1 : Bool := false
  potion2 : Bool := false
  deriving Repr, DecidableEq

private def SilentRewardUnlocks.includes (unlocks : SilentRewardUnlocks) : Nat → Bool
  | 0 => true
  | 1 => unlocks.silent2
  | 2 => unlocks.silent4
  | 4 => unlocks.silent5
  | 8 => unlocks.silent7
  | 16 => unlocks.potion1
  | 32 => unlocks.potion2
  | _ => false

def silentOrderedCards (unlocks : SilentRewardUnlocks) (templates : List CardInstance := []) :
    List (RewardCardCandidate × CardType) :=
  (soloEpochCardRows silentRewardCardRows unlocks.includes).map fun (entry, kind, rarity) =>
    let id := ModelId.mkCard entry
    let template := templates.find? (·.modelId == id)
    (⟨id, rarity, template⟩, kind)

def silentRewardPotions (unlocks : SilentRewardUnlocks) : Except String (List RewardPotionCandidate) := do
  let eligible := silentRewardPotionRows.filter fun (_, _, epoch) => unlocks.includes epoch
  eligible.mapM fun (entry, raw, _) => do
    let rarity ← match raw with
      | "common" => pure PotionRewardRarity.common
      | "uncommon" => pure .uncommon
      | "rare" => pure .rare
      | _ => throw s!"invalid canonical potion rarity for {entry}"
    return ({ modelId := ModelId.mkPotion entry, rarity } : RewardPotionCandidate)

/-- Original Silent reward candidates, including candidates without a modeled constructor or effect. -/
def silentRewardPools (unlocks : SilentRewardUnlocks) (templates : List CardInstance := []) :
    Except String StandardCombatRewardPools := do
  return { cards := (silentOrderedCards unlocks templates).map Prod.fst, potions := ← silentRewardPotions unlocks }

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem silentPotionPool_nativeOrder :
    (silentRewardPotionRows.take 3).map (·.1) = ["POISON_POTION", "GHOST_IN_A_JAR", "CUNNING_POTION"] := by decide

end Sts2Model.Run
