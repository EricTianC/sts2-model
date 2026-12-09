/-
  Original-game effect registry. Card OnPlay programs have one owner per ID:
  either a generated program or a handwritten program.
-/
import Sts2Model.Sim.EffectIR
import Sts2Model.Sim.Generated.Verify
import Sts2Model.Mechanics.Necrobinder

namespace Sts2Model.Sim

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Combat
open Sts2Model.Mechanics
open Sts2Model.Sim.Generated

-- ============================================================================
-- Canonical Power Templates
-- ============================================================================

def mkStrengthPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "STRENGTH_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := true, amount := amt }

def mkDexterityPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "DEXTERITY_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := true, amount := amt }

def mkVulnerablePower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "VULNERABLE_POWER", ownerId := ownerId
  , powerType := .debuff, stackType := .counter, allowNegative := false, amount := amt }

def mkWeakPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "WEAK_POWER", ownerId := ownerId
  , powerType := .debuff, stackType := .counter, allowNegative := false, amount := amt }

def mkFrailPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "FRAIL_POWER", ownerId := ownerId
  , powerType := .debuff, stackType := .counter, allowNegative := false, amount := amt }

def mkArtifactPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "ARTIFACT_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := false, amount := amt }

def mkIntangiblePower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "INTANGIBLE_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := false, amount := amt }

def mkBarricadePower (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "BARRICADE_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .single, allowNegative := false, amount := 1 }

def mkPoisonPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "POISON_POWER", ownerId := ownerId
  , powerType := .debuff, stackType := .counter, allowNegative := false, amount := amt }

def mkFocusPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "FOCUS_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := true, amount := amt }

def mkDoomPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "DOOM_POWER", ownerId := ownerId
  , powerType := .debuff, stackType := .counter, allowNegative := false, amount := amt }

def mkThornsPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "THORNS_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := false, amount := amt }

def mkPlatingPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "PLATING_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := false, amount := amt }

def mkRitualPower (amt : Int) (ownerId : CreatureId := 0) : PowerInstance :=
  { instanceId := 0, modelId := ModelId.mkPower "RITUAL_POWER", ownerId := ownerId
  , powerType := .buff, stackType := .counter, allowNegative := false, amount := amt }

private def flattenCost (pid : PlayerId) (cid : CardInstanceId) : HookEffect :=
  .modifyCardEnergyCost pid cid ⟨0, .absolute, .onlyEndOfTurn, false⟩

private def flattenBehavior : HookBehavior :=
  { afterAttack := fun ctx cs attack =>
      match ctx.ref with
      | .card pid cid _ =>
          if (findOsty cs pid).any (·.id == attack.attacker) then [.run (flattenCost pid cid)] else []
      | _ => []
    afterCardEnteredCombat := fun ctx cs entered =>
      match ctx.ref with
      | .card pid cid _ =>
          if entered.ownerId != pid || entered.instanceId != cid then []
          else
            let attacked := (findOsty cs pid).any fun osty => cs.history.any fun
              | .creatureAttacked turn attacker => attacker == osty.id && cs.matchesTurnStamp turn
              | _ => false
            if attacked then [flattenCost pid cid] else []
      | _ => [] }

private def rightHandHandBehavior : HookBehavior :=
  { afterCardPlayedLate := fun ctx _ _ play =>
      match ctx.ref with
      | .card pid cid _ =>
          if play.playerId == pid && play.energyValue.getD play.energySpent >= 2 then
            [.moveDiscardCardToHand pid cid] else []
      | _ => [] }

private def kinglyKickBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx _ drawn _ =>
      match ctx.ref with
      | .card pid cid _ =>
          if drawn.ownerId == pid && drawn.instanceId == cid then
            [.modifyCardEnergyCost pid cid ⟨-1, .relative, .endOfCombat, false⟩]
          else []
      | _ => [] }

private def lostLuteBehavior : HookBehavior :=
  { afterCardPlayedAutoPlayTop := fun ctx cs card play => do
      if !card.tags.any isMelodyTag || (cs.findPlayer play.playerId).map (·.creatureId) != ctx.ownerId then
        return 0
      unless cs.historyComplete do throw s!"missing combat history for card: {card.modelId.entry}"
      return firstStartedMelodyCount cs play.playerId card.tags * ctx.amount.toNat }

