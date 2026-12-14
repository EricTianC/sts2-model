import Sts2Model.Run.PartyCombat

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

/-- No seat can advance the act while a peer is still choosing rewards. -/
theorem party_rewards_block_transition (r : PartyRun) (seat : PartySeat)
    (member : seat ∈ r.seats) (waiting : seat.progress.phase = .rewards) :
    r.allAt .nextAct = false ∧ r.allAt .map = false ∧ r.allAt .finalEvent = false := by
  have block (phase : ExpeditionPhase) (hne : ExpeditionPhase.rewards ≠ phase) :
      r.allAt phase = false := by
    apply Bool.eq_false_iff.mpr
    intro h
    have h' := h
    unfold PartyRun.allAt at h'
    rw [Bool.and_eq_true] at h'
    have ready := List.all_eq_true.mp h'.2 seat member
    exact hne (waiting.symm.trans (eq_of_beq ready))
  exact ⟨block _ (by decide), block _ (by decide), block _ (by decide)⟩

/-- Successful combat writeback cannot rewind the map, chests or upfront
    draws, and takes targeting from the completed fight rather than the run. -/
theorem party_combat_streams (before after : RunRngSet) (cs : CombatState)
    (ok : Expedition.combatRngs before cs = .ok after) :
    after.upfront = before.upfront ∧ after.unknownMap = before.unknownMap ∧
    after.treasureRoomRelics = before.treasureRoomRelics ∧ after.combatTargets = cs.rng ∧
    some after.shuffle = cs.shuffleRng ∧ some after.niche = cs.nicheRng := by
  unfold Expedition.combatRngs at ok
  repeat' (first | split at ok | (simp only [throw, MonadExcept.throw, reduceCtorEq] at ok; done))
  simp only [pure, Except.pure, Except.ok.injEq] at ok
  subst_vars
  simp_all

/-- Updating one personal view cannot change another player's gold, deck,
    potion slots, accumulated odds or pending selections. -/
theorem party_other_seat_unchanged (r next : PartyRun) (s : Expedition) (i j : Nat)
    (hne : i ≠ j) (ok : r.updateSeat i s = .ok next) :
    next.seats[j]? = r.seats[j]? ∧ next.nav.runState.players[j]? = r.nav.runState.players[j]? := by
  unfold PartyRun.updateSeat at ok
  split at ok <;> try contradiction
  split at ok <;> try contradiction
  simp only [bind, Except.bind, pure, Except.pure] at ok
  split at ok <;> try contradiction
  cases ok
  simp [hne]

end Sts2Proofs
