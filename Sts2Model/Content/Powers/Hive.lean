/-
  Act 2 `Hive` monster powers (`CURL_UP_POWER`, `HARD_TO_KILL_POWER`, `HATCH_POWER`,
  `IMBALANCED_POWER`, `SLUMBER_POWER`, `TENDER_POWER`).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/*.cs`.
-/
import Sts2Model.Hook.Behavior

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

/-- `CurlUpPower`: records the first powered attack card that hits its owner, then grants
    unpowered block equal to `Amount` once that card finishes playing and removes itself.
    Ref: `CurlUpPower.cs:14-70`. -/
def curlUpBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx _ result _ cardSource =>
      match ctx.ref, cardSource with
      | .power owner instId _, some card =>
          if result.receiverId == owner && result.props.isPoweredAttack &&
              (ctx.internalData.getNat? InternalKey.curlUpCardId).all (· == card.instanceId) then
            [.updatePowerData owner instId [(InternalKey.curlUpCardId, some (.nat card.instanceId))]]
          else []
      | _, _ => []
  , afterCardPlayed := fun ctx _ card _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if ctx.internalData.getNat? InternalKey.curlUpCardId == some card.instanceId then
            [ .updatePowerData owner instId [(InternalKey.curlUpCardId, none)]
            , .gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered
            , .removePower owner instId ]
          else []
      | _ => [] }

/-- `HardToKillPower`: caps incoming damage to `Amount` when `target == Owner`.
    Ref: `HardToKillPower.cs:9-28`. -/
def hardToKillBehavior : HookBehavior :=
  { modifyDamageCap := fun ctx target _ _ _ =>
      if target.any (fun t => ctx.ownerId == some t.id) then Dec.ofInt ctx.amount else Dec.maxDecimal }

/-- `HatchPower`: decrements by 1 at the end of its owner's side turn.
    Ref: `HatchPower.cs:12-25`. -/
def hatchBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner then [.decrementPower owner instId] else []
      | _ => [] }

/-- `ImbalancedPower`: if owner's hit is fully blocked, sets `BOWLBUG_ROCK` off-balance or stuns other creatures.
    Ref: `ImbalancedPower.cs:11-32`. -/
def imbalancedBehavior : HookBehavior :=
  { afterDamageGiven := fun ctx cs result dealer _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if dealer == some owner && result.wasFullyBlocked then
            if (cs.findCreature owner).any (fun c => c.monster.any (·.modelId == ModelId.mkMonster "BOWLBUG_ROCK")) then
              some (.updatePowerData owner instId [(InternalKey.imbalancedOffBalance, some (.bool true))])
            else
              some (.stunCreature owner none)
          else none
      | _ => none }

/-- `SlumberPower`: decrements on unblocked damage (stunning `SLUMBERING_BEETLE` into `WAKE_UP_MOVE`
    with follow-up `ROLL_OUT_MOVE` at 0) and at owner side turn end (removing `PLATING_POWER` at 0).
    Ref: `SlumberPower.cs:15-52`, `SlumberingBeetle.cs:95-107`. -/
def slumberBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result _ _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if result.receiverId == owner && result.unblockedDamage > 0 then
            let wake := ctx.amount ≤ 1 &&
              (cs.findCreature owner).any (fun c => c.monster.any (·.modelId == ModelId.mkMonster "SLUMBERING_BEETLE"))
            [.decrementPower instId] ++
              (if wake then [.stunWithMove (some "WAKE_UP_MOVE") (some "ROLL_OUT_MOVE")] else [])
          else []
      | _ => []
  , afterSideTurnEnd := fun ctx cs _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner then
            let wake := ctx.amount ≤ 1 &&
              (cs.findCreature owner).any (fun c => c.monster.any (·.modelId == ModelId.mkMonster "SLUMBERING_BEETLE"))
            [.decrementPower owner instId] ++
              (if wake then [.removePowerById owner (ModelId.mkPower "PLATING_POWER")] else [])
          else []
      | _ => [] }

/-- `TenderPower`: reduces Strength and Dexterity by 1 per card played by owner's player this turn,
    then restores the accumulated count at owner side turn end.
    Ref: `TenderPower.cs:14-64`. -/
def tenderBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if (cs.findCreature owner).any (fun c => c.playerId == some card.ownerId) then
            let next := ctx.internalData.getNatD InternalKey.tenderCardsPlayed 0 + 1
            [ .updatePowerData owner instId [(InternalKey.tenderCardsPlayed, some (.nat next))]
            , .applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") (-1) .buff true ctx.applierId
            , .applyPowerById owner (ModelId.mkPower "DEXTERITY_POWER") (-1) .buff true ctx.applierId ]
          else []
      | _ => []
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner then
            let played := ctx.internalData.getNatD InternalKey.tenderCardsPlayed 0
            if played > 0 then
              [ .applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") (Int.ofNat played) .buff true ctx.applierId
              , .applyPowerById owner (ModelId.mkPower "DEXTERITY_POWER") (Int.ofNat played) .buff true ctx.applierId
              , .updatePowerData owner instId [(InternalKey.tenderCardsPlayed, none)] ]
            else []
          else []
      | _ => [] }

def hivePowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("CURL_UP_POWER", fun _ => curlUpBehavior)
  , ("HARD_TO_KILL_POWER", fun _ => hardToKillBehavior)
  , ("HATCH_POWER", fun _ => hatchBehavior)
  , ("IMBALANCED_POWER", fun _ => imbalancedBehavior)
  , ("SLUMBER_POWER", fun _ => slumberBehavior)
  , ("TENDER_POWER", fun _ => tenderBehavior)
  ]

end Sts2Model.Content
