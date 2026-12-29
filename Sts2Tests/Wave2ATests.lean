/-
  Executable scenario & regression suite covering Wave 2A shared primitives + 24 cards:
  - Self-Scaling (6): `RAMPAGE`, `CLAW`, `MAUL`, `GENETIC_ALGORITHM` (deck persist),
    `THE_SCYTHE` (deck persist), `KINGLY_PUNCH` (draw-triggered scaling)
  - Reactive Card Hooks (10): `STOMP`, `MIDNIGHT`, `BANSHEES_CRY`, `ROCKET_PUNCH`,
    `MELANCHOLY`, `MAKE_IT_SO`, `BOLAS`, `THRUMMING_HATCHET`, `BOUNCE`, `KINGLY_PUNCH`
  - Fatal + Run-Bound Fields (4): `FEED`, `HAND_OF_GREED` (+ `Expedition` gold persistence),
    `MY_SHINIES`, `THE_TOWER` (`totalFloors`)
  - Bulk Hand Transform & Intent / Stun / Debuff Spread (5): `PRIMAL_FORCE`, `COMPACT`,
    `GO_FOR_THE_EYES`, `WHISTLE`, `MISERY` (with `DARK_SHACKLES_POWER` anti-double-count)
-/
import Sts2Model
import Sts2Model.Run.Expedition
import Sts2Tests.Wave1Tests

