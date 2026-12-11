import Sts2Model.Run.Rewards

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

-- ============================================================================
-- Merchant Card Stock (`MerchantInventory`)
-- ============================================================================

structure MerchantCardCandidate where
  candidate : RewardCardCandidate
  cardType : CardType
  deriving Repr, DecidableEq

structure RolledMerchantCard where
  candidate : RewardCardCandidate
  price : Nat
  onSale : Bool := false
  deriving Repr, DecidableEq

-- Godot Mathf.RoundToInt(float) uses MathF.Round (midpoint to even).
private def roundMerchantCost (value : Float32) : Nat :=
  let whole := value.toUInt64
  let fraction := value - whole.toFloat32
  if 0.5 < fraction || (fraction == 0.5 && whole % 2 == 1) then whole.toNat + 1
  else whole.toNat

private def merchantPriceFromSample (base : Nat) (minimum maximum : Float32) (sample : Float) : Nat :=
  -- Rng.NextFloat(min, max) subtracts in single precision but scales and offsets the double sample.
  let multiplier := (sample * (maximum - minimum).toFloat + minimum.toFloat).toFloat32
  roundMerchantCost (base.toUInt64.toFloat32 * multiplier)

/-- Roll one price for a nonnegative native base and multiplier range. -/
def merchantPrice (base : Nat) (minimum maximum : Float32) (rng : Rng) : Nat × Rng :=
  let (sample, next) := rng.nextDouble
  (merchantPriceFromSample base minimum maximum sample, next)

theorem merchantPrice_advances_once (base : Nat) (minimum maximum : Float32) (rng : Rng) :
    (merchantPrice base minimum maximum rng).2.counter = rng.counter + 1 := rfl

private def cardBasePrice (rarity : CardRarity) (colorless : Bool) : Nat :=
  let base : Nat := match rarity with
    | .rare => 150
    | .uncommon => 75
    | _ => 50
  if colorless then roundMerchantCost (base.toUInt64.toFloat32 * 1.15) else base

private structure MerchantColoredStock where
  attacks : RewardRarityStock := {}
  skills : RewardRarityStock := {}
  powers : RewardRarityStock := {}

private def MerchantColoredStock.get (stock : MerchantColoredStock) : CardType → RewardRarityStock
  | .attack => stock.attacks
  | .skill => stock.skills
  | .power => stock.powers
  | _ => {}

private def MerchantColoredStock.push (stock : MerchantColoredStock) (card : MerchantCardCandidate) :
    MerchantColoredStock :=
  match card.cardType with
  | .attack => { stock with attacks := stock.attacks.push card.candidate }
  | .skill => { stock with skills := stock.skills.push card.candidate }
  | .power => { stock with powers := stock.powers.push card.candidate }
  | _ => stock

private def makeMerchantStock (pool : List MerchantCardCandidate) (blacklist : Std.HashSet ModelId)
    (empty : α) (push : α → MerchantCardCandidate → α) : Except String α := do
  let mut seen := blacklist
  let mut stock := empty
  for entry in pool do
    let card := entry.candidate
    unless card.isCanonicalModel && !card.modelId.entry.isEmpty && entry.cardType != .none &&
        card.rarity != .none && card.template.all (·.cardType == entry.cardType) do
      throw s!"invalid canonical merchant card: {card.modelId}"
    -- Basic cards are filtered before Enumerable.Except; Except keeps the first canonical ID.
    if card.rarity != .basic && !seen.contains card.modelId then
      seen := seen.insert card.modelId
      stock := push stock entry
  return stock

private def rollMerchantCardSlot (bucket : Array RewardCardCandidate) (nonempty : 0 < bucket.size)
    (colorless : Bool) (rng : Rng) : RolledMerchantCard × Fin bucket.size × Rng :=
  let pick := rng.nextInt bucket.size
  let index : Fin bucket.size := ⟨pick.1, Rng.nextInt_lt rng nonempty⟩
  let card := bucket[index.val]'index.isLt
  -- RollForUpgrade consumes one sample even with the merchant's impossible -999999999 odds.
  let afterUpgrade := (CardRarityOddsF32.nextFloat pick.2).2
  let (price, next) := merchantPrice (cardBasePrice card.rarity colorless) 0.95 1.05 afterUpgrade
  (⟨card, price, false⟩, index, next)

