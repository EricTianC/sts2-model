/-
  Power model instance and stacking / sign / removal rules.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Models/PowerModel.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.Powers/*.cs`
-/
import Sts2Model.Core.Ids
import Sts2Model.Core.Enums
import Sts2Model.Model.Card
import Sts2Model.Model.InternalData

namespace Sts2Model.Model

open Sts2Model.Core

/-- `ImpaledPower` keeps the shooter's ordered slot indices and a separate hit counter. -/
structure ImpaledArrows where
  slots : List Nat := []
  hitCounter : Nat := 3
  deriving Repr, DecidableEq, Inhabited

/-- Every qualifying hit consumes one count; the third resets the counter for the next arrow. -/
def ImpaledArrows.counterAfterHit (arrows : ImpaledArrows) : Nat :=
  if arrows.hitCounter ≤ 1 then 3 else arrows.hitCounter - 1

def ImpaledArrows.fromData (d : InternalData) : Option ImpaledArrows :=
  match d.getNat? InternalKey.impaledHitCounter with
  | none => none
  | some hitCounter => some { slots := d.getNatListD InternalKey.impaledSlots [], hitCounter }

def ImpaledArrows.toPatches (v : Option ImpaledArrows) : List (String × Option InternalVal) :=
  match v with
  | none => [(InternalKey.impaledSlots, none), (InternalKey.impaledHitCounter, none)]
  | some imp =>
      [ (InternalKey.impaledSlots, if imp.slots.isEmpty then none else some (.natList imp.slots))
      , (InternalKey.impaledHitCounter, some (.nat imp.hitCounter)) ]

def ImpaledArrows.writeTo (d : InternalData) (v : Option ImpaledArrows) : InternalData :=
  d.patch (ImpaledArrows.toPatches v)

/-- Stretch holds the play that claimed it until that play's ordinary AfterCardPlayed. -/
structure StretchPlay where
  cardId : CardInstanceId
  playIndex : Nat
  startedAmount : Int
  used : Bool := false
  deriving Repr, DecidableEq, Inhabited

def StretchPlay.fromData (d : InternalData) : Option StretchPlay := do
  let cardId ← d.getNat? InternalKey.stretchCardId
  let playIndex ← d.getNat? InternalKey.stretchPlayIndex
  let startedAmount ← d.getInt? InternalKey.stretchStartedAmount
  let used := d.getBoolD InternalKey.stretchUsed false
  pure { cardId, playIndex, startedAmount, used }

def StretchPlay.toPatches (v : Option StretchPlay) : List (String × Option InternalVal) :=
  match v with
  | none =>
      -- StretchPower.cs:99–109 releases the play, not its last captured amount.
      [ (InternalKey.stretchCardId, none)
      , (InternalKey.stretchPlayIndex, none)
      , (InternalKey.stretchUsed, none) ]
  | some sp =>
      [ (InternalKey.stretchCardId, some (.nat sp.cardId))
      , (InternalKey.stretchPlayIndex, some (.nat sp.playIndex))
      , (InternalKey.stretchStartedAmount, some (.int sp.startedAmount))
      , (InternalKey.stretchUsed, if sp.used then some (.bool true) else none) ]

def StretchPlay.writeTo (d : InternalData) (v : Option StretchPlay) : InternalData :=
  d.patch (StretchPlay.toPatches v)

/-- Mutable power instance attached to a creature.
    Ref: `Core.Models/PowerModel.cs`. -/
structure PowerInstance where
  instanceId            : PowerInstanceId
  modelId               : ModelId
  ownerId               : CreatureId
  applierId             : Option CreatureId := none
  targetId              : Option CreatureId := none
  powerType             : PowerType := .buff
  stackType             : PowerStackType := .counter
  instanceType          : PowerInstanceType := .none
  allowNegative         : Bool := false
  isVisible             : Bool := true
  scaleInMultiplayer    : Bool := false
  amount                : Int := 0
  amountOnTurnStart     : Int := 0
  skipNextDurationTick  : Bool := false
  ownerIsSecondaryEnemy : Bool := false
  storedCard            : Option CardInstance := none
  internalData          : InternalData := {}
  deriving Repr, DecidableEq, Inhabited

namespace PowerInstance

def maxAmountBound : Int := 999999999

/-- Ref: `PowerModel.SetAmount` clamp `[-999999999, 999999999]`. -/
@[inline] def clampAmount (a : Int) : Int :=
  max (-maxAmountBound) (min maxAmountBound a)

/-- Ref: `PowerModel.GetTypeForAmount(decimal customAmount)`. -/
def getTypeForAmount (p : PowerInstance) (amt : Int) : PowerType :=
  if p.stackType == .counter && p.allowNegative && amt < 0 then
    .debuff
  else if !p.allowNegative && p.powerType == .debuff && amt < 0 then
    .buff
  else
    p.powerType

def typeForCurrentAmount (p : PowerInstance) : PowerType :=
  p.getTypeForAmount p.amount

/-- Ref: `PowerModel.ShouldRemoveDueToAmount()`. -/
def shouldRemoveDueToAmount (p : PowerInstance) : Bool :=
  if p.allowNegative then
    p.amount == 0
  else
    p.amount ≤ 0

end PowerInstance
end Sts2Model.Model
