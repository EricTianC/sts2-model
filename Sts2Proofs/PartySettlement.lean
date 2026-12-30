import Sts2Model.Run.PartyCombat
import Sts2Model.Run.PartyTreasure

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

/-- Loading a saved room on both sides of a seat update forgets only
    session-local counters and the transient status of its carried relics. -/
theorem party_session_commutes_with_update (r next : PartyRun) (s : Expedition) (i : Nat)
    (seed : s.nav.runState.runSeed = r.nav.runState.runSeed) (ok : r.updateSeat i s = .ok next) :
    r.newSession.updateSeat i { s with nav.runState.players := s.nav.runState.players.map Player.reloadRelics } =
      .ok next.newSession := by
  unfold PartyRun.updateSeat at ok ⊢
  simp only [PartyRun.newSession]
  split at ok <;> try contradiction
  split at ok <;> try contradiction
  simp only [bind, Except.bind, pure, Except.pure] at ok
  split at ok <;> try contradiction
  cases ok
  simp_all [pure, Except.pure, List.getElem?_map, List.map_set, Player.reloadRelics]

/-- A personal chest opening never pays or completes another player's quest. -/
theorem party_treasure_other_seat (r next : PartyRun) (env : Sts2Model.Combat.EffectEnv) (i j : Nat)
    (hne : i ≠ j) (ok : r.openTreasureAt env i = .ok next) :
    next.seats[j]? = r.seats[j]? ∧ next.nav.runState.players[j]? = r.nav.runState.players[j]? := by
  unfold PartyRun.openTreasureAt at ok
  cases hs : r.atSeat i with
  | error _ => simp [hs, bind, Except.bind] at ok
  | ok s =>
    cases ho : s.step env .openTreasureChest with
    | error _ => simp [hs, ho, bind, Except.bind] at ok
    | ok opened =>
      simp only [hs, ho, bind, Except.bind] at ok
      exact party_other_seat_unchanged r next opened i j hne ok

/-- A local vote in a mixed-phase party cannot consume a map draw or move. -/
theorem party_map_vote_waits (r next : PartyRun) (reg : Sts2Model.Hook.RunRelicRegistry)
    (votes : List MapCoord) (coord : MapCoord) (ok : r.resolveMapVote reg votes = .ok (coord, next)) :
    r.allAt .map = true ∧ votes.length = r.seats.length := by
  unfold PartyRun.resolveMapVote at ok
  by_cases h : r.allAt .map = true
  · refine ⟨h, ?_⟩
    apply Classical.byContradiction
    intro hn
    simp [h, hn, bind, Except.bind, throw, MonadExcept.throw] at ok
  · simp [h, bind, Except.bind, throw, MonadExcept.throw] at ok

/-- A second recreation from the same saved world cannot change it again. -/
theorem party_reload_idempotent (r : PartyRun) : r.newSession.newSession = r.newSession := by
  simp [PartyRun.newSession, List.map_map, Function.comp_def, Player.reloadRelics]

/-- No lost items, repeated pickups or reset counters, including for non-host seats. -/
theorem party_reload_keeps_item (r : PartyRun) (i j : Nat) (p : Player) (item : RelicInstance)
    (owner : r.nav.runState.players[i]? = some p) (slot : p.relics[j]? = some item) :
    (r.newSession.nav.runState.players[i]?.bind fun q => q.relics[j]?) =
      some { item with disabledUntilReload := false } := by
  simp [PartyRun.newSession, List.getElem?_map, owner, Player.reloadRelics, slot]

/-- A replaced or entirely non-card reward set cannot tick any combat offer counter. -/
theorem combat_offer_without_cards (reg : Sts2Model.Hook.RunRelicRegistry) (p : Player)
    (rows : List ExpeditionReward) (h : ∀ row ∈ rows, Expedition.isCardReward row = false) :
    Expedition.countCombatOffer reg p rows = p.relics := by
  have no : rows.any Expedition.isCardReward = false := by
    simpa [List.any_eq_false] using h
  simp [Expedition.countCombatOffer, no]

/-- A second card row or an extra linked reward cannot advance a relic twice. -/
theorem combat_offer_once (reg : Sts2Model.Hook.RunRelicRegistry) (p : Player)
    (rows : List ExpeditionReward) (r : ExpeditionReward) (extra : List ExpeditionReward)
    (h : r ∈ rows) (card : Expedition.isCardReward r = true) :
    Expedition.countCombatOffer reg p (rows ++ extra) = Expedition.countCombatOffer reg p rows := by
  have yes : rows.any Expedition.isCardReward = true := List.any_eq_true.mpr ⟨r, h, card⟩
  simp [Expedition.countCombatOffer, List.any_append, yes]

/-- Vintage preserves row count and consumes exactly one draw per replaced
    card menu, including when the requested rarity is absent from the bag. -/
theorem vintage_draws (s : Expedition) (common : RelicGrabBag) (bag : Option RelicGrabBag) (rng : Rng)
    (rows : List ExpeditionReward) :
    (s.vintageRewards common bag rng rows).1.length = rows.length ∧
    (s.vintageRewards common bag rng rows).2.2.2.counter =
      rng.counter + rows.countP Expedition.isCardReward := by
  induction rows generalizing common bag rng with
  | nil => simp [Expedition.vintageRewards]
  | cons row rows ih =>
    have draw : (s.pullRewardRelic common bag rng).2.2.2.counter = rng.counter + 1 := by
      simp [Expedition.pullRewardRelic, CardRarityOddsF32.nextFloat, Rng.nextDouble]
    cases hit : Expedition.isCardReward row <;> simp [Expedition.vintageRewards, hit, ih, draw]
    omega

/-- Neither a linked set nor a special card is a top-level CardReward.
    A completed replacement pass cannot tick any card-offer counter. -/
theorem vintage_no_offer (reg : Sts2Model.Hook.RunRelicRegistry) (p : Player) (s : Expedition)
    (common : RelicGrabBag) (bag : Option RelicGrabBag) (rng : Rng) (rows : List ExpeditionReward) :
    Expedition.countCombatOffer reg p (s.vintageRewards common bag rng rows).1 = p.relics := by
  apply combat_offer_without_cards
  induction rows generalizing common bag rng with
  | nil => simp [Expedition.vintageRewards]
  | cons row rows ih =>
    intro other member
    rw [Expedition.vintageRewards] at member
    split at member
    · rcases List.mem_cons.mp member with eq | rest
      · subst other
        simp [Expedition.isCardReward]
      · exact ih _ _ _ _ rest
    · rename_i kept
      rcases List.mem_cons.mp member with eq | rest
      · subst other
        exact Bool.eq_false_iff.mpr kept
      · exact ih _ _ _ _ rest

end Sts2Proofs
