/-
  Executable scenario & regression suite covering Wave 2B shared primitives + 21 cards:
  - RNG Selection, Pile Movement & Random Orbs (10): `DRAIN_POWER`, `ANOINTED`,
    `THE_WORLD`, `PUNCH_OF_JOY`, `UPROAR`, `CATASTROPHE`, `THE_FOOL`, `BEAT_DOWN`,
    `CHAOS`, `THE_MAGICIAN`
  - Player Choice, Self-Transform After Play, Exhaust Scaling & Deck Removal (7):
    `SEEKER_STRIKE`, `KI_CHANT`, `DECISIONS_DECISIONS`, `MOURNING_BLOW`,
    `DRUM_OF_BATTLE`, `THRASH`, `DEPRECATED_CARD`
  - Special Curses & Play Restriction / Turn-End Hooks (4): `DEBT`, `ENTHRALLED`,
    `NORMALITY`, `REGRET`
  - Necrobinder `91/91` completion & strict `673/717` coverage (`44` unmodeled).
-/
import Sts2Model
import Sts2Model.Run.Expedition
import Sts2Tests.Wave1Tests

namespace Sts2Tests.Wave2BTests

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
    (stars : Nat := 0) (gold : Nat := 0) (hand : List CardInstance := [])
    (draw : List CardInstance := []) (discard : List CardInstance := [])
    (exhaust : List CardInstance := []) (deck : List CardInstance := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter "IRONCLAD"
  , baseMaxEnergy := energy
  , gold := gold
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
    (seed : UInt64 := 4242) (withOrbRng : Bool := true) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 2))
  , combatOrbsRng := if withOrbRng then some (Rng.ofSeed (seed + 3)) else none
  , nextInstanceId := 500 }

private def findCreature (cs : CombatState) (id : CreatureId) : Creature :=
  (cs.findCreature id).getD default

private def playerState (cs : CombatState) (pid : PlayerId := 1) : PlayerCombatState :=
  ((cs.findPlayer pid).bind (·.combatState)).getD default

private def playerPiles (cs : CombatState) (pid : PlayerId := 1) : PlayerPiles :=
  (playerState cs pid).piles

private def checkStrictCoverage673 : Bool :=
  let wave2bIds :=
    [ "DRUM_OF_BATTLE", "THRASH"
    , "CHAOS", "UPROAR"
    , "DRAIN_POWER"
    , "DECISIONS_DECISIONS"
    , "KI_CHANT", "MOURNING_BLOW", "PUNCH_OF_JOY"
    , "ANOINTED", "BEAT_DOWN", "CATASTROPHE", "SEEKER_STRIKE"
    , "THE_FOOL", "THE_MAGICIAN", "THE_WORLD"
    , "DEBT", "DEPRECATED_CARD", "ENTHRALLED", "NORMALITY", "REGRET" ]
  let modeled := (allCardDefs.filter (·.onPlay.isSome)).length ≥ 673
  let unmodeled := (allCardDefs.filter (·.onPlay.isNone)).length ≤ 44
  let necroFull := necrobinderCards.length == 91 && necrobinderCards.all (·.onPlay.isSome)
  let silentFull := silentCards.length == 91 && silentCards.all (·.onPlay.isSome)
  let waveOk := wave2bIds.length == 21 && wave2bIds.all fun id =>
    (lookupCardDef id).any (·.onPlay.isSome)
  let strictOk := Sts2Tests.Wave1Tests.checkQuestAndKnowledgeCards
  modeled && unmodeled && necroFull && silentFull && waveOk && strictOk

