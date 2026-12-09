/-
  Fool arrow slots & shooting / impaling / dislodging / destroying (`ArrowCmd`).
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.FoolArrows/ArrowSlot.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.FoolArrows/ArrowStatus.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/ArrowCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/ImpaledPower.cs`
-/
import Sts2Model.Command.PowerCmd

namespace Sts2Model.Mechanics

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command

def impaledPowerModelId : ModelId := ModelId.mkPower "IMPALED_POWER"

def isMelodyTag : CardTag → Bool
  | .wah | .cho | .ki => true
  | _ => false

def lostLutePowerModelId : ModelId := ModelId.mkPower "LOST_LUTE_POWER"

def lostLuteNeedsHistory (cs : CombatState) (card : CardInstance) : Bool :=
  card.tags.any isMelodyTag &&
    ((cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId)).any
      (·.hasPower lostLutePowerModelId)

/-- `LostLutePower.AfterCardPlayed`: exactly one STARTED play of the tag so far.
    Other Melody queries count FINISHED plays; neither may substitute for this count. -/
def firstStartedMelodyCount (cs : CombatState) (pid : PlayerId) (tags : List CardTag) : Nat :=
  let (wah, cho, ki) := cs.history.foldl (fun (wah, cho, ki) entry =>
    match entry with
    | .cardPlayStarted turn play played =>
        if play.playerId == pid && cs.matchesTurnStamp turn then
          (wah + (if played.contains .wah then 1 else 0),
           cho + (if played.contains .cho then 1 else 0),
           ki + (if played.contains .ki then 1 else 0))
        else (wah, cho, ki)
    | _ => (wah, cho, ki)) ((0, 0, 0) : Nat × Nat × Nat)
  (if wah == 1 && tags.contains .wah then 1 else 0) +
    (if cho == 1 && tags.contains .cho then 1 else 0) +
    (if ki == 1 && tags.contains .ki then 1 else 0)

/-- `ArrowCmd.GainArrowSlot`. -/
def gainArrowSlot (cs : CombatState) (pid : PlayerId) (destroyAfterImpaled : Bool := false) : CombatState :=
  cs.updatePlayer pid fun p =>
    match p.combatState with
    | none => p
    | some pcs =>
        { p with combatState := some { pcs with arrows := pcs.arrows ++ [{ status := .retrieved, destroyAfterImpaled := destroyAfterImpaled }] } }

/-- Number of available arrows ready to shoot (`ArrowStatus.retrieved`). -/
def availableArrowCount (cs : CombatState) (pid : PlayerId) : Nat :=
  match cs.findPlayer pid |>.bind (·.combatState) with
  | none => 0
  | some pcs => pcs.availableArrowCount

/-- `ArrowCmd.TryShootArrow` takes the last available slot before notifying listeners. -/
def reserveArrow (cs : CombatState) (pid : PlayerId) : CombatState × Option Nat := Id.run do
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, none)
  let rec findLast (arrows : List ArrowSlot) (i : Nat) (best : Option Nat) : Option Nat :=
    match arrows with
    | [] => best
    | a :: rest => findLast rest (i + 1) (if a.isAvailable then some i else best)
  let some idx := findLast pcs.arrows 0 none | return (cs, none)
  let next := cs.updatePlayer pid fun p =>
    { p with combatState := some { pcs with arrows := pcs.arrows.modify idx fun a => { a with status := .away } } }
  return (next.recordHistory (.arrowShot next.turnStamp pid idx), some idx)

def updateArrowSlot (cs : CombatState) (pid : PlayerId) (idx : Nat) (f : ArrowSlot → ArrowSlot) : CombatState :=
  cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with arrows := pcs.arrows.modify idx f } }

/-- `PowerModel`'s amount is not the arrow count; one instance belongs to each shooter. -/
def impaledBy (cs : CombatState) (target applier : CreatureId) : Option PowerInstance :=
  (cs.findCreature target).bind fun c =>
    c.powers.find? fun p => p.modelId == impaledPowerModelId && p.applierId == some applier

def updateImpaledArrows (cs : CombatState) (target : CreatureId) (id : PowerInstanceId)
    (f : ImpaledArrows → ImpaledArrows) : CombatState :=
  cs.updateCreature target fun c =>
    { c with powers := c.powers.map fun p =>
        if p.instanceId == id then { p with impaled := p.impaled.map f } else p }

/-- Append the shot to its shooter's existing queue, or install a new one at amount 1. -/
def attachArrow (cs : CombatState) (reg : BehaviorRegistry) (target applier : CreatureId) (slot : Nat)
    (subs : List (ModId × ModelId) := []) : CombatState × Option PowerInstanceId :=
  match impaledBy cs target applier with
  | some power =>
      (updateImpaledArrows cs target power.instanceId fun arrows => { arrows with slots := arrows.slots ++ [slot] },
        some power.instanceId)
  | none =>
      let template : PowerInstance :=
        { instanceId := 0
          modelId := impaledPowerModelId
          ownerId := target
          powerType := .none
          instanceType := .instancedPerApplier
          impaled := some { slots := [slot] } }
      let (next, applied) := applyPower cs reg template target Dec.one (some applier) subs
      (next, applied.map (·.instanceId))

/-- Retrieve an arrow slot unless already `destroyed` or `retrieved` (`ArrowCmd.RetrieveArrow`). -/
def retrieveArrowSlot (slot : ArrowSlot) : Option ArrowSlot :=
  match slot.status with
  | .destroyed => none
  | .retrieved => none
  | .away =>
      if slot.destroyAfterImpaled then some { status := .destroyed, destroyAfterImpaled := true }
      else some { status := .retrieved, destroyAfterImpaled := false }

def settleArrowSlot (cs : CombatState) (pid : PlayerId) (slot : Nat) : CombatState :=
  updateArrowSlot cs pid slot fun arrow => (retrieveArrowSlot arrow).getD arrow

def removeEmptyImpaled (cs : CombatState) (target : CreatureId) (id : PowerInstanceId) : CombatState :=
  if ((cs.findCreature target).bind fun c => c.powers.find? (·.instanceId == id)).any
      (fun p => p.impaled.any (·.slots.isEmpty)) then removePower cs target id else cs

def forgetArrowAttachment (cs : CombatState) (target : CreatureId) (id : PowerInstanceId) (slot : Nat) : CombatState :=
  let updated := updateImpaledArrows cs target id fun arrows => { arrows with slots := arrows.slots.erase slot }
  removeEmptyImpaled updated target id

end Sts2Model.Mechanics
