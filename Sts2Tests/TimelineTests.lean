/-
  Executable Showcase for the generic headless multiplayer timeline & simulator core:
  concurrent ActionQueueSet scheduling, early-resume buffering, keyframe seek equivalence
  with 64-bit FNV-1a checksums, viewer-perspective switching, potions + monster AI rounds,
  and generic OpaqueStateDelta fallback.
-/
import Sts2Model.Replay.TraceCodec
import Sts2Model.Content.Registry

namespace Sts2Tests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Multiplayer
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Mechanics
open Sts2Model.Replay

private def sampleBashCard : CardInstance :=
  { instanceId := 1001, modelId := ModelId.mkCard "BASH", ownerId := 1
  , cardType := .attack, rarity := .basic, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 2 }

private def sampleTwinStrikeCard : CardInstance :=
  { instanceId := 2001, modelId := ModelId.mkCard "TWIN_STRIKE", ownerId := 2
  , cardType := .attack, rarity := .common, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 1 }

private def sampleStrikePlusCard : CardInstance :=
  { instanceId := 2002, modelId := ModelId.mkCard "STRIKE_IRONCLAD", ownerId := 2
  , cardType := .attack, rarity := .basic, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 1, upgradeLevel := 1 }

private def sampleCoopGuardian : Creature :=
  { id := 200, modelId := ModelId.mkMonster "COOP_GUARDIAN", side := .enemy
  , currentHp := 34, maxHp := 34
  , monster := some { modelId := ModelId.mkMonster "COOP_GUARDIAN", currentMoveId := "SLAM" } }

private def sampleCoopInit : TimelineState :=
  let cP1 : Creature :=
    { id := 101, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1
    , currentHp := 80, maxHp := 80 }
  let cP2 : Creature :=
    { id := 102, modelId := ModelId.mkCharacter "SILENT", side := .player, playerId := some 2
    , currentHp := 70, maxHp := 70 }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , combatState := some { energy := 3, piles := { hand := [sampleBashCard] } } }
  let p2 : Player :=
    { playerId := 2, creatureId := 102, characterId := ModelId.mkCharacter "SILENT"
    , combatState := some { energy := 3, piles := { hand := [sampleTwinStrikeCard, sampleStrikePlusCard] } } }
  let cs : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1, cP2], enemies := [sampleCoopGuardian], players := [p1, p2]
    , rng := Rng.ofSeed 42 }
  { combat := some cs
  , queueSet := (ActionQueueSet.init [1, 2]).combatStarted
  , choiceSync := PlayerChoiceSynchronizer.init [1, 2] }

private def mkSamplePlayEv (seqIdx : Nat) (pid : PlayerId) (cid : CardInstanceId) (tid : CreatureId) : TimelineEvent :=
  { seqIdx := seqIdx, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := pid
  , kind := .combat { eventType := .gameAction, playerId := some pid, payload := some (.playCard cid (some tid)) } }

private def potionAndRoundEvents : List TimelineEvent :=
  [ mkSamplePlayEv 0 2 2001 200
  , mkSamplePlayEv 1 2 2002 200
  , mkSamplePlayEv 2 1 1001 200
  , { seqIdx := 3, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
    , kind := .endRoundAndRunEnemies }
  , { seqIdx := 4, actIndex := 0, floor := 1, roundNumber := 2, actorPlayerId := 1
    , kind := .opaqueStep { label := "COOP_BONUS", blockDeltas := [(101, 5)], energyDeltas := [(1, 1)] } } ]

def tl_01_concurrent_queues_player_choice_pause_resume : Bool :=
  let qs0 := (ActionQueueSet.init [1, 2]).combatStarted
  let (qs1, id1, acc1) := qs0.enqueue 1 .combatPlayPhaseOnly true true (.playCard 1001 (some 200))
  let (qs2, id2, acc2) := qs1.enqueue 2 .combatPlayPhaseOnly true true (.playCard 2001 (some 200))
  let (qs3, r1) := qs2.getReadyAction
  let (qs4, pauseOk) := qs3.pauseActionForPlayerChoice id1 { cancelPlayCardActions := true }
  -- Extra PlayCard queued by P1 while paused for choice must be canceled
  let (qs5, _, accCancelled) := qs4.enqueue 1 .combatPlayPhaseOnly true true (.playCard 1002 (some 200))
  -- Meanwhile P2's head action (`id2`) must be immediately ready and unblocked!
  let (qs6, r2) := qs5.getReadyAction
  let qs7 := qs6.popAction id2
  let (qs8, newId) := qs7.resumeAction id1
  let (_, r3) := qs8.getReadyAction
  acc1 && acc2 && !accCancelled && pauseOk &&
  qs5.canceledCount == 1 &&
  (r1.map (·.actionId) == some id1) &&
  (r2.map (·.actionId) == some id2) &&
  (r3.map (·.actionId) == some newId) &&
  (r3.map (·.state) == some .readyToResumeExecuting)

def tl_02_early_resume_buffered_before_pause : Bool :=
  let act : QueuedAction :=
    { actionId := 5, ownerId := 1, actionType := .combatPlayPhaseOnly
    , isPlayerDriven := true, isPlayCard := true, state := .executing
    , payload := .playCard 1001 none }
  let qs : ActionQueueSet :=
    { queues := [{ ownerId := 1, actions := [act], isCancellingCombatActions := false }]
    , nextActionId := 10, isInCombat := true }
  let (qs1, newId) := qs.resumeAction 5
  let (qs2, pausedOk) := qs1.pauseActionForPlayerChoice 5 {}
  let (_, readyOpt) := qs2.getReadyAction
  newId == 10 && pausedOk && qs2.waitingForResumption.isEmpty &&
  (readyOpt.map (·.actionId) == some 10) &&
  (readyOpt.map (·.state) == some .readyToResumeExecuting)

def tl_03_keyframe_seek_matches_full_replay_and_checksum : Bool :=
  let archive := buildArchive vanillaEffectEnv sampleCoopInit potionAndRoundEvents 2 1
  let indices := List.range (potionAndRoundEvents.length + 1)
  indices.all fun k =>
    let sSeek := seek vanillaEffectEnv archive k
    let sFull := replayEvents vanillaEffectEnv sampleCoopInit (potionAndRoundEvents.take k)
    sSeek == sFull && computeStateChecksum sSeek == computeStateChecksum sFull

def tl_04_viewer_switch_invariance : Bool :=
  let a1 := buildArchive vanillaEffectEnv sampleCoopInit potionAndRoundEvents 2 1
  let a2 := switchViewer a1 2
  let indices := List.range (potionAndRoundEvents.length + 1)
  indices.all fun k =>
    let s1 := seek vanillaEffectEnv a1 k
    let s2 := seek vanillaEffectEnv a2 k
    s1 == s2 && computeStateChecksum s1 == computeStateChecksum s2

def tl_05_potion_and_monster_ai_turn_cycle : Bool :=
  let initPot :=
    match sampleCoopInit.combat with
    | none => sampleCoopInit
    | some cs =>
        let csP := cs.updatePlayer 1 fun p =>
          { p with potions := [some { modelId := ModelId.mkPotion "FIRE_POTION" }] }
        { sampleCoopInit with combat := some csP }
  let evs : List TimelineEvent :=
    [ { seqIdx := 0, roundNumber := 1, actorPlayerId := 1
      , kind := .combat { eventType := .gameAction, playerId := some 1
                        , payload := some (.usePotion 0 (some 200)) } }
    , { seqIdx := 1, roundNumber := 1, actorPlayerId := 1, kind := .endRoundAndRunEnemies } ]
  let stFinal := replayEvents vanillaEffectEnv initPot evs
  match stFinal.combat with
  | none => false
  | some cs =>
      let eHp := (cs.findCreature 200).map (·.currentHp) |>.getD 999
      let p1Hp := (cs.findCreature 101).map (·.currentHp) |>.getD 999
      let p2Hp := (cs.findCreature 102).map (·.currentHp) |>.getD 999
      let hasPotHist := stFinal.combatHistory.any fun te =>
        match te.entry with | .potionUsed .. => true | _ => false
      let hasMonsterMove := stFinal.combatHistory.any fun te =>
        match te.entry with | .monsterPerformedMove _ _ 200 _ "SLAM" _ => true | _ => false
      -- Fire Potion dealt 20 unpowered dmg (34 -> 14), Guardian SLAM dealt 7 to P1 (80->73) & P2 (70->63), advanced to round 2
      eHp == 14 && p1Hp == 73 && p2Hp == 63 && cs.roundNumber == 2 &&
      hasPotHist && hasMonsterMove &&
      ((cs.findPlayer 1).bind (·.combatState)).map (·.energy) == some 3

def tl_06_opaque_state_delta_fallback : Bool :=
  let ev : TimelineEvent :=
    { seqIdx := 0, roundNumber := 1, actorPlayerId := 1
    , kind := .opaqueStep
        { label := "RELIC_CUSTOM_TRIGGER"
        , hpDeltas := [(200, -5)]
        , blockDeltas := [(101, 4)]
        , energyDeltas := [(1, 1)]
        , starsDeltas := [(2, 3)] } }
  let st := replayEvents vanillaEffectEnv sampleCoopInit [ev]
  match st.combat with
  | none => false
  | some cs =>
      let eHp := (cs.findCreature 200).map (·.currentHp) |>.getD 0
      let p1Blk := (cs.findCreature 101).map (·.block) |>.getD 0
      let p1Eng := ((cs.findPlayer 1).bind (·.combatState)).map (·.energy) |>.getD 0
      let p2Stars := ((cs.findPlayer 2).bind (·.combatState)).map (·.stars) |>.getD 0
      eHp == 29 && p1Blk == 4 && p1Eng == 4 && p2Stars == 3

def sampleTraceArchive : TimelineArchive :=
  buildArchive vanillaEffectEnv sampleCoopInit potionAndRoundEvents 2 1

def sampleTraceBundle : WireTraceBundle :=
  encodeArchiveBundle sampleTraceArchive 2

def tl_07_fork_timeline_matches_prefix_plus_alt : Bool :=
  let altEvs : List TimelineEvent :=
    [ mkSamplePlayEv 0 1 1001 200
    , mkSamplePlayEv 1 2 2001 200
    , mkSamplePlayEv 2 2 2002 200 ]
  let forked := forkTimeline vanillaEffectEnv sampleTraceArchive 0 altEvs
  let direct := replayEvents vanillaEffectEnv sampleCoopInit altEvs
  forked == direct && computeStateChecksum forked == computeStateChecksum direct

def tl_08_trace_json_roundtrip_preserves_seek_and_checksums : Bool :=
  let rawJson := serializeTraceJson sampleTraceBundle false
  match parseTraceJson rawJson with
  | .error _ => false
  | .ok decodedBundle =>
      match decodeArchiveBundle vanillaEffectEnv decodedBundle with
      | .error _ => false
      | .ok decodedArch =>
          let audit := verifyTraceChecksums vanillaEffectEnv decodedArch decodedBundle.expectedChecksums
          let indices := List.range (potionAndRoundEvents.length + 1)
          let loadedTurns := (sampleCoopInit.combat.map fun cs =>
            cs.players.filterMap fun p => p.combatState.map fun pcs => (p.playerId, pcs.turnNumber)).getD []
          let matchAll := indices.all fun k =>
            let s1 := seek vanillaEffectEnv sampleTraceArchive k
            let s2 := seek vanillaEffectEnv decodedArch k
            let expected := { s1 with combat := s1.combat.map fun cs =>
              { cs with historyComplete := false, historyLoadedDuringTurns := loadedTurns } }
            expected == s2 && computeStateChecksum s1 == computeStateChecksum s2
          audit.allMatched && matchAll

def tl_09_trace_json_rejects_unsupported_schema_version : Bool :=
  let badBundle : WireTraceBundle := { sampleTraceBundle with schemaVersion := 99 }
  match decodeArchiveBundle vanillaEffectEnv badBundle with
  | .error _ => true
  | .ok _    => false

def tl_10_verify_trace_checksums_detects_tampering : Bool :=
  let tampered :=
    match sampleTraceBundle.expectedChecksums with
    | [] => []
    | c :: rest => { c with checksum := "12345" } :: rest
  let audit := verifyTraceChecksums vanillaEffectEnv sampleTraceArchive tampered
  !audit.allMatched && audit.mismatches.length == 1