private def violentChordBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card play =>
      match ctx.ownerId with
      | some owner =>
          if (cs.findPlayer card.ownerId).any (·.creatureId == owner) &&
              card.tags.contains .wah && isFirstMelodyPlayThisTurn cs play .wah then
            [.damageEnemies owner (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

private def lullabyBehavior : HookBehavior :=
  { beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ =>
          if ctx.lullabyTriggered && participants.contains owner then
            [.setLullabyTriggered owner id false]
          else []
      | _ => []
    afterCardPlayed := fun ctx cs card _ =>
      match ctx.ref with
      | .power owner id _ =>
          if cs.isInProgress && !ctx.lullabyTriggered &&
              (cs.findPlayer card.ownerId).any (·.creatureId == owner) && completedMelody cs card.ownerId then
            [.setLullabyTriggered owner id true, .gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | _ => [] }

/-- Behavior registry extending `builtinBehaviorRegistry` with character/mechanic hooks. -/
def vanillaBehaviorRegistry (cs : CombatState) : BehaviorRegistry := fun mid =>
  if mid == dieForYouPowerModelId then dieForYouBehavior cs
  else if mid == ModelId.mkCard "FLATTEN" then flattenBehavior
  else if mid == ModelId.mkCard "RIGHT_HAND_HAND" then rightHandHandBehavior
  else if mid == ModelId.mkCard "KINGLY_KICK" then kinglyKickBehavior
  else if mid == sicEmPowerModelId then sicEmBehavior
  else if mid == necroMasteryPowerModelId then necroMasteryBehavior
  else if mid == lostLutePowerModelId then lostLuteBehavior
  else if mid == violentChordPowerId then violentChordBehavior
  else if mid == lullabyPowerId then lullabyBehavior
  else builtinBehaviorRegistry cs mid

-- ============================================================================
-- Card OnPlay Programs and Other Vanilla Effects
-- ============================================================================

private structure HandwrittenCardProgram where
  id : String
  costsX : Bool
  baseOps : EffectProgram
  upgradedOps : EffectProgram

private def energyXAttack (id : String) (target : EffectTarget) (base upgraded : Nat)
    (doubleAt : Option Nat := none) : HandwrittenCardProgram :=
  let count := EffectCount.energyX 0 doubleAt
  ⟨id, true, [.attack target (Dec.ofNat base) count], [.attack target (Dec.ofNat upgraded) count]⟩

private def malaiseProgram (bonus : Nat) : EffectProgram :=
  [.applyPowersEnergyX .chosenTarget bonus [(mkStrengthPower 1, -1), (mkWeakPower 1, 1)]]

private def handwrittenCardEffects : List HandwrittenCardProgram :=
  let repeated (id : String) (n : Nat) : HandwrittenCardProgram :=
    let ops : EffectProgram := [.evokeOrb (.fixed n) .last]
    ⟨id, false, ops, ops⟩
  let barrage (amount : Nat) : EffectProgram := [.attack .chosenTarget (Dec.ofNat amount) (.orbCount false)]
  let chill : EffectProgram := [.channelOrb .frost .hittableEnemies]
  let shot (id : String) (base upgraded : Nat) : HandwrittenCardProgram :=
    ⟨id, false, [.shootArrow .chosenTarget (Dec.ofNat base)], [.shootArrow .chosenTarget (Dec.ofNat upgraded)]⟩
  let compileDriver (amount : Nat) : EffectProgram :=
    [.attack .chosenTarget (Dec.ofNat amount), .draw (.orbCount true)]
  let graveblast (amount : Nat) : EffectProgram :=
    [.attack .chosenTarget (Dec.ofNat amount), .moveFromCombatPile .discard .hand]
  let headbutt (amount : Nat) : EffectProgram :=
    [.attack .chosenTarget (Dec.ofNat amount), .moveFromCombatPile .discard .draw .all true]
  let cleanse (amount : Nat) : EffectProgram :=
    [.summonOsty (Dec.ofNat amount), .exhaustFromCombatPile .draw]
  let hologram (amount : Nat) : EffectProgram :=
    [.gainBlock .self (Dec.ofNat amount), .moveFromCombatPile .discard .hand]
  let findInDraw (id : String) (filter : CardChoiceFilter) : HandwrittenCardProgram :=
    let ops : EffectProgram := [.moveFromCombatPile .draw .hand filter]
    ⟨id, false, ops, ops⟩
  let drawThenPutBack (count : Nat) : EffectProgram :=
    [.draw (.fixed count), .moveFromCombatPile .hand .draw .all true]
  let photonCut (amount count : Nat) : EffectProgram :=
    .attack .chosenTarget (Dec.ofNat amount) :: drawThenPutBack count
  let historyAttack (query : HistoryCount) (base extra : Nat) : EffectProgram :=
    [.dealDamageValue .chosenTarget (.historyCount query (Dec.ofNat base) (Dec.ofNat extra)) 1 DamageProps.card true]
  let repeatFromHistory (id : String) (target : EffectTarget) (query : HistoryCount)
      (base upgraded : Nat) (offset : Nat := 0) : HandwrittenCardProgram :=
    ⟨id, false, [.attack target (Dec.ofNat base) (.historyCount query offset)],
      [.attack target (Dec.ofNat upgraded) (.historyCount query offset)]⟩
  let ostyAttack (id : String) (target : EffectTarget) (base upgraded : OstyAttackAmount) : HandwrittenCardProgram :=
    ⟨id, false, [.attackFromOsty target base], [.attackFromOsty target upgraded]⟩
  let boneShards (n : Nat) : EffectProgram :=
    [.attackFromOsty .allEnemies (.fixed (Dec.ofNat n)) 1 (.blockAndSacrifice (Dec.ofNat n))]
  let highFive (damage vuln : Nat) : EffectProgram :=
    [.attackFromOsty .allEnemies (.fixed (Dec.ofNat damage)) 1
      (.applyPowerToEnemies (mkVulnerablePower 0) (Dec.ofNat vuln))]
  let rattle (damage : Nat) : EffectProgram :=
    [.attackFromOsty .chosenTarget (.fixed (Dec.ofNat damage)) (.historyCount .ostyAttacksThisTurn 1)]
  let fetch (damage : Nat) : EffectProgram :=
    [.attackFromOsty .chosenTarget (.fixed (Dec.ofNat damage)) 1 .drawOnFirstPlay]
  let snap (damage : Nat) : EffectProgram :=
    [.attackFromOsty .chosenTarget (.fixed (Dec.ofNat damage)), .addKeywordToHand .retain]
  let sadness := HistoryCount.generated (some (ModelId.mkCard "SADNESS"))
  let cloneAttack (n : Nat) (cost : Option Int := none) : EffectProgram :=
    [.attack .chosenTarget (Dec.ofNat n), .cloneSourceToDiscard cost]
  let undeath (n : Nat) : EffectProgram := [.gainBlock .self (Dec.ofNat n), .cloneSourceToDiscard]
  let sovereignBlade : EffectProgram :=
    [.attackWithCardTarget, .gainBlockFromActorPower (ModelId.mkPower "PARRY_POWER")]
  let crashLanding (n : Nat) : EffectProgram :=
    [.attack .allEnemies (Dec.ofNat n), .addGeneratedCard "DEBRIS" .hand .handSpace]
  let shivs (n : Nat) : EffectProgram := List.replicate n (.createShivs 1)
  let cloak (n : Nat) : EffectProgram := .gainBlock .self (Dec.ofNat 6) :: shivs n
  let leadingStrike (n : Nat) : EffectProgram := .attack .chosenTarget (Dec.ofNat n) :: shivs 2
  let fan (n : Nat) : EffectProgram :=
    .applyPower .self (mkGenPower "FAN_OF_KNIVES_POWER" .buff .single .none false) Dec.one :: shivs n
  let upMySleeve (n : Nat) : EffectProgram := shivs n ++ [.addPlayedCardCombatCost (-1)]
  let shiv (n : Nat) : EffectProgram := [.attackWithCardTarget (some (Dec.ofNat n))]
  let team (effect : TeamEffect) : EffectProgram := [.forEachTeamPlayer true effect]
  let selfDeprecate (joy : Nat) : EffectProgram :=
    [.addGeneratedCard "SADNESS" .hand, .forEachTeamPlayer false (.generate "JOY" .hand joy)]
  let plot (n : Nat) : EffectProgram :=
    team (.applyPower (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofNat n))
  let attackFollowUp (id : String) (base upgraded : Nat) (followUp : AttackFollowUp) : HandwrittenCardProgram :=
    ⟨id, false, [.attackWithFollowUp .chosenTarget (Dec.ofNat base) followUp],
      [.attackWithFollowUp .chosenTarget (Dec.ofNat upgraded) followUp]⟩
  [ ⟨"ADAPTIVE_STRIKE", false, cloneAttack 18 (some 0), cloneAttack 23 (some 0)⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat amount), .returnCardsToHand .zeroEnergyFromDiscard]
    ⟨"ALL_FOR_ONE", false, ops 10, ops 14⟩
  , ⟨"ANGER", false, cloneAttack 6, cloneAttack 8⟩
  , ⟨"ANGUISH", false, historyAttack sadness 6 6, historyAttack sadness 7 7⟩
  , ⟨"APOTHEOSIS", false, [.upgradeCombatCards], [.upgradeCombatCards]⟩
  , let block := EffectOp.gainBlock .self (Dec.ofNat 5)
    ⟨"ARMAMENTS", false, [block, .chooseHandUpgrade], [block, .upgradeCombatCards (some .hand)]⟩
  , ⟨"BARRAGE", false, barrage 5, barrage 7⟩
  , ⟨"BECKON", false, [], []⟩
  , let ops (amount : Nat) : EffectProgram :=
      let n := Dec.ofNat amount
      [.attackWithFollowUp .chosenTarget n (.forgeFromPriorPoweredHits n n)]
    ⟨"BEAT_INTO_SHAPE", false, ops 5, ops 7⟩
  , ⟨"BEGONE", false, [.transformChosen .hand "MINION_STRIKE" 1 1],
      [.transformChosen .hand "MINION_STRIKE" 1 1 .beforeTransform]⟩
  , ⟨"BLADE_DANCE", false, shivs 3, shivs 4⟩
  , ⟨"BLADE_SYMPHONY", false, team (.createShivs 2), team (.createShivs 2)⟩
  , attackFollowUp "BLIGHT_STRIKE" 8 10 (.powerFromTotalDamage (mkDoomPower 0))
  , let ops (amount : Nat) : EffectProgram :=
      [.shootArrow .chosenTarget (Dec.ofNat amount)
        (powerFromReceiptBeforeImpale := some (mkGenPower "STRETCH_POWER" .buff .counter .none false))]
    ⟨"BLOSSOM_SHOT", false, ops 11, ops 14⟩
  , ⟨"BONE_SHARDS", false, boneShards 9, boneShards 12⟩
  , let bounce := EffectOp.applyPower .randomEnemy (mkPoisonPower 0) (Dec.ofNat 3)
    ⟨"BOUNCING_FLASK", false, List.replicate 3 bounce, List.replicate 4 bounce⟩
  , let noDraw : PowerInstance :=
      { instanceId := 0, modelId := ModelId.mkPower "NO_DRAW_POWER", ownerId := 0
      , powerType := .debuff, stackType := .single, amount := 1 }
    let ops : EffectProgram := [.freeHandThisTurn, .applyPower .self noDraw (Dec.ofNat 1)]
    ⟨"BULLET_TIME", false, ops, ops⟩
  , ⟨"CALCULATED_GAMBLE", false, [.discardHandThenDraw], [.discardHandThenDraw]⟩
  , let ops (damage souls : Nat) : EffectProgram :=
      [.dealDamage .chosenTarget (Dec.ofNat damage) 1 DamageProps.cardHpLoss,
       .addGeneratedCard "SOUL" .draw (.fixed souls) .random]
    ⟨"CAPTURE_SPIRIT", false, ops 3 3, ops 4 4⟩
  , ⟨"CASCADE", true, [.autoPlayDrawTop (.energyX 0)], [.autoPlayDrawTop (.energyX 1)]⟩
  , ⟨"CHARGE", false, [.transformChosen .draw "MINION_DIVE_BOMB" 2 2],
      [.transformChosen .draw "MINION_DIVE_BOMB" 2 2 .afterTransform]⟩
  , ⟨"CHILL", false, chill, chill⟩
  , let stretch := mkGenPower "STRETCH_POWER" .buff .counter .none false
    let ops (amount : Nat) : EffectProgram := [.gainBlockThenReapplyPower (Dec.ofNat amount) stretch]
    ⟨"CHO_KI", false, ops 8, ops 11⟩
  , let ops (amount : Nat) : EffectProgram :=
      List.replicate 2 (.gainBlock .self (Dec.ofNat amount))
    ⟨"CHO_LIMBS", false, ops 5, ops 7⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat amount), .randomCard .hand .all .exhaust]
    ⟨"CINDER", false, ops 18, ops 24⟩
  , ⟨"CLEANSE", false, cleanse 3, cleanse 5⟩
  , ⟨"CLOAK_AND_DAGGER", false, cloak 1, cloak 2⟩
  , ⟨"CODA", false, [.attack .chosenTarget (Dec.ofNat 40)], [.attack .chosenTarget (Dec.ofNat 55)]⟩
  , ⟨"COMPILE_DRIVER", false, compileDriver 7, compileDriver 10⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.gainBlock .self (Dec.ofNat amount), .moveFromCombatPile .discard .draw .all true]
    ⟨"COSMIC_INDIFFERENCE", false, ops 6, ops 9⟩
  , ⟨"CRASH_LANDING", false, crashLanding 21, crashLanding 26⟩
  , ⟨"CRESCENT_SPEAR", false,
      [.dealDamageValue .chosenTarget (.countStarCostCards (Dec.ofNat 8) (Dec.ofNat 2)) 1 DamageProps.card true],
      [.dealDamageValue .chosenTarget (.countStarCostCards (Dec.ofNat 8) (Dec.ofNat 3)) 1 DamageProps.card true]⟩
  , ⟨"DARKNESS", false, [.channelOrb .dark, .activateOrbKindPassives .dark 1],
      [.channelOrb .dark, .activateOrbKindPassives .dark 2]⟩
  , ⟨"DEBRIS", false, [], []⟩
  , ⟨"DEATH_MARCH", false, historyAttack .extraDrawsThisTurn 8 4, historyAttack .extraDrawsThisTurn 9 6⟩
  , let event := TurnOccurrence.ownPowerApplied (ModelId.mkPower "DOOM_POWER")
    ⟨"DEATHS_DOOR", false, [.gainBlockPerOccurrence (Dec.ofNat 6) event 2],
      [.gainBlockPerOccurrence (Dec.ofNat 7) event 2]⟩
  , ⟨"DIRGE", true,
      [.summonOsty (Dec.ofNat 3) (.energyX 0), .addGeneratedCard "SOUL" .draw (.energyX 0) .random],
      [.summonOsty (Dec.ofNat 4) (.energyX 0), .addGeneratedCard "SOUL" .draw (.energyX 0) .random true]⟩
  , shot "DIVINE_SHOT" 40 50
  , repeated "DUALCAST" 2
  , ⟨"DUAL_WIELD", false, [.cloneFromHand (.ofEitherType .attack .power) 1],
      [.cloneFromHand (.ofEitherType .attack .power) 2]⟩
  , ⟨"ENERGY_SURGE", false, team (.gainEnergy 2), team (.gainEnergy 3)⟩
  , ⟨"DODGE_AND_ROLL", false, [.blockNextTurn (.repeatGain (Dec.ofInt 4))], [.blockNextTurn (.repeatGain (Dec.ofInt 6))]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofNat amount),
       .applyPowerValue .self (mkStrengthPower 0) (.chosenPositivePowerAmount (ModelId.mkPower "VULNERABLE_POWER"))]
    ⟨"DOMINATE", false, ops 1, ops 2⟩
  , ⟨"DREDGE", false, [.returnChosenDiscardToHand 3 false], [.returnChosenDiscardToHand 3 false]⟩
  , ⟨"ECHOING_SLASH", false, [.attackWithKillWaves (Dec.ofNat 10)], [.attackWithKillWaves (Dec.ofNat 13)]⟩
  , energyXAttack "ERADICATE" .chosenTarget 11 14
  , ⟨"ENLIGHTENMENT", false,
      [.modifyHandEnergyCosts ⟨1, .absolute, .endOfTurnOrWhenPlayed, true⟩],
      [.modifyHandEnergyCosts ⟨1, .absolute, .endOfCombat, true⟩]⟩
  , ⟨"EPIC_RETRIEVAL", false, [.attack .chosenTarget (Dec.ofNat 15)], [.attack .chosenTarget (Dec.ofNat 20)]⟩
  , ⟨"ESCAPE_PLAN", false, [.drawThenBlockIfType .skill (Dec.ofNat 3)],
      [.drawThenBlockIfType .skill (Dec.ofNat 5)]⟩
  , ⟨"EVIL_EYE", false, [.gainBlockPerOccurrence (Dec.ofNat 8) .ownCardExhausted 1],
      [.gainBlockPerOccurrence (Dec.ofNat 11) .ownCardExhausted 1]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.gainBlock .self (Dec.ofNat amount), .modifyHandEnergyCosts ⟨-1, .relative, .onlyWhenPlayed, false⟩ (some .attack) true]
    ⟨"EXPECT_A_FIGHT", false, ops 15, ops 20⟩
  , ⟨"GUARDS", false, [.transformChosen .hand "MINION_SACRIFICE" 0 999999999],
      [.transformChosen .hand "MINION_SACRIFICE" 0 999999999 .beforeTransform]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.loseAllBlock .chosenTarget, .removePower .chosenTarget (ModelId.mkPower "ARTIFACT_POWER"),
        .applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofNat amount)]
    ⟨"EXPOSE", false, ops 2, ops 3⟩
  , ⟨"FAN_OF_KNIVES", false, fan 4, fan 5⟩
  , ⟨"FETCH", false, fetch 3, fetch 6⟩
  , ⟨"FIEND_FIRE", false, [.attackAfterExhausting .chosenTarget (Dec.ofNat 7) .hand],
      [.attackAfterExhausting .chosenTarget (Dec.ofNat 10) .hand]⟩
  , ⟨"FORGOTTEN_RITUAL", false, [.gainEnergyIfOccurred 3 .ownCardExhausted],
      [.gainEnergyIfOccurred 4 .ownCardExhausted]⟩
  , repeatFromHistory "FINISHER" .chosenTarget (.ownFinishedThisTurn (some .attack)) 6 8
  , attackFollowUp "FISTICUFFS" 7 9 .blockIncludingOverkill
  , ⟨"FLAK_CANNON", false, [.attackAfterExhausting .randomEnemy (Dec.ofNat 8) (.unexhaustedOfType .status)],
      [.attackAfterExhausting .randomEnemy (Dec.ofNat 11) (.unexhaustedOfType .status)]⟩
  , ostyAttack "FLATTEN" .chosenTarget (.fixed (Dec.ofNat 12)) (.fixed (Dec.ofNat 16))
  , ⟨"FLECHETTES", false, [.attack .chosenTarget (Dec.ofNat 5) (.handCardsOfType .skill)],
      [.attack .chosenTarget (Dec.ofNat 7) (.handCardsOfType .skill)]⟩
  , ⟨"FLORESCENCE", false, [.exhaustTaggedForShot .shoot false], [.exhaustTaggedForShot .shoot true]⟩
  , shot "FOOLISH_SHOT" 15 20
  , ⟨"FTL", false,
      [.attack .chosenTarget (Dec.ofNat 5), .drawIfHistoryBelow (.ownFinishedThisTurn none) 3 1],
      [.attack .chosenTarget (Dec.ofNat 6), .drawIfHistoryBelow (.ownFinishedThisTurn none) 4 1]⟩
  , let ops (perHit : Nat) : EffectProgram :=
      [.dealDamageValue .chosenTarget (.poweredHitsByTeammates (Dec.ofNat 5) (Dec.ofNat perHit)) 1 DamageProps.card true]
    ⟨"GANG_UP", false, ops 5, ops 7⟩
  , ⟨"GLIMMER", false, drawThenPutBack 3, drawThenPutBack 4⟩
  , ⟨"GLIMPSE_BEYOND", false, team (.generate "SOUL" .draw 3 .random), team (.generate "SOUL" .draw 4 .random)⟩
  , ⟨"GLITTERSTREAM", false, [.blockNextTurn (.separateGain (Dec.ofInt 11) (Dec.ofInt 5))],
      [.blockNextTurn (.separateGain (Dec.ofInt 13) (Dec.ofInt 7))]⟩
  , let ops := [.modifyPowerTargetingActor (ModelId.mkPower "SANDPIT_POWER") Dec.one, .addPlayedCardCombatCost 1]
    ⟨"FRANTIC_ESCAPE", false, ops, ops⟩
  , ⟨"GRAVEBLAST", false, graveblast 4, graveblast 6⟩
  , ⟨"HARMONIC_SHIELD", false,
      [.gainBlockValue .self (.historyCount .melodiesThisTurn Dec.zero (Dec.ofNat 5)) BlockProps.card],
      [.gainBlockValue .self (.historyCount .melodiesThisTurn Dec.zero (Dec.ofNat 7)) BlockProps.card]⟩
  , ⟨"HEADBUTT", false, headbutt 9, headbutt 12⟩
  , shot "HEAVY_SHOT" 20 25
  , attackFollowUp "KNOCKOUT_BLOW" 30 38 (.starsOnKill 5)
  , energyXAttack "HEAVENLY_DRILL" .chosenTarget 8 10 (some 4)
  , repeatFromHistory "HELIX_DRILL" .chosenTarget .priorEnergySpentThisTurn 3 5
  , ⟨"HIGH_FIVE", false, highFive 11 2, highFive 13 3⟩
  , ⟨"HIDDEN_DAGGERS", false, [.discardFromHand 2, .createShivs (.fixed 2)],
      [.discardFromHand 2, .createShivs (.fixed 2) true]⟩
  , ⟨"HAVOC", false, [.autoPlayDrawTop 1 true], [.autoPlayDrawTop 1 true]⟩
  , let ops (damage stacks : Nat) : EffectProgram :=
      let amount := Dec.ofNat stacks
      [.shootArrow .chosenTarget (Dec.ofNat damage)
        (afterShot := [(mkWeakPower 0, amount), (mkVulnerablePower 0, amount)])]
    ⟨"HOBBLING_SHOT", false, ops 13 1, ops 14 2⟩
  , ⟨"HOLOGRAM", false, hologram 3, hologram 5⟩
  , ⟨"HUDDLE_UP", false, team (.draw 2), team (.draw 3)⟩
  , let energy := mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false
    let retain := mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false
    let ops (amount : Nat) : EffectProgram :=
      [.applyPower .self energy (Dec.ofNat amount), .applyPowerAfterAnyTag [.wah, .cho] .self retain Dec.one]
    ⟨"KI_REST", false, ops 5, ops 6⟩
  , ⟨"KINGLY_KICK", false, [.attack .chosenTarget (Dec.ofNat 27)], [.attack .chosenTarget (Dec.ofNat 35)]⟩
  , ⟨"GOLD_AXE", false, historyAttack .finishedPlays 0 1, historyAttack .finishedPlays 0 1⟩
  , ⟨"LEADING_STRIKE", false, leadingStrike 3, leadingStrike 6⟩
  , ⟨"HAND_TRICK", false, [.gainBlock .self (Dec.ofNat 7), .giveSingleTurnSly],
      [.gainBlock .self (Dec.ofNat 10), .giveSingleTurnSly]⟩
  , let ops (amount : Int) : EffectProgram :=
      [.randomCard .draw .replayEligible (.addReplay amount) (some .attackSkillOrPower)]
    ⟨"HIDDEN_GEM", false, ops 2, ops 3⟩
  , ⟨"LEGION_OF_BONE", false, [.summonOsty (Dec.ofNat 6) (allLivingPlayers := true)],
      [.summonOsty (Dec.ofNat 8) (allLivingPlayers := true)]⟩
  , findInDraw "LOCKED_IN" (.tagged .shoot)
  , repeatFromHistory "LUNAR_BLAST" .chosenTarget (.ownFinishedThisTurn (some .skill)) 4 5
  , ⟨"MALAISE", true, malaiseProgram 0, malaiseProgram 1⟩
  , ⟨"MEMENTO_MORI", false, [.attack .lowestHpEnemy (Dec.ofNat 19)], [.attack .lowestHpEnemy (Dec.ofNat 23)]⟩
  , let ops (damage : Nat) : EffectProgram :=
      [.shootArrow .chosenTarget (Dec.ofNat damage) (.command (.historyCount .melodiesThisTurn 1))]
    ⟨"MELODIC_SHOT", false, ops 12, ops 13⟩
  , let block := EffectOp.gainBlockValue .self (.livingEnemyPowerTotal (ModelId.mkPower "POISON_POWER")) BlockProps.card
    ⟨"MIRAGE", false, [block], [block]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat amount), .applyPowerValue .livingChosenTarget (mkVulnerablePower 0)
        (.chosenPositivePowerAmount (ModelId.mkPower "VULNERABLE_POWER"))]
    ⟨"MOLTEN_FIST", false, ops 10, ops 14⟩
  , ⟨"MULTI_CAST", true, [.evokeOrb (.energyX 0) .last], [.evokeOrb (.energyX 1) .last]⟩
  , ⟨"MURDER", false, historyAttack .draws 1 1, historyAttack .draws 1 1⟩
  , ⟨"NEOWS_FURY", false,
      [.attack .chosenTarget (Dec.ofNat 10), .returnChosenDiscardToHand 2 true],
      [.attack .chosenTarget (Dec.ofNat 14), .returnChosenDiscardToHand 3 true]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.applyPowerValue .chosenTarget (mkDoomPower 0)
        (.chosenPowerBands (ModelId.mkPower "DOOM_POWER") 10 (Dec.ofNat amount) (Dec.ofNat 5))]
    ⟨"NO_ESCAPE", false, ops 10, ops 15⟩
  , ⟨"OMNISLICE", false, [.attackWithReceiptSplash (Dec.ofNat 8)], [.attackWithReceiptSplash (Dec.ofNat 11)]⟩
  , ⟨"PARTICLE_WALL", false, [.gainBlock .self (Dec.ofNat 9)], [.gainBlock .self (Dec.ofNat 12)]⟩
  , ⟨"PACTS_END", false, [.attackIfPileAtLeast .allEnemies (Dec.ofNat 18) .exhaust 3],
      [.attackIfPileAtLeast .allEnemies (Dec.ofNat 24) .exhaust 3]⟩
  , ⟨"PERFECTED_STRIKE", false,
      [.dealDamageValue .chosenTarget (.countTaggedCards .strike (Dec.ofNat 6) (Dec.ofNat 2)) 1 DamageProps.card true],
      [.dealDamageValue .chosenTarget (.countTaggedCards .strike (Dec.ofNat 6) (Dec.ofNat 3)) 1 DamageProps.card true]⟩
  , ⟨"PHOTON_CUT", false, photonCut 10 1, photonCut 13 2⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat amount), .drawThroughType .attack]
    ⟨"PILLAGE", false, ops 6, ops 9⟩
  , ⟨"PLOT", false, plot 2, plot 3⟩
  , ostyAttack "POKE" .chosenTarget (.fixed (Dec.ofNat 6)) (.fixed (Dec.ofNat 9))
  , ⟨"PRECISE_CUT", false,
      [.dealDamageValue .chosenTarget (.pileCount .hand (Dec.ofNat 13) (Dec.ofInt (-2))) 1 DamageProps.card true],
      [.dealDamageValue .chosenTarget (.pileCount .hand (Dec.ofNat 16) (Dec.ofInt (-2))) 1 DamageProps.card true]⟩
  , let ops (count : Nat) : EffectProgram := [.draw (.fixed count), .discardFromHand count]
    ⟨"PREPARED", false, ops 1, ops 2⟩
  , ⟨"PROLONG", false, [.blockNextTurn .currentBlock], [.blockNextTurn .currentBlock]⟩
  , repeatFromHistory "PULL_FROM_BELOW" .chosenTarget .ownEtherealFinishes 5 7
  , ⟨"PURITY", false, [.exhaustUpToFromHand 3], [.exhaustUpToFromHand 5]⟩
  , repeated "QUADCAST" 4
  , shot "QUICK_SHOT" 10 13
  , ostyAttack "PROTECTOR" .chosenTarget (.maxHpAdded (Dec.ofNat 10)) (.maxHpAdded (Dec.ofNat 15))
  , repeatFromHistory "RADIATE" .allEnemies .starsGainedThisTurn 3 4
  , let ops (amount : Nat) : EffectProgram :=
      [.shootArrow .chosenTarget (Dec.ofNat amount)
        (.receiptSplash [ModelId.mkPower "AIM_POWER", ModelId.mkPower "QUIETUS_POWER"])]
    ⟨"RAIN_SHOT", false, ops 12, ops 15⟩
  , ⟨"RALLY", false, team (.gainBlock (Dec.ofNat 12)), team (.gainBlock (Dec.ofNat 17))⟩
  , ⟨"RAPID_SHOT", false, [.shootArrow .chosenTarget (Dec.ofNat 3) (.command (.fixed 3))],
      [.shootArrow .chosenTarget (Dec.ofNat 3) (.command (.fixed 4))]⟩
  , ⟨"RATTLE", false, rattle 7, rattle 9⟩
  , ⟨"REAVE", false, [.attack .chosenTarget (Dec.ofNat 10), .addGeneratedCard "SOUL" .draw (.fixed 1) .random],
      [.attack .chosenTarget (Dec.ofNat 13), .addGeneratedCard "SOUL" .draw (.fixed 1) .random true]⟩
  , let ops : EffectProgram := [.dislodgeOwnArrows .chooseDiscardToTop]
    ⟨"RECALL", false, ops, ops⟩
  , let ops (base perPower : Nat) : EffectProgram :=
      [.dealDamageValue .chosenTarget (.chosenNonTemporaryDebuffs (Dec.ofNat base) (Dec.ofNat perPower)) 1 DamageProps.card true]
    ⟨"REND", false, ops 10 5, ops 12 8⟩
  , ⟨"REPEAT_SHOT", true, [.shootArrow .chosenTarget (Dec.ofNat 15) (.command (.energyX 0))],
      [.shootArrow .chosenTarget (Dec.ofNat 20) (.command (.energyX 0))]⟩
  , ⟨"RESTLESSNESS", false, [.drawAndGainEnergyIfHandEmpty 2 2], [.drawAndGainEnergyIfHandEmpty 3 3]⟩
  , repeatFromHistory "RHYTHM_STRIKE" .chosenTarget .melodiesThisTurn 4 5 1
  , ostyAttack "RIGHT_HAND_HAND" .chosenTarget (.fixed (Dec.ofNat 4)) (.fixed (Dec.ofNat 6))
  , ⟨"SACRIFICE", false, [.sacrificeOstyForBlock 3], [.sacrificeOstyForBlock 3]⟩
  , ⟨"SCRAWL", false, [.draw .handSpace], [.draw .handSpace]⟩
  , ⟨"SEANCE", false, [.transformChosen .draw "SOUL" 1 1], [.transformChosen .draw "SOUL" 1 1]⟩
  , ⟨"SECOND_WIND", false, [.exhaustNonAttacksForBlock (Dec.ofNat 5)],
      [.exhaustNonAttacksForBlock (Dec.ofNat 7)]⟩
  , findInDraw "SECRET_TECHNIQUE" (.ofType .skill)
  , findInDraw "SECRET_WEAPON" (.ofType .attack)
  , ⟨"SELF_DEPRECATE", false, selfDeprecate 2, selfDeprecate 3⟩
  , let ops (damage : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat damage),
       .addGeneratedCardPlacements "SOUL" [(.draw, .random), (.discard, .bottom), (.hand, .bottom)]]
    ⟨"SEVERANCE", false, ops 13, ops 18⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .allEnemies (Dec.ofNat amount), .evokeOrb (.orbCount false) .twiceEach]
    ⟨"SHATTER", false, ops 7, ops 11⟩
  , ⟨"SHINING_STRIKE", false, [.attack .chosenTarget (Dec.ofNat 8), .gainStars 2],
      [.attack .chosenTarget (Dec.ofNat 11), .gainStars 2]⟩
  , ⟨"SHIV", false, shiv 4, shiv 6⟩
  , let power : PowerInstance :=
      { instanceId := 0, modelId := sicEmPowerModelId, ownerId := 0, powerType := .debuff
        instanceType := .instancedPerApplier }
    let ops : Nat → Nat → EffectProgram := fun damage amount =>
      [.attackFromOsty .chosenTarget (.fixed (Dec.ofNat damage)),
        .applyPower .livingChosenTarget power (Dec.ofNat amount)]
    ⟨"SIC_EM", false, ops 5 3, ops 6 4⟩
  , energyXAttack "SKEWER" .chosenTarget 8 11
  , shot "SKY_SHOT" 30 40
  , ⟨"SNAP", false, snap 7, snap 10⟩
  , let ops (multiplier : Nat) : EffectProgram :=
      [.dealDamageValue .chosenTarget (.pileCount .exhaust (Dec.ofNat 9) (Dec.ofNat multiplier)
        (some (ModelId.mkCard "SOUL"))) 1 DamageProps.card true]
    ⟨"SOUL_STORM", false, ops 4, ops 6⟩
  , ⟨"SPITE", false, [.attack .chosenTarget (Dec.ofNat 5) (.ifTurnOccurred .ownHpLoss 2 1)],
      [.attack .chosenTarget (Dec.ofNat 5) (.ifTurnOccurred .ownHpLoss 3 1)]⟩
  , ostyAttack "SQUEEZE" .chosenTarget (.otherOstyAttackCards (Dec.ofNat 25) (Dec.ofNat 5))
      (.otherOstyAttackCards (Dec.ofNat 30) (Dec.ofNat 6))
  , ⟨"STARDUST", false, [.attack .randomEnemy (Dec.ofNat 5) .starX],
      [.attack .randomEnemy (Dec.ofNat 7) .starX]⟩
  , ⟨"SOVEREIGN_BLADE", false, sovereignBlade, sovereignBlade⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.returnCardsToHand (.modelFromOutsideHand sovereignBladeModelId), .forge (Dec.ofNat amount)]
    ⟨"SUMMON_FORTH", false, ops 8, ops 11⟩
  , attackFollowUp "SUNDER" 26 34 (.energyOnKill 3)
  , ⟨"SUPERMASSIVE", false, historyAttack (.generated none) 5 3, historyAttack (.generated none) 5 4⟩
  , ostyAttack "SWEEPING_GAZE" .randomEnemy (.fixed (Dec.ofNat 10)) (.fixed (Dec.ofNat 15))
  , repeatFromHistory "TEAR_ASUNDER" .chosenTarget .ownUnblockedDamageHits 5 7 1
  , ⟨"TEMPEST", true, [.channelOrb .lightning (.energyX 0)], [.channelOrb .lightning (.energyX 1)]⟩
  , ⟨"THE_DEVIL", false, [.exhaustHandThenAutoPlayDrawTop false], [.exhaustHandThenAutoPlayDrawTop true]⟩
  , ⟨"TESLA_COIL", false, [.attack .chosenTarget (Dec.ofNat 3), .activateOrbKindPassives .lightning 1 true],
      [.attack .chosenTarget (Dec.ofNat 4), .activateOrbKindPassives .lightning 2 true]⟩
  , ⟨"THE_MOON", false, [.createShivs .handSpace], [.createShivs .handSpace true]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .chosenTarget (Dec.ofNat amount), .draw (.historyCount .melodiesThisTurn)]
    ⟨"STEADY_CADENCE", false, ops 10, ops 13⟩
  , ⟨"THE_SHOT", false, [.shootArrow .chosenTarget (Dec.ofNat 10) .commandFromFlorescence],
      [.shootArrow .chosenTarget (Dec.ofNat 13) .commandFromFlorescence]⟩
  , ⟨"THINKING_AHEAD", false, drawThenPutBack 2, drawThenPutBack 2⟩
  , ⟨"TIMBER", false, [.attackWithFollowUp .chosenTarget (Dec.ofNat 20) (.attackAllOnKill (Dec.ofNat 30))],
      [.attackWithFollowUp .chosenTarget (Dec.ofNat 25) (.attackAllOnKill (Dec.ofNat 35))]⟩
  , ⟨"TOXIC", false, [], []⟩
  , ⟨"TRANSFIGURE", false, [.addHandReplay 1 1], [.addHandReplay 1 1]⟩
  , shot "TRICK_SHOT" 12 15
  , ⟨"TRUE_GRIT", false, [.gainBlock .self (Dec.ofNat 7), .randomCard .hand .all .exhaust],
      [.gainBlock .self (Dec.ofNat 9), .exhaustFromHand 1]⟩
  , ⟨"TUTOR", false, [.takeCardFromAllyDraw], [.takeCardFromAllyDraw]⟩
  , ⟨"UNDEATH", false, undeath 7, undeath 9⟩
  , ostyAttack "UNLEASH" .chosenTarget (.currentHpAdded (Dec.ofNat 6)) (.currentHpAdded (Dec.ofNat 9))
  , ⟨"UP_MY_SLEEVE", false, upMySleeve 3, upMySleeve 4⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.dislodgeOwnArrows (.applyToTarget (mkVulnerablePower 0) (Dec.ofNat amount))]
    ⟨"UPROOT", false, ops 3, ops 4⟩
  , energyXAttack "VOLLEY" .randomEnemy 10 14
  , ⟨"VOLTAIC", false, [.channelOrb .lightning (.historyCount (.orbChannels .lightning))],
      [.channelOrb .lightning (.historyCount (.orbChannels .lightning))]⟩
  , let ops (amount : Nat) : EffectProgram :=
      [.attack .allEnemies (Dec.ofNat amount) (.ifFinishedWithAnyTag [.cho, .ki] 2 1)]
    ⟨"WAH_BLAST", false, ops 14, ops 18⟩
  , energyXAttack "WHIRLWIND" .allEnemies 5 8
  , ⟨"WHISTLING_ARROWS", false, [.gainBlock .self (Dec.ofNat 3)], [.gainBlock .self (Dec.ofNat 4)]⟩
  , findInDraw "WISH" .all
  , ⟨"WREST", false, [.dislodgeOwnArrows (.draw 2)], [.dislodgeOwnArrows (.draw 3)]⟩
  , let stretch := mkGenPower "STRETCH_POWER" .buff .counter .none false
    let ops (amount : Nat) : EffectProgram := [.applyPower .livingTeammatePlayers stretch (Dec.ofNat amount)]
    ⟨"YOGA", false, ops 6, ops 8⟩ ]

