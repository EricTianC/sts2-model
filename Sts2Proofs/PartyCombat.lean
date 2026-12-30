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

/-- Finishing a nested effect cannot strip its owner's cards while any
    enclosing effect for that same seat is still running. -/
theorem party_nested_effect_keeps_cards (cs : CombatState) (pid : PlayerId)
    (outer : pid ∈ cs.cardOrPotionOwners) :
    endCardOrPotionEffect (cs.beginCardOrPotionEffect pid) pid = cs := by
  simp only [endCardOrPotionEffect, CombatState.beginCardOrPotionEffect, List.erase_cons_head]
  split
  · simp [removeDeadPlayerCards, outer]
  · rfl

/-- At the outermost return, a dead owner's cards leave even if another seat
    is suspended. All other combat resources keep their post-effect values. -/
theorem party_outer_effect_removes_only_cards (cs : CombatState) (p : Player)
    (mem : p ∈ cs.players) (dead : cs.playerIsDead p.playerId = true)
    (live : continuesAfterPlayerDeath cs = true) (last : p.playerId ∉ cs.cardOrPotionOwners) :
    { p with combatState := p.combatState.map fun pcs => { pcs with piles := {} } } ∈
      (endCardOrPotionEffect (cs.beginCardOrPotionEffect p.playerId) p.playerId).players := by
  have died : (cs.beginCardOrPotionEffect p.playerId).playerIsDead p.playerId = true := dead
  have ongoing : continuesAfterPlayerDeath (cs.beginCardOrPotionEffect p.playerId) = true := live
  simp only [endCardOrPotionEffect, died, ongoing, Bool.and_self, ↓reduceIte]
  simp only [CombatState.beginCardOrPotionEffect, List.erase_cons_head, removeDeadPlayerCards,
    List.contains_iff_mem, last, ↓reduceIte, CombatState.updatePlayer]
  exact List.mem_map.mpr ⟨p, mem, by simp⟩

/-- Handling death cannot change the hand, items or resources of any other player. -/
theorem party_partial_death_keeps_peer (cs : CombatState) (pid : PlayerId)
    (reg : Sts2Model.Hook.BehaviorRegistry) (subs : List (ModId × ModelId))
    (peer : Player) (mem : peer ∈ cs.players) (other : peer.playerId ≠ pid) :
    peer ∈ (handlePlayerDeath cs reg pid subs).players := by
  have keep (s : CombatState) (f : Player → Player) (h : peer ∈ s.players) :
      peer ∈ (s.updatePlayer pid f).players :=
    List.mem_map.mpr ⟨peer, h, by simp [other]⟩
  have piles : peer ∈ (removeDeadPlayerCards cs pid).players := by
    unfold removeDeadPlayerCards
    split
    · exact mem
    · exact keep _ _ mem
  unfold handlePlayerDeath
  split
  · exact mem
  · dsimp only
    split
    · exact piles
    · split
      · split <;> exact keep _ _ piles
      · exact keep _ _ piles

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

/-- The automatic readiness batch reserves exactly one fresh ID per roster
    position, independent of who was alive or had a playable turn. -/
theorem driver_enemy_ready_id_range (d : Driver) (h : d.awaitingFlush = true) (id : Nat) :
    d.queues.nextActionId ≤ id ∧ id < d.enemyReadyQueues.nextActionId ↔
      ∃ slot : Fin d.combat.players.length, id = d.queues.nextActionId + slot.val := by
  simp only [Driver.enemyReadyQueues, h, ↓reduceIte]
  constructor
  · intro bounds
    exact ⟨⟨id - d.queues.nextActionId, by omega⟩, (Nat.add_sub_of_le bounds.1).symm⟩
  · rintro ⟨slot, rfl⟩
    omega

/-- Outside the flush barrier no readiness batch can consume an ID, even
    when everyone has ended their turn but a post-play choice is pending. -/
theorem driver_before_flush_preserves_queue (d : Driver) (h : d.awaitingFlush = false) :
    d.enemyReadyQueues = d.queues := by
  simp [Driver.enemyReadyQueues, h]

/-- A remote selection allocates exactly one fresh hook and action. Even
    an empty pile consumes the latter again on automatic resumption. -/