namespace Sts2Tests.Wave2ATests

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
    (gold : Nat := 0) (hand : List CardInstance := []) (draw : List CardInstance := [])
    (discard : List CardInstance := []) (exhaust : List CardInstance := [])
    (deck : List CardInstance := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter "IRONCLAD"
  , baseMaxEnergy := energy
  , gold := gold
  , deck := deck
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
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
    (powers : List PowerInstance := []) (intendsAttack : Bool := false) : Creature :=
  { id := id
  , modelId := ModelId.mkMonster "BIG_DUMMY"
  , side := .enemy
  , currentHp := hp
  , maxHp := max hp 80
  , block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY", intendsToAttack := intendsAttack }
  , powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (totalFloors : Nat := 0) (seed : UInt64 := 4242) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , totalFloors := totalFloors
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , nextInstanceId := 500 }

private def findCreature (cs : CombatState) (id : CreatureId) : Creature :=
  (cs.findCreature id).getD default

private def playerState (cs : CombatState) (pid : PlayerId := 1) : PlayerCombatState :=
  ((cs.findPlayer pid).bind (·.combatState)).getD default

private def playerPiles (cs : CombatState) (pid : PlayerId := 1) : PlayerPiles :=
  (playerState cs pid).piles

private def cardCost (cs : CombatState) (card : CardInstance) : Nat :=
  (effectiveEnergyCost cs (vanillaEffectEnv.behaviorReg cs) card).toNat

private def checkWave2ACardsCoverage : Bool :=
  let wave2aIds :=
    [ "FEED", "MIDNIGHT", "PRIMAL_FORCE", "RAMPAGE", "STOMP"
    , "CLAW", "COMPACT", "GENETIC_ALGORITHM", "GO_FOR_THE_EYES", "ROCKET_PUNCH"
    , "BANSHEES_CRY", "MELANCHOLY", "MISERY", "THE_SCYTHE"
    , "KINGLY_PUNCH", "MAKE_IT_SO"
    , "BOUNCE"
    , "BOLAS", "HAND_OF_GREED", "MY_SHINIES", "THRUMMING_HATCHET"
    , "THE_TOWER"
    , "MAUL", "WHISTLE" ]
  let waveOk := wave2aIds.length == 24 && wave2aIds.all fun id =>
    (lookupCardDef id).any (·.onPlay.isSome)
  let strictOk := Sts2Tests.Wave1Tests.checkQuestAndKnowledgeCards
  waveOk && strictOk

private def checkSelfScalingWave2A : Bool :=
  -- 1. RAMPAGE: scales combat instance only, not deck (+5 base / +10 upgraded)
  let rampDeck := mkCard! "RAMPAGE" 1 99
  let rampCombat := { mkCard! "RAMPAGE" 1 10 with deckVersionId := some 99 }
  let rampUp := { mkCard! "RAMPAGE" 1 11 true with deckVersionId := some 98 }
  let csRamp := mkState [mkPlayer 1 101 6 0 [rampCombat, rampUp] [] [] [] [rampDeck]] [mkAlly 101 1] [mkEnemy 200 80]
  let rRamp1 := execPlayCardHeadless vanillaEffectEnv csRamp 1 10 (some 200)
  let inDiscard := (playerPiles rRamp1.combat).discard.find? (·.instanceId == 10)
  let deckCopy := (rRamp1.combat.findPlayer 1).bind (·.deck.find? (·.instanceId == 99))
  let rRampUp := execPlayCardHeadless vanillaEffectEnv rRamp1.combat 1 11 (some 200)
  let upDiscard := (playerPiles rRampUp.combat).discard.find? (·.instanceId == 11)
  let rampOk := rRamp1.accepted && rRampUp.accepted &&
    (findCreature rRamp1.combat 200).currentHp == 70 &&
    inDiscard.any (·.baseDamage == Dec.ofInt 15) &&
    deckCopy.any (·.baseDamage == Dec.ofInt 10) &&
    (findCreature rRampUp.combat 200).currentHp == 60 &&
    upDiscard.any (·.baseDamage == Dec.ofInt 20)
  -- 2. CLAW & MAUL: buff all own matching cards in combat piles (+2 base / +3 upgraded); MAUL hits 2x
  let claw1 := mkCard! "CLAW" 1 10
  let claw2 := mkCard! "CLAW" 1 11 true
  let csClaw := mkState [mkPlayer 1 101 6 0 [claw1] [] [claw2]] [mkAlly 101 1] [mkEnemy 200 80]
  let rClaw1 := execPlayCardHeadless vanillaEffectEnv csClaw 1 10 (some 200)
  let claw1After := (playerPiles rClaw1.combat).discard.find? (·.instanceId == 10)
  let claw2After := (playerPiles rClaw1.combat).discard.find? (·.instanceId == 11)
  let clawOk := rClaw1.accepted && (findCreature rClaw1.combat 200).currentHp == 77 &&
    claw1After.any (·.baseDamage == Dec.ofInt 5) &&
    claw2After.any (·.baseDamage == Dec.ofInt 6)
  let maul1 := mkCard! "MAUL" 1 10 true
  let maul2 := mkCard! "MAUL" 1 11
  let csMaul := mkState [mkPlayer 1 101 6 0 [maul1, maul2]] [mkAlly 101 1] [mkEnemy 200 80]
  let rMaul1 := execPlayCardHeadless vanillaEffectEnv csMaul 1 10 (some 200)
  let rMaul2 := execPlayCardHeadless vanillaEffectEnv rMaul1.combat 1 11 (some 200)
  let maulOk := rMaul1.accepted && rMaul2.accepted &&
    (findCreature rMaul1.combat 200).currentHp == 68 && -- 6 * 2 = 12
    (findCreature rMaul2.combat 200).currentHp == 52 -- (5 + 3) * 2 = 16
  -- 3. GENETIC_ALGORITHM & THE_SCYTHE: exhaust + update both combat & deck version
  let genDeck := mkCard! "GENETIC_ALGORITHM" 1 99 true
  let genCombat := { mkCard! "GENETIC_ALGORITHM" 1 10 true with deckVersionId := some 99 }
  let scytheDeck := mkCard! "THE_SCYTHE" 1 98
  let scytheCombat := { mkCard! "THE_SCYTHE" 1 11 with deckVersionId := some 98 }
  let csPersist := mkState
    [mkPlayer 1 101 6 0 [genCombat, scytheCombat] [] [] [] [genDeck, scytheDeck]]
    [mkAlly 101 1] [mkEnemy 200 80]
  let rGen := execPlayCardHeadless vanillaEffectEnv csPersist 1 10 none
  let rScythe := execPlayCardHeadless vanillaEffectEnv rGen.combat 1 11 (some 200)
  let genExh := (playerPiles rScythe.combat).exhaust.find? (·.instanceId == 10)
  let genDeckAfter := (rScythe.combat.findPlayer 1).bind (·.deck.find? (·.instanceId == 99))
  let scytheExh := (playerPiles rScythe.combat).exhaust.find? (·.instanceId == 11)
  let scytheDeckAfter := (rScythe.combat.findPlayer 1).bind (·.deck.find? (·.instanceId == 98))
  let persistOk := rGen.accepted && rScythe.accepted &&
    (findCreature rGen.combat 101).block == 1 &&
    genExh.any (·.baseBlock == Dec.ofInt 5) &&
    genDeckAfter.any (·.baseBlock == Dec.ofInt 5) &&
    (findCreature rScythe.combat 200).currentHp == 67 &&
    scytheExh.any (·.baseDamage == Dec.ofInt 18) &&
    scytheDeckAfter.any (·.baseDamage == Dec.ofInt 18)
  -- 4. KINGLY_PUNCH: drawing increases baseDamage by 4 (+6 upgraded)
  let pommel := mkCard! "POMMEL_STRIKE" 1 10
  let kp := mkCard! "KINGLY_PUNCH" 1 11 true
  let csKp := mkState [mkPlayer 1 101 6 0 [pommel] [kp]] [mkAlly 101 1] [mkEnemy 200 80]
  let rDraw := execPlayCardHeadless vanillaEffectEnv csKp 1 10 (some 200)
  let rKp := execPlayCardHeadless vanillaEffectEnv rDraw.combat 1 11 (some 200)
  let kpOk := rDraw.accepted && rKp.accepted &&
    (findCreature rDraw.combat 200).currentHp == 71 &&
    (findCreature rKp.combat 200).currentHp == 55 -- 71 - (10 + 6) = 55
  rampOk && clawOk && maulOk && persistOk && kpOk

private def hexedPlayHistory : Bool := Id.run do
  let hand := [mkCard! "SURVIVOR" 1 10, mkCard! "STRIKE_NECROBINDER" 1 11,
               mkCard! "PULL_FROM_BELOW" 1 12, mkCard! "DEFEND_NECROBINDER" 1 13, mkCard! "BANSHEES_CRY" 1 15]
  let teammate := mkPlayer 2 102 6 0 [mkCard! "BANSHEES_CRY" 2 16]
  let base := mkState [mkPlayer 1 101 6 0 hand, teammate] [mkAlly 101 1, mkAlly 102 2]
    [mkEnemy 200 6, mkEnemy 201 80]
  let cost := fun cs pid cid => ((playerPiles cs pid).findCard cid).map (cardCost cs)
  let hex := mkGenPower "HEX_POWER" .debuff .single .none false
  let (active, some applied) := applyPower base (vanillaBehaviorRegistry base) hex 101 (Dec.ofNat 2) (some 200)
    | return false
  let count := fun cs => HistoryCount.eval cs (some 1) .ownEtherealFinishes
  let (sync, true) := playCard active (vanillaBehaviorRegistry active) 1 13 | return false
  let waiting := execPlayCardHeadless vanillaEffectEnv active 1 10 none
  let some choice := waiting.pending | return false
  let .ok resumed := resumeCardPlay vanillaEffectEnv waiting.combat choice 0 [(1, choice.choiceId, .cards [13])] waiting.sync
    | return false
  -- Isolate the gap between recording a finished play and notifying Banshee's Cry.
  let some source := (playerPiles waiting.combat).play.find? (·.instanceId == 10) | return false
  let play : CardPlay := { cardId := 10, playerId := 1 }
  let (recorded, true) := finishCardSegment waiting.combat (vanillaBehaviorRegistry waiting.combat) play source
    | return false
  let cleared := removePowerCommand recorded (vanillaBehaviorRegistry recorded) 101 (·.instanceId == applied.instanceId)
  let .ok observed := dispatchAfterCardPlayed cleared (vanillaBehaviorRegistry cleared) source play | return false
  let late := finishGeneratedCard vanillaBehaviorRegistry observed (mkCard! "BANSHEES_CRY" 1 17) (some 1) .hand .bottom
  -- Lethal Strike removes Hex before its own finish; Survivor's earlier snapshot survives.
  let killed := execPlayCardHeadless vanillaEffectEnv resumed.combat 1 11 (some 200)
  let pull := execPlayCardHeadless vanillaEffectEnv killed.combat 1 12 (some 201)
  let generated := finishGeneratedCard vanillaBehaviorRegistry pull.combat (mkCard! "BANSHEES_CRY" 1 14)
    (some 1) .hand .bottom
  let some cry := (playerPiles generated).findCard 14 | return false
  let finishes := fun (r : HeadlessCardResult) => r.history.filterMap fun
    | .cardPlayFinished _ _ play ethereal => some (play.cardId, ethereal)
    | _ => none
  return count sync == 1 && count waiting.combat == 0 && (finishes waiting).isEmpty &&
    cost sync 1 15 == some 7 && cost waiting.combat 1 15 == some 9 &&
    cost resumed.combat 1 15 == some 7 && cost resumed.combat 2 16 == some 9 &&
    cost late 1 15 == some 9 && cost late 1 17 == some 7 && cost killed.combat 1 15 == some 7 &&
    finishes resumed == [(10, true)] && count resumed.combat == 1 &&
    finishes killed == [(11, false)] && !(findCreature killed.combat 101).hasPower (ModelId.mkPower "HEX_POWER") &&
    pull.accepted && count pull.combat == 1 && (findCreature pull.combat 201).currentHp == 75 &&
    cardCost generated cry == 7

-- A lethal spill publishes the owner first. A direct kill recursively kills a
-- living Osty before deactivation. Prepared's discard choice keeps the owner's
-- Melancholy observable until the play returns (CombatManager.cs:429–442,1307–1344).
private def melancholyDeath (mel : CardInstance) : Bool := Id.run do
  let pair := mkState [mkPlayer 1 101 (discard := [mel]), mkPlayer 2 102 (draw := [mkCard! "MELANCHOLY" 2 20])]
    [mkAlly 101 1 3, mkAlly 102 2] [mkEnemy 200]
  let (pets, _) := summonOsty pair (vanillaBehaviorRegistry pair) 1 (Dec.ofNat 2)
  let ready := pets.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [mkCard! "PREPARED" 1 11, mkCard! "STRIKE_NECROBINDER" 1 12],
               piles.draw := [mkCard! "DEFEND_NECROBINDER" 1 13] } }
  let paused := execPlayCardHeadless vanillaEffectEnv ready 1 11 none
  let some pick := paused.pending | return false
  let discounts := fun (cards : List CardInstance) =>
    cards.map fun c => (c.instanceId, c.energyCost.localModifiers.length)
  let check := fun (resolve : CombatState → CombatState) (count : Nat) => Id.run do
    let immediate := resolve pets
    let held := resolve paused.combat
    let .ok done := resumeCardPlay vanillaEffectEnv held pick 0 [(1, pick.choiceId, .cards [12])] paused.sync
      | return false
    return done.pending.isNone && discounts (playerPiles held 1).discard == [(10, count)] &&
      [immediate, held, done.combat].all (fun s =>
        s.playerIsDead 1 && (findOsty s 1).any Creature.isDead &&
        (s.findPlayer 1).any (!·.isActiveForHooks) && discounts (playerPiles s 2).allCards == [(20, 2)]) &&
      [immediate, done.combat].all (fun s =>
        ((s.findPlayer 1).bind (·.combatState)).any (·.piles == {}) && s.cardOrPotionOwners.isEmpty)
  let spill := fun s => (damageSingleTarget s (vanillaBehaviorRegistry s) 101 (Dec.ofNat 5)
    DamageProps.monsterMove (some 200) none).1
  let direct := fun s => (kill s (vanillaBehaviorRegistry s) 101 true).1
  return paused.accepted && check spill 1 && check direct 2