set_option maxRecDepth 800 in
theorem vanillaHandwrittenProgramCount : handwrittenCardEffects.length = 179 := rfl

set_option maxRecDepth 800 in
set_option maxHeartbeats 400000 in
/-- A handwritten OnPlay program must never shadow a generated program. -/
theorem vanillaCardSourcesDisjoint :
    handwrittenCardEffects.all (fun program => (lookupGeneratedCard program.id false).isNone) = true := by
  decide

/-- Missing OnPlay behavior is distinct from an explicitly empty program. -/
def vanillaCardEffect (card : CardInstance) : Option EffectProgram :=
  if card.modelId.category != "CARD" then none
  else match handwrittenCardEffects.find? (·.id == card.modelId.entry) with
    | some program =>
        if program.costsX != card.energyCost.costsX then none
        else some (if card.upgradeLevel > 0 then program.upgradedOps else program.baseOps)
    | none => lookupGeneratedCard card.modelId.entry (card.upgradeLevel > 0)

private def approximateCardEffect (card : CardInstance) : Option EffectProgram :=
  if card.cardType == .attack && Dec.zero < card.baseDamage then
    some [.dealDamage .chosenTarget card.baseDamage]
  else if card.gainsBlock && Dec.zero < card.baseBlock then
    some [.gainBlock .self card.baseBlock]
  else none

