import Sts2Model.Combat.CardExec

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

/-- A resolved encounter member in native creation order. -/
structure EncounterMember where
  entry : String
  minHp : Nat
  maxHp : Nat
  deriving Repr

/-- `CombatState.CreateCreature` uses Niche even for singleton HP ranges.
    `Creature.SetUniqueMonsterHpValue` samples the full range if all values are taken. -/
def prepareEncounterEnemies (env : EffectEnv) (members : List EncounterMember) (rng : Rng)
    (firstId : CreatureId) (openingMove : Nat → Option String := fun _ => none) :
    Except String (List Creature × Rng) := do
  let mut stream := rng
  let mut rev := []
  for (member, i) in members.zipIdx do
    let modelId := ModelId.mkMonster member.entry
    let some bp := env.monsterBlueprint modelId | throw s!"missing encounter creature: {member.entry}"
    let initial := (openingMove i).getD bp.stateMachine.initialStateId
    unless (bp.stateMachine.nodes initial).isSome do throw s!"missing or invalid opening move: {member.entry}"
    let range := (List.range (member.maxHp + 1 - member.minHp)).map (member.minHp + ·)
    let available := range.filter (fun hp => !rev.any (fun c : Creature => c.maxHp == hp))
    let candidates := if available.isEmpty then range else available
    let (idx, next) := stream.nextInt candidates.length
    let some hp := candidates[idx]? | throw "empty enemy HP range"
    rev := { id := firstId + i, modelId, currentHp := hp, maxHp := hp, side := .enemy
             monster := some { modelId, currentMoveId := initial } } :: rev
    stream := next
  return (rev.reverse, stream)

end Sts2Model.Run