def tl_11_lifecycle_debuff_skip_tick_and_poison_doom : Bool := Id.run do
  let cP1 : Creature :=
    { id := 101, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1
    , currentHp := 80, maxHp := 80
    , powers := [{ mkPoisonPower 4 101 with instanceId := 10 }] }
  let cE1 : Creature :=
    { id := 200, modelId := ModelId.mkMonster "LC_VULN", side := .enemy
    , currentHp := 10, maxHp := 40
    , monster := some { modelId := ModelId.mkMonster "LC_VULN", currentMoveId := "HEX" } }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , combatState := some { energy := 3, baseMaxEnergy := 3 } }
  let lcBp : MonsterBlueprint :=
    { modelId := ModelId.mkMonster "LC_VULN"
    , stateMachine :=
        { initialStateId := "HEX", currentStateId := "HEX"
        , nodes := fun sid =>
            if sid == "HEX" then some { id := "HEX", kind := .move "HEX" true false } else none }
    , moveEffects := fun mid =>
        some { moveId := mid, effect := EffectM.applyPower .allAllies (mkVulnerablePower 1) (Dec.ofInt 2) } }
  let lcEnv : EffectEnv :=
    { vanillaEffectEnv with
      monsterBlueprint := fun mid =>
        if mid.entry == "LC_VULN" then some lcBp else vanillaEffectEnv.monsterBlueprint mid }
  let cs0 : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1], enemies := [cE1], players := [p1], nextInstanceId := 100 }
  -- Round 1 end: enemy applies Vulnerable 2 during enemy turn (skipNextDurationTick = true -> stays 2 at R1 end)
  -- Poison ticks at R2 player turn start: P1 takes 4 unblockable dmg (80 -> 76) & Poison decrements 4 -> 3.
  let .ok (cs1, _, _, _, _) := execEnemyTurnHeadless lcEnv cs0 | return false
  let p1AfterR1 := cs1.findCreature 101
  let vulnR1 := p1AfterR1.bind (·.getPower (ModelId.mkPower "VULNERABLE_POWER"))
  let poisR1 := p1AfterR1.bind (·.getPowerAmount (ModelId.mkPower "POISON_POWER") |> some)
  let okR1 :=
    (p1AfterR1.map (·.currentHp) == some 76) &&
    (vulnR1.map (·.amount) == some 2) &&
    (vulnR1.map (·.skipNextDurationTick) == some false) &&
    (poisR1 == some 3)
  -- Doom check: Doom >= enemy HP executes kill during BeforeSideTurnEnd(.enemy)
  let csDoom : CombatState :=
    cs0.updateCreature 200 fun c =>
      { c with powers := [{ mkDoomPower 12 200 with instanceId := 20 }] }
  let .ok (csAfterDoom, _, _, _, _) := execEnemyTurnHeadless lcEnv csDoom | return false
  let vulnDoom := (csAfterDoom.findCreature 101).bind (·.getPower (ModelId.mkPower "VULNERABLE_POWER"))
  let okDoom :=
    !csAfterDoom.isInProgress &&
    (csAfterDoom.findCreature 200).isNone &&
    vulnDoom.map (·.amount) == some 2 &&
    vulnDoom.map (·.skipNextDurationTick) == some true
  let csEnemyPois : CombatState :=
    cs0.updateCreature 200 fun c =>
      { c with powers := [{ mkPoisonPower 12 200 with instanceId := 21 }] }
  let .ok (csAfterPois, _, _, _, _) := execEnemyTurnHeadless lcEnv csEnemyPois | return false
  let okEnemyPoisKill :=
    !csAfterPois.isInProgress &&
    (csAfterPois.findCreature 200).isNone &&
    ((csAfterPois.findCreature 101).bind (·.getPower (ModelId.mkPower "VULNERABLE_POWER"))).isNone
  return okR1 && okDoom && okEnemyPoisKill

def tl_12_lifecycle_thorns_plating_ritual_and_orbs : Bool := Id.run do
  let cP1 : Creature :=
    { id := 101, modelId := ModelId.mkCharacter "DEFECT", side := .player, playerId := some 1
    , currentHp := 80, maxHp := 80
    , powers :=
        [ { mkThornsPower 4 101 with instanceId := 11 }
        , { mkPlatingPower 3 101 with instanceId := 12 }
        , { mkFocusPower 2 101 with instanceId := 13 } ] }
  let cE1 : Creature :=
    { id := 200, modelId := ModelId.mkMonster "LC_RITUAL", side := .enemy
    , currentHp := 50, maxHp := 50
    , monster := some { modelId := ModelId.mkMonster "LC_RITUAL", currentMoveId := "BUFF" } }
  let oq : OrbQueue :=
    { capacity := 3
    , orbs :=
        [ OrbInstance.mkDefault 1 .plasma
        , OrbInstance.mkDefault 2 .lightning ] }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT"
    , baseOrbSlots := 3
    , combatState := some { energy := 3, baseMaxEnergy := 3, orbQueue := oq } }
  let bp : MonsterBlueprint :=
    { modelId := ModelId.mkMonster "LC_RITUAL"
    , stateMachine :=
        { initialStateId := "BUFF", currentStateId := "BUFF"
        , nodes := fun sid =>
            if sid == "BUFF" then some { id := "BUFF", kind := .move "SLAM" true true }
            else if sid == "SLAM" then some { id := "SLAM", kind := .move "SLAM" true false }
            else none }
    , moveEffects := fun mid =>
        if mid == "BUFF" then
          some { moveId := mid, effect := EffectM.applyPower .self (mkRitualPower 1) (Dec.ofInt 2) }
        else
          some { moveId := mid, effect := EffectM.dealDamage .allAllies (Dec.ofInt 6) 1 DamageProps.monsterMove } }
  let lcEnv : EffectEnv :=
    { vanillaEffectEnv with
      monsterBlueprint := fun mid =>
        if mid.entry == "LC_RITUAL" then some bp else vanillaEffectEnv.monsterBlueprint mid }
  let cs0 : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1], enemies := [cE1], players := [p1], nextInstanceId := 100 }
  -- Turn 1: Plating +3 block (end player turn), Lightning (3+2=5 dmg -> enemy 45 HP),
  -- Enemy BUFF applies Ritual 2 (skipNextDurationTick cleared on R1 -> Strength stays 0),
  -- Turn 2 start: Turn 1 block NOT kept because TurnNumber became 2, wait turnNumber=2 clears block,
  -- Plating skips decay on player turn 1 only; at start of turn 2 Plating decays 3 -> 2, Plasma +1 energy -> 4!
  let .ok (cs1, _, _, _, _) := execEnemyTurnHeadless lcEnv cs0 | return false
  let okR1 :=
    (cs1.findCreature 200).map (·.currentHp) == some 45 &&
    (cs1.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "STRENGTH_POWER")) == some 0 &&
    (cs1.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "RITUAL_POWER")) == some 2 &&
    (cs1.findCreature 101).map (·.getPowerAmount (ModelId.mkPower "PLATING_POWER")) == some 2 &&
    ((cs1.findPlayer 1).bind (·.combatState)).map (·.energy) == some 4
  -- Turn 2: Lightning deals 5 more (45->40), Enemy SLAM (6 dmg) triggers P1 Thorns (40->36),
  -- Enemy AfterSideTurnEnd fires Ritual 2 -> Strength = 2!
  let .ok (cs2, _, _, _, _) := execEnemyTurnHeadless lcEnv cs1 | return false
  let okR2 :=
    (cs2.findCreature 200).map (·.currentHp) == some 36 &&
    (cs2.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "STRENGTH_POWER")) == some 2 &&
    (cs2.findCreature 101).map (·.getPowerAmount (ModelId.mkPower "PLATING_POWER")) == some 1
  return okR1 && okR2

def tl_13_tier2_card_and_potion_effects_and_upgrade : Bool := Id.run do
  let cP1 : Creature :=
    { id := 101, modelId := ModelId.mkCharacter "SILENT", side := .player, playerId := some 1
    , currentHp := 70, maxHp := 70 }
  let cE1 : Creature :=
    { id := 200, modelId := ModelId.mkMonster "BIG_DUMMY", side := .enemy
    , currentHp := 80, maxHp := 80 }
  let baseSucker : CardInstance :=
    { instanceId := 1001, modelId := ModelId.mkCard "SUCKER_PUNCH", ownerId := 1
    , cardType := .attack, rarity := .common, targetType := .anyEnemy
    , energyCost := CardEnergyCost.mkCanonical 1, upgradeLevel := 0 }
  let upgSucker : CardInstance := { baseSucker with instanceId := 1002, upgradeLevel := 1 }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "SILENT"
    , potions := [some { modelId := ModelId.mkPotion "HEART_OF_IRON" }, some { modelId := ModelId.mkPotion "POTION_OF_DOOM" }]
    , combatState := some { energy := 3, baseMaxEnergy := 3, piles := { hand := [baseSucker, upgSucker] } } }
  let cs0 : CombatState :=
    { combatId := 1, allies := [cP1], enemies := [cE1], players := [p1], nextInstanceId := 500 }
  let base := execPlayCardHeadless vanillaEffectEnv cs0 1 1001 (some 200)
  let upg := execPlayCardHeadless vanillaEffectEnv cs0 1 1002 (some 200)
  let (csBase, okB) := (base.combat, base.accepted && base.pending.isNone)
  let (csUpg, okU) := (upg.combat, upg.accepted && upg.pending.isNone)
  let .ok first := execUsePotionHeadless vanillaEffectEnv csBase 1 0 none | return false
  let .ok { combat := csPot2, .. } := execUsePotionHeadless vanillaEffectEnv first.combat 1 1 (some 200) | return false
  return okB && okU &&
  (csBase.findCreature 200).map (·.currentHp) == some 72 &&
  (csBase.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "WEAK_POWER")) == some 1 &&
  (csUpg.findCreature 200).map (·.currentHp) == some 70 &&
  (csUpg.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "WEAK_POWER")) == some 2 &&
  (csPot2.findCreature 101).map (·.getPowerAmount (ModelId.mkPower "PLATING_POWER")) == some 7 &&
  (csPot2.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "DOOM_POWER")) == some 33