private def checkRngSelectionAndOrbsWave2B : Bool :=
  -- 1. DRAIN_POWER (completes Necrobinder 91/91): deals 12 dmg & upgrades 3 discard cards
  let dp := mkCard! "DRAIN_POWER" 1 10 true
  let disCards := [mkCard! "STRIKE_NECROBINDER" 1 20, mkCard! "DEFEND_NECROBINDER" 1 21, mkCard! "STRIKE_NECROBINDER" 1 22]
  let rDp := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [dp] [] disCards] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 (some 200)
  let dpOk := rDp.accepted && (findCreature rDp.combat 200).currentHp == 68 &&
    (playerPiles rDp.combat).discard.countP (fun c => c.instanceId ≥ 20 && c.upgradeLevel > 0) == 3
  -- 2. ANOINTED: moves all Rares from draw into hand (up to maxCardsInHand), ignores basics
  let ano := mkCard! "ANOINTED" 1 10
  let drawAno := [mkCard! "ADRENALINE" 1 20, mkCard! "STRIKE_SILENT" 1 21, mkCard! "AFTERIMAGE" 1 22]
  let rAno := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [ano] drawAno] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let anoOk := rAno.accepted &&
    (playerPiles rAno.combat).hand.length == 2 &&
    (playerPiles rAno.combat).draw.map (·.instanceId) == [21]
  -- 3. THE_WORLD+: moves up to 7 discard cards respecting maxCardsInHand (10)
  let world := mkCard! "THE_WORLD" 1 10 true
  let h8 := (List.range 8).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (20 + i)
  let d4 := (List.range 4).map fun i => mkCard! "DEFEND_IRONCLAD" 1 (30 + i)
  let rWorld := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 (world :: h8) [] d4] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let worldOk := rWorld.accepted && (playerPiles rWorld.combat).hand.length == 10 &&
    (playerPiles rWorld.combat).discard.length == 2
  -- 4. PUNCH_OF_JOY+: deals 16 dmg & transforms 2 random SADNESS in hand -> JOY
  let poj := mkCard! "PUNCH_OF_JOY" 1 10 true
  let sad1 := mkCard! "SADNESS" 1 20
  let sad2 := mkCard! "SADNESS" 1 21
  let rPoj := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [poj, sad1, sad2]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 (some 200)
  let pojHand := (playerPiles rPoj.combat).hand
  let pojOk := rPoj.accepted && (findCreature rPoj.combat 200).currentHp == 64 &&
    pojHand.countP (·.modelId == ModelId.mkCard "JOY") == 2 &&
    pojHand.countP (·.modelId == ModelId.mkCard "SADNESS") == 0
  -- 5. UPROAR & CATASTROPHE & THE_FOOL & BEAT_DOWN: deterministic random auto-play
  let uproar := mkCard! "UPROAR" 1 10 true -- 8*2 = 16, auto-plays playable attack from draw (+6 = 22)
  let unpAtt := (mkCard! "STRIKE_DEFECT" 1 20).addKeyword .unplayable
  let playAtt := mkCard! "STRIKE_DEFECT" 1 21
  let rUp := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [uproar] [unpAtt, playAtt]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 (some 200)
  let upOk := rUp.accepted && (findCreature rUp.combat 200).currentHp == 58 &&
    (playerPiles rUp.combat).discard.any (·.instanceId == 21)
  let cat := mkCard! "CATASTROPHE" 1 10 true -- auto-plays 3 from draw
  let catDraw := [mkCard! "DEFEND_DEFECT" 1 20, mkCard! "DEFEND_DEFECT" 1 21, mkCard! "DEFEND_DEFECT" 1 22]
  let rCat := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [cat] catDraw] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let lethal := fun card draw target => execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [card] draw] [mkAlly 101 1] [mkEnemy 200 5]) 1 10 target
  let picked := lethal uproar [playAtt] (some 200)
  let empty := lethal uproar [] (some 200)
  let repeated := lethal cat [playAtt] none
  let samples := fun (r : HeadlessCardResult) => r.combat.combatCardSelectionRng.map (·.counter)
  let catOk := rCat.accepted && (findCreature rCat.combat 101).block == 15 &&
    [picked, empty, repeated].all (fun r => r.outcome == .victory && r.error.isNone) &&
    (playerPiles picked.combat).draw.map (·.instanceId) == [21] &&
    samples picked == some 1 && samples empty == some 2 && samples repeated == some 5
  let fool := mkCard! "THE_FOOL" 1 10 -- auto-plays 2 from hand
  let foolHand := [mkCard! "DEFEND_DEFECT" 1 20, mkCard! "DEFEND_DEFECT" 1 21]
  let rFool := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 (fool :: foolHand)] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let foolOk := rFool.accepted && (findCreature rFool.combat 101).block == 10
  let bd := mkCard! "BEAT_DOWN" 1 10 true -- auto-plays up to 4 attacks from discard with random target
  let bdDis := [mkCard! "STRIKE_IRONCLAD" 1 20, mkCard! "STRIKE_IRONCLAD" 1 21, mkCard! "DEFEND_IRONCLAD" 1 22]
  let rBd := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [bd] [] bdDis] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let bdOk := rBd.accepted && (findCreature rBd.combat 200).currentHp == 68
  -- 6. CHAOS & THE_MAGICIAN: require combatOrbsRng & populate orbs
  let chaosNoRng := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [mkCard! "CHAOS" 1 10]] [mkAlly 101 1] [mkEnemy 200 80] (withOrbRng := false)) 1 10 none
  let chaosUp := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [mkCard! "CHAOS" 1 10 true]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let magUp := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [mkCard! "THE_MAGICIAN" 1 10 true]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let expCheck : Except String Bool := do
    let c0 : MapCoord := ⟨3, 0⟩
    let c1 : MapCoord := ⟨2, 1⟩
    let map : ActMap := { startPoint := c0, bossPoint := c1, points := [⟨c0, .monster, [c1]⟩, ⟨c1, .boss, []⟩] }
    let exp0 : Expedition :=
      { currentHp := 70, maxHp := 70, actCount := 1
        nav :=
          { actMap := map, currentCoord := c0, unknownOdds := { monsterOdds := Dec.ofScaled 50 2 }
          , runState :=
              { players :=
                  [ { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT"
                    , baseOrbSlots := 3, deck := [mkCard! "CHAOS" 1 1] } ] } } }
    let s1 ← exp0.step vanillaEffectEnv (.enterPoint c0 .monster)
    let s2 ← s1.step vanillaEffectEnv (.startEncounter { id := ⟨"ENCOUNTER", "EXP_ORB_RNG"⟩, enemies := [mkEnemy 200 40], rewards := [] })
    return s2.combat.any (·.combatOrbsRng.isSome)
  let orbOk := chaosNoRng.error == some "missing combat orb generation RNG" && chaosUp.accepted &&
    (playerState chaosUp.combat).orbQueue.orbs.length == 2 &&
    magUp.accepted && (playerState magUp.combat).orbQueue.capacity == 7 &&
    (playerState magUp.combat).orbQueue.orbs.length == 4 &&
    expCheck.toOption == some true
  dpOk && anoOk && worldOk && pojOk && upOk && catOk && foolOk && bdOk && orbOk

