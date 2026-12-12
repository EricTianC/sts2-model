/-
  Unified Act3 monster definitions (15 monsters).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

open Sts2Model.Hook

private def strike (id : String) (base asc : Nat) (hits : Nat := 1)
    (afterAttack : EffectM Unit := pure ()) : MonsterMove :=
  { moveId := id, isAttackIntent := true, effect := do
      EffectM.attackAsc .allAllies { threshold := 9, baseVal := base, ascVal := asc } hits
      afterAttack }

private def applyToPlayers (power : PowerInstance) (amount : Int) : EffectM Unit := do
  for c in (← EffectM.getCombat).allies do
    if c.isPlayer then EffectM.applyPower (.creature c.id) power (Dec.ofInt amount)

/-- Several native calls explicitly pass null as the applier. -/
private def applyUnattributed (id : CreatureId) (power : PowerInstance) (amount : Nat) : EffectM Unit := do
  let ctx ← EffectM.getCtx
  let cs ← EffectM.getCombat
  let (next, applied) := Sts2Model.Command.applyPower cs (ctx.behaviorReg cs) power id (Dec.ofNat amount) none
  EffectM.setCombat next
  if applied.isSome then
    EffectM.emitHistory [.powerReceived cs.roundNumber cs.currentSide power.modelId id none amount]

private def possess (entry : String) : EffectM Unit := do
  applyUnattributed (← EffectM.getCtx).actorCid (mkGenPower entry .buff .single .none false) 1

private def uniform (id : String) (repeatType : MoveRepeatType) : DynamicMonsterBranch :=
  { target := { stateId := id, repeatType }, conditions := [], weight := (1, 1) }

private def highVoltage : EffectM Unit :=
  EffectM.applyPower .self (mkGenPower "HIGH_VOLTAGE_POWER" .buff .counter .none false) (Dec.ofNat 2)

/-- Non-boss Act 3 HP and Rampart multiplier. -/
private def gloryScale : Dec := Dec.ofScaled 12 1

private def bot (entry move : String) (lo hi : Nat) : SpawnMonsterSpec :=
  { modelId := ModelId.mkMonster entry, initialMoveId := move
  , minHpBase := lo, maxHpBase := hi, minHpAsc := lo + 1, maxHpAsc := hi + 1 }

private def defenseSpawns := [bot "GUARDBOT" "GUARD_MOVE" 16 20, bot "NOISEBOT" "NOISE_MOVE" 18 23]
private def aggroSpawns := [bot "ZAPBOT" "ZAP" 18 23, bot "STABBOT" "STAB_MOVE" 18 23]

/-- Fabricator.cs:110–118. The exclusion belongs to the summoner and survives bot death.
    GetNextSlot scans the encounter's ordered slots from the front. -/
private def spawnBot (pool : List SpawnMonsterSpec) : EffectM Unit := do
  let ctx ← EffectM.getCtx
  let cs ← EffectM.getCombat
  let some owner := (cs.findCreature ctx.actorCid).bind (·.monster)
    | EffectM.fail "missing Fabricator"
  let some rng := cs.monsterAiRng | EffectM.fail "missing MonsterAi stream"
  if let some previous := owner.lastSpawned then
    unless (defenseSpawns ++ aggroSpawns).any (·.modelId.entry == previous) do
      EffectM.fail s!"unknown Fabricator spawn {previous}"
  let options := pool.filter fun spec => some spec.modelId.entry != owner.lastSpawned
  let (some spec, next) := rng.nextItem options | EffectM.fail "empty Fabricator spawn pool"
  let slots := ["bot1", "bot2", "fabricator", "bot3", "bot4"]
  EffectM.setCombat <| ({ cs with monsterAiRng := some next } : CombatState).updateCreature ctx.actorCid fun c =>
    { c with monster := c.monster.map fun m => { m with lastSpawned := some spec.modelId.entry } }
  EffectM.spawnMonstersInLastFreeSlots slots 1 spec (do
    if spec.modelId == ModelId.mkMonster "ZAPBOT" then highVoltage
    EffectM.withCtx (fun child => { child with powerApplier := some ctx.actorCid })
      (EffectM.applyPower .self (mkMinionPower 0) Dec.one)) false (some gloryScale)

