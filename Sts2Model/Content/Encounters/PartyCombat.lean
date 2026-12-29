import Sts2Model.Content.Encounters.SeededRun
import Sts2Model.Run.PartyCombat

namespace Sts2Model.Content

open Core Model Run

theorem allActDominions_haveCombatHooks :
    [overgrowthActSpec,underdocksActSpec,hiveActSpec,gloryActSpec].all (fun act =>
      act.bossEncounters.all fun e => (bossDominion e.id).toOption.any fun mid =>
        (dominionBehavior mid.entry).isSome) = true := by decide

/-- Map encounters use the floor-local generator for composition and Niche for HP.
    Shared event encounters were already rolled on the winning event branch. -/
def setupPartyCombat (run : PartyRun) : Except String PartyBattle := do
  let some id := run.encounter | throw "no pending encounter"
  let rs := run.nav.runState
  let slots := vanillaEncounterSlots id rs.isDread
  if let some d := rs.dominion then
    unless rs.isDread && d.category == ModelCategory.dominion.slug && (dominionBehavior d.entry).isSome do
      throw s!"invalid combat dominion: {d.entry}"
  if let some enemies := run.eventEnemies then
    return ← PartyBattle.setupBattle run vanillaEffectEnv enemies slots false none multiplayerScalingId
  let some act := [overgrowthActSpec,underdocksActSpec,hiveActSpec,gloryActSpec].find? (·.actId == run.actId)
    | throw s!"unknown act: {run.actId}"
  let some spec := act.encounters.find? (·.id == id) | throw s!"unknown encounter: {id}"
  unless act.actIndex == rs.currentActIndex && spec.roomType == rs.currentRoom do
    throw "encounter does not match act or room"
  let rng := Rng.forEncounter rs.rngSet.seed rs.totalFloors id
  let (members,_) ← match run.actId with
    | "OVERGROWTH" => generateOvergrowthEncounterMembers id rng rs.config
    | "UNDERDOCKS" => generateUnderdocksEncounterMembers id rng rs.config
    | "HIVE" => generateHiveEncounterMembers id rng rs.config
    | "GLORY" => generateGloryEncounterMembers id rng rs.config
    | _ => throw s!"unknown act: {run.actId}"
  let index ← if h : rs.currentActIndex < 3 then pure (⟨rs.currentActIndex,h⟩ : Fin 3)
    else throw "invalid combat act"
  let scale := CombatState.enemyScale rs.players.length index rs.currentRoom
  let next := rs.players.foldl (fun n p => max n (p.creatureId + 1)) 0
  let (enemies,niche) ← prepareSpawnEntries vanillaEffectEnv members rs.rngSet.niche next scale
  let escape := if id == "GREMLIN_MERC_NORMAL" then
      some ({ carrier := ModelId.mkMonster "FAT_GREMLIN", transferPower := ModelId.mkPower "HEIST_POWER" } : EscapeGoldRule)
    else none
  PartyBattle.setupBattle { run with nav.runState.rngSet.niche := niche } vanillaEffectEnv enemies slots spec.isWeak escape multiplayerScalingId

def startPartyCombat (run : PartyRun) : Except String PartyBattle := do
  let b ← setupPartyCombat run
  let rs := { b.run.nav.runState with runModels := b.combat.runModels }
  let opened ← b.toDriver.opening vanillaEffectEnv rs
  return { b with toDriver := ← opened.runToInput vanillaEffectEnv }

/-- RunManager.cs:1327–1334,1435. Return the BeginEvent observation and
    the decision boundary after MarkRoomVisited. TheArchitectEventEncounter
    still consumes a singleton HP roll (Creature.cs:378–390). -/
def enterArchitect (run : PartyRun) : Except String (PartyRun × PartyRun) := do
  let began ← run.beginFinalEvent vanillaEffectEnv
  let ready := { began with
    rooms := began.rooms.markVisited .event
    nav.runState.rngSet.niche := (began.nav.runState.rngSet.niche.nextInt 1).2 }
  return (began, ready)

def advanceParty (run : PartyRun) : Except String PartyRun := do
  if run.remainingActs.isEmpty then return (← enterArchitect run).2
  advancePartyAct run

end Sts2Model.Content
