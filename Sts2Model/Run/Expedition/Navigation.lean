import Sts2Model.Run.Expedition.State

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- Initialize new ordinary native run pools & relic grab bags before entering any resolved room.
    `UpFront` here stops after the relic bags, before native room generation. -/
def initializeNativeRunPools (s : Expedition) (spec : CharacterPoolSpec) : Except String Expedition := do
  s.checkStandardRun
  let p ← s.singlePlayer
  let rs := s.nav.runState
  unless s.phase == .map && s.nav.visited.isEmpty && rs.totalFloors == 0 && rs.currentActIndex == 0 &&
      rs.ascensionLevel == 0 && s.actCount == 3 && p.characterId == spec.characterId do
    throw s!"native {spec.label} startup requires a new standard solo A0 {spec.label} run"
  unless s.nativeCharacterPools.isNone && s.personalRelicBag.isNone && s.standardRewardPools.isNone &&
      s.nav.grabBag == {} && rs.rngSet == RunRngSet.fromNativeSeed rs.runSeed do
    throw s!"native {spec.label} startup cannot replace existing pools or random state"
  let streams := PlayerRunRngs.ofSeeded (PlayerRngSet.fromNativeSeed rs.runSeed)
  let prior := s.nav.rngsFor p.playerId
  unless prior == {} || prior == streams do throw s!"native {spec.label} startup cannot replace advanced player streams"
  let ids := fun rows : List NativeRelicRow => rows.map fun r => (r.rarity, ModelId.mkRelic r.id)
  let (sharedBag, upfront) ← RelicGrabBag.fromOrderedStartupPool (ids spec.sharedRelics) rs.rngSet.upfront
  let personal := (ids (spec.sharedRelics ++ spec.classRelics)).filter (fun (rarity, _) => RelicGrabBag.isPersonalRarity rarity)
  let (personalBag, upfront) ← RelicGrabBag.fromOrderedStartupPool personal upfront
  let nav := s.nav.setPlayerRngs p.playerId streams
  pure { s with
    nav := { nav with grabBag := sharedBag, runState.rngSet.upfront := upfront }
    personalRelicBag := some personalBag
    standardRewardPools := some spec.combatRewardPools
    nativeCharacterPools := some spec }

protected def roomMatches (point : MapPointType) (room : RoomType) : Bool :=
  match point with
  | .unknown => room == .event || room == .monster || room == .elite || room == .shop || room == .treasure
  | .unassigned => room == .event || room == .map
  | .ancient => room == .event
  | .monster => room == .monster
  | .elite => room == .elite
  | .boss => room == .boss
  | .shop => room == .shop
  | .restSite => room == .restSite
  | .treasure => room == .treasure

protected def resolved (s : Expedition) : Expedition :=
  let lastBoss := s.nav.actMap.secondBossPoint.getD s.nav.actMap.bossPoint
  let doneAct := s.nav.runState.currentRoom == .boss && s.nav.currentCoord == lastBoss
  { s.setRoom .map with
    phase := if doneAct then .nextAct else .map
    parentRooms := [], encounter := none, escapeGoldRule := none, rewards := [], extraRewards := []
    extraRewardSpecs := [], resumeParent := false
    resumeEvent := none, openedTreasureChest := false
    merchantStock := none, usedRestSite := false, usedRestOptions := [] }

protected def resumeParentRoom (s : Expedition) (room : RoomType) (rest : List RoomType) : Expedition :=
  { s.setRoom room with
    phase := .room, parentRooms := rest, encounter := none
    rewards := [], extraRewards := [], extraRewardSpecs := [], resumeParent := false }

protected def preparePoint (env : EffectEnv) (s : Expedition) (kind : MapPointType) (room : RoomType) :
    Except String (Option (DeckAcquisition × List RunHistoryEntryEx × List (Nat × Nat × PlayerId × ModelId))) := do
  if kind != .unknown then return none
  let players := s.nav.runState.players
  if (s.nav.unknownExclusions env.runRelic).contains room then
    throw "room excluded at unknown map point"
  unless hasUnknownPointQuest players do return none
  return some (← beforeUnknownMapPointEntered env.runRelic env.upgradeSpec env.cardFactory
    s.nav s.currentHp s.maxHp s.nextInstanceId)

/-- Resolve the edge and before-entry quest effects, without firing AfterRoomEntered.
    MerchantRoom.EnterInternal publishes its stock between these two phases. -/
def moveToPoint (env : EffectEnv) (s : Expedition) (coord : MapCoord) (room : RoomType) :
    Except String (Expedition × MapPointType × Bool) := do
  let some point := s.nav.actMap.getPoint coord | throw "map point does not exist"
  unless Expedition.roomMatches point.pointType room do throw "resolved room does not match map point type"
  let s := match ← Expedition.preparePoint env s point.pointType room with
    | none => s
    | some (acc, history, completed) =>
        { s.commitDeck acc with nav.relicCardHistory := history, nav.completedQuests := completed }
  let start := s.nav.visited.isEmpty
  let flight := !start && !s.nav.actMap.hasEdge s.nav.currentCoord coord
  if start then
    unless coord == s.nav.actMap.startPoint do throw "first point must be the act start"
  else
    if s.nav.visited.contains coord then throw "map point already visited"
    if flight && !((s.nav.rules.freeTravel || shouldAllowFreeTravel env.runRelic s.nav.runState.players) &&
        coord.row == s.nav.currentCoord.row + 1) then throw "map edge does not exist"
  let moved := { s.setRoom room with
    phase := .room, nav.currentCoord := coord, nav.visited := s.nav.visited ++ [coord]
    nav.runState.totalFloors := s.nav.runState.totalFloors + 1 }
  return (moved, point.pointType, flight)

