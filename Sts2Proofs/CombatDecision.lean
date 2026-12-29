import Sts2Model.Run.CombatDecision

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Multiplayer Sts2Model.Run

/-- Sorting the draw selector cannot introduce a card from another pile, a
    newly arriving card, or a card that has since ceased to match the filter. -/
theorem combat_pile_choice_mem (cs : CombatState) (p : PendingCardChoice) (card : CardInstance)
    (h : card ∈ CombatChoiceDomain.pileCards cs p) :
    card.instanceId ∈ p.candidates ∧
    card.instanceId ∈ p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs p.chooser := by
  have unsort {xs : List CardInstance} {le : CardInstance → CardInstance → Bool}
      {test : Prop} [Decidable test] :
      card ∈ (if test then xs.mergeSort le else xs) → card ∈ xs := by
    split <;> simp
  unfold CombatChoiceDomain.pileCards at h
  dsimp only at h
  obtain ⟨id, old, found⟩ := List.mem_filterMap.mp (unsort h)
  split at found
  · rename_i current
    have eq := List.find?_some found
    simp only [beq_iff_eq] at eq
    subst id
    exact ⟨old, List.contains_iff_mem.mp current⟩
  · contradiction

/-- The compact selector recognizes only answers the original suspension
    accepts, including index bounds, skip semantics, and ordered multi-picks. -/
theorem combat_choice_answer_sound (cs : CombatState) (p : PendingCardChoice) (pid : PlayerId)
    (id : Nat) (result : ChoiceResult) (manual : p.automatic = false)
    (h : let q := CombatChoiceDomain.ofPending cs p
         (q.chooser == pid && q.choiceId == id && q.accepts result) = true) :
    p.accepts cs pid id result = true := by
  have eligible (ids : List CardInstanceId)
      (chosen : ∀ i ∈ ids, ∃ c ∈ CombatChoiceDomain.pileCards cs p, c.instanceId = i) :
      ∀ i ∈ ids, i ∈ p.candidates ∧ i ∈ p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs p.chooser := by
    intro i hi
    obtain ⟨c, hc, rfl⟩ := chosen i hi
    exact combat_pile_choice_mem cs p c hc
  cases result <;> cases act : p.action <;>
    simp [CombatChoiceDomain.ofPending, CombatChoiceDomain.accepts, PendingCardChoice.accepts,
      act, manual, List.all_eq_true] at h ⊢
  all_goals
    obtain ⟨⟨rfl, rfl⟩, pick⟩ := h
    first
    | exact ⟨⟨rfl, rfl⟩, pick⟩
    | exact ⟨⟨rfl, rfl⟩, pick.1, by simpa [act] using eligible _ pick.2⟩

/-- A submitted answer has a live, resumable queue witness. The chooser
    (not necessarily the paused owner) must be the projecting seat. -/
theorem combat_answer_has_reservation (d : Driver) (env : EffectEnv) (seat pid : PlayerId)
    (id : Nat) (result : ChoiceResult)
    (h : (CombatDecision.project d env seat).canSubmit (.answerCardChoice pid id result) = true) :
    pid = seat ∧ ∃ old p, (old, p) ∈ d.pending ∧ (d.prepareResume old).isOk = true ∧
      p.accepts d.combat pid id result = true := by
  unfold CombatDecision.project at h
  split at h
  · simp [CombatDecision.canSubmit] at h
  split at h
  · simp only [CombatDecision.canSubmit, Bool.and_eq_true, beq_iff_eq, List.any_eq_true] at h
    obtain ⟨seatEq, q, member, accept⟩ := h
    obtain ⟨⟨old, p⟩, pending, projected⟩ := List.mem_filterMap.mp member
    dsimp only [CombatDecision.choiceFor] at projected
    split at projected
    · rename_i ready
      cases projected
      simp only [Bool.and_eq_true, Bool.not_eq_true'] at ready
      refine ⟨seatEq, old, p, pending, ready.2, combat_choice_answer_sound _ _ _ _ _ ready.1.2 ?_⟩
      simpa only [Bool.and_eq_true, beq_iff_eq] using accept
    · contradiction
  · simp [CombatDecision.canSubmit] at h

end Sts2Proofs
