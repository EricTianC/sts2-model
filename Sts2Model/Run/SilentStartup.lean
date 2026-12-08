import Sts2Model.Catalog.SilentRelicPoolData
import Sts2Model.Catalog.SilentRewardPoolData
import Sts2Model.Run.RelicBagStartup

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Catalog

/-- Stable native order after applying account unlocks and solo eligibility. -/
def soloEpochCardRows (rows : List (String × CardType × CardRarity × Nat × Bool))
    (hasEpoch : Nat → Bool) : List (String × CardType × CardRarity) :=
  rows.filterMap fun (entry, kind, rarity, epoch, multiplayerOnly) =>
    if !multiplayerOnly && hasEpoch epoch then some (entry, kind, rarity) else none

structure ColorlessShopUnlocks where
  colorless1 : Bool := false
  colorless2 : Bool := false
  colorless3 : Bool := false
  colorless4 : Bool := false
  colorless5 : Bool := false
  deriving Repr, DecidableEq

private def ColorlessShopUnlocks.includes (u : ColorlessShopUnlocks) : Nat → Bool
  | 0 => true
  | 1 => u.colorless1
  | 2 => u.colorless2
  | 4 => u.colorless3
  | 8 => u.colorless4
  | 16 => u.colorless5
  | _ => false

/-- Unlocked solo colorless candidates in native order, before shop rarity selection. -/
def unlockedColorlessShopCards (u : ColorlessShopUnlocks) : List (String × CardType × CardRarity) :=
  soloEpochCardRows colorlessShopCardRows u.includes

structure SilentRelicUnlocks where
  relic1 : Bool := false
  relic2 : Bool := false
  relic3 : Bool := false
  relic4 : Bool := false
  relic5 : Bool := false
  silent3 : Bool := false
  silent6 : Bool := false
  deriving Repr, DecidableEq

private def SilentRelicUnlocks.includes (u : SilentRelicUnlocks) : Nat → Bool
  | 0 => true
  | 1 => u.relic1
  | 2 => u.relic2
  | 4 => u.relic3
  | 8 => u.relic4
  | 16 => u.relic5
  | 32 => u.silent3
  | 64 => u.silent6
  | _ => false

abbrev RelicPoolRow := String × RelicRarity × Nat × Bool × Bool

private def unlockedRelics (u : SilentRelicUnlocks) (pool : List RelicPoolRow) : List RelicPoolRow :=
  pool.filter fun (_, _, epoch, _, _) => u.includes epoch

/-- Shared and class relic candidates in original order, before filtering personal rarities. -/
def unlockedSilentRelics (u : SilentRelicUnlocks) : List RelicPoolRow × List RelicPoolRow :=
  (unlockedRelics u sharedRelicPoolRows, unlockedRelics u silentRelicPoolRows)

structure SilentStartupBags where
  shared : RelicGrabBag
  personal : RelicGrabBag
  upfront : Rng
  deriving Repr, DecidableEq

/-- `RunManager.InitializeNewRun`: populate the shared bag first, then the solo player's
    bag from the shared and character pools. Both advance UpFront before `GenerateRooms`. -/
def initializeSilentRelicBags (u : SilentRelicUnlocks) (upfront : Rng) : Except String SilentStartupBags := do
  let (shared, character) := unlockedSilentRelics u
  let ids := fun rows : List RelicPoolRow => rows.map fun (id, rarity, _, _, _) => (rarity, ModelId.mkRelic id)
  let (sharedBag, upfront) ← RelicGrabBag.fromOrderedStartupPool (ids shared) upfront
  let personal := (ids (shared ++ character)).filter (fun (rarity, _) => RelicGrabBag.isPersonalRarity rarity)
  let (personalBag, upfront) ← RelicGrabBag.fromOrderedStartupPool personal upfront
  return { shared := sharedBag, personal := personalBag, upfront }

end Sts2Model.Run
