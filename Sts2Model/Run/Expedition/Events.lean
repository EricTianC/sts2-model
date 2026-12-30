import Sts2Model.Run.Expedition.EventEffects
import Sts2Model.Run.Expedition.Battle

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- `EventOption.Chosen` awaits the entire callback. A fatal hit ends the run, not
    the callback: `GainGold` and `RelicCmd.Obtain` still write to the dead owner.
    Only a command's explicit return (e.g. `TabletOfTruth.cs:103–108`) skips the tail. -/
def applyEventEffects (env : EffectEnv) (s : Expedition) (rng : Rng)
    (selected : Option (List CardInstanceId)) (effects : List EventEffect) :
    Except String (Expedition × Rng) :=
  match effects with
  | [] => .ok (s, rng)
  | eff :: rest => do
      -- CardSelectCmd.cs:505–534 auto-selects a fitting set before checking
      -- death. A dead owner never opens the interactive enchantment prompt.
      if s.currentHp == 0 then
        if let some (kind, count, filter) := enchantment eff then
          let p ← s.singlePlayer
          let eligible := p.deck.countP fun c => kind.canEnchant c true && filter.all (· == c.cardType)
          if eligible > count then
            if selected.isSome then throw "unexpected deck selection for dead owner"
            return ← applyEventEffects env s rng selected rest
      let (next, after, stop) ← Expedition.applyEventEffect env s rng selected eff
      if stop then return (next, after)
      applyEventEffects env next after selected rest
where
  enchantment : EventEffect → Option (DeckEnchantment × Nat × Option CardType)
    | .enchantChosenCards kind _ count => some (kind, count, none)
    | .enchantChosenCardsFiltered kind _ count filter => some (kind, count, filter)
    | _ => none

