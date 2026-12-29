/- Permanent deck selections and effects triggered by events, victory and map quests. -/
import Sts2Model.Run.Acquisition.Cards
import Sts2Model.Run.Acquisition.Navigation
import Sts2Model.Command.CreatureCmd

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

/-- Fixed-size deck prompts auto-resolve when all eligible cards fit.
    Ref: `CardSelectCmd.cs:365–380,573–611`. -/
def selectDeckInstances (eligible : List CardInstanceId) (count : Nat)
    (selected : Option (List CardInstanceId)) : Except String (List CardInstanceId) :=
  if eligible.length ≤ count then
    if selected.isNone then .ok eligible else .error "unexpected automatic deck selection"
  else match selected with
    | none => .error "missing deck selection"
    | some ids =>
      if ids.length == count && ids.eraseDups.length == count && ids.all eligible.contains then .ok ids
      else .error "invalid deck selection"

def upgradeDeckInstances (lookup : CardUpgradeLookup) (deck : List CardInstance)
    (ids : List CardInstanceId) : Except String (List CardInstance) :=
  deck.mapM fun c => if ids.contains c.instanceId then Command.upgradeCardWith lookup c else pure c

/-- `StableShuffle(...).Take(count)`: sort only eligible cards. The parent advances
    once even when no cards qualify (`ListExtensions.cs:22–31,45–48`). -/
def stableUpgradeTargets (eligible : List CardInstance) (count : Nat) (rng : Rng) :
    List CardInstanceId × Rng :=
  let (shuffled, next) := Command.stableShuffleCards eligible rng
  ((shuffled.take count).map (·.instanceId), next)

def removeSelectedCards (deck : List CardInstance) (count : Nat)
    (selected : Option (List CardInstanceId)) : Except String (List CardInstance) := do
  let eligible := deck.filterMap fun c => if c.isRemovable then some c.instanceId else none
  let ids ← selectDeckInstances eligible count selected
  return deck.filter (fun c => !ids.contains c.instanceId)

/-- `CardSelectCmd.FromDeckForEnchantment` + `CardCmd.Enchant` (`CardSelectCmd.cs:505–523`,
    `SapphireSeed.cs:49–54`, `WoodCarvings.cs:65–68`, `SelfHelpBook.cs:104–114`). -/
def enchantSelectedDeckCardsFiltered (kind : DeckEnchantment) (amount : Int) (count : Nat)
    (cardType : Option CardType) (deck : List CardInstance) (selected : Option (List CardInstanceId)) :
    Except String (List CardInstance) := do
  let eligible := (deck.filter fun c =>
    kind.canEnchant c true && cardType.all (c.cardType == ·)).map (·.instanceId)
  let ids ← selectDeckInstances eligible count selected
  deck.mapM fun c => if ids.contains c.instanceId then kind.applyToDeckCard amount c else pure c

def enchantSelectedDeckCards (kind : DeckEnchantment) (amount : Int) (count : Nat)
    (deck : List CardInstance) (selected : Option (List CardInstanceId)) :
    Except String (List CardInstance) :=
  enchantSelectedDeckCardsFiltered kind amount count none deck selected

/-- `CardSelectCmd.FromDeckForRemoval` with tag/Basic filter (`Amalgamator.cs:43,57,69–80`). -/
def removeSelectedCardsMatching (tag : CardTag) (basicOnly : Bool) (count : Nat)
    (deck : List CardInstance) (selected : Option (List CardInstanceId)) :
    Except String (List CardInstance) := do
  let eligible := (deck.filter fun c =>
    c.isRemovable && c.hasTag tag && (!basicOnly || c.rarity == .basic)).map (·.instanceId)
  let ids ← selectDeckInstances eligible count selected
  pure (deck.filter fun c => !ids.contains c.instanceId)

/-- Use the same damage and death-prevention hooks as combat, but without combat
    piles or an active turn (`CreatureCmd.cs:285`, `FragrantMushroom.cs:31`, `EventModel`). -/
