/- Run state, map traversal, room entry and persistent quest markers. -/
import Sts2Model.Run.Acquisition.Lifecycle
import Sts2Model.Model.History
import Sts2Model.Model.Modifier
import Sts2Model.Run.Map
import Sts2Model.Run.Odds
import Sts2Model.Mechanics.Dread

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Mechanics

/-- Explicit snapshots of the independent per-player streams used by run commands. -/
structure PlayerRunRngs where
  rewards : Option Rng := none
  shops : Option Rng := none
  nonCombatGeneration : Option Rng := none
  transformations : Option Rng := none
  deriving Repr, DecidableEq

def PlayerRunRngs.ofSeeded (seeded : PlayerRngSet) : PlayerRunRngs :=
  { rewards := some seeded.rewards, shops := some seeded.shops
    transformations := some seeded.transformations, nonCombatGeneration := some seeded.nonCombatGeneration }

/-- `FurCoat.cs:39–86,127–175`: the acquisition act gates map annotations,
    not subsequent coordinate checks against the saved pairs. -/
structure CombatRoomMarks where
  owner : PlayerId
  relic : ModelId
  actIndex : Nat
  coords : List MapCoord
  deriving Repr, DecidableEq

/-- Extended run navigation wrapper bundling `RunState`, `UnknownMapPointOdds`, `RelicGrabBag`,
    and visited coordinates on the current `ActMap`. -/
structure RunNavigationState where
  runState     : RunState
  rules        : RunRules := {}
  counts       : PointCounts := {}
  actMap       : ActMap
  eventOnlyAct : Option Nat := none
  markedCombats : List CombatRoomMarks := []
  markedCombatHistory : List (Nat × PlayerId × ModelId) := []
  currentCoord : MapCoord
  visited      : List MapCoord := []
  unknownOdds  : UnknownMapPointOdds := {}
  grabBag      : RelicGrabBag := {}
  rarityOdds   : CardRarityOddsF32 := {}
  potionOdds   : PotionRewardOdds := {}
  playerRngs   : List (PlayerId × PlayerRunRngs) := []
  relicCardHistory : List RunHistoryEntryEx := []
  /-- `PlayerCmd.CompleteQuest`: act, total floor, owner, quest card. -/
  completedQuests : List (Nat × Nat × PlayerId × ModelId) := []
  deriving Repr, DecidableEq

/-- Shared by room observations and combat setup. A previous combat's hook
    counter is not a saved property; use the coordinate of this checkpoint. -/
def RunNavigationState.isMarkedCombatAt (nav : RunNavigationState) (pid : PlayerId)
    (r : RelicInstance) (coord : MapCoord) : Bool :=
  !r.isMelted && nav.markedCombats.any fun m =>
    m.owner == pid && m.relic == r.modelId && m.coords.contains coord

def RunNavigationState.rngsFor (nav : RunNavigationState) (pid : PlayerId) : PlayerRunRngs :=
  ((nav.playerRngs.find? (·.1 == pid)).map (·.2)).getD {}

def RunNavigationState.setPlayerRngs (nav : RunNavigationState) (pid : PlayerId) (rngs : PlayerRunRngs) :
    RunNavigationState :=
  let entry := (pid, rngs)
  match nav.playerRngs.findIdx? (·.1 == pid) with
  | none => { nav with playerRngs := nav.playerRngs ++ [entry] }
  | some index => { nav with playerRngs := nav.playerRngs.set index entry }

