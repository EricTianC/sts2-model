/- Underdocks monster powers from RavenousPower.cs and SmoggyPower.cs. -/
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

def underdocksPowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("RAVENOUS_POWER", fun _ => ravenousBehavior)
  , ("SMOGGY_POWER", fun _ => smoggyBehavior) ]

end Sts2Model.Content
