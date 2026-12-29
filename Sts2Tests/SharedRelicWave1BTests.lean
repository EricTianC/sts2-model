/-
  Executable behavior tests covering all 25 Stage 1 Wave 1B shared relics and
  their run-level / interactive Turn-1 choice compositions.
-/
import Sts2Model
import Sts2Model.Run.Expedition
import Sts2Tests.Fixtures.MerchantSampling

namespace Sts2Tests.SharedRelicWave1BTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Run
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Tests.Fixtures.MerchantSampling

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId) : CardInstance :=
  (instantiateCard entry pid id).getD default

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 3) (turnNumber : Nat := 1)
    (hand : List CardInstance := []) (draw : List CardInstance := [])
    (relics : List RelicInstance := []) (potions : List (Option PotionInstance) := [none, none, none])
    (phase : PlayerTurnPhase := .play) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy
  , baseOrbSlots := if charEntry == "DEFECT" then 3 else 0
  , relics := relics
  , potions := potions
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , turnNumber := turnNumber
      , phase := phase
      , piles := { hand, draw }
      , orbQueue := { capacity := if charEntry == "DEFECT" then 3 else 0 } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (charEntry : String := "IRONCLAD")
    (hp : Nat := 70) (maxHp : Nat := 70) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkCharacter charEntry
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := maxHp
  , block := blk
  , powers := powers }

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (maxHp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkMonster "BIG_DUMMY"
  , side := .enemy
  , currentHp := hp
  , maxHp := maxHp
  , block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }
  , powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (seed : UInt64 := 4242) (roomType : RoomType := .monster) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , roomType := roomType
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , nextInstanceId := 600
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 2))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 3))
  , combatOrbsRng := some (Rng.ofSeed (seed + 4))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 5))
  , combatPotionGenerationRng := some (Rng.ofSeed (seed + 6)) }

private def findCreature (cs : CombatState) (cid : CreatureId) : Creature :=
  (cs.findCreature cid).getD default

private def playerEnergy (cs : CombatState) (pid : PlayerId) : Nat :=
  ((cs.findPlayer pid).bind (·.combatState)).elim 0 (·.energy)

private def playerPiles (cs : CombatState) (pid : PlayerId) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

private def mkBaseNav (relics : List RelicInstance := []) (gold : Nat := 100)
    (deck : List CardInstance := []) (potions : List (Option PotionInstance) := [none, none, none]) :
    RunNavigationState :=
  let p : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , deck := deck, relics := relics, potions := potions }
  let start : MapCoord := ⟨3, 0⟩
  let shopPt : MapCoord := ⟨3, 1⟩
  let restPt : MapCoord := ⟨3, 2⟩
  let monsterPt : MapCoord := ⟨3, 3⟩
  let elitePt : MapCoord := ⟨3, 4⟩
  let bossPt : MapCoord := ⟨3, 5⟩
  let map : ActMap :=
    { startPoint := start
    , bossPoint := bossPt
    , points :=
        [ ⟨start, .ancient, [shopPt, restPt, monsterPt, elitePt, bossPt]⟩
        , ⟨shopPt, .shop, [restPt, elitePt, bossPt]⟩
        , ⟨restPt, .restSite, [monsterPt, elitePt, bossPt]⟩
        , ⟨monsterPt, .monster, [bossPt]⟩
        , ⟨elitePt, .elite, [bossPt]⟩
        , ⟨bossPt, .boss, []⟩ ] }
  let nav : RunNavigationState :=
    { actMap := map
    , currentCoord := start
    , grabBag := bags
    , runState :=
        { runSeed := 77
        , rngSet := RunRngSet.fromNativeSeed 77
        , currentActIndex := 0
        , gold := gold
        , players := [p] } }
  nav.setPlayerRngs 1
    { rewards := some (Rng.ofSeed 101)
    , shops := some (Rng.ofSeed 202)
    , nonCombatGeneration := some (Rng.ofSeed 303) }

