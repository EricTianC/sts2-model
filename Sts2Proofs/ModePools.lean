import Sts2Model.Run.Merchant

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Run

/-- Modifier expansion cannot reorder any earlier pool, including a relic's colorless suffix. -/
theorem cardRewardPools_preserves_prefix (spec : CharacterPoolSpec) (prior : List ModelId)
    (cards : List RewardCardCandidate) : cards <+: spec.cardRewardPools prior cards := by
  unfold CharacterPoolSpec.cardRewardPools
  dsimp only
  split
  · exact ⟨[], by simp⟩
  · exact List.prefix_append _ _

/-- A reward already offering all selected classes gets no duplicate tickets. -/
theorem cardRewardPools_prior_union (spec : CharacterPoolSpec) (prior : List ModelId)
    (cards : List RewardCardCandidate) (covered : ∀ group ∈ spec.modifierClassCards, group.1 ∈ prior) :
    spec.cardRewardPools prior cards = cards := by
  have h : spec.modifierClassCards.flatMap (fun (id, group) =>
      if prior.contains id then [] else group.map (·.candidate)) = [] := by
    apply List.flatMap_eq_nil_iff.mpr
    rintro ⟨id, group⟩ member
    simp only [List.contains_iff_mem.mpr (covered _ member), ↓reduceIte]
  unfold CharacterPoolSpec.cardRewardPools
  rw [h]
  rfl

/-- Once one foreign class joins the colored shop, no subsequent selection changes
    either the initial stock candidates or the ones used for restocking. -/
theorem merchant_first_foreign_class (spec : CharacterPoolSpec) (floor : Nat) (id : ModelId)
    (foreign : id ≠ spec.characterId) (cards : List MerchantCardCandidate)
    (rest : List (ModelId × List MerchantCardCandidate)) :
    ({ spec with modifierClassCards := (id, cards) :: rest }.merchantPoolsForFloor floor).colored =
      spec.coloredCards ++ cards := by
  simp [CharacterPoolSpec.merchantPoolsForFloor, foreign]

/-- Repeated availability checks at one floor cannot consume additional relics,
    including the fallback deque. -/
theorem pruneRelicBag_idempotent (spec : CharacterPoolSpec) (floor : Nat) (bag : RelicGrabBag) :
    spec.pruneRelicBag floor (spec.pruneRelicBag floor bag) = spec.pruneRelicBag floor bag := by
  have idem (bans : Std.HashSet ModelId) :
      (bag.removeDisallowed bans).removeDisallowed bans = bag.removeDisallowed bans := by
    unfold RelicGrabBag.removeDisallowed
    split <;> simp [List.filter_filter]
  exact idem _

end Sts2Proofs