private def checkChoiceTransformExhaustWave2B : Bool :=
  -- 1. SEEKER_STRIKE: deals 12 dmg, pauses with 3 sampled draw options, moves picked card to hand
  let ss := mkCard! "SEEKER_STRIKE" 1 10 true
  let ssDraw := (List.range 5).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (20 + i)
  let rSs := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [ss] ssDraw] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 (some 200)
  -- Even no eligible cards reserve one slot, unless the preceding hit ended combat.
  let empty := fun hp => execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [ss]] [mkAlly 101 1] [mkEnemy 200 hp]) 1 10 (some 200)
  let nothing := empty 80
  let lethal := empty 1
  let ssOk := match rSs.pending with
    | some pend =>
        nothing.pending.isNone && nothing.error.isNone && nothing.sync.getChoiceId 1 == 1 &&
        nothing.sync.recordedChoices.isEmpty && lethal.outcome == .victory && lethal.sync.getChoiceId 1 == 0 &&
        pend.candidates.length == 3 &&
        let pick := pend.candidates.head!
        match resumeCardPlay vanillaEffectEnv rSs.combat pend 0 [(1, pend.choiceId, .cards [pick])] rSs.sync with
        | .ok res => res.accepted && (findCreature res.combat 200).currentHp == 68 &&
            (playerPiles res.combat).hand.any (·.instanceId == pick)
        | .error _ => false
    | none => false
  -- 2. KI_CHANT: preserves existing 2 draw cards at top, shuffles discard below, picks 1, discards rest (triggering Sly)
  let kc := mkCard! "KI_CHANT" 1 10
  let dTop1 := mkCard! "STRIKE_FOOL" 1 20
  let dTop2 := { mkCard! "DEFEND_FOOL" 1 21 with singleTurnSly := true }
  let dis1 := mkCard! "DEFEND_FOOL" 1 22
  let dis2 := mkCard! "STRIKE_FOOL" 1 23
  let rKc := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [kc] [dTop1, dTop2] [dis1, dis2]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let kcOk := match rKc.pending with
    | some pend =>
        pend.candidates.take 2 == [20, 21] && pend.candidates.length == 3 &&
        match resumeCardPlay vanillaEffectEnv rKc.combat pend 0 [(1, pend.choiceId, .cards [20])] rKc.sync with
        | .ok res => res.accepted &&
            (playerPiles res.combat).hand.any (·.instanceId == 20) &&
            (playerPiles res.combat).discard.any (·.instanceId == 21) &&
            (playerPiles res.combat).discard.any (·.instanceId == 23) &&
            (findCreature res.combat 101).block == 0
        | .error _ => false
    | none => false
  -- 3. DECISIONS_DECISIONS: spends 6 stars, draws 3, auto-plays chosen playable skill 3 times
  let dec := mkCard! "DECISIONS_DECISIONS" 1 10
  let decDraw := [mkCard! "DEFEND_REGENT" 1 20, mkCard! "STRIKE_REGENT" 1 21, mkCard! "DEFEND_REGENT" 1 22]
  let rDec := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 6 0 [dec] decDraw] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let decOk := match rDec.pending with
    | some pend =>
        pend.candidates.contains 20 && !pend.candidates.contains 21 &&
        match resumeCardPlay vanillaEffectEnv rDec.combat pend 0 [(1, pend.choiceId, .cards [20])] rDec.sync with
        | .ok res => res.accepted && (playerState res.combat).stars == 0 && (findCreature res.combat 101).block == 15
        | .error _ => false
    | none => false
  -- 4. MOURNING_BLOW+: deals 15 dmg, transforms into SADNESS after last play, returns SADNESS to hand
  let mb := mkCard! "MOURNING_BLOW" 1 10 true
  let rMb := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [mb]] [mkAlly 101 1] [mkEnemy 200 80]) 1 10 (some 200)
  let mbOk := rMb.accepted && (findCreature rMb.combat 200).currentHp == 65 &&
    (playerPiles rMb.combat).hand.any (·.modelId == ModelId.mkCard "SADNESS") &&
    !(playerPiles rMb.combat).discard.any (·.modelId == ModelId.mkCard "MOURNING_BLOW")
  -- 5. DRUM_OF_BATTLE+: draws 2 on play; exhausting grants 3 * playCount energy (playCount = 2 with baseReplayCount := 1)
  let drum := { mkCard! "DRUM_OF_BATTLE" 1 10 true with baseReplayCount := 1 }
  let dDraw := [mkCard! "STRIKE_IRONCLAD" 1 20, mkCard! "STRIKE_IRONCLAD" 1 21]
  let csDrumPlay := mkState [mkPlayer 1 101 2 0 0 [drum] dDraw] [mkAlly 101 1] [mkEnemy 200 80]
  let rDrumPlay := execPlayCardHeadless vanillaEffectEnv csDrumPlay 1 10 none
  let (csExh, exhOpt) := exhaustCard (mkState [mkPlayer 1 101 1 0 0 [drum]] [mkAlly 101 1] [mkEnemy 200 80])
    (vanillaBehaviorRegistry csDrumPlay) 1 10
  let drumOk := rDrumPlay.accepted && (playerPiles rDrumPlay.combat).hand.length == 2 &&
    exhOpt.isSome && (playerState csExh).energy == 7 -- 1 + 3*2 = 7
  -- 6. THRASH: 4*2 = 8 dmg, samples hand attack (Strike 6 + 3 Str = 9 dmg -> +9 baseDamage -> 13), exhausts Strike; 2nd play deals 13*2 = 26
  let thrash := mkCard! "THRASH" 1 10
  let hAtt := mkCard! "STRIKE_IRONCLAD" 1 20
  let csThrash := mkState
    [mkPlayer 1 101 6 0 0 [thrash, hAtt]]
    [mkAlly 101 1 70 0 [mkPow 1 101 "STRENGTH_POWER" 3 .buff .counter .none none true]]
    [mkEnemy 200 80]
  let rTh1 := execPlayCardHeadless vanillaEffectEnv csThrash 1 10 (some 200)
  let thrashDisc := ((playerPiles rTh1.combat).discard.find? (·.instanceId == 10)).getD thrash
  let thOk := rTh1.accepted && (findCreature rTh1.combat 200).currentHp == 66 && -- 80 - (4+3)*2 = 66
    (playerPiles rTh1.combat).exhaust.any (·.instanceId == 20) &&
    thrashDisc.baseDamage == Dec.ofInt 13 -- 4 + (6 + 3) = 13
  -- An Osty attack contributes its upgraded damage even when the player has no Osty.
  let ostyHand := [mkCard! "THRASH" 1 10 true, mkCard! "RIGHT_HAND_HAND" 1 20 true]
  let rOsty := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 2 0 0 ostyHand] [mkAlly] [mkEnemy]) 1 10 (some 200)
  let ostyOk := rOsty.accepted && (findCreature rOsty.combat 200).currentHp == 68 &&
    (playerPiles rOsty.combat).exhaust.any (·.instanceId == 20) &&
    (playerPiles rOsty.combat).discard.any (fun c => c.instanceId == 10 && c.baseDamage == Dec.ofInt 12)
  -- 7. DEPRECATED_CARD: draws 1 and removes deckVersionId from player's permanent deck
  let depDeck := mkCard! "DEPRECATED_CARD" 1 99
  let depCombat := { mkCard! "DEPRECATED_CARD" 1 10 with deckVersionId := some 99 }
  let rDep := execPlayCardHeadless vanillaEffectEnv
    (mkState [mkPlayer 1 101 6 0 0 [depCombat] [mkCard! "STRIKE_IRONCLAD" 1 20] [] [] [depDeck]]
      [mkAlly 101 1] [mkEnemy 200 80]) 1 10 none
  let depOk := rDep.accepted &&
    (playerPiles rDep.combat).hand.any (·.instanceId == 20) &&
    (rDep.combat.findPlayer 1).any (·.deck.isEmpty)
  ssOk && kcOk && decOk && mbOk && drumOk && thOk && ostyOk && depOk

