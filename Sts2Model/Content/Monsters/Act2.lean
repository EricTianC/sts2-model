/-
  Unified Act2 monster definitions (26 monsters, sorted strictly by ID).
-/
import Sts2Model.Content.Cards.Tokens

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

/-- MultiplayerScalingModel.GetMultiplayerScaling, act index 1. -/
private def hiveHpFactor : Dec := Dec.ofScaled 12 1

private def parafrightAfterAdded : EffectM Unit :=
  EffectM.applyPower .self (mkGenPower "ILLUSION_POWER" .buff .single .none false) Dec.one

private def toughEggAfterAdded : EffectM Unit := do
  let cs ← EffectM.getCombat
  EffectM.applyPower .self (mkGenPower "HATCH_POWER" .buff .counter .none false)
    (Dec.ofNat (if cs.currentSide == .enemy then 2 else 1))

private def mkDecimillipedeSegment (id : String) : MonsterDef :=
  { id := id
  , initialStateId := "WRITHE_MOVE"
  , shouldDisappearFromDoom := false
  , nodes := [
      { id := "WRITHE_MOVE", followUpId := "CONSTRICT_MOVE" },
      { id := "CONSTRICT_MOVE", followUpId := "BULK_MOVE" },
      { id := "BULK_MOVE", followUpId := "WRITHE_MOVE" },
      { id := "DEAD_MOVE", followUpId := "REATTACH_MOVE" },
      { id := "REATTACH_MOVE", followUpId := "RAND", mustPerformOnce := true },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "WRITHE_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "BULK_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "CONSTRICT_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "WRITHE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 6, baseVal := 5 } 2 DamageProps.monsterMove true },
      { moveId := "BULK_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 1 DamageProps.monsterMove true
        EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)) },
      { moveId := "CONSTRICT_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkWeakPower 1) Dec.one) },
      { moveId := "DEAD_MOVE", effect := pure () },
      { moveId := "REATTACH_MOVE", effect := EffectM.reattachActor } ]
  , afterAddedToRoom := (do
      EffectM.dedupEvenActorMaxHp 40 46 46 52 8
      EffectM.applyPower .self (mkGenPower "REATTACH_POWER" .buff .single .none false) (Dec.ofNat 25)) }

/-- Flutter asks the announced state for its successor (FlutterPower.cs:48). -/
def thievingHopperNodes : List MonsterNodeDef :=
  [ { id := "THIEVERY_MOVE", followUpId := "FLUTTER_MOVE" }
  , { id := "FLUTTER_MOVE", followUpId := "HAT_TRICK_MOVE" }
  , { id := "HAT_TRICK_MOVE", followUpId := "NAB_MOVE" }
  , { id := "NAB_MOVE", followUpId := "ESCAPE_MOVE" }
  , { id := "ESCAPE_MOVE", followUpId := "ESCAPE_MOVE" } ]

