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

/-- The same populated reward has two interfaces. A failed interactive
    attempt leaves it pending; a strict claim must explain the failure. -/
theorem full_potion_preserves_reward (env : Sts2Model.Combat.EffectEnv) (s : Expedition) (r : ExpeditionReward)
    (i j : Nat) (mid : ModelId) (p : Player) (phase : s.phase = .rewards) (found : s.rewards[i]? = some r)
    (offer : r.select j = .ok (.potion mid)) (owner : s.singlePlayer = .ok p)
    (full : s.procure env p mid = .ok .tooFull) :
    s.step env (.selectPotion i j) = .ok s ∧ s.step env (.claimPotion i j) = .error "potion inventory is full" := by
  simp [Expedition.step, phase, Expedition.claimPotion, Expedition.rewardAt, found, offer, owner, full,
    Expedition.PotionProcurement.require, bind, Except.bind, pure, Except.pure]

/-- A prohibition, unlike a full inventory, resolves the offer without
    changing the persistent player or any stream. -/
theorem prohibited_potion_resolves_reward (env : Sts2Model.Combat.EffectEnv) (s : Expedition) (r : ExpeditionReward)
    (i j : Nat) (mid : ModelId) (p : Player) (phase : s.phase = .rewards) (found : s.rewards[i]? = some r)
    (offer : r.select j = .ok (.potion mid)) (owner : s.singlePlayer = .ok p)
    (blocked : s.procure env p mid = .ok .notAllowed) :
    s.step env (.selectPotion i j) = .ok { s with rewards := s.rewards.set i (r.setStatus (.claimed j none)) } ∧
      s.step env (.claimPotion i j) = .error "potion procurement not allowed" := by
  simp [Expedition.step, phase, Expedition.claimPotion, Expedition.rewardAt, found, offer, owner, blocked,
    Expedition.settle, Expedition.PotionProcurement.require, bind, Except.bind, pure, Except.pure]

/-- Accepting a grid reply requires exactly the current counter. Reopening
    the saved room forgets that reservation and nothing in the world. -/
theorem party_reservation_scope (r next : PartyRun) (slot choice : Nat) (p : Player)
    (owner : r.nav.runState.players[slot]? = some p) (ok : r.reserveChoice slot choice = .ok next) :
    choice = r.choiceSync.getChoiceId p.playerId ∧
    next.choiceSync = (r.choiceSync.reserveChoiceId p.playerId).1 ∧ next.newSession = r.newSession := by
  unfold PartyRun.reserveChoice at ok
  rw [owner] at ok
  simp only [bind, Except.bind, pure, Except.pure, Sts2Model.Multiplayer.PlayerChoiceSynchronizer.reserveChoiceId] at ok
  split at ok <;> try contradiction
  cases ok
  simp_all [PartyRun.newSession, Sts2Model.Multiplayer.PlayerChoiceSynchronizer.reserveChoiceId]

/-- Seat effects write back world data, never session counters. Therefore
    the same legal update is still legal after restoring a saved room. -/
theorem party_session_commutes_with_update (r next : PartyRun) (s : Expedition) (i : Nat)
    (seed : s.nav.runState.runSeed = r.nav.runState.runSeed) (ok : r.updateSeat i s = .ok next) :
    r.newSession.updateSeat i s = .ok next.newSession := by
  unfold PartyRun.updateSeat at ok ⊢
  simp only [PartyRun.newSession]
  split at ok <;> try contradiction
  split at ok <;> try contradiction
  simp only [bind, Except.bind, pure, Except.pure] at ok
  split at ok <;> try contradiction
  cases ok
  simp_all [pure, Except.pure]

end Sts2Proofs
