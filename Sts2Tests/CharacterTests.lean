/-
  Executable tests covering all 6 playable characters (`100%`), all 6 starter
  relics, epoch unlocks, startup relic grab bags, merchant stocking, and
  end-to-end Expedition combat + native rewards across the 5 newly modeled characters.
-/
import Sts2Model
import Sts2Model.Run.Expedition

namespace Sts2Tests.CharacterTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Catalog
open Sts2Model.Run

private def allRelicsMap : List String :=
  allRelics.map (·.id)

private def allPotionsMap : List String :=
  allPotionDefs.map (·.id)

private def allCharacterRewardUnlocks : CharacterRewardUnlocks :=
  { char2 := true, char4 := true, char5 := true, char7 := true, potion1 := true, potion2 := true }

private def allCharacterRelicUnlocks : CharacterRelicUnlocks :=
  { relic1 := true, relic2 := true, relic3 := true, relic4 := true, relic5 := true, char3 := true, char6 := true }

private def allColorlessUnlocks : ColorlessShopUnlocks :=
  { colorless1 := true, colorless2 := true, colorless3 := true, colorless4 := true, colorless5 := true }

private def allUnlocks : CharacterNativeUnlocks :=
  { rewards := allCharacterRewardUnlocks, colorless := allColorlessUnlocks, relics := allCharacterRelicUnlocks }

private def checkTemplatesComplete : Bool :=
  let reg := vanillaBehaviorRegistry {}
  let expectedEntries := ["IRONCLAD", "SILENT", "DEFECT", "NECROBINDER", "REGENT", "FOOL"]
  let lookupOk := allCharacterPoolData.length == 6 &&
    expectedEntries.all (fun e => (lookupCharacterPoolData e).isSome)
  let statsOk :=
    ironcladPoolData.startingHp == 80 && ironcladPoolData.baseOrbSlots == 0 && ironcladPoolData.baseArrowSlots == 0 &&
    silentPoolData.startingHp == 70 && silentPoolData.baseOrbSlots == 0 && silentPoolData.baseArrowSlots == 0 &&
    defectPoolData.startingHp == 75 && defectPoolData.baseOrbSlots == 3 && defectPoolData.baseArrowSlots == 0 &&
    necrobinderPoolData.startingHp == 66 && necrobinderPoolData.baseOrbSlots == 0 && necrobinderPoolData.baseArrowSlots == 0 &&
    regentPoolData.startingHp == 75 && regentPoolData.baseOrbSlots == 0 && regentPoolData.baseArrowSlots == 0 &&
    foolPoolData.startingHp == 77 && foolPoolData.baseOrbSlots == 0 && foolPoolData.baseArrowSlots == 1
  let poolsOk := allCharacterPoolData.all fun d =>
    let tpl := d.toTemplate
    let starterOk := match tpl.mkStarterPlayer vanillaEffectEnv 1 101 1 with
      | some (p, nextId) =>
          p.deck.length == d.startingDeckEntries.length &&
          nextId == 1 + d.startingDeckEntries.length &&
          p.gold == d.startingGold &&
          p.baseOrbSlots == d.baseOrbSlots &&
          p.baseArrowSlots == d.baseArrowSlots &&
          p.relics.length == 1 &&
          p.relics.all (fun r => r.rarity == .starter && allRelicsMap.contains r.modelId.entry) &&
          p.deck.all (fun c => (vanillaCardEffect c).any (!·.isOpaque))
      | none => false
    let cardsOk := d.rewardCardRows.all (fun r => (lookupCardDef r.1).isSome)
    let relicsOk := d.relicPoolRows.length == 8 &&
      d.relicPoolRows.all (fun r => allRelicsMap.contains r.1)
    let potionsOk := d.classPotionRows.length == 3 &&
      d.classPotionRows.all (fun r => allPotionsMap.contains r.1)
    let regOk := d.startingRelics.all fun mid =>
      (reg mid).modifyMaxEnergy { ref := .relic 1 mid }
        { playerId := 1, creatureId := 101, characterId := d.characterId } Dec.one == Dec.one
    starterOk && cardsOk && relicsOk && potionsOk && regOk
  lookupOk && statsOk && poolsOk