theorem party_choice_hook_ids (qs q : ActionQueueSet) (pid : PlayerId) (kind : GameActionType) (id : Nat)
    (h : enqueueChoiceHook qs pid kind = .ok (q, id)) :
    id = qs.nextActionId ∧ q.nextActionId = id + 1 ∧ q.nextHookId = qs.nextHookId + 1 := by
  have step : ∀ a : ActionQueueSet × Nat × Bool,
      qs.enqueue pid kind false false (.hookAction qs.nextHookId) = a →
      a.2.1 = qs.nextActionId ∧ a.1.nextActionId = qs.nextActionId + 1 := by
    rintro _ rfl
    unfold ActionQueueSet.enqueue
    dsimp only
    split <;> exact ⟨rfl, rfl⟩
  unfold enqueueChoiceHook at h
  generalize he : qs.enqueue pid kind false false (.hookAction qs.nextHookId) = a at h
  obtain ⟨q', id', ok⟩ := a
  specialize step _ he
  cases ok with
  | false => contradiction
  | true =>
    change Except.ok (_, id') = Except.ok (q, id) at h
    injection h with pairs
    cases pairs
    exact ⟨step.1, step.2.trans (congrArg (· + 1) step.1.symm), rfl⟩

/-- Opening the next branch refreshes only the candidate pile. It cannot
    transfer the reservation or let a different seat answer the prompt. -/
theorem party_choice_hook_owner (p : PendingCardChoice) (cs : CombatState) (pid : PlayerId)
    (cid : Nat) (answer : ChoiceResult) (h : (p.openHook cs).accepts cs pid cid answer = true) :
    pid = p.chooser ∧ cid = p.choiceId := by
  simp [PendingCardChoice.accepts, PendingCardChoice.openHook] at h
  grind

/-- An action resumed immediately or buffered for later always gets a new ID. -/
theorem party_resume_fresh (qs : ActionQueueSet) (old : Nat) (h : old < qs.nextActionId) :
    old < (qs.resumeAction old).2 ∧
      (qs.resumeAction old).2 < (qs.resumeAction old).1.nextActionId := by
  unfold ActionQueueSet.resumeAction
  dsimp only
  split <;> simp [h]

/-- Resuming a selector consumes exactly one action ID, not a second hook ID. -/
theorem party_resume_one_action (qs : ActionQueueSet) (old : Nat) :
    (qs.resumeAction old).2 = qs.nextActionId ∧
    (qs.resumeAction old).1.nextActionId = qs.nextActionId + 1 ∧
    (qs.resumeAction old).1.nextHookId = qs.nextHookId := by
  unfold ActionQueueSet.resumeAction
  dsimp only
  split <;> simp

/-- With at most the required number of discard candidates, including zero,
    the reserved selection succeeds without an answer or a second reservation. -/
theorem party_forced_discard (p : PendingCardChoice) (cs : CombatState)
    (sync : PlayerChoiceSynchronizer) (stream : ChoiceStream)
    (hand : p.action = .discardHand) (fixed : p.minimum = p.maximum)
    (few : p.candidates.length ≤ p.minimum)
    (present : p.candidates.all
      ((p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs p.chooser).contains ·) = true) :
    p.automatic = true ∧ p.selection cs stream sync = .ok (p.candidates, stream, sync) := by
  have auto : p.automatic = true := by
    simp [PendingCardChoice.automatic, hand, automaticCardChoice, ← fixed, few]
  refine ⟨auto, ?_⟩
  simp only [PendingCardChoice.selection, auto, present, ↓reduceIte]
  rfl

/-- An automatic resume reuses the original candidate identities and cannot consume
    any queued answer (including one for another seat or a later reservation). -/
theorem automatic_resume_preserves_stream (p : PendingCardChoice) (cs : CombatState)
    (stream : ChoiceStream) (ha : p.automatic = true) (ids : List CardInstanceId) (tail : ChoiceStream)
    (sync next : PlayerChoiceSynchronizer) (h : p.selection cs stream sync = .ok (ids, tail, next)) :
    ids = p.candidates ∧ tail = stream ∧ next = sync := by
  unfold PendingCardChoice.selection at h
  simp only [ha, ↓reduceIte] at h
  split at h <;> cases h <;> simp

/-- A replay answer logged on receipt selects the original power offer by index
    and consumes the input without a second log entry or cursor advance. -/
theorem replay_power_choice_once (p : PendingCardChoice) (cs : CombatState)
    (sync : PlayerChoiceSynchronizer) (offers : List (CardInstance × PowerInstance × Nat))
    (idx : Nat) (offer : CardInstance × PowerInstance × Nat)
    (ha : p.action = .choosePower offers) (valid : offers[idx]? = some offer)
    (received : sync.recordedChoices.find? (fun (pid, id, _) => pid == p.chooser && id == p.choiceId) =
      some (p.chooser, p.choiceId, .index idx)) :
    p.selection cs [(p.chooser, p.choiceId, .index idx)] sync = .ok ([offer.1.instanceId], [], sync) := by
  simp [PendingCardChoice.selection, PendingCardChoice.automatic, ha,
    PlayerChoiceSynchronizer.consumeFromStream, valid, received]
  rfl

/-- A queued automatic pick excludes both a player answer and either flush path. -/
theorem automatic_hook_blocks_answer_and_flush (d : Driver) (id : Nat) (p : PendingCardChoice)
    (h : (id, p) ∈ d.pending) (ha : p.automatic = true) :
    d.canFlush = false ∧ d.postPlayComplete = false ∧
      ∀ pid slot result, p.accepts d.combat pid slot result = false := by
  obtain ⟨left, right⟩ := driver_paused_blocks_both d id p h
  exact ⟨left, right, by intros; simp [PendingCardChoice.accepts, ha]⟩

end Sts2Proofs
