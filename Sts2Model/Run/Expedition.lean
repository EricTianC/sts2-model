import Sts2Model.Run.Expedition.Events
import Sts2Model.Run.Expedition.Claims
import Sts2Model.Run.Expedition.BlitzMerchant
import Sts2Model.Run.Expedition.StartingGrants

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- `OneOffSynchronizer.DoTreasureRoomRewards` (`OneOffSynchronizer.cs:79–123`) &
    `SpoilsMap.OnQuestComplete` (`SpoilsMap.cs:150–156`). -/
private def openTreasureChestRoom (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .treasure
  unless !s.openedTreasureChest do throw "treasure chest already opened"
  if !shouldGenerateTreasure env.runRelic p then
    return { s with openedTreasureChest := true }
  if s.nav.runState.isBlitz then
    return { s with openedTreasureChest := true }
  let streams := s.nav.rngsFor p.playerId
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let (rawGoldInt, nextRng) := rng.nextIntRange 42 53
  let rawGold := rawGoldInt.toNat
  let baseAmount :=
    if s.nav.runState.config.has .poverty then
      ((Dec.ofNat rawGold).mul (Dec.ofScaled 75 2)).truncate.toNat
    else rawGold
  let (gained, hp1, maxHp1) := applyRunGoldGain env.runRelic p baseAmount s.currentHp s.maxHp
  let mut nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some nextRng }
  nav := { nav with runState.gold := nav.runState.gold + gained }
  let mut hp := hp1
  let mut maxHp := maxHp1
  let mut owner := p
  if let some pt := nav.actMap.getPoint nav.currentCoord then
    let questsHere := nav.actMap.questsAt pt.coord
    let matching := owner.deck.filter fun (c : CardInstance) =>
      c.spoilsMapQuest.isSome && questsHere.contains c.modelId
    for card in matching do
      if let some q := card.spoilsMapQuest then
        let (extraGold, hp', maxHp') := applyRunGoldGain env.runRelic owner q.goldAmount hp maxHp
        hp := hp'
        maxHp := maxHp'
        -- The native marker holds a card instance per owner (SpoilsMap.cs:120–147).
        -- Our map deduplicates model IDs: keep one until the last owner opens.
        let shared := s.companions.any fun other => other.deck.any fun c =>
          c.modelId == card.modelId && c.spoilsMapQuest.any fun otherQuest =>
            otherQuest.actIndex == nav.runState.currentActIndex && otherQuest.coord == some (pt.coord.col, pt.coord.row)
        nav := { nav with
          runState.gold := nav.runState.gold + extraGold
          completedQuests := nav.completedQuests ++
            [(nav.runState.currentActIndex, nav.runState.totalFloors, owner.playerId, card.modelId)]
          actMap := if shared then nav.actMap else nav.actMap.removeQuest pt.coord card.modelId }
        owner := { owner with deck := owner.deck.filter (·.instanceId != card.instanceId) }
  return { s with
    nav := { nav with runState.players := [owner] }
    currentHp := hp, maxHp := maxHp
    openedTreasureChest := true }

/-- While an event awaits OfferCustom its continuation is stored, not yet
    finished (TheFutureOfPotions.cs:90–99,124–144). -/
def canDiscardPotion (s : Expedition) (env : EffectEnv) : Bool :=
  let free := fun id => !(env.eventSpec id).any (·.locksPotions)
  match s.phase with
  | .room => !Expedition.isCombatRoom s.nav.runState.currentRoom
  | .event (.active id ..) => free id
  | .rewards => s.activeCardReward.isNone && match s.resumeEvent with
    | some (.active id ..) | some (.settled id) => free id
    | _ => true
  | .map | .ancient _ | .event _ | .crystalSphere .. | .nextAct | .finalEvent => true
  | _ => false