def tl_14_tier2_monster_ascension_scaling : Bool := Id.run do
  let mkInit (asc : Nat) : CombatState :=
    let cP1 : Creature :=
      { id := 101, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1
      , currentHp := 80, maxHp := 80 }
    let cE1 : Creature :=
      { id := 200, modelId := ModelId.mkMonster "CALCIFIED_CULTIST", side := .enemy
      , currentHp := 40, maxHp := 40
      , monster := some { modelId := ModelId.mkMonster "CALCIFIED_CULTIST", currentMoveId := "INCANTATION_MOVE" } }
    let p1 : Player :=
      { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
      , combatState := some { energy := 3, baseMaxEnergy := 3 } }
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , ascensionLevel := asc, allies := [cP1], enemies := [cE1], players := [p1], nextInstanceId := 500 }
  -- Round 1: INCANTATION_MOVE applies Ritual 2 (skipped at R1 end); Round 2: DARK_STRIKE_MOVE deals 9 at A0 vs 11 at A9
  let .ok (a0R1, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv (mkInit 0) | return false
  let .ok (a0R2, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv a0R1 | return false
  let .ok (a9R1, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv (mkInit AscensionLevel.deadlyEnemies.toNat) |
    return false
  let .ok (a9R2, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv a9R1 | return false
  return (a0R2.findCreature 101).map (·.currentHp) == some (80 - 9) &&
  (a9R2.findCreature 101).map (·.currentHp) == some (80 - 11) &&
  (a9R2.findCreature 200).map (·.getPowerAmount (ModelId.mkPower "STRENGTH_POWER")) == some 2

def tl_15_strict_card_routing_rejects_unknown_and_halts_replay : Bool :=
  match sampleCoopInit.combat with
  | none => false
  | some cs =>
      let unknown :=
        { sampleBashCard with
          instanceId := 1002
          modelId := ModelId.mkCard "UNKNOWN_TEST_ATTACK"
          baseDamage := Dec.ofNat 12
          baseStarCost := 1 }
      let flash :=
        { sampleBashCard with
          instanceId := 1003
          modelId := ModelId.mkCard "FLASH_OF_STEEL"
          rarity := .uncommon
          energyCost := CardEnergyCost.mkCanonical 0 }
      let pcs : PlayerCombatState :=
        { energy := 3, stars := 2, piles := { hand := [unknown, flash], draw := [sampleBashCard] } }
      let cs := cs.updatePlayer 1 fun p => { p with combatState := some pcs }
      let init := { sampleCoopInit with combat := some cs }
      let first := mkSamplePlayEv 37 1 unknown.instanceId 200
      let next := mkSamplePlayEv 38 1 flash.instanceId 200
      let strict := execPlayCardHeadless vanillaEffectEnv cs 1 unknown.instanceId (some 200)
      let guardCard :=
        { unknown with modelId := ModelId.mkCard "UNKNOWN_TEST_BLOCK", cardType := .skill
                     , gainsBlock := true, baseBlock := Dec.ofNat 12 }
      let guardCs := cs.updatePlayer 1 fun p =>
        { p with combatState := some { pcs with piles.hand := [guardCard, flash] } }
      let guardPlay := execPlayCardHeadless vanillaEffectEnv guardCs 1 guardCard.instanceId (some 200)
      let failed := replayEvents vanillaEffectEnv init [first]
      let flashOnly := replayEvents vanillaEffectEnv init [next]
      let flashPlayer := flashOnly.combat.bind (·.findPlayer 1) |>.bind (·.combatState)
      let msg := s!"unmodeled card: {unknown.modelId.entry}"
      !strict.accepted && strict.error == some msg && strict.combat == cs &&
      !guardPlay.accepted && guardPlay.error == some "unmodeled card: UNKNOWN_TEST_BLOCK" &&
      guardPlay.combat == guardCs &&
      failed.actionError == some s!"step {first.seqIdx}: {msg}" &&
      failed.combat == some cs && replayEvents vanillaEffectEnv init [first, next] == failed &&
      flashOnly.actionError.isNone &&
      (flashOnly.combat.bind (·.findCreature 200)).map (·.currentHp) == some 29 &&
      flashPlayer.any (fun p => p.piles.hand == [unknown, sampleBashCard])

def tl_16_combat_pile_choice_keeps_queued_play : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let headbutt := { sampleBashCard with modelId := ModelId.mkCard "HEADBUTT", energyCost := CardEnergyCost.mkCanonical 1 }
  let flash := { headbutt with instanceId := 1002, modelId := ModelId.mkCard "FLASH_OF_STEEL", energyCost := CardEnergyCost.mkCanonical 0 }
  let discarded := { sampleBashCard with instanceId := 1003 }
  let chosen := { discarded with instanceId := 1004 }
  let pcs : PlayerCombatState :=
    { energy := 3, piles := { hand := [headbutt, flash], discard := [discarded, chosen] } }
  let combat := initial.updatePlayer 1 fun p => { p with combatState := some pcs }
  let start := { sampleCoopInit with combat := some combat }
  let waiting := replayStep vanillaEffectEnv start (mkSamplePlayEv 0 1 headbutt.instanceId 200)
  let some pending := waiting.pendingCards.head? | return false
  let some action := (waiting.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) | return false
  let queued := replayStep vanillaEffectEnv waiting (mkSamplePlayEv 1 1 flash.instanceId 200)
  let answer : CombatReplayEvent :=
    { eventType := .playerChoice, playerId := some 1, choiceId := some pending.choiceId
      choiceResult := some (.cards [chosen.instanceId]) }
  let answered := replayStep vanillaEffectEnv queued { seqIdx := 2, kind := .combat answer }
  let final := replayStep vanillaEffectEnv answered
    { seqIdx := 3, kind := .combat { eventType := .resumeAction, actionId := some action.actionId } }
  return final.cardChoiceError.isNone && final.pendingCards.isEmpty &&
    answered.choiceSync.recordedChoices == [(1, pending.choiceId, .cards [chosen.instanceId])] &&
    final.choiceSync == answered.choiceSync && final.choiceStream.isEmpty &&
    (final.combat.bind (·.findCreature 200)).any (·.currentHp == 20) &&
    ((final.combat.bind (·.findPlayer 1)).bind (·.combatState)).any (fun p =>
      p.energy == 2 && p.piles.hand == [chosen] &&
      p.piles.discard.map (·.instanceId) == [discarded.instanceId, headbutt.instanceId, flash.instanceId])

def tl_17_generated_hand_choice_cancels_queued_play : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let brand :=
    { sampleBashCard with
      modelId := ModelId.mkCard "BRAND"
      cardType := .skill
      targetType := .self
      energyCost := CardEnergyCost.mkCanonical 0
      upgradeLevel := 1 }
  let flash :=
    { sampleBashCard with
      instanceId := 1002
      modelId := ModelId.mkCard "FLASH_OF_STEEL"
      energyCost := CardEnergyCost.mkCanonical 0 }
  let chosen := { sampleBashCard with instanceId := 1003 }
  let pcs : PlayerCombatState := { energy := 3, piles := { hand := [brand, flash, chosen] } }
  let start := { sampleCoopInit with combat := some (initial.updatePlayer 1 fun p => { p with combatState := some pcs }) }
  let waiting := replayStep vanillaEffectEnv start (mkSamplePlayEv 0 1 brand.instanceId 101)
  let some pending := waiting.pendingCards.head? | return false
  let some action := (waiting.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) | return false
  let next := replayStep vanillaEffectEnv waiting (mkSamplePlayEv 1 1 flash.instanceId 200)
  let answer : CombatReplayEvent :=
    { eventType := .playerChoice, playerId := some 1, choiceId := some pending.choiceId
      choiceResult := some (.cards [chosen.instanceId]) }
  let answered := replayStep vanillaEffectEnv next { seqIdx := 2, kind := .combat answer }
  let final := replayStep vanillaEffectEnv answered
    { seqIdx := 3, kind := .combat { eventType := .resumeAction, actionId := some action.actionId } }
  let player := (final.combat.bind (·.findPlayer 1)).bind (·.combatState)
  let strength := ModelId.mkPower "STRENGTH_POWER"
  return final.cardChoiceError.isNone && final.pendingCards.isEmpty &&
    final.queueSet.canceledCount == waiting.queueSet.canceledCount + 1 &&
    (waiting.combat.bind (·.findCreature 101)).any (fun c => c.currentHp == 79 && !c.hasPower strength) &&
    (final.combat.bind (·.findCreature 101)).any (fun c => c.currentHp == 79 && c.getPowerAmount strength == 2) &&
    (final.combat.bind (·.findCreature 200)).any (·.currentHp == 34) &&
    player.any (fun p => p.piles.hand == [flash] && p.piles.exhaust == [chosen] &&
      p.piles.discard.map (·.instanceId) == [brand.instanceId])

def tl_18_history_dependent_card_rejects_snapshot_without_history : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let card :=
    { sampleBashCard with
      modelId := ModelId.mkCard "VOLTAIC"
      cardType := .skill
      targetType := .self
      energyCost := CardEnergyCost.mkCanonical 3 }
  let pcs : PlayerCombatState := { energy := 3, piles.hand := [card] }
  let combat := (initial.updatePlayer 1 fun p => { p with combatState := some pcs })
    |>.recordHistory (.orbChanneled 1 .player 1 .lightning)
    |>.recordHistory (.orbChanneled 1 .player 1 .frost)
    |>.recordHistory (.orbChanneled 1 .player 2 .lightning)
  let live := execPlayCardHeadless vanillaEffectEnv combat 1 card.instanceId none
  let liveOrbs := (live.combat.findPlayer 1).bind (·.combatState) |>.map (·.orbQueue.orbs.map (·.kind))
  let .ok restored := decodeCombatSnapshot (encodeCombatSnapshot combat) | return false
  let rejected := execPlayCardHeadless vanillaEffectEnv restored 1 card.instanceId none
  let helix := { sampleBashCard with modelId := ModelId.mkCard "HELIX_DRILL" }
  let incomplete := restored.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [helix] } }
  let helixRejected := execPlayCardHeadless vanillaEffectEnv incomplete 1 helix.instanceId (some 200)
  return live.accepted && liveOrbs == some [.lightning] && !rejected.accepted &&
    rejected.combat == restored && rejected.error == some "missing combat history for card: VOLTAIC" &&
    !helixRejected.accepted && helixRejected.combat == incomplete &&
    helixRejected.error == some "missing combat history for card: HELIX_DRILL"

def tl_19_draw_then_topdeck_cancels_queued_play : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let glimmer :=
    { sampleBashCard with
      modelId := ModelId.mkCard "GLIMMER"
      cardType := .skill
      targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1 }
  let queued := { sampleBashCard with instanceId := 1002 }
  let draw := [1011, 1012, 1013, 1014].map fun id => { sampleBashCard with instanceId := id }
  let pcs : PlayerCombatState := { energy := 3, piles := { hand := [glimmer, queued], draw := draw } }
  let start := { sampleCoopInit with combat := some (initial.updatePlayer 1 fun p => { p with combatState := some pcs }) }
  let waiting := replayStep vanillaEffectEnv start (mkSamplePlayEv 0 1 glimmer.instanceId 101)
  let some pending := waiting.pendingCards.head? | return false
  let some action := (waiting.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) | return false
  let canceled := replayStep vanillaEffectEnv waiting (mkSamplePlayEv 1 1 queued.instanceId 200)
  let answer : CombatReplayEvent :=
    { eventType := .playerChoice, playerId := some 1, choiceId := some pending.choiceId
      choiceResult := some (.cards [1012]) }
  let answered := replayStep vanillaEffectEnv canceled { seqIdx := 2, kind := .combat answer }
  let final := replayStep vanillaEffectEnv answered
    { seqIdx := 3, kind := .combat { eventType := .resumeAction, actionId := some action.actionId } }
  let player := (final.combat.bind (·.findPlayer 1)).bind (·.combatState)
  return final.cardChoiceError.isNone && final.pendingCards.isEmpty &&
    final.queueSet.canceledCount == waiting.queueSet.canceledCount + 1 &&
    player.any fun p => p.energy == 2 && p.piles.hand.map (·.instanceId) == [1002, 1011, 1013] &&
      p.piles.draw.map (·.instanceId) == [1012, 1014] && p.piles.discard == [glimmer]

def tl_20_adaptive_strike_clone_remains_free : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let adaptive :=
    { sampleBashCard with modelId := ModelId.mkCard "ADAPTIVE_STRIKE", upgradeLevel := 1, tags := [.strike] }
  let hologram :=
    { sampleBashCard with
      instanceId := 1002
      modelId := ModelId.mkCard "HOLOGRAM"
      cardType := .skill
      targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1
      keywords := [.exhaust] }
  let pcs : PlayerCombatState := { energy := 3, piles.hand := [adaptive, hologram] }
  let combat := initial.updateCreature 200 (fun c => { c with currentHp := 80, maxHp := 80 })
    |>.updatePlayer 1 (fun p => { p with combatState := some pcs })
  let copyId := combat.nextInstanceId
  let first := execPlayCardHeadless vanillaEffectEnv combat 1 adaptive.instanceId (some 200)
  let pick := execPlayCardHeadless vanillaEffectEnv first.combat 1 hologram.instanceId none
  let some pending := pick.pending | return false
  let .ok fetched := resumeCardPlay vanillaEffectEnv pick.combat pending 2
    [(1, pending.choiceId, .cards [copyId])] pick.sync | return false
  let second := execPlayCardHeadless vanillaEffectEnv fetched.combat 1 copyId (some 200)
  let player := (second.combat.findPlayer 1).bind (·.combatState)
  return first.accepted && second.accepted &&
    (second.combat.findCreature 200).any (·.currentHp == 34) &&
    player.any fun p => p.energy == 0 &&
      p.piles.discard.map (fun c => (c.instanceId, c.energyCost.getWithModifiers false)) ==
        [(adaptive.instanceId, 2), (copyId + 1, 0), (copyId, 0)]

def tl_21_star_x_relic_counter_roundtrip : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let dust : RelicInstance := { modelId := ModelId.mkRelic "GALACTIC_DUST", counter := 8 }
  let melted : RelicInstance := { modelId := ModelId.mkRelic "CHEMICAL_X", isMelted := true }
  let stardust :=
    { sampleBashCard with
      modelId := ModelId.mkCard "STARDUST"
      targetType := .randomEnemy
      energyCost := CardEnergyCost.mkCanonical 0
      hasStarCostX := true }
  let pcs : PlayerCombatState := { energy := 3, stars := 3, piles.hand := [stardust] }
  let combat := initial.updatePlayer 1 fun p => { p with combatState := some pcs, relics := [dust, melted] }
  let wire := Lean.toJson (encodeCombatSnapshot combat)
  let .ok encoded := Lean.fromJson? wire | return false
  let .ok restored := decodeCombatSnapshot encoded | return false
  let played := execPlayCardHeadless vanillaEffectEnv restored 1 stardust.instanceId none
  return played.accepted &&
    (played.combat.findCreature 200).any (·.currentHp == 19) &&
    (played.combat.findCreature 101).any (·.block == 10) &&
    (played.combat.findPlayer 1).any (fun p =>
      p.combatState.any (·.stars == 0) && p.relics == [{ dust with counter := 1 }, melted])

def tl_22_scrawl_upgrade_keywords_roundtrip : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let scrawl :=
    { sampleBashCard with
      modelId := ModelId.mkCard "SCRAWL", cardType := .skill, targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1, keywords := [.exhaust, .retain], upgradeLevel := 1 }
  let base := { scrawl with instanceId := 1002, keywords := [.exhaust], upgradeLevel := 0 }
  let pcs : PlayerCombatState := { energy := 3, piles.hand := [base, scrawl] }
  let combat := initial.updatePlayer 1 fun p => { p with combatState := some pcs }
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot combat)) | return false
  let .ok restored := decodeCombatSnapshot wire | return false
  let .ok (next, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv restored | return false
  let played := execPlayCardHeadless vanillaEffectEnv next 1 scrawl.instanceId none
  return played.accepted && ((played.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
    (p.piles.hand.map (·.instanceId)) == [base.instanceId] &&
    (p.piles.exhaust.map (·.instanceId)) == [scrawl.instanceId])

def tl_23_generated_shiv_keeps_damage_through_snapshot : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let moon :=
    { sampleBashCard with
      modelId := ModelId.mkCard "THE_MOON", cardType := .skill, targetType := .self
      energyCost := CardEnergyCost.mkCanonical 0, keywords := [.exhaust], upgradeLevel := 1 }
  let second := { sampleCoopGuardian with id := 201 }
  let power := fun id entry amount stackType =>
    { instanceId := id, modelId := ModelId.mkPower entry, ownerId := 101, powerType := .buff
      , stackType, amount : PowerInstance }
  let armed := { initial with enemies := initial.enemies ++ [second], nextInstanceId := 3000 }
  let armed := armed.updateCreature 101 (fun c => { c with powers :=
    [power 7 "FAN_OF_KNIVES_POWER" 1 .single, power 8 "ACCURACY_POWER" 4 .counter] })
  let armed := armed.updatePlayer 1 fun p => { p with combatState := some { piles.hand := [moon] } }
  let made := execPlayCardHeadless vanillaEffectEnv armed 1 moon.instanceId none
  unless made.accepted do return false
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot made.combat)) | return false
  let .ok restored := decodeCombatSnapshot wire | return false
  let some shiv := ((restored.findPlayer 1).bind (·.combatState)).bind (·.piles.hand.head?) | return false
  let played := execPlayCardHeadless vanillaEffectEnv restored 1 shiv.instanceId none
  return played.accepted &&
    played.combat.enemies.map (·.currentHp) == [24, 24] &&
    ((played.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.piles.exhaust.map (·.instanceId) == [moon.instanceId, shiv.instanceId] &&
      p.piles.hand.length == 9)

def tl_24_quiver_preserves_arrow_slots_after_snapshot : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let quiver :=
    { sampleBashCard with
      modelId := ModelId.mkCard "QUIVER", cardType := .power, targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1, upgradeLevel := 1 }
  let arrows : List ArrowSlot := [{status := .away}, {status := .retrieved}]
  let combat := initial.updatePlayer 1 fun p =>
    { p with combatState := some { energy := 3, piles.hand := [quiver], arrows } }
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot combat)) | return false
  let .ok restored := decodeCombatSnapshot wire | return false
  let played := execPlayCardHeadless vanillaEffectEnv restored 1 quiver.instanceId none
  let ready : ArrowSlot := { status := .retrieved }
  return played.accepted && ((played.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
    p.arrows == arrows ++ [ready] && p.availableArrowCount == 2)

def tl_25_cho_barbs_reflects_through_enemy_turn : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let barbs :=
    { sampleBashCard with
      modelId := ModelId.mkCard "CHO_BARBS", cardType := .skill, targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1, tags := [.cho] }
  let initial := initial.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [barbs] } }
  let initial := initial.updateCreature 101 fun c => { c with powers := [mkThornsPower 2 101] }
  let played := execPlayCardHeadless vanillaEffectEnv initial 1 barbs.instanceId none
  let .ok (next, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv played.combat | return false
  return played.accepted && (next.findCreature 200).any (·.currentHp == 30) &&
    (next.findCreature 101).any (fun c =>
      c.getPowerAmount (ModelId.mkPower "THORNS_POWER") == 2 &&
      !c.hasPower (ModelId.mkPower "CHO_BARBS_POWER"))

def tl_26_reptile_trinket_tracks_the_potion_owner : Bool := Id.run do
  let some combat := sampleCoopInit.combat | return false
  let pot := fun entry => (some { modelId := ModelId.mkPotion entry } : Option PotionInstance)
  let combat := combat.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := ModelId.mkRelic "REPTILE_TRINKET" }],
             potions := [pot "STRENGTH_POTION", pot "FIRE_POTION"] }
  let combat := combat.updatePlayer 2 fun p => { p with potions := [pot "BLOCK_POTION"] }
  let .ok { combat := allyUsed, .. } := execUsePotionHeadless vanillaEffectEnv combat 2 0 (some 102) | return false
  let .ok { combat := drank, .. } := execUsePotionHeadless vanillaEffectEnv allyUsed 1 0 (some 101) | return false
  let str := ModelId.mkPower "STRENGTH_POWER"
  let temp := ModelId.mkPower "REPTILE_TRINKET_POWER"
  let bash := execPlayCardHeadless vanillaEffectEnv drank 1 sampleBashCard.instanceId (some 200)
  let .ok (expired, _, _, _, _) := execEnemyTurnHeadless vanillaEffectEnv bash.combat | return false
  let lethal := combat.updateCreature 200 fun c => { c with currentHp := 17 }
  let .ok won := execUsePotionHeadless vanillaEffectEnv lethal 1 1 (some 200) | return false
  return bash.accepted && won.outcome == .victory &&
    (allyUsed.findCreature 101).any (fun c => !c.hasPower temp) &&
    (allyUsed.findCreature 102).any (fun c => c.block == 12 && !c.hasPower temp) &&
    (drank.findPlayer 1).any (fun p => p.potions == [none, pot "FIRE_POTION"]) &&
    (drank.findCreature 101).any (fun c => c.getPowerAmount str == 5 && c.getPowerAmount temp == 3) &&
    (bash.combat.findCreature 200).any (·.currentHp == 21) &&
    (expired.findCreature 101).any (fun c => c.getPowerAmount str == 2 && !c.hasPower temp) &&
    (won.combat.findCreature 101).any (fun c => !c.hasPower str && !c.hasPower temp) &&
    won.history.map (·.kindName) == ["DamageReceived", "PotionUsed"]

