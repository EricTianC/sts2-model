import Sts2Model.Run.Expedition.State

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

private def mapPending {σ : Type} (rows : List ExpeditionReward)
    (update : ExpeditionOffer → StateT σ (Except String) ExpeditionOffer) :
    StateT σ (Except String) (List ExpeditionReward) :=
  rows.mapM fun r => do
    if r.status != .pending then return r
    match r with
    | .independent offer status => return .independent (← update offer) status
    | .rerollable offer source count => return .rerollable (← update offer) source count
    | .linked offers status => return .linked (← offers.mapM update) status

protected def populateCardRewards (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup)
    (p : Player) (rewards : List ExpeditionReward) (rng : Option Rng) :
    Except String (List ExpeditionReward × (List RelicInstance × Option Rng)) :=
  let populate : ExpeditionOffer → StateT (List RelicInstance × Option Rng) (Except String) ExpeditionOffer :=
    fun offer => match offer with
    | .cards candidates noHookUpgrades noModifyHooks => fun (relics, stream) => do
        let result ← modifyRunCards runRelics upgradeSpec { p with relics }
          (.reward noHookUpgrades true noModifyHooks) candidates stream
        return (.cards result.cards noHookUpgrades noModifyHooks, (result.relics, result.rewardsRng))
    | .gold _ | .potion _ | .relic _ | .waxRelic _ | .rolledCards _ | .cardRemoval => pure offer
  (mapPending rewards populate).run (p.relics, rng)

protected def validateStandardRewards (env : EffectEnv) (s : Expedition) (p : Player) (e : ExpeditionEncounter) :
    Except String Unit := do
  s.checkStandardRun s.partyControlled
  let rs := s.nav.runState
  unless s.nativeOddsMatch && s.actCount == 3 && rs.currentActIndex < 3 &&
      (rs.currentRoom == .monster || rs.currentRoom == .elite || rs.currentRoom == .boss) &&
      s.parentRooms.isEmpty && !e.resumeParent do
    throw "unmodeled standard combat reward context"
  unless e.rewards.isEmpty && e.defaultBossRewards.isEmpty do
    throw "native reward generation cannot mix with resolved rewards"
  if let some relic := p.relics.find? (fun r => !r.isMelted && !(env.runRelic r.modelId).modeledInStandardReward) then
    throw s!"unmodeled native reward relic: {relic.modelId.entry}"
  unless (rs.currentRoom == .boss && rs.currentActIndex == 2) ||
      (s.nav.rngsFor p.playerId).rewards.isSome do throw "missing player Rewards RNG"

private def toCardRarityOddsType : RewardCardOfferKind → CardRarityOddsType
  | .regularEncounter => .regularEncounter
  | .eliteEncounter => .eliteEncounter
  | .bossEncounter => .bossEncounter

protected def pullRelicOfRarity (s : Expedition) (shared : RelicGrabBag) (personal : Option RelicGrabBag)
    (rarity : RelicRarity) (eligible : ModelId → Bool := fun _ => true) :
    ModelId × RelicGrabBag × Option RelicGrabBag :=
  let bag := match personal, s.nativeCharacterPools with
    | some bag, some spec => spec.pruneRelicBag s.nav.runState.totalFloors bag
    | some bag, none => bag
    | none, _ => shared
  let (bag, chosen) := bag.pullFromFrontMatching rarity eligible
  let mid := chosen.getD fallbackRelic
  (mid, if personal.isSome then shared.removeRelic mid else bag, personal.map (fun _ => bag))

/-- RelicFactory.PullNextRelicForRewardFromFront consumes one Rewards draw and
    removes the personal pick from the shared bag even if the offer is skipped. -/
protected def pullRewardRelic (s : Expedition) (shared : RelicGrabBag) (personal : Option RelicGrabBag) (stream : Rng) :
    ModelId × RelicGrabBag × Option RelicGrabBag × Rng :=
  let (sample, next) := CardRarityOddsF32.nextFloat stream
  let (mid, shared', personal') := Expedition.pullRelicOfRarity s shared personal (rarityOfRelicSample sample)
  (mid, shared', personal', next)

-- SpecialCardReward carries an existing instance, not a card-choice template.
protected def isSpecialCard : ExpeditionOffer → Bool
  | .cards [_] true true => true
  | _ => false

/-- `RewardsSet.GenerateWithoutOffering` populates first, then sorts by RewardsSetIndex.
    Do not sort resolved or linked offers supplied by callers. -/
private def rewardOrder : ExpeditionReward → Nat
  | .independent (.gold _) _ => 1
  | .independent (.potion _) _ => 2
  | .independent (.relic _) _ | .independent (.waxRelic _) _ => 3
  | .independent .cardRemoval _ => 7
  | .independent offer _ => if Expedition.isSpecialCard offer then 4 else 5
  | _ => 5

protected def displayOrder (offers : List ExpeditionReward) : List ExpeditionReward :=
  offers.mergeSort fun a b => rewardOrder a ≤ rewardOrder b

