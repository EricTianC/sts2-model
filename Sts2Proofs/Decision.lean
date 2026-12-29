import Sts2Model.Run.Decision

namespace Sts2Proofs

open Sts2Model.Run

/-- A policy cannot use a stale offer to smuggle in another action. This
    statement is about the actual dispatcher, not a separate policy language. -/
theorem decision_submit_admitted (s : DecisionPoint) (rules : DecisionRules) (slot : Nat)
    (action : PlayerAction) (next : Transition) (ok : s.submit rules slot action = .ok next) :
    ∃ ob, s.observe rules.env slot = .ok ob ∧ ob.domain.admits action = true := by
  unfold DecisionPoint.submit at ok
  cases h : s.observe rules.env slot with
  | error msg => simp [h, bind, Except.bind] at ok
  | ok ob =>
    refine ⟨ob, rfl, ?_⟩
    cases accepted : ob.domain.admits action
    · simp [h, accepted, bind, Except.bind, throw, MonadExcept.throw] at ok
    · exact Eq.refl _

/-- Choice position order and multiplicity are validated by the selection
    decoder; the matching ID alone is insufficient to consume a reply. -/
theorem decision_selection_iff (id reply : Nat) (options : RoomSelection) (positions : List Nat) :
    (ActionDomain.selection id options).admits (.selection reply positions) = true ↔
      id = reply ∧ ∃ ids, options.decode positions = .ok ids := by
  cases h : options.decode positions <;> simp [ActionDomain.admits, h, Except.isOk, Except.toBool]

/-- Cutting a transcript at any checkpoint preserves success, errors and the
    exact remaining world, including choice and RNG cursors. -/
theorem decision_replay_append (rules : DecisionRules) (s : DecisionPoint)
    (xs ys : List (Nat × PlayerAction)) :
    DecisionPoint.replay rules s (xs ++ ys) =
      (DecisionPoint.replay rules s xs >>= fun cut => DecisionPoint.replay rules cut ys) := by
  induction xs generalizing s with
  | nil => simp [DecisionPoint.replay, bind, Except.bind]
  | cons head xs ih =>
    obtain ⟨slot, action⟩ := head
    simp only [List.cons_append, DecisionPoint.replay]
    cases s.submit rules slot action <;> simp [bind, Except.bind, ih]

/-- A reduced witness may only claim a state reachable through a successful
    prefix. Any failed prefix would also invalidate the longer witness. -/
theorem decision_witness_cut (rules : DecisionRules) (s final : DecisionPoint)
    (xs ys : List (Nat × PlayerAction)) (ok : DecisionPoint.replay rules s (xs ++ ys) = .ok final) :
    ∃ cut, DecisionPoint.replay rules s xs = .ok cut ∧ DecisionPoint.replay rules cut ys = .ok final := by
  rw [decision_replay_append] at ok
  cases h : DecisionPoint.replay rules s xs with
  | error e => simp [h, bind, Except.bind] at ok
  | ok cut => exact ⟨cut, rfl, by simpa [h, bind, Except.bind] using ok⟩

end Sts2Proofs