/-- Example 2-move alternating coop guardian monster blueprint using `MonsterAI`. -/
def coopGuardianBlueprint : MonsterBlueprint :=
  { modelId := ModelId.mkMonster "COOP_GUARDIAN"
  , stateMachine :=
      { initialStateId := "SLAM"
      , currentStateId := "SLAM"
      , nodes := fun sid =>
          match sid with
          | "SLAM" => some { id := "SLAM", kind := .move "FORTIFY" true false }
          | "FORTIFY" => some { id := "FORTIFY", kind := .move "SLAM" true false }
          | _ => none }
  , moveEffects := fun moveId =>
      match moveId with
      | "SLAM" => [.dealDamage .allAllies (Dec.ofNat 7) 1 DamageProps.monsterMove]
      | "FORTIFY" =>
          [ .gainBlock .self (Dec.ofNat 8) BlockProps.monsterMove
          , .applyPower .self (mkStrengthPower 1) (Dec.ofNat 1) ]
      | _ => [] }

/-- Example Cultist blueprint (incant Ritual / Strength on first turn, then Strike). -/
def cultistBlueprint : MonsterBlueprint :=
  { modelId := ModelId.mkMonster "CULTIST"
  , stateMachine :=
      { initialStateId := "INCANT"
      , currentStateId := "INCANT"
      , nodes := fun sid =>
          match sid with
          | "INCANT" => some { id := "INCANT", kind := .move "DARK_STRIKE" true true }
          | "DARK_STRIKE" => some { id := "DARK_STRIKE", kind := .move "DARK_STRIKE" true false }
          | _ => none }
  , moveEffects := fun moveId =>
      match moveId with
      | "INCANT" => [.applyPower .self (mkStrengthPower 1) (Dec.ofNat 3)]
      | "DARK_STRIKE" => [.dealDamage .firstLivingPlayer (Dec.ofNat 6) 1 DamageProps.monsterMove]
      | _ => [] }