private def bonusRelicDrops (rule : CombatRelicBonus) (rs : RunState) (r : RelicInstance) :
    Nat × RelicInstance :=
  match rule with
  | .inRoom room n => (if rs.currentRoom == room then n else 0, r)
  | .onceInAct act room n =>
    if rs.currentActIndex == act && rs.currentRoom == room && r.counter == 0 then
      -- LavaRock.cs:38–64 saves HasTriggered but sets Status only on this transition.
      (n, { r with counter := 1, disabledUntilReload := true })
    else (0, r)
  | .afterCombats threshold n =>
    if r.counter ≥ Int.ofNat threshold && !r.internalData.getBoolD InternalKey.relicUsedUp then
      (n, { r with internalData := r.internalData.setBool InternalKey.relicUsedUp true })
    else (0, r)

protected def classCandidates (env : EffectEnv) (p : Player) (id : ModelId) :
    Except String (List RewardCardCandidate) := do
  return (← env.classRewardCards p id).map fun (entry, rarity) => ⟨ModelId.mkCard entry, rarity, none⟩

/-- PrismaticGem.cs:28–48 prepends unlocked classes in native order. Dingy Rug's
    colorless pool stays last. Both require IsCardReward. -/
private def rewardCardsFor (env : EffectEnv) (s : Expedition) (p : Player) (pool : StandardCombatRewardPools) :
    Except String (List RewardCardCandidate) := do
  if !p.isActiveForHooks then return pool.cards
  let active := fun (f : RunRelicBehavior → Bool) =>
    p.relics.any fun r => !r.isMelted && f (env.runRelic r.modelId)
  let prismatic := active (·.addClassesToCardRewards)
  let ids ← if prismatic then do
      let classes := env.unlockedClasses p
      if classes.isEmpty then throw "missing unlocked class pools"
      pure (if classes.contains p.characterId then classes else classes ++ [p.characterId])
    else pure [p.characterId]
  let cards ← if prismatic then do
      let pools ← ids.mapM fun id => do
        if id == p.characterId then return pool.cards
        if let some spec := s.nativeCharacterPools then
          if let some cards := spec.classCardPools.lookup id then return cards
        Expedition.classCandidates env p id
      pure pools.flatten
    else pure pool.cards
  let cards := if active (·.addColorlessToCardRewards) then cards ++ pool.colorlessCards else cards
  return s.nativeCharacterPools.elim cards fun spec => spec.cardRewardPools ids cards

protected def canReroll (env : EffectEnv) (p : Player) : Bool :=
  p.isActiveForHooks && p.relics.any fun r => !r.isMelted && (env.runRelic r.modelId).rerollCardRewards

protected def cardReward (enabled : Bool) (source : CardRewardRoll) (offer : ExpeditionOffer) : ExpeditionReward :=
  if enabled then .rerollable offer source 3 else .independent offer

/-- Only RewardsSet's standard drop has IsFromCombat. The Hunt, Prayer Wheel,
    White Star and Dream Catcher use ForRoom without it. Rerolls see the counter
    after BeforeCombatRewardOffered (CombatRoom.cs:264–269). -/
private def appendCombatBonus (env : EffectEnv) (p : Player) (pool : List RewardCardCandidate)
    (cards : List RolledRewardCard) (act : Nat) (kind : CardRarityOddsType)
    (odds : CardRarityOddsF32) (rng : Rng) :
    Except String (List RolledRewardCard × CardRarityOddsF32 × Rng) := do
  let active := p.isActiveForHooks && p.relics.any fun r =>
    !r.isMelted && match (env.runRelic r.modelId).bonusPowerCardEveryNCombats with
      | some n => n > 0 && r.counter.toNat % n == n - 1
      | none => false
  if !active then return (cards, odds, rng)
  let typeOf := fun (id : ModelId) => do
    let some card := env.cardFactory id.entry p.playerId 0 | throw s!"unknown reward card: {id.entry}"
    pure card.cardType
  let (power, odds, next) ← rollLastingCandyPowerCard env.upgradeSpec pool typeOf cards act kind odds rng
  return (cards ++ power.toList, odds, next)

protected def materializeOfferedCard (env : EffectEnv) (owner : PlayerId) (source : String)
    (candidate : RewardCardCandidate) (upgraded : Bool := false) : Except String CardInstance := do
  let mid := candidate.modelId
  let some prefab := candidate.template.orElse (fun _ => env.cardFactory mid.entry owner 0) |
    throw s!"unmodeled {source} card construction: {mid.entry}"
  let card := { prefab with isCanonical := false, ownerId := owner }
  let card ← if upgraded then upgradeCardWith env.upgradeSpec card else pure card
  unless (env.cardEffect card).any (!·.isOpaque) do
    throw s!"unmodeled {source} card behavior: {mid.entry}"
  return card

/-- CardReward.cs:116–122,174–188. A rolled reward subscribes to
    RelicObtained. Only the new relic sees cards already on screen, including
    any suspended outer reward sets, in subscription order. The roll itself
    (cards, rarity odds and upgrade samples) is never repeated. -/
