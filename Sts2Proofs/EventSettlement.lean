import Sts2Model.Run.Expedition

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Run

/-- Once lethal damage has deactivated the owner's hooks, a positive decimal
    award adds exactly its truncated value. All other writes of the hit,
    including the defeat phase and any changes to the inventory, survive. -/
theorem event_lethal_gold (env : EffectEnv) (s hit : Expedition) (rng : Rng)
    (loss : Nat) (props : ValueProp) (gold : Dec) (p : Player)
    (live : s.currentHp ≠ 0)
    (damage : Expedition.applyEventEffect env s rng none (.dealDamage loss props) = .ok (hit, rng, false))
    (dead : hit.currentHp = 0) (owner : hit.singlePlayer = .ok p)
    (inactive : p.isActiveForHooks = false) (positive : Dec.zero < gold) :
    Expedition.applyEventEffects env s rng none [.dealDamage loss props, .gainGoldDec gold] =
      .ok ({ hit with nav.runState.gold := hit.nav.runState.gold + gold.truncate.toNat }, rng) := by
  rw [Expedition.applyEventEffects]
  simp [live, damage, bind, Except.bind]
  simp [Expedition.applyEventEffects, Expedition.applyEventEffects.enchantment, Expedition.applyEventEffect,
    owner, dead, applyRunGoldGainDec, inactive, positive, bind, Except.bind, pure, Except.pure]
  rw [← dead]

/-- A command's explicit return skips *every* suffix, even when a death
    preventer has left the owner alive (Tablet of Truth). -/
theorem event_return_skips_suffix (env : EffectEnv) (s after : Expedition) (rng next : Rng)
    (selected : Option (List CardInstanceId)) (command : EventEffect) (rest : List EventEffect)
    (live : s.currentHp ≠ 0)
    (stop : Expedition.applyEventEffect env s rng selected command = .ok (after, next, true)) :
    Expedition.applyEventEffects env s rng selected (command :: rest) = .ok (after, next) := by
  rw [Expedition.applyEventEffects]
  simp [live, stop, bind, Except.bind, pure, Except.pure]

/-- A terminal callback commits its exact result, regardless of the page,
    reward continuation or combat the option would normally launch. -/
theorem event_terminal_commit (env : EffectEnv) (s after : Expedition) (slot : Nat)
    (selected : Option (List CardInstanceId)) (page : Expedition.EventPage) (opt : EventOptionSpec)
    (next : Rng) (outcome : ExpeditionOutcome)
    (openPage : s.eventPage env = .ok page) (available : page.unlocked slot = .ok opt)
    (resolved : Expedition.applyEventEffects env s page.rng selected opt.effects = .ok (after, next))
    (ended : after.phase = .terminal outcome) :
    Expedition.chooseEventOptionStep env s slot selected = .ok after := by
  simp [Expedition.chooseEventOptionStep, openPage, available, resolved, ended,
    bind, Except.bind, pure, Except.pure]

/-- OfferCustom suspends an event. A queued completion is not permission to
    discard a different potion, irrespective of the pending card choice. -/
theorem event_potion_lock_during_reward (env : EffectEnv) (s : Expedition) (id : String)
    (phase : s.phase = .rewards) (resumeEv : s.resumeEvent = some (.settled id))
    (locked : (env.eventSpec id).any (·.locksPotions) = true) :
    s.canDiscardPotion env = false := by
  simp [Expedition.canDiscardPotion, phase, resumeEv, locked]

/-- UI admission must protect charges even though CellClicked itself would
    spend one before discovering that this center is clear. -/
theorem sphere_cleared_no_successor (env : EffectEnv) (s after : Expedition)
    (game : CrystalSphereState) (id : String) (x y : Nat)
    (phase : s.phase = .crystalSphere game id) (cleared : game.isHidden x y = false) :
    s.step env (.crystalSphereClick x y) ≠ .ok after := by
  simp [Expedition.step, phase, cleared, bind, Except.bind, throw, MonadExcept.throw]

/-- The losing seat keeps the actual creature's block and HP. The shared RNG
    commit already happened once, before iterating over players. -/
theorem party_loss_projection (env : EffectEnv) (s after : Expedition) (cs : CombatState)
    (owner p : Player) (c : Creature) (party : s.partyControlled = true)
    (original : s.singlePlayer = .ok owner) (actor : cs.findPlayer owner.playerId = some p)
    (body : cs.findCreature owner.creatureId = some c)
    (accepted : Expedition.acceptCombat env s cs .defeat = .ok after) :
    after.phase = .terminal .defeat ∧ after.currentHp = c.currentHp ∧ after.block = c.block ∧
    after.battle = none ∧ after.rewards = [] ∧ after.nav.runState.rngSet = s.nav.runState.rngSet := by
  simp [Expedition.acceptCombat, original, actor, body, party, bind, Except.bind,
    pure, Except.pure] at accepted
  subst after
  simp

/-- A loss in a child combat cannot resume the event or consume a reward roll. -/
theorem lost_child_combat_no_resume (env : EffectEnv) (s : Expedition)
    (lost : s.phase = .terminal .defeat) :
    Expedition.settleResumedEventCombat env s = .ok s := by
  simp [Expedition.settleResumedEventCombat, lost, pure, Except.pure]
end Sts2Proofs
