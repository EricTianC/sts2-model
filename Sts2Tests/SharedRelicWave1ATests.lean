/-
  Executable behavior tests covering all 24 Stage 1 Wave 1A pure-combat shared relics.
-/
import Sts2Model
import Sts2Model.Run.Expedition

namespace Sts2Tests.SharedRelicWave1ATests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content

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
    (seed : UInt64 := 4242) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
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

private def okPlay (r : HeadlessCardResult) : Bool :=
  r.accepted && r.error.isNone

private def testLizardTail : Bool :=
  let tail : RelicInstance := { modelId := ModelId.mkRelic "LIZARD_TAIL" }
  let p1 := mkPlayer 1 101 "IRONCLAD" (relics := [tail])
  let cs1 := mkState [p1] [mkAlly 101 1 "IRONCLAD" 10 80] [mkEnemy 200]
  let reg1 := vanillaBehaviorRegistry cs1
  -- Lethal hit triggers Lizard Tail: revives at 50% of 80 = 40 HP, marks used.
  let (cs2, _) := damageSingleTarget cs1 reg1 101 (Dec.ofNat 25) DamageProps.monsterMove (some 200) none
  let tailAfter := ((cs2.findPlayer 1).bind (·.relics.head?)).getD tail
  -- Second lethal hit kills normally since Lizard Tail was already used.
  let (cs3, _) := damageSingleTarget cs2 (vanillaBehaviorRegistry cs2) 101 (Dec.ofNat 50) DamageProps.monsterMove (some 200) none
  -- Priority: FAIRY_IN_A_BOTTLE (shouldDie) fires before LIZARD_TAIL (shouldDieLate).
  let pFairy := mkPlayer 1 101 "IRONCLAD" (relics := [tail]) (potions := [some { modelId := ModelId.mkPotion "FAIRY_IN_A_BOTTLE" }])
  let csF0 := mkState [pFairy] [mkAlly 101 1 "IRONCLAD" 5 80] [mkEnemy 200]
  let (csF1, _) := damageSingleTarget csF0 (vanillaBehaviorRegistry csF0) 101 (Dec.ofNat 20) DamageProps.monsterMove (some 200) none
  let tailUntouched := ((csF1.findPlayer 1).bind (·.relics.head?)).any (fun r => !r.internalData.getBoolD InternalKey.lizardTailUsed false)
  let fairyConsumed := (csF1.findPlayer 1).any (fun p => p.potions[0]? == some none)
  (findCreature cs2 101).isAlive &&
    (findCreature cs2 101).currentHp == 40 &&
    tailAfter.internalData.getBoolD InternalKey.lizardTailUsed false &&
    (findCreature cs3 101).isDead &&
    (findCreature csF1 101).currentHp == 24 &&
    fairyConsumed &&
    tailUntouched

private def testArtOfWar : Bool :=
  let aow : RelicInstance := { modelId := ModelId.mkRelic "ART_OF_WAR" }
  let cDef := mkCard! "DEFEND_IRONCLAD" 1 10
  let cAtk := mkCard! "STRIKE_IRONCLAD" 1 11
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cDef] [cAtk] [aow]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200]
  -- Turn 1: play Defend (no attack) -> end Turn 1 -> start Turn 2 (+1 energy = 4).
  let rPlay1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let csT1End := endPlayerTurnPhaseOne rPlay1.combat (vanillaBehaviorRegistry rPlay1.combat)
  let (csT1Done, _) := (endPlayerTurnPhaseTwo csT1End (vanillaBehaviorRegistry csT1End)).toOption.getD (csT1End, .ongoing)
  let csT1Back := { csT1Done with currentSide := .player }
  let (csT2Start, _) := runSideTurnStartLifecycle csT1Back (vanillaBehaviorRegistry csT1Back) .player
  let csT2Prep := csT2Start.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun st => { st with turnNumber := 2 } }
  let csT2 := (setupPlayerTurn csT2Prep (vanillaBehaviorRegistry csT2Prep) 1 1).toOption.getD csT2Prep
  -- Turn 2: play Strike (attack) -> end Turn 2 -> start Turn 3 (normal 3 energy).
  let rPlay2 := execPlayCardHeadless vanillaEffectEnv csT2 1 11 (some 200)
  let csT2End := endPlayerTurnPhaseOne rPlay2.combat (vanillaBehaviorRegistry rPlay2.combat)
  let (csT2Done, _) := (endPlayerTurnPhaseTwo csT2End (vanillaBehaviorRegistry csT2End)).toOption.getD (csT2End, .ongoing)
  let csT2Back := { csT2Done with currentSide := .player }
  let (csT3Start, _) := runSideTurnStartLifecycle csT2Back (vanillaBehaviorRegistry csT2Back) .player
  let csT3Prep := csT3Start.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun st => { st with turnNumber := 3 } }
  let csT3 := (setupPlayerTurn csT3Prep (vanillaBehaviorRegistry csT3Prep) 1 0).toOption.getD csT3Prep
  okPlay rPlay1 && playerEnergy csT2 1 == 4 && okPlay rPlay2 && playerEnergy csT3 1 == 3

