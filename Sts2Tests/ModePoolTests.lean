import Sts2Model.Content.Modifiers.Pools
import Sts2Model.Content.Cards.Fool

namespace Sts2Tests.ModePoolTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def full : CharacterNativeUnlocks :=
  { rewards := ⟨true, true, true, true, true, true⟩
    colorless := ⟨true, true, true, true, true⟩
    relics := ⟨true, true, true, true, true, true, true⟩ }

private def seat (id : ModelId) : Player := { playerId := 1, creatureId := 0, characterId := id }
private def extra (id : ModelId) : ModifierSelection := ⟨ModelId.mkModifier "CHARACTER_CARDS", some id⟩
private def relic := ModelId.mkRelic
private def names (cards : List RewardCardCandidate) := cards.map (·.modelId.entry)

-- The standard merchant's reference path builds the seven slots directly from data.
private def ordinary : Except String Bool := do
  let bags ← regentPoolData.initializeRelicBags full.relics (Rng.ofSeed 122)
  let roll := fun pools => rollStandardMerchantStock pools { isScarcity := true }
    bags.personal bags.shared (Rng.ofSeed 725)
  let expected ← roll (← regentPoolData.merchantPools full 41)
  let daily := ["ALL_STAR", "HOARDER", "MIDAS"].map fun id => (⟨ModelId.mkModifier id, none⟩ : ModifierSelection)
  for profile in [RunConfig.standard 10, ⟨.dread, 10⟩, ⟨.daily, 10⟩] do
    let spec ← modeCharacterPools profile (seat regentCharacterId) full false
      (if profile.mode == .daily then daily else [])
    unless (← roll (spec.merchantPoolsForFloor 41)) == expected &&
      (names spec.combatRewardPools.cards).contains "ROYALTIES" do return false
  return true

private def blitzClasses : Except String Bool := do
  for multi in [false, true] do
    let p := seat regentCharacterId
    let spec ← modeCharacterPools ⟨.blitz, 5⟩ p full multi []
    let standard ← regentPoolData.partyPoolSpec full multi
    let pool := spec.combatRewardPools
    let some own := spec.classCardPools.lookup regentCharacterId | throw "missing Regent class"
    let some foreign := spec.classCardPools.lookup ironcladCharacterId | throw "missing Ironclad class"
    unless spec.classCardPools.map Prod.fst == modifierCharacters && own == pool.cards &&
        names own == (names standard.combatRewardPools.cards).erase "ROYALTIES" &&
        names pool.colorlessCards == ((names standard.combatRewardPools.colorlessCards).erase
          "HAND_OF_GREED").erase "MY_SHINIES" &&
        (names foreign).contains "BLAZE" == multi && (names pool.colorlessCards).contains "MIMIC" == multi &&
        pool.potions == standard.potions && (pool.potions.take 4).map (·.modelId.entry) ==
          ["STAR_POTION", "COSMIC_CONCOCTION", "KINGS_COURAGE", "ATTACK_POTION"] do return false
  return true

-- Selecting a locked class in Custom doesn't grant it to Prismatic Gem, or reveal its card epochs.
private def recorded : Except String Bool := do
  let epochs := ["DEFECT1_EPOCH", "DEFECT2_EPOCH", "POTION2_EPOCH", "REGENT5_EPOCH"]
  let p := { seat ironcladCharacterId with unlockedEpochIds := some epochs }
  let spec ← modeCharacterPools ⟨.blitz, 0⟩ p { rewards.potion2 := true } true [extra regentCharacterId]
  let some other := spec.classCardPools.lookup defectCharacterId | throw "missing Defect class"
  let mix := names (spec.cardRewardPools [p.characterId] spec.combatRewardPools.cards)
  let potions := spec.potions.map (·.modelId.entry)
  -- Fool2Epoch.cs:32–36 gates Honing, not Quiver, for both rewards and combat generation.
  for revealed in [false, true] do
    let fool := { seat foolCharacterId with
      unlockedEpochIds := some (if revealed then ["FOOL1_EPOCH", "FOOL2_EPOCH"] else ["FOOL1_EPOCH"]) }
    let pools ← modeCharacterPools (.standard 0) fool { rewards.char2 := revealed } false []
    let combat := vanillaCombatCardPool (fun id => foolCards.find? (·.id == id)) .character fool false .all
    for cards in [names pools.combatRewardPools.cards, combat] do
      unless cards.contains "QUIVER" && cards.contains "HONING" == revealed do return false
  return spec.classCardPools.map Prod.fst == [ironcladCharacterId, defectCharacterId] &&
    (names other).contains "LOOP" && !(names other).contains "BARRAGE" &&
    mix.contains "ARSENAL" && mix.contains "CONSTELLATION" && !mix.contains "ROYALTIES" &&
    !mix.contains "SPOILS_OF_BATTLE" && !mix.contains "MOLTEN_FIST" &&
    potions.head? == some "ATTACK_POTION" && potions.contains "SHIP_IN_A_BOTTLE" && !potions.contains "BEETLE_JUICE"

