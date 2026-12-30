/-
  Executable unit tests covering all 13 Wave 6D pool-generation, transform,
  interactive choice, and card-generation Powers + 304/304 completeness check.
-/
import Sts2Model
import Sts2Model.Catalog.Powers

namespace Sts2Tests.PowerWave6DTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId) : CardInstance :=
  (instantiateCard entry pid id).getD default

private def mkPow (iid : PowerInstanceId) (entry : String) (oid : CreatureId) (amt : Int)
    (pType : PowerType := .buff) (sType : PowerStackType := .counter)
    (applier : Option CreatureId := none) (amtTurnStart : Int := amt) : PowerInstance :=
  { instanceId := iid, modelId := ModelId.mkPower entry, ownerId := oid
  , applierId := applier, powerType := pType, stackType := sType
  , amount := amt, amountOnTurnStart := amtTurnStart }

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 10) (hand : List CardInstance := []) (draw : List CardInstance := [])
    (discard : List CardInstance := []) : Player :=
  { playerId := pid, creatureId := cid, characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy, baseOrbSlots := if charEntry == "DEFECT" then 3 else 0
  , potions := [none, none, none]
  , combatState := some
      { energy := energy, baseMaxEnergy := energy, turnNumber := 1, phase := .play
      , piles := { hand, draw, discard }
      , orbQueue := { capacity := 3 } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (charEntry : String := "IRONCLAD")
    (hp : Nat := 70) (maxHp : Nat := 70) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id, modelId := ModelId.mkCharacter charEntry, side := .player, playerId := some pid
  , currentHp := hp, maxHp := maxHp, block := blk, powers := powers }

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (maxHp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id, modelId := ModelId.mkMonster "BIG_DUMMY", side := .enemy
  , currentHp := hp, maxHp := maxHp, block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }, powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (seed : UInt64 := 6064) : CombatState :=
  { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
  , players := players, allies := allies, enemies := enemies, nextInstanceId := 500
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 2))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 3))
  , combatOrbsRng := some (Rng.ofSeed (seed + 4))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 5))
  , combatPotionGenerationRng := some (Rng.ofSeed (seed + 6)) }

private def findC (cs : CombatState) (cid : CreatureId) : Creature :=
  (cs.findCreature cid).getD default

private def pilesOf (cs : CombatState) (pid : PlayerId) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

-- 1. Aggression pulls up to Amount random Attacks from discard to hand and upgrades them
private def testAggression : Bool :=
  let a1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let a2 := mkCard! "BASH" 1 21
  let sk := mkCard! "DEFEND_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 (discard := [a1, a2, sk])
  let ally := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "AGGRESSION_POWER" 101 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  let cs1 := prepareSideTurn cs0 (vanillaBehaviorRegistry cs0) .player
  let hand := (pilesOf cs1 1).hand
  let disc := (pilesOf cs1 1).discard
  hand.length == 2 &&
    hand.all (fun c => c.cardType == .attack && c.upgradeLevel == 1) &&
    disc.map (·.instanceId) == [22] &&
    cs1.combatCardSelectionRng != cs0.combatCardSelectionRng

-- 2. Calamity generates Amount character Attack cards to hand on Attack play (and ignores Skill plays)
private def testCalamity : Bool :=
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20
  let defend := mkCard! "DEFEND_IRONCLAD" 1 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 5 (hand := [strike, defend])
  let ally := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "CALAMITY_POWER" 101 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200 100 100]
  -- Play Defend (Skill): Calamity generates 0 cards
  let rSkill := execPlayCardHeadless vanillaEffectEnv cs0 1 21 none
  -- Play Strike (Attack): Calamity generates 2 Ironclad Attack cards in hand
  let rAtk := execPlayCardHeadless vanillaEffectEnv rSkill.combat 1 20 (some 200)
  let handAtk := (pilesOf rAtk.combat 1).hand
  let lethal := execPlayCardHeadless vanillaEffectEnv
    { rSkill.combat with enemies := [mkEnemy 200 1 1] } 1 20 (some 200)
  let missing := execPlayCardHeadless vanillaEffectEnv
    { rSkill.combat with combatCardGenerationRng := none } 1 20 (some 200)
  (pilesOf rSkill.combat 1).hand.map (·.instanceId) == [20] &&
    lethal.accepted && lethal.outcome == .victory &&
    lethal.combat.combatCardGenerationRng == rAtk.combat.combatCardGenerationRng &&
    lethal.combat.combatCardGenerationRng.any (·.counter == 2) &&
    lethal.combat.enteredCardIds.isEmpty && lethal.combat.countGeneratedCards 1 == 2 &&
    (missing.error <|> missing.combat.deathEffectError) == some "missing combat card generation RNG" &&
    handAtk.length == 2 &&
    handAtk.all (·.cardType == .attack)

