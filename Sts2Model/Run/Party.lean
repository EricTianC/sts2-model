import Sts2Model.Run.Party.Choices

namespace Sts2Model.Run.PartyRun

open Core Model Combat Hook Mechanics

/-- MapSelectionSynchronizer.cs:89–147. Votes below are the complete ballot
    in slot order. Even a unanimous vote uses the dedicated RNG. -/
def resolveMapVote (run : PartyRun) (reg : RunRelicRegistry) (votes : List MapCoord) :
    Except String (MapCoord × PartyRun) := do
  unless run.allAt .map do throw "party is not ready to travel"
  unless votes.length == run.seats.length do throw "expected one map vote per seat"
  let choices ← run.nav.travelable reg
  unless votes.all choices.contains do throw "illegal map vote"
  let (some coord, rng) := run.mapSelection.nextItem votes | throw "empty map ballot"
  return (coord, { run with mapSelection := rng })

/-- Reconstruct each native float accumulator by repeated addition of the
    base odds. Multiplication rounds differently (UnknownMapPointOdds.cs:122–182). -/
private def accumulated (v : Dec) (pct : Nat) (base : Float32) : Float32 :=
  let increments := (v.mul (Dec.ofNat 100)).truncate.toNat / pct
  (List.range increments).foldl (fun x _ => x + base) 0

def rollUnknown (run : PartyRun) (reg : RunRelicRegistry) (point : MapPoint) :
    Except String (RoomType × PartyRun) := do
  if run.nav.rules.firstRun then
    if run.nav.counts.unknown < 2 then return (.event, run)
    if run.nav.counts.unknown == 2 then return (.monster, run)
  let allShops := !point.children.isEmpty && point.children.all fun c =>
    (run.nav.actMap.getPoint c).any (·.pointType == .shop)
  let base := if run.previousRoom == some .shop || allShops then [RoomType.shop] else []
  let blocked := run.nav.unknownExclusions reg base
  let allowed := fun t => !blocked.contains t
  let u := run.nav.unknownOdds
  let some initial := ([RoomType.event] ++ UnknownMapPointOdds.trackedTypes).find? allowed
    | throw "unknown map point has no eligible room"
  let (sample, rng) := run.nav.runState.rngSet.unknownMap.nextFloat32
  let mut chosen := initial
  let mut sum : Float32 := 0
  -- DeadlyEvents.cs:16–31 changes the elite base, but only the increment
  -- for treasure. Repeated Float32 additions keep the native rounding.
  let dangerous := run.nav.rules.deadlyEvents
  let treasure := if dangerous then
      (List.range (((u.treasureOdds.mul (Dec.ofNat 100)).truncate.toNat - 2) / 4)).foldl
        (fun (x : Float32) _ => x + 0.04) 0.02
    else accumulated u.treasureOdds 2 0.02
  for (kind, value) in [(RoomType.monster, accumulated u.monsterOdds 10 0.1),
      (.elite, if dangerous then accumulated u.eliteOdds 10 0.1 else -1),
      (.treasure, treasure), (.shop, accumulated u.shopOdds 3 0.03)] do
    if allowed kind && value ≥ 0 then
      sum := sum + value
      if sample ≤ sum then
        chosen := kind
        break
  let odds := UnknownMapPointOdds.trackedTypes.foldl (fun acc t =>
    if chosen == t then acc.setOdds t (u.getBaseOdds t)
    else if allowed t then
      let added := u.getBaseOdds t
      acc.setOdds t ((u.getOdds t).add (if dangerous && t == .treasure then added.add added else added))
    else acc) u
  return (chosen, { run with nav.unknownOdds := odds, nav.runState.rngSet.unknownMap := rng })

