import Sts2Model.Run.RoomDecision

namespace Sts2Proofs

open Sts2Model.Run Sts2Model.Combat Sts2Model.Model

/-- Every displayed position addresses exactly the requested permanent
    instance in the deck visible at suspension, even for duplicate models. -/
theorem room_deck_position_sound (d : RoomSelection) (base : List CardInstance) (id i : Nat)
    (c : CardInstance) (shown : d.deckCard? base id = some (c, i)) :
    (d.eventDeck.getD base)[i]? = some c ∧ c.instanceId = id := by
  unfold RoomSelection.deckCard? at shown
  dsimp only at shown
  cases h : (d.eventDeck.getD base)[(d.eventDeck.getD base).findIdx (·.instanceId == id)]? with
  | none => simp [h] at shown
  | some found =>
    rw [h] at shown
    cases shown
    have same := List.findIdx_of_getElem?_eq_some (p := fun x : CardInstance => x.instanceId == id) h
    exact ⟨h, eq_of_beq same⟩

/-- Prefix effects can add candidates absent from the committed deck. Every
    member of the event snapshot is resolvable, independently of that deck. -/
theorem room_event_deck_complete (d : RoomSelection) (base visible : List CardInstance)
    (frozen : d.eventDeck = some visible) (c : CardInstance) (present : c ∈ visible) :
    (d.deckCard? base c.instanceId).isSome = true := by
  have lt : visible.findIdx (·.instanceId == c.instanceId) < visible.length :=
    List.findIdx_lt_length_of_exists ⟨c, present, by simp⟩
  simp [RoomSelection.deckCard?, frozen, lt]

/-- A fixed deck prompt recognizes exactly the ordered replies accepted by
    the acquisition code. When all candidates fit there is no such prompt. -/
theorem room_fixed_selection_exact (ids chosen : List Nat) (count : Nat) (d : RoomSelection)
    (shown : RoomSelection.prompt ids count count = some d) :
    count < ids.length ∧
      (d.accepts chosen = true ↔ selectDeckInstances ids count (some chosen) = .ok chosen) := by
  unfold RoomSelection.prompt at shown
  split at shown
  · contradiction
  rename_i long
  cases shown
  refine ⟨Nat.lt_of_not_ge long, ?_⟩
  by_cases size : chosen.length = count
  · simp [RoomSelection.accepts, selectDeckInstances, long, size]
  · have bad : ¬(count ≤ chosen.length ∧ chosen.length ≤ count) := by omega
    simp [RoomSelection.accepts, selectDeckInstances, long, size, bad]

/-- No reply can refer to an unrelated deck card or reuse a grid slot. An
    answer below the lower bound must be an explicit, enabled cancellation. -/
theorem room_decode_bounds (d : RoomSelection) (positions ids : List Nat)
    (ok : d.decode positions = .ok ids) :
    ((d.canCancel = true ∧ ids = []) ∨ (d.minCount ≤ ids.length ∧ ids.length ≤ d.maxCount)) ∧
    ids.eraseDups.length = ids.length ∧ ∀ id ∈ ids, id ∈ d.candidates := by
  have accepted : d.accepts ids = true := by
    unfold RoomSelection.decode at ok
    simp only [bind, Except.bind, pure, Except.pure] at ok
    split at ok <;> try contradiction
    split at ok <;> try contradiction
    cases ok
    assumption
  simpa [RoomSelection.accepts, List.all_eq_true, and_assoc] using accepted

/-- Every actual successor has a matching live offer at the submitting seat,
    including the bound page, purchase price, and validated card selection. -/
theorem room_success_was_offered (run next : PartyRun) (env : EffectEnv) (hooks : RoomHooks)
    (slot : Nat) (action : RoomAction) (selection : Option (List Nat))
    (ok : run.applyRoom env hooks slot action selection = .ok next) :
    ∃ offers, run.roomDecisions env slot = .ok offers ∧
      ∃ d ∈ offers, d.action = action ∧ d.accepts selection = true := by
  unfold PartyRun.applyRoom at ok
  cases menu : run.roomDecisions env slot with
  | error msg => simp [PartyRun.validateRoom, menu, bind, Except.bind] at ok
  | ok offers =>
    refine ⟨offers, rfl, ?_⟩
    cases ready : offers.any (fun d => d.action == action && d.accepts selection) with
    | false => simp [PartyRun.validateRoom, menu, ready, bind, Except.bind, throw, MonadExcept.throw] at ok
    | true => simpa only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq] using ready

/-- A single seat cannot submit a map vote, a shared event, or a chest
    ballot on behalf of teammates, even with a valid local selector. -/
theorem room_multiplayer_requires_ballot (run : PartyRun) (env : EffectEnv) (hooks : RoomHooks)
    (slot : Nat) (action : RoomAction) (selection : Option (List Nat)) (many : run.seats.length > 1)
    (vote : (match action with | .map _ | .event _ _ _ _ true | .treasure _ => True | _ => False)) :
    (run.applyRoom env hooks slot action selection).isOk = false := by
  have count : run.seats.length ≠ 1 := by omega
  unfold PartyRun.applyRoom PartyRun.validateRoom
  cases menu : run.roomDecisions env slot with
  | error msg => rfl
  | ok offers =>
    cases ready : offers.any (fun d => d.action == action && d.accepts selection) with
    | false => simp [bind, Except.bind, ready]; rfl
    | true =>
      simp only [bind, Except.bind, ready, ite_true]
      cases action <;> try contradiction
      case' event shared => cases shared <;> try contradiction
      all_goals simp [count]; rfl

end Sts2Proofs