-- 3. CallOfTheVoid generates Amount Ethereal non-Basic/non-Ancient character cards before hand draw
private def testCallOfTheVoid : Bool :=
  let p1 := mkPlayer 1 101 "NECROBINDER" 3
  let ally := mkAlly 101 1 "NECROBINDER" 70 70 0 (powers := [mkPow 10 "CALL_OF_THE_VOID_POWER" 101 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (pilesOf cs1 1).hand
      hand.length == 2 &&
        hand.all (fun c => c.hasKeyword .ethereal && c.rarity != .basic && c.rarity != .ancient)

-- 4. CreativeAi generates Amount character Power cards before hand draw
private def testCreativeAi : Bool :=
  let p1 := mkPlayer 1 101 "DEFECT" 3
  let ally := mkAlly 101 1 "DEFECT" 70 70 0 (powers := [mkPow 10 "CREATIVE_AI_POWER" 101 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (pilesOf cs1 1).hand
      hand.length == 2 && hand.all (·.cardType == .power)

-- 5. Ecstasy transforms up to Amount Sadness cards in hand into Joy at AfterPlayerTurnStart
private def testEcstasy : Bool :=
  let sad1 := mkCard! "SADNESS" 1 20
  let sad2 := mkCard! "SADNESS" 1 21
  let strike := mkCard! "STRIKE_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "FOOL" 3 (hand := [sad1, sad2, strike])
  let ally := mkAlly 101 1 "FOOL" 70 70 0 (powers := [mkPow 10 "ECSTASY_POWER" 101 1])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (pilesOf cs1 1).hand
      hand.countP (·.modelId.entry == "JOY") == 1 &&
        hand.countP (·.modelId.entry == "SADNESS") == 1 &&
        hand.countP (·.modelId.entry == "STRIKE_IRONCLAD") == 1

-- 6. Entropy suspends at turn start for Amount hand choices and transforms chosen card randomly
private def testEntropy : Bool :=
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20
  let defend := mkCard! "DEFEND_IRONCLAD" 1 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 (draw := [strike, defend])
  let ally := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "ENTROPY_POWER" 101 1])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurnResumable vanillaEffectEnv cs0 1 2 with
  | .error _ => false
  | .ok rWait =>
      match rWait.pending with
      | none => false
      | some p =>
          match resumeCardPlay vanillaEffectEnv rWait.combat p 0 [(1, p.choiceId, .cards [20])] rWait.sync with
          | .error _ => false
          | .ok rDone =>
              let hand := (pilesOf rDone.combat 1).hand
              let dazed := mkCard! "DAZED" 1 22
              let combatPool := (vanillaEffectEnv.transformationPool true false p1 dazed).toOption
              let deckPool := (vanillaEffectEnv.transformationPool false false p1 dazed).toOption
              rDone.pending.isNone &&
                deckPool.any (·.contains "SOOT") &&
                combatPool.any (fun pool => pool.contains "VOID" && !pool.contains "SOOT" && !pool.contains "DAZED") &&
                hand.length == 2 &&
                hand.any (·.instanceId == 21) &&
                !hand.any (·.instanceId == 20)

-- 7. ForegoneConclusion lets player choose Amount cards from draw into hand before hand draw & removes self
private def testForegoneConclusion : Bool :=
  let d1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let d2 := mkCard! "BASH" 1 21
  let d3 := mkCard! "DEFEND_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "REGENT" 3 (draw := [d1, d2, d3])
  let ally := mkAlly 101 1 "REGENT" 70 70 0 (powers := [mkPow 10 "FOREGONE_CONCLUSION_POWER" 101 1])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  let empty := mkState [mkPlayer 1 101 "REGENT" 3] [ally] [mkEnemy 200]
  let emptyOk := (setupPlayerTurnResumable vanillaEffectEnv empty 1 1).toOption.any fun r =>
    r.pending.isNone && r.sync.getChoiceId 1 == 1 && r.sync.recordedChoices.isEmpty &&
    !(findC r.combat 101).hasPower (ModelId.mkPower "FOREGONE_CONCLUSION_POWER")
  emptyOk && match setupPlayerTurnResumable vanillaEffectEnv cs0 1 1 with
  | .error _ => false
  | .ok rWait =>
      match rWait.pending with
      | none => false
      | some p =>
          -- Pick BASH (21) via ForegoneConclusion, then normal draw of 1 draws top of remaining draw (20)
          match resumeCardPlay vanillaEffectEnv rWait.combat p 0 [(1, p.choiceId, .cards [21])] rWait.sync with
          | .error _ => false
          | .ok rDone =>
              let handIds := (pilesOf rDone.combat 1).hand.map (·.instanceId)
              rDone.pending.isNone &&
                handIds == [21, 20] &&
                !(findC rDone.combat 101).hasPower (ModelId.mkPower "FOREGONE_CONCLUSION_POWER")

-- 8. HelloWorld uses amountOnTurnStart to generate distinct Common character cards before hand draw
private def testHelloWorld : Bool :=
  let p1 := mkPlayer 1 101 "DEFECT" 3
  let ally := mkAlly 101 1 "DEFECT" 70 70 0
    (powers := [mkPow 10 "HELLO_WORLD_POWER" 101 1 .buff .counter none 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (pilesOf cs1 1).hand
      let ids := hand.map (·.modelId.entry)
      hand.length == 2 &&
        ids.eraseDups.length == 2 &&
        hand.all (·.rarity == .common)

-- 9. Soulbound adds Amount Souls to owner's draw pile when applier generates a Soul without infinite recursion
private def testSoulbound : Bool := Id.run do
  let p1 := mkPlayer 1 101 "NECROBINDER" 3
  let p2 := mkPlayer 2 102 "IRONCLAD" 3 (draw := [mkCard! "STRIKE_IRONCLAD" 2 25])
  let a1 := mkAlly 101 1 "NECROBINDER" 70 70 0
  let a2 := mkAlly 102 2 "IRONCLAD" 70 70 0
    (powers := [mkPow 10 "SOULBOUND_POWER" 102 2 .buff .counter (some 101)])
  let cs0 := mkState [p1, p2] [a1, a2] [mkEnemy 200]
  let soul := mkCard! "SOUL" 1 30
  let cs1 := finishGeneratedCard vanillaBehaviorRegistry cs0 soul (some 1) .hand .bottom
  let p2Draw := (pilesOf cs1 2).draw
  -- A cycle must hold each guard through both siblings. Player 2 reserves IDs
  -- 501 and 502 together, even though 503 and 504 enter before the second Soul.
  let p3 := mkPlayer 3 103 "SILENT" 3
  let a3 := mkAlly 103 3 "SILENT" (powers := [mkPow 11 "SOULBOUND_POWER" 103 1 .buff .counter (some 102)])
  let cycle := mkState [p1, p2, p3]
    [{ a1 with powers := [mkPow 12 "SOULBOUND_POWER" 101 1 .buff .counter (some 103)] }, a2, a3] [mkEnemy 200]
  let reg := vanillaBehaviorRegistry cycle
  let .ok sampled := applyOneBeforeHandDrawEffect cycle reg 1 [] (.generateDistinctFromList ["SOUL"] 1)
    | return false
  let original := cycle.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [mkCard! "BASH" 1 20] } }
  let .ok (transformed, some fresh) := transformCombatCard vanillaBehaviorRegistry original 1 20 "SOUL" .none
    | return false
  let .error unknown := applyOneBeforeHandDrawEffect cycle reg 1 [] (.generateDistinctFromList ["UNKNOWN"] 1)
    | return false
  return (pilesOf cs1 1).hand.map (·.instanceId) == [30] &&
    p2Draw.countP (·.modelId.entry == "SOUL") == 2 &&
    p2Draw.length == 3 &&
    fresh == 500 && sampled.enteredCardIds == #[500, 501, 503, 504, 502, 505, 506] &&
    transformed.enteredCardIds == sampled.enteredCardIds && transformed.history == sampled.history &&
    transformed.countGeneratedCards 1 == 3 && transformed.countGeneratedCards 2 == 2 &&
    transformed.countGeneratedCards 3 == 2 && unknown == "unknown generated card: UNKNOWN"

-- 10. SpectrumShift generates Amount distinct Colorless cards to hand before hand draw
private def testSpectrumShift : Bool :=
  let p1 := mkPlayer 1 101 "REGENT" 3
  let ally := mkAlly 101 1 "REGENT" 70 70 0 (powers := [mkPow 10 "SPECTRUM_SHIFT_POWER" 101 2])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
  | .error _ => false
  | .ok cs1 =>
      let hand := (pilesOf cs1 1).hand
      let ids := hand.map (·.modelId.entry)
      hand.length == 2 &&
        ids.eraseDups.length == 2 &&
        hand.all fun c => (vanillaBehaviorRegistry cs1 c.modelId).isColorlessCard

-- 11. Stratagem suspends when shuffle happens during draw to let player choose Amount draw cards into hand
private def testStratagem : Bool :=
  let c1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let c2 := mkCard! "BASH" 1 21
  let c3 := mkCard! "DEFEND_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 (draw := []) (discard := [c1, c2, c3])
  let ally := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "STRATAGEM_POWER" 101 1])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  -- Drawing 1 card triggers discard->draw shuffle -> Stratagem pauses to pick 1 card (pick BASH=21), then draws 1 more
  match setupPlayerTurnResumable vanillaEffectEnv cs0 1 1 with
  | .error _ => false
  | .ok rWait =>
      match rWait.pending with
      | none => false
      | some p =>
          match resumeCardPlay vanillaEffectEnv rWait.combat p 0 [(1, p.choiceId, .cards [21])] rWait.sync with
          | .error _ => false
          | .ok rDone =>
              let handIds := (pilesOf rDone.combat 1).hand.map (·.instanceId)
              rDone.pending.isNone && handIds.length == 2 && handIds.contains 21