/-- After its rarity is known, each populated card consumes a selection draw, an upgrade draw
    even though it cannot upgrade, and a price draw. -/
private theorem merchant_card_slot_draws (bucket : Array RewardCardCandidate) (nonempty : 0 < bucket.size)
    (colorless : Bool) (rng : Rng) :
    (rollMerchantCardSlot bucket nonempty colorless rng).2.2.counter = rng.counter + 3 := rfl

private def coloredSlotGroups : List (CardType × Nat) := [(.attack, 2), (.skill, 2), (.power, 1)]

/-- Roll the five colored slots, the uncommon and rare colorless slots, then reprice one
    randomly chosen colored slot at half price. Pools already reflect run eligibility and
    retain the game's enumeration order; `rng` starts after the constructor's relic and potion draws. -/
def rollMerchantCards (colored colorless : List MerchantCardCandidate) (odds : CardRarityOddsF32) (rng : Rng) :
    Except String (List RolledMerchantCard × Rng) := do
  if odds.isScarcity then throw "standard merchant cards require A0 rarity odds"
  unless odds.currentValue.isFinite do throw "invalid merchant card rarity offset"
  let coloredStock ← makeMerchantStock colored ∅ {} MerchantColoredStock.push
  let mut offers : Array RolledMerchantCard := #[]
  let mut blacklist : Std.HashSet ModelId := ∅
  let mut rng := rng
  for (cardType, count) in coloredSlotGroups do
    let mut stock := coloredStock.get cardType
    for i in [:count] do
      let (rolled, rarityRng) := odds.rollWithoutChangingFutureOdds .shop rng
      let some ⟨rarity, nonempty⟩ := stock.nextAvailable rolled |
        throw s!"not enough eligible colored merchant cards of type {repr cardType}"
      let bucket := stock.get rarity
      let (offer, index, next) := rollMerchantCardSlot bucket nonempty false rarityRng
      offers := offers.push offer
      blacklist := blacklist.insert offer.candidate.modelId
      if i + 1 < count then
        stock := stock.set rarity (bucket.eraseIdx index.val index.isLt)
      rng := next
  let coloredCount := offers.size
  let colorlessStock ← makeMerchantStock colorless blacklist ({} : RewardRarityStock) fun stock entry =>
    match entry.candidate.rarity with
    | .uncommon | .rare => stock.push entry.candidate
    | _ => stock
  for rarity in [CardRarity.uncommon, .rare] do
    let bucket := colorlessStock.get rarity
    if h : 0 < bucket.size then
      -- Distinct canonical IDs occupy only one rarity bucket, so the uncommon cannot repeat as rare.
      let (offer, _, next) := rollMerchantCardSlot bucket h true rng
      offers := offers.push offer
      rng := next
    else
      throw s!"no eligible colorless merchant card of rarity {repr rarity}"
  let (saleIndex, saleRng) := rng.nextInt coloredCount
  let (sample, next) := saleRng.nextDouble
  offers := offers.modify saleIndex fun card =>
    let price := merchantPriceFromSample (cardBasePrice card.candidate.rarity false) 0.95 1.05 sample
    { card with price := price / 2, onSale := true }
  return (offers.toList, next)

-- ============================================================================
-- Standard Merchant Stock Roll (`MerchantInventory` relics, potions, cards)
-- ============================================================================

/-- Current run's resolved `IsAllowed`, `IsAllowedInShops`, and canonical `MerchantCost`.
    Rules cover the personal bag, including entries that cannot be displayed here. -/