private def testHappyFlower : Bool :=
  let hf : RelicInstance := { modelId := ModelId.mkRelic "HAPPY_FLOWER" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [hf]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200]
  let runTurn (cs : CombatState) : Option CombatState :=
    let prep := prepareSideTurn cs (vanillaBehaviorRegistry cs) .player
    (setupPlayerTurn prep (vanillaBehaviorRegistry prep) 1 0).toOption
  match runTurn cs0 with
  | none => false
  | some cs1 =>
    match runTurn cs1 with
    | none => false
    | some cs2 =>
      match runTurn cs2 with
      | none => false
      | some cs3 =>
          let c1 := ((cs1.findPlayer 1).bind (·.relics.head?)).map (·.counter)
          let c2 := ((cs2.findPlayer 1).bind (·.relics.head?)).map (·.counter)
          let c3 := ((cs3.findPlayer 1).bind (·.relics.head?)).map (·.counter)
          c1 == some 1 && playerEnergy cs1 1 == 3 &&
            c2 == some 2 && playerEnergy cs2 1 == 3 &&
            c3 == some 0 && playerEnergy cs3 1 == 4

private def testCentennialPuzzle : Bool :=
  let puzzle : RelicInstance := { modelId := ModelId.mkRelic "CENTENNIAL_PUZZLE" }
  let d1 := mkCard! "STRIKE_IRONCLAD" 1 10
  let d2 := mkCard! "DEFEND_IRONCLAD" 1 11
  let d3 := mkCard! "BASH" 1 12
  let d4 := mkCard! "INFLAME" 1 13
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [d1, d2, d3, d4] [puzzle]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD" 70 70 5] [mkEnemy 200]
  -- Blocked damage must NOT trigger draw.
  let (csBlk, _) := damageSingleTarget cs0 (vanillaBehaviorRegistry cs0) 101 (Dec.ofNat 5) DamageProps.monsterMove (some 200) none
    (onDraw := some (fun s pid n => (drawCards s (vanillaBehaviorRegistry s) pid n false []).1))
  -- Unblocked damage draws 3 once.
  let (csHit, _) := damageSingleTarget csBlk (vanillaBehaviorRegistry csBlk) 101 (Dec.ofNat 4) DamageProps.monsterMove (some 200) none
    (onDraw := some (fun s pid n => (drawCards s (vanillaBehaviorRegistry s) pid n false []).1))
  -- Second unblocked hit in same combat does not draw the 4th card.
  let (csHit2, _) := damageSingleTarget csHit (vanillaBehaviorRegistry csHit) 101 (Dec.ofNat 4) DamageProps.monsterMove (some 200) none
    (onDraw := some (fun s pid n => (drawCards s (vanillaBehaviorRegistry s) pid n false []).1))
  -- Toxic triggers the same relic at turn end. Confused must see each card
  -- drawn by the damage listener before the cleanup discard (SUHE2EYE08QH).
  let confused : PowerInstance :=
    { ownerId := 101, modelId := ModelId.mkPower "CONFUSED_POWER", instanceId := 503
    , amount := 1, powerType := .debuff, stackType := .single }
  let holder := mkPlayer 1 101 "IRONCLAD" 3 1 [mkCard! "TOXIC" 1 14] [d1, d2, d3, d4] [puzzle]
  let start := mkState [holder] [mkAlly 101 1 "IRONCLAD" 70 70 0 [confused]] [mkEnemy 200]
  let ended := endPlayerTurnPhaseOne start (vanillaBehaviorRegistry start)
  let drawn := (playerPiles ended 1).hand
  drawn.map (·.instanceId) == [10, 11, 12] &&
    drawn.all (fun c => !c.energyCost.localModifiers.isEmpty) &&
    ended.combatEnergyCostsRng.any (·.counter == 3) &&
  (playerPiles csBlk 1).hand.isEmpty &&
    (playerPiles csHit 1).hand.length == 3 &&
    (playerPiles csHit2 1).hand.length == 3