-- 12. TrashToTreasure channels random orbs on owner-created Status cards only (ignores Aeonglass null-creator Wither!)
private def testTrashToTreasure : Bool :=
  let p1 := mkPlayer 1 101 "DEFECT" 3
  let ally := mkAlly 101 1 "DEFECT" 70 70 0 (powers :=
    [mkPow 10 "TRASH_TO_TREASURE_POWER" 101 2, mkPow 11 "AEONGLASS_DOMINION_POWER" 101 1 .debuff])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  -- AeonglassDominion generates Wither with creator = null -> TrashToTreasure MUST NOT channel orbs!
  let okNullCreator := match setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0 with
    | .error _ => false
    | .ok csAeo =>
        (((csAeo.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)).isEmpty
  -- Player-created Burn (Status) -> channels 2 random orbs!
  let burn := mkCard! "BURN" 1 30
  let csBurn := finishGeneratedCard vanillaBehaviorRegistry cs0 burn (some 1) .discard .bottom
  let orbsAfterBurn := ((csBurn.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)
  -- Player-created Strike (non-Status) -> channels 0 orbs!
  let strike := mkCard! "STRIKE_IRONCLAD" 1 31
  let csStrike := finishGeneratedCard vanillaBehaviorRegistry cs0 strike (some 1) .hand .bottom
  let orbsAfterStrike := ((csStrike.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)
  okNullCreator && orbsAfterBurn.length == 2 && orbsAfterStrike.isEmpty

-- 13. Tyranny adds +Amount hand draw, suspends to exhaust Amount hand cards, and 304/304 Powers are modeled
private def testTyrannyAndAll304Powers : Bool :=
  let c1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let c2 := mkCard! "BASH" 1 21
  let c3 := mkCard! "DEFEND_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "REGENT" 3 (draw := [c1, c2, c3])
  let ally := mkAlly 101 1 "REGENT" 70 70 0 (powers := [mkPow 10 "TYRANNY_POWER" 101 1])
  let cs0 := mkState [p1] [ally] [mkEnemy 200]
  -- Base draw 2 + Tyranny(+1) = 3 drawn, then pauses to exhaust 1 card (exhaust 20)
  let okTyranny := match setupPlayerTurnResumable vanillaEffectEnv cs0 1 2 with
    | .error _ => false
    | .ok rWait =>
        match rWait.pending with
        | none => false
        | some p =>
            match resumeCardPlay vanillaEffectEnv rWait.combat p 0 [(1, p.choiceId, .cards [20])] rWait.sync with
            | .error _ => false
            | .ok rDone =>
                rDone.pending.isNone &&
                  (pilesOf rDone.combat 1).hand.map (·.instanceId) == [21, 22] &&
                  (pilesOf rDone.combat 1).exhaust.map (·.instanceId) == [20]
  let all303 := Sts2Model.Catalog.allPowers.length == 303 &&
    powerEntries.length == 281 &&
    Sts2Model.Catalog.allPowers.all fun e =>
      (lookupPowerBehavior e.id).isSome || (lookupTemporaryPower e.id).isSome
  -- With one drawn card the unrefreshed hand would auto-exhaust it. Furnace
  -- adds a second option before the native chooser actually opens.
  let forged := Id.run do
    let hero := { ally with powers := ally.powers ++ [mkPow 11 "FURNACE_POWER" 101 7] }
    let state := mkState [mkPlayer 1 101 "REGENT" 3 (draw := [c1])] [hero] [mkEnemy 200]
    let .ok waiting := setupPlayerTurnResumable vanillaEffectEnv state 1 0 (finishOpeningLifecycle := true)
      | return false
    let some p := waiting.pending | return false
    let [_, blade] := (pilesOf waiting.combat 1).hand | return false
    let .ok done := resumeCardPlay vanillaEffectEnv waiting.combat p 0 [(1, p.choiceId, .cards [blade.instanceId])] waiting.sync
      | return false
    let piles := pilesOf done.combat 1
    return blade.modelId == ModelId.mkCard "SOVEREIGN_BLADE" && p.candidates == [20, blade.instanceId] &&
      piles.hand.map (·.instanceId) == [20] && piles.exhaust.map (·.instanceId) == [blade.instanceId]
  okTyranny && all303 && forged

private def stratagem := mkPow 10 "STRATAGEM_POWER" 101 1
private def hellraiser := mkPow 11 "HELLRAISER_POWER" 101 1 .buff .single
private def strike (id : Nat) := mkCard! "STRIKE_IRONCLAD" 1 id
private def defend (id : Nat) := mkCard! "DEFEND_IRONCLAD" 1 id

private def autoIds (r : HeadlessCardResult) : List CardInstanceId :=
  r.history.filterMap fun e => match e with
    | .cardPlayStarted _ _ play => if play.isAutoPlay then some play.cardId else none
    | _ => none

private def pick (r : HeadlessCardResult) (ids : List CardInstanceId) : Except String HeadlessCardResult := do
  let some p := r.pending | throw "missing draw choice"
  resumeCardPlay vanillaEffectEnv r.combat p 0 [(1, p.choiceId, .cards ids)] r.sync

private def chipRedraw : Except String Bool := do
  let sly := mkCard! "TACTICIAN" 1 21
  let p := { (mkPlayer (hand := [sly, defend 22])) with relics := [{ modelId := ModelId.mkRelic "GAMBLING_CHIP" }] }
  let cs := mkState [p] [mkAlly (powers := [stratagem])] [mkEnemy 200]
  let wait ← setupPlayerTurnResumable vanillaEffectEnv cs 1 0
  let empty ← pick wait []
  let other ← pick wait [22]
  let paused ← pick wait [21,22]
  let done ← pick paused [22]
  let piles := pilesOf done.combat 1
  return empty.combat.shuffleRng == wait.combat.shuffleRng && autoIds empty == [] &&
    autoIds other == [] && (pilesOf other.combat 1).hand.map (·.instanceId) == [21,22] &&
    paused.sync.getChoiceId 1 == 2 && autoIds paused == [] && (pilesOf paused.combat 1).hand.isEmpty &&
    autoIds done == [21] && piles.hand.map (·.instanceId) == [22] && piles.discard.map (·.instanceId) == [21]

private def gambleRedraw : Bool := Id.run do
  let hand := [mkCard! "CALCULATED_GAMBLE" 1 20, mkCard! "TACTICIAN" 1 21]
  let cs := mkState [mkPlayer (hand := hand)] [mkAlly 101] [mkEnemy 200]
  let r := execPlayCardHeadless vanillaEffectEnv cs 1 20 (some 101)
  let piles := pilesOf r.combat 1
  return r.accepted && r.error.isNone && autoIds r == [21] && piles.hand.isEmpty &&
    piles.discard.map (·.instanceId) == [21] && piles.exhaust.map (·.instanceId) == [20]

private def chaosState (draw discard : List CardInstance) : CombatState :=
  let p := { (mkPlayer (draw := draw) (discard := discard)) with
    potions := [some { modelId := ModelId.mkPotion "DISTILLED_CHAOS" }] }
  mkState [p] [mkAlly (powers := [stratagem])] [mkEnemy 200]

private def chaosForced : Bool := Id.run do
  let cs := chaosState [strike 20] [strike 21]
  let r := execUsePotionResumable vanillaEffectEnv cs 1 0 (some 101)
  let other := execUsePotionResumable vanillaEffectEnv (chaosState [strike 20, strike 21, strike 22] []) 1 0 (some 101)
  return r.error.isNone && r.pending.isNone && r.sync.getChoiceId 1 == 1 && r.sync.recordedChoices.isEmpty &&
    autoIds r == [20] && (findC r.combat 200).currentHp == 74 && r.combat.rng.counter == cs.rng.counter + 1 &&
    (pilesOf r.combat 1).hand.map (·.instanceId) == [21] && other.sync.getChoiceId 1 == 0 &&
    autoIds other == [20,21,22]

private def chaosFullHand : Except String Bool := do
  let full := (List.range PlayerPiles.maxCardsInHand).map fun i => defend (100 + i)
  let cs := (chaosState [] [defend 21, strike 22]).updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := full } }
  let paused := execUsePotionResumable vanillaEffectEnv cs 1 0 (some 101)
  let done ← pick paused [21]
  let piles := pilesOf done.combat 1
  return done.error.isNone && done.pending.isNone && done.sync.getChoiceId 1 == 2 &&
    autoIds done == [22] && (findC done.combat 200).currentHp == 74 &&
    piles.hand == full && piles.discard.map (·.instanceId) == [21,22]

private def mayhemReserve : Except String Bool := do
  let start := chaosState [strike 20] [defend 21, strike 22]
  let cs := start.updateCreature 101 fun c => { c with powers := c.powers ++ [mkPow 12 "MAYHEM_POWER" 101 3] }
  let paused ← runAutoPhase vanillaEffectEnv cs 1 false 0 {}
  let done ← pick paused [21]
  return (pilesOf paused.combat 1).play.map (·.instanceId) == [20] && paused.combat.rng == cs.rng &&
    (pick paused [20]).toOption.isNone && done.combat.shuffleRng == paused.combat.shuffleRng &&
    autoIds done == [20,22] && (pilesOf done.combat 1).hand.map (·.instanceId) == [21] &&
    (findC done.combat 200).currentHp == 68 && done.sync.getChoiceId 1 == 1

private def havocReserve : Except String Bool := do
  let cs := (chaosState [] [defend 21, strike 22]).updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [mkCard! "HAVOC" 1 20] } }
  let wait := execPlayCardHeadless vanillaEffectEnv cs 1 20 (some 101)
  let done ← pick wait [21]
  let piles := pilesOf done.combat 1
  return autoIds done == [22] && piles.exhaust.map (·.instanceId) == [22] &&
    piles.hand.map (·.instanceId) == [21] && piles.discard.map (·.instanceId) == [20]

