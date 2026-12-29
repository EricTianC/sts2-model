import Sts2Model.Run.Expedition.State

namespace Sts2Model.Run

open Core Model Combat Hook Mechanics

/-- Personal room state is indexed by native seat, not by network ID. -/
structure PartySeat where
  progress : ExpeditionProgress
  rarityOdds : CardRarityOddsF32 := {}
  potionOdds : PotionRewardOdds := {}
  deriving Repr, BEq

/-- RunManager.InitializeShared (RunManager.cs:526–542). These synchronizers
    belong to an open session, not to the saved game's world RNG or allocator. -/
structure RunSession where
  mapSelection : Rng
  eventSelection : Rng
  nextActionId : Nat := 0
  nextHookId : Nat := 0
  choiceSync : Multiplayer.PlayerChoiceSynchronizer := {}
  deriving Repr, BEq

def RunSession.start (seed : UInt64) : RunSession :=
  let stream := fun label => Rng.ofSeed (seed + xxh64String label)
  { mapSelection := stream "map_point_selection", eventSelection := stream "event_synchronizer" }

def RunSession.choicesFor (session : RunSession) (players : List PlayerId) : Multiplayer.PlayerChoiceSynchronizer :=
  if session.choiceSync.nextChoiceIds.isEmpty then Multiplayer.PlayerChoiceSynchronizer.init players
  else session.choiceSync

/-- One authoritative map, deck per player, act queue and shared allocator.
    Only the current act's cursors are mutable. -/
structure PartyRun extends RunSession where
  nav : RunNavigationState
  seats : List PartySeat
  nextInstanceId : CardInstanceId
  rooms : ActRoomSet
  actId : String
  remainingActs : List (String × ActRoomSet)
  previousRoom : Option RoomType := none
  mapRng : Option Rng := none
  treasureRelics : List ModelId := []
  extraTreasureRound : Bool := false
  encounter : Option String := none
  eventEnemies : Option (List Creature) := none
  deriving Repr, BEq

namespace PartyRun

def atSeat (run : PartyRun) (slot : Nat) : Except String Expedition := do
  let some seat := run.seats[slot]? | throw "invalid player slot"
  let rs := run.nav.runState
  let some p := rs.players[slot]? | throw "missing player at slot"
  let nav := { run.nav with
    runState := { rs with players := [p], gold := p.gold }
    rarityOdds := seat.rarityOdds, potionOdds := seat.potionOdds }
  return { toExpeditionProgress := seat.progress, nav, actCount := 3
           partyControlled := true, playerSlot := slot, companions := rs.players.eraseIdx slot, nextInstanceId := run.nextInstanceId }

/-- Commit one player's effects to the party. Shared RNG and relic bag changes
    are visible to the next slot. Never copy another player's HP or deck. -/
def updateSeat (run : PartyRun) (slot : Nat) (s : Expedition) : Except String PartyRun := do
  let some old := run.nav.runState.players[slot]? | throw "unknown player slot"
  let [p] := s.nav.runState.players | throw "expected one room effect recipient"
  unless slot < run.seats.length && p.playerId == old.playerId && s.playerSlot == slot do
    throw "room effect recipient changed"
  let players := run.nav.runState.players.set slot { p with gold := s.nav.runState.gold }
  let rs := { s.nav.runState with players, gold := if slot == 0 then s.nav.runState.gold else run.nav.runState.gold }
  let nav := { s.nav with runState := rs, rarityOdds := run.nav.rarityOdds, potionOdds := run.nav.potionOdds }
  let seat : PartySeat := ⟨s.toExpeditionProgress,s.nav.rarityOdds,s.nav.potionOdds⟩
  return { run with nav, seats := run.seats.set slot seat, nextInstanceId := s.nextInstanceId }

def allAt (run : PartyRun) (phase : ExpeditionPhase) : Bool :=
  !run.seats.isEmpty && run.seats.all (·.progress.phase == phase)

/-- Choice IDs advance even for an explicitly canceled choice. A stale or
    reordered reply never installs the speculative synchronizer. -/
def reserveChoice (run : PartyRun) (slot choice : Nat) : Except String PartyRun := do
  let some p := run.nav.runState.players[slot]? | throw "unknown player slot"
  let (sync, expected) := run.choiceSync.reserveChoiceId p.playerId
  unless choice == expected do throw s!"expected choice {expected}, got {choice}"
  return { run with choiceSync := sync }

/-- Re-opening a saved room keeps the post-vote world, not the transient
    relic display overrides, action/choice counters or vote streams. -/
def newSession (run : PartyRun) : PartyRun :=
  { run with toRunSession := RunSession.start run.nav.runState.runSeed
             nav.runState.players := run.nav.runState.players.map Player.reloadRelics }

end PartyRun
end Sts2Model.Run
