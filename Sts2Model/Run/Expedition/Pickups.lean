import Sts2Model.Run.Expedition.Rewards

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- A resolved multiplayer pickup owns only its recipient's deck, personal bag
    and HP. Solo Expedition state must never be substituted for the other players. -/
structure MultiplayerRelicOffer where
  nav : RunNavigationState
  personal : RelicGrabBag
  recipient : DeckAcquisition
  cards : List CardInstance

/-- MassiveScroll.cs:19–46. Use the player's Rewards stream, with base encounter
    odds, upgrade rolls and direct selection (no IsCardReward flag). -/
def offerMultiplayerRelic (env : EffectEnv) (nav : RunNavigationState) (personal : RelicGrabBag)
    (pid : PlayerId) (currentHp maxHp nextId : Nat) (mid : ModelId) :
    Except String MultiplayerRelicOffer := do
  unless nav.runState.players.length > 1 do throw "relic requires multiplayer"
  let .multiplayerCardChoice count := (env.runRelic mid).pickup | throw "unsupported multiplayer pickup"
  let (nav,hp,cap,next) ← obtainRunRelicWithState env.runRelic env.upgradeSpec nav currentHp maxHp
    nextId pid mid (deferOffers := true)
  let some owner := nav.runState.players.find? (·.playerId == pid) | throw "missing multiplayer recipient"
  let streams := nav.rngsFor pid
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let pool := (← env.multiplayerRewardCards owner).map fun (id, rarity) =>
    RewardCardCandidate.mk (ModelId.mkCard id) rarity none
  let (rolled, _, rng) ← rollStandardCombatCardsCount env.upgradeSpec pool nav.runState.currentActIndex
    .regularEncounter nav.rarityOdds rng count true
  let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env pid "multiplayer" c.candidate c.upgraded
  let result ← modifyRunCards env.runRelic env.upgradeSpec owner (.reward false false false false) cards (some rng)
  let some rng := result.rewardsRng | throw "lost player Rewards RNG"
  let recipient := { owner with relics := result.relics }
  let nav := nav.setPlayerRngs pid { streams with rewards := some rng }
  let players := nav.runState.players.map fun p => if p.playerId == pid then recipient else p
  return ⟨{ nav with runState.players := players }, personal.removeRelic mid,
    ⟨recipient, owner.gold, hp, cap, freshDeckId owner.deck next⟩, result.cards⟩

def MultiplayerRelicOffer.choose (offer : MultiplayerRelicOffer) (env : EffectEnv) (slot : Option Nat) :
    Except String (RunNavigationState × DeckAcquisition) := do
  let s ← match slot with
    | none => pure offer.recipient
    | some i => do
        let some card := offer.cards[i]? | throw "multiplayer card slot out of range"
        offer.recipient.add env.runRelic env.upgradeSpec card
  let rs := offer.nav.runState
  let pid := s.owner.playerId
  let players := rs.players.map fun p => if p.playerId == pid then { s.owner with gold := s.gold } else p
  let passed := offer.cards.zipIdx.filterMap fun (card,i) =>
    if slot == some i then none
    else some (RunHistoryEntryEx.cardChoice rs.currentActIndex rs.totalFloors pid card.modelId false)
  return ({ offer.nav with runState.players := players, relicCardHistory := offer.nav.relicCardHistory ++ passed }, s)

private def potionSource (env : EffectEnv) (s : Expedition) : Option RunPotionSource :=
  s.standardRewardPools.map fun pool => ⟨pool.potions, fun mid => (env.potionEffect mid).any (!·.isOpaque)⟩

protected def addPickupCards (env : EffectEnv) (s : Expedition) (cards : List CardInstance) :
    Except String Expedition := do
  let state := s.deckState (← s.singlePlayer)
  return s.commitDeck (← state.addBatch env.runRelic env.upgradeSpec cards)

