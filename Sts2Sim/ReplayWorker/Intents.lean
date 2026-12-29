import Std.Data.HashMap.Basic
import Sts2Model.Combat.CardExec

/-! Recorder-facing move IDs and native intent order. -/
namespace Sts2Sim.ReplayWorker

open Sts2Model.Model Sts2Model.Combat

-- MoveState.Intents, in declared order (v0.115.0 Models.Monsters/*, Creature.StunInternal,
-- IllusionPower, MoveState()). Qualify IDs shared by monsters with different intents.
private def intentTypes : Std.HashMap String (List String) := Id.run do
  let groups : List (List String × List String) := [
    (["Attack", "Defend"], ["BOWLBUG_EGG.BITE_MOVE", "EBB_MOVE", "GUARDED_STRIKE_MOVE",
      "HARDENING_STRIKE_MOVE", "POWER_SHIELD_MOVE", "SLASH2_MOVE", "SLICE_MOVE", "SWING_1", "SWING_2",
      "THWACK"]),
    (["Attack"], ["ACID_GOOP", "BASH_MOVE", "BEAM_MOVE", "BEAT_MOVE", "BEES_MOVE", "BEETLE_CHARGE",
      "BIG_POUNCE", "BIG_SWING", "BOOMERANG_MOVE", "BOWLBUG_NECTAR.THRASH_MOVE",
      "BOWLBUG_SILK.THRASH_MOVE", "BUTT_MOVE", "CALCULATING_MOVE", "CEREMONIAL_BEAST.STOMP_MOVE",
      "CHARGE_MOVE", "CHEW", "CHOMP", "CHOMP_MOVE", "CLAMP_MOVE", "CLAW_MOVE", "CLUMP_SHOT", "CRASH_MOVE",
      "CRUSHER.THRASH_MOVE", "DARK_STRIKE_MOVE", "DE_GAS_MOVE", "DISEASE_BITE_MOVE", "DISEMBOWEL_MOVE",
      "DISINTEGRATE_MOVE", "DREAD", "ENLARGING_STRIKE_MOVE", "EXECUTION_MOVE", "EXPEL_MOVE", "EYE_LASERS",
      "EYE_LASERS_MOVE", "FAKE_MERCHANT_MONSTER.SWIPE_MOVE", "FIRE_MOVE", "FIRST_ACID_GOOP",
      "FLAIL_KNIGHT.RAM_MOVE", "FLAIL_MOVE", "FLAME_BEAM_MOVE", "FLYCONID.SMASH_MOVE", "FROM_BELOW_MOVE",
      "FURIOUS_PUMMELING_MOVE", "GIMME_MOVE", "GLOMP_MOVE", "HAT_TRICK_MOVE", "HAUNTED_SHIP.STOMP_MOVE",
      "HAUNTED_SHIP.SWIPE_MOVE", "HEADBUTT_MOVE", "HEAVY_CLEAVE_MOVE", "HOUNDS_MOVE",
      "HUNTER_KILLER.BITE_MOVE", "INKY_LANCE_MOVE", "INK_BLOT_MOVE", "JAB_MOVE", "JAB_MOVE_2", "JET_MOVE",
      "KILLSHOT_MOVE", "KNOWLEDGE_OVERWHELMING_MOVE", "LASH", "LASH_MOVE", "LATCH_MOVE",
      "LEAF_SLIME_S.TACKLE_MOVE", "LUNGING_BITE_MOVE", "MAELSTROM_MOVE", "MAGIC_BOMB",
      "MAGISTRATE_SCRUTINY", "MAGI_KNIGHT.RAM_MOVE", "MANDIBLES_MOVE", "MULTI_CLAW_MOVE",
      "MYSTERIOUS_KNIGHT.RAM_MOVE", "MYTE.BITE_MOVE", "NAB_MOVE", "NASTY_BITE_MOVE", "NIBBLE_MOVE",
      "OFF_WITH_YOUR_HEAD_MOVE",
      "ONE_TWO_MOVE", "OVICOPTER.SMASH_MOVE", "PECK_ASSAULT", "PECK_MOVE",
      "PHANTASMAL_GARDENER.BITE_MOVE", "PHASE3_LACERATE_MOVE", "PIERCING_GAZE_MOVE",
      "PIERCING_STABS_MOVE", "POKE", "POKEY_POUNCE_MOVE", "POUNCE_MOVE", "PRECISE_SMASH_MOVE",
      "PRECISE_SMASH_MOVE_2", "PUNCTURE_MOVE", "QUICK_SLASH_MOVE", "RIP_AND_TEAR_MOVE",
      "ROCKET_CLAW_MOVE", "SAVAGE_MOVE", "SCRATCH_MOVE", "SEA_KICK_MOVE", "SHIELD_SLAM_MOVE",
      "SHRINKER_BEETLE.STOMP_MOVE", "SKITTER_MOVE", "SLAM_MOVE", "SLAP_MOVE", "SLASHES_MOVE",
      "SLASH_MOVE", "SMOTHER_MOVE", "SNEAKY_GREMLIN.TACKLE_MOVE", "SOUL_BURN_MOVE", "SOUL_FLAME",
      "SOUL_SLASH", "SPEAR_MOVE", "SPEW_COINS_MOVE", "SPIKE_EXPLOSION_MOVE", "SPIKE_SPIT_MOVE",
      "SPINNING_KICK_MOVE", "STRIKE_DOWN_EVIL", "STRONG_PUNCH_MOVE", "STRONG_TACKLE_MOVE",
      "SUPER_GAS_BLAST_MOVE", "SWOOP_MOVE", "TACKLE_2_MOVE", "TACKLE_3_MOVE", "TACKLE_4_MOVE",
      "TEST_SUBJECT.BITE_MOVE", "THE_ADVERSARY_MK_ONE.SMASH_MOVE", "THE_INSATIABLE.THRASH_MOVE",
      "THRASH2_MOVE", "THRASH_MOVE_2", "THUNDER_STRIKE", "TONGUE_LASH_MOVE", "TUNNELER.BITE_MOVE",
      "TWIG_SLIME_S.TACKLE_MOVE", "UNLOAD_MOVE", "UNLOAD_MOVE_2", "VINE_SHAMBLER.SWIPE_MOVE",
      "WHIP_SLAP_MOVE", "WHIRLWIND_MOVE", "WHIRL_MOVE", "WRITHE_MOVE", "ZAP", "ZOOM_MOVE", "ZOOM_MOVE_2"]),
    (["StatusCard", "Buff"], ["BURNING_GROWL_MOVE", "INCREASING_INTENSITY_MOVE"]),
    (["Hidden"], ["NOTHING", "STUB"]),
    (["Defend", "Buff"], ["BOOT_UP_MOVE", "CURL_AND_GROW_MOVE", "WINDUP_MOVE"]),
    (["Attack", "Debuff"], ["BUG_STING_MOVE", "CONSTRICT_MOVE", "DOUBLE_SMASH_MOVE", "FAST_PUNCH_MOVE",
      "FOSSIL_STALKER.TACKLE_MOVE", "FRAIL_SPORES_MOVE", "HAMMER_UPPERCUT_MOVE", "OIL_SPRAY_MOVE",
      "ORB_OF_FRAILTY_MOVE", "ORB_OF_WEAKNESS_MOVE", "SCREAM_MOVE", "SHOCKING_SLAP", "SKULL_BASH_MOVE",
      "STAB_MOVE", "TENDERIZER_MOVE", "THROW_RELIC_MOVE", "TONGUE_LASH", "VERDICT", "WEB_CANNON_MOVE"]),
    ([], ["DEAD_MOVE", "NOTHING_MOVE", "UNSET_MOVE"]),
    (["Buff"], ["ADAPT_MOVE", "BRUTE_RUBY_RAIDER.ROAR_MOVE", "BUFF_MOVE", "CHARGE_UP_MOVE",
      "ENLARGE_MOVE", "ENRAGE_MOVE", "FADE_MOVE", "FLUTTER_MOVE", "FORBIDDEN_INCANTATION_MOVE",
      "FOR_THE_QUEEN", "HISS_MOVE", "INCANTATION_MOVE", "INHALE", "JUDICIAL_FLIGHT", "MORE_TEETH",
      "NUTRITIONAL_PASTE_MOVE", "PHEROMONE_SPIT_MOVE", "POWER_DANCE_MOVE", "PREPARE_MOVE",
      "PRESSURIZE_MOVE", "PROTRUDING_SPIKES_MOVE", "RITUAL_MOVE", "SAIL_MOVE", "SALIVATE_MOVE",
      "SPIKEN_MOVE", "STAMP_MOVE", "TURRET_OPERATOR.RELOAD_MOVE", "WAKE_MOVE", "WAR_CHANT"]),
    (["Stun"], ["ABOUT_TO_BLOW_MOVE", "DIZZY_MOVE", "SPAWNED_MOVE", "STUNNED", "STUN_MOVE"]),
    (["Debuff"], ["BEAST_CRY_MOVE", "CONSTRICT", "CORPSE_SLUG.GOOP_MOVE", "CURSE_OF_KNOWLEDGE_MOVE",
      "DAMPEN_MOVE", "HEX", "MAWLER.ROAR_MOVE", "TENDERIZING_GOOP_MOVE", "TERROR_MOVE", "TOXIC_SPIT_MOVE",
      "TRACK_MOVE", "TWO_TAILED_RAT.SCREECH_MOVE", "VULNERABLE_SPORES_MOVE", "YOU_ARE_MINE_MOVE"]),
    (["Sleep"], ["RECHARGE_MOVE", "SLEEP_MOVE", "SLEEP_MOVE_2", "SNORE_MOVE"]),
    (["Attack", "Buff"], ["BARRAGE_MOVE", "BULK_MOVE", "CRUSH_MOVE", "ENERGY_ORB_MOVE",
      "FOGMOG.SWIPE_MOVE", "GALVANIC_BURST", "HEHE_MOVE", "INERTIA_MOVE", "LIVING_SHIELD.SMASH_MOVE",
      "PLOW_MOVE", "PRESSURE_GUN_MOVE", "PRESSURE_UP_MOVE", "RAGE_MOVE", "REPEATER_BLAST_MOVE",
      "REPEATER_BLAST_MOVE_2", "ROLL_OUT_MOVE", "SUCK_MOVE", "SWIPE_RANDOM_MOVE",
      "TERROR_EEL.THRASH_MOVE", "WATERFALL_GIANT.RAM_MOVE"]),
    (["StatusCard"], ["BECKON_MOVE", "CHOMPER.SCREECH_MOVE", "DISTRACT_MOVE", "INFECT_MOVE",
      "LEAF_SLIME_S.GOOP_MOVE", "NOISE_MOVE", "STICKY_SHOT", "STICKY_SHOT_MOVE", "TOXIC_MOVE",
      "VOMIT_ICHOR_MOVE"]),
    (["Defend"], ["CROSSBOW_RUBY_RAIDER.RELOAD_MOVE", "GUARD_MOVE", "PREP_MOVE", "READY_MOVE"]),
    (["Heal"], ["REATTACH_MOVE", "REVIVE_MOVE"]),
    (["Summon"], ["CALL_FOR_BACKUP_MOVE", "FABRICATE_MOVE", "HATCH_MOVE", "ILLUSION_MOVE",
      "LAY_EGGS_MOVE"]),
    (["Attack", "Summon"], ["BLOAT_MOVE", "FABRICATING_STRIKE_MOVE"]),
    (["Escape"], ["ESCAPE_MOVE", "FLEE_MOVE"]),
    (["DeathBlow"], ["EXPLODE_MOVE"]),
    (["Debuff", "StatusCard"], ["HAUNT_MOVE"]),
    (["Attack", "Debuff", "Buff"], ["PULSATE_MOVE", "WATERFALL_GIANT.STOMP_MOVE"]),
    (["Attack", "Heal", "Buff"], ["PONDER_MOVE"]),
    (["Debuff", "Buff"], ["DEBILITATING_SMOG", "LEECHING_HUG_MOVE", "SOUL_SIPHON_MOVE"]),
    (["Attack", "CardDebuff"], ["ADVANCED_GAS_MOVE", "GRASPING_VINES_MOVE", "THIEVERY_MOVE"]),
    (["Attack", "StatusCard"], ["DISMEMBER_MOVE", "FLAMETHROWER_MOVE", "GAZE_MOVE"]),
    (["CardDebuff"], ["PUPPET_STRINGS_MOVE"]),
    (["CardDebuff", "Debuff"], ["DREAD_INITIAL_MOVE"]),
    (["Buff", "Defend"], ["BUBBLE_BURP_MOVE", "BURN_BRIGHT_FOR_ME_MOVE", "BURROW_MOVE"]),
    (["DebuffStrong"], ["SHRINKER_MOVE"]),
    (["Attack", "DebuffStrong"], ["DRAIN_LIFE_MOVE"]),
    (["Heal", "Buff"], ["RESPAWN_MOVE", "SIPHON_MOVE"]),
    (["Debuff", "Defend", "Buff"], ["MIASMA"]),
    (["Buff", "StatusCard"], ["LIQUIFY_GROUND_MOVE", "WRIGGLE_MOVE"])]
  let mut result := {}
  for (types, ids) in groups do
    for id in ids do result := result.insert id types
  return result

def publishedMove (env : EffectEnv) (c : Creature) : Except String (String × Bool × List String) := do
  -- MonsterModel.PerformMove (439–471) leaves NextMove published until the next roll.
  -- The driver consumes its queue immediately, retaining that move in currentMoveId.
  let (move, attack) ← match c.monster with
    | none => pure ("UNSET_MOVE", false)
    | some m => do
      if !m.nextMoveId.isEmpty then pure (m.nextMoveId, m.intendsToAttack)
      -- CombatManager.cs:1191–1197: enemy-side summons have an initial AI
      -- state (possibly a branch), but no NextMove until the player-side roll.
      else if m.spawnedThisTurn || m.currentMoveId.isEmpty then pure ("UNSET_MOVE", false)
      else if m.currentMoveId == "STUNNED" || m.currentMoveId == "REVIVE_MOVE" then pure (m.currentMoveId, false)
      else
        let some bp := env.monsterBlueprint m.modelId | throw s!"unknown monster {m.modelId.entry}"
        let some action := bp.moveEffects m.currentMoveId | throw s!"unknown performed move {m.currentMoveId}"
        pure (m.currentMoveId, action.isAttackIntent)
  let some types := intentTypes[move]?.orElse (fun _ => intentTypes[c.modelId.entry ++ "." ++ move]?)
    | throw s!"unmapped intents {c.modelId.entry}/{move}"
  return (move, attack, types)

end Sts2Sim.ReplayWorker
