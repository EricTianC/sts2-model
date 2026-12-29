import Sts2Model.Run.Party

namespace Sts2Model.Run

open Core Model Command Combat Multiplayer

/-- The room is frozen until the shared combat reaches a terminal outcome. -/
structure PartyBattle extends Driver where
  run : PartyRun
  deriving Repr, BEq

namespace PartyBattle

/-- Setup and shuffle each deck once. The first enemy's ID follows all player creatures. -/
def setupBattle (run : PartyRun) (env : EffectEnv) (enemies : List Creature) (slots : List String) (weak : Bool)
    (escape : Option EscapeGoldRule) (scalingModel : ModelId) : Except String PartyBattle := do
  let rs := run.nav.runState
  let rs := if rs.players.length > 1 then { rs with runModels := scalingModel :: rs.runModels } else rs
  let some id := run.encounter | throw "no pending encounter"
  unless run.allAt .room && [.monster,.elite,.boss].contains rs.currentRoom do throw "not a combat room"
  let act ← if h : rs.currentActIndex < 3 then pure (⟨rs.currentActIndex,h⟩ : Fin 3)
    else throw "invalid combat act"
  let ids := rs.players.map (·.playerId)
  unless ids.length == run.seats.length && ids.length ∈ [1,2,3,4] && ids.eraseDups == ids do
    throw "invalid combat roster"
  let creatures := rs.players.map (·.creatureId) ++ enemies.map (·.id)
  unless creatures.eraseDups == creatures && enemies.any (fun c => c.isAlive && c.isPrimaryEnemy) do
    throw "invalid encounter creatures"
  for e in enemies do
    unless e.side == .enemy && (env.monsterBlueprint e.modelId).isSome do throw s!"invalid enemy: {e.modelId.entry}"
  let mut cur := run
  let mut players := []
  let mut allies := []
  let mut shuffle := rs.rngSet.shuffle
  for slot in [:ids.length] do
    let s ← cur.atSeat slot
    let (c,p,next,stream,marked) ← Expedition.prepareCombatPlayer env
      { s with nav.runState.rngSet.shuffle := shuffle } cur.nextInstanceId
    players := players ++ [p]
    allies := allies ++ [c]
    shuffle := stream
    let history := cur.nav.markedCombatHistory ++ marked.map (fun m => (rs.totalFloors,p.playerId,m))
    cur ← cur.updateSeat slot { s with
      nextInstanceId := next, nav.markedCombatHistory := history,
      encounter := some (ModelId.mkEncounter id), phase := .combat, escapeGoldRule := escape }
  let base := Expedition.combatStateFor rs allies enemies players cur.nextInstanceId shuffle
  let cs := { base with actIndex := act, encounterSlots := slots, encounterSize := enemies.length, encounterIsWeak := weak }
  let sync := if run.choiceSync.nextChoiceIds.isEmpty then PlayerChoiceSynchronizer.init ids else run.choiceSync
  -- Player.cs:817–825 / NetCombatCardDb.cs:33–47: the shuffled piles are
  -- registered before opening effects can move, create or remove any card.
  return { toDriver := Driver.init cs sync run.nextActionId run.nextHookId, run := cur }

/-- Only the final ready action advances the enemy side. -/
def act (b : PartyBattle) (env : EffectEnv) (slot : Nat) (input : ExpeditionCombatInput)
    : Except String PartyBattle := do
  unless b.outcome == .ongoing && b.combat.isInProgress do throw "combat is over"
  let cs := b.combat
  if cs.shuffleRng.isNone || cs.monsterAiRng.isNone || cs.nicheRng.isNone ||
      cs.combatEnergyCostsRng.isNone || cs.combatCardSelectionRng.isNone || cs.combatOrbsRng.isNone ||
      cs.combatCardGenerationRng.isNone || cs.combatPotionGenerationRng.isNone then
    throw "missing named combat RNG"
  let some p := b.combat.players[slot]? | throw "unknown combat slot"
  return { b with toDriver := ← input.apply b.toDriver env p.playerId }

/-- CombatManager.EndCombatInternal and RewardsSet.WithRewardsFromRoom.
    Victory hooks may allocate permanent cards, so never reset the cursor
    to the combat high-water mark between recipients. -/
def settle (b : PartyBattle) (env : EffectEnv) : Except String PartyRun := do
  unless b.outcome != .ongoing && b.run.allAt .combat && !b.queues.isInCombat do
    throw "party combat is not finished"
  let rng ← Expedition.combatRngs b.run.nav.runState.rngSet b.combat
  let room := b.run.nav.runState.currentRoom
  let mut cur := { b.run with
    nav.runState.rngSet := rng, nextInstanceId := b.combat.nextInstanceId
    nextActionId := b.queues.nextActionId, nextHookId := b.queues.nextHookId
    choiceSync := b.sync, encounter := none, eventEnemies := none }
  for i in [:cur.seats.length] do
    let s ← cur.atSeat i
    let next ← Expedition.settleBattleSeat { s with nav.runState.currentRoom := room } env b.combat b.outcome
    cur ← cur.updateSeat i next
  return cur

end PartyBattle
end Sts2Model.Run