private def nextEvent (run : PartyRun) (env : EffectEnv) : Except String (String × ActRoomSet) := do
  let mut rooms := run.rooms
  for _ in [:rooms.events.length] do
    let some id := rooms.nextEvent? | throw "empty event queue"
    let some spec := env.eventSpec id | throw s!"unknown event: {id}"
    let mut allowed := !run.nav.runState.visitedEventIds.contains (ModelId.mkEvent id)
    for i in [:run.seats.length] do
      let s ← run.atSeat i
      let some bag := s.personalRelicBag | throw "missing personal relic bag"
      allowed := allowed && spec.isAllowed s.eventContext s.currentHp s.maxHp bag.hasAvailableRelics &&
        spec.isAllowedWithEnv env.unlockedClasses env.isRelicTradable s.eventContext
          s.currentHp s.maxHp bag.hasAvailableRelics
    if allowed then break
    rooms := rooms.markVisited .event
  let some id := rooms.nextEvent? | throw "empty event queue"
  let rs := run.nav.runState
  let ev := ActRoomSet.modifyNextEvent rs.players rs.currentActIndex (ModelId.mkEvent id)
  return (ev.entry, rooms)

/-- MerchantRoom.cs:47–65 publishes an inventory while AfterRoomEntered
    and automatic purchases are still pending. No snapshot rollback is needed. -/
inductive Arrival where
  | ready (run : PartyRun)
  | merchant (stocked : PartyRun) (pointType : MapPointType) (flight : Bool)

def Arrival.finish (arrival : Arrival) (env : EffectEnv) : Except String PartyRun := do
  match arrival with
  | .ready run =>
    let some seat := run.seats.head? | throw "empty party"
    let .event (.active id ..) := seat.progress.phase | return run
    let some spec := env.eventSpec id | throw s!"unknown event: {id}"
    if spec.combatLayout.isNone then return run
    let entered ← Expedition.prepareEventLayout env (← run.atSeat 0) spec
    return { run with eventEnemies := entered.eventEnemies, nav.runState.rngSet.niche := entered.nav.runState.rngSet.niche }
  | .merchant stocked pointType flight =>
    let mut cur := stocked
    for slot in [:stocked.seats.length] do
      let s ← cur.atSeat slot
      let entered ← (s.afterRoomEntry env.runRelic pointType flight).applyRoomCost env
      let ready ← if entered.nav.runState.isBlitz then pure entered else Expedition.openShop env entered
      cur ← cur.updateSeat slot ready
    return cur

/-- TreasureRoom.EnterInternal calls BeginRelicPicking after entry hooks and
    before the player clicks the chest. Do not draw again on open or on vote. -/
private def reserveTreasure (run : PartyRun) (env : EffectEnv) : Except String PartyRun := do
  let rs := run.nav.runState
  let mut bag := run.nav.grabBag
  let mut rng := rs.rngSet.treasureRoomRelics
  let mut relics := []
  let mut seats := run.seats
  -- TreasureRoomRelicSynchronizer.cs:128–148: Blitz adds one more roll
  -- per seat independently of the permission gate on the first pass.
  for pass in [:(if rs.isBlitz then 2 else 1)] do
    for (p, slot) in rs.players.zipIdx do
      let some seat := run.seats[slot]? | throw "missing treasure seat"
      let some personal := seat.progress.personalRelicBag | throw "missing personal relic bag"
      if pass == 0 && !shouldGenerateTreasure env.runRelic p then continue
      let some spec := seat.progress.nativeCharacterPools | throw "missing native treasure pool"
      if relics.isEmpty then bag := spec.pruneRelicBag rs.totalFloors bag
      let (sample, next) := rng.nextFloat32
      if pass == 0 && rs.players.length == 1 && run.nav.counts.treasure ≤ 1 then
        if let some forced := seat.progress.tutorial.treasure.head? then
          if personal.contains forced then
            seats := seats.set slot { seat with progress.personalRelicBag := some (personal.removeRelic forced) }
            bag := bag.removeRelic forced
            relics := forced :: relics
            rng := next
            continue
      let (remaining, drawn) := bag.pullFromFront (rarityOfRelicSample sample)
      let relic ← match drawn with
        | some id => do
          unless spec.sharedRelics.any (fun row => ModelId.mkRelic row.id == id) do
            throw s!"unknown shared treasure relic: {id}"
          pure id
        | none => pure fallbackRelic
      relics := relic :: relics
      bag := remaining
      rng := next
  return { run with seats, nav.grabBag := bag, nav.runState.rngSet.treasureRoomRelics := rng
                    treasureRelics := relics.reverse, extraTreasureRound := rs.isBlitz }

