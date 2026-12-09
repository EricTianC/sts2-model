/-
  Monster-listener hook behaviors (currently `Aeonglass`).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Monsters/*.cs`
-/
import Sts2Model.Hook.Behavior

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

private def aeonglassBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card _ =>
      if card.modelId == ModelId.mkCard "WITHER" && ctx.escalation > 0 then
        [.addCombatCardDamage card.ownerId card.instanceId (Dec.ofNat (3 * ctx.escalation))]
      else [] }

def monsterHookEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("AEONGLASS", fun _ => aeonglassBehavior) ]

end Sts2Model.Content