private def shopMerchantPools : StandardMerchantPools :=
  let source := pool
  let attachTemplate (c : MerchantCardCandidate) :=
    let template := (instantiateCard c.candidate.modelId.entry 1 0).map fun card =>
      { card with isCanonical := true }
    { c with candidate.template := template }
  let rule (id : String) (price : Nat) : MerchantRelicRule :=
    ⟨ModelId.mkRelic id, price, true, true⟩
  let rules : List MerchantRelicRule :=
    [ rule "STRAWBERRY" 150, rule "REGAL_PILLOW" 150, rule "POTION_BELT" 150
    , rule "PEAR" 225, rule "ETERNAL_FEATHER" 225, rule "PANTOGRAPH" 225
    , rule "MANGO" 275, rule "WHITE_BEAST_STATUE" 275, rule "STONE_CALENDAR" 275
    , rule "LEES_WAFFLE" 200, rule "SLING_OF_COURAGE" 200, rule "GHOST_SEED" 200 ]
  { source with
    colored := source.colored.map attachTemplate
    colorless := source.colorless.map attachTemplate
    relicRules := rules }

private def wave1BShopBag : RelicGrabBag :=
  let ids := List.map ModelId.mkRelic
  { common := ids ["STRAWBERRY", "REGAL_PILLOW", "POTION_BELT"]
  , uncommon := ids ["PEAR", "ETERNAL_FEATHER", "PANTOGRAPH"]
  , rare := ids ["MANGO", "WHITE_BEAST_STATUE", "STONE_CALENDAR"]
  , shop := ids ["LEES_WAFFLE", "SLING_OF_COURAGE", "GHOST_SEED"] }

private def standardRewardPools : StandardCombatRewardPools :=
  let card (id : String) (rarity : CardRarity) : RewardCardCandidate :=
    ⟨ModelId.mkCard id, rarity, (instantiateCard id 1 0).map fun c => { c with isCanonical := true }⟩
  let pot (id : String) (rarity : PotionRewardRarity) : RewardPotionCandidate :=
    ⟨ModelId.mkPotion id, rarity⟩
  { potions :=
      [ pot "FIRE_POTION" .common
      , pot "BLOCK_POTION" .common
      , pot "EXPLOSIVE_POTION" .uncommon
      , pot "LIQUID_BRONZE" .uncommon
      , pot "FAIRY_IN_A_BOTTLE" .rare ]
  , cards :=
      [ card "POMMEL_STRIKE" .common
      , card "ANGER" .common
      , card "CLEAVE" .common
      , card "SHRUG_IT_OFF" .common
      , card "CLOTHESLINE" .common
      , card "HEADBUTT" .common
      , card "TWIN_STRIKE" .common
      , card "BATTLE_TRANCE" .uncommon
      , card "INFLAME" .uncommon
      , card "SHOCKWAVE" .uncommon
      , card "FEEL_NO_PAIN" .uncommon
      , card "DEMON_FORM" .rare
      , card "IMPERVIOUS" .rare
      , card "BARRICADE" .rare
      , card "FEED" .rare
      , card "FIEND_FIRE" .rare ] }

private def gainHpCheck (id : String) (delta : Nat) (healFull : Bool) : Bool :=
  let nav := mkBaseNav
  match obtainRunRelicWithHp vanillaRunRelicRegistry nav 30 70 1 (ModelId.mkRelic id),
        obtainRunRelicWithHp vanillaRunRelicRegistry nav 0 70 1 (ModelId.mkRelic id) with
  | .ok (nav1, hp1, max1), .ok (_, hpDead, maxDead) =>
      let expectedHp := if healFull then 70 + delta else min (70 + delta) (30 + delta)
      max1 == 70 + delta && hp1 == expectedHp && maxDead == 70 + delta && hpDead == 0 &&
        (nav1.runState.players.head?.any fun p => p.relics.any (·.modelId == ModelId.mkRelic id))
  | _, _ => false

private def testMango : Bool := gainHpCheck "MANGO" 14 false
private def testPear : Bool := gainHpCheck "PEAR" 10 false
private def testStrawberry : Bool := gainHpCheck "STRAWBERRY" 7 false
private def testLeesWaffle : Bool := gainHpCheck "LEES_WAFFLE" 7 true
private def testLoomingFruit : Bool := gainHpCheck "LOOMING_FRUIT" 31 false

