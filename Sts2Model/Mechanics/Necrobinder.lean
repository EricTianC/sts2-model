/-
  Necrobinder mechanics re-exporting core `OstyCmd` & `Doom` commands.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/OstyCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/DoomPower.cs`
-/
import Sts2Model.Command.OstyCmd

namespace Sts2Model.Mechanics

open Sts2Model.Command

export Sts2Model.Command (
  ostyMonsterModelId
  dieForYouPowerModelId
  doomPowerModelId
  sicEmPowerModelId
  necroMasteryPowerModelId
  findOsty
  summonOsty
  isCreatureDoomed
  getDoomedCreatures
  triggerSideDoomKill
)

end Sts2Model.Mechanics