private def checkStarterRelicsOpening : Bool :=
  let regAt := vanillaBehaviorRegistry
  -- 1. BURNING_BLOOD: heals alive owner +6 on combat victory, skips dead creature
  let pBurn : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , relics := [{ modelId := ModelId.mkRelic "BURNING_BLOOD", rarity := .starter }] }
  let csBurnAlive : CombatState :=
    { players := [pBurn]
    , allies := [{ id := 101, modelId := pBurn.characterId, side := .player, playerId := some 1, currentHp := 50, maxHp := 80 }]
    , enemies := [{ id := 200, modelId := ModelId.mkMonster "SLIME", side := .enemy, currentHp := 0, maxHp := 10 }]
    , isInProgress := true }
  let (wonAlive, outAlive) := checkWinCondition csBurnAlive (regAt csBurnAlive)
  let burnOk := outAlive == .victory && (wonAlive.findCreature 101).any (·.currentHp == 56)

  -- 2. CRACKED_CORE: channels 1 Lightning turn 1 in prepareSideTurn, skips turn 2
  let pCore : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT"
    , baseOrbSlots := 3
    , relics := [{ modelId := ModelId.mkRelic "CRACKED_CORE", rarity := .starter }]
    , combatState := some { energy := 3, turnNumber := 1, orbQueue := { capacity := 3 } } }
  let csCoreT1 : CombatState :=
    { players := [pCore]
    , allies := [{ id := 101, modelId := pCore.characterId, side := .player, playerId := some 1, currentHp := 75, maxHp := 75 }]
    , enemies := [{ id := 200, modelId := ModelId.mkMonster "SLIME", side := .enemy, currentHp := 10, maxHp := 10 }]
    , isInProgress := true }
  let csAfterT1 := prepareSideTurn csCoreT1 (regAt csCoreT1) .player
  let csCoreT2 := csAfterT1.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let csAfterT2 := prepareSideTurn csCoreT2 (regAt csCoreT2) .player
  let coreOrbs1 := ((csAfterT1.findPlayer 1).bind (·.combatState)).map (·.orbQueue.orbs.map (·.kind))
  let coreOrbs2 := ((csAfterT2.findPlayer 1).bind (·.combatState)).map (·.orbQueue.orbs.map (·.kind))
  let coreOk := coreOrbs1 == some [.lightning] && coreOrbs2 == some [.lightning]

  -- 3. DIVINE_RIGHT (+3 stars) & SONG_BOW (+6 AimPower) via runCombatOpeningHooks
  let pReg : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "REGENT"
    , relics := [{ modelId := ModelId.mkRelic "DIVINE_RIGHT", rarity := .starter }]
    , combatState := some { energy := 3, stars := 0, turnNumber := 1 } }
  let pFool : Player :=
    { playerId := 2, creatureId := 102, characterId := ModelId.mkCharacter "FOOL"
    , baseArrowSlots := 1
    , relics := [{ modelId := ModelId.mkRelic "SONG_BOW", rarity := .starter }]
    , combatState := some { energy := 3, turnNumber := 1, arrows := [{}] } }
  let csOpen : CombatState :=
    { players := [pReg, pFool]
    , allies :=
        [ { id := 101, modelId := pReg.characterId, side := .player, playerId := some 1, currentHp := 75, maxHp := 75 }
        , { id := 102, modelId := pFool.characterId, side := .player, playerId := some 2, currentHp := 77, maxHp := 77 } ]
    , enemies := [{ id := 200, modelId := ModelId.mkMonster "SLIME", side := .enemy, currentHp := 10, maxHp := 10 }]
    , isInProgress := true }
  let rsOpen : RunState := { players := [pReg, pFool] }
  let csOpened := runCombatOpeningHooks csOpen rsOpen regAt
  let starsOk := ((csOpened.findPlayer 1).bind (·.combatState)).map (·.stars) == some 3
  let aimOk := (csOpened.findCreature 102).any (fun c => c.getPowerAmount (ModelId.mkPower "AIM_POWER") == 6)

  burnOk && coreOk && starsOk && aimOk

