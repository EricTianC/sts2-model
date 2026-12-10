/-
  Pure kernel-checked sorted-list and disjointness helpers.
  Used to prove `Nodup` over large model catalogs (e.g., 717 cards partitioned by pool)
  without `native_decide` and in linear kernel time.
-/
namespace Sts2Model.Core

/-- Strictly ascending ordering predicate on `List String` using `String.lt`. -/
def isStrictlySorted : List String → Bool
  | []           => true
  | [_]          => true
  | a :: b :: xs => decide (a < b) && isStrictlySorted (b :: xs)

theorem isStrictlySorted_cons_lt :
    ∀ (a : String) (xs : List String), isStrictlySorted (a :: xs) = true → ∀ x ∈ xs, a < x
  | _, [] => fun _ _ h => nomatch h
  | _, b :: tl => fun h x hx => by
      simp only [isStrictlySorted, Bool.and_eq_true, decide_eq_true_eq] at h
      cases hx with
      | head => exact h.1
      | tail _ hmem => exact Std.lt_trans h.1 (isStrictlySorted_cons_lt b tl h.2 x hmem)

theorem isStrictlySorted_implies_nodup :
    ∀ xs : List String, isStrictlySorted xs = true → xs.Nodup
  | [] => fun _ => List.nodup_nil
  | a :: xs => fun h => by
      refine List.nodup_cons.mpr ⟨?_, ?_⟩
      · intro hmem
        exact Std.lt_irrefl (isStrictlySorted_cons_lt a xs h a hmem)
      · exact isStrictlySorted_implies_nodup xs (by
          cases xs with
          | nil => rfl
          | cons b tl =>
              simp only [isStrictlySorted, Bool.and_eq_true] at h
              exact h.2)

theorem isStrictlySorted_append :
    ∀ (xs ys : List String),
      isStrictlySorted xs = true →
      isStrictlySorted ys = true →
      (∀ a b, xs.getLast? = some a → ys.head? = some b → a < b) →
      isStrictlySorted (xs ++ ys) = true
  | [], _ => fun _ hy _ => hy
  | [_], [] => fun hx _ _ => hx
  | [a], b :: _ => fun _ hy hlink => by
      simp only [List.singleton_append, isStrictlySorted, Bool.and_eq_true, decide_eq_true_eq]
      exact ⟨hlink a b rfl rfl, hy⟩
  | a :: a2 :: as, ys => fun hx hy hlink => by
      simp only [isStrictlySorted, Bool.and_eq_true] at hx
      simp only [List.cons_append, isStrictlySorted, Bool.and_eq_true]
      refine ⟨hx.1, isStrictlySorted_append (a2 :: as) ys hx.2 hy ?_⟩
      intro x y hxLast hyHead
      exact hlink x y (by simpa [List.getLast?] using hxLast) hyHead

theorem strictlySorted_join {α : Type} (xs ys : List α) (f : α → String)
    (hx : isStrictlySorted (xs.map f) = true)
    (hy : isStrictlySorted (ys.map f) = true)
    (hb : (match (xs.map f).getLast?, (ys.map f).head? with
           | some a, some b => decide (a < b)
           | _, _ => true) = true) :
    isStrictlySorted ((xs ++ ys).map f) = true := by
  rw [List.map_append]
  apply isStrictlySorted_append (xs.map f) (ys.map f) hx hy
  intro a b ha hb'
  rw [ha, hb'] at hb
  exact of_decide_eq_true hb

/-- Structural inner merge scan for `sortedDisjoint`. -/
def sortedDisjointGo (x : String) (recFn : List String → Bool) : List String → Bool
  | [] => true
  | y :: ys =>
      if x < y then recFn (y :: ys)
      else if y < x then sortedDisjointGo x recFn ys
      else false

/-- Linear-time merge scan checking two strictly sorted string lists are disjoint. -/
def sortedDisjoint : List String → List String → Bool
  | [], _ => true
  | x :: xs, ys => sortedDisjointGo x (sortedDisjoint xs) ys

private theorem sortedDisjointGo_correct (x : String) (xs : List String)
    (hx : ∀ z ∈ xs, x < z)
    (hRec : ∀ ys, isStrictlySorted ys = true → sortedDisjoint xs ys = true → ∀ a ∈ xs, a ∉ ys) :
    ∀ (ys : List String),
      isStrictlySorted ys = true →
      sortedDisjointGo x (sortedDisjoint xs) ys = true →
      ∀ a ∈ x :: xs, a ∉ ys
  | [], _, _, _, _, hay => nomatch hay
  | y :: ys, hy, hd, a, hax, hay => by
      unfold sortedDisjointGo at hd
      split at hd
      · next hxy =>
          cases hax with
          | head =>
              cases hay with
              | head => exact Std.lt_irrefl hxy
              | tail _ hy' => exact Std.lt_irrefl (Std.lt_trans hxy (isStrictlySorted_cons_lt y ys hy x hy'))
          | tail _ hx' => exact hRec (y :: ys) hy hd a hx' hay
      · next hnxy =>
          split at hd
          · next hyx =>
              have hyTail : isStrictlySorted ys = true := by
                cases ys with
                | nil => rfl
                | cons b tl => simp only [isStrictlySorted, Bool.and_eq_true] at hy; exact hy.2
              cases hay with
              | head =>
                  cases hax with
                  | head => exact Std.lt_irrefl hyx
                  | tail _ hx' => exact Std.lt_irrefl (Std.lt_trans hyx (hx y hx'))
              | tail _ hy' =>
                  exact sortedDisjointGo_correct x xs hx hRec ys hyTail hd a hax hy'
          · cases hd