private def puzzle (draw discard : List CardInstance) (powers : List PowerInstance) : CombatState :=
  let p := { (mkPlayer (draw := draw) (discard := discard)) with
    relics := [{ modelId := ModelId.mkRelic "CENTENNIAL_PUZZLE" }] }
  let demon := ModelId.mkMonster "KNOWLEDGE_DEMON"
  let move : MonsterInfo :=
    { modelId := demon, currentMoveId := "SLAP_MOVE", nextMoveId := "KNOWLEDGE_OVERWHELMING_MOVE" }
  let enemy := { (mkEnemy 200) with modelId := demon, monster := some move }
  { (mkState [p] [mkAlly (powers := hellraiser :: powers)] [enemy]) with monsterAiRng := some (Rng.ofSeed 72) }

private def puzzleResume : Except String Bool := do
  let cs := puzzle [strike 20] [defend 21, defend 22, defend 23] [stratagem]
  let wait ← execEnemyTurnResumable vanillaEffectEnv cs (deferPlayerSetup := true)
  let done ← pick wait [20]
  let direct ← execEnemyTurnResumable vanillaEffectEnv cs (choiceStream := [(1,0,.cards [20])]) (deferPlayerSetup := true)
  let before := wait.combat
  return before.currentSide == .enemy && autoIds wait == [20] && (findC before 101).currentHp == 62 &&
    (findC before 200).currentHp == 74 && (findC done.combat 101).currentHp == 46 &&
    (pilesOf done.combat 1).hand.length == 3 && done.combat.roundNumber == 2 &&
    done.combat == direct.combat && done.sync == direct.sync && wait.history ++ done.history == direct.history &&
    wait.attributions ++ done.attributions == direct.attributions && done.combat.actingCreatures.isEmpty

