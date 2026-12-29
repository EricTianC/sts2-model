/- Player and relic lifecycle hooks shared by travel, shops and acquisitions. -/
import Sts2Model.Hook.RunBehavior

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

/-- The treasure gate runs before both the normal gold reward and the relic roll. -/
def shouldGenerateTreasure (runRelics : RunRelicRegistry) (player : Player) : Bool :=
  !player.isActiveForHooks || !player.relics.any (fun r =>
    !r.isMelted &&
      match (runRelics r.modelId).suppressTreasureMaxVisits with
      | some maxVisits => r.internalData.getNatD InternalKey.treasureRoomsEntered 0 ≤ maxVisits
      | none => false)

/-- Spending reward charges (`counter`) does not change the separate treasure-suppression gate. -/
theorem treasureSuppression_independent_of_counter (runRelics : RunRelicRegistry) (p : Player)
    (mid : ModelId) (visits : Nat) (a b : Int) :
    let relic : RelicInstance :=
      { modelId := mid
      , internalData := InternalData.empty.setNatNonZero InternalKey.treasureRoomsEntered visits }
    shouldGenerateTreasure runRelics { p with relics := [{ relic with counter := a }] } =
      shouldGenerateTreasure runRelics { p with relics := [{ relic with counter := b }] } := rfl

/-- `PlayerCmd.GainGold(decimal, ...)` out-of-combat hooks (`BowlerHat` `* 1.25`, `DragonFruit` `+1 maxHp` if gain > 0). -/
def applyRunGoldGainDec (runRelics : RunRelicRegistry) (p : Player) (amount : Dec)
    (currentHp maxHp : Nat) : Nat × Nat × Nat :=
  let raw :=
    if !p.isActiveForHooks then amount
    else p.relics.foldl (fun acc r =>
      if r.isMelted then acc
      else acc.mul (runRelics r.modelId).goldGainMultiplier) amount
  if !(Dec.zero < raw) then (0, currentHp, maxHp)
  else
    let gained := raw.truncate.toNat
    let maxHpGain :=
      if !p.isActiveForHooks then 0
      else p.relics.foldl (fun acc r =>
        if r.isMelted then acc else acc + (runRelics r.modelId).afterGoldGainedMaxHp) 0
    let newMax := maxHp + maxHpGain
    let newHp := if currentHp == 0 then 0 else min newMax (currentHp + maxHpGain)
    (gained, newHp, newMax)

/-- `PlayerCmd.GainGold` for integral gold amounts. -/
def applyRunGoldGain (runRelics : RunRelicRegistry) (p : Player) (amount currentHp maxHp : Nat) :
    Nat × Nat × Nat :=
  applyRunGoldGainDec runRelics p (Dec.ofNat amount) currentHp maxHp

/-- `Hook.ShouldAllowFreeTravel` (`WingedBoots.cs:47–55`): solo only, while uses remain. -/
def shouldAllowFreeTravel (runRelics : RunRelicRegistry) (players : List Player) : Bool :=
  players.length == 1 && players.any fun p =>
    p.isActiveForHooks && p.relics.any fun r =>
      !r.isMelted && match (runRelics r.modelId).freeTravelMaxUses with
        | some maxUses => r.counter < Int.ofNat maxUses
        | none => false

/-- `Hook.AfterItemPurchased` (`MawBank.cs:52–69`): positive-gold purchase disables the relic. -/
def afterMerchantPurchase (runRelics : RunRelicRegistry) (player : Player) (goldSpent : Nat) : Player :=
  if !player.isActiveForHooks || goldSpent == 0 then player
  else
    { player with relics := player.relics.map fun r =>
        if !r.isMelted && (runRelics r.modelId).disableOnPurchase then
          { r with internalData := r.internalData.setBool InternalKey.mawBankBought true }
        else r }

def preventsPotionProcurement (reg : RunRelicRegistry) (p : Player) : Bool :=
  p.isActiveForHooks && p.relics.any fun r => !r.isMelted && (reg r.modelId).preventPotionProcurement

/-- Player.MeltRelicInternal keeps the relic in its slot; only the oldest live
    wax instance stops listening, even if several have the same model ID. -/
def meltFirstWax : List RelicInstance → List RelicInstance
  | [] => []
  | r :: rs =>
      if r.isWax && !r.isMelted then { r with isMelted := true } :: rs
      else r :: meltFirstWax rs

/-- ToyBox.cs:99–116 counts even fights on which no wax relic remains. -/
def advanceWax (owner : Player) (index count interval : Nat) (relic : RelicInstance) : Player :=
  let prior := relic.internalData.getNatD InternalKey.waxCombats
  if prior ≥ count * interval then owner
  else
    let seen := prior + 1
    let item := { relic with counter := Int.ofNat (seen % interval)
                             internalData := relic.internalData.setNatNonZero InternalKey.waxCombats seen }
    let relics := owner.relics.set index item
    { owner with relics := if seen % interval == 0 then meltFirstWax relics else relics }

end Sts2Model.Run