structure MerchantRelicRule where
  modelId : ModelId
  basePrice : Nat
  allowedInRun : Bool := true
  allowedInShop : Bool := true
  deriving Repr, DecidableEq

/-- Ordered card and potion pools after unlock and run eligibility checks. Missing playable
    effects never change pool membership. Relic deque order comes from the run, not these pools. -/
structure StandardMerchantPools where
  colored : List MerchantCardCandidate
  colorless : List MerchantCardCandidate
  potions : List RewardPotionCandidate
  relicRules : List MerchantRelicRule
  deriving Repr, DecidableEq

structure MerchantItemQuote where
  modelId : ModelId
  price : Nat
  deriving Repr, DecidableEq

structure RolledMerchantStock where
  cards : List (Option RolledMerchantCard)
  relics : List (Option MerchantItemQuote)
  potions : List (Option MerchantItemQuote)
  deriving Repr, DecidableEq

def rarityOfRelicSample (sample : Float32) : RelicRarity :=
  if sample < (0.5 : Float32) then .common
  else if sample < (0.83 : Float32) then .uncommon
  else .rare

private def removeRunInvalidRelics (bag : RelicGrabBag) (rules : List MerchantRelicRule) : RelicGrabBag :=
  rules.foldl (fun b rule => if rule.allowedInRun then b else b.removeRelic rule.modelId) bag

private def rollRelicQuotes (rules : List MerchantRelicRule) (personal shared : RelicGrabBag) (rng : Rng) :
    Except String (List (Option MerchantItemQuote) × RelicGrabBag × RelicGrabBag × Rng) := do
  unless !personal.refreshAllowed && personal.fallback.isEmpty do
    throw "unmodeled refresh or multiplayer merchant relic bag"
  unless personal.event.isEmpty && personal.ancient.isEmpty do throw "invalid personal merchant relic bag"
  let entries := personal.common ++ personal.uncommon ++ personal.rare ++ personal.shop
  unless entries.all (fun mid => rules.any (·.modelId == mid)) do
    throw "missing merchant relic eligibility or base price"
  unless (rules.map (·.modelId)).eraseDups.length == rules.length &&
      rules.all (fun rule => rule.modelId.category == ModelCategory.relic.slug && rule.basePrice > 0) do
    throw "invalid merchant relic rules"
  let mut personal := removeRunInvalidRelics personal rules
  let mut shared := shared
  let allowed := fun mid => rules.any (fun r => r.modelId == mid && r.allowedInShop)
  let (first, next) := CardRarityOddsF32.nextFloat rng
  let (second, next) := CardRarityOddsF32.nextFloat next
  let mut rng := next
  let mut quotes := []
  for rarity in [rarityOfRelicSample first, rarityOfRelicSample second, .shop] do
    let (bag, chosen) := personal.pullFromBackMatching rarity allowed
    personal := bag
    let id := chosen.getD (ModelId.mkRelic "CIRCLET")
    let base := (chosen.bind (fun mid => rules.find? (·.modelId == mid))).elim 1 (·.basePrice)
    shared := shared.removeRelic id
    let (price, next) := merchantPrice base 0.85 1.15 rng
    rng := next
    quotes := some ⟨id, price⟩ :: quotes
  return (quotes.reverse, personal, shared, rng)

private def rollPotionQuotes (candidates : List RewardPotionCandidate) (rng : Rng) :
    Except String (List (Option MerchantItemQuote) × Rng) := do
  unless validOrderedPotionPool candidates do throw "invalid ordered merchant potion pool"
  let mut pool := candidates
  let mut rng := rng
  let mut picks := []
  for _ in [:3] do
    let (potion, next) ← rollPotionCandidate pool rng
    rng := next
    pool := pool.filter (·.modelId != potion.modelId)
    picks := potion :: picks
  let mut quotes := []
  for potion in picks.reverse do
    let base := match potion.rarity with | .common => 50 | .uncommon => 75 | .rare => 100
    let (price, next) := merchantPrice base 0.95 1.05 rng
    rng := next
    quotes := some ⟨potion.modelId, price⟩ :: quotes
  return (quotes.reverse, rng)