def applyRunDamage (behaviors : Option (CombatState → BehaviorRegistry))
    (rs : RunState) (p : Player) (hp maxHp amount : Nat) (props : ValueProp) :
    Except String (Player × Nat × Nat) := do
  let some registry := behaviors | throw "missing damage hooks for out-of-combat damage"
  let pc : Creature := { id := p.creatureId, modelId := p.characterId, playerId := some p.playerId
                         side := .player, currentHp := hp, maxHp }
  let state : CombatState :=
    { isInProgress := false, allies := [pc], players := [p], modifiers := rs.modifiers
      badges := rs.badges, runModels := rs.runModels, dominion := rs.dominion, roomType := rs.currentRoom }
  let (next, _) := Command.damageSingleTarget state (registry state) pc.id (Dec.ofNat amount) props none none
  if let some error := next.deathEffectError then throw error
  let some player := next.findPlayer p.playerId | throw "out-of-combat damage lost its player"
  let some creature := next.findCreature pc.id | throw "out-of-combat damage lost the player creature"
  return (player, creature.currentHp, creature.maxHp)

def loseRunMaxHp (behaviors : Option (CombatState → BehaviorRegistry)) (rs : RunState)
    (s : DeckAcquisition) (amount : Nat) : Except String DeckAcquisition := do
  -- CreatureCmd.cs:961–971 deals the excess damage before reducing maximum HP.
  let cap := max 1 (s.maxHp - amount)
  if s.hp + amount > s.maxHp then
    let (owner, hp, _) ← applyRunDamage behaviors rs s.owner s.hp s.maxHp
      (s.hp + amount - s.maxHp) DamageProps.nonCardHpLoss
    return { s with owner, hp := min cap hp, maxHp := cap }
  return { s with maxHp := cap }

/-- `List.Remove` removes the *first* equal save, not necessarily the sampled instance.
    `SerializableCard.cs:73–88` and `SerializableEnchantment.cs:40–55` ignore saved props. -/
def removeStoredCard (relic : RelicInstance) (chosen : CardInstance) : RelicInstance :=
  let enchant := fun (c : CardInstance) => c.enchantment.map (fun e => (e.modelId, e.amount))
  let remaining := relic.storedCards.eraseP fun c =>
    c.modelId == chosen.modelId && c.upgradeLevel == chosen.upgradeLevel && enchant c == enchant chosen
  { relic with storedCards := remaining, counter := Int.ofNat remaining.length }

/-- Restore from the permanent snapshot, not a combat clone (`CardModel.cs:2429–2470`).
    Reapply the enchantment before upgrades. Persistent growth lives in the deck's
    base damage/block and private data; transient costs and combat flags do not survive. -/
private def restoreStoredCard (lookup : CardUpgradeLookup) (factory : CardFactory)
    (pid : PlayerId) (id : CardInstanceId) (saved : CardInstance) : Except String CardInstance := do
  let some base := factory saved.modelId.entry pid id | throw s!"unknown stored card: {saved.modelId.entry}"
  let mut card := { base with internalData := saved.internalData }
  if let some ench := saved.enchantment then
    let some kind := DeckEnchantment.fromModelId ench.modelId
      | throw s!"unsupported stored enchantment: {ench.modelId.entry}"
    card ← kind.applyToCard ench.amount card false
  for _ in [:saved.upgradeLevel] do
    card ← Command.upgradeCardWith lookup card
  return { card with baseDamage := saved.baseDamage, baseBlock := saved.baseBlock }

/-- One living owner's combat-end callback. Sample even the last card, then upgrade
    and dispatch the ordinary deck addition before updating the live relic. -/
def returnStoredDeckCard (reg : RunRelicRegistry) (lookup : CardUpgradeLookup) (factory : CardFactory)
    (s : DeckAcquisition) (index : Nat) (rewards : Option Rng) :
    Except String (DeckAcquisition × Option Rng) := do
  let some relic := s.owner.relics[index]? | throw "missing card storage relic"
  if relic.storedCards.isEmpty then return (s, rewards)
  let some stream := rewards | throw "missing player Rewards RNG"
  let (some saved, next) := stream.nextItem relic.storedCards | throw "missing sampled card"
  let ready := { s with nextId := freshDeckId s.owner.deck s.nextId }
  let card ← restoreStoredCard lookup factory s.owner.playerId ready.nextId saved
  let result ← ready.add reg lookup (← Command.upgradeCardWith lookup card)
  let relics := result.owner.relics.modify index (removeStoredCard · saved)
  return ({ result with owner.relics := relics }, some next)

