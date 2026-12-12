/- Underdocks monster powers. -/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

private def ravenousBehavior : HookBehavior :=
  { afterDeath := fun ctx cs target removalPrevented _ =>
      match ctx.ownerId.bind cs.findCreature with
      | some owner =>
          if !removalPrevented && owner.isAlive && owner.id != target.id && owner.side == target.side then
            [.stunMonster owner.id,
             .applyPower owner.id (mkStrengthPower ctx.amount) (Dec.ofInt ctx.amount) (some owner.id)]
          else []
      | none => [] }

private def smogId : ModelId := ModelId.mkAffliction "SMOG"

private def smogCard (card : CardInstance) : List HookEffect :=
  if card.cardType == .skill && card.affliction.isNone then
    [.afflictCard card.ownerId card.instanceId { modelId := smogId }]
  else []

private def smoggyBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      let player := cs.findPlayer card.ownerId
      if player.any (fun p => ctx.ownerId == some p.creatureId) && card.cardType == .skill then
        (player.bind (·.combatState)).elim [] fun pcs =>
          pcs.piles.allCards.flatMap smogCard
      else []
  , afterCardEnteredCombat := fun ctx cs card _ =>
      if (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) &&
          cs.startedCardTypeThisTurn card.ownerId .skill then
        smogCard card
      else []
  , afterSideTurnEnd := fun ctx cs _ participants =>
      if ctx.ownerId.any participants.contains then
        ((ctx.ownerId.bind cs.findCreature).bind (·.playerId)).toList.map fun pid =>
          .clearPlayerAffliction pid smogId
      else []
  , shouldPlay := fun ctx cs card _ =>
      !(cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) ||
        !card.affliction.any (·.modelId == smogId) }

private def shellDamageKey := "damageReceivedThisTurn"

private def hardenedShellBehavior : HookBehavior :=
  { modifyHpLostBeforeOstyLate := fun ctx target amount _ _ _ =>
      if ctx.ownerId == some target.id && !Dec.eqVal amount Dec.zero then
        let taken := ctx.internalData.getNatD shellDamageKey 0
        amount.min (Dec.ofInt (ctx.amount - Int.ofNat taken))
      else amount
  , afterDamageReceived := fun ctx _ result _ _ =>
      match ctx.ref with
      | .power owner id _ =>
          if owner == result.receiverId && !result.wasFullyBlocked then
            let taken := ctx.internalData.getNatD shellDamageKey 0 + result.unblockedDamage
            [.updatePowerData owner id [(shellDamageKey, some (.nat taken))]]
          else []
      | _ => []
  , beforeSideTurnStart := fun ctx _ _ _ =>
      match ctx.ref with
      | .power owner id _ => [.updatePowerData owner id [(shellDamageKey, none)]]
      | _ => [] }

private def asleepBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result _ _ =>
      match ctx.ref with
      | .power owner id _ =>
          if result.receiverId == owner && result.unblockedDamage > 0 then
            let plating := (cs.findCreature owner).bind (·.getPower (ModelId.mkPower "PLATING_POWER"))
            (plating.toList.map fun p => DamageReceivedEffect.removePower p.instanceId) ++
              [.stunWithMove none (some "SLASH_MOVE"), .removePower id]
          else []
      | _ => []
  , beforeSideTurnEndVeryEarly := fun ctx _ _ participants =>
      match ctx.ownerId with
      | some owner => if participants.contains owner && ctx.amount ≤ 1 then
          [.removePowerById owner (ModelId.mkPower "PLATING_POWER")] else []
      | none => []
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ => if participants.contains owner then [.decrementPower owner id] else []
      | _ => [] }

private def shriekBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result _ _ =>
      match ctx.ref with
      | .power owner id _ =>
          if result.receiverId == owner && result.unblockedDamage > 0 &&
              (cs.findCreature owner).any (fun c => Int.ofNat c.currentHp ≤ ctx.amount) then
            [.stunWithMove none (some "TERROR_MOVE"), .removePower id]
          else []
      | _ => [] }

private def steamBehavior : HookBehavior :=
  { shouldStopCombatFromEnding := fun _ => true
  , shouldCreatureBeRemovedFromCombatAfterDeath := fun ctx c => ctx.ownerId != some c.id
  , shouldPowerBeRemovedOnDeath := fun _ _ => false
  , afterDeath := fun ctx _ dead prevented _ =>
      if ctx.ownerId == some dead.id && !prevented then
        [.setMaxAndCurrentHp dead.id 999999999, .setMonsterMove dead.id "ABOUT_TO_BLOW_MOVE"]
      else [] }

private def surpriseBehavior : HookBehavior :=
  { shouldStopCombatFromEnding := fun _ => true
  , afterDeath := fun ctx _ dead prevented _ =>
      if ctx.ownerId != some dead.id || prevented then [] else
      let fat : SpawnMonsterSpec :=
        { modelId := ModelId.mkMonster "FAT_GREMLIN", initialMoveId := "SPAWNED_MOVE", slotName := "fat"
        , minHpBase := 13, maxHpBase := 17, minHpAsc := 14, maxHpAsc := 18 }
      let sneaky : SpawnMonsterSpec :=
        { modelId := ModelId.mkMonster "SNEAKY_GREMLIN", initialMoveId := "SPAWNED_MOVE", slotName := "sneaky"
        , minHpBase := 10, maxHpBase := 14, minHpAsc := 11, maxHpAsc := 15 }
      let heist := mkGenPower "HEIST_POWER" .buff .counter .instanced false
      let powers := dead.powers.filterMap fun p =>
        if p.modelId == ModelId.mkPower "THIEVERY_POWER" then
          some ({ heist with targetId := p.targetId }, p.internalData.getNatD "stolenGold" 0)
        else none
      [.spawnPair fat sneaky powers dead.id (Dec.ofScaled 11 1)] ++
        (dead.powers.map fun p => .removePower dead.id p.instanceId) }

private def heistBehavior : HookBehavior :=
  { afterDeath := fun ctx cs dead prevented _ =>
      if ctx.ownerId != some dead.id || prevented then [] else
      ((ctx.targetId.bind cs.findCreature).bind (·.playerId)).toList.map fun pid =>
        .returnGold pid ctx.amount.toNat }

def underdocksPowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("ASLEEP_POWER", fun _ => asleepBehavior)
  , ("HARDENED_SHELL_POWER", fun _ => hardenedShellBehavior)
  , ("HEIST_POWER", fun _ => heistBehavior)
  , ("RAVENOUS_POWER", fun _ => ravenousBehavior)
  , ("SHRIEK_POWER", fun _ => shriekBehavior)
  , ("SMOGGY_POWER", fun _ => smoggyBehavior)
  , ("STEAM_ERUPTION_POWER", fun _ => steamBehavior)
  , ("SURPRISE_POWER", fun _ => surpriseBehavior) ]

end Sts2Model.Content