/-- `FatGremlin`: waking only changes animation; the following move escapes via `CreatureCmd`. -/
private def fatGremlinBlueprint : MonsterBlueprint :=
  { modelId := ModelId.mkMonster "FAT_GREMLIN"
  , stateMachine :=
      { initialStateId := "SPAWNED_MOVE"
      , currentStateId := "SPAWNED_MOVE"
      , nodes := fun sid =>
          match sid with
          | "SPAWNED_MOVE" => some { id := sid, kind := .move "FLEE_MOVE" }
          | "FLEE_MOVE" => some { id := sid, kind := .move "FLEE_MOVE" }
          | _ => none }
  , moveEffects := fun moveId => if moveId == "FLEE_MOVE" then [.escapeActor] else [] }

-- Vantom.cs:60–81,101–105,124–205 (standard, not Dread).
private def vantomMoves : GeneratedMonsterEntry :=
  let attack (base hard : Int) (hits : Nat := 1) : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := base, ascVal := hard }
      hits DamageProps.monsterMove true
  { id := "VANTOM", initialStateId := "INK_BLOT_MOVE"
  , nodes :=
      [{ id := "INK_BLOT_MOVE", followUpId := "INKY_LANCE_MOVE" },
       { id := "INKY_LANCE_MOVE", followUpId := "DISMEMBER_MOVE" },
       { id := "DISMEMBER_MOVE", followUpId := "PREPARE_MOVE" },
       { id := "PREPARE_MOVE", followUpId := "INK_BLOT_MOVE" }]
  , moves :=
      [{ moveId := "INK_BLOT_MOVE", ops := [attack 7 8] },
       { moveId := "INKY_LANCE_MOVE", ops := [attack 6 7 2] },
       { moveId := "DISMEMBER_MOVE", ops := [attack 26 30,
          .addGeneratedCardsToPlayers "WOUND" [(.discard, .bottom, .const 3)] ] },
       { moveId := "PREPARE_MOVE", ops := [.applyPower .self (mkStrengthPower 2) (Dec.ofNat 2)] }] }