private def checkReactiveHooksWave2A : Bool :=
  -- 1. STOMP: beforeCardPlayed discount for turn, afterCardEnteredCombat on non-clone, expires after turn
  let strike1 := mkCard! "STRIKE_IRONCLAD" 1 10
  let strike2 := mkCard! "STRIKE_IRONCLAD" 1 11
  let stompHand := mkCard! "STOMP" 1 12
  let csStomp := mkState [mkPlayer 1 101 6 0 [strike1, strike2, stompHand]] [mkAlly 101 1] [mkEnemy 200 80]
  let rS1 := execPlayCardHeadless vanillaEffectEnv csStomp 1 10 (some 200)
  let stompInHand := ((playerPiles rS1.combat).hand.find? (·.instanceId == 12)).getD stompHand
  let rS2 := execPlayCardHeadless vanillaEffectEnv rS1.combat 1 11 (some 200)
  let newStomp := mkCard! "STOMP" 1 13
  let csGenStomp := finishGeneratedCard vanillaBehaviorRegistry rS2.combat newStomp (some 1) .hand .bottom
  let stompGenAfter := ((playerPiles csGenStomp).hand.find? (·.instanceId == 13)).getD newStomp
  let turnEnd := execEnemyTurnHeadless vanillaEffectEnv csGenStomp
  let stompNextTurn := (turnEnd.toOption.map (·.1)).bind fun cs =>
    (playerPiles cs).hand.find? (·.instanceId == 12) <|> (playerPiles cs).discard.find? (·.instanceId == 12)
  let stompOk := rS1.accepted && rS2.accepted &&
    cardCost rS1.combat stompInHand == 2 &&
    cardCost csGenStomp stompGenAfter == 1 &&
    stompNextTurn.any (fun c => cardCost (turnEnd.toOption.get!.1) c == 3)
  -- 2. MIDNIGHT: afterCardExhausted & afterCardEnteredCombat from exhaust count
  let mid := mkCard! "MIDNIGHT" 1 10
  let bootSeq := mkCard! "BOOT_SEQUENCE" 1 13 -- Exhaust skill (0 cost)
  let csMid := mkState [mkPlayer 1 101 6 0 [bootSeq, mid]] [mkAlly 101 1] [mkEnemy 200 80]
  let rEx1 := execPlayCardHeadless vanillaEffectEnv csMid 1 13 none
  let midAfter := ((playerPiles rEx1.combat).hand.find? (·.instanceId == 10)).getD mid
  let csMidGen := finishGeneratedCard vanillaBehaviorRegistry rEx1.combat (mkCard! "MIDNIGHT" 1 14) (some 1) .hand .bottom
  let midGenAfter := ((playerPiles csMidGen).hand.find? (·.instanceId == 14)).getD mid
  let midOk := rEx1.accepted && cardCost rEx1.combat midAfter == 11 && cardCost csMidGen midGenAfter == 11
  -- 3. BANSHEES_CRY: Ethereal card play discounts by 2; upgraded baseCost 7 & AoE 33
  let bc := mkCard! "BANSHEES_CRY" 1 10 true
  let ethAttack := (mkCard! "STRIKE_NECROBINDER" 1 11).addKeyword .ethereal
  let csBc := mkState [mkPlayer 1 101 6 0 [ethAttack, bc]] [mkAlly 101 1] [mkEnemy 200 80, mkEnemy 201 80]
  let rEth := execPlayCardHeadless vanillaEffectEnv csBc 1 11 (some 200)
  let bcDisc := ((playerPiles rEth.combat).hand.find? (·.instanceId == 10)).getD bc
  let rBcPlay := execPlayCardHeadless vanillaEffectEnv rEth.combat 1 10 none
  let bcOk := hexedPlayHistory && rEth.accepted && rBcPlay.accepted &&
    cardCost rEth.combat bcDisc == 5 &&
    (playerState rBcPlay.combat).energy == 0 &&
    (findCreature rBcPlay.combat 200).currentHp == 41 && -- 80 - 6 - 33 = 41
    (findCreature rBcPlay.combat 201).currentHp == 47
  -- 4. ROCKET_PUNCH: Status card generated by owner lowers cost by 1 until played; draws on play
  let rp := mkCard! "ROCKET_PUNCH" 1 10 true -- cost 2, 14 dmg, draw 2
  let boostAway := mkCard! "BOOST_AWAY" 1 11 -- cost 0, adds DAZED (Status) to discard pile
  let d1 := mkCard! "STRIKE_DEFECT" 1 20
  let d2 := mkCard! "STRIKE_DEFECT" 1 21
  let csRp := mkState [mkPlayer 1 101 1 0 [boostAway, rp] [d1, d2]] [mkAlly 101 1] [mkEnemy 200 80]
  let rBoost := execPlayCardHeadless vanillaEffectEnv csRp 1 11 none
  let rpCostReduced := ((playerPiles rBoost.combat).hand.find? (·.instanceId == 10)).getD rp
  let rRp := execPlayCardHeadless vanillaEffectEnv rBoost.combat 1 10 (some 200) -- costs 1 (remaining 1), draws 2
  let rpInDiscard := ((playerPiles rRp.combat).discard.find? (·.instanceId == 10)).getD rp
  -- The unupgraded 13 damage must finish before the draw count is read.
  let punch := fun hp =>
    let initial := mkState [mkPlayer 1 101 2 0 [rp] [d1, d2]] [mkAlly 101 1] [mkEnemy 200 hp, mkEnemy 201]
    let dampen := { (mkGenPower "DAMPEN_POWER" .debuff .none .none false) with
      internalData := InternalData.empty.setNatList InternalKey.dampenCasters [200] }
    let active := (applyPower initial (vanillaBehaviorRegistry initial) dampen 101 Dec.one (some 200)).1
    execPlayCardHeadless vanillaEffectEnv active 1 10 (some 200)
  let lethal := punch 13
  let survived := punch 14
  let rpOk := rBoost.accepted && rRp.accepted &&
    cardCost rBoost.combat rpCostReduced == 1 &&
    (findCreature rRp.combat 200).currentHp == 66 && -- 80 - 14 = 66
    (playerPiles rRp.combat).hand.length == 2 &&
    cardCost rRp.combat rpInDiscard == 2 &&
    lethal.accepted && (playerPiles lethal.combat).hand.map (·.instanceId) == [20, 21] &&
    (playerPiles lethal.combat).discard.any (fun c => c.instanceId == 10 && c.upgradeLevel == 1) &&
    survived.accepted && (findCreature survived.combat 200).currentHp == 1 &&
    (playerPiles survived.combat).hand.map (·.instanceId) == [20]
  -- 5. MELANCHOLY: reduces cost on confirmed death (`CreatureCmd.cs:635`: `wasRemovalPrevented: false`,
  --    even for Reattach segments where removal is skipped), and reduces again on next confirmed death
  let mel := mkCard! "MELANCHOLY" 1 10
  let reattachEnemy := mkEnemy 200 6 0 [mkPow 1 200 "REATTACH_POWER" 1 .buff .none]
  let realEnemy := mkEnemy 201 6 0
  let sReattach := mkCard! "STRIKE_NECROBINDER" 1 11
  let sReal := mkCard! "STRIKE_NECROBINDER" 1 12
  let csMel := mkState [mkPlayer 1 101 6 0 [mel, sReattach, sReal]] [mkAlly 101 1] [reattachEnemy, realEnemy]
  let rKillReattach := execPlayCardHeadless vanillaEffectEnv csMel 1 11 (some 200)
  let melAfterReattach := ((playerPiles rKillReattach.combat).hand.find? (·.instanceId == 10)).getD mel
  let rKillReal := execPlayCardHeadless vanillaEffectEnv rKillReattach.combat 1 12 (some 201)
  let melAfterReal := ((playerPiles rKillReal.combat).hand.find? (·.instanceId == 10)).getD mel
  let melOk := rKillReattach.accepted && rKillReal.accepted &&
    cardCost rKillReattach.combat melAfterReattach == 2 &&
    cardCost rKillReal.combat melAfterReal == 1 && melancholyDeath mel
  -- 6. MAKE_IT_SO: returns from discard on 3rd Skill played this turn
  let mis := mkCard! "MAKE_IT_SO" 1 10
  let sk1 := mkCard! "DEFEND_REGENT" 1 11
  let sk2 := mkCard! "DEFEND_REGENT" 1 12
  let sk3 := mkCard! "DEFEND_REGENT" 1 13
  let csMis := mkState [mkPlayer 1 101 6 0 [sk1, sk2, sk3] [] [mis]] [mkAlly 101 1] [mkEnemy 200 80]
  let rSk1 := execPlayCardHeadless vanillaEffectEnv csMis 1 11 none
  let rSk2 := execPlayCardHeadless vanillaEffectEnv rSk1.combat 1 12 none
  let stillDiscard := (playerPiles rSk2.combat).discard.any (·.instanceId == 10)
  let rSk3 := execPlayCardHeadless vanillaEffectEnv rSk2.combat 1 13 none
  let movedHand := (playerPiles rSk3.combat).hand.any (·.instanceId == 10)
  let misOk := stillDiscard && movedHand
  -- 7. BOLAS / THRUMMING_HATCHET / BOUNCE: return to hand BeforeHandDraw on next turn
  let bolas := mkCard! "BOLAS" 1 10
  let hatchet := mkCard! "THRUMMING_HATCHET" 1 11
  let bounce := mkCard! "BOUNCE" 1 12 true
  let drawFill := (List.range 2).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (30 + i)
  let csRet := mkState [mkPlayer 1 101 6 0 [bolas, hatchet, bounce] drawFill] [mkAlly 101 1] [mkEnemy 200 80]
  let rB1 := execPlayCardHeadless vanillaEffectEnv csRet 1 10 (some 200)
  let rB2 := execPlayCardHeadless vanillaEffectEnv rB1.combat 1 11 (some 200)
  let rB3 := execPlayCardHeadless vanillaEffectEnv rB2.combat 1 12 none
  let turn2Res := execEnemyTurnHeadless vanillaEffectEnv rB3.combat
  let retOk := match turn2Res with
    | .error _ => false
    | .ok (csT2, _, _, _, _) =>
        let handIds := (playerPiles csT2).hand.map (·.instanceId)
        handIds.contains 10 && handIds.contains 11 && handIds.contains 12 &&
          (findCreature rB3.combat 101).getPowerAmount (ModelId.mkPower "STRETCH_POWER") == 11
  stompOk && midOk && bcOk && rpOk && melOk && misOk && retOk