/-- Bundles fire per-card pickup effects, unlike a single batch. -/
protected def addBundleCards (env : EffectEnv) (s : Expedition) (cards : List CardInstance) :
    Except String Expedition := do
  let mut state := s.deckState (← s.singlePlayer)
  for card in cards do
    state ← state.add env.runRelic env.upgradeSpec card
  return s.commitDeck state

protected def pickGrid (env : EffectEnv) (s : Expedition) (cards : List CardInstance)
    (slots : List Nat) : Except String Expedition := do
  unless slots.eraseDups.length == slots.length do throw "duplicate grid selection"
  let picked ← slots.mapM fun i => cards[i]?.elim (.error "grid slot out of range") .ok
  Expedition.addBundleCards env s picked

/-- ScrollBoxes.cs:69–103: direct bundles lack IsCardReward. Only the designated
    character rolls for a triple, which does not reserve any ordinary card ID. -/
private def generateCardBundles (env : EffectEnv) (s : Expedition) (bonusCharacter : ModelId)
    (bonusCard : String) : Except String Expedition := do
  let p ← s.singlePlayer
  let streams := s.nav.rngsFor p.playerId
  let some startRng := streams.rewards | throw "missing player Rewards RNG"
  let some pool := s.standardRewardPools | throw "missing card pools for bundles"
  let commons := pool.cards.filter (·.rarity == .common)
  let uncommons := pool.cards.filter (·.rarity == .uncommon)
  let mut rng := startRng
  let mut used : List ModelId := []
  let mut bundles : List (List CardInstance) := []
  for _ in [:2] do
    if p.characterId == bonusCharacter then
      let (roll, next) := rng.nextInt 100
      rng := next
      if roll == 0 then
        let some raw := env.cardFactory bonusCard p.playerId 0 | throw s!"unknown bundle card: {bonusCard}"
        unless (env.cardEffect raw).any (!·.isOpaque) do throw s!"unmodeled bundle card: {bonusCard}"
        bundles := bundles ++ [List.replicate 3 { raw with isCanonical := false, ownerId := p.playerId }]
        continue
    let available := fun (cards : List RewardCardCandidate) =>
      if used.isEmpty then cards else cards.filter fun c => !used.contains c.modelId
    let (pair, next) ← sampleDistinctCards (available commons) 2 rng
    let (third, next) ← sampleDistinctCards (available uncommons) 1 next
    rng := next
    let cards ← (pair ++ third).mapM fun c => Expedition.materializeOfferedCard env p.playerId "relic" c
    used := cards.map (·.modelId)
    bundles := bundles ++ [cards]
  let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some rng }
  return { s with nav, phase := .relicBundleChoice bundles s.phase }

/-- CardFactory uses reward hooks but not the IsCardReward flag for direct Choose-a-Card screens. -/
private def generatePickupCards (env : EffectEnv) (s : Expedition) (kind : GeneratedDeckPickup) :
    Except String Expedition := do
  let p ← s.singlePlayer
  let streams := s.nav.rngsFor p.playerId
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let some pool := s.standardRewardPools | throw "missing card pools for generated pickup"
  let (rolled, next) ← match kind with
    | .chooseColorless => do
      let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec pool.colorlessCards
        s.nav.runState.currentActIndex .regularEncounter s.nav.rarityOdds rng 2 true
      pure (cards, next)
    | .singleRare | .chooseRare _ =>
      rollUniformCards pool.cards .rare (if kind == .singleRare then 1 else 3) rng
  let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "relic" c.candidate c.upgraded
  let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false false false false) cards (some next)
  let some finalRng := result.rewardsRng | throw "lost player Rewards RNG"
  let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some finalRng }
  let base := { s with nav := { nav with runState.players := [{ p with relics := result.relics }] } }
  match kind with
  | .singleRare => Expedition.addPickupCards env base result.cards
  | .chooseRare extra => return { base with phase := .relicCardChoice result.cards (some extra) s.phase }
  | .chooseColorless => return { base with phase := .relicCardChoice result.cards none s.phase }

