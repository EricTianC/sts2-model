import Std.Data.HashMap.Basic
import Sts2Model.Run.PartyCombat

/-! Combat replay boundaries and the two directions of combat card registration. -/
namespace Sts2Sim.ReplayWorker

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

abbrev CardOffsets := Std.HashMap CardInstanceId Nat

/-- Build the reverse index once per registry, not per projected card. Use the
    first occurrence, just as for a forward search in registration order. -/
def indexCards (ids : Array CardInstanceId) : CardOffsets := Id.run do
  if ids.isEmpty then return {}
  let mut offsets := Std.HashMap.emptyWithCapacity ids.size
  for id in ids, i in [:ids.size] do
    offsets := offsets.insertIfNew id i
  return offsets

/-- At a recorded boundary the existing instances use their network IDs.
    New internal IDs can skip values (powers, orbs, unchosen candidates) and
    can enter in a different order than they were allocated. -/
def networkId (firstLocal : Nat) (firstNet : Option Nat) (entered : CardOffsets)
    (id : CardInstanceId) : Except String Nat := do
  if id < firstLocal then return id
  let some base := firstNet | throw "missing next combat card index for generated card"
  let some offset := entered[id]? | throw s!"unregistered combat card: {id}"
  return base + offset

-- Seeded runs keep local deck links intact. Registration follows the shuffled
-- draw pile, and the same reverse index serves every checkpoint of the fight.
inductive InitialCards where
  | recorded (next : Nat)
  | seeded (ids : Array CardInstanceId) (offsets : CardOffsets)


structure CombatSession extends Driver where
  initialCards : InitialCards
  run : RunState
  -- Victory can advance Rewards; NonCombatGeneration lives on the player.
  playerStreams : List (Nat × List (String × Rng))
  monsterStreams : List (Nat × Rng)
  monsterSeed : UInt64

namespace CombatSession

/-- NetCombatCardDb.cs:33–47 registers the shuffled piles in player order.
    Record this before opening effects replace, draw or create cards. -/
def fromSetup (b : Sts2Model.Run.PartyBattle) : Except String CombatSession := do
  let nav := b.run.nav
  let mut ids := #[]
  let mut players := []
  for p in b.combat.players do
    let some pcs := p.combatState | throw "missing combat state"
    ids := pcs.piles.draw.foldl (fun acc c => acc.push c.instanceId) ids
    let rng := nav.rngsFor p.playerId
    let some rewards := rng.rewards | throw "missing Rewards RNG"
    let some shops := rng.shops | throw "missing Shops RNG"
    let some transformations := rng.transformations | throw "missing Transformations RNG"
    let streams := [("Rewards", rewards), ("Shops", shops), ("Transformations", transformations)]
    players := (p.playerId, streams) :: players
  let offset := nav.currentCoord.col + nav.currentCoord.row + nav.runState.currentActIndex
  return { toDriver := b.toDriver, initialCards := .seeded ids (indexCards ids)
           run := nav.runState, playerStreams := players.reverse, monsterStreams := []
           monsterSeed := nav.runState.runSeed + offset.toUInt64 }

def cardIndex (s : CombatSession) (entered : CardOffsets) (id : CardInstanceId) : Except String Nat := do
  match s.initialCards with
  | .recorded next => networkId next (some next) entered id
  | .seeded ids offsets =>
    if let some i := offsets[id]? then return i
    networkId 0 (some ids.size) entered id

def resolveCard (s : CombatSession) (index : Nat) : Except String CardInstanceId := do
  let firstNewCard := match s.initialCards with
    | .recorded next => next
    | .seeded ids _ => ids.size
  if index < firstNewCard then
    let .seeded ids _ := s.initialCards | return index
    let some id := ids[index]? | throw s!"missing initial card {index}"
    return id
  let some id := s.combat.enteredCardIds[index - firstNewCard]?
    | throw s!"unassigned combat card index: {index}"
  return id

end CombatSession

/-- Snapshot validation and checkpoint output require the same live streams. -/
def namedCombatRng (cs : CombatState) : List (String × Option Rng) :=
  [ ("Shuffle", cs.shuffleRng), ("MonsterAi", cs.monsterAiRng)
  , ("CombatTargets", some cs.rng), ("CombatCardSelection", cs.combatCardSelectionRng)
  , ("CombatEnergyCosts", cs.combatEnergyCostsRng), ("CombatPotionGeneration", cs.combatPotionGenerationRng)
  , ("CombatCardGeneration", cs.combatCardGenerationRng), ("CombatOrbs", cs.combatOrbsRng)
  , ("Niche", cs.nicheRng) ]

end Sts2Sim.ReplayWorker