theorem sortedDisjoint_correct :
    ∀ (xs ys : List String),
      isStrictlySorted xs = true →
      isStrictlySorted ys = true →
      sortedDisjoint xs ys = true →
      ∀ a ∈ xs, a ∉ ys
  | [], _, _, _, _ => fun _ h => nomatch h
  | x :: xs, ys, hx, hy, hd =>
      have hxTail : isStrictlySorted xs = true := by
        cases xs with
        | nil => rfl
        | cons b tl => simp only [isStrictlySorted, Bool.and_eq_true] at hx; exact hx.2
      sortedDisjointGo_correct x xs (isStrictlySorted_cons_lt x xs hx)
        (fun ys' hy' hd' => sortedDisjoint_correct xs ys' hxTail hy' hd') ys hy hd

/-- Pairwise boolean disjointness checker for a list of strictly sorted string lists. -/
def allPoolsSortedDisjoint : List (List String) → Bool
  | [] => true
  | p :: ps => ps.all (sortedDisjoint p) && allPoolsSortedDisjoint ps

theorem nodup_flatten_of_sortedDisjoint :
    ∀ (pools : List (List String)),
      (∀ p ∈ pools, isStrictlySorted p = true) →
      allPoolsSortedDisjoint pools = true →
      pools.flatten.Nodup
  | [], _, _ => List.nodup_nil
  | p :: ps, hSorted, hDisj => by
      simp only [allPoolsSortedDisjoint, Bool.and_eq_true, List.all_eq_true] at hDisj
      simp only [List.flatten_cons, List.nodup_append]
      have hpSorted := hSorted p (List.mem_cons_self ..)
      have hpsSorted : ∀ q ∈ ps, isStrictlySorted q = true :=
        fun q hq => hSorted q (List.mem_cons_of_mem p hq)
      refine ⟨isStrictlySorted_implies_nodup p hpSorted,
        nodup_flatten_of_sortedDisjoint ps hpsSorted hDisj.2, ?_⟩
      intro a ha b hmem hab
      subst hab
      rcases List.mem_flatten.mp hmem with ⟨q, hq, haq⟩
      exact sortedDisjoint_correct p q hpSorted (hSorted q (List.mem_cons_of_mem p hq))
        (hDisj.1 q hq) a ha haq

def StringDisjoint (xs ys : List String) : Prop :=
  ∀ a ∈ xs, a ∉ ys

theorem stringDisjoint_symm {xs ys : List String} (h : StringDisjoint xs ys) : StringDisjoint ys xs :=
  fun a hay hax => h a hax hay

@[simp] theorem stringDisjoint_append_left (xs zs ys : List String) :
    StringDisjoint (xs ++ zs) ys ↔ StringDisjoint xs ys ∧ StringDisjoint zs ys := by
  simp only [StringDisjoint, List.mem_append, or_imp, forall_and]

@[simp] theorem stringDisjoint_append_right (xs ys zs : List String) :
    StringDisjoint xs (ys ++ zs) ↔ StringDisjoint xs ys ∧ StringDisjoint xs zs := by
  constructor
  · intro h
    refine ⟨fun a ha hy => h a ha (List.mem_append.mpr (Or.inl hy)),
            fun a ha hz => h a ha (List.mem_append.mpr (Or.inr hz))⟩
  · intro h a ha hmem
    rcases List.mem_append.mp hmem with hy | hz
    · exact h.1 a ha hy
    · exact h.2 a ha hz

theorem disjoint_of_sortedDisjoint (xs ys : List String)
    (hx : isStrictlySorted xs = true) (hy : isStrictlySorted ys = true)
    (hd : sortedDisjoint xs ys = true) : StringDisjoint xs ys :=
  sortedDisjoint_correct xs ys hx hy hd