private def checkFatalAndRunBoundWave2A : Bool :=
  -- 1. FEED: gains maxHp only on fatal hit when Fatal allowed
  let feedUp := mkCard! "FEED" 1 10 true
  let csFeedNonFatal := mkState [mkPlayer 1 101 3 0 [feedUp]] [mkAlly 101 1 70] [mkEnemy 200 80]
  let rNonFatal := execPlayCardHeadless vanillaEffectEnv csFeedNonFatal 1 10 (some 200)
  let feedMinion := mkEnemy 200 10 0 [mkPow 1 200 "MINION_POWER" 1 .buff .none]
  let rMinion := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 3 0 [mkCard! "FEED" 1 10]] [mkAlly 101 1 70] [feedMinion]) 1 10 (some 200)
  let rFatal := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 3 0 [mkCard! "FEED" 1 10 true]] [mkAlly 101 1 70] [mkEnemy 200 10]) 1 10 (some 200)
  let feedOk := rNonFatal.accepted && (findCreature rNonFatal.combat 101).maxHp == 70 &&
    rMinion.accepted && (findCreature rMinion.combat 101).maxHp == 70 &&
    rFatal.accepted && (findCreature rFatal.combat 101).maxHp == 74
  -- 2. HAND_OF_GREED + MY_SHINIES + THE_TOWER in combat
  let hog := mkCard! "HAND_OF_GREED" 1 10 true -- 25 dmg, 25 gold on kill
  let shinies := mkCard! "MY_SHINIES" 1 11 true -- 3 dmg x (1 + gold / 25) hits
  let tower := mkCard! "THE_TOWER" 1 12 true -- 2 * totalFloors
  let csRunCards := mkState
    [mkPlayer 1 101 6 35 [hog, shinies, tower]]
    [mkAlly 101 1] [mkEnemy 200 20, mkEnemy 201 80] (totalFloors := 7)
  let rHog := execPlayCardHeadless vanillaEffectEnv csRunCards 1 10 (some 200)
  let rShinies := execPlayCardHeadless vanillaEffectEnv rHog.combat 1 11 (some 201) -- gold 60 -> 3 hits x 3 = 9 -> 80 - 9 = 71
  let rTower := execPlayCardHeadless vanillaEffectEnv rShinies.combat 1 12 (some 201) -- 2*7=14 -> 71 - 14 = 57
  let runCardsOk := rHog.accepted && rShinies.accepted && rTower.accepted &&
    (rHog.combat.findPlayer 1).any (·.gold == 60) &&
    (findCreature rShinies.combat 201).currentHp == 71 &&
    (findCreature rTower.combat 201).currentHp == 57
  -- 3. Expedition integration: `totalFloors` & `gold` round-trip through combat victory
  let expCheck : Except String Bool := do
    let c0 : MapCoord := ⟨3, 0⟩
    let c1 : MapCoord := ⟨2, 1⟩
    let map : ActMap := { startPoint := c0, bossPoint := c1, points := [⟨c0, .monster, [c1]⟩, ⟨c1, .boss, []⟩] }
    let hogCard := mkCard! "HAND_OF_GREED" 1 1
    let towerCard := mkCard! "THE_TOWER" 1 2
    let exp0 : Expedition :=
      { currentHp := 70, maxHp := 70, actCount := 1
        nav :=
          { actMap := map, currentCoord := c0, unknownOdds := { monsterOdds := Dec.ofScaled 50 2 }
            runState :=
              { gold := 99
              , totalFloors := 4
              , players :=
                  [ { playerId := 1, creatureId := 101
                    , characterId := ModelId.mkCharacter "IRONCLAD"
                    , deck := [hogCard, towerCard] } ] } } }
    let s1 ← exp0.step vanillaEffectEnv (.enterPoint c0 .monster)
    let enemy : Creature := { id := 200, side := .enemy, modelId := ModelId.mkMonster "BIG_DUMMY", currentHp := 24, maxHp := 24 }
    let s2 ← s1.step vanillaEffectEnv (.startEncounter { id := ⟨"ENCOUNTER", "EXP_WAVE2A"⟩, enemies := [enemy], rewards := [] })
    let findHandId (s : Expedition) (entry : String) : Except String CardInstanceId := do
      let some pcs := s.combat.bind (·.findPlayer 1) |>.bind (·.combatState) | throw "missing pcs"
      let some c := pcs.piles.hand.find? (·.modelId == ModelId.mkCard entry) | throw s!"missing {entry}"
      return c.instanceId
    let s3 ← s2.step vanillaEffectEnv (.combatInput (.playCard (← findHandId s2 "THE_TOWER") (some 200))) -- 1 * 5 floors = 5 -> 19 HP left
    let towerRem := (s3.combat.bind (·.findCreature 200)).map (·.currentHp)
    let s4 ← s3.step vanillaEffectEnv (.combatInput (.playCard (← findHandId s3 "HAND_OF_GREED") (some 200))) -- kills 19 HP -> +20 gold
    return towerRem == some 19 && s4.phase == .rewards && s4.nav.runState.gold == 119
  feedOk && runCardsOk && expCheck.toOption == some true

