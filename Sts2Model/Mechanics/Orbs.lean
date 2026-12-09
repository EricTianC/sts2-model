/-
  Defect orb timing: Plasma triggers after turn start; other vanilla orbs trigger
  before turn end. Applying each passive is the responsibility of OrbCmd.
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Entities.Orbs/OrbQueue.cs`
  and `reference/sts2/MegaCrit.Sts2.Core.Models.Orbs/*.cs`.
-/
import Sts2Model.Command.OrbCmd

namespace Sts2Model.Mechanics

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command

/-- Plasma orb triggers at `AfterTurnStartOrbTrigger` (`PlasmaOrb.cs` line 21). -/
def triggerTurnStartOrbs (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  match cs.findPlayer pid |>.bind (·.combatState) with
  | none => cs
  | some pcs =>
      pcs.orbQueue.orbs.foldl (fun acc o =>
        if o.kind == .plasma then triggerOrbPassives acc reg pid o modSubscribers else acc) cs

/-- Lightning, Frost, Dark, Glass trigger at `BeforeTurnEndOrbTrigger`. -/
def triggerTurnEndOrbs (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  match cs.findPlayer pid |>.bind (·.combatState) with
  | none => cs
  | some pcs =>
      pcs.orbQueue.orbs.foldl (fun acc o =>
        if o.kind != .plasma then triggerOrbPassives acc reg pid o modSubscribers else acc) cs

end Sts2Model.Mechanics
