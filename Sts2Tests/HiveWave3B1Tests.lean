/-
  Executable behavior tests covering Stage 3B Wave 3B-1 (Act 2 `Hive`):
  - 13 ordinary & summoned Hive monsters -> 17 Act 2 / 60 total modeled
  - 6 Hive powers (`CURL_UP`, `HARD_TO_KILL`, `HATCH`, `IMBALANCED`, `SLUMBER`, `TENDER`)
  - Custom `stunMoveId` execution, `nicheRng` hatching, & `Wire` round-trip
-/
import Sts2Model

namespace Sts2Tests.HiveWave3B1Tests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Replay
open Sts2Model.Content

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId) : CardInstance :=
  (instantiateCard entry pid id).getD default

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 3) (turnNumber : Nat := 1)
    (hand : List CardInstance := []) (draw : List CardInstance := []) (discard : List CardInstance := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , turnNumber := turnNumber
      , phase := .play
      , piles := { hand, draw, discard } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (hp : Nat := 80) (maxHp : Nat := 80)
    (block : Nat := 0) (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkCharacter "IRONCLAD"
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := maxHp
  , block := block
  , powers := powers }

private def mkEnemy (id : CreatureId := 200) (entry : String := "BIG_DUMMY") (hp : Nat := 80)
    (maxHp : Nat := 80) (initMove : String := "") (slotName : String := "")
    (powers : List PowerInstance := []) : Creature :=
  let bp? := lookupVanillaMonster (ModelId.mkMonster entry)
  let startMove := if !initMove.isEmpty then initMove else bp?.elim "" (·.stateMachine.initialStateId)
  let doom := bp?.elim true (·.shouldDisappearFromDoom)
  { id := id
  , modelId := ModelId.mkMonster entry
  , side := .enemy
  , currentHp := hp
  , maxHp := maxHp
  , powers := powers
  , monster := some
      { modelId := ModelId.mkMonster entry
      , currentMoveId := startMove
      , slotName := slotName
      , shouldDisappearFromDoom := doom } }

private def mkPow (instId : PowerInstanceId) (ownerId : CreatureId) (entry : String) (amt : Int)
    (pType : PowerType := .buff) (sType : PowerStackType := .counter)
    (data : InternalData := {}) : PowerInstance :=
  { instanceId := instId
  , modelId := ModelId.mkPower entry
  , ownerId := ownerId
  , powerType := pType
  , stackType := sType
  , allowNegative := entry == "STRENGTH_POWER" || entry == "DEXTERITY_POWER"
  , amount := amt
  , internalData := data }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (asc : Nat := 0) (seed : UInt64 := 777) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , nextInstanceId := 600
  , ascensionLevel := asc
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , monsterAiRng := some (Rng.ofSeed (seed + 2))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 3))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 4))
  , combatOrbsRng := some (Rng.ofSeed (seed + 5))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 6))
  , nicheRng := some (Rng.ofSeed (seed + 7)) }

private def enemyTurn! (cs : CombatState) : CombatState :=
  match execEnemyTurnHeadless vanillaEffectEnv cs with
  | .ok (next, _, _, _, _) => next
  | .error _ => cs

private def playerHp (cs : CombatState) (cid : CreatureId := 101) : Nat :=
  ((cs.findCreature cid).getD default).currentHp