protected def notifyCardRewards (s : Expedition) (env : EffectEnv) (index : Nat) : Except String Expedition := do
  if s.rewards.isEmpty && s.suspendedRewards.isEmpty then return s
  let owner ← s.singlePlayer
  let some relic := owner.relics[index]? | throw "missing acquired relic"
  let streams := s.nav.rngsFor owner.playerId
  let update : ExpeditionOffer → StateT (RelicInstance × Option Rng) (Except String) ExpeditionOffer :=
    fun offer => fun (listener, stream) => do
      let (cards, noUpgrades) ← match offer with
        | .cards cards noUpgrades false => pure (cards, noUpgrades)
        | .rolledCards rolled => do
          let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env owner.playerId "reward" c.candidate c.upgraded
          pure (cards, false)
        | _ => return (offer, listener, stream)
      let result ← modifyRunCards env.runRelic env.upgradeSpec { owner with relics := [listener] }
        (.reward noUpgrades true false (Expedition.isCombatRoom s.nav.runState.currentRoom)) cards stream
      let [updated] := result.relics | throw "reward listener changed identity"
      return (.cards result.cards noUpgrades, updated, result.rewardsRng)
  let mut cursor := (relic, streams.rewards)
  let mut outer := []
  for (rows, curse) in s.suspendedRewards.reverse do
    let (updated, next) ← (mapPending rows update).run cursor
    outer := (updated, curse) :: outer
    cursor := next
  let (rows, listener, stream) ← (mapPending s.rewards update).run cursor
  let owner := { owner with relics := owner.relics.set index listener }
  let nav := s.nav.setPlayerRngs owner.playerId { streams with rewards := stream }
  return { s with nav := { nav with runState.players := [owner] }, rewards := rows, suspendedRewards := outer }

/-- CardFactory.cs:105–109 runs reward modifiers on each batch before the next
    reward is populated, including the first roll when an Egg is still live. -/
protected def finishCardOffer (env : EffectEnv) (p : Player) (rolled : List RolledRewardCard)
    (combat : Bool) (rng : Rng) : Except String (ExpeditionOffer × List RelicInstance × Rng) := do
  if p.isActiveForHooks && p.relics.any (fun r => !r.isMelted && (env.runRelic r.modelId).cardModifier != .none) then
    let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "reward" c.candidate c.upgraded
    let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false true false combat) cards (some rng)
    let some next := result.rewardsRng | throw "missing player Rewards RNG"
    return (.cards result.cards, result.relics, next)
  return (.rolledCards rolled, p.relics, rng)

/-- Reuse the original creation options, not the visible cards or map point. -/
protected def generateCardOffer (env : EffectEnv) (s : Expedition) (p : Player) (source : CardRewardRoll)
    (count : Nat) (odds : CardRarityOddsF32) (rng : Rng) :
    Except String (ExpeditionOffer × Player × CardRarityOddsF32 × Rng) := do
  let some pool := s.standardRewardPools | throw "missing card reward pools"
  let candidates ← match source with
    | .defaultOdds true => pure (s.nativeCharacterPools.elim pool.colorlessCards fun spec => spec.cardRewardPools [] pool.colorlessCards)
    | .fixedClass id _ => Expedition.classCandidates env p id
    | .filtered rarity kind _ => pool.cards.filterM fun cand => do
      if cand.rarity != rarity then return false
      let some card := cand.template.orElse (fun _ => env.cardFactory cand.modelId.entry p.playerId 0)
        | throw s!"unknown reward card: {cand.modelId.entry}"
      return card.cardType == kind
    | _ => rewardCardsFor env s p pool
  let act := s.nav.runState.currentActIndex
  let combat := Expedition.isCombatRoom s.nav.runState.currentRoom
  let (rolled, odds, rng) ← match source with
    | .fixedClass _ rarity | .eventUniform rarity =>
        rollFixedRarityCards rarity env.upgradeSpec candidates act odds rng count
    | .uniform rarity | .filtered rarity .. => do
        let (cards, next) ← rollUniformCards candidates rarity count rng
        pure (cards, odds, next)
    | .other => rollStandardCombatCardsCount env.upgradeSpec candidates act .regularEncounter odds rng count true
    | .defaultOdds _ =>
        rollStandardCombatCardsCount env.upgradeSpec candidates act .regularEncounter odds rng count true (rollUpgrade := false)
    | .encounter kind fromCombat => do
        let (cards, odds, rng) ← if kind == .eliteEncounter && s.nav.rules.bigGameHunter then
            rollFixedRarityCards .rare env.upgradeSpec candidates act odds rng count
          else rollStandardCombatCardsCount env.upgradeSpec candidates act kind odds rng count
        if fromCombat then appendCombatBonus env p candidates cards act kind odds rng
        else pure (cards, odds, rng)
  if let .filtered _ _ upgradeAll := source then
    -- TheFutureOfPotions.cs:127–138: AfterGenerated runs after reward hooks,
    -- also on Driftwood reroll (CardReward.cs:153–171,328–337).
    let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "reward" c.candidate
    let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false true false false) cards (some rng)
    let some after := result.rewardsRng | throw "missing player Rewards RNG"
    let cards ← if upgradeAll then result.cards.mapM (upgradeCardWith env.upgradeSpec) else pure result.cards
    return (.cards cards, { p with relics := result.relics }, odds, after)
  let (offer, relics, next) ← Expedition.finishCardOffer env p rolled combat rng
  return (offer, { p with relics }, odds, next)

