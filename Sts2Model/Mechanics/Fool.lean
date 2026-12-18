/-
  Fool melody/arrow helper queries and re-exports of core `ArrowCmd` primitives.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/ArrowCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/LostLutePower.cs`
-/
import Sts2Model.Command.ArrowCmd
import Sts2Model.Mechanics.Melody

namespace Sts2Model.Mechanics

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Command

export Sts2Model.Command (
  impaledPowerModelId
  gainArrowSlot
  availableArrowCount
  reserveArrow
  updateArrowSlot
  impaledBy
  updateImpaledArrows
  attachArrow
  retrieveArrowSlot
  settleArrowSlot
  removeEmptyImpaled
  forgetArrowAttachment
)

def isMelodyTag : CardTag → Bool
  | .wah | .cho | .ki => true
  | _ => false

def lostLutePowerModelId : ModelId := ModelId.mkPower "LOST_LUTE_POWER"

def lostLuteNeedsHistory (cs : CombatState) (card : CardInstance) : Bool :=
  card.tags.any isMelodyTag &&
    ((cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId)).any
      (·.hasPower lostLutePowerModelId)

/-- `LostLutePower.AfterCardPlayed` (`v0.115.0`): counts how many of the card's melody tags
    were first gained by `play` since the latest `MelodiesLost` reset (`MelodyCmd.IsFirstPlayOfMelody`). -/
def firstStartedMelodyCount (cs : CombatState) (play : CardPlay) (tags : List CardTag) : Nat :=
  (if tags.contains .wah && isFirstMelodyPlayThisTurn cs play .wah then 1 else 0) +
  (if tags.contains .cho && isFirstMelodyPlayThisTurn cs play .cho then 1 else 0) +
  (if tags.contains .ki && isFirstMelodyPlayThisTurn cs play .ki then 1 else 0)

end Sts2Model.Mechanics
