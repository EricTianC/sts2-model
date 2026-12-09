import Sts2Model.Run.CardAcquisition
import Sts2Model.Proofs.CardPiles
import Sts2Model.Run.MerchantStockRoll

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

structure MerchantCardOffer where
  card : CardInstance
  price : Nat
  deriving Repr, DecidableEq, Inhabited

/-- One shop's resolved offers. A sold card leaves its slot empty. -/
structure MerchantStock where
  cards : List (Option MerchantCardOffer) := []
  native : Option RolledMerchantStock := none
  removalUsed : Bool := false
  deriving Repr, DecidableEq, Inhabited

/-- Standard-mode Inflation is ascension 6; `times` counts previous removals across shops. -/
def merchantRemovalPrice (ascension times : Nat) : Nat :=
  if ascension ≥ 6 then 100 + 50 * times else 75 + 25 * times

def buyMerchantDeckCard (p : Player) (price gold : Nat) (fresh : CardInstanceId)
    (materialize : Unit → Except String CardInstance) : Except String (Player × Nat) := do
  if gold < price then throw "insufficient gold for merchant card"
  let p ← addNewCardToDeck p (← materialize ()) fresh
  return (p, gold - price)

/-- Ordinary merchant purchase, using the resolved price and the modeled add-to-deck hooks. -/
def buyMerchantCard (p : Player) (stock : MerchantStock) (slot gold : Nat)
    (fresh : CardInstanceId) : Except String (Player × MerchantStock × Nat) := do
  let some (some offer) := stock.cards[slot]? | throw "merchant card slot is not stocked"
  let (p, gold) ← buyMerchantDeckCard p offer.price gold fresh (fun _ => pure offer.card)
  return (p, { stock with cards := stock.cards.set slot none }, gold)

/-- Edit the selected instance only; failures leave the deck unchanged. -/
private def editDeckCard (cid : CardInstanceId)
    (update : CardInstance → Except String (Option CardInstance)) :
    List CardInstance → Except String (List CardInstance)
  | [] => .error "card is not in the deck"
  | card :: tail =>
      if card.instanceId == cid then
        match update card with
        | .error err => .error err
        | .ok none => .ok tail
        | .ok (some edited) => .ok (edited :: tail)
      else (editDeckCard cid update tail).map (card :: ·)

/-- Use this shop's removal service. The caller increments the run's removal count on success. -/
def removeMerchantCard (p : Player) (stock : MerchantStock) (cid : CardInstanceId)
    (ascension times gold : Nat) : Except String (Player × MerchantStock × Nat) :=
  let price := merchantRemovalPrice ascension times
  if stock.removalUsed then .error "merchant removal already used"
  else if gold < price then .error "insufficient gold for merchant removal"
  else do
    let deck ← editDeckCard cid (fun c =>
      if c.isRemovable then .ok none else .error "card cannot be removed") p.deck
    return ({ p with deck }, { stock with removalUsed := true }, gold - price)

/-- Resulting HP with the unmodified 30% heal. The reference caps the decimal sum,
    then truncates it; with integral current and max HP this is equivalent. -/
def restSiteBaseHeal (hp maxHp : Nat) : Nat :=
  min (hp + maxHp * 3 / 10) maxHp

private def smithDeckCard (card : CardInstance) : Except String (Option CardInstance) :=
  if Command.canOfferCardUpgrade card then (Command.upgradeCard card).map some
  else .error "card cannot be upgraded"

/-- Smith the original deck instance using its source-derived upgrade program. -/
def smithRestSiteCard (p : Player) (cid : CardInstanceId) : Except String Player :=
  (editDeckCard cid smithDeckCard p.deck).map (fun deck => { p with deck })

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

private theorem upgradeCard_keeps_id {card upgraded : CardInstance}
    (h : Command.upgradeCard card = .ok upgraded) : upgraded.instanceId = card.instanceId := by
  simp only [Command.upgradeCard, bind, Except.bind, pure, Except.pure] at h
  repeat' split at h
  all_goals cases h <;> first | rfl | exact congrArg Prod.fst (Proofs.upgradeProgram_preserves_card_identity _ _)

private theorem smithDeckCard_keeps_id (card : CardInstance) (result : Option CardInstance)
    (h : smithDeckCard card = .ok result) :
    ∃ edited, result = some edited ∧ edited.instanceId = card.instanceId := by
  unfold smithDeckCard at h
  split at h
  · cases hc : Command.upgradeCard card with
    | error err => rw [hc] at h; cases h
    | ok upgraded =>
        rw [hc] at h
        cases h
        exact ⟨upgraded, rfl, upgradeCard_keeps_id hc⟩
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
theorem smithRestSiteCard_keeps_ids (p p' : Player) (cid : CardInstanceId)
    (h : smithRestSiteCard p cid = .ok p') :
    p'.deck.map CardInstance.instanceId = p.deck.map CardInstance.instanceId := by
  cases hd : editDeckCard cid smithDeckCard p.deck with
  | error err => rw [smithRestSiteCard, hd] at h; cases h
  | ok deck =>
      rw [smithRestSiteCard, hd] at h
      cases h
      exact editDeckCard_keeps_ids cid smithDeckCard smithDeckCard_keeps_id p.deck hd

end Sts2Model.Run