private def testMummifiedHand : Bool :=
  let mh : RelicInstance := { modelId := ModelId.mkRelic "MUMMIFIED_HAND" }
  let cPow := mkCard! "INFLAME" 1 10
  let cZero := { mkCard! "STRIKE_IRONCLAD" 1 11 with energyCost := (CardEnergyCost.mkCanonical 1).setThisTurn 0 }
  let cPos := mkCard! "BLUDGEON" 1 12
  let p1 := mkPlayer 1 101 "IRONCLAD" 6 1 [cPow, cZero, cPos] [] [mh]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200]
  let res := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let c12 := (playerPiles res.combat 1).hand.find? (·.instanceId == 12)
  okPlay res && c12.any (fun c => effectiveEnergyCost res.combat (vanillaBehaviorRegistry res.combat) c == 0)

private def testMercuryHourglass : Bool :=
  let hg : RelicInstance := { modelId := ModelId.mkRelic "MERCURY_HOURGLASS" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [hg]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200 20 20 2, mkEnemy 201 15 15]
  let r1 := setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0
  let r2 := r1.bind fun s => setupPlayerTurn s (vanillaBehaviorRegistry s) 1 0
  match r1, r2 with
  | .ok s1, .ok s2 =>
      (findCreature s1 200).currentHp == 19 && (findCreature s1 201).currentHp == 12 &&
      (findCreature s2 200).currentHp == 16 && (findCreature s2 201).currentHp == 9
  | _, _ => false

private def testGremlinHorn : Bool :=
  let gh : RelicInstance := { modelId := ModelId.mkRelic "GREMLIN_HORN" }
  let cAtk := mkCard! "STRIKE_IRONCLAD" 1 10
  let cDraw := mkCard! "DEFEND_IRONCLAD" 1 11
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cAtk] [cDraw] [gh]
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200 5 5, mkEnemy 201 30 30]
  let res := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  -- Strike costs 1 (3 -> 2), Gremlin Horn +1 energy -> 3, draws Defend (id 11).
  okPlay res && playerEnergy res.combat 1 == 3 && (playerPiles res.combat 1).hand.map (·.instanceId) == [11]

private def testBread : Bool :=
  let br : RelicInstance := { modelId := ModelId.mkRelic "BREAD" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [br]
  let cs1 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200]
  let r1 := (setupPlayerTurn cs1 (vanillaBehaviorRegistry cs1) 1 0).map fun s =>
    (runSideTurnStartLifecycle s (vanillaBehaviorRegistry s) .player).1
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [br]
  let cs2 := mkState [p2] [mkAlly 101 1 "IRONCLAD"] [mkEnemy 200]
  let r2 := (setupPlayerTurn cs2 (vanillaBehaviorRegistry cs2) 1 0).map fun s =>
    (runSideTurnStartLifecycle s (vanillaBehaviorRegistry s) .player).1
  match r1, r2 with
  | .ok s1, .ok s2 => playerEnergy s1 1 == 1 && playerEnergy s2 1 == 4
  | _, _ => false

