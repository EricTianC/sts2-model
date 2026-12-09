/-
  Out-of-combat Run transition loop: map traversal, `LinkedRewardSet` exclusivity,
  and act advancement with `UnknownMapPointOdds` reset + Dread dominion setup.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Rewards/LinkedRewardSet.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Runs/RunState.cs`
-/
import Sts2Model.Run.Map
import Sts2Model.Run.Odds
import Sts2Model.Mechanics.Dread

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Mechanics

/-- A reward option inside a `LinkedRewardSet` (`LinkedRewardSet.cs`). -/
inductive RewardKind where
  | gold (amount : Nat)
  | card (modelId : ModelId)
  | relic (modelId : ModelId)
  | potion (modelId : ModelId)
  deriving Repr, DecidableEq, Inhabited

structure LinkedRewardSet (α : Type := RewardKind) where
  rewards : List α := []
  claimed : Bool := false
  deriving Repr, DecidableEq, Inhabited

namespace LinkedRewardSet

/-- Claiming one reward in a linked set claims that item and closes all linked alternatives. -/
def selectIndex (lrs : LinkedRewardSet α) (idx : Nat) : LinkedRewardSet α × Option α :=
  if lrs.claimed then (lrs, none)
  else match lrs.rewards[idx]? with
    | none   => (lrs, none)
    | some r => ({ rewards := [], claimed := true }, some r)

end LinkedRewardSet

/-- Explicit snapshots of the independent per-player streams used by run commands. -/
structure PlayerRunRngs where
  rewards : Option Rng := none
  shops : Option Rng := none
  nonCombatGeneration : Option Rng := none
  deriving Repr, DecidableEq

/-- Extended run navigation wrapper bundling `RunState`, `UnknownMapPointOdds`, `RelicGrabBag`,
    and visited coordinates on the current `ActMap`. -/
structure RunNavigationState where
  runState     : RunState
  actMap       : ActMap
  currentCoord : MapCoord
  visited      : List MapCoord := []
  unknownOdds  : UnknownMapPointOdds := {}
  grabBag      : RelicGrabBag := {}
  rarityOdds   : CardRarityOddsF32 := {}
  potionOdds   : PotionRewardOdds := {}
  playerRngs   : List (PlayerId × PlayerRunRngs) := []
  deriving Repr, DecidableEq

def RunNavigationState.rngsFor (nav : RunNavigationState) (pid : PlayerId) : PlayerRunRngs :=
  ((nav.playerRngs.find? (·.1 == pid)).map (·.2)).getD {}

def RunNavigationState.setPlayerRngs (nav : RunNavigationState) (pid : PlayerId) (rngs : PlayerRunRngs) :
    RunNavigationState :=
  let entry := (pid, rngs)
  match nav.playerRngs.findIdx? (·.1 == pid) with
  | none => { nav with playerRngs := nav.playerRngs ++ [entry] }
  | some index => { nav with playerRngs := nav.playerRngs.set index entry }

private def activeSilverCrucible (r : RelicInstance) : Bool :=
  r.modelId == ModelId.mkRelic "SILVER_CRUCIBLE" && !r.isMelted

/-- Apply persistent room-entered callbacks for noncombat rooms. `beginCombat` dispatches
    the combat-room callback after combat setup; resuming a room is not another entry. -/
def afterRunRoomEntered (room : RoomType) (player : Player) : Player :=
  if !player.isActiveForHooks then player
  else
    let isTreasure := room == .treasure
    let isNoncombatRoom := isTreasure || room == .shop || room == .restSite || room == .event
    let modify := fun (r : RelicInstance) =>
      if isTreasure && activeSilverCrucible r then
        let visits := r.internalData.getNatD InternalKey.treasureRoomsEntered 0 + 1
        { r with internalData := r.internalData.setNatNonZero InternalKey.treasureRoomsEntered visits }
      else if !r.isMelted && r.modelId == ModelId.mkRelic "LAVA_LAMP" && r.counter != 0 then
        { r with counter := 0 }
      else r
    if isNoncombatRoom then { player with relics := player.relics.map modify } else player

/-- The treasure gate runs before both the normal gold reward and the relic roll. -/
def shouldGenerateTreasure (player : Player) : Bool :=
  !player.isActiveForHooks || !player.relics.any (fun r =>
    activeSilverCrucible r && r.internalData.getNatD InternalKey.treasureRoomsEntered 0 ≤ 1)

/-- Spending all reward upgrades does not change the separate treasure gate. -/
theorem silverCrucible_treasure_independent_of_charges (p : Player) (visits : Nat) (a b : Int) :
    let relic : RelicInstance :=
      { modelId := ModelId.mkRelic "SILVER_CRUCIBLE"
      , internalData := InternalData.empty.setNatNonZero InternalKey.treasureRoomsEntered visits }
    shouldGenerateTreasure { p with relics := [{ relic with counter := a }] } =
      shouldGenerateTreasure { p with relics := [{ relic with counter := b }] } := rfl

def enterMapPoint (nav : RunNavigationState) (dest : MapCoord) (room : RoomType) :
    RunNavigationState × Bool :=
  if nav.actMap.hasEdge nav.currentCoord dest then
    let rs' := { nav.runState with
      currentRoom := room
      players := nav.runState.players.map (afterRunRoomEntered room)
      totalFloors := nav.runState.totalFloors + 1 }
    ({ nav with
       runState := rs'
     , currentCoord := dest
     , visited := nav.visited ++ [dest] }, true)
  else
    (nav, false)

def advanceActWithDread (nav : RunNavigationState) (newMap : ActMap)
    (cfg : DreadActConfig) (nextCardId : Nat) : RunNavigationState × Nat :=
  let (rs', nextId') := dreadAfterActEntered nav.runState cfg nextCardId
  ({ nav with
     runState := rs'
   , actMap := newMap
   , currentCoord := newMap.startPoint
   , visited := [newMap.startPoint]
   , unknownOdds := nav.unknownOdds.resetToBase }, nextId')

end Sts2Model.Run