/-- The sole transition entry point. An error carries no successor state. -/
def step (env : EffectEnv) (s : Expedition) (action : ExpeditionAction) : Except String Expedition := do
  match s.phase, action with
  | .terminal _, _ => throw "expedition already ended"
  | _, .abandon => pure { s with phase := .terminal .abandoned, battle := none, rewards := [] }
  | .map, .enterPoint coord room => s.enterPoint env coord room
  | .ancient (.grants (grant :: rest)), .chooseGrant => s.beginGrant env grant.2 rest
  | .ancient (.grid grant cards count rounds rest), .chooseRelicCards slots =>
      s.finishGrantGrid env grant cards count rounds rest slots
  | .ancient (.choosing _ offers supported payload), .chooseAncientRelic slot selected =>
      let some mid := offers[slot]? | throw "ancient relic slot out of range"
      unless supported.contains mid do throw s!"unsupported ancient relic effect: {mid.entry}"
      let p ← s.singlePlayer
      Expedition.applyRelicPickupWithCustomRewards env { s with phase := .ancient .settled } p.playerId mid selected payload
  | .ancient .settled, .leaveRoom => pure s.resolved
  | .event (.active ..), .chooseEventOption slot selected => s.chooseEventOptionStep env slot selected
  | .event (.settled _), .leaveRoom => pure s.resolved
  | .crystalSphere game eventId, .crystalSphereSetTool tool =>
      pure { s with phase := .crystalSphere { game with tool } eventId }
  | .crystalSphere game eventId, .crystalSphereClick x y =>
      unless game.isHidden x y do throw "crystal sphere cell already cleared"
      Expedition.clickCrystalSphere env s game eventId x y
  | .relicCardChoice cards extra resume, .chooseRelicCard slot =>
      Expedition.settlePickupChoice env { s with phase := resume } cards extra slot
  | .relicBundleChoice bundles resume, .chooseRelicBundle slot =>
      let some bundle := bundles[slot]? | throw "relic bundle slot out of range"
      Expedition.addBundleCards env { s with phase := resume } bundle
  | .relicCardGrid cards resume, .chooseRelicCards slots =>
      Expedition.pickGrid env { s with phase := resume } cards slots
  | .eventCardGrid cards pickCount resume, .chooseRelicCards slots =>
      unless slots.length == min pickCount cards.length do throw "invalid event card grid selection count"
      Expedition.pickGrid env { s with phase := resume } cards slots
  | .room, .enterSubroom room =>
      unless s.nav.runState.currentRoom == .event && Expedition.isCombatRoom room do throw "invalid combat subroom"
      pure { s.setRoom room with parentRooms := s.nav.runState.currentRoom :: s.parentRooms }
  | .room, .obtainRelic modelId selected =>
      if Expedition.isCombatRoom s.nav.runState.currentRoom then throw "cannot obtain a room relic in combat"
      let p ← s.singlePlayer
      if s.nav.runState.currentRoom == .treasure && !shouldGenerateTreasure env.runRelic p then
        throw "treasure suppressed by run relic"
      Expedition.applyRelicPickupWithCustomRewards env s p.playerId modelId selected
  | .room, .stockMerchant cards => s.stockCards env cards
  | .room, .stockNativeMerchant pools =>
      if let some spec := s.nativeCharacterPools then
        throw s!"native {spec.label} shop requires its original candidate pools"
      Expedition.openShop env (← s.stockNative env pools)
  | .room, .stockCharacterMerchant => Expedition.openShop env (← s.stockCharacter env)
  | .room, .buyMerchantCard slot => s.purchaseCard env slot false
  | .room, .buyMerchantPotion slot => s.purchasePotion env slot false
  | .room, .buyMerchantRelic slot selected => s.purchaseRelic env slot false selected
  | .merchantRelicSelection expected, .buyMerchantRelic slot selected =>
      unless slot == expected do throw "wrong automatic relic slot"
      let next ← Expedition.purchaseRelic env { s with phase := .room } slot true selected
      Expedition.continueShop env next (slot + 1)
  | .merchantRemoval, .removeMerchantCard cid => Expedition.purchaseRemoval env { s with phase := .room } cid true
  | .room, .removeMerchantCard cid => s.purchaseRemoval env cid false
  | .room, .restHeal => s.restHeal env
  | .room, .restSmith cid => s.restSmith env (some cid)
  | .room, .cancelSmith => s.restSmith env none
  | .room, .restLift => s.restRelic env .lift liftRestSiteRelic
  | .room, .restDig selected => s.restDig env selected
  | .room, .restCook cids => s.restCook env cids
  | .room, .restClone => s.restClone env
  | .room, .restKindle => s.restRelic env .kindle kindleRestSiteRelic
  | .room, .restEvolve => s.restEvolve env
  | .room, .restRestore => s.restRelic env .restore restoreRestSiteRelic
  | .room, .restHatch => s.restHatch env
  | .room, .openTreasureChest => openTreasureChestRoom env s
  | .room, .enterEvent eventId => s.enterEventRoom env eventId
  | .room, .buyBlitz slot kind cards => Expedition.purchaseBlitz env s slot kind cards
  | .room, .leaveRoom =>
      if s.blitzShop.isSome then return (← s.leaveBlitz).resolved
      if s.nav.runState.currentRoom == .shop && s.merchantStock.isNone &&
          s.nav.runState.players.any (Expedition.autoShop env) then throw "automatic shop requires inventory"
      if Expedition.isCombatRoom s.nav.runState.currentRoom then throw "combat room is not settled"
      else pure s.resolved
  | .room, .startEncounter e => do
      Expedition.settleResumedEventCombat env (← s.startEncounter env e)
  | .room, .restoreRewards rewards resume =>
      unless Expedition.isCombatRoom s.nav.runState.currentRoom && (!resume || !s.parentRooms.isEmpty) do
        throw "invalid restored combat reward boundary"
      pure { s with phase := .rewards, rewards := rewards, resumeParent := resume }
  | .combat, .combatInput input => do
      Expedition.settleResumedEventCombat env (← s.combatInput env input)
  | .rewards, .claimGold i j => s.claimGold env i j
  | .rewards, .rerollCardReward i => s.rerollCardReward env i
  | .rewards, .chooseCard i k j => s.claimCard env i k j
  | .rewards, .sacrificeCardReward i j selected => s.sacrificeCardReward env i j selected
  | .rewards, .claimPotion i j => s.claimPotion env i j false
  | .rewards, .selectPotion i j => s.claimPotion env i j true
  | .rewards, .claimRelic i j selected => s.claimRelic env i j selected
  | .rewards, .claimCardRemoval i cid j => Expedition.claimRemoval s i cid j
  | _, .discardPotion slot =>
      unless s.canDiscardPotion env do throw "potions cannot be discarded now"
      let p ← s.singlePlayer
      s.checkStandardRun s.partyControlled
      let some (some _) := p.potions[slot]? | throw "empty potion slot"
      pure { s with nav.runState.players := [{ p with potions := p.potions.set slot none }] }
  | .rewards, .skipReward i =>
      if s.requiredRewardCurse.isSome then throw "these rewards must all be claimed"
      let r ← s.rewardAt i
      if r.status == .pending then pure (s.settle i r .skipped) else throw "reward already resolved"
  | .rewards, .leaveRewards => do
      let next ← s.leaveRewards env
      if next.phase == .room && (next.blitzShop.bind (·.pending)).isSome then Expedition.resumeBlitz env next
      else pure next
  | .nextAct, .enterNextAct map => s.enterNextAct map
  | .nextAct, .enterFinalEvent => s.enterFinalEvent env
  | .finalEvent, .confirmVictory => pure { s with phase := .terminal .victory }
  | _, _ => throw "action is not allowed in the current expedition phase"