def act3MonsterDefs : List MonsterDef := [
  { id := "AEONGLASS"
  , initialStateId := "EBB_MOVE"
  , nodes := [
      { id := "EBB_MOVE", followUpId := "EYE_LASERS_MOVE" },
      { id := "EYE_LASERS_MOVE", followUpId := "INCREASING_INTENSITY_MOVE" },
      { id := "INCREASING_INTENSITY_MOVE", followUpId := "EBB_MOVE" } ]
  , moves := [
      { moveId := "EBB_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, baseVal := 22, ascVal := 26 } 1 DamageProps.monsterMove true
        EffectM.gainBlock .self (Dec.ofNat 33) BlockProps.monsterMove) },
      { moveId := "EYE_LASERS_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 11, ascVal := 12 } 2 DamageProps.monsterMove true) },
      { moveId := "INCREASING_INTENSITY_MOVE", requiresShuffleRng := true, effect := (do
        EffectM.escalateCardDamage (ModelId.mkCard "WITHER") (Dec.ofNat 3)
        EffectM.addGeneratedCardsToPlayers "WITHER" [(.discard, .random, { threshold := 9, baseVal := 1, ascVal := 2 })]
        let base ← EffectM.evalAscensionVal { threshold := 9, baseVal := 3, ascVal := 4 }
        let esc ← EffectM.getActorEscalation
        EffectM.applyPower .self (mkStrengthPower 0) (base.add (Dec.ofNat (esc - 1)))) } ]
  , afterAddedToRoom := (do
        EffectM.applyLinkedPowerToOpponents { (mkGenPower "WITHERING_PRESENCE_POWER" .buff .counter .instanced false) with internalData := InternalData.empty.setOptNat InternalKey.playsUntilTrigger (some 6) } (Dec.ofNat 6) true
        EffectM.applyPower .self (mkGenPower "ARTIFACT_POWER" .buff .counter .none false) (Dec.ofNat 3)) },
  { id := "DEVOTED_SCULPTOR"
  , initialStateId := "FORBIDDEN_INCANTATION_MOVE"
  , nodes := [
      { id := "FORBIDDEN_INCANTATION_MOVE", followUpId := "SAVAGE_MOVE" },
      { id := "SAVAGE_MOVE", followUpId := "SAVAGE_MOVE" } ]
  , moves := [
      { moveId := "FORBIDDEN_INCANTATION_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "RITUAL_POWER" .buff .counter .none false) (AscensionVal.const 9)) },
      { moveId := "SAVAGE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 15, baseVal := 12 } 1 DamageProps.monsterMove true) } ] },
  { id := "FABRICATOR"
  , initialStateId := "fabricateBranch"
  , nodes := [
      { id := "fabricateBranch", isConditionalBranch := true
        condBranches := [(.livingTeammatesLe 3, "RAND")], fallbackId := "DISINTEGRATE_MOVE" },
      { id := "RAND", dynamicBranches := [uniform "FABRICATE_MOVE" .canRepeatForever,
                                         uniform "FABRICATING_STRIKE_MOVE" .canRepeatForever] },
      { id := "FABRICATE_MOVE", followUpId := "fabricateBranch" },
      { id := "FABRICATING_STRIKE_MOVE", followUpId := "fabricateBranch" },
      { id := "DISINTEGRATE_MOVE", followUpId := "fabricateBranch" } ]
  , moves := [
      { moveId := "FABRICATE_MOVE", effect := do
          spawnBot defenseSpawns
          spawnBot aggroSpawns },
      strike "FABRICATING_STRIKE_MOVE" 18 21 1 (spawnBot aggroSpawns),
      strike "DISINTEGRATE_MOVE" 11 13 ] },
  { id := "FROG_KNIGHT"
  , initialStateId := "TONGUE_LASH", preRollMoves := true
  , nodes := [
      { id := "TONGUE_LASH", followUpId := "STRIKE_DOWN_EVIL" },
      { id := "STRIKE_DOWN_EVIL", followUpId := "FOR_THE_QUEEN" },
      { id := "FOR_THE_QUEEN", followUpId := "CHECK_CHARGE" },
      { id := "CHECK_CHARGE", isConditionalBranch := true
        condBranches := [(.escalationLt 1, "CHECK_HEALTH")], fallbackId := "TONGUE_LASH" },
      { id := "CHECK_HEALTH", isConditionalBranch := true
        condBranches := [(.hpBelowHalf, "BEETLE_CHARGE")], fallbackId := "TONGUE_LASH" },
      { id := "BEETLE_CHARGE", followUpId := "TONGUE_LASH" } ]
  , moves := [
      strike "TONGUE_LASH" 13 14 1 (applyToPlayers (mkFrailPower 2) 2),
      strike "STRIKE_DOWN_EVIL" 21 23,
      { moveId := "FOR_THE_QUEEN", effect := EffectM.applyPower .self (mkStrengthPower 5) (Dec.ofNat 5) },
      { moveId := "BEETLE_CHARGE", isAttackIntent := true, effect := do
          EffectM.incrementActorEscalation
          EffectM.attackAsc .allAllies { threshold := 9, baseVal := 35, ascVal := 40 } } ]
  , afterAddedToRoom := EffectM.applyPowerAsc .self (mkPlatingPower 15) { threshold := 8, baseVal := 15, ascVal := 19 } },
  { id := "GUARDBOT"
  , initialStateId := "GUARD_MOVE"
  , nodes := [{ id := "GUARD_MOVE", followUpId := "GUARD_MOVE" }]
  , moves := [{ moveId := "GUARD_MOVE", effect := do
      for enemy in (← EffectM.getCombat).enemies do
        if enemy.modelId == ModelId.mkMonster "FABRICATOR" then
          EffectM.gainBlock (.creature enemy.id) (Dec.ofNat 15) BlockProps.nonCardUnpowered }] },
  { id := "LIVING_SHIELD"
  , initialStateId := "SHIELD_SLAM_MOVE", preRollMoves := true
  , nodes := [
      { id := "SHIELD_SLAM_MOVE", followUpId := "SHIELD_SLAM_BRANCH" },
      { id := "SHIELD_SLAM_BRANCH", isConditionalBranch := true
        condBranches := [(.livingTeammatesLe 1, "SMASH_MOVE")], fallbackId := "SHIELD_SLAM_MOVE" },
      { id := "SMASH_MOVE", followUpId := "SMASH_MOVE" } ]
  , moves := [strike "SHIELD_SLAM_MOVE" 6 6,
              strike "SMASH_MOVE" 16 18 1 (EffectM.applyPower .self (mkStrengthPower 3) (Dec.ofNat 3))]
  , afterAddedToRoom := do
      let n := (← EffectM.getCombat).players.length
      let amount := if n > 1 then (Dec.ofNat (25 * n)).mul gloryScale else Dec.ofNat 25
      EffectM.applyPower .self (mkGenPower "RAMPART_POWER" .buff .counter .none false) amount },
  { id := "MECHA_KNIGHT"
  , initialStateId := "CHARGE_MOVE"
  , nodes := [
      { id := "CHARGE_MOVE", followUpId := "FLAMETHROWER_MOVE" },
      { id := "FLAMETHROWER_MOVE", followUpId := "WINDUP_MOVE" },
      { id := "WINDUP_MOVE", followUpId := "HEAVY_CLEAVE_MOVE" },
      { id := "HEAVY_CLEAVE_MOVE", followUpId := "FLAMETHROWER_MOVE" } ]
  , moves := [
      strike "CHARGE_MOVE" 25 30,
      strike "FLAMETHROWER_MOVE" 8 12 1 (EffectM.addGeneratedCardsToPlayers "BURN" [(.hand, .bottom, .const 4)]),
      { moveId := "WINDUP_MOVE", effect := do
          EffectM.gainBlock .self (Dec.ofNat 15) BlockProps.monsterMove
          EffectM.applyPower .self (mkStrengthPower 5) (Dec.ofNat 5) },
      strike "HEAVY_CLEAVE_MOVE" 35 40 ]
  , afterAddedToRoom := EffectM.applyPower .self (mkArtifactPower 3) (Dec.ofNat 3) },
  { id := "NOISEBOT"
  , initialStateId := "NOISE_MOVE"
  , nodes := [{ id := "NOISE_MOVE", followUpId := "NOISE_MOVE" }]
  , moves := [{ moveId := "NOISE_MOVE", requiresShuffleRng := true
                effect := EffectM.addGeneratedCardsToPlayers "DAZED"
                  [(.discard, .bottom, .const 1), (.draw, .random, .const 1)] false }] },
  { id := "SLIMED_BERSERKER"
  , initialStateId := "VOMIT_ICHOR_MOVE"
  , nodes := [
      { id := "VOMIT_ICHOR_MOVE", followUpId := "FURIOUS_PUMMELING_MOVE" },
      { id := "FURIOUS_PUMMELING_MOVE", followUpId := "LEECHING_HUG_MOVE" },
      { id := "LEECHING_HUG_MOVE", followUpId := "SMOTHER_MOVE" },
      { id := "SMOTHER_MOVE", followUpId := "VOMIT_ICHOR_MOVE" } ]
  , moves := [
      { moveId := "VOMIT_ICHOR_MOVE", effect := EffectM.addGeneratedCardsToPlayers "SLIMED" [(.discard, .bottom, .const 10)] },
      strike "FURIOUS_PUMMELING_MOVE" 4 5 4,
      { moveId := "LEECHING_HUG_MOVE", effect := do
          for c in (← EffectM.getCombat).allies do
            if c.isPlayer then applyUnattributed c.id (mkWeakPower 3) 3
          EffectM.applyPower .self (mkStrengthPower 3) (Dec.ofNat 3) },
      strike "SMOTHER_MOVE" 30 33 ] },
  { id := "SOUL_NEXUS"
  , initialStateId := "SOUL_BURN_MOVE"
  , nodes := [
      { id := "SOUL_BURN_MOVE", followUpId := "RAND" },
      { id := "MAELSTROM_MOVE", followUpId := "RAND" },
      { id := "DRAIN_LIFE_MOVE", followUpId := "RAND" },
      { id := "RAND", dynamicBranches := [uniform "SOUL_BURN_MOVE" .cannotRepeat,
          uniform "MAELSTROM_MOVE" .cannotRepeat, uniform "DRAIN_LIFE_MOVE" .cannotRepeat] } ]
  , moves := [strike "SOUL_BURN_MOVE" 29 31, strike "MAELSTROM_MOVE" 6 7 4,
      strike "DRAIN_LIFE_MOVE" 18 19 1 (do
        applyToPlayers (mkVulnerablePower 2) 2
        applyToPlayers (mkWeakPower 2) 2)] },
  { id := "STABBOT"
  , initialStateId := "STAB_MOVE"
  , nodes := [{ id := "STAB_MOVE", followUpId := "STAB_MOVE" }]
  , moves := [strike "STAB_MOVE" 11 12 1 (applyToPlayers (mkFrailPower 1) 1)] },
  { id := "THE_FORGOTTEN"
  , initialStateId := "MIASMA"
  , nodes := [{ id := "MIASMA", followUpId := "DREAD" }, { id := "DREAD", followUpId := "MIASMA" }]
  , moves := [
      { moveId := "MIASMA", effect := do
          applyToPlayers (mkDexterityPower (-2)) (-2)
          EffectM.gainBlock .self (Dec.ofNat 8) BlockProps.monsterMove
          EffectM.applyPower .self (mkDexterityPower 2) (Dec.ofNat 2) },
      { moveId := "DREAD", isAttackIntent := true, effect := do
          let base ← EffectM.evalAscensionVal { threshold := 9, baseVal := 13, ascVal := 15 }
          let dex ← EffectM.getActorPowerAmount (ModelId.mkPower "DEXTERITY_POWER")
          EffectM.dealDamage .allAllies (base.add (Dec.ofInt dex)) 1 DamageProps.monsterMove true } ]
  , afterAddedToRoom := possess "POSSESS_SPEED_POWER" },
  { id := "THE_LOST"
  , initialStateId := "DEBILITATING_SMOG"
  , nodes := [{ id := "DEBILITATING_SMOG", followUpId := "EYE_LASERS" },
              { id := "EYE_LASERS", followUpId := "DEBILITATING_SMOG" }]
  , moves := [
      { moveId := "DEBILITATING_SMOG", effect := do
          applyToPlayers (mkStrengthPower (-2)) (-2)
          EffectM.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2) },
      strike "EYE_LASERS" 4 5 2 ]
  , afterAddedToRoom := possess "POSSESS_STRENGTH_POWER" },
  { id := "TURRET_OPERATOR"
  , initialStateId := "UNLOAD_MOVE"
  , nodes := [
      { id := "UNLOAD_MOVE", followUpId := "UNLOAD_MOVE_2" },
      { id := "UNLOAD_MOVE_2", followUpId := "RELOAD_MOVE" },
      { id := "RELOAD_MOVE", followUpId := "UNLOAD_MOVE" } ]
  , moves := [
      { moveId := "UNLOAD_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 5 DamageProps.monsterMove true) },
      { moveId := "UNLOAD_MOVE_2", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 5 DamageProps.monsterMove true) },
      { moveId := "RELOAD_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (AscensionVal.const 1)) } ] },
  { id := "ZAPBOT"
  , initialStateId := "ZAP"
  , nodes := [{ id := "ZAP", followUpId := "ZAP" }]
  , moves := [strike "ZAP" 14 15]
  , afterAddedToRoom := highVoltage }
]

end Sts2Model.Content
