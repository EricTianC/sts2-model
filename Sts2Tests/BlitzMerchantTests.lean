import Sts2Model.Run.Expedition.BlitzMerchant
import Sts2Model.Content.Modifiers.Pools
import Sts2Model.Content.Registry

namespace Sts2Tests.BlitzMerchantTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def env := vanillaEffectEnv

private def enter (seed : UInt64) (bag : RelicGrabBag := {}) : Except String Expedition := do
  let some (p, next) := defectTemplate.mkStarterPlayer env | throw "missing starter deck"
  let pools ← modeCharacterPools ⟨.blitz, 0⟩ p
    { rewards := ⟨true,true,true,true,true,true⟩, colorless := ⟨true,true,true,true,true⟩
      relics := ⟨true,true,true,true,true,true,true⟩ } false []
  let streams := { PlayerRunRngs.ofSeeded (PlayerRngSet.fromNativeSeed seed) with shops := some (Rng.ofSeed seed) }
  let room : Expedition :=
    { phase := .room, currentHp := 42, maxHp := 75, actCount := 3, nextInstanceId := next
      nativeCharacterPools := some pools, standardRewardPools := some pools.combatRewardPools
      personalRelicBag := some bag
      nav := { runState := { players := [p], gameMode := .blitz, currentRoom := .shop, gold := 0 }
               currentCoord := ⟨3,1⟩, actMap := linearActMap [.shop], playerRngs := [(p.playerId, streams)]
               grabBag := bag } }
  room.stockBlitz env

private def counters (s : Expedition) : Option (Nat × Nat) := do
  let rng := s.nav.rngsFor 1
  return ((← rng.shops).counter, (← rng.rewards).counter)

/-- A constructor draw is interleaved with stock generation. Canceling Glam
    draws nothing and removing the resulting curse is a free shop removal. -/
private def liveStock : Except String Bool := do
  let s ← enter 1
  let some shop := s.blitzShop | throw "missing Blitz shop"
  let canceled ← s.purchaseBlitz env 5 .glam (some [])
  let owner ← s.singlePlayer
  let empty := { s with nav.runState.players := [{ owner with deck := [] }] }
  let stillEnabled := (← empty.blitzChoices env).map (·.1)
  let glammed ← canceled.purchaseBlitz env 5 .glam (some [1])
  let some curse := (← glammed.singlePlayer).deck.getLast? | throw "missing curse"
  let enchanted ← glammed.purchaseBlitz env 0 .cardEnchant (some [2])
  let some (_, _, some prompt) := (← enchanted.blitzChoices env).find? (·.1 == 2) | throw "missing purge"
  let sold ← enchanted.purchaseBlitz env 2 .cardRemoval (some (← prompt.decode [0]))
  let owner ← sold.singlePlayer
  let left ← sold.leaveBlitz
  let [visit] := left.blitzHistory | throw "missing shop history"
  return shop.entries.map (·.kind) == [.cardEnchant, .colorlessCardReward, .cardRemoval,
      .enchantedCardReward, .upgradedCardReward, .glam] && counters s == some (7,0) && canceled == s &&
    stillEnabled == [1,3,4] &&
    !(glammed.purchaseBlitz env 0 .cardEnchant (some [1])).isOk &&
    curse.modelId == ModelId.mkCard "GUILTY" && prompt.candidates.head? == some curse.instanceId &&
    (owner.deck[0]?.bind (·.enchantment)).map (·.modelId.entry) == some "GLAM" &&
    (owner.deck[1]?.bind (·.enchantment)).map (·.modelId.entry) == some "STEADY" &&
    !owner.deck.any (·.instanceId == curse.instanceId) && sold.shopRemovals == 1 && sold.nav.runState.gold == 0 &&
    (← sold.blitzChoices env).isEmpty && !(sold.purchaseBlitz env 1 .colorlessCardReward).isOk &&
    visit.choices.map (·.kind) == [.glam, .cardEnchant, .cardRemoval, .colorlessCardReward,
      .enchantedCardReward, .upgradedCardReward] && visit.choices.map (·.wasPicked) == [true,true,true,false,false,false]

/-- TwoMoreChoices grants two before spending one. CardRewards keeps its
    pick reserved through both independent skips and only then commits it. -/