def transformTargets (deck : List CardInstance) (selection : TransformSelection)
    (selected : Option (List CardInstanceId)) : Except String (List CardInstanceId) := do
  match selection with
  | .chosen n _ =>
    selectDeckInstances ((deck.filter fun c => c.cardType != .quest && c.isRemovable).map (·.instanceId)) n selected
  | .chosenToCard _ maxCount =>
    let eligible := (deck.filter fun c => c.cardType != .quest && c.isRemovable).map (·.instanceId)
    if eligible.isEmpty then
      if selected.isNone || selected == some [] then .ok [] else .error "unexpected automatic deck selection"
    else match selected with
      | none => .error "missing deck selection"
      | some ids =>
        if ids.length ≤ maxCount && ids.eraseDups.length == ids.length && ids.all eligible.contains then .ok ids
        else .error "invalid deck selection"
  | .firstBasics _ =>
    unless selected.isNone do throw "unexpected basic card selection"
    return [CardTag.strike, .defend].filterMap fun tag =>
      (deck.find? fun c => c.rarity == .basic && c.hasTag tag).map (·.instanceId)
  | .allBasics =>
    unless selected.isNone do throw "unexpected basic card selection"
    return (deck.filter fun c => c.isRemovable && c.rarity == .basic &&
      (c.hasTag .strike || c.hasTag .defend)).map (·.instanceId)
  | .firstTranscendence pairs =>
    unless selected.isNone do throw "unexpected transcendence card selection"
    match deck.find? fun c =>
      c.modelId.category == ModelCategory.card.slug && (pairs.lookup c.modelId.entry).isSome with
    | none => throw "missing transcendence starter card"
    | some src =>
      unless src.isRemovable do throw "untransformable transcendence starter card"
      return [src.instanceId]
  | .allByModel fromEntry _ _ =>
    unless selected.isNone do throw "unexpected automatic card selection"
    return (deck.filter fun c =>
      c.isRemovable && c.modelId == ModelId.mkCard fromEntry).map (·.instanceId)

/-- `CardSelectCmd.FromDeckForTransformation` + `CardCmd.TransformToRandom(_, rng)` using an explicit
    stream (e.g., `EventModel.Rng` in `AromaOfChaos.cs:33`, `MorphicGrove.cs:50`, `WhisperingHollow.cs:66`). -/