private def countDiscardModel (cs : CombatState) (pid : PlayerId) (entry : String) : Nat :=
  ((cs.findPlayer pid).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.discard.countP (·.modelId == ModelId.mkCard entry)

private def countHandModel (cs : CombatState) (pid : PlayerId) (entry : String) : Nat :=
  ((cs.findPlayer pid).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.hand.countP (·.modelId == ModelId.mkCard entry)

private def mkDrawFiller (n : Nat) (baseId : CardInstanceId := 400) : List CardInstance :=
  (List.range n).map fun i => mkCard! "DEFEND_IRONCLAD" 1 (baseId + i)

private def bowlbugRockImbalancedTest : Bool :=
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer] [mkAlly 101 1 80 80 20] [mkEnemy 200 "BOWLBUG_ROCK" 47 47])
  let t1 := enemyTurn! cs0
  let rock1 := (t1.findCreature 200).getD default
  let off1 := (rock1.getPower (ModelId.mkPower "IMBALANCED_POWER")).any
    (·.internalData.getBoolD InternalKey.imbalancedOffBalance false)
  let stun1 := rock1.isStunned && rock1.monster.any (fun m =>
    m.stunMoveId == some "DIZZY_MOVE" && m.stunFollowUp == some "HEADBUTT_MOVE")
  -- Turn 2: DIZZY_MOVE executes during stun, clearing offBalance; player has 0 block next turn
  let t2 := enemyTurn! t1
  let rock2 := (t2.findCreature 200).getD default
  let cleared2 := !(rock2.getPower (ModelId.mkPower "IMBALANCED_POWER")).any
    (·.internalData.getBoolD InternalKey.imbalancedOffBalance false)
  -- Turn 3: unblocked HEADBUTT_MOVE deals 15 dmg (A0) / 16 dmg (A9) without re-stunning
  let t3 := enemyTurn! t2
  let rock3 := (t3.findCreature 200).getD default
  let csA9 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer] [mkAlly] [mkEnemy 200 "BOWLBUG_ROCK" 48 48] 9)
  let t1A9 := enemyTurn! csA9
  -- Non-BowlbugRock with IMBALANCED_POWER directly stuns when fully blocked
  let other := mkEnemy 201 "BOWLBUG_EGG" 21 21 "" "" [mkPow 1 201 "IMBALANCED_POWER" 1 .debuff .single]
  let tOther := enemyTurn! (mkState [mkPlayer] [mkAlly 101 1 80 80 20] [other])
  let otherStun := ((tOther.findCreature 201).getD default).isStunned
  playerHp t1 == 80 && off1 && stun1 && playerHp t2 == 80 && cleared2 &&
    playerHp t3 == 65 && !rock3.isStunned && playerHp t1A9 == 64 && otherStun

private def bowlbugSilkTest : Bool :=
  let cs0 := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "BOWLBUG_SILK" 42 42]
  let t1 := enemyTurn! cs0
  let weak1 := ((t1.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "WEAK_POWER")
  let t2 := enemyTurn! t1
  let t3 := enemyTurn! t2
  let m3 := (((t3.findCreature 200).getD default).monster.getD default).currentMoveId
  let cs9 := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "BOWLBUG_SILK" 43 43] 9
  let t2A9 := enemyTurn! (enemyTurn! cs9)
  playerHp t1 == 80 && weak1 == 1 && playerHp t2 == 72 &&
    m3 == "TOXIC_SPIT_MOVE" && playerHp t2A9 == 70

private def chomperTest : Bool :=
  let hand := [mkCard! "BASH" 1 10]
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand (mkDrawFiller 12)] [mkAlly] [mkEnemy 200 "CHOMPER" 62 62])
  let rBash := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let cAfter := (rBash.combat.findCreature 200).getD default
  let artLeft := cAfter.getPowerAmount (ModelId.mkPower "ARTIFACT_POWER")
  let vuln := cAfter.getPowerAmount (ModelId.mkPower "VULNERABLE_POWER")
  let t1 := enemyTurn! rBash.combat -- CLAMP_MOVE 8*2 = 16
  let t2 := enemyTurn! t1           -- SCREECH_MOVE -> 3 DAZED in discard
  let dazedCount := countDiscardModel t2 1 "DAZED"
  let csA9 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 [] (mkDrawFiller 10)] [mkAlly] [mkEnemy 200 "CHOMPER" 65 65 "SCREECH_MOVE"] 9
  let t1A9 := enemyTurn! csA9
  let t2A9 := enemyTurn! t1A9
  artLeft == 1 && vuln == 0 && playerHp t1 == 64 && dazedCount == 3 &&
    countDiscardModel t1A9 1 "DAZED" == 3 && playerHp t2A9 == 62

