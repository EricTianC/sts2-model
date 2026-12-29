import Sts2Model.Run.BlitzMerchant

namespace Sts2Proofs

open Sts2Model.Run

/-- Receipt order never renumbers a slot, including when the last pick
    disables all unbought entries. -/
theorem blitz_slot_payload_stable (shop : BlitzShop) (slot i : Nat) :
    ((shop.complete slot).entries[i]?).map (·.history false) =
      shop.entries[i]?.map (·.history false) := by
  unfold BlitzShop.complete
  dsimp only
  split <;> simp only [List.getElem?_map, List.getElem?_modify]
  all_goals
    cases h : shop.entries[i]? with
    | none => rfl
    | some e =>
      by_cases eq : slot = i <;> cases status : e.status <;>
        simp [eq, status, BlitzMerchantEntry.history]

/-- The bought slot is Used even on the final pick. -/
theorem blitz_purchase_marks_used (shop : BlitzShop) (slot : Nat) (entry : BlitzMerchantEntry)
    (atSlot : shop.entries[slot]? = some entry) :
    (shop.complete slot).entries[slot]? = some { entry with status := .used } := by
  unfold BlitzShop.complete
  dsimp only
  split <;> simp [atSlot]

/-- `UpdateEntries` disables every still-available slot once the last
    choice is spent. No further successful purchase can be offered. -/
theorem blitz_last_pick_exhausts_stock (shop : BlitzShop) (slot : Nat)
    (last : shop.choicesRemaining = 1) :
    (shop.complete slot).choicesRemaining = 0 ∧
      ∀ e ∈ (shop.complete slot).entries, e.status ≠ .available := by
  simp only [BlitzShop.complete, last, Nat.sub_self, beq_self_eq_true, ↓reduceIte, List.forall_mem_map]
  refine ⟨True.intro, ?_⟩
  intro e _
  cases status : e.status <;> simp [status]

/-- Earlier purchases cannot alter, invalidate or silently replace a
    different entry while another choice is available. -/
theorem blitz_earlier_pick_preserves_others (shop : BlitzShop) (slot i : Nat)
    (more : 1 < shop.choicesRemaining) (different : slot ≠ i) :
    (shop.complete slot).entries[i]? = shop.entries[i]? := by
  have remaining : shop.choicesRemaining - 1 ≠ 0 := by omega
  simp [BlitzShop.complete, remaining, different]

end Sts2Proofs