private def rollExtraRunRewardSpecs (env : EffectEnv) (s : Expedition) (owner : Player)
    (shared : RelicGrabBag) (personal : Option RelicGrabBag) (odds : CardRarityOddsF32)
    (rng : Option Rng) (specs : List RunRewardSpec) :
    Except String (List ExpeditionReward × Player × RelicGrabBag × Option RelicGrabBag × CardRarityOddsF32 × Option Rng) := do
  let mut curRng := rng
  let mut curOdds := odds
  let mut curPersonal := personal
  let mut curShared := shared
  let mut curOwner := owner
  let mut offers := []
  for spec in specs do
    match spec with
    | .relic =>
      let some stream := curRng | throw "missing player Rewards RNG"
      let (mid, nextShared, nextPersonal, next) := Expedition.pullRewardRelic s curShared curPersonal stream
      curShared := nextShared
      curPersonal := nextPersonal
      curRng := some next
      offers := ExpeditionReward.independent (.relic mid) :: offers
    | .relicOfRarity rarity =>
      let (mid, nextShared, nextPersonal) := Expedition.pullRelicOfRarity s curShared curPersonal rarity
      curShared := nextShared
      curPersonal := nextPersonal
      offers := ExpeditionReward.independent (.relic mid) :: offers
    | .specificRelic mid =>
      offers := ExpeditionReward.independent (.relic mid) :: offers
    | .potion =>
      let some stream := curRng | throw "missing player Rewards RNG"
      let some pool := s.standardRewardPools | throw "missing standard reward pools for custom potions"
      unless validOrderedPotionPool pool.potions do throw "invalid ordered potion reward pool"
      let (candidate, next) ← rollPotionCandidate pool.potions stream
      curRng := some next
      offers := ExpeditionReward.independent (.potion candidate.modelId) :: offers
    | .cards _ | .uniformCards _ | .defaultOddsCards | .colorlessCards
    | .classUniformCards .. | .filteredClassCards .. =>
      let some stream := curRng | throw "missing player Rewards RNG"
      let source ← match spec with
        | .uniformCards rarity => pure (CardRewardRoll.uniform rarity)
        | .classUniformCards id rarity => pure (.fixedClass id rarity)
        | .filteredClassCards rarity kind upgrade => pure (.filtered rarity kind upgrade)
        | .cards true => pure (.encounter .regularEncounter false)
        | .cards false => pure .other
        | .defaultOddsCards => pure (.defaultOdds false)
        | .colorlessCards => pure (.defaultOdds true)
        | _ => throw "expected a card reward"
      let (offer, updated, nextOdds, next) ← Expedition.generateCardOffer env s curOwner source 3 curOdds stream
      curOdds := nextOdds
      curRng := some next
      curOwner := updated
      offers := Expedition.cardReward (Expedition.canReroll env curOwner) source offer :: offers
  return (offers.reverse, curOwner, curShared, curPersonal, curOdds, curRng)

/-- Index only histories considered by RewardsSet.TryGenerateTutorialRewards.
    An elite rolled from an unknown point is not an Elite map marker. -/
private def tutorialOffer (s : Expedition) : Option TutorialOffer := do
  let n := s.nav.counts
  let (count, rows) ← match s.nav.runState.currentRoom with
    | .monster => some (n.monsters, s.tutorial.monsters)
    | .elite => some (n.elites, s.tutorial.elites)
    | .boss => some (n.bosses, s.tutorial.bosses)
    | _ => none
  let i + 1 := count | none
  rows[i]?

private def tutorialDrop (s : Expedition) (env : EffectEnv) (p : Player) (intro : TutorialOffer)
    (rng : Rng) : Except String RolledCombatRewards := do
  let rs := s.nav.runState
  let poverty := rs.config.has .poverty
  let (gold, rng) := match rs.currentRoom with
    | .monster => let (n, r) := rng.nextInt 11; (10 + n, r)
    | .elite => let (n, r) := rng.nextInt (if poverty then 8 else 11); ((if poverty then 26 else 35) + n, r)
    | _ => (if poverty then 75 else 100, (rng.nextInt 1).2)
  let cards ← intro.cards.mapM fun mid => do
    let some c := env.cardFactory mid.entry p.playerId 0 | throw s!"unknown tutorial card: {mid}"
    pure (RolledRewardCard.mk ⟨mid, c.rarity, none⟩ false)
  return { gold := some gold, potion := intro.potion, cards, rewardsRng := rng
           potionOdds := s.nav.potionOdds, rarityOdds := s.nav.rarityOdds }