private def checkTransformIntentStunMiseryWave2A : Bool := Id.run do
  -- 1. PRIMAL_FORCE+: transforms Attacks in hand to GIANT_ROCK+ while preserving Skills
  let pf := mkCard! "PRIMAL_FORCE" 1 10 true
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 11
  let d1 := mkCard! "DEFEND_IRONCLAD" 1 12
  let csPf := mkState [mkPlayer 1 101 6 0 [pf, s1, d1]] [mkAlly 101 1] [mkEnemy 200 80]
  let rPf := execPlayCardHeadless vanillaEffectEnv csPf 1 10 none
  let pfHand := (playerPiles rPf.combat).hand
  let pfOk := rPf.accepted && pfHand.length == 2 &&
    pfHand.any (fun c => c.modelId == ModelId.mkCard "GIANT_ROCK" && c.upgradeLevel == 1) &&
    pfHand.any (·.modelId == ModelId.mkCard "DEFEND_IRONCLAD")
  -- 2. COMPACT+: gains 7 block and transforms Statuses in hand to FUEL+
  let cmp := mkCard! "COMPACT" 1 10 true
  let dz := mkCard! "DAZED" 1 11
  let s2 := mkCard! "STRIKE_DEFECT" 1 12
  let csCmp := mkState [mkPlayer 1 101 6 0 [cmp, dz, s2]] [mkAlly 101 1] [mkEnemy 200 80]
  let rCmp := execPlayCardHeadless vanillaEffectEnv csCmp 1 10 none
  let cmpHand := (playerPiles rCmp.combat).hand
  let cmpOk := rCmp.accepted && (findCreature rCmp.combat 101).block == 7 &&
    cmpHand.any (fun c => c.modelId == ModelId.mkCard "FUEL" && c.upgradeLevel == 1) &&
    cmpHand.any (·.modelId == ModelId.mkCard "STRIKE_DEFECT")
  -- 3. GO_FOR_THE_EYES & WHISTLE: Weak iff intending attack & not stunned; Whistle stuns & skips move
  let gfte1 := mkCard! "GO_FOR_THE_EYES" 1 10 true
  let whistle := mkCard! "WHISTLE" 1 11
  let gfte2 := mkCard! "GO_FOR_THE_EYES" 1 12
  let mid := ModelId.mkMonster "DAMP_CULTIST"
  let eAtt := { mkEnemy 200 80 with
    modelId := mid, monster := some { modelId := mid, currentMoveId := "DARK_STRIKE_MOVE" } }
  let ePass := mkEnemy 201 80 0 [] false
  let raw := mkState [mkPlayer 1 101 6 0 [gfte1, whistle, gfte2]] [mkAlly 101 1] [eAtt, ePass]
  let .ok csEye := prepareEnemyIntents vanillaEffectEnv raw | return false
  let rE1 := execPlayCardHeadless vanillaEffectEnv csEye 1 10 (some 201) -- passive: no Weak
  let rE2 := execPlayCardHeadless vanillaEffectEnv rE1.combat 1 12 (some 200) -- intending attack: +1 Weak
  let rWhis := execPlayCardHeadless vanillaEffectEnv rE2.combat 1 11 (some 200) -- 33 dmg + stun
  let stunnedEnemy := findCreature rWhis.combat 200
  let stunTurn := execEnemyTurnHeadless vanillaEffectEnv rWhis.combat
  let eyeWhistleOk := rE1.accepted && rE2.accepted && rWhis.accepted &&
    (findCreature rE1.combat 201).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 0 &&
    (findCreature rE2.combat 200).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 1 &&
    stunnedEnemy.isStunned &&
    !(stunnedEnemy.monster.any (·.intendsToAttack)) &&
    match stunTurn with
    | .ok (csAfter, hist, _, _, _) =>
        hist.any (fun | .monsterPerformedMove _ _ 200 _ moveId _ => moveId == "STUNNED" | _ => false) &&
          !(findCreature csAfter 200).isStunned &&
          (findCreature csAfter 200).monster.any (fun m => m.nextMoveId == "DARK_STRIKE_MOVE" && m.intendsToAttack)
    | .error _ => false
  -- 4. MISERY: spreads debuffs to other enemies while compensating TemporaryStrength (`DARK_SHACKLES_POWER`)
  let misery := mkCard! "MISERY" 1 10 true -- 9 dmg
  let weakPow := mkPow 1 200 "WEAK_POWER" 2 .debuff .counter
  let shackles := mkPow 2 200 "DARK_SHACKLES_POWER" 4 .debuff .counter
  let negStr := mkPow 3 200 "STRENGTH_POWER" (-4) .buff .counter .none none true
  let posStr := mkPow 4 200 "VULNERABLE_POWER" 3 .debuff .counter
  let primary := mkEnemy 200 80 0 [weakPow, shackles, negStr, posStr]
  let secondary := mkEnemy 201 80 0 []
  let csMis := mkState [mkPlayer 1 101 3 0 [misery]] [mkAlly 101 1] [primary, secondary]
  let rMis := execPlayCardHeadless vanillaEffectEnv csMis 1 10 (some 200)
  let secAfter := findCreature rMis.combat 201
  let misOk := rMis.accepted &&
    (findCreature rMis.combat 200).currentHp == 67 && -- 9 * 1.5 (Vulnerable) = 13 dmg -> 80 - 13 = 67
    secAfter.getPowerAmount (ModelId.mkPower "WEAK_POWER") == 2 &&
    secAfter.getPowerAmount (ModelId.mkPower "VULNERABLE_POWER") == 3 &&
    secAfter.getPowerAmount (ModelId.mkPower "DARK_SHACKLES_POWER") == 4 &&
    secAfter.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == (-4)
  return pfOk && cmpOk && eyeWhistleOk && misOk