def tl_27_unmodeled_potion_halts_without_consuming : Bool := Id.run do
  let some combat := sampleCoopInit.combat | return false
  let combat := combat.updatePlayer 1 fun p =>
    { p with potions := [some { modelId := ModelId.mkPotion "UNMODELED_TEST_POTION" }] }
  let init := { sampleCoopInit with combat := some combat }
  let use : TimelineEvent :=
    { seqIdx := 0, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
    , kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.usePotion 0 none) } }
  let failed := replayStep vanillaEffectEnv init use
  return failed.actionError == some "step 0: unmodeled potion: UNMODELED_TEST_POTION" &&
    failed.combat == some combat && failed.combatHistory.isEmpty &&
    replayStep vanillaEffectEnv failed (mkSamplePlayEv 1 1 sampleBashCard.instanceId 200) == failed

def tl_28_potion_recipient_is_not_the_owner : Bool := Id.run do
  let some combat := sampleCoopInit.combat | return false
  let pot := fun entry => (some { modelId := ModelId.mkPotion entry } : Option PotionInstance)
  let combat := combat.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := ModelId.mkRelic "REPTILE_TRINKET" }],
             potions := [pot "RADIANT_TINCTURE", pot "FIRE_POTION", pot "FOCUS_POTION"] }
  let .ok { combat := buffed, .. } := execUsePotionHeadless vanillaEffectEnv combat 1 0 (some 102) | return false
  let cancelled := execUsePotionResumable vanillaEffectEnv buffed 1 1 (some 102)
  let .ok { combat := afterFocus, .. } := execUsePotionHeadless vanillaEffectEnv cancelled.combat 1 2 (some 102) | return false
  let temp := ModelId.mkPower "REPTILE_TRINKET_POWER"
  let hasPowerFrom := fun (cs : CombatState) cid power amount applier =>
    ((cs.findCreature cid).bind fun c => c.getPower (ModelId.mkPower power)).any
      (fun p => p.amount == amount && p.applierId == some applier)
  return !cancelled.accepted && !cancelled.requireComplete.isOk && cancelled.combat == buffed &&
    ((afterFocus.findPlayer 1).bind (·.combatState)).any (·.energy == 3) &&
    ((afterFocus.findPlayer 2).bind (·.combatState)).any (·.energy == 4) &&
    hasPowerFrom afterFocus 102 "RADIANCE_POWER" 3 101 &&
    hasPowerFrom afterFocus 102 "FOCUS_POWER" 2 102 &&
    (afterFocus.findCreature 101).any (fun c => c.getPowerAmount temp == 6) &&
    (afterFocus.findCreature 102).any (fun c => !c.hasPower temp)

def tl_29_team_cards_preserve_creator_and_skip_ineligible_targets : Bool :=
  let scenario := fun (upgraded dead : Bool) => Id.run do
    let some combat := sampleCoopInit.combat | return false
    let cards : List (String × Nat × Bool) :=
      [("HUDDLE_UP", 1, true), ("ENERGY_SURGE", 1, true), ("RALLY", 2, false),
       ("PLOT", 1, false), ("SELF_DEPRECATE", 1, false), ("GLIMPSE_BEYOND", 1, true)]
    let hand := cards.zipIdx.map fun ((id, cost, exhaust), i) =>
      { sampleBashCard with
        instanceId := 1001 + i
        modelId := ModelId.mkCard id
        cardType := .skill
        targetType := .allAllies
        energyCost := CardEnergyCost.mkCanonical cost
        upgradeLevel := if upgraded then 1 else 0
        keywords := if exhaust then [.exhaust] else [] }
    let filler := fun owner start count => (List.range count).map fun i =>
      { sampleBashCard with instanceId := start + i, ownerId := owner }
    let pet : Creature :=
      { id := 103, modelId := ModelId.mkMonster "OSTY", side := .player
      , petOwnerId := some 1, currentHp := 8, maxHp := 8 }
    let combat := { combat with allies := combat.allies ++ [pet], nextInstanceId := 4000 }
    let combat := combat.updateCreature 101 fun c => { c with powers := [mkDexterityPower 2 101] }
    let combat := combat.updateCreature 102 fun c => { c with currentHp := if dead then 0 else c.currentHp }
    let combat := combat.updatePlayer 1 fun p =>
      { p with combatState := some { energy := 9, piles := { hand, draw := filler 1 1011 3 } } }
    let combat := combat.updatePlayer 2 fun p =>
      { p with combatState := some { energy := 3, piles := { hand := filler 2 5001 8, draw := filler 2 5011 3 } } }
    let mut state := combat
    let mut draws : List PlayerId := []
    let mut generated : List (PlayerId × Option PlayerId) := []
    for card in hand do
      let played := execPlayCardHeadless vanillaEffectEnv state 1 card.instanceId none
      if !played.accepted then return false
      for entry in played.history do
        match entry with
        | .cardDrawn _ _ owner _ _ => draws := owner :: draws
        | .cardGenerated _ _ owner _ creator => generated := (owner, creator) :: generated
        | _ => pure ()
      state := played.combat
    let amount := if upgraded then 3 else 2
    let joy := if upgraded then 2 else 1
    let souls := amount + 1
    let blk := if upgraded then 19 else 14
    let deferred := ModelId.mkPower "DRAW_CARDS_NEXT_TURN_POWER"
    let checkCreature := fun id block draw =>
      (state.findCreature id).any (fun c => c.block == block && c.getPowerAmount deferred == draw)
    let p1 := (state.findPlayer 1).bind (·.combatState)
    let p2 := (state.findPlayer 2).bind (·.combatState)
    let entry := fun name (card : CardInstance) => card.modelId == ModelId.mkCard name
    return draws.reverse == List.replicate amount 1 ++ (if dead then [] else [2, 2]) &&
      generated.reverse == [(1, some 1)] ++
        (if dead then [] else List.replicate joy (2, some 1)) ++
        List.replicate souls (1, some 1) ++ (if dead then [] else List.replicate souls (2, some 1)) &&
      checkCreature 101 blk (Int.ofNat amount) &&
      checkCreature 102 (if dead then 0 else blk) (if dead then 0 else Int.ofNat amount) &&
      checkCreature 103 0 0 &&
      p1.any (fun p => p.energy == 2 + amount && p.piles.hand.any (entry "SADNESS") &&
        (p.piles.draw.filter (entry "SOUL")).length == souls) &&
      p2.any (fun p => p.energy == (if dead then 3 else 3 + amount) &&
        p.piles.hand.length == (if dead then 8 else 10) &&
        (p.piles.discard.filter (entry "JOY")).length == (if dead then 0 else joy) &&
        (p.piles.draw.filter (entry "SOUL")).length == (if dead then 0 else souls)) &&
      state.rng.counter == combat.rng.counter + (if dead then souls else 2 * souls)
  scenario false false && scenario true false && scenario true true

def tl_30_buffer_consumes_only_real_hp_loss : Bool := Id.run do
  let some combat := sampleCoopInit.combat | return false
  let combat := combat.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := ModelId.mkRelic "TUNGSTEN_ROD" }],
             potions := [some { modelId := ModelId.mkPotion "LUCKY_TONIC" }] }
  let combat := combat.updateCreature 101 fun c => { c with block := 5 }
  let .ok { combat := prepared, .. } := execUsePotionHeadless vanillaEffectEnv combat 1 0 none | return false
  let strike := fun (cs : CombatState) (amount : Dec) =>
    Sts2Model.Command.damageSingleTarget cs (vanillaEffectEnv.behaviorReg cs) 101 amount
      DamageProps.monsterMove (some 200) none
  let (rod, results) := strike prepared (Dec.ofNat 6)
  let withoutRod := rod.updatePlayer 1 fun p => { p with relics := [] }
  let (fractional, _) := strike withoutRod (Dec.ofScaled 5 1)
  let (buffered, _) := strike fractional (Dec.ofNat 6)
  let (hit, _) := strike buffered (Dec.ofNat 6)
  let buffer := ModelId.mkPower "BUFFER_POWER"
  let check := fun (cs : CombatState) hp stacks =>
    (cs.findCreature 101).any (fun c => c.currentHp == hp && c.getPowerAmount buffer == stacks)
  return results.any (fun r => r.receiverId == 101 && r.wasFullyBlocked && r.blockedDamage == 5) &&
    check rod 80 1 && check fractional 80 1 && check buffered 80 0 && check hit 74 0