private def puzzleDriver : Except String Bool := do
  let cs := puzzle [strike 20] ((List.range 9).map fun i => defend (21+i)) [stratagem]
  let d := Driver.init cs {}
  let ready ← d.step vanillaEffectEnv 1 (.endPlayerTurn true)
  let wait ← ready.advanceTurn vanillaEffectEnv []
  let done ← wait.answer vanillaEffectEnv 1 0 (.cards [20])
  return wait.combat.currentSide == .enemy && wait.pending.length == 1 && wait.combat.roundNumber == 1 &&
    done.combat.currentSide == .player && done.combat.roundNumber == 2 && done.pending.isEmpty &&
    (pilesOf done.combat 1).hand.length == 8 && done.sync.recordedChoices == [(1,0,.cards [20])] &&
    done.queues.queues.all (·.actions.isEmpty)

private def puzzleLethal : Except String Bool := do
  let cs := (puzzle [strike 20, strike 21, defend 22] [] []).updateCreature 200 fun c => { c with currentHp := 6 }
  let won ← execEnemyTurnResumable vanillaEffectEnv cs (deferPlayerSetup := true)
  let survived ← execEnemyTurnResumable vanillaEffectEnv (puzzle [strike 20, defend 21, strike 22] [] [])
    (deferPlayerSetup := true)
  return won.outcome == .victory && autoIds won == [20] && (findC won.combat 101).currentHp == 62 &&
    autoIds survived == [20,22] && (findC survived.combat 200).currentHp == 68 &&
    (pilesOf survived.combat 1).hand.map (·.instanceId) == [21]

private def deathDraw : Except String Bool := do
  let play := fun relic draw discard powers enemyPowers =>
    let p := { (mkPlayer (hand := [strike 20]) (draw := draw) (discard := discard)) with
      relics := [{ modelId := ModelId.mkRelic relic }] }
    let cs := mkState [p] [mkAlly (powers := hellraiser :: powers)]
      [mkEnemy 200 6 (powers := enemyPowers), mkEnemy 201]
    execPlayCardHeadless vanillaEffectEnv cs 1 20 (some 200)
  let horn := play "GREMLIN_HORN" [strike 21] [] [] []
  let paused := play "GREMLIN_HORN" [] [defend 22, strike 21] [stratagem] []
  let resumed ← pick paused [22]
  let blast := play "CENTENNIAL_PUZZLE" [strike 21, defend 22, defend 23] [] []
    [mkPow 12 "EXPLOSIVE_POWER" 200 4]
  let hitOnce := fun (r : HeadlessCardResult) => r.error.isNone && r.pending.isNone &&
    autoIds r == [21] && (findC r.combat 201).currentHp == 74 && (r.combat.findCreature 200).isNone &&
    (pilesOf r.combat 1).discard.map (·.instanceId) == [21,20]
  return hitOnce horn && hitOnce resumed && hitOnce blast && (findC blast.combat 101).currentHp == 66 &&
    (pilesOf blast.combat 1).hand.map (·.instanceId) == [22,23] &&
    (pilesOf resumed.combat 1).hand.map (·.instanceId) == [22] && resumed.sync.getChoiceId 1 == 1 &&
    (resumed.combat.findPlayer 1).any (fun p => p.combatState.any (·.energy == 10))

private def puzzleThorns : Bool := Id.run do
  let cs := (puzzle [strike 21, defend 22, defend 23] [] []).updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [strike 20] } }
  let target := cs.updateCreature 200 fun c => { c with powers := [mkPow 12 "THORNS_POWER" 200 2] }
  let played := execPlayCardHeadless vanillaEffectEnv target 1 20 (some 200)
  return played.error.isNone && autoIds played == [21] && (findC played.combat 101).currentHp == 66 &&
    (findC played.combat 200).currentHp == 68 && (pilesOf played.combat 1).discard.map (·.instanceId) == [21,20]

private def batchGenerationOrder : Bool := Id.run do
  let owner := mkPlayer 1 101 "NECROBINDER" (hand := [mkCard! "BASH" 1 20])
    (draw := [mkCard! "DEFEND_IRONCLAD" 1 21])
  let other := mkAlly 102 2 "IRONCLAD" (powers := [mkPow 10 "SOULBOUND_POWER" 102 1 .buff .counter (some 101)])
  let cs := mkState [owner, mkPlayer 2 102] [mkAlly 101 1, other] [mkEnemy 200]
  let run := fun s ids => transformCombatCards vanillaBehaviorRegistry s 1 ids "SOUL" .none
  let .ok (done, ids) := run cs [20, 21] | return false
  let .ok (stopped, []) := run { cs with isEnding := true } [20, 21] | return false
  let .error duplicate := run cs [20, 20] | return false
  return ids == [501, 500] && done.enteredCardIds == #[501, 500, 502, 503] &&
    (pilesOf done 1).draw.map (·.instanceId) == [501] && (pilesOf done 1).hand.map (·.instanceId) == [500] &&
    done.countGeneratedCards 2 == 2 && stopped.nextInstanceId == 502 && stopped.enteredCardIds.isEmpty &&
    (pilesOf stopped 1) == (pilesOf cs 1) && duplicate == "card to transform has no combat pile: 20"

private def ecstasyBatch : Bool := Id.run do
  let sad := mkCard! "SADNESS" 1 20
  let owner := mkPlayer 1 101 "FOOL" (hand := [sad, { sad with instanceId := 21 }])
  let ally := mkAlly 101 1 "FOOL" (powers := [mkPow 10 "ECSTASY_POWER" 101 2])
  let cs := mkState [owner] [ally] [mkEnemy 200]
  let .ok done := setupPlayerTurn cs (vanillaBehaviorRegistry cs) 1 0 | return false
  let hand := (pilesOf done 1).hand
  let failed := executeCardPileHookSteps { cs with combatCardSelectionRng := none } (vanillaBehaviorRegistry cs)
    [.transformRandomHandCards 1 "SADNESS" "JOY" 2]
  return hand.map (·.instanceId) == [501, 500] && hand.all (·.modelId.entry == "JOY") &&
    done.combatCardSelectionRng.any (·.counter == 1) && done.countGeneratedCards 1 == 2 &&
    failed.deathEffectError == some "missing combat card selection RNG"

