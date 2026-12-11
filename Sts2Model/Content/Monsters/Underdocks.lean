/- Underdocks Wave 3A-1. Move IDs and action order follow the corresponding native MonsterModel. -/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Combat

private def attackMove (id : String) (base asc : Nat) (hits : Nat := 1)
    (afterAttack : EffectM Unit := pure ()) : MonsterMove :=
  { moveId := id, isAttackIntent := true, effect := do
      EffectM.attackAsc .allAllies { threshold := 9, baseVal := base, ascVal := asc } hits
      afterAttack }

/-- Monster move callbacks receive player creatures, while attacks hit all opponents. -/
private def applyToPlayers (power : PowerInstance) (amount : Nat) : EffectM Unit := do
  for creature in (← EffectM.getCombat).allCreatures do
    if creature.isPlayer then
      EffectM.applyPower (.creature creature.id) power (Dec.ofNat amount)

private def gasBombEntry : EffectM Unit :=
  EffectM.applyPower .self (mkMinionPower 0) (Dec.ofNat 1)

private def gasBombSpawn : SpawnMonsterSpec :=
  { modelId := ModelId.mkMonster "GAS_BOMB"
  , minHpBase := 7, maxHpBase := 7, minHpAsc := 8, maxHpAsc := 8
  , initialMoveId := "EXPLODE_MOVE" }

private def gasBombKill : EffectM Unit := do
  let ctx ← EffectM.getCtx
  let cs ← EffectM.getCombat
  if (cs.findCreature ctx.actorCid).any Creature.isAlive then
    EffectM.setCombat (Sts2Model.Command.kill cs (ctx.behaviorReg cs) ctx.actorCid).1

private def ratId : ModelId := ModelId.mkMonster "TWO_TAILED_RAT"

private def ratSlots : List String := ["first", "second", "third", "fourth", "fifth"]

private def callForBackupId : String := "CALL_FOR_BACKUP_MOVE"

private def ratCanSummon : List MonsterBranchCond :=
  [.movesPerformedGe 2, .escalationLt 3, .freeEnemySlot ratSlots, .noTeammateNextMove callForBackupId]

private def ratRegularBranch (id : String) (cooldown : Nat := 0) : DynamicMonsterBranch :=
  { target := { stateId := id, repeatType := .cannotRepeat, cooldown }
  , conditions := ratCanSummon, weight := (1, 12), otherwiseWeight := (1, 1) }

private def ratCountRegularMove : EffectM Unit := do
  let ctx ← EffectM.getCtx
  EffectM.modifyCombat fun cs => cs.updateCreature ctx.actorCid fun creature =>
    { creature with monster := creature.monster.map fun m =>
      { m with movesPerformed := m.movesPerformed + 1 } }

private def ratCallForBackup : EffectM Unit := do
  let cs ← EffectM.getCombat
  if !cs.isInProgress || cs.isEnding then return ()
  EffectM.spawnMonstersInLastFreeSlots ratSlots 1
    { modelId := ratId, minHpBase := 17, maxHpBase := 21, minHpAsc := 18, maxHpAsc := 22
    , initialMoveId := "RAND" }
  EffectM.modifyCombat fun state =>
    let rats := state.enemies.filter fun c => c.isAlive && c.modelId == ratId
    let count := rats.foldl (fun highest c => max highest (c.monster.elim 0 (·.escalation))) 0 + 1
    { state with enemies := state.enemies.map fun c =>
        if c.isAlive && c.modelId == ratId then
          { c with monster := c.monster.map fun m => { m with escalation := count } }
        else c }

private def uniformBranch (id : String) (repeatType : MoveRepeatType) : DynamicMonsterBranch :=
  { target := { stateId := id, repeatType }, conditions := [], weight := (1, 1) }

