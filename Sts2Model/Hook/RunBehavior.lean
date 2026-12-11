/-
  Out-of-combat Run Relic behavior dispatch types (`RunRelicBehavior`, `RunRelicRegistry`,
  `DeckEnchantment`, `RunCardStage`, `RunRoomEnteredEffect`).
  Zero `Run/`, `Combat/`, or `Content/` imports so `Run/` remains strictly decoupled from `Content/`.
-/
import Sts2Model.Model.State

namespace Sts2Model.Hook

open Sts2Model.Core
open Sts2Model.Model

/-- Permanent enchantments implemented by the run command. All are nonstackable. -/
inductive DeckEnchantment where
  | goopy | instinct | momentum | sharp | adroit | nimble | swift | glam
  deriving Repr, DecidableEq

namespace DeckEnchantment

def modelId : DeckEnchantment → ModelId
  | .goopy => ModelId.mkEnchantment "GOOPY"
  | .instinct => ModelId.mkEnchantment "INSTINCT"
  | .momentum => ModelId.mkEnchantment "MOMENTUM"
  | .sharp => ModelId.mkEnchantment "SHARP"
  | .adroit => ModelId.mkEnchantment "ADROIT"
  | .nimble => ModelId.mkEnchantment "NIMBLE"
  | .swift => ModelId.mkEnchantment "SWIFT"
  | .glam => ModelId.mkEnchantment "GLAM"

/-- `EnchantmentModel.CanEnchant` plus the concrete tag/type restriction. -/
def canEnchant (kind : DeckEnchantment) (card : CardInstance) (inDeck : Bool := true) : Bool :=
  card.enchantment.isNone && !(inDeck && card.hasKeyword .unplayable) &&
    (match card.cardType with | .status | .curse | .quest => false | _ => true) &&
    (match kind with
     | .goopy => card.hasTag .defend
     | .adroit | .swift | .glam => true
     | .nimble => card.gainsBlock
     | .instinct | .momentum | .sharp => card.cardType == .attack)

/-- `CardCmd.Enchant` first attaches, then invokes `ModifyCard` (`Goopy.OnEnchant` adds Exhaust). -/
def applyToCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance)
    (inDeck : Bool) : Except String CardInstance :=
  if kind.canEnchant card inDeck then
    let attached := { card with enchantment := some { modelId := kind.modelId, amount } }
    .ok (if kind == .goopy then attached.addKeyword .exhaust else attached)
  else .error s!"cannot enchant deck card {card.instanceId}"

def applyToDeckCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance) : Except String CardInstance :=
  kind.applyToCard amount card true

/-- Applying an enchantment cannot change the identity referenced by future combat copies. -/
theorem applyToDeckCard_preserves_identity (kind : DeckEnchantment) (amount : Int)
    (card next : CardInstance) (applied : kind.applyToDeckCard amount card = .ok next) :
    next.instanceId = card.instanceId ∧ next.ownerId = card.ownerId := by
  unfold applyToDeckCard applyToCard at applied
  split at applied
  · split at applied
    · cases applied
      unfold CardInstance.addKeyword
      split <;> exact ⟨rfl, rfl⟩
    · cases applied
      exact ⟨rfl, rfl⟩
  · contradiction

end DeckEnchantment

inductive DeckSelection where
  | all
  | range (minimum maximum : Nat)
  | random (count : Nat)
  deriving Repr, DecidableEq

inductive RunRelicPickup where
  | none
  | enchantDeck (kind : DeckEnchantment) (amount : Int) (selection : DeckSelection)
  | setGoldZero
  | gainGold (amount : Nat)
  | gainMaxHp (amount : Nat) (healFull : Bool := false)
  | gainMaxPotionSlots (count : Nat)
  deriving Repr, DecidableEq

/-- Original hooks operate on detached reward/merchant options or a previously unpiled card. -/
inductive RunCardStage where
  | reward (noHookUpgrades : Bool := false) (isCardReward : Bool := true) (noModifyHooks : Bool := false)
      (inCombatRoom : Bool := true)
  | merchant
  | addToDeck
  deriving Repr, DecidableEq

inductive RunCardModifierKind where
  | none
  | enchantDetached (kind : DeckEnchantment) (amount : Int) (rewardsOnly : Bool := false)
  | eggUpgrade (cardType : CardType) (baseOnlyOnAdd : Bool)
  | enchantRandomReward (kind : DeckEnchantment) (amount : Int)
  | lavaLampUpgrade
  | consumeRewardEnchant (kind : DeckEnchantment) (amount : Int) (maxUses : Nat := 1)
  | consumeRewardUpgrade (maxUses : Nat)
  deriving Repr, DecidableEq

inductive RunRoomEnteredEffect where
  | incrementInternalNatOnRoom (room : RoomType) (key : String)
  | resetCounterOnNonCombat
  | setInternalBoolOnRoom (room : RoomType) (key : String) (value : Bool)
  | healOnRoom (room : RoomType) (amount : Nat)
  | healPerDeckCardsOnRoom (room : RoomType) (perCards : Nat) (healPerBatch : Nat)
  | healOnUnknownMapPoint (amount : Nat)
  deriving Repr, DecidableEq

inductive RewardCardOfferKind where
  | regularEncounter
  | eliteEncounter
  | bossEncounter
  deriving Repr, DecidableEq

structure ExtraCombatCardRewardSpec where
  roomType  : RoomType
  offerKind : RewardCardOfferKind
  deriving Repr, DecidableEq

structure RunRelicBehavior where
  rarity                    : Option RelicRarity := none
  initialCounter            : Int := -1
  pickup                    : RunRelicPickup := .none
  roomEntered               : List RunRoomEnteredEffect := []
  suppressTreasureMaxVisits : Option Nat := none
  cardModifier              : RunCardModifierKind := .none
  forcePotionReward         : Bool := false
  extraCombatCardRewards    : List ExtraCombatCardRewardSpec := []
  restSiteHealAdditive      : Dec := Dec.zero
  merchantPriceMultiplier   : Dec := Dec.one
  shouldRefillMerchant      : Bool := false
  modeledInStandardRoom     : Bool := false
  modeledInStandardReward   : Bool := false
  deriving Repr, DecidableEq

def RunRelicBehavior.neutral : RunRelicBehavior := {}

abbrev RunRelicRegistry := ModelId → RunRelicBehavior

end Sts2Model.Hook