def advanceActWithDread (nav : RunNavigationState) (newMap : ActMap)
    (cfg : DreadActConfig) (nextCardId : Nat) : RunNavigationState × Nat :=
  let (rs', nextId') := dreadAfterActEntered nav.runState cfg nextCardId
  ({ nav with
     runState := rs'
   , actMap := newMap
   , currentCoord := newMap.startPoint
   , visited := [newMap.startPoint]
   , unknownOdds := nav.unknownOdds.resetToBase }, nextId')

/-- `Hook.ModifyUnknownMapPointRoomTypes`: relics and permanent deck listeners.
    The roll precedes `BeforeRoomEntered` (`Dowsing.cs:69–83`). -/
def effectiveUnknownRoomBlacklist (runRelics : RunRelicRegistry) (players : List Player)
    (base : List RoomType := []) : List RoomType :=
  players.foldl (fun acc p =>
    if !p.isActiveForHooks then acc
    else
      let blocked := p.relics.foldl (fun inner r =>
        if r.isMelted then inner else inner ++ (runRelics r.modelId).unknownRoomBlacklist) acc
      p.deck.foldl (fun inner c =>
        match c.unknownPointQuest with
        | some q =>
            if c.internalData.getNatD InternalKey.questRoomsEntered + 1 >= q.visits then
              inner ++ q.finalBlacklist
            else inner
        | none => inner) blocked) base

/-- `LanternKey.cs:21–28`: true if an active player holds a permanent-deck `ForcedEventQuest`
    targeting `actIndex`. -/
def hasForcedEventQuestForAct (players : List Player) (actIndex : Nat) : Bool :=
  players.any fun p => p.isActiveForHooks && p.deck.any fun c =>
    c.forcedEventQuest.any (·.actIndex == actIndex)

/-- The map modifier replaces even an event exclusion from the base roll.
    A sample is still consumed by the caller (UnknownMapPointOdds.cs). -/
def RunNavigationState.unknownExclusions (nav : RunNavigationState) (reg : RunRelicRegistry)
    (base : List RoomType := []) : List RoomType :=
  if nav.eventOnlyAct == some nav.runState.currentActIndex ||
      hasForcedEventQuestForAct nav.runState.players nav.runState.currentActIndex then
    [.monster, .elite, .treasure, .shop]
  else effectiveUnknownRoomBlacklist reg nav.runState.players base

/-- Roll next unknown map point room type respecting active `ModifyUnknownMapPointRoomTypes` hooks. -/
def rollUnknownMapPointWithRelics (runRelics : RunRelicRegistry) (players : List Player)
    (odds : UnknownMapPointOdds) (base : List RoomType) (sample : Dec) :
    RoomType × UnknownMapPointOdds :=
  odds.rollFromSample (effectiveUnknownRoomBlacklist runRelics players base) sample

def hasUnknownPointQuest (players : List Player) : Bool :=
  players.any fun p => p.isActiveForHooks && p.deck.any (·.unknownPointQuest.isSome)

private def isNoncombatRoom (room : RoomType) : Bool :=
  room == .treasure || room == .shop || room == .restSite || room == .event

private def applyRoomEnteredEffect (room : RoomType) (mapPointType : MapPointType) (isSubroom : Bool)
    (deck : List CardInstance) (currentHp maxHp : Nat) (r : RelicInstance) :
    RunRoomEnteredEffect → RelicInstance × Nat
  | .incrementInternalNatOnRoom target key =>
      if room == target then
        let visits := r.internalData.getNatD key 0 + 1
        ({ r with internalData := r.internalData.setNatNonZero key visits }, currentHp)
      else (r, currentHp)
  | .resetCounterOnNonCombat =>
      if isNoncombatRoom room && r.counter != 0 then ({ r with counter := 0 }, currentHp)
      else (r, currentHp)
  | .setInternalBoolOnRoom target key val =>
      if room == target then
        ({ r with internalData := r.internalData.setBool key val }, currentHp)
      else (r, currentHp)
  | .healOnRoom target amount =>
      if room == target && currentHp > 0 then
        (r, min maxHp (currentHp + amount))
      else (r, currentHp)
  | .healPerDeckCardsOnRoom target perCards healPerBatch =>
      if room == target && currentHp > 0 && perCards > 0 then
        let amount := (deck.length / perCards) * healPerBatch
        (r, min maxHp (currentHp + amount))
      else (r, currentHp)
  | .healOnUnknownMapPoint amount =>
      if mapPointType == .unknown && !isSubroom && currentHp > 0 then
        (r, min maxHp (currentHp + amount))
      else (r, currentHp)
  | .gainGoldUntilPurchase _ => (r, currentHp)

/-- Apply persistent room-entered callbacks for noncombat rooms and return updated `(player, hp)`. -/
def afterRunRoomEnteredWithHp (runRelics : RunRelicRegistry) (room : RoomType)
    (mapPointType : MapPointType) (isSubroom : Bool) (player : Player)
    (currentHp maxHp : Nat) : Player × Nat :=
  if !player.isActiveForHooks then (player, currentHp)
  else
    let (relicsRev, hpFinal) := player.relics.foldl (fun (acc, hp) r =>
      if r.isMelted then (r :: acc, hp)
      else
        let effs := (runRelics r.modelId).roomEntered
        let (r', hp') := effs.foldl (fun (curR, curHp) eff =>
          applyRoomEnteredEffect room mapPointType isSubroom player.deck curHp maxHp curR eff) (r, hp)
        (r' :: acc, hp')) ([], currentHp)
    ({ player with relics := relicsRev.reverse }, hpFinal)

/-- Apply persistent room-entered metadata callbacks (without HP changes). `beginCombat` dispatches
    combat-room callbacks after combat setup; resuming a room is not another entry. -/
def afterRunRoomEntered (runRelics : RunRelicRegistry) (room : RoomType) (player : Player) : Player :=
  (afterRunRoomEnteredWithHp runRelics room .unassigned false player 0 0).1

private def spendFreeTravel (beh : RunRelicBehavior) (r : RelicInstance) : RelicInstance :=
  match beh.freeTravelMaxUses with
  | some maxUses =>
    if r.counter >= Int.ofNat maxUses then r else
    let counter := r.counter + 1
    -- WingedBoots.TimesUsed immediately updates IsUsedUp, before the next map choice.
    let data := if counter == Int.ofNat maxUses then r.internalData.setBool InternalKey.relicUsedUp true else r.internalData
    { r with counter, internalData := data }
  | none => r

/-- Room-entry effects including conditional gold gain (`MawBank`) and free-travel charges (`WingedBoots`). -/
def afterRunRoomEnteredFull (runRelics : RunRelicRegistry) (room : RoomType)
    (mapPointType : MapPointType) (isSubroom usedFreeTravel : Bool) (player : Player)
    (gold currentHp maxHp : Nat) : Player × Nat × Nat × Nat :=
  if !player.isActiveForHooks then (player, gold, currentHp, maxHp)
  else
    let (relicsRev, gFinal, hpFinal, maxFinal) := player.relics.foldl (fun (acc, g, hp, mhp) r =>
      if r.isMelted then (r :: acc, g, hp, mhp)
      else
        let beh := runRelics r.modelId
        let (r', g', hp', mhp') := beh.roomEntered.foldl (fun (curR, curG, curHp, curMax) eff =>
          match eff with
          | .gainGoldUntilPurchase amount =>
              if !isSubroom && !curR.internalData.getBoolD InternalKey.mawBankBought then
                let (gained, nextHp, nextMax) := applyRunGoldGain runRelics player amount curHp curMax
                (curR, curG + gained, nextHp, nextMax)
              else (curR, curG, curHp, curMax)
          | _ =>
              let (nextR, nextHp) := applyRoomEnteredEffect room mapPointType isSubroom player.deck curHp curMax curR eff
              (nextR, curG, nextHp, curMax)) (r, g, hp, mhp)
        let r'' := if usedFreeTravel && !isSubroom then spendFreeTravel beh r' else r'
        (r'' :: acc, g', hp', mhp')) ([], gold, currentHp, maxHp)
    ({ player with relics := relicsRev.reverse }, gFinal, hpFinal, maxFinal)

def enterMapPointWithHp (runRelics : RunRelicRegistry) (nav : RunNavigationState)
    (dest : MapCoord) (room : RoomType) (pointType : MapPointType) (currentHp maxHp : Nat) :
    RunNavigationState × Nat × Bool :=
  if nav.actMap.hasEdge nav.currentCoord dest then
    let (playersRev, hpFinal) := nav.runState.players.foldl (fun (acc, hp) p =>
      let (p', hp') := afterRunRoomEnteredWithHp runRelics room pointType false p hp maxHp
      (p' :: acc, hp')) ([], currentHp)
    let rs' := { nav.runState with
      currentRoom := room
      players := playersRev.reverse
      totalFloors := nav.runState.totalFloors + 1 }
    ({ nav with
       runState := rs'
     , currentCoord := dest
     , visited := nav.visited ++ [dest] }, hpFinal, true)
  else
    (nav, currentHp, false)

def enterMapPoint (runRelics : RunRelicRegistry) (nav : RunNavigationState)
    (dest : MapCoord) (room : RoomType) : RunNavigationState × Bool :=
  if nav.actMap.hasEdge nav.currentCoord dest then
    let rs' := { nav.runState with
      currentRoom := room
      players := nav.runState.players.map (afterRunRoomEntered runRelics room)
      totalFloors := nav.runState.totalFloors + 1 }
    ({ nav with
       runState := rs'
     , currentCoord := dest
     , visited := nav.visited ++ [dest] }, true)
  else
    (nav, false)

/-- NMapScreen.cs:915–953 and MapTravel.cs:14–21. Before the first visit
    only the ancient is selectable. Both bosses lie outside the grid. -/
def RunNavigationState.travelable (nav : RunNavigationState) (reg : RunRelicRegistry) :
    Except String (List MapCoord) := do
  let m := nav.actMap
  let some point := m.getPoint nav.currentCoord | throw "map cursor is missing"
  if nav.visited.isEmpty then
    unless point.coord == m.startPoint do throw "unvisited map cursor is not at start"
    return [m.startPoint]
  unless nav.visited.getLast? == some nav.currentCoord do throw "map cursor disagrees with history"
  if point.coord.row + 1 < m.mapLength &&
      (nav.rules.freeTravel || shouldAllowFreeTravel reg nav.runState.players) then
    return ((m.points.filter (·.coord.row == point.coord.row + 1)).map (·.coord)).mergeSort
      (fun a b => a.col ≤ b.col)
  for dest in point.children do
    unless dest.row == point.coord.row + 1 && (m.getPoint dest).isSome do
      throw "invalid map edge"
  return point.children

/-- Preview a route without entering rooms. Account for free travel on the
    preview copy only, so later choices respect the remaining uses. -/
def RunNavigationState.previewStep (nav : RunNavigationState) (reg : RunRelicRegistry)
    (dest : MapCoord) : Except String RunNavigationState := do
  let choices ← nav.travelable reg
  unless choices.contains dest do throw s!"illegal map step to {dest.col},{dest.row}"
  let fly := !nav.visited.isEmpty && !nav.actMap.hasEdge nav.currentCoord dest
  let players := if fly then nav.runState.players.map fun p =>
      if !p.isActiveForHooks then p else
        { p with relics := p.relics.map fun r =>
            if r.isMelted then r else spendFreeTravel (reg r.modelId) r }
    else nav.runState.players
  return { nav with currentCoord := dest, visited := nav.visited ++ [dest], runState.players := players }

/-- A route contains the interior rows. Its starting point and boss lie on the
    same column as the grid (GoldenPathActMap.cs:39–72). -/
def linearActMap (route : List MapPointType) : ActMap :=
  let last := route.length + 1
  let points := (MapPointType.ancient :: route).zipIdx.map fun (kind,i) =>
    MapPoint.mk ⟨3,i⟩ kind [⟨3,i+1⟩]
  { mapLength := last, bossPoint := ⟨3,last⟩, points := points ++ [⟨⟨3,last⟩,.boss,[]⟩] }

/-- ActMap.GetAllMapPoints enumerates columns before rows. Reuse saved marks
    when all still refer to combat rooms on the reconstructed map. -/
def markCombatRooms (nav : RunNavigationState) (pid : PlayerId) (mid : ModelId) (count : Nat) :
    Except String RunNavigationState := do
  let some slot := nav.runState.players.findIdx? (·.playerId == pid) | throw "missing map owner"
  let combat := fun (p : MapPoint) => p.pointType == .monster || p.pointType == .elite
  let attach := fun (coords : List MapCoord) =>
    coords.foldl (fun m c => m.addQuest c mid) nav.actMap
  let act := nav.runState.currentActIndex
  let marks := nav.markedCombats
  let owned := fun (m : CombatRoomMarks) => m.owner == pid && m.relic == mid
  if let some saved := marks.find? owned then
    if saved.actIndex == act && saved.coords.all (fun c => (nav.actMap.getPoint c).any combat) then
      return { nav with actMap := attach saved.coords }
  let eligible := (nav.actMap.points.filter combat).mergeSort fun a b =>
    a.coord.col < b.coord.col || (a.coord.col == b.coord.col && a.coord.row ≤ b.coord.row)
  let others := marks.filter (fun m => !owned m)
  let pool := eligible.filterMap fun p =>
    if others.any (fun m => m.actIndex == act && m.relic == mid && m.coords.contains p.coord) then none
    else some p.coord
  let rng := Rng.ofSeed (nav.runState.rngSet.seed + slot.toUInt64 + xxh64String mid.entry)
  let selected := (Rng.unstableShuffle pool rng).1.take count
  return { nav with markedCombats := others ++ [⟨pid, mid, act, selected⟩], actMap := attach selected }

/-- `SpoilsMap.cs:63–98` (`ModifyGeneratedMapLate` + `AfterMapGenerated`): locate the first
    treasure node on `actMap`, store its coordinate on matching `spoilsMapQuest` deck cards,
    and attach the quest marker to that map point. -/
def attachSpoilsMapToActMap (players : List Player) (actMap : ActMap) (actIndex : Nat) :
    List Player × ActMap :=
  match actMap.firstTreasureCoord? with
  | none => (players, actMap)
  | some coord =>
      let result := players.foldl (fun (accPlayers, m) p =>
        if !p.isActiveForHooks then (p :: accPlayers, m)
        else
          let (deck', m') := p.deck.foldl (fun (accDeck, mapCur) c =>
            match c.spoilsMapQuest with
            | some q =>
                if q.actIndex == actIndex then
                  let c' := { c with spoilsMapQuest := some { q with coord := some (coord.col, coord.row) } }
                  (c' :: accDeck, mapCur.addQuest coord c.modelId)
                else (c :: accDeck, mapCur)
            | none => (c :: accDeck, mapCur)) ([], m)
          ({ p with deck := deck'.reverse } :: accPlayers, m')) ([], actMap)
      (result.1.reverse, result.2)

end Sts2Model.Run
