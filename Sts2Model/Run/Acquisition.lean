/-
  Out-of-combat Run acquisition & navigation: `RunNavigationState`, map advancement,
  Dread dominion setup, permanent relic pickup (`obtainRunRelic`), and reward/shop/deck
  card modifications (`modifyRunCards`, `addNewCardToDeck`).
-/
import Sts2Model.Run.Map
import Sts2Model.Run.Odds
import Sts2Model.Run.Rewards
import Sts2Model.Mechanics.Dread
import Sts2Model.Command.CardCmd

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Mechanics

-- ============================================================================
-- Run Navigation State & Act Advancement
-- ============================================================================

/-- Explicit snapshots of the independent per-player streams used by run commands. -/
structure PlayerRunRngs where
  rewards : Option Rng := none
  shops : Option Rng := none
  nonCombatGeneration : Option Rng := none
  deriving Repr, DecidableEq

/-- Extended run navigation wrapper bundling `RunState`, `UnknownMapPointOdds`, `RelicGrabBag`,
    and visited coordinates on the current `ActMap`. -/
structure RunNavigationState where
  runState     : RunState
  actMap       : ActMap
  currentCoord : MapCoord
  visited      : List MapCoord := []
  unknownOdds  : UnknownMapPointOdds := {}
  grabBag      : RelicGrabBag := {}
  rarityOdds   : CardRarityOddsF32 := {}
  potionOdds   : PotionRewardOdds := {}
  playerRngs   : List (PlayerId × PlayerRunRngs) := []
  deriving Repr, DecidableEq

def RunNavigationState.rngsFor (nav : RunNavigationState) (pid : PlayerId) : PlayerRunRngs :=
  ((nav.playerRngs.find? (·.1 == pid)).map (·.2)).getD {}

def RunNavigationState.setPlayerRngs (nav : RunNavigationState) (pid : PlayerId) (rngs : PlayerRunRngs) :
    RunNavigationState :=
  let entry := (pid, rngs)
  match nav.playerRngs.findIdx? (·.1 == pid) with
  | none => { nav with playerRngs := nav.playerRngs ++ [entry] }
  | some index => { nav with playerRngs := nav.playerRngs.set index entry }

private def activeSilverCrucible (r : RelicInstance) : Bool :=
  r.modelId == ModelId.mkRelic "SILVER_CRUCIBLE" && !r.isMelted

/-- Apply persistent room-entered callbacks for noncombat rooms. `beginCombat` dispatches
    the combat-room callback after combat setup; resuming a room is not another entry. -/
def afterRunRoomEntered (room : RoomType) (player : Player) : Player :=
  if !player.isActiveForHooks then player
  else
    let isTreasure := room == .treasure
    let isNoncombatRoom := isTreasure || room == .shop || room == .restSite || room == .event
    let modify := fun (r : RelicInstance) =>
      if isTreasure && activeSilverCrucible r then
        let visits := r.internalData.getNatD InternalKey.treasureRoomsEntered 0 + 1
        { r with internalData := r.internalData.setNatNonZero InternalKey.treasureRoomsEntered visits }
      else if !r.isMelted && r.modelId == ModelId.mkRelic "LAVA_LAMP" && r.counter != 0 then
        { r with counter := 0 }
      else r
    if isNoncombatRoom then { player with relics := player.relics.map modify } else player

/-- The treasure gate runs before both the normal gold reward and the relic roll. -/
def shouldGenerateTreasure (player : Player) : Bool :=
  !player.isActiveForHooks || !player.relics.any (fun r =>
    activeSilverCrucible r && r.internalData.getNatD InternalKey.treasureRoomsEntered 0 ≤ 1)

/-- Spending all reward upgrades does not change the separate treasure gate. -/
theorem silverCrucible_treasure_independent_of_charges (p : Player) (visits : Nat) (a b : Int) :
    let relic : RelicInstance :=
      { modelId := ModelId.mkRelic "SILVER_CRUCIBLE"
      , internalData := InternalData.empty.setNatNonZero InternalKey.treasureRoomsEntered visits }
    shouldGenerateTreasure { p with relics := [{ relic with counter := a }] } =
      shouldGenerateTreasure { p with relics := [{ relic with counter := b }] } := rfl