/-- IsFromCombat is a late upgrade hook in Blitz, independent of the
    upgrade roll and absent on both boss rewards and shop card offers. -/
private def upgradeBlitz (s : Expedition) (env : EffectEnv) (offer : ExpeditionOffer) (rng : Rng) :
    Except String (ExpeditionOffer × Rng) := do
  let rs := s.nav.runState
  if rs.currentActIndex == 0 || rs.currentRoom == .boss then return (offer, rng)
  let size ← match offer with
    | .rolledCards cs => pure cs.length
    | .cards cs .. => pure cs.length
    | _ => throw "expected Blitz card choices"
  let (ids, next) ← if rs.currentActIndex == 1 then do
      let (some i, next) := rng.nextItem (List.range size) | throw "empty Blitz choices"
      pure ([i], next)
    else do
      let (order, next) := Rng.unstableShuffle (List.range size) rng
      pure (order.take 2, next)
  match offer with
  | .rolledCards cards =>
    let cards ← cards.mapIdxM fun i c => do
      if !ids.contains i then return c
      let some spec := env.upgradeSpec c.modelId.entry | throw "missing Blitz upgrade"
      return { c with upgraded := spec.maxUpgradeLevel > 0 }
    return (.rolledCards cards, next)
  | .cards cards never fixed =>
    let cards ← cards.mapIdxM fun i c => if ids.contains i && canOfferCardUpgradeWith env.upgradeSpec c then
        upgradeCardWith env.upgradeSpec c
      else pure c
    return (.cards cards never fixed, next)
  | _ => throw "expected Blitz card choices"

private def modifiedGold (s : Expedition) (offers : List ExpeditionReward) : List ExpeditionReward :=
  if !s.nav.rules.midas then offers else offers.map fun
    | .independent (.gold n) st => .independent (.gold (2 * n)) st
    | other => other

/-- Native `r is CardReward` checks the top-level reward. SpecialCardReward
    and LinkedRewardSet both derive directly from Reward. -/
protected def isCardReward : ExpeditionReward → Bool
  | .rerollable .. | .independent (.rolledCards _) _ => true
  | .independent (offer@(.cards ..)) _ => !Expedition.isSpecialCard offer
  | _ => false

/-- LastingCandy.cs:151–167. Advance once per actual reward set, after
    GenerateWithoutOffering has replaced, populated and sorted all rows. -/
protected def countCombatOffer (reg : RunRelicRegistry) (p : Player) (rows : List ExpeditionReward) :
    List RelicInstance :=
  if !p.isActiveForHooks || !rows.any Expedition.isCardReward then p.relics
  else p.relics.map fun r =>
    if !r.isMelted && (reg r.modelId).bonusPowerCardEveryNCombats.any (· > 0) then
      { r with counter := r.counter + 1 }
    else r

/-- Vintage.cs replaces only CardReward (not SpecialCardReward) *after*
    all old rows were populated. A new fixed GoldReward is already populated. -/
private def lateRewards (env : EffectEnv) (s : Expedition) (nav : RunNavigationState) (personal : Option RelicGrabBag)
    (rows : List ExpeditionReward) (owner : Player) (stream : Option Rng) :
    Except String (RunNavigationState × Option RelicGrabBag × List ExpeditionReward × List RelicInstance × Option Rng) := do
  let finish := fun rows =>
    if s.shouldGiveRewards then Expedition.countCombatOffer env.runRelic owner rows else owner.relics
  let rows := modifiedGold s rows
  if !nav.rules.vintage || nav.runState.currentRoom != .monster then return (nav, personal, rows, finish rows, stream)
  let mut shared := nav.grabBag
  let mut bag := personal
  let mut cursor := stream
  let mut out := []
  for row in rows do
    if Expedition.isCardReward row then
      let some rng := cursor | throw "missing Rewards RNG for replacement relic"
      let (id, common, owner, next) := Expedition.pullRewardRelic s shared bag rng
      shared := common
      bag := owner
      cursor := some next
      out := ExpeditionReward.independent (.relic id) :: out
    else out := row :: out
  let rows := Expedition.displayOrder out.reverse
  return ({ nav with grabBag := shared }, bag, rows, finish rows, cursor)

private def roomOdds (room : RoomType) : CardRarityOddsType :=
  if room == .boss then .bossEncounter else if room == .elite then .eliteEncounter else .regularEncounter

private def blitzTier (room : RoomType) : CardRarity :=
  if room == .monster then .common else if room == .elite then .uncommon else .rare

/-- CombatRoom.cs:188–194, RewardsSet.cs:97–100,133–146. Populate in the order
    of AddExtraReward, *then* sort for display. Even a fixed GoldReward consumes
    a draw (GoldReward.cs:69–73); a SpecialCardReward keeps its deck identity. -/