private def testCandelabra : Bool :=
  let cand : RelicInstance := { modelId := ModelId.mkRelic "CANDELABRA" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [cand]
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [cand]
  let s1 := (runSideTurnStartLifecycle (mkState [p1] [mkAlly 101] [mkEnemy 200]) (vanillaBehaviorRegistry (mkState [p1] [mkAlly 101] [mkEnemy 200])) .player).1
  let s2 := (runSideTurnStartLifecycle (mkState [p2] [mkAlly 101] [mkEnemy 200]) (vanillaBehaviorRegistry (mkState [p2] [mkAlly 101] [mkEnemy 200])) .player).1
  playerEnergy s1 1 == 3 && playerEnergy s2 1 == 5

private def testChandelier : Bool :=
  let chan : RelicInstance := { modelId := ModelId.mkRelic "CHANDELIER" }
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [chan]
  let p3 := mkPlayer 1 101 "IRONCLAD" 3 3 [] [] [chan]
  let cs2 := mkState [p2] [mkAlly 101] [mkEnemy 200]
  let cs3 := mkState [p3] [mkAlly 101] [mkEnemy 200]
  let s2 := (runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player).1
  let s3 := (runSideTurnStartLifecycle cs3 (vanillaBehaviorRegistry cs3) .player).1
  playerEnergy s2 1 == 3 && playerEnergy s3 1 == 6

private def testPendulum : Bool :=
  let pend : RelicInstance := { modelId := ModelId.mkRelic "PENDULUM" }
  let deck := (List.range 10).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (10 + i)
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] deck [pend]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let s1 := (setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 2).toOption.getD cs0
  let s2 := (setupPlayerTurn s1 (vanillaBehaviorRegistry s1) 1 2).toOption.getD s1
  let s3 := (setupPlayerTurn s2 (vanillaBehaviorRegistry s2) 1 2).toOption.getD s2
  (playerPiles s1 1).hand.length == 2 &&
    (playerPiles s2 1).hand.length == 4 &&
    (playerPiles s3 1).hand.length == 7

private def testRainbowRing : Bool :=
  let rr : RelicInstance := { modelId := ModelId.mkRelic "RAINBOW_RING" }
  let cAtk := mkCard! "STRIKE_IRONCLAD" 1 10
  let cSkl := mkCard! "DEFEND_IRONCLAD" 1 11
  let cPow := mkCard! "INFLAME" 1 12
  let cAtk2 := mkCard! "STRIKE_IRONCLAD" 1 13
  let cSkl2 := mkCard! "DEFEND_IRONCLAD" 1 14
  let cPow2 := mkCard! "INFLAME" 1 15
  let p1 := mkPlayer 1 101 "IRONCLAD" 8 1 [cAtk, cSkl, cPow, cAtk2, cSkl2, cPow2] [] [rr]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 none
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 12 none
  -- Triggered once this turn: Inflame (+2 Str) + Rainbow Ring (+1 Str, +1 Dex) => Str=3, Dex=1.
  let sMid := r3.combat
  let r4 := execPlayCardHeadless vanillaEffectEnv sMid 1 13 (some 200)
  let r5 := execPlayCardHeadless vanillaEffectEnv r4.combat 1 14 none
  let r6 := execPlayCardHeadless vanillaEffectEnv r5.combat 1 15 none
  let cAfter3 := findCreature sMid 101
  let cAfter6 := findCreature r6.combat 101
  cAfter3.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 3 &&
    cAfter3.getPowerAmount (ModelId.mkPower "DEXTERITY_POWER") == 1 &&
    cAfter6.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 5 &&
    cAfter6.getPowerAmount (ModelId.mkPower "DEXTERITY_POWER") == 1

private def testSparklingRouge : Bool :=
  let sr : RelicInstance := { modelId := ModelId.mkRelic "SPARKLING_ROUGE" }
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [sr]
  let cs2 := mkState [p2] [mkAlly 101 1 "IRONCLAD" 70 70 5] [mkEnemy 200]
  let after2 := prepareSideTurn cs2 (vanillaBehaviorRegistry cs2) .player
  let cs3 := after2.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun st => { st with turnNumber := 3 } }
  let after3 := prepareSideTurn cs3 (vanillaBehaviorRegistry cs3) .player
  (findCreature after2 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 0 &&
    (findCreature after3 101).getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 1 &&
    (findCreature after3 101).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER") == 1

private def testUnceasingTop : Bool :=
  let top : RelicInstance := { modelId := ModelId.mkRelic "UNCEASING_TOP" }
  let cAtk := mkCard! "STRIKE_IRONCLAD" 1 10
  let cDraw := mkCard! "DEFEND_IRONCLAD" 1 11
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cAtk] [cDraw] [top]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let res := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  -- Phase guard: End phase does NOT trigger Unceasing Top.
  let pEnd := mkPlayer 1 101 "IRONCLAD" 3 1 [] [cDraw] [top]
    [some { modelId := ModelId.mkPotion "BLOCK_POTION" }] .«end»
  let csEnd := mkState [pEnd] [mkAlly 101] [mkEnemy 200]
  let afterEnd := execUsePotionResumable vanillaEffectEnv csEnd 1 0 (some 101)
  okPlay res &&
    (playerPiles res.combat 1).hand.map (·.instanceId) == [11] &&
    okPlay afterEnd && (findCreature afterEnd.combat 101).block == 12 &&
    (playerPiles afterEnd.combat 1).hand.isEmpty