/-- RunManager.cs:952–1010,1045–1085,1298–1309. Draw the room once, then
    enter it for each owner from the same previous coordinate and floor. -/
def arrive (run : PartyRun) (env : EffectEnv) (coord : MapCoord)
    (ancient : Expedition → ActRoomSet → Except String Expedition) : Except String Arrival := do
  unless run.allAt .map && (← run.nav.travelable env.runRelic).contains coord do throw "illegal party move"
  let some pt := run.nav.actMap.getPoint coord | throw "missing room coordinate"
  let (room, start) ← match pt.pointType with
    | .unknown => run.rollUnknown env.runRelic pt
    | .ancient => pure (.event,run)
    | .shop => pure (.shop,run)
    | .monster => pure (.monster,run)
    | .elite => pure (.elite,run)
    | .treasure => pure (.treasure,run)
    | .boss => pure (.boss,run)
    | .restSite => pure (.restSite,run)
    | .unassigned => throw "unassigned map point"
  let counts := start.nav.counts
  let counts := if pt.pointType == .unknown then { counts with unknown := counts.unknown + 1 } else counts
  let counts := match room with
    | .monster => { counts with monsters := counts.monsters + 1 }
    | .elite => if pt.pointType == .elite then { counts with elites := counts.elites + 1 } else counts
    | .boss => { counts with bosses := counts.bosses + 1 }
    | .treasure => { counts with treasure := counts.treasure + 1 }
    | _ => counts
  let mut cur := { start with nav.counts := counts }
  let mut event := none
  let mut encounter := none
  if room == .event && pt.pointType != .ancient then
    let (id, rooms) ← cur.nextEvent env
    cur := { cur with rooms }
    event := some id
  if [.monster,.elite,.boss].contains room then
    let (some id, _) := cur.rooms.pullNextEncounter room | throw "missing encounter in act queue"
    encounter := some id
    if room == .boss && cur.nav.runState.isDread then
      cur := { cur with nav.runState.dominion := none }
  let mut merchant := none
  for slot in [:cur.seats.length] do
    let s ← cur.atSeat slot
    let before := { s with
      nav.currentCoord := run.nav.currentCoord, nav.visited := run.nav.visited
      nav.runState.totalFloors := run.nav.runState.totalFloors }
    if room == .shop then
      let (moved, kind, flight) ← Expedition.moveToPoint env before coord room
      merchant := some (kind, flight)
      let stocked ← if moved.nav.runState.isBlitz then Expedition.stockBlitz env moved else moved.stockCharacter env
      cur ← cur.updateSeat slot stocked
    else
      let entered ← if pt.pointType == .ancient then ancient before cur.rooms
        else before.step env (.enterPoint coord room)
      let result ← match event with
        | some id => entered.step env (.enterEvent id)
        | none => pure entered
      cur ← cur.updateSeat slot result
  let arrived := { cur with rooms := cur.rooms.markVisited room, encounter, eventEnemies := none, previousRoom := some room }
  if room == .treasure then return .ready (← reserveTreasure arrived env)
  match merchant with
  | none => return .ready arrived
  | some (kind, flight) => return .merchant arrived kind flight

/-- ActChangeSynchronizer joins the votes before entering the final event.
    BeginEvent is observable before the shared encounter is instantiated. -/
def beginFinalEvent (run : PartyRun) (env : EffectEnv) : Except String PartyRun := do
  unless run.allAt .nextAct && run.remainingActs.isEmpty do throw "party is not ready for the final event"
  let mut cur := run
  for i in [:run.seats.length] do
    cur ← cur.updateSeat i (← (← cur.atSeat i).step env .enterFinalEvent)
  return cur

/-- RunManager.WinRun reports the outcome before killing presentation actors.
    The encounter has already been generated; confirmation never re-rolls it. -/
def confirmVictory (run : PartyRun) (env : EffectEnv) : Except String PartyRun := do
  unless run.allAt .finalEvent do throw "party is not at the final event"
  let mut cur := run
  for i in [:run.seats.length] do
    cur ← cur.updateSeat i (← (← cur.atSeat i).step env .confirmVictory)
  return cur

end Sts2Model.Run.PartyRun