private def populateRoomDrops (env : EffectEnv) (s : Expedition) (p : Player)
    (drops : List (RoomDrop CardInstance)) (odds : CardRarityOddsF32) (rng : Option Rng) :
    Except String (List ExpeditionReward × List RelicInstance × CardRarityOddsF32 × Option Rng) := do
  let rs := s.nav.runState
  let mut owner := p
  let mut curOdds := odds
  let mut stream := rng
  let mut rows := []
  for drop in drops do
    match drop with
    | .cardRemoval => rows := ExpeditionReward.independent .cardRemoval :: rows
    | .returnedCard card => rows := .independent (.cards [card] true true) :: rows
    | .gold n _ =>
      let some source := stream | throw "missing player Rewards RNG for extra gold"
      stream := some (source.nextInt 1).2
      rows := .independent (.gold n) :: rows
    | .cardChoice =>
      -- TheHunt.cs:49 uses ForRoom without IsFromCombat outside Blitz.
      let some source := stream | throw "missing player Rewards RNG for extra card reward"
      let spec : CardRewardRoll := if rs.isBlitz then .uniform (blitzTier rs.currentRoom)
        else .encounter (roomOdds rs.currentRoom) false
      let (offer, updated, nextOdds, after) ← Expedition.generateCardOffer env s owner spec 3 curOdds source
      let (offer, next) ← if rs.isBlitz then upgradeBlitz s env offer after else pure (offer, after)
      stream := some next
      curOdds := nextOdds
      owner := updated
      rows := Expedition.cardReward (Expedition.canReroll env owner) spec offer :: rows
  return (rows.reverse, owner.relics, curOdds, stream)