private def testOldCoin : Bool :=
  match obtainRunRelicWithHp vanillaRunRelicRegistry (mkBaseNav [] 120) 50 70 1 (ModelId.mkRelic "OLD_COIN") with
  | .ok (nav1, hp1, max1) => nav1.runState.gold == 420 && hp1 == 50 && max1 == 70
  | .error _ => false

private def testPotionBelt : Bool :=
  let nav := mkBaseNav [] 100 [] [some { modelId := ModelId.mkPotion "FIRE_POTION" }, none, none]
  match obtainRunRelicWithHp vanillaRunRelicRegistry nav 50 70 1 (ModelId.mkRelic "POTION_BELT") with
  | .ok (nav1, _, _) =>
      (nav1.runState.players.head?.any fun p =>
        p.potions.length == 5 && p.potions[0]?.join.isSome && p.potions[3]? == some none && p.potions[4]? == some none)
  | .error _ => false

private def testEternalFeather : Bool :=
  let deck := (List.range 12).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (i + 1)
  let p := { (mkBaseNav [{ modelId := ModelId.mkRelic "ETERNAL_FEATHER", rarity := .uncommon }] 0 deck).runState.players[0]! with }
  let (pRest, hpRest) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .restSite .restSite false p 30 70
  let (_, hpMonster) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .monster .monster false p 30 70
  let (_, hpCap) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .restSite .restSite false p 68 70
  pRest.isActiveForHooks && hpRest == 36 && hpMonster == 30 && hpCap == 70

private def testMealTicket : Bool :=
  let p := (mkBaseNav [{ modelId := ModelId.mkRelic "MEAL_TICKET", rarity := .common }]).runState.players[0]!
  let (_, hpShop) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .shop .shop false p 40 70
  let (_, hpRest) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .restSite .restSite false p 40 70
  let (_, hpCap) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .shop .shop false p 65 70
  hpShop == 55 && hpRest == 40 && hpCap == 70

private def testPlanisphere : Bool :=
  let p := (mkBaseNav [{ modelId := ModelId.mkRelic "PLANISPHERE", rarity := .uncommon }]).runState.players[0]!
  let (_, hpUnk) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .monster .unknown false p 40 70
  let (_, hpKnown) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .monster .monster false p 40 70
  let (_, hpCap) := afterRunRoomEnteredWithHp vanillaRunRelicRegistry .event .unknown false p 68 70
  hpUnk == 45 && hpKnown == 40 && hpCap == 70

private def testRegalPillow : Bool :=
  let nav := mkBaseNav [{ modelId := ModelId.mkRelic "REGAL_PILLOW", rarity := .common }]
  let s0 : Expedition :=
    { nav := { nav with visited := [⟨3, 0⟩, ⟨3, 2⟩], currentCoord := ⟨3, 2⟩, runState.currentRoom := .restSite }
    , currentHp := 20, maxHp := 80, actCount := 3, phase := .room }
  match s0.step vanillaEffectEnv .restHeal with
  | .ok s1 => s1.usedRestSite && s1.currentHp == 59 &&
      restSiteHealWithRelics vanillaRunRelicRegistry (s0.nav.runState.players[0]!) 70 80 == 80
  | .error _ => false

private def testMembershipCard : Bool :=
  let mem : RelicInstance := { modelId := ModelId.mkRelic "MEMBERSHIP_CARD", rarity := .shop }
  let nav := mkBaseNav [mem] 500 [mkCard! "STRIKE_IRONCLAD" 1 1]
  let s0 : Expedition :=
    { nav := { nav with visited := [⟨3, 0⟩, ⟨3, 1⟩], currentCoord := ⟨3, 1⟩, grabBag := wave1BShopBag, runState.currentRoom := .shop }
    , currentHp := 70, maxHp := 70, actCount := 3, phase := .room, personalRelicBag := some wave1BShopBag }
  match s0.step vanillaEffectEnv (.stockNativeMerchant shopMerchantPools) with
  | .error _ => false
  | .ok stocked =>
      match stocked.merchantStock.bind (·.native) with
      | none => false
      | some nat =>
          match nat.cards[0]?, nat.potions[0]?, nat.relics[0]? with
          | some (some cardQ), some (some potQ), some (some relQ) =>
              let p0 := stocked.nav.runState.players[0]!
              let cardPrice := effectiveMerchantPrice vanillaRunRelicRegistry p0 cardQ.price
              let potPrice := effectiveMerchantPrice vanillaRunRelicRegistry p0 potQ.price
              let relPrice := effectiveMerchantPrice vanillaRunRelicRegistry p0 relQ.price
              let remPrice := effectiveMerchantPrice vanillaRunRelicRegistry p0 (merchantRemovalPrice (.standard 0) 0)
              let boughtOk := match stocked.step vanillaEffectEnv (.buyMerchantCard 0) >>=
                  fun s1 => s1.step vanillaEffectEnv (.buyMerchantPotion 0) >>=
                  fun s2 => s2.step vanillaEffectEnv (.buyMerchantRelic 0) >>=
                  fun s3 => s3.step vanillaEffectEnv (.removeMerchantCard 1) with
                | .ok s4 => s4.nav.runState.gold == 500 - cardPrice - potPrice - relPrice - remPrice
                | .error _ => false
              cardPrice == cardQ.price / 2 && potPrice == potQ.price / 2 &&
                relPrice == relQ.price / 2 && remPrice == 37 && boughtOk
          | _, _, _ => false

