/-
  Temporary stat delta power behaviors (`TemporaryStrength`, `TemporaryDexterity`, etc.).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/Temporary*Power.cs`
-/
import Sts2Model.Hook.Behavior
import Sts2Model.Catalog.TemporaryPowers

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

private def temporaryStatBehavior (stat : String) (sign : Int) : HookBehavior :=
  { afterSideTurnEnd := fun ctx cs side participants =>
      match ctx.ref with
      | .power owner id _ =>
          let isThorns := stat == "THORNS_POWER"
          let creature := cs.findCreature owner
          let expires := if isThorns then creature.any (·.side != side) else participants.contains owner
          if !expires then []
          else
            let base := ModelId.mkPower stat
            .removePower owner id :: (if !isThorns || creature.any (·.hasPower base) then
              [.applyPowerById owner base (-sign * ctx.amount) .buff (!isThorns)] else [])
      | _ => [] }

def lookupTemporaryPower (entry : String) : Option HookBehavior :=
  (Sts2Model.Catalog.temporaryPowerLink entry).map fun (stat, sign) => temporaryStatBehavior stat sign

end Sts2Model.Content