protected def resolveCombatRewards (env : EffectEnv) (s : Expedition) (p : Player)
    (rng : Option Rng) (cs : CombatState) :
    Except String (RunNavigationState × Option RelicGrabBag × List ExpeditionReward × List RelicInstance × Option Rng) := do
  let rs := s.nav.runState
  let finalBoss := rs.currentRoom == .boss && rs.currentActIndex == 2
  let drops := cs.roomDropsFor p.playerId
  if s.standardRewardPools.isNone || finalBoss || !s.shouldGiveRewards then
    -- Resolved defaults and the last boss can still receive relic-generated rewards and CombatRoom.ExtraRewards.
    let (offers, relics, next) ← Expedition.populateCardRewards env.runRelic env.upgradeSpec p (s.rewards ++ s.extraRewards) rng
    let (roomExtras, items, odds, stream) ← populateRoomDrops env s { p with relics } drops s.nav.rarityOdds next
    let mut nav := { s.nav with rarityOdds := odds }
    let mut personal := s.personalRelicBag
    let mut stream := stream
    let mut items := items
    let mut extras := []
    if p.isActiveForHooks then
      for r in items, i in [:items.length] do
        if r.isMelted then continue
        if let some rule := (env.runRelic r.modelId).combatRelicBonus then
          let (n, updated) := bonusRelicDrops rule rs r
          items := items.set i updated
          for _ in [:n] do
            let some current := stream | throw "missing player Rewards RNG"
            let (mid, shared, bag, after) := Expedition.pullRewardRelic s nav.grabBag personal current
            nav := { nav with grabBag := shared }
            personal := bag
            stream := some after
            extras := ExpeditionReward.independent (.relic mid) :: extras
    let (specOffers, ownerSpec, sharedSpec, personalSpec, oddsSpec, streamSpec) ←
      rollExtraRunRewardSpecs env s { p with relics := items } nav.grabBag personal nav.rarityOdds stream s.extraRewardSpecs
    let navSpec := { nav with grabBag := sharedSpec, rarityOdds := oddsSpec }
    let rows := offers ++ roomExtras ++ extras.reverse ++ specOffers
    return ← lateRewards env s navSpec personalSpec (Expedition.displayOrder rows) ownerSpec streamSpec
  let some pool := s.standardRewardPools | throw "missing standard combat reward pools"
  -- Only the Monster branch of RewardsSet.cs:225–242 scales gold. Blitz
  -- replaces these drops outright and doesn't depend on transfer history.
  let share : MonsterGoldShare ← if !rs.isBlitz && rs.currentRoom == .monster then do
    let escaped := cs.escapedCreatures.length
    if he : 0 < escaped then
      if let some rule := s.escapeGoldRule then rule.share cs
      else
        let kept := cs.enemies.length + cs.deathSnapshots.length
        if hk : 0 < kept then pure (.divided escaped kept he hk) else pure .none
    else pure .full
  else pure MonsterGoldShare.full
  let some stream := rng | throw "missing player Rewards RNG"
  let activePoolCards ← rewardCardsFor env s p pool
  let effPool : StandardCombatRewardPools := { pool with cards := activePoolCards }
  let force := p.isActiveForHooks && p.relics.any fun r => !r.isMelted && (env.runRelic r.modelId).forcePotionReward
  let intro := if rs.isBlitz then none else tutorialOffer s
  let rolled ← if rs.isBlitz then do
      let (cards, next) ← rollUniformCards activePoolCards (blitzTier rs.currentRoom) 3 stream
      pure ({ cards, rewardsRng := next, potionOdds := s.nav.potionOdds, rarityOdds := s.nav.rarityOdds } : RolledCombatRewards)
    else if let some table := intro then tutorialDrop s env p table stream
    else
      rollStandardCombatRewards env.upgradeSpec effPool rs.config rs.currentActIndex rs.currentRoom s.nav.potionOdds
        s.nav.rarityOdds stream force share s.nav.rules.bigGameHunter
  let mut curOdds := rolled.rarityOdds
  let mut curRng := rolled.rewardsRng
  let mut sharedBag := s.nav.grabBag
  let mut personalBag := s.personalRelicBag
  let goldExtras : List ExpeditionReward :=
    if !p.isActiveForHooks || (rs.currentRoom == .boss && rs.currentActIndex + 1 ≥ s.actCount) then []
    else p.relics.foldl (fun acc r =>
      if r.isMelted then acc
      else acc ++ ((env.runRelic r.modelId).extraCombatGoldRewards.map fun amt =>
        ExpeditionReward.independent (.gold amt))) []
  let goldAmount := s.fixedGoldReward.orElse (fun _ => rolled.gold)
  let mut offers := (goldAmount.toList.map fun n => ExpeditionReward.independent (.gold n)) ++
    goldExtras ++
    (rolled.potion.toList.map fun mid => ExpeditionReward.independent (.potion mid))
  let baseKind := roomOdds rs.currentRoom
  let (mainCards, nextOdds0, nextRng0) ← if intro.isSome || rs.isBlitz then pure (rolled.cards, curOdds, curRng)
    else appendCombatBonus env p activePoolCards rolled.cards rs.currentActIndex baseKind curOdds curRng
  curOdds := nextOdds0
  let (main, activeRelics, afterMain) ← Expedition.finishCardOffer env p mainCards true nextRng0
  let (main, afterMain) ← if rs.isBlitz then upgradeBlitz s env main afterMain else pure (main, afterMain)
  let mut items := activeRelics
  curRng := afterMain
  let reroll := Expedition.canReroll env p
  offers := offers ++ [Expedition.cardReward reroll (.encounter baseKind intro.isNone) main]
  if rs.isBlitz && (rs.currentRoom == .boss || (rs.currentRoom == .monster && !cs.encounterIsWeak)) then
    let (potion, next) ← rollPotionCandidate pool.potions curRng
    curRng := next
    offers := offers ++ [.independent (.potion potion.modelId)]
  if rs.currentRoom == .elite then
    let fixed := (intro.bind (·.relic)).filter fun id => personalBag.any (·.contains id)
    if let some id := fixed then offers := offers ++ [.independent (.relic id)]
    else
      for _ in [:(if rs.isBlitz then 2 else 1)] do
        let (mid, shared, personal, next) := Expedition.pullRewardRelic s sharedBag personalBag curRng
        sharedBag := shared
        personalBag := personal
        curRng := next
        offers := offers ++ [.independent (.relic mid)]
  if !drops.isEmpty then
    let (extra, updated, nextOdds, some next) ← populateRoomDrops env s { p with relics := items } drops curOdds (some curRng)
      | throw "missing player Rewards RNG after combat rewards"
    offers := offers ++ extra
    items := updated
    curOdds := nextOdds
    curRng := next
  if p.isActiveForHooks then
    for relic in p.relics, i in [:p.relics.length] do
      if !relic.isMelted then
        let behavior := env.runRelic relic.modelId
        if let some rule := behavior.combatRelicBonus then
          let (n, updated) := bonusRelicDrops rule rs relic
          items := items.set i updated
          for _ in [:n] do
            let (mid, shared, personal, next) := Expedition.pullRewardRelic s sharedBag personalBag curRng
            sharedBag := shared
            personalBag := personal
            curRng := next
            offers := offers ++ [.independent (.relic mid)]
        for spec in behavior.extraCombatCardRewards do
          if spec.roomType == rs.currentRoom then
            let k := toCardRarityOddsType spec.offerKind
            let (extraCards, nextOdds, nextRng) ←
              if k == .eliteEncounter && s.nav.rules.bigGameHunter then
                rollFixedRarityCards .rare env.upgradeSpec activePoolCards rs.currentActIndex curOdds curRng 3
              else rollStandardCombatCards env.upgradeSpec activePoolCards rs.currentActIndex k curOdds curRng
            let (offer, updated, after) ← Expedition.finishCardOffer env { p with relics := items } extraCards true nextRng
            items := updated
            offers := offers ++ [Expedition.cardReward reroll (.encounter k false) offer]
            curOdds := nextOdds
            curRng := after
  let (extraOffers, relicsFinal, extraRng) ←
    if s.extraRewards.isEmpty then pure ([], items, some curRng)
    else Expedition.populateCardRewards env.runRelic env.upgradeSpec { p with relics := items } s.extraRewards (some curRng)
  let (specOffers, ownerSpec, sharedSpec, personalSpec, oddsSpec, finalRng) ←
    rollExtraRunRewardSpecs env s { p with relics := relicsFinal } sharedBag personalBag curOdds extraRng s.extraRewardSpecs
  let nav := { s.nav with potionOdds := rolled.potionOdds, rarityOdds := oddsSpec, grabBag := sharedSpec }
  lateRewards env s nav personalSpec (Expedition.displayOrder (offers ++ extraOffers ++ specOffers)) ownerSpec finalRng

