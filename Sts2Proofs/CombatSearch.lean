import Sts2Model.Run.CombatSearch

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Run Sts2Model.Run.CombatSearch

/-- The witness cannot select a convenient party member or begin at an
    internal automatic resume, a flush barrier, or an already-ended combat. -/
theorem combat_search_solo (d : Driver) (env : EffectEnv) (pid : PlayerId)
    (ok : solo d env = .ok pid) :
    ∃ p, d.combat.players = [p] ∧ p.playerId = pid ∧ d.checkInput = .ok () ∧
      d.combat.isEnding = false ∧ d.combat.deathEffectError = none ∧
      ∀ item ∈ d.pending, item.2.automatic = false := by
  unfold solo at ok
  split at ok
  · rename_i p players
    cases h : d.checkInput with
    | error e => simp [h, bind, Except.bind] at ok
    | ok u =>
      cases u
      cases err : d.combat.deathEffectError with
      | some e => simp [h, err, bind, Except.bind, throw, MonadExcept.throw] at ok
      | none =>
        simp only [h, err, bind, Except.bind] at ok
        split at ok
        · contradiction
        rename_i active
        split at ok
        · contradiction
        rename_i manual
        simp at active manual
        exact ⟨p, players, Except.ok.inj ok, rfl, active.1, rfl, fun (id, choice) => manual id choice⟩
  · contradiction

/-- Splitting a replay preserves the first error as well as the exact driver
    with any suspended continuations, RNGs and synchronizer cursor. -/
theorem combat_replay_append (d : Driver) (env : EffectEnv) (pid : PlayerId)
    (xs ys : List ExpeditionCombatInput) :
    replay d env pid (xs ++ ys) = (replay d env pid xs >>= fun cut => replay cut env pid ys) := by
  induction xs generalizing d with
  | nil => rfl
  | cons a xs ih =>
    simp only [List.cons_append, replay]
    cases CombatDecision.submit d env pid a with
    | error e => rfl
    | ok next => exact ih next

/-- A successful check consumed a nonempty line from a valid solo root and
    returned exactly its replay's closed, victorious driver. -/
theorem combat_check_victory (d final : Driver) (env : EffectEnv) (xs : List ExpeditionCombatInput)
    (ok : check d env xs = .ok final) :
    xs ≠ [] ∧ (∃ pid, solo d env = .ok pid ∧ replay d env pid xs = .ok final) ∧
    final.outcome = .victory ∧ final.combat.isInProgress = false ∧ final.combat.isEnding = true ∧
    final.combat.pendingLoss = none ∧ final.combat.deathEffectError = none ∧
    final.pending = [] ∧ final.awaitingFlush = false := by
  unfold check at ok
  split at ok
  · contradiction
  rename_i pid root
  split at ok
  · contradiction
  rename_i nonempty
  split at ok
  · contradiction
  rename_i result played
  split at ok
  · rename_i win
    cases ok
    simp [won] at win
    obtain ⟨⟨⟨⟨⟨⟨victory, ended⟩, closing⟩, loss⟩, err⟩, pending⟩, flush⟩ := win
    exact ⟨by simpa using nonempty, ⟨pid, root, played⟩, victory, ended, closing, loss, err, pending, flush⟩
  · contradiction

/-- At *any* cut before an input, the prefix is live, the current projection
    admits this particular action, and its actual execution leads to a driver
    from which the complete suffix replays. In particular no terminal tail is
    silently discarded, even if an earlier prefix already won. -/
theorem combat_check_prefix (d final : Driver) (env : EffectEnv) (xs ys : List ExpeditionCombatInput)
    (a : ExpeditionCombatInput) (ok : check d env (xs ++ a :: ys) = .ok final) :
    ∃ pid mid next, solo d env = .ok pid ∧ replay d env pid xs = .ok mid ∧
      mid.outcome = .ongoing ∧ mid.combat.isInProgress = true ∧ mid.awaitingFlush = false ∧
      (CombatDecision.project mid env pid).canSubmit a = true ∧
      a.apply mid env pid = .ok next ∧ replay next env pid ys = .ok final := by
  obtain ⟨pid, root, played⟩ := (combat_check_victory _ _ _ _ ok).2.1
  rw [combat_replay_append] at played
  cases cut : replay d env pid xs with
  | error e => simp [cut, bind, Except.bind] at played
  | ok mid =>
    simp only [cut, bind, Except.bind, replay] at played
    split at played
    · contradiction
    rename_i next step
    cases admitted : (CombatDecision.project mid env pid).canSubmit a with
    | false => simp [CombatDecision.submit, admitted, bind, Except.bind, throw, MonadExcept.throw] at step
    | true =>
      have live : mid.checkInput.isOk = true := by
        unfold CombatDecision.project at admitted
        split at admitted
        · cases a <;> simp [CombatDecision.canSubmit] at admitted
          split at admitted <;> contradiction
        · rename_i h
          simp at h
          exact h.1
      have ready : mid.outcome = .ongoing ∧ mid.combat.isInProgress = true ∧ mid.awaitingFlush = false := by
        revert live
        cases hf : mid.awaitingFlush <;> cases ho : mid.outcome <;> cases hp : mid.combat.isInProgress <;>
          simp only [Driver.checkInput, hf, ho, hp] <;> decide
      simp [CombatDecision.submit, admitted] at step
      exact ⟨pid, mid, next, root, cut, ready.1, ready.2.1, ready.2.2, admitted, step, played⟩

/-- The search's final state isn't trusted: for every budget a reported win
    is a certificate checked from the original driver, not a search leaf. -/
theorem combat_search_sound (d final : Driver) (env : EffectEnv) (limits : Limits)
    (xs : List ExpeditionCombatInput) (stats : Stats)
    (ok : search d env limits = .ok (.won xs final stats)) :
    check d env xs = .ok final ∧ final.outcome = .victory := by
  conv at ok => lhs; whnf
  split at ok
  · contradiction
  split at ok
  · cases ok
  split at ok
  · contradiction
  rename_i checked
  cases ok
  exact ⟨checked, (combat_check_victory _ _ _ _ checked).2.2.1⟩

/-- Beam ranking and tactical pruning are outside the trusted path. In
    particular a candidate retained when the budget runs out still has to
    reproduce the exact returned state from the original boundary. -/
theorem combat_plan_sound (d final : Driver) (env : EffectEnv) (limits : Limits)
    (xs : List ExpeditionCombatInput) (stats : Stats)
    (ok : plan d env limits = .ok (.won xs final stats)) :
    check d env xs = .ok final ∧ final.outcome = .victory := by
  conv at ok => lhs; whnf
  split at ok
  · contradiction
  split at ok
  · cases ok
  split at ok
  · contradiction
  rename_i checked
  cases ok
  exact ⟨checked, (combat_check_victory _ _ _ _ checked).2.2.1⟩

end Sts2Proofs