def enterMapPoint (nav : RunNavigationState) (dest : MapCoord) (room : RoomType) :
    RunNavigationState × Bool :=
  if nav.actMap.hasEdge nav.currentCoord dest then
    let rs' := { nav.runState with
      currentRoom := room
      players := nav.runState.players.map (afterRunRoomEntered room)
      totalFloors := nav.runState.totalFloors + 1 }
    ({ nav with
       runState := rs'
     , currentCoord := dest
     , visited := nav.visited ++ [dest] }, true)
  else
    (nav, false)

def advanceActWithDread (nav : RunNavigationState) (newMap : ActMap)
    (cfg : DreadActConfig) (nextCardId : Nat) : RunNavigationState × Nat :=
  let (rs', nextId') := dreadAfterActEntered nav.runState cfg nextCardId
  ({ nav with
     runState := rs'
   , actMap := newMap
   , currentCoord := newMap.startPoint
   , visited := [newMap.startPoint]
   , unknownOdds := nav.unknownOdds.resetToBase }, nextId')

-- ============================================================================
-- Permanent Deck Enchantments & Relic Obtain (`RelicCmd.Obtain`)
-- ============================================================================

/-- Permanent enchantments implemented by the run command. All are nonstackable. -/
inductive DeckEnchantment where
  | goopy | instinct | momentum | sharp | adroit | nimble | swift | glam
  deriving DecidableEq

namespace DeckEnchantment

private def modelId : DeckEnchantment → ModelId
  | .goopy => ModelId.mkEnchantment "GOOPY"
  | .instinct => ModelId.mkEnchantment "INSTINCT"
  | .momentum => ModelId.mkEnchantment "MOMENTUM"
  | .sharp => ModelId.mkEnchantment "SHARP"
  | .adroit => ModelId.mkEnchantment "ADROIT"
  | .nimble => ModelId.mkEnchantment "NIMBLE"
  | .swift => ModelId.mkEnchantment "SWIFT"
  | .glam => ModelId.mkEnchantment "GLAM"

/-- `EnchantmentModel.CanEnchant` plus the concrete tag/type restriction. -/
def canEnchant (kind : DeckEnchantment) (card : CardInstance) (inDeck : Bool := true) : Bool :=
  card.enchantment.isNone && !(inDeck && card.hasKeyword .unplayable) &&
    (match card.cardType with | .status | .curse | .quest => false | _ => true) &&
    (match kind with
     | .goopy => card.hasTag .defend
     | .adroit | .swift | .glam => true
     | .nimble => card.gainsBlock
     | .instinct | .momentum | .sharp => card.cardType == .attack)

/-- `CardCmd.Enchant` first attaches, then invokes `ModifyCard` (`Goopy.OnEnchant` adds Exhaust). -/
def applyToCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance)
    (inDeck : Bool) : Except String CardInstance :=
  if kind.canEnchant card inDeck then
    let attached := { card with enchantment := some { modelId := kind.modelId, amount } }
    .ok (if kind == .goopy then attached.addKeyword .exhaust else attached)
  else .error s!"cannot enchant deck card {card.instanceId}"

def applyToDeckCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance) : Except String CardInstance :=
  kind.applyToCard amount card true

/-- Applying an enchantment cannot change the identity referenced by future combat copies. -/
theorem applyToDeckCard_preserves_identity (kind : DeckEnchantment) (amount : Int)
    (card next : CardInstance) (applied : kind.applyToDeckCard amount card = .ok next) :
    next.instanceId = card.instanceId ∧ next.ownerId = card.ownerId := by
  unfold applyToDeckCard applyToCard at applied
  split at applied
  · split at applied
    · cases applied
      unfold CardInstance.addKeyword
      split <;> exact ⟨rfl, rfl⟩
    · cases applied
      exact ⟨rfl, rfl⟩
  · contradiction