private def testUnsettlingLamp : Bool :=
  let lamp : RelicInstance := { modelId := ModelId.mkRelic "UNSETTLING_LAMP" }
  -- A. Multi-debuff card (Uppercut: 1 Weak + 1 Vuln -> 2 Weak + 2 Vuln), second card Shockwave stays 3 Weak + 3 Vuln.
  let cUp := { mkCard! "UPPERCUT" 1 10 with baseDamage := Dec.ofNat 1 }
  let cSw := mkCard! "SHOCKWAVE" 1 11
  let pA := mkPlayer 1 101 "IRONCLAD" 6 1 [cUp, cSw] [] [lamp]
  let csA0 := mkState [pA] [mkAlly 101] [mkEnemy 200 100 100]
  let rA1 := execPlayCardHeadless vanillaEffectEnv csA0 1 10 (some 200)
  let rA2 := execPlayCardHeadless vanillaEffectEnv rA1.combat 1 11 (some 200)
  let eA1 := findCreature rA1.combat 200
  let eA2 := findCreature rA2.combat 200
  -- B. Target with Artifact: Artifact absorbs, Lamp is NOT consumed; next debuff still doubled.
  let artPow : PowerInstance := { instanceId := 80, modelId := ModelId.mkPower "ARTIFACT_POWER", ownerId := 200, powerType := .buff, amount := 1 }
  let cBash1 := { mkCard! "BASH" 1 12 with baseDamage := Dec.ofNat 1 }
  let cBash2 := { mkCard! "BASH" 1 13 with baseDamage := Dec.ofNat 1 }
  let pB := mkPlayer 1 101 "IRONCLAD" 6 1 [cBash1, cBash2] [] [lamp]
  let csB0 := mkState [pB] [mkAlly 101] [mkEnemy 200 100 100 0 [artPow]]
  let rB1 := execPlayCardHeadless vanillaEffectEnv csB0 1 12 (some 200)
  let rB2 := execPlayCardHeadless vanillaEffectEnv rB1.combat 1 13 (some 200)
  let eB2 := findCreature rB2.combat 200
  -- C. Piercing Wail temporary Strength debuff is doubled once (6 -> 12 -> -12 Strength, NOT -24).
  let cWail := mkCard! "PIERCING_WAIL" 1 14
  let pC := mkPlayer 1 101 "SILENT" 3 1 [cWail] [] [lamp]
  let csC0 := mkState [pC] [mkAlly 101 1 "SILENT"] [mkEnemy 200 100 100]
  let rC := execPlayCardHeadless vanillaEffectEnv csC0 1 14 none
  let eC := findCreature rC.combat 200
  okPlay rA1 && okPlay rA2 &&
    eA1.getPowerAmount (ModelId.mkPower "WEAK_POWER") == 2 &&
    eA1.getPowerAmount (ModelId.mkPower "VULNERABLE_POWER") == 2 &&
    eA2.getPowerAmount (ModelId.mkPower "WEAK_POWER") == 5 &&
    eA2.getPowerAmount (ModelId.mkPower "VULNERABLE_POWER") == 5 &&
    okPlay rB1 && okPlay rB2 &&
    eB2.getPowerAmount (ModelId.mkPower "VULNERABLE_POWER") == 4 &&
    okPlay rC &&
    eC.getPowerAmount (ModelId.mkPower "PIERCING_WAIL_POWER") == 12 &&
    eC.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == (-12)

private def testVambrace : Bool :=
  let vam : RelicInstance := { modelId := ModelId.mkRelic "VAMBRACE" }
  let cDef1 := mkCard! "DEFEND_IRONCLAD" 1 10
  let cDef2 := mkCard! "DEFEND_IRONCLAD" 1 11
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cDef1, cDef2] [] [vam]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  -- Non-card unpowered block should NOT be doubled and should NOT consume Vambrace.
  let (csNonCard, amtNonCard) := gainBlock cs0 (vanillaBehaviorRegistry cs0) 101 (Dec.ofNat 4) BlockProps.nonCardUnpowered
  -- First Defend gives 2 * 5 = 10 block (total 14). Second Defend gives 5 block (total 19).
  let r1 := execPlayCardHeadless vanillaEffectEnv csNonCard 1 10 none
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 none
  amtNonCard == Dec.ofNat 4 &&
    okPlay r1 && (findCreature r1.combat 101).block == 14 &&
    okPlay r2 && (findCreature r2.combat 101).block == 19

