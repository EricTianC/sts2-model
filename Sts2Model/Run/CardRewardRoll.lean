import Std.Data.HashSet.Basic
import Sts2Model.Catalog.CardUpgrades
import Sts2Model.Model.Card
import Sts2Model.Run.Odds

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

/-- A0 `CardFactory.RollForUpgrade` compares a decimal cast of `NextFloat()` to its odds.
    For the nonnegative RNG samples, these are the largest floats whose .NET decimal cast is
    at most 0, 0.25, or 0.5 respectively. In particular, the successor of 0.25 rounds to 0.25. -/
def rollsCombatRewardUpgrade (actIndex : Nat) (rarity : CardRarity) (sample : Float32) : Bool :=
  let zeroOddsCutoff : UInt32 := 0x107D87B5
  let cutoff : UInt32 := if rarity == .rare then zeroOddsCutoff else
    match actIndex with
    | 0 => zeroOddsCutoff
    | 1 => 0x3E800001
    | _ => 0x3F000000
  decide (sample ≤ Float32.ofBits cutoff)

/-- An eligible model can participate in a reward roll even before its mutable card
    constructor is known. Templates affect claiming the offer, never the selection. -/
structure RewardCardCandidate where
  modelId : ModelId
  rarity : CardRarity
  template : Option CardInstance := none
  deriving Repr, DecidableEq

structure RolledRewardCard where
  candidate : RewardCardCandidate
  upgraded : Bool
  deriving Repr, DecidableEq

def RolledRewardCard.modelId (offer : RolledRewardCard) : ModelId := offer.candidate.modelId

def RewardCardCandidate.isCanonicalModel (card : RewardCardCandidate) : Bool :=
  card.modelId.category == ModelCategory.card.slug && card.template.all (fun template =>
    template.isCanonical && template.modelId == card.modelId && template.rarity == card.rarity &&
    template.upgradeLevel == 0 && template.deckVersionId.isNone && !template.isDupe &&
    template.enchantment.isNone && template.affliction.isNone)

/-- Ordered rarity buckets shared by rewards and the merchant's card type slots. -/
structure RewardRarityStock where
  common : Array RewardCardCandidate := #[]
  uncommon : Array RewardCardCandidate := #[]
  rare : Array RewardCardCandidate := #[]

def RewardRarityStock.get (stock : RewardRarityStock) : CardRarity → Array RewardCardCandidate
  | .common => stock.common
  | .uncommon => stock.uncommon
  | .rare => stock.rare
  | _ => #[]

def RewardRarityStock.set (stock : RewardRarityStock) (rarity : CardRarity)
    (cards : Array RewardCardCandidate) : RewardRarityStock :=
  match rarity with
  | .common => { stock with common := cards }
  | .uncommon => { stock with uncommon := cards }
  | .rare => { stock with rare := cards }
  | _ => stock

def RewardRarityStock.push (stock : RewardRarityStock) (card : RewardCardCandidate) : RewardRarityStock :=
  match card.rarity with
  | .common => { stock with common := stock.common.push card }
  | .uncommon => { stock with uncommon := stock.uncommon.push card }
  | .rare => { stock with rare := stock.rare.push card }
  | _ => stock

private def makeCombatRewardStock (candidates : List RewardCardCandidate) : Except String RewardRarityStock := do
  let mut seen : Std.HashSet ModelId := ∅
  let mut stock : RewardRarityStock := {}
  for card in candidates do
    unless card.isCanonicalModel do
      throw s!"invalid canonical combat reward card: {card.modelId}"
    -- `Except(blacklist)` also collapses repeated canonical cards, retaining the first occurrence.
    if !seen.contains card.modelId then
      seen := seen.insert card.modelId
      stock := stock.push card
  return stock

private def rewardRarityOrder : CardRarity → List CardRarity
  | .common => [.common, .uncommon, .rare]
  | .uncommon => [.uncommon, .rare, .common]
  | .rare => [.rare, .common, .uncommon]
  | _ => []

def RewardRarityStock.nextAvailable (stock : RewardRarityStock) (rolled : CardRarity) :
    Option { rarity : CardRarity // 0 < (stock.get rarity).size } :=
  (rewardRarityOrder rolled).findSome? fun rarity =>
    if h : 0 < (stock.get rarity).size then some ⟨rarity, h⟩ else none

private theorem rewardRarity_rare_wrap (stock : RewardRarityStock)
    (emptyRare : ¬ 0 < stock.rare.size) (hasCommon : 0 < stock.common.size) :
    (stock.nextAvailable .rare).map Subtype.val = some .common := by
  simp [RewardRarityStock.nextAvailable, rewardRarityOrder, List.findSome?, RewardRarityStock.get,
    emptyRare, hasCommon]

/-- Roll the three A0 regular or boss card choices, before reward modification hooks.
    Retain the original model and upgrade roll without constructing a mutable card.
    Rarity pity updates from the roll, not the fallback rarity. -/
def rollStandardCombatCards (candidates : List RewardCardCandidate) (actIndex : Nat) (kind : CardRarityOddsType)
    (odds : CardRarityOddsF32) (rng : Rng) :
    Except String (List RolledRewardCard × CardRarityOddsF32 × Rng) := do
  unless actIndex < 3 do throw "standard combat card rewards require act index 0, 1, or 2"
  unless kind == .regularEncounter || kind == .bossEncounter do
    throw "standard combat card rewards require regular or boss odds"
  if odds.isScarcity then throw "standard combat card rewards require A0 rarity odds"
  let mut stock ← makeCombatRewardStock candidates
  let mut cards := []
  let mut odds := odds
  let mut rng := rng
  for i in [:3] do
    let (rolled, nextOdds, rarityRng) := odds.roll kind rng
    let some ⟨rarity, nonempty⟩ := stock.nextAvailable rolled |
      throw "not enough eligible cards for a standard combat reward"
    let bucket := stock.get rarity
    let selection := rarityRng.nextInt bucket.size
    let index := selection.1
    have inBounds : index < bucket.size := Rng.nextInt_lt rarityRng nonempty
    let card := bucket[index]'inBounds
    let (sample, nextRng) := CardRarityOddsF32.nextFloat selection.2
    let some (maxUpgrade, _) := Sts2Model.Catalog.cardUpgradeSpec card.modelId.entry |
      throw s!"missing canonical reward upgrade cap: {card.modelId.entry}"
    let upgraded := maxUpgrade > 0 && rollsCombatRewardUpgrade actIndex rarity sample
    cards := ⟨card, upgraded⟩ :: cards
    if i < 2 then
      -- The canonical ID is now absent from every bucket, including on rarity wrap.
      stock := stock.set rarity (bucket.eraseIdx index inBounds)
    odds := nextOdds
    rng := nextRng
  return (cards.reverse, odds, rng)

end Sts2Model.Run