private def transformAfflictions : Bool :=
  [("HEX_POWER", "HEXED"), ("RINGING_POWER", "RINGING")].all fun (entry, aff) => Id.run do
    let original := mkCard! "BASH" 1 20
    let p1 := mkPlayer 1 101 (hand := [original, { original with instanceId := 21 }, { original with instanceId := 22 }])
    let p2 := mkPlayer 2 102 (hand := [mkCard! "BASH" 2 23])
    let cs := mkState [p1, p2] [mkAlly 101 1, mkAlly 102 2] [mkEnemy 200]
    let power := mkGenPower entry .debuff (if aff == "RINGING" then .single else .counter) .none false
    let (active, some debuff) := applyPower cs (vanillaBehaviorRegistry cs) power 101 (Dec.ofNat 2) (some 200)
      | return false
    let .ok (fresh, some a) := transformCombatCard vanillaBehaviorRegistry active 1 20 "DEFEND_IRONCLAD" .none
      | return false
    let .ok (cloned, some b) := transformCombatCardToClone vanillaBehaviorRegistry fresh 1 21 original
      | return false
    let marked := { original with affliction := some { modelId := ModelId.mkAffliction "BOUND" } }
    let .ok (kept, some c) := transformCombatCardToClone vanillaBehaviorRegistry cloned 1 22 marked
      | return false
    let .ok (other, some d) := transformCombatCard vanillaBehaviorRegistry kept 2 23 "BASH" .none | return false
    let done := finishGeneratedCard vanillaBehaviorRegistry other (mkCard! "BASH" 1 30) (some 1) .hand .bottom
    let cleared := removePowerCommand done (vanillaBehaviorRegistry done) 101 (·.instanceId == debuff.instanceId)
    let check := fun state pid id expected => ((pilesOf state pid).findCard id).any fun card =>
      card.affliction.map (·.modelId.entry) == expected
    return [a, b, 30].all (fun id => check done 1 id (some aff) && check cleared 1 id none) &&
      check done 2 d none && check done 1 c (some "BOUND") && check cleared 1 c (some "BOUND")

private def spentTailAndDeath : Except String Bool := do
  let tail ← Sts2Model.Replay.decodeRelic { modelEntry := "LIZARD_TAIL", isUsedUp := true }
  let hero := { mkPlayer 1 101 "DEFECT" with relics := [tail] }
  let initial := mkState [hero, mkPlayer 2 102 "DEFECT"] [mkAlly 101 1 "DEFECT", mkAlly 102 2 "DEFECT"] [mkEnemy 200]
  let cs := channelOrb initial (vanillaEffectEnv.behaviorReg initial) 1 .dark
  let reg := vanillaEffectEnv.behaviorReg cs
  let (dead, killed) := kill cs reg 101
  let charged := cs.updatePlayer 1 fun p => { p with relics := [{ tail with internalData := {} }] }
  let (saved, died) := kill charged (vanillaEffectEnv.behaviorReg charged) 101
  let some q := (dead.findPlayer 1).bind (·.combatState) | throw "missing dead seat"
  return killed && !died && (findC saved 101).currentHp == 35 && q.orbQueue == {} &&
    dead.playerOrbCapacities == [(1,some 0),(2,some 3)] && saved.playerOrbCapacities == cs.playerOrbCapacities &&
    (Sts2Model.Replay.encodeRelic tail).isUsedUp

private def emptyHandDraw : Except String Bool := do
  let top : RelicInstance := { modelId := ModelId.mkRelic "UNCEASING_TOP" }
  let p := { (mkPlayer (draw := [strike 21, defend 22])) with
    relics := [top], potions := [some { modelId := ModelId.mkPotion "BLOCK_POTION" }] }
  let cs := mkState [p] [mkAlly (powers := [hellraiser])] [mkEnemy 200]
  let env := vanillaEffectEnv
  let potion := execUsePotionResumable env cs 1 0 (some 101)
  let phase ← runAutoPhase env cs 1 false 0 {}
  let opening ← setupPlayerTurnResumable env cs 1 1
  let refilled := fun (r : HeadlessCardResult) => r.error.isNone && r.pending.isNone &&
    autoIds r == [21] && (findC r.combat 200).currentHp == 74 &&
    (pilesOf r.combat 1).hand.map (·.instanceId) == [22]
  return potion.accepted && (findC potion.combat 101).block == 12 && refilled potion && refilled phase &&
    autoIds opening == [21] && (pilesOf opening.combat 1).hand.isEmpty &&
    (pilesOf opening.combat 1).draw.map (·.instanceId) == [22]

private def swiftDrawResume : Except String Bool := do
  let swift := fun (card : CardInstance) (amount : Int) =>
    { card with enchantment := some { modelId := ModelId.mkEnchantment "SWIFT", amount } }
  let p := mkPlayer (hand := [swift (defend 20) 2]) (draw := [swift (strike 21) 1, defend 22])
    (discard := [defend 23])
  let cs := mkState [p] [mkAlly (powers := [hellraiser, stratagem])] [mkEnemy 200]
  let env := vanillaEffectEnv
  let (rejected, ok) := playCard cs (env.behaviorReg cs) 1 20 (some 101)
  let wait := execPlayCardHeadless env cs 1 20 (some 101)
  -- The inner Strike drew #22 and finished. Take #23 on shuffle so #21 is drawn again.
  let done ← pick wait [23]
  let direct := execPlayCardHeadless env cs 1 20 (some 101) (choiceStream := [(1,0,.cards [23])])
  let disabled := fun (s : CombatState) id => ((pilesOf s 1).findCard id).bind fun c => c.enchantment.map (·.disabled)
  let events := fun (r : HeadlessCardResult) => r.history.filterMap fun
    | .cardDrawn _ _ _ id false => some ("draw", id)
    | .cardPlayFinished _ _ play _ => some ("end", play.cardId)
    | _ => none
  let plain := mkState [p] [mkAlly 101] [mkEnemy 200]
  let fast := execPlayCardHeadless env plain 1 20 (some 101)
  let (sync, true) := playCard plain (env.behaviorReg plain) 1 20 (some 101) | return false
  return !ok && rejected == cs && events fast == [("draw",21), ("draw",22), ("end",20)] &&
    (pilesOf sync 1).hand == (pilesOf fast.combat 1).hand && disabled sync 20 == some true &&
    events wait == [("draw",21), ("draw",22), ("end",21)] && disabled wait.combat 20 == some false &&
    disabled wait.combat 21 == some true && events done == [("draw",21), ("end",21), ("end",20)] &&
    disabled done.combat 20 == some true && autoIds direct == [21,21] &&
    (findC done.combat 200).currentHp == 68 && (findC done.combat 101).block == 5 &&
    done.pending.isNone && done.combat == direct.combat && done.sync == direct.sync &&
    wait.history ++ done.history == direct.history && wait.attributions ++ done.attributions == direct.attributions