def transformDeckCardsWithRng (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (pool : Player → CardInstance → Except String (List String))
    (nav : RunNavigationState) (s : DeckAcquisition) (count : Nat) (rng : Rng)
    (selected : Option (List CardInstanceId)) : Except String (RunNavigationState × DeckAcquisition × Rng) := do
  let pid := s.owner.playerId
  let ids ← transformTargets s.owner.deck (.chosen count false) selected
  if ids.isEmpty then return (nav, s, rng)
  let mut stream := rng
  let mut historyRev : List RunHistoryEntryEx := []
  let mut acc := { s with nextId := freshDeckId s.owner.deck s.nextId }
  for id in ids do
    let some i := acc.owner.deck.findIdx? (·.instanceId == id) | throw "missing transformation target"
    let some src := acc.owner.deck[i]? | throw "invalid deck index"
    unless src.isRemovable && src.ownerId == pid do throw "invalid transformation target"
    let (some entry, next) := stream.nextItem (← pool acc.owner src) | throw "empty transformation pool"
    let some card := factory entry pid acc.nextId | throw s!"unknown transformation card: {entry}"
    stream := next
    acc := { acc with owner.deck := acc.owner.deck.eraseIdx i }
    acc ← acc.add reg lookup card
    historyRev := .cardTransformation nav.runState.currentActIndex nav.runState.totalFloors
      pid src.modelId card.modelId :: historyRev
  return ({ nav with relicCardHistory := nav.relicCardHistory ++ historyRev.reverse }, acc, stream)

/-- `CardSelectCmd.FromDeckGeneric(IsTransformable && Basic, 1)` + `CardCmd.TransformTo<T>`
    creating a fresh canonical replacement (`CardCmd.cs:342–346`, `WoodCarvings.cs:55–59,80–84`). -/
def transformDeckCardToFresh (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (nav : RunNavigationState) (s : DeckAcquisition)
    (toEntry : String) (selected : Option (List CardInstanceId)) :
    Except String (RunNavigationState × DeckAcquisition) := do
  let pid := s.owner.playerId
  let eligible := (s.owner.deck.filter fun c => c.rarity == .basic && c.isRemovable).map (·.instanceId)
  let ids ← selectDeckInstances eligible 1 selected
  if ids.isEmpty then return (nav, s)
  let mut history := nav.relicCardHistory
  let mut acc := { s with nextId := freshDeckId s.owner.deck s.nextId }
  for id in ids do
    let some i := acc.owner.deck.findIdx? (·.instanceId == id) | throw "missing transformation target"
    let some src := acc.owner.deck[i]? | throw "invalid deck index"
    unless src.rarity == .basic && src.isRemovable && src.ownerId == pid do
      throw "invalid basic transformation target"
    let some card := factory toEntry pid acc.nextId | throw s!"unknown transformation card: {toEntry}"
    acc := { acc with owner.deck := acc.owner.deck.eraseIdx i }
    acc ← acc.add reg lookup card
    history := history ++ [.cardTransformation nav.runState.currentActIndex nav.runState.totalFloors
      pid src.modelId card.modelId]
  return ({ nav with relicCardHistory := history }, acc)

/-- `Dowsing.cs:50–67`, `PlayerCmd.cs:298–301`, `CardCmd.cs:342–345,378–459`.
    Called on top-level unknown points before advancing the floor. Iterate the original deck:
    replacements and any clones produced by pile-change hooks are not new listeners. -/
def beforeUnknownMapPointEntered (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (factory : CardFactory) (nav : RunNavigationState) (currentHp maxHp nextId : Nat) :
    Except String (DeckAcquisition × List RunHistoryEntryEx × List (Nat × Nat × PlayerId × ModelId)) := do
  let [p] := nav.runState.players | throw "quest progression requires one persistent player"
  let act := nav.runState.currentActIndex
  let floor := nav.runState.totalFloors + 1
  let mut historyRev : List RunHistoryEntryEx := []
  let mut completedRev : List (Nat × Nat × PlayerId × ModelId) := []
  let mut acc : DeckAcquisition := ⟨p, nav.runState.gold, currentHp, maxHp, nextId⟩
  if !p.isActiveForHooks then return (acc, nav.relicCardHistory, nav.completedQuests)
  let mut removed := 0
  for src in p.deck, index in [:p.deck.length] do
    let some q := src.unknownPointQuest | continue
    let visits := src.internalData.getNatD InternalKey.questRoomsEntered + 1
    -- Replacements append, so only original cards removed earlier shift this index.
    let i := index - removed
    if visits < q.visits then
      let updated := { src with internalData := src.internalData.setNatNonZero InternalKey.questRoomsEntered visits }
      acc := { acc with owner.deck := acc.owner.deck.set i updated }
    else
      unless src.isRemovable && src.ownerId == p.playerId do throw "invalid quest transformation target"
      let id := freshDeckId acc.owner.deck acc.nextId
      let some card := factory q.reward p.playerId id | throw s!"unknown transformation card: {q.reward}"
      unless card.ownerId == p.playerId do throw "quest replacement has a different owner"
      acc := { acc with owner.deck := acc.owner.deck.eraseIdx i, nextId := id }
      removed := removed + 1
      acc ← acc.add reg lookup card
      completedRev := (act, floor, p.playerId, src.modelId) :: completedRev
      historyRev := .cardTransformation act floor p.playerId src.modelId card.modelId :: historyRev
  if removed == 0 then return (acc, nav.relicCardHistory, nav.completedQuests)
  return (acc, nav.relicCardHistory ++ historyRev.reverse, nav.completedQuests ++ completedRev.reverse)

end Sts2Model.Run
