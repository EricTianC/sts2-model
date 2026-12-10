/-
  Kernel-verified Potion catalog invariants (68 potions, 0 sorry, 0 native_decide).
-/
import Sts2Model.Core.SortedList
import Sts2Model.Content.Potions.Common
import Sts2Model.Content.Potions.Character

namespace Sts2Model.Content

open Sts2Model.Core

def allPotionDefs : List PotionDef :=
  commonPotionDefs ++ characterPotionDefs

theorem commonPotionDefs_sorted : isStrictlySorted (commonPotionDefs.map (·.id)) = true := by decide
theorem characterPotionDefs_sorted : isStrictlySorted (characterPotionDefs.map (·.id)) = true := by decide

theorem allPotionDefs_length : allPotionDefs.length = 68 := by decide

theorem allPotionDefs_nodup : (allPotionDefs.map (·.id)).Nodup := by
  have h := nodup_flatten_of_sortedDisjoint [commonPotionDefs.map (·.id), characterPotionDefs.map (·.id)]
    (by intro p hp; simp only [List.mem_cons, List.not_mem_nil, or_false] at hp; rcases hp with rfl | rfl; exact commonPotionDefs_sorted; exact characterPotionDefs_sorted)
    (by decide)
  simpa [allPotionDefs, List.map_append] using h

end Sts2Model.Content