/-- Every reachable Vantom state has a modeled move and follow-up. -/
theorem vantomMoves_wellFormed : monsterEntryWellFormed vantomMoves = true := by decide

private def vantomBlueprint : MonsterBlueprint :=
  { toMonsterBlueprint vantomMoves with
    afterAddedToRoom := [.applyPowerAsc .self (mkGenPower "SLIPPERY_POWER" .buff .counter .none false)
      { threshold := 8, baseVal := 8, ascVal := 9 }] }

-- FuzzyWurmCrawler.cs:29–33,48–89; IsPuffed only drives presentation.
private def fuzzyWurmCrawlerMoves : GeneratedMonsterEntry :=
  let acid : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := 4, ascVal := 6 }
      1 DamageProps.monsterMove true
  { id := "FUZZY_WURM_CRAWLER", initialStateId := "FIRST_ACID_GOOP"
  , nodes := [{ id := "FIRST_ACID_GOOP", followUpId := "INHALE" },
              { id := "INHALE", followUpId := "ACID_GOOP" },
              { id := "ACID_GOOP", followUpId := "FIRST_ACID_GOOP" }]
  , moves := [{ moveId := "FIRST_ACID_GOOP", ops := [acid] },
              { moveId := "INHALE", ops := [.applyPower .self (mkStrengthPower 7) (Dec.ofNat 7)] },
              { moveId := "ACID_GOOP", ops := [acid] }] }

