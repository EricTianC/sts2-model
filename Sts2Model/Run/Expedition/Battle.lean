import Sts2Model.Run.Expedition.Rewards

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- Commit the shared combat streams once, before any personal victory hooks. -/
def combatRngs (rng : RunRngSet) (cs : CombatState) : Except String RunRngSet := do
  let some shuffle := cs.shuffleRng | throw "missing Shuffle RNG"
  let some monsterAi := cs.monsterAiRng | throw "missing MonsterAi RNG"
  let some combatEnergyCosts := cs.combatEnergyCostsRng | throw "missing CombatEnergyCosts RNG"
  let some combatCardSelection := cs.combatCardSelectionRng | throw "missing CombatCardSelection RNG"
  let some combatOrbs := cs.combatOrbsRng | throw "missing CombatOrbs RNG"
  let some combatCardGeneration := cs.combatCardGenerationRng | throw "missing CombatCardGeneration RNG"
  let some combatPotionGeneration := cs.combatPotionGenerationRng | throw "missing CombatPotionGeneration RNG"
  let some niche := cs.nicheRng | throw "missing Niche RNG"
  return { rng with
    shuffle, monsterAi, combatEnergyCosts, combatCardSelection, combatOrbs,
    combatCardGeneration, combatPotionGeneration, niche, combatTargets := cs.rng }

