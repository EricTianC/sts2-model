/- Reward/shop modifiers and permanent deck insertion, including nested addition callbacks. -/
import Sts2Model.Run.Acquisition.Lifecycle
import Sts2Model.Command.CardCmd

namespace Sts2Model.Run

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

export Sts2Model.Hook (DeckEnchantment RunCardStage)

private def upgradeFromEgg (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage)
    (cardType : CardType) (baseOnly : Bool) (card : CardInstance) : Except String CardInstance :=
  if card.cardType != cardType then .ok card
  else
    match stage with
    | .reward true .. => .ok card
    | .addToDeck =>
        if baseOnly && card.upgradeLevel > 0 then .ok card
        else Command.upgradeCardWith upgradeSpec card
    | _ => Command.upgradeCardWith upgradeSpec card

private def enchantDetached (kind : DeckEnchantment) (amount : Int) (card : CardInstance) :
    Except String CardInstance :=
  if kind.canEnchant card false then kind.applyToCard amount card false else .ok card

private def passiveCardModifier (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage) :
    RunCardModifierKind → Option (CardInstance → Except String CardInstance)
  | .enchantDetached kind amount rewardsOnly =>
      if !rewardsOnly then some (enchantDetached kind amount)
      else match stage with
        | .reward .. => some (enchantDetached kind amount)
        | _ => none
  | .eggUpgrade cardType baseOnly => some (upgradeFromEgg upgradeSpec stage cardType baseOnly)
  | _ => none