private def checkSpecialCursesWave2B : Bool :=
  -- 1. DEBT: loses min 10 gold at turn end in hand
  let debt := mkCard! "DEBT" 1 10
  let csDebt25 := mkState [mkPlayer 1 101 6 0 25 [debt]] [mkAlly 101 1] [mkEnemy 200 80]
  let csDebt6 := mkState [mkPlayer 1 101 6 0 6 [debt]] [mkAlly 101 1] [mkEnemy 200 80]
  let debtOk := match execEnemyTurnHeadless vanillaEffectEnv csDebt25, execEnemyTurnHeadless vanillaEffectEnv csDebt6 with
    | .ok (cs25, _, _, _, _), .ok (cs6, _, _, _, _) =>
        (cs25.findPlayer 1).any (·.gold == 15) && (cs6.findPlayer 1).any (·.gold == 0)
    | _, _ => false
  -- 2. ENTHRALLED: blocks manual play of other cards while in hand; allows self & AutoPlay
  let enth := mkCard! "ENTHRALLED" 1 10
  let strike := mkCard! "STRIKE_IRONCLAD" 1 11
  let csEnth := mkState [mkPlayer 1 101 6 0 0 [enth, strike]] [mkAlly 101 1] [mkEnemy 200 80]
  let blockedOther := !(execPlayCardHeadless vanillaEffectEnv csEnth 1 11 (some 200)).accepted
  let manualDisallowed := !(shouldPlay csEnth (vanillaBehaviorRegistry csEnth) strike .none).1
  let autoAllowed := (shouldPlay csEnth (vanillaBehaviorRegistry csEnth) strike .default).1
  let selfOk := (execPlayCardHeadless vanillaEffectEnv csEnth 1 10 none).accepted
  let enthOk := blockedOther && manualDisallowed && autoAllowed && selfOk
  -- 3. NORMALITY: allows 3 card plays per turn while in hand, blocks 4th until next turn
  let norm := mkCard! "NORMALITY" 1 10
  let st1 := mkCard! "STRIKE_IRONCLAD" 1 11
  let st2 := mkCard! "STRIKE_IRONCLAD" 1 12
  let st3 := mkCard! "STRIKE_IRONCLAD" 1 13
  let st4 := mkCard! "STRIKE_IRONCLAD" 1 14
  let csNorm := mkState [mkPlayer 1 101 6 0 0 [norm, st1, st2, st3, st4] [mkCard! "STRIKE_IRONCLAD" 1 15]] [mkAlly 101 1] [mkEnemy 200 80]
  let rN1 := execPlayCardHeadless vanillaEffectEnv csNorm 1 11 (some 200)
  let rN2 := execPlayCardHeadless vanillaEffectEnv rN1.combat 1 12 (some 200)
  let rN3 := execPlayCardHeadless vanillaEffectEnv rN2.combat 1 13 (some 200)
  let rN4Blocked := execPlayCardHeadless vanillaEffectEnv rN3.combat 1 14 (some 200)
  let normOk := rN1.accepted && rN2.accepted && rN3.accepted && !rN4Blocked.accepted
  -- 4. REGRET: snapshots hand size before turn end, deals unblockable unpowered HP loss on turn end in hand
  let reg := mkCard! "REGRET" 1 10
  let regHand := [reg, mkCard! "STRIKE_IRONCLAD" 1 11, mkCard! "DEFEND_IRONCLAD" 1 12, mkCard! "STRIKE_IRONCLAD" 1 13]
  let csReg := mkState [mkPlayer 1 101 6 0 0 regHand] [mkAlly 101 1 70 10] [mkEnemy 200 80]
  let regOk := match execEnemyTurnHeadless vanillaEffectEnv csReg with
    | .error _ => false
    | .ok (csAfter, _, _, _, _) =>
        (findCreature csAfter 101).currentHp == 66 -- 70 - 4 (bypasses 10 block)
  debtOk && enthOk && normOk && regOk