def act2MonsterDefs : List MonsterDef := [
  { id := "BOWLBUG_EGG"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 8, baseVal := 7 } BlockProps.monsterMove) } ] },
  { id := "BOWLBUG_NECTAR"
  , initialStateId := "THRASH_MOVE"
  , nodes := [
      { id := "THRASH_MOVE", followUpId := "BUFF_MOVE" },
      { id := "BUFF_MOVE", followUpId := "THRASH2_MOVE" },
      { id := "THRASH2_MOVE", followUpId := "THRASH2_MOVE" } ]
  , moves := [
      { moveId := "THRASH_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) },
      { moveId := "BUFF_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) { threshold := 9, ascVal := 16, baseVal := 15 }) },
      { moveId := "THRASH2_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) } ] },
  { id := "BOWLBUG_ROCK"
  , initialStateId := "HEADBUTT_MOVE"
  , nodes := [
      { id := "HEADBUTT_MOVE", followUpId := "POST_HEADBUTT" },
      { id := "DIZZY_MOVE", followUpId := "HEADBUTT_MOVE" },
      { id := "POST_HEADBUTT", isConditionalBranch := true
        condBranches := [(.powerDataBool "IMBALANCED_POWER" InternalKey.imbalancedOffBalance, "DIZZY_MOVE")]
        fallbackId := "HEADBUTT_MOVE" } ]
  , moves := [
      { moveId := "HEADBUTT_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 15 } 1 DamageProps.monsterMove true
        EffectM.stunActorIfPowerDataBool (ModelId.mkPower "IMBALANCED_POWER") InternalKey.imbalancedOffBalance
          (some "DIZZY_MOVE") (some "HEADBUTT_MOVE")) },
      { moveId := "DIZZY_MOVE", effect :=
        EffectM.patchActorPowerData (ModelId.mkPower "IMBALANCED_POWER")
          [(InternalKey.imbalancedOffBalance, none)] } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkGenPower "IMBALANCED_POWER" .debuff .single .none false) Dec.one },
  { id := "BOWLBUG_SILK"
  , initialStateId := "TOXIC_SPIT_MOVE"
  , nodes := [
      { id := "TOXIC_SPIT_MOVE", followUpId := "THRASH_MOVE" },
      { id := "THRASH_MOVE", followUpId := "TOXIC_SPIT_MOVE" } ]
  , moves := [
      { moveId := "TOXIC_SPIT_MOVE", effect := EffectM.applyPower .allAllies (mkWeakPower 1) Dec.one },
      { moveId := "THRASH_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 2 DamageProps.monsterMove true } ] },
  { id := "CHOMPER"
  , initialStateId := "CLAMP_MOVE"
  , nodes := [
      { id := "CLAMP_MOVE", followUpId := "SCREECH_MOVE" },
      { id := "SCREECH_MOVE", followUpId := "CLAMP_MOVE" } ]
  , moves := [
      { moveId := "CLAMP_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 2 DamageProps.monsterMove true },
      { moveId := "SCREECH_MOVE", effect := EffectM.addGeneratedCardsToPlayers "DAZED" [(.discard, .bottom, .const 3)] } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkArtifactPower 2) (Dec.ofNat 2) },
  { id := "CRUSHER"
  , initialStateId := "THRASH_MOVE"
  , shouldDisappearFromDoom := false
  , nodes := [
      { id := "THRASH_MOVE", followUpId := "ENLARGING_STRIKE_MOVE" },
      { id := "ENLARGING_STRIKE_MOVE", followUpId := "BUG_STING_MOVE" },
      { id := "BUG_STING_MOVE", followUpId := "ADAPT_MOVE" },
      { id := "ADAPT_MOVE", followUpId := "GUARDED_STRIKE_MOVE" },
      { id := "GUARDED_STRIKE_MOVE", followUpId := "THRASH_MOVE" } ]
  , moves := [
      { moveId := "THRASH_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 14, baseVal := 12 } 1 DamageProps.monsterMove true },
      { moveId := "ENLARGING_STRIKE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies (AscensionVal.const 4) 1 DamageProps.monsterMove true },
      { moveId := "BUG_STING_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 2 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkWeakPower 2) (Dec.ofNat 2)
        EffectM.applyPower .allAllies (mkFrailPower 2) (Dec.ofNat 2)) },
      { moveId := "ADAPT_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, ascVal := 3, baseVal := 2 } },
      { moveId := "GUARDED_STRIKE_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 14, baseVal := 12 } 1 DamageProps.monsterMove true
        EffectM.gainBlock .self (Dec.ofNat 18) BlockProps.monsterMove) } ]
  , afterAddedToRoom := (do
      EffectM.applyPower .self (mkGenPower "BACK_ATTACK_LEFT_POWER" .buff .single .none false) Dec.one
      EffectM.applyPower .self (mkGenPower "CRAB_RAGE_POWER" .buff .single .none false) Dec.one
      if (← EffectM.isDreadMode) then
        EffectM.applyPower .self (mkPlatingPower 14) (Dec.ofNat 14)) },
  mkDecimillipedeSegment "DECIMILLIPEDE_SEGMENT_BACK",
  mkDecimillipedeSegment "DECIMILLIPEDE_SEGMENT_FRONT",
  mkDecimillipedeSegment "DECIMILLIPEDE_SEGMENT_MIDDLE",
  { id := "ENTOMANCER"
  , initialStateId := "BEES_MOVE"
  , nodes := [
      { id := "BEES_MOVE", followUpId := "SPEAR_MOVE" },
      { id := "SPEAR_MOVE", followUpId := "PHEROMONE_SPIT_MOVE" },
      { id := "PHEROMONE_SPIT_MOVE", followUpId := "BEES_MOVE" } ]
  , moves := [
      { moveId := "BEES_MOVE", isAttackIntent := true, effect :=
        EffectM.attackAscHits .allAllies (AscensionVal.const 3) { threshold := 9, ascVal := 8, baseVal := 7 } DamageProps.monsterMove true },
      { moveId := "SPEAR_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 20, baseVal := 18 } 1 DamageProps.monsterMove true },
      { moveId := "PHEROMONE_SPIT_MOVE", effect := (do
        let amt ← EffectM.getActorPowerAmount (ModelId.mkPower "PERSONAL_HIVE_POWER")
        if amt ≤ 0 || amt ≥ 3 then
          EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)
        else
          EffectM.applyPower .self (mkGenPower "PERSONAL_HIVE_POWER" .buff .counter .none false) Dec.one
          EffectM.applyPower .self (mkStrengthPower 1) Dec.one) } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkGenPower "PERSONAL_HIVE_POWER" .buff .counter .none false) Dec.one },
  { id := "EXOSKELETON"
  , initialStateId := "INIT_MOVE"
  , nodes := [
      { id := "INIT_MOVE", isConditionalBranch := true
        slotBranches := [("first", "SKITTER_MOVE"), ("second", "MANDIBLES_MOVE"), ("third", "ENRAGE_MOVE"), ("fourth", "RAND")] },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "SKITTER_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "MANDIBLES_MOVE", weight := 1, repeatType := .cannotRepeat } ] },
      { id := "SKITTER_MOVE", followUpId := "RAND" },
      { id := "MANDIBLES_MOVE", followUpId := "ENRAGE_MOVE" },
      { id := "ENRAGE_MOVE", followUpId := "RAND" } ]
  , moves := [
      { moveId := "SKITTER_MOVE", isAttackIntent := true, effect :=
        EffectM.attackAscHits .allAllies (AscensionVal.const 1) { threshold := 9, ascVal := 4, baseVal := 3 } DamageProps.monsterMove true },
      { moveId := "MANDIBLES_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true },
      { moveId := "ENRAGE_MOVE", effect := EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2) } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkGenPower "HARD_TO_KILL_POWER" .buff .counter .none false) (Dec.ofNat 9) },
  { id := "HUNTER_KILLER"
  , initialStateId := "TENDERIZING_GOOP_MOVE"
  , nodes := [
      { id := "TENDERIZING_GOOP_MOVE", followUpId := "RAND" },
      { id := "BITE_MOVE", followUpId := "RAND" },
      { id := "PUNCTURE_MOVE", followUpId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "BITE_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "PUNCTURE_MOVE", weight := 1, repeatType := .canRepeatXTimes 2 } ] } ]
  , moves := [
      { moveId := "TENDERIZING_GOOP_MOVE", effect := EffectM.applyPower .allAllies (mkGenPower "TENDER_POWER" .debuff .counter .none false) Dec.one },
      { moveId := "BITE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 19, baseVal := 17 } 1 DamageProps.monsterMove true },
      { moveId := "PUNCTURE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 3 DamageProps.monsterMove true } ] },
  { id := "INFESTED_PRISM"
  , initialStateId := "JAB_MOVE"
  , nodes := [
      { id := "JAB_MOVE", followUpId := "JAB_MOVE_2" },
      { id := "JAB_MOVE_2", followUpId := "WHIRLWIND_MOVE" },
      { id := "WHIRLWIND_MOVE", followUpId := "PULSATE_MOVE" },
      { id := "PULSATE_MOVE", followUpId := "JAB_MOVE" } ]
  , moves := [
      { moveId := "JAB_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 15 } 1 DamageProps.monsterMove true },
      { moveId := "JAB_MOVE_2", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 15 } 1 DamageProps.monsterMove true },
      { moveId := "WHIRLWIND_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 6, baseVal := 5 } 3 DamageProps.monsterMove true },
      { moveId := "PULSATE_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 10, baseVal := 8 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkVulnerablePower 1) Dec.one
        EffectM.applyPowerAsc .self (mkGenPower "VITAL_SPARK_POWER" .buff .counter .none false) { threshold := 9, ascVal := 3, baseVal := 2 }) } ]
  , afterAddedToRoom := EffectM.applyPowerAsc .self (mkGenPower "VITAL_SPARK_POWER" .buff .counter .none false) { threshold := 9, ascVal := 3, baseVal := 2 } },
  { id := "KNOWLEDGE_DEMON"
  , initialStateId := "CURSE_OF_KNOWLEDGE_MOVE"
  , nodes := [
      { id := "CURSE_OF_KNOWLEDGE_MOVE", followUpId := "SLAP_MOVE" },
      { id := "SLAP_MOVE", followUpId := "KNOWLEDGE_OVERWHELMING_MOVE" },
      { id := "KNOWLEDGE_OVERWHELMING_MOVE", followUpId := "PONDER_MOVE" },
      { id := "PONDER_MOVE", followUpId := "CURSE_OF_KNOWLEDGE_BRANCH" },
      { id := "CURSE_OF_KNOWLEDGE_BRANCH", isConditionalBranch := true
        condBranches := [(.escalationLt 3, "CURSE_OF_KNOWLEDGE_MOVE")]
        fallbackId := "SLAP_MOVE" } ]
  , moves := [
      { moveId := "CURSE_OF_KNOWLEDGE_MOVE", effect := (do
        let counter ← EffectM.getActorEscalation
        let offers ← match knowledgeCurseOffers counter (← EffectM.isDreadMode) with
          | .ok cards => pure cards
          | .error msg => EffectM.fail msg
        for ally in (← EffectM.getCombat).allies do
          if ally.isAlive then
            if let some pid := ally.playerId then
              EffectM.choosePower pid offers
        let csNow ← EffectM.getCombat
        if csNow.isInProgress && !csNow.isEnding then
          EffectM.incrementActorEscalation) },
      { moveId := "SLAP_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 18, baseVal := 17 } 1 DamageProps.monsterMove true },
      { moveId := "KNOWLEDGE_OVERWHELMING_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 3 DamageProps.monsterMove true },
      { moveId := "PONDER_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 13, baseVal := 11 } 1 DamageProps.monsterMove true
        let cs ← EffectM.getCombat
        EffectM.heal .self (Dec.ofNat (30 * cs.players.length))
        EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, ascVal := 3, baseVal := 2 }) } ] },
  { id := "LOUSE_PROGENITOR"
  , initialStateId := "WEB_CANNON_MOVE"
  , nodes := [
      { id := "WEB_CANNON_MOVE", followUpId := "CURL_AND_GROW_MOVE" },
      { id := "CURL_AND_GROW_MOVE", followUpId := "POUNCE_MOVE" },
      { id := "POUNCE_MOVE", followUpId := "WEB_CANNON_MOVE" } ]
  , moves := [
      { moveId := "WEB_CANNON_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 10, baseVal := 9 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkFrailPower 2) (Dec.ofNat 2)) },
      { moveId := "CURL_AND_GROW_MOVE", effect := (do
        EffectM.gainBlockAsc .self { threshold := 8, ascVal := 18, baseVal := 14 } BlockProps.monsterMove
        EffectM.applyPowerAsc .self (mkStrengthPower 5) { threshold := 9, ascVal := 7, baseVal := 5 }) },
      { moveId := "POUNCE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 14 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := EffectM.applyPowerAsc .self (mkGenPower "CURL_UP_POWER" .buff .counter .none false) { threshold := 8, ascVal := 18, baseVal := 14 } },
  { id := "MYTE"
  , initialStateId := "INIT_MOVE"
  , nodes := [
      { id := "INIT_MOVE", isConditionalBranch := true
        slotBranches := [("first", "TOXIC_MOVE"), ("second", "SUCK_MOVE")] },
      { id := "TOXIC_MOVE", followUpId := "BITE_MOVE" },
      { id := "BITE_MOVE", followUpId := "SUCK_MOVE" },
      { id := "SUCK_MOVE", followUpId := "TOXIC_MOVE" } ]
  , moves := [
      { moveId := "TOXIC_MOVE", effect := EffectM.addGeneratedCardsToPlayers "TOXIC" [(.hand, .bottom, .const 2)] },
      { moveId := "BITE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 15, baseVal := 13 } 1 DamageProps.monsterMove true },
      { moveId := "SUCK_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 6, baseVal := 4 } 1 DamageProps.monsterMove true
        EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, ascVal := 3, baseVal := 2 }) } ] },
  { id := "OVICOPTER"
  , initialStateId := "LAY_EGGS_MOVE"
  , nodes := [
      { id := "LAY_EGGS_MOVE", followUpId := "SMASH_MOVE" },
      { id := "NUTRITIONAL_PASTE_MOVE", followUpId := "SMASH_MOVE" },
      { id := "SMASH_MOVE", followUpId := "TENDERIZER_MOVE" },
      { id := "TENDERIZER_MOVE", followUpId := "SUMMON_BRANCH_STATE" },
      { id := "SUMMON_BRANCH_STATE", isConditionalBranch := true
        condBranches := [(.livingTeammatesLe 3, "LAY_EGGS_MOVE")]
        fallbackId := "NUTRITIONAL_PASTE_MOVE" } ]
  , moves := [
      { moveId := "LAY_EGGS_MOVE", effect :=
        EffectM.spawnMonstersInLastFreeSlots 3
          { modelId := ModelId.mkMonster "TOUGH_EGG"
          , minHpBase := 14, maxHpBase := 18, minHpAsc := 15, maxHpAsc := 19
          , initialMoveId := "HATCH_MOVE" }
          toughEggAfterAdded (afterSpawn := fun egg => EffectM.applyPower (.creature egg) mkMinionPower Dec.one) },
      { moveId := "SMASH_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 16 } 1 DamageProps.monsterMove true },
      { moveId := "TENDERIZER_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkVulnerablePower 2) (Dec.ofNat 2)) },
      { moveId := "NUTRITIONAL_PASTE_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 3) { threshold := 9, ascVal := 4, baseVal := 3 } } ] },
  { id := "PARAFRIGHT"
  , initialStateId := "SLAM_MOVE"
  , shouldDisappearFromDoom := false
  , nodes := [
      { id := "SLAM_MOVE", followUpId := "SLAM_MOVE" } ]
  , moves := [
      { moveId := "SLAM_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 16 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := parafrightAfterAdded },
  { id := "ROCKET"
  , initialStateId := "CALCULATING_MOVE"
  , shouldDisappearFromDoom := false
  , nodes := [
      { id := "CALCULATING_MOVE", followUpId := "PRECISE_SMASH_MOVE" },
      { id := "PRECISE_SMASH_MOVE", followUpId := "CHARGE_UP_MOVE" },
      { id := "PRECISE_SMASH_MOVE_2", followUpId := "" },
      { id := "CHARGE_UP_MOVE", followUpId := "ROCKET_CLAW_MOVE" },
      { id := "ROCKET_CLAW_MOVE", followUpId := "RECHARGE_MOVE" },
      { id := "RECHARGE_MOVE", followUpId := "CALCULATING_MOVE" } ]
  , moves := [
      { moveId := "CALCULATING_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 1 DamageProps.monsterMove true },
      { moveId := "PRECISE_SMASH_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 20, baseVal := 18 } 1 DamageProps.monsterMove true },
      { moveId := "PRECISE_SMASH_MOVE_2", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 20, baseVal := 18 } 1 DamageProps.monsterMove true },
      { moveId := "CHARGE_UP_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, ascVal := 3, baseVal := 2 } },
      { moveId := "ROCKET_CLAW_MOVE", isAttackIntent := true, effect := (do
        let dread ← EffectM.isDreadMode
        EffectM.attackAsc .allAllies
          { threshold := 9, ascVal := if dread then 40 else 35, baseVal := if dread then 36 else 31 }
          1 DamageProps.monsterMove true) },
      { moveId := "RECHARGE_MOVE", effect := pure () } ]
  , afterAddedToRoom := (do
      EffectM.applyPower .allAllies (mkGenPower "SURROUNDED_POWER" .debuff .single .none false) Dec.one
      EffectM.applyPower .self (mkGenPower "BACK_ATTACK_RIGHT_POWER" .buff .single .none false) Dec.one
      EffectM.applyPower .self (mkGenPower "CRAB_RAGE_POWER" .buff .single .none false) Dec.one
      if (← EffectM.isDreadMode) then
        EffectM.applyPower .self (mkPlatingPower 14) (Dec.ofNat 14)) },
  { id := "SLUMBERING_BEETLE"
  , initialStateId := "SNORE_MOVE"
  , nodes := [
      { id := "SNORE_MOVE", followUpId := "SNORE_NEXT" },
      { id := "ROLL_OUT_MOVE", followUpId := "ROLL_OUT_MOVE" },
      { id := "SNORE_NEXT", isConditionalBranch := true
        condBranches := [(.hasPower "SLUMBER_POWER", "SNORE_MOVE")]
        fallbackId := "ROLL_OUT_MOVE" } ]
  , moves := [
      { moveId := "SNORE_MOVE", effect := pure () },
      { moveId := "WAKE_UP_MOVE", effect := EffectM.removePower .self (ModelId.mkPower "PLATING_POWER") },
      { moveId := "ROLL_OUT_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 18, baseVal := 16 } 1 DamageProps.monsterMove true
        EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)) } ]
  , afterAddedToRoom := (do
      EffectM.applyPowerAsc .self (mkPlatingPower 15) { threshold := 8, ascVal := 18, baseVal := 15 }
      EffectM.applyPower .self (mkGenPower "SLUMBER_POWER" .buff .counter .none false) (Dec.ofNat 3)) },
  { id := "SPINY_TOAD"
  , initialStateId := "PROTRUDING_SPIKES_MOVE"
  , nodes := [
      { id := "PROTRUDING_SPIKES_MOVE", followUpId := "SPIKE_EXPLOSION_MOVE" },
      { id := "SPIKE_EXPLOSION_MOVE", followUpId := "TONGUE_LASH_MOVE" },
      { id := "TONGUE_LASH_MOVE", followUpId := "PROTRUDING_SPIKES_MOVE" } ]
  , moves := [
      { moveId := "PROTRUDING_SPIKES_MOVE", effect := EffectM.applyPower .self (mkThornsPower 5) (Dec.ofNat 5) },
      { moveId := "SPIKE_EXPLOSION_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 25, baseVal := 23 } 1 DamageProps.monsterMove true
        EffectM.applyPower .self (mkThornsPower 5) (Dec.ofInt (-5))) },
      { moveId := "TONGUE_LASH_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 19, baseVal := 17 } 1 DamageProps.monsterMove true } ] },
  { id := "THE_INSATIABLE"
  , initialStateId := "LIQUIFY_GROUND_MOVE"
  , nodes := [
      { id := "LIQUIFY_GROUND_MOVE", followUpId := "THRASH_MOVE" },
      { id := "THRASH_MOVE", followUpId := "LUNGING_BITE_MOVE" },
      { id := "LUNGING_BITE_MOVE", followUpId := "SALIVATE_MOVE" },
      { id := "SALIVATE_MOVE", followUpId := "THRASH_MOVE_2" },
      { id := "THRASH_MOVE_2", followUpId := "THRASH_MOVE" } ]
  , moves := [
      { moveId := "LIQUIFY_GROUND_MOVE", requiresShuffleRng := true, effect := (do
        -- TheInsatiable.cs:68–78,135–137. Dread, not ascension, shortens the timer.
        let timer := if ← EffectM.isDreadMode then 3 else 4
        EffectM.applyLinkedPowerToOpponents (mkGenPower "SANDPIT_POWER" .buff .counter .instanced false) (Dec.ofNat timer) false
        EffectM.addGeneratedCardsToPlayers "FRANTIC_ESCAPE" [(.draw, .random, .const 3), (.discard, .random, .const 3)] false) },
      { moveId := "THRASH_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) },
      { moveId := "LUNGING_BITE_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 28, ascVal := 31 } 1 DamageProps.monsterMove true) },
      { moveId := "SALIVATE_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, baseVal := 2, ascVal := 3 } },
      { moveId := "THRASH_MOVE_2", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) } ] },
  { id := "THE_OBSCURA"
  , initialStateId := "ILLUSION_MOVE"
  , nodes := [
      { id := "ILLUSION_MOVE", followUpId := "RAND" },
      { id := "PIERCING_GAZE_MOVE", followUpId := "RAND" },
      { id := "SAIL_MOVE", followUpId := "RAND" },
      { id := "HARDENING_STRIKE_MOVE", followUpId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "PIERCING_GAZE_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "SAIL_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "HARDENING_STRIKE_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "ILLUSION_MOVE", effect :=
        EffectM.spawnMonster
          { modelId := ModelId.mkMonster "PARAFRIGHT"
          , minHpBase := 21, maxHpBase := 21, minHpAsc := 21, maxHpAsc := 21
          , initialMoveId := "SLAM_MOVE", slotName := "illusion"
          , shouldDisappearFromDoom := false }
          parafrightAfterAdded },
      { moveId := "PIERCING_GAZE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 11, baseVal := 10 } 1 DamageProps.monsterMove true },
      { moveId := "SAIL_MOVE", effect := EffectM.applyPower .livingTeammates (mkStrengthPower 3) (Dec.ofNat 3) },
      { moveId := "HARDENING_STRIKE_MOVE", isAttackIntent := true, effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 7, baseVal := 6 } BlockProps.monsterMove) } ] },
  { id := "THIEVING_HOPPER"
  , initialStateId := "THIEVERY_MOVE"
  , nodes := thievingHopperNodes
  , moves := [
      { moveId := "THIEVERY_MOVE", isAttackIntent := true, effect := (do
        EffectM.stealCardFromOpponents (ModelId.mkPower "SWIPE_POWER")
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 19, baseVal := 17 } 1 DamageProps.monsterMove true) },
      { moveId := "FLUTTER_MOVE", effect := EffectM.applyPower .self (mkGenPower "FLUTTER_POWER" .buff .counter .none false) (Dec.ofNat 5) },
      { moveId := "HAT_TRICK_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 23, baseVal := 21 } 1 DamageProps.monsterMove true },
      { moveId := "NAB_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 14 } 1 DamageProps.monsterMove true },
      { moveId := "ESCAPE_MOVE", effect := EffectM.escapeActor } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkGenPower "ESCAPE_ARTIST_POWER" .buff .counter .none false) (Dec.ofNat 5) },
  { id := "TOUGH_EGG"
  , initialStateId := "HATCH_MOVE"
  , nodes := [
      { id := "HATCH_MOVE", followUpId := "NIBBLE_MOVE" },
      { id := "NIBBLE_MOVE", followUpId := "NIBBLE_MOVE" } ]
  , moves := [
      { moveId := "HATCH_MOVE", effect := (do
        EffectM.removePower .self (ModelId.mkPower "HATCH_POWER")
        EffectM.removeAllActorPowersExcept [ModelId.mkPower "MINION_POWER", ModelId.mkPower "IMPALED_POWER"]
        EffectM.setActorMaxAndCurrentHpRange 19 22 20 23 hiveHpFactor) },
      { moveId := "NIBBLE_MOVE", isAttackIntent := true, effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := toughEggAfterAdded },
  { id := "TUNNELER"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BURROW_MOVE" },
      { id := "BURROW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "FROM_BELOW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "DIZZY_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 13, ascVal := 15 } 1 DamageProps.monsterMove true) },
      { moveId := "BURROW_MOVE", effect := (do
        EffectM.applyPower .self (mkGenPower "BURROWED_POWER" .buff .single .none false) Dec.one
        EffectM.gainBlockAsc .self { threshold := 8, baseVal := 32, ascVal := 37 } BlockProps.monsterMove) },
      { moveId := "FROM_BELOW_MOVE", isAttackIntent := true, effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 24, ascVal := 28 } 1 DamageProps.monsterMove true) },
      { moveId := "DIZZY_MOVE", effect := pure () } ] }
]

end Sts2Model.Content
