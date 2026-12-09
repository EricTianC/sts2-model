/-
  Out-of-combat Run Room Services (`Merchant`, `RestSite`), Encounter Enemy Preparation,
  and Character/Act-Agnostic Ancient Room Specifications.
-/
import Sts2Model.Run.Acquisition
import Sts2Model.Run.Merchant
import Sts2Model.Combat.CardExec

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

-- ============================================================================
-- Merchant & Rest Site Room Services
-- ============================================================================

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

-- ============================================================================
-- Encounter Member Preparation (`CombatState.CreateCreature`, Niche HP)
-- ============================================================================

/-- A resolved encounter member in native creation order. -/
structure EncounterMember where
  entry : String
  minHp : Nat
  maxHp : Nat
  deriving Repr

/-- `CombatState.CreateCreature` uses Niche even for singleton HP ranges.
    `Creature.SetUniqueMonsterHpValue` samples the full range if all values are taken. -/
def prepareEncounterEnemies (env : EffectEnv) (members : List EncounterMember) (rng : Rng)
    (firstId : CreatureId) (openingMove : Nat → Option String := fun _ => none) :
    Except String (List Creature × Rng) := do
  let mut stream := rng
  let mut rev := []
  for (member, i) in members.zipIdx do
    let modelId := ModelId.mkMonster member.entry
    let some bp := env.monsterBlueprint modelId | throw s!"missing encounter creature: {member.entry}"
    let initial := (openingMove i).getD bp.stateMachine.initialStateId
    unless (bp.stateMachine.nodes initial).isSome do throw s!"missing or invalid opening move: {member.entry}"
    let range := (List.range (member.maxHp + 1 - member.minHp)).map (member.minHp + ·)
    let available := range.filter (fun hp => !rev.any (fun c : Creature => c.maxHp == hp))
    let candidates := if available.isEmpty then range else available
    let (idx, next) := stream.nextInt candidates.length
    let some hp := candidates[idx]? | throw "empty enemy HP range"
    rev := { id := firstId + i, modelId, currentHp := hp, maxHp := hp, side := .enemy
             monster := some { modelId, currentMoveId := initial } } :: rev
    stream := next
  return (rev.reverse, stream)

-- ============================================================================
-- Generic Ancient Room Specification
-- ============================================================================

/-- Standard, non-Neow Ancient healing. Weary Traveler heals 80% of missing HP;
    `HealInternal` caps and truncates the resulting decimal HP. -/
def ancientEntryHp (ascension hp maxHp : Nat) : Nat :=
  if ascension < 2 then maxHp else min maxHp (hp + (maxHp - hp) * 4 / 5)

theorem ancientEntryHp_le_maxHp (ascension hp maxHp : Nat) :
    ancientEntryHp ascension hp maxHp ≤ maxHp := by
  unfold ancientEntryHp
  split
  · exact Nat.le_refl _
  · exact Nat.min_le_left _ _

/-- Data-driven specification of a resolved ancient visit.
    Concrete ancient definitions live in `Sts2Model/Content/Encounters/Ancients.lean`. -/
structure AncientSpec where
  id               : String
  actIndex         : Nat
  validOffers      : Player → List ModelId → Bool
  supportedPickups : List ModelId

end Sts2Model.Run
