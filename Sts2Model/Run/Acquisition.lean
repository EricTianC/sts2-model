/- Relic pickup and evolution, victory dispatch, and map regeneration after path replacement. -/
import Sts2Model.Run.Acquisition.DeckEffects
import Sts2Model.Run.MapFinalization
import Sts2Model.Run.Rewards

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

private def upgradeRandomDeck (lookup : CardUpgradeLookup) (cardType : Option CardType)
    (count : Nat) (deck : List CardInstance) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let some parent := rng | throw "missing player non-combat generation RNG"
  let eligible := deck.filter fun c => cardType.all (· == c.cardType) && Command.canOfferCardUpgradeWith lookup c
  let (ids, next) := stableUpgradeTargets eligible count parent
  return (← upgradeDeckInstances lookup deck ids, some next)

/-- Permanent upgrades and in-place replacements after victory, before rolling rewards
    (`WarHammer.cs:19–33`, `SwordOfStone.cs:40–51`, `RelicCmd.cs:74–82`).
    Use the player's live stream, including any changes during the battle. -/
def applyVictoryRelics (runRelics : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (room : RoomType) (initial : DeckAcquisition) (rewards : Option Rng) :
    Except String (DeckAcquisition × Option Rng) := do
  if !initial.owner.isActiveForHooks then return (initial, rewards)
  let mut acc := initial
  let mut stream := rewards
  for i in [:initial.owner.relics.length] do
    let mut owner := acc.owner
    let some r := owner.relics[i]? | throw "lost victory listener"
    if r.isMelted then continue
    let behavior := runRelics r.modelId
    -- WongosMysteryTicket.cs:72–111: CombatsFinished continues after redemption.
    if let some (.afterCombats ..) := behavior.combatRelicBonus then
      owner := { owner with relics := owner.relics.set i { r with counter := r.counter + 1 } }
    match behavior.pickup with
    | .waxRelics count interval => owner := advanceWax owner i count interval r
    | .storeDeckCards _ =>
        if acc.hp > 0 then
          let (result, next) ← returnStoredDeckCard runRelics lookup factory acc i stream
          acc := result
          stream := next
          owner := result.owner
    | _ => pure ()
    if let some (target, threshold, replacement) := behavior.replaceOnVictory then
      if room == target then
        let counter := r.counter + 1
        let updated ← if counter < threshold then pure { r with counter } else do
          let next := runRelics replacement
          let some rarity := next.rarity | throw s!"unknown replacement relic: {replacement.entry}"
          unless next.pickup == .none do throw s!"unsupported replacement pickup: {replacement.entry}"
          pure { modelId := replacement, rarity, counter := next.initialCounter }
        owner := { owner with relics := owner.relics.set i updated }
    if let some (target, count) := behavior.upgradeDeckOnVictory then
      if room == target then
        let (deck, next) ← upgradeRandomDeck lookup none count owner.deck owner.nonCombatGenerationRng
        owner := { owner with deck, nonCombatGenerationRng := next }
    if let some (target, every) := behavior.upgradeDeckEveryNCombats then
      if room == target && every > 0 then
        let seen := r.counter + 1
        owner := { owner with relics := owner.relics.set i { r with counter := seen } }
        if seen % Int.ofNat every == 0 then
          let some generation := owner.nonCombatGenerationRng | throw "missing player non-combat generation RNG"
          let eligible := owner.deck.filter (Command.canOfferCardUpgradeWith lookup)
          let (picked?, next) := generation.nextItem eligible
          let deck ← match picked? with
            | none => pure owner.deck
            | some card => upgradeDeckInstances lookup owner.deck [card.instanceId]
          owner := { owner with deck, nonCombatGenerationRng := some next }
    acc := { acc with owner }
  return (acc, stream)

private def resolvePickupCards (kind : DeckEnchantment) (amount : Int) (selection : DeckSelection)
    (deck : List CardInstance) (selected : Option (List CardInstanceId)) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let enchant := kind.applyToDeckCard amount
  let enchantAll (next : Option Rng) : Except String (List CardInstance × Option Rng) := do
    unless selected.isNone do throw "unexpected deck enchantment selection"
    let deck ← deck.mapM fun c => if kind.canEnchant c then enchant c else pure c
    return (deck, next)
  let resolveRange (min max : Nat) (candidates : List CardInstance) (next : Option Rng) :
      Except String (List CardInstance × Option Rng) := do
    if candidates.length ≤ min then return ← enchantAll next
    let some ids := selected | throw "missing deck enchantment selection"
    unless min ≤ ids.length && ids.length ≤ max && ids.eraseDups.length == ids.length do
      throw "invalid deck enchantment selection"
    -- `FromDeckForEnchantment` returns the submitted instances in selection order.
    let deck ← ids.foldlM (fun current id => do
      let some card := candidates.find? (·.instanceId == id) | throw "invalid deck enchantment selection"
      let updated ← enchant card
      return current.set (current.findIdx (·.instanceId == id)) updated) deck
    return (deck, next)
  match selection with
  | .all => enchantAll rng
  | .basicTag tag =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let deck ← deck.mapM fun c =>
        if c.rarity == .basic && c.hasTag tag && kind.canEnchant c then enchant c else pure c
      return (deck, rng)
  | .random count =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let some parent := rng | throw "missing player non-combat generation RNG"
      let candidates := deck.zipIdx.filter (fun (c, _) => kind.canEnchant c)
      let (shuffled, next) := Rng.unstableShuffle candidates parent
      let deck ← (shuffled.take count).foldlM (fun current (c, index) => do
        let updated ← enchant c
        pure (current.set index updated)) deck
      return (deck, some next)
  | .range min max =>
      let candidates := deck.filter (kind.canEnchant ·)
      resolveRange min max candidates rng
  | .shuffledRange min max =>
      let some parent := rng | throw "missing player non-combat generation RNG"
      let candidates := deck.filter (kind.canEnchant ·)
      let (_, next) := Rng.unstableShuffle candidates parent
      resolveRange min max candidates (some next)

private def duplicateDeckCardPickup (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (s : DeckAcquisition) (selected : Option (List CardInstanceId)) : Except String DeckAcquisition := do
  let eligible := s.owner.deck.filter (·.cardType != .quest)
  if eligible.isEmpty then
    unless selected.isNone || selected == some [] do throw "unexpected deck duplicate selection"
    return s
  let some [cid] := selected | throw "missing or invalid deck duplicate selection"
  let some src := eligible.find? (·.instanceId == cid) | throw "invalid deck duplicate selection"
  -- Dolly's Mirror calls Add without clonedBy, unlike an AfterCardChangedPiles clone.
  let ready := { s with nextId := freshDeckId s.owner.deck s.nextId }
  ready.add reg lookup src

private def finishPickupGold (reg : RunRelicRegistry) (nav : RunNavigationState) (s : DeckAcquisition)
    (amount : Nat) : RunNavigationState × Player × Nat × Nat × CardInstanceId :=
  let (gained, hp, maxHp) := applyRunGoldGain reg s.owner amount s.hp s.maxHp
  ({ nav with runState.gold := s.gold + gained }, s.owner, hp, maxHp, s.nextId)

private def grantDeckCards (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (behaviors : Option (CombatState → BehaviorRegistry))
    (nav : RunNavigationState) (mid : ModelId) (s : DeckAcquisition) (entry : String) (count : Nat)
    (effect : DeckGrantEffect) (selected : Option (List CardInstanceId)) :
    Except String (RunNavigationState × Player × Nat × Nat × CardInstanceId) := do
  unless nav.runState.players.length == 1 do throw s!"unsupported multiplayer deck grant for {mid.entry}"
  let mut acc := { s with nextId := freshDeckId s.owner.deck s.nextId }
  if let .removeFirst n := effect then
    let deck ← removeSelectedCards acc.owner.deck n selected
    acc := { acc with owner.deck := deck }
  else unless selected.isNone do throw "unexpected deck grant selection"
  if let .loseMaxHpFirst amount := effect then
    acc ← loseRunMaxHp behaviors nav.runState acc amount
    -- `CardPileCmd.Add` rejects a dead owner.
    if acc.hp == 0 then return ({ nav with runState.gold := acc.gold }, acc.owner, acc.hp, acc.maxHp, acc.nextId)
  for _ in [:count] do
    let some card := factory entry acc.owner.playerId acc.nextId | throw s!"unknown granted card: {entry}"
    acc ← acc.add reg lookup card
  if let .gainGoldAfter amount := effect then return finishPickupGold reg nav acc amount
  return ({ nav with runState.gold := acc.gold }, acc.owner, acc.hp, acc.maxHp, acc.nextId)

private def buildFixedTransformCard (lookup : CardUpgradeLookup) (factory : CardFactory)
    (pid : PlayerId) (nextId : CardInstanceId) (src : CardInstance)
    (entry : String) (requireCompat : Bool) : Except String CardInstance := do
  let some card := factory entry pid nextId | throw s!"unknown transformation card: {entry}"
  let card ← if src.upgradeLevel > 0 && (!requireCompat || Command.canOfferCardUpgradeWith lookup card) then
    Command.upgradeCardWith lookup card else pure card
  match src.enchantment with
  | none => pure card
  | some ench =>
      let some kind := DeckEnchantment.fromModelId ench.modelId
        | throw s!"unsupported transformation enchantment: {ench.modelId.entry}"
      if requireCompat && !kind.canEnchant card false then pure card
      else kind.applyToCard ench.amount card false

/-- CardCmd.cs:378–458. Allocate replacements in request order, remove the originals,
    then append in order of their indices at removal. Individual calls settle immediately. -/
private def transformDeckCards (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (pool : Player → CardInstance → Except String (List String))
    (nav : RunNavigationState) (s : DeckAcquisition) (selection : TransformSelection)
    (selected : Option (List CardInstanceId)) : Except String (RunNavigationState × DeckAcquisition) := do
  let pid := s.owner.playerId
  let ids ← transformTargets s.owner.deck selection selected
  if ids.isEmpty then return (nav, s)
  let streams := nav.rngsFor pid
  let needsRng := match selection with
    | .chosenToCard .. | .firstTranscendence .. | .allByModel .. => false
    | _ => true
  let mut rng? := streams.transformations
  if needsRng && rng?.isNone then throw "missing player Transformations RNG"
  let mut historyRev : List RunHistoryEntryEx := []
  let mut acc := { s with nextId := freshDeckId s.owner.deck s.nextId }
  let groups := match selection with
    | .chosen .. => ids.map List.singleton
    | _ => [ids]
  for group in groups do
    let mut batchRev : List (Nat × ModelId × CardInstance) := []
    for id in group do
      let some i := acc.owner.deck.findIdx? (·.instanceId == id) | throw "missing transformation target"
      let some src := acc.owner.deck[i]? | throw "invalid deck index"
      unless src.isRemovable && src.ownerId == pid do throw "invalid transformation target"
      let card ← match selection with
        | .chosenToCard entry _ =>
            buildFixedTransformCard lookup factory pid acc.nextId src entry true
        | .firstTranscendence pairs =>
            let some entry := pairs.lookup src.modelId.entry
              | throw s!"missing transcendence target: {src.modelId.entry}"
            buildFixedTransformCard lookup factory pid acc.nextId src entry false
        | .allByModel _ toEntry preserveUpgrades =>
            let some raw := factory toEntry pid acc.nextId | throw s!"unknown transformation card: {toEntry}"
            if preserveUpgrades && src.upgradeLevel > 0 then Command.upgradeCardWith lookup raw else pure raw
        | _ => do
            let some stream := rng? | throw "missing player Transformations RNG"
            let (some entry, next) := stream.nextItem (← pool acc.owner src) | throw "empty transformation pool"
            let some card := factory entry pid acc.nextId | throw s!"unknown transformation card: {entry}"
            rng? := some next
            match selection with
            | .chosen _ true => Command.upgradeCardWith lookup card
            | _ => pure card
      batchRev := (i, src.modelId, card) :: batchRev
      acc := { acc with owner.deck := acc.owner.deck.eraseIdx i }
    -- Equal removal indices must retain request order in the stable sort.
    for (_, original, card) in batchRev.reverse.mergeSort (fun a b => a.1 ≤ b.1) do
      acc ← acc.add reg lookup card
      historyRev := .cardTransformation nav.runState.currentActIndex nav.runState.totalFloors
        pid original card.modelId :: historyRev
  let nav' := if needsRng then nav.setPlayerRngs pid { streams with transformations := rng? } else nav
  return ({ nav' with relicCardHistory := nav.relicCardHistory ++ historyRev.reverse }, acc)

/-- The native out-of-combat pool includes potions not eligible for in-combat generation. -/
structure RunPotionSource where
  pool : List RewardPotionCandidate
  modeled : ModelId → Bool

private def stockPotions (reg : RunRelicRegistry) (p : Player) (source : Option RunPotionSource)
    (rng : Option Rng) (slots count : Nat) (newSlotsOnly : Bool) : Except String (Player × Rng) := do
  let some source := source | throw "missing out-of-combat potion pool"
  let some stream := rng | throw "missing player NonCombatGeneration RNG"
  -- Generate the whole batch before trying to procure any potion, even if blocked or full.
  let (batch, next) ← rollDistinctPotions source.pool count stream
  let mut owner := { p with potions := p.potions ++ List.replicate slots none }
  if preventsPotionProcurement reg p then return (owner, next)
  for candidate in batch, i in [:count] do
    unless source.modeled candidate.modelId do throw s!"unknown generated potion: {candidate.modelId.entry}"
    let potion : PotionInstance := ⟨candidate.modelId⟩
    if newSlotsOnly then
      owner := { owner with potions := owner.potions.set (p.potions.length + i) (some potion) }
    else if let some filled := owner.addPotionToFirstEmptySlot potion then
      owner := filled
  return (owner, next)

/-- The removal screen filters before auto-selection. Stable ordinal sorting retains
    the submitted order among copies of the same model (`CardSelectCmd.cs:573–611`). -/
private def storeDeckCards (lookup : CardUpgradeLookup) (owner : Player) (hp count : Nat)
    (selected : Option (List CardInstanceId)) : Except String (List CardInstance × List CardInstance) := do
  let candidates ← if hp == 0 then pure [] else owner.deck.filterM fun card => do
    if !card.isRemovable then return false
    let some spec := lookup card.modelId.entry | throw s!"unknown deck card: {card.modelId.entry}"
    return card.upgradeLevel < spec.maxUpgradeLevel
  let ids ← selectDeckInstances (candidates.map (·.instanceId)) count selected
  let cards ← ids.mapM fun id => do
    let some card := candidates.find? (·.instanceId == id) | throw "missing stored deck card"
    return card
  return (owner.deck.filter (fun c => !ids.contains c.instanceId),
          cards.mergeSort (fun a b => decide (a.modelId.entry ≤ b.modelId.entry)))

/-- ModifyGeneratedMapLate, AfterMapGenerated, then RemoveStaleVisitedMapCoords.
    Revalidate map annotations only in the acquisition act, including an
    immediate path replacement on pickup (`FurCoat.cs:76–86`). -/
private def finishGeneratedMap (nav : RunNavigationState) (reg : RunRelicRegistry) :
    Except String RunNavigationState := do
  let m := nav.actMap
  let mut updated := nav
  for p in nav.runState.players do
    if !p.isActiveForHooks then continue
    for r in p.relics do
      if r.isMelted then continue
      if let .markCombatRooms count := (reg r.modelId).pickup then
        if nav.markedCombats.any (fun m => m.owner == p.playerId && m.relic == r.modelId &&
            m.actIndex == nav.runState.currentActIndex) then
          updated ← markCombatRooms updated p.playerId r.modelId count
  let (players, marked) := attachSpoilsMapToActMap nav.runState.players updated.actMap nav.runState.currentActIndex
  let visited := nav.visited.filter fun c => (m.getPoint c).isSome
  return { updated with
    visited, currentCoord := ActMap.lastCoord m.startPoint visited
    runState.players := players, actMap := marked }

/-- RunState.cs:576–603 visits all permanent decks before relics, then modifiers.
    Every matching quest creates the same map; only the last path relic survives. -/
def RunNavigationState.mapReplacements (nav : RunNavigationState) (reg : RunRelicRegistry) :
    Bool × Option (List MapPointType) := Id.run do
  let index := nav.runState.currentActIndex
  let players := nav.runState.players
  let quest := players.any fun p =>
    p.isActiveForHooks && p.deck.any fun c => c.spoilsMapQuest.any (·.actIndex == index)
  let mut route := none
  if nav.eventOnlyAct == some index then
    let multi := players.length > 1
    for p in players do
      if !p.isActiveForHooks then continue
      for r in p.relics do
        if r.isMelted then continue
        if let .replacePath solo party := (reg r.modelId).pickup then
          route := some (if multi then party else solo)
  return (quest, route)

/-- The quest replacement has its own RNG and skips StandardActMap's final
    geometric passes. A count modifier only rebuilds it if no path relic won. -/
def RunNavigationState.applyGeneratedMapHooks (nav : RunNavigationState)
    (reg : RunRelicRegistry) (spec : StandardMapSpec) (moreElites : Bool)
    (replacements : Bool × Option (List MapPointType) := nav.mapReplacements reg)
    (overrideCounts : Option (ActMap → MapTypeOverride) := none) :
    Except String (RunNavigationState × Option Rng) := do
  let (quest, route) := replacements
  let mut m := nav.actMap
  let mut questRng := none
  if quest then
    let generate := fun counts => do
      let raw ← StandardMap.generateHourglass nav.runState.rngSet.seed spec
        (nav.runState.players.length > 1) moreElites counts
      StandardMap.finishHourglass raw
    let (base, rng) ← generate none
    let (pruned, rng) ← match route, overrideCounts with
      | none, some modify => generate (some (modify base))
      | _, _ => pure (base, rng)
    m := pruned
    questRng := some rng
  if let some path := route then m := linearActMap path
  return (← finishGeneratedMap { nav with actMap := m } reg, questRng)

/-- Obtain a resolved run relic and apply its pickup program to the owning player's permanent deck,
    gold, max HP / heal, or potion slots, returning `(nav, currentHp, maxHp, nextCardId)`. -/
def obtainRunRelicWithState (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup)
    (nav : RunNavigationState) (currentHp maxHp : Nat) (nextCardId : CardInstanceId)
    (pid : PlayerId) (mid : ModelId) (selected : Option (List CardInstanceId) := none)
    (behaviors : Option (CombatState → BehaviorRegistry) := none)
    (cardFactory : CardFactory := fun _ _ _ => none) (potionSource : Option RunPotionSource := none)
    (transformPool : Player → CardInstance → Except String (List String) :=
      fun _ _ => .error "missing transformation pool") (deferOffers : Bool := false) (isWax : Bool := false)
    (initialData : InternalData := InternalData.empty) :
    Except String (RunNavigationState × Nat × Nat × CardInstanceId) := do
  let beh := runRelics mid
  match beh.pickup with
  | .generatedDeck _ | .cardBundles .. | .offerRewards _ | .grantCardAndOfferRewards ..
  | .classCardGrid .. | .mixedClassRewards | .upgradedClassCard .. | .sampleThenGrant ..
  | .multiplayerCardChoice _ | .tryPotionAndGrant .. | .pullRelicsThenBasics .. | .waxRelics .. | .requiredRelicsThenCurse .. =>
    unless deferOffers do throw "relic offer requires Expedition"
  | _ => pure ()
  let some rarity := beh.rarity | throw s!"unsupported relic obtain: {mid.entry}"
  let some owner := nav.runState.players.find? (·.playerId == pid) | throw s!"unknown relic recipient: {pid}"
  let relic : RelicInstance := { modelId := mid, rarity, counter := beh.initialCounter, isWax, internalData := initialData }
  let (owner, relic, nextCardId) ← match beh.pickup with
    | .replacePath .. =>
        -- GoldenCompass.cs:31–36 saves the acquisition act on the owner's relic.
        -- The replacement map below is shared; the saved property is not.
        pure (owner, { relic with counter := Int.ofNat nav.runState.currentActIndex }, nextCardId)
    | .storeDeckCards count => do
        let (deck, storedCards) ← storeDeckCards upgradeSpec owner currentHp count selected
        pure ({ owner with deck }, { relic with storedCards, counter := Int.ofNat storedCards.length },
              freshDeckId owner.deck nextCardId)
    | .initWuppy defaultMaxHp =>
        let maxHpVal := relic.internalData.getNatD InternalKey.wuppyMaxHp defaultMaxHp
        let relic' := { relic with
          counter := Int.ofNat maxHpVal
          internalData := relic.internalData.setNatNonZero InternalKey.wuppyMaxHp maxHpVal }
        pure (owner, relic', nextCardId)
    | _ => pure (owner, relic, nextCardId)
  let owner := { owner with relics := owner.relics ++ [relic] }
  let nav := if beh.stackable then nav else { nav with grabBag := nav.grabBag.removeRelic mid }
  let rngs := nav.rngsFor pid
  let (owner, currentHp, maxHp) ← match beh.pickup with
    | .upgradeRandomDeckCards _ _ (loss + 1) =>
        applyRunDamage behaviors nav.runState owner currentHp maxHp (loss + 1) DamageProps.nonCardHpLoss
    | _ => pure (owner, currentHp, maxHp)
  let (deck, next) ← match beh.pickup with
    | .enchantDeck kind amount selection =>
        resolvePickupCards kind amount selection owner.deck selected rngs.nonCombatGeneration
    | .upgradeRandomDeckCards cardType count _ => do
        unless selected.isNone do throw "unexpected deck upgrade selection"
        upgradeRandomDeck upgradeSpec cardType count owner.deck rngs.nonCombatGeneration
    | .upgradeDeckCards count => do
        let eligible := owner.deck.filter (Command.canOfferCardUpgradeWith upgradeSpec)
        let ids ← selectDeckInstances (eligible.map (·.instanceId)) count selected
        pure (← upgradeDeckInstances upgradeSpec owner.deck ids, rngs.nonCombatGeneration)
    | .upgradeLastBasic tags => do
        unless selected.isNone do throw "unexpected deck upgrade selection"
        let ids := tags.filterMap fun tag =>
          owner.deck.foldl (fun last c =>
            if c.rarity == .basic && c.hasTag tag then some c.instanceId else last) none
        pure (← upgradeDeckInstances upgradeSpec owner.deck ids, rngs.nonCombatGeneration)
    | .removeDeckCards count _ => do
        pure (← removeSelectedCards owner.deck count selected, rngs.nonCombatGeneration)
    | .duplicateDeckCard | .grantDeckCards .. | .grantCardAndOfferRewards .. | .transformDeck ..
    | .storeDeckCards _ =>
        pure (owner.deck, rngs.nonCombatGeneration)
    | _ => do
        unless selected.isNone do throw "unexpected deck enchantment selection"
        pure (owner.deck, rngs.nonCombatGeneration)
  let nav := if next.isSome then nav.setPlayerRngs pid { rngs with nonCombatGeneration := next } else nav
  let (nav, owner, nextHp, nextMaxHp, nextIdOut) ← match beh.pickup with
    | .replacePath solo multi => do
        let map := linearActMap (if nav.runState.players.length > 1 then multi else solo)
        pure ({ nav with actMap := map, eventOnlyAct := some nav.runState.currentActIndex },
          owner, currentHp, maxHp, nextCardId)
    | .markCombatRooms count => do
        pure (← markCombatRooms nav pid mid count, owner, currentHp, maxHp, nextCardId)
    | .setGoldZero => do
        unless nav.runState.players.length == 1 do throw s!"unsupported multiplayer gold for {mid.entry}"
        pure ({ nav with runState.gold := 0 }, { owner with deck }, currentHp, maxHp, nextCardId)
    | .gainGold amount => do
        unless nav.runState.players.length == 1 do throw s!"unsupported multiplayer gold for {mid.entry}"
        let state : DeckAcquisition := ⟨{ owner with deck }, nav.runState.gold, currentHp, maxHp, nextCardId⟩
        pure (finishPickupGold runRelics nav state amount)
    | .gainMaxHp amount healFull =>
        let newMax := maxHp + amount
        let newHp :=
          if currentHp == 0 then 0
          else if healFull then newMax
          else min newMax (currentHp + amount)
        pure (nav, { owner with deck }, newHp, newMax, nextCardId)
    | .healPercent percent =>
        pure (nav, owner, min maxHp (currentHp + maxHp * percent / 100), maxHp, nextCardId)
    | .removeDeckCards _ (damage + 1) => do
        let (p, hp, cap) ← applyRunDamage behaviors nav.runState { owner with deck } currentHp maxHp
          (damage + 1) DamageProps.nonCardUnpowered
        pure (nav, p, hp, cap, nextCardId)
    | .stockPotions slots count newSlotsOnly => do
        let (p, stream) ← stockPotions runRelics owner potionSource rngs.nonCombatGeneration slots count newSlotsOnly
        pure (nav.setPlayerRngs pid { rngs with nonCombatGeneration := some stream }, p, currentHp, maxHp, nextCardId)
    | .gainMaxPotionSlots count =>
        let updated := { owner with deck, potions := owner.potions ++ List.replicate count none }
        pure (nav, updated, currentHp, maxHp, nextCardId)
    | .transformDeck selection => do
        unless nav.runState.players.length == 1 do throw "unsupported multiplayer transformation"
        let state : DeckAcquisition := ⟨owner, nav.runState.gold, currentHp, maxHp, nextCardId⟩
        let state ← match selection with
          | .firstBasics amount => loseRunMaxHp behaviors nav.runState state amount
          | _ => pure state
        let (nav, result) ← transformDeckCards runRelics upgradeSpec cardFactory transformPool nav state selection selected
        pure ({ nav with runState.gold := result.gold }, result.owner, result.hp, result.maxHp, result.nextId)
    | .duplicateDeckCard => do
        unless nav.runState.players.length == 1 do throw s!"unsupported multiplayer duplicate for {mid.entry}"
        let result ← duplicateDeckCardPickup runRelics upgradeSpec
          ⟨owner, nav.runState.gold, currentHp, maxHp, nextCardId⟩ selected
        pure ({ nav with runState.gold := result.gold }, result.owner, result.hp, result.maxHp, result.nextId)
    | .grantDeckCards entry count effect =>
        grantDeckCards runRelics upgradeSpec cardFactory behaviors nav mid
          ⟨owner, nav.runState.gold, currentHp, maxHp, nextCardId⟩ entry count effect selected
    | .grantCardAndOfferRewards entry _ =>
        grantDeckCards runRelics upgradeSpec cardFactory behaviors nav mid
          ⟨owner, nav.runState.gold, currentHp, maxHp, nextCardId⟩ entry 1 .none selected
    | .replaceStarterRelic upgrades fallback => do
        unless nav.runState.players.length == 1 do throw s!"unsupported multiplayer starter replacement for {mid.entry}"
        let some idx := owner.relics.findIdx? (·.rarity == .starter) | throw "missing starter relic"
        let orig := owner.relics[idx]!
        let nextEntry := (upgrades.lookup orig.modelId.entry).getD fallback
        let nextMid := ModelId.mkRelic nextEntry
        let nextBeh := runRelics nextMid
        let some nextRarity := nextBeh.rarity | throw s!"unknown replacement relic: {nextEntry}"
        unless nextBeh.pickup == .none do throw s!"unsupported replacement pickup: {nextEntry}"
        let replacement : RelicInstance := { modelId := nextMid, rarity := nextRarity, counter := nextBeh.initialCounter }
        let owner := { owner with relics := owner.relics.set idx replacement }
        let nav := if nextBeh.stackable then nav else { nav with grabBag := nav.grabBag.removeRelic nextMid }
        pure (nav, owner, currentHp, maxHp, nextCardId)
    | _ => pure (nav, { owner with deck }, currentHp, maxHp, nextCardId)
  let nav' := { nav with runState.players := nav.runState.players.map fun p =>
    if p.playerId == pid then owner else p }
  let nav' ← match beh.pickup with
    | .replacePath .. => finishGeneratedMap nav' runRelics
    | _ => pure nav'
  return (nav', nextHp, nextMaxHp, nextIdOut)

/-- Obtain a resolved run relic and apply its pickup program to the owning player's permanent deck,
    gold, max HP / heal, or potion slots, returning `(nav, currentHp, maxHp)`. -/
def obtainRunRelicWithHp (runRelics : RunRelicRegistry) (nav : RunNavigationState)
    (currentHp maxHp : Nat) (pid : PlayerId) (mid : ModelId)
    (selected : Option (List CardInstanceId) := none) : Except String (RunNavigationState × Nat × Nat) :=
  (obtainRunRelicWithState runRelics (fun _ => none) nav currentHp maxHp 0 pid mid selected).map
    fun (nav', hp', max', _) => (nav', hp', max')

/-- Obtain a resolved run relic when the caller does not track permanent HP separately. -/
def obtainRunRelic (runRelics : RunRelicRegistry) (nav : RunNavigationState) (pid : PlayerId) (mid : ModelId)
    (selected : Option (List CardInstanceId) := none) : Except String RunNavigationState :=
  (obtainRunRelicWithHp runRelics nav 0 0 pid mid selected).map Prod.fst

/-- Execute `EvolveRestSiteOption` (`RelicCmd.Replace` + replacement pickup, e.g. `BYRDPIP` -> `BYRDINE`). -/
def replaceEvolveRelicWithState (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup)
    (nav : RunNavigationState) (currentHp maxHp : Nat) (nextCardId : CardInstanceId)
    (pid : PlayerId) (cardFactory : CardFactory)
    (transformPool : Player → CardInstance → Except String (List String) :=
      fun _ _ => .error "missing transformation pool") :
    Except String (RunNavigationState × Nat × Nat × CardInstanceId × ModelId) := do
  let some owner := nav.runState.players.find? (·.playerId == pid) | throw s!"unknown relic recipient: {pid}"
  unless owner.isActiveForHooks do throw "rest site evolve is not available"
  let some idx := owner.relics.findIdx? (fun r =>
    !r.isMelted && (runRelics r.modelId).addsRestSiteOption == some .evolve && r.counter ≥ 6)
    | throw "rest site evolve option is not available"
  let orig := owner.relics[idx]!
  let some nextMid := (runRelics orig.modelId).restSiteEvolveTarget
    | throw s!"missing evolve replacement target for {orig.modelId.entry}"
  let nextBeh := runRelics nextMid
  let some nextRarity := nextBeh.rarity | throw s!"unknown replacement relic: {nextMid.entry}"
  let replacement : RelicInstance := { modelId := nextMid, rarity := nextRarity, counter := nextBeh.initialCounter }
  let ownerReplaced := { owner with relics := owner.relics.set idx replacement }
  let nav0 := if nextBeh.stackable then nav else { nav with grabBag := nav.grabBag.removeRelic nextMid }
  let (nav1, owner1, nextHp, nextMaxHp, nextIdOut) ← match nextBeh.pickup with
    | .none => pure (nav0, ownerReplaced, currentHp, maxHp, nextCardId)
    | .transformDeck selection => do
        unless nav0.runState.players.length == 1 do throw "unsupported multiplayer transformation"
        let state : DeckAcquisition := ⟨ownerReplaced, nav0.runState.gold, currentHp, maxHp, nextCardId⟩
        let (nav', result) ← transformDeckCards runRelics upgradeSpec cardFactory transformPool nav0 state selection none
        pure ({ nav' with runState.gold := result.gold }, result.owner, result.hp, result.maxHp, result.nextId)
    | _ => throw s!"unsupported evolve replacement pickup: {nextMid.entry}"
  let navFinal := { nav1 with runState.players := nav1.runState.players.map fun p =>
    if p.playerId == pid then owner1 else p }
  return (navFinal, nextHp, nextMaxHp, nextIdOut, nextMid)

end Sts2Model.Run
