/-
  Fool melody/arrow helper queries and re-exports of core `ArrowCmd` primitives.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/ArrowCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/LostLutePower.cs`
-/
import Sts2Model.Command.ArrowCmd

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

end Sts2Model.Mechanics
