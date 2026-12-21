import Sts2Model.Run.PartyCombat

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Command Sts2Model.Combat
open Sts2Model.Run Sts2Model.Multiplayer

/-- Neither player block nor unpowered block depends on the multiplayer act. -/
theorem party_block_unscaled (cs : CombatState) (c : Creature) (props : ValueProp)
    (h : c.side ≠ .enemy ∨ props.isPoweredCardOrMonsterMoveBlock = false) :
    cs.blockScale c props = Dec.one := by
  rcases h with h | h <;> simp [CombatState.blockScale, h]

/-- For three or more seats the powered enemy block and HP multipliers coincide. -/
theorem party_block_matches_hp (cs : CombatState) (c : Creature) (props : ValueProp)
    (h : c.side = .enemy) (hp : props.isPoweredCardOrMonsterMoveBlock = true)
    (hn : 2 < cs.players.length) :
    cs.blockScale c props = CombatState.enemyScale cs.players.length cs.actIndex cs.roomType := by
  simp [CombatState.blockScale, h, hp, Nat.not_le.mpr hn]

/-- A non-enemy never receives multiplayer power multipliers, even if the model
    has a special scaling override. -/
theorem party_ally_power (cs : CombatState) (c : Creature) (mid : ModelId) (amt : Dec)
    (h : c.side ≠ .enemy) : initialPowerAmount cs c mid amt = amt := by
  simp [initialPowerAmount, h]

/-- Only living participants can delay the next side. Extra turns need no
    vote from seats outside the current cohort. -/
theorem party_waiting_iff (cs : CombatState) :
    cs.players.any (Driver.waitingFor cs) = false ↔
    ∀ p ∈ cs.players, cs.takesPlayerTurn p.playerId = true →
      (cs.findCreature p.creatureId).any Creature.isAlive = true →
      Driver.ready cs p.playerId = true := by
  simp [Driver.waitingFor, List.any_eq_false]

/-- Downed seats do not block flush, but an unanswered choice always does. -/
theorem driver_flush_iff (d : Driver) :
    d.canFlush = true ↔ d.outcome = .ongoing ∧ d.awaitingFlush = false ∧ d.pending = [] ∧
      ∀ p ∈ d.combat.players, d.combat.takesPlayerTurn p.playerId = true →
        (d.combat.findCreature p.creatureId).any Creature.isAlive = true →
        Driver.ready d.combat p.playerId = true := by
  rw [← party_waiting_iff]
  simp [Driver.canFlush, and_assoc]

/-- Once the last ready seat has crossed the barrier, no new player command
    can enter or re-run auto-post-play before the enemy advance. -/
theorem driver_flush_excludes_input (d : Driver) (h : d.awaitingFlush = true) :
    d.canFlush = false ∧ ∀ u, d.checkInput ≠ .ok u := by
  constructor
  · simp [Driver.canFlush, h]
  · intro u
    unfold Driver.checkInput
    rw [h]
    intro eq
    cases eq

/-- The only difference between starting the post-play barrier and joining
    it is a live seat whose ready vote was undone by the selector. -/
theorem driver_post_join_without_vote (d : Driver) :
    d.postPlayComplete = true ∧ d.canFlush = false ↔
    d.outcome = .ongoing ∧ d.pending = [] ∧ d.awaitingFlush = false ∧
      ∃ p ∈ d.combat.players, Driver.waitingFor d.combat p = true := by
  by_cases h : d.outcome = .ongoing <;>
    by_cases hp : d.pending = [] <;>
    cases hf : d.awaitingFlush <;>
    simp [Driver.postPlayComplete, Driver.canFlush, h, hp, hf]

/-- A paused action (even one owned by another player) excludes both
    starting a new end phase and completing the existing one. -/
theorem driver_paused_blocks_both (d : Driver) (id : Nat) (choice : PendingCardChoice)
    (h : (id, choice) ∈ d.pending) : d.canFlush = false ∧ d.postPlayComplete = false := by
  have ne : d.pending ≠ [] := by intro eq; simp [eq] at h
  simp [Driver.canFlush, Driver.postPlayComplete, ne]

/-- An action resumed immediately or buffered for later always gets a new ID. -/
theorem party_resume_fresh (qs : ActionQueueSet) (old : Nat) (h : old < qs.nextActionId) :
    old < (qs.resumeAction old).2 ∧
      (qs.resumeAction old).2 < (qs.resumeAction old).1.nextActionId := by
  unfold ActionQueueSet.resumeAction
  dsimp only
  split <;> simp [h]

/-- An automatic resume reuses the original candidate identities and cannot consume
    any queued answer (including one for another seat or a later reservation). -/
theorem automatic_resume_preserves_stream (p : PendingCardChoice) (cs : CombatState)
    (stream : ChoiceStream) (ha : p.automatic = true) (ids : List CardInstanceId) (tail : ChoiceStream)
    (h : p.selection cs stream = .ok (ids, tail)) : ids = p.candidates ∧ tail = stream := by
  unfold PendingCardChoice.selection at h
  simp only [ha, ↓reduceIte] at h
  split at h <;> cases h <;> simp

/-- A queued automatic pick excludes both a player answer and either flush path. -/
theorem automatic_hook_blocks_answer_and_flush (d : Driver) (id : Nat) (p : PendingCardChoice)
    (h : (id, p) ∈ d.pending) (ha : p.automatic = true) :
    d.canFlush = false ∧ d.postPlayComplete = false ∧
      ∀ pid slot result, p.accepts d.combat pid slot result = false := by
  obtain ⟨left, right⟩ := driver_paused_blocks_both d id p h
  exact ⟨left, right, by intros; simp [PendingCardChoice.accepts, ha]⟩

end Sts2Proofs
