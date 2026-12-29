import Sts2Model.Content.Modifiers.Daily

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Run

/-- No missing slots, and even a repetition comes from the actual character roster. -/
theorem dailyCharacters_roster (rng : Rng) (n : Nat) :
    (dailyCharacters rng n).length = n ∧
    ∀ id ∈ dailyCharacters rng n, id ∈ modifierCharacters := by
  induction n generalizing rng with
  | zero => simp [dailyCharacters]
  | succ n ih =>
    obtain ⟨hlen, hmem⟩ := ih (rng.nextInt modifierCharacters.length).2
    rw [dailyCharacters]
    constructor
    · exact congrArg Nat.succ hlen
    · intro id hid
      rcases List.mem_cons.mp hid with rfl | ht
      · exact List.getElem_mem _
      · exact hmem id ht

/-- A later arrival cannot change the rolls for earlier positions. In particular
    the player count belongs in the run seed, not in the character stream. -/
theorem dailyCharacters_take (rng : Rng) (k n : Nat) (le : k ≤ n) :
    (dailyCharacters rng n).take k = dailyCharacters rng k := by
  induction k generalizing n rng with
  | zero => simp [dailyCharacters]
  | succ k ih =>
    cases n with
    | zero => contradiction
    | succ n =>
      rw [dailyCharacters, List.take_succ_cons, dailyCharacters,
        ih _ n (Nat.le_of_succ_le_succ le)]

/-- The additional CharacterCards draw never displaces the final bad modifier. -/
theorem pick2Good1Bad_count {rng next : Rng} {excluded : List ModelId}
    {picked : List ModifierSelection} (h : pick2Good1Bad rng excluded = .ok (picked, next)) :
    picked.length = 3 ∧ ∃ id ∈ badModifiers, picked[2]? = some ⟨id, none⟩ := by
  have fromBad (stream : Rng) (id : ModelId) (rest : Rng)
      (draw : stream.nextItem badModifiers = (some id, rest)) : id ∈ badModifiers :=
    List.mem_of_getElem? (i := (stream.nextInt badModifiers.length).1) (congrArg Prod.fst draw)
  simp only [pick2Good1Bad, bind, Except.bind] at h
  split at h <;> try contradiction
  split at h <;> try contradiction
  split at h <;> try contradiction
  rename_i draw
  cases h
  exact ⟨rfl, _, fromBad _ _ _ draw, rfl⟩

/-- Validation neither silently drops choices nor introduces any, and returns
    at most one mutually exclusive deck replacement, in menu order. -/
theorem validateCustomModifiers_admission {xs selected : List ModifierSelection}
    (h : validateCustomModifiers xs = .ok selected) :
    selected.Perm xs ∧ selected.Sublist customModifierOptions ∧
    (selected.filter fun x => deckReplacementModifiers.contains x.id).length ≤ 1 := by
  unfold validateCustomModifiers at h
  split at h <;> try contradiction
  rename_i valid
  split at h <;> try contradiction
  rename_i unique
  split at h <;> try contradiction
  rename_i exclusive
  cases h
  have sub : (customModifierOptions.filter xs.contains).Sublist customModifierOptions :=
    List.filter_sublist
  have perm : (customModifierOptions.filter xs.contains).Perm xs := by
    apply (List.perm_ext_iff_of_nodup (sub.nodup customModifierOptions_nodup)
      (Decidable.of_not_not unique)).mpr
    simp only [Bool.not_eq_true, Bool.not_eq_false', List.all_eq_true, List.contains_iff_mem] at valid
    intro a
    rw [List.mem_filter, List.contains_iff_mem]
    exact ⟨And.right, fun ha => ⟨valid a ha, ha⟩⟩
  refine ⟨perm, sub, ?_⟩
  rw [(perm.filter _).length_eq]
  exact Nat.le_of_not_lt exclusive

end Sts2Proofs
