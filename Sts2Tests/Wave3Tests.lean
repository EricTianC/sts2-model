/-
  Executable scenario & regression suite covering Wave 3 shared primitives,
  15 combat cards, 11 card-backed powers + 3 auto-phase powers:
  - Power-backed & Turn-Lifecycle (9): `CRIMSON_MANTLE`, `INFERNO`, `THE_BOMB`,
    `TORIC_TOUGHNESS`, `MONOLOGUE`, `VOID_FORM`, `ENNUI`, `MYTHIC_FORM`, `SHOW_OFF`
  - Auto-PrePlay / Auto-PostPlay Cards & Powers (6): `BOMBARDMENT`, `HOWL_FROM_BEYOND`,
    `I_AM_INVINCIBLE`, `MAYHEM_POWER`, `STAMPEDE_POWER`, `SIMPLETON_POWER`
  - Multiplayer-Pass & Ally Coordination (3): `ONE_FOR_ALL`, `IMITATION_LEARNING`, `THE_BALL`
  - Strict `688/717` coverage (`29` unmodeled = `19` Wave 4 + `10` strict unmodeled).
-/
import Sts2Model
import Sts2Model.Run.Expedition
import Sts2Tests.Wave1Tests

namespace Sts2Tests.Wave3Tests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Run

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId)
    (upgraded : Bool := false) : CardInstance :=
  let base := (instantiateCard entry pid id).getD default
  if upgraded then (vanillaUpgradeCard base).toOption.getD base else base

private def mkPow (instId : PowerInstanceId) (ownerId : CreatureId) (entry : String) (amt : Int)
    (ptype : PowerType := .buff) (stype : PowerStackType := .counter)
    (itype : PowerInstanceType := .none) (applier : Option CreatureId := none)
    (allowNeg : Bool := false) : PowerInstance :=
  { instanceId := instId
  , modelId := ModelId.mkPower entry
  , ownerId := ownerId
  , applierId := applier
  , powerType := ptype
  , stackType := stype
  , instanceType := itype
  , allowNegative := allowNeg
  , amount := amt }

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (energy : Nat := 6)
    (stars : Nat := 0) (hand : List CardInstance := [])
    (draw : List CardInstance := []) (discard : List CardInstance := [])
    (exhaust : List CardInstance := []) (deck : List CardInstance := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter "IRONCLAD"
  , baseMaxEnergy := energy
  , deck := deck
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , stars := stars
      , turnNumber := 1
      , phase := .play
      , piles := { hand, draw, discard, exhaust }
      , orbQueue := { capacity := 3 } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1)
    (hp : Nat := 70) (blk : Nat := 0) (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkCharacter "IRONCLAD"
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := max hp 70
  , block := blk
  , powers := powers }

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkMonster "BIG_DUMMY"
  , side := .enemy
  , currentHp := hp
  , maxHp := max hp 80
  , block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }
  , powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (seed : UInt64 := 4242) (withCardSelRng : Bool := true) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatCardSelectionRng := if withCardSelRng then some (Rng.ofSeed (seed + 2)) else none
  , combatOrbsRng := some (Rng.ofSeed (seed + 3))
  , nextInstanceId := 500 }

private def findCreature (cs : CombatState) (id : CreatureId) : Creature :=
  (cs.findCreature id).getD default

private def playerState (cs : CombatState) (pid : PlayerId := 1) : PlayerCombatState :=
  ((cs.findPlayer pid).bind (·.combatState)).getD default

private def playerPiles (cs : CombatState) (pid : PlayerId := 1) : PlayerPiles :=
  (playerState cs pid).piles

private def checkStrictCoverage688 : Bool :=
  let wave3Ids :=
    [ "CRIMSON_MANTLE", "INFERNO", "HOWL_FROM_BEYOND"
    , "IMITATION_LEARNING", "ONE_FOR_ALL"
    , "BOMBARDMENT", "I_AM_INVINCIBLE", "MONOLOGUE", "VOID_FORM"
    , "ENNUI", "MYTHIC_FORM", "SHOW_OFF"
    , "THE_BALL", "THE_BOMB", "TORIC_TOUGHNESS" ]
  let modeled := (allCardDefs.filter (·.onPlay.isSome)).length ≥ 688
  let unmodeled := (allCardDefs.filter (·.onPlay.isNone)).length ≤ 29
  let silentFull := silentCards.length == 91 && silentCards.all (·.onPlay.isSome)
  let necroFull := necrobinderCards.length == 91 && necrobinderCards.all (·.onPlay.isSome)
  let waveOk := wave3Ids.length == 15 && wave3Ids.all fun id =>
    (lookupCardDef id).any (·.onPlay.isSome)
  let strictOk := Sts2Tests.Wave1Tests.checkQuestAndKnowledgeCards
  modeled && unmodeled && silentFull && necroFull && waveOk && strictOk

