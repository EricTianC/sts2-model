import Sts2Model.Run.CardRewardRoll

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

inductive PotionRewardRarity where
  | common | uncommon | rare
  deriving Repr, DecidableEq

namespace PotionRewardRarity

/-- PotionFactory uses inclusive thresholds on the float result, unlike CardRarityOdds. -/
def fromSample (sample : Float32) : PotionRewardRarity :=
  if sample ≤ (0.1 : Float32) then .rare
  else if sample ≤ (0.35 : Float32) then .uncommon
  else .common

end PotionRewardRarity

structure RewardPotionCandidate where
  modelId : ModelId
  rarity : PotionRewardRarity
  deriving Repr, DecidableEq

/-- Full, ordered candidates after native eligibility/unlock and pool hooks have been resolved.
    For potions, the character pool precedes the shared pool. This is not a list of only modeled effects. -/
structure StandardCombatRewardPools where
  potions : List RewardPotionCandidate
  cards : List RewardCardCandidate
  deriving Repr, DecidableEq

structure RolledCombatRewards where
  gold : Option Nat := none
  potion : Option ModelId := none
  cards : List RolledRewardCard := []
  potionOdds : PotionRewardOdds
  rarityOdds : CardRarityOddsF32
  rewardsRng : Rng
  deriving Repr, DecidableEq

def validOrderedPotionPool (pool : List RewardPotionCandidate) : Bool :=
  pool.all (·.modelId.category == ModelCategory.potion.slug) &&
    (pool.map (·.modelId)).eraseDups.length == pool.length

/-- PotionFactory rolls rarity first and samples from that rarity in original order. -/
def rollPotionCandidate (pool : List RewardPotionCandidate) (rng : Rng) :
    Except String (RewardPotionCandidate × Rng) := do
  let (sample, afterRarity) := CardRarityOddsF32.nextFloat rng
  let rarity := PotionRewardRarity.fromSample sample
  let choices := pool.filter (·.rarity == rarity)
  if h : 0 < choices.length then
    let picked := afterRarity.nextInt choices.length
    let candidate := choices[picked.1]'(Rng.nextInt_lt afterRarity h)
    return (candidate, picked.2)
  else throw s!"missing potion candidates for {repr rarity}"

/-- `RewardsSet.WithRewardsFromRoom` rolls the drop first; population then happens in
    gold, potion, card order on the same player Rewards stream. Scope: ordinary A0
    monster rooms and bosses, no replacements or extras. Final bosses have no defaults. -/
def rollStandardCombatRewards (upgradeSpec : CardUpgradeLookup)
    (pool : StandardCombatRewardPools) (actIndex : Nat)
    (room : RoomType) (potionOdds : PotionRewardOdds) (rarityOdds : CardRarityOddsF32) (rng : Rng)
    (forcePotion : Bool := false) : Except String RolledCombatRewards := do
  unless actIndex < 3 && !rarityOdds.isScarcity && (room == .monster || room == .boss) do
    throw "unmodeled standard combat reward context"
  if room == .boss && actIndex == 2 then
    return { potionOdds, rarityOdds, rewardsRng := rng }
  unless validOrderedPotionPool pool.potions do throw "invalid ordered potion reward pool"
  let (drops, potionOdds, afterDrop) := potionOdds.roll room rng forcePotion
  let (minGold, span, kind) : Nat × Nat × CardRarityOddsType :=
    if room == .boss then (100, 1, .bossEncounter) else (10, 11, .regularEncounter)
  let (offset, afterGold) := afterDrop.nextInt span
  let (potion, afterPotion) ← if drops then do
    let (potion, next) ← rollPotionCandidate pool.potions afterGold
    pure (some potion.modelId, next)
  else pure (none, afterGold)
  let (cards, rarityOdds, rewardsRng) ← rollStandardCombatCards upgradeSpec pool.cards actIndex kind rarityOdds afterPotion
  return { gold := some (minGold + offset), potion, cards, potionOdds, rarityOdds, rewardsRng }

theorem lastBoss_doesNotRollDefaults (upgradeSpec : CardUpgradeLookup)
    (pool : StandardCombatRewardPools) (odds : PotionRewardOdds)
    (rarity : CardRarityOddsF32) (rng : Rng) (forced : Bool) (h : rarity.isScarcity = false) :
    rollStandardCombatRewards upgradeSpec pool 2 .boss odds rarity rng forced =
      .ok { potionOdds := odds, rarityOdds := rarity, rewardsRng := rng } := by
  simp [rollStandardCombatRewards, h] <;> rfl

end Sts2Model.Run
