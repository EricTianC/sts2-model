/-
  Unified Act2 monster definitions (17 monsters, sorted strictly by ID).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

private def parafrightAfterAdded : EffectM Unit :=
  EffectM.applyPower .self (mkGenPower "ILLUSION_POWER" .buff .single .none false) Dec.one

private def toughEggAfterAdded : EffectM Unit := do
  let cs ← EffectM.getCombat
  EffectM.applyPower .self (mkGenPower "HATCH_POWER" .buff .counter .none false)
    (Dec.ofNat (if cs.currentSide == .enemy then 2 else 1))

private def toughEggMinionAfterAdded : EffectM Unit := do
  toughEggAfterAdded
  EffectM.applyPower .self mkMinionPower Dec.one

def act2MonsterDefs : List MonsterDef := [
  { id := "BOWLBUG_EGG"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 8, baseVal := 7 } BlockProps.monsterMove) } ] },
  { id := "BOWLBUG_NECTAR"
  , initialStateId := "THRASH_MOVE"
  , nodes := [
      { id := "THRASH_MOVE", followUpId := "BUFF_MOVE" },
      { id := "BUFF_MOVE", followUpId := "THRASH2_MOVE" },
      { id := "THRASH2_MOVE", followUpId := "THRASH2_MOVE" } ]
  , moves := [
      { moveId := "THRASH_MOVE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) },
      { moveId := "BUFF_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) { threshold := 9, ascVal := 16, baseVal := 15 }) },
      { moveId := "THRASH2_MOVE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) } ] },
  { id := "BOWLBUG_ROCK"
  , initialStateId := "HEADBUTT_MOVE"
  , nodes := [
      { id := "HEADBUTT_MOVE", followUpId := "POST_HEADBUTT" },
      { id := "DIZZY_MOVE", followUpId := "HEADBUTT_MOVE" },
      { id := "POST_HEADBUTT", isConditionalBranch := true
        condBranches := [(.powerDataBool "IMBALANCED_POWER" InternalKey.imbalancedOffBalance, "DIZZY_MOVE")]
        fallbackId := "HEADBUTT_MOVE" } ]
  , moves := [
      { moveId := "HEADBUTT_MOVE", effect := (do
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
      { moveId := "THRASH_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 2 DamageProps.monsterMove true } ] },
  { id := "CHOMPER"
  , initialStateId := "CLAMP_MOVE"
  , nodes := [
      { id := "CLAMP_MOVE", followUpId := "SCREECH_MOVE" },
      { id := "SCREECH_MOVE", followUpId := "CLAMP_MOVE" } ]
  , moves := [
      { moveId := "CLAMP_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 2 DamageProps.monsterMove true },
      { moveId := "SCREECH_MOVE", effect := EffectM.addGeneratedCardsToPlayers "DAZED" [(.discard, .bottom, .const 3)] } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkArtifactPower 2) (Dec.ofNat 2) },
  { id := "EXOSKELETON"
  , initialStateId := "INIT_MOVE"
  , nodes := [
      { id := "INIT_MOVE", isConditionalBranch := true
        slotBranches := [("first", "SKITTER_MOVE"), ("second", "MANDIBLES_MOVE"), ("third", "ENRAGE_MOVE"), ("fourth", "RAND")]
        fallbackId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "SKITTER_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "MANDIBLES_MOVE", weight := 1, repeatType := .cannotRepeat } ] },
      { id := "SKITTER_MOVE", followUpId := "RAND" },
      { id := "MANDIBLES_MOVE", followUpId := "ENRAGE_MOVE" },
      { id := "ENRAGE_MOVE", followUpId := "RAND" } ]
  , moves := [
      { moveId := "SKITTER_MOVE", effect :=
        EffectM.attackAscHits .allAllies (AscensionVal.const 1) { threshold := 9, ascVal := 4, baseVal := 3 } DamageProps.monsterMove true },
      { moveId := "MANDIBLES_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true },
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
      { moveId := "BITE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 19, baseVal := 17 } 1 DamageProps.monsterMove true },
      { moveId := "PUNCTURE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 3 DamageProps.monsterMove true } ] },
  { id := "LOUSE_PROGENITOR"
  , initialStateId := "WEB_CANNON_MOVE"
  , nodes := [
      { id := "WEB_CANNON_MOVE", followUpId := "CURL_AND_GROW_MOVE" },
      { id := "CURL_AND_GROW_MOVE", followUpId := "POUNCE_MOVE" },
      { id := "POUNCE_MOVE", followUpId := "WEB_CANNON_MOVE" } ]
  , moves := [
      { moveId := "WEB_CANNON_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 10, baseVal := 9 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkFrailPower 2) (Dec.ofNat 2)) },
      { moveId := "CURL_AND_GROW_MOVE", effect := (do
        EffectM.gainBlockAsc .self { threshold := 8, ascVal := 18, baseVal := 14 } BlockProps.monsterMove
        EffectM.applyPowerAsc .self (mkStrengthPower 5) { threshold := 9, ascVal := 7, baseVal := 5 }) },
      { moveId := "POUNCE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 14 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := EffectM.applyPowerAsc .self (mkGenPower "CURL_UP_POWER" .buff .counter .none false) { threshold := 8, ascVal := 18, baseVal := 14 } },
  { id := "MYTE"
  , initialStateId := "INIT_MOVE"
  , nodes := [
      { id := "INIT_MOVE", isConditionalBranch := true
        slotBranches := [("first", "TOXIC_MOVE"), ("second", "SUCK_MOVE")]
        fallbackId := "SUCK_MOVE" },
      { id := "TOXIC_MOVE", followUpId := "BITE_MOVE" },
      { id := "BITE_MOVE", followUpId := "SUCK_MOVE" },
      { id := "SUCK_MOVE", followUpId := "TOXIC_MOVE" } ]
  , moves := [
      { moveId := "TOXIC_MOVE", effect := EffectM.addGeneratedCardsToPlayers "TOXIC" [(.hand, .bottom, .const 2)] },
      { moveId := "BITE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 15, baseVal := 13 } 1 DamageProps.monsterMove true },
      { moveId := "SUCK_MOVE", effect := (do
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
        EffectM.spawnMonstersInLastFreeSlots ["egg1", "egg2", "egg3", "egg4", "egg5"] 3
          { modelId := ModelId.mkMonster "TOUGH_EGG"
          , minHpBase := 14, maxHpBase := 18, minHpAsc := 15, maxHpAsc := 19
          , initialMoveId := "HATCH_MOVE" }
          toughEggMinionAfterAdded },
      { moveId := "SMASH_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 16 } 1 DamageProps.monsterMove true },
      { moveId := "TENDERIZER_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.applyPower .allAllies (mkVulnerablePower 2) (Dec.ofNat 2)) },
      { moveId := "NUTRITIONAL_PASTE_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 3) { threshold := 9, ascVal := 4, baseVal := 3 } } ] },
  { id := "PARAFRIGHT"
  , initialStateId := "SLAM_MOVE"
  , shouldDisappearFromDoom := false
  , nodes := [
      { id := "SLAM_MOVE", followUpId := "SLAM_MOVE" } ]
  , moves := [
      { moveId := "SLAM_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 17, baseVal := 16 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := parafrightAfterAdded },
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
      { moveId := "ROLL_OUT_MOVE", effect := (do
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
      { moveId := "SPIKE_EXPLOSION_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 25, baseVal := 23 } 1 DamageProps.monsterMove true
        EffectM.applyPower .self (mkThornsPower 5) (Dec.ofInt (-5))) },
      { moveId := "TONGUE_LASH_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 19, baseVal := 17 } 1 DamageProps.monsterMove true } ] },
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
        EffectM.applyLinkedPowerToOpponents (mkGenPower "SANDPIT_POWER" .buff .counter .instanced false) (Dec.ofNat 4) false
        EffectM.addGeneratedCardsToPlayers "FRANTIC_ESCAPE" [(.draw, .random, .const 3), (.discard, .random, .const 3)] false) },
      { moveId := "THRASH_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) },
      { moveId := "LUNGING_BITE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 28, ascVal := 31 } 1 DamageProps.monsterMove true) },
      { moveId := "SALIVATE_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, baseVal := 2, ascVal := 3 } },
      { moveId := "THRASH_MOVE_2", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) } ] },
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
      { moveId := "PIERCING_GAZE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 11, baseVal := 10 } 1 DamageProps.monsterMove true },
      { moveId := "SAIL_MOVE", effect := EffectM.applyPower .livingTeammates (mkStrengthPower 3) (Dec.ofNat 3) },
      { moveId := "HARDENING_STRIKE_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 7, baseVal := 6 } BlockProps.monsterMove) } ] },
  { id := "TOUGH_EGG"
  , initialStateId := "HATCH_MOVE"
  , nodes := [
      { id := "HATCH_MOVE", followUpId := "NIBBLE_MOVE" },
      { id := "NIBBLE_MOVE", followUpId := "NIBBLE_MOVE" } ]
  , moves := [
      { moveId := "HATCH_MOVE", effect := (do
        EffectM.removePower .self (ModelId.mkPower "HATCH_POWER")
        EffectM.removeAllActorPowersExcept [ModelId.mkPower "MINION_POWER", ModelId.mkPower "IMPALED_POWER"]
        EffectM.setActorMaxAndCurrentHpRange 19 22 20 23 8) },
      { moveId := "NIBBLE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := toughEggAfterAdded },
  { id := "TUNNELER"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BURROW_MOVE" },
      { id := "BURROW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "FROM_BELOW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "DIZZY_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 13, ascVal := 15 } 1 DamageProps.monsterMove true) },
      { moveId := "BURROW_MOVE", effect := (do
        EffectM.applyPower .self (mkGenPower "BURROWED_POWER" .buff .single .none false) Dec.one
        EffectM.gainBlockAsc .self { threshold := 8, baseVal := 32, ascVal := 37 } BlockProps.monsterMove) },
      { moveId := "FROM_BELOW_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 24, ascVal := 28 } 1 DamageProps.monsterMove true) },
      { moveId := "DIZZY_MOVE", effect := pure () } ] }
]

end Sts2Model.Content