protected def settlePickupChoice (env : EffectEnv) (s : Expedition) (cards : List CardInstance)
    (extra : Option String) (slot : Option Nat) : Except String Expedition := do
  let p ← s.singlePlayer
  let picked ← slot.mapM fun i => cards[i]?.elim (.error "relic card slot out of range") .ok
  let curse ← extra.mapM fun entry => do
    let some card := env.cardFactory entry p.playerId 0 | throw s!"unknown extra pickup card: {entry}"
    unless (env.cardEffect card).any (!·.isOpaque) do throw s!"unmodeled extra pickup card: {entry}"
    return card
  let next ← Expedition.addPickupCards env s (picked.toList ++ curse.toList)
  let rs := s.nav.runState
  let history := cards.zipIdx.filterMap fun (card, i) =>
    if some i == slot then none else
      some (RunHistoryEntryEx.cardChoice rs.currentActIndex rs.totalFloors p.playerId card.modelId false)
  return { next with nav.relicCardHistory := next.nav.relicCardHistory ++ history }

/-- SeaGlass.cs:69–84: three separate factory calls, hence three separate modifier passes. -/
private def generateCardGrid (env : EffectEnv) (s : Expedition) (character : ModelId) (count : Nat) :
    Except String Expedition := do
  let p ← s.singlePlayer
  let pools ← Expedition.classCandidates env p character
  let streams := s.nav.rngsFor p.playerId
  let some start := streams.rewards | throw "missing player Rewards RNG"
  let mut rng := start
  let mut owner := p
  let mut grid := []
  for rarity in [CardRarity.common, .uncommon, .rare] do
    let (rolled, next) ← sampleDistinctCards (pools.filter (·.rarity == rarity)) count rng
    let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "grid" c
    let result ← modifyRunCards env.runRelic env.upgradeSpec owner (.reward false false false false) cards (some next)
    let some after := result.rewardsRng | throw "lost player Rewards RNG"
    rng := after
    owner := { owner with relics := result.relics }
    grid := grid ++ result.cards
  let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some rng }
  return { s with nav := { nav with runState.players := [owner] }, phase := .relicCardGrid grid s.phase }