private def checkPowerBackedIroncladColorlessSpecial : Bool :=
  -- 1. CRIMSON_MANTLE (+stacking): turn-start self-damage increments 1 -> 2, then gains 7 + 10 = 17 block
  let cm1 := mkCard! "CRIMSON_MANTLE" 1 10
  let cm2 := mkCard! "CRIMSON_MANTLE" 1 11 true
  let csCm := mkState [mkPlayer 1 101 6 0 [cm1, cm2] [mkCard! "DEFEND_IRONCLAD" 1 12]] [mkAlly 101 1] [mkEnemy 200 80]
  let rCm1 := execPlayCardHeadless vanillaEffectEnv csCm 1 10 none
  let rCm2 := execPlayCardHeadless vanillaEffectEnv rCm1.combat 1 11 none
  let cmTurn2 := execEnemyTurnHeadless vanillaEffectEnv rCm2.combat
  let cmOk := rCm1.accepted && rCm2.accepted &&
    match cmTurn2 with
    | .error _ => false
    | .ok (cs2, _, _, _, _) =>
        let p := findCreature cs2 101
        p.currentHp == 68 && p.block == 17 &&
          p.getPowerAmount (ModelId.mkPower "CRIMSON_MANTLE_POWER") == 17
  -- 2. INFERNO (+stacking): own-turn self-damage triggers unpowered AoE (6 + 9 = 15), enemy-turn hit does not
  let inf1 := mkCard! "INFERNO" 1 10
  let inf2 := mkCard! "INFERNO" 1 11 true
  let barPow := mkPow 99 200 "BARRICADE_POWER" 1 .buff .single
  let csInf := mkState [mkPlayer 1 101 6 0 [inf1, inf2]] [mkAlly 101 1] [mkEnemy 200 80 5 [barPow]]
  let rInf1 := execPlayCardHeadless vanillaEffectEnv csInf 1 10 none
  let rInf2 := execPlayCardHeadless vanillaEffectEnv rInf1.combat 1 11 none
  let enemyTurnHit := (damageSingleTarget { rInf2.combat with currentSide := .enemy }
    (vanillaBehaviorRegistry rInf2.combat) 101 (Dec.ofNat 4) DamageProps.monsterMove (some 200) none).1
  let infTurn2 := execEnemyTurnHeadless vanillaEffectEnv rInf2.combat
  let infOk := rInf1.accepted && rInf2.accepted &&
    (findCreature enemyTurnHit 200).currentHp == 80 &&
    match infTurn2 with
    | .error _ => false
    | .ok (cs2, _, _, _, _) =>
        (findCreature cs2 101).currentHp == 68 &&
        (findCreature cs2 200).block == 0 && (findCreature cs2 200).currentHp == 70 -- 5 blk absorbs 5 of 15
  -- 3. THE_BOMB & THE_BOMB+ (instanced): tick independently for 3 turns, explode for 40 + 50 on turn 3 end
  let b1 := mkCard! "THE_BOMB" 1 10
  let b2 := mkCard! "THE_BOMB" 1 11 true
  let barPow := mkPow 99 200 "BARRICADE_POWER" 1 .buff .single
  let csBomb := mkState [mkPlayer 1 101 6 0 [b1, b2]] [mkAlly 101 1] [mkEnemy 200 120 10 [barPow]]
  let rB1 := execPlayCardHeadless vanillaEffectEnv csBomb 1 10 none
  let rB2 := execPlayCardHeadless vanillaEffectEnv rB1.combat 1 11 none
  let bombOk := rB1.accepted && rB2.accepted &&
    match execEnemyTurnHeadless vanillaEffectEnv rB2.combat with
    | .error _ => false
    | .ok (afterT1, _, _, _, _) =>
        (findCreature afterT1 200).currentHp == 120 &&
        match execEnemyTurnHeadless vanillaEffectEnv afterT1 with
        | .error _ => false
        | .ok (afterT2, _, _, _, _) =>
            (findCreature afterT2 200).currentHp == 120 &&
            match execEnemyTurnHeadless vanillaEffectEnv afterT2 with
            | .error _ => false
            | .ok (afterT3, _, _, _, _) =>
                let enemy := findCreature afterT3 200
                let me := findCreature afterT3 101
                enemy.block == 0 && enemy.currentHp == 40 && -- 120 - (40-10 + 50) = 40
                  !me.hasPower (ModelId.mkPower "THE_BOMB_POWER")
  -- 4. TORIC_TOUGHNESS+ (instanced + Dexterity): captures modified block (7 + 3 = 10) for 2 turn clears
  let tt := mkCard! "TORIC_TOUGHNESS" 1 10 true
  let dex := mkPow 1 101 "DEXTERITY_POWER" 3 .buff .counter .none none true
  let csTt := mkState [mkPlayer 1 101 6 0 [tt]] [mkAlly 101 1 70 0 [dex]] [mkEnemy 200 80]
  let rTt := execPlayCardHeadless vanillaEffectEnv csTt 1 10 none
  let ttOk := rTt.accepted && (findCreature rTt.combat 101).block == 10 &&
    match execEnemyTurnHeadless vanillaEffectEnv rTt.combat with
    | .error _ => false
    | .ok (t2, _, _, _, _) =>
        let a2 := findCreature t2 101
        a2.block == 10 && a2.getPowerAmount (ModelId.mkPower "TORIC_TOUGHNESS_POWER") == 1 &&
        match execEnemyTurnHeadless vanillaEffectEnv t2 with
        | .error _ => false
        | .ok (t3, _, _, _, _) =>
            let a3 := findCreature t3 101
            a3.block == 10 && !a3.hasPower (ModelId.mkPower "TORIC_TOUGHNESS_POWER")
  cmOk && infOk && bombOk && ttOk