private def compactAndPrimalForceOrder : Bool := Id.run do
  let status := mkCard! "SADNESS" 1 11
  let strike := mkCard! "STRIKE_DEFECT" 1 12
  let play := fun hand => execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 hand] [mkAlly 101 1] [mkEnemy 200]) 1 10 none
  let compact := play [mkCard! "COMPACT" 1 10 true, status, { status with instanceId := 13 },
    strike, { status with instanceId := 14 }]
  let hand := (playerPiles compact.combat).hand
  let primal := play [mkCard! "PRIMAL_FORCE" 1 10, strike, { strike with instanceId := 13 }, status]
  return compact.accepted && hand.map (·.instanceId) == [501, 502, 500, 12] &&
    (hand.take 3).all (fun c => c.modelId.entry == "FUEL" && c.upgradeLevel == 1) &&
    compact.combat.enteredCardIds == #[500, 501, 502] && compact.combat.countGeneratedCards 1 == 3 &&
    primal.accepted && (playerPiles primal.combat).hand.map (·.instanceId) == [500, 501, 11]

def allWave2ATests : List (String × Bool) :=
  [ ("wave2a_strict_cards_24", checkWave2ACardsCoverage)
  , ("compact_live_removal_indices_vs_sequential_primal_force", compactAndPrimalForceOrder)
  , ("wave2a_self_scaling_6_cards", checkSelfScalingWave2A)
  , ("wave2a_reactive_hooks_10_cards", checkReactiveHooksWave2A)
  , ("wave2a_fatal_and_run_bound_4_cards", checkFatalAndRunBoundWave2A)
  , ("wave2a_transform_intent_stun_misery_5_cards", checkTransformIntentStunMiseryWave2A) ]

end Sts2Tests.Wave2ATests