private def modifyNewDeckCard (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (card : CardInstance) : Except String CardInstance :=
  if !owner.isActiveForHooks || card.ownerId != owner.playerId then .ok card else
    owner.relics.foldlM (fun current relic =>
      if relic.isMelted then pure current else
      match passiveCardModifier upgradeSpec .addToDeck (runRelics relic.modelId).cardModifier with
      | none => pure current
      | some modify => modify current) card

private def prepareDeckCard (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (source : CardInstance) (id : CardInstanceId) : Except String CardInstance :=
  let fresh := { source with instanceId := id, ownerId := owner.playerId, deckVersionId := none, isCanonical := false }
  modifyNewDeckCard runRelics upgradeSpec owner fresh

/-- Assign the acquired card its permanent identity, applying the pre-insertion hooks to the fresh instance. -/
def addNewCardToDeck (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (source : CardInstance) (id : CardInstanceId) : Except String Player := do
  let card ← prepareDeckCard runRelics upgradeSpec owner source id
  return { owner with deck := owner.deck ++ [card] }

/-- Reserve above the pre-selection deck, including any cards removed by this pickup. -/
def freshDeckId (deck : List CardInstance) (next : CardInstanceId) : CardInstanceId :=
  deck.foldl (fun n c => max n (c.instanceId + 1)) next

structure DeckAcquisition where
  owner : Player
  gold : Nat
  hp : Nat
  maxHp : Nat
  nextId : CardInstanceId

def DeckAcquisition.gainMaxHp (s : DeckAcquisition) (amount : Nat) : DeckAcquisition :=
  let cap := min Creature.statCap (s.maxHp + amount)
  { s with maxHp := cap, hp := min cap (s.hp + (cap - s.maxHp)) }

private def DeckAcquisition.insert (s : DeckAcquisition) (reg : RunRelicRegistry)
    (lookup : CardUpgradeLookup) (card : CardInstance) : Except String DeckAcquisition := do
  let owner ← addNewCardToDeck reg lookup s.owner card s.nextId
  return { s with owner, nextId := s.nextId + 1 }

/-- Dispatch in snapshot order, reading live counters after any nested addition.
    Only the original addition supplies a clone callback (`BingBong.cs:12–20`). -/
private def runDeckAdded (reg : RunRelicRegistry) (s : DeckAcquisition) (card : CardInstance)
    (cloneCard : Option (DeckAcquisition → CardInstance → Except String DeckAcquisition)) :
    Except String DeckAcquisition := do
  if !s.owner.isActiveForHooks then return s
  let mut acc := s
  for r in s.owner.relics, i in [:s.owner.relics.length] do
    if r.isMelted then continue
    for effect in (reg r.modelId).onDeckCardAdded do
      match effect with
      | .gainGold amount =>
          let (added, hp, maxHp) := applyRunGoldGain reg acc.owner amount acc.hp acc.maxHp
          acc := { acc with gold := acc.gold + added, hp, maxHp }
      | .gainMaxHpFor kind amount =>
          if card.cardType == kind then acc := acc.gainMaxHp amount
      | .cloneOnce =>
          if let some addClone := cloneCard then acc ← addClone acc card
      | .healEveryNCards every heal key =>
          if acc.hp == 0 then continue
          let some live := acc.owner.relics[i]? | throw "lost deck listener"
          let n := live.internalData.getNatD key 0 + 1
          let counter := n % every
          let updated := { live with counter := Int.ofNat counter,
                                     internalData := live.internalData.setNatNonZero key n }
          acc := { acc with owner.relics := acc.owner.relics.set i updated,
                            hp := if counter == 0 then min acc.maxHp (acc.hp + heal) else acc.hp }
  return acc

/-- The appended card has already passed `ModifyCardBeingAddedToDeck`. A hook-created
    copy runs both phases but cannot generate another copy (`CardPileCmd.cs:495–542`). -/
private def notifyDeckAddition (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (s : DeckAcquisition) (card : CardInstance) : Except String DeckAcquisition := do
  let clone := fun (acc : DeckAcquisition) (source : CardInstance) => do
    let next ← acc.insert reg lookup source
    let some copy := next.owner.deck.getLast? | throw "missing cloned deck card"
    runDeckAdded reg next copy none
  let mut acc ← runDeckAdded reg s card (some clone)
  -- Hoarder.cs:13–27: only a None → Deck move with clonedBy == null.
  for _ in [:s.owner.extraDeckCopies] do acc ← clone acc card
  return acc

def afterDeckCardAdded (reg : RunRelicRegistry) (lookup : CardUpgradeLookup) (s : DeckAcquisition) :
    Except String DeckAcquisition := do
  let some card := s.owner.deck.getLast? | throw "missing added deck card"
  notifyDeckAddition reg lookup s card

/-- CardPileCmd.cs:388–407 rejects a dead owner before insertion or hooks.
    The HP-free acquisition API uses 0/0, not a creature with zero HP. -/
private def DeckAcquisition.ownerDead (s : DeckAcquisition) : Bool :=
  s.hp == 0 && s.maxHp > 0

/-- CardPileCmd.cs:476–544 inserts the whole batch before dispatching pile changes.
    This places hook-created copies after both the chosen card and the curse. -/
def DeckAcquisition.addBatch (s : DeckAcquisition) (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (cards : List CardInstance) : Except String DeckAcquisition := do
  if cards.isEmpty || s.ownerDead then return s
  -- Pre-insertion modifiers read only the owner's identity, activity and relics.
  -- Build the suffix once; notifications still see the entire batch in the deck.
  let mut addedRev : List CardInstance := []
  let mut nextId := s.nextId
  for source in cards do
    let card ← prepareDeckCard reg lookup s.owner source nextId
    addedRev := card :: addedRev
    nextId := nextId + 1
  let added := addedRev.reverse
  let inserted := { s with owner.deck := s.owner.deck ++ added, nextId }
  added.foldlM (notifyDeckAddition reg lookup) inserted

def DeckAcquisition.add (s : DeckAcquisition) (reg : RunRelicRegistry) (lookup : CardUpgradeLookup)
    (card : CardInstance) : Except String DeckAcquisition := do
  if s.ownerDead then return s
  afterDeckCardAdded reg lookup (← s.insert reg lookup card)

structure RunCardResolution where
  cards : List CardInstance
  rewardsRng : Option Rng
  relics : List RelicInstance

private def consumeOnCardReward (upgradeSpec : CardUpgradeLookup) (r : RelicInstance) :
    RunCardModifierKind → Option ((CardInstance → Except String CardInstance) × RelicInstance)
  | .consumeRewardEnchant kind amount maxUses =>
      if r.counter ≤ 0 then
        let data := r.internalData.setBool InternalKey.relicUsedUp true
        some (enchantDetached kind amount, { r with counter := Int.ofNat maxUses, internalData := data })
      else none
  | .consumeRewardUpgrade maxUses =>
      if r.counter < Int.ofNat maxUses then
        some (Command.upgradeCardWith upgradeSpec, { r with counter := Int.ofNat r.counter.toNat + 1 })
      else none
  | _ => none

private def lavaLampRewards (upgradeSpec : CardUpgradeLookup) (relic : RelicInstance)
    (cards : List CardInstance) : Except String (List CardInstance) :=
  if relic.counter == 0 then cards.mapM (Command.upgradeCardWith upgradeSpec)
  else if relic.counter == 1 || !(cards.any fun c =>
    (upgradeSpec c.modelId.entry).elim true (fun spec => c.upgradeLevel < spec.1)) then
    pure cards
  else throw "missing Lava Lamp damage state"

private def enchantRandomReward (kind : DeckEnchantment) (amount : Int) (cards : List CardInstance)
    (rng : Option Rng) : Except String (List CardInstance × Option Rng) := do
  let candidates := cards.zipIdx.filter (fun (c, _) => kind.canEnchant c false)
  if h : candidates.length > 0 then
    let some rng := rng | throw "missing player rewards RNG"
    let sample := rng.nextInt candidates.length
    let (card, index) := candidates[sample.1]'(Rng.nextInt_lt rng h)
    let enchanted ← kind.applyToCard amount card false
    return (cards.set index enchanted, some sample.2)
  else return (cards, rng)

/-- Modeled late reward and merchant hooks process lists in relic order; actual acquisition
    dispatches all hooks for each fresh card before inserting it. Offer indices remain stable. -/
def modifyRunCards (runRelics : RunRelicRegistry) (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (stage : RunCardStage) (cards : List CardInstance) (rewardsRng : Option Rng := none) :
    Except String RunCardResolution := do
  let mut result : RunCardResolution := { cards, rewardsRng, relics := owner.relics }
  if !owner.isActiveForHooks then return result
  match stage with
  | .addToDeck => return { result with cards := ← cards.mapM (modifyNewDeckCard runRelics upgradeSpec owner) }
  | .reward _ _ true _ => return result
  | _ =>
      -- Read from the snapshot; only the returned relics consume charges.
      for relic in owner.relics, index in [:owner.relics.length] do
        if relic.isMelted then continue
        let modKind := (runRelics relic.modelId).cardModifier
        if let .reward _ isCardReward _ inCombatRoom := stage then
          match modKind with
          | .lavaLampUpgrade =>
              if inCombatRoom then
                result := { result with cards := ← lavaLampRewards upgradeSpec relic result.cards }
                continue
          | .enchantRandomReward kind amount =>
              let (cards, rewardsRng) ← enchantRandomReward kind amount result.cards result.rewardsRng
              result := { result with cards, rewardsRng }
              continue
          | _ =>
              if isCardReward then
                if let some (modify, updated) := consumeOnCardReward upgradeSpec relic modKind then
                  let cards ← result.cards.mapM modify
                  result := { result with cards, relics := result.relics.set index updated }
                  continue
        if let some modify := passiveCardModifier upgradeSpec stage modKind then
          result := { result with cards := ← result.cards.mapM modify }
      return result

end Sts2Model.Run