private def checkRegentAndFoolPowers : Bool :=
  -- 1. MONOLOGUE & MONOLOGUE+: Retain on upgrade; +1 Str per card played AFTER it; expires at turn end
  let mono := mkCard! "MONOLOGUE" 1 10
  let monoUp := mkCard! "MONOLOGUE" 1 11 true
  let def1 := mkCard! "DEFEND_REGENT" 1 12
  let strk1 := mkCard! "STRIKE_REGENT" 1 13
  let csMono := mkState [mkPlayer 1 101 6 0 [mono, monoUp, def1, strk1]] [mkAlly 101 1] [mkEnemy 200 80]
  let rM1 := execPlayCardHeadless vanillaEffectEnv csMono 1 10 none
  let rM2 := execPlayCardHeadless vanillaEffectEnv rM1.combat 1 11 none
  let rM3 := execPlayCardHeadless vanillaEffectEnv rM2.combat 1 12 none
  let rM4 := execPlayCardHeadless vanillaEffectEnv rM3.combat 1 13 (some 200)
  let monoTurn := execEnemyTurnHeadless vanillaEffectEnv rM4.combat
  -- Check Artifact blocks the negative Strength removal at turn end
  let artPow := mkPow 1 101 "ARTIFACT_POWER" 1
  let csMonoArt := mkState [mkPlayer 1 101 6 0 [mono, def1]] [mkAlly 101 1 70 0 [artPow]] [mkEnemy 200 80]
  let rMA1 := execPlayCardHeadless vanillaEffectEnv csMonoArt 1 10 none
  let rMA2 := execPlayCardHeadless vanillaEffectEnv rMA1.combat 1 12 none
  let monoArtTurn := execEnemyTurnHeadless vanillaEffectEnv rMA2.combat
  let monoOk := monoUp.hasKeyword .retain && rM1.accepted && rM2.accepted && rM3.accepted && rM4.accepted &&
    (findCreature rM1.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 0 &&
    (findCreature rM2.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 1 &&
    (findCreature rM4.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 5 &&
    (match monoTurn with
      | .ok (csAfter, _, _, _, _) =>
          !(findCreature csAfter 101).hasPower (ModelId.mkPower "MONOLOGUE_POWER") &&
          (findCreature csAfter 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 0
      | .error _ => false) &&
    (match monoArtTurn with
      | .ok (csArt, _, _, _, _) =>
          (findCreature csArt 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 1 &&
          !(findCreature csArt 101).hasPower (ModelId.mkPower "ARTIFACT_POWER")
      | .error _ => false)
  -- 2. VOID_FORM & VOID_FORM+: removes Ethereal when upgraded; ends turn (no back-out); next turn 2 cards cost 0 energy & stars
  let vf := mkCard! "VOID_FORM" 1 10
  let vfUp := mkCard! "VOID_FORM" 1 11 true
  let d1 := mkCard! "DEFEND_REGENT" 1 12
  let ms := mkCard! "METEOR_SHOWER" 1 13 -- 0 energy, 2 stars
  let na := mkCard! "NEUTRON_AEGIS" 1 14 -- 1 energy, 5 stars
  let st := mkCard! "STRIKE_REGENT" 1 15 -- 1 energy
  let csVf := mkState [mkPlayer 1 101 4 0 [vf, d1] [ms, na, st]] [mkAlly 101 1] [mkEnemy 200 120]
  let rVf := execPlayCardHeadless vanillaEffectEnv csVf 1 10 none
  let undoBlocked := !(tryUndoReadyToEndTurn rVf.combat 1).2
  let sameTurnFullCost := effectiveEnergyCost rVf.combat (vanillaBehaviorRegistry rVf.combat) d1 == 1
  let vfNextTurn := execEnemyTurnHeadless vanillaEffectEnv rVf.combat
  let vfOk := vf.hasKeyword .ethereal && !vfUp.hasKeyword .ethereal &&
    rVf.accepted && undoBlocked && sameTurnFullCost &&
    rVf.combat.turnReady.any (fun r => r.playerId == 1 && r.readyToEnd && !r.canBackOut) &&
    match vfNextTurn with
    | .error _ => false
    | .ok (t2, _, _, _, _) =>
        let rFree1 := execPlayCardHeadless vanillaEffectEnv t2 1 13 none -- 0 energy, 0 stars spent
        let rFree2 := execPlayCardHeadless vanillaEffectEnv rFree1.combat 1 14 none -- 0 energy, 0 stars spent
        let rPaid3 := execPlayCardHeadless vanillaEffectEnv rFree2.combat 1 15 (some 200) -- pays 1 energy
        rFree1.accepted && rFree2.accepted && rPaid3.accepted &&
          (playerState rPaid3.combat).energy == 3 &&
          (findCreature rPaid3.combat 101).getPowerAmount (ModelId.mkPower "PLATING_POWER") == 8
  -- 3. ENNUI: +2 draw next turn & generates 1 Sadness before hand draw
  let enn := mkCard! "ENNUI" 1 10
  let draw8 := (List.range 8).map fun i => mkCard! "STRIKE_FOOL" 1 (20 + i)
  let csEnn := mkState [mkPlayer 1 101 6 0 [enn] draw8] [mkAlly 101 1] [mkEnemy 200 80]
  let rEnn := execPlayCardHeadless vanillaEffectEnv csEnn 1 10 none
  let ennOk := rEnn.accepted &&
    match execEnemyTurnHeadless vanillaEffectEnv rEnn.combat with
    | .error _ => false
    | .ok (t2, _, _, _, _) =>
        let hand := (playerPiles t2).hand
        hand.length == 8 && (hand.countP (·.modelId == ModelId.mkCard "SADNESS") == 1) &&
          (playerPiles t2).draw.length == 1
  -- 4. MYTHIC_FORM+: removes Ethereal, generates 1 Tarot card into hand before draw; fails if combatCardSelectionRng missing
  let mf := mkCard! "MYTHIC_FORM" 1 10 true
  let mfBase := mkCard! "MYTHIC_FORM" 1 11
  let csMf := mkState [mkPlayer 1 101 6 0 [mf] draw8] [mkAlly 101 1] [mkEnemy 200 80]
  let rMf := execPlayCardHeadless vanillaEffectEnv csMf 1 10 none
  let csMfNoRng := { rMf.combat with combatCardSelectionRng := none }
  let mfMissingErr := !(execEnemyTurnHeadless vanillaEffectEnv csMfNoRng).isOk
  let mfOk := mfBase.hasKeyword .ethereal && !mf.hasKeyword .ethereal &&
    rMf.accepted && mfMissingErr &&
    match execEnemyTurnHeadless vanillaEffectEnv rMf.combat with
    | .error _ => false
    | .ok (t2, _, _, _, _) =>
        let generated := (playerPiles t2).hand.filter (·.rarity == .token)
        generated.length == 1 && generated.all (·.upgradeLevel == 0)
  -- 5. SHOW_OFF+: 0 cost, 5 Aim + SHOW_OFF_POWER (4); non-arrow kill does not trigger; next arrow kill increments Aim to 5 + 4 = 9; non-killing shot removes power
  let soDeck := mkCard! "SHOW_OFF" 1 50 true
  let soHand := { soDeck with instanceId := 10, deckVersionId := some 50 }
  let nonArrowKill := mkCard! "STRIKE_FOOL" 1 11 -- 6 dmg
  let arrowShot := mkCard! "QUICK_SHOT" 1 12 -- 10 dmg + 5 Aim = 15
  let withArrow (p : Player) : Player :=
    { p with combatState := p.combatState.map fun pcs => { pcs with arrows := [{ status := .retrieved }] } }
  let csSoNonArrow := mkState [withArrow (mkPlayer 1 101 6 0 [soHand, nonArrowKill] [] [] [] [soDeck])]
    [mkAlly 101 1] [mkEnemy 200 5, mkEnemy 201 40]
  let rSoNA1 := execPlayCardHeadless vanillaEffectEnv csSoNonArrow 1 10 none
  let rSoNA2 := execPlayCardHeadless vanillaEffectEnv rSoNA1.combat 1 11 (some 200)
  let nonArrowSkips := rSoNA2.accepted &&
    (findCreature rSoNA2.combat 101).getPowerAmount (ModelId.mkPower "AIM_POWER") == 5 &&
    (findCreature rSoNA2.combat 101).hasPower (ModelId.mkPower "SHOW_OFF_POWER")
  let csSoKill := mkState [withArrow (mkPlayer 1 101 6 0 [soHand, arrowShot] [] [] [] [soDeck])]
    [mkAlly 101 1] [mkEnemy 200 10, mkEnemy 201 40]
  let rSoK1 := execPlayCardHeadless vanillaEffectEnv csSoKill 1 10 none
  let rSoK2 := execPlayCardHeadless vanillaEffectEnv rSoK1.combat 1 12 (some 200)
  let killed := rSoK2.combat
  let exCard := (playerPiles killed).exhaust.find? (·.instanceId == 10)
  let dkCard := (killed.findPlayer 1).bind (·.deck.find? (·.instanceId == 50))
  let movedHand := { (exCard.getD soHand) with instanceId := 10 }
  let csNextPlay := mkState [mkPlayer 1 101 6 0 [movedHand]] [mkAlly 101 1] [mkEnemy 201 40]
  let rSoAgain := execPlayCardHeadless vanillaEffectEnv csNextPlay 1 10 none
  let csSoMiss := mkState [withArrow (mkPlayer 1 101 6 0 [soHand, arrowShot] [] [] [] [soDeck])]
    [mkAlly 101 1] [mkEnemy 200 40]
  let rSoMiss1 := execPlayCardHeadless vanillaEffectEnv csSoMiss 1 10 none
  let rSoMiss2 := execPlayCardHeadless vanillaEffectEnv rSoMiss1.combat 1 12 (some 200)
  let missRemoves := rSoMiss2.accepted &&
    !(findCreature rSoMiss2.combat 101).hasPower (ModelId.mkPower "SHOW_OFF_POWER")
  let showOffOk := nonArrowSkips && rSoK1.accepted && rSoK2.accepted && rSoAgain.accepted &&
    !(findCreature killed 101).hasPower (ModelId.mkPower "SHOW_OFF_POWER") &&
    exCard.any (fun c => c.internalData.getNatD InternalKey.showOffIncreasedAim 0 == 4) &&
    dkCard.any (fun c => c.internalData.getNatD InternalKey.showOffIncreasedAim 0 == 4) &&
    (findCreature rSoAgain.combat 101).getPowerAmount (ModelId.mkPower "AIM_POWER") == 9 &&
    missRemoves
  monoOk && vfOk && ennOk && mfOk && showOffOk

private def simpletonSelection : Bool := Id.run do
  let strike := mkCard! "STRIKE_DEFECT" 1 10
  let defend := mkCard! "DEFEND_DEFECT" 1 11
  let form := mkCard! "DEMON_FORM" 1 12
  let hand := [mkCard! "WHIRLWIND" 1 13, strike, mkCard! "WOUND" 1 14, defend, form]
  let base := mkState [mkPlayer 1 101 6 0 hand]
    [mkAlly 101 1 70 0 [mkPow 1 101 "SIMPLETON_POWER" 1]] [mkEnemy 200 80]
  let some rng := base.combatCardSelectionRng | return false
  let picked := fun (cs : CombatState) (expected : CardInstance) => Id.run do
    let .ok (after, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv cs | return false
    let plays := after.history.toList.filterMap fun
      | .cardPlayStarted _ play _ => some play.cardId
      | _ => none
    return plays == [expected.instanceId] && after.combatCardSelectionRng == some (rng.nextInt 1).2
  let tangled := mkPow 2 101 "TANGLED_POWER" 1 .debuff
  let raised := (applyPower base (vanillaBehaviorRegistry base) tangled 101 Dec.one (some 200)).1
  let curious := mkPow 2 101 "CURIOUS_POWER" 3
  let reduced := (applyPower base (vanillaBehaviorRegistry base) curious 101 (Dec.ofNat 3) (some 101)).1
  -- A lethal first pick leaves a singleton for the same listener to sample.
  -- The ending guard prevents a second play and a second target selection.
  let lethal := fun entry => Id.run do
    let cards := [strike, mkCard! "STRIKE_DEFECT" 1 11]
    let start := mkState [mkPlayer 1 101 0 0 cards]
      [mkAlly 101 1 70 0 [mkPow 1 101 entry 2]] [mkEnemy 200 6]
    let .ok result := execPlayerTurnEndPhaseOne vanillaEffectEnv start | return false
    let played := result.history.filterMap fun
      | .cardPlayStarted _ _ play => some play.cardId
      | _ => none
    return result.outcome == .victory && played == [10 + (rng.nextInt 2).1] &&
      result.combat.combatCardSelectionRng == some ((rng.nextInt 2).2.nextInt 1).2 &&
      result.combat.rng == (start.rng.nextInt 1).2
  -- Without modifiers the two basics tie. Tangled raises Strike to 2; Curious makes Demon Form free.
  return picked base (if (rng.nextInt 2).1 == 0 then strike else defend) &&
    picked raised defend && picked reduced form && lethal "SIMPLETON_POWER" && lethal "STAMPEDE_POWER"

private def checkAutoPhasesAndMultiplayer : Bool :=
  -- 1. BOMBARDMENT (Early) vs MAYHEM_POWER (AutoPrePlay): Bombardment fires before Mayhem
  let bom := mkCard! "BOMBARDMENT" 1 10
  let topStrike := mkCard! "STRIKE_REGENT" 1 11 -- 6 dmg
  let mayPow := mkPow 1 101 "MAYHEM_POWER" 1
  let filler5Pre := (List.range 5).map fun i => mkCard! "DEFEND_REGENT" 1 (30 + i)
  let csPre := mkState [mkPlayer 1 101 6 0 [] (filler5Pre ++ [topStrike]) [] [bom]] [mkAlly 101 1 70 0 [mayPow]] [mkEnemy 200 80]
  let preOk := match execEnemyTurnHeadless vanillaEffectEnv csPre with
    | .error _ => false
    | .ok (t2, _, _, _, _) =>
        let started := t2.history.toList.filterMap fun
          | .cardPlayStarted _ p _ => some p.cardId
          | _ => none
        (findCreature t2 200).currentHp == 56 && -- 80 - 18 - 6 = 56
        (playerPiles t2).exhaust.any (·.instanceId == 10) &&
        started == [10, 11]
  -- 2. HOWL_FROM_BEYOND+ in Exhaust, I_AM_INVINCIBLE top-of-Draw vs non-top, STAMPEDE, SIMPLETON (AutoPostPlay)
  let howl := mkCard! "HOWL_FROM_BEYOND" 1 10 true -- 24 AoE
  let iai := mkCard! "I_AM_INVINCIBLE" 1 11 -- 10 blk
  let def2 := mkCard! "DEFEND_REGENT" 1 12
  let filler5Post := (List.range 5).map fun i => mkCard! "DEFEND_REGENT" 1 (40 + i)
  let csPostHit := mkState [mkPlayer 1 101 6 0 [] (iai :: filler5Post) [] [howl]] [mkAlly 101 1] [mkEnemy 200 80]
  let csPostMiss := mkState [mkPlayer 1 101 6 0 [] (def2 :: iai :: filler5Post) [] [howl]] [mkAlly 101 1] [mkEnemy 200 80]
  let postCardOk :=
    match execEnemyTurnHeadless vanillaEffectEnv csPostHit, execEnemyTurnHeadless vanillaEffectEnv csPostMiss with
    | .ok (sHit, _, _, _, _), .ok (sMiss, _, _, _, _) =>
        (findCreature sHit 200).currentHp == 56 &&
        (playerPiles sHit).discard.any (·.instanceId == 10) &&
        (playerPiles sHit).discard.any (·.instanceId == 11) &&
        !(playerPiles sMiss).discard.any (·.instanceId == 11)
    | _, _ => false
  let stamPow := mkPow 1 101 "STAMPEDE_POWER" 1
  let simpPow := mkPow 1 101 "SIMPLETON_POWER" 1
  let zeroAtk := mkCard! "CLAW" 1 10 -- 0 cost, 3 dmg
  let twoDef := mkCard! "BULWARK" 1 11 -- 2 cost, 12 blk
  let csStam := mkState [mkPlayer 1 101 6 0 [zeroAtk, twoDef]] [mkAlly 101 1 70 0 [stamPow]] [mkEnemy 200 80]
  let csSimp := mkState [mkPlayer 1 101 6 0 [zeroAtk, twoDef]] [mkAlly 101 1 70 0 [simpPow]] [mkEnemy 200 80]
  let autoPowOk :=
    match execEnemyTurnHeadless vanillaEffectEnv csStam, execEnemyTurnHeadless vanillaEffectEnv csSimp with
    | .ok (s1, _, _, _, _), .ok (s2, _, _, _, _) =>
        (findCreature s1 200).currentHp == 77 && (findCreature s2 200).currentHp == 77 && simpletonSelection
    | _, _ => false
  -- 3. ONE_FOR_ALL+: applies to both living players (not Osty); boosts 0-spent/0-energyValue attacks, not 1-spent
  let ofa := mkCard! "ONE_FOR_ALL" 1 10 true -- 4
  let claw := mkCard! "CLAW" 1 11 -- 0 cost, 3 dmg -> +4 = 7
  let p1Strike := mkCard! "STRIKE_DEFECT" 1 12 -- 1 cost, 6 dmg -> stays 6
  let p2Zero := { mkCard! "STRIKE_DEFECT" 2 13 with energyCost := (CardEnergyCost.mkCanonical 1).setThisTurn 0 } -- +4 = 10
  let osty : Creature := { id := 105, modelId := ModelId.mkMonster "OSTY", side := .player, petOwnerId := some 1, currentHp := 10, maxHp := 10 }
  let csOfa := mkState [mkPlayer 1 101 6 0 [ofa, claw, p1Strike], mkPlayer 2 102 6 0 [p2Zero]]
    [mkAlly 101 1, osty, mkAlly 102 2] [mkEnemy 200 80]
  let rOfa := execPlayCardHeadless vanillaEffectEnv csOfa 1 10 none
  let rClaw := execPlayCardHeadless vanillaEffectEnv rOfa.combat 1 11 (some 200)
  let rP1S := execPlayCardHeadless vanillaEffectEnv rClaw.combat 1 12 (some 200)
  let rP2Z := execPlayCardHeadless vanillaEffectEnv rP1S.combat 2 13 (some 200)
  let ofaOk := rOfa.accepted && rClaw.accepted && rP1S.accepted && rP2Z.accepted &&
    (findCreature rOfa.combat 101).getPowerAmount (ModelId.mkPower "ONE_FOR_ALL_POWER") == 4 &&
    (findCreature rOfa.combat 102).getPowerAmount (ModelId.mkPower "ONE_FOR_ALL_POWER") == 4 &&
    !(findCreature rOfa.combat 105).hasPower (ModelId.mkPower "ONE_FOR_ALL_POWER") &&
    (findCreature rP2Z.combat 200).currentHp == 57 -- 80 - 7 - 6 - 10 = 57
  -- 4. IMITATION_LEARNING+: targets P2; P2 plays INFLAME+ (even with Echo Form), P1 auto-plays 1 cloned INFLAME+, decrements 3 -> 2; Normality prevents decrement
  let il := mkCard! "IMITATION_LEARNING" 1 10 true
  let infP2 := mkCard! "INFLAME" 2 11 true -- +3 Str
  let csIl := mkState [mkPlayer 1 101 6 0 [il], mkPlayer 2 102 6 0 [infP2]]
    [mkAlly 101 1, mkAlly 102 2] [mkEnemy 200 80]
  let rIl := execPlayCardHeadless vanillaEffectEnv csIl 1 10 (some 102)
  let rP2Inf := execPlayCardHeadless vanillaEffectEnv rIl.combat 2 11 none
  let echoPow := mkPow 50 102 "ECHO_FORM_POWER" 1
  let ilEcho := rP2Inf.combat.updateCreature 102 fun c => { c with powers := c.powers ++ [echoPow] }
  let ilEcho2 := ilEcho.updatePlayer 2 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [mkCard! "INFLAME" 2 12 true] } }
  let rEcho := execPlayCardHeadless vanillaEffectEnv ilEcho2 2 12 none
  -- Normality check: P1 has Normality & 3 plays this turn -> cloned power blocked from auto-play, does not decrement
  let ilNorm := mkCard! "IMITATION_LEARNING" 1 10
  let norm := mkCard! "NORMALITY" 1 20
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 21
  let s2 := mkCard! "STRIKE_IRONCLAD" 1 22
  let s3 := mkCard! "STRIKE_IRONCLAD" 1 23
  let csIlNorm := mkState [mkPlayer 1 101 6 0 [ilNorm, norm, s1, s2, s3], mkPlayer 2 102 6 0 [infP2]]
    [mkAlly 101 1, mkAlly 102 2] [mkEnemy 200 80]
  let rN0 := execPlayCardHeadless vanillaEffectEnv csIlNorm 1 10 (some 102) -- play #1
  let rN1 := execPlayCardHeadless vanillaEffectEnv rN0.combat 1 21 (some 200) -- play #2
  let rN2 := execPlayCardHeadless vanillaEffectEnv rN1.combat 1 22 (some 200) -- play #3 (3 total)
  let rNBlocked := execPlayCardHeadless vanillaEffectEnv rN2.combat 2 11 none
  let ilOk := rIl.accepted && rP2Inf.accepted && rEcho.accepted &&
    (findCreature rP2Inf.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 3 &&
    (findCreature rP2Inf.combat 101).getPowerAmount (ModelId.mkPower "IMITATION_LEARNING_POWER") == 2 &&
    (findCreature rEcho.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 6 &&
    (findCreature rEcho.combat 101).getPowerAmount (ModelId.mkPower "IMITATION_LEARNING_POWER") == 1 &&
    rNBlocked.accepted &&
    (findCreature rNBlocked.combat 101).getPowerAmount (ModelId.mkPower "IMITATION_LEARNING_POWER") == 2 &&
    (findCreature rNBlocked.combat 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 0
  -- 5. THE_BALL & THE_BALL+: scales 10 -> 20 -> 35; passes to random ally's Draw pile in MP; stays in Discard in SP
  let ball := mkCard! "THE_BALL" 1 10
  let csBallSp := mkState [mkPlayer 1 101 6 0 [ball]] [mkAlly 101 1] [mkEnemy 200 80]
  let rBallSp := execPlayCardHeadless vanillaEffectEnv csBallSp 1 10 (some 200)
  let ballSpOk := rBallSp.accepted &&
    (findCreature rBallSp.combat 200).currentHp == 70 &&
    rBallSp.combat.rng == csBallSp.rng &&
    ((playerPiles rBallSp.combat 1).discard.any (fun c => c.instanceId == 10 && c.baseDamage == Dec.ofNat 20))
  let ballUp := mkCard! "THE_BALL" 1 10 true
  let csBallMp := mkState [mkPlayer 1 101 6 0 [ballUp], mkPlayer 2 102 6 0 []]
    [mkAlly 101 1, mkAlly 102 2] [mkEnemy 200 100]
  let rBallMp1 := execPlayCardHeadless vanillaEffectEnv csBallMp 1 10 (some 200) -- deals 10, +15 -> 25, passes to P2 Draw
  let p2Ball := (playerPiles rBallMp1.combat 2).draw.find? (·.instanceId == 10)
  let mpMovedToP2 := rBallMp1.accepted && p2Ball.any (fun c => c.ownerId == 2 && c.baseDamage == Dec.ofNat 25) &&
    (playerPiles rBallMp1.combat 1).discard.isEmpty
  -- Move P2's ball to P2 hand and play it back to P1
  let csBallMp2 := rBallMp1.combat.updatePlayer 2 fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        { pcs with piles := (moveCard pcs.piles 10 .hand).1 } }
  let rBallMp2 := execPlayCardHeadless vanillaEffectEnv csBallMp2 2 10 (some 200)
  let p1Ball := (playerPiles rBallMp2.combat 1).draw.find? (·.instanceId == 10)
  let ballMpOk := mpMovedToP2 && rBallMp2.accepted &&
    (findCreature rBallMp2.combat 200).currentHp == 65 && -- 100 - 10 - 25 = 65
    p1Ball.any (fun c => c.ownerId == 1 && c.baseDamage == Dec.ofNat 40)
  preOk && postCardOk && autoPowOk && ofaOk && ilOk && ballSpOk && ballMpOk

def allWave3Tests : List (String × Bool) :=
  [ ("wave3_strict_coverage_688", checkStrictCoverage688)
  , ("wave3_power_backed_ironclad_colorless_special", checkPowerBackedIroncladColorlessSpecial)
  , ("wave3_regent_and_fool_powers", checkRegentAndFoolPowers)
  , ("wave3_auto_phases_and_multiplayer", checkAutoPhasesAndMultiplayer) ]

end Sts2Tests.Wave3Tests