private def testTheCourier : Bool :=
  let mem : RelicInstance := { modelId := ModelId.mkRelic "MEMBERSHIP_CARD", rarity := .shop }
  let cour : RelicInstance := { modelId := ModelId.mkRelic "THE_COURIER", rarity := .rare }
  let nav0 := mkBaseNav [mem, cour] 1000 [mkCard! "STRIKE_IRONCLAD" 1 1]
  let pStacked := nav0.runState.players[0]!
  let stackedOk := effectiveMerchantPrice vanillaRunRelicRegistry pStacked 100 == 40 &&
    effectiveMerchantPrice vanillaRunRelicRegistry pStacked 275 == 110
  let nav1 := mkBaseNav [cour] 1000 [mkCard! "STRIKE_IRONCLAD" 1 1]
  let s0 : Expedition :=
    { nav := { nav1 with visited := [⟨3, 0⟩, ⟨3, 1⟩], currentCoord := ⟨3, 1⟩, grabBag := wave1BShopBag, runState.currentRoom := .shop }
    , currentHp := 70, maxHp := 70, actCount := 3, phase := .room, personalRelicBag := some wave1BShopBag }
  match s0.step vanillaEffectEnv (.stockNativeMerchant shopMerchantPools) with
  | .error _ => false
  | .ok stocked =>
      match (stocked.nav.rngsFor 1).shops with
      | none => false
      | some rngAfterStock =>
          match stocked.step vanillaEffectEnv (.buyMerchantCard 0) >>=
              fun s1 => s1.step vanillaEffectEnv (.buyMerchantPotion 0) >>=
              fun s2 => s2.step vanillaEffectEnv (.buyMerchantRelic 0) >>=
              fun s3 => s3.step vanillaEffectEnv (.removeMerchantCard 1) with
          | .error _ => false
          | .ok s4 =>
              match s4.merchantStock, s4.merchantStock.bind (·.native), (s4.nav.rngsFor 1).shops with
              | some st, some nat, some rngEnd =>
                  let slot0Card := nat.cards[0]?.join.isSome
                  let slot0Pot := nat.potions[0]?.join.isSome
                  let slot0Rel := nat.relics[0]?.join.isSome
                  stackedOk && slot0Card && slot0Pot && slot0Rel &&
                    st.removalUsed && rngEnd.counter > rngAfterStock.counter
              | _, _, _ => false

private def countCardRewards (rs : List ExpeditionReward) : Nat :=
  rs.countP fun | .independent (.rolledCards _) _ => true | _ => false

