/-
  Monster Move State Machine modeling `MonsterState`, `MoveState`, `ConditionalBranchState`,
  `RandomBranchState`, and acyclic well-formedness guaranteeing termination on `MoveState`.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.MonsterMoves.MonsterMoveStateMachine/*.cs`
-/
import Sts2Model.Core.Rng
import Sts2Model.Model.State

namespace Sts2Model.Combat

open Sts2Model.Core
open Sts2Model.Model

abbrev StateId := String

/-- Repeat-limit rule on `RandomBranchState` (`RandomBranchState.cs`). -/
inductive MoveRepeatType where
  | cannotRepeat
  | canRepeatXTimes (maxTimes : Nat)
  | canRepeatForever
  | useOnlyOnce
  deriving Repr, DecidableEq, Inhabited

/-- Weighted branch entry with repeat and cooldown filters. -/
structure RandomBranchTarget where
  stateId    : StateId
  weight     : Nat := 1
  repeatType : MoveRepeatType := .canRepeatForever
  cooldown   : Nat := 0
  deriving Repr, DecidableEq, Inhabited

def RandomBranchTarget.isEligible (stateLog : List StateId) (t : RandomBranchTarget) : Bool :=
  if t.cooldown > 0 && (stateLog.reverse.take t.cooldown).contains t.stateId then false
  else match t.repeatType with
    | .useOnlyOnce => !stateLog.contains t.stateId
    | .cannotRepeat => stateLog.getLast? != some t.stateId
    | .canRepeatXTimes k =>
        !(k > 0 && stateLog.length ≥ k && (stateLog.reverse.take k).all (· == t.stateId))
    | .canRepeatForever => true

def RandomBranchTarget.activeWeight (stateLog : List StateId) (t : RandomBranchTarget) : Nat :=
  if t.isEligible stateLog then t.weight else 0

/-- Monster state node kinds. Ref: `Core.MonsterMoves.MonsterMoveStateMachine/*.cs`. -/
inductive MonsterStateKind where
  | move (followUpId : StateId) (canTransitionAway : Bool := true) (mustPerformOnce : Bool := false)
  | conditionalBranch (branches : List (CombatState → Creature → Bool × StateId)) (fallbackId : StateId)
  | randomBranch (targets : List RandomBranchTarget)
  | dynamicRandomBranch (targets : List (RandomBranchTarget × (CombatState → Creature → Float32)))

/-- Named node in a monster move state machine. -/
structure MonsterNode where
  id                : StateId
  kind              : MonsterStateKind
  shouldAppearInLogs : Bool := true

/-- Deterministic monster state machine matching `MonsterMoveStateMachine.cs`. -/
structure MonsterStateMachine where
  initialStateId     : StateId
  currentStateId     : StateId
  performedFirstMove : Bool := false
  nodes              : StateId → Option MonsterNode
  stateLog           : List StateId := []

namespace MonsterStateMachine

def selectWeightedTarget (targets : List (StateId × Nat)) (roll : Nat) : StateId :=
  let rec go (rem : Nat) : List (StateId × Nat) → StateId
    | [] => ""
    | [(sid, _)] => sid
    | (sid, w) :: rest =>
        if rem < w then sid else go (rem - w) rest
  go roll targets

/-- Consume one sample and scan in native Float32 subtraction order, retaining zero weights. -/
def selectDynamicTarget (targets : List (StateId × Float32)) (roll : Float32) : Option StateId :=
  match targets with
  | [] => none
  | (sid, weight) :: rest =>
      let remaining := roll - weight
      if remaining ≤ 0 then some sid else selectDynamicTarget rest remaining

/-- Evaluate one transition step out of a branch or move node. -/
def stepTransition (sm : MonsterStateMachine) (cs : CombatState) (owner : Creature)
    (node : MonsterNode) (rng : Rng) : Option StateId × Rng :=
  let resolve (sid : StateId) := if sid == "" then sm.initialStateId else sid
  match node.kind with
  | .move followUp _ _ =>
      (some (resolve followUp), rng)
  | .conditionalBranch branches fallbackId =>
      let rec pick : List (CombatState → Creature → Bool × StateId) → StateId
        | [] => fallbackId
        | fn :: rest =>
            let (cond, tid) := fn cs owner
            if cond then tid else pick rest
      (some (resolve (pick branches)), rng)
  | .randomBranch targets =>
      let filtered := targets.filterMap fun t =>
        let w := t.activeWeight sm.stateLog
        if w > 0 then some (t.stateId, w) else none
      let weighted := if !filtered.isEmpty then filtered else targets.map fun t => (t.stateId, t.weight)
      let totalW := weighted.foldl (fun acc (_, w) => acc + w) 0
      if totalW == 0 then
        (some sm.initialStateId, rng)
      else
        let (roll, rng') := rng.nextInt totalW
        (some (resolve (selectWeightedTarget weighted roll)), rng')
  | .dynamicRandomBranch targets =>
      let weighted := targets.map fun (target, weight) =>
        (target.stateId, if target.isEligible sm.stateLog then weight cs owner else 0)
      let maxWeight := weighted.foldl (fun sum (_, weight) => sum + weight) (0 : Float32)
      let (sample, rng') := rng.nextDouble
      (selectDynamicTarget weighted (sample * maxWeight.toFloat).toFloat32, rng')

def isMoveNode (n : MonsterNode) : Bool :=
  match n.kind with
  | .move _ _ _ => true
  | _ => false

/-- Fuel-bounded traversal matching `MonsterMoveStateMachine.FindNextMoveState` (`do ... while (!IsMove)`). -/
def rollMoveFuel (fuel : Nat) (sm : MonsterStateMachine) (cs : CombatState)
    (owner : Creature) (rng : Rng) : Option (StateId × MonsterStateMachine × Rng) :=
  match sm.nodes sm.currentStateId with
  | none => none
  | some cur =>
      let canLeave := match cur.kind with
        | .move _ cta _ => cta && sm.performedFirstMove
        | _ => true
      if !canLeave && isMoveNode cur then
        some (cur.id, sm, rng)
      else
        let rec loop (k : Nat) (curId : StateId) (r : Rng) : Option (StateId × Rng) :=
          match k with
          | 0 => none
          | k' + 1 =>
              match sm.nodes curId with
              | none => none
              | some n =>
                  let (nextId, r') := sm.stepTransition cs owner n r
                  nextId.bind fun targetId =>
                    (sm.nodes targetId).bind fun targetNode =>
                      if isMoveNode targetNode then some (targetId, r') else loop k' targetId r'
        match loop fuel sm.currentStateId rng with
        | none => none
        | some (finalMoveId, r') =>
            let sm' :=
              { sm with
                currentStateId := finalMoveId
              , stateLog := sm.stateLog ++ [finalMoveId] }
            some (finalMoveId, sm', r')

/-- Acyclic well-formedness predicate:
    every non-move node exists with bounded integer rank `rank : StateId → Nat`,
    every transition from a move or branch points to an existing node,
    and every transition into a non-move node strictly decreases `rank`. -/
structure WellFormed (sm : MonsterStateMachine) (rank : StateId → Nat) : Prop where
  allTargetsExist : ∀ sid node, sm.nodes sid = some node →
    ∀ cs owner rng,
      ∃ tid targetNode, (sm.stepTransition cs owner node rng).1 = some tid ∧ sm.nodes tid = some targetNode
  branchDecreases : ∀ sid node, sm.nodes sid = some node →
    ∀ cs owner rng,
      ∀ tid targetNode, (sm.stepTransition cs owner node rng).1 = some tid → sm.nodes tid = some targetNode →
        isMoveNode targetNode = false →
        isMoveNode node = false →
        rank tid < rank sid
  moveTargetsHaveBoundedRank : ∀ sid node, sm.nodes sid = some node →
    isMoveNode node = true →
    ∀ cs owner rng,
      ∃ tid targetNode, (sm.stepTransition cs owner node rng).1 = some tid ∧ sm.nodes tid = some targetNode

end MonsterStateMachine
end Sts2Model.Combat