private def exoskeletonTest : Bool :=
  let hand := [mkCard! "BLUDGEON" 1 10]
  let exo1 := mkEnemy 200 "EXOSKELETON" 28 28 "INIT_MOVE" "first"
  let exo2 := mkEnemy 201 "EXOSKELETON" 28 28 "INIT_MOVE" "second"
  let exo3 := mkEnemy 202 "EXOSKELETON" 28 28 "INIT_MOVE" "third"
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [exo1, exo2, exo3])
  let rCap := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let exo1Hp := ((rCap.combat.findCreature 200).getD default).currentHp
  let t1 := enemyTurn! rCap.combat -- first: 3 dmg, second: 8 dmg, third: +2 Str -> 11 dmg
  let exo3Str := ((t1.findCreature 202).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let cs9 := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "EXOSKELETON" 28 28 "INIT_MOVE" "first"] 9
  let t1A9 := enemyTurn! cs9 -- A9 Skitter: 1*4 = 4 dmg
  exo1Hp == 19 && playerHp t1 == 69 && exo3Str == 2 && playerHp t1A9 == 76 &&
    t1.monsterAiRng == cs0.monsterAiRng.map (·.nextDouble.2.nextDouble.2) &&
    ((t1.findCreature 201).bind (·.monster)).any (fun m =>
      m.stateLog == ["MANDIBLES_MOVE", "ENRAGE_MOVE"] && !m.intendsToAttack)