private def winBludgeonRoom (relic : RelicInstance) (encId : String) (pt : MapCoord)
    (room : RoomType) : Except String (List ExpeditionReward) := do
  let deck := [mkCard! "BLUDGEON" 1 1, mkCard! "STRIKE_IRONCLAD" 1 2]
  let nav := mkBaseNav [relic] 100 deck
  let enc : ExpeditionEncounter :=
    { id := ⟨"ENCOUNTER", encId⟩, enemies := [mkEnemy 200 10 10] }
  let s0 : Expedition :=
    { nav := { nav with visited := [⟨3, 0⟩] }, currentHp := 70, maxHp := 70, actCount := 3
    , phase := .map, standardRewardPools := some standardRewardPools
    , personalRelicBag := some nav.grabBag }
  let s1 ← s0.step vanillaEffectEnv (.enterPoint pt room)
  let s2 ← s1.step vanillaEffectEnv (.startEncounter enc)
  let some pcs := (s2.combat.bind (·.findPlayer 1)).bind (·.combatState) | throw "missing combat state"
  let some bludgeon := pcs.piles.hand.find? (·.modelId == ModelId.mkCard "BLUDGEON") | throw "missing BLUDGEON"
  let s3 ← s2.step vanillaEffectEnv (.combatInput (.playCard bludgeon.instanceId (some 200)))
  pure s3.rewards

private def testPrayerWheel : Bool :=
  let wheel : RelicInstance := { modelId := ModelId.mkRelic "PRAYER_WHEEL", rarity := .rare }
  match winBludgeonRoom wheel "EX_WHEEL" ⟨3, 3⟩ .monster,
        winBludgeonRoom wheel "EX_WHEEL" ⟨3, 5⟩ .boss with
  | .ok rwMon, .ok rwBoss =>
      countCardRewards rwMon == 2 && countCardRewards rwBoss == 1
  | _, _ => false

private def testWhiteStar : Bool :=
  let star : RelicInstance := { modelId := ModelId.mkRelic "WHITE_STAR", rarity := .rare }
  match winBludgeonRoom star "EX_STAR" ⟨3, 4⟩ .elite,
        winBludgeonRoom star "EX_STAR" ⟨3, 3⟩ .monster with
  | .ok rwElite, .ok rwMon =>
      let goldOk := rwElite.any fun
        | .independent (.gold g) _ => 35 ≤ g && g < 46
        | _ => false
      let relicOk := rwElite.any fun
        | .independent (.relic _) _ => true
        | _ => false
      let cardOffers := rwElite.filterMap fun
        | .independent (.rolledCards cs) _ => some cs
        | _ => none
      let secondAllRare := match cardOffers[1]? with
        | some xs => !xs.isEmpty && xs.all (·.candidate.rarity == .rare)
        | none => false
      goldOk && relicOk && cardOffers.length == 2 && secondAllRare && countCardRewards rwMon == 1
  | _, _ => false

private def testVenerableTeaSet : Bool :=
  let tea : RelicInstance := { modelId := ModelId.mkRelic "VENERABLE_TEA_SET", rarity := .common }
  let p0 := (mkBaseNav [tea]).runState.players[0]!
  let pArmed := afterRunRoomEntered vanillaRunRelicRegistry .restSite p0
  let pCombat : Player :=
    { pArmed with
      combatState := some { energy := 0, baseMaxEnergy := 3, turnNumber := 1, phase := .play } }
  let cs0 := mkState [pCombat] [mkAlly 101] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let e1 := playerEnergy cs1 1
      let disarmed := (cs1.findPlayer 1).any fun p =>
        p.relics.all fun r => !r.internalData.getBoolD InternalKey.venerableTeaSetArmed false
      let cs1Next := cs1.updatePlayer 1 fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2, energy := 0 } }
      match setupPlayerTurn cs1Next (vanillaBehaviorRegistry cs1Next) 1 0 with
      | .ok cs2 => e1 == 5 && disarmed && playerEnergy cs2 1 == 3
      | .error _ => false

