/-
  Card-play, draw, discard, exhaust, generation, and shuffle Relic behaviors.
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Relics/*.cs`
-/
import Sts2Model.Content.Relics.Combat
import Sts2Model.Mechanics.Melody

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Mechanics

private def ownSideDiscardRelic (effect : CreatureId → HookEffect) : HookBehavior :=
  { afterCardDiscarded := fun ctx state card =>
      match ctx.ownerId.bind state.findCreature with
      | some owner =>
          if ctx.playerId == some card.ownerId && owner.side == state.currentSide then [effect owner.id] else []
      | none => [] }

private def cardCountRelic (kind : CardType) (threshold : Nat)
    (reward : PlayerId → CreatureId → HookEffect) (countWhenStopped : Bool := false) : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      match ctx.ownerId with
      | some owner =>
          if ctx.playerId != some card.ownerId || card.cardType != kind ||
              (!cs.isInProgress && !countWhenStopped) then []
          else
            let count := ctx.amount.toNat + 1
            let tick : HookEffect := .setRelicCounter card.ownerId ctx.ref.modelId count
            if cs.isInProgress && count % threshold == 0 then [tick, reward card.ownerId owner]
            else [tick]
      | none => [] }

private def turnAttackCountRelic (resetAfterCombat : Bool) (reward : PlayerId → CreatureId → HookEffect) :
    HookBehavior :=
  { cardCountRelic .attack 3 reward with
    beforeSideTurnStart := fun ctx _ _ participants => resetParticipatingRelicCount ctx participants
    afterCombatEnd := fun ctx _ => if resetAfterCombat then resetRelicCount ctx else [] }

private def kusarigamaBehavior : HookBehavior :=
  { cardCountRelic .attack 3 (fun _ owner =>
      .damageRandomEnemy (some owner) (Dec.ofNat 6) DamageProps.nonCardUnpowered) with
    beforeCombatStart := fun ctx _ => resetRelicCount ctx
    afterSideTurnEnd := fun ctx _ _ participants => resetParticipatingRelicCount ctx participants
    afterCombatEnd := fun ctx _ => resetRelicCount ctx }

private def letterOpenerBehavior : HookBehavior :=
  { cardCountRelic .skill 3 (fun _ owner =>
      .damageEnemies owner (Dec.ofNat 5) DamageProps.nonCardUnpowered) with
    beforeCombatStart := fun ctx _ => resetRelicCount ctx
    afterSideTurnStart := fun ctx cs _ participants =>
      if ((ctx.playerId.bind cs.findPlayer).bind (·.combatState)).any (·.turnNumber != 1) then
        resetParticipatingRelicCount ctx participants else [] }

private def intimidatingHelmetBehavior : HookBehavior :=
  { beforeCardPlayed := fun ctx _ card play =>
      if ctx.playerId == some card.ownerId && play.energyValue.getD play.energySpent >= 2 then
        ctx.ownerId.elim [] fun owner => [.gainBlock owner (Dec.ofNat 4) BlockProps.nonCardUnpowered]
      else [] }

private def ivoryTileBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx _ card play =>
      if ctx.playerId == some card.ownerId && play.energyValue.getD play.energySpent >= 3 then
        [.gainEnergy card.ownerId 1]
      else [] }

private def fertilizerBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card creator =>
      match ctx.ref, creator with
      | .relic owner _, some p =>
          if owner == p.playerId && card.modelId == ModelId.mkCard "SADNESS" then
            [.applyPowerById p.creatureId (ModelId.mkPower "STRENGTH_POWER") 1 .buff true]
          else []
      | _, _ => [] }

private def regaliteBehavior : HookBehavior :=
  { turnLimitedRelic with afterCardGenerated := fun ctx _ creator =>
      match ctx.ref, creator with
      | .relic pid mid, some p =>
          if p.playerId == pid && ctx.amount ≤ 0 then
            [.setRelicCounter pid mid 1, .gainBlock p.creatureId (Dec.ofNat 4) BlockProps.nonCardUnpowered]
          else []
      | _, _ => [] }

private def miniRegentBehavior : HookBehavior :=
  { turnLimitedRelic with afterStarsSpent := fun ctx spender _ =>
      match ctx.ref with
      | .relic pid mid =>
          if spender.playerId == pid && ctx.amount ≤ 0 then
            [.setRelicCounter pid mid 1, .applyPowerById spender.creatureId (ModelId.mkPower "STRENGTH_POWER") 1 .buff true]
          else []
      | _ => [] }

private def galacticDustBehavior : HookBehavior :=
  { afterStarsSpent := fun ctx spender amount =>
      match ctx.ref with
      | .relic pid mid =>
          if spender.playerId != pid then []
          else
            let total := ctx.amount.toNat + amount
            if total < 10 then [.setRelicCounter pid mid total]
            else
              -- `Mathf.FloorToInt((float)StarsSpent / StarsPerBlock)`: truncate the positive f32 ratio.
              let sets := ((Float32.ofInt total / Float32.ofInt 10).toUInt64).toNat
              [.setRelicCounter pid mid total,
               .gainBlock spender.creatureId (Dec.ofNat (sets * 10)) BlockProps.nonCardUnpowered,
               .setRelicCounter pid mid (total % 10)]
      | _ => [] }

private def permafrostBehavior : HookBehavior :=
  { afterCombatRoomEntered := fun ctx _ => resetRelicCount ctx
    afterCardPlayed := fun ctx cs card _ =>
      if cs.isInProgress && ctx.amount ≤ 0 && ctx.playerId == some card.ownerId && card.cardType == .power then
        ctx.ownerId.elim [] fun owner =>
          [.setRelicCounter card.ownerId ctx.ref.modelId 1, .gainBlock owner (Dec.ofNat 7) BlockProps.nonCardUnpowered]
      else [] }

private def tuningForkBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx _ card _ =>
      if ctx.playerId != some card.ownerId || card.cardType != .skill then []
      else ctx.ownerId.elim [] fun owner =>
        let count := ctx.amount.toNat + 1
        let update := HookEffect.setRelicCounter card.ownerId ctx.ref.modelId
        if count ≥ 10 then
          [update count, .gainBlock owner (Dec.ofNat 7) BlockProps.nonCardUnpowered, update (Int.ofNat (count - 10))]
        else [update count] }

private def rippleBasinBehavior : HookBehavior :=
  { beforeSideTurnStart := fun ctx _ _ participants =>
      if ctx.ownerId.any participants.contains then
        ctx.playerId.elim [] fun pid =>
          [.updateRelicData pid ctx.ref.modelId [(InternalKey.relicActive, some (.bool true))]]
      else []
    afterCardPlayed := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId && card.cardType == .attack then clearRelicActive ctx else []
    afterCombatEnd := fun ctx _ => clearRelicActive ctx
    beforeSideTurnEnd := fun ctx cs _ participants =>
      match ctx.playerId, ctx.ownerId with
      | some pid, some owner =>
          if participants.contains owner && !cs.finishedCardTypeThisTurn pid .attack then
            [ .updateRelicData pid ctx.ref.modelId [(InternalKey.relicActive, none)]
            , .gainBlock owner (Dec.ofNat 4) BlockProps.nonCardUnpowered ]
          else []
      | _, _ => [] }

private def throwingAxeBehavior : HookBehavior :=
  { modifyCardPlayCount := fun ctx _ card _ _ count =>
      if ctx.amount ≤ 0 && ctx.playerId == some card.ownerId then count + 1 else count
    afterModifyingCardPlayCount := fun ctx card => [.setRelicCounter card.ownerId ctx.ref.modelId 1]
    afterCombatRoomEntered := fun ctx _ => resetRelicCount ctx
    afterCombatEnd := fun ctx _ => resetRelicCount ctx }

private def ownerShuffleRelic (effect : Player → ShuffleHookEffect) : HookBehavior :=
  { afterShuffle := fun ctx player =>
      if ctx.playerId == some player.playerId then [effect player] else [] }

private def burningSticksBehavior : HookBehavior :=
  let reset := fun (ctx : ListenerCtx) =>
    match ctx.ref with
    | .relic pid mid => if ctx.amount != 0 then [.setRelicCounter pid mid 0] else []
    | _ => []
  let triggers := fun (ctx : ListenerCtx) (card : CardInstance) =>
    ctx.playerId == some card.ownerId && card.cardType == .skill && ctx.amount ≤ 0
  { afterCombatRoomEntered := fun ctx _ => reset ctx
    afterCombatEnd := fun ctx _ => reset ctx
    afterCardExhausted := fun ctx _ card _ =>
      if triggers ctx card then [.setRelicCounter card.ownerId ctx.ref.modelId 1] else []
    afterCardExhaustedPile := fun ctx _ card _ => if triggers ctx card then [.cloneToHand card] else [] }

private def jossPaperBehavior : HookBehavior :=
  let owner := fun (ctx : ListenerCtx) (participants : List CreatureId) =>
    ctx.ownerId.any participants.contains
  let ethCount (ctx : ListenerCtx) : Nat :=
    ctx.internalData.getNatD InternalKey.jossPaperEtherealCount 0
  let clear := fun (ctx : ListenerCtx) (pid : PlayerId) =>
    if ethCount ctx > 0 then
      [.updateRelicData pid ctx.ref.modelId [(InternalKey.jossPaperEtherealCount, none)]]
    else []
  let draw := fun (pid : PlayerId) (total : Nat) =>
    if total ≥ 5 then [.draw pid (total / 5)] else []
  { afterCombatEnd := fun ctx _ => ctx.playerId.elim [] (clear ctx)
    afterCardExhausted := fun ctx _ card ethereal =>
      if ctx.playerId != some card.ownerId then []
      else if ethereal then
        [.updateRelicData card.ownerId ctx.ref.modelId
          [(InternalKey.jossPaperEtherealCount, some (.nat (ethCount ctx + 1)))]]
      else [.setRelicCounter card.ownerId ctx.ref.modelId ((ctx.amount.toNat + 1) % 5)]
    afterCardExhaustedPile := fun ctx _ card ethereal =>
      if ethereal || ctx.playerId != some card.ownerId then [] else draw card.ownerId (ctx.amount.toNat + 1)
    afterSideTurnEnd := fun ctx _ _ participants =>
      if !owner ctx participants then []
      else ctx.playerId.elim [] fun pid =>
        let eth := ethCount ctx
        let total := ctx.amount.toNat + eth
        if eth == 0 && ctx.amount ≥ 0 && total < 5 then []
        else clear ctx pid ++ [.setRelicCounter pid ctx.ref.modelId (total % 5)]
    afterSideTurnEndPile := fun ctx _ _ participants =>
      if !owner ctx participants then []
      else ctx.playerId.elim [] fun pid => draw pid (ctx.amount.toNat + ethCount ctx) }

private def forgottenSoulBehavior : HookBehavior :=
  { afterCardExhausted := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId then [.damageRandomEnemy ctx.ownerId Dec.one DamageProps.nonCardUnpowered]
      else [] }

private def helicalDartBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId && card.hasTag .shiv then
        ctx.ownerId.elim [] fun owner => [.applyPowerById owner (ModelId.mkPower "HELICAL_DART_POWER") 1]
      else [] }

private def penNibBehavior (cs : CombatState) : HookBehavior :=
  { beforeCardPlayed := fun ctx _ card _ =>
      if ctx.playerId != some card.ownerId || card.cardType != .attack then []
      else
        let count := (ctx.amount.toNat + 1) % 10
        let bound := if count == 0 then some card.instanceId else ctx.internalData.getNat? InternalKey.attackToDoubleCardId
        [ .setRelicCounter card.ownerId ctx.ref.modelId count
        , .updateRelicData card.ownerId ctx.ref.modelId [(InternalKey.attackToDoubleCardId, bound.map .nat)] ]
    afterCardPlayed := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId &&
          ctx.internalData.getNat? InternalKey.attackToDoubleCardId == some card.instanceId then
        [ .setRelicCounter card.ownerId ctx.ref.modelId ctx.amount
        , .updateRelicData card.ownerId ctx.ref.modelId [(InternalKey.attackToDoubleCardId, none)] ]
      else []
    modifyDamageMultiplicative := fun ctx _ _ props dealer source =>
      match ctx.ownerId, ctx.playerId, dealer, source with
      | some owner, some pid, some attacker, some card =>
          if !props.isPoweredAttack then Dec.one
          else
            let findsOsty := fun () =>
              (cs.allies.find? fun c : Creature =>
                c.petOwnerId == some pid && c.modelId == ModelId.mkMonster "OSTY").any (·.id == attacker.id)
            if attacker.id != owner && !findsOsty () then Dec.one
            else
              let applies : Bool := match ctx.internalData.getNat? InternalKey.attackToDoubleCardId with
                | some bound => card.ownerId == pid && card.instanceId == bound
                | none =>
                    ctx.amount == 9 && !((cs.findPlayer card.ownerId).bind (·.combatState)).any
                      (fun pcs => pcs.piles.play.any (·.instanceId == card.instanceId))
              if applies then Dec.ofNat 2 else Dec.one
      | _, _, _, _ => Dec.one }

private def boneFluteBehavior : HookBehavior :=
  { afterAttack := fun ctx cs attack =>
      match ctx.ownerId, ctx.playerId with
      | some body, some pid =>
          if (cs.findCreature attack.attacker).any (fun attacker =>
              attacker.modelId == ModelId.mkMonster "OSTY" && attacker.petOwnerId == some pid) then
            [.run (.gainBlock body (Dec.ofNat 2) BlockProps.nonCardUnpowered)]
          else []
      | _, _ => [] }

def conductorsBatonBehavior : HookBehavior :=
  let clear := fun (ctx : ListenerCtx) =>
    if ctx.internalData.getBoolD InternalKey.conductorsBatonTriggered false ||
        !(ctx.internalData.getNatListD InternalKey.conductorsBatonPaidCompletions []).isEmpty then
      ctx.playerId.elim [] fun pid =>
        [.updateRelicData pid ctx.ref.modelId
          [(InternalKey.conductorsBatonPaidCompletions, none), (InternalKey.conductorsBatonTriggered, none)]]
    else []
  { beforeSideTurnStart := fun ctx _ _ participants =>
      if ctx.ownerId.any participants.contains then clear ctx else []
    afterCombatEnd := fun ctx _ => clear ctx
    afterCardPlayed := fun ctx cs card play =>
      match ctx.ownerId, ctx.playerId with
      | some owner, some pid =>
          if cs.isInProgress && card.ownerId == pid then
            match allMelodiesCompletionPlay cs play card.tags with
            | some completion =>
                let paid := ctx.internalData.getNatListD InternalKey.conductorsBatonPaidCompletions []
                if paid.contains completion then []
                else
                  [ .updateRelicData pid ctx.ref.modelId
                      [(InternalKey.conductorsBatonPaidCompletions, some (.natList (paid ++ [completion])))]
                  , .applyPowerById owner (ModelId.mkPower "CONDUCTORS_BATON_POWER") 1 .buff false (some owner) false .single ]
            | none => []
          else []
      | _, _ => [] }

private def artOfWarBehavior : HookBehavior :=
  let clearAll (ctx : ListenerCtx) : List HookEffect :=
    ctx.playerId.elim [] fun pid =>
      [.updateRelicData pid ctx.ref.modelId
        [(InternalKey.artOfWarAttacksLastTurn, none), (InternalKey.artOfWarAttacksThisTurn, none)]]
  { afterCombatEnd := fun ctx _ => clearAll ctx
    afterCardPlayed := fun ctx cs card _ =>
      if ctx.playerId == some card.ownerId && cs.isInProgress && card.cardType == .attack &&
          !ctx.internalData.getBoolD InternalKey.artOfWarAttacksLastTurn false then
        [.updateRelicData card.ownerId ctx.ref.modelId [(InternalKey.artOfWarAttacksThisTurn, some (.bool true))]]
      else []
    afterSideTurnEnd := fun ctx _ _ participants =>
      if !ctx.ownerId.any participants.contains then []
      else
        let thisTurn := ctx.internalData.getBoolD InternalKey.artOfWarAttacksThisTurn false
        ctx.playerId.elim [] fun pid =>
          [.updateRelicData pid ctx.ref.modelId
            [ (InternalKey.artOfWarAttacksLastTurn, if thisTurn then some (.bool true) else none)
            , (InternalKey.artOfWarAttacksThisTurn, none) ]]
    afterEnergyReset := fun ctx player =>
      if ctx.playerId == some player.playerId && player.combatState.any (·.turnNumber > 1) then
        let gain := if !ctx.internalData.getBoolD InternalKey.artOfWarAttacksLastTurn false then
          [.gainEnergy player.playerId 1] else []
        gain ++ clearAll ctx
      else [] }

private def mummifiedHandBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      if cs.isInProgress && ctx.playerId == some card.ownerId && card.cardType == .power then
        [.makeRandomHandCardFreeThisTurn card.ownerId]
      else [] }

private def pendulumBehavior : HookBehavior :=
  { beforeHandDraw := fun ctx _ player =>
      if ctx.playerId == some player.playerId then
        let next := (ctx.amount.toNat + 1) % 3
        [.run (.setRelicCounter player.playerId ctx.ref.modelId next)]
      else []
    modifyHandDraw := fun ctx player count =>
      if ctx.playerId == some player.playerId && ctx.amount == 0 then count.add Dec.one else count }

private def rainbowRingBehavior : HookBehavior :=
  let reset (ctx : ListenerCtx) : List HookEffect :=
    ctx.playerId.elim [] fun pid =>
      [.updateRelicData pid ctx.ref.modelId
        [ (InternalKey.rainbowRingAttack, none)
        , (InternalKey.rainbowRingSkill, none)
        , (InternalKey.rainbowRingPower, none)
        , (InternalKey.rainbowRingActivated, none) ]]
  { beforeSideTurnStart := fun ctx _ _ participants =>
      if ctx.ownerId.any participants.contains then reset ctx else []
    afterCombatEnd := fun ctx _ => reset ctx
    afterCardPlayed := fun ctx cs card _ =>
      match ctx.ownerId, ctx.playerId with
      | some owner, some pid =>
          if cs.isInProgress && card.ownerId == pid &&
              !ctx.internalData.getBoolD InternalKey.rainbowRingActivated false then
            let atk := ctx.internalData.getBoolD InternalKey.rainbowRingAttack false || card.cardType == .attack
            let skl := ctx.internalData.getBoolD InternalKey.rainbowRingSkill false || card.cardType == .skill
            let pwr := ctx.internalData.getBoolD InternalKey.rainbowRingPower false || card.cardType == .power
            if atk && skl && pwr then
              [ .updateRelicData pid ctx.ref.modelId
                  [ (InternalKey.rainbowRingAttack, some (.bool true))
                  , (InternalKey.rainbowRingSkill, some (.bool true))
                  , (InternalKey.rainbowRingPower, some (.bool true))
                  , (InternalKey.rainbowRingActivated, some (.bool true)) ]
              , .applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") 1 .buff true (some owner)
              , .applyPowerById owner (ModelId.mkPower "DEXTERITY_POWER") 1 .buff true (some owner) ]
            else
              let patches : List (String × Option InternalVal) :=
                (if card.cardType == .attack then [(InternalKey.rainbowRingAttack, some (.bool true))] else []) ++
                (if card.cardType == .skill then [(InternalKey.rainbowRingSkill, some (.bool true))] else []) ++
                (if card.cardType == .power then [(InternalKey.rainbowRingPower, some (.bool true))] else [])
              if patches.isEmpty then [] else [.updateRelicData pid ctx.ref.modelId patches]
          else []
      | _, _ => [] }

def unceasingTopBehavior : HookBehavior :=
  { afterHandEmptied := fun ctx _ player =>
      if ctx.playerId == some player.playerId && player.combatState.any (fun pcs =>
          pcs.phase == .autoPrePlay || pcs.phase == .play || pcs.phase == .autoPostPlay) then
        [.draw player.playerId 1]
      else [] }

private def gamePieceBehavior : HookBehavior :=
  { afterCardPlayedPile := fun ctx cs card _ =>
      if cs.isInProgress && ctx.playerId == some card.ownerId && card.cardType == .power then
        [.draw card.ownerId 1]
      else [] }

def cardFlowRelicEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("TINGSHA", fun _ =>
      ownSideDiscardRelic fun owner => .damageRandomEnemy (some owner) (Dec.ofNat 3) DamageProps.nonCardUnpowered)
  , ("TOUGH_BANDAGES", fun _ =>
      ownSideDiscardRelic fun owner => .gainBlock owner (Dec.ofNat 3) BlockProps.nonCardUnpowered)
  , ("SHURIKEN", fun _ =>
      turnAttackCountRelic true fun _ owner => .applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") 1 .buff true)
  , ("KUNAI", fun _ =>
      turnAttackCountRelic true fun _ owner => .applyPowerById owner (ModelId.mkPower "DEXTERITY_POWER") 1 .buff true)
  , ("ORNAMENTAL_FAN", fun _ =>
      turnAttackCountRelic false fun _ owner => .gainBlock owner (Dec.ofNat 4) BlockProps.nonCardUnpowered)
  , ("NUNCHAKU", fun _ => cardCountRelic .attack 10 (fun pid _ => .gainEnergy pid 1) (countWhenStopped := true))
  , ("KUSARIGAMA", fun _ => kusarigamaBehavior)
  , ("LETTER_OPENER", fun _ => letterOpenerBehavior)
  , ("INTIMIDATING_HELMET", fun _ => intimidatingHelmetBehavior)
  , ("IVORY_TILE", fun _ => ivoryTileBehavior)
  , ("FERTILIZER", fun _ => fertilizerBehavior)
  , ("REGALITE", fun _ => regaliteBehavior)
  , ("MINI_REGENT", fun _ => miniRegentBehavior)
  , ("GALACTIC_DUST", fun _ => galacticDustBehavior)
  , ("PERMAFROST", fun _ => permafrostBehavior)
  , ("TUNING_FORK", fun _ => tuningForkBehavior)
  , ("RIPPLE_BASIN", fun _ => rippleBasinBehavior)
  , ("RAZOR_TOOTH", fun _ =>
      { afterCardPlayedUpgrade := fun ctx card =>
          ctx.playerId == some card.ownerId && (card.cardType == .attack || card.cardType == .skill) })
  , ("THROWING_AXE", fun _ => throwingAxeBehavior)
  , ("CHARONS_ASHES", fun _ =>
      { afterCardExhausted := fun ctx cs card _ =>
          if ctx.playerId != some card.ownerId then []
          else cs.hittableEnemies.map fun enemy =>
            .dealDamage ctx.ownerId enemy.id (Dec.ofNat 3) DamageProps.nonCardUnpowered })
  , ("BURNING_STICKS", fun _ => burningSticksBehavior)
  , ("THE_ABACUS", fun _ =>
      ownerShuffleRelic fun player => .run (.gainBlock player.creatureId (Dec.ofNat 6) BlockProps.nonCardUnpowered))
  , ("WHITTLING_KNIFE", fun _ =>
      ownerShuffleRelic fun player =>
        .run (.applyPowerById player.creatureId (ModelId.mkPower "AIM_POWER") 5 .buff false (some player.creatureId)))
  , ("BIIIG_HUG", fun _ => ownerShuffleRelic fun _ => .generateInDraw "SOOT" .random)
  , ("JOSS_PAPER", fun _ => jossPaperBehavior)
  , ("FORGOTTEN_SOUL", fun _ => forgottenSoulBehavior)
  , ("HELICAL_DART", fun _ => helicalDartBehavior)
  , ("PEN_NIB", penNibBehavior)
  , ("BONE_FLUTE", fun _ => boneFluteBehavior)
  , ("BOOKMARK", fun _ => HookBehavior.neutral) -- AfterFlush handled in Combat/TurnLoop.lean:runAfterFlush
  , ("CONDUCTORS_BATON", fun _ => conductorsBatonBehavior)
  , ("ART_OF_WAR", fun _ => artOfWarBehavior)
  , ("MUMMIFIED_HAND", fun _ => mummifiedHandBehavior)
  , ("PENDULUM", fun _ => pendulumBehavior)
  , ("RAINBOW_RING", fun _ => rainbowRingBehavior)
  , ("UNCEASING_TOP", fun _ => unceasingTopBehavior)
  , ("GAME_PIECE", fun _ => gamePieceBehavior)
  ]

end Sts2Model.Content