/-- Pull the next allowed event from an `ActRoomSet` (applying `Hook.ModifyNextEvent`), enter it in
    `Expedition`, and advance the room set's event counter (`ActModel.cs:463–469`, `RoomSet.cs:98–125`). -/
def enterNextActEvent (env : EffectEnv) (s : Expedition) (rooms : ActRoomSet) :
    Except String (Expedition × ActRoomSet) := do
  let hasRelics := (s.personalRelicBag.getD s.nav.grabBag).hasAvailableRelics
  let (some evId, rooms1, _) := rooms.pullNextEvent s.nav.runState s.currentHp s.maxHp env.eventSpec hasRelics
    | throw "act room set has no events"
  let entered ← s.step env (.enterEvent evId.entry)
  pure (entered, rooms1.markVisited .event)

/-- A final-act boss cannot open combat with invented normal drops, even at the first
    boss point of a double-boss act. Explicit extra rewards are separate. -/
theorem lastAct_defaultBossRewards_rejected (env : EffectEnv) (s : Expedition) (e : ExpeditionEncounter)
    (phase : s.phase = .room) (room : s.nav.runState.currentRoom = .boss)
    (parent : !e.resumeParent || !s.parentRooms.isEmpty)
    (lastAct : s.nav.runState.currentActIndex + 1 = s.actCount)
    (defaults : e.defaultBossRewards.isEmpty = false) :
    s.step env (.startEncounter e) = .error "default boss rewards require a boss before the last act" := by
  simp [step, phase, Expedition.startEncounter, Expedition.isCombatRoom, room, parent, lastAct, defaults] <;> rfl

/-- A fresh ancient visit must resolve a relic before reopening map travel. -/
theorem pendingAncient_cannot_leave (env : EffectEnv) (s : Expedition)
    (ancientId : String) (offers supported : List ModelId) (payload : Option ModelId)
    (pending : s.phase = .ancient (.choosing ancientId offers supported payload)) :
    s.step env .leaveRoom = .error "action is not allowed in the current expedition phase" := by
  simp only [step, pending] <;> rfl