protected def acceptCombat (env : EffectEnv) (s : Expedition) (cs : CombatState)
    (outcome : CombatOutcome) : Except String Expedition := do
  if outcome == .ongoing then throw "cannot settle an ongoing battle"
  else
    let persistent ← s.singlePlayer
    let some p := cs.findPlayer persistent.playerId | throw "combat lost its player"
    let some creature := cs.findCreature persistent.creatureId | throw "combat lost the player creature"
    let rs := s.nav.runState
    let won := outcome == .victory
    let rngs := s.nav.rngsFor p.playerId
    let nextId := if s.partyControlled then s.nextInstanceId else cs.nextInstanceId
    let initial : DeckAcquisition := ⟨p, p.gold, creature.currentHp, creature.maxHp, nextId⟩
    let (after, stream) ← if won then
        applyVictoryRelics env.runRelic env.upgradeSpec env.cardFactory rs.currentRoom initial rngs.rewards
      else pure (initial, rngs.rewards)
    let p := after.owner
    let (nav, personalBag, rewards, relics, next) ← if won then
        Expedition.resolveCombatRewards env s p stream cs
      else pure (s.nav, s.personalRelicBag, [], p.relics, rngs.rewards)
    let rngSet ← if s.partyControlled then pure rs.rngSet else combatRngs rs.rngSet cs
    let rs' := { rs with
      gold := after.gold, rngSet
      players := [{ p with relics, nonCombatGenerationRng := none, combatState := none }] }
    let nav :=
      if next.isSome || p.nonCombatGenerationRng.isSome then
        nav.setPlayerRngs p.playerId
          { rngs with
            rewards := if next.isSome then next else rngs.rewards
            nonCombatGeneration := p.nonCombatGenerationRng.orElse (fun _ => rngs.nonCombatGeneration) }
      else nav
    let nextPhase : ExpeditionPhase :=
      if !won then .terminal .defeat
      else if !s.shouldGiveRewards then
        match s.resumeEvent with
        | some (.active evId page evRng _) =>
            .event (.resumingCombat evId page evRng (!cs.escapedCreatures.isEmpty))
        | _ => .rewards
      else .rewards
    let finalResumeEv := match nextPhase with
      | .event (.resumingCombat ..) => none
      | _ => s.resumeEvent
    pure { s with
      nav := { nav with runState := rs' }, personalRelicBag := personalBag, nextInstanceId := after.nextId
      currentHp := after.hp, maxHp := after.maxHp, battle := none
      -- CombatManager.cs:1362–1372,1387–1415; Player.cs:850–852.
      block := if won then 0 else creature.block
      lastCombatTurn := p.combatState.elim 1 cs.turnNumberOnExit
      phase := nextPhase
      rewards := rewards, resumeEvent := finalResumeEv
      extraRewards := [], extraRewardSpecs := []
      shouldGiveRewards := true, fixedGoldReward := none }

private def acceptDriver (env : EffectEnv) (s : Expedition) (d : Driver) : Except String Expedition :=
  if d.outcome == .ongoing then pure { s with phase := .combat, battle := some d }
  else Expedition.acceptCombat env { s with betweenBattles := d.sync } d.combat d.outcome

/-- Clone one seat in run order. Deck IDs and Shuffle are shared across seats. -/
def prepareCombatPlayer (env : EffectEnv) (s : Expedition) (nextId : Nat) :
    Except String (Creature × Player × Nat × Rng × List ModelId) := do
  let p ← s.singlePlayer
  let (piles, afterDeckId) := cloneDeckForCombat p nextId
  let rs := s.nav.runState
  let (draw, shuffle) := Rng.unstableShuffle piles.draw rs.rngSet.shuffle
  let pCombat : PlayerCombatState :=
    { baseMaxEnergy := p.baseMaxEnergy, piles := { draw := draw }
      orbQueue := { capacity := min OrbQueue.maxCapacity p.baseOrbSlots }
      arrows := List.replicate p.baseArrowSlots {} }
  let pc : Creature :=
    { id := p.creatureId, modelId := p.characterId, side := .player
      playerId := some p.playerId, currentHp := s.currentHp, maxHp := s.maxHp }
  let ncg := (s.nav.rngsFor p.playerId).nonCombatGeneration
  -- Marked encounters are fixed before opening hooks and before summons.
  let active := s.nav.markedCombats.filterMap fun (pid, mid, coords) =>
    if pid == p.playerId && coords.contains s.nav.currentCoord &&
       p.relics.any (fun r => r.modelId == mid && !r.isMelted) then some mid else none
  let relics := p.relics.map fun r =>
    match (env.runRelic r.modelId).pickup with
    | .markCombatRooms _ => { r with counter := if active.contains r.modelId then 1 else 0 }
    | _ => r
  let p := { p with relics }
  let entering := { p with gold := rs.gold, nonCombatGenerationRng := ncg, combatState := some pCombat }
  return (pc, entering, afterDeckId, shuffle, active)

def combatStateFor (rs : RunState) (allies enemies : List Creature) (players : List Player)
    (nextId : Nat) (shuffle : Rng) : CombatState :=
    { allies, enemies, players
      modifiers := rs.modifiers, badges := rs.badges, runModels := rs.runModels
      dominion := rs.dominion, ascensionLevel := rs.ascensionLevel, gameMode := rs.gameMode
      totalFloors := rs.totalFloors, nextInstanceId := nextId
      rng := rs.rngSet.combatTargets, shuffleRng := some shuffle, monsterAiRng := some rs.rngSet.monsterAi
      combatEnergyCostsRng := some rs.rngSet.combatEnergyCosts
      combatCardSelectionRng := some rs.rngSet.combatCardSelection
      combatOrbsRng := some rs.rngSet.combatOrbs
      combatCardGenerationRng := some rs.rngSet.combatCardGeneration
      combatPotionGenerationRng := some rs.rngSet.combatPotionGeneration
      nicheRng := some rs.rngSet.niche }

protected def startEncounter (env : EffectEnv) (s : Expedition) (e : ExpeditionEncounter) : Except String Expedition := do
  unless Expedition.isCombatRoom s.nav.runState.currentRoom do throw "not a combat room"
  unless !e.resumeParent || !s.parentRooms.isEmpty do throw "encounter has no parent room to resume"
  -- RewardsSet.WithRewardsFromRoom gates defaults by act, not by which boss point this is.
  unless e.defaultBossRewards.isEmpty ||
      (s.nav.runState.currentRoom == .boss && s.nav.runState.currentActIndex + 1 < s.actCount) do
    throw "default boss rewards require a boss before the last act"
  let rewards := e.defaultBossRewards ++ e.rewards
  unless rewards.all (fun r => r.status == .pending) && e.extraRewards.all (fun r => r.status == .pending) do
    throw "new encounters require pending rewards"
  let p ← s.singlePlayer
  if s.standardRewardPools.isSome && e.shouldGiveRewards then Expedition.validateStandardRewards env s p e
  unless e.enemies.any (fun c => c.isAlive && c.isPrimaryEnemy) do throw "encounter has no living primary enemy"
  let mut seen := [p.creatureId]
  let mut nextId := freshDeckId p.deck s.nextInstanceId
  for c in e.enemies do
    if c.side != .enemy || seen.contains c.id then throw "invalid enemy creature or duplicate creature ID"
    let mid := (c.monster.map (·.modelId)).getD c.modelId
    if let some bp := env.monsterBlueprint mid then
      if bp.stateMachine.initialStateId.isEmpty &&
          (c.monster.bind fun m => bp.stateMachine.nodes m.currentMoveId).isNone then
        throw s!"missing or invalid monster move state: {mid.entry}"
    seen := c.id :: seen
    for pow in c.powers do nextId := max nextId (pow.instanceId + 1)
  let rs := s.nav.runState
  let (pc, entering, afterDeckId, shuffle, active) ← prepareCombatPlayer env s nextId
  let act ← if h : rs.currentActIndex < 3 then pure (⟨rs.currentActIndex, h⟩ : Fin 3)
    else throw "invalid combat act"
  let base := combatStateFor rs [pc] e.enemies [entering] afterDeckId shuffle
  let cs := { base with actIndex := act, encounterSlots := e.slots }
  let openingEnv ← if entering.potions.contains none && entering.relics.any (fun r =>
      !r.isMelted && (env.runRelic r.modelId).fillPotionsBeforeCombat) then do
    let some pool := s.standardRewardPools | throw "missing out-of-combat potion pool"
    unless validOrderedPotionPool pool.potions do throw "invalid ordered potion reward pool"
    let candidates ← pool.potions.mapM fun c => do
      unless (env.potionEffect c.modelId).any (!·.isOpaque) do throw s!"unknown generated potion: {c.modelId.entry}"
      let rarity : PotionRarity := match c.rarity with
        | .rare => .rare
        | .uncommon => .uncommon
        | .common => .common
      pure (c.modelId.entry, rarity)
    pure { env with outOfCombatPotionPool := fun _ => candidates }
  else pure env
  let d ← (Driver.init cs s.choiceSync).opening openingEnv rs
  let s' :=
    { s with
      nav.markedCombatHistory := s.nav.markedCombatHistory ++ active.map (fun mid => (rs.totalFloors, p.playerId, mid))
      encounter := some e.id
      escapeGoldRule := e.escapeGoldRule
      rewards := rewards
      extraRewards := e.extraRewards
      extraRewardSpecs := e.extraRewardSpecs
      shouldGiveRewards := e.shouldGiveRewards
      fixedGoldReward := e.fixedGoldReward
      resumeParent := e.resumeParent }
  acceptDriver env s' (← d.runToInput env)

protected def combatInput (env : EffectEnv) (s : Expedition) (input : ExpeditionCombatInput) : Except String Expedition := do
  let some d := s.battle | throw "missing expedition combat"
  let p ← s.singlePlayer
  acceptDriver env s (← input.apply d env p.playerId)

end Expedition
end Sts2Model.Run