private def checkClashHandRestriction : Bool :=
  let hand := [mkCard! "CLASH" 1 10 true, mkCard! "STRIKE_REGENT" 1 11, mkCard! "DEFEND_REGENT" 1 12]
  let cs := mkState [mkPlayer 1 101 1 0 0 hand] [mkAlly] [mkEnemy]
  let blocked := execPlayCardHeadless vanillaEffectEnv cs 1 10 (some 200)
  let defend := execPlayCardHeadless vanillaEffectEnv cs 1 12 none
  let clash := execPlayCardHeadless vanillaEffectEnv defend.combat 1 10 (some 200)
  !blocked.accepted && defend.accepted && clash.accepted && (findCreature clash.combat 200).currentHp == 62

def allWave2BTests : List (String × Bool) :=
  [ ("wave2b_strict_coverage_673", checkStrictCoverage673)
  , ("wave2b_rng_selection_and_orbs_10_cards", checkRngSelectionAndOrbsWave2B)
  , ("wave2b_choice_transform_exhaust_7_cards", checkChoiceTransformExhaustWave2B)
  , ("wave2b_special_curses_4_cards", checkSpecialCursesWave2B)
  , ("clash_requires_attack_only_hand", checkClashHandRestriction) ]

end Sts2Tests.Wave2BTests