private def orderedUnion : Except String Bool := do
  let p := seat ironcladCharacterId
  let selected := [extra p.characterId, extra silentCharacterId, extra regentCharacterId]
  let spec ← modeCharacterPools (.standard 0) p full false selected
  let base := spec.combatRewardPools
  let silent ← silentPoolData.partyPoolSpec full false
  let regent ← regentPoolData.partyPoolSpec full false
  let foreign := silent.combatRewardPools.cards ++ regent.combatRewardPools.cards
  let prior := base.cards ++ base.colorlessCards
  let all := spec.classCardPools.flatMap Prod.snd ++ base.colorlessCards
  return spec.cardRewardPools [p.characterId] prior == prior ++ foreign &&
    spec.cardRewardPools [] base.colorlessCards == base.colorlessCards ++ base.cards ++ foreign &&
    spec.cardRewardPools modifierCharacters all == all &&
    !(names base.cards).contains "ACROBATICS" && !(names base.cards).contains "ARSENAL"

private def merchantUnion : Except String Bool := do
  let p := seat ironcladCharacterId
  let selected := [extra p.characterId, extra silentCharacterId, extra regentCharacterId]
  let spec ← modeCharacterPools (.standard 0) p full true selected
  let own ← ironcladPoolData.partyPoolSpec full true
  let other ← silentPoolData.partyPoolSpec full true
  let pool := spec.merchantPoolsForFloor 1
  let rng := Rng.ofSeed 514
  let expected ← rollMerchantCards (own.coloredCards ++ other.coloredCards) own.colorlessCards {} rng
  let rolled ← rollMerchantCards pool.colored pool.colorless {} rng
  return rolled == expected && pool.colored == own.coloredCards ++ other.coloredCards &&
    pool.colorless == own.colorlessCards && pool.potions == own.potions

-- Run creation and Neow completion remove from deques only; neither is a pull.
private def modifierTiming : Except String Bool := do
  let bags ← defectPoolData.initializeRelicBags full.relics (Rng.ofSeed 147)
  let deadly := [⟨ModelId.mkModifier "DEADLY_EVENTS", none⟩, ⟨ModelId.mkModifier "DRAFT", none⟩]
  let juzu := relic "JUZU_BRACELET"
  let box := relic "PANDORAS_BOX"
  for bag in [bags.shared, bags.personal] do
    let before := { bag with ancient := box :: bag.ancient, fallback := [juzu] }
    let after := applyModifierRelicRemovals deadly before
    unless bag.common.contains juzu && after == { before with common := bag.common.erase juzu } &&
      applyDeckReplacementRelicRemoval after == { after with ancient := bag.ancient } do return false
  return true

private def blitzLate : Except String Bool := do
  let belt := relic "POTION_BELT"
  let egg := relic "MOLTEN_EGG"
  let anchor := relic "ANCHOR"
  let bag : RelicGrabBag := { common := [relic "REGAL_PILLOW", belt, anchor], rare := [egg, relic "SHOVEL"]
                              fallback := [egg, relic "JUZU_BRACELET", belt, anchor] }
  for multi in [false, true] do
    let spec ← modeCharacterPools ⟨.blitz, 0⟩ (seat ironcladCharacterId) full multi []
    let early := spec.pruneRelicBag 20 bag
    let late := spec.pruneRelicBag 21 early
    let allowed := fun n mid => (spec.merchantRelicRulesForFloor n).any fun r => r.modelId == mid && r.allowedInRun
    unless early == { common := [belt, anchor], rare := [egg], fallback := [egg, belt, anchor] } &&
        late == { common := [anchor], fallback := [anchor] } &&
        allowed 20 belt && !allowed 21 belt && !allowed 20 (relic "REGAL_PILLOW") do return false
  return true

private def sharedEpochs : Except String Bool := do
  let p := { seat ironcladCharacterId with unlockedEpochIds := some [] }
  let spec ← modeCharacterPools (.standard 0) p {} true [] (some { relic4 := true })
  let bag : RelicGrabBag := { rare := [relic "WHITE_STAR", relic "TUNGSTEN_ROD"] }
  let (personal, _) ← ironcladPoolData.initializePersonalRelicBag {} (Rng.ofSeed 272)
  return spec.pruneRelicBag 37 bag == bag && (spec.pruneRelicBag 38 bag).rare == [relic "TUNGSTEN_ROD"] &&
    !personal.rare.contains (relic "TUNGSTEN_ROD") && !(names spec.combatRewardPools.cards).contains "MOLTEN_FIST"

private def malformed : Except String Bool := do
  let p := seat ironcladCharacterId
  let reject := fun mods => !(modeCharacterPools (.standard 0) p full false mods).isOk
  return reject [extra (ModelId.mkCard "DEFECT")] && reject [extra p.characterId, extra p.characterId] &&
    reject [⟨ModelId.mkModifier "CHARACTER_CARDS", none⟩] &&
    !(modeCharacterPools (.standard 0) (seat (ModelId.mkCard "IRONCLAD")) full false []).isOk

def allModePoolTests : List (String × Bool) :=
  [("mode_pool_standard_dread_daily_stock", ordinary), ("mode_pool_blitz_classes", blitzClasses),
   ("mode_pool_recorded_epochs", recorded), ("mode_pool_reward_union", orderedUnion),
   ("mode_pool_merchant_first_foreign", merchantUnion), ("mode_pool_removal_timing", modifierTiming),
   ("mode_pool_blitz_late", blitzLate), ("mode_pool_shared_epochs", sharedEpochs),
   ("mode_pool_invalid_class", malformed)].map fun (name, result) => (name, result.toOption == some true)

end Sts2Tests.ModePoolTests