private def nestedSkips : Except String Bool := do
  let initial ← enter 3
  let extra ← initial.purchaseBlitz env 5 .twoMoreChoices
  let random ← extra.purchaseBlitz env 1 .randomUpgrades
  let openRewards ← random.purchaseBlitz env 3 .cardRewards
  let skipped ← openRewards.step env (.skipReward 1)
  let both ← skipped.step env (.skipReward 0)
  let done ← both.step env .leaveRewards
  return extra.blitzShop.map (·.choicesRemaining) == some 4 &&
    (← random.singlePlayer).deck.countP (·.upgradeLevel == 1) == 2 && counters random == some (9,0) &&
    counters openRewards == some (27,0) && !(skipped.step env .leaveRewards).isOk &&
    !(skipped.purchaseBlitz env 4 .cardRemoval (some [1])).isOk && !skipped.leaveBlitz.isOk &&
    both.blitzShop.bind (·.pending) == some 3 && both.blitzShop.map (·.choicesRemaining) == some 3 &&
    done.phase == .room && done.blitzShop.map (·.choicesRemaining) == some 2 &&
    (← done.blitzChoices env).map (·.1) == [0,2,4] && !(done.resumeBlitz env).isOk

/-- Unlike rare-only Blitz rolls, the three uniform rows use the Rewards
    stream. Neither their upgrade roll nor their pity modifier is enabled. -/
private def rarityStreams : Except String Bool := do
  let s ← enter 0
  let pending ← s.purchaseBlitz env 5 .cardRewardOfEachRarity
  let mut tiers := []
  for row in pending.rewards do
    let .rolledCards cards ← row.select 0 | throw "missing uniform cards"
    unless cards.length == 3 && (cards.map (·.modelId)).eraseDups.length == 3 && !cards.any (·.upgraded) do
      throw "invalid uniform row"
    tiers := (cards.map (·.candidate.rarity)).eraseDups :: tiers
  let some curse := (← pending.singlePlayer).deck.getLast? | throw "missing curse"
  return tiers.reverse == [[.common], [.uncommon], [.rare]] && counters s == some (7,0) &&
    counters pending == some (8,9) && curse.modelId == ModelId.mkCard "INJURY" &&
    pending.nav.rarityOdds == s.nav.rarityOdds

/-- Pull both relics from the back before any claim. The second one remains
    removed even if skipped. The first one's ordinary pickup raises HP. -/
private def relics : Except String Bool := do
  let anchor := ModelId.mkRelic "ANCHOR"
  let pear := ModelId.mkRelic "PEAR"
  let flower := ModelId.mkRelic "HAPPY_FLOWER"
  let other := ModelId.mkRelic "AKABEKO"
  let s ← enter 9 { common := [anchor, flower], uncommon := [other, pear] }
  let pending ← s.purchaseBlitz env 5 .twoRelics
  let [.independent (.relic a) _, .independent (.relic b) _] := pending.rewards | throw "missing relics"
  let taken ← pending.step env (.claimRelic 0)
  let done ← (← taken.step env (.skipReward 1)).step env .leaveRewards
  let some personal := done.personalRelicBag | throw "missing bag"
  return a == pear && b == flower && counters pending == some (9,0) && personal == done.nav.grabBag &&
    personal.common == [anchor] && personal.uncommon == [other] && done.currentHp == 52 && done.maxHp == 85 &&
    done.blitzShop.map (·.choicesRemaining) == some 2 && (← done.singlePlayer).relics.any (·.modelId == pear)

/-- FullHeal charges a curse before granting max HP. Potions increases the
    capacity before opening rewards and is not rolled back on a skip. -/
private def potionAndHeal : Except String Bool := do
  let s ← enter 15
  let healed ← s.purchaseBlitz env 5 .fullHealAndMaxHp
  let pending ← healed.purchaseBlitz env 3 .potions
  let [.independent (.potion _) _, .independent (.potion _) _] := pending.rewards | throw "missing potions"
  let done ← (← (← pending.step env (.skipReward 0)).step env (.skipReward 1)).step env .leaveRewards
  let p ← done.singlePlayer
  return healed.currentHp == 81 && healed.maxHp == 81 && p.deck.getLast?.map (·.modelId.entry) == some "WRITHE" &&
    p.potions == [none,none,none,none] && counters done == some (12,0) && done.blitzShop.map (·.choicesRemaining) == some 1

def allBlitzMerchantTests : List (String × Bool) :=
  [ ("blitz_merchant_live_cancellation_and_purge", liveStock)
  , ("blitz_merchant_reservation_and_skip", nestedSkips)
  , ("blitz_merchant_uniform_streams", rarityStreams)
  , ("blitz_merchant_personal_back_pulls", relics)
  , ("blitz_merchant_slot_and_heal", potionAndHeal) ]
  |>.map fun (name, result) => (name, result.toOption == some true)

end Sts2Tests.BlitzMerchantTests
