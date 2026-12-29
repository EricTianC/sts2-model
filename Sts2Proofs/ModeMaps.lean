import Sts2Model.Content.Encounters.ModeMaps

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Run Sts2Model.Content

/-- The elite target is within half a room of 2.5n, with both possible
    midpoint directions resolved to the even integer. -/
theorem bigGameHunter_nearest_even (n : Nat) :
    2 * bigGameHunterElites n ≤ 5 * n + 1 ∧ 5 * n ≤ 2 * bigGameHunterElites n + 1 ∧
    (n % 2 = 1 → bigGameHunterElites n % 2 = 0) := by
  unfold bigGameHunterElites
  split <;> simp_all only [beq_iff_eq] <;> omega

/-- Every nonterminal Blitz room has exactly one successor, in the middle
    column one row higher, including the edge to a possible second boss. -/
theorem blitz_successor (doubleBoss : Bool) (p : MapPoint)
    (hp : p ∈ (blitzActMap doubleBoss).points) :
    p.children = if p.coord.row == (blitzActMap doubleBoss).maxRow then [] else [⟨3,p.coord.row+1⟩] := by
  have h : (blitzActMap doubleBoss).points.all (fun q => q.children ==
      (if q.coord.row == (blitzActMap doubleBoss).maxRow then [] else [⟨3,q.coord.row+1⟩])) = true := by
    cases doubleBoss <;> decide
  exact eq_of_beq (List.all_eq_true.mp h p hp)

theorem blitz_strictly_increasing (doubleBoss : Bool) : (blitzActMap doubleBoss).StrictlyRowIncreasing := by
  intro u v edge
  unfold ActMap.hasEdge ActMap.getPoint at edge
  split at edge
  · contradiction
  next p found =>
    have atCoord := List.find?_some found
    have eq : p.coord = u := eq_of_beq atCoord
    rw [blitz_successor doubleBoss p (List.mem_of_find?_eq_some found), eq] at edge
    split at edge
    · contradiction
    · have hv := List.mem_singleton.mp (List.contains_iff_mem.mp edge)
      subst v
      exact Nat.lt_succ_self _

end Sts2Proofs