theorem fuzzyWurmCrawlerMoves_wellFormed : monsterEntryWellFormed fuzzyWurmCrawlerMoves = true := by decide

-- Nibbit.cs:28–38,70–118. The three openings are resolved by the encounter:
-- alone Butt, front Slice, back Hiss. No additional role state is read after that.
private def nibbitMoves : GeneratedMonsterEntry :=
  let attack (normal deadly : Int) : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := normal, ascVal := deadly }
      1 DamageProps.monsterMove true
  { id := "NIBBIT", initialStateId := "BUTT_MOVE"
  , nodes := [{ id := "BUTT_MOVE", followUpId := "SLICE_MOVE" },
              { id := "SLICE_MOVE", followUpId := "HISS_MOVE" },
              { id := "HISS_MOVE", followUpId := "BUTT_MOVE" }]
  , moves := [{ moveId := "BUTT_MOVE", ops := [attack 12 13] },
              { moveId := "SLICE_MOVE", ops := [attack 6 7,
                .gainBlockAsc .self { threshold := 8, baseVal := 5, ascVal := 6 }] },
              { moveId := "HISS_MOVE", ops := [.applyPowerAsc .self (mkStrengthPower 2)
                { threshold := 9, baseVal := 2, ascVal := 3 }] }] }

theorem nibbitMoves_wellFormed : monsterEntryWellFormed nibbitMoves = true := by decide

private def nibbitBlueprint : MonsterBlueprint :=
  let bp := toMonsterBlueprint nibbitMoves
  { bp with stateMachine := { bp.stateMachine with initialStateId := "", currentStateId := "" } }