def tl_31_health_effects_track_recipient_and_card_source : Bool := Id.run do
  let some combat := sampleCoopInit.combat | return false
  let flame :=
    { sampleBashCard with
      modelId := ModelId.mkCard "BRIGHTEST_FLAME"
      energyCost := CardEnergyCost.mkCanonical 0
      cardType := .skill
      targetType := .self
      upgradeLevel := 1 }
  let pot := fun id => (some { modelId := ModelId.mkPotion id } : Option PotionInstance)
  let drawn := (List.range 3).map fun i => { sampleBashCard with instanceId := 1010 + i }
  let combat := combat.updatePlayer 1 fun p =>
    { p with
      potions := [pot "FRUIT_JUICE", pot "BLOOD_POTION", pot "LUCKY_TONIC"]
      combatState := some { energy := 3, piles.hand := [flame], piles.draw := drawn } }
  let combat := combat.updateCreature 101 fun c => { c with block := 9 }
  let combat := combat.updateCreature 102 fun c => { c with currentHp := 50, maxHp := 72 }
  let .ok juiced := execUsePotionHeadless vanillaEffectEnv combat 1 0 (some 102) | return false
  let .ok healed := execUsePotionHeadless vanillaEffectEnv juiced.combat 1 1 (some 102) | return false
  let .ok armed := execUsePotionHeadless vanillaEffectEnv healed.combat 1 2 none | return false
  let played := execPlayCardHeadless vanillaEffectEnv armed.combat 1 flame.instanceId none
  let doomed := combat.updateCreature 101 fun c => { c with currentHp := 2, maxHp := 2 }
  let died := execPlayCardHeadless vanillaEffectEnv doomed 1 flame.instanceId none
  return played.accepted &&
    (healed.combat.findCreature 102).any (fun c => c.currentHp == 70 && c.maxHp == 77) &&
    (played.combat.findCreature 101).any (fun c =>
      c.currentHp == 78 && c.maxHp == 78 && c.block == 9 && c.getPowerAmount (ModelId.mkPower "BUFFER_POWER") == 1) &&
    played.attributions.any (fun a => a.cardModelId == some flame.modelId && a.dealerId == some 101 &&
      a.targetId == 101 && a.unblockedDamage == 2 && a.props == DamageProps.cardHpLoss) &&
    died.accepted && died.outcome == .ongoing &&
    (died.combat.findCreature 101).any (fun c => c.isDead && c.maxHp == 1) &&
    ((died.combat.findPlayer 1).bind (·.combatState)).any (fun p => p.energy == 0 && p.piles.allCards.isEmpty) &&
    !died.history.any (fun h => h.kindName == "CardPlayFinished")

def tl_32_metronome_preserves_counter_until_combat_end : Bool := Id.run do
  let some initial := sampleCoopInit.combat | return false
  let mid := ModelId.mkRelic "METRONOME"
  let chill := { sampleBashCard with
    modelId := ModelId.mkCard "CHILL", cardType := .skill, targetType := .self,
    energyCost := CardEnergyCost.mkCanonical 0, keywords := [.exhaust] }
  let initial := initial.updatePlayer 1 fun p =>
    { p with
      relics := [{ modelId := mid, counter := 6 }]
      combatState := p.combatState.map fun pcs => { pcs with piles.hand := [chill] } }
  let initial := initial.updatePlayer 2 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with orbQueue.capacity := 2 } }
  let readCounter := fun (cs : CombatState) =>
    (cs.findPlayer 1).bind fun p => (p.relics.find? (·.modelId == mid)).map (·.counter)
  let entered := Sts2Model.Combat.runCombatOpeningHooks initial { players := initial.players } vanillaEffectEnv.behaviorReg
  let teammate := Sts2Model.Command.channelOrb initial (vanillaEffectEnv.behaviorReg initial) 2 .frost
  let survived := execPlayCardHeadless vanillaEffectEnv teammate 1 chill.instanceId none
  let lethal := teammate.updateCreature 200 fun c => { c with currentHp := 20 }
  let won := execPlayCardHeadless vanillaEffectEnv lethal 1 chill.instanceId none
  return readCounter entered == some 0 && readCounter teammate == some 6 &&
    ((teammate.findPlayer 2).bind (·.combatState)).any (fun p => p.orbQueue.orbs.length == 1) &&
    survived.accepted && readCounter survived.combat == some 7 &&
    (survived.combat.findCreature 200).any (·.currentHp == 4) &&
    won.accepted && won.outcome == .victory && readCounter won.combat == some 0

def tl_33_flak_cannon_uses_exhaust_snapshot_before_attacking : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let flak := { sampleBashCard with modelId := ModelId.mkCard "FLAK_CANNON", targetType := .randomEnemy }
  let status := { sampleBashCard with modelId := ModelId.mkCard "VOID", instanceId := 1002, cardType := .status }
  let alreadyExhausted := { status with instanceId := 1003 }
  let withPiles := cs.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        { pcs with piles := { hand := [flak, status], exhaust := [alreadyExhausted] } } }
  let untargetable := withPiles.updateCreature 200 fun c => { c with isHittableFlag := false }
  let attacked := execPlayCardHeadless vanillaEffectEnv untargetable 1 flak.instanceId none
  let lethal := (withPiles.updateCreature 200 fun c => { c with currentHp := 3 }).updatePlayer 1 fun p =>
    { p with relics := [{ modelId := ModelId.mkRelic "CHARONS_ASHES" }] }
  let stopped := execPlayCardHeadless vanillaEffectEnv lethal 1 flak.instanceId none
  let attackOrder := attacked.history.filterMap fun e =>
    match e with
    | .cardExhausted _ _ _ i => some i
    | .damageReceived .. => some 0
    | .creatureAttacked .. => some 1
    | _ => none
  return attacked.accepted && attackOrder == [1002, 0, 1] &&
    (attacked.combat.findCreature 200).any (·.currentHp == 26) &&
    stopped.accepted && stopped.outcome == .victory && stopped.combat.rng.counter == cs.rng.counter &&
    !stopped.history.any (fun e => e.kindName == "CreatureAttacked")

def tl_34_attack_history_distinguishes_native_command_from_hp_loss : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let bleed := { sampleBashCard with modelId := ModelId.mkCard "BLOODLETTING", cardType := .skill, targetType := .self }
  let twin := { sampleTwinStrikeCard with instanceId := 1002, ownerId := 1 }
  let cs := cs.updatePlayer 1 fun p =>
    { p with
      relics := [{ modelId := ModelId.mkRelic "THUMBSCREW" }]
      combatState := p.combatState.map fun pcs => { pcs with piles.hand := [bleed, twin] } }
  let direct := execPlayCardHeadless vanillaEffectEnv cs 1 bleed.instanceId none
  let attack := execPlayCardHeadless vanillaEffectEnv direct.combat 1 twin.instanceId (some 200)
  return direct.accepted && (direct.combat.findCreature 101).any (·.currentHp == 77) &&
    !direct.history.any (fun e => e.kindName == "CreatureAttacked") &&
    attack.accepted && (attack.combat.findCreature 200).any (·.currentHp == 19) &&
    attack.history.any (fun e => match e with
      | .creatureAttacked _ _ 101 results => results.map (·.receiverId) == [200, 200, 200]
      | _ => false)

def tl_35_osty_attacker_and_sacrifice_survive_revive : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let poke :=
    { sampleBashCard with
        modelId := ModelId.mkCard "POKE"
        tags := [.ostyAttack]
        energyCost := CardEnergyCost.mkCanonical 0 }
  let shards :=
    { poke with
        modelId := ModelId.mkCard "BONE_SHARDS"
        instanceId := 1002
        targetType := .allEnemies
        energyCost := CardEnergyCost.mkCanonical 1 }
  let cs := cs.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [poke, shards] } }
  let (summoned, _) := summonOsty cs (vanillaEffectEnv.behaviorReg cs) 1 (Dec.ofNat 7)
  let some pet := findOsty summoned 1 | return false
  let ready := summoned.updateCreature pet.id fun c =>
    { c with powers := c.powers ++ [mkStrengthPower 3 pet.id] }
  let poked := execPlayCardHeadless vanillaEffectEnv ready 1 poke.instanceId (some 200)
  let sacrificed := execPlayCardHeadless vanillaEffectEnv poked.combat 1 shards.instanceId none
  let (revived, _) := summonOsty sacrificed.combat (vanillaEffectEnv.behaviorReg sacrificed.combat) 1 (Dec.ofNat 5)
  return poked.accepted && sacrificed.accepted &&
    poked.attributions.any (fun a => a.dealerId == some pet.id && a.cardModelId == some poke.modelId) &&
    (poked.combat.findCreature 200).any (·.currentHp == 25) &&
    (sacrificed.combat.findCreature 200).any (·.currentHp == 13) &&
    (sacrificed.combat.findCreature pet.id).any Creature.isDead &&
    (findOsty revived 1).any (fun c =>
      c.id == pet.id && c.currentHp == 5 && c.maxHp == 5 &&
      c.hasPower dieForYouPowerModelId && !c.hasPower (ModelId.mkPower "STRENGTH_POWER"))

def tl_36_rattle_requires_history_only_with_a_living_pet : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let card := { sampleBashCard with modelId := ModelId.mkCard "RATTLE", energyCost := CardEnergyCost.mkCanonical 1 }
  let opening := cs.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [card] } }
  let (pet, _) := summonOsty opening (vanillaEffectEnv.behaviorReg opening) 1 (Dec.ofNat 7)
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot pet)) | return false
  let .ok incomplete := decodeCombatSnapshot wire | return false
  let declined := execPlayCardHeadless vanillaEffectEnv incomplete 1 card.instanceId (some 200)
  let .ok absent := decodeCombatSnapshot (encodeCombatSnapshot opening) | return false
  let skipped := execPlayCardHeadless vanillaEffectEnv absent 1 card.instanceId (some 200)
  return !declined.accepted && declined.error == some "missing combat history for card: RATTLE" &&
    ((declined.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.energy == 3 && p.piles.hand.map (·.instanceId) == [card.instanceId]) &&
    (findOsty incomplete 1).any (fun c =>
      ((incomplete.findPlayer 1).bind (·.combatState)).any (·.petIds.contains c.id)) &&
    skipped.accepted && (skipped.combat.findCreature 200).any (·.currentHp == 34) &&
    ((skipped.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.energy == 2 && p.piles.discard.map (·.instanceId) == [card.instanceId])

def tl_37_only_own_osty_discounts_new_flatten : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let poke :=
    { sampleBashCard with modelId := ModelId.mkCard "POKE", energyCost := CardEnergyCost.mkCanonical 0 }
  let ready := cs.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [poke] } }
  let (p1, _) := summonOsty ready (vanillaEffectEnv.behaviorReg ready) 1 (Dec.ofNat 7)
  let (both, _) := summonOsty p1 (vanillaEffectEnv.behaviorReg p1) 2 (Dec.ofNat 7)
  let played := execPlayCardHeadless vanillaEffectEnv both 1 poke.instanceId (some 200)
  let make := fun pid cid =>
    { sampleBashCard with ownerId := pid, instanceId := cid, modelId := ModelId.mkCard "FLATTEN" }
  let insert := fun cs pid cid =>
    Sts2Model.Command.finishGeneratedCard vanillaEffectEnv.behaviorReg cs (make pid cid) (some pid) .draw .bottom
  let next := insert (insert played.combat 1 3000) 2 3001
  let cost := fun (state : CombatState) pid cid =>
    (((state.findPlayer pid).bind (·.combatState)).bind (·.piles.findCard cid)).map
      (fun c => c.energyCost.getWithModifiers c.isCanonical)
  return played.accepted && cost next 1 3000 == some 0 && cost next 2 3001 == some 2