private def testVeryHotCocoa : Bool :=
  let vhc : RelicInstance := { modelId := ModelId.mkRelic "VERY_HOT_COCOA" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [vhc]
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [vhc]
  let cs1 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let cs2 := mkState [p2] [mkAlly 101] [mkEnemy 200]
  let s1 := (runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player).1
  let s2 := (runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player).1
  playerEnergy s1 1 == 7 && playerEnergy s2 1 == 3

private def testMiniatureCannon : Bool :=
  let mc : RelicInstance := { modelId := ModelId.mkRelic "MINIATURE_CANNON" }
  let cBase := mkCard! "STRIKE_IRONCLAD" 1 10
  let cUpg := (vanillaUpgradeCard (mkCard! "STRIKE_IRONCLAD" 1 11)).toOption.getD cBase
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cBase, cUpg] [] [mc]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200 100 100]
  let reg := vanillaBehaviorRegistry cs0
  let (_, rBase) := damageSingleTarget cs0 reg 200 (Dec.ofNat 6) DamageProps.card (some 101) (some cBase)
  let (_, rUpg) := damageSingleTarget cs0 reg 200 (Dec.ofNat 9) DamageProps.card (some 101) (some cUpg)
  let (_, rUnpow) := damageSingleTarget cs0 reg 200 (Dec.ofNat 9) DamageProps.nonCardUnpowered (some 101) (some cUpg)
  rBase.map (·.unblockedDamage) == [6] &&
    rUpg.map (·.unblockedDamage) == [12] &&
    rUnpow.map (·.unblockedDamage) == [9]

private def testMysticLighter : Bool :=
  let ml : RelicInstance := { modelId := ModelId.mkRelic "MYSTIC_LIGHTER" }
  let cPlain := mkCard! "STRIKE_IRONCLAD" 1 10
  let cEnch := { cPlain with instanceId := 11, enchantment := some { modelId := ModelId.mkEnchantment "GLAM" } }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [cPlain, cEnch] [] [ml]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200 100 100]
  let reg := vanillaBehaviorRegistry cs0
  let (_, rPlain) := damageSingleTarget cs0 reg 200 (Dec.ofNat 6) DamageProps.card (some 101) (some cPlain)
  let (_, rEnch) := damageSingleTarget cs0 reg 200 (Dec.ofNat 6) DamageProps.card (some 101) (some cEnch)
  let (_, rUnpow) := damageSingleTarget cs0 reg 200 (Dec.ofNat 6) DamageProps.nonCardUnpowered (some 101) (some cEnch)
  rPlain.map (·.unblockedDamage) == [6] &&
    rEnch.map (·.unblockedDamage) == [15] &&
    rUnpow.map (·.unblockedDamage) == [6]

private def testBellows : Bool :=
  let bel : RelicInstance := { modelId := ModelId.mkRelic "BELLOWS" }
  let c1 := mkCard! "STRIKE_IRONCLAD" 1 10
  let c2 := mkCard! "DEFEND_IRONCLAD" 1 11
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [c1, c2] [bel]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 2 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (playerPiles cs1 1).hand
      hand.length == 2 && hand.all (·.upgradeLevel == 1)