private def testBeltBuckle : Bool :=
  let buckle : RelicInstance := { modelId := ModelId.mkRelic "BELT_BUCKLE", rarity := .shop }
  let nav := mkBaseNav [buckle] 100 [mkCard! "DEFEND_IRONCLAD" 1 1]
  let s0 : Expedition :=
    { nav := { nav with visited := [⟨3, 0⟩, ⟨3, 3⟩], currentCoord := ⟨3, 3⟩, runState.currentRoom := .monster }
    , currentHp := 70, maxHp := 70, actCount := 3, phase := .room }
  let enc : ExpeditionEncounter :=
    { id := ⟨"ENCOUNTER", "EX_BUCKLE"⟩, enemies := [mkEnemy 200 80 80] }
  match s0.step vanillaEffectEnv (.startEncounter enc) with
  | .error _ => false
  | .ok s1 =>
      match s1.combat with
      | none => false
      | some cs1 =>
          let dex1 := (findCreature cs1 101).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
          let csProc := executeHookEffects cs1 (vanillaEffectEnv.behaviorReg cs1)
            [.procurePotion 1 (ModelId.mkPotion "FIRE_POTION")]
          let dex2 := (findCreature csProc 101).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
          let sWithPot := { s1 with battle := s1.battle.map fun (d : Sts2Model.Combat.Driver) => { d with combat := csProc } }
          let (csUsed, usedOk, _, _, _, _) := execUsePotionHeadless vanillaEffectEnv csProc 1 0 (some 200)
          let dexUse := (findCreature csUsed 101).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
          match sWithPot.step vanillaEffectEnv (.combatInput (.discardPotion 0)) with
          | .error _ => false
          | .ok sAfterDiscard =>
              let dexDiscard := sAfterDiscard.combat.elim 0 fun cs =>
                (findCreature cs 101).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
              dex1 == 2 && dex2 == 0 && usedOk && dexUse == 2 && dexDiscard == 2

private def testGorget : Bool :=
  let gorget : RelicInstance := { modelId := ModelId.mkRelic "GORGET", rarity := .common }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [gorget]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let cs1 := runCombatOpeningHooks cs0 { players := cs0.players } vanillaEffectEnv.behaviorReg
  (findCreature cs1 101).getPowerAmount (ModelId.mkPower "PLATING_POWER") == 4

private def testSlingOfCourage : Bool :=
  let sling : RelicInstance := { modelId := ModelId.mkRelic "SLING_OF_COURAGE", rarity := .shop }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [sling]
  let csElite := runCombatOpeningHooks (mkState [p1] [mkAlly 101] [mkEnemy 200] 42 .elite)
    { players := [p1], currentRoom := .elite } vanillaEffectEnv.behaviorReg
  let csMon := runCombatOpeningHooks (mkState [p1] [mkAlly 101] [mkEnemy 200] 42 .monster)
    { players := [p1], currentRoom := .monster } vanillaEffectEnv.behaviorReg
  (findCreature csElite 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 2 &&
    (findCreature csMon 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 0

private def testStoneCracker : Bool :=
  let cracker : RelicInstance := { modelId := ModelId.mkRelic "STONE_CRACKER", rarity := .uncommon }
  let draw := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "DEFEND_IRONCLAD" 1 11, mkCard! "BASH" 1 12]
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] draw [cracker]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let cs1 := runCombatOpeningHooks cs0 { players := cs0.players } vanillaEffectEnv.behaviorReg
  let draw1 := (playerPiles cs1 1).draw
  draw1.countP (·.upgradeLevel > 0) == 2

private def testGhostSeed : Bool :=
  let seedRelic : RelicInstance := { modelId := ModelId.mkRelic "GHOST_SEED", rarity := .shop }
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "DEFEND_IRONCLAD" 1 11, mkCard! "BASH" 1 12]
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 hand [] [seedRelic]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let cs1 := runCombatOpeningHooks cs0 { players := cs0.players } vanillaEffectEnv.behaviorReg
  let genStrike := mkCard! "STRIKE_IRONCLAD" 1 55
  let cs2 := finishGeneratedCard vanillaEffectEnv.behaviorReg cs1 genStrike (some 1) .hand .bottom
  let hand2 := (playerPiles cs2 1).hand
  let hasEth := fun id => hand2.any fun c => c.instanceId == id && c.hasKeyword .ethereal
  let bashNoEth := hand2.any fun c => c.instanceId == 12 && !c.hasKeyword .ethereal
  hasEth 10 && hasEth 11 && bashNoEth && hasEth 55

