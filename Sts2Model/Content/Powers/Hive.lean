/-
  Act 2 `Hive` monster powers (21 powers, sorted strictly by ID).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/*.cs`.
-/
import Sts2Model.Content.Types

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

/-- `HardToKillPower`: caps HP lost before Osty to `Amount` when `target == Owner`.
    Ref: `HardToKillPower.cs:11-28` (`v0.115.0`). -/
def hardToKillBehavior : HookBehavior :=
  { modifyHpLostBeforeOstyLate := fun ctx target amount _ _ _ =>
      if ctx.ownerId != some target.id || Dec.eqVal amount Dec.zero then amount
      else Dec.min amount (Dec.ofInt ctx.amount) }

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

/-- `CrabRagePower`: when an ally dies while owner lives, gains 6 Strength, 99 unpowered Block, and removes self.
    Ref: `CrabRagePower.cs:31-40`. -/
def crabRageBehavior : HookBehavior :=
  { afterDeath := fun ctx cs dead _ _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if dead.id != owner && (cs.findCreature owner).any (fun o => o.isAlive && o.side == dead.side) then
            [ .applyPower owner (mkStrengthPower 6) (Dec.ofNat 6) (some owner)
            , .gainBlock owner (Dec.ofNat 99) BlockProps.nonCardUnpowered
            , .removePower owner instId ]
          else []
      | _ => [] }

/-- `DisintegrationPower`: deals `Amount` unpowered blockable damage to owner at `AfterSideTurnEndLate`.
    Ref: `DisintegrationPower.cs:19-26`. -/
def disintegrationBehavior : HookBehavior :=
  { afterSideTurnEndLate := fun ctx _ _ participants =>
      match ctx.ownerId with
      | some owner =>
          if participants.contains owner then
            [.dealDamage (some owner) owner (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

/-- `EscapeArtistPower`: visual countdown decrementing at owner side turn end down to 1.
    Ref: `EscapeArtistPower.cs:21-34`. -/
def escapeArtistBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner && ctx.amount > 1 then [.decrementPower owner instId] else []
      | _ => [] }

/-- `FlutterPower`: halves incoming powered attacks and decrements on unblocked powered damage,
    stunning at 0 while preserving the follow-up move.
    Ref: `FlutterPower.cs:27-56`. -/
def flutterBehavior : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx target _ props _ _ =>
      if target.any (fun t => ctx.ownerId == some t.id) && props.isPoweredAttack then
        Dec.ofScaled 5 1
      else Dec.one
  , afterDamageReceived := fun ctx cs result _ _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if result.receiverId == owner && result.unblockedDamage > 0 && result.props.isPoweredAttack then
            let stunEffects :=
              if ctx.amount ≤ 1 then
                let followUp := (cs.findCreature owner).bind fun c =>
                  if c.modelId == ModelId.mkMonster "THIEVING_HOPPER" then
                    c.monster.bind fun m =>
                      match m.stateLog.getLast?.getD m.currentMoveId with
                      | "THIEVERY_MOVE" => some "FLUTTER_MOVE"
                      | "FLUTTER_MOVE" => some "HAT_TRICK_MOVE"
                      | "HAT_TRICK_MOVE" => some "NAB_MOVE"
                      | "NAB_MOVE" | "ESCAPE_MOVE" => some "ESCAPE_MOVE"
                      | _ => none
                  else none
                [.stunWithMove none followUp]
              else []
            [.decrementPower instId] ++ stunEffects
          else []
      | _ => [] }

/-- `MindRotPower`: reduces owner's hand draw count by `Amount`, clamped at 0.
    Ref: `MindRotPower.cs:14-21`. -/
def mindRotBehavior : HookBehavior :=
  { modifyHandDraw := fun ctx player count =>
      if ctx.ownerId == some player.creatureId then
        Dec.max Dec.zero (Dec.sub count (Dec.ofInt ctx.amount))
      else count }

/-- `PersonalHivePower`: adds `Amount` random Dazed cards into attacking player's draw pile on powered hits.
    Ref: `PersonalHivePower.cs:23-42`. -/
def personalHiveBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result dealerId _ =>
      match ctx.ownerId with
      | some owner =>
          if result.receiverId == owner && result.props.isPoweredAttack && ctx.amount > 0 then
            match dealerId.bind cs.findCreature |>.bind (fun d => d.playerId.orElse fun _ => d.petOwnerId) with
            | some pid => [.addGeneratedCards pid "DAZED" .draw .random ctx.amount.toNat]
            | none => []
          else []
      | none => [] }

/-- `SlothPower`: limits owner to playing at most `Amount` cards per turn.
    Ref: `SlothPower.cs:22-51`. -/
def slothBehavior : HookBehavior :=
  { shouldPlay := fun ctx cs card _ =>
      if (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then
        Int.ofNat (ctx.internalData.getNatD InternalKey.slothCardsPlayed 0) < ctx.amount
      else true
  , beforeCardPlayed := fun ctx cs card _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if (cs.findPlayer card.ownerId).any (fun p => owner == p.creatureId) then
            let next := ctx.internalData.getNatD InternalKey.slothCardsPlayed 0 + 1
            [.updatePowerData owner instId [(InternalKey.slothCardsPlayed, some (.nat next))]]
          else []
      | _ => []
  , beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner then
            [.updatePowerData owner instId [(InternalKey.slothCardsPlayed, none)]]
          else []
      | _ => [] }

private def surroundedDirectionPatch? (cs : CombatState) (facingLeft : Bool)
    (targetId : CreatureId) : Option (List (String × Option InternalVal)) :=
  match cs.findCreature targetId with
  | none => none
  | some target =>
      if !facingLeft && target.hasPower (ModelId.mkPower "BACK_ATTACK_LEFT_POWER") then
        some [(InternalKey.surroundedFacingLeft, some (.bool true))]
      else if facingLeft && target.hasPower (ModelId.mkPower "BACK_ATTACK_RIGHT_POWER") then
        some [(InternalKey.surroundedFacingLeft, none)]
      else none

/-- `SurroundedPower`: applies 1.5x back-attack damage multiplier when attacked from behind,
    and updates facing direction on targeted card play, potion use, or opponent death.
    Ref: `SurroundedPower.cs:46-119`. -/
def surroundedBehavior : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx target _ _ dealer _ =>
      match dealer with
      | none => Dec.one
      | some d =>
          if target.any (fun t => ctx.ownerId == some t.id) then
            let facingLeft := ctx.internalData.getBoolD InternalKey.surroundedFacingLeft false
            let isBackAttack :=
              if facingLeft then d.hasPower (ModelId.mkPower "BACK_ATTACK_RIGHT_POWER")
              else d.hasPower (ModelId.mkPower "BACK_ATTACK_LEFT_POWER")
            if isBackAttack then Dec.ofScaled 15 1 else Dec.one
          else Dec.one
  , beforeCardPlayed := fun ctx cs card play =>
      match ctx.ref, play.targetId with
      | .power owner instId _, some tid =>
          if (cs.findCreature owner).any (·.playerId == some card.ownerId) then
            (surroundedDirectionPatch? cs
              (ctx.internalData.getBoolD InternalKey.surroundedFacingLeft false) tid).elim [] fun patches =>
                [.updatePowerData owner instId patches]
          else []
      | _, _ => []
  , beforePotionUsed := fun ctx cs pid _ target =>
      match ctx.ref, target with
      | .power owner instId _, some tid =>
          if cs.isInProgress && (cs.findCreature owner).any (·.playerId == some pid) then
            (surroundedDirectionPatch? cs
              (ctx.internalData.getBoolD InternalKey.surroundedFacingLeft false) tid).elim [] fun patches =>
                [.updatePowerData owner instId patches]
          else []
      | _, _ => []
  , afterDeath := fun ctx cs dead wasRemovalPrevented _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if !wasRemovalPrevented && (cs.findCreature owner).any (·.side != dead.side) then
            let hittable := cs.hittableEnemies.filter (·.id != dead.id)
            let allLeft := hittable.all (·.hasPower (ModelId.mkPower "BACK_ATTACK_LEFT_POWER"))
            let allRight := hittable.all (·.hasPower (ModelId.mkPower "BACK_ATTACK_RIGHT_POWER"))
            match hittable.head? with
            | some first =>
                if allLeft || allRight then
                  (surroundedDirectionPatch? cs
                    (ctx.internalData.getBoolD InternalKey.surroundedFacingLeft false) first.id).elim [] fun patches =>
                      [.updatePowerData owner instId patches]
                else []
            | none => []
          else []
      | _ => [] }

/-- `SwipePower`: returns stolen deck card to its original player's deck upon owner's death.
    Ref: `SwipePower.cs:50-67`. -/
def swipeBehavior : HookBehavior :=
  { afterDeath := fun ctx _ dead wasRemovalPrevented _ =>
      if !wasRemovalPrevented && ctx.ownerId == some dead.id then
        match ctx.targetId, ctx.storedCard with
        | some tid, some card => [.returnStolenDeckCard tid card]
        | _, _ => []
      else [] }

/-- `TaintedPower`: adds `Amount` incoming powered attack damage to owner; expires at owner side turn start.
    Ref: `TaintedPower.cs:19-40` (`v0.115.0`). -/
def taintedBehavior : HookBehavior :=
  { modifyDamageAdditive := fun ctx target _ props _ _ _ =>
      if target.any (fun t => ctx.ownerId == some t.id) && props.isPoweredAttack then
        Dec.ofInt ctx.amount
      else Dec.zero
  , beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if participants.contains owner then [.removePower owner instId] else []
      | _ => [] }

/-- `VitalSparkPower`: afflicts player Skills with `TAINTED` on combat start & entry;
    playing a `TAINTED` Skill applies `TAINTED_POWER` equal to `Amount`; clears on removal.
    Ref: `VitalSparkPower.cs:25-98`. -/
def vitalSparkBehavior : HookBehavior :=
  { initPowerData := fun _ _ d => d.set InternalKey.clearAfflictionOnRemove (.str "TAINTED")
  , beforeCombatStart := fun _ cs =>
      cs.allies.flatMap fun ally =>
        if !ally.isPlayer then []
        else match ally.playerId.bind cs.findPlayer |>.bind (·.combatState) with
          | none => []
          | some pcs =>
              pcs.piles.allCards.filterMap fun card =>
                if card.cardType == .skill && card.affliction.isNone then
                  some (.afflictCard card.ownerId card.instanceId { modelId := ModelId.mkAffliction "TAINTED" })
                else none
  , afterCardEnteredCombat := fun _ _ card _ =>
      if card.affliction.isNone && card.cardType == .skill then
        [.afflictCard card.ownerId card.instanceId { modelId := ModelId.mkAffliction "TAINTED" }]
      else []
  , afterCardPlayed := fun ctx cs card _ =>
      if card.affliction.any (·.modelId == ModelId.mkAffliction "TAINTED") then
        match (cs.findPlayer card.ownerId).map (·.creatureId) with
        | some playerCid =>
            [.applyPowerById playerCid (ModelId.mkPower "TAINTED_POWER") ctx.amount .debuff false none]
        | none => []
      else [] }

/-- `WasteAwayPower`: reduces owner's max energy per turn by `Amount`.
    Ref: `WasteAwayPower.cs:16-23`. -/
def wasteAwayBehavior : HookBehavior :=
  { modifyMaxEnergy := fun ctx player amount =>
      if ctx.ownerId == some player.creatureId then
        Dec.sub amount (Dec.ofInt ctx.amount)
      else amount }

/-- AmnesiaPower.cs:22–44. The penalty applies only to the owner and expires
    after the player side ends, including when the draw was clamped to zero. -/
def amnesiaBehavior : HookBehavior :=
  { modifyHandDraw := fun ctx player count =>
      if ctx.ownerId == some player.creatureId then Dec.max Dec.zero (Dec.sub count (Dec.ofNat 2))
      else count
  , afterPlayerTurnStart := fun ctx _ player => pure <|
      if ctx.ownerId == some player.creatureId then [.loseEnergy player.playerId 1] else []
  , afterSideTurnEnd := fun ctx _ side _ =>
      match ctx.ref with
      | .power owner instId _ => if side != .enemy then [.removePower owner instId] else []
      | _ => [] }

def hivePowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("AMNESIA_POWER", fun _ => amnesiaBehavior)
  , ("BACK_ATTACK_LEFT_POWER", fun _ => HookBehavior.neutral)
  , ("BACK_ATTACK_RIGHT_POWER", fun _ => HookBehavior.neutral)
  , ("CRAB_RAGE_POWER", fun _ => crabRageBehavior)
  , ("CURL_UP_POWER", fun _ => curlUpBehavior)
  , ("DISINTEGRATION_POWER", fun _ => disintegrationBehavior)
  , ("ESCAPE_ARTIST_POWER", fun _ => escapeArtistBehavior)
  , ("FLUTTER_POWER", fun _ => flutterBehavior)
  , ("HARD_TO_KILL_POWER", fun _ => hardToKillBehavior)
  , ("HATCH_POWER", fun _ => hatchBehavior)
  , ("IMBALANCED_POWER", fun _ => imbalancedBehavior)
  , ("MIND_ROT_POWER", fun _ => mindRotBehavior)
  , ("PERSONAL_HIVE_POWER", fun _ => personalHiveBehavior)
  , ("SLOTH_POWER", fun _ => slothBehavior)
  , ("SLUMBER_POWER", fun _ => slumberBehavior)
  , ("SURROUNDED_POWER", fun _ => surroundedBehavior)
  , ("SWIPE_POWER", fun _ => swipeBehavior)
  , ("TAINTED_POWER", fun _ => taintedBehavior)
  , ("TENDER_POWER", fun _ => tenderBehavior)
  , ("VITAL_SPARK_POWER", fun _ => vitalSparkBehavior)
  , ("WASTE_AWAY_POWER", fun _ => wasteAwayBehavior)
  ]

end Sts2Model.Content