def tl_38_sic_em_revives_only_before_combat_ending : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let poke :=
    { sampleBashCard with modelId := ModelId.mkCard "POKE", energyCost := CardEnergyCost.mkCanonical 0 }
  let cs := cs.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := [poke] } }
  let (cs, _) := summonOsty cs (vanillaEffectEnv.behaviorReg cs) 1 (Dec.ofNat 7)
  let some pet := findOsty cs 1 | return false
  let own : PowerInstance :=
    { instanceId := 11, modelId := sicEmPowerModelId, ownerId := 200, applierId := some 101
    , powerType := .debuff, instanceType := .instancedPerApplier, amount := 3 }
  let foreignMark := { own with instanceId := 12, applierId := some 102, amount := 4 }
  let cs := cs.updateCreature 200 fun c =>
    { c with currentHp := 5, powers := [mkThornsPower 3 200, own, foreignMark] }
  let ready := cs.updateCreature pet.id fun c =>
    { c with currentHp := 3, powers := c.powers ++ [mkStrengthPower 3 pet.id] }
  -- The same lethal hit revives the attacker only if a primary enemy remains.
  let some target := ready.findCreature 200 | return false
  let (allyId, allocated) := ready.allocCreatureId
  let ongoing := { allocated with enemies := ready.enemies ++ [{ target with id := allyId, powers := [] }] }
  let played := execPlayCardHeadless vanillaEffectEnv ongoing 1 poke.instanceId (some 200)
  let won := execPlayCardHeadless vanillaEffectEnv ready 1 poke.instanceId (some 200)
  return won.accepted && won.outcome == .victory &&
    (findOsty won.combat 1).any (fun c => c.id == pet.id && c.isDead && c.maxHp == 3 &&
      !c.hasPower (ModelId.mkPower "STRENGTH_POWER")) &&
    played.accepted && played.outcome == .ongoing && (played.combat.findCreature 200).isNone &&
    (findOsty played.combat 1).any (fun c =>
      c.id == pet.id && c.currentHp == 3 && c.maxHp == 3 &&
      -- AttackCommand.cs:552: Sic 'Em revived the attacker before its deferred cleanup.
      c.hasPower dieForYouPowerModelId && c.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") == 3)

def tl_39_victory_revives_before_healing_relics : Bool := Id.run do
  let some opening := sampleCoopInit.combat | return false
  let withRelics := opening.updatePlayer 2 fun p =>
    { p with
        isActiveForHooks := false
        relics := [{ modelId := ModelId.mkRelic "BURNING_BLOOD" }, { modelId := ModelId.mkRelic "MEAT_ON_THE_BONE" }] }
  let deadAlly := withRelics.updateCreature 102 fun c => { c with currentHp := 0 }
  let ready := deadAlly.updateCreature 200 fun c => { c with currentHp := 8 }
  let won := execPlayCardHeadless vanillaEffectEnv ready 1 sampleBashCard.instanceId (some 200)
  let bothDead := ready.updateCreature 101 fun c => { c with currentHp := 0 }
  let (defeated, outcome) := Sts2Model.Combat.checkWinCondition (Sts2Model.Command.checkAllPlayersDead bothDead)
    (vanillaEffectEnv.behaviorReg bothDead)
  return won.outcome == .victory && (won.combat.findCreature 102).any (·.currentHp == 19) &&
    (won.combat.findPlayer 2).any (·.isActiveForHooks) &&
    outcome == .defeat && (defeated.findCreature 102).any Creature.isDead

def tl_40_sly_tutor_releases_outer_play : Bool := Id.run do
  let some opening := sampleCoopInit.combat | return false
  let survivor : CardInstance :=
    { sampleBashCard with
      modelId := ModelId.mkCard "SURVIVOR"
      cardType := .skill
      targetType := .self
      energyCost := CardEnergyCost.mkCanonical 1 }
  let tutor : CardInstance :=
    { survivor with
      instanceId := 1002
      modelId := ModelId.mkCard "TUTOR"
      targetType := .anyAlly
      singleTurnSly := true }
  let some tutor := (decodeCard (encodeCard tutor)).toOption | return false
  let ready := (opening.updatePlayer 1 fun p =>
    { p with combatState := some { energy := 3, piles := { hand := [survivor, tutor] } } }).updatePlayer 2 fun p =>
      { p with combatState := some { energy := 3, piles := { draw := [sampleTwinStrikeCard, sampleStrikePlusCard] } } }
  let first := replayStep vanillaEffectEnv { sampleCoopInit with combat := some ready }
    (mkSamplePlayEv 0 1 survivor.instanceId 101)
  let some queued := (first.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) | return false
  let resume := fun seq id =>
    ({ seqIdx := seq
       kind := .combat { eventType := .resumeAction, actionId := some id } } : TimelineEvent)
  let waiting := replayStep vanillaEffectEnv first (resume 1 queued.actionId)
  let some pending := waiting.pendingCards.head? | return false
  let some nestedAction := (waiting.queueSet.queues.find? (·.ownerId == 2)).bind (·.actions.head?) | return false
  let answer : ChoiceResult := .cards [sampleStrikePlusCard.instanceId]
  let some paused := waiting.combat | return false
  let answered := replayStep vanillaEffectEnv waiting
    { seqIdx := 2, kind := .combat
        { eventType := .playerChoice, playerId := some 2, choiceId := some pending.choiceId, choiceResult := some answer } }
  let ended := replayStep vanillaEffectEnv answered (resume 3 nestedAction.actionId)
  let some combat := ended.combat | return false
  let completed := ended.combatHistory.filterMap fun h =>
    match h.entry with
    | .cardPlayFinished _ _ play _ => some (play.cardId, play.isAutoPlay, play.energySpent)
    | _ => none
  return pending.actionOwner == 2 && pending.accepts paused 2 pending.choiceId answer &&
    waiting.combatHistory == ended.combatHistory && waiting.queueSet.nextHookId == 1 &&
    waiting.queueSet.queues.any (fun q => q.ownerId == 1 && q.actions.isEmpty) &&
    !pending.accepts paused 1 pending.choiceId answer &&
    ended.actionError.isNone && ended.cardChoiceError.isNone && ended.pendingCards.isEmpty &&
    completed == [(tutor.instanceId, true, 0), (survivor.instanceId, false, 1)] &&
    combat.rng.counter == ready.rng.counter + 1 &&
    ((combat.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.energy == 2 && p.piles.discard.map (·.instanceId) == [tutor.instanceId, survivor.instanceId]) &&
    ((combat.findPlayer 2).bind (·.combatState)).any (fun p =>
      p.energy == 3 && p.piles.hand == [sampleStrikePlusCard] && p.piles.draw == [sampleTwinStrikeCard])

def tl_41_rain_shot_finishes_context_after_attachment : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let source :=
    { sampleBashCard with modelId := ModelId.mkCard "RAIN_SHOT", energyCost := CardEnergyCost.mkCanonical 1 }
  let observer := ModelId.mkRelic "CONTEXT_ORDER_WITNESS"
  let vigor := ModelId.mkPower "VIGOR_POWER"
  let behavior (s : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
    if mid == observer then
      { afterArrowImpaled := fun _ _ =>
          if (s.findCreature 101).any (fun c => c.getPowerAmount vigor == 5) then
            [.setRelicCounter 1 observer 2] else []
        afterAttack := fun ctx state attack =>
          let afterAttachment := ctx.amount == 2 && (impaledBy state 200 attack.attacker).isSome
          let ordered := attack.results.map (·.receiverId) == [200, 201] &&
            !attack.firstUnblocked 200 && attack.firstUnblocked 201
          [.run (.setRelicCounter 1 observer (if afterAttachment && ordered then 6 else 1))] }
    else vanillaEffectEnv.behaviorReg s mid
  let env := { vanillaEffectEnv with behaviorReg := behavior }
  let pcs : PlayerCombatState := { energy := 3, piles.hand := [source], arrows := [{ status := .retrieved }] }
  let cs := cs.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := observer, counter := 0 }], combatState := some pcs }
  let cs := cs.updateCreature 101 fun c =>
    { c with powers := [{ instanceId := 25, ownerId := 101, modelId := vigor, amount := 5 }] }
  let cs := { cs with enemies := [
    { sampleCoopGuardian with block := 20 }, { sampleCoopGuardian with id := 201 },
    { sampleCoopGuardian with id := 202, isHittableFlag := false }] }
  let result := execPlayCardHeadless env cs 1 source.instanceId (some 200)
  let counter (state : CombatState) := ((state.findPlayer 1).bind (·.relics.head?)).map (·.counter)
  let lethal := { cs with enemies := [{ sampleCoopGuardian with currentHp := 5 }] }
  let ended := execPlayCardHeadless env lethal 1 source.instanceId (some 200)
  let splash := execPlayCardHeadless env (cs.updateCreature 200 fun c => { c with currentHp := 5, block := 0 })
    1 source.instanceId (some 200)
  return splash.accepted && (splash.combat.findCreature 200).isNone &&
    (splash.combat.findCreature 201).any (·.currentHp == 17) &&
    ((splash.combat.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.arrows.any (·.status == .retrieved)) &&
    result.accepted && counter result.combat == some 6 &&
    result.attributions.map (fun a => (a.targetId, a.baseDamage.toNat, a.modifiedDamage.toNat)) ==
      [(200, 12, 17), (201, 17, 17)] &&
    result.combat.enemies.map (fun c => (c.currentHp, c.block)) == [(34, 3), (17, 0), (34, 0)] &&
    (result.combat.findCreature 101).any (fun c => !c.hasPower vigor) &&
    !(result.history.any fun h => match h with | .creatureAttacked .. => true | _ => false) &&
    ended.accepted && ended.outcome == .victory && counter ended.combat == some 0

def tl_42_recall_retrieves_before_choice : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let recallCard : CardInstance :=
    { sampleBashCard with
      modelId := ModelId.mkCard "RECALL"
      cardType := .skill
      energyCost := CardEnergyCost.mkCanonical 0
      upgradeLevel := 1 }
  let top := { sampleBashCard with instanceId := 1002 }
  let other := { sampleBashCard with instanceId := 1003 }
  let old := { sampleBashCard with instanceId := 1004 }
  let arrows := List.replicate 2 ({ status := .away } : ArrowSlot)
  let pcs : PlayerCombatState :=
    { energy := 3, arrows, piles := { hand := [recallCard], discard := [other, top], draw := [old] } }
  let cs := cs.updatePlayer 1 fun p =>
    { p with combatState := some pcs, relics := [{ modelId := ModelId.mkRelic "TWINE" }] }
  let cs := cs.updatePlayer 2 fun p =>
    { p with combatState := p.combatState.map fun v => { v with arrows := arrows.take 1 } }
  let attachment (id owner : Nat) (slots : List Nat) : PowerInstance :=
    { instanceId := id, ownerId := 200, applierId := some owner, modelId := impaledPowerModelId
      powerType := .none, instanceType := .instancedPerApplier, amount := 1
      internalData := ImpaledArrows.writeTo {} (some { slots, hitCounter := 2 }) }
  let cs := cs.updateCreature 200 fun c => { c with powers := [attachment 25 101 [1, 0], attachment 26 102 [0]] }
  let ended := replayStep vanillaEffectEnv { sampleCoopInit with combat := some cs }
    (mkSamplePlayEv 0 1 recallCard.instanceId 200)
  let some after := ended.combat | return false
  return ended.pendingCards.isEmpty && ended.actionError.isNone && ended.cardChoiceError.isNone &&
    (after.findCreature 101).any (·.block == 8) &&
    (impaledBy after 200 101).isNone && impaledBy after 200 102 == some (attachment 26 102 [0]) &&
    ((after.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.energy == 3 && p.availableArrowCount == 2 &&
      p.piles.draw == [old] && p.piles.discard.map (·.instanceId) == [other.instanceId, top.instanceId, recallCard.instanceId])

def tl_43_hobbling_debuffs_follow_impaled_hooks : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let shot :=
    { sampleBashCard with
      modelId := ModelId.mkCard "HOBBLING_SHOT"
      energyCost := CardEnergyCost.mkCanonical 1
      upgradeLevel := 1 }
  let observer := ModelId.mkRelic "SHOT_ORDER_WITNESS"
  let weak := ModelId.mkPower "WEAK_POWER"
  let vuln := ModelId.mkPower "VULNERABLE_POWER"
  let behavior (state : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
    if mid == observer then
      { afterArrowImpaled := fun _ _ =>
          match state.findCreature 200 with
          | some target =>
              if (impaledBy state 200 101).isSome && !target.hasPower weak && !target.hasPower vuln then
                [.setRelicCounter 1 observer 1]
              else []
          | none => [] }
    else vanillaEffectEnv.behaviorReg state mid
  let env := { vanillaEffectEnv with behaviorReg := behavior }
  let pcs : PlayerCombatState :=
    { energy := 3, arrows := [{ status := .retrieved }], piles.hand := [shot] }
  let cs := cs.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := observer, counter := 0 }], combatState := some pcs }
  let result := execPlayCardHeadless env cs 1 shot.instanceId (some 200)
  let next := result.combat
  return result.accepted && (impaledBy next 200 101).isSome &&
    (next.findPlayer 1).any (fun p =>
      p.relics.any (·.counter == 1) && p.combatState.any (fun s => s.arrows[0]?.any (·.status == .away))) &&
    (next.findCreature 200).any (fun c =>
      c.currentHp == 20 && c.getPowerAmount weak == 2 && c.getPowerAmount vuln == 2)