private def hunterKillerTest : Bool :=
  let hand := [mkCard! "DEFEND_IRONCLAD" 1 10, mkCard! "DEFEND_IRONCLAD" 1 11]
  let hk0 := mkEnemy 200 "HUNTER_KILLER" 121 121
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [hk0]
  let t1 := enemyTurn! cs0 -- TENDERIZING_GOOP_MOVE
  let hasTender := ((t1.findCreature 101).getD default).hasPower (ModelId.mkPower "TENDER_POWER")
  let r1 := execPlayCardHeadless vanillaEffectEnv t1 1 10 none -- 5 block, then -1 Dex/-1 Str
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 none -- 4 block, then -2 Dex/-2 Str
  let blk := ((r2.combat.findCreature 101).getD default).block
  let strMid := ((r2.combat.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let dexMid := ((r2.combat.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
  -- Player turn ends inside enemyTurn!: Tender restores +2 Str / +2 Dex before clearing block
  let t2 := enemyTurn! r2.combat
  let strEnd := ((t2.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let dexEnd := ((t2.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
  -- After 2 PUNCTURE_MOVE in stateLog, RAND must pick BITE_MOVE (19 dmg at A9)
  let hkCap := { (mkEnemy 200 "HUNTER_KILLER" 126 126 "PUNCTURE_MOVE") with
    monster := (mkEnemy 200 "HUNTER_KILLER" 126 126 "PUNCTURE_MOVE").monster.map fun m =>
      { m with stateLog := ["TENDERIZING_GOOP_MOVE", "PUNCTURE_MOVE", "PUNCTURE_MOVE"] } }
  let tCap := enemyTurn! (mkState [mkPlayer] [mkAlly] [hkCap] 9)
  let moveCap := (((tCap.findCreature 200).getD default).monster.getD default).currentMoveId
  hasTender && blk == 9 && strMid == -2 && dexMid == -2 && strEnd == 0 && dexEnd == 0 &&
    moveCap == "BITE_MOVE" && playerHp tCap == 61

private def louseProgenitorTest : Bool :=
  -- Multi-hit TWIN_STRIKE (5 dmg x 2) completes both hits BEFORE CurlUp grants 14 unpowered block
  let hand := [mkCard! "TWIN_STRIKE" 1 10]
  let louse0 := mkEnemy 200 "LOUSE_PROGENITOR" 135 135
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [louse0])
  let rTwin := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let lAfter := (rTwin.combat.findCreature 200).getD default
  let curledBlk := lAfter.block == 14 && !lAfter.hasPower (ModelId.mkPower "CURL_UP_POWER") && lAfter.currentHp == 125
  -- Cycle: WEB_CANNON (9 dmg + Frail 2) -> CURL_AND_GROW (+14 blk, +5 Str) -> POUNCE (14+5 = 19 dmg)
  let csA0 := runMonsterRoomEntry vanillaEffectEnv (mkState [mkPlayer] [mkAlly] [louse0])
  let t1 := enemyTurn! csA0
  let frail1 := ((t1.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "FRAIL_POWER")
  let t2 := enemyTurn! t1
  let l2 := (t2.findCreature 200).getD default
  let t3 := enemyTurn! t2
  let csA9 := runMonsterRoomEntry vanillaEffectEnv (mkState [mkPlayer] [mkAlly] [mkEnemy 200 "LOUSE_PROGENITOR" 140 140] 9)
  let t2A9 := enemyTurn! (enemyTurn! csA9)
  let l2A9 := (t2A9.findCreature 200).getD default
  curledBlk && playerHp t1 == 71 && frail1 == 2 && l2.block == 14 &&
    l2.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 5 && playerHp t3 == 52 &&
    l2A9.block == 18 && l2A9.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 7

private def myteTest : Bool :=
  let csFirst := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "MYTE" 65 65 "INIT_MOVE" "first"] 9
  let t1 := enemyTurn! csFirst -- TOXIC_MOVE -> 2 TOXIC in hand (no draw: stays in hand on Turn 1)
  let handTox := countHandModel t1 1 "TOXIC"
  let t2 := enemyTurn! t1      -- BITE_MOVE -> 15 dmg (A9), Toxic in hand triggers 5 dmg end-of-turn?
  -- Wait: TOXIC_POWER triggers at player Turn 2 end! So hand has 2 TOXIC on Turn 2 -> 5*2 = 10 self dmg + 15 Bite = 25
  let t3 := enemyTurn! t2      -- SUCK_MOVE -> 6 dmg + 3 Str (A9)
  let str3 := ((t3.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  -- Slot "second" opens with SUCK_MOVE directly
  let csSecond := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "MYTE" 62 62 "INIT_MOVE" "second"]
  let tSec := enemyTurn! csSecond
  let secMove := (((tSec.findCreature 200).getD default).monster.getD default).currentMoveId
  handTox == 2 && playerHp t2 == 55 && str3 == 3 && secMove == "SUCK_MOVE" && playerHp tSec == 76

private def ovicopterTest : Bool :=
  let ovi0 := mkEnemy 200 "OVICOPTER" 128 128 "" "ovicopter"
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    { mkState [mkPlayer] [mkAlly] [ovi0] with encounterSlots := vanillaEncounterSlots "OVICOPTER_NORMAL" }
  -- Egg slots are allocated from the back, but turns run from the front.
  let t1 := enemyTurn! cs0
  let eggs := t1.enemies.filter (·.modelId == ModelId.mkMonster "TOUGH_EGG")
  let slots := eggs.filterMap (·.monster.map (·.slotName))
  let eggsReady := eggs.all fun e =>
    e.hasPower (ModelId.mkPower "MINION_POWER") &&
      e.getPowerAmount (ModelId.mkPower "HATCH_POWER") == 1
  let stone := cs0.updatePlayer 1 fun p => { p with relics := [{ modelId := ModelId.mkRelic "PHILOSOPHERS_STONE" }] }
  let spawned := (enemyTurn! stone).enemies.filter (·.modelId == ModelId.mkMonster "TOUGH_EGG")
  -- Turn 2: SMASH_MOVE (16 dmg) + 3 eggs hatch (still 4 enemies alive!)
  let t2 := enemyTurn! t1
  -- Turn 3: TENDERIZER_MOVE (7 dmg + Vuln 2) + 3 hatchlings NIBBLE (4*3 = 12)
  let t3 := enemyTurn! t2
  -- Turn 4: 4 living enemies (> 3) -> SUMMON_BRANCH_STATE chooses NUTRITIONAL_PASTE_MOVE (+3 Str)
  let t4 := enemyTurn! t3
  let m4 := (((t4.findCreature 200).getD default).monster.getD default).currentMoveId
  let str4 := ((t4.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  -- Killing the same eggs before vs. after the fourth intent is published
  -- must change only the former branch.
  let prune := fun (cs : CombatState) =>
    (eggs.take 2).foldl (fun s e => (kill s (vanillaBehaviorRegistry s) e.id true).1) cs
  let locked := enemyTurn! (prune t3)
  let announced := enemyTurn! (prune t2)
  let laid := enemyTurn! announced
  eggs.map (·.id) == [203, 202, 201] && slots == ["egg3", "egg4", "egg5"] && eggsReady &&
    spawned.map (·.id) == [203, 202, 201] && spawned.all (fun egg =>
      egg.powers.map (·.modelId.entry) == ["HATCH_POWER", "STRENGTH_POWER", "MINION_POWER"] &&
      (egg.getPower (ModelId.mkPower "MINION_POWER")).any (·.applierId == some 200)) &&
    playerHp t2 == 64 && playerHp t3 == 45 &&
    m4 == "NUTRITIONAL_PASTE_MOVE" && str4 == 3 &&
    (locked.findCreature 200).any (fun c => c.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 3) &&
    (announced.findCreature 200).any (fun c => c.monster.any (·.nextMoveId == "LAY_EGGS_MOVE")) &&
    laid.enemies.countP (·.modelId == ModelId.mkMonster "TOUGH_EGG") == 4

private def toughEggHatchTest : Bool :=
  let powers :=
    [ mkPow 1 200 "HATCH_POWER" 1
    , { mkPow 2 200 "MINION_POWER" 1 .buff .single with ownerIsSecondaryEnemy := true }
    , { mkPow 3 200 "IMPALED_POWER" 1 .debuff with instanceType := .instancedPerApplier }
    , mkPow 4 200 "VULNERABLE_POWER" 2 .debuff
    , mkPow 5 200 "POISON_POWER" 3 .debuff ]
  let egg := mkEnemy 200 "TOUGH_EGG" 15 19 "" "egg5" powers
  let anchor : Creature :=
    { id := 250, modelId := ModelId.mkMonster "BIG_DUMMY", side := .enemy, currentHp := 500, maxHp := 500 }
  let cs0 := mkState [mkPlayer] [mkAlly] [egg, anchor] 0 1234
  let t1 := enemyTurn! cs0 -- HATCH_MOVE
  let hatched := (t1.findCreature 200).getD default
  let keptOnly := hatched.hasPower (ModelId.mkPower "MINION_POWER") &&
    hatched.hasPower (ModelId.mkPower "IMPALED_POWER") &&
    !hatched.hasPower (ModelId.mkPower "HATCH_POWER") &&
    !hatched.hasPower (ModelId.mkPower "VULNERABLE_POWER") &&
    !hatched.hasPower (ModelId.mkPower "POISON_POWER")
  let hpRangeOk := hatched.maxHp ≥ 19 && hatched.maxHp ≤ 22 && hatched.currentHp == hatched.maxHp
  let nicheAdvanced := (t1.nicheRng.map (·.counter)) != (cs0.nicheRng.map (·.counter))
  let t2 := enemyTurn! t1 -- NIBBLE_MOVE (4 dmg A0)
  keptOnly && hpRangeOk && nicheAdvanced && playerHp t2 == 76

private def theObscuraAndParafrightTest : Bool :=
  let obs := mkEnemy 200 "THE_OBSCURA" 123 123 "" "obscura"
  let cs0 := { mkState [mkPlayer] [mkAlly] [obs] with encounterSlots := vanillaEncounterSlots "THE_OBSCURA_NORMAL" }
  let t1 := enemyTurn! cs0 -- ILLUSION_MOVE spawns PARAFRIGHT
  let para? := t1.enemies.find? (·.modelId == ModelId.mkMonster "PARAFRIGHT")
  let paraOk := para?.any fun c =>
    c.maxHp == 21 && c.hasPower (ModelId.mkPower "ILLUSION_POWER") &&
      c.hasPower (ModelId.mkPower "MINION_POWER") &&
      c.monster.any (fun m => !m.shouldDisappearFromDoom && m.slotName == "illusion")
  -- Slam precedes the buff, so its first hit is 16, not 19.
  let tSail := enemyTurn! (t1.updateCreature 200 fun c =>
    { c with monster := c.monster.map fun m => { m with nextMoveId := "SAIL_MOVE" } })
  let strObs : Int := ((tSail.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let strPara : Int := (para?.bind (fun p => tSail.findCreature p.id)).elim (0 : Int)
    (·.getPowerAmount (ModelId.mkPower "STRENGTH_POWER"))
  -- Killing THE_OBSCURA wins combat despite living secondary PARAFRIGHT
  let csWin := (kill t1 (vanillaBehaviorRegistry t1) 200 false).1
  let (_, outcome) := checkWinCondition csWin (vanillaBehaviorRegistry csWin)
  paraOk && playerHp t1 == 80 && playerHp tSail == 64 &&
    strObs == (3 : Int) && strPara == (3 : Int) && outcome == .victory

private def slumberingBeetleDamageWakeupTest : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "STRIKE_IRONCLAD" 1 11, mkCard! "STRIKE_IRONCLAD" 1 12]
  let beetle0 := mkEnemy 200 "SLUMBERING_BEETLE" 86 86
  let cs0 := runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [beetle0])
  -- 3 Strikes deal unblocked damage (86 -> 80 -> 74 -> 68), waking Slumber 3 -> 0
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 (some 200)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 12 (some 200)
  let b3 := (r3.combat.findCreature 200).getD default
  let stunnedOk := !b3.hasPower (ModelId.mkPower "SLUMBER_POWER") &&
    b3.isStunned && b3.monster.any (fun m =>
      m.stunMoveId == some "WAKE_UP_MOVE" && m.stunFollowUp == some "ROLL_OUT_MOVE")
  -- Turn 1: stunned turn executes WAKE_UP_MOVE (strips PLATING_POWER, 0 dmg)
  let t1 := enemyTurn! r3.combat
  let b1 := (t1.findCreature 200).getD default
  let platingGone := !b1.hasPower (ModelId.mkPower "PLATING_POWER") && b1.block == 0
  -- Turn 2: ROLL_OUT_MOVE deals 16 dmg (A0) and applies +2 Str
  let t2 := enemyTurn! t1
  let str2 := ((t2.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  stunnedOk && platingGone && playerHp t1 == 80 && playerHp t2 == 64 && str2 == 2

private def slumberingBeetleNaturalWakeupTest : Bool :=
  let beetle0 := mkEnemy 200 "SLUMBERING_BEETLE" 89 89
  let entered := runMonsterRoomEntry vanillaEffectEnv (mkState [mkPlayer] [mkAlly] [beetle0] 9)
  let cs0 := prepareSideTurn entered (vanillaBehaviorRegistry entered) .player
  let initPlating := ((cs0.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "PLATING_POWER")
  let t1 := enemyTurn! cs0 -- SNORE 3 -> 2
  let t2 := enemyTurn! t1  -- SNORE 2 -> 1
  let t3 := enemyTurn! t2  -- SNORE 1 -> 0, natural wakeup removes PLATING_POWER immediately
  let b3 := (t3.findCreature 200).getD default
  let noStunOnT3 := !b3.hasPower (ModelId.mkPower "SLUMBER_POWER") &&
    !b3.hasPower (ModelId.mkPower "PLATING_POWER") && !b3.isStunned
  let t4 := enemyTurn! t3  -- Direct ROLL_OUT_MOVE (18 dmg A9) with zero stun turn
  let move4 := (((t4.findCreature 200).getD default).monster.getD default).currentMoveId
  initPlating == 18 && (cs0.findCreature 200).any (·.block == 18) &&
    playerHp t3 == 80 && noStunOnT3 && move4 == "ROLL_OUT_MOVE" && playerHp t4 == 62

private def spinyToadTest : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10]
  let toad0 := mkEnemy 200 "SPINY_TOAD" 118 118
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [toad0]
  let t1 := enemyTurn! cs0 -- PROTRUDING_SPIKES_MOVE (+5 Thorns)
  let rHit := execPlayCardHeadless vanillaEffectEnv t1 1 10 (some 200) -- player takes 5 Thorns dmg
  let t2 := enemyTurn! rHit.combat -- SPIKE_EXPLOSION_MOVE (23 dmg A0 + -5 Thorns removes THORNS_POWER)
  let thorns2 := ((t2.findCreature 200).getD default).hasPower (ModelId.mkPower "THORNS_POWER")
  let t3 := enemyTurn! t2 -- TONGUE_LASH_MOVE (17 dmg A0)
  let t4 := enemyTurn! t3 -- loops PROTRUDING_SPIKES_MOVE (+5 Thorns)
  let thorns4 := ((t4.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "THORNS_POWER")
  playerHp rHit.combat == 75 && playerHp t2 == 52 && !thorns2 &&
    playerHp t3 == 35 && thorns4 == 5

private def wireRoundtripStunMoveAndNicheTest : Bool :=
  let beetle := stunMonster (runMonsterRoomEntry vanillaEffectEnv
    (mkState [mkPlayer] [mkAlly] [mkEnemy 200 "SLUMBERING_BEETLE" 86 86]))
    200 "ROLL_OUT_MOVE" (some "WAKE_UP_MOVE")
  let wire := encodeCombatSnapshot beetle
  let json := Lean.ToJson.toJson wire
  match (Lean.FromJson.fromJson? json : Except String WireCombatSnapshot) >>= decodeCombatSnapshot with
  | .error _ => false
  | .ok decoded =>
      let bDec := (decoded.findCreature 200).getD default
      bDec.monster.any (fun m =>
        m.nextMoveId == "STUNNED" &&
        m.stunFollowUp == some "ROLL_OUT_MOVE" &&
        m.stunMoveId == some "WAKE_UP_MOVE") &&
      decoded.nicheRng == beetle.nicheRng

def allHiveWave3B1Tests : List (String × Bool) :=
  [ ("hive_3b1_bowlbug_rock_imbalanced_blocked_stuns_and_resets", bowlbugRockImbalancedTest)
  , ("hive_3b1_bowlbug_silk_spit_and_thrash_cycle", bowlbugSilkTest)
  , ("hive_3b1_chomper_artifact_clamp_and_screech_dazed", chomperTest)
  , ("hive_3b1_exoskeleton_hard_to_kill_slots_and_skitter_asc", exoskeletonTest)
  , ("hive_3b1_hunter_killer_tender_power_and_repeat_cap", hunterKillerTest)
  , ("hive_3b1_louse_progenitor_curl_up_multi_hit_and_cycle", louseProgenitorTest)
  , ("hive_3b1_myte_slot_init_toxic_and_suck_cycle", myteTest)
  , ("hive_3b1_ovicopter_lays_eggs_in_reverse_slots_and_paste_branch", ovicopterTest)
  , ("hive_3b1_tough_egg_hatches_strips_non_protected_powers_and_nibbles", toughEggHatchTest)
  , ("hive_3b1_the_obscura_and_parafright_illusion_and_wail", theObscuraAndParafrightTest)
  , ("hive_3b1_slumbering_beetle_damage_wakeup_stuns_then_strips_plating", slumberingBeetleDamageWakeupTest)
  , ("hive_3b1_slumbering_beetle_natural_turn_end_wakeup_skips_stun", slumberingBeetleNaturalWakeupTest)
  , ("hive_3b1_spiny_toad_thorns_cycle_and_removal", spinyToadTest)
  , ("hive_3b1_wire_roundtrip_stunMoveId_and_nicheRng", wireRoundtripStunMoveAndNicheTest)
  ]

end Sts2Tests.HiveWave3B1Tests