/-- C# evaluates `MerchantInventory` constructor arguments before `Setup`: roll both
    relic rarities, pull and price three relics, choose all potions and then price them,
    populate the cards, then reprice one colored card on sale. No Rewards draws. -/
def rollStandardMerchantStock (pools : StandardMerchantPools) (odds : CardRarityOddsF32)
    (personal shared : RelicGrabBag) (shops : Rng) :
    Except String (RolledMerchantStock × RelicGrabBag × RelicGrabBag × Rng) := do
  if odds.isScarcity then throw "standard merchant stock requires A0 rarity odds"
  let (relics, personal, shared, afterRelics) ← rollRelicQuotes pools.relicRules personal shared shops
  let (potions, afterPotions) ← rollPotionQuotes pools.potions afterRelics
  let (cards, afterCards) ← rollMerchantCards pools.colored pools.colorless odds afterPotions
  return (⟨cards.map some, relics, potions⟩, personal, shared, afterCards)

/-- Refill one purchased card slot (`MerchantCardEntry.RestockAfterPurchase`), blacklisting all
    currently stocked cards in this merchant inventory. Consumes rarity + pick + upgrade + price. -/
def restockMerchantCardSlot (pools : StandardMerchantPools) (odds : CardRarityOddsF32)
    (stock : RolledMerchantStock) (slot : Nat) (rng : Rng) :
    Except String (Option RolledMerchantCard × Rng) := do
  if odds.isScarcity then throw "standard merchant cards require A0 rarity odds"
  unless odds.currentValue.isFinite do throw "invalid merchant card rarity offset"
  let mut blacklist : Std.HashSet ModelId := ∅
  for c in stock.cards.filterMap id do
    blacklist := blacklist.insert c.candidate.modelId
  if slot < 5 then
    let cardType : CardType := if slot < 2 then .attack else if slot < 4 then .skill else .power
    let coloredStock ← makeMerchantStock pools.colored blacklist {} MerchantColoredStock.push
    let typedStock := coloredStock.get cardType
    let (rolled, rarityRng) := odds.rollWithoutChangingFutureOdds .shop rng
    match typedStock.nextAvailable rolled with
    | none => return (none, rarityRng)
    | some ⟨rarity, nonempty⟩ =>
        let bucket := typedStock.get rarity
        let (offer, _, next) := rollMerchantCardSlot bucket nonempty false rarityRng
        return (some offer, next)
  else if slot == 5 || slot == 6 then
    let rarity : CardRarity := if slot == 5 then .uncommon else .rare
    let colorlessStock ← makeMerchantStock pools.colorless blacklist ({} : RewardRarityStock) fun st entry =>
      match entry.candidate.rarity with
      | .uncommon | .rare => st.push entry.candidate
      | _ => st
    let bucket := colorlessStock.get rarity
    if h : 0 < bucket.size then
      let (offer, _, next) := rollMerchantCardSlot bucket h true rng
      return (some offer, next)
    else return (none, rng)
  else return (none, rng)

/-- Refill one purchased potion slot (`MerchantPotionEntry.RestockAfterPurchase`, no blacklist). -/
def restockMerchantPotionSlot (pools : StandardMerchantPools) (rng : Rng) :
    Except String (Option MerchantItemQuote × Rng) := do
  unless validOrderedPotionPool pools.potions do throw "invalid ordered merchant potion pool"
  let (potion, nextRng) ← rollPotionCandidate pools.potions rng
  let base := match potion.rarity with | .common => 50 | .uncommon => 75 | .rare => 100
  let (price, after) := merchantPrice base 0.95 1.05 nextRng
  return (some ⟨potion.modelId, price⟩, after)

/-- Refill one purchased relic slot (`MerchantRelicEntry.RestockAfterPurchase`), blacklisting all
    currently stocked relics and rolling a fresh rarity (`RelicFactory.RollRarity(Shops)`). -/