theorem disjoint_of_strictlySorted_lt (xs ys : List String)
    (hx : isStrictlySorted xs = true) (hy : isStrictlySorted ys = true)
    (hb : (match xs.getLast?, ys.head? with
           | some a, some b => decide (a < b)
           | _, _ => true) = true) : StringDisjoint xs ys := by
  have hApp : isStrictlySorted (xs ++ ys) = true := by
    apply isStrictlySorted_append xs ys hx hy
    intro a b ha hb'
    rw [ha, hb'] at hb
    exact of_decide_eq_true hb
  intro a ha hay
  exact (List.nodup_append.mp (isStrictlySorted_implies_nodup _ hApp)).2.2 a ha a hay rfl

theorem disjoint_of_strictlySorted_gt (xs ys : List String)
    (hx : isStrictlySorted xs = true) (hy : isStrictlySorted ys = true)
    (hb : (match ys.getLast?, xs.head? with
           | some a, some b => decide (a < b)
           | _, _ => true) = true) : StringDisjoint xs ys :=
  stringDisjoint_symm (disjoint_of_strictlySorted_lt ys xs hy hx hb)

theorem nodup_flatten_of_pairwise_disjoint :
    ∀ (pools : List (List String)),
      (∀ p ∈ pools, p.Nodup) →
      pools.Pairwise StringDisjoint →
      pools.flatten.Nodup
  | [], _, _ => List.nodup_nil
  | p :: ps, hNodup, hPair => by
      simp only [List.pairwise_cons] at hPair
      simp only [List.flatten_cons, List.nodup_append]
      refine ⟨hNodup p (List.mem_cons_self ..),
        nodup_flatten_of_pairwise_disjoint ps
          (fun q hq => hNodup q (List.mem_cons_of_mem p hq)) hPair.2, ?_⟩
      intro a ha b hmem hab
      subst hab
      rcases List.mem_flatten.mp hmem with ⟨q, hq, haq⟩
      exact hPair.1 q hq a ha haq

theorem mem_snd_eq_of_nodup :
    ∀ (l : List (Nat × String)), (l.map Prod.snd).Nodup →
      ∀ {p1 p2 : Nat × String}, p1 ∈ l → p2 ∈ l → p1.2 = p2.2 → p1 = p2
  | [], _, _, _, h1, _, _ => nomatch h1
  | _ :: xs, hNodup, p1, p2, h1, h2, hEq => by
      simp only [List.map_cons, List.nodup_cons] at hNodup
      rcases List.mem_cons.mp h1 with rfl | h1' <;> rcases List.mem_cons.mp h2 with rfl | h2'
      · rfl
      · exact absurd (hEq ▸ List.mem_map.mpr ⟨p2, h2', rfl⟩) hNodup.1
      · exact absurd (hEq.symm ▸ List.mem_map.mpr ⟨p1, h1', rfl⟩) hNodup.1
      · exact mem_snd_eq_of_nodup xs hNodup.2 h1' h2' hEq

theorem nodup_of_tag_partition (all : List (Nat × String))
    (hNodup : (all.map Prod.snd).Nodup) :
    ∀ (tags : List Nat), tags.Nodup →
      (tags.map fun t => (all.filter (fun p => p.1 == t)).map Prod.snd).flatten.Nodup := by
  intro tags hTags
  induction tags with
  | nil => exact List.nodup_nil
  | cons t ts ih =>
      simp only [List.nodup_cons] at hTags
      simp only [List.map_cons, List.flatten_cons, List.nodup_append]
      have hSub : ((all.filter (fun p => p.1 == t)).map Prod.snd).Sublist (all.map Prod.snd) :=
        (List.filter_sublist).map Prod.snd
      refine ⟨hNodup.sublist hSub, ih hTags.2, ?_⟩
      intro a ha b hb hab; subst hab
      rcases List.mem_flatten.mp hb with ⟨l, hl, hal⟩
      rcases List.mem_map.mp hl with ⟨t', ht', rfl⟩
      have hne : t ≠ t' := fun h => hTags.1 (h ▸ ht')
      rcases List.mem_map.mp ha with ⟨p1, hp1, rfl⟩
      rcases List.mem_map.mp hal with ⟨p2, hp2, hEq⟩
      rcases List.mem_filter.mp hp1 with ⟨hm1, ht1⟩
      rcases List.mem_filter.mp hp2 with ⟨hm2, ht2⟩
      have hpeq := mem_snd_eq_of_nodup all hNodup hm1 hm2 hEq.symm
      exact hne ((beq_iff_eq.mp ht1).symm.trans ((congrArg Prod.fst hpeq).trans (beq_iff_eq.mp ht2)))

private def insertStr (x : String) : List String → List String
  | [] => [x]
  | y :: ys => if decide (x ≤ y) then x :: y :: ys else y :: insertStr x ys

/-- Structural insertion sort on `List String` for linear-time kernel `Nodup` checks. -/
def sortStr : List String → List String
  | [] => []
  | x :: xs => insertStr x (sortStr xs)

private theorem insertStr_perm (x : String) : ∀ ys, (insertStr x ys).Perm (x :: ys)
  | [] => List.Perm.refl _
  | y :: ys => by
      unfold insertStr
      split
      · exact List.Perm.refl _
      · exact (List.Perm.cons y (insertStr_perm x ys)).trans (List.Perm.swap x y ys)

private theorem sortStr_perm : ∀ xs, (sortStr xs).Perm xs
  | [] => List.Perm.refl _
  | x :: xs => (insertStr_perm x (sortStr xs)).trans (List.Perm.cons x (sortStr_perm xs))

/-- Kernel-friendly `Nodup` proof via structural insertion sort and `isStrictlySorted`. -/
theorem nodup_of_sortStr (xs : List String)
    (h : isStrictlySorted (sortStr xs) = true) : xs.Nodup :=
  (isStrictlySorted_implies_nodup _ h).perm (sortStr_perm xs)

end Sts2Model.Core