/-- Kaleidoscope.cs:29–49 generates singles, then populates two manually supplied CardRewards. -/
private def offerMixedClassRewards (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← s.singlePlayer
  let streams := s.nav.rngsFor p.playerId
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let some nc := streams.nonCombatGeneration | throw "missing player NonCombatGeneration RNG"
  let others := (env.unlockedClasses p).filter (· != p.characterId)
  let pools ← (others.mergeSort (fun a b => decide (a.entry ≤ b.entry))).mapM (Expedition.classCandidates env p)
  let finish := fun (rolled : RolledRewardCard) (next : Rng) => do
    let card ← Expedition.materializeOfferedCard env p.playerId "reward" rolled.candidate rolled.upgraded
    let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false false false false) [card] (some next)
    let [card] := result.cards | throw "expected one generated card"
    let some stream := result.rewardsRng | throw "lost player Rewards RNG"
    pure (card, stream)
  let (groups, nc', rng') ← rollMixedClassRewards env.upgradeSpec pools s.nav.runState.currentActIndex
    s.nav.rarityOdds nc rng finish
  let offers := groups.map fun cards => ExpeditionReward.independent (.cards cards)
  let (populated, relics, next) ← Expedition.populateCardRewards env.runRelic env.upgradeSpec p offers (some rng')
  let nav := s.nav.setPlayerRngs p.playerId { streams with nonCombatGeneration := some nc', rewards := next }
  return Expedition.showCustomRewards { s with nav := { nav with runState.players := [{ p with relics }] } } populated

protected def pickupCardFactory (env : EffectEnv) : CardFactory := fun entry owner id => do
  let card ← env.cardFactory entry owner id
  guard ((env.cardEffect card).any (!·.isOpaque))
  return card

private def acquireRelic (env : EffectEnv) (s : Expedition) (pid : PlayerId) (mid : ModelId)
    (selected : Option (List CardInstanceId)) (deferOffers isWax : Bool)
    (initialData : InternalData := InternalData.empty) : Except String Expedition := do
  let pBefore ← s.singlePlayer
  let behavior := env.runRelic mid
  let factory := Expedition.pickupCardFactory env
  -- DollysMirror.cs:18 and CardSelectCmd.cs:591–611: FromDeckGeneric
  -- returns a singleton without asking the player to confirm it.
  let selected := if behavior.pickup == .duplicateDeckCard && selected.isNone then
      match pBefore.deck.filter (·.cardType != .quest) with
      | [only] => some [only.instanceId]
      | _ => none
    else selected
  -- Map relics consult the native party size and the owner's original slot.
  let context := match behavior.pickup with
    | .markCombatRooms .. | .replacePath .. =>
      { s.nav with runState.players := s.companions.insertIdx s.playerSlot pBefore }
    | _ => s.nav
  let (nav, nextHp, nextMaxHp, nextCardId) ←
    obtainRunRelicWithState env.runRelic env.upgradeSpec context s.currentHp s.maxHp s.nextInstanceId pid mid selected
      (some env.behaviorReg) factory (potionSource env s) (env.transformationPool false (!s.companions.isEmpty))
      deferOffers isWax initialData
  let nav := { nav with runState.players := nav.runState.players.filter (·.playerId == pid) }
  let personalAfter :=
    let bag0 := if behavior.stackable then s.personalRelicBag
      else s.personalRelicBag.map (·.removeRelic mid)
    match behavior.pickup with
    | .replaceStarterRelic upgrades fallback =>
        match pBefore.relics.find? (·.rarity == .starter) with
        | none => bag0
        | some orig =>
            let repMid := ModelId.mkRelic ((upgrades.lookup orig.modelId.entry).getD fallback)
            if (env.runRelic repMid).stackable then bag0 else bag0.map (·.removeRelic repMid)
    | _ => bag0
  let base : Expedition :=
    { s with
      nav := nav
      currentHp := nextHp
      maxHp := nextMaxHp
      nextInstanceId := nextCardId
      personalRelicBag := personalAfter }
  if nextHp == 0 && s.currentHp > 0 then return { base with phase := .terminal .defeat, rewards := [] }
  if behavior.cardModifier != .none then return ← base.notifyCardRewards env pBefore.relics.length
  return base

protected def drawRelic (s : Expedition) (pid : PlayerId) : Except String (ModelId × Expedition) := do
  let streams := s.nav.rngsFor pid
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let (mid, shared, personal, next) := Expedition.pullRewardRelic s s.nav.grabBag s.personalRelicBag rng
  let nav := s.nav.setPlayerRngs pid { streams with rewards := some next }
  return (mid, { s with nav := { nav with grabBag := shared }, personalRelicBag := personal })

protected def grantSampledCards (env : EffectEnv) (s : Expedition) (pid : PlayerId)
    (pool : List String) (draws : Nat) (extra : List String) : Except String Expedition := do
  let streams := s.nav.rngsFor pid
  let some rng := streams.nonCombatGeneration | throw "missing player NonCombatGeneration RNG"
  let candidates := pool.map fun id => RewardCardCandidate.mk (ModelId.mkCard id) .curse none
  let (picked, next) ← sampleDistinctCards candidates draws rng
  let cards ← (picked.map (·.modelId.entry) ++ extra).mapM fun id =>
    (Expedition.pickupCardFactory env id pid 0).elim (.error s!"unknown granted card: {id}") .ok
  let nav := s.nav.setPlayerRngs pid { streams with nonCombatGeneration := some next }
  Expedition.addBundleCards env { s with nav } cards

protected def applyRelicPickupWithCustomRewards (env : EffectEnv) (s : Expedition)
    (pid : PlayerId) (mid : ModelId) (selected : Option (List CardInstanceId))
    (payload : Option ModelId := none) (isWax : Bool := false)
    (initialData : InternalData := InternalData.empty) : Except String Expedition := do
  if let .multiplayerCardChoice _ := (env.runRelic mid).pickup then
    let some personal := s.personalRelicBag | throw "missing personal relic bag"
    let rs := s.eventContext
    unless rs.players.length > 1 do throw "relic requires multiplayer"
    let offer ← offerMultiplayerRelic env { s.nav with runState := rs } personal pid
      s.currentHp s.maxHp s.nextInstanceId mid
    return { s with
      nav := { offer.nav with runState.players := [offer.recipient.owner] }
      personalRelicBag := some offer.personal, nextInstanceId := offer.recipient.nextId
      phase := .relicCardChoice offer.cards none s.phase }
  let base ← acquireRelic env s pid mid selected true isWax initialData
  if base.phase == .terminal .defeat then return base
  let factory := Expedition.pickupCardFactory env
  match (env.runRelic mid).pickup with
  | .pullRelicsThenBasics count basics => do
      let p ← base.singlePlayer
      let some (strike, defend) := basics.lookup p.characterId.entry | throw "missing character basics"
      let mut cur := base
      for _ in [:count] do
        let (id, next) ← Expedition.drawRelic cur pid
        cur ← acquireRelic env next pid id none false false
        if cur.phase == .terminal .defeat then return cur
      let cards ← [strike, defend].mapM fun id =>
        (factory id pid 0).elim (.error s!"unknown basic: {id}") .ok
      Expedition.addBundleCards env cur cards
  | .waxRelics count _ => do
      let mut cur := base
      let mut offers := []
      for _ in [:count] do
        let (id, next) ← Expedition.drawRelic cur pid
        cur := next
        offers := ExpeditionReward.independent (.waxRelic id) :: offers
      return Expedition.showCustomRewards cur offers.reverse
  | .requiredRelicsThenCurse solo party count curses => do
      let pool := if s.companions.isEmpty then solo else party
      let p ← base.singlePlayer
      let streams := base.nav.rngsFor pid
      let some rng := streams.nonCombatGeneration | throw "missing player NonCombatGeneration RNG"
      let valid ← (pool.map ModelId.mkRelic).filterM (env.eligibleStartingRelic p)
      let (shuffled, next) := Rng.unstableShuffle valid rng
      let nav := base.nav.setPlayerRngs pid { streams with nonCombatGeneration := some next }
      let offers := (shuffled.take count).map fun id => ExpeditionReward.independent (.relic id)
      return Expedition.showCustomRewards { base with nav } offers (some curses)
  | .offerRewards specs | .grantCardAndOfferRewards _ specs => Expedition.offerRunRewards env base specs
  | .generatedDeck kind => generatePickupCards env base kind
  | .cardBundles character card => generateCardBundles env base character card
  | .classCardGrid count => do
      let some id := payload | throw "missing card grid character"
      generateCardGrid env base id count
  | .mixedClassRewards => offerMixedClassRewards env base
  | .upgradedClassCard targets => do
      let some id := payload | throw "missing resolved ancient card"
      let p ← base.singlePlayer
      unless targets.contains (p.characterId.entry, id.entry) && id == ModelId.mkCard id.entry do
        throw "invalid resolved ancient card"
      let some card := factory id.entry pid 0 | throw s!"unknown ancient card: {id.entry}"
      Expedition.addBundleCards env base [← upgradeCardWith env.upgradeSpec card]
  | .sampleThenGrant pool draws entry copies =>
      Expedition.grantSampledCards env base pid pool draws (List.replicate copies entry)
  | .tryPotionAndGrant potion entry => do
      let id := ModelId.mkPotion potion
      unless (env.potionEffect id).any (!·.isOpaque) do throw s!"unknown granted potion: {potion}"
      let some card := factory entry pid 0 | throw s!"unknown granted card: {entry}"
      let p ← base.singlePlayer
      let p := if preventsPotionProcurement env.runRelic p then p
        else (p.addPotionToFirstEmptySlot ⟨id⟩).getD p  -- PotionCmd.cs:29–55: refusal does not cancel the curse.
      Expedition.addBundleCards env { base with nav.runState.players := [p] } [card]
  | _ => pure base

end Expedition
end Sts2Model.Run
