import Sts2Model.Run.CardRewardRoll

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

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

end Sts2Model.Run
