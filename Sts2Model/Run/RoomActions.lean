import Sts2Model.Run.CardAcquisition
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

def buyMerchantDeckCard (upgradeSpec : CardUpgradeLookup) (p : Player) (price gold : Nat)
    (fresh : CardInstanceId) (materialize : Unit → Except String CardInstance) :
    Except String (Player × Nat) := do
  if gold < price then throw "insufficient gold for merchant card"
  let p ← addNewCardToDeck upgradeSpec p (← materialize ()) fresh
  return (p, gold - price)

/-- Ordinary merchant purchase, using the resolved price and the modeled add-to-deck hooks. -/
def buyMerchantCard (upgradeSpec : CardUpgradeLookup) (p : Player) (stock : MerchantStock)
    (slot gold : Nat) (fresh : CardInstanceId) :
    Except String (Player × MerchantStock × Nat) := do
  let some (some offer) := stock.cards[slot]? | throw "merchant card slot is not stocked"
  let (p, gold) ← buyMerchantDeckCard upgradeSpec p offer.price gold fresh (fun _ => pure offer.card)
  return (p, { stock with cards := stock.cards.set slot none }, gold)

/-- Edit the selected instance only; failures leave the deck unchanged. -/
def editDeckCard (cid : CardInstanceId)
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

def smithDeckCard (upgradeSpec : CardUpgradeLookup) (card : CardInstance) :
    Except String (Option CardInstance) :=
  if Command.canOfferCardUpgradeWith upgradeSpec card then (Command.upgradeCardWith upgradeSpec card).map some
  else .error "card cannot be upgraded"

/-- Smith the original deck instance using its upgrade lookup. -/
def smithRestSiteCard (upgradeSpec : CardUpgradeLookup) (p : Player) (cid : CardInstanceId) :
    Except String Player :=
  (editDeckCard cid (smithDeckCard upgradeSpec) p.deck).map (fun deck => { p with deck })

end Sts2Model.Run
