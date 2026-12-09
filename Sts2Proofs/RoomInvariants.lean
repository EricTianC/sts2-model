/-
  Room action invariants moved out of `Sts2Model.Run.RoomActions`
  to keep `Sts2Model` strictly acyclic and free of proof dependencies.
-/
import Sts2Model.Run.RoomActions
import Sts2Proofs.CardPiles

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

theorem merchantRemovalPrice_step (ascension times : Nat) :
    merchantRemovalPrice ascension (times + 1) =
      merchantRemovalPrice ascension times + (if ascension ≥ 6 then 50 else 25) := by
  by_cases h : ascension ≥ 6 <;> simp [merchantRemovalPrice, h, Nat.mul_add, Nat.add_assoc]

theorem removeMerchantCard_used (p : Player) (stock : MerchantStock) (cid : CardInstanceId)
    (ascension times gold : Nat) (h : stock.removalUsed = true) :
    removeMerchantCard p stock cid ascension times gold = .error "merchant removal already used" := by
  simp [removeMerchantCard, h]

theorem removeMerchantCard_insufficientGold (p : Player) (stock : MerchantStock) (cid : CardInstanceId)
    (ascension times gold : Nat) (unused : stock.removalUsed = false)
    (short : gold < merchantRemovalPrice ascension times) :
    removeMerchantCard p stock cid ascension times gold = .error "insufficient gold for merchant removal" := by
  simp [removeMerchantCard, unused, short]

theorem restSiteBaseHeal_le_maxHp (hp maxHp : Nat) : restSiteBaseHeal hp maxHp ≤ maxHp :=
  Nat.min_le_right _ _

private theorem upgradeCard_keeps_id (spec : CardUpgradeLookup) {card upgraded : CardInstance}
    (h : Sts2Model.Command.upgradeCardWith spec card = .ok upgraded) : upgraded.instanceId = card.instanceId := by
  simp only [Sts2Model.Command.upgradeCardWith, bind, Except.bind, pure, Except.pure] at h
  repeat' split at h
  all_goals cases h <;> first | rfl | exact congrArg Prod.fst (Sts2Proofs.upgradeProgram_preserves_card_identity _ _)

private theorem smithDeckCard_keeps_id (spec : CardUpgradeLookup) (card : CardInstance) (result : Option CardInstance)
    (h : smithDeckCard spec card = .ok result) :
    ∃ edited, result = some edited ∧ edited.instanceId = card.instanceId := by
  unfold smithDeckCard at h
  split at h
  · cases hc : Sts2Model.Command.upgradeCardWith spec card with
    | error err => rw [hc] at h; cases h
    | ok upgraded =>
        rw [hc] at h
        cases h
        exact ⟨upgraded, rfl, upgradeCard_keeps_id spec hc⟩
  · cases h

private theorem editDeckCard_keeps_ids (cid : CardInstanceId)
    (update : CardInstance → Except String (Option CardInstance))
    (keepId : ∀ card result, update card = .ok result →
      ∃ edited, result = some edited ∧ edited.instanceId = card.instanceId)
    (deck : List CardInstance) {editedDeck : List CardInstance}
    (h : editDeckCard cid update deck = .ok editedDeck) :
    editedDeck.map CardInstance.instanceId = deck.map CardInstance.instanceId := by
  induction deck generalizing editedDeck with
  | nil => simp [editDeckCard] at h
  | cons card cards ih =>
      rw [editDeckCard] at h
      split at h
      · cases hu : update card with
        | error err => rw [hu] at h; cases h
        | ok result =>
            obtain ⟨edited, hr, hid⟩ := keepId card result hu
            rw [hu, hr] at h
            cases h
            simp [hid]
      · cases ht : editDeckCard cid update cards with
        | error err => rw [ht] at h; cases h
        | ok tail =>
            rw [ht] at h
            cases h
            simp [ih ht]

/-- Smithing changes neither the permanent IDs nor their deck order. -/
theorem smithRestSiteCard_keeps_ids (spec : CardUpgradeLookup) (p p' : Player) (cid : CardInstanceId)
    (h : smithRestSiteCard spec p cid = .ok p') :
    p'.deck.map CardInstance.instanceId = p.deck.map CardInstance.instanceId := by
  cases hd : editDeckCard cid (smithDeckCard spec) p.deck with
  | error err => rw [smithRestSiteCard, hd] at h; cases h
  | ok deck =>
      rw [smithRestSiteCard, hd] at h
      cases h
      exact editDeckCard_keeps_ids cid (smithDeckCard spec) (smithDeckCard_keeps_id spec) p.deck hd

end Sts2Proofs