def tl_44_stretch_spends_only_starting_amount_after_nested_shot : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let survivor : CardInstance :=
    { sampleBashCard with
      modelId := ModelId.mkCard "SURVIVOR", energyCost := CardEnergyCost.mkCanonical 1
      targetType := .self, cardType := .skill, gainsBlock := true }
  let flower : CardInstance :=
    { sampleBashCard with instanceId := 1002, modelId := ModelId.mkCard "BLOSSOM_SHOT", singleTurnSly := true }
  let stretch := ModelId.mkPower "STRETCH_POWER"
  let witness := ModelId.mkRelic "STRETCH_ORDER_WITNESS"
  let behavior (state : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
    if mid == witness then
      { afterArrowImpaled := fun _ _ =>
          if (state.findCreature 101).any (fun c => c.getPowerAmount stretch == 19) then
            [.setRelicCounter 1 witness 19]
          else [] }
    else vanillaEffectEnv.behaviorReg state mid
  let env := { vanillaEffectEnv with behaviorReg := behavior }
  let cs := cs.updateCreature 101 fun c =>
    { c with powers := [{ instanceId := 25, ownerId := 101, modelId := stretch, amount := 5 }] }
  let pcs : PlayerCombatState :=
    { energy := 3, piles.hand := [survivor, flower], arrows := [{ status := .retrieved }] }
  let cs := cs.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := witness, counter := 0 }], combatState := some pcs }
  let first := replayStep env { sampleCoopInit with combat := some cs } (mkSamplePlayEv 0 1 survivor.instanceId 101)
  let some before := first.combat | return false
  let some queued := (first.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) | return false
  let last := replayStep env first
    { seqIdx := 1, kind := .combat { eventType := .resumeAction, actionId := some queued.actionId } }
  let some after := last.combat | return false
  let check (state : CombatState) (amount : Int) (used : Bool) :=
    (state.findCreature 101).any fun c =>
      c.block == 13 && c.powers.any (fun p => p.modelId == stretch && p.amount == amount &&
        (if used then (StretchPlay.fromData p.internalData).any (·.used) else (StretchPlay.fromData p.internalData).isNone))
  return first.pendingCards.any (·.automatic) && check before 5 true &&
    last.actionError.isNone && last.cardChoiceError.isNone && last.pendingCards.isEmpty &&
    check after 14 false && (after.findCreature 200).any (·.currentHp == 20) && (impaledBy after 200 101).isSome &&
    (after.findPlayer 1).any (fun p => p.relics.any (·.counter == 19))

open Sts2Model.Command in
def tl_45_vigor_spends_only_the_claimed_amount : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let vigor := ModelId.mkPower "VIGOR_POWER"
  let cs := cs.updateCreature 101 fun c =>
    { c with powers := [{ instanceId := 25, ownerId := 101, modelId := vigor, amount := 4 }] }
  let (started, claims) := AttackCommand.begin cs 101 DamageProps.card (some sampleBashCard)
  let stacked := started.updateCreature 101 fun c => { c with powers := c.powers.map fun p => { p with amount := 7 } }
  let after := (AttackCommand.finish stacked (vanillaEffectEnv.behaviorReg stacked)
    ⟨101, DamageProps.card, some sampleBashCard, some .enemy, []⟩ [] claims).combat
  let strike := { sampleBashCard with instanceId := 1002, modelId := ModelId.mkCard "STRIKE_IRONCLAD" }
  let command := ((AttackCommand.attack (Dec.ofNat 6)).fromCard strike 101).targeting [200]
  let (done, _) := command.execute after (vanillaEffectEnv.behaviorReg after)
  return (done.findCreature 200).any (·.currentHp == 28) &&
    (done.findCreature 101).any (fun c => c.getPowerAmount vigor == 3)

open Sts2Model.Command in
def tl_46_skittish_scales_only_on_new_enemy_application : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let model := ModelId.mkPower "SKITTISH_POWER"
  let template : PowerInstance := { instanceId := 0, modelId := model, ownerId := 200 }
  let amount := Dec.ofNat 7
  let first := (applyPower cs (vanillaEffectEnv.behaviorReg cs) template 200 amount).1
  let second := (applyPower first (vanillaEffectEnv.behaviorReg first) template 200 amount).1
  let both := (applyPower second (vanillaEffectEnv.behaviorReg second) template 101 amount).1
  return (first.findCreature 200).any (fun c => c.getPowerAmount model == 10) &&
    (both.findCreature 200).any (fun c => c.getPowerAmount model == 17) &&
    (both.findCreature 101).any (fun c => c.getPowerAmount model == 7)

def tl_47_lost_lute_continues_after_remote_choice : Bool := Id.run do
  let some opening := sampleCoopInit.combat | return false
  let choKi : CardInstance :=
    { sampleBashCard with
      modelId := ModelId.mkCard "CHO_KI"
      energyCost := CardEnergyCost.mkCanonical 1
      targetType := .self
      cardType := .skill
      tags := [.cho, .ki]
      gainsBlock := true }
  let tutor : CardInstance :=
    { choKi with
      instanceId := 1002
      modelId := ModelId.mkCard "TUTOR"
      targetType := .anyAlly
      tags := []
      gainsBlock := false }
  let defend : CardInstance :=
    { choKi with instanceId := 1003, modelId := ModelId.mkCard "DEFEND_FOOL", tags := [.defend] }
  let stretch := ModelId.mkPower "STRETCH_POWER"
  let ready := (opening.updateCreature 101 fun c =>
    { c with powers :=
        [{ instanceId := 25, modelId := lostLutePowerModelId, ownerId := 101, amount := 1 },
         { instanceId := 26, modelId := stretch, ownerId := 101, amount := 5 }] }).updatePlayer 1 fun p =>
      { p with combatState := some { energy := 3, piles := { hand := [choKi], draw := [tutor, defend] } } }
  let ready := ready.updatePlayer 2 fun p =>
    { p with combatState := some { energy := 3, piles.draw := [sampleTwinStrikeCard, sampleStrikePlusCard] } }
  let ready := { ready with historyComplete := true }
  let first := replayStep vanillaEffectEnv { sampleCoopInit with combat := some ready }
    (mkSamplePlayEv 0 1 choKi.instanceId 101)
  let some pending := first.pendingCards.head? | return false
  let some action := (first.queueSet.queues.find? (·.ownerId == 2)).bind (·.actions.head?) | return false
  let some paused := first.combat | return false
  let choice := ChoiceResult.cards [sampleStrikePlusCard.instanceId]
  let answered := replayStep vanillaEffectEnv first
    { seqIdx := 1, kind := .combat
        { eventType := .playerChoice, playerId := some 2, choiceId := some pending.choiceId, choiceResult := some choice } }
  let ended := replayStep vanillaEffectEnv answered
    { seqIdx := 2, kind := .combat { eventType := .resumeAction, actionId := some action.actionId } }
  let some final := ended.combat | return false
  let finished := ended.combatHistory.filterMap fun entry =>
    match entry.entry with
    | .cardPlayFinished _ _ play _ => some (play.cardId, play.isAutoPlay, play.energySpent)
    | _ => none
  return pending.actionOwner == 2 && pending.accepts paused 2 pending.choiceId choice &&
    !pending.accepts paused 1 pending.choiceId choice &&
    ended.actionError.isNone && ended.cardChoiceError.isNone && ended.pendingCards.isEmpty &&
    finished == [(1001, false, 1), (1002, true, 0), (1003, true, 0)] &&
    first.combatHistory == ended.combatHistory && paused.findPlayer 1 == final.findPlayer 1 &&
    (paused.findCreature 101).any (fun c => c.getPowerAmount stretch == 5 && c.block == 18) &&
    (final.findCreature 101).any (fun c => c.getPowerAmount stretch == 5 && c.block == 18) &&
    ((final.findPlayer 1).bind (·.combatState)).any (fun p =>
      p.energy == 2 && p.piles.discard.map (·.instanceId) == [1002, 1003, 1001]) &&
    ((final.findPlayer 2).bind (·.combatState)).any (fun p =>
      p.energy == 3 && p.piles.hand == [sampleStrikePlusCard] && p.piles.draw == [sampleTwinStrikeCard])

def tl_48_stretch_tracks_parry_after_forging : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let some parry := instantiateCard "PARRY" 1 1001 | return false
  let cs := cs.updatePlayer 1 fun p =>
    { p with combatState := some { energy := 3, piles.hand := [{ parry with upgradeLevel := 1 }] } }
  let cs := cs.updateCreature 101 fun c =>
    { c with powers := [{ instanceId := 25, ownerId := 101, modelId := stretchPowerId, amount := 10 }] }
  let env := vanillaEffectEnv
  let (forged, _) := forgeSovereignBlade env.behaviorReg cs 1 (Dec.ofNat 5)
  let some pcs := (forged.findPlayer 1).bind (·.combatState) | return false
  let some blade := (getSovereignBlades pcs false).head? | return false
  let preview (state : CombatState) (card : CardInstance) :=
    (state.findCreature 101).map fun c =>
      (Sts2Model.Hook.modifyBlock state (env.behaviorReg state) c
        (Dec.ofInt (c.getPowerAmount (ModelId.mkPower "PARRY_POWER"))) BlockProps.card (some card)).1.truncate
  let without := execPlayCardHeadless env forged 1 blade.instanceId (some 200)
  let buff := execPlayCardHeadless env forged 1 parry.instanceId (some 101)
  let withParry := execPlayCardHeadless env buff.combat 1 blade.instanceId (some 200)
  return without.accepted && buff.accepted && withParry.accepted &&
    preview forged { blade with gainsBlock := true } == some 0 &&
    (without.combat.findCreature 101).any (fun c => c.block == 0 && c.getPowerAmount stretchPowerId == 10) &&
    preview buff.combat blade == some 24 &&
    preview buff.combat { blade with instanceId := 9999 } == some 14 &&
    (withParry.combat.findCreature 101).any (fun c => c.block == 24 && !c.hasPower stretchPowerId)

private def receivedHits (history : List CombatHistoryEntryEx) : List DamageResult :=
  history.filterMap fun
    | .damageReceived _ _ _ _ _ r => some r
    | _ => none

private def dealtHits (cs : CombatState) : List DamageResult :=
  cs.history.toList.filterMap fun
    | .damageDealt _ _ r => some r
    | _ => none