protected def rewardAt (s : Expedition) (i : Nat) : Except String ExpeditionReward := do
  let some r := s.rewards[i]? | throw "reward index out of range"
  pure r

protected def settle (s : Expedition) (i : Nat) (r : ExpeditionReward) (status : ExpeditionRewardState) : Expedition :=
  { s with rewards := s.rewards.set i (r.setStatus status) }

protected def showCustomRewards (s : Expedition) (offers : List ExpeditionReward)
    (curse : Option (List String) := none) : Expedition :=
  if s.currentHp == 0 then s else
  let sorted := Expedition.displayOrder (modifiedGold s offers)
  let next := { s with phase := .rewards, rewards := sorted, requiredRewardCurse := curse }
  if s.phase == .rewards then
    { next with suspendedRewards := (s.rewards, s.requiredRewardCurse) :: s.suspendedRewards }
  else if s.phase == .ancient .settled then { next with resumeAncient := true }
  else if match s.phase with | .event _ => true | _ => false then next
  else { next with parentRooms := s.nav.runState.currentRoom :: s.parentRooms, resumeParent := true }

/-- CardReward.cs:328–338 records the old choices and clears the ability before repopulating. -/
protected def rerollCardReward (env : EffectEnv) (s : Expedition) (i : Nat) : Except String Expedition := do
  let .rerollable offer source count ← s.rewardAt i | throw "reward cannot be rerolled"
  let p ← s.singlePlayer
  unless Expedition.canReroll env p do throw "card reroll unavailable"
  let ids ← match offer with
    | .rolledCards cards => pure (cards.map (·.modelId))
    | .cards cards .. => pure (cards.map (·.modelId))
    | _ => throw "not a card reward"
  let streams := s.nav.rngsFor p.playerId
  let eventStream := match source with | .eventUniform _ => true | _ => false
  let some rng := (if eventStream then s.eventRewardRng else streams.rewards) | throw "missing card reward RNG"
  let (next, owner, odds, rng) ← Expedition.generateCardOffer env s p source count s.nav.rarityOdds rng
  let s := if eventStream then { s with eventRewardRng := some rng } else s
  let nav := if eventStream then s.nav else s.nav.setPlayerRngs p.playerId { streams with rewards := some rng }
  let rs := nav.runState
  let entries := ids.map fun id => RunHistoryEntryEx.cardChoice rs.currentActIndex rs.totalFloors p.playerId id false
  return { s with
    rewards := s.rewards.set i (.independent next)
    nav := { nav with runState.players := [owner], rarityOdds := odds, relicCardHistory := nav.relicCardHistory ++ entries } }

protected def offerRunRewards (env : EffectEnv) (s : Expedition) (specs : List RunRewardSpec) :
    Except String Expedition := do
  -- RewardsSet.cs:154–160 checks life before any population draws.
  if s.currentHp == 0 || specs.isEmpty then return s
  let p ← s.singlePlayer
  let rngs := s.nav.rngsFor p.playerId
  let (offers, owner, shared, personal, odds, rng) ←
    rollExtraRunRewardSpecs env s p s.nav.grabBag s.personalRelicBag s.nav.rarityOdds rngs.rewards specs
  let nav := if rng.isSome then s.nav.setPlayerRngs p.playerId { rngs with rewards := rng } else s.nav
  let base :=
    { s with
      personalRelicBag := personal
      nav := { nav with rarityOdds := odds, grabBag := shared, runState.players := [owner] } }
  return Expedition.showCustomRewards base offers

/-- PotionCmd.cs:29–53: the permission hook runs before the slot search.
    PotionReward and a paid purchase have different contracts on refusal. -/
inductive PotionProcurement where
  | added (player : Player)
  | notAllowed
  | tooFull

protected def procure (s : Expedition) (env : EffectEnv) (p : Player) (mid : ModelId) :
    Except String PotionProcurement := do
  s.checkStandardRun s.partyControlled
  unless mid.category == ModelCategory.potion.slug && (env.potionEffect mid).any (fun program =>
      !program.isOpaque && (s.partyControlled || program.verifiedResolvedPickup)) do
    throw s!"unmodeled potion reward: {mid.entry}"
  if preventsPotionProcurement env.runRelic p then return .notAllowed
  let some next := p.addPotionToFirstEmptySlot ⟨mid⟩ | return .tooFull
  return .added next

def PotionProcurement.require : PotionProcurement → Except String Player
  | .added p => .ok p
  | .notAllowed => .error "potion procurement not allowed"
  | .tooFull => .error "potion inventory is full"

end Expedition
end Sts2Model.Run