end DeckEnchantment

private inductive DeckSelection where
  | all
  | range (minimum maximum : Nat)
  | random (count : Nat)

private structure EnchantPickup where
  rarity : RelicRarity
  kind : DeckEnchantment
  amount : Int
  selection : DeckSelection

private def enchantPickup (mid : ModelId) : Option EnchantPickup :=
  if mid.category != ModelCategory.relic.slug then none else
    match mid.entry with
    | "PAELS_CLAW" => some ⟨.ancient, .goopy, 1, .all⟩
    | "TRI_BOOMERANG" => some ⟨.ancient, .instinct, 1, .range 3 3⟩
    | "PUNCH_DAGGER" => some ⟨.shop, .momentum, 5, .range 1 1⟩
    | "GNARLED_HAMMER" => some ⟨.shop, .sharp, 3, .range 0 3⟩
    | "KIFUDA" => some ⟨.shop, .adroit, 3, .range 0 3⟩
    | "BEAUTIFUL_BRACELET" => some ⟨.ancient, .swift, 2, .random 4⟩
    | _ => none

private def resolvePickupCards (spec : EnchantPickup) (deck : List CardInstance)
    (selected : Option (List CardInstanceId)) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let enchant := spec.kind.applyToDeckCard spec.amount
  match spec.selection with
  | .all =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let deck ← deck.mapM fun c => if spec.kind.canEnchant c then enchant c else pure c
      return (deck, rng)
  | .random count =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let some parent := rng | throw "missing player non-combat generation RNG"
      let candidates := deck.zipIdx.filter (fun (c, _) => spec.kind.canEnchant c)
      let (shuffled, next) := Rng.unstableShuffle candidates parent
      let deck ← (shuffled.take count).foldlM (fun current (c, index) => do
        let updated ← enchant c
        pure (current.set index updated)) deck
      return (deck, some next)
  | .range min max =>
      let candidates := deck.filter (spec.kind.canEnchant ·)
      if candidates.length ≤ min then
        unless selected.isNone do throw "unexpected deck enchantment selection"
        let deck ← deck.mapM fun c => if spec.kind.canEnchant c then enchant c else pure c
        return (deck, rng)
      else
        let some ids := selected | throw "missing deck enchantment selection"
        unless min ≤ ids.length && ids.length ≤ max && ids.eraseDups.length == ids.length do
          throw "invalid deck enchantment selection"
        -- `FromDeckForEnchantment` returns the submitted instances in selection order.
        let deck ← ids.foldlM (fun current id => do
          let some card := candidates.find? (·.instanceId == id) | throw "invalid deck enchantment selection"
          let updated ← enchant card
          return current.set (current.findIdx (·.instanceId == id)) updated) deck
        return (deck, rng)

private def passivePickupRarity (mid : ModelId) : Option RelicRarity :=
  if mid.category != ModelCategory.relic.slug then none else
    match mid.entry with
    | "FRESNEL_LENS" => some .event
    | "GLITTER" | "GOLDEN_PEARL" | "SILKEN_TRESS" | "SILVER_CRUCIBLE" | "PAELS_BLOOD"
    | "BLESSED_ANTLER" | "DIAMOND_DIADEM" => some .ancient
    | "WING_CHARM" | "LAVA_LAMP" => some .shop
    | "MOLTEN_EGG" | "FROZEN_EGG" | "TOXIC_EGG" | "WHITE_BEAST_STATUE" => some .rare
    | _ => none

/-- Obtain a resolved run relic and apply its pickup program to the owning player's permanent deck.
    The caller supplies any confirmed selection and owns personal-bag bookkeeping. This command
    appends the relic, removes it from the shared bag, then applies the modeled `AfterObtained`. -/