private def testFestivePopper : Bool :=
  let fp : RelicInstance := { modelId := ModelId.mkRelic "FESTIVE_POPPER" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [fp]
  let cs1 := mkState [p1] [mkAlly 101] [mkEnemy 200 30 30, mkEnemy 201 20 20]
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [fp]
  let cs2 := mkState [p2] [mkAlly 101] [mkEnemy 200 30 30]
  match setupPlayerTurn cs1 (vanillaBehaviorRegistry cs1) 1 0, setupPlayerTurn cs2 (vanillaBehaviorRegistry cs2) 1 0 with
  | .ok s1, .ok s2 =>
      (findCreature s1 200).currentHp == 21 &&
      (findCreature s1 201).currentHp == 11 &&
      (findCreature s2 200).currentHp == 30
  | _, _ => false

private def testGamePiece : Bool :=
  let gp : RelicInstance := { modelId := ModelId.mkRelic "GAME_PIECE" }
  let cPow := mkCard! "INFLAME" 1 10
  let cAtk := mkCard! "STRIKE_IRONCLAD" 1 11
  let cDraw := mkCard! "DEFEND_IRONCLAD" 1 12
  let p1 := mkPlayer 1 101 "IRONCLAD" 5 1 [cPow, cAtk] [cDraw] [gp]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let rAtk := execPlayCardHeadless vanillaEffectEnv cs0 1 11 (some 200)
  let rPow := execPlayCardHeadless vanillaEffectEnv rAtk.combat 1 10 none
  okPlay rAtk && (playerPiles rAtk.combat 1).hand.map (·.instanceId) == [10] &&
    okPlay rPow && (playerPiles rPow.combat 1).hand.map (·.instanceId) == [12]

private def testPetrifiedToad : Bool :=
  let toad : RelicInstance := { modelId := ModelId.mkRelic "PETRIFIED_TOAD" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [toad]
  let cs0 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let cs1 := runCombatOpeningHooks cs0 { players := cs0.players } vanillaEffectEnv.behaviorReg
  (cs1.findPlayer 1).any fun p =>
    p.potions[0]? == some (some { modelId := ModelId.mkPotion "POTION_SHAPED_ROCK" })

private def testVexingPuzzlebox : Bool :=
  let box : RelicInstance := { modelId := ModelId.mkRelic "VEXING_PUZZLEBOX" }
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 1 [] [] [box]
  let cs1 := mkState [p1] [mkAlly 101] [mkEnemy 200]
  let p2 := mkPlayer 1 101 "IRONCLAD" 3 2 [] [] [box]
  let cs2 := mkState [p2] [mkAlly 101] [mkEnemy 200]
  match setupPlayerTurn cs1 (vanillaBehaviorRegistry cs1) 1 0, setupPlayerTurn cs2 (vanillaBehaviorRegistry cs2) 1 0 with
  | .ok s1, .ok s2 =>
      let hand1 := (playerPiles s1 1).hand
      hand1.length == 1 &&
        hand1.all (fun c => effectiveEnergyCost s1 (vanillaBehaviorRegistry s1) c == 0 &&
          effectiveStarCost s1 (vanillaBehaviorRegistry s1) (s1.findPlayer 1 |>.bind (·.combatState)).get! c ≤ 0) &&
        (playerPiles s2 1).hand.isEmpty
  | _, _ => false

def allWave1ATests : List (String × Bool) :=
  [ ("shared_relic_lizard_tail", testLizardTail)
  , ("shared_relic_art_of_war", testArtOfWar)
  , ("shared_relic_happy_flower", testHappyFlower)
  , ("shared_relic_centennial_puzzle", testCentennialPuzzle)
  , ("shared_relic_mummified_hand", testMummifiedHand)
  , ("shared_relic_mercury_hourglass", testMercuryHourglass)
  , ("shared_relic_gremlin_horn", testGremlinHorn)
  , ("shared_relic_bread", testBread)
  , ("shared_relic_candelabra", testCandelabra)
  , ("shared_relic_chandelier", testChandelier)
  , ("shared_relic_pendulum", testPendulum)
  , ("shared_relic_rainbow_ring", testRainbowRing)
  , ("shared_relic_sparkling_rouge", testSparklingRouge)
  , ("shared_relic_unceasing_top", testUnceasingTop)
  , ("shared_relic_unsettling_lamp", testUnsettlingLamp)
  , ("shared_relic_vambrace", testVambrace)
  , ("shared_relic_very_hot_cocoa", testVeryHotCocoa)
  , ("shared_relic_miniature_cannon", testMiniatureCannon)
  , ("shared_relic_mystic_lighter", testMysticLighter)
  , ("shared_relic_bellows", testBellows)
  , ("shared_relic_festive_popper", testFestivePopper)
  , ("shared_relic_game_piece", testGamePiece)
  , ("shared_relic_petrified_toad", testPetrifiedToad)
  , ("shared_relic_vexing_puzzlebox", testVexingPuzzlebox)
  ]

end Sts2Tests.SharedRelicWave1ATests
