/-
  Executable behavior tests covering Stage 2 Wave 2A:
  - 6 Overgrowth monster Powers (`TERRITORIAL`, `SLOW`, `RINGING`, `PLOW`, `INFESTED`, `ILLUSION`)
  - 10 Overgrowth normal/minion Monsters
-/
import Sts2Model

namespace Sts2Tests.OvergrowthWave2ATests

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

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (hp : Nat := 80) (maxHp : Nat := 80) :
    Creature :=
  { id := id
  , modelId := ModelId.mkCharacter "IRONCLAD"
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := maxHp }

private def mkEnemy (id : CreatureId := 200) (entry : String := "BIG_DUMMY") (hp : Nat := 80)
    (maxHp : Nat := 80) (initMove : String := "") (slotName : String := "")
    (powers : List PowerInstance := []) : Creature :=
  let mi : Option MonsterInfo :=
    if entry == "BIG_DUMMY" && initMove == "" then none
    else some { modelId := ModelId.mkMonster entry, currentMoveId := initMove, slotName := slotName }
  { id := id
  , modelId := ModelId.mkMonster entry
  , side := .enemy
  , currentHp := hp
  , maxHp := maxHp
  , powers := powers
  , monster := mi }

private def mkPow (instId : PowerInstanceId) (ownerId : CreatureId) (entry : String) (amt : Int)
    (pType : PowerType := .buff) (sType : PowerStackType := .counter)
    (data : InternalData := {}) : PowerInstance :=
  { instanceId := instId
  , modelId := ModelId.mkPower entry
  , ownerId := ownerId
  , powerType := pType
  , stackType := sType
  , allowNegative := entry == "STRENGTH_POWER"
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
  , nicheRng := some (Rng.ofSeed (seed + 7))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 3))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 4))
  , combatOrbsRng := some (Rng.ofSeed (seed + 5))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 6)) }

private def enemyTurn! (cs : CombatState) : CombatState :=
  match execEnemyTurnHeadless vanillaEffectEnv cs with
  | .ok (next, _, _, _, _) => next
  | .error _ => cs

