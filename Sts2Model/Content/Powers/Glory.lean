/- Glory monster powers. See Models.Powers/{HighVoltage,Rampart,PossessSpeed,PossessStrength}Power.cs. -/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Hook

private def highVoltageBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ownerId with
      | some owner =>
          if participants.contains owner then
            [.applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") ctx.amount .buff true (some owner)]
          else []
      | none => [] }

/-- Extra player turns only run prepareSideTurn, skipping the normal side-start pass. -/
private def rampartBehavior : HookBehavior :=
  { afterSideTurnStart := fun ctx cs side _ =>
      if side != .player then [] else
      cs.enemies.filterMap fun c =>
        if c.modelId == ModelId.mkMonster "TURRET_OPERATOR" then
          some (.gainBlock c.id (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered)
        else none }

/-- Each power instance owns its own dictionary. Keys are creature IDs, so a
    blocked application or another monster's stat loss cannot inflate a refund. -/
def possessBehavior (stat : PowerInstance) : HookBehavior :=
  { afterPowerAmountChanged := fun ctx power amount target applier _ =>
      if applier.any (fun c => ctx.ownerId == some c.id) && target.isPlayer &&
          power.modelId == stat.modelId && amount.mantissa < 0 then
        let key := toString target.id
        let stolen := ((ctx.internalData.getDec? key).getD Dec.zero).sub amount
        [(key, some (.dec stolen))]
      else []
  , afterDeath := fun ctx cs dead prevented _ =>
      if prevented || ctx.ownerId != some dead.id then [] else
      cs.allies.filterMap fun c => do
        let lost ← ctx.internalData.getDec? (toString c.id)
        return .applyPower c.id stat lost none }

def gloryPowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("HIGH_VOLTAGE_POWER", fun _ => highVoltageBehavior)
  , ("POSSESS_SPEED_POWER", fun _ => possessBehavior (mkDexterityPower 1))
  , ("POSSESS_STRENGTH_POWER", fun _ => possessBehavior (mkStrengthPower 1))
  , ("RAMPART_POWER", fun _ => rampartBehavior) ]

end Sts2Model.Content
