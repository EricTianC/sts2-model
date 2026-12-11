/-
  Unified Act1 monster definitions (14 monsters).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def act1MonsterDefs : List MonsterDef := [
  { id := "ASSASSIN_RUBY_RAIDER"
  , initialStateId := "KILLSHOT_MOVE"
  , nodes := [
      { id := "KILLSHOT_MOVE", followUpId := "KILLSHOT_MOVE" } ]
  , moves := [
      { moveId := "KILLSHOT_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 11, baseVal := 10 } 1 DamageProps.monsterMove true) } ] },
  { id := "AXE_RUBY_RAIDER"
  , initialStateId := "SWING_1"
  , nodes := [
      { id := "SWING_1", followUpId := "SWING_2" },
      { id := "SWING_2", followUpId := "BIG_SWING" },
      { id := "BIG_SWING", followUpId := "SWING_1" } ]
  , moves := [
      { moveId := "SWING_1", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 6, baseVal := 5 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 6, baseVal := 5 } BlockProps.monsterMove) },
      { moveId := "SWING_2", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 6, baseVal := 5 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 6, baseVal := 5 } BlockProps.monsterMove) },
      { moveId := "BIG_SWING", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 13, baseVal := 12 } 1 DamageProps.monsterMove true) } ] },
  { id := "BRUTE_RUBY_RAIDER"
  , initialStateId := "BEAT_MOVE"
  , nodes := [
      { id := "BEAT_MOVE", followUpId := "ROAR_MOVE" },
      { id := "ROAR_MOVE", followUpId := "BEAT_MOVE" } ]
  , moves := [
      { moveId := "BEAT_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true) },
      { moveId := "ROAR_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (AscensionVal.const 3)) } ] },
  { id := "CALCIFIED_CULTIST"
  , initialStateId := "INCANTATION_MOVE"
  , nodes := [
      { id := "INCANTATION_MOVE", followUpId := "DARK_STRIKE_MOVE" },
      { id := "DARK_STRIKE_MOVE", followUpId := "DARK_STRIKE_MOVE" } ]
  , moves := [
      { moveId := "INCANTATION_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "RITUAL_POWER" .buff .counter .none false) (AscensionVal.const 2)) },
      { moveId := "DARK_STRIKE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 11, baseVal := 9 } 1 DamageProps.monsterMove true) } ] },
  { id := "CROSSBOW_RUBY_RAIDER"
  , initialStateId := "RELOAD_MOVE"
  , nodes := [
      { id := "RELOAD_MOVE", followUpId := "FIRE_MOVE" },
      { id := "FIRE_MOVE", followUpId := "RELOAD_MOVE" } ]
  , moves := [
      { moveId := "RELOAD_MOVE", effect := EffectM.gainBlockAsc .self (AscensionVal.const 3) BlockProps.monsterMove },
      { moveId := "FIRE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 14 } 1 DamageProps.monsterMove true } ] },
  { id := "DAMP_CULTIST"
  , initialStateId := "INCANTATION_MOVE"
  , nodes := [
      { id := "INCANTATION_MOVE", followUpId := "DARK_STRIKE_MOVE" },
      { id := "DARK_STRIKE_MOVE", followUpId := "DARK_STRIKE_MOVE" } ]
  , moves := [
      { moveId := "INCANTATION_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "RITUAL_POWER" .buff .counter .none false) { threshold := 9, ascVal := 6, baseVal := 5 }) },
      { moveId := "DARK_STRIKE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 3, baseVal := 1 } 1 DamageProps.monsterMove true) } ] },
  { id := "FAT_GREMLIN"
  , initialStateId := "SPAWNED_MOVE"
  , nodes := [
      { id := "SPAWNED_MOVE", followUpId := "FLEE_MOVE" },
      { id := "FLEE_MOVE", followUpId := "FLEE_MOVE" } ]
  , moves := [
      { moveId := "SPAWNED_MOVE", effect := pure () },
      { moveId := "FLEE_MOVE", effect := EffectM.escapeActor } ] },
  { id := "FLYCONID"
  , initialStateId := "INITIAL"
  , nodes := [
      { id := "INITIAL", isRandomBranch := true, randomBranches := [
          { stateId := "FRAIL_SPORES_MOVE", weight := 1, repeatType := .cannotRepeat, cooldown := 2 },
          { stateId := "SMASH_MOVE", weight := 1, repeatType := .cannotRepeat } ] },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "VULNERABLE_SPORES_MOVE", weight := 1, repeatType := .cannotRepeat, cooldown := 3 },
          { stateId := "FRAIL_SPORES_MOVE", weight := 1, repeatType := .cannotRepeat, cooldown := 2 },
          { stateId := "SMASH_MOVE", weight := 1, repeatType := .cannotRepeat } ] },
      { id := "VULNERABLE_SPORES_MOVE", followUpId := "RAND" },
      { id := "FRAIL_SPORES_MOVE", followUpId := "RAND" },
      { id := "SMASH_MOVE", followUpId := "RAND" } ]
  , moves := [
      { moveId := "VULNERABLE_SPORES_MOVE", effect := EffectM.applyPowerAsc .allAllies (mkVulnerablePower 2) (AscensionVal.const 2) },
      { moveId := "FRAIL_SPORES_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true
        EffectM.applyPowerAsc .allAllies (mkFrailPower 2) (AscensionVal.const 2)) },
      { moveId := "SMASH_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 12, baseVal := 11 } 1 DamageProps.monsterMove true } ] },
  { id := "FUZZY_WURM_CRAWLER"
  , initialStateId := "FIRST_ACID_GOOP"
  , nodes := [
      { id := "FIRST_ACID_GOOP", followUpId := "INHALE" },
      { id := "INHALE", followUpId := "ACID_GOOP" },
      { id := "ACID_GOOP", followUpId := "FIRST_ACID_GOOP" } ]
  , moves := [
      { moveId := "FIRST_ACID_GOOP", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 4, ascVal := 6 } 1 DamageProps.monsterMove true) },
      { moveId := "INHALE", effect := EffectM.applyPower .self (mkStrengthPower 7) (Dec.ofNat 7) },
      { moveId := "ACID_GOOP", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 4, ascVal := 6 } 1 DamageProps.monsterMove true) } ] },
  { id := "INKLET"
  , initialStateId := "JAB_MOVE"
  , nodes := [
      { id := "JAB_MOVE", followUpId := "RAND" },
      { id := "WHIRLWIND_MOVE", followUpId := "JAB_MOVE" },
      { id := "PIERCING_GAZE_MOVE", followUpId := "JAB_MOVE" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "PIERCING_GAZE_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "WHIRLWIND_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "JAB_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 1 DamageProps.monsterMove true },
      { moveId := "WHIRLWIND_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 3, baseVal := 2 } 3 DamageProps.monsterMove true },
      { moveId := "PIERCING_GAZE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 11, baseVal := 10 } 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := EffectM.applyPower .self (mkGenPower "SLIPPERY_POWER" .buff .counter .none false) Dec.one },
  { id := "LEAF_SLIME_M"
  , initialStateId := "STICKY_SHOT"
  , nodes := [
      { id := "STICKY_SHOT", followUpId := "CLUMP_SHOT" },
      { id := "CLUMP_SHOT", followUpId := "STICKY_SHOT" } ]
  , moves := [
      { moveId := "STICKY_SHOT", effect := EffectM.addGeneratedCardsToPlayers "SLIMED" [(.discard, .bottom, .const 2)] },
      { moveId := "CLUMP_SHOT", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true } ] },
  { id := "LEAF_SLIME_S"
  , initialStateId := "RAND"
  , nodes := [
      { id := "TACKLE_MOVE", followUpId := "RAND" },
      { id := "GOOP_MOVE", followUpId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "TACKLE_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "GOOP_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "TACKLE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 1 DamageProps.monsterMove true },
      { moveId := "GOOP_MOVE", effect := EffectM.addGeneratedCardsToPlayers "SLIMED" [(.discard, .bottom, .const 1)] } ] },
  { id := "MAWLER"
  , initialStateId := "CLAW_MOVE"
  , nodes := [
      { id := "CLAW_MOVE", followUpId := "RAND" },
      { id := "RIP_AND_TEAR_MOVE", followUpId := "RAND" },
      { id := "ROAR_MOVE", followUpId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "RIP_AND_TEAR_MOVE", weight := 1, repeatType := .cannotRepeat },
          { stateId := "ROAR_MOVE", weight := 1, repeatType := .useOnlyOnce },
          { stateId := "CLAW_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "CLAW_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 2 DamageProps.monsterMove true },
      { moveId := "RIP_AND_TEAR_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 16, baseVal := 14 } 1 DamageProps.monsterMove true },
      { moveId := "ROAR_MOVE", effect := EffectM.applyPowerAsc .allAllies (mkVulnerablePower 3) (AscensionVal.const 3) } ] },
  { id := "NIBBIT"
  , initialStateId := "BUTT_MOVE"
  , startEmpty := true
  , nodes := [
      { id := "BUTT_MOVE", followUpId := "SLICE_MOVE" },
      { id := "SLICE_MOVE", followUpId := "HISS_MOVE" },
      { id := "HISS_MOVE", followUpId := "BUTT_MOVE" } ]
  , moves := [
      { moveId := "BUTT_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 12, ascVal := 13 } 1 DamageProps.monsterMove true) },
      { moveId := "SLICE_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, baseVal := 6, ascVal := 7 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 8, baseVal := 5, ascVal := 6 } BlockProps.monsterMove) },
      { moveId := "HISS_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, baseVal := 2, ascVal := 3 } } ] },
  { id := "SEAPUNK"
  , initialStateId := "SEA_KICK_MOVE"
  , nodes := [
      { id := "SEA_KICK_MOVE", followUpId := "SPINNING_KICK_MOVE" },
      { id := "SPINNING_KICK_MOVE", followUpId := "BUBBLE_BURP_MOVE" },
      { id := "BUBBLE_BURP_MOVE", followUpId := "SEA_KICK_MOVE" } ]
  , moves := [
      { moveId := "SEA_KICK_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 13, baseVal := 11 } 1 DamageProps.monsterMove true) },
      { moveId := "SPINNING_KICK_MOVE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 2) 4 DamageProps.monsterMove true) },
      { moveId := "BUBBLE_BURP_MOVE", effect := (do
        EffectM.gainBlockAsc .self { threshold := 8, ascVal := 8, baseVal := 7 } BlockProps.monsterMove
        EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) { threshold := 9, ascVal := 2, baseVal := 1 }) } ] },
  { id := "SHRINKER_BEETLE"
  , initialStateId := "SHRINKER_MOVE"
  , nodes := [
      { id := "SHRINKER_MOVE", followUpId := "CHOMP_MOVE" },
      { id := "CHOMP_MOVE", followUpId := "STOMP_MOVE" },
      { id := "STOMP_MOVE", followUpId := "CHOMP_MOVE" } ]
  , moves := [
      { moveId := "SHRINKER_MOVE", effect := (EffectM.applyPowerAsc .allAllies (mkGenPower "SHRINK_POWER" .debuff .counter .none true) (AscensionVal.const (-1))) },
      { moveId := "CHOMP_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true) },
      { moveId := "STOMP_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 14, baseVal := 13 } 1 DamageProps.monsterMove true) } ] },
  { id := "SLITHERING_STRANGLER"
  , initialStateId := "CONSTRICT"
  , nodes := [
      { id := "CONSTRICT", followUpId := "rand" },
      { id := "THWACK", followUpId := "CONSTRICT" },
      { id := "LASH", followUpId := "CONSTRICT" },
      { id := "rand", isRandomBranch := true, randomTargets := [("THWACK", 1), ("LASH", 1)] } ]
  , moves := [
      { moveId := "CONSTRICT", effect := (EffectM.applyPowerAsc .allAllies (mkGenPower "CONSTRICT_POWER" .debuff .counter .none false) (AscensionVal.const 3)) },
      { moveId := "THWACK", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self (AscensionVal.const 5) BlockProps.monsterMove) },
      { moveId := "LASH", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 13, baseVal := 12 } 1 DamageProps.monsterMove true) } ] },
  { id := "SNAPPING_JAXFRUIT"
  , initialStateId := "ENERGY_ORB_MOVE"
  , nodes := [
      { id := "ENERGY_ORB_MOVE", followUpId := "ENERGY_ORB_MOVE" } ]
  , moves := [
      { moveId := "ENERGY_ORB_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 1 DamageProps.monsterMove true
        EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)) } ] },
  { id := "TRACKER_RUBY_RAIDER"
  , initialStateId := "TRACK_MOVE"
  , nodes := [
      { id := "TRACK_MOVE", followUpId := "HOUNDS_MOVE" },
      { id := "HOUNDS_MOVE", followUpId := "HOUNDS_MOVE" } ]
  , moves := [
      { moveId := "TRACK_MOVE", effect := EffectM.applyPowerAsc .allAllies (mkFrailPower 2) (AscensionVal.const 2) },
      { moveId := "HOUNDS_MOVE", effect := (do
        let hits ← EffectM.evalAscensionVal { threshold := 9, ascVal := 9, baseVal := 8 }
        EffectM.attackAsc .allAllies (AscensionVal.const 1) hits.toNat DamageProps.monsterMove true) } ] },
  { id := "TWIG_SLIME_M"
  , initialStateId := "STICKY_SHOT_MOVE"
  , nodes := [
      { id := "POKEY_POUNCE_MOVE", followUpId := "RAND" },
      { id := "STICKY_SHOT_MOVE", followUpId := "RAND" },
      { id := "RAND", isRandomBranch := true, randomBranches := [
          { stateId := "POKEY_POUNCE_MOVE", weight := 1, repeatType := .canRepeatXTimes 2 },
          { stateId := "STICKY_SHOT_MOVE", weight := 1, repeatType := .cannotRepeat } ] } ]
  , moves := [
      { moveId := "POKEY_POUNCE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 12, baseVal := 11 } 1 DamageProps.monsterMove true },
      { moveId := "STICKY_SHOT_MOVE", effect := EffectM.addGeneratedCardsToPlayers "SLIMED" [(.discard, .bottom, .const 1)] } ] },
  { id := "TWIG_SLIME_S"
  , initialStateId := "TACKLE_MOVE"
  , nodes := [
      { id := "TACKLE_MOVE", followUpId := "TACKLE_MOVE" } ]
  , moves := [
      { moveId := "TACKLE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 5, baseVal := 4 } 1 DamageProps.monsterMove true) } ] },
  { id := "VANTOM"
  , initialStateId := "INK_BLOT_MOVE"
  , nodes := [
      { id := "INK_BLOT_MOVE", followUpId := "INKY_LANCE_MOVE" },
      { id := "INKY_LANCE_MOVE", followUpId := "DISMEMBER_MOVE" },
      { id := "DISMEMBER_MOVE", followUpId := "PREPARE_MOVE" },
      { id := "PREPARE_MOVE", followUpId := "INK_BLOT_MOVE" } ]
  , moves := [
      { moveId := "INK_BLOT_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 7, ascVal := 8 } 1 DamageProps.monsterMove true) },
      { moveId := "INKY_LANCE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 6, ascVal := 7 } 2 DamageProps.monsterMove true) },
      { moveId := "DISMEMBER_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, baseVal := 26, ascVal := 30 } 1 DamageProps.monsterMove true
        EffectM.addGeneratedCardsToPlayers "WOUND" [(.discard, .bottom, .const 3)]) },
      { moveId := "PREPARE_MOVE", effect := EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofNat 2) } ]
  , afterAddedToRoom := EffectM.applyPowerAsc .self (mkGenPower "SLIPPERY_POWER" .buff .counter .none false) { threshold := 8, baseVal := 8, ascVal := 9 } },
  { id := "VINE_SHAMBLER"
  , initialStateId := "SWIPE_MOVE"
  , nodes := [
      { id := "GRASPING_VINES_MOVE", followUpId := "CHOMP_MOVE" },
      { id := "SWIPE_MOVE", followUpId := "GRASPING_VINES_MOVE" },
      { id := "CHOMP_MOVE", followUpId := "SWIPE_MOVE" } ]
  , moves := [
      { moveId := "GRASPING_VINES_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 9, baseVal := 8 } 1 DamageProps.monsterMove true
        EffectM.applyPowerAsc .allAllies (mkGenPower "TANGLED_POWER" .debuff .counter .none false) (AscensionVal.const 1)) },
      { moveId := "SWIPE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 2 DamageProps.monsterMove true) },
      { moveId := "CHOMP_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 18, baseVal := 16 } 1 DamageProps.monsterMove true) } ] },
  { id := "WRIGGLER"
  , initialStateId := "INIT_MOVE"
  , nodes := [
      { id := "INIT_MOVE", isConditionalBranch := true
        slotBranches :=
          [ ("wriggler1", "NASTY_BITE_MOVE")
          , ("wriggler2", "WRIGGLE_MOVE")
          , ("wriggler3", "NASTY_BITE_MOVE")
          , ("wriggler4", "WRIGGLE_MOVE") ]
        fallbackId := "NASTY_BITE_MOVE" },
      { id := "SPAWNED_MOVE", followUpId := "INIT_MOVE" },
      { id := "NASTY_BITE_MOVE", followUpId := "WRIGGLE_MOVE" },
      { id := "WRIGGLE_MOVE", followUpId := "NASTY_BITE_MOVE" } ]
  , moves := [
      { moveId := "SPAWNED_MOVE", effect := pure () },
      { moveId := "NASTY_BITE_MOVE", effect := EffectM.attackAsc .allAllies { threshold := 9, ascVal := 7, baseVal := 6 } 1 DamageProps.monsterMove true },
      { moveId := "WRIGGLE_MOVE", effect := (do
        EffectM.addGeneratedCardsToPlayers "INFECTION" [(.discard, .bottom, .const 1)]
        EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)) } ] }
]

end Sts2Model.Content