/-- The Architect records victory before native end-screen teardown kills the presentation actors. -/
theorem architect_proceed_records_victory (env : EffectEnv) (s : Expedition) (ready : s.phase = .finalEvent) :
    s.step env .confirmVictory = .ok { s with phase := .terminal .victory } := by
  simp only [step, ready] <;> rfl

/-- An invalid destination cannot return a successor, including a dangling child edge. -/
theorem missing_point_rejected (env : EffectEnv) (s : Expedition) (dest : MapCoord) (room : RoomType)
    (phase : s.phase = .map) (missing : s.nav.actMap.getPoint dest = none) :
    s.step env (.enterPoint dest room) = .error "map point does not exist" := by
  simp [step, phase, Expedition.enterPoint, moveToPoint, missing]
  rfl

/-- Entering a legal edge counts exactly one new floor, never the coordinate's row. -/
theorem legal_move_adds_one (env : EffectEnv) (s next : Expedition) (dest : MapCoord) (room : RoomType)
    (point : MapPoint) (phase : s.phase = .map) (found : s.nav.actMap.getPoint dest = some point)
    (compatible : Expedition.roomMatches point.pointType room = true) (started : s.nav.visited.isEmpty = false)
    (fresh : dest ∉ s.nav.visited) (edge : s.nav.actMap.hasEdge s.nav.currentCoord dest = true)
    (moved : s.step env (.enterPoint dest room) = .ok next) :
    next.nav.runState.totalFloors = s.nav.runState.totalFloors + 1 := by
  cases prepared : Expedition.preparePoint env s point.pointType room with
  | error msg =>
    simp [step, phase, Expedition.enterPoint, moveToPoint, found, compatible, prepared] at moved
    cases moved
  | ok result =>
    cases result <;>
      simp [step, phase, Expedition.enterPoint, moveToPoint, found, compatible, prepared, started, fresh, commitDeck, edge,
        bind, Except.bind, pure, Except.pure] at moved <;>
      exact applyRoomCost_floors _ _ _ moved

/-- Already consumed or skipped offers cannot award gold, even via an alternate index. -/
theorem resolved_gold_rejected (env : EffectEnv) (s : Expedition) (r : ExpeditionReward) (i j : Nat)
    (phase : s.phase = .rewards) (found : s.rewards[i]? = some r)
    (resolved : r.status ≠ .pending) :
    s.step env (.claimGold i j) = .error "reward already resolved" := by
  simp [step, phase, Expedition.claimGold, Expedition.rewardAt, found, ExpeditionReward.select, resolved]
  rfl

/-- Already consumed or skipped offers cannot award a card. -/
theorem resolved_card_rejected (env : EffectEnv) (s : Expedition) (r : ExpeditionReward) (i j k : Nat)
    (phase : s.phase = .rewards) (found : s.rewards[i]? = some r)
    (resolved : r.status ≠ .pending) :
    s.step env (.chooseCard i k j) = .error "reward already resolved" := by
  simp [step, phase, Expedition.claimCard, Expedition.rewardAt, found, ExpeditionReward.select, resolved]
  rfl

/-- A consumed or skipped potion reward cannot procure a second potion. -/
theorem resolved_potion_rejected (env : EffectEnv) (s : Expedition) (r : ExpeditionReward) (i j : Nat)
    (phase : s.phase = .rewards) (found : s.rewards[i]? = some r)
    (resolved : r.status ≠ .pending) :
    s.step env (.claimPotion i j) = .error "reward already resolved" := by
  simp [step, phase, Expedition.claimPotion, Expedition.rewardAt, found, ExpeditionReward.select, resolved]
  rfl

/-- `LuminousChoir.cs:48`, `WoodCarvings.cs:44`: choosing a locked event option is rejected
    before running any effects or leaving the event. -/
theorem lockedEventOption_rejected (env : EffectEnv) (s : Expedition)
    (eventId page : String) (rng : Rng) (vars : InternalData) (slot : Nat)
    (selected : Option (List CardInstanceId)) (spec : EventSpec) (opt : EventOptionSpec)
    (hPhase : s.phase = .event (.active eventId page rng vars))
    (hSpec : env.eventSpec eventId = some spec)
    (hOpt : (spec.options page s.eventContext s.currentHp s.maxHp vars)[slot]? = some opt)
    (hLocked : opt.isLocked = true) :
    s.step env (.chooseEventOption slot selected) = .error s!"event option is locked: {opt.optionId}" := by
  simp [step, hPhase, Expedition.chooseEventOptionStep, eventPage, EventPage.unlocked, hSpec, hOpt, hLocked]
  rfl

end Expedition
end Sts2Model.Run