private def checkEpochUnlocksAndPools : Bool :=
  let newChars :=
    [ (ironcladPoolData, 85, ["BLOOD_POTION", "SOLDIERS_STEW", "ASHWATER"])
    , (defectPoolData, 86, ["FOCUS_POTION", "ESSENCE_OF_DARKNESS", "POTION_OF_CAPACITY"])
    , (necrobinderPoolData, 86, ["POTION_OF_DOOM", "POT_OF_GHOULS", "BONE_BREW"])
    , (regentPoolData, 86, ["STAR_POTION", "COSMIC_CONCOCTION", "KINGS_COURAGE"])
    , (foolPoolData, 84, ["PRECISION_POTION", "BOTTLED_SONG", "CRYSTALLINE_EUPHORIA"]) ]
  newChars.all fun (d, expectedSoloCount, expectedClassPots) =>
    let lockedCards := d.orderedCards {}
    let fullCards := d.orderedCards allCharacterRewardUnlocks
    let (lockedShared, lockedClass) := d.unlockedRelics {}
    let (_, fullClass) := d.unlockedRelics allCharacterRelicUnlocks
    let lockedPots := d.rewardPotions {}
    let fullPots := d.rewardPotions allCharacterRewardUnlocks
    let lockedOk := lockedCards.length < fullCards.length &&
      lockedShared.length < sharedRelicPoolRows.length &&
      lockedClass.length == 2 &&
      match lockedPots with
      | .ok ps => ps.all (fun p => !expectedClassPots.contains p.modelId.entry)
      | .error _ => false
    let fullOk := fullCards.length == expectedSoloCount &&
      fullClass.length == 8 &&
      match fullPots with
      | .ok ps => (ps.take 3).map (·.modelId.entry) == expectedClassPots
      | .error _ => false
    lockedOk && fullOk

private def checkStartupRelicBagsAll5 : Bool :=
  let newChars := [ironcladPoolData, defectPoolData, necrobinderPoolData, regentPoolData, foolPoolData]
  newChars.all fun d =>
    match d.initializeRelicBags allCharacterRelicUnlocks (Rng.ofSeed 43) with
    | .error _ => false
    | .ok bags =>
        let classEntries := d.relicPoolRows.map (·.1)
        let classPersonal := d.relicPoolRows.filterMap fun (id, rar, _, _, _) =>
          if RelicGrabBag.isPersonalRarity rar then some id else none
        let allSharedIds := bags.shared.common ++ bags.shared.uncommon ++ bags.shared.rare ++ bags.shared.shop
        let allPersonalIds := bags.personal.common ++ bags.personal.uncommon ++ bags.personal.rare ++ bags.personal.shop
        bags.upfront.counter > 0 &&
        allSharedIds.all (fun m => !classEntries.contains m.entry) &&
        classPersonal.all (fun id => allPersonalIds.any (·.entry == id))

private def mkTestMap : ActMap :=
  let start : MapCoord := ⟨3, 0⟩
  let roomA : MapCoord := ⟨3, 1⟩
  let roomB : MapCoord := ⟨3, 2⟩
  let boss : MapCoord := ⟨3, 3⟩
  { startPoint := start
  , bossPoint := boss
  , points :=
      [ ⟨start, .monster, [roomA]⟩
      , ⟨roomA, .shop, [roomB]⟩
      , ⟨roomB, .monster, [boss]⟩
      , ⟨boss, .boss, []⟩ ] }

private def mkShopStartMap : ActMap :=
  let start : MapCoord := ⟨3, 0⟩
  let boss : MapCoord := ⟨3, 1⟩
  { startPoint := start
  , bossPoint := boss
  , points :=
      [ ⟨start, .shop, [boss]⟩
      , ⟨boss, .boss, []⟩ ] }

private def mkCharExpedition (d : CharacterPoolData) (hp : Nat) (map : ActMap := mkTestMap) :
    Except String Expedition := do
  let some (player, nextId) := d.toTemplate.mkStarterPlayer vanillaEffectEnv 1 101 1
    | throw s!"failed starter player for {d.label}"
  let seed : UInt64 := 777
  let rs : RunState :=
    { players := [player], ascensionLevel := 0, gold := player.gold
    , runSeed := seed, rngSet := RunRngSet.fromNativeSeed seed }
  let exp0 : Expedition :=
    { nav := { runState := rs, actMap := map, currentCoord := map.startPoint }
    , currentHp := hp, maxHp := d.startingHp, actCount := 3, nextInstanceId := nextId }
  exp0.initializeCharacterNativePools d allUnlocks

private def checkNativeMerchantPoolsAll5 : Bool :=
  let cases :=
    [ (ironcladPoolData, "BRIMSTONE")
    , (defectPoolData, "RUNIC_CAPACITOR")
    , (necrobinderPoolData, "UNDYING_SIGIL")
    , (regentPoolData, "VITRUVIAN_MINION")
    , (foolPoolData, "BIZARRE_LAMP") ]
  cases.all fun (d, shopRelic) =>
    let latePoolOk := match d.merchantPools allUnlocks 45 with
      | .ok mp =>
          mp.relicRules.any (fun r => r.modelId.entry == shopRelic && r.allowedInShop && r.allowedInRun)
      | .error _ => false
    let expShopOk := match (do
        let exp0 ← mkCharExpedition d d.startingHp mkShopStartMap
        let expRoom ← exp0.step vanillaEffectEnv (.enterPoint ⟨3, 0⟩ .shop)
        expRoom.step vanillaEffectEnv .stockCharacterMerchant) with
      | .ok stocked =>
          stocked.merchantStock.any fun s =>
            s.native.any (fun n => n.cards.length == 7 && n.relics.length == 3 && n.potions.length == 3)
      | .error _ => false
    latePoolOk && expShopOk