private def testPantograph : Bool :=
  let panto : RelicInstance := { modelId := ModelId.mkRelic "PANTOGRAPH", rarity := .uncommon }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [panto]
  let csBoss := runCombatOpeningHooks (mkState [p1] [mkAlly 101 1 "IRONCLAD" 30 70] [mkEnemy 200] 42 .boss)
    { players := [p1], currentRoom := .boss } vanillaEffectEnv.behaviorReg
  let csMon := runCombatOpeningHooks (mkState [p1] [mkAlly 101 1 "IRONCLAD" 30 70] [mkEnemy 200] 42 .monster)
    { players := [p1], currentRoom := .monster } vanillaEffectEnv.behaviorReg
  let csDead := runCombatOpeningHooks (mkState [p1] [mkAlly 101 1 "IRONCLAD" 0 70] [mkEnemy 200] 42 .boss)
    { players := [p1], currentRoom := .boss } vanillaEffectEnv.behaviorReg
  (findCreature csBoss 101).currentHp == 55 &&
    (findCreature csMon 101).currentHp == 30 &&
    (findCreature csDead 101).currentHp == 0

private def testStoneCalendar : Bool :=
  let cal : RelicInstance := { modelId := ModelId.mkRelic "STONE_CALENDAR", rarity := .rare }
  let mkTurnCs := fun t hp =>
    let p1 := mkPlayer 1 101 "IRONCLAD" 3 t [] [] [cal]
    mkState [p1] [mkAlly 101] [mkEnemy 200 hp 80]
  let s6 := mkTurnCs 6 80
  let s7 := mkTurnCs 7 80
  let s8 := mkTurnCs 8 80
  match runSideTurnEndLifecycle s6 (vanillaBehaviorRegistry s6) .player,
        runSideTurnEndLifecycle s7 (vanillaBehaviorRegistry s7) .player,
        runSideTurnEndLifecycle s8 (vanillaBehaviorRegistry s8) .player with
  | .ok (cs6, _), .ok (cs7, _), .ok (cs8, _) =>
      (findCreature cs6 200).currentHp == 80 &&
        (findCreature cs7 200).currentHp == 28 &&
        (findCreature cs8 200).currentHp == 80
  | _, _, _ => false

private def testGamblingChip : Bool :=
  let chip : RelicInstance := { modelId := ModelId.mkRelic "GAMBLING_CHIP", rarity := .rare }
  let draw := (List.range 8).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (i + 10)
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] draw [chip]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let rs0 : RunState := { players := [p1], currentRoom := .monster, rngSet := RunRngSet.fromNativeSeed 42 }
  match beginCombatResumable vanillaEffectEnv cs0 rs0 with
  | .error _ => false
  | .ok rPend =>
      match rPend.pending with
      | none => false
      | some pend =>
          let hand0 := (playerPiles rPend.combat 1).hand
          let dropIds := (hand0.take 2).map (·.instanceId)
          match resumeCardPlay vanillaEffectEnv rPend.combat pend 0
              [(pend.chooser, pend.choiceId, .cards dropIds)] rPend.sync with
          | .error _ => false
          | .ok rDone =>
              let hand1 := (playerPiles rDone.combat 1).hand
              let pEmpty := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [chip]
              let csEmpty := mkState [pEmpty] [mkAlly 101] [mkEnemy 200]
              let emptyOk := match beginCombatResumable vanillaEffectEnv csEmpty { players := [pEmpty] } with
                | .ok rE => rE.pending.isNone
                | .error _ => false
              let csT2 := mkState [mkPlayer 1 101 "IRONCLAD" 3 2 [] draw [chip]] [mkAlly 101] [mkEnemy 200]
              let t2Ok := match setupPlayerTurnResumable vanillaEffectEnv csT2 1 with
                | .ok r2 => r2.pending.isNone
                | .error _ => false
              pend.candidates == hand0.map (·.instanceId) && pend.minimum == 0 && pend.maximum == hand0.length &&
                rDone.error.isNone && rDone.pending.isNone && hand1.length == 5 &&
                dropIds.all (fun id => !hand1.any (·.instanceId == id)) && emptyOk && t2Ok

