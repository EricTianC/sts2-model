/-
  Character-specific and mechanic-coupled Power behaviors
  (Necrobinder Osty/Soul, Regent Stars, Fool Arrows/Melody/Stretch).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/*.cs`
-/
import Sts2Model.Content.Powers.Combat
import Sts2Model.Mechanics.Necrobinder
import Sts2Model.Mechanics.Fool
import Sts2Model.Mechanics.Melody

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Mechanics

/-- `NecroMasteryPower.AfterCurrentHpChanged`: only its owner's Osty, including lethal damage. -/
def necroMasteryBehavior : HookBehavior :=
  { afterHpLostDamageEnemies := fun ctx cs pet lost => do
      if lost == 0 || pet.modelId != ostyMonsterModelId || ctx.amount <= 0 then none else do
        let owner ← ctx.ownerId
        let player ← pet.petOwnerId.bind cs.findPlayer
        if player.creatureId == owner then some (owner, (Dec.ofNat lost).mul (Dec.ofInt ctx.amount))
        else none }

def sicEmBehavior : HookBehavior :=
  { afterDamageGiven := fun ctx cs result dealer _ => do
      let .power owner iid _ := ctx.ref | none
      if result.receiverId != owner then none else do
        let osty ← dealer.bind cs.findCreature
        if osty.modelId != ostyMonsterModelId then none else do
          let player ← osty.petOwnerId.bind cs.findPlayer
          let target ← cs.findCreature owner
          let power ← target.powers.find? (·.instanceId == iid)
          if power.applierId == some player.creatureId then
            some (.summonExistingPet osty.id (Dec.ofInt power.amount))
          else none
    afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner iid _ => if participants.contains owner then [.removePower owner iid] else []
      | _ => [] }

/-- `DieForYouPower`: redirects powered hits to living Osty. Its registered
    `ShouldAllowHitting` also rejects a dead target, even one other than Osty. -/
def dieForYouBehavior (cs : CombatState) : HookBehavior :=
  { modifyUnblockedDamageTarget := fun ctx curTarget _amt props _dealer =>
      match ctx.ownerId |>.bind cs.findCreature with
      | none => curTarget
      | some osty =>
          match osty.petOwnerId |>.bind cs.findPlayer with
          | none => curTarget
          | some petOwner =>
              if curTarget != petOwner.creatureId then curTarget
              else if osty.isDead then curTarget
              else if !props.isPoweredAttack then curTarget
              else osty.id
  , shouldAllowHitting := fun _ target => target.isAlive
  , shouldPowerBeRemovedOnDeath := fun _ _ => false }

private def afterOwnerSoul (effect : ListenerCtx → PlayerId → HookEffect) : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      if card.modelId == ModelId.mkCard "SOUL" &&
          (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then
        [effect ctx card.ownerId]
      else [] }

private def childOfTheStarsBehavior : HookBehavior :=
  { afterStarsSpent := fun ctx player amount =>
      if amount > 0 && ctx.ownerId == some player.creatureId then
        [.gainBlock player.creatureId (Dec.ofInt (ctx.amount * Int.ofNat amount)) BlockProps.nonCardUnpowered]
      else [] }

def stretchPowerId : ModelId := ModelId.mkPower "STRETCH_POWER"

def stretchMatchesPlay (bound : StretchPlay) (play : CardPlay) : Bool :=
  bound.cardId == play.cardId && bound.playIndex == play.playIndex

private def qualifiesForStretch (card : CardInstance) : Bool :=
  card.gainsBlock || card.enchantment.any (·.onPlayBlock.isSome)

def stretchBehavior (cs : CombatState) : HookBehavior :=
  { beforeCardPlayed := fun ctx state card play =>
      match ctx.ref with
      | .power owner id _ =>
          if (StretchPlay.fromData ctx.internalData).isNone && qualifiesForStretch card &&
              (state.findPlayer play.playerId).any (·.creatureId == owner) then
            [.updatePowerData owner id (StretchPlay.toPatches (some ⟨play.cardId, play.playIndex, ctx.amount, false⟩))]
          else []
      | _ => []
    modifyBlockAdditive := fun ctx _ _ props source play =>
      if !props.isPoweredCardOrMonsterMoveBlock then Dec.zero else
      match source with
      | none => Dec.zero
      | some card =>
          let owner := (cs.findPlayer card.ownerId).map (·.creatureId)
          if owner != ctx.ownerId then Dec.zero else
          let eligible := match play, StretchPlay.fromData ctx.internalData with
            | none, none => qualifiesForStretch card
            | some active, some bound => stretchMatchesPlay bound active && active.playerId == card.ownerId
            | _, _ => false
          if eligible then Dec.ofInt ctx.amount else Dec.zero
    afterModifyBlockForPlay := fun ctx play =>
      match StretchPlay.fromData ctx.internalData with
      | some bound =>
          if stretchMatchesPlay bound play && !bound.used then
            StretchPlay.toPatches (some { bound with used := true })
          else []
      | none => []
    afterCardPlayed := fun ctx _ _ play =>
      match ctx.ref, StretchPlay.fromData ctx.internalData with
      | .power owner id _, some bound =>
          if !stretchMatchesPlay bound play then [] else
          let clear := HookEffect.updatePowerData owner id (StretchPlay.toPatches none)
          if bound.used then [clear, .modifyPowerAmount owner id (-bound.startedAmount)] else [clear]
      | _, _ => [] }

private def impaledBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result dealer _ =>
      let effect : Option DamageReceivedEffect := do
        if !result.props.isPoweredAttack then none else
        let .power target id _ := ctx.ref | none
        if target != result.receiverId then none else
        let applier ← dealer
        let power ← (cs.findCreature target).bind (fun c => c.powers.find? (·.instanceId == id))
        if power.applierId == some applier then some (.impaledHit id) else none
      effect.toList }

private def coveringFireBehavior : HookBehavior :=
  { afterArrowShot := fun ctx cs shooter _ source =>
      if source.isNone || ctx.ownerId != some shooter.creatureId then []
      else match cs.findCreature shooter.creatureId with
        | none => []
        | some owner =>
            (cs.getTeammatesOf owner.side).filterMap fun ally =>
              if ally.isAlive && ally.isPlayer && ally.id != owner.id then
                some (.gainBlock ally.id (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered)
              else none }

private def explosiveArrowsBehavior : HookBehavior :=
  { afterArrowImpaled := fun ctx shooter =>
      if ctx.ownerId == some shooter.creatureId then
        [.damageEnemies shooter.creatureId (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered] else [] }

private def yahBehavior : HookBehavior :=
  { afterArrowDislodged := fun ctx shooter _ _ =>
      match ctx.ref with
      | .power owner id _ =>
          if owner == shooter.creatureId then some (.triggerYah owner id shooter.playerId (Dec.ofInt ctx.amount))
          else none
      | _ => none
  , beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ =>
          if participants.contains owner then [.updatePowerData owner id [(InternalKey.yahTriggered, none)]] else []
      | _ => [] }

private def aimBehavior : HookBehavior :=
  { modifyDamageAdditive := fun ctx _ _ props dealer source =>
      if props.isPoweredAttack && props.fromArrow && dealer.any (fun c => ctx.ownerId == some c.id) &&
          matchesAttackSource ctx source then
        Dec.ofInt (if source.any (fun c => c.modelId == ModelId.mkCard "HEAVY_SHOT") then 2 * ctx.amount else ctx.amount)
      else Dec.zero }

private def quietusBehavior : HookBehavior :=
  { afterArrowShot := fun ctx _ shooter slot source =>
      if ctx.ownerId != some shooter.creatureId || source.isNone then []
      else slot.elim [] (fun idx => [.markArrowForDestruction shooter.playerId idx])
  , modifyDamageMultiplicative := fun ctx _ _ props dealer source =>
      if props.isPoweredAttack && props.fromArrow && dealer.any (fun c => ctx.ownerId == some c.id) &&
          matchesAttackSource ctx source then
        Dec.ofInt ctx.amount
      else Dec.one
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ => if participants.contains owner then [.removePower owner id] else []
      | _ => [] }

private def arrowPercentDamageBehavior (atTarget : Bool) : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx target _ props dealer _ =>
      let creature := if atTarget then target else dealer
      if props.isPoweredAttack && props.fromArrow && creature.any (fun c => ctx.ownerId == some c.id) then
        Dec.ofScaled (100 + ctx.amount) 2
      else Dec.one
  , afterSideTurnEnd := fun ctx _ side _ =>
      match ctx.ref with
      | .power owner id _ => if atTarget && side == .player then [.removePower owner id] else []
      | _ => [] }

private def freeCardApplies (cs : CombatState) (ctx : ListenerCtx) (card : CardInstance) : Bool :=
  (cs.findPlayer card.ownerId).any fun p =>
    ctx.ownerId == some p.creatureId && p.combatState.any fun pcs =>
      pcs.piles.hand.any (·.instanceId == card.instanceId) ||
        pcs.piles.play.any (·.instanceId == card.instanceId)

private def freeCardBehavior (cs : CombatState) : HookBehavior :=
  { modifyEnergyCostInCombatLate := fun ctx card amount =>
      if freeCardApplies cs ctx card then Dec.zero else amount
    beforeCardPlayed := fun ctx state card _ =>
      match ctx.ref with
      | .power owner id _ =>
          if freeCardApplies state ctx card then [.modifyPowerAmount owner id (-1)] else []
      | _ => [] }

private def tuneBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx cs side _ =>
      if side == .enemy then [] else
      match ctx.ownerId.bind cs.findCreature with
      | some owner =>
          if owner.playerId.any (fun pid => playedTagThisTurn cs pid .ki) then
            [.applyPowerById owner.id freeCardPowerId ctx.amount]
          else []
      | none => [] }

def lostLuteBehavior : HookBehavior :=
  { afterCardPlayedAutoPlayTop := fun ctx cs card play => do
      if !card.tags.any isMelodyTag || (cs.findPlayer play.playerId).map (·.creatureId) != ctx.ownerId then
        return 0
      unless cs.historyComplete do throw s!"missing combat history for card: {card.modelId.entry}"
      return firstStartedMelodyCount cs play.playerId card.tags * ctx.amount.toNat }

def violentChordBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card play =>
      match ctx.ownerId with
      | some owner =>
          if (cs.findPlayer card.ownerId).any (·.creatureId == owner) &&
              card.tags.contains .wah && isFirstMelodyPlayThisTurn cs play .wah then
            [.damageEnemies owner (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

def lullabyBehavior : HookBehavior :=
  { initPowerData := fun cs target d =>
      if target.playerId.any (completedMelody cs) then
        d.setBool InternalKey.lullabyTriggered true
      else d
    beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ =>
          if ctx.internalData.getBoolD InternalKey.lullabyTriggered false && participants.contains owner then
            [.updatePowerData owner id [(InternalKey.lullabyTriggered, none)]]
          else []
      | _ => []
    afterCardPlayed := fun ctx cs card _ =>
      match ctx.ref with
      | .power owner id _ =>
          if cs.isInProgress && !ctx.internalData.getBoolD InternalKey.lullabyTriggered false &&
              (cs.findPlayer card.ownerId).any (·.creatureId == owner) && completedMelody cs card.ownerId then
            [ .updatePowerData owner id [(InternalKey.lullabyTriggered, some (.bool true))]
            , .gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered ]
          else []
      | _ => [] }

def characterPowerEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("DIE_FOR_YOU_POWER", dieForYouBehavior)
  , ("SIC_EM_POWER", fun _ => sicEmBehavior)
  , ("NECRO_MASTERY_POWER", fun _ => necroMasteryBehavior)
  , ("HAUNT_POWER", fun _ =>
      afterOwnerSoul fun ctx _ => .damageRandomEnemy none (Dec.ofInt ctx.amount) DamageProps.nonCardHpLoss)
  , ("DEVOUR_LIFE_POWER", fun _ =>
      afterOwnerSoul fun ctx pid => .summonOsty pid (Dec.ofInt ctx.amount))
  , ("CHILD_OF_THE_STARS_POWER", fun _ => childOfTheStarsBehavior)
  , ("STRETCH_POWER", stretchBehavior)
  , ("IMPALED_POWER", fun _ => impaledBehavior)
  , ("COVERING_FIRE_POWER", fun _ => coveringFireBehavior)
  , ("EXPLOSIVE_ARROWS_POWER", fun _ => explosiveArrowsBehavior)
  , ("YAH_POWER", fun _ => yahBehavior)
  , ("AIM_POWER", fun _ => aimBehavior)
  , ("QUIETUS_POWER", fun _ => quietusBehavior)
  , ("HONING_POWER", fun _ => arrowPercentDamageBehavior false)
  , ("DISLIKE_YOU_POWER", fun _ => arrowPercentDamageBehavior true)
  , ("FREE_CARD_POWER", freeCardBehavior)
  , ("TUNE_POWER", fun _ => tuneBehavior)
  , ("LOST_LUTE_POWER", fun _ => lostLuteBehavior)
  , ("VIOLENT_CHORD_POWER", fun _ => violentChordBehavior)
  , ("LULLABY_POWER", fun _ => lullabyBehavior)
  ]

end Sts2Model.Content