private def emptyHandShuffleResume : Except String Bool := do
  let p := { (mkPlayer (hand := [defend 20]) (draw := [strike 21]) (discard := [defend 22])) with
    relics := [{ modelId := ModelId.mkRelic "UNCEASING_TOP" }] }
  let cs := mkState [p] [mkAlly (powers := [hellraiser, stratagem])] [mkEnemy 200]
  let play := execPlayCardHeadless vanillaEffectEnv cs 1 20 (some 101)
  let done ← pick play [21]
  let direct := execPlayCardHeadless vanillaEffectEnv cs 1 20 (some 101) (choiceStream := [(1,0,.cards [21])])
  return autoIds play == [21] && (findC play.combat 200).currentHp == 74 &&
    (pilesOf play.combat 1).hand.isEmpty && done.pending.isNone &&
    (pilesOf done.combat 1).hand.head?.any (·.instanceId == 21) &&
    (pilesOf done.combat 1).hand.length == 2 && done.combat == direct.combat &&
    done.sync == direct.sync && play.history ++ done.history == direct.history &&
    play.attributions ++ done.attributions == direct.attributions

private def auditDraws (history : List CombatHistoryEntryEx) : List (CardInstanceId × Bool) :=
  history.filterMap fun
    | .cardDrawn _ _ 1 id opening => some (id, opening)
    | _ => none

/-- Pagestorm interleaves a separate request between two opening draws. The
    outer return value is not the event log. Hellraiser is present but idle. -/
private def nestedDrawAccounting : Except String Bool := do
  let cards := [mkCard! "DAZED" 1 20, defend 21, mkCard! "BASH" 1 22, defend 23]
  let page := mkPow 10 "PAGESTORM_POWER" 101 1
  let expected := [(20, true), (21, false), (22, true)]
  for powers in [[page], [page, hellraiser]] do
    let start := mkState [mkPlayer (draw := cards)] [mkAlly (powers := powers)] [mkEnemy 200]
    let (cmd, batch) := drawCards start (vanillaBehaviorRegistry start) 1 2 true
    let effect ← runEffectM vanillaEffectEnv start (some 1) 101 (discard (EffectM.drawFor 1 2 true))
    let after := effect.combat
    let opening ← setupPlayerTurnResumable vanillaEffectEnv start 1 2
    let rules := after.history.toList.filterMap fun
      | .cardDrawn _ 1 id flag _ => some (id, flag)
      | _ => none
    unless batch.map (·.instanceId) == [20,22] && after == cmd && rules == expected &&
        auditDraws effect.history == expected && auditDraws opening.history == expected &&
        (pilesOf opening.combat 1).hand.map (·.instanceId) == [20,21,22] &&
        (pilesOf opening.combat 1).draw.map (·.instanceId) == [23] do return false
    let swift := { defend 24 with enchantment := some { modelId := ModelId.mkEnchantment "SWIFT", amount := 2 } }
    let cast := start.updatePlayer 1 fun p =>
      { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [swift] } }
    let r := execPlayCardHeadless vanillaEffectEnv cast 1 24 (some 101)
    unless r.accepted && r.error.isNone && r.pending.isNone &&
        auditDraws r.history == [(20,false), (21,false), (22,false)] do return false
  -- Fiddle vetoes only the nested request. The last hand slot stops it too,
  -- but in that case even the second opening card stays in the draw pile.
  let restricted := fun (hand : List CardInstance) (relics : List RelicInstance) => do
    let player := { mkPlayer (hand := hand) (draw := cards) with relics }
    let cs := mkState [player] [mkAlly (powers := [page])] [mkEnemy 200]
    let r ← runEffectM vanillaEffectEnv cs (some 1) 101 (discard (EffectM.drawFor 1 2 true))
    return (auditDraws r.history, (pilesOf r.combat 1).draw.map (·.instanceId))
  return (← restricted [] [{ modelId := ModelId.mkRelic "FIDDLE" }]) == ([(20,true),(21,true)], [22,23]) &&
    (← restricted ((List.range 9).map (fun i => defend (100+i))) []) == ([(20,true)], [21,22,23])

/-- A Stratagem selection is a move, not a draw. The next listener must see
    the selected card, and resumption must not recycle or draw a second time. -/