private def testToolboxAndGamblingChip : Bool :=
  let box : RelicInstance := { modelId := ModelId.mkRelic "TOOLBOX", rarity := .shop }
  let chip : RelicInstance := { modelId := ModelId.mkRelic "GAMBLING_CHIP", rarity := .rare }
  let draw := (List.range 8).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (i + 10)
  let pSolo := mkPlayer 1 101 "IRONCLAD" 3 1 [] draw [box]
  let soloOk := match beginCombatResumable vanillaEffectEnv (mkState [pSolo] [mkAlly 101] [mkEnemy 200])
      { players := [pSolo], rngSet := RunRngSet.fromNativeSeed 42 } with
    | .ok rPend =>
        match rPend.pending with
        | some pend =>
            match pend.action with
            | .chooseOfferedCard offered false _ =>
                match resumeCardPlay vanillaEffectEnv rPend.combat pend 0
                    [(pend.chooser, pend.choiceId, .index 1)] rPend.sync with
                | .ok rPicked =>
                    let chosenId := offered[1]!.instanceId
                    let hand := (playerPiles rPicked.combat 1).hand
                    offered.length == 3 &&
                      offered.all (fun c => isVisualColorlessCard c.modelId.entry) &&
                      (offered.map (·.modelId)).eraseDups.length == 3 &&
                      rPicked.error.isNone && rPicked.pending.isNone &&
                      hand.length == 6 && hand.any (·.instanceId == chosenId)
                | .error _ => false
            | _ => false
        | none => false
    | .error _ => false
  let pCombo := mkPlayer 1 101 "IRONCLAD" 3 1 [] draw [box, chip]
  let comboOk := match beginCombatResumable vanillaEffectEnv (mkState [pCombo] [mkAlly 101] [mkEnemy 200])
      { players := [pCombo], rngSet := RunRngSet.fromNativeSeed 42 } with
    | .ok rBox =>
        match rBox.pending with
        | some pendBox =>
            match pendBox.action with
            | .chooseOfferedCard offered false _ =>
                let pickedId := offered[0]!.instanceId
                match resumeCardPlay vanillaEffectEnv rBox.combat pendBox 0
                    [(pendBox.chooser, pendBox.choiceId, .index 0)] rBox.sync with
                | .ok rChip =>
                    match rChip.pending with
                    | some pendChip =>
                        match resumeCardPlay vanillaEffectEnv rChip.combat pendChip 0
                            [(pendChip.chooser, pendChip.choiceId, .cards [pickedId])] rChip.sync with
                        | .ok rDone =>
                            let handFinal := (playerPiles rDone.combat 1).hand
                            pendChip.candidates.contains pickedId && pendChip.maximum == 6 &&
                              (playerPiles rChip.combat 1).hand.any (·.instanceId == pickedId) &&
                              rDone.error.isNone && rDone.pending.isNone &&
                              handFinal.length == 6 && !handFinal.any (·.instanceId == pickedId)
                        | .error _ => false
                    | none => false
                | .error _ => false
            | _ => false
        | none => false
    | .error _ => false
  soloOk && comboOk

def allWave1BTests : List (String × Bool) :=
  [ ("shared_relic_mango", testMango)
  , ("shared_relic_pear", testPear)
  , ("shared_relic_strawberry", testStrawberry)
  , ("shared_relic_lees_waffle", testLeesWaffle)
  , ("shared_relic_looming_fruit", testLoomingFruit)
  , ("shared_relic_old_coin", testOldCoin)
  , ("shared_relic_potion_belt", testPotionBelt)
  , ("shared_relic_eternal_feather", testEternalFeather)
  , ("shared_relic_meal_ticket", testMealTicket)
  , ("shared_relic_planisphere", testPlanisphere)
  , ("shared_relic_regal_pillow", testRegalPillow)
  , ("shared_relic_membership_card", testMembershipCard)
  , ("shared_relic_the_courier", testTheCourier)
  , ("shared_relic_prayer_wheel", testPrayerWheel)
  , ("shared_relic_white_star", testWhiteStar)
  , ("shared_relic_venerable_tea_set", testVenerableTeaSet)
  , ("shared_relic_belt_buckle", testBeltBuckle)
  , ("shared_relic_gorget", testGorget)
  , ("shared_relic_sling_of_courage", testSlingOfCourage)
  , ("shared_relic_stone_cracker", testStoneCracker)
  , ("shared_relic_ghost_seed", testGhostSeed)
  , ("shared_relic_pantograph", testPantograph)
  , ("shared_relic_stone_calendar", testStoneCalendar)
  , ("shared_relic_gambling_chip", testGamblingChip)
  , ("shared_relic_toolbox_and_gambling_chip", testToolboxAndGamblingChip)
  ]

end Sts2Tests.SharedRelicWave1BTests
