import Sts2Model.Run.CombatRewards
import Sts2Model.Run.MerchantCards

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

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

private def rarityOfRelicSample (sample : Float32) : RelicRarity :=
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

end Sts2Model.Run