private def powerTerritorial : Bool :=
  let terr := mkPow 1 200 "TERRITORIAL_POWER" 3 .buff .counter
  let cs0 := mkState [mkPlayer] [mkAlly] [mkEnemy 200 "AXE_RUBY_RAIDER" 80 80 "SWING_1" "" [terr]]
  match runSideTurnEndLifecycle cs0 (vanillaBehaviorRegistry cs0) .player with
  | .error _ => false
  | .ok (csPlayerEnd, _) =>
      let strAfterPlayer := ((csPlayerEnd.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
      let cs1 := enemyTurn! cs0
      let strAfterEnemy := ((cs1.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
      strAfterPlayer == 0 && strAfterEnemy == 3

private def powerSlow : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "BLUDGEON" 1 11]
  let draw := mkCard! "STRIKE_IRONCLAD" 1 12 ::
    (List.range 4 |>.map fun i => mkCard! "DEFEND_IRONCLAD" 1 (20 + i))
  let slow := mkPow 1 200 "SLOW_POWER" 1 .debuff .counter
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 5 1 hand draw] [mkAlly]
    [mkEnemy 200 "SNAPPING_JAXFRUIT" 200 200 "ENERGY_ORB_MOVE" "" [slow]]
  -- Play 1: Strike (6 dmg, increments Slow counter to 1)
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let hp1 := ((r1.combat.findCreature 200).getD default).currentHp
  -- Play 2: Bludgeon (floor(32 * 1.1) = 35 dmg, increments Slow counter to 2)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 (some 200)
  let hp2 := ((r2.combat.findCreature 200).getD default).currentHp
  -- Unpowered hit ignores Slow multiplier
  let reg2 := vanillaBehaviorRegistry r2.combat
  let (afterUnpow, _) := damageSingleTarget r2.combat reg2 200 (Dec.ofNat 10) DamageProps.nonCardUnpowered (some 101) none
  let hp3 := ((afterUnpow.findCreature 200).getD default).currentHp
  -- Enemy turn start resets Slow counter to 0 -> next Strike deals 6
  let csNext := enemyTurn! r2.combat
  let cntReset := (((csNext.findCreature 200).getD default).getPower (ModelId.mkPower "SLOW_POWER")).elim 99
    (·.internalData.getNatD InternalKey.slowCardsPlayed 0)
  let strike3 := (((csNext.findPlayer 1).bind (·.combatState)).getD default).piles.hand.find? (·.instanceId == 12)
  let hpBefore3 := ((csNext.findCreature 200).getD default).currentHp
  let r3 := match strike3 with
    | some c => execPlayCardHeadless vanillaEffectEnv csNext 1 c.instanceId (some 200)
    | none => { accepted := false, combat := csNext }
  let dmg3 := hpBefore3 - ((r3.combat.findCreature 200).getD default).currentHp
  hp1 == 194 && hp2 == 159 && hp3 == 149 && cntReset == 0 && dmg3 == 6

private def powerRinging : Bool :=
  let hand := [mkCard! "DEFEND_IRONCLAD" 1 10, mkCard! "STRIKE_IRONCLAD" 1 11]
  let draw := [mkCard! "ANGER" 1 12, mkCard! "POMMEL_STRIKE" 1 13, mkCard! "SHRUG_IT_OFF" 1 14,
    mkCard! "BODY_SLAM" 1 15, mkCard! "BASH" 1 16, mkCard! "HEADBUTT" 1 17]
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand draw] [mkAlly]
    [mkEnemy 200 "CROSSBOW_RUBY_RAIDER" 80 80 "RELOAD_MOVE"]
  let ringTmpl := mkGenPower "RINGING_POWER" .debuff .single .none false
  let (csRing, _) := applyPower cs0 (vanillaBehaviorRegistry cs0) ringTmpl 101 Dec.one (some 200)
  let allAfflicted := ((csRing.findPlayer 1).bind (·.combatState)).any fun pcs =>
    pcs.piles.allCards.all (·.affliction.any (·.modelId == ModelId.mkAffliction "RINGING"))
  -- Generating a fresh card mid-turn afflicts it with RINGING
  let shiv := mkCard! "SHIV" 1 50
  let csGen := finishGeneratedCard vanillaBehaviorRegistry csRing shiv (some 1) .hand .bottom
  let shivAfflicted := ((csGen.findPlayer 1).bind (·.combatState)).any fun pcs =>
    pcs.piles.hand.any fun c => c.instanceId == 50 && c.affliction.any (·.modelId == ModelId.mkAffliction "RINGING")
  -- Play 1st card (Defend): accepted; 2nd card (Strike): rejected by ShouldPlay
  let r1 := execPlayCardHeadless vanillaEffectEnv csGen 1 10 none
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 (some 200)
  -- After player turn end, Ringing removes itself and clears all Ringing afflictions
  let csNext := enemyTurn! r1.combat
  let ringRemoved := !((csNext.findCreature 101).getD default).hasPower (ModelId.mkPower "RINGING_POWER")
  let allCleared := ((csNext.findPlayer 1).bind (·.combatState)).any fun pcs =>
    pcs.piles.allCards.all (·.affliction.isNone)
  allAfflicted && shivAfflicted && r1.accepted && !r2.accepted && ringRemoved && allCleared

private def powerPlow : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "BLUDGEON" 1 11]
  let plow := mkPow 1 200 "PLOW_POWER" 150 .debuff .counter
  let permStr := mkPow 2 200 "STRENGTH_POWER" 4 .buff .counter
  let tempStr := mkPow 3 200 "FLEX_POTION_POWER" 3 .buff .counter
  let beast := mkEnemy 200 "CEREMONIAL_BEAST" 160 252 "PLOW_MOVE" "" [plow, permStr, tempStr]
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 6 1 hand] [mkAlly] [beast]
  -- Hit 1 (6 dmg -> 154 > 150): Plow does not trigger
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let c1 := (r1.combat.findCreature 200).getD default
  -- Hit 2 (Bludgeon 32 dmg -> 122 <= 150): Plow stuns beast & strips all Strength/Plow powers
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 (some 200)
  let c2 := (r2.combat.findCreature 200).getD default
  !c1.isStunned && c1.hasPower (ModelId.mkPower "PLOW_POWER") &&
    c2.currentHp == 122 && c2.isStunned &&
    (c2.monster.bind (·.stunFollowUp)) == some "BEAST_CRY_MOVE" &&
    !c2.hasPower (ModelId.mkPower "PLOW_POWER") &&
    !c2.hasPower (ModelId.mkPower "STRENGTH_POWER") &&
    !c2.hasPower (ModelId.mkPower "FLEX_POTION_POWER")