def restockMerchantRelicSlot (pools : StandardMerchantPools) (stock : RolledMerchantStock)
    (personal shared : RelicGrabBag) (rng : Rng) :
    Except String (Option MerchantItemQuote × RelicGrabBag × RelicGrabBag × Rng) := do
  let mut personal := removeRunInvalidRelics personal pools.relicRules
  let mut blacklist : Std.HashSet ModelId := ∅
  for q in stock.relics.filterMap id do
    blacklist := blacklist.insert q.modelId
  let allowed := fun mid => !blacklist.contains mid &&
    pools.relicRules.any (fun r => r.modelId == mid && r.allowedInShop)
  let (sample, afterRarity) := CardRarityOddsF32.nextFloat rng
  let (personal', chosen) := personal.pullFromBackMatching (rarityOfRelicSample sample) allowed
  let id := chosen.getD (ModelId.mkRelic "CIRCLET")
  let base := (chosen.bind (fun mid => pools.relicRules.find? (·.modelId == mid))).elim 1 (·.basePrice)
  let shared' := shared.removeRelic id
  let (price, next) := merchantPrice base 0.85 1.15 afterRarity
  return (some ⟨id, price⟩, personal', shared', next)

-- ============================================================================
-- Character-Agnostic Native Run Pool Specification
-- ============================================================================

/-- Stable native order after applying account unlocks and solo eligibility. -/
def soloEpochCardRows (rows : List (String × CardType × CardRarity × Nat × Bool))
    (hasEpoch : Nat → Bool) : List (String × CardType × CardRarity) :=
  rows.filterMap fun (entry, kind, rarity, epoch, multiplayerOnly) =>
    if !multiplayerOnly && hasEpoch epoch then some (entry, kind, rarity) else none

/-- Canonical relic rarity to shop base price mapping (`RelicModel.MerchantCost`). -/
def nativeMerchantRelicPrice : RelicRarity → Option Nat
  | .common => some 175
  | .uncommon => some 225
  | .rare => some 275
  | .shop => some 200
  | _ => none

/-- Unlocked relic entry with shop and late-Act-3 floor (`≥ 41`) restrictions. -/
structure NativeRelicRow where
  id         : String
  rarity     : RelicRarity
  inShop     : Bool
  lateBanned : Bool
  deriving Repr, DecidableEq

/-- Character-agnostic native run startup, reward, and merchant pool specification. -/
structure CharacterPoolSpec where
  characterId    : ModelId
  label          : String
  coloredCards   : List MerchantCardCandidate := []
  colorlessCards : List MerchantCardCandidate := []
  potions        : List RewardPotionCandidate := []
  sharedRelics   : List NativeRelicRow := []
  classRelics    : List NativeRelicRow := []
  deriving Repr, DecidableEq

def CharacterPoolSpec.combatRewardPools (spec : CharacterPoolSpec) : StandardCombatRewardPools :=
  { cards := spec.coloredCards.map (·.candidate)
  , potions := spec.potions
  , colorlessCards := spec.colorlessCards.map (·.candidate) }

def CharacterPoolSpec.merchantRelicRulesForFloor (spec : CharacterPoolSpec) (totalFloors : Nat) :
    List MerchantRelicRule :=
  (spec.sharedRelics ++ spec.classRelics).filterMap fun row =>
    (nativeMerchantRelicPrice row.rarity).map fun price =>
      ⟨ModelId.mkRelic row.id, price, !(row.lateBanned && totalFloors ≥ 41), row.inShop⟩

def CharacterPoolSpec.merchantPoolsForFloor (spec : CharacterPoolSpec) (totalFloors : Nat) :
    StandardMerchantPools :=
  { colored := spec.coloredCards
  , colorless := spec.colorlessCards
  , potions := spec.potions
  , relicRules := spec.merchantRelicRulesForFloor totalFloors }

end Sts2Model.Run