def obtainRunRelic (nav : RunNavigationState) (pid : PlayerId) (mid : ModelId)
    (selected : Option (List CardInstanceId) := none) : Except String RunNavigationState := do
  let spec := enchantPickup mid
  let some rarity := (spec.map (·.rarity)).orElse (fun _ => passivePickupRarity mid) |
    throw s!"unsupported relic obtain: {mid.entry}"
  let some owner := nav.runState.players.find? (·.playerId == pid) | throw s!"unknown relic recipient: {pid}"
  let relic : RelicInstance :=
    { modelId := mid, rarity, counter := if mid == ModelId.mkRelic "LAVA_LAMP" then 0 else -1 }
  let owner := { owner with relics := owner.relics ++ [relic] }
  let nav := { nav with grabBag := nav.grabBag.removeRelic mid }
  let rngs := nav.rngsFor pid
  let (deck, next) ← match spec with
    | some op => resolvePickupCards op owner.deck selected rngs.nonCombatGeneration
    | none => do
        unless selected.isNone do throw "unexpected deck enchantment selection"
        pure (owner.deck, rngs.nonCombatGeneration)
  let nav := if next.isSome then nav.setPlayerRngs pid { rngs with nonCombatGeneration := next } else nav
  let nav ← if mid == ModelId.mkRelic "SILKEN_TRESS" then do
    unless nav.runState.players.length == 1 do throw "unsupported multiplayer gold for Silken Tress"
    pure { nav with runState.gold := 0 }
  else if mid == ModelId.mkRelic "GOLDEN_PEARL" then do
    unless nav.runState.players.length == 1 do throw "unsupported multiplayer gold for Golden Pearl"
    pure { nav with runState.gold := nav.runState.gold + 150 }
  else pure nav
  return { nav with runState.players := nav.runState.players.map fun p =>
    if p.playerId == pid then { owner with deck } else p }

-- ============================================================================
-- Run Card Modifiers & Deck Addition (`CardCmd.AddToDeck`, Reward/Shop Hooks)
-- ============================================================================

/-- Original hooks operate on detached reward/merchant options or a previously unpiled card. -/
inductive RunCardStage where
  | reward (noHookUpgrades : Bool := false) (isCardReward : Bool := true) (noModifyHooks : Bool := false)
      (inCombatRoom : Bool := true)
  | merchant
  | addToDeck

structure RunCardResolution where
  cards : List CardInstance
  rewardsRng : Option Rng
  relics : List RelicInstance

private def upgradeFromEgg (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage)
    (cardType : CardType) (baseOnly : Bool) (card : CardInstance) : Except String CardInstance :=
  if card.cardType != cardType then .ok card
  else
    match stage with
    | .reward true .. => .ok card
    | .addToDeck =>
        if baseOnly && card.upgradeLevel > 0 then .ok card
        else Command.upgradeCardWith upgradeSpec card
    | _ => Command.upgradeCardWith upgradeSpec card

private def enchantDetached (kind : DeckEnchantment) (amount : Int) (card : CardInstance) :
    Except String CardInstance :=
  if kind.canEnchant card false then kind.applyToCard amount card false else .ok card

private def cardModifier (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage) (relic : RelicInstance) :
    Option (CardInstance → Except String CardInstance) :=
  if relic.isMelted || relic.modelId.category != ModelCategory.relic.slug then none else
    match relic.modelId.entry with
    | "FRESNEL_LENS" => some (enchantDetached .nimble 2)
    | "GLITTER" =>
        match stage with
        | .reward .. => some (enchantDetached .glam 1)
        | _ => none
    | "MOLTEN_EGG" => some (upgradeFromEgg upgradeSpec stage .attack true)
    | "FROZEN_EGG" => some (upgradeFromEgg upgradeSpec stage .power false)
    | "TOXIC_EGG" => some (upgradeFromEgg upgradeSpec stage .skill true)
    | _ => none

private def consumeOnCardReward (upgradeSpec : CardUpgradeLookup) (r : RelicInstance) :
    Option ((CardInstance → Except String CardInstance) × Int) :=
  if r.isMelted || r.modelId.category != ModelCategory.relic.slug then none else
    if r.modelId.entry == "SILKEN_TRESS" && r.counter ≤ 0 then
      some (enchantDetached .glam 1, 1)
    else if r.modelId.entry == "SILVER_CRUCIBLE" && r.counter < 3 then
      some (Command.upgradeCardWith upgradeSpec, Int.ofNat r.counter.toNat + 1)
    else none