private def powerInfested : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10]
  let inf := mkPow 1 200 "INFESTED_POWER" 1 .buff .single
  let parent := mkEnemy 200 "BIG_DUMMY" 6 100 "" "" [inf]
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [parent]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let wrigglers := r1.combat.enemies.filter fun c => c.modelId == ModelId.mkMonster "WRIGGLER" && c.isAlive
  let parentRemoved := (r1.combat.findCreature 200).isNone
  let slotsOk := wrigglers.map (fun c => (c.monster.map (·.slotName)).getD "") ==
    ["wriggler1", "wriggler2", "wriggler3", "wriggler4"]
  let hpBoundsOk := wrigglers.all (fun c => 17 ≤ c.maxHp && c.maxHp ≤ 21 &&
    c.monster.any (fun m => m.currentMoveId == "SPAWNED_MOVE" && !m.spawnedThisTurn))
  -- On next enemy turn, SPAWNED_MOVE is a stunned no-op (player takes 0 damage)
  let csAfterTurn := enemyTurn! r1.combat
  let hpAfterSpawnTurn := ((csAfterTurn.findCreature 101).getD default).currentHp
  -- Killing all 4 Wrigglers ends combat in victory
  let regEnd := vanillaBehaviorRegistry csAfterTurn
  let csKilled := wrigglers.foldl (fun s w => (kill s regEnd w.id true).1) csAfterTurn
  let (_, outcome) := checkWinCondition csKilled (vanillaBehaviorRegistry csKilled)
  r1.outcome == .ongoing && r1.combat.isInProgress &&
    parentRemoved && wrigglers.map (·.id) == [201, 202, 203, 204] && slotsOk && hpBoundsOk &&
    r1.combat.nicheRng.any (·.counter == 4) && r1.combat.rng == cs0.rng &&
    (wrigglers.map (·.maxHp)).eraseDups.length == 4 &&
    hpAfterSpawnTurn == 80 && outcome == .victory