private def checkExpeditionCombatRewardsAll5 : Bool :=
  let cases :=
    [ (ironcladPoolData, 70, 76, fun (cs : CombatState) =>
        (cs.findPlayer 1).any (·.relics.any (·.modelId.entry == "BURNING_BLOOD")))
    , (defectPoolData, 75, 75, fun (cs : CombatState) =>
        ((cs.findPlayer 1).bind (·.combatState)).any fun pcs =>
          pcs.orbQueue.capacity == 3 && pcs.orbQueue.orbs.map (·.kind) == [.lightning])
    , (necrobinderPoolData, 66, 66, fun (cs : CombatState) =>
        cs.allies.any fun c => c.petOwnerId == some 1 && c.isAlive)
    , (regentPoolData, 75, 75, fun (cs : CombatState) =>
        ((cs.findPlayer 1).bind (·.combatState)).any (·.stars == 3))
    , (foolPoolData, 77, 77, fun (cs : CombatState) =>
        ((cs.findPlayer 1).bind (·.combatState)).any (·.arrows.length == 1) &&
        (cs.findCreature 101).any (·.getPowerAmount (ModelId.mkPower "AIM_POWER") == 6)) ]
  cases.all fun (d, startHp, endHp, openingCheck) =>
    match (do
      let exp0 ← mkCharExpedition d startHp
      let expRoom ← exp0.step vanillaEffectEnv (.enterPoint ⟨3, 0⟩ .monster)
      let enemy : Creature :=
        { id := 200, side := .enemy, modelId := ModelId.mkMonster "TINY_SLIME", currentHp := 4, maxHp := 4 }
      let enc : ExpeditionEncounter :=
        { id := ⟨"ENCOUNTER", s!"{d.characterId.entry}_TEST"⟩, enemies := [enemy] }
      let expCombat ← expRoom.step vanillaEffectEnv (.startEncounter enc)
      let some cs := expCombat.combat | throw "missing combat state"
      unless openingCheck cs do throw s!"opening check failed for {d.label}"
      let some pcs := (cs.findPlayer 1).bind (·.combatState) | throw "missing player combat state"
      let some atk := pcs.piles.hand.find? (fun (c : CardInstance) => c.cardType == CardType.attack)
        | throw s!"missing attack card in opening hand for {d.label}"
      let expWon ← expCombat.step vanillaEffectEnv (.combatInput (.playCard atk.instanceId (some 200)))
      unless expWon.phase == ExpeditionPhase.rewards && expWon.currentHp == endHp do
        throw s!"unexpected post-combat state for {d.label}: hp={expWon.currentHp}"
      let expGold ← expWon.step vanillaEffectEnv (.claimGold 0)
      let mut cur := expGold
      if let some potIdx := cur.rewards.findIdx? (fun
          | ExpeditionReward.independent (.potion _) .pending => true
          | _ => false) then
        cur ← cur.step vanillaEffectEnv (.skipReward potIdx)
      let cardRewardIdx? := cur.rewards.findIdx? fun
        | ExpeditionReward.independent (.rolledCards _) .pending => true
        | _ => false
      let some cardIdx := cardRewardIdx? | throw "missing rolled card reward"
      let expCard ← cur.step vanillaEffectEnv (.chooseCard cardIdx 0)
      let expLeft ← expCard.step vanillaEffectEnv .leaveRewards
      pure (expLeft.phase == ExpeditionPhase.map)) with
    | .ok ok => ok
    | .error _ => false

def allCharacterTests : List (String × Bool) :=
  [ ("character_templates_6_complete", checkTemplatesComplete)
  , ("character_starter_relics_opening", checkStarterRelicsOpening)
  , ("character_epoch_unlocks_and_pools", checkEpochUnlocksAndPools)
  , ("character_startup_relic_bags_all_5", checkStartupRelicBagsAll5)
  , ("character_native_merchant_pools_all_5", checkNativeMerchantPoolsAll5)
  , ("character_expedition_combat_rewards_all_5", checkExpeditionCombatRewardsAll5) ]

end Sts2Tests.CharacterTests