def afterRoomEntry (s : Expedition) (reg : RunRelicRegistry) (pointType : MapPointType) (flight : Bool) :
    Expedition :=
  let rs := s.nav.runState
  let (playersRev, gold, hp, maxHp) := rs.players.foldl (fun (acc, g, hp, mhp) p =>
    let (p', g', hp', mhp') := afterRunRoomEnteredFull reg rs.currentRoom pointType false flight p g hp mhp
    (p' :: acc, g', hp', mhp')) ([], rs.gold, s.currentHp, s.maxHp)
  { s with currentHp := hp, maxHp, nav.runState.gold := gold, nav.runState.players := playersRev.reverse }

/-- Terminal.cs:14–28 applies once to the base room, after relic entry hooks.
    Any HP exceeding the new cap passes through the usual non-card damage hooks. -/
def applyRoomCost (s : Expedition) (env : EffectEnv) : Except String Expedition := do
  if !s.nav.rules.terminal || s.maxHp ≤ 1 then return s
  let p ← s.singlePlayer
  return s.commitDeck (← loseRunMaxHp (some env.behaviorReg) s.nav.runState (s.deckState p) 1)

theorem applyRoomCost_floors (s next : Expedition) (env : EffectEnv)
    (ok : s.applyRoomCost env = .ok next) :
    next.nav.runState.totalFloors = s.nav.runState.totalFloors := by
  unfold applyRoomCost at ok
  split at ok
  · cases ok; rfl
  · cases hp : s.singlePlayer with
    | error msg => simp [hp, bind, Except.bind] at ok
    | ok p =>
      cases loss : loseRunMaxHp (some env.behaviorReg) s.nav.runState (s.deckState p) 1 <;>
        simp [hp, loss, bind, Except.bind, pure, Except.pure] at ok
      subst next
      rfl

protected def enterPoint (env : EffectEnv) (s : Expedition) (coord : MapCoord)
    (room : RoomType) : Except String Expedition := do
  let (moved, pointType, flight) ← moveToPoint env s coord room
  (moved.afterRoomEntry env.runRelic pointType flight).applyRoomCost env

def enterAncient (s : Expedition) (spec : AncientSpec) (offers : List ModelId)
    (env : EffectEnv := {})
    (rewardCharacter : Option ModelId := none) :
    Except String Expedition := do
  unless s.phase == .map do throw "action is not allowed in the current expedition phase"
  let start := s.nav.actMap.startPoint
  unless s.nav.runState.currentActIndex == spec.actIndex && s.nav.visited.isEmpty &&
      (s.nav.actMap.getPoint start).any (·.pointType == .ancient) do
    throw "ancient must be entered at the start of its act"
  s.checkStandardRun true
  let entered ← Expedition.enterPoint env s start .event
  let p ← entered.singlePlayer
  unless spec.validOffers p offers do throw "invalid resolved ancient offers"
  -- Darv.cs:157–165, DustyTome.cs:SetupForPlayer: the roll belongs to display,
  -- even with one eligible card, and even if another relic is eventually taken.
  let mut nav := entered.nav
  let mut payload := rewardCharacter
  for mid in offers do
    if let .upgradedClassCard targets := (env.runRelic mid).pickup then
      let streams := nav.rngsFor p.playerId
      let some rng := streams.rewards | throw "missing player Rewards RNG"
      let ids := targets.filterMap fun (id, entry) =>
        if ModelId.mkCharacter id == p.characterId then some (ModelId.mkCard entry) else none
      let (some card, next) := rng.nextItem ids | throw "missing ancient card for character"
      payload := some card
      nav := nav.setPlayerRngs p.playerId { streams with rewards := some next }
  pure { entered with
    nav := { nav with runState.currentActAncient := some (ModelId.mkEvent spec.id) }
    currentHp := spec.entryHp s.nav.runState.config entered.currentHp entered.maxHp
    phase := .ancient (.choosing spec.id offers spec.supportedPickups payload) }

protected def enterNextAct (s : Expedition) (map : ActMap) : Except String Expedition := do
  let next := s.nav.runState.currentActIndex + 1
  unless next < s.actCount do throw "last act is complete; enter the final event"
  let (players', map') := attachSpoilsMapToActMap s.nav.runState.players map next
  pure { s with
    phase := .map, nav.actMap := map', nav.currentCoord := map'.startPoint
    nav.visited := [], nav.markedCombats := [], nav.unknownOdds := s.nav.unknownOdds.resetToBase
    nav.runState.currentActIndex := next, nav.runState.players := players' }

protected def enterFinalEvent (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  unless s.nav.runState.currentActIndex + 1 == s.actCount do throw "not the last act"
  let entered ← ((s.setRoom .event).afterRoomEntry env.runRelic .unassigned false).applyRoomCost env
  pure { entered with phase := .finalEvent }

end Expedition
end Sts2Model.Run