private def lavaLampRewards (upgradeSpec : CardUpgradeLookup) (relic : RelicInstance)
    (cards : List CardInstance) : Except String (List CardInstance) :=
  if relic.counter == 0 then cards.mapM (Command.upgradeCardWith upgradeSpec)
  else if relic.counter == 1 || !(cards.any fun c =>
    (upgradeSpec c.modelId.entry).elim true (fun spec => c.upgradeLevel < spec.1)) then
    pure cards
  else throw "missing Lava Lamp damage state"

private def modifyNewDeckCard (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (card : CardInstance) : Except String CardInstance :=
  if !owner.isActiveForHooks || card.ownerId != owner.playerId then .ok card else
    owner.relics.foldlM (fun current relic =>
      match cardModifier upgradeSpec .addToDeck relic with
      | none => pure current
      | some modify => modify current) card

private def enchantRandomReward (cards : List CardInstance) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let candidates := cards.zipIdx.filter (fun (c, _) => DeckEnchantment.swift.canEnchant c false)
  if h : candidates.length > 0 then
    let some rng := rng | throw "missing player rewards RNG"
    let sample := rng.nextInt candidates.length
    let (card, index) := candidates[sample.1]'(Rng.nextInt_lt rng h)
    let enchanted ← DeckEnchantment.swift.applyToCard 1 card false
    return (cards.set index enchanted, some sample.2)
  else return (cards, rng)

/-- Modeled late reward and merchant hooks process lists in relic order; actual acquisition
    dispatches all hooks for each fresh card before inserting it. Offer indices remain stable. -/
def modifyRunCards (upgradeSpec : CardUpgradeLookup) (owner : Player) (stage : RunCardStage)
    (cards : List CardInstance) (rewardsRng : Option Rng := none) :
    Except String RunCardResolution := do
  let mut result : RunCardResolution := { cards, rewardsRng, relics := owner.relics }
  if !owner.isActiveForHooks then return result
  match stage with
  | .addToDeck => return { result with cards := ← cards.mapM (modifyNewDeckCard upgradeSpec owner) }
  | .reward _ _ true _ => return result
  | _ =>
      let mut consumed : List (Nat × Int) := []
      for (relic, index) in owner.relics.zipIdx do
        if let .reward _ isCardReward _ inCombatRoom := stage then
          if inCombatRoom && !relic.isMelted && relic.modelId == ModelId.mkRelic "LAVA_LAMP" then
            result := { result with cards := ← lavaLampRewards upgradeSpec relic result.cards }
            continue
          if !relic.isMelted && relic.modelId == ModelId.mkRelic "WING_CHARM" then
            let (cards, rewardsRng) ← enchantRandomReward result.cards result.rewardsRng
            result := { result with cards, rewardsRng }
            continue
          if isCardReward then
            if let some (modify, next) := consumeOnCardReward upgradeSpec relic then
              result := { result with cards := ← result.cards.mapM modify }
              consumed := (index, next) :: consumed
              continue
        if let some modify := cardModifier upgradeSpec stage relic then
          result := { result with cards := ← result.cards.mapM modify }
      -- Successful modifiers consume their charge in AfterModifyingCardRewardOptions.
      let relics := consumed.reverse.foldl (fun rs (index, counter) =>
        rs.modify index fun r => { r with counter }) result.relics
      return { result with relics }

/-- Assign the acquired card its permanent identity, applying the pre-insertion hooks to the fresh instance. -/
def addNewCardToDeck (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (source : CardInstance) (id : CardInstanceId) : Except String Player := do
  let fresh := { source with instanceId := id, ownerId := owner.playerId, deckVersionId := none, isCanonical := false }
  let card ← modifyNewDeckCard upgradeSpec owner fresh
  return { owner with deck := owner.deck ++ [card] }

end Sts2Model.Run