protected def settleResumedEventCombat (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  match s.phase with
  | .event (.resumingCombat evId page evRng escaped) =>
      let extraRewards := s.rewards
      let parentRest := match s.parentRooms with | .event :: rest => rest | rest => rest
      let base := { s.setRoom .event with
        phase := .event (.active evId page evRng InternalData.empty)
        rewards := [], encounter := none, parentRooms := parentRest }
      if escaped then
        return { base with phase := .event (.settled evId), rewards := [] }
      let some spec := env.eventSpec evId | throw s!"unknown event: {evId}"
      let (cur, _) ← applyEventEffects env base evRng none (spec.onCombatResume page escaped)
      if let .terminal _ := cur.phase then return cur
      let combined := cur.rewards ++ extraRewards
      if !combined.isEmpty then
        pure { cur with phase := .rewards, rewards := Expedition.displayOrder combined, resumeEvent := some (.settled evId) }
      else
        pure { cur with phase := .event (.settled evId) }
  | _ => pure s

/-- One seat of a completed party battle. The caller has already committed
    combat RNGs and threads the allocator through all recipients in slot order. -/
def settleBattleSeat (s : Expedition) (env : EffectEnv) (cs : CombatState) (outcome : CombatOutcome) :
    Except String Expedition := do
  let p ← s.singlePlayer
  let streams := s.nav.rngsFor p.playerId
  unless streams.rewards.isSome && (cs.findPlayer p.playerId).any (·.nonCombatGenerationRng.isSome) do
    throw "missing player combat settlement RNG"
  if outcome == .victory && s.shouldGiveRewards then
    s.checkStandardRun true
    unless s.standardRewardPools.isSome && s.personalRelicBag.isSome && s.nativeOddsMatch do
      throw "missing native combat reward context"
    if let some relic := p.relics.find? (fun r => !r.isMelted && !(env.runRelic r.modelId).modeledInStandardReward) then
      throw s!"unmodeled native reward relic: {relic.modelId.entry}"
  Expedition.settleResumedEventCombat env (← Expedition.acceptCombat env s cs outcome)

private inductive SphereReward where
  | potion (id : ModelId)
  | gold (amount : Nat)
  | relic
  | cards (rarity : CardRarity)

private def completeCrystalSphere (env : EffectEnv) (s : Expedition) (game : CrystalSphereState)
    (eventId : String) : Except String Expedition := do
  let p ← s.singlePlayer
  let mut curRng := game.rng
  -- OneOffSynchronizer.cs:161–165 converts *all* items first. Only
  -- CrystalSpherePotion.ToReward draws now, before any Populate call.
  let mut pending : List SphereReward := []
  for kind in game.revealedOrder do
    match kind with
    | .curse => pure ()
    | .gold big => pending := .gold (CrystalSphereItemKind.goldAmount big) :: pending
    | .relic => pending := .relic :: pending
    | .cardReward rarity => pending := .cards rarity :: pending
    | .potion rarity =>
        let matching := (env.outOfCombatPotionPool p).filter (·.2 == rarity)
        let (some (entry, _), next) := curRng.nextItem matching | throw "no eligible sphere potion"
        curRng := next
        pending := .potion (ModelId.mkPotion entry) :: pending
  let mut sharedBag := s.nav.grabBag
  let mut personalBag := s.personalRelicBag
  let mut curOwner := p
  let mut offers : List ExpeditionReward := []
  -- RewardsSet.cs:133–146 calls Populate in reveal order before sorting.
  for reward in pending.reverse do
    match reward with
    | .potion id => offers := .independent (.potion id) :: offers
    | .gold amount =>
        -- GoldReward.cs:69–73 still rolls [amount, amount + 1) on the event RNG.
        curRng := (curRng.nextInt 1).2
        offers := .independent (.gold amount) :: offers
    | .relic =>
        let (mid, shared1, personal1, nextRng) := Expedition.pullRewardRelic s sharedBag personalBag curRng
        sharedBag := shared1
        personalBag := personal1
        curRng := nextRng
        offers := .independent (.relic mid) :: offers
    | .cards rarity =>
        let source := CardRewardRoll.eventUniform rarity
        let (offer, owner, _, next) ← Expedition.generateCardOffer env s curOwner source 3 s.nav.rarityOdds curRng
        curOwner := owner
        curRng := next
        offers := Expedition.cardReward (Expedition.canReroll env owner) source offer :: offers
  let resumePage := EventRoomPhase.settled eventId
  let updated := { s with
    phase := .event resumePage, nav.grabBag := sharedBag, personalRelicBag := personalBag
    nav.runState.players := [curOwner] }
  if offers.isEmpty then return updated
  return { Expedition.showCustomRewards updated offers.reverse with
    eventRewardRng := some curRng, resumeEvent := some resumePage }

private def eventCreatures (env : EffectEnv) (s : Expedition) (launch : EventCombatLaunch) :
    Except String (List Creature × Rng) := do
  let members := launch.members.map fun m => EncounterMember.mk m.entry m.minHp m.maxHp
  let rs := s.nav.runState
  let act ← if h : rs.currentActIndex < 3 then pure (⟨rs.currentActIndex, h⟩ : Fin 3) else throw "invalid combat act"
  -- CombatState.cs:267–268 assigns IDs sequentially after all players,
  -- including for an encounter materialized by EventCombatSynchronizer.
  let next := s.eventContext.players.foldl (fun n p => max n (p.creatureId + 1)) 0
  let (rawEnemies, niche') ← prepareEncounterEnemies env members rs.rngSet.niche next launch.openingMove
    (fun i => launch.slots[i]?.getD "") (CombatState.enemyScale (1 + s.companions.length) act .monster)
  let enemies := List.zipWith (fun (e : Creature) (m : EventCombatMember) =>
    if m.startingHpReduction > 0 then { e with currentHp := max 1 (e.currentHp - m.startingHpReduction) }
    else e) rawEnemies launch.members
  return (enemies, niche')

/-- EventCombatSynchronizer.cs:64–88,147. Materialize once; the fight reuses the layout. -/
def prepareEventLayout (env : EffectEnv) (s : Expedition) (spec : EventSpec) : Except String Expedition := do
  let some launch := spec.combatLayout | return s
  let (enemies, niche) ← eventCreatures env s (launch s.nav.runState)
  return { s with eventEnemies := some enemies, nav.runState.rngSet.niche := niche }

/-- Evaluate both parts of `EventModel.IsAllowed` on the same pre-entry seat. -/
def eventAllowed (env : EffectEnv) (s : Expedition) (spec : EventSpec) : Except String Bool := do
  let some bag := s.personalRelicBag | throw "missing personal relic bag"
  let context := s.eventContext
  let hasRelics := bag.hasAvailableRelics
  return spec.isAllowed context s.currentHp s.maxHp hasRelics &&
    spec.isAllowedWithEnv env.unlockedClasses env.isRelicTradable context s.currentHp s.maxHp hasRelics

/-- A queue draw has already filtered every seat and applied `ModifyNextEvent`.
    Do not retest the replacement or the exhausted queue after entry hooks. -/
protected def beginDrawnEvent (env : EffectEnv) (s : Expedition) (id : ModelId) : Except String Expedition := do
  let .room := s.phase | throw "action is not allowed in the current expedition phase"
  let p ← s.standardRoomPlayer env .event
  unless s.nav.runState.visitedEventIds.contains id do throw "event has not been drawn"
  let some spec := env.eventSpec id.entry | throw s!"unknown event: {id.entry}"
  let context := s.eventContext
  let rng0 := ActRoomSet.eventRng s.nav.runState.runSeed spec.isShared s.playerSlot spec.id
  let (vars0, rng1) := match spec.calculateVarsWithEnv with
    | some fn => fn env.unlockedClasses env.isRelicTradable context s.currentHp s.maxHp rng0
    | none => spec.calculateVars context s.currentHp s.maxHp rng0
  let mut vars := vars0
  let mut curRng := rng1
  let mut nav := s.nav
  let mut sharedBag := s.nav.grabBag
  let mut personalBag := s.personalRelicBag
  for act in spec.initActions do
    match act with
    | .pullRelicsFromFront count keyPrefix =>
        for i in [:count] do
          let (mid, shared1, personal1, nextRng) := Expedition.pullRewardRelic s sharedBag personalBag curRng
          sharedBag := shared1
          personalBag := personal1
          curRng := nextRng
          vars := vars.set s!"{keyPrefix}{i}" (.str mid.entry)
    | .pullShopRelicOfRarity rarity key =>
        let (mid, shared1, personal1) := Expedition.pullRelicOfRarity s sharedBag personalBag rarity
          env.isRelicAllowedInShops
        sharedBag := shared1
        personalBag := personal1
        vars := vars.set key (.str mid.entry)
    | .rollShopRelicPrices count base keyPrefix =>
        -- MerchantRelicEntry.cs:30–52: constructing each slot prices it immediately.
        let streams := nav.rngsFor p.playerId
        let some shops := streams.shops | throw "missing player Shops RNG"
        let mut rng := shops
        for i in [:count] do
          let (price, next) := merchantPrice base 0.85 1.15 rng
          vars := vars.set s!"{keyPrefix}{i}" (.nat price)
          rng := next
        nav := nav.setPlayerRngs p.playerId { streams with shops := some rng }
  let entered := { s with
    eventEnemies := none
    nav := { nav with grabBag := sharedBag }
    personalRelicBag := personalBag
    phase := .event (.active spec.id "INITIAL" curRng vars) }
  if s.partyControlled then return entered
  prepareEventLayout env entered spec

/-- A direct, named event request has no prior `RoomSet` draw. -/
protected def enterEventRoom (env : EffectEnv) (s : Expedition) (eventId : String) : Except String Expedition := do
  let some spec := env.eventSpec eventId | throw s!"unknown event: {eventId}"
  let id := ModelId.mkEvent eventId
  unless (← s.eventAllowed env spec) || ActRoomSet.isForcedEventForAct s.eventContext.players
      s.nav.runState.currentActIndex id do
    throw s!"event is not allowed: {eventId}"
  let drawn := { s with nav.runState := s.nav.runState.addVisitedEvent id }
  drawn.beginDrawnEvent env id

private def launchEventCombat (env : EffectEnv) (s : Expedition) (spec : EventSpec)
    (page : String) (rng : Rng) (vars : InternalData) (launch : EventCombatLaunch) : Except String Expedition := do
  unless spec.isShared do throw s!"cannot enter combat in non-shared event: {spec.id}"
  let p ← s.singlePlayer
  let (enemies, niche') ← match s.eventEnemies with
    | some enemies => pure (enemies, s.nav.runState.rngSet.niche)
    | none => eventCreatures env s launch
  let mut nextId := freshDeckId p.deck s.nextInstanceId
  let mut rewardsRev : List ExpeditionReward := []
  for entry in launch.extraSpecialCards do
    let some card := Expedition.pickupCardFactory env entry p.playerId nextId | throw s!"unknown event reward card: {entry}"
    nextId := nextId + 1
    rewardsRev := .independent (.cards [card] true true) :: rewardsRev
  let specialRewards := rewardsRev.reverse
  let resumeEv := if launch.shouldResume then
    some (EventRoomPhase.active spec.id (launch.resumePage.getD page) rng vars)
  else none
  let parentRooms := if launch.shouldResume then .event :: s.parentRooms else s.parentRooms
  let preCombat : Expedition :=
    { s.setRoom .monster with
      phase := .room
      nav.runState.rngSet.niche := niche'
      nextInstanceId := nextId
      parentRooms
      resumeEvent := resumeEv }
  if s.partyControlled then
    return { preCombat with
      encounter := some launch.encounterId, eventEnemies := some enemies,
      extraRewards := specialRewards, extraRewardSpecs := launch.extraRunRewards,
      shouldGiveRewards := launch.shouldGiveRewards, fixedGoldReward := launch.fixedGoldReward }
  let started ← Expedition.startEncounter env preCombat
    { id := launch.encounterId, enemies, slots := launch.slots, extraRewards := specialRewards
    , extraRewardSpecs := launch.extraRunRewards
    , shouldGiveRewards := launch.shouldGiveRewards
    , fixedGoldReward := launch.fixedGoldReward
    , resumeParent := false }
  Expedition.settleResumedEventCombat env started

protected def clickCrystalSphere (env : EffectEnv) (s : Expedition) (game : CrystalSphereState)
    (eventId : String) (x y : Nat) : Except String Expedition := do
  let (game', newCurses) ← game.clickCell x y
  let mut cur := { s with phase := .crystalSphere game' eventId }
  for _ in [:newCurses] do
    let (next, _, _) ← Expedition.applyEventEffect env cur game'.rng none (.addCard game'.curse)
    cur := next
  if game'.isFinished then completeCrystalSphere env cur game' eventId else pure cur

/-- One live offer, used for projection, ballot validation and execution.
    Options depend on the current deck, purse, HP and per-page variables. -/
structure EventPage where
  spec : EventSpec
  id : String
  page : String
  rng : Rng
  vars : InternalData
  options : List EventOptionSpec

def eventPage (s : Expedition) (env : EffectEnv) : Except String EventPage := do
  let .event (.active id page rng vars) := s.phase | throw "no active event"
  let some spec := env.eventSpec id | throw s!"unknown event: {id}"
  return ⟨spec, id, page, rng, vars, spec.options page s.eventContext s.currentHp s.maxHp vars⟩

def EventPage.unlocked (view : EventPage) (slot : Nat) : Except String EventOptionSpec := do
  let some opt := view.options[slot]? | throw "event option index out of range"
  if opt.isLocked then throw s!"event option is locked: {opt.optionId}"
  pure opt

protected def chooseEventOptionStep (env : EffectEnv) (s : Expedition) (slot : Nat)
    (selected : Option (List CardInstanceId)) : Except String Expedition := do
  let view ← s.eventPage env
  let opt ← view.unlocked slot
  let (cur, curRng) ← applyEventEffects env s view.rng selected opt.effects
  if let .terminal _ := cur.phase then return cur
  let (nextVars, nextRng) := opt.postVars cur.eventContext cur.currentHp cur.maxHp view.vars curRng
  if let some mkLaunch := opt.enterCombat then
    return ← launchEventCombat env cur view.spec view.page nextRng nextVars (mkLaunch cur.nav.runState)
  let nextPhase : EventRoomPhase := match opt.nextPage cur.nav.runState with
    | some nextPage => .active view.id nextPage nextRng nextVars
    | none => .settled view.id
  -- A suspended choice owns the next page until it is answered.
  match cur.phase with
  | .rewards => pure { cur with resumeEvent := some nextPhase }
  | .event _ => pure { cur with phase := .event nextPhase }
  | .relicCardChoice cards extra _ => pure { cur with phase := .relicCardChoice cards extra (.event nextPhase) }
  | .relicBundleChoice bundles _ => pure { cur with phase := .relicBundleChoice bundles (.event nextPhase) }
  | .relicCardGrid cards _ => pure { cur with phase := .relicCardGrid cards (.event nextPhase) }
  | .eventCardGrid cards pickCount _ => pure { cur with phase := .eventCardGrid cards pickCount (.event nextPhase) }
  | _ => pure cur

end Expedition
end Sts2Model.Run