-- Tunneler.cs:40–54,69–103,132–146. DIZZY_MOVE is the declared regular move;
-- Burrowed instead queues Creature.StunInternal's temporary STUNNED move.
private def tunnelerMoves : GeneratedMonsterEntry :=
  let attack (normal deadly : Int) : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := normal, ascVal := deadly }
      1 DamageProps.monsterMove true
  { id := "TUNNELER", initialStateId := "BITE_MOVE"
  , nodes :=
      [{ id := "BITE_MOVE", followUpId := "BURROW_MOVE" },
       { id := "BURROW_MOVE", followUpId := "FROM_BELOW_MOVE" },
       { id := "FROM_BELOW_MOVE", followUpId := "FROM_BELOW_MOVE" },
       { id := "DIZZY_MOVE", followUpId := "BITE_MOVE" }]
  , moves :=
      [{ moveId := "BITE_MOVE", ops := [attack 13 15] },
       { moveId := "BURROW_MOVE", ops :=
         [.applyPower .self (mkGenPower "BURROWED_POWER" .buff .single .none false) (Dec.ofNat 1),
          .gainBlockAsc .self { threshold := 8, baseVal := 32, ascVal := 37 }] },
       { moveId := "FROM_BELOW_MOVE", ops := [attack 24 28] },
       { moveId := "DIZZY_MOVE", ops := [] }] }

/-- All declared Tunneler follow-ups name executable moves. -/
theorem tunnelerMoves_wellFormed : monsterEntryWellFormed tunnelerMoves = true := by decide

-- TheInsatiable.cs:58–78,105–183; standard (non-Dread) encounter.
private def insatiableMoves : GeneratedMonsterEntry :=
  let attack (normal deadly : Int) (hits : Nat := 1) : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := normal, ascVal := deadly }
      hits DamageProps.monsterMove true
  let sandpit := mkGenPower "SANDPIT_POWER" .buff .counter .instanced false
  let groups : List (PileType × CardPilePosition × AscensionVal) :=
    [(.draw, .random, .const 3), (.discard, .random, .const 3)]
  { id := "THE_INSATIABLE", initialStateId := "LIQUIFY_GROUND_MOVE"
  , nodes :=
      [{ id := "LIQUIFY_GROUND_MOVE", followUpId := "THRASH_MOVE" },
       { id := "THRASH_MOVE", followUpId := "LUNGING_BITE_MOVE" },
       { id := "LUNGING_BITE_MOVE", followUpId := "SALIVATE_MOVE" },
       { id := "SALIVATE_MOVE", followUpId := "THRASH_MOVE_2" },
       { id := "THRASH_MOVE_2", followUpId := "THRASH_MOVE" }]
  , moves :=
      [{ moveId := "LIQUIFY_GROUND_MOVE", ops := [.applyLinkedPowerToOpponents sandpit (Dec.ofNat 4),
          .addGeneratedCardsToPlayers "FRANTIC_ESCAPE" groups false] },
       { moveId := "THRASH_MOVE", ops := [attack 8 9 2] },
       { moveId := "LUNGING_BITE_MOVE", ops := [attack 28 31] },
       { moveId := "SALIVATE_MOVE", ops := [.applyPowerAsc .self (mkStrengthPower 2)
         { threshold := 9, baseVal := 2, ascVal := 3 }] },
       { moveId := "THRASH_MOVE_2", ops := [attack 8 9 2] }] }

/-- Every declared Insatiable state has an executable move and valid follow-up. -/
theorem insatiableMoves_wellFormed : monsterEntryWellFormed insatiableMoves = true := by decide

-- Aeonglass.cs:42–98,111–184; resolved non-Dread encounter.
private def aeonglassMoves : GeneratedMonsterEntry :=
  let attack (normal deadly : Int) (hits : Nat := 1) : EffectOp :=
    .dealDamageAsc .allAllies { threshold := 9, baseVal := normal, ascVal := deadly }
      hits DamageProps.monsterMove true
  { id := "AEONGLASS", initialStateId := "EBB_MOVE"
  , nodes :=
      [{ id := "EBB_MOVE", followUpId := "EYE_LASERS_MOVE" },
       { id := "EYE_LASERS_MOVE", followUpId := "INCREASING_INTENSITY_MOVE" },
       { id := "INCREASING_INTENSITY_MOVE", followUpId := "EBB_MOVE" }]
  , moves :=
      [{ moveId := "EBB_MOVE", ops := [attack 22 26, .gainBlock .self (Dec.ofNat 33) BlockProps.monsterMove] },
       { moveId := "EYE_LASERS_MOVE", ops := [attack 11 12 2] },
       { moveId := "INCREASING_INTENSITY_MOVE", ops :=
         [.escalateCardDamage (ModelId.mkCard "WITHER") (Dec.ofNat 3),
          .addGeneratedCardsToPlayers "WITHER" [(.discard, .random, { threshold := 9, baseVal := 1, ascVal := 2 })],
          .applyPowerValue .self (mkStrengthPower 0)
            (.ascensionWithPriorEscalations { threshold := 9, baseVal := 3, ascVal := 4 })] }] }

theorem aeonglassMoves_wellFormed : monsterEntryWellFormed aeonglassMoves = true := by decide

private def aeonglassBlueprint : MonsterBlueprint :=
  let pressure := mkGenPower "WITHERING_PRESENCE_POWER" .buff .counter .instanced false
  { toMonsterBlueprint aeonglassMoves with afterAddedToRoom :=
      [.applyLinkedPowerToOpponents { pressure with playsUntilTrigger := some 6 } (Dec.ofNat 6) true,
       .applyPower .self (mkGenPower "ARTIFACT_POWER" .buff .counter .none false) (Dec.ofNat 3)] }

def vanillaMonsterBlueprint (mid : ModelId) : Option MonsterBlueprint :=
  match mid.entry with
  | "COOP_GUARDIAN" => some coopGuardianBlueprint
  | "CULTIST"       => some cultistBlueprint
  | "FAT_GREMLIN"   => some fatGremlinBlueprint
  | "VANTOM"        => some vantomBlueprint
  | "FUZZY_WURM_CRAWLER" => some (toMonsterBlueprint fuzzyWurmCrawlerMoves)
  | "NIBBIT"        => some nibbitBlueprint
  | "TUNNELER"      => some (toMonsterBlueprint tunnelerMoves)
  | "THE_INSATIABLE" => some (toMonsterBlueprint insatiableMoves)
  | "AEONGLASS"    => some aeonglassBlueprint
  | _               => none

def fullVanillaMonsterBlueprint (mid : ModelId) : Option MonsterBlueprint :=
  match vanillaMonsterBlueprint mid with
  | some bp => some bp
  | none    => lookupGeneratedMonster mid.entry

/-- Default original-game environment. Undefined card programs cannot be played. -/
def vanillaEffectEnv : EffectEnv :=
  { behaviorReg := vanillaBehaviorRegistry
  , cardEffect := vanillaCardEffect
  , potionEffect := fun potionId =>
      if potionId.entry == "SNECKO_OIL" then some ⟨.anyPlayer, [.draw (.fixed 7), .randomizeHandEnergyCosts], false⟩
      else if potionId.entry == "SOLDIERS_STEW" then some ⟨.anyPlayer, [.addTaggedReplay .strike 1], false⟩
      else lookupGeneratedPotion potionId.entry
  , monsterBlueprint := fullVanillaMonsterBlueprint }

/-- Opt in to damage/block approximations from explicit card instance data. -/
def exploratoryVanillaEffectEnv : EffectEnv :=
  { vanillaEffectEnv with cardEffect := fun card =>
      (vanillaCardEffect card).orElse fun _ => approximateCardEffect card }

end Sts2Model.Sim