private def shuffleSelectionWindow : Except String Bool := do
  let observer : ModelId := ⟨"MODIFIER", "AFTER_SHUFFLE_OBSERVER"⟩
  let watch : HookBehavior :=
    { afterShuffle := fun _ player =>
        if player.combatState.any (fun st =>
            st.piles.hand.any (·.instanceId == 21) && st.piles.discard.isEmpty) then
          [.run (.gainStars 1 2)] else [] }
  let env := { vanillaEffectEnv with behaviorReg := fun cs mid =>
    if mid == observer then watch else vanillaBehaviorRegistry cs mid }
  let start := fun slots discard =>
    let hand := (List.range (10 - slots)).map (fun i => defend (100+i))
    { mkState [mkPlayer (hand := hand) (discard := discard)] [mkAlly (powers := [stratagem])] [mkEnemy 200] with
      modifiers := [observer] }
  let full := start 0 [defend 20, defend 21]
  let noRoom ← setupPlayerTurnResumable env full 1 2
  unless noRoom.pending.isNone && noRoom.combat.shuffleRng == full.shuffleRng &&
      auditDraws noRoom.history == [] && (pilesOf noRoom.combat 1).discard == [defend 20, defend 21] do return false
  for slots in [1,2] do
    let cs := start slots [defend 20, defend 21]
    let wait ← setupPlayerTurnResumable env cs 1 2
    let some p := wait.pending | return false
    let answer : Sts2Model.Multiplayer.ChoiceStream := [(1,p.choiceId,.cards [21])]
    let done ← resumeCardPlay env wait.combat p 0 answer wait.sync
    let direct ← setupPlayerTurnResumable env cs 1 2 (choiceStream := answer)
    let some pcs := (done.combat.findPlayer 1).bind (·.combatState) | return false
    unless wait.combat.shuffleRng != cs.shuffleRng && wait.combat.shuffleRng == done.combat.shuffleRng &&
        auditDraws wait.history == [] && done.pending.isNone && done.error.isNone &&
        pcs.stars == 2 && pcs.piles.hand.length == 10 &&
        pcs.piles.draw.map (·.instanceId) == (if slots == 1 then [20] else []) &&
        auditDraws done.history == (if slots == 1 then [] else [(20,true)]) &&
        wait.history ++ done.history == direct.history && done.sync == direct.sync && done.combat == direct.combat do
      return false
  let last ← setupPlayerTurnResumable env (start 2 [defend 21]) 1 2
  return last.pending.isNone && auditDraws last.history == [] &&
    (pilesOf last.combat 1).hand.map (·.instanceId) == (List.range 8).map (100 + ·) ++ [21]

/-- A standalone draw still runs the early Strike, then waits for Stratagem
    before resolving the next draw. The unused answer belongs to another seat. -/
private def synchronousDrawChoices : Except String Bool := do
  let player := mkPlayer (draw := [strike 20]) (discard := [defend 21])
  let cs := mkState [player] [mkAlly (powers := [hellraiser, stratagem])] [mkEnemy 200]
  let run := fun answers => runEffectM vanillaEffectEnv cs (some 1) 101
    (discard (EffectM.drawFor 1 2 false)) (choiceStream := answers)
  let .error missing := run [] | return false
  let .error invalid := run [(1, 0, .cards [99])] | return false
  let r ← run [(2, 0, .cards [42]), (1, 0, .cards [20])]
  let forced ← runEffectM vanillaEffectEnv
    (mkState [mkPlayer (discard := [defend 21])] [mkAlly (powers := [stratagem])] [mkEnemy 200])
    (some 1) 101 (discard (EffectM.drawFor 1 1 false))
  return missing == "missing card choice for player 1, choice 0" &&
    invalid == "invalid card choice for player 1, choice 0" &&
    r.stream == [(2, 0, .cards [42])] && r.sync.recordedChoices == [(1, 0, .cards [20])] &&
    autoIds r == [20] && (findC r.combat 200).currentHp == 74 &&
    auditDraws r.history == [(20,false), (21,false)] &&
    (pilesOf r.combat 1).hand.map (·.instanceId) == [20,21] &&
    forced.sync.recordedChoices.isEmpty && (forced.sync.reserveChoiceId 1).2 == 1 &&
    auditDraws forced.history == [] && (pilesOf forced.combat 1).hand == [defend 21]

def allPowerWave6DTests : List (String × Bool) :=
  [ ("wave6d_aggression_pulls_and_upgrades_discard_attacks", testAggression)
  , ("wave6d_calamity_generates_attacks_on_attack_play", testCalamity)
  , ("wave6d_call_of_the_void_generates_ethereal_cards", testCallOfTheVoid)
  , ("wave6d_creative_ai_generates_power_cards", testCreativeAi)
  , ("wave6d_ecstasy_transforms_sadness_to_joy", testEcstasy)
  , ("ecstasy_adjacent_joy_and_selection_stream", ecstasyBatch)
  , ("transform_batch_pile_order_before_soulbound", batchGenerationOrder)
  , ("transform_hex_and_ringing_owner_clone_and_removal", transformAfflictions)
  , ("wave6d_entropy_interactive_hand_transform", testEntropy)
  , ("wave6d_foregone_conclusion_interactive_draw_choice_and_remove", testForegoneConclusion)
  , ("wave6d_hello_world_amount_on_turn_start_distinct_commons", testHelloWorld)
  , ("wave6d_soulbound_adds_random_draw_souls_without_loop", testSoulbound)
  , ("wave6d_spectrum_shift_generates_distinct_colorless", testSpectrumShift)
  , ("wave6d_stratagem_interactive_shuffle_choose_draw", testStratagem)
  , ("wave6d_trash_to_treasure_owner_status_and_aeonglass_null_creator", testTrashToTreasure)
  , ("wave6d_tyranny_extra_draw_exhaust_and_all_303_powers_complete", testTyrannyAndAll304Powers)
  , ("chip_sly_after_shuffle_choice", chipRedraw.toOption == some true)
  , ("calculated_gamble_redraw_same_instance", gambleRedraw)
  , ("distilled_chaos_forced_and_no_shuffle", chaosForced)
  , ("mayhem_resumes_reserved_prefix", mayhemReserve.toOption == some true)
  , ("havoc_exhausts_only_live_remainder", havocReserve.toOption == some true)
  , ("puzzle_resume_between_hits", puzzleResume.toOption == some true)
  , ("puzzle_driver_defers_player_setup", puzzleDriver.toOption == some true)
  , ("puzzle_early_play_stops_lethal_batch", puzzleLethal.toOption == some true)
  , ("puzzle_nested_thorns_draw", puzzleThorns)
  , ("distilled_chaos_repeats_shuffle_after_hand_overflow", chaosFullHand.toOption == some true)
  , ("death_draw_resumes_before_cleanup_and_explosive_damage", deathDraw.toOption == some true)
  , ("spent_lizard_tail_clears_only_dead_orb_queue", spentTailAndDeath.toOption == some true)
  , ("empty_hand_draw_potion_preplay_and_opening", emptyHandDraw.toOption == some true)
  , ("empty_hand_shuffle_resumes_after_early_strike",
      emptyHandShuffleResume.toOption == some true && swiftDrawResume.toOption == some true)
  , ("draw_batch_excludes_nested_but_audit_includes_each_draw", nestedDrawAccounting.toOption == some true)
  , ("shuffle_choice_is_not_a_draw_and_updates_later_listeners", shuffleSelectionWindow.toOption == some true)
  , ("synchronous_draw_plays_strike_and_requires_shuffle_answer", synchronousDrawChoices.toOption == some true)
  ]

end Sts2Tests.PowerWave6DTests