/-- Empty receipts and actual zero damage differ in both histories and in listener effects. -/
private def skippedOrZeroHit : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let witness := ModelId.mkRelic "RECEIVED_WITNESS"
  let behavior (s : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
    if mid == witness then
      { afterDamageReceived := fun _ _ _ _ _ => [.setRelicCounter 2 witness 1] }
    else vanillaEffectEnv.behaviorReg s mid
  let ready := cs.updatePlayer 2 fun p => { p with relics := [{ modelId := witness }] }
  let dead := ready.updateCreature 101 fun c => { c with currentHp := 0 }
  let run (s : CombatState) (amount : Dec) :=
    EffectM.dealDamage (.creature 200) amount 1 DamageProps.card false
      { actorCid := 101, behaviorReg := behavior } { combat := s }
  let .done _ skipped := run dead (Dec.ofNat 9) | return false
  let .done _ zero := run ready Dec.zero | return false
  let direct (s : CombatState) (amount : Dec) :=
    Sts2Model.Command.damageSingleTarget s (behavior s) 200 amount DamageProps.card (some 101) none
  let (unchanged, receipts) := direct dead (Dec.ofNat 9)
  let (notified, real) := direct ready Dec.zero
  return unchanged == dead && skipped.combat == dead && skipped.history.isEmpty && skipped.attributions.isEmpty &&
    receipts == [{ receiverId := 200, originalTargetId := 200, props := DamageProps.card }] &&
    zero.combat == notified && receivedHits zero.history == real && dealtHits notified == real &&
    real.map (·.unblockedDamage) == [0] && zero.attributions.map (·.modifiedDamage) == [Dec.zero] &&
    (notified.findPlayer 2).any (·.relics.any (fun r => r.modelId == witness && r.counter == 1))

/-- A mod can observe the amount even though vanilla Wuppy only checks the powered flag.
    With pre-block redirection disabled, Osty takes only the amount left after block. -/
private def redirectedHit : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let witness := ModelId.mkRelic "REDIRECT_WITNESS"
  let cs := cs.updateCreature 101 fun c => { c with block := 3 }
  let cs := cs.updateCreature 200 fun c => { c with powers := [mkStrengthPower 3 c.id] }
  let check (s : CombatState) (id : CreatureId) (pre : Bool) : Bool := Id.run do
    let behavior (state : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
      if mid == witness then
        { modifyPreBlockDamageTarget := fun _ t cur amount _ _ =>
            if t.id == 101 && amount == Dec.ofNat 8 then some id else cur }
      else vanillaEffectEnv.behaviorReg state mid
    let ctx : EffectCtx := { actorCid := 200, behaviorReg := behavior }
    let .done _ out := EffectM.dealDamage (.creature 101) (Dec.ofNat 5) 1 DamageProps.monsterMove false
      ctx { combat := s } | return false
    let (sync, rs) := Sts2Model.Command.damageSingleTarget s (behavior s) 101 (Dec.ofNat 5)
      DamageProps.monsterMove (some 200) none
    let [attr] := out.attributions | return false
    let blocked := if pre then 0 else 3
    return sync == out.combat && sync.rng == cs.rng && receivedHits out.history == rs && dealtHits sync == rs &&
      rs.map (fun r => (r.receiverId, r.blockedDamage, r.unblockedDamage)) == [(101, blocked, 0), (id, 0, 8 - blocked)] &&
      attr.targetId == 101 && attr.modifiedDamage == Dec.ofNat 8 && attr.dealerStrength == 3 &&
      attr.targetHpBefore == 80 && attr.targetHpAfter == 80 && attr.unblockedDamage == 8 - blocked &&
      (sync.findCreature 101).any (·.block == 3 - blocked) && (sync.findCreature id).any (·.currentHp == 12 + blocked)
  let pet : Creature :=
    { id := 151, modelId := ModelId.mkMonster "WUPPY", petOwnerId := some 1, side := .player
    , currentHp := 20, maxHp := 20 }
  let pre := cs.updatePlayer 1 fun p => { p with relics := [{ modelId := witness }] }
  let (summoned, _) := summonOsty cs (vanillaEffectEnv.behaviorReg cs) 1 (Dec.ofNat 20)
  let some osty := findOsty summoned 1 | return false
  return check { pre with allies := pre.allies ++ [pet] } pet.id true && check summoned osty.id false

private def lethalThornsDuringBatch : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let cs := cs.updateCreature 101 fun c => { c with currentHp := 2, powers := [mkStrengthPower 3 c.id] }
  let thorny := { sampleCoopGuardian with powers := [mkThornsPower 2 200] }
  let cs := { cs with enemies := [thorny, { sampleCoopGuardian with id := 201 }] }
  let ctx := vanillaEffectEnv.toEffectCtx (some 1) 101
  let .done _ out := EffectM.dealDamage .allEnemies (Dec.ofNat 5) 1 DamageProps.card false ctx { combat := cs }
    | return false
  let (sync, rs) := Sts2Model.Command.damage cs (ctx.behaviorReg cs) [200,201] (Dec.ofNat 5) DamageProps.card (some 101)
  let [first, second] := out.attributions | return false
  return sync == out.combat && out.combat.rng == cs.rng && (sync.findCreature 101).any Creature.isDead &&
    (dealtHits sync).map (·.receiverId) == [101,200,201] && receivedHits out.history == rs &&
    first.targetId == 200 && first.dealerStrength == 3 && first.modifiedDamage == Dec.ofNat 8 &&
    first.targetHpAfter == 26 && second.targetId == 201 && second.unblockedDamage > 0

/-- A listener distinguishes a real CardPlay from a preview. Self damage reports HP
    after its own heal callback, while the ordinary hit reports HP before callbacks. -/
private def corruptedPlayDamage : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let witness := ModelId.mkRelic "PLAY_DAMAGE_WITNESS"
  let card := { sampleBashCard with enchantment := some { modelId := ModelId.mkEnchantment "CORRUPTED", amount := 1 } }
  let behavior (s : CombatState) (mid : ModelId) : Sts2Model.Hook.HookBehavior :=
    if mid == witness then
      { modifyDamageAdditive := fun _ _ _ props _ source play =>
          if props == DamageProps.cardHpLoss && source.any (·.instanceId == card.instanceId) &&
              play.any (·.cardId == card.instanceId) then Dec.one else Dec.zero
        afterDamageReceived := fun _ _ _ _ _ => [.healReceiver 1] }
    else vanillaEffectEnv.behaviorReg s mid
  let cs := cs.updatePlayer 1 fun p =>
    { p with relics := [{ modelId := witness }], combatState := some { energy := 3, piles.hand := [card] } }
  let cs := cs.updateCreature 101 fun c => { c with block := 7 }
  let out := execPlayCardHeadless { vanillaEffectEnv with behaviorReg := behavior } cs 1 card.instanceId (some 200)
  let [attack, selfHit] := out.attributions | return false
  return out.accepted && out.error.isNone && receivedHits out.history == dealtHits out.combat &&
    attack.targetId == 200 && attack.targetHpAfter == 22 && (out.combat.findCreature 200).any (·.currentHp == 23) &&
    selfHit.targetId == 101 && selfHit.dealerId == some 101 && selfHit.cardModelId == some card.modelId &&
    selfHit.baseDamage == Dec.ofNat 2 && selfHit.modifiedDamage == Dec.ofNat 3 &&
    selfHit.unblockedDamage == 3 && selfHit.targetHpBefore == 80 && selfHit.targetHpAfter == 78 &&
    (out.combat.findCreature 101).any (fun c => c.currentHp == 78 && c.block == 7)

/-- A direct hit on Osty is not DieForYou. The owner's block receipt triggers
    Reflect, but the same absorption must not be summed twice by the viewer. -/
private def sharedPetBlock : Bool := Id.run do
  let some cs := sampleCoopInit.combat | return false
  let (summoned, _) := summonOsty cs (vanillaEffectEnv.behaviorReg cs) 1 (Dec.ofNat 20)
  let some pet := findOsty summoned 1 | return false
  let ready := summoned.updateCreature 101 fun c =>
    { c with block := 3, powers := [{ instanceId := 77, ownerId := 101, modelId := ModelId.mkPower "REFLECT_POWER", amount := 1 }] }
  let hit := EffectM.dealDamage (.creature pet.id) (Dec.ofNat 5) 1 DamageProps.monsterMove false
  let .done _ out := hit (vanillaEffectEnv.toEffectCtx none 200) { combat := ready } | return false
  let (sync, rs) := Sts2Model.Command.damageSingleTarget ready (vanillaEffectEnv.behaviorReg ready)
    pet.id (Dec.ofNat 5) DamageProps.monsterMove (some 200) none
  let [direct, owner] := rs | return false
  let [attr] := out.attributions | return false
  let thorny := summoned.updateCreature 200 fun c => { c with powers := [mkThornsPower 5 c.id] }
  let .done _ counter := EffectM.dealDamage (.creature 200) (Dec.ofNat 5) 1 DamageProps.card false
    (vanillaEffectEnv.toEffectCtx (some 1) pet.id) { combat := thorny } | return false
  return out.combat == sync && receivedHits out.history == rs &&
    direct.receiverId == pet.id && direct.blockedDamage == 3 && direct.unblockedDamage == 2 &&
    owner.receiverId == 101 && owner.originalTargetId == 101 && owner.wasBlockBroken &&
    owner.blockedDamage == 3 && owner.unblockedDamage == 0 && !owner.wasTargetKilled &&
    (dealtHits sync).map (fun r => (r.receiverId, r.unblockedDamage)) == [(pet.id,2), (101,0), (200,3)] &&
    attr.targetId == pet.id && attr.blockedDamage == 3 && attr.unblockedDamage == 2 &&
    (sync.findCreature 101).any (fun c => c.block == 0 && c.currentHp == 80) &&
    (sync.findCreature pet.id).any (·.currentHp == 18) && (sync.findCreature 200).any (·.currentHp == 31) &&
    (dealtHits counter.combat).map (fun r => (r.receiverId, r.props.toBitmask, r.unblockedDamage)) ==
      [(pet.id,20,5), (101,20,0), (200,8,5)] && (counter.combat.findCreature pet.id).any (·.currentHp == 15)

def allTimelineTests : List (String × Bool) :=
  [ ("tl_01_concurrent_queues_player_choice_pause_resume", tl_01_concurrent_queues_player_choice_pause_resume)
  , ("tl_02_early_resume_buffered_before_pause", tl_02_early_resume_buffered_before_pause)
  , ("tl_03_keyframe_seek_matches_full_replay_and_checksum", tl_03_keyframe_seek_matches_full_replay_and_checksum)
  , ("tl_04_viewer_switch_invariance", tl_04_viewer_switch_invariance)
  , ("tl_05_potion_and_monster_ai_turn_cycle", tl_05_potion_and_monster_ai_turn_cycle)
  , ("tl_06_opaque_state_delta_fallback", tl_06_opaque_state_delta_fallback)
  , ("tl_07_fork_timeline_matches_prefix_plus_alt", tl_07_fork_timeline_matches_prefix_plus_alt)
  , ("tl_08_trace_json_roundtrip_preserves_seek_and_checksums", tl_08_trace_json_roundtrip_preserves_seek_and_checksums)
  , ("tl_09_trace_json_rejects_unsupported_schema_version", tl_09_trace_json_rejects_unsupported_schema_version)
  , ("tl_10_verify_trace_checksums_detects_tampering", tl_10_verify_trace_checksums_detects_tampering)
  , ("tl_11_lifecycle_debuff_skip_tick_and_poison_doom", tl_11_lifecycle_debuff_skip_tick_and_poison_doom)
  , ("tl_12_lifecycle_thorns_plating_ritual_and_orbs", tl_12_lifecycle_thorns_plating_ritual_and_orbs)
  , ("tl_13_tier2_card_and_potion_effects_and_upgrade", tl_13_tier2_card_and_potion_effects_and_upgrade)
  , ("tl_14_tier2_monster_ascension_scaling", tl_14_tier2_monster_ascension_scaling)
  , ("tl_15_strict_card_routing_rejects_unknown_and_halts_replay",
      tl_15_strict_card_routing_rejects_unknown_and_halts_replay)
  , ("tl_16_combat_pile_choice_keeps_queued_play", tl_16_combat_pile_choice_keeps_queued_play)
  , ("tl_17_generated_hand_choice_cancels_queued_play", tl_17_generated_hand_choice_cancels_queued_play)
  , ("tl_18_history_dependent_card_rejects_snapshot_without_history",
      tl_18_history_dependent_card_rejects_snapshot_without_history)
  , ("tl_19_draw_then_topdeck_cancels_queued_play", tl_19_draw_then_topdeck_cancels_queued_play)
  , ("tl_20_adaptive_strike_clone_remains_free", tl_20_adaptive_strike_clone_remains_free)
  , ("tl_21_star_x_relic_counter_roundtrip", tl_21_star_x_relic_counter_roundtrip)
  , ("tl_22_scrawl_upgrade_keywords_roundtrip", tl_22_scrawl_upgrade_keywords_roundtrip)
  , ("tl_23_generated_shiv_keeps_damage_through_snapshot", tl_23_generated_shiv_keeps_damage_through_snapshot)
  , ("tl_24_quiver_preserves_arrow_slots_after_snapshot", tl_24_quiver_preserves_arrow_slots_after_snapshot)
  , ("tl_25_cho_barbs_reflects_through_enemy_turn", tl_25_cho_barbs_reflects_through_enemy_turn)
  , ("tl_26_reptile_trinket_tracks_the_potion_owner", tl_26_reptile_trinket_tracks_the_potion_owner)
  , ("tl_27_unmodeled_potion_halts_without_consuming", tl_27_unmodeled_potion_halts_without_consuming)
  , ("tl_28_potion_recipient_is_not_the_owner", tl_28_potion_recipient_is_not_the_owner)
  , ("tl_29_team_cards_preserve_creator_and_skip_ineligible_targets", tl_29_team_cards_preserve_creator_and_skip_ineligible_targets)
  , ("tl_30_buffer_consumes_only_real_hp_loss", tl_30_buffer_consumes_only_real_hp_loss)
  , ("tl_31_health_effects_track_recipient_and_card_source", tl_31_health_effects_track_recipient_and_card_source)
  , ("tl_32_metronome_preserves_counter_until_combat_end", tl_32_metronome_preserves_counter_until_combat_end)
  , ("tl_33_flak_cannon_uses_exhaust_snapshot_before_attacking", tl_33_flak_cannon_uses_exhaust_snapshot_before_attacking)
  , ("tl_34_attack_history_distinguishes_native_command_from_hp_loss", tl_34_attack_history_distinguishes_native_command_from_hp_loss)
  , ("tl_35_osty_attacker_and_sacrifice_survive_revive", tl_35_osty_attacker_and_sacrifice_survive_revive)
  , ("tl_36_rattle_requires_history_only_with_a_living_pet", tl_36_rattle_requires_history_only_with_a_living_pet)
  , ("tl_37_only_own_osty_discounts_new_flatten", tl_37_only_own_osty_discounts_new_flatten)
  , ("tl_38_sic_em_revives_only_before_combat_ending", tl_38_sic_em_revives_only_before_combat_ending)
  , ("tl_39_victory_revives_before_healing_relics", tl_39_victory_revives_before_healing_relics)
  , ("tl_40_sly_tutor_releases_outer_play", tl_40_sly_tutor_releases_outer_play)
  , ("tl_41_rain_shot_finishes_context_after_attachment", tl_41_rain_shot_finishes_context_after_attachment)
  , ("tl_42_recall_retrieves_before_choice", tl_42_recall_retrieves_before_choice)
  , ("tl_43_hobbling_debuffs_follow_impaled_hooks", tl_43_hobbling_debuffs_follow_impaled_hooks)
  , ("tl_44_stretch_spends_only_starting_amount_after_nested_shot", tl_44_stretch_spends_only_starting_amount_after_nested_shot)
  , ("tl_45_vigor_spends_only_the_claimed_amount", tl_45_vigor_spends_only_the_claimed_amount)
  , ("tl_46_skittish_scales_only_on_new_enemy_application", tl_46_skittish_scales_only_on_new_enemy_application)
  , ("tl_47_lost_lute_continues_after_remote_choice", tl_47_lost_lute_continues_after_remote_choice)
  , ("tl_48_stretch_tracks_parry_after_forging", tl_48_stretch_tracks_parry_after_forging)
  , ("damage_skipped_dealer_vs_zero_hit", skippedOrZeroHit)
  , ("damage_redirect_receipts_and_zero_spill", redirectedHit)
  , ("damage_lethal_thorns_during_committed_batch", lethalThornsDuringBatch)
  , ("damage_corrupted_play_and_heal_timing", corruptedPlayDamage)
  , ("damage_pet_block_receipt_reflect_and_thorns", sharedPetBlock) ]

end Sts2Tests