/-
  Headless Effect IR interpreter, potion execution, enemy AI turn loop,
  and step-level causal DamageAttribution capture (zero UI / animation dependencies).
-/
import Sts2Model.Multiplayer.ActionQueueSet
import Sts2Model.Model.History
import Sts2Model.Command.AttackCommand
import Sts2Model.Command.PowerCmd
import Sts2Model.Command.OrbCmd
import Sts2Model.Mechanics.Regent
import Sts2Model.Mechanics.Necrobinder
import Sts2Model.Mechanics.Fool
import Sts2Model.Mechanics.Melody
import Sts2Model.Combat.MonsterAI
import Sts2Model.Combat.TurnLoop
import Sts2Model.Sim.Generated.CardDefaults

namespace Sts2Model.Sim

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Mechanics
open Sts2Model.Multiplayer

/-- Abstract target selector evaluated at effect execution time. -/
inductive EffectTarget where
  | self
  | chosenTarget
  | ownOsty
  | livingChosenTarget
  | allEnemies
  | randomEnemy
  | lowestHpEnemy
  | allAllies
  | livingTeammatePlayers
  | firstLivingPlayer
  | player (pid : PlayerId)
  | creature (cid : CreatureId)
  deriving Repr, DecidableEq, Inhabited

/-- Explicit state-delta fallback for unmodeled/long-tail cards, relics, or events
    during counterfactual partial replay. -/
structure OpaqueStateDelta where
  label        : String := "opaque"
  hpDeltas     : List (CreatureId × Int) := []
  blockDeltas  : List (CreatureId × Int) := []
  powerDeltas  : List (CreatureId × ModelId × Int) := []
  energyDeltas : List (PlayerId × Int) := []
  starsDeltas  : List (PlayerId × Int) := []
  deriving Repr, DecidableEq, Inhabited

inductive HistoryCount where
  | generated (model : Option ModelId := none)
  | draws
  | extraDrawsThisTurn
  | finishedPlays
  | orbChannels (kind : OrbKind)
  | ownFinishedThisTurn (kind : Option CardType := none)
  | ownEtherealFinishes
  | melodiesThisTurn
  | priorEnergySpentThisTurn
  | starsGainedThisTurn
  | ownUnblockedDamageHits
  | ostyAttacksThisTurn
  deriving Repr, DecidableEq

private def HistoryCount.eval (cs : CombatState) (pid : Option PlayerId) (query : HistoryCount)
    (source : Option CardInstance := none) : Nat :=
  match query with
  | .generated model => pid.elim 0 (fun owner => cs.countGeneratedCards owner model)
  | .draws =>
      cs.history.countP fun
        | .cardDrawn _ owner _ _ => pid == some owner
        | _ => false
  | .extraDrawsThisTurn =>
      cs.history.countP fun
        | .cardDrawn turn owner _ opening => !opening && pid == some owner && cs.matchesTurnStamp turn
        | _ => false
  | .finishedPlays =>
      cs.history.countP fun
        | .cardPlayFinished .. => true
        | _ => false
  | .orbChannels kind =>
      cs.history.countP fun
        | .orbChanneled _ _ owner recorded => pid == some owner && recorded == kind
        | _ => false
  | .ownFinishedThisTurn kind =>
      cs.history.countP fun
        | .cardPlayFinished turn play _ recorded _ =>
            pid == some play.playerId && kind.all (· == recorded) && cs.matchesTurnStamp turn
        | _ => false
  | .ownEtherealFinishes =>
      cs.history.countP fun
        | .cardPlayFinished _ play _ _ ethereal => ethereal && pid == some play.playerId
        | _ => false
  | .melodiesThisTurn => pid.elim 0 (Sts2Model.Mechanics.melodiesThisTurn cs)
  | .priorEnergySpentThisTurn =>
      source.elim 0 fun card =>
        let (total, current) := cs.history.foldl (fun (total, openPayment) entry =>
          match entry with
          | .energySpent turn owner amount =>
              (if pid == some owner && cs.matchesTurnStamp turn then total + amount else total, openPayment)
          | .cardPlayStarted turn play _ =>
              if pid == some play.playerId && play.cardId == card.instanceId && cs.matchesTurnStamp turn
              then (total, play.energySpent) else (total, openPayment)
          | .cardPlayFinished turn play _ _ _ =>
              if pid == some play.playerId && play.cardId == card.instanceId && cs.matchesTurnStamp turn
              then (total, 0) else (total, openPayment)
          | _ => (total, openPayment)) (0, 0)
        total - current
  | .starsGainedThisTurn =>
      cs.history.foldl (fun total entry =>
        match entry with
        | .starsModified turn owner delta =>
            if delta > 0 && pid == some owner && cs.matchesTurnStamp turn then total + delta.toNat else total
        | _ => total) 0
  | .ownUnblockedDamageHits =>
      ((pid.bind cs.findPlayer).map (·.creatureId)).elim 0 fun owner =>
        cs.history.countP fun
          | .damageDealt _ _ result => result.receiverId == owner && result.unblockedDamage > 0
          | _ => false
  | .ostyAttacksThisTurn =>
      (pid.bind (findOsty cs)).elim 0 fun osty =>
        cs.history.countP fun
          | .creatureAttacked turn attacker => attacker == osty.id && cs.matchesTurnStamp turn
          | _ => false

theorem ownFinishedThisTurn_ignores_other_player (cs : CombatState) (player : PlayerId)
    (play : CardPlay) (card : CardInstance) (kind : Option CardType) (h : player ≠ play.playerId) :
    (HistoryCount.ownFinishedThisTurn kind).eval (cs.recordCardPlayFinished play card) (some player) =
      (HistoryCount.ownFinishedThisTurn kind).eval cs (some player) := by
  simp [HistoryCount.eval, CombatState.recordCardPlayFinished, CombatState.recordHistory, h,
    CombatState.matchesTurnStamp, CombatState.findPlayer]

theorem ostyAttackCount_ignores_other_attacker (cs : CombatState) (pid : PlayerId)
    (osty : Creature) (attacker : CreatureId) (turn : CombatTurnStamp)
    (found : findOsty cs pid = some osty) (other : attacker ≠ osty.id) :
    HistoryCount.ostyAttacksThisTurn.eval (cs.recordHistory (.creatureAttacked turn attacker)) (some pid) =
      HistoryCount.ostyAttacksThisTurn.eval cs (some pid) := by
  simp only [findOsty] at found
  simp [HistoryCount.eval, CombatState.recordHistory, findOsty, found, CombatState.matchesTurnStamp,
    CombatState.findPlayer, other]

/-- Existence queries over original events, independent of the current contents of piles or powers. -/
inductive TurnOccurrence where
  | ownCardExhausted
  | ownPowerApplied (power : ModelId)
  | ownHpLoss
  deriving Repr, DecidableEq

private def TurnOccurrence.eval (cs : CombatState) (actor : CreatureId) : TurnOccurrence → Bool
  | .ownCardExhausted => cs.history.any fun
      | .cardExhausted turn owner _ => actor == owner && cs.matchesTurnStamp turn
      | _ => false
  | .ownPowerApplied model => cs.history.any fun
      | .powerReceived turn power _ applier _ =>
          model == power && applier == some actor && cs.matchesTurnStamp turn
      | _ => false
  | .ownHpLoss => cs.history.any fun
      | .damageDealt turn _ result =>
          result.receiverId == actor && result.unblockedDamage > 0 && cs.matchesTurnStamp turn
      | _ => false

theorem ownCardExhausted_ignores_other_actor (cs : CombatState) (actor owner : CreatureId)
    (turn : CombatTurnStamp) (cid : CardInstanceId) (other : actor ≠ owner) :
    TurnOccurrence.ownCardExhausted.eval (cs.recordHistory (.cardExhausted turn owner cid)) actor =
      TurnOccurrence.ownCardExhausted.eval cs actor := by
  have noMatch : (actor == owner) = false := beq_eq_false_iff_ne.mpr other
  simp [TurnOccurrence.eval, CombatState.recordHistory, CombatState.matchesTurnStamp, CombatState.findPlayer, noMatch]

theorem ownHpLoss_ignores_other_receiver (cs : CombatState) (actor : CreatureId)
    (turn : CombatTurnStamp) (dealer : Option CreatureId) (result : DamageResult)
    (other : result.receiverId ≠ actor) :
    TurnOccurrence.ownHpLoss.eval (cs.recordHistory (.damageDealt turn dealer result)) actor =
      TurnOccurrence.ownHpLoss.eval cs actor := by
  have noMatch : (result.receiverId == actor) = false := beq_eq_false_iff_ne.mpr other
  simp [TurnOccurrence.eval, CombatState.recordHistory, CombatState.matchesTurnStamp, CombatState.findPlayer, noMatch]

private def countPoweredHits (cs : CombatState) (target : CreatureId) (dealerMatches : CreatureId → Bool) : Nat :=
  cs.history.countP fun
    | .damageDealt turn (some dealer) result =>
        result.receiverId == target && result.props.isPoweredAttack && cs.matchesTurnStamp turn && dealerMatches dealer
    | _ => false

theorem countPoweredHits_ignores_different_receiver (cs : CombatState) (turn : CombatTurnStamp)
    (target dealer : CreatureId) (result : DamageResult) (dealerMatches : CreatureId → Bool)
    (other : result.receiverId ≠ target) :
    countPoweredHits (cs.recordHistory (.damageDealt turn (some dealer) result)) target dealerMatches =
      countPoweredHits cs target dealerMatches := by
  have mismatch : (result.receiverId == target) = false := beq_eq_false_iff_ne.mpr other
  simp [countPoweredHits, CombatState.recordHistory, mismatch] <;> rfl

/-- Runtime operands whose calculation and source are statically known. -/
inductive EffectValue where
  | actorBlock (base multiplier : Dec)
  | chosenBlock (base multiplier : Dec)
  | pileCount (pile : PileType) (base multiplier : Dec) (model : Option ModelId := none)
  | chosenPowerAmount (power : ModelId) (base multiplier : Dec)
  | chosenPositivePowerAmount (power : ModelId)
  | chosenPowerBands (power : ModelId) (divisor : Nat) (base multiplier : Dec)
  | chosenNonTemporaryDebuffs (base multiplier : Dec)
  | poweredHitsByTeammates (base multiplier : Dec)
  | countTaggedCards (tag : CardTag) (base multiplier : Dec)
  | countStarCostCards (base multiplier : Dec)
  | livingEnemyPowerTotal (power : ModelId)
  | historyCount (query : HistoryCount) (base multiplier : Dec)
  | ascensionWithPriorEscalations (base : AscensionVal)
  deriving Repr, DecidableEq

private def EffectValue.eval (cs : CombatState) (actor : CreatureId) (pid : Option PlayerId)
    (chosen : Option CreatureId) : EffectValue → Dec
  | .actorBlock b m =>
      Dec.add b (Dec.mul m (Dec.ofNat (((cs.findCreature actor).map (·.block)).getD 0)))
  | .chosenBlock b m =>
      Dec.add b (Dec.mul m (Dec.ofNat (((chosen.bind cs.findCreature).map (·.block)).getD 0)))
  | .pileCount pile b m model =>
      let n := ((pid.bind cs.findPlayer).bind (·.combatState)).elim 0 fun pcs =>
        let cards := pcs.piles.getPile pile
        match model with
        | none => cards.length
        | some id => cards.countP (·.modelId == id)
      Dec.add b (Dec.mul m (Dec.ofNat n))
  | .chosenPowerAmount power b m =>
      let amount := (chosen.bind cs.findCreature).elim 0 (·.getPowerAmount power)
      Dec.add b (Dec.mul m (Dec.ofInt amount))
  | .chosenPositivePowerAmount power =>
      Dec.ofInt (max 0 ((chosen.bind cs.findCreature).elim 0 (·.getPowerAmount power)))
  | .chosenPowerBands power divisor b m =>
      let amount := (chosen.bind cs.findCreature).elim 0 (·.getPowerAmount power)
      b.add (m.mul (Dec.ofInt (amount / Int.ofNat divisor)))
  | .chosenNonTemporaryDebuffs base perPower =>
      let count := (chosen.bind cs.findCreature).elim 0 fun target =>
        target.powers.countP fun power => power.typeForCurrentAmount == .debuff &&
          (Sts2Model.Catalog.temporaryPowerLink power.modelId.entry).isNone
      base.add (perPower.mul (Dec.ofNat count))
  | .poweredHitsByTeammates base perHit =>
      let count := match chosen, cs.findCreature actor with
        | some target, some caster => countPoweredHits cs target fun dealer =>
            dealer != actor && (cs.findCreature dealer).any (·.side == caster.side)
        | _, _ => 0
      base.add (perHit.mul (Dec.ofNat count))
  | .countTaggedCards tag b m =>
      let n := ((pid.bind cs.findPlayer).bind (·.combatState)).elim 0 fun pcs =>
        pcs.piles.countMatching (·.hasTag tag)
      b.add (m.mul (Dec.ofNat n))
  | .countStarCostCards b m =>
      let n := ((pid.bind cs.findPlayer).bind (·.combatState)).elim 0 fun pcs =>
        -- Native -1 (no star cost) is normalized to 0; all current explicit vanilla costs are positive.
        pcs.piles.countMatching (fun c => c.baseStarCost > 0 || c.hasStarCostX)
      b.add (m.mul (Dec.ofNat n))
  | .livingEnemyPowerTotal power =>
      Dec.ofInt (cs.enemies.foldl (fun n c => if c.isAlive then n + c.getPowerAmount power else n) 0)
  | .historyCount query b m => Dec.add b (Dec.mul m (Dec.ofNat (query.eval cs pid)))
  | .ascensionWithPriorEscalations base =>
      let count := ((cs.findCreature actor).bind (·.monster)).elim 0 (·.escalation)
      Dec.ofInt (base.eval cs.ascensionLevel + Int.ofNat (count - 1))

/-- A repeat count from a constant, captured payment or the combat state. -/
inductive EffectCount where
  | fixed (count : Nat)
  | energyX (upgradeBonus : Nat := 0) (doubleAt : Option Nat := none)
  | starX
  | orbCount (distinctModels : Bool := false)
  | historyCount (query : HistoryCount) (offset : Nat := 0)
  | ifTurnOccurred (query : TurnOccurrence) (yes no : Nat)
  | ifFinishedWithAnyTag (tags : List CardTag) (yes no : Nat)
  | hittableEnemies
  | handSpace
  | handCardsOfType (kind : CardType)
  deriving Repr, DecidableEq

instance (n : Nat) : OfNat EffectCount n where
  ofNat := .fixed n

private def countOrbModels : List OrbInstance → Nat
  | [] => 0
  | orb :: rest =>
      countOrbModels rest + if rest.any (·.modelId == orb.modelId) then 0 else 1

private def EffectCount.eval (cs : CombatState) (reg : BehaviorRegistry)
    (pid : Option PlayerId) (source : Option CardInstance) : EffectCount → Nat
  | .fixed count => count
  | .energyX bonus doubleAt =>
      source.elim 0 fun card =>
        let x := modifyXValue cs reg card card.energyCost.capturedXValue + bonus
        if doubleAt.any (· ≤ x) then 2 * x else x
  | .starX => source.elim 0 fun card => modifyXValue cs reg card card.lastStarsSpent
  | .orbCount distinct =>
      let orbs := ((pid.bind cs.findPlayer).bind (·.combatState)).elim [] (·.orbQueue.orbs)
      if distinct then countOrbModels orbs else orbs.length
  | .historyCount query offset => offset + query.eval cs pid source
  | .ifTurnOccurred query yes no =>
      (pid.bind cs.findPlayer).elim no (fun player => if query.eval cs player.creatureId then yes else no)
  | .ifFinishedWithAnyTag tags yes no =>
      if pid.any (fun owner => Mechanics.playedAnyTagThisTurn cs owner tags) then yes else no
  | .hittableEnemies => cs.hittableEnemies.length
  | .handSpace => ((pid.bind cs.findPlayer).bind (·.combatState)).elim 0 fun pcs =>
      PlayerPiles.maxCardsInHand - pcs.piles.hand.length
  | .handCardsOfType kind => ((pid.bind cs.findPlayer).bind (·.combatState)).elim 0 fun pcs =>
      pcs.piles.hand.countP (·.cardType == kind)

inductive OrbEvokeMode where
  | each
  | last
  | twiceEach
  deriving Repr, DecidableEq

/-- Sources of a delayed block amount, distinguished by when it is measured. -/
inductive NextTurnBlock where
  | currentBlock
  | repeatGain (amount : Dec)
  | separateGain (now later : Dec)
  deriving Repr, DecidableEq

inductive CardChoiceFilter where
  | all
  | ofType (kind : CardType)
  | ofEitherType (first second : CardType)
  | tagged (tag : CardTag)
  | withoutKeyword (keyword : CardKeyword)
  | skillWithoutSly
  | replayEligible
  | attackSkillOrPower
  | upgradable
  deriving Repr, DecidableEq

def CardChoiceFilter.matches (filter : CardChoiceFilter) (card : CardInstance) : Bool :=
  match filter with
  | .all => true
  | .ofType kind => card.cardType == kind
  | .ofEitherType first second => card.cardType == first || card.cardType == second
  | .tagged tag => card.hasTag tag
  | .withoutKeyword keyword => !card.hasKeyword keyword
  | .skillWithoutSly => card.cardType == .skill && !card.isSlyThisTurn
  | .replayEligible =>
      !card.hasKeyword .unplayable && card.cardType != .curse && card.cardType != .quest &&
      card.enchantedReplayCount < 1
  | .attackSkillOrPower => card.cardType == .attack || card.cardType == .skill || card.cardType == .power
  | .upgradable => canOfferCardUpgrade card

inductive RandomCardEffect where
  | exhaust
  | addReplay (amount : Int)
  deriving Repr, DecidableEq

inductive CardChoiceAction where
  | discardHand
  | exhaustHand
  | moveFromPile (origin dest : PileType) (filter : CardChoiceFilter := .all) (top : Bool := false)
  | exhaustFromPile (origin : PileType)
  | cloneFromHand (filter : CardChoiceFilter) (copies : Nat)
  | addKeywordToHand (keyword : CardKeyword)
  | giveSingleTurnSly
  | addHandReplay (count : Int) (combatCost : Int)
  | upgradeHand
  | transformFromPile (origin : PileType) (entry : String) (upgrade : ReplacementUpgrade)
  deriving Repr, DecidableEq

def CardChoiceAction.cancelsOtherPlays : CardChoiceAction → Bool
  | .discardHand | .exhaustHand | .cloneFromHand .. | .addKeywordToHand _ | .giveSingleTurnSly |
      .addHandReplay .. | .upgradeHand => true
  | .moveFromPile origin _ _ _ => origin == .hand
  | .transformFromPile origin _ _ => origin == .hand
  | .exhaustFromPile _ => false

private def CardChoiceAction.candidates (action : CardChoiceAction) (cs : CombatState)
    (pid : PlayerId) : List CardInstanceId :=
  let (pile, filter) := match action with
    | .discardHand | .exhaustHand => (PileType.hand, CardChoiceFilter.all)
    | .moveFromPile origin _ filter _ => (origin, filter)
    | .exhaustFromPile origin => (origin, .all)
    | .cloneFromHand filter _ => (.hand, filter)
    | .addKeywordToHand keyword => (.hand, .withoutKeyword keyword)
    | .giveSingleTurnSly => (.hand, .skillWithoutSly)
    | .addHandReplay .. => (.hand, .all)
    | .upgradeHand => (.hand, .upgradable)
    | .transformFromPile origin _ _ => (origin, .all)
  let cards := ((cs.findPlayer pid).bind (·.combatState)).elim [] (·.piles.getPile pile)
  cards.filterMap fun card => if filter.matches card then some card.instanceId else none

/-- Commands whose original source iterates living players on the caster's side. -/
inductive TeamEffect where
  | draw (count : Nat)
  | gainEnergy (amount : Nat)
  | gainBlock (amount : Dec)
  | applyPower (power : PowerInstance) (amount : Dec)
  | generate (entry : String) (pile : PileType) (count : Nat) (position : CardPilePosition := .bottom)
  | createShivs (count : Nat)
  deriving Repr, DecidableEq

inductive ExhaustAttackSelection where
  | hand
  | unexhaustedOfType (kind : CardType)
  deriving Repr, DecidableEq

inductive OstyAttackAmount where
  | fixed (amount : Dec)
  | currentHpAdded (base : Dec)
  | maxHpAdded (base : Dec)
  | otherOstyAttackCards (base perCard : Dec)
  deriving Repr, DecidableEq

inductive OstyAttackFollowUp where
  | none
  | applyPowerToEnemies (power : PowerInstance) (amount : Dec)
  | blockAndSacrifice (amount : Dec)
  | drawOnFirstPlay
  deriving Repr, DecidableEq

/-- Deterministic retrieval snapshots; neither branch counts as a draw. -/
inductive HandReturn where
  | zeroEnergyFromDiscard
  | modelFromOutsideHand (model : ModelId)
  deriving Repr, DecidableEq

/-- Follow-ups read only the results returned by this attack, not the creature's final HP. -/
inductive AttackFollowUp where
  | blockIncludingOverkill
  | powerFromTotalDamage (power : PowerInstance)
  | energyOnKill (amount : Nat)
  | starsOnKill (amount : Nat)
  | attackAllOnKill (amount : Dec)
  | forgeFromPriorPoweredHits (base perHit : Dec)
  deriving Repr, DecidableEq

/-- The payload of an arrow shot runs after reserving the slot but before attaching it. -/
inductive ArrowShotDamage where
  | command (hits : EffectCount := .fixed 1)
  /-- One attack, scaled by the count on the generated card instance. -/
  | commandFromFlorescence
  /-- Direct arrow hit, then cap-only damage to the first receiver's hittable teammates. -/
  | receiptSplash (removeAfterPrimary : List ModelId)
  deriving Repr, DecidableEq

/-- Follow-up of a successful active retrieval, after the arrow callbacks finish. -/
inductive ArrowDislodgeFollowUp where
  | draw (count : Nat)
  | applyToTarget (power : PowerInstance) (amount : Dec)
  | chooseDiscardToTop
  deriving Repr, DecidableEq

/-- Pure algebraic DSL for card, potion, and monster move effects. -/
inductive EffectOp where
  /-- Descends from a direct damage call unless the source constructed a `DamageCmd.Attack`. -/
  | dealDamage (target : EffectTarget) (amount : Dec) (hits : Nat := 1) (props : ValueProp := DamageProps.card)
      (isAttackCommand : Bool := false)
  /-- A powered `DamageCmd.Attack`, which stops between hits when its attacker dies. -/
  | attack (target : EffectTarget) (amount : Dec) (hits : EffectCount := .fixed 1)
  | attackIfPileAtLeast (target : EffectTarget) (amount : Dec) (pile : PileType) (minimum : Nat)
  | attackWithFollowUp (target : EffectTarget) (amount : Dec) (followUp : AttackFollowUp)
  | attackWithReceiptSplash (amount : Dec)
  | attackWithKillWaves (amount : Dec)
  /-- `DamageCmd.Attack(...).FromOsty`: the card source stays with the player; the attacker is their living pet. -/
  | attackFromOsty (target : EffectTarget) (amount : OstyAttackAmount) (hits : EffectCount := .fixed 1)
      (followUp : OstyAttackFollowUp := .none)
  /-- Capture the hit count before exhausting the selected instances one at a time. -/
  | attackAfterExhausting (target : EffectTarget) (amount : Dec) (selection : ExhaustAttackSelection)
  /-- Apply powers in order, with all amounts computed from the same resolved X. -/
  | applyPowersEnergyX (target : EffectTarget) (offset : Nat) (powers : List (PowerInstance × Int))
  | gainBlock (target : EffectTarget) (amount : Dec) (props : ValueProp := BlockProps.card)
  /-- Snapshot this power's amount before gaining Block, then reapply the positive snapshot. -/
  | gainBlockThenReapplyPower (amount : Dec) (power : PowerInstance)
  | sacrificeOstyForBlock (maxHpMultiplier : Nat)
  | loseAllBlock (target : EffectTarget)
  | blockNextTurn (source : NextTurnBlock)
  | gainBlockPerOccurrence (amount : Dec) (event : TurnOccurrence) (extraGains : Nat)
  | applyPower (target : EffectTarget) (power : PowerInstance) (amount : Dec)
  | applyLinkedPowerToOpponents (power : PowerInstance) (amount : Dec) (includeNonPlayers : Bool := false)
  | modifyPowerTargetingActor (powerId : ModelId) (delta : Dec)
  | applyPowerAfterAnyTag (tags : List CardTag) (target : EffectTarget) (power : PowerInstance) (amount : Dec)
  | removePower (target : EffectTarget) (powerId : ModelId)
  | draw (count : EffectCount)
  /-- Card continuation: reserve a batch from the top before executing its nested plays. -/
  | autoPlayDrawTop (count : EffectCount) (forceExhaust : Bool := false)
  | exhaustHandThenAutoPlayDrawTop (upgrade : Bool)
  | drawIfHistoryBelow (query : HistoryCount) (limit count : Nat)
  | drawThenBlockIfType (kind : CardType) (amount : Dec)
  | drawThroughType (kind : CardType)
  | drawAndGainEnergyIfHandEmpty (draws energy : Nat)
  | forEachTeamPlayer (includeCaster : Bool) (effect : TeamEffect)
  | discardFromHand (count : Nat)
  | exhaustFromHand (count : Nat)
  | exhaustUpToFromHand (maximum : Nat)
  | moveFromCombatPile (origin dest : PileType) (filter : CardChoiceFilter := .all) (top : Bool := false)
  | returnChosenDiscardToHand (maximum : Nat) (optional : Bool)
  | takeCardFromAllyDraw
  | exhaustFromCombatPile (origin : PileType)
  | cloneFromHand (filter : CardChoiceFilter) (copies : Nat)
  | addKeywordToHand (keyword : CardKeyword)
  | giveSingleTurnSly
  | addHandReplay (count : Int) (combatCost : Int)
  | chooseHandUpgrade
  /-- Upgrade the actor's cards in one pile or all five, excluding the source instance. -/
  | upgradeCombatCards (pile : Option PileType := none)
  | transformChosen (origin : PileType) (entry : String) (minimum maximum : Nat)
      (upgrade : ReplacementUpgrade := .none)
  | randomCard (pile : PileType) (filter : CardChoiceFilter) (effect : RandomCardEffect)
      (prefer : Option CardChoiceFilter := none)
  | attackWithCardTarget (amount : Option Dec := none)
  | gainBlockFromActorPower (power : ModelId)
  | discardAllHand
  | discardHandThenDraw
  | returnCardsToHand (selection : HandReturn)
  | exhaustSelf
  /-- Snapshot non-attack cards in hand; exhaust each one before gaining this block. -/
  | exhaustNonAttacksForBlock (amount : Dec)
  | exhaustTaggedForShot (tag : CardTag) (upgraded : Bool)
  | gainEnergy (amount : Nat)
  | gainEnergyIfOccurred (amount : Nat) (event : TurnOccurrence)
  | gainStars (amount : Nat)
  | heal (target : EffectTarget) (amount : Dec)
  | healMaxHpPercent (target : EffectTarget) (percent : Dec)
  | gainMaxHp (target : EffectTarget) (amount : Dec)
  | loseMaxHp (target : EffectTarget) (amount : Dec)
  | channelOrb (kind : OrbKind) (count : EffectCount := .fixed 1)
  | activateOrbKindPassives (kind : OrbKind) (repetitions : Nat) (atChosenTarget : Bool := false)
  | evokeOrb (count : EffectCount := .fixed 1) (dequeue : OrbEvokeMode := .each)
  | forge (amount : Dec)
  | addCardToPile (card : CardInstance) (pile : PileType) (pos : CardPilePosition := .bottom)
  | addGeneratedCard (cardEntry : String) (pile : PileType) (count : EffectCount := .fixed 1)
      (pos : CardPilePosition := .bottom) (upgraded : Bool := false)
  /-- Allocate and insert each placement before proceeding to the next player. -/
  | addGeneratedCardsToPlayers (cardEntry : String) (groups : List (PileType × CardPilePosition × AscensionVal))
      (livingOnly : Bool := true)
  /-- Allocate the cards together, then perform each single-card generation command in order. -/
  | addGeneratedCardPlacements (cardEntry : String) (placements : List (PileType × CardPilePosition))
  | createShivs (count : EffectCount) (upgradeAfterInsertion : Bool := false)
  | cloneSourceToDiscard (cost : Option Int := none)
  /-- Legion of Bone snapshots living player creatures before summoning; ordinary summons use the actor. -/
  | summonOsty (amount : Dec) (count : EffectCount := .fixed 1) (allLivingPlayers : Bool := false)
  | shootArrow (target : EffectTarget) (damage : Dec) (payload : ArrowShotDamage := .command)
      (afterShot : List (PowerInstance × Dec) := [])
      (powerFromReceiptBeforeImpale : Option PowerInstance := none)
  | gainArrowSlot
  | dislodgeOwnArrows (followUp : ArrowDislodgeFollowUp)
  | escapeActor
  | dealDamageAsc (target : EffectTarget) (amt : AscensionVal) (hits : Nat := 1)
      (props : ValueProp := DamageProps.monsterMove) (isAttackCommand : Bool := false)
  | gainBlockAsc (target : EffectTarget) (amt : AscensionVal) (props : ValueProp := BlockProps.monsterMove)
  | applyPowerAsc (target : EffectTarget) (power : PowerInstance) (amt : AscensionVal)
  /-- Increase a monster's escalation state and adjust existing combat copies of the affected card. -/
  | escalateCardDamage (card : ModelId) (delta : Dec)
  | addOrbSlots (count : Nat)
  | removeOrbSlots (count : Nat)
  | addPlayedCardCombatCost (amount : Int)
  | setPlayedCardCombatCost (cost : Int)
  | freeHandThisTurn
  | modifyHandEnergyCosts (modifier : LocalCostModifier) (kind : Option CardType := none)
      (skipEnergyX : Bool := false)
  | addTaggedReplay (tag : CardTag) (count : Int)
  | randomizeHandEnergyCosts
  | dealDamageValue (target : EffectTarget) (amount : EffectValue) (hits : Nat) (props : ValueProp)
      (isAttackCommand : Bool := false)
  | gainBlockValue (target : EffectTarget) (amount : EffectValue) (props : ValueProp)
  | applyPowerValue (target : EffectTarget) (power : PowerInstance) (amount : EffectValue)
  | gainCurrentEnergy
  | applyPowerIfPresent (target : EffectTarget) (power : PowerInstance) (amount : Dec)
  | dealDamageIfPower (target : EffectTarget) (power : ModelId) (amount : Dec)
      (hitsIfPresent hitsOtherwise : Nat) (props : ValueProp) (isAttackCommand : Bool := false)
  | drawIfNoAttacks (count : Nat)
  | applyOpaque (delta : OpaqueStateDelta)
  deriving Repr, DecidableEq

abbrev EffectProgram := List EffectOp

private def EffectCount.requiresHistory : EffectCount → Bool
  | .historyCount .. | .ifTurnOccurred .. | .ifFinishedWithAnyTag .. => true
  | _ => false

private def EffectOp.requiresHistory (cs : CombatState) (pid : PlayerId) : EffectOp → Bool
  | .attack _ _ count | .draw count | .autoPlayDrawTop count _ | .channelOrb _ count | .evokeOrb count _ |
      .addGeneratedCard _ _ count _ _ | .createShivs count _ | .summonOsty _ count _ => count.requiresHistory
  | .shootArrow _ _ (.command count) _ _ => count.requiresHistory
  | .attackFromOsty _ _ count followUp =>
      (count.requiresHistory || followUp == .drawOnFirstPlay) && (findOsty cs pid).any Creature.isAlive
  | .dealDamageValue _ (.historyCount ..) .. | .gainBlockValue _ (.historyCount ..) _ |
      .applyPowerValue _ _ (.historyCount ..) => true
  | .dealDamageValue _ (.poweredHitsByTeammates ..) .. |
      .attackWithFollowUp _ _ (.forgeFromPriorPoweredHits ..) => true
  | .drawIfHistoryBelow .. | .gainBlockPerOccurrence .. | .gainEnergyIfOccurred .. => true
  | .applyPowerAfterAnyTag .. => true
  | .returnCardsToHand .zeroEnergyFromDiscard =>
      ((cs.findPlayer pid).bind (·.combatState)).any fun pcs =>
        pcs.piles.discard.any Mechanics.melodyCostNeedsHistory
  | _ => false

/-- Monster move state machine paired with concrete EffectPrograms per move ID. -/
structure MonsterBlueprint where
  modelId      : ModelId
  stateMachine : MonsterStateMachine
  moveEffects  : StateId → EffectProgram
  afterAddedToRoom : EffectProgram := []

/-- An OnUse program with the target and applier rules extracted from its potion model. -/
structure PotionProgram where
  targetType : TargetType
  ops : EffectProgram
  powerFromTarget : Bool := false
  deriving Repr, DecidableEq

/-- Validate the target received by `UsePotionAction` before removing the potion.
    An absent single creature target defaults to the user, not a random candidate. -/
def resolvePotionTarget (cs : CombatState) (owner : CreatureId) (ty : TargetType)
    (requested : Option CreatureId) : Option (Option CreatureId) :=
  let selected :=
    match ty with
    | .self | .anyEnemy | .anyPlayer | .anyAlly => some (requested.getD owner)
    | _ => requested
  match selected with
  | none => some none
  | some id => do
      let target ← cs.findCreature id
      if !target.isAlive then none
      else
        let valid : Bool := match ty with
          | .self => id == owner
          | .anyPlayer => target.isPlayer
          | .anyEnemy => (cs.findCreature owner).any (·.side != target.side)
          | .anyAlly => id != owner && (cs.findCreature owner).any (·.side == target.side)
          | _ => false
        if valid then some (some id) else none

/-- Closed headless simulation environment (no UI / Godot runtime required). -/
structure EffectEnv where
  behaviorReg      : CombatState → BehaviorRegistry := fun _ _ => HookBehavior.neutral
  cardEffect       : CardInstance → Option EffectProgram := fun _ => none
  potionEffect     : ModelId → Option PotionProgram := fun _ => none
  monsterBlueprint : ModelId → Option MonsterBlueprint := fun _ => none

def applyIntDeltaClamped (cur : Nat) (delta : Int) (maxBound : Nat) : Nat :=
  let raw : Int := (cur : Int) + delta
  min maxBound (Int.toNat (max 0 raw))

/-- Apply an `OpaqueStateDelta` fallback step directly to `CombatState`. -/
def applyOpaqueDelta (cs : CombatState) (d : OpaqueStateDelta) : CombatState :=
  let csHp := d.hpDeltas.foldl (fun acc (cid, delta) =>
    acc.updateCreature cid fun c =>
      { c with currentHp := applyIntDeltaClamped c.currentHp delta c.maxHp }) cs
  let csBlk := d.blockDeltas.foldl (fun acc (cid, delta) =>
    acc.updateCreature cid fun c =>
      { c with block := applyIntDeltaClamped c.block delta Creature.statCap }) csHp
  let csPow := d.powerDeltas.foldl (fun acc (cid, mid, delta) =>
    match acc.findCreature cid with
    | none => acc
    | some c =>
        match c.powers.find? (·.modelId == mid) with
        | some ex =>
            let newAmt := PowerInstance.clampAmount (ex.amount + delta)
            let upd : PowerInstance := { ex with amount := newAmt }
            acc.updateCreature cid fun cr =>
              if upd.shouldRemoveDueToAmount then
                { cr with powers := cr.powers.filter (·.instanceId != ex.instanceId) }
              else
                { cr with powers := cr.powers.map fun p => if p.instanceId == ex.instanceId then upd else p }
        | none =>
            if delta == 0 then acc
            else
              let (newId, acc1) := acc.allocInstanceId
              let pType : PowerType := if delta < 0 then .debuff else .buff
              let newPow : PowerInstance :=
                { instanceId := newId
                , modelId := mid
                , ownerId := cid
                , powerType := pType
                , stackType := .counter
                , allowNegative := delta < 0
                , amount := PowerInstance.clampAmount delta }
              if newPow.shouldRemoveDueToAmount then acc1
              else acc1.updateCreature cid fun cr => { cr with powers := cr.powers ++ [newPow] }) csBlk
  let csEnergy := d.energyDeltas.foldl (fun acc (pid, delta) =>
    acc.updatePlayer pid fun p =>
      match p.combatState with
      | none => p
      | some pcs =>
          { p with combatState := some { pcs with energy := applyIntDeltaClamped pcs.energy delta Creature.statCap } }) csPow
  d.starsDeltas.foldl (fun acc (pid, delta) =>
    acc.updatePlayer pid fun p =>
      match p.combatState with
      | none => p
      | some pcs =>
          { p with combatState := some { pcs with stars := applyIntDeltaClamped pcs.stars delta Creature.statCap } }) csEnergy

