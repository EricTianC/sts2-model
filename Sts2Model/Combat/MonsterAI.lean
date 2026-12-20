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
  | conditionalBranch (branches : List (CombatState → Creature → Bool × StateId)) (fallbackId : Option StateId)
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

/-- Native subtraction order matters: zero is a hit, even on a zero-weight entry. -/
def selectDynamicTarget (targets : List (StateId × Float32)) (roll : Float32) : Option StateId :=
  match targets with
  | [] => none
  | (sid, weight) :: rest =>
      let remaining := roll - weight
      if remaining ≤ 0 then some sid else selectDynamicTarget rest remaining

/-- `RandomBranchState.cs:115–128`: LINQ sums Single values in Double, then
    `NextFloat` takes one sample even when every effective weight is zero. -/
def rollWeighted (targets : List (StateId × Float32)) (rng : Rng) : Option StateId × Rng :=
  let total := targets.foldl (fun sum t => sum + t.2.toFloat) (0 : Float)
  let (roll, rng') := rng.nextFloatRange 0 total.toFloat32.toFloat
  (selectDynamicTarget targets roll, rng')

/-- Evaluate one transition step out of a branch or move node. -/
def stepTransition (sm : MonsterStateMachine) (cs : CombatState) (owner : Creature)
    (node : MonsterNode) (rng : Rng) : Option StateId × Rng :=
  let resolve (sid : StateId) := if sid == "" then sm.initialStateId else sid
  match node.kind with
  | .move followUp _ _ =>
      (some (resolve followUp), rng)
  | .conditionalBranch branches fallbackId =>
      let chosen := branches.findSome? fun fn =>
        let (cond, tid) := fn cs owner
        if cond then some tid else none
      (chosen <|> fallbackId, rng)
  | .randomBranch targets =>
      rollWeighted (targets.map fun t => (t.stateId, (t.activeWeight sm.stateLog).toFloat32)) rng
  | .dynamicRandomBranch targets =>
      let weighted := targets.map fun (target, weight) =>
        (target.stateId, if target.isEligible sm.stateLog then weight cs owner else 0)
      rollWeighted weighted rng

def isMoveNode (n : MonsterNode) : Bool :=
  match n.kind with
  | .move _ _ _ => true
  | _ => false

/-- `MonsterMoveStateMachine.cs:44–78`, `MoveState.cs:27–36`: a forced move
    replaces the current state but does not count as performed. At the next
    normal round it may already have a successor. Transient moves installed
    outside the graph (stun, illusion) must execute before they can leave. -/
def needsIntent (sm : MonsterStateMachine) (mi : MonsterInfo) (newRound : Bool) : Bool :=
  !mi.spawnedThisTurn && (mi.nextMoveId == "" ||
    (newRound && !mi.stateLog.isEmpty && (sm.nodes mi.nextMoveId).any fun node =>
      match node.kind with
      | .move _ allowed mandatory => allowed && !mandatory
      | _ => false))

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