private def powerIllusion : Bool :=
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10]
  let boss := mkEnemy 200 "VANTOM" 150 150 "INK_BLOT_MOVE"
  let minionRaw := mkEnemy 201 "FAT_GREMLIN" 6 20 "SPAWNED_MOVE" ""
    [ mkPow 2 201 "STRENGTH_POWER" 2 .buff .counter
    , mkPow 3 201 "VULNERABLE_POWER" 3 .debuff .counter ]
  let cs0 := mkState [mkPlayer 1 101 "IRONCLAD" 3 1 hand] [mkAlly] [boss, minionRaw]
  let illTmpl := mkGenPower "ILLUSION_POWER" .buff .single .none false
  let (csIll, _) := applyPower cs0 (vanillaBehaviorRegistry cs0) illTmpl 201 Dec.one (some 201)
  let hasMinionAfterApply := ((csIll.findCreature 201).getD default).hasPower (ModelId.mkPower "MINION_POWER")
  -- Kill illusion minion -> enters REVIVE_MOVE, keeps Strength & Illusion, removes Vulnerable, unhittable
  let rKill := execPlayCardHeadless vanillaEffectEnv csIll 1 10 (some 201)
  let deadMinion := (rKill.combat.findCreature 201).getD default
  let (_, blockedPow) := applyPower rKill.combat (vanillaBehaviorRegistry rKill.combat)
    (mkWeakPower 2) 201 (Dec.ofNat 2) (some 101)
  -- Enemy turn executes REVIVE_MOVE -> heals back to full HP (20), clears illusionReviving
  let csRevived := enemyTurn! rKill.combat
  let liveMinion := (csRevived.findCreature 201).getD default
  let canHitAfterRevive := applyPower csRevived (vanillaBehaviorRegistry csRevived)
    (mkWeakPower 2) 201 (Dec.ofNat 2) (some 101) |>.2.isSome
  hasMinionAfterApply && rKill.outcome == .ongoing &&
    deadMinion.currentHp == 0 &&
    deadMinion.hasPower (ModelId.mkPower "ILLUSION_POWER") &&
    deadMinion.hasPower (ModelId.mkPower "STRENGTH_POWER") &&
    !deadMinion.hasPower (ModelId.mkPower "VULNERABLE_POWER") &&
    (deadMinion.monster.bind (·.nextMoveId == "REVIVE_MOVE")) == some true &&
    blockedPow.isNone &&
    liveMinion.currentHp == 20 && canHitAfterRevive && csRevived.actingCreatures.isEmpty &&
    liveMinion.monster.any (fun mi => mi.currentMoveId == "REVIVE_MOVE" &&
      mi.nextMoveId == "SPAWNED_MOVE" && mi.stateLog.getLast? == some "SPAWNED_MOVE" && mi.stunFollowUp.isNone)

private def illusionProtectsOtherOwner : Bool :=
  let aim := mkPow 1 101 "AIM_POWER" 6
  let strength := mkPow 2 101 "STRENGTH_POWER" (-2)
  let temporary := mkPow 3 101 "DARK_SHACKLES_POWER" 2 .debuff
  let ally := { mkAlly with powers := [aim, mkPow 4 101 "WEAK_POWER" 2 .debuff, strength, temporary] }
  let die (powers : List PowerInstance) :=
    let cs := mkState [mkPlayer] [ally] [mkEnemy 200 "BIG_DUMMY" 80 80 "" "" powers]
    ((kill cs (vanillaBehaviorRegistry cs) 101).1.findCreature 101).map (·.powers)
  die [mkPow 5 200 "ILLUSION_POWER" 1 .buff .single] == some [aim, strength, temporary] &&
    die [] == some []

private def monsterCrossbowRubyRaider : Bool :=
  let m0 := mkEnemy 200 "CROSSBOW_RUBY_RAIDER" 20 20 "RELOAD_MOVE"
  let cs0 := mkState [mkPlayer] [mkAlly] [m0]
  let cs1 := enemyTurn! cs0
  let blk1 := ((cs1.findCreature 200).getD default).block
  let hp1 := ((cs1.findCreature 101).getD default).currentHp
  let cs2 := enemyTurn! cs1
  let hp2 := ((cs2.findCreature 101).getD default).currentHp
  let cs3 := enemyTurn! cs2
  let blk3 := ((cs3.findCreature 200).getD default).block
  -- Check Ascension 9 damage (16 instead of 14)
  let csA9 := enemyTurn! (enemyTurn! (mkState [mkPlayer] [mkAlly] [m0] 9))
  let hpA9 := ((csA9.findCreature 101).getD default).currentHp
  blk1 == 3 && hp1 == 80 && hp2 == 66 && blk3 == 3 && hpA9 == 64