def resolveEffectTargets (cs : CombatState) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (t : EffectTarget) : List CreatureId × CombatState :=
  match t with
  | .self => ([actorCid], cs)
  | .ownOsty =>
      let pet := (cs.findCreature actorCid >>= (·.playerId)) >>= findOsty cs
      (pet.toList.map (·.id), cs)
  | .chosenTarget =>
      match chosenTarget with
      | some tid => ([tid], cs)
      | none => ([], cs)
  | .livingChosenTarget =>
      (if (chosenTarget.bind cs.findCreature).any Creature.isAlive then chosenTarget.toList else [], cs)
  | .allEnemies => (cs.hittableEnemies.map (·.id), cs)
  | .randomEnemy =>
      let enemies := cs.hittableEnemies
      match enemies with
      | [] => ([], cs)
      | xs =>
          let (idx, rng') := cs.rng.nextInt xs.length
          let picked := (xs[idx]?.map (fun c => [c.id])).getD []
          (picked, { cs with rng := rng' })
  | .lowestHpEnemy =>
      let victim := cs.hittableEnemies.foldl (fun best c =>
        if best.all (fun (other : Creature) => c.currentHp < other.currentHp) then some c else best) none
      (victim.toList.map (·.id), cs)
  | .allAllies => ((cs.allies.filter (·.isAlive)).map (·.id), cs)
  | .livingTeammatePlayers =>
      let ids := (cs.findCreature actorCid).elim [] fun caster =>
        (cs.getTeammatesOf caster.side).filterMap fun c =>
          if c.isAlive && c.isPlayer then some c.id else none
      (ids, cs)
  | .firstLivingPlayer =>
      match cs.allies.find? (fun c => c.isAlive && c.isPlayer) with
      | some c => ([c.id], cs)
      | none =>
          match cs.allies.find? (·.isAlive) with
          | some c => ([c.id], cs)
          | none => ([], cs)
  | .player pid =>
      match cs.findPlayer pid with
      | some p => ([p.creatureId], cs)
      | none => ([], cs)
  | .creature cid => ([cid], cs)

def dealerHasPaperPhrog (cs : CombatState) (dealer : Creature) : Bool :=
  match dealer.playerId.bind cs.findPlayer with
  | some p => p.relics.any fun r => !r.isMelted && r.modelId == ModelId.mkRelic "PAPER_PHROG"
  | none   => false

private def describeDamageHit (cs csAfter : CombatState) (reg : BehaviorRegistry) (stepIdx : Nat)
    (dealerCid : Option CreatureId) (target : Creature) (amount : Dec) (props : ValueProp)
    (cardSource : Option CardInstance) (hookType : ModifyDamageHookType) (results : List DamageResult) :
    List CombatHistoryEntryEx × DamageAttribution :=
  let dealer := dealerCid.bind cs.findCreature
  let (modified, _) := modifyDamage cs reg (some target) dealer amount props cardSource hookType
  let attr : DamageAttribution :=
    { round := cs.roundNumber
    , stepIdx
    , dealerId := dealerCid
    , targetId := target.id
    , cardModelId := cardSource.map (·.modelId)
    , baseDamage := amount
    , props
    , dealerStrength := dealer.elim 0 (·.getPowerAmount (ModelId.mkPower "STRENGTH_POWER"))
    , dealerWeak := dealer.any (·.hasPower (ModelId.mkPower "WEAK_POWER"))
    , targetVulnerable := target.hasPower (ModelId.mkPower "VULNERABLE_POWER")
    , paperPhrog := dealer.any (dealerHasPaperPhrog cs)
    , modifiedDamage := modified
    , blockedDamage := results.foldl (fun acc r => acc + r.blockedDamage) 0
    , unblockedDamage := results.foldl (fun acc r => acc + r.unblockedDamage) 0
    , overkillDamage := results.foldl (fun acc r => acc + r.overkillDamage) 0
    , targetHpBefore := target.currentHp
    , targetHpAfter := (csAfter.findCreature target.id).elim target.currentHp (·.currentHp) }
  let history := results.map fun r =>
    .damageReceived cs.roundNumber cs.currentSide r.receiverId dealerCid (cardSource.map (·.modelId)) r
  (history, attr)

/-- Execute a single damage hit against `tid`, capturing full `DamageAttribution` and history entries. -/
def execSingleHitWithAttribution (env : EffectEnv) (cs : CombatState) (stepIdx : Nat)
    (dealerCid : Option CreatureId) (tid : CreatureId) (amount : Dec) (props : ValueProp)
    (cardSource : Option CardInstance) (inCommittedBatch : Bool := false)
    (hookType : ModifyDamageHookType := .all) :
    CombatState × List DamageResult × List CombatHistoryEntryEx × List DamageAttribution :=
  match cs.findCreature tid with
  | none => (cs, [], [], [])
  | some target =>
      if target.isDead then (cs, [], [], [])
      else
        let reg := env.behaviorReg cs
        let (csAfter, results) :=
          if inCommittedBatch then
            damageHitWithBeforeReceived cs reg tid amount props dealerCid cardSource hookType [] true
          else damageSingleTarget cs reg tid amount props dealerCid cardSource hookType
        let (hist, attr) := describeDamageHit cs csAfter reg stepIdx dealerCid target amount props
          cardSource hookType results
        (csAfter, results, hist, [attr])

private def execGainBlockOp (env : EffectEnv) (cs : CombatState) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (cardSource : Option CardInstance)
    (choiceStream : ChoiceStream) (tgt : EffectTarget) (amt : Dec) (props : ValueProp)
    (cardPlay : Option CardPlay) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
  let (csFinal, hist) := tids.foldl (fun (s, hAcc) tid =>
    let (s', modBlk) := gainBlock s (env.behaviorReg s) tid amt props cardSource (cardPlay := cardPlay)
    let h := CombatHistoryEntryEx.blockGained s.roundNumber s.currentSide tid modBlk.truncate props
      (cardSource.map (·.instanceId))
    (s', hAcc ++ [h])) (cs0, [])
  (csFinal, hist, [], choiceStream)

private structure ExecutedDamage where
  combat : CombatState
  history : List CombatHistoryEntryEx := []
  attributions : List DamageAttribution := []
  receiptGroups : List (List DamageResult) := []

private def ExecutedDamage.results (damage : ExecutedDamage) : List DamageResult :=
  damage.receiptGroups.flatten

private def resolveDamageOp (env : EffectEnv) (cs : CombatState) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (cardSource : Option CardInstance) (stepIdx : Nat)
    (tgt : EffectTarget) (amt : Dec) (hits : Nat) (props : ValueProp) (isAttackCommand : Bool)
    (hookType : ModifyDamageHookType := .all) (fixedTargets : Option (List CreatureId) := none)
    (collectResults : Bool := false) :
    ExecutedDamage := Id.run do
  let reg := env.behaviorReg cs
  if isAttackCommand && !AttackCommand.canExecute cs reg (some actorCid) then
    return { combat := cs }
  let (cs, claims) := if isAttackCommand then AttackCommand.begin cs actorCid props cardSource else (cs, [])
  let hits := if isAttackCommand then modifyAttackHitCount cs reg cardSource hits else hits
  -- AttackCommand draws a fresh random opponent per hit, including singleton draws.
  let random := tgt == .randomEnemy
  let areaAttack := isAttackCommand && tgt == .allEnemies
  let monsterArea := isAttackCommand && tgt == .allAllies && cardSource.isNone &&
    (cs.findCreature actorCid).any (·.side == .enemy)
  let rec pickLiving (index : Nat) : List Creature → List CreatureId
    | [] => []
    | c :: rest =>
        if c.isDead then pickLiving index rest
        else match index with
          | 0 => [c.id]
          | n + 1 => pickLiving n rest
  let resolve := fun (s : CombatState) =>
    if areaAttack then (s.enemies.filterMap fun c => if c.isAlive then some c.id else none, s)
    else if monsterArea then
      (s.allies.filterMap fun c => if c.isPlayer && c.isAlive then some c.id else none, s)
    else if isAttackCommand && random then
      let count := s.enemies.countP Creature.isAlive
      if count == 0 then ([], s)
      else
        let (idx, rng) := s.rng.nextInt count
        (pickLiving idx s.enemies, { s with rng })
    else resolveEffectTargets s actorCid chosenTarget tgt
  let retarget := fixedTargets.isNone && (random || areaAttack || monsterArea)
  let (fixedIds, cs0) := match fixedTargets with
    | some ids => (ids, cs)
    | none => if retarget then ([], cs) else resolve cs
  let keepResults := isAttackCommand || collectResults
  let rec hitLoop (rem : Nat) (curCs : CombatState)
      (accRes : List (List DamageResult)) (accHist : List CombatHistoryEntryEx)
      (accAttrs : List DamageAttribution) :
      CombatState × List (List DamageResult) × List CombatHistoryEntryEx × List DamageAttribution :=
    match rem with
    | 0 => (curCs, accRes, accHist, accAttrs)
    | k + 1 =>
        if (isAttackCommand || random) && (curCs.findCreature actorCid).any Creature.isDead then
          (curCs, accRes, accHist, accAttrs)
        else
          let (ids, started) := if retarget then resolve curCs else (fixedIds, curCs)
          match ids with
          | [] => (started, accRes, accHist, accAttrs)
          | [tid] =>
              let (s, rs, hs, attrs) :=
                execSingleHitWithAttribution env started stepIdx (some actorCid) tid amt props cardSource
                  (hookType := hookType)
              if isAttackCommand && rs.isEmpty then (s, accRes, accHist, accAttrs)
              else hitLoop k s (if keepResults then rs :: accRes else accRes)
                (hs.reverseAux accHist) (attrs.reverseAux accAttrs)
          | _ =>
              let committed := !(started.findCreature actorCid).any Creature.isDead
              let (s, revBatch, hs, ats) := ids.foldl
                (fun (s, rs, hs, ats) tid =>
                  let (next, rr, hh, aa) :=
                    execSingleHitWithAttribution env s stepIdx (some actorCid) tid amt props cardSource committed hookType
                  (next, rr.reverseAux rs, hh.reverseAux hs, aa.reverseAux ats))
                (started, [], accHist, accAttrs)
              let batch := revBatch.reverse
              let settled :=
                if committed then
                  (finishDamage (s, batch) (env.behaviorReg s) (some actorCid) cardSource []).1
                else s
              hitLoop k settled (if keepResults then batch :: accRes else accRes) hs ats
  let (csFinal, revRes, revHist, revAttrs) := hitLoop hits cs0 [] [] []
  let groups := revRes.reverse
  if !isAttackCommand then return ⟨csFinal, revHist.reverse, revAttrs.reverse, groups⟩
  let side :=
    if tgt == .allAllies then some CombatSide.player
    else if tgt == .allEnemies || random then some CombatSide.enemy
    else (fixedIds.head?.bind cs0.findCreature).map (·.side)
  let attack : AttackResolution := ⟨actorCid, props, cardSource, side, groups⟩
  let done := AttackCommand.finish csFinal (env.behaviorReg csFinal) attack [] claims
  let event := CombatHistoryEntryEx.creatureAttacked cs0.roundNumber cs0.currentSide actorCid attack.results
  return ⟨done.combat, revHist.reverseAux (event :: done.history), revAttrs.reverse, done.attack.receiptGroups⟩

private def resolveReceiptSplash (env : EffectEnv) (cs : CombatState)
    (actor target : CreatureId) (source : Option CardInstance) (stepIdx : Nat)
    (amount : Dec) (props : ValueProp) (removeAfterPrimary : List ModelId := []) : ExecutedDamage :=
  let primary := resolveDamageOp env cs actor none source stepIdx (.creature target) amount 1
    props false (collectResults := true)
  let drained := removeAfterPrimary.foldl (fun state id =>
    Sts2Model.Command.removePowerByModel state actor id) primary.combat
  let state := { primary with combat := drained }
  match primary.results.head? with
  | none => state
  | some receipt =>
      let targets := (drained.findCreature receipt.receiverId).elim [] fun receiver =>
        (drained.getTeammatesOf receiver.side).filterMap fun c =>
          if c.id != target && c.isAlive && c.isHittableFlag then some c.id else none
      if targets.isEmpty then state else
        let amount := Dec.ofNat (receipt.totalDamage + receipt.overkillDamage)
        let splash := resolveDamageOp env drained actor none source stepIdx (.creature target) amount 1
          DamageProps.card false .capOnly (some targets) (collectResults := true)
        { combat := splash.combat
        , history := primary.history ++ splash.history
        , attributions := primary.attributions ++ splash.attributions
        , receiptGroups := primary.receiptGroups ++ splash.receiptGroups }

private def resolveKillWaves (env : EffectEnv) (cs : CombatState) (actor : CreatureId)
    (source : Option CardInstance) (stepIdx : Nat) (amount : Dec) : ExecutedDamage := Id.run do
  let mut state := cs
  let mut pending := 1
  let mut groups := []
  let mut history := []
  let mut attributions := []
  -- The modeled damage callbacks cannot add or revive enemy targets.
  for _ in [:cs.enemies.length + 1] do
    if pending == 0 || !(state.findCreature actor).any Creature.isAlive then break
    let targets := state.hittableEnemies.map (·.id)
    if targets.isEmpty then break
    let wave := resolveDamageOp env state actor none source stepIdx .allEnemies amount 1
      DamageProps.card false (fixedTargets := some targets) (collectResults := true)
    state := wave.combat
    pending := pending - 1 + wave.results.countP (·.wasTargetKilled)
    groups := wave.receiptGroups.reverseAux groups
    history := wave.history.reverseAux history
    attributions := wave.attributions.reverseAux attributions
  return ⟨state, history.reverse, attributions.reverse, groups.reverse⟩

@[inline] private def execDealDamageOp (env : EffectEnv) (cs : CombatState) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (cardSource : Option CardInstance) (stepIdx : Nat)
    (choiceStream : ChoiceStream) (tgt : EffectTarget) (amt : Dec) (hits : Nat) (props : ValueProp)
    (isAttackCommand : Bool := false) : CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let result := resolveDamageOp env cs actorCid chosenTarget cardSource stepIdx tgt amt hits props isAttackCommand
  (result.combat, result.history, result.attributions, choiceStream)

private def execApplyPowerOp (env : EffectEnv) (cs : CombatState) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (choiceStream : ChoiceStream)
    (tgt : EffectTarget) (template : PowerInstance) (amt : Dec) (applier : Option CreatureId := none) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
  let applier := some (applier.getD actorCid)
  let (csFinal, hist) := tids.foldl (fun (s, hAcc) tid =>
    let (s', appliedOpt) := Sts2Model.Command.applyPower s (env.behaviorReg s) template tid amt applier []
    match appliedOpt with
    | some _ =>
        let h := CombatHistoryEntryEx.powerReceived s.roundNumber s.currentSide template.modelId
          tid applier amt.truncate
        (s', hAcc ++ [h])
    | none => (s', hAcc)) (cs0, [])
  (csFinal, hist, [], choiceStream)

private def drawEffectEntry (cs : CombatState) (pid : PlayerId) (card : CardInstance) : CombatHistoryEntryEx :=
  .cardDrawn cs.roundNumber cs.currentSide pid card.instanceId false

private def execDrawOp (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (count : Nat)
    (stream : ChoiceStream) : CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let (next, drawn) := drawCards cs reg pid count
  (next, drawn.map (drawEffectEntry next pid), [], stream)

private def execOstyAttackOp (env : EffectEnv) (cs : CombatState) (pid : PlayerId) (owner : CreatureId)
    (chosenTarget : Option CreatureId) (source : Option CardInstance) (stepIdx : Nat)
    (choiceStream : ChoiceStream) (target : EffectTarget) (base : OstyAttackAmount) (count : EffectCount)
    (followUp : OstyAttackFollowUp) (cardPlay : Option CardPlay) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream := Id.run do
  let some osty := findOsty cs pid | return (cs, [], [], choiceStream)
  if osty.isDead then return (cs, [], [], choiceStream)
  let amt := match base with
    | .fixed amount => amount
    | .currentHpAdded amount => amount.add (Dec.ofNat osty.currentHp)
    | .maxHpAdded amount => amount.add (Dec.ofNat osty.maxHp)
    | .otherOstyAttackCards amount perCard =>
        let isOther := fun (c : CardInstance) => c.hasTag .ostyAttack && !source.any (·.instanceId == c.instanceId)
        let n := ((cs.findPlayer pid).bind (·.combatState)).elim 0 (fun pcs => pcs.piles.countMatching isOther)
        amount.add (perCard.mul (Dec.ofNat n))
  let (hit, hist, attrs, choices) := execDealDamageOp env cs osty.id chosenTarget source stepIdx choiceStream
    target amt (count.eval cs (env.behaviorReg cs) (some pid) source) DamageProps.card true
  match followUp with
  | .none => return (hit, hist, attrs, choices)
  | .applyPowerToEnemies power amount =>
      let (next, added, _, _) := execApplyPowerOp env hit owner none choices .allEnemies power amount
      return (next, hist ++ added, attrs, choices)
  | .blockAndSacrifice amount =>
      let (blocked, added, _, _) := if AttackCommand.canExecute hit (env.behaviorReg hit) (some owner)
        then execGainBlockOp env hit owner none source choices .self amount BlockProps.card cardPlay
        else (hit, [], [], choices)
      let settled := match findOsty blocked pid with
        | some pet =>
            if pet.isAlive then
              (kill blocked (env.behaviorReg blocked) pet.id).1
            else blocked
        | none => blocked
      return (settled, hist ++ added, attrs, choices)
  | .drawOnFirstPlay =>
      if source.any (fun card => hit.cardFinishedThisTurn pid card.instanceId) then
        return (hit, hist, attrs, choices)
      let (next, drawn, _, _) := execDrawOp hit (env.behaviorReg hit) pid 1 choices
      return (next, hist ++ drawn, attrs, choices)

private structure CardChoiceRequest where
  chooser : PlayerId
  action : CardChoiceAction
  minimum : Nat
  maximum : Nat

private def livingAllyPlayer (cs : CombatState) (pid : PlayerId)
    (target : Option CreatureId) : Option PlayerId := do
  let actor ← (cs.findPlayer pid).bind (fun p => cs.findCreature p.creatureId)
  let ally ← target.bind cs.findCreature
  if ally.isAlive && ally.side == actor.side then ally.playerId else none

private def EffectOp.cardChoice (cs : CombatState) (pid : PlayerId)
    (target : Option CreatureId) : EffectOp → Option CardChoiceRequest
  | .discardFromHand count => some ⟨pid, .discardHand, count, count⟩
  | .exhaustFromHand count => some ⟨pid, .exhaustHand, count, count⟩
  | .exhaustUpToFromHand maximum => some ⟨pid, .exhaustHand, 0, maximum⟩
  | .moveFromCombatPile origin dest filter top => some ⟨pid, .moveFromPile origin dest filter top, 1, 1⟩
  | .returnChosenDiscardToHand maximum optional => do
      let pcs ← (cs.findPlayer pid).bind (·.combatState)
      let count := min maximum (PlayerPiles.maxCardsInHand - pcs.piles.hand.length)
      if count == 0 then none else some ⟨pid, .moveFromPile .discard .hand, if optional then 0 else count, count⟩
  | .takeCardFromAllyDraw => do
      let chooser ← livingAllyPlayer cs pid target
      some ⟨chooser, .moveFromPile .draw .hand, 1, 1⟩
  | .exhaustFromCombatPile origin => some ⟨pid, .exhaustFromPile origin, 1, 1⟩
  | .cloneFromHand filter copies => some ⟨pid, .cloneFromHand filter copies, 1, 1⟩
  | .addKeywordToHand keyword => some ⟨pid, .addKeywordToHand keyword, 1, 1⟩
  | .giveSingleTurnSly => some ⟨pid, .giveSingleTurnSly, 1, 1⟩
  | .addHandReplay count cost => some ⟨pid, .addHandReplay count cost, 1, 1⟩
  | .chooseHandUpgrade => some ⟨pid, .upgradeHand, 1, 1⟩
  | .transformChosen origin entry minimum maximum upgrade =>
      some ⟨pid, .transformFromPile origin entry upgrade, minimum, maximum⟩
  | _ => none

/-- The original fixed-count picker takes all candidates if too few are available.
    A range requires confirmation, even when every candidate would fit. -/
private def automaticCardChoice (ids : List CardInstanceId) (minimum maximum : Nat) : Bool :=
  ids.isEmpty || (minimum == maximum && ids.length ≤ minimum)

private def execDiscard (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry)
    (cards : List CardInstance) : CombatState × List CombatHistoryEntryEx × List CardInstance :=
  let (next, processed, sly) := discardCombatCards cs behaviorReg cards
  (next, processed.map (fun c => .cardDiscarded cs.roundNumber cs.currentSide c.ownerId c.instanceId), sly)

private def selectedHandCards (cs : CombatState) (pid : PlayerId) (ids : List CardInstanceId) : List CardInstance :=
  let hand := ((cs.findPlayer pid).bind (·.combatState)).elim [] (·.piles.hand)
  ids.filterMap fun id => hand.find? (·.instanceId == id)

private def execDiscardHand (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (source : Option CardInstanceId) (redraw : Bool) (stream : ChoiceStream) :
    CombatState × List CombatHistoryEntryEx × List CardInstance :=
  let hand := ((cs.findPlayer pid).bind (·.combatState)).elim [] (·.piles.hand)
  let cards := if source.isSome then hand.filter (fun c => some c.instanceId != source) else hand
  let (next, hist, sly) := execDiscard cs env.behaviorReg cards
  if !redraw || hist.isEmpty then (next, hist, sly)
  else
    let (drawn, draws, _, _) := execDrawOp next (env.behaviorReg next) pid cards.length stream
    (drawn, hist ++ draws, sly)

private def exhaustSelected (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (ids : List CardInstanceId) : CombatState × List CombatHistoryEntryEx :=
  let (moved, history) := ids.foldl (fun (s, hist) id =>
    let (next, exhausted) := exhaustCard s reg pid id
    let hist := if exhausted.isSome then .cardExhausted s.roundNumber s.currentSide pid id :: hist else hist
    (next, hist)) (cs, ([] : List CombatHistoryEntryEx))
  (moved, history.reverse)

private def execRandomCard (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (pile : PileType) (filter : CardChoiceFilter) (effect : RandomCardEffect)
    (prefer : Option CardChoiceFilter) : Except String (CombatState × List CombatHistoryEntryEx) := do
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [])
  let cards := pcs.piles.getPile pile
  let eligible := match filter with
    | .all => cards
    | _ => cards.filter filter.matches
  let candidates := prefer.elim eligible fun preference =>
    let preferred := eligible.filter preference.matches
    if preferred.isEmpty then eligible else preferred
  let (sampled, chosen) ← sampleCombatCard cs candidates
  let some card := chosen | return (sampled, [])
  match effect with
  | .exhaust => return exhaustSelected sampled (env.behaviorReg sampled) pid [card.instanceId]
  | .addReplay amount =>
      let idx := cards.findIdx (·.instanceId == card.instanceId)
      let updated := { card with baseReplayCount := card.baseReplayCount + amount }
      let piles := pcs.piles.setPile pile (cards.set idx updated)
      return (sampled.updatePlayer pid fun p => { p with combatState := some { pcs with piles } }, [])

private def cloneToPile (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (source : CardInstance) (creator : PlayerId) (dest : PileType) (cost : Option Int := none) :
    CombatState × CombatHistoryEntryEx :=
  let (clone, allocated) := allocCombatCardClone cs source cost
  let history := CombatHistoryEntryEx.cardGenerated cs.roundNumber cs.currentSide clone.ownerId clone.instanceId (some creator)
  (finishGeneratedCard behaviorReg allocated clone (some creator) dest .bottom (isClone := true), history)

private def applyCardChoice (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry)
    (pid : PlayerId) (action : CardChoiceAction) (ids : List CardInstanceId) :
    Except String (CombatState × List CombatHistoryEntryEx) :=
  let reg := behaviorReg cs
  match action with
  | .upgradeHand => do
      if ids.isEmpty then return (cs, [])
      let next ← upgradeCombatPileCards cs reg pid [.hand] (fun c => ids.contains c.instanceId)
      return (next, [])
  | .transformFromPile _ entry upgrade => do
      let (next, history) ← ids.foldlM (fun (acc : CombatState × Array CombatHistoryEntryEx) cid => do
        let (state, history) := acc
        let (next, replacement) ← transformCombatCard behaviorReg state pid cid entry upgrade
        let history := replacement.elim history fun id =>
          history.push (.cardGenerated state.roundNumber state.currentSide pid id (some pid))
        return (next, history)) (cs, #[])
      return (next, history.toList)
  | .discardHand =>
      let (next, hist, _) := execDiscard cs behaviorReg (selectedHandCards cs pid ids)
      .ok (next, hist)
  | .exhaustHand => .ok (exhaustSelected cs reg pid ids)
  | .exhaustFromPile origin =>
      .ok (if origin.isCombatPile then exhaustSelected cs reg pid ids else (cs, []))
  | .addKeywordToHand _ | .giveSingleTurnSly | .addHandReplay .. =>
      match ids.head? with
      | none => .ok (cs, [])
      | some cid =>
          let update := fun c =>
            match action with
            | .addKeywordToHand keyword => c.addKeyword keyword
            | .addHandReplay count cost =>
                { c with
                  baseReplayCount := c.baseReplayCount + count
                  energyCost := if c.energyCost.costsX || c.energyCost.baseCost < 0 then c.energyCost
                    else c.energyCost.addThisCombat cost }
            | _ => { c with singleTurnSly := true }
          let next := cs.updatePlayer pid fun p =>
            { p with combatState := p.combatState.map fun pcs =>
                let hand := pcs.piles.hand.modify (pcs.piles.hand.findIdx (·.instanceId == cid)) update
                { pcs with piles.hand := hand } }
          .ok (next, [])
  | .cloneFromHand _ copies => do
      if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then return (cs, [])
      let some cid := ids.head? | return (cs, [])
      let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [])
      let some card := pcs.piles.hand.find? (·.instanceId == cid) | return (cs, [])
      let (next, revHist) := copies.fold (fun _ _ (state, hist) =>
        let (next, added) := cloneToPile behaviorReg state card pid .hand
        (next, added :: hist)) (cs, [])
      return (next, revHist.reverse)
  | .moveFromPile origin dest _ top =>
      if ids.isEmpty || !cs.isInProgress || cs.isEnding || isCombatEnding cs reg ||
          !origin.isCombatPile || !dest.isCombatPile then .ok (cs, [])
      else match cs.findPlayer pid with
        | none => .ok (cs, [])
        | some player =>
          if !(cs.findCreature player.creatureId).any Creature.isAlive then .ok (cs, [])
          else
            let next := cs.updatePlayer pid fun p =>
              { p with combatState := p.combatState.map fun pcs =>
                let piles := ids.foldl (fun piles cid =>
                  let actual := if dest == .hand && piles.hand.length ≥ PlayerPiles.maxCardsInHand then .discard else dest
                  (moveCard piles cid actual (if top then .top else .bottom)).1) pcs.piles
                { pcs with piles } }
            .ok (next, [])

private def execAutomaticCardChoice (env : EffectEnv) (cs : CombatState)
    (request : Option CardChoiceRequest) (choiceStream : ChoiceStream) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  match request with
  | none => (cs, [], [], choiceStream)
  | some ⟨pid, action, minimum, maximum⟩ =>
      let ids := action.candidates cs pid
      if automaticCardChoice ids minimum maximum then
        let (next, hist) := (applyCardChoice cs env.behaviorReg pid action ids).toOption.getD (cs, [])
        (next, hist, [], choiceStream)
      else (cs, [], [], choiceStream)

private def execUpgradeCombatCards (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (pile : Option PileType) (source : Option CardInstance) : Except String CombatState :=
  upgradeCombatPileCards cs reg pid (pile.elim [.hand, .draw, .discard, .exhaust, .play] (· :: []))
    (fun card => source.all (·.instanceId != card.instanceId))

private def retrieveArrowsForCard (env : EffectEnv) (cs : CombatState) (actor : CreatureId)
    (target : Option CreatureId) (source : Option CardInstance) : Option CombatState :=
  target.bind (fun id => dislodgePlayerArrows cs (env.behaviorReg cs) id actor source)

private def discardToDrawTop : EffectOp := .moveFromCombatPile .discard .draw .all true

private def generateCardBatch (env : EffectEnv) (cs : CombatState) (creator : Option PlayerId)
    (owners : List PlayerId) (entry : String) (pile : PileType) (pos : CardPilePosition)
    (count : Nat) (upgraded : Bool) : CombatState × List CombatHistoryEntryEx := Id.run do
  let mut allocated := cs
  let mut cards := #[]
  for _ in [:count] do
    for pid in owners do
      if let some card := Generated.makeGeneratedCard entry pid allocated.nextInstanceId then
        cards := cards.push (if upgraded then { card with upgradeLevel := 1 } else card)
        allocated := allocated.allocInstanceId.2
  -- Allocate all instances before a generation listener can allocate an ID of its own.
  let (next, revHist) := cards.foldl (fun (s, hs) card =>
    let h := CombatHistoryEntryEx.cardGenerated s.roundNumber s.currentSide card.ownerId card.instanceId creator
    (finishGeneratedCard env.behaviorReg s card creator pile pos, h :: hs)) (allocated, [])
  return (next, revHist.reverse)

private def createShivBatch (env : EffectEnv) (cs : CombatState) (owner : PlayerId) (count : Nat) :
    CombatState × List CombatHistoryEntryEx :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs (env.behaviorReg cs) then (cs, [])
  else generateCardBatch env cs (some owner) [owner] "SHIV" .hand .bottom count false

/-- Test eligibility as each teammate is reached; earlier callbacks can change it. -/
def teamPlayerRecipient (includeCaster : Bool) (caster : PlayerId) (creature : Creature) : Option PlayerId :=
  if creature.isAlive then creature.playerId.filter (fun pid => includeCaster || pid != caster)
  else none

private def execTeamEffect (env : EffectEnv) (cs : CombatState) (caster : PlayerId) (actor : CreatureId)
    (includeCaster : Bool) (effect : TeamEffect) (source : Option CardInstance) (stream : ChoiceStream)
    (cardPlay : Option CardPlay) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream := Id.run do
  let some owner := cs.findCreature actor | return (cs, [], [], stream)
  let mut next := cs
  let mut history : Array CombatHistoryEntryEx := #[]
  for teammate in cs.getTeammatesOf owner.side do
    let some current := next.findCreature teammate.id | continue
    let some pid := teamPlayerRecipient includeCaster caster current | continue
    match effect with
    | .draw count =>
        let (state, hist, _, _) := execDrawOp next (env.behaviorReg next) pid count stream
        next := state
        history := hist.foldl Array.push history
    | .gainEnergy amount =>
        next := gainPlayerEnergy next (env.behaviorReg next) pid (Dec.ofNat amount)
    | .gainBlock amount =>
        let (state, hist, _, _) := execGainBlockOp env next actor (some current.id)
          source stream .chosenTarget amount BlockProps.card cardPlay
        next := state
        history := hist.foldl Array.push history
    | .applyPower template amount =>
        let (state, hist, _, _) := execApplyPowerOp env next actor (some current.id)
          stream .chosenTarget template amount
        next := state
        history := hist.foldl Array.push history
    | .generate entry pile count position =>
        if next.isInProgress && pile.isCombatPile then
          let (state, hist) := generateCardBatch env next (some caster) [pid] entry pile position count false
          next := state
          history := hist.foldl Array.push history
    | .createShivs count =>
        -- Each call inserts one card with the recipient as creator and runs its listeners before the next call.
        for _ in [:count] do
          let (state, hist) := createShivBatch env next pid 1
          next := state
          history := hist.foldl Array.push history
  return (next, history.toList, [], stream)

private def changePlayedCardCost (cs : CombatState) (pid : Option PlayerId)
    (source : Option CardInstance) (adjust : CardEnergyCost → CardEnergyCost) : CombatState :=
  match pid, source with
  | some pid, some source => cs.updatePlayer pid fun p =>
      { p with combatState := p.combatState.map fun pcs =>
          let play := pcs.piles.play.map fun c =>
            if c.instanceId == source.instanceId then { c with energyCost := adjust c.energyCost }
            else c
          { pcs with piles.play := play } }
  | _, _ => cs

private def execForge (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (amount : Dec) : CombatState × List CombatHistoryEntryEx :=
  let (next, fresh) := forgeSovereignBlade env.behaviorReg cs pid amount
  (next, fresh.map fun (owner, id) => .cardGenerated cs.roundNumber cs.currentSide owner id (some owner))

def execOp (env : EffectEnv) (cs : CombatState) (actorPid : Option PlayerId) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId) (cardSource : Option CardInstance) (stepIdx : Nat)
    (choiceStream : ChoiceStream) (op : EffectOp) (powerApplier : Option CreatureId := none)
    (cardPlay : Option CardPlay := none) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let reg := env.behaviorReg cs
  match op with
  | .escapeActor => (escapeCreature cs reg actorCid, [], [], choiceStream)
  | .dealDamage tgt amt hits props isAttackCommand =>
      execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream tgt amt hits props isAttackCommand
  | .attack tgt amt count =>
      execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream tgt amt
        (count.eval cs reg actorPid cardSource) DamageProps.card true
  | .attackIfPileAtLeast tgt amt pile minimum =>
      let pcs := (actorPid.bind cs.findPlayer).bind (·.combatState)
      if pcs.any (fun p => (p.piles.getPile pile).length ≥ minimum) then
        execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream tgt amt 1 DamageProps.card true
      else (cs, [], [], choiceStream)
  | .attackWithFollowUp tgt amt followUp => Id.run do
      let attack := resolveDamageOp env cs actorCid chosenTarget cardSource stepIdx tgt amt 1 DamageProps.card true
      let state := attack.combat
      if attack.history.isEmpty then return (state, [], [], choiceStream)
      let reg := env.behaviorReg state
      let killed := fun () => attack.results.any (·.wasTargetKilled)
      let unchanged := (state, [], [], choiceStream)
      let (next, extraHistory, extraAttributions, stream) := match followUp with
        | .blockIncludingOverkill =>
            if isCombatEnding state reg then unchanged else
              let block := attack.results.foldl (fun total r => total + r.totalDamage + r.overkillDamage) 0
              execGainBlockOp env state actorCid none cardSource choiceStream .self (Dec.ofNat block) BlockProps.card cardPlay
        | .powerFromTotalDamage power =>
            let total := attack.results.foldl (fun sum r => sum + r.totalDamage) 0
            execApplyPowerOp env state actorCid chosenTarget choiceStream tgt power (Dec.ofNat total)
        | .energyOnKill amount =>
            if killed () then
              (actorPid.elim state (fun pid => gainPlayerEnergy state reg pid (Dec.ofNat amount)), [], [], choiceStream)
            else unchanged
        | .starsOnKill amount =>
            if killed () then
              (actorPid.elim state (fun pid => (gainPlayerStars state reg pid amount).1), [], [], choiceStream)
            else unchanged
        | .attackAllOnKill amount =>
            if killed () then
              execDealDamageOp env state actorCid none cardSource stepIdx choiceStream .allEnemies amount 1 DamageProps.card true
            else unchanged
        | .forgeFromPriorPoweredHits base perHit =>
            match actorPid, chosenTarget with
            | some pid, some target =>
                let allHits := countPoweredHits state target (· == actorCid)
                let prior := (Int.ofNat allHits) - Int.ofNat attack.results.length
                let (next, hist) := execForge env state pid (base.add (perHit.mul (Dec.ofInt prior)))
                (next, hist, [], choiceStream)
            | _, _ => unchanged
      return (next, attack.history ++ extraHistory, attack.attributions ++ extraAttributions, stream)
  | .attackFromOsty tgt value count followUp =>
      match actorPid with
      | some pid => execOstyAttackOp env cs pid actorCid chosenTarget cardSource stepIdx choiceStream tgt value count followUp cardPlay
      | none => (cs, [], [], choiceStream)
  | .attackAfterExhausting tgt amt selection =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let ids := ((cs.findPlayer pid).bind (·.combatState)).elim [] fun pcs =>
            match selection with
            | .hand => pcs.piles.hand.map (·.instanceId)
            | .unexhaustedOfType kind => pcs.piles.unexhaustedCardIds (·.cardType == kind)
          let (exhausted, exhaustHist) := exhaustSelected cs reg pid ids
          let (next, attackHist, attrs, stream) :=
            execDealDamageOp env exhausted actorCid chosenTarget cardSource stepIdx choiceStream tgt amt
              ids.length DamageProps.card true
          (next, exhaustHist ++ attackHist, attrs, stream)
  | .attackWithReceiptSplash amount | .attackWithKillWaves amount => Id.run do
      if !AttackCommand.canExecute cs reg (some actorCid) then return (cs, [], [], choiceStream)
      let (started, claims) := AttackCommand.begin cs actorCid DamageProps.card cardSource
      let result : ExecutedDamage := match op with
        | .attackWithReceiptSplash _ =>
            chosenTarget.elim ({ combat := started } : ExecutedDamage) fun id =>
              resolveReceiptSplash env started actorCid id cardSource stepIdx amount DamageProps.card
        | _ => resolveKillWaves env started actorCid cardSource stepIdx amount
      let done := AttackCommand.dispatchAfterAttack result.combat (env.behaviorReg result.combat)
        ⟨actorCid, DamageProps.card, cardSource, some .enemy, result.receiptGroups⟩ [] claims
      return (done.combat, result.history ++ done.history, result.attributions, choiceStream)
  | .applyPowersEnergyX tgt offset powers =>
      let x := (EffectCount.energyX offset).eval cs reg actorPid cardSource
      let (next, hist) := powers.foldl (fun (s, hs) (power, multiplier) =>
        let (s', added, _, _) := execApplyPowerOp env s actorCid chosenTarget choiceStream tgt power
          (Dec.ofInt (multiplier * (x : Int)))
        (s', hs ++ added)) (cs, [])
      (next, hist, [], choiceStream)
  | .gainBlock tgt amt props =>
      execGainBlockOp env cs actorCid chosenTarget cardSource choiceStream tgt amt props cardPlay
  | .gainBlockThenReapplyPower amount power =>
      let captured := (cs.findCreature actorCid).elim 0 (·.getPowerAmount power.modelId)
      let (next, hist, attrs, stream) :=
        execGainBlockOp env cs actorCid chosenTarget cardSource choiceStream .self amount BlockProps.card cardPlay
      if captured ≤ 0 then (next, hist, attrs, stream) else
        let (next, applied, _, _) :=
          execApplyPowerOp env next actorCid chosenTarget stream .self power (Dec.ofInt captured)
        (next, hist ++ applied, attrs, stream)
  | .sacrificeOstyForBlock multiplier => Id.run do
      let some osty := actorPid.bind (findOsty cs) | return (cs, [], [], choiceStream)
      if osty.isDead then return (cs, [], [], choiceStream)
      let block := Dec.ofNat (osty.maxHp * multiplier)
      let next := (kill cs reg osty.id).1
      if !next.isInProgress || isCombatEnding next (env.behaviorReg next) then
        return (next, [], [], choiceStream)
      return execGainBlockOp env next actorCid none cardSource choiceStream .self block BlockProps.card cardPlay
  | .loseAllBlock tgt =>
      let (ids, initial) := resolveEffectTargets cs actorCid chosenTarget tgt
      let next := ids.foldl (fun s id =>
        (s.findCreature id).elim s fun target =>
          loseBlock s (env.behaviorReg s) id (Dec.ofNat target.block) (some actorCid)) initial
      (next, [], [], choiceStream)
  | .blockNextTurn source =>
      if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then (cs, [], [], choiceStream)
      else match cs.findCreature actorCid with
        | none => (cs, [], [], choiceStream)
        | some actor =>
          let gain := fun state amount =>
            gainBlock state (env.behaviorReg state) actorCid amount BlockProps.card cardSource (cardPlay := cardPlay)
          let (next, gained, delayed) := match source with
            | .currentBlock => (cs, Dec.zero, Dec.ofNat actor.block)
            | .repeatGain amount =>
              let (state, actual) := gain cs amount
              (state, actual, actual)
            | .separateGain now later =>
              let (prepared, delayed) := modifyBlockForPlay cs reg actor later BlockProps.card cardSource (cardPlay := cardPlay)
              let (state, actual) := gain prepared now
              (state, actual, delayed)
          let tmpl : PowerInstance :=
            { instanceId := 0, modelId := ModelId.mkPower "BLOCK_NEXT_TURN_POWER", ownerId := actorCid }
          let (final, powerHist, _, _) := execApplyPowerOp env next actorCid none choiceStream .self tmpl delayed
          let blockHist := if gained > Dec.zero then
              [CombatHistoryEntryEx.blockGained cs.roundNumber cs.currentSide actorCid gained.truncate BlockProps.card
                (cardSource.map (·.instanceId))]
            else []
          (final, blockHist ++ powerHist, [], choiceStream)
  | .applyPower tgt template amt =>
      execApplyPowerOp env cs actorCid chosenTarget choiceStream tgt template amt powerApplier
  | .applyLinkedPowerToOpponents template amount includeNonPlayers =>
      let side := (cs.findCreature actorCid).elim .none (·.side)
      let (state, revHist) := (cs.getOpponentsOf side).foldl (fun (s, acc) c =>
        if !includeNonPlayers && !c.isPlayer then (s, acc)
        else
          let bound := { template with targetId := some c.id }
          let (next, received) := Sts2Model.Command.applyPower s (env.behaviorReg s) bound actorCid amount (some actorCid)
          (next, received.elim acc fun _ =>
            .powerReceived s.roundNumber s.currentSide template.modelId actorCid (some actorCid) amount.truncate :: acc))
        (cs, [])
      (state, revHist.reverse, [], choiceStream)
  | .modifyPowerTargetingActor mid delta => Id.run do
      let some owner := cs.enemies.find? (·.hasPower mid) | return (cs, [], [], choiceStream)
      let some power := owner.powers.find? (fun p => p.modelId == mid && p.targetId == some actorCid) |
        return (cs, [], [], choiceStream)
      let next := modifyPowerCommand cs reg owner.id power.instanceId delta (some owner.id)
      return (next, [], [], choiceStream)
  | .applyPowerAfterAnyTag tags tgt template amount =>
      if actorPid.any (fun owner => Mechanics.playedAnyTagThisTurn cs owner tags) then
        execApplyPowerOp env cs actorCid chosenTarget choiceStream tgt template amount powerApplier
      else (cs, [], [], choiceStream)
  | .applyPowerValue tgt template value =>
      execApplyPowerOp env cs actorCid chosenTarget choiceStream tgt template
        (value.eval cs actorCid actorPid chosenTarget) powerApplier
  | .removePower tgt pid =>
      let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
      let csFinal := tids.foldl (fun s tid => removePowerCommand s (env.behaviorReg s) tid (·.modelId == pid)) cs0
      (csFinal, [], [], choiceStream)
  | .draw count =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid => execDrawOp cs reg pid (count.eval cs reg actorPid cardSource) choiceStream
  | .autoPlayDrawTop .. | .exhaustHandThenAutoPlayDrawTop .. =>
      (cs, [], [], choiceStream) -- Executed by the resumable card program.
  | .drawIfHistoryBelow query limit count =>
      match actorPid with
      | some pid =>
          if query.eval cs actorPid cardSource < limit then execDrawOp cs reg pid count choiceStream
          else (cs, [], [], choiceStream)
      | none => (cs, [], [], choiceStream)
  | .drawThenBlockIfType kind amount => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let (s, drawn) := drawCards cs reg pid 1
      let some card := drawn.head? | return (s, [], [], choiceStream)
      let entry := drawEffectEntry s pid card
      if card.cardType != kind then return (s, [entry], [], choiceStream)
      let (next, hist, attrs, stream) :=
        execGainBlockOp env s actorCid chosenTarget cardSource choiceStream .self amount BlockProps.card cardPlay
      return (next, entry :: hist, attrs, stream)
  | .drawThroughType kind => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some pc := (cs.findPlayer pid).bind (·.combatState) | return (cs, [], [], choiceStream)
      let mut state := cs
      let mut entries := []
      -- Each modeled draw adds one hand instance; recheck ShouldDraw for each native Draw call.
      for _ in [:PlayerPiles.maxCardsInHand - pc.piles.hand.length] do
        let (next, drawn) := drawCards state (env.behaviorReg state) pid 1
        state := next
        let some card := drawn.head? | break
        entries := drawEffectEntry state pid card :: entries
        if card.cardType != kind then break
      return (state, entries.reverse, [], choiceStream)
  | .drawAndGainEnergyIfHandEmpty draws energy => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [], [], choiceStream)
      if pcs.piles.hand.any (fun c => !cardSource.any (·.instanceId == c.instanceId)) then
        return (cs, [], [], choiceStream)
      let mut state := cs
      let mut history := []
      for _ in [:draws] do
        let (next, drawn) := drawCards state (env.behaviorReg state) pid 1
        if let some card := drawn.head? then
          history := drawEffectEntry next pid card :: history
        state := next
      return (gainPlayerEnergy state (env.behaviorReg state) pid (Dec.ofNat energy), history.reverse, [], choiceStream)
  | .gainBlockPerOccurrence amount event extra => Id.run do
      let repetitions := if event.eval cs actorCid then extra + 1 else 1
      let mut state := cs
      let mut entries : List CombatHistoryEntryEx := []
      for _ in [:repetitions] do
        let (next, hist, _, _) :=
          execGainBlockOp env state actorCid chosenTarget cardSource choiceStream .self amount BlockProps.card cardPlay
        state := next
        entries := hist.reverseAux entries
      return (state, entries.reverse, [], choiceStream)
  | .gainEnergyIfOccurred amount event =>
      let next := if event.eval cs actorCid then
          actorPid.elim cs fun pid => gainPlayerEnergy cs reg pid (Dec.ofNat amount)
        else cs
      (next, [], [], choiceStream)
  | .forEachTeamPlayer includeCaster effect =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid => execTeamEffect env cs pid actorCid includeCaster effect cardSource choiceStream cardPlay
  | .discardFromHand _ | .exhaustFromHand _ | .exhaustUpToFromHand _ | .moveFromCombatPile .. |
      .returnChosenDiscardToHand .. | .takeCardFromAllyDraw | .exhaustFromCombatPile _ |
      .cloneFromHand .. | .addKeywordToHand _ | .giveSingleTurnSly | .addHandReplay .. |
      .chooseHandUpgrade | .transformChosen .. =>
      execAutomaticCardChoice env cs (actorPid.bind fun pid => op.cardChoice cs pid chosenTarget) choiceStream
  | .upgradeCombatCards pile =>
      let next := actorPid.elim cs fun pid => (execUpgradeCombatCards cs reg pid pile cardSource).toOption.getD cs
      (next, [], [], choiceStream)
  | .randomCard pile filter effect prefer =>
      let result : Except String (CombatState × List CombatHistoryEntryEx) :=
        actorPid.elim (.ok (cs, [])) fun pid => execRandomCard env cs pid pile filter effect prefer
      let (next, history) := result.toOption.getD (cs, [])
      (next, history, [], choiceStream)
  | .discardAllHand | .discardHandThenDraw =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let (next, hist, _) := execDiscardHand env cs pid (cardSource.map (·.instanceId))
            (op == .discardHandThenDraw) choiceStream
          (next, hist, [], choiceStream)
  | .exhaustSelf =>
      match actorPid, cardSource with
      | some pid, some c =>
          let (next, hist) := exhaustSelected cs reg pid [c.instanceId]
          (next, hist, [], choiceStream)
      | _, _ => (cs, [], [], choiceStream)
  | .exhaustNonAttacksForBlock amt => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [], [], choiceStream)
      let mut state := cs
      let mut history := #[]
      for card in pcs.piles.hand do
        if card.cardType != .attack then
          let (exhausted, moved) := exhaustCard state (env.behaviorReg state) pid card.instanceId
          if moved.isSome then
            history := history.push (.cardExhausted state.roundNumber state.currentSide pid card.instanceId)
          state := exhausted
          if !isCombatEnding state (env.behaviorReg state) then
            let (blocked, hist, _, _) := execGainBlockOp env state actorCid none cardSource choiceStream
              .self amt BlockProps.card cardPlay
            history := hist.foldl Array.push history
            state := blocked
      return (state, history.toList, [], choiceStream)
  | .exhaustTaggedForShot tag upgraded => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [], [], choiceStream)
      let ids := pcs.piles.unexhaustedCardIds (·.hasTag tag)
      let (exhausted, history) := exhaustSelected cs reg pid ids
      let (instanceId, allocated) := exhausted.allocInstanceId
      let some card := Generated.makeGeneratedCard "THE_SHOT" pid instanceId
        | return (exhausted, history, [], choiceStream)
      if !allocated.isInProgress then return (allocated, history, [], choiceStream)
      let card :=
        { card with
          upgradeLevel := if upgraded then 1 else 0
          internalData := card.internalData.setOptNat InternalKey.florescenceExhausted (some ids.length) }
      let next := finishGeneratedCard env.behaviorReg allocated card actorPid .hand .bottom
      let event := CombatHistoryEntryEx.cardGenerated allocated.roundNumber allocated.currentSide pid instanceId actorPid
      return (next, history ++ [event], [], choiceStream)
  | .gainEnergy amt =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let cs' := gainPlayerEnergy cs reg pid (Dec.ofNat amt)
          (cs', [], [], choiceStream)
  | .gainStars amt =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let (next, accepted) := gainPlayerStars cs reg pid amt
          let history := if accepted && amt > 0 then
            [CombatHistoryEntryEx.starsModified cs.roundNumber cs.currentSide pid (amt : Int)] else []
          (next, history, [], choiceStream)
  | .heal tgt amt =>
      let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
      let csFinal := tids.foldl (fun s tid => Sts2Model.Command.heal s tid amt) cs0
      (csFinal, [], [], choiceStream)
  | .healMaxHpPercent tgt percent =>
      let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
      let scale := Dec.ofScaled percent.mantissa (percent.scale + 2)
      let next := tids.foldl (fun s tid => s.updateCreature tid fun c =>
        c.healInternal (Dec.mul (Dec.ofNat c.maxHp) scale)) cs0
      (next, [], [], choiceStream)
  | .gainMaxHp tgt amt =>
      let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
      (tids.foldl (fun s tid => gainMaxHp s tid amt) cs0, [], [], choiceStream)
  | .loseMaxHp tgt amt =>
      if amt < Dec.zero then (cs, [], [], choiceStream)
      else
        let (tids, cs0) := resolveEffectTargets cs actorCid chosenTarget tgt
        let props := if cardSource.isSome then DamageProps.cardHpLoss else DamageProps.nonCardHpLoss
        let (next, hist, attrs) := tids.foldl (fun (s, history, attributions) tid =>
          match s.findCreature tid with
          | none => (s, history, attributions)
          | some c =>
              let upper := Dec.sub (Dec.ofNat c.maxHp) amt
              let (damaged, history, attributions) :=
                if upper < Dec.ofNat c.currentHp then
                  let loss := Dec.sub (Dec.ofNat c.currentHp) upper
                  let (state, _, hs, ats) := execSingleHitWithAttribution env s stepIdx
                    (cardSource.map fun _ => actorCid) tid loss props cardSource
                  (state, history ++ hs, attributions ++ ats)
                else (s, history, attributions)
              (setMaxHp damaged tid (Dec.max Dec.one upper), history, attributions)) (cs0, [], [])
        (next, hist, attrs, choiceStream)
  | .channelOrb kind count =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let rec run (n : Nat) (s : CombatState) (hist : List CombatHistoryEntryEx) :=
            match n with
            | 0 => (s, hist.reverse)
            | k + 1 =>
                let next := Sts2Model.Command.channelOrb s (env.behaviorReg s) pid kind
                if next.nextInstanceId > s.nextInstanceId then
                  run k next (.orbChanneled s.roundNumber s.currentSide pid kind :: hist)
                else (next, hist.reverse)
          let (next, hist) := run (count.eval cs reg actorPid cardSource) cs []
          (next, hist, [], choiceStream)
  | .evokeOrb count mode =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let rec evoke (k : Nat) (s : CombatState) : CombatState :=
            match k with
            | 0 => s
            | n + 1 =>
                let ready := if mode == .twiceEach then
                    Sts2Model.Command.evokeNextOrb s (env.behaviorReg s) pid false
                  else s
                evoke n (Sts2Model.Command.evokeNextOrb ready (env.behaviorReg ready) pid (mode != .last || n == 0))
          (evoke (count.eval cs reg actorPid cardSource) cs, [], [], choiceStream)
  | .activateOrbKindPassives kind repetitions atChosenTarget => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, [], [], choiceStream)
      let target := if atChosenTarget then chosenTarget else none
      if atChosenTarget && target.isNone then return (cs, [], [], choiceStream)
      let mut state := cs
      for orb in pcs.orbQueue.orbs do
        if orb.kind == kind then
          for _ in [:repetitions] do
            state := activateOrbPassive state (env.behaviorReg state) pid orb target
      return (state, [], [], choiceStream)
  | .returnCardsToHand selection => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg ||
          !(cs.findCreature actorCid).any Creature.isAlive then return (cs, [], [], choiceStream)
      let next := cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs =>
            let gather (pile : List CardInstance) (matchesCard : CardInstance → Bool) (tail : List CardInstanceId := []) :=
              pile.foldr (fun card rest => if matchesCard card then card.instanceId :: rest else rest) tail
            let piles := pcs.piles
            let ids := match selection with
              | .zeroEnergyFromDiscard =>
                  gather piles.discard fun card =>
                    (card.cardType == CardType.attack || card.cardType == CardType.skill ||
                        card.cardType == CardType.power) &&
                      !card.energyCost.costsX && effectiveEnergyCost cs reg card == 0
              | .modelFromOutsideHand model =>
                  let isModel := fun (card : CardInstance) => card.modelId == model
                  gather piles.draw isModel (gather piles.discard isModel
                    (gather piles.exhaust isModel (gather piles.play isModel)))
            let final := ids.foldl (fun current id => (moveExistingCardToHand current id).1) piles
            { pcs with piles := final } }
      return (next, [], [], choiceStream)
  | .forge amt =>
      match actorPid with
      | none => (cs, [], [], choiceStream)
      | some pid =>
          let (next, hist) := execForge env cs pid amt
          (next, hist, [], choiceStream)
  | .addCardToPile card pile pos =>
      if !cs.isInProgress || !pile.isCombatPile then (cs, [], [], choiceStream)
      else
        let next := finishGeneratedCard env.behaviorReg cs card actorPid pile pos
        let h := CombatHistoryEntryEx.cardGenerated cs.roundNumber cs.currentSide card.ownerId card.instanceId actorPid
        (next, [h], [], choiceStream)
  | .addGeneratedCard entry pile count pos upgraded =>
      if !cs.isInProgress || !pile.isCombatPile then (cs, [], [], choiceStream)
      else
        let pids := actorPid.elim (cs.players.map (·.playerId)) (fun pid => [pid])
        let (next, hist) := generateCardBatch env cs actorPid pids entry pile pos
          (count.eval cs reg actorPid cardSource) upgraded
        (next, hist, [], choiceStream)
  | .addGeneratedCardsToPlayers entry groups livingOnly => Id.run do
      if !cs.isInProgress then return (cs, [], [], choiceStream)
      let mut state := cs
      let mut history := #[]
      for c in cs.allCreatures do
        if let some pid := c.playerId then
          if !livingOnly || (state.findCreature c.id).any Creature.isAlive then
            for (pile, pos, amount) in groups do
              if !pile.isCombatPile then continue
              for _ in [:(amount.eval cs.ascensionLevel).toNat] do
                let reg := env.behaviorReg state
                if !state.isInProgress || state.isEnding || isCombatEnding state reg then break
                if let some card := Generated.makeGeneratedCard entry pid state.nextInstanceId then
                  history := history.push (.cardGenerated state.roundNumber state.currentSide pid card.instanceId actorPid)
                  state := finishGeneratedCard env.behaviorReg state.allocInstanceId.2 card actorPid pile pos
      return (state, history.toList, [], choiceStream)
  | .addGeneratedCardPlacements entry placements => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let first := cs.nextInstanceId
      let some template := Generated.makeGeneratedCard entry pid first | return (cs, [], [], choiceStream)
      let allocated := { cs with nextInstanceId := first + placements.length }
      let (next, _, revHist) := placements.foldl (fun (s, id, hs) (pile, pos) =>
        if !s.isInProgress || !pile.isCombatPile then (s, id + 1, hs)
        else
          let card := { template with instanceId := id }
          let h := CombatHistoryEntryEx.cardGenerated s.roundNumber s.currentSide pid id actorPid
          (finishGeneratedCard env.behaviorReg s card actorPid pile pos, id + 1, h :: hs))
        (allocated, first, [])
      return (next, revHist.reverse, [], choiceStream)
  | .createShivs count upgraded => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let amount := count.eval cs reg actorPid cardSource
      let (next, hist) := createShivBatch env cs pid amount
      if !upgraded || hist.isEmpty || next.isEnding || isCombatEnding next (env.behaviorReg next) then
        return (next, hist, [], choiceStream)
      let shiv := ModelId.mkCard "SHIV"
      let upgrade := fun (card : CardInstance) =>
        if cs.nextInstanceId ≤ card.instanceId && card.instanceId < cs.nextInstanceId + amount &&
            card.modelId == shiv && card.upgradeLevel == 0 then
          { card with upgradeLevel := 1, baseDamage := card.baseDamage.add (Dec.ofInt 2) }
        else card
      let finished := next.updatePlayer pid fun p =>
        let combatState := p.combatState.map fun pcs =>
          let piles := pcs.piles
          { pcs with piles :=
              { hand := piles.hand.map upgrade
                discard := piles.discard.map upgrade
                draw := piles.draw.map upgrade
                exhaust := piles.exhaust.map upgrade
                play := piles.play.map upgrade } }
        { p with combatState }
      return (finished, hist, [], choiceStream)
  | .cloneSourceToDiscard cost =>
      match cardSource with
      | some source =>
          if !cs.isInProgress then (cs, [], [], choiceStream)
          else
            let pcs := (cs.findPlayer source.ownerId).bind (·.combatState)
            let live := pcs.bind (fun p => p.piles.play.find? (·.instanceId == source.instanceId))
            let (next, hist) := cloneToPile env.behaviorReg cs (live.getD source) source.ownerId .discard cost
            (next, [hist], [], choiceStream)
      | none => (cs, [], [], choiceStream)
  | .attackWithCardTarget amount =>
      match cardSource with
      | none => (cs, [], [], choiceStream)
      | some source =>
          let target := match (reg source.modelId).cardTargetType cs source with
            | .allEnemies => EffectTarget.allEnemies
            | .randomEnemy => .randomEnemy
            | .self => .self
            | _ => .chosenTarget
          execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream target
            (amount.getD source.baseDamage) 1 DamageProps.card true
  | .gainBlockFromActorPower power =>
      let amount := (cs.findCreature actorCid).elim 0 (·.getPowerAmount power)
      if amount ≤ 0 || !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then (cs, [], [], choiceStream)
      else execGainBlockOp env cs actorCid chosenTarget cardSource choiceStream .self
        (Dec.ofInt amount) BlockProps.card cardPlay
  | .summonOsty amt count allLivingPlayers =>
      let times := count.eval cs reg actorPid cardSource
      let summon := fun pid (acc : CombatState × List CombatHistoryEntryEx) =>
        times.fold (fun _ _ (s, hs) =>
          let (next, res) := Sts2Model.Mechanics.summonOsty s (env.behaviorReg s) pid amt
          if Dec.eqVal res.amount Dec.zero then (next, hs)
          else
            let h := CombatHistoryEntryEx.summoned next.roundNumber next.currentSide pid res.amount.truncate
            (next, h :: hs)) acc
      let initial := (cs, [])
      let (next, hist) :=
        if allLivingPlayers then
          let fromCreature := fun acc (c : Creature) =>
            if c.isAlive then c.playerId.elim acc (summon · acc) else acc
          -- Eligibility is read from the initial creature lists, not the updated state in the fold.
          cs.enemies.foldl fromCreature (cs.allies.foldl fromCreature initial)
        else actorPid.elim initial (summon · initial)
      (next, hist.reverse, [], choiceStream)
  | .shootArrow tgt damage payload afterShot powerFromReceipt => Id.run do
      let some pid := actorPid | return (cs, [], [], choiceStream)
      let some shooter := cs.findPlayer pid | return (cs, [], [], choiceStream)
      let some (hitCount, damage) := (match payload with
        | .command hits => some (hits.eval cs reg actorPid cardSource, damage)
        | .commandFromFlorescence =>
            (cardSource.bind (fun c => c.internalData.getNat? InternalKey.florescenceExhausted)).map
              (fun count => (1, damage.mul (Dec.ofNat count)))
        | .receiptSplash _ => some (1, damage))
        | return (cs, [], [], choiceStream)
      if hitCount == 0 then return (cs, [], [], choiceStream)
      let (targets, ready) := resolveEffectTargets cs actorCid chosenTarget tgt
      let some target := targets.head? | return (ready, [], [], choiceStream)
      if !(ready.findCreature target).any Creature.isAlive then return (ready, [], [], choiceStream)
      let (reserved, slot) := reserveArrow ready pid
      let started := runSnapshotHooks (snapshotCombatListeners reserved) reserved fun state ref =>
        let registry := env.behaviorReg state
        let cmds := (registry ref.modelId).afterArrowShot (resolveListenerCtx state ref) state shooter slot cardSource
        executeHookEffects state registry cmds
      let some idx := slot | return (started, [], [], choiceStream)
      let event := CombatHistoryEntryEx.arrowShot ready.roundNumber ready.currentSide pid idx
      let (started, claims) := match payload with
        | .receiptSplash _ => AttackCommand.begin started actorCid DamageProps.card cardSource
        | _ => (started, [])
      -- AttackContext finishes after ImpaleTarget, even if the target has died
      -- before invoking its payload. Unlike AttackCommand, it creates no attack history.
      let complete := fun state groups => match payload with
        | .command _ | .commandFromFlorescence => (state, [])
        | .receiptSplash _ =>
            let done := AttackCommand.dispatchAfterAttack state (env.behaviorReg state)
              ⟨actorCid, DamageProps.card, cardSource, some .enemy, groups⟩ [] claims
            (done.combat, done.history)
      -- The native command reports success from the reservation, not from
      -- damage, survival, or the final state of the arrow.
      let finish := fun state history attributions groups =>
        let (completed, completedHist) := complete state groups
        let (state, revAdded) := afterShot.foldl (fun (s, acc) (power, amount) =>
          let (next, applied, _, _) := execApplyPowerOp env s actorCid (some target) choiceStream
            .livingChosenTarget power amount
          (next, applied.reverseAux acc)) (completed, [])
        (state, event :: (history ++ completedHist ++ revAdded.reverse), attributions, choiceStream)
      if !(started.findCreature target).any Creature.isAlive then
        return finish started [] [] []
      let dealt := match payload with
        | .command _ | .commandFromFlorescence =>
            resolveDamageOp env started actorCid chosenTarget cardSource stepIdx (.creature target)
              damage hitCount { DamageProps.card with fromArrow := true } true
        | .receiptSplash remove =>
            resolveReceiptSplash env started actorCid target cardSource stepIdx damage
              { DamageProps.card with fromArrow := true } remove
      let dealt : ExecutedDamage := match powerFromReceipt with
        | none => dealt
        | some power =>
            let total := dealt.results.foldl (fun sum (r : DamageResult) => sum + r.totalDamage + r.overkillDamage) 0
            let (next, added, _, _) := execApplyPowerOp env dealt.combat actorCid none choiceStream
              .self power (Dec.ofNat total)
            { dealt with combat := next, history := dealt.history ++ added }
      -- For the ordinary death/removal path the original PowerCmd cannot install a
      -- power on the detached target; the shot still runs the impaled/detach hooks.
      let (attached, power) :=
        if (dealt.combat.findCreature target).any Creature.isAlive then
          attachArrow dealt.combat (env.behaviorReg dealt.combat) target actorCid idx
        else (dealt.combat, none)
      let attachedReg := env.behaviorReg attached
      let reacted := if !attached.isInProgress || attached.isEnding || isCombatEnding attached attachedReg then attached else
        runSnapshotHooks (snapshotCombatListeners attached) attached fun state ref =>
          let registry := env.behaviorReg state
          executeHookEffects state registry ((registry ref.modelId).afterArrowImpaled (resolveListenerCtx state ref) shooter)
      let arrow := ((reacted.findPlayer pid).bind (·.combatState)).bind (·.arrows[idx]?)
      let next := if arrow.any (·.destroyAfterImpaled) then
          let cleared := power.elim reacted fun iid => forgetArrowAttachment reacted target iid idx
          settleArrowSlot cleared pid idx
        else if (reacted.findCreature target).any Creature.isDead then
          releaseArrow reacted (env.behaviorReg reacted) shooter (power.map fun _ => actorCid) idx cardSource
        else reacted
      return finish next dealt.history dealt.attributions dealt.receiptGroups
  | .gainArrowSlot =>
      (actorPid.elim cs (fun pid => Sts2Model.Mechanics.gainArrowSlot cs pid), [], [], choiceStream)
  | .dislodgeOwnArrows followUp =>
      match actorPid, retrieveArrowsForCard env cs actorCid chosenTarget cardSource with
      | some pid, some next =>
          match followUp with
          | .draw n => execDrawOp next (env.behaviorReg next) pid n choiceStream
          | .applyToTarget power amount =>
              execApplyPowerOp env next actorCid chosenTarget choiceStream .chosenTarget power amount
          | .chooseDiscardToTop =>
              execAutomaticCardChoice env next (discardToDrawTop.cardChoice next pid chosenTarget) choiceStream
      | _, _ => (cs, [], [], choiceStream)
  | .dealDamageAsc tgt av hits props isAttackCommand =>
      execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream tgt
        (Dec.ofInt (av.eval cs.ascensionLevel)) hits props isAttackCommand
  | .gainBlockAsc tgt av props =>
      execGainBlockOp env cs actorCid chosenTarget cardSource choiceStream tgt
        (Dec.ofInt (av.eval cs.ascensionLevel)) props cardPlay
  | .applyPowerAsc tgt template av =>
      execApplyPowerOp env cs actorCid chosenTarget choiceStream tgt template (Dec.ofInt (av.eval cs.ascensionLevel))
  | .escalateCardDamage mid delta =>
      let players := cs.players.map fun (p : Player) =>
        { p with combatState := p.combatState.map fun (pcs : PlayerCombatState) =>
          { pcs with piles := pcs.piles.mapCards (fun c =>
            if c.modelId == mid then c.addCombatBaseDamage delta else c) } }
      let next := ({ cs with players }).updateCreature actorCid fun (c : Creature) =>
        { c with monster := c.monster.map (fun (m : MonsterInfo) => { m with escalation := m.escalation + 1 }) }
      (next, [], [], choiceStream)
  | .addOrbSlots count =>
      let next := if !cs.isInProgress || isCombatEnding cs reg then cs
        else actorPid.elim cs (fun pid => Sts2Model.Command.addOrbSlots cs pid count)
      (next, [], [], choiceStream)
  | .removeOrbSlots count =>
      let next := if !cs.isInProgress || isCombatEnding cs reg then cs
        else actorPid.elim cs (fun pid => Sts2Model.Command.removeOrbSlots cs pid count)
      (next, [], [], choiceStream)
  | .addPlayedCardCombatCost amount =>
      (changePlayedCardCost cs actorPid cardSource (·.addThisCombat amount), [], [], choiceStream)
  | .setPlayedCardCombatCost cost =>
      (changePlayedCardCost cs actorPid cardSource (·.setThisCombat cost), [], [], choiceStream)
  | .freeHandThisTurn =>
      let next := actorPid.elim cs fun pid => cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := pcs.piles.hand.map fun c =>
            if c.energyCost.costsX then c else c.setToFreeThisTurn } }
      (next, [], [], choiceStream)
  | .addTaggedReplay tag count =>
      let next := actorPid.elim cs fun pid => cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs =>
            { pcs with piles := pcs.piles.mapCards fun c =>
                if c.hasTag tag then { c with baseReplayCount := c.baseReplayCount + count } else c } }
      (next, [], [], choiceStream)
  | .modifyHandEnergyCosts modifier kind skipEnergyX =>
      let next := actorPid.elim cs fun pid => cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := pcs.piles.hand.map fun c =>
            if (!skipEnergyX || !c.energyCost.costsX) && (kind.isNone || kind == some c.cardType) then
              { c with energyCost := c.energyCost.addModifier modifier }
            else c } }
      (next, [], [], choiceStream)
  | .randomizeHandEnergyCosts =>
      (actorPid.elim cs (randomizeHandEnergyCosts cs), [], [], choiceStream)
  | .dealDamageValue tgt value hits props isAttackCommand =>
      let amt := value.eval cs actorCid actorPid chosenTarget
      execDealDamageOp env cs actorCid chosenTarget cardSource stepIdx choiceStream tgt amt hits props isAttackCommand
  | .gainBlockValue tgt value props =>
      let amt := value.eval cs actorCid actorPid chosenTarget
      execGainBlockOp env cs actorCid chosenTarget cardSource choiceStream tgt amt props cardPlay
  | .gainCurrentEnergy =>
      let next := actorPid.elim cs fun pid =>
        let energy := (cs.findPlayer pid |>.bind (·.combatState)).elim 0 (·.energy)
        gainPlayerEnergy cs reg pid (Dec.ofNat energy)
      (next, [], [], choiceStream)
  | .applyPowerIfPresent tgt power amt =>
      let (tids, state) := resolveEffectTargets cs actorCid chosenTarget tgt
      tids.foldl (fun (s, hist, attrs, stream) tid =>
        if (s.findCreature tid).any (·.hasPower power.modelId) then
          let (next, added, _, _) := execApplyPowerOp env s actorCid chosenTarget stream (.creature tid) power amt
          (next, hist ++ added, attrs, stream)
        else (s, hist, attrs, stream)) (state, [], [], choiceStream)
  | .dealDamageIfPower tgt power amt present otherwise props isAttackCommand =>
      let (tids, state) := resolveEffectTargets cs actorCid chosenTarget tgt
      tids.foldl (fun (s, hist, attrs, stream) tid =>
        let hits := if (state.findCreature tid).any (·.hasPower power) then present else otherwise
        let (next, added, damage, _) := execDealDamageOp env s actorCid chosenTarget cardSource
          stepIdx stream (.creature tid) amt hits props isAttackCommand
        (next, hist ++ added, attrs ++ damage, stream)) (state, [], [], choiceStream)
  | .drawIfNoAttacks count =>
      match actorPid with
      | some pid =>
          if ((cs.findPlayer pid).bind (·.combatState)).any (fun pcs => !pcs.piles.hand.any (·.cardType == .attack)) then
            execDrawOp cs reg pid count choiceStream
          else (cs, [], [], choiceStream)
      | none => (cs, [], [], choiceStream)
  | .applyOpaque delta =>
      (applyOpaqueDelta cs delta, [], [], choiceStream)

/-- Execute a full `EffectProgram` deterministically. Callers running only the body
    of a card may supply its `CardPlay` without running the surrounding hooks. -/
def execEffectProgram (env : EffectEnv) (cs : CombatState) (actorPid : Option PlayerId)
    (actorCid : CreatureId) (chosenTarget : Option CreatureId) (cardSource : Option CardInstance)
    (stepIdx : Nat) (choiceStream : ChoiceStream) (prog : EffectProgram) (powerApplier : Option CreatureId := none)
    (cardPlay : Option CardPlay := none) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  prog.foldl (fun (s, hAcc, aAcc, strm) op =>
    let (s', hs, as_, strm') := execOp env s actorPid actorCid chosenTarget cardSource stepIdx strm op powerApplier cardPlay
    (s', hAcc ++ hs, aAcc ++ as_, strm')) (cs, [], [], choiceStream)

/-- Native fresh-room setup only; do not replay on already-running combat snapshots.
    `CombatManager.AfterCreatureAdded` runs before `IsInProgress` and `BeforeCombatStart`. -/
def runMonsterRoomEntry (env : EffectEnv) (cs : CombatState) : CombatState :=
  let prepared := cs.enemies.foldl (fun state enemy =>
    let mid := (enemy.monster.map (·.modelId)).getD enemy.modelId
    match env.monsterBlueprint mid with
    | some bp => (execEffectProgram env state none enemy.id none none 0 [] bp.afterAddedToRoom).1
    | none => state) { cs with isInProgress := false }
  { prepared with isInProgress := cs.isInProgress }

inductive CardTask where
  | startSegment (info : CardPlay) (source : CardInstance) (initialOps : Option EffectProgram := none)
  | play (info : CardPlay) (source : CardInstance) (actor : CreatureId) (ops : EffectProgram)
  | autoPlay (cards : List CardInstance) (type : AutoPlayType) (forceExhaust : Bool)
  | afterPlay (info : CardPlay) (source : CardInstance) (listeners : List ListenerRef)
  deriving Repr, DecidableEq

/-- Suspended `CardSelectCmd` request; payment and preceding operations already ran. -/
structure PendingCardChoice where
  actionOwner : PlayerId
  chooser : PlayerId
  choiceId : Nat
  action : CardChoiceAction
  candidates : List CardInstanceId
  minimum : Nat
  maximum : Nat
  fuel : Nat
  remaining : List CardTask
  deriving Repr, DecidableEq

def PendingCardChoice.automatic (p : PendingCardChoice) : Bool :=
  automaticCardChoice p.candidates p.minimum p.maximum

def PendingCardChoice.accepts (p : PendingCardChoice) (cs : CombatState)
    (pid : PlayerId) (id : Nat) (choice : ChoiceResult) : Bool :=
  !p.automatic && pid == p.chooser && id == p.choiceId &&
  match choice with
  | .cards ids =>
      let current := p.action.candidates cs pid
      let count := ids.length
      p.minimum ≤ count && count ≤ p.maximum && ids.eraseDups.length == count &&
        ids.all (fun cid => p.candidates.contains cid && current.contains cid)
  | _ => false

structure HeadlessCardResult where
  combat : CombatState
  accepted : Bool := false
  history : List CombatHistoryEntryEx := []
  attributions : List DamageAttribution := []
  stream : ChoiceStream := []
  outcome : CombatOutcome := .ongoing
  sync : PlayerChoiceSynchronizer := {}
  pending : Option PendingCardChoice := none
  error : Option String := none

private def finishDeadOwnerEffect (cs : CombatState) (pid : PlayerId) : Option CombatState := do
  let owner ← cs.findPlayer pid
  if !(cs.findCreature owner.creatureId).any Creature.isDead then none
  else if !cs.isInProgress || !cs.players.any (fun p => (cs.findCreature p.creatureId).any Creature.isAlive) then
    some cs
  else
    -- CombatManager.HandlePlayerDeath / EndCardOrPotionEffect:
    -- remove combat cards and resources only when a living teammate can continue.
    some (cs.updatePlayer pid fun p =>
      { p with isActiveForHooks := false, combatState := p.combatState.map fun pcs =>
          { pcs with energy := 0, stars := 0, piles := {} } })

private def resolveCardProgram (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (card : CardInstance) : Except String EffectProgram := do
  let some ops := env.cardEffect card | throw s!"unmodeled card: {card.modelId.entry}"
  if (card.internalData.getNat? InternalKey.florescenceExhausted).isNone && ops.any (fun
      | .shootArrow _ _ .commandFromFlorescence _ _ => true
      | _ => false) then
    throw s!"missing Florescence count for card: {card.modelId.entry}"
  if !cs.historyComplete &&
      (Mechanics.melodyCostNeedsHistory card || Mechanics.lostLuteNeedsHistory cs card ||
        Mechanics.melodyListenerNeedsHistory cs card ||
        ops.any (EffectOp.requiresHistory cs pid)) then
    throw s!"missing combat history for card: {card.modelId.entry}"
  return ops

/-- Enter Play after the caller has resolved payment or chosen auto-play captures. -/
private def enterCardPlay (env : EffectEnv) (cs : CombatState) (player : Player)
    (card : CardInstance) (play : CardPlay) (capture : CardInstance → CardInstance) :
    CombatState × CardPlay × CardInstance :=
  let inPlay := cs.updatePlayer player.playerId fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        { pcs with
          piles := (moveCard pcs.piles card.instanceId .play .bottom capture).1
          playedTagsThisTurn := pcs.playedTagsThisTurn ++ card.tags } }
  let play :=
    if play.isAutoPlay then
      let cost := if card.energyCost.costsX then
        ((inPlay.findPlayer card.ownerId).bind (·.combatState)).elim 0 (·.energy)
      else (effectiveEnergyCost inPlay (env.behaviorReg inPlay) card).toNat
      { play with energyValue := some cost }
    else play
  let (resolved, play) := resolveCardPlayResultLocation inPlay (env.behaviorReg inPlay) player card play
  let source := resolved.cardAtPlayFinish play card
  let (prepared, play) := resolveCardPlayCount resolved (env.behaviorReg resolved) source play
  (prepared, play, source)

private def beginAfterPlay (env : EffectEnv) (stepIdx : Nat) (r : HeadlessCardResult)
    (play : CardPlay) (source : CardInstance) : HeadlessCardResult × CardTask :=
  if (finishDeadOwnerEffect r.combat play.playerId).isSome then (r, .afterPlay play source [])
  else
    let played := r.combat.cardAtPlayFinish play source
    let reg := env.behaviorReg r.combat
    let (enchanted, receipt) := runCardEnchantmentOnPlay r.combat reg played play
    let (enchEvents, enchAttrs) := match receipt with
      | none => ([], [])
      | some (.draw owner cards) => (cards.map (drawEffectEntry enchanted owner), [])
      | some (.block owner amount) =>
          ([CombatHistoryEntryEx.blockGained enchanted.roundNumber enchanted.currentSide owner amount
            BlockProps.card (some played.instanceId)], [])
      | some (.selfDamage owner amount props results) =>
          (r.combat.findCreature owner).elim ([], []) fun target =>
            let (hist, attr) := describeDamageHit r.combat enchanted reg stepIdx (some owner) target
              amount props (some played) .all results
            -- CreatureCmd still deals the hit after the last enemy dies, but does not record its damage history.
            let hist := if r.combat.isInProgress && !r.combat.isEnding && !isCombatEnding r.combat reg then hist else []
            (hist, [attr])
    let resolved := { r with combat := enchanted, history := r.history ++ enchEvents
                             attributions := r.attributions ++ enchAttrs }
    if (finishDeadOwnerEffect enchanted play.playerId).isSome then (resolved, .afterPlay play played [])
    else
      let cs := enchanted.recordCardPlayFinished play played
      let done := CombatHistoryEntryEx.cardPlayFinished cs.roundNumber cs.currentSide play (played.hasKeyword .ethereal)
      let listeners := if cs.isInProgress then snapshotCombatListeners cs else []
      ({ resolved with combat := cs, history := resolved.history ++ [done] }, .afterPlay play played listeners)

private def dispatchLateAfterPlay (env : EffectEnv) (state : CombatState) (play : CardPlay)
    (source : CardInstance) : CombatState :=
  if !state.isInProgress || (finishDeadOwnerEffect state play.playerId).isSome then state
  else runSnapshotHooks (snapshotCombatListeners state) state fun cs ref =>
    runAfterCardPlayedLateListener cs (env.behaviorReg cs) ref source play

private def finishCardSeries (env : EffectEnv) (play : CardPlay)
    (r : HeadlessCardResult) (outermost : Bool) : HeadlessCardResult :=
  let after := r.combat
  let (moved, post) := match finishDeadOwnerEffect after play.playerId with
    | some cleaned => (if outermost then cleaned else after, [])
    | none =>
        let (moved, exhausted) := movePlayedCard after (env.behaviorReg after) play
        (moved, if exhausted.isSome then
          [.cardExhausted moved.roundNumber moved.currentSide play.playerId play.cardId] else [])
  let (checked, outcome) := if outermost then checkWinCondition (checkAllPlayersDead moved) (env.behaviorReg moved)
    else (moved, r.outcome)
  { r with combat := checked, outcome := outcome, history := r.history ++ post }

private def prependAutoPlay (cards : List CardInstance) (type : AutoPlayType) (forceExhaust : Bool)
    (rest : List CardTask) : List CardTask :=
  if cards.isEmpty then rest else .autoPlay cards type forceExhaust :: rest

private def reserveAutoPlays (env : EffectEnv) (cs : CombatState) (pid : PlayerId) (count : Nat)
    (upgrade : Bool := false) : Except String (CombatState × List CardInstance) :=
  if count == 0 || !cs.isInProgress || cs.isEnding || isCombatEnding cs (env.behaviorReg cs) then .ok (cs, [])
  else reserveDrawTopForAutoPlay cs (env.behaviorReg cs) pid count (if upgrade then some upgradeCard else none)

private def runOrdinaryAfterPlay (env : EffectEnv) (play : CardPlay) (source : CardInstance)
    (cs : CombatState) (listeners : List ListenerRef) :
    Except String (CombatState × Option (List CardInstance × List ListenerRef)) :=
  match listeners with
  | [] => .ok (cs, none)
  | ref :: tail => do
      if !containsListener cs ref then return ← runOrdinaryAfterPlay env play source cs tail
      let reg := env.behaviorReg cs
      let next ← runAfterCardPlayedListener cs reg ref source play
      let hook := (env.behaviorReg next ref.modelId).afterCardPlayedAutoPlayTop
      let count ← hook (resolveListenerCtx next ref) next (next.cardAtPlayFinish play source) play
      let (reserved, cards) ← reserveAutoPlays env next play.playerId count
      if cards.isEmpty then runOrdinaryAfterPlay env play source reserved tail
      else return (reserved, some (cards, tail))

private def applyChoiceTask (env : EffectEnv) (pid : PlayerId) (action : CardChoiceAction)
    (ids : List CardInstanceId) (rest : List CardTask) (r : HeadlessCardResult) :
    List CardTask × HeadlessCardResult :=
  match action with
  | .discardHand =>
      let (next, hist, sly) := execDiscard r.combat env.behaviorReg
        (selectedHandCards r.combat pid ids)
      (prependAutoPlay sly .slyDiscard false rest, { r with combat := next, history := r.history ++ hist })
  | _ =>
      match applyCardChoice r.combat env.behaviorReg pid action ids with
      | .ok (next, hist) => (rest, { r with combat := next, history := r.history ++ hist })
      | .error e => ([], { r with error := some e })

private def skipAutoPlay (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (r : HeadlessCardResult) : HeadlessCardResult :=
  let pid := card.ownerId
  let cs := cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        { pcs with piles := (moveCard pcs.piles card.instanceId .play .bottom (fun _ => card)).1 } }
  if !card.isDupe && (card.exhaustOnNextPlay || card.hasKeyword .exhaust) then
    let (next, exhausted) := exhaustCard cs reg pid card.instanceId
    let history := if exhausted.isSome then
      r.history ++ [.cardExhausted cs.roundNumber cs.currentSide pid card.instanceId] else r.history
    { r with combat := next, history }
  else
    let pile := if card.isDupe then .none else .discard
    { r with combat := cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs =>
            { pcs with piles := (moveCard pcs.piles card.instanceId pile).1 } } }

private def prepareAutoPlay (env : EffectEnv) (r : HeadlessCardResult) (candidate : CardInstance)
    (type : AutoPlayType) (forceExhaust : Bool) : Option CardTask × HeadlessCardResult := Id.run do
  let cs := r.combat
  let reg := env.behaviorReg cs
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then return (none, r)
  let pid := candidate.ownerId
  let some player := cs.findPlayer pid | return (none, r)
  let some owner := cs.findCreature player.creatureId | return (none, r)
  if owner.isDead then return (none, r)
  let some pcs := player.combatState | return (none, r)
  let some current := pcs.piles.findCard candidate.instanceId | return (none, r)
  let card := if type == .default then { current with exhaustOnNextPlay := forceExhaust } else current
  if card.hasKeyword .unplayable || !(shouldPlay cs reg card type).1 then
    return (none, skipAutoPlay cs reg card r)
  let targets : Option (List Creature) := match (reg card.modelId).cardTargetType cs card with
    | .anyEnemy => some cs.hittableEnemies
    | .anyAlly => some (cs.allies.filter fun c => c.isAlive && c.isPlayer && c.id != owner.id)
    | _ => none
  let (picked, cs) := match targets with
    | none | some [] => (none, cs)
    | some eligible =>
        let (i, rng) := cs.rng.nextInt eligible.length
        ((eligible[i]?).map Creature.id, { cs with rng })
  if targets.isSome && picked.isNone then return (none, skipAutoPlay cs reg card r)
  if cardSeriesNeedsHistory cs card then
    return (none, { r with error := some s!"missing combat history for card: {card.modelId.entry}" })
  match resolveCardProgram env cs pid card with
  | .error e => return (none, { r with error := some e })
  | .ok ops =>
      let play : CardPlay := { cardId := card.instanceId, playerId := pid, targetId := picked, isAutoPlay := true }
      let capture := fun (c : CardInstance) => c.capturePayments pcs.energy (effectiveStarCost pcs card).toNat
      let (prepared, play, source) := enterCardPlay env cs player card play capture
      return (some (.startSegment play source (some ops)), { r with combat := prepared })

-- Fuel bounds mod programs whose nested auto-plays can otherwise form a cycle.
private def cardWorkLimit : Nat := 2048

private def runCardProgram (env : EffectEnv) (actionOwner : PlayerId) (stepIdx : Nat)
    (deferAutomatic : Bool) : Nat → List CardTask → HeadlessCardResult → HeadlessCardResult
  | _, [], r => r
  | 0, _ :: _, r => { r with error := some "card effect exceeded the execution limit" }
  | n + 1, .autoPlay [] _ _ :: rest, r => runCardProgram env actionOwner stepIdx deferAutomatic n rest r
  | n + 1, .autoPlay (card :: cards) type forceExhaust :: rest, r =>
      let (task, next) := prepareAutoPlay env r card type forceExhaust
      if next.error.isSome then next
      else
        let rest := prependAutoPlay cards type forceExhaust rest
        runCardProgram env actionOwner stepIdx deferAutomatic n (task.elim rest (· :: rest)) next
  | n + 1, .startSegment play source initialOps :: rest, r =>
      let cs := r.combat
      let reg := env.behaviorReg cs
      match cs.findPlayer play.playerId with
      | some player =>
          if play.playIndex >= play.playCount || !mayStartCardSegment cs reg player.creatureId then
            runCardProgram env actionOwner stepIdx deferAutomatic n rest (finishCardSeries env play r rest.isEmpty)
          else
            let card := cs.cardAtPlayFinish play source
            let program : Except String EffectProgram := match initialOps with
              | some ops => .ok ops
              | none => resolveCardProgram env cs play.playerId card
            match program with
            | .error message => { r with error := some message }
            | .ok ops =>
                let (started, startedPlay) := startCardSegment cs reg card play
                let work := CardTask.play startedPlay card player.creatureId ops :: rest
                let history := r.history ++ [CombatHistoryEntryEx.cardPlayStarted started.roundNumber started.currentSide startedPlay]
                runCardProgram env actionOwner stepIdx deferAutomatic n work { r with combat := started, history }
      | none => runCardProgram env actionOwner stepIdx deferAutomatic n rest r
  | n + 1, .play play source _ [] :: rest, r =>
      let (next, work) := beginAfterPlay env stepIdx r play source
      runCardProgram env actionOwner stepIdx deferAutomatic n (work :: rest) next
  | n + 1, .afterPlay play source listeners :: rest, r =>
      match runOrdinaryAfterPlay env play source r.combat listeners with
      | .error message => { r with error := some message }
      | .ok (combat, none) =>
          let after := dispatchLateAfterPlay env combat play source
          let next := { r with combat := after }
          if play.playIndex + 1 < play.playCount then
            let step := CardTask.startSegment { play with playIndex := play.playIndex + 1 } source
            runCardProgram env actionOwner stepIdx deferAutomatic n (step :: rest) next
          else
            runCardProgram env actionOwner stepIdx deferAutomatic n rest (finishCardSeries env play next rest.isEmpty)
      | .ok (combat, some (cards, tail)) =>
          let work := .autoPlay cards .default false :: .afterPlay play source tail :: rest
          runCardProgram env actionOwner stepIdx deferAutomatic n work { r with combat }
  | n + 1, .play play source actor (.dislodgeOwnArrows .chooseDiscardToTop :: tail) :: rest, r =>
      match retrieveArrowsForCard env r.combat actor play.targetId (some source) with
      | none =>
          runCardProgram env actionOwner stepIdx deferAutomatic n (.play play source actor tail :: rest) r
      | some next =>
          runCardProgram env actionOwner stepIdx deferAutomatic n
            (.play play source actor (discardToDrawTop :: tail) :: rest) { r with combat := next }
  | n + 1, .play play source actor (op :: tail) :: rest, r =>
      let nextWork : List CardTask := .play play source actor tail :: rest
      match op with
      | .randomCard pile filter effect prefer =>
          match execRandomCard env r.combat source.ownerId pile filter effect prefer with
          | .error e => { r with error := some e }
          | .ok (next, hist) =>
              runCardProgram env actionOwner stepIdx deferAutomatic n nextWork
                { r with combat := next, history := r.history ++ hist }
      | .upgradeCombatCards pile =>
          match execUpgradeCombatCards r.combat (env.behaviorReg r.combat) play.playerId pile (some source) with
          | .error e => { r with error := some e }
          | .ok combat => runCardProgram env actionOwner stepIdx deferAutomatic n nextWork { r with combat }
      | .discardAllHand | .discardHandThenDraw =>
          let (next, hist, sly) := execDiscardHand env r.combat play.playerId (some source.instanceId)
            (op == .discardHandThenDraw) r.stream
          runCardProgram env actionOwner stepIdx deferAutomatic n (prependAutoPlay sly .slyDiscard false nextWork)
            { r with combat := next, history := r.history ++ hist }
      | .autoPlayDrawTop count forceExhaust =>
          let cs := r.combat
          let amount := count.eval cs (env.behaviorReg cs) (some play.playerId) (some source)
          match reserveAutoPlays env cs play.playerId amount with
          | .error e => { r with error := some e }
          | .ok (combat, cards) =>
              runCardProgram env actionOwner stepIdx deferAutomatic n
                (prependAutoPlay cards .default forceExhaust nextWork) { r with combat }
      | .exhaustHandThenAutoPlayDrawTop upgrade =>
          let cs := r.combat
          let ids := ((cs.findPlayer play.playerId).bind (·.combatState)).elim []
            (fun pcs => pcs.piles.hand.map (·.instanceId))
          let (exhausted, hist) := exhaustSelected cs (env.behaviorReg cs) play.playerId ids
          match reserveAutoPlays env exhausted play.playerId ids.length upgrade with
          | .error e => { r with error := some e }
          | .ok (combat, cards) =>
              runCardProgram env actionOwner stepIdx deferAutomatic n
                (prependAutoPlay cards .default false nextWork) { r with combat, history := r.history ++ hist }
      | _ =>
        match op.cardChoice r.combat play.playerId play.targetId with
        | none =>
            let (next, hist, attrs, stream) := execOp env r.combat (some play.playerId) actor
              play.targetId (some source) stepIdx r.stream op (cardPlay := some play)
            runCardProgram env actionOwner stepIdx deferAutomatic n nextWork
              { r with combat := next, history := r.history ++ hist, attributions := r.attributions ++ attrs, stream := stream }
        | some ⟨pid, action, minimum, maximum⟩ =>
            let cs := r.combat
            let reg := env.behaviorReg cs
            if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg ||
                !((cs.findPlayer pid).bind (fun p => cs.findCreature p.creatureId)).any Creature.isAlive then
              runCardProgram env actionOwner stepIdx deferAutomatic n nextWork r
            else
              let cs := (tryUndoReadyToEndTurn cs pid).1
              let (sync, id) := r.sync.reserveChoiceId pid
              let ids := action.candidates cs pid
              let r := { r with combat := cs, sync }
              if !deferAutomatic && automaticCardChoice ids minimum maximum then
                let (queue, next) := applyChoiceTask env pid action ids nextWork r
                runCardProgram env actionOwner stepIdx deferAutomatic n queue next
              else
                let pending : PendingCardChoice := ⟨actionOwner, pid, id, action, ids, minimum, maximum, n, nextWork⟩
                { r with pending := some pending }

/-- Validate only the result for the reserved player/ID. Automatic selection never consumes a result. -/
def PendingCardChoice.selection (p : PendingCardChoice) (cs : CombatState) (stream : ChoiceStream) :
    Except String (List CardInstanceId × ChoiceStream) := do
  let pid := p.chooser
  if p.automatic then
    let current := p.action.candidates cs pid
    unless p.candidates.all (current.contains ·) do throw "automatic choice candidate left its source pile"
    pure (p.candidates, stream)
  else
    let (result, rest) := PlayerChoiceSynchronizer.consumeFromStream pid p.choiceId stream
    let some (.cards ids) := result | throw s!"missing or invalid card choice for player {pid}, choice {p.choiceId}"
    if !p.accepts cs pid p.choiceId (.cards ids) ||
        rest.any (fun (p', i, _) => p' == pid && i == p.choiceId) then
      throw s!"invalid card choice for player {pid}, choice {p.choiceId}"
    pure (ids, rest)

/-- Resume only the suspended tail, in the original action's resume slot. -/
def resumeCardPlay (env : EffectEnv) (cs : CombatState) (p : PendingCardChoice)
    (stepIdx : Nat) (stream : ChoiceStream) (sync : PlayerChoiceSynchronizer)
    (deferAutomatic : Bool := false) : Except String HeadlessCardResult := do
  let (ids, rest) ← p.selection cs stream
  let (work, next) := applyChoiceTask env p.chooser p.action ids p.remaining
    { combat := cs, accepted := true, stream := rest, sync }
  pure (runCardProgram env p.actionOwner stepIdx deferAutomatic p.fuel work next)

/-- Begin paying and resolving a play. A pending choice leaves the same card in Play.
    Native queue callers defer even automatic choices to the recorded resume slot. -/
def execPlayCardHeadless (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (cid : CardInstanceId) (targetId : Option CreatureId) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) (sync : PlayerChoiceSynchronizer := {})
    (deferAutomatic : Bool := false) : HeadlessCardResult :=
  let rejected : HeadlessCardResult := { combat := cs, stream := choiceStream, sync := sync }
  let reg := env.behaviorReg cs
  match cs.findPlayer pid with
  | none => rejected
  | some player =>
      match player.combatState with
      | none => rejected
      | some pcs =>
          match pcs.piles.hand.find? (·.instanceId == cid) with
          | none => rejected
          | some card =>
              if cardSeriesNeedsHistory cs card || (!cs.historyComplete && Mechanics.melodyCostNeedsHistory card) then
                { rejected with error := some s!"missing combat history for card: {card.modelId.entry}" }
              else
                let (ok, _) := Sts2Model.Command.canPlay cs reg pid card .none []
                if !ok || ((reg card.modelId).cardTargetType cs card == .anyAlly &&
                    (livingAllyPlayer cs pid targetId).isNone) then rejected
                else match resolveCardProgram env cs pid card with
                | .error e => { rejected with error := some e }
                | .ok ops =>
                  let (csSpent, eSpent, sSpent) := spendResources cs reg pid card
                  let play : CardPlay :=
                    { cardId := cid, playerId := pid, targetId, energySpent := eSpent, starsSpent := sSpent }
                  let (prepared, play, source) := enterCardPlay env csSpent player card play (·.capturePayments eSpent sSpent)
                  let preHist : List CombatHistoryEntryEx :=
                    (if eSpent > 0 then [.energySpent cs.roundNumber cs.currentSide pid eSpent] else []) ++
                    (if sSpent > 0 then [.starsModified cs.roundNumber cs.currentSide pid (-(sSpent : Int))] else [])
                  runCardProgram env pid stepIdx deferAutomatic cardWorkLimit [.startSegment play source (some ops)]
                    { combat := prepared, accepted := true, history := preHist, stream := choiceStream, sync := sync }

/-- Execute using a potion at `slotIdx` headlessly. -/
def execUsePotionHeadless (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (slotIdx : Nat) (targetId : Option CreatureId) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) :
    CombatState × Bool × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream × CombatOutcome :=
  match cs.findPlayer pid with
  | none => (cs, false, [], [], choiceStream, .ongoing)
  | some player =>
      if !cs.isInProgress then (cs, false, [], [], choiceStream, .ongoing)
      else
        let resolved := do
          let pot ← player.potions[slotIdx]?.join
          let prog ← env.potionEffect pot.modelId
          let target ← resolvePotionTarget cs player.creatureId prog.targetType targetId
          pure (pot, prog, target)
        match resolved with
        | some (pot, prog, target) =>
            let csConsumed := cs.updatePlayer pid fun p =>
              { p with potions := p.potions.zipIdx.map fun (opt, idx) => if idx == slotIdx then none else opt }
            let (csAfterEff, effHist, attrs, stream') :=
              let recipient := match prog.targetType with
                | .anyPlayer | .anyAlly | .self =>
                    target.bind (cs.findCreature ·) |>.bind (·.playerId)
                | _ => some pid
              execEffectProgram env csConsumed recipient player.creatureId target none stepIdx choiceStream
                prog.ops (if prog.powerFromTarget then target else none)
            let (afterUse, hist) :=
              if let some cleaned := finishDeadOwnerEffect csAfterEff pid then (cleaned, effHist)
              else
                let refs := snapshotRunListeners { players := csAfterEff.players } (some csAfterEff)
                let afterHook := refs.foldl (fun state ref =>
                  if containsRunDeckListener state ref || containsListener state ref then
                    let reg := env.behaviorReg state
                    let effects := (reg ref.modelId).afterPotionUsed
                      (resolveListenerCtx state ref) state pid pot target
                    executeHookEffects state reg effects
                  else state) csAfterEff
                let hist := if csAfterEff.isInProgress then
                  effHist ++ [CombatHistoryEntryEx.potionUsed cs.roundNumber cs.currentSide pid pot.modelId target]
                else effHist
                (afterHook, hist)
            let (csChecked, outcome) := checkWinCondition (checkAllPlayersDead afterUse) (env.behaviorReg afterUse)
            (csChecked, true, hist, attrs, stream', outcome)
        | _ => (cs, false, [], [], choiceStream, .ongoing)

/-- End player turn, roll and execute every living enemy's AI move via `MonsterStateMachine`,
    check win/loss, and begin the next player round if still in progress. -/
def execEnemyTurnHeadless (env : EffectEnv) (cs : CombatState) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) :
    Except String (CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream × CombatOutcome) := do
  if !cs.isInProgress then return (cs, [], [], choiceStream, .ongoing)
  else
    let reg := env.behaviorReg cs
    let (csSide, outcome) ← runSideTurnEndLifecycle cs reg .player []
    if !csSide.isInProgress || csSide.currentSide != .enemy then
      return (csSide, [], [], choiceStream, outcome)
    else
        let (csEnemyStart, outcome) := runSideTurnStartLifecycle csSide (env.behaviorReg csSide) .enemy []
        if !csEnemyStart.isInProgress then return (csEnemyStart, [], [], choiceStream, outcome)
        else
          let livingEnemyIds := (csEnemyStart.enemies.filter (·.isAlive)).map (·.id)
          let (csAfterMonsters, mHist, mAttrs, stream', moveOutcome) ←
            livingEnemyIds.foldlM (fun acc@(s, hAcc, aAcc, strm, _) eid => do
              if !s.isInProgress then return acc
              else
                match s.findCreature eid with
                | none => return acc
                | some enemy =>
                    if enemy.isDead then return acc
                    else
                      let modelId := (enemy.monster.map (·.modelId)).getD enemy.modelId
                      match env.monsterBlueprint modelId with
                      | none => return acc
                      | some bp =>
                          let baseSm := bp.stateMachine
                          let mi := enemy.monster.getD { modelId := modelId }
                          let pastLog := mi.stateLog
                          let runtimeSm : MonsterStateMachine :=
                            { baseSm with
                              currentStateId := if mi.currentMoveId == "" then baseSm.initialStateId else mi.currentMoveId
                            , performedFirstMove := !pastLog.isEmpty
                            , stateLog := pastLog }
                          let rng := s.monsterAiRng.getD s.rng
                          let rolled := if mi.nextMoveId == "" then MonsterStateMachine.rollMoveFuel 16 runtimeSm s enemy rng
                            else some (mi.nextMoveId, runtimeSm, rng)
                          match rolled with
                          | none => throw s!"missing or invalid monster move state: {modelId.entry}"
                          | some (moveId, sm', rng') =>
                              let stunned := moveId == "STUNNED"
                              let nextLog := if stunned then pastLog
                                else if sm'.stateLog.length == pastLog.length then pastLog ++ [moveId] else sm'.stateLog
                              let withRng := if s.monsterAiRng.isSome then { s with monsterAiRng := some rng' }
                                             else { s with rng := rng' }
                              let sRng := withRng.updateCreature eid fun c =>
                                let mi' : MonsterInfo :=
                                  { (c.monster.getD { modelId := modelId }) with
                                    currentMoveId := moveId
                                  , nextMoveId := if stunned then mi.stunFollowUp.getD baseSm.initialStateId else ""
                                  , stunFollowUp := none
                                  , stateLog := nextLog }
                                { c with monster := some mi' }
                              let defaultPlayerCid :=
                                (sRng.allies.find? (fun c => c.isAlive && c.isPlayer)).map (·.id)
                              let ops := if stunned then [] else bp.moveEffects moveId
                              if sRng.shuffleRng.isNone && ops.any (fun op =>
                                match op with
                                | .addGeneratedCardsToPlayers _ groups _ => groups.any (fun (_, pos, _) => pos == .random)
                                | _ => false) then
                                throw "missing Shuffle stream for enemy card placements"
                              let (sMoved, moveHist, moveAttrs, strm') :=
                                execEffectProgram env sRng none eid defaultPlayerCid none stepIdx strm ops
                              let targets := sRng.allCreatures.filterMap fun c => if c.isPlayer then some c.id else none
                              let moveEntry := CombatHistoryEntryEx.monsterPerformedMove
                                sRng.roundNumber .enemy eid modelId moveId targets
                              let (checked, outcome) :=
                                checkWinCondition (checkAllPlayersDead sMoved) (env.behaviorReg sMoved)
                              return (checked, hAcc ++ [moveEntry] ++ moveHist, aAcc ++ moveAttrs, strm', outcome))
            (csEnemyStart, [], [], choiceStream, .ongoing)
          let (csChecked, outcome) := if moveOutcome != .ongoing then (csAfterMonsters, moveOutcome)
            else checkWinCondition (checkAllPlayersDead csAfterMonsters) (env.behaviorReg csAfterMonsters)
          if outcome != .ongoing || !csChecked.isInProgress then
            return (csChecked, mHist, mAttrs, stream', outcome)
          else
            let (csEnemyEnd, outcome) ← runSideTurnEndLifecycle csChecked (env.behaviorReg csChecked) .enemy []
            if !csEnemyEnd.isInProgress then
              return (csEnemyEnd, mHist, mAttrs, stream', outcome)
            else
              let csNextRound := endEnemyTurn csEnemyEnd (env.behaviorReg csEnemyEnd) []
              let csReadyPlayers ← csNextRound.players.foldlM (fun acc p =>
                setupPlayerTurn acc (env.behaviorReg acc) p.playerId 5 []) csNextRound
              let (csPlayerStart, outcome) := runSideTurnStartLifecycle csReadyPlayers (env.behaviorReg csReadyPlayers) .player []
              return (csPlayerStart, mHist, mAttrs, stream', outcome)

end Sts2Model.Sim