def underdocksMonsterDefs : List MonsterDef :=
  [ { id := "CORPSE_SLUG"
    , initialStateId := "WHIP_SLAP_MOVE", preRollMoves := true
    , nodes :=
        [{ id := "WHIP_SLAP_MOVE", followUpId := "GLOMP_MOVE" },
         { id := "GLOMP_MOVE", followUpId := "GOOP_MOVE" },
         { id := "GOOP_MOVE", followUpId := "WHIP_SLAP_MOVE" }]
    , moves :=
        [attackMove "WHIP_SLAP_MOVE" 3 3 2, attackMove "GLOMP_MOVE" 8 9,
         { moveId := "GOOP_MOVE", effect := applyToPlayers (mkFrailPower 2) 2 }]
    , afterAddedToRoom := EffectM.applyPowerAsc .self
        (mkGenPower "RAVENOUS_POWER" .buff .counter .none false)
        { threshold := 9, baseVal := 4, ascVal := 5 } }
  , { id := "FOSSIL_STALKER"
    , initialStateId := "LATCH_MOVE"
    , nodes :=
        [{ id := "LATCH_MOVE", followUpId := "RAND" },
         { id := "TACKLE_MOVE", followUpId := "RAND" },
         { id := "LASH_MOVE", followUpId := "RAND" },
         { id := "RAND", dynamicBranches :=
            [uniformBranch "LATCH_MOVE" (.canRepeatXTimes 2), uniformBranch "TACKLE_MOVE" (.canRepeatXTimes 2),
             uniformBranch "LASH_MOVE" (.canRepeatXTimes 2)] }]
    , moves :=
        [attackMove "LATCH_MOVE" 12 14,
         attackMove "TACKLE_MOVE" 9 11 (afterAttack := applyToPlayers (mkFrailPower 1) 1),
         attackMove "LASH_MOVE" 3 4 2]
    , afterAddedToRoom := EffectM.applyPower .self
        (mkGenPower "SUCK_POWER" .buff .counter .none false) (Dec.ofNat 3) }
  , { id := "GAS_BOMB"
    , initialStateId := "EXPLODE_MOVE"
    , nodes := [{ id := "EXPLODE_MOVE", followUpId := "EXPLODE_MOVE" }]
    , moves := [attackMove "EXPLODE_MOVE" 8 9 (afterAttack := gasBombKill)]
    , afterAddedToRoom := gasBombEntry }
  , { id := "HAUNTED_SHIP"
    , initialStateId := "HAUNT_MOVE"
    , nodes :=
        [{ id := "HAUNT_MOVE", followUpId := "SWIPE_MOVE" },
         { id := "SWIPE_MOVE", followUpId := "STOMP_MOVE" },
         { id := "STOMP_MOVE", followUpId := "SWIPE_MOVE" }]
    , moves :=
        [{ moveId := "HAUNT_MOVE", effect := do
            applyToPlayers (mkWeakPower 3) 3
            EffectM.addGeneratedCardsToPlayers "DAZED" [(.discard, .bottom, .const 5)] },
         attackMove "SWIPE_MOVE" 13 14, attackMove "STOMP_MOVE" 4 5 3] }
  , { id := "LIVING_FOG"
    , initialStateId := "ADVANCED_GAS_MOVE"
    , nodes :=
        [{ id := "ADVANCED_GAS_MOVE", followUpId := "BLOAT_MOVE" },
         { id := "BLOAT_MOVE", followUpId := "SUPER_GAS_BLAST_MOVE" },
         { id := "SUPER_GAS_BLAST_MOVE", followUpId := "BLOAT_MOVE" }]
    , moves :=
        [attackMove "ADVANCED_GAS_MOVE" 8 9 (afterAttack :=
          applyToPlayers (mkGenPower "SMOGGY_POWER" .debuff .single .none false) 1),
         { moveId := "BLOAT_MOVE", isAttackIntent := true, effect := do
             EffectM.spawnMonstersInLastFreeSlots ["bomb1", "bomb2", "bomb3", "bomb4", "bomb5", "livingFog"]
               1 gasBombSpawn gasBombEntry (fromEnd := false)
             EffectM.attackAsc .allAllies { threshold := 9, baseVal := 5, ascVal := 6 } },
         attackMove "SUPER_GAS_BLAST_MOVE" 8 9] }
  , { id := "PUNCH_CONSTRUCT"
    , initialStateId := "READY_MOVE"
    , nodes :=
        [{ id := "READY_MOVE", followUpId := "FAST_PUNCH_MOVE" },
         { id := "FAST_PUNCH_MOVE", followUpId := "STRONG_PUNCH_MOVE" },
         { id := "STRONG_PUNCH_MOVE", followUpId := "READY_MOVE" }]
    , moves :=
        [{ moveId := "READY_MOVE", effect := EffectM.gainBlock .self (Dec.ofNat 10) BlockProps.monsterMove },
         attackMove "FAST_PUNCH_MOVE" 5 6 2 (applyToPlayers (mkFrailPower 1) 1),
         attackMove "STRONG_PUNCH_MOVE" 14 16]
    , afterAddedToRoom := EffectM.applyPower .self (mkArtifactPower 1) (Dec.ofNat 1) }
  , { id := "SEWER_CLAM"
    , initialStateId := "JET_MOVE"
    , nodes :=
        [{ id := "JET_MOVE", followUpId := "PRESSURIZE_MOVE" },
         { id := "PRESSURIZE_MOVE", followUpId := "JET_MOVE" }]
    , moves :=
        [attackMove "JET_MOVE" 10 11,
         { moveId := "PRESSURIZE_MOVE", effect := EffectM.applyPower .self (mkStrengthPower 4) (Dec.ofNat 4) }]
    , afterAddedToRoom := EffectM.applyPowerAsc .self (mkPlatingPower 8)
        { threshold := 8, baseVal := 8, ascVal := 9 } }
  , { id := "SLUDGE_SPINNER"
    , initialStateId := "OIL_SPRAY_MOVE"
    , nodes :=
        [{ id := "OIL_SPRAY_MOVE", followUpId := "RAND" },
         { id := "SLAM_MOVE", followUpId := "RAND" },
         { id := "RAGE_MOVE", followUpId := "RAND" },
         { id := "RAND", dynamicBranches :=
            [uniformBranch "OIL_SPRAY_MOVE" .cannotRepeat, uniformBranch "SLAM_MOVE" .cannotRepeat,
             uniformBranch "RAGE_MOVE" .cannotRepeat] }]
    , moves :=
        [attackMove "OIL_SPRAY_MOVE" 8 9 (afterAttack := applyToPlayers (mkWeakPower 1) 1),
         attackMove "SLAM_MOVE" 11 12,
         attackMove "RAGE_MOVE" 6 7 (afterAttack := EffectM.applyPower .self (mkStrengthPower 3) (Dec.ofNat 3))] }
  , { id := "TOADPOLE"
    , initialStateId := "WHIRL_MOVE"
    , nodes :=
        [{ id := "WHIRL_MOVE", followUpId := "SPIKEN_MOVE" },
         { id := "SPIKEN_MOVE", followUpId := "SPIKE_SPIT_MOVE" },
         { id := "SPIKE_SPIT_MOVE", followUpId := "WHIRL_MOVE" }]
    , moves :=
        [attackMove "WHIRL_MOVE" 7 8,
         { moveId := "SPIKEN_MOVE", effect := EffectM.applyPower .self (mkThornsPower 2) (Dec.ofInt 2) },
         { moveId := "SPIKE_SPIT_MOVE", isAttackIntent := true, effect := do
             EffectM.applyPower .self (mkThornsPower 2) (Dec.ofInt (-2))
             EffectM.attackAsc .allAllies { threshold := 9, baseVal := 3, ascVal := 4 } 3 }] }
  , { id := "TWO_TAILED_RAT"
    , initialStateId := "RAND"
    , nodes :=
        [{ id := "SCRATCH_MOVE", followUpId := "RAND" },
         { id := "DISEASE_BITE_MOVE", followUpId := "RAND" },
         { id := "SCREECH_MOVE", followUpId := "RAND" },
         { id := callForBackupId, followUpId := "RAND" },
         { id := "RAND", dynamicBranches :=
            [ratRegularBranch "SCRATCH_MOVE", ratRegularBranch "DISEASE_BITE_MOVE",
             ratRegularBranch "SCREECH_MOVE" 3,
             { target := { stateId := callForBackupId, repeatType := .useOnlyOnce }
             , conditions := ratCanSummon, weight := (3, 4) }] }]
    , moves :=
        [{ moveId := "SCRATCH_MOVE", isAttackIntent := true, effect := do
            ratCountRegularMove
            EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } },
         { moveId := "DISEASE_BITE_MOVE", isAttackIntent := true, effect := do
            ratCountRegularMove
            EffectM.attackAsc .allAllies { threshold := 9, baseVal := 6, ascVal := 7 } },
         { moveId := "SCREECH_MOVE", effect := do
            ratCountRegularMove
            applyToPlayers (mkFrailPower 1) 1 },
         { moveId := callForBackupId, effect := ratCallForBackup }] } ]

end Sts2Model.Content