private def monsterTrackerRubyRaider : Bool :=
  let m0 := mkEnemy 200 "TRACKER_RUBY_RAIDER" 24 24 "TRACK_MOVE"
  let cs1 := enemyTurn! (mkState [mkPlayer] [mkAlly] [m0])
  let frail := ((cs1.findCreature 101).getD default).getPowerAmount (ModelId.mkPower "FRAIL_POWER")
  let cs2 := enemyTurn! cs1
  let dmgA0 := 80 - ((cs2.findCreature 101).getD default).currentHp
  let csA9 := enemyTurn! (enemyTurn! (mkState [mkPlayer] [mkAlly] [m0] 9))
  let dmgA9 := 80 - ((csA9.findCreature 101).getD default).currentHp
  frail == 2 && dmgA0 == 8 && dmgA9 == 9

private def monsterLeafSlimeS : Bool := Id.run do
  let m0 := mkEnemy 200 "LEAF_SLIME_S" 14 14 ""
  let initial := mkState [mkPlayer] [mkAlly] [m0]
  let .error "missing MonsterAi stream" :=
    prepareEnemyIntents vanillaEffectEnv { initial with monsterAiRng := none } | return false
  let .ok opening := prepareEnemyIntents vanillaEffectEnv initial | return false
  let .ok again := prepareEnemyIntents vanillaEffectEnv opening | return false
  let some plan := (opening.findCreature 200).bind (·.monster) | return false
  let cs1 := enemyTurn! again
  let cs2 := enemyTurn! cs1
  let cs3 := enemyTurn! cs2
  let m1 := (((cs1.findCreature 200).getD default).monster.getD default).currentMoveId
  let m2 := (((cs2.findCreature 200).getD default).monster.getD default).currentMoveId
  let m3 := (((cs3.findCreature 200).getD default).monster.getD default).currentMoveId
  let slimeds := ((cs3.findPlayer 1).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.allCards.countP (·.modelId == ModelId.mkCard "SLIMED")
  let hpLost := 80 - ((cs3.findCreature 101).getD default).currentHp
  return opening.monsterAiRng == initial.monsterAiRng.map (·.nextDouble.2) &&
    opening.rng == initial.rng && again.monsterAiRng == opening.monsterAiRng &&
    again.enemies == opening.enemies && plan.nextMoveId == m1 && plan.stateLog == [m1] &&
    plan.intendsToAttack == (m1 == "TACKLE_MOVE") &&
    cs1.monsterAiRng == opening.monsterAiRng.map (·.nextDouble.2) &&
    ((cs1.findCreature 200).bind (·.monster)).any (fun m =>
      m.stateLog == [m1, m2] && m.nextMoveId == m2 && m.intendsToAttack == (m2 == "TACKLE_MOVE")) &&
    m1 != m2 && m2 != m3 && (m1 == "TACKLE_MOVE" || m1 == "GOOP_MOVE") &&
    slimeds ≥ 1 && hpLost % 3 == 0 && hpLost ≥ 3

private def monsterLeafSlimeM : Bool :=
  let m0 := mkEnemy 200 "LEAF_SLIME_M" 34 34 "STICKY_SHOT"
  let cs1 := enemyTurn! (mkState [mkPlayer] [mkAlly] [m0])
  let slimed1 := ((cs1.findPlayer 1).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.allCards.countP (·.modelId == ModelId.mkCard "SLIMED")
  let cs2 := enemyTurn! cs1
  let dmg2 := 80 - ((cs2.findCreature 101).getD default).currentHp
  let cs3 := enemyTurn! cs2
  let slimed3 := ((cs3.findPlayer 1).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.allCards.countP (·.modelId == ModelId.mkCard "SLIMED")
  slimed1 == 2 && dmg2 == 8 && slimed3 == 4

private def monsterTwigSlimeM : Bool :=
  let m0 := mkEnemy 200 "TWIG_SLIME_M" 28 28 "STICKY_SHOT_MOVE"
  let cs1 := enemyTurn! (mkState [mkPlayer] [mkAlly] [m0])
  let slimed1 := ((cs1.findPlayer 1).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.allCards.countP (·.modelId == ModelId.mkCard "SLIMED")
  -- After STICKY_SHOT_MOVE, simulate 5 more enemy turns; never repeats POKEY_POUNCE_MOVE 3 times in a row nor STICKY_SHOT_MOVE twice in a row
  let cur := Id.run do
    let mut c := cs1
    for _ in [:5] do
      c := enemyTurn! c
    pure c
  let log := (((cur.findCreature 200).getD default).monster.getD default).stateLog
  let noTriplePounce := Id.run do
    let mut ok := true
    for i in [:log.length] do
      if log[i]? == some "POKEY_POUNCE_MOVE" && log[i + 1]? == some "POKEY_POUNCE_MOVE" &&
          log[i + 2]? == some "POKEY_POUNCE_MOVE" then
        ok := false
      if log[i]? == some "STICKY_SHOT_MOVE" && log[i + 1]? == some "STICKY_SHOT_MOVE" then
        ok := false
    pure ok
  slimed1 == 1 && log.length == 7 && noTriplePounce &&
    log.getLast? == ((cur.findCreature 200).bind (·.monster)).map (·.nextMoveId)

private def monsterFlyconid : Bool :=
  let m0 := mkEnemy 200 "FLYCONID" 48 48 ""
  let (firstMove, cur) := Id.run do
    let mut c := mkState [mkPlayer] [mkAlly] [m0]
    c := enemyTurn! c
    let fm := (((c.findCreature 200).getD default).monster.getD default).currentMoveId
    for _ in [:5] do
      c := enemyTurn! c
    pure (fm, c)
  let log := (((cur.findCreature 200).getD default).monster.getD default).stateLog
  -- Check cooldowns: VULNERABLE_SPORES (3) and FRAIL_SPORES (2) + no immediate repeats
  let constraintsOk := Id.run do
    let mut ok := true
    for i in [:log.length] do
      if log[i]? == log[i + 1]? then ok := false
      if log[i]? == some "VULNERABLE_SPORES_MOVE" then
        for d in [1, 2, 3] do
          if log[i + d]? == some "VULNERABLE_SPORES_MOVE" then ok := false
      if log[i]? == some "FRAIL_SPORES_MOVE" then
        for d in [1, 2] do
          if log[i + d]? == some "FRAIL_SPORES_MOVE" then ok := false
    pure ok
  (firstMove == "FRAIL_SPORES_MOVE" || firstMove == "SMASH_MOVE") &&
    log.length == 7 && constraintsOk &&
    log.getLast? == ((cur.findCreature 200).bind (·.monster)).map (·.nextMoveId)

private def monsterInklet : Bool :=
  let m0 := mkEnemy 200 "INKLET" 14 14 "JAB_MOVE"
  let cs0 := runMonsterRoomEntry vanillaEffectEnv (mkState [mkPlayer] [mkAlly] [m0])
  let hasSlippery := ((cs0.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "SLIPPERY_POWER") == 1
  let cs1 := enemyTurn! cs0
  let dmg1 := 80 - ((cs1.findCreature 101).getD default).currentHp
  let cs2 := enemyTurn! cs1
  let m2 := (((cs2.findCreature 200).getD default).monster.getD default).currentMoveId
  let dmg2 := (80 - dmg1) - ((cs2.findCreature 101).getD default).currentHp
  let cs3 := enemyTurn! cs2
  let m3 := (((cs3.findCreature 200).getD default).monster.getD default).currentMoveId
  hasSlippery && dmg1 == 3 &&
    ((m2 == "WHIRLWIND_MOVE" && dmg2 == 6) || (m2 == "PIERCING_GAZE_MOVE" && dmg2 == 10)) &&
    m3 == "JAB_MOVE"

private def monsterMawler : Bool :=
  let m0 := mkEnemy 200 "MAWLER" 72 72 "CLAW_MOVE"
  let (dmg1, cur) := Id.run do
    let mut c := mkState [mkPlayer] [mkAlly] [m0]
    c := enemyTurn! c
    let d1 := 80 - ((c.findCreature 101).getD default).currentHp
    for _ in [:5] do
      c := enemyTurn! c
    pure (d1, c)
  let log := (((cur.findCreature 200).getD default).monster.getD default).stateLog
  let roarCount := log.countP (· == "ROAR_MOVE")
  let noAdjacentSame := Id.run do
    let mut ok := true
    for i in [:log.length] do
      if log[i]? == log[i + 1]? then ok := false
    pure ok
  dmg1 == 8 && log.head? == some "CLAW_MOVE" && roarCount ≤ 1 && noAdjacentSame

private def monsterSnappingJaxfruit : Bool :=
  let m0 := mkEnemy 200 "SNAPPING_JAXFRUIT" 32 32 "ENERGY_ORB_MOVE"
  let cs1 := enemyTurn! (mkState [mkPlayer] [mkAlly] [m0])
  let hp1 := ((cs1.findCreature 101).getD default).currentHp
  let str1 := ((cs1.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let cs2 := enemyTurn! cs1
  let hp2 := ((cs2.findCreature 101).getD default).currentHp
  let str2 := ((cs2.findCreature 200).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  hp1 == 77 && str1 == 2 && hp2 == 72 && str2 == 4

private def monsterWriggler : Bool :=
  let w1 := mkEnemy 200 "WRIGGLER" 20 20 "" "wriggler1"
  let w2 := mkEnemy 201 "WRIGGLER" 20 20 "" "wriggler2"
  let cs1 := enemyTurn! (mkState [mkPlayer] [mkAlly] [w1, w2])
  let m1 := (((cs1.findCreature 200).getD default).monster.getD default).currentMoveId
  let m2 := (((cs1.findCreature 201).getD default).monster.getD default).currentMoveId
  let dmg1 := 80 - ((cs1.findCreature 101).getD default).currentHp
  let str2 := ((cs1.findCreature 201).getD default).getPowerAmount (ModelId.mkPower "STRENGTH_POWER")
  let inf1 := ((cs1.findPlayer 1).bind (·.combatState)).elim 0 fun pcs =>
    pcs.piles.allCards.countP (·.modelId == ModelId.mkCard "INFECTION")
  let cs2 := enemyTurn! cs1
  let m1b := (((cs2.findCreature 200).getD default).monster.getD default).currentMoveId
  let m2b := (((cs2.findCreature 201).getD default).monster.getD default).currentMoveId
  m1 == "NASTY_BITE_MOVE" && m2 == "WRIGGLE_MOVE" && dmg1 == 6 && str2 == 2 && inf1 == 1 &&
    m1b == "WRIGGLE_MOVE" && m2b == "NASTY_BITE_MOVE"

def allOvergrowthWave2ATests : List (String × Bool) :=
  [ ("power_territorial", powerTerritorial)
  , ("power_slow", powerSlow)
  , ("power_ringing", powerRinging)
  , ("power_plow", powerPlow)
  , ("power_infested", powerInfested)
  , ("power_illusion", powerIllusion)
  , ("illusion_other_owner_aim_temporary_and_signed_stat", illusionProtectsOtherOwner)
  , ("monster_crossbow_ruby_raider", monsterCrossbowRubyRaider)
  , ("monster_tracker_ruby_raider", monsterTrackerRubyRaider)
  , ("monster_leaf_slime_s", monsterLeafSlimeS)
  , ("monster_leaf_slime_m", monsterLeafSlimeM)
  , ("monster_twig_slime_m", monsterTwigSlimeM)
  , ("monster_flyconid", monsterFlyconid)
  , ("monster_inklet", monsterInklet)
  , ("monster_mawler", monsterMawler)
  , ("monster_snapping_jaxfruit", monsterSnappingJaxfruit)
  , ("monster_wriggler", monsterWriggler)
  ]

end Sts2Tests.OvergrowthWave2ATests
