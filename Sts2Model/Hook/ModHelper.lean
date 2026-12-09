/-
  Modding registries (`ModHelper`) and unified `HookBehavior` interface for both
  vanilla models and user-authored mods.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Modding/ModHelper.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models/AbstractModel.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/*.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Relics/*.cs`
-/
import Sts2Model.Core.Dec
import Sts2Model.Core.Ids
import Sts2Model.Core.Enums
import Sts2Model.Model.State
import Sts2Model.Hook.Registry
import Sts2Model.Catalog.TemporaryPowers
import Sts2Model.Mechanics.Melody

namespace Sts2Model.Hook

open Sts2Model.Core
open Sts2Model.Model

-- ============================================================================
-- ModHelper Pool Registration & Hook Subscription Registries
-- Ref: `Core.Modding/ModHelper.cs`
-- ============================================================================

structure ModPoolEntry where
  poolKey    : String
  isFrozen   : Bool := false
  modelsToAdd : List ModelId := []
  deriving Repr, DecidableEq, Inhabited

structure ModPoolRegistry where
  entries : List ModPoolEntry := []
  deriving Repr, DecidableEq, Inhabited

namespace ModPoolRegistry

def empty : ModPoolRegistry := ⟨[]⟩

def findEntry (reg : ModPoolRegistry) (poolKey : String) : Option ModPoolEntry :=
  reg.entries.find? (·.poolKey == poolKey)

def isPoolFrozen (reg : ModPoolRegistry) (poolKey : String) : Bool :=
  (reg.findEntry poolKey).map (·.isFrozen) |>.getD false

def upsertEntry (entries : List ModPoolEntry) (e : ModPoolEntry) : List ModPoolEntry :=
  if entries.any (·.poolKey == e.poolKey) then
    entries.map fun cur => if cur.poolKey == e.poolKey then e else cur
  else
    entries ++ [e]

/-- Ref: `ModHelper.AddModelToPool(Type poolType, Type modelType)`.
    Returns `.error` if the pool has already been frozen by `concatModelsFromMods`. -/
def addModelToPool (reg : ModPoolRegistry) (poolKey : String) (modelId : ModelId) :
    Except String ModPoolRegistry :=
  match reg.findEntry poolKey with
  | some e =>
      if e.isFrozen then
        .error s!"Tried to add model {modelId} to pool {poolKey}, but it's too late!"
      else
        let e' := { e with modelsToAdd := e.modelsToAdd ++ [modelId] }
        .ok ⟨upsertEntry reg.entries e'⟩
  | none =>
      let e' : ModPoolEntry := ⟨poolKey, false, [modelId]⟩
      .ok ⟨upsertEntry reg.entries e'⟩

/-- Ref: `ModHelper.ConcatModelsFromMods`. Freezes the pool and appends modded models. -/
def concatModelsFromMods (reg : ModPoolRegistry) (poolKey : String) (basePool : List ModelId) :
    ModPoolRegistry × List ModelId :=
  match reg.findEntry poolKey with
  | some e =>
      let e' := { e with isFrozen := true }
      (⟨upsertEntry reg.entries e'⟩, basePool ++ e.modelsToAdd)
  | none =>
      let e' : ModPoolEntry := ⟨poolKey, true, []⟩
      (⟨upsertEntry reg.entries e'⟩, basePool)

end ModPoolRegistry

/-- Mod subscriber entry sorted deterministically by ordinal `id`.
    Ref: `ModHelper.ModRunHookSubscriber` / `ModCombatHookSubscriber`. -/
structure ModHookSubscriber where
  id     : ModId
  models : List ModelId
  deriving Repr, DecidableEq, Inhabited

/-- Ordered insertion by `String.compare` (`string.CompareOrdinal` in C#). -/
def insertSubscriberSorted (s : ModHookSubscriber) : List ModHookSubscriber → List ModHookSubscriber
  | [] => [s]
  | x :: xs =>
      if s.id == x.id then
        x :: xs
      else if String.compare s.id x.id == .lt then
        s :: x :: xs
      else
        x :: insertSubscriberSorted s xs

structure ModHookRegistry where
  runSubscribers    : List ModHookSubscriber := []
  combatSubscribers : List ModHookSubscriber := []
  deriving Repr, DecidableEq, Inhabited

namespace ModHookRegistry

def empty : ModHookRegistry := ⟨[], []⟩

/-- Ref: `ModHelper.SubscribeForRunStateHooks`. Ignores duplicate `id`, keeps sorted by ordinal `id`. -/
def subscribeRunHooks (reg : ModHookRegistry) (id : ModId) (models : List ModelId) : ModHookRegistry :=
  if reg.runSubscribers.any (·.id == id) then reg
  else { reg with runSubscribers := insertSubscriberSorted ⟨id, models⟩ reg.runSubscribers }

/-- Ref: `ModHelper.SubscribeForCombatStateHooks`. Ignores duplicate `id`, keeps sorted by ordinal `id`. -/
def subscribeCombatHooks (reg : ModHookRegistry) (id : ModId) (models : List ModelId) : ModHookRegistry :=
  if reg.combatSubscribers.any (·.id == id) then reg
  else { reg with combatSubscribers := insertSubscriberSorted ⟨id, models⟩ reg.combatSubscribers }

def flattenRun (reg : ModHookRegistry) : List (ModId × ModelId) :=
  reg.runSubscribers.flatMap fun s => s.models.map (s.id, ·)

def flattenCombat (reg : ModHookRegistry) : List (ModId × ModelId) :=
  reg.combatSubscribers.flatMap fun s => s.models.map (s.id, ·)

end ModHookRegistry

-- ============================================================================
-- Listener Context & Unified HookBehavior Interface
-- ============================================================================

/-- Context bound to a specific listener snapshot item when evaluating hooks. -/
structure ListenerCtx where
  ref       : ListenerRef
  ownerId   : Option CreatureId := none
  targetId  : Option CreatureId := none
  playerId  : Option PlayerId := none
  amount    : Int := 0
  amountOnTurnStart : Int := 0
  stretchPlay : Option StretchPlay := none
  boundAttackSource : Option (Option CardInstanceId) := none
  skittishTriggered : Bool := false
  lullabyTriggered : Bool := false
  darkEmbraceEtherealCount : Nat := 0
  jossPaperEtherealCount : Nat := 0
  drawsUntilTrigger : Option Nat := none
  playsUntilTrigger : Option Nat := none
  escalation : Nat := 0
  pocketwatchPlayedLastTurn : Nat := 0
  attackToDoubleCardId : Option CardInstanceId := none
  deriving Repr, DecidableEq, Inhabited

def resolveListenerCtx (cs : CombatState) (ref : ListenerRef) : ListenerCtx :=
  match ref with
  | .power ownerId instId _ =>
      let power := (cs.findCreature ownerId).bind fun c => c.powers.find? (·.instanceId == instId)
      { ref := ref, ownerId := some ownerId, targetId := power.bind (·.targetId), amount := power.elim 0 (·.amount),
        amountOnTurnStart := power.elim 0 (·.amountOnTurnStart), stretchPlay := power.bind (·.stretchPlay),
        boundAttackSource := power.bind (·.boundAttackSource), skittishTriggered := power.any (·.skittishTriggered),
        lullabyTriggered := power.any (·.lullabyTriggered),
        darkEmbraceEtherealCount := power.elim 0 (·.darkEmbraceEtherealCount),
        drawsUntilTrigger := power.bind (·.drawsUntilTrigger), playsUntilTrigger := power.bind (·.playsUntilTrigger) }
  | .monster cid _ =>
      { ref := ref, ownerId := some cid, escalation := ((cs.findCreature cid).bind (·.monster)).elim 0 (·.escalation) }
  | .relic pid _ =>
      let player := cs.findPlayer pid
      let relic := player.bind fun p => p.relics.find? (fun r => !r.isMelted && r.modelId == ref.modelId)
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid,
        amount := relic.elim 0 (·.counter), jossPaperEtherealCount := relic.elim 0 (·.jossPaperEtherealCount),
        pocketwatchPlayedLastTurn := relic.elim 0 (·.pocketwatchPlayedLastTurn),
        attackToDoubleCardId := relic.bind (·.attackToDoubleCardId) }
  | .potion pid _ _ =>
      let player := cs.findPlayer pid
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid }
  | .orb pid _ _ =>
      let player := cs.findPlayer pid
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid }
  | .card pid _ _ =>
      let player := cs.findPlayer pid
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid }
  | .affliction pid _ _ =>
      let player := cs.findPlayer pid
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid }
  | .enchantment pid _ _ =>
      let player := cs.findPlayer pid
      { ref := ref, ownerId := player.map (·.creatureId), playerId := some pid }
  | _ => { ref := ref }

/-- Pure effect values emitted by `HookBehavior` turn-lifecycle & reactive damage callbacks. -/
inductive HookEffect where
  | tickDownDuration (ownerId : CreatureId) (instId : PowerInstanceId)
  | clearSkipDurationTick (ownerId : CreatureId) (instId : PowerInstanceId)
  | decrementPower (ownerId : CreatureId) (instId : PowerInstanceId)
  | triggerPoison (ownerId : CreatureId) (instId : PowerInstanceId)
  | modifyPowerAmount (ownerId : CreatureId) (instId : PowerInstanceId) (delta : Int)
  | clearAttackBinding (owner : CreatureId) (power : PowerInstanceId)
  | setSkittishTriggered (owner : CreatureId) (power : PowerInstanceId) (triggered : Bool)
  | setLullabyTriggered (owner : CreatureId) (power : PowerInstanceId) (triggered : Bool)
  | setDrawsUntilTrigger (owner : CreatureId) (power : PowerInstanceId) (remaining : Option Nat)
  | setPlaysUntilTrigger (owner : CreatureId) (power : PowerInstanceId) (remaining : Nat)
  | applyPowerById (targetId : CreatureId) (powerId : ModelId) (amount : Int)
      (powerType : PowerType := .buff) (allowNegative : Bool := false)
      (applier : Option CreatureId := some targetId) (skipNewDurationTick : Bool := false)
      (stackType : PowerStackType := .counter)
  | dealDamage (dealerId : Option CreatureId) (targetId : CreatureId) (amount : Dec) (props : ValueProp)
  | gainBlock (targetId : CreatureId) (amount : Dec) (props : ValueProp)
  | doomKillSide (side : CombatSide)
  | channelOrb (player : PlayerId) (kind : OrbKind) (count : Nat)
  | activateFirstOrbPassives (player : PlayerId) (count : Nat)
  | activateCountedOrbQueue (player : PlayerId)
  | addOrbSlots (player : PlayerId) (count : Nat)
  | gainEnergy (player : PlayerId) (amount : Nat)
  | loseEnergy (player : PlayerId) (amount : Nat)
  | removePower (ownerId : CreatureId) (instId : PowerInstanceId)
  | setStretchPlay (ownerId : CreatureId) (instId : PowerInstanceId) (play : Option StretchPlay)
  | summonOsty (player : PlayerId) (amount : Dec)
  | gainStars (player : PlayerId) (amount : Nat)
  | damageEnemies (dealer : CreatureId) (amount : Dec) (props : ValueProp)
  | damageRandomEnemy (dealer : Option CreatureId) (amount : Dec) (props : ValueProp)
  | setRelicCounter (owner : PlayerId) (relic : ModelId) (value : Int)
  | setRelicAttackCount (owner : PlayerId) (relic : ModelId) (value : Int) (bound : Option CardInstanceId)
  | setJossPaperEtherealCount (owner : PlayerId) (count : Nat)
  | setPocketwatchCounts (player : PlayerId) (thisTurn lastTurn : Nat)
  | randomizeDrawnCardCost (owner : PlayerId) (card : CardInstanceId)
  | addCombatCardDamage (player : PlayerId) (card : CardInstanceId) (delta : Dec)
  | modifyCardEnergyCost (player : PlayerId) (card : CardInstanceId) (modifier : LocalCostModifier)
  | addCardKeyword (player : PlayerId) (card : CardInstanceId) (keyword : CardKeyword)
  | disableCardEnchantment (player : PlayerId) (card : CardInstanceId)
  | advanceMomentum (player : PlayerId) (card : CardInstanceId) (amount : Int)
  | advanceGoopy (player : PlayerId) (card : CardInstanceId) (deckVersion : Option CardInstanceId)
  | moveDiscardCardToHand (player : PlayerId) (card : CardInstanceId)
  | markArrowForDestruction (owner : PlayerId) (slot : Nat)
  | resetYah (owner : CreatureId) (power : PowerInstanceId)
  | heal (target : CreatureId) (amount : Dec)
  deriving Repr, DecidableEq

/-- Hooks that can re-enter card-pile commands run these steps at their listener's position. -/
inductive CardPileHookStep where
  | draw (player : PlayerId) (count : Nat)
  | run (effect : HookEffect)
  | generateInHand (player : PlayerId) (entry : String)
  | cloneToHand (card : CardInstance)
  | setDarkEmbraceEtherealCount (owner : CreatureId) (power : PowerInstanceId) (count : Nat)
  deriving Repr, DecidableEq

/-- Effects at a completed shuffle, before a pending draw or autoplay reserves a card. -/
inductive ShuffleHookEffect where
  | run (effect : HookEffect)
  | generateInDraw (entry : String) (position : CardPilePosition)
  deriving Repr, DecidableEq

/-- State changes that run after a damage result has been resolved. -/
inductive DamageReceivedEffect where
  | applyBuff (id : ModelId) (amount : Dec)
  | decrementPower (id : PowerInstanceId)
  | impaledHit (power : PowerInstanceId)
  | setRelicCounter (owner : PlayerId) (relic : ModelId) (value : Int)
  | healReceiver (amount : Nat)

inductive ArrowDislodgeEffect where
  | gainBlock (owner : CreatureId) (amount : Dec)
  | gainEnergy (owner : PlayerId) (amount : Dec)
  | triggerYah (owner : CreatureId) (power : PowerInstanceId) (player : PlayerId) (amount : Dec)

inductive DamageGivenEffect where
  | summonExistingPet (pet : CreatureId) (amount : Dec)
  | applyDebuff (id : ModelId) (amount : Dec) (applier : CreatureId)

inductive BlockBrokenEffect where
  | applyDebuff (id : ModelId) (amount : Dec) (applier : CreatureId)
  | stunAndRemovePower (followUp : String) (power : PowerInstanceId)

inductive BeforeHandDrawEffect where
  | generate (model : String) (count : Nat) (pile : PileType := .hand) (position : CardPilePosition := .bottom)
  | generateBatch (models : List (String × Nat)) (pile : PileType := .hand)
      (position : CardPilePosition := .bottom) (requireOngoing : Bool := false)

/-- One receipt group per damage call, ordered as in `AttackCommand.Results`. -/
structure AttackResolution where
  attacker : CreatureId
  props : ValueProp
  source : Option CardInstance
  targetSide : Option CombatSide
  receiptGroups : List (List DamageResult)

def AttackResolution.results (attack : AttackResolution) : List DamageResult :=
  attack.receiptGroups.flatten

def AttackResolution.firstUnblocked (attack : AttackResolution) (receiver : CreatureId) : Bool :=
  (attack.receiptGroups.findSome? fun group => group.find? (·.receiverId == receiver)).any
    (·.unblockedDamage != 0)

inductive AfterAttackEffect where
  | run (effect : HookEffect)
  | replaceReceiptGroups (groups : List (List DamageResult))
  | generate (recipient : PlayerId) (model : String) (count : Nat) (pile : PileType)

/-- Abstract model hook implementation matching virtual methods on `AbstractModel`. -/
structure HookBehavior where
  modifyAttackHitCount : ListenerCtx → Option CardInstance → Nat → Nat := fun _ _ count => count
  afterAttack : ListenerCtx → CombatState → AttackResolution → List AfterAttackEffect := fun _ _ _ => []
  modifyDamageAdditive :
    ListenerCtx → Option Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ _ _ _ _ => Dec.zero
  modifyDamageMultiplicative :
    ListenerCtx → Option Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ _ _ _ _ => Dec.one
  modifyDamageMultiplicativeLate :
    ListenerCtx → Option Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ _ _ _ _ => Dec.one
  modifyDamageCap :
    ListenerCtx → Option Creature → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ _ _ _ => Dec.maxDecimal
  modifyBlockAdditive :
    ListenerCtx → Creature → Dec → ValueProp → Option CardInstance → Option CardPlay → Dec :=
    fun _ _ _ _ _ _ => Dec.zero
  modifyBlockMultiplicative :
    ListenerCtx → Creature → Dec → ValueProp → Option CardInstance → Dec :=
    fun _ _ _ _ _ => Dec.one
  modifyHpLostBeforeOsty :
    ListenerCtx → Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ amt _ _ _ => amt
  modifyHpLostBeforeOstyLate :
    ListenerCtx → Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ amt _ _ _ => amt
  modifyHpLostAfterOsty :
    ListenerCtx → CombatState → Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ _ amt _ _ _ => amt
  modifyHpLostAfterOstyLate :
    ListenerCtx → Creature → Dec → ValueProp → Option Creature → Option CardInstance → Dec :=
    fun _ _ amt _ _ _ => amt
  /-- A post-modifier `PowerCmd.Decrement`, executed only when this listener changes integer HP loss. -/
  afterModifyingHpLostAfterOsty : ListenerCtx → Option (CreatureId × PowerInstanceId) := fun _ => none
  modifyPreBlockDamageTarget :
    ListenerCtx → Creature → Option CreatureId → Dec → ValueProp → Option Creature → Option CreatureId :=
    fun _ _ cur _ _ _ => cur
  modifyUnblockedDamageTarget :
    ListenerCtx → CreatureId → Dec → ValueProp → Option Creature → CreatureId :=
    fun _ cur _ _ _ => cur
  modifyEnergyCostInCombat :
    ListenerCtx → CardInstance → Dec → Dec :=
    fun _ _ c => c
  modifyEnergyCostInCombatLate :
    ListenerCtx → CardInstance → Dec → Dec :=
    fun _ _ c => c
  modifyXValue : ListenerCtx → CardInstance → Nat → Nat := fun _ _ value => value
  modifyEnergyGain : ListenerCtx → Player → Dec → Dec := fun _ _ amount => amount
  shouldGainStars : ListenerCtx → Player → Nat → Bool := fun _ _ _ => true
  afterStarsGainedDamage : ListenerCtx → Player → Nat → Option (CreatureId × Dec) := fun _ _ _ => none
  afterStarsSpent : ListenerCtx → Player → Nat → List HookEffect := fun _ _ _ => []
  modifyCardPlayCount : ListenerCtx → CombatState → CardInstance → TargetType → CardPlay → Int → Int :=
    fun _ _ _ _ _ count => count
  afterModifyingCardPlayCount : ListenerCtx → CardInstance → List HookEffect := fun _ _ => []
  captureBeforeCardPlayed : ListenerCtx → CombatState → CardInstance → Option Int := fun _ _ _ => none
  beforeCardPlayed : ListenerCtx → CombatState → CardInstance → CardPlay → List HookEffect := fun _ _ _ _ => []
  afterCardPlayed : ListenerCtx → CombatState → CardInstance → CardPlay → List HookEffect := fun _ _ _ _ => []
  afterCardPlayedPile : ListenerCtx → CombatState → CardInstance → CardPlay → List CardPileHookStep :=
    fun _ _ _ _ => []
  /-- Requests the source-derived Upgrade command on the actual played instance. -/
  afterCardPlayedUpgrade : ListenerCtx → CardInstance → Bool := fun _ _ => false
  /-- Ordinary after-play listener that awaits a nested batch from the top of the draw pile.
      Evaluated by the resumable card executor before advancing to the next listener. -/
  afterCardPlayedAutoPlayTop : ListenerCtx → CombatState → CardInstance → CardPlay → Except String Nat :=
    fun _ _ _ _ => .ok 0
  afterCardPlayedLate : ListenerCtx → CombatState → CardInstance → CardPlay → List HookEffect := fun _ _ _ _ => []
  afterPotionUsed : ListenerCtx → CombatState → PlayerId → PotionInstance → Option CreatureId → List HookEffect :=
    fun _ _ _ _ _ => []
  cardTargetType : CombatState → CardInstance → TargetType := fun _ c => c.targetType
  getCardPlayResultLocation : CombatState → CardPlay → CardPlay := fun _ => id
  modifyCardPlayResultLocation : ListenerCtx → Player → CardInstance → CardPlay →
    PileType × CardPilePosition := fun _ _ _ play => (play.resultPile, play.resultPosition)
  afterModifyingCardPlayResultLocation : ListenerCtx → List HookEffect := fun _ => []
  modifyOrbValue : ListenerCtx → Player → OrbKind → Dec → Dec := fun _ _ _ amount => amount
  modifyOrbPassiveTriggerCount : ListenerCtx → Player → OrbInstance → Int → Int := fun _ _ _ count => count
  afterOrbEvokedDamage : ListenerCtx → CombatState → Player → OrbInstance → List CreatureId →
    Option (CreatureId × List CreatureId × Dec) := fun _ _ _ _ _ => none
  /-- `AfterOrbChanneled` effects supported at the orb command boundary: update
      the listening relic's counter, then optionally deal unpowered enemy damage. -/
  afterOrbChanneledRelic : ListenerCtx → CombatState → PlayerId → OrbInstance →
    Option (Int × Dec) := fun _ _ _ _ => none
  modifyHandDraw : ListenerCtx → Player → Dec → Dec := fun _ _ count => count
  modifyHandDrawLate : ListenerCtx → Player → Dec → Dec := fun _ _ count => count
  afterModifyingHandDraw : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  modifyMaxEnergy : ListenerCtx → Player → Dec → Dec := fun _ _ amount => amount
  afterEnergyReset : ListenerCtx → Player → List HookEffect := fun _ _ => []
  afterEnergyResetLate : ListenerCtx → Player → List HookEffect := fun _ _ => []
  beforeHandDraw : ListenerCtx → Player → List BeforeHandDrawEffect := fun _ _ => []
  afterPlayerTurnStart : ListenerCtx → CombatState → Player → Except String (List HookEffect) :=
    fun _ _ _ => pure []
  afterPlayerTurnStartLate : ListenerCtx → CombatState → Player → Except String (List HookEffect) :=
    fun _ _ _ => pure []
  afterCardEnteredCombat : ListenerCtx → CombatState → CardInstance → List HookEffect := fun _ _ _ => []
  afterCardGenerated : ListenerCtx → CardInstance → Option Player → List HookEffect := fun _ _ _ => []
  afterShuffle : ListenerCtx → Player → List ShuffleHookEffect := fun _ _ => []
  afterCardDrawn : ListenerCtx → CombatState → CardInstance → Bool → List HookEffect := fun _ _ _ _ => []
  afterCardDiscarded : ListenerCtx → CombatState → CardInstance → List HookEffect := fun _ _ _ => []
  afterCardExhausted : ListenerCtx → CombatState → CardInstance → Bool → List HookEffect := fun _ _ _ _ => []
  afterCardExhaustedPile : ListenerCtx → CombatState → CardInstance → Bool → List CardPileHookStep :=
    fun _ _ _ _ => []
  hasTurnEndInHandEffect : Bool := false
  onTurnEndInHand : CombatState → CardInstance → List HookEffect := fun _ _ => []
  modifyPowerAmountGivenAdditive :
    ListenerCtx → PowerInstance → Option Creature → Dec → Creature → Dec :=
    fun _ _ _ _ _ => Dec.zero
  modifyPowerAmountGivenMultiplicative :
    ListenerCtx → PowerInstance → Option Creature → Dec → Creature → Dec :=
    fun _ _ _ _ _ => Dec.one
  tryModifyPowerAmountReceived :
    ListenerCtx → PowerInstance → Creature → Dec → Option Creature → Bool × Dec :=
    fun _ _ _ amt _ => (false, amt)
  shouldPlay : ListenerCtx → CardInstance → AutoPlayType → Bool := fun _ _ _ => true
  shouldDie : ListenerCtx → Creature → Bool := fun _ _ => true
  shouldDieLate : ListenerCtx → Creature → Bool := fun _ _ => true
  shouldClearBlock : ListenerCtx → Creature → Bool := fun _ _ => true
  afterPreventingBlockClear : ListenerCtx → Creature → Option Nat := fun _ _ => none
  shouldDraw : ListenerCtx → Player → Bool → Bool := fun _ _ _ => true
  shouldEtherealTrigger : ListenerCtx → CardInstance → Bool := fun _ _ => true
  shouldFlush : ListenerCtx → Player → Bool := fun _ _ => true
  shouldStopCombatFromEnding : ListenerCtx → Bool := fun _ => false
  shouldTakeExtraTurnEarly : ListenerCtx → Player → Bool := fun _ _ => false
  shouldTakeExtraTurn : ListenerCtx → Player → Bool := fun _ _ => false
  shouldPayExcessEnergyCostWithStars : ListenerCtx → Player → Bool := fun _ _ => false
  shouldAllowHitting : ListenerCtx → Creature → Bool := fun _ _ => true
  shouldPlayerResetEnergy : ListenerCtx → Player → Bool := fun _ _ => true
  shouldCreatureBeRemovedFromCombatAfterDeath : ListenerCtx → Creature → Bool := fun _ _ => true
  shouldPowerBeRemovedOnDeath : ListenerCtx → PowerInstance → Bool := fun _ _ => true
  afterCombatRoomEntered : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  beforeCombatStart : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  beforeCombatStartLate : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  afterCombatEnd : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  afterCombatVictoryEarly : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  afterCombatVictory : ListenerCtx → CombatState → List HookEffect := fun _ _ => []
  beforeSideTurnStart : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  afterBlockCleared : ListenerCtx → CombatState → Creature → List HookEffect := fun _ _ _ => []
  afterSideTurnStart : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  afterSideTurnStartLate : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  beforeSideTurnEndVeryEarly : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  beforeSideTurnEndEarly : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  beforeSideTurnEnd : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  beforeFlush : ListenerCtx → CombatState → Player → List HookEffect := fun _ _ _ => []
  afterSideTurnEnd : ListenerCtx → CombatState → CombatSide → List CreatureId → List HookEffect :=
    fun _ _ _ _ => []
  afterSideTurnEndPile : ListenerCtx → CombatState → CombatSide → List CreatureId → List CardPileHookStep :=
    fun _ _ _ _ => []
  beforeDamageReceived : ListenerCtx → CombatState → Creature → Dec → ValueProp → Option Creature → List HookEffect :=
    fun _ _ _ _ _ _ => []
  /-- Negative `AfterCurrentHpChanged` reaction: dealer and amount of an unpowered hit that bypasses block. -/
  afterHpLostDamageEnemies : ListenerCtx → CombatState → Creature → Nat → Option (CreatureId × Dec) :=
    fun _ _ _ _ => none
  afterDamageReceived : ListenerCtx → CombatState → DamageResult → Option CreatureId →
    Option CardInstance → List DamageReceivedEffect := fun _ _ _ _ _ => []
  afterDamageGiven : ListenerCtx → CombatState → DamageResult → Option CreatureId →
    Option CardInstance → Option DamageGivenEffect := fun _ _ _ _ _ => none
  afterBlockBroken : ListenerCtx → Creature → Option Creature → Option BlockBrokenEffect :=
    fun _ _ _ => none
  afterArrowShot : ListenerCtx → CombatState → Player → Option Nat → Option CardInstance →
    List HookEffect := fun _ _ _ _ _ => []
  afterArrowImpaled : ListenerCtx → Player → List HookEffect := fun _ _ => []
  afterArrowDislodged : ListenerCtx → Player → Option CreatureId → Option CardInstance →
    Option ArrowDislodgeEffect := fun _ _ _ _ => none

def HookBehavior.neutral : HookBehavior := {}

abbrev BehaviorRegistry := ModelId → HookBehavior

-- ============================================================================
-- Built-in Vanilla Hook Behaviors (Powers & Relics)
-- ============================================================================

def strengthBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyDamageAdditive := fun ctx _ _ props dealer _ =>
      match dealer, ctx.ownerId with
      | some d, some oid =>
          if d.id == oid && props.isPoweredAttack then Dec.ofInt ctx.amount else Dec.zero
      | _, _ => Dec.zero }

private def accuracyBehavior : HookBehavior :=
  { modifyDamageAdditive := fun ctx _ _ props dealer card =>
      if props.isPoweredAttack && dealer.any (fun d => ctx.ownerId == some d.id) &&
          card.any (·.hasTag .shiv) then Dec.ofInt ctx.amount else Dec.zero }

def dexterityBehavior (cs : CombatState) : HookBehavior :=
  { HookBehavior.neutral with
    modifyBlockAdditive := fun ctx target _ props card _ =>
      let recipient := match card with
        | none => some target.id
        | some c => (cs.findPlayer c.ownerId).map (·.creatureId)
      if recipient.isSome && recipient == ctx.ownerId && props.isPoweredCardOrMonsterMoveBlock then
        Dec.ofInt ctx.amount else Dec.zero }

def vulnerableBehavior (cs : CombatState) : HookBehavior :=
  { HookBehavior.neutral with
    modifyDamageMultiplicative := fun ctx target _ props dealer _ =>
      match target, ctx.ownerId with
      | some t, some oid =>
          if t.id == oid && props.isPoweredAttack then
            let baseMul := Dec.ofScaled 15 1 -- 1.5m
            let hasPaperPhrog := match dealer.bind (·.playerId.bind cs.findPlayer) with
              | some p => p.relics.any fun r => !r.isMelted && r.modelId == ModelId.mkRelic "PAPER_PHROG"
              | none   => false
            if hasPaperPhrog then Dec.ofScaled 175 2 else baseMul
          else Dec.one
      | _, _ => Dec.one
    afterSideTurnEnd := fun ctx _ side _ =>
      if side == .enemy then
        match ctx.ref with
        | .power oid instId _ => [.tickDownDuration oid instId]
        | _ => []
      else [] }

private def decrementAtOwnerTurnEnd (ctx : ListenerCtx) (participants : List CreatureId) : List HookEffect :=
  match ctx.ref with
  | .power owner iid _ => if participants.contains owner then [.modifyPowerAmount owner iid (-1)] else []
  | _ => []

def shrinkBehavior : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx _ _ props dealer _ =>
      if props.isPoweredAttack && dealer.any (fun d => ctx.ownerId == some d.id) then
        Dec.ofScaled 7 1
      else Dec.one
    afterSideTurnEnd := fun ctx _ _ participants =>
      if ctx.amount > 0 then decrementAtOwnerTurnEnd ctx participants else [] }

theorem shrink_ignores_unpowered (ctx : ListenerCtx) (dealer victim : Option Creature)
    (damage : Dec) (props : ValueProp) (card : Option CardInstance) (h : props.isPoweredAttack = false) :
    shrinkBehavior.modifyDamageMultiplicative ctx victim damage props dealer card = Dec.one := by
  simp [shrinkBehavior, h]

private def conquerorBehavior : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx target _ props _ source =>
      if props.isPoweredAttack && target.any (fun t => ctx.ownerId == some t.id) &&
          source.any (fun c => c.modelId == ModelId.mkCard "SOVEREIGN_BLADE") then Dec.ofInt 2
      else Dec.one
  , afterSideTurnEnd := fun ctx _ _ participants => decrementAtOwnerTurnEnd ctx participants }

private def doubleDamageBehavior (cs : CombatState) : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx _ _ props dealer source =>
      if !props.isPoweredAttack || source.isNone then Dec.one
      else match ctx.ownerId, dealer with
        | some owner, some attacker =>
            if attacker.id == owner then Dec.ofNat 2
            else
              let pcs := (cs.findCreature owner).bind (·.playerId.bind cs.findPlayer) |>.bind (·.combatState)
              if pcs.any (·.petIds.contains attacker.id) then Dec.ofNat 2 else Dec.one
        | _, _ => Dec.one
  , afterSideTurnEnd := fun ctx _ _ participants => decrementAtOwnerTurnEnd ctx participants }

private def shadowStepBehavior : HookBehavior :=
  { afterSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner iid _ =>
          if participants.contains owner then
            [.applyPowerById owner (ModelId.mkPower "DOUBLE_DAMAGE_POWER") ctx.amount .buff false (some owner),
              .removePower owner iid]
          else []
      | _ => [] }

def weakBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyDamageMultiplicative := fun ctx _ _ props dealer _ =>
      match dealer, ctx.ownerId with
      | some d, some oid =>
          if d.id == oid && props.isPoweredAttack then Dec.ofScaled 75 2 else Dec.one
      | _, _ => Dec.one
    afterSideTurnEnd := fun ctx _ side _ =>
      if side == .enemy then
        match ctx.ref with
        | .power oid instId _ => [.tickDownDuration oid instId]
        | _ => []
      else [] }

def frailBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyBlockMultiplicative := fun ctx target _ props _ =>
      match ctx.ownerId with
      | some oid =>
          if target.id == oid && props.isPoweredCardOrMonsterMoveBlock then Dec.ofScaled 75 2 else Dec.one
      | none => Dec.one
    afterSideTurnEnd := fun ctx _ side _ =>
      if side == .enemy then
        match ctx.ref with
        | .power oid instId _ => [.tickDownDuration oid instId]
        | _ => []
      else [] }

def intangibleBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyDamageCap := fun ctx target _ _ _ =>
      match target, ctx.ownerId with
      | some t, some oid => if t.id == oid then Dec.one else Dec.maxDecimal
      | _, _ => Dec.maxDecimal
    modifyHpLostAfterOsty := fun ctx _ target amt _ _ _ =>
      match ctx.ownerId with
      | some oid => if target.id == oid && Dec.one ≤ amt then Dec.one else amt
      | none => amt
    afterSideTurnEnd := fun ctx _ side _ =>
      if side == .enemy then
        match ctx.ref with
        | .power oid instId _ => [.decrementPower oid instId]
        | _ => []
      else [] }

def bufferBehavior : HookBehavior :=
  { modifyHpLostAfterOstyLate := fun ctx target amount _ _ source =>
      if ctx.ownerId == some target.id && !source.any (·.modelId == ModelId.mkCard "BRIGHTEST_FLAME")
      then Dec.zero else amount
  , afterModifyingHpLostAfterOsty := fun ctx =>
      match ctx.ref with
      | .power owner id _ => some (owner, id)
      | _ => none }

private def tungstenRodBehavior : HookBehavior :=
  { modifyHpLostAfterOsty := fun ctx _ target amount _ _ _ =>
      if ctx.ownerId == some target.id then Dec.maxZero (Dec.sub amount Dec.one) else amount }

def artifactBehavior : HookBehavior :=
  { HookBehavior.neutral with
    tryModifyPowerAmountReceived := fun ctx pow target amt _ =>
      match ctx.ownerId with
      | some oid =>
          if target.id == oid &&
             pow.getTypeForAmount amt.truncate == .debuff &&
             pow.isVisible &&
             ctx.amount > 0 then
            (true, Dec.zero)
          else (false, amt)
      | none => (false, amt) }

def barricadeBehavior : HookBehavior :=
  { HookBehavior.neutral with
    shouldClearBlock := fun ctx c =>
      match ctx.ownerId with
      | some oid => c.id != oid
      | none => true }

private def burrowedBehavior : HookBehavior :=
  { barricadeBehavior with
    afterBlockBroken := fun ctx target _ =>
      match ctx.ref with
      | .power owner id _ =>
          if target.id == owner && target.monster.any (·.modelId == ModelId.mkMonster "TUNNELER") then
            some (.stunAndRemovePower "BITE_MOVE" id)
          else none
      | _ => none }

/-- `SandpitPower.AfterSideTurnStartLate` ticks each live instance on enemy turns only. -/
def sandpitBehavior : HookBehavior :=
  { afterSideTurnStartLate := fun ctx _ side _ =>
      match side, ctx.ref with
      | .enemy, .power owner id _ => [.modifyPowerAmount owner id (-1)]
      | _, _ => [] }

private def blurBehavior : HookBehavior :=
  { barricadeBehavior with
    afterSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner id _ =>
          if participants.contains owner then [.modifyPowerAmount owner id (-1)] else []
      | _ => [] }

private def sturdyClampBehavior : HookBehavior :=
  { barricadeBehavior with
    afterPreventingBlockClear := fun ctx creature =>
      if ctx.ownerId == some creature.id && creature.block > 10 then some (creature.block - 10)
      else none }

private def handDrillBehavior : HookBehavior :=
  { afterBlockBroken := fun ctx target breaker => do
      let owner ← ctx.ownerId
      let dealer ← breaker
      if !target.isPlayer && (dealer.id == owner || (ctx.playerId.isSome && dealer.petOwnerId == ctx.playerId)) then
        some (.applyDebuff (ModelId.mkPower "VULNERABLE_POWER") (Dec.ofNat 2) owner)
      else none }

private def combatRoomPowerRelic (power : ModelId) (allowNegative : Bool := false) (amount : Int := 1) : HookBehavior :=
  { afterCombatRoomEntered := fun ctx _ =>
      ctx.ownerId.elim [] fun owner => [.applyPowerById owner power amount .buff allowNegative (some owner)] }

private def openingBlockRelic (block : Nat) : HookBehavior :=
  { beforeCombatStart := fun ctx _ =>
      ctx.ownerId.elim [] fun owner => [.gainBlock owner (Dec.ofNat block) BlockProps.nonCardUnpowered] }

private def turnBlockRelic (turn block : Nat) : HookBehavior :=
  { afterBlockCleared := fun ctx cs creature =>
      if ctx.ownerId == some creature.id &&
          ((ctx.playerId.bind cs.findPlayer).bind (·.combatState)).any (·.turnNumber == turn) then
        [.gainBlock creature.id (Dec.ofNat block) BlockProps.nonCardUnpowered]
      else [] }

private def blockNextTurnBehavior : HookBehavior :=
  { afterBlockCleared := fun ctx _ creature =>
      match ctx.ref with
      | .power owner iid _ =>
          if owner == creature.id then
            [.gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered, .removePower owner iid]
          else []
      | _ => [] }

private def keepHandBehavior : HookBehavior :=
  { shouldFlush := fun ctx player => ctx.ownerId != some player.creatureId }

private def retainHandBehavior : HookBehavior :=
  { keepHandBehavior with
    afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner iid _ =>
          if participants.contains owner then [.modifyPowerAmount owner iid (-1)] else []
      | _ => [] }

private def openingEnemyDebuffRelic (power : ModelId) (amount : Int) : HookBehavior :=
  { beforeSideTurnStart := fun ctx cs _ participants =>
      match ctx.ownerId, (ctx.playerId.bind cs.findPlayer).bind (·.combatState) with
      | some owner, some pcs =>
          if participants.contains owner && pcs.turnNumber ≤ 1 then
            cs.hittableEnemies.map fun target =>
              .applyPowerById target.id power amount .debuff false (some owner)
          else []
      | _, _ => [] }

theorem openingEnemyDebuffRelic_skips_later_turn (ctx : ListenerCtx) (cs : CombatState)
    (side : CombatSide) (participants : List CreatureId) (power : ModelId) (amount : Int)
    (pcs : PlayerCombatState) (found : (ctx.playerId.bind cs.findPlayer).bind (·.combatState) = some pcs)
    (late : 1 < pcs.turnNumber) :
    (openingEnemyDebuffRelic power amount).beforeSideTurnStart ctx cs side participants = [] := by
  cases h : ctx.ownerId <;> simp [openingEnemyDebuffRelic, h, found, Nat.not_le.mpr late]

private def boundPhylacteryBehavior : HookBehavior :=
  { beforeCombatStart := fun ctx _ =>
      ctx.playerId.elim [] fun pid => [.summonOsty pid Dec.one]
    afterEnergyResetLate := fun ctx player =>
      if ctx.playerId == some player.playerId && player.combatState.any (·.turnNumber != 1) then
        [.summonOsty player.playerId Dec.one]
      else [] }

private def phylacteryUnboundBehavior : HookBehavior :=
  { beforeCombatStart := fun ctx _ =>
      ctx.playerId.elim [] fun pid => [.summonOsty pid (Dec.ofInt 5)]
    afterSideTurnStart := fun ctx _ _ participants =>
      match ctx.ownerId, ctx.playerId with
      | some owner, some pid =>
          if participants.contains owner then [.summonOsty pid (Dec.ofInt 2)] else []
      | _, _ => [] }

private def strikeDummyBehavior (damage : Dec) : HookBehavior :=
  { modifyDamageAdditive := fun ctx _ _ props dealer source =>
      if props.isPoweredAttack && source.any (fun card => card.hasTag .strike &&
          (ctx.playerId == some card.ownerId || dealer.any (fun d => ctx.ownerId == some d.id))) then
        damage
      else Dec.zero }

private def vitruvianMinionBehavior : HookBehavior :=
  let multiplier := fun (ctx : ListenerCtx) (source : Option CardInstance) =>
    if source.any (fun card => ctx.playerId == some card.ownerId && card.hasTag .minion) then Dec.ofNat 2
    else Dec.one
  { modifyDamageMultiplicative := fun ctx _ _ _ _ source => multiplier ctx source
    modifyBlockMultiplicative := fun ctx _ _ _ source => multiplier ctx source }

def poisonBehavior : HookBehavior :=
  { HookBehavior.neutral with
    afterSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power oid instId _ =>
          if participants.contains oid && ctx.amount > 0 then
            [.triggerPoison oid instId]
          else []
      | _ => [] }

private def poisonEnemyEffects (cs : CombatState) (giver : CreatureId) (amount : Int) : List HookEffect :=
  cs.hittableEnemies.map fun enemy =>
    .applyPowerById enemy.id (ModelId.mkPower "POISON_POWER") amount .debuff false (some giver)

private def noxiousFumesBehavior : HookBehavior :=
  { afterSideTurnStart := fun ctx cs _ participants =>
      match ctx.ownerId with
      | some owner => if participants.contains owner then poisonEnemyEffects cs owner ctx.amount else []
      | none => [] }

private def poisonPoweredHitBehavior (expiresOnOppositeSide : Bool) : HookBehavior :=
  { afterDamageGiven := fun ctx _ result dealer _ => do
      let owner ← ctx.ownerId
      if dealer == some owner && result.props.isPoweredAttack && result.unblockedDamage > 0 then
        some (.applyDebuff (ModelId.mkPower "POISON_POWER") (Dec.ofInt ctx.amount) owner)
      else none
    afterSideTurnEnd := fun ctx cs side _ =>
      if !expiresOnOppositeSide then []
      else match ctx.ref with
        | .power owner instId _ =>
            if (cs.findCreature owner).any (·.side != side) then [.removePower owner instId] else []
        | _ => [] }

private def sneckoSkullBehavior : HookBehavior :=
  { modifyPowerAmountGivenAdditive := fun ctx power giver _ _ =>
      if power.modelId == ModelId.mkPower "POISON_POWER" && giver.any (fun c => ctx.ownerId == some c.id)
      then Dec.one else Dec.zero }

def doomBehavior : HookBehavior :=
  { HookBehavior.neutral with
    beforeSideTurnEnd := fun _ _ side _ =>
      if side == .enemy then [.doomKillSide .enemy] else [] }

def thornsBehavior : HookBehavior :=
  { HookBehavior.neutral with
    beforeDamageReceived := fun ctx _ target _ props dealer =>
      match ctx.ownerId, dealer with
      | some oid, some d =>
          if target.id == oid && props.isPoweredAttack && ctx.amount > 0 then
            [.dealDamage (some oid) d.id (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | _, _ => [] }

def platingBehavior : HookBehavior :=
  { HookBehavior.neutral with
    beforeSideTurnEndEarly := fun ctx _ _ participants =>
      match ctx.ownerId with
      | some oid =>
          if participants.contains oid && ctx.amount > 0 then
            [.gainBlock oid (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | none => []
    afterSideTurnStart := fun ctx cs _ participants =>
      match ctx.ref with
      | .power oid instId _ =>
          if !participants.contains oid then []
          else
            match cs.findCreature oid with
            | none => []
            | some owner =>
                let skipPlayerTurn1 :=
                  match (owner.playerId.bind cs.findPlayer).bind (·.combatState) with
                  | some pcs => pcs.turnNumber == 1
                  | none     => false
                let skipEnemyRound1 := owner.side == .enemy && cs.roundNumber == 1
                if skipPlayerTurn1 || skipEnemyRound1 then []
                else
                  let decr : Int :=
                    if owner.side == .enemy then -(max 1 cs.players.length : Int) else -1
                  [.modifyPowerAmount oid instId decr]
      | _ => [] }

def ritualBehavior : HookBehavior :=
  { HookBehavior.neutral with
    afterSideTurnEnd := fun ctx cs _ participants =>
      match ctx.ref with
      | .power oid instId _ =>
          if !participants.contains oid then []
          else
            let skipped :=
              (cs.findCreature oid |>.bind (·.powers.find? (·.instanceId == instId))).map
                (·.skipNextDurationTick) |>.getD false
            if skipped then [.clearSkipDurationTick oid instId]
            else if ctx.amount > 0 then
              [.applyPowerById oid (ModelId.mkPower "STRENGTH_POWER") ctx.amount .buff true]
            else []
      | _ => [] }

private def relicHandDrawBonus (bonus : Int) (maxTurn : Option Nat := none) : HookBehavior :=
  { modifyHandDraw := fun ctx player count =>
      if ctx.playerId == some player.playerId &&
          (match maxTurn with
           | none => true
           | some n => player.combatState.any (·.turnNumber ≤ n)) then
        count.add (Dec.ofInt bonus)
      else count }

private def sneckoEyeBehavior (bonus : Int) : HookBehavior :=
  { relicHandDrawBonus bonus with
    beforeCombatStart := fun ctx _ =>
      ctx.ownerId.elim [] fun owner =>
        [.applyPowerById owner (ModelId.mkPower "CONFUSED_POWER") 1 .debuff (stackType := .single)] }

private def pocketwatchBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      if cs.isInProgress && ctx.playerId == some card.ownerId then
        [.setRelicCounter card.ownerId ctx.ref.modelId (ctx.amount.toNat + 1)]
      else []
    beforeSideTurnStart := fun ctx _ _ participants =>
      if ctx.ownerId.any participants.contains then
        ctx.playerId.elim [] fun pid => [.setPocketwatchCounts pid 0 ctx.amount.toNat]
      else []
    modifyHandDraw := fun ctx player count =>
      if ctx.playerId == some player.playerId && ctx.pocketwatchPlayedLastTurn ≤ 3 &&
          player.combatState.any (·.turnNumber > 1) then count.add (Dec.ofNat 3)
      else count
    afterCombatEnd := fun ctx _ =>
      ctx.playerId.elim [] fun pid => [.setPocketwatchCounts pid 0 0] }

private def automationBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx cs card _ =>
      match ctx.ref, cs.findPlayer card.ownerId with
      | .power owner iid _, some player =>
          if player.creatureId != owner then []
          else
            let left := ctx.drawsUntilTrigger.getD 10 - 1
            if left == 0 then
              [.setDrawsUntilTrigger owner iid (some 0), .gainEnergy player.playerId ctx.amount.toNat,
               .setDrawsUntilTrigger owner iid none]
            else [.setDrawsUntilTrigger owner iid (some left)]
      | _, _ => [] }

private def cacophonyBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx _ _ _ =>
      match ctx.ref with
      | .power owner iid _ =>
          let left := ctx.drawsUntilTrigger.getD 33 - 1
          if left == 0 then
            [.setDrawsUntilTrigger owner iid none,
             .damageRandomEnemy (some owner) (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else [.setDrawsUntilTrigger owner iid (some left)]
      | _ => [] }

private def confusedBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx cs card _ =>
      if card.energyCost.canonical ≥ 0 &&
          (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then
        [.randomizeDrawnCardCost card.ownerId card.instanceId]
      else [] }

private def panacheBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      match ctx.ref, cs.findPlayer card.ownerId with
      | .power owner iid _, some player =>
          if player.creatureId != owner then []
          else match ctx.playsUntilTrigger with
            | none => [.setPlaysUntilTrigger owner iid 5]
            | some n =>
                let remaining := n - 1
                if remaining == 0 then
                  [.setPlaysUntilTrigger owner iid 0,
                   .damageEnemies owner (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered,
                   .setPlaysUntilTrigger owner iid 5]
                else [.setPlaysUntilTrigger owner iid remaining]
      | _, _ => []
    afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner iid _ =>
          if ctx.playsUntilTrigger.isSome && participants.contains owner then
            [.setPlaysUntilTrigger owner iid 5]
          else []
      | _ => [] }

private def witheringPresenceBehavior : HookBehavior :=
  { afterCardPlayedPile := fun ctx cs card _ =>
      match ctx.ref, cs.findPlayer card.ownerId, ctx.playsUntilTrigger with
      | .power owner id _, some player, some left =>
          if ctx.targetId != some player.creatureId then []
          else if left ≤ 1 then
            [.run (.setPlaysUntilTrigger owner id 0), .generateInHand player.playerId "WITHER",
             .run (.setPlaysUntilTrigger owner id 6)]
          else [.run (.setPlaysUntilTrigger owner id (left - 1))]
      | _, _, _ => [] }

private def aeonglassBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card _ =>
      if card.modelId == ModelId.mkCard "WITHER" && ctx.escalation > 0 then
        [.addCombatCardDamage card.ownerId card.instanceId (Dec.ofNat (3 * ctx.escalation))]
      else [] }

private def resetRelicCount (ctx : ListenerCtx) : List HookEffect :=
  ctx.playerId.elim [] fun pid => [.setRelicCounter pid ctx.ref.modelId 0]

private def resetParticipatingRelicCount (ctx : ListenerCtx) (participants : List CreatureId) :
    List HookEffect :=
  if ctx.ownerId.any participants.contains then resetRelicCount ctx else []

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
  { beforeSideTurnEnd := fun ctx cs _ participants =>
      match ctx.playerId, ctx.ownerId with
      | some pid, some owner =>
          if participants.contains owner && !cs.finishedCardTypeThisTurn pid .attack then
            [.gainBlock owner (Dec.ofNat 4) BlockProps.nonCardUnpowered]
          else []
      | _, _ => [] }

private def limitedReplayPower (qualifies : CardInstance → Bool) (expires : Bool := true) : HookBehavior :=
  { modifyCardPlayCount := fun ctx cs card _ _ count =>
      if (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) && qualifies card then
        count + 1 else count
    afterModifyingCardPlayCount := fun ctx _ =>
      match ctx.ref with
      | .power owner iid _ => [.modifyPowerAmount owner iid (-1)]
      | _ => []
    afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner iid _ => if expires && participants.contains owner then [.removePower owner iid] else []
      | _ => [] }

private def echoFormBehavior : HookBehavior :=
  { modifyCardPlayCount := fun ctx cs card _ _ count =>
      if !(cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then count
      else
        let started := cs.history.countP fun
          | .cardPlayStarted turn play _ =>
              play.playerId == card.ownerId && play.playIndex == 0 && cs.matchesTurnStamp turn
          | _ => false
        if started < ctx.amount.toNat then count + 1 else count }

private def tagTeamReplayBehavior : HookBehavior :=
  { modifyCardPlayCount := fun ctx cs card targetType play count =>
      match ctx.ref with
      | .power owner iid _ =>
          if card.cardType != .attack ||
              (targetType != .allEnemies && (targetType != .anyEnemy || play.targetId != some owner)) then count
          else
            let power := (cs.findCreature owner).bind fun c => c.powers.find? (·.instanceId == iid)
            let applier := power.bind (·.applierId)
            if (cs.findPlayer card.ownerId).any (fun p => applier == some p.creatureId) then count
            else count + ctx.amount
      | _ => count
    afterModifyingCardPlayCount := fun ctx _ =>
      match ctx.ref with
      | .power owner iid _ => [.removePower owner iid]
      | _ => [] }

private def throwingAxeBehavior : HookBehavior :=
  { modifyCardPlayCount := fun ctx _ card _ _ count =>
      if ctx.amount ≤ 0 && ctx.playerId == some card.ownerId then count + 1 else count
    afterModifyingCardPlayCount := fun ctx card => [.setRelicCounter card.ownerId ctx.ref.modelId 1]
    afterCombatRoomEntered := fun ctx _ => resetRelicCount ctx
    afterCombatEnd := fun ctx _ => resetRelicCount ctx }

/-- `RingOfTheSnake` and `BagOfPreparation` both modify only their owner's first hand draw. -/
def openingHandRelicBehavior : HookBehavior :=
  relicHandDrawBonus 2 (some 1)

/-- The owner cannot draw from ordinary effects on their own side's turn. -/
def fiddleBehavior (cs : CombatState) : HookBehavior :=
  { relicHandDrawBonus 2 with
    shouldDraw := fun ctx player fromHandDraw =>
      fromHandDraw || ctx.playerId != some player.playerId ||
        !(cs.findCreature player.creatureId).any (·.side == cs.currentSide) }

private def chemicalXBehavior : HookBehavior :=
  { modifyXValue := fun ctx card value =>
      if ctx.playerId == some card.ownerId then value + 2 else value }

def iceCreamBehavior : HookBehavior :=
  { shouldPlayerResetEnergy := fun ctx player =>
      ctx.playerId != some player.playerId ||
        !player.combatState.any (·.turnNumber != 1) }

def runicPyramidBehavior : HookBehavior :=
  { shouldFlush := fun ctx player => ctx.playerId != some player.playerId }

private def ownerSideStartRelic (effect : Player → List HookEffect) (firstOnly : Bool := false) : HookBehavior :=
  { afterSideTurnStart := fun ctx cs _ participants =>
      match ctx.playerId.bind cs.findPlayer with
      | some p =>
          if participants.contains p.creatureId && p.combatState.any (fun pcs => !firstOnly || pcs.turnNumber ≤ 1) then
            effect p
          else []
      | none => [] }

private def openingRelicEffect (effect : PlayerId → HookEffect) : HookBehavior :=
  ownerSideStartRelic (fun p => [effect p.playerId]) true

/-- The two Orichalcums sample Block before Plating, then consume that sample in the normal phase. -/
def orichalcumBehavior (block : Nat) : HookBehavior :=
  { beforeSideTurnEndVeryEarly := fun ctx cs _ participants =>
      match ctx.playerId, ctx.ownerId.bind cs.findCreature with
      | some pid, some owner =>
          if participants.contains owner.id && owner.block == 0 then [.setRelicCounter pid ctx.ref.modelId 1] else []
      | _, _ => []
    beforeSideTurnEnd := fun ctx _ _ _ =>
      match ctx.playerId, ctx.ownerId with
      | some pid, some owner =>
          if ctx.amount == 1 then
            [.setRelicCounter pid ctx.ref.modelId 0, .gainBlock owner (Dec.ofNat block) BlockProps.nonCardUnpowered]
          else []
      | _, _ => []
    beforeSideTurnStart := fun ctx _ _ participants =>
      match ctx.playerId, ctx.ownerId with
      | some pid, some owner =>
          if ctx.amount == 1 && participants.contains owner then [.setRelicCounter pid ctx.ref.modelId 0] else []
      | _, _ => [] }

private def endHandRelic (effect : CreatureId → Nat → List HookEffect) : HookBehavior :=
  { beforeSideTurnEnd := fun ctx cs _ participants =>
      match ctx.playerId.bind cs.findPlayer with
      | some owner =>
          if participants.contains owner.creatureId then
            owner.combatState.elim [] (fun pcs => effect owner.creatureId pcs.piles.hand.length)
          else []
      | none => [] }

private def lunarPastryBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.playerId, ctx.ownerId with
      | some pid, some owner => if participants.contains owner then [.gainStars pid 1] else []
      | _, _ => [] }

private def parryingShieldBehavior : HookBehavior :=
  { afterSideTurnEnd := fun ctx cs _ participants =>
      match ctx.ownerId.bind cs.findCreature with
      | some owner =>
          if participants.contains owner.id && owner.block ≥ 10 then
            [.damageRandomEnemy (some owner.id) (Dec.ofNat 6) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

/-- The signed Focus modifier itself, before later listeners such as Infused Core. -/
def focusOrbValue (amount : Int) (value : Dec) : Dec :=
  Dec.maxZero (Dec.add value (Dec.ofInt amount))

private def focusBehavior : HookBehavior :=
  { modifyOrbValue := fun ctx p _ value =>
      if ctx.ownerId == some p.creatureId then focusOrbValue ctx.amount value else value }

private def infusedCoreBehavior : HookBehavior :=
  { openingRelicEffect (fun pid => .channelOrb pid .lightning 3) with
    modifyOrbValue := fun ctx p kind value =>
      if ctx.playerId == some p.playerId && kind == .lightning then value.add Dec.one else value }

private def thunderBehavior : HookBehavior :=
  { afterOrbEvokedDamage := fun ctx cs player orb targets =>
      if ctx.ownerId == some player.creatureId && orb.kind == .lightning then
        let alive := targets.filter fun id => (cs.findCreature id).any Creature.isAlive
        if alive.isEmpty then none else some (player.creatureId, alive, Dec.ofInt ctx.amount)
      else none }

private def goldPlatedCablesBehavior : HookBehavior :=
  { modifyOrbPassiveTriggerCount := fun ctx player orb count =>
      if ctx.playerId == some player.playerId &&
          player.combatState.any (fun pcs => pcs.orbQueue.orbs.head?.any (·.instanceId == orb.instanceId)) then count + 1
      else count }

private def noEnergyGainBehavior : HookBehavior :=
  { modifyEnergyGain := fun ctx p amount => if ctx.ownerId == some p.creatureId then Dec.zero else amount
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power oid instId _ => if participants.contains oid then [.removePower oid instId] else []
      | _ => [] }

private def noDrawBehavior : HookBehavior :=
  { shouldDraw := fun ctx p fromHandDraw => fromHandDraw || ctx.ownerId != some p.creatureId
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power oid instId _ => if participants.contains oid then [.removePower oid instId] else []
      | _ => [] }

private def addPowerAmountForOwner (ctx : ListenerCtx) (player : Player) (amount : Dec) : Dec :=
  if ctx.ownerId == some player.creatureId then amount.add (Dec.ofInt ctx.amount) else amount

def machineLearningBehavior : HookBehavior :=
  { modifyHandDraw := addPowerAmountForOwner }

private def drawCardsNextTurnBehavior : HookBehavior :=
  { modifyHandDraw := fun ctx player count =>
      if ctx.amountOnTurnStart == 0 then count else addPowerAmountForOwner ctx player count
    afterModifyingHandDraw := fun ctx _ =>
      match ctx.ref with
      | .power owner instanceId _ => [.removePower owner instanceId]
      | _ => [] }

private def clarityBehavior : HookBehavior :=
  { modifyHandDraw := fun ctx player count =>
      if ctx.ownerId == some player.creatureId then count.add Dec.one else count
    afterSideTurnStart := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instanceId _ =>
          if participants.contains owner then [.modifyPowerAmount owner instanceId (-1)] else []
      | _ => [] }

private def summonNextTurnBehavior : HookBehavior :=
  { afterPlayerTurnStart := fun ctx _ player => pure <|
      match ctx.ref with
      | .power owner instanceId _ =>
          if owner == player.creatureId && ctx.amountOnTurnStart != 0 then
            [.summonOsty player.playerId (Dec.ofInt ctx.amount), .removePower owner instanceId]
          else []
      | _ => [] }

private def hibernateBehavior : HookBehavior :=
  { afterPlayerTurnStart := fun ctx _ player => pure <|
      match ctx.ref with
      | .power owner instanceId _ =>
          if owner == player.creatureId then [.modifyPowerAmount owner instanceId (-1)] else []
      | _ => [] }

def loopBehavior : HookBehavior :=
  { afterPlayerTurnStart := fun ctx _ player => pure <|
      if ctx.ownerId == some player.creatureId && ctx.amount > 0 then
        [.activateFirstOrbPassives player.playerId ctx.amount.toNat]
      else [] }

theorem loopBehavior_ignores_other_player (ctx : ListenerCtx) (player : Player)
    (other : ctx.ownerId ≠ some player.creatureId) :
    loopBehavior.afterPlayerTurnStart ctx {} player = .ok [] := by
  simp [loopBehavior, other]
  rfl

private def emotionChipBehavior : HookBehavior :=
  { afterPlayerTurnStart := fun ctx cs player => do
      if ctx.playerId != some player.playerId ||
          !player.combatState.any (fun pcs => !pcs.orbQueue.orbs.isEmpty) then return []
      let some trigger := cs.receivedNonFullyBlockedDamageLastTurn player |
        throw s!"missing previous player turn damage history for Emotion Chip (player {player.playerId})"
      return if trigger then [.activateCountedOrbQueue player.playerId] else [] }

def sentryModeBehavior : HookBehavior :=
  { beforeHandDraw := fun ctx player =>
      if ctx.ownerId == some player.creatureId && ctx.amount > 0 then
        [.generate "SWEEPING_GAZE" ctx.amount.toNat]
      else [] }

theorem sentryMode_ignores_other_player (ctx : ListenerCtx) (player : Player)
    (other : ctx.ownerId ≠ some player.creatureId) :
    sentryModeBehavior.beforeHandDraw ctx player = [] := by
  simp [sentryModeBehavior, other]

private def openingHandGeneration (effect : BeforeHandDrawEffect) (includeTurnZero : Bool := false) : HookBehavior :=
  { beforeHandDraw := fun ctx player =>
      if ctx.ownerId == some player.creatureId &&
          player.combatState.any (fun pcs => pcs.turnNumber == 1 || (includeTurnZero && pcs.turnNumber == 0)) then
        [effect]
      else [] }

def blessedAntlerBehavior : HookBehavior :=
  { openingHandGeneration (.generateBatch [("DAZED", 3)] .draw .random) with
    modifyMaxEnergy := fun ctx player amount =>
      if ctx.ownerId == some player.creatureId then amount.add Dec.one else amount }

theorem blessedAntler_ignores_other_player (ctx : ListenerCtx) (player : Player) (amount : Dec)
    (other : ctx.ownerId ≠ some player.creatureId) :
    blessedAntlerBehavior.modifyMaxEnergy ctx player amount = amount ∧
      blessedAntlerBehavior.beforeHandDraw ctx player = [] := by
  simp [blessedAntlerBehavior, openingHandGeneration, other]

private def openingTurnHeal (amount : Nat) : HookBehavior :=
  { afterPlayerTurnStartLate := fun ctx _ player => pure <|
      if ctx.ownerId == some player.creatureId && player.combatState.any (·.turnNumber <= 1) then
        [.heal player.creatureId (Dec.ofNat amount)]
      else [] }

private def healOnVictory (amount : Nat) : HookBehavior :=
  { afterCombatVictory := fun ctx cs =>
      match ctx.ownerId.bind cs.findCreature with
      | some owner => if owner.isAlive then [.heal owner.id (Dec.ofNat amount)] else []
      | none => [] }

private def meatOnTheBoneBehavior : HookBehavior :=
  { afterCombatVictoryEarly := fun ctx cs =>
      match ctx.ownerId.bind cs.findCreature with
      | some owner =>
          if owner.isAlive && owner.currentHp <= owner.maxHp / 2 then [.heal owner.id (Dec.ofNat 12)]
          else []
      | none => [] }

private def selfFormingClayBehavior : HookBehavior :=
  { afterDamageReceived := fun ctx cs result _ _ =>
      if cs.isInProgress && ctx.ownerId == some result.receiverId && result.unblockedDamage > 0 then
        [.applyBuff (ModelId.mkPower "SELF_FORMING_CLAY_POWER") (Dec.ofNat 3)]
      else [] }

/-- Within combat, only the owner's actual, blockable HP loss spoils the reward. -/
private def lavaLampBehavior : HookBehavior :=
  { afterCombatRoomEntered := fun ctx _ => resetRelicCount ctx
    afterDamageReceived := fun ctx _ result _ _ =>
      if ctx.ownerId == some result.receiverId && result.unblockedDamage > 0 &&
          !result.props.unblockable && ctx.amount != 1 then
        ctx.playerId.elim [] (fun pid => [.setRelicCounter pid ctx.ref.modelId 1])
      else [] }

private def demonTongueBehavior : HookBehavior :=
  { beforeSideTurnStart := fun ctx _ _ participants => resetParticipatingRelicCount ctx participants
    afterDamageReceived := fun ctx cs result _ _ =>
      if ctx.amount ≤ 0 && result.unblockedDamage > 0 && ctx.ownerId == some result.receiverId &&
          (cs.findCreature result.receiverId).any (·.side == cs.currentSide) then
        ctx.playerId.elim [] fun pid =>
          [.setRelicCounter pid ctx.ref.modelId 1, .healReceiver result.unblockedDamage]
      else [] }

private def beatingRemnantBehavior : HookBehavior :=
  { beforeSideTurnStart := fun ctx _ _ participants => resetParticipatingRelicCount ctx participants
    modifyHpLostAfterOsty := fun ctx cs target amount _ _ _ =>
      if cs.isInProgress && ctx.ownerId == some target.id then
        Dec.min amount (Dec.sub (Dec.ofNat 20) (Dec.ofNat ctx.amount.toNat))
      else amount
    afterDamageReceived := fun ctx cs result _ _ =>
      if cs.isInProgress && ctx.ownerId == some result.receiverId && result.unblockedDamage > 0 then
        ctx.playerId.elim [] fun pid =>
          [.setRelicCounter pid ctx.ref.modelId (Int.ofNat (ctx.amount.toNat + result.unblockedDamage))]
      else [] }

private def slipperyBehavior : HookBehavior :=
  { modifyHpLostAfterOsty := fun ctx _ target amount _ _ _ =>
      if ctx.ownerId == some target.id then Dec.min amount Dec.one else amount
  , afterDamageReceived := fun ctx _ result _ _ =>
      match ctx.ref with
      | .power owner instId _ =>
          if owner == result.receiverId && result.unblockedDamage > 0 then [.decrementPower instId]
          else []
      | _ => [] }

def demesneBehavior : HookBehavior :=
  { modifyHandDraw := addPowerAmountForOwner
  , modifyMaxEnergy := addPowerAmountForOwner }

def pyreBehavior : HookBehavior :=
  { modifyMaxEnergy := addPowerAmountForOwner }

def spinnerBehavior : HookBehavior :=
  { afterEnergyReset := fun ctx player =>
      if ctx.ownerId == some player.creatureId && ctx.amount > 0 then
        [.channelOrb player.playerId .glass ctx.amount.toNat]
      else [] }

private def afterOwnerEnergyReset
    (effects : CreatureId → PowerInstanceId → Nat → PlayerId → List HookEffect) : HookBehavior :=
  { afterEnergyReset := fun ctx player =>
      match ctx.ref with
      | .power owner instanceId _ =>
          if owner == player.creatureId then effects owner instanceId ctx.amount.toNat player.playerId else []
      | _ => [] }

private def blackHoleBehavior : HookBehavior :=
  { afterStarsGainedDamage := fun ctx player amount =>
      if amount > 0 && ctx.ownerId == some player.creatureId then
        some (player.creatureId, Dec.ofInt ctx.amount)
      else none
  , afterCardPlayed := fun ctx cs card play =>
      match ctx.ownerId with
      | some owner =>
          if play.starsSpent > 0 && play.playIndex + 1 == play.playCount &&
              (cs.findPlayer card.ownerId).any (·.creatureId == owner) then
            [.damageEnemies owner (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

private def childOfTheStarsBehavior : HookBehavior :=
  { afterStarsSpent := fun ctx player amount =>
      if amount > 0 && ctx.ownerId == some player.creatureId then
        [.gainBlock player.creatureId (Dec.ofInt (ctx.amount * Int.ofNat amount)) BlockProps.nonCardUnpowered]
      else [] }

private def afterimageBehavior : HookBehavior :=
  { captureBeforeCardPlayed := fun ctx cs card =>
      if (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then some ctx.amount else none
  , afterCardPlayed := fun ctx _ _ play =>
      match ctx.ref with
      | .power owner id _ =>
          match play.capturedPowerAmounts.find? (·.1 == id) with
          | some (_, amount) => if amount > 0 then [.gainBlock owner (Dec.ofInt amount) BlockProps.nonCardUnpowered] else []
          | none => []
      | _ => [] }

def stretchPowerId : ModelId := ModelId.mkPower "STRETCH_POWER"

def stretchMatchesPlay (bound : StretchPlay) (play : CardPlay) : Bool :=
  bound.cardId == play.cardId && bound.playIndex == play.playIndex

def setStretchPlay (cs : CombatState) (owner : CreatureId) (id : PowerInstanceId)
    (play : Option StretchPlay) : CombatState :=
  cs.updateCreature owner fun c =>
    { c with powers := c.powers.map fun p => if p.instanceId == id then { p with stretchPlay := play } else p }

private def qualifiesForStretch (card : CardInstance) : Bool :=
  card.gainsBlock || card.enchantment.any (·.onPlayBlock.isSome)

private def stretchBehavior (cs : CombatState) : HookBehavior :=
  { beforeCardPlayed := fun ctx state card play =>
      match ctx.ref with
      | .power owner id _ =>
          if ctx.stretchPlay.isNone && qualifiesForStretch card &&
              (state.findPlayer play.playerId).any (·.creatureId == owner) then
            [.setStretchPlay owner id (some ⟨play.cardId, play.playIndex, ctx.amount, false⟩)]
          else []
      | _ => []
    modifyBlockAdditive := fun ctx _ _ props source play =>
      if !props.isPoweredCardOrMonsterMoveBlock then Dec.zero else
      match source with
      | none => Dec.zero
      | some card =>
          let owner := (cs.findPlayer card.ownerId).map (·.creatureId)
          if owner != ctx.ownerId then Dec.zero else
          let eligible := match play, ctx.stretchPlay with
            | none, none => qualifiesForStretch card
            | some active, some bound => stretchMatchesPlay bound active && active.playerId == card.ownerId
            | _, _ => false
          if eligible then Dec.ofInt ctx.amount else Dec.zero
    afterCardPlayed := fun ctx _ _ play =>
      match ctx.ref, ctx.stretchPlay with
      | .power owner id _, some bound =>
          if !stretchMatchesPlay bound play then [] else
          let clear := HookEffect.setStretchPlay owner id none
          if bound.used then [clear, .modifyPowerAmount owner id (-bound.startedAmount)] else [clear]
      | _, _ => [] }

private def enrageBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx _ card _ =>
      match ctx.ownerId with
      | some owner =>
          if card.cardType == .skill then
            [.applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") ctx.amount .buff true]
          else []
      | none => [] }

private def masterPlannerBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      if card.cardType == .skill && !card.hasKeyword .sly &&
          (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then
        [.addCardKeyword card.ownerId card.instanceId .sly]
      else [] }

private def sneakyBehavior : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      match ctx.ownerId, cs.findPlayer card.ownerId with
      | some owner, some player =>
          if player.creatureId != owner && card.cardType == .attack then
            [.gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | _, _ => [] }

private def afterOwnerSoul (effect : ListenerCtx → PlayerId → HookEffect) : HookBehavior :=
  { afterCardPlayed := fun ctx cs card _ =>
      if card.modelId == ModelId.mkCard "SOUL" &&
          (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) then
        [effect ctx card.ownerId]
      else [] }

private def returnFromDefaultDiscard (pile : PileType) (position : CardPilePosition) : HookBehavior :=
  { getCardPlayResultLocation := fun _ play =>
      if play.resultPile == .discard then { play with resultPile := pile, resultPosition := position } else play }

private def trickShotBehavior : HookBehavior :=
  { getCardPlayResultLocation := fun cs play =>
      if play.resultPile == .discard &&
          ((cs.findPlayer play.playerId).bind (·.combatState)).any (·.arrows.any ArrowSlot.isAvailable) then
        { play with resultPile := .hand }
      else play }

private def reboundBehavior : HookBehavior :=
  { modifyCardPlayResultLocation := fun ctx player _ play =>
      if ctx.ownerId == some player.creatureId && play.resultPile == .discard then (.draw, .top)
      else (play.resultPile, play.resultPosition)
  , afterModifyingCardPlayResultLocation := fun ctx =>
      match ctx.ref with
      | .power owner instId _ => [.modifyPowerAmount owner instId (-1)]
      | _ => []
  , afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ => if participants.contains owner then [.removePower owner instId] else []
      | _ => [] }

private def corruptionBehavior (cs : CombatState) : HookBehavior :=
  { modifyEnergyCostInCombatLate := fun ctx card amount =>
      if card.cardType == .skill && (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId)
      then Dec.zero else amount
  , modifyCardPlayResultLocation := fun ctx player card play =>
      if ctx.ownerId == some player.creatureId && card.cardType == .skill then (.exhaust, play.resultPosition)
      else (play.resultPile, play.resultPosition) }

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
          if owner.playerId.any (fun pid => Sts2Model.Mechanics.playedTagThisTurn cs pid .ki) then
            [.applyPowerById owner.id Sts2Model.Mechanics.freeCardPowerId ctx.amount]
          else []
      | none => [] }

private def arsenalBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx _ creator =>
      match creator with
      | some p =>
          if ctx.ownerId == some p.creatureId then
            [.applyPowerById p.creatureId (ModelId.mkPower "STRENGTH_POWER") ctx.amount .buff true]
          else []
      | none => [] }

private def ownSideDiscardRelic (effect : CreatureId → HookEffect) : HookBehavior :=
  { afterCardDiscarded := fun ctx state card =>
      match ctx.ownerId.bind state.findCreature with
      | some owner =>
          if ctx.playerId == some card.ownerId && owner.side == state.currentSide then [effect owner.id] else []
      | none => [] }

private def pillarOfCreationBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx _ creator =>
      match creator with
      | some p =>
          if ctx.ownerId == some p.creatureId then
            [.gainBlock p.creatureId (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | none => [] }

private def statusGenerationDamageBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card creator =>
      match creator with
      | some p =>
          if card.cardType == .status && ctx.ownerId == some p.creatureId then
            [.damageEnemies p.creatureId (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
          else []
      | none => [] }

private def sadnessGenerationBlockBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card creator =>
      match creator with
      | some p =>
          if card.modelId == ModelId.mkCard "SADNESS" && ctx.ownerId == some p.creatureId then
            [.gainBlock p.creatureId (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | none => [] }

private def fertilizerBehavior : HookBehavior :=
  { afterCardGenerated := fun ctx card creator =>
      match ctx.ref, creator with
      | .relic owner _, some p =>
          if owner == p.playerId && card.modelId == ModelId.mkCard "SADNESS" then
            [.applyPowerById p.creatureId (ModelId.mkPower "STRENGTH_POWER") 1 .buff true]
          else []
      | _, _ => [] }

private def resetTurnRelic (ctx : ListenerCtx) : List HookEffect :=
  match ctx.ref with
  | .relic pid mid => if ctx.amount > 0 then [.setRelicCounter pid mid 0] else []
  | _ => []

private def thumbscrewBehavior : HookBehavior :=
  { modifyAttackHitCount := fun ctx source count =>
      if count > 1 && source.any (fun card => card.cardType == .attack && ctx.playerId == some card.ownerId)
      then count + 1 else count }

private def metronomeBehavior : HookBehavior :=
  let reset := fun (ctx : ListenerCtx) =>
    match ctx.ref with
    | .relic pid mid => if ctx.amount != 0 then [.setRelicCounter pid mid 0] else []
    | _ => []
  { afterCombatRoomEntered := fun ctx _ => reset ctx
  , afterCombatEnd := fun ctx _ => reset ctx
  , afterOrbChanneledRelic := fun ctx _ pid _ =>
      if ctx.playerId != some pid then none
      else
        let counter := max ctx.amount 0 + 1
        some (counter, if counter == 7 then Dec.ofNat 30 else Dec.zero) }

private def turnLimitedRelic : HookBehavior :=
  { beforeSideTurnStart := fun ctx _ _ participants =>
      if ctx.ownerId.any participants.contains then resetTurnRelic ctx else []
  , afterCombatEnd := fun ctx _ => resetTurnRelic ctx }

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

private def voidCardBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx _ card _ =>
      match ctx.ref with
      | .card owner id _ =>
          if owner == card.ownerId && id == card.instanceId then [.loseEnergy owner 1] else []
      | _ => [] }

private def handEndSelfDamage (damage : CardInstance → Dec) (props : ValueProp) : HookBehavior :=
  { hasTurnEndInHandEffect := true
    onTurnEndInHand := fun cs card =>
      match cs.findPlayer card.ownerId with
      | none => []
      | some p => [.dealDamage (some p.creatureId) p.creatureId (damage card) props] }

private def handEndDebuff (powerId : ModelId) : HookBehavior :=
  { hasTurnEndInHandEffect := true
    onTurnEndInHand := fun cs card =>
      match cs.findPlayer card.ownerId with
      | none => []
      | some p => [.applyPowerById p.creatureId powerId 1 .debuff false none true] }

private def speedsterBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx cs card fromHandDraw =>
      if fromHandDraw then [] else
        match (cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId) with
        | some owner =>
            if ctx.ownerId == some owner.id && cs.currentSide == owner.side then
              [.damageEnemies owner.id (Dec.ofInt ctx.amount) DamageProps.nonCardUnpowered]
            else []
        | none => [] }

private def corrosiveWaveBehavior : HookBehavior :=
  { afterCardDrawn := fun ctx cs card _ =>
      match ctx.ownerId with
      | some owner =>
          if (cs.findPlayer card.ownerId).any (·.creatureId == owner) then
            poisonEnemyEffects cs owner ctx.amount
          else []
      | none => []
    afterSideTurnEnd := fun ctx _ _ participants =>
      match ctx.ref with
      | .power owner instId _ => if participants.contains owner then [.removePower owner instId] else []
      | _ => [] }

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
  let clear := fun (ctx : ListenerCtx) (pid : PlayerId) =>
    if ctx.jossPaperEtherealCount > 0 then [.setJossPaperEtherealCount pid 0] else []
  let draw := fun (pid : PlayerId) (total : Nat) =>
    if total ≥ 5 then [.draw pid (total / 5)] else []
  { afterCombatEnd := fun ctx _ => ctx.playerId.elim [] (clear ctx)
    afterCardExhausted := fun ctx _ card ethereal =>
      if ctx.playerId != some card.ownerId then []
      else if ethereal then [.setJossPaperEtherealCount card.ownerId (ctx.jossPaperEtherealCount + 1)]
      else [.setRelicCounter card.ownerId ctx.ref.modelId ((ctx.amount.toNat + 1) % 5)]
    afterCardExhaustedPile := fun ctx _ card ethereal =>
      if ethereal || ctx.playerId != some card.ownerId then [] else draw card.ownerId (ctx.amount.toNat + 1)
    afterSideTurnEnd := fun ctx _ _ participants =>
      if !owner ctx participants then []
      else ctx.playerId.elim [] fun pid =>
        let total := ctx.amount.toNat + ctx.jossPaperEtherealCount
        if ctx.jossPaperEtherealCount == 0 && ctx.amount ≥ 0 && total < 5 then []
        else clear ctx pid ++ [.setRelicCounter pid ctx.ref.modelId (total % 5)]
    afterSideTurnEndPile := fun ctx _ _ participants =>
      if !owner ctx participants then []
      else ctx.playerId.elim [] fun pid => draw pid (ctx.amount.toNat + ctx.jossPaperEtherealCount) }

private def forgottenSoulBehavior : HookBehavior :=
  { afterCardExhausted := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId then [.damageRandomEnemy ctx.ownerId Dec.one DamageProps.nonCardUnpowered]
      else [] }

/-- The Ethereal flag records why the card was exhausted, not its keywords. -/
private def darkEmbraceBehavior : HookBehavior :=
  { afterCardExhaustedPile := fun ctx cs card causedByEthereal =>
      match ctx.ref, cs.findPlayer card.ownerId with
      | .power owner instId _, some player =>
          if owner != player.creatureId then []
          else if causedByEthereal then
            [.setDarkEmbraceEtherealCount owner instId (ctx.darkEmbraceEtherealCount + 1)]
          else [.draw player.playerId ctx.amount.toNat]
      | _, _ => []
    afterSideTurnEndPile := fun ctx cs _ participants =>
      match ctx.ref with
      | .power owner instId _ =>
          if !participants.contains owner || ctx.darkEmbraceEtherealCount == 0 then []
          else match (cs.findCreature owner).filter Creature.isAlive |>.bind (·.playerId) with
               | none => []
               | some pid =>
                   [.draw pid (ctx.amount.toNat * ctx.darkEmbraceEtherealCount),
                    .setDarkEmbraceEtherealCount owner instId 0]
      | _ => [] }

private def feelNoPainBehavior : HookBehavior :=
  { afterCardExhausted := fun ctx cs card _ =>
      match cs.findPlayer card.ownerId with
      | some p =>
          if ctx.ownerId == some p.creatureId then
            [.gainBlock p.creatureId (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered]
          else []
      | none => [] }

private def charonsAshesBehavior : HookBehavior :=
  { afterCardExhausted := fun ctx cs card _ =>
      if ctx.playerId != some card.ownerId then []
      else cs.hittableEnemies.map fun enemy =>
        .dealDamage ctx.ownerId enemy.id (Dec.ofNat 3) DamageProps.nonCardUnpowered }

private def temporaryStatBehavior (stat : String) (sign : Int) : HookBehavior :=
  { afterSideTurnEnd := fun ctx cs side participants =>
      match ctx.ref with
      | .power owner id _ =>
          let isThorns := stat == "THORNS_POWER"
          let creature := cs.findCreature owner
          let expires := if isThorns then creature.any (·.side != side) else participants.contains owner
          if !expires then []
          else
            let base := ModelId.mkPower stat
            .removePower owner id :: (if !isThorns || creature.any (·.hasPower base) then
              [.applyPowerById owner base (-sign * ctx.amount) .buff (!isThorns)] else [])
      | _ => [] }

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
        let bound := if count == 0 then some card.instanceId else ctx.attackToDoubleCardId
        [.setRelicAttackCount card.ownerId ctx.ref.modelId count bound]
    afterCardPlayed := fun ctx _ card _ =>
      if ctx.playerId == some card.ownerId && ctx.attackToDoubleCardId == some card.instanceId then
        [.setRelicAttackCount card.ownerId ctx.ref.modelId ctx.amount none]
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
              let applies : Bool := match ctx.attackToDoubleCardId with
                | some bound => card.ownerId == pid && card.instanceId == bound
                | none =>
                    ctx.amount == 9 && !((cs.findPlayer card.ownerId).bind (·.combatState)).any
                      (fun pcs => pcs.piles.play.any (·.instanceId == card.instanceId))
              if applies then Dec.ofNat 2 else Dec.one
      | _, _, _, _ => Dec.one }

private def reptileTrinketBehavior : HookBehavior :=
  { afterPotionUsed := fun ctx cs drinker _ _ =>
      if cs.isInProgress && ctx.playerId == some drinker then
        ctx.ownerId.elim [] fun owner => [.applyPowerById owner (ModelId.mkPower "REPTILE_TRINKET_POWER") 3]
      else [] }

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
      | .power owner id _ => if participants.contains owner then [.resetYah owner id] else []
      | _ => [] }

private def whistlingArrowsBehavior : HookBehavior :=
  { afterArrowShot := fun ctx _ shooter slot _ =>
      match ctx.ref with
      | .card pid id _ => if pid == shooter.playerId && slot.isSome then [.moveDiscardCardToHand pid id] else []
      | _ => [] }

private def epicRetrievalBehavior : HookBehavior :=
  { afterArrowDislodged := fun ctx shooter applier source =>
      match ctx.ref, source with
      | .card pid id _, some card =>
          if pid == shooter.playerId && id == card.instanceId && applier == some shooter.creatureId then
            some (.gainEnergy pid (Dec.ofNat (if card.upgradeLevel > 0 then 4 else 3)))
          else none
      | _, _ => none }

private def twineBehavior : HookBehavior :=
  { afterArrowDislodged := fun ctx shooter _ _ =>
      if ctx.playerId == some shooter.playerId then
        some (.gainBlock shooter.creatureId (Dec.ofNat 4)) else none }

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

private def matchesAttackSource (ctx : ListenerCtx) (source : Option CardInstance) : Bool :=
  source.all fun card => ctx.boundAttackSource.all (· == some card.instanceId)

private def vigorBehavior : HookBehavior :=
  { modifyDamageAdditive := fun ctx _ _ props dealer source =>
      if props.isPoweredAttack && dealer.any (fun c => ctx.ownerId == some c.id) &&
          matchesAttackSource ctx source then Dec.ofInt ctx.amount else Dec.zero }

private def gigantificationBehavior (cs : CombatState) : HookBehavior :=
  { modifyDamageMultiplicative := fun ctx _ _ props _ source =>
      if props.isPoweredAttack && source.any (fun card =>
          (cs.findPlayer card.ownerId).any (fun p => ctx.ownerId == some p.creatureId) &&
            matchesAttackSource ctx source) then Dec.ofNat 3 else Dec.one }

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

private def skittishBehavior : HookBehavior :=
  { afterAttack := fun ctx _ attack =>
      match ctx.ref with
      | .power owner id _ =>
          if !ctx.skittishTriggered && attack.props.move && attack.source.isSome && attack.firstUnblocked owner then
            [.run (.setSkittishTriggered owner id true),
             .run (.gainBlock owner (Dec.ofInt ctx.amount) BlockProps.nonCardUnpowered)]
          else []
      | _ => []
    afterSideTurnEnd := fun ctx cs side _ =>
      match ctx.ref with
      | .power owner id _ =>
          if ctx.skittishTriggered && (cs.findCreature owner).any (·.side != side) then
            [.setSkittishTriggered owner id false]
          else []
      | _ => [] }

private def boneFluteBehavior : HookBehavior :=
  { afterAttack := fun ctx cs attack =>
      match ctx.ownerId, ctx.playerId with
      | some body, some pid =>
          if (cs.findCreature attack.attacker).any (fun attacker =>
              attacker.modelId == ModelId.mkMonster "OSTY" && attacker.petOwnerId == some pid) then
            [.run (.gainBlock body (Dec.ofNat 2) BlockProps.nonCardUnpowered)]
          else []
      | _, _ => [] }

private def attackPowerTriggers (ctx : ListenerCtx) (cs : CombatState) (attack : AttackResolution) : Bool :=
  ctx.ownerId == some attack.attacker && attack.props.isPoweredAttack &&
    attack.targetSide.any (fun side => (cs.findCreature attack.attacker).any (·.side != side))

private def suckBehavior : HookBehavior :=
  { afterAttack := fun ctx cs attack =>
      if !attackPowerTriggers ctx cs attack then []
      else
        let groups := attack.receiptGroups.map fun group =>
          let bodies := group.filterMap fun hit => do
            let pet ← cs.findCreature hit.receiverId
            let pid ← pet.petOwnerId
            let player ← cs.findPlayer pid
            pure player.creatureId
          if bodies.isEmpty then group else group.filter fun hit => !bodies.contains hit.receiverId
        let hits := groups.countP (·.any (·.unblockedDamage > 0))
        .replaceReceiptGroups groups :: (if hits == 0 then [] else
          [.run (.applyPowerById attack.attacker (ModelId.mkPower "STRENGTH_POWER") (ctx.amount * Int.ofNat hits) .buff true)]) }

private def painfulStabsBehavior : HookBehavior :=
  { shouldPowerBeRemovedOnDeath := fun _ _ => false
    afterAttack := fun ctx cs attack =>
      if !attackPowerTriggers ctx cs attack then []
      else
        let counts := attack.receiptGroups.foldl (fun totals group =>
          group.foldl (fun (acc : List (PlayerId × Nat)) hit =>
            match (cs.findCreature hit.receiverId).bind (·.playerId) with
            | none => acc
            | some pid =>
                let n := if hit.unblockedDamage > 0 then 1 else 0
                match acc.findIdx? (·.1 == pid) with
                | some i => acc.modify i (fun (pid, total) => (pid, total + n))
                | none => acc ++ [(pid, n)]) totals) []
        counts.filterMap fun (pid, hits) =>
          let count := ctx.amount.toNat * hits
          if count == 0 then none else some (.generate pid "WOUND" count .discard) }

private def builtinPowerBehavior (cs : CombatState) (mid : ModelId) : HookBehavior :=
  if mid == ModelId.mkPower "STRENGTH_POWER" then strengthBehavior
  else if mid == ModelId.mkPower "VIGOR_POWER" then vigorBehavior
  else if mid == ModelId.mkPower "GIGANTIFICATION_POWER" then gigantificationBehavior cs
  else if mid == ModelId.mkPower "SKITTISH_POWER" then skittishBehavior
  else if mid == ModelId.mkPower "SUCK_POWER" then suckBehavior
  else if mid == ModelId.mkPower "PAINFUL_STABS_POWER" then painfulStabsBehavior
  else if mid == ModelId.mkPower "DEXTERITY_POWER" then dexterityBehavior cs
  else if mid == ModelId.mkPower "VULNERABLE_POWER" then vulnerableBehavior cs
  else if mid == ModelId.mkPower "WEAK_POWER" then weakBehavior
  else if mid == ModelId.mkPower "SHRINK_POWER" then shrinkBehavior
  else if mid == ModelId.mkPower "FRAIL_POWER" then frailBehavior
  else if mid == ModelId.mkPower "INTANGIBLE_POWER" then intangibleBehavior
  else if mid == ModelId.mkPower "ARTIFACT_POWER" then artifactBehavior
  else if mid == ModelId.mkPower "BUFFER_POWER" then bufferBehavior
  else if mid == ModelId.mkPower "BARRICADE_POWER" then barricadeBehavior
  else if mid == ModelId.mkPower "BURROWED_POWER" then burrowedBehavior
  else if mid == ModelId.mkPower "SANDPIT_POWER" then sandpitBehavior
  else if mid == ModelId.mkPower "BLUR_POWER" then blurBehavior
  else if mid == ModelId.mkPower "POISON_POWER" then poisonBehavior
  else if mid == ModelId.mkPower "NOXIOUS_FUMES_POWER" then noxiousFumesBehavior
  else if mid == ModelId.mkPower "ENVENOM_POWER" then poisonPoweredHitBehavior false
  else if mid == ModelId.mkPower "CONCOCT_POWER" then poisonPoweredHitBehavior true
  else if mid == ModelId.mkPower "DOOM_POWER" then doomBehavior
  else if mid == ModelId.mkPower "THORNS_POWER" then thornsBehavior
  else if mid == ModelId.mkPower "PLATING_POWER" then platingBehavior
  else if mid == ModelId.mkPower "RITUAL_POWER" then ritualBehavior
  else if mid == ModelId.mkPower "MACHINE_LEARNING_POWER" then machineLearningBehavior
  else if mid == ModelId.mkPower "SENTRY_MODE_POWER" then sentryModeBehavior
  else if mid == ModelId.mkPower "SLIPPERY_POWER" then slipperyBehavior
  else if mid == ModelId.mkPower "DRAW_CARDS_NEXT_TURN_POWER" then drawCardsNextTurnBehavior
  else if mid == ModelId.mkPower "CLARITY_POWER" then clarityBehavior
  else if mid == ModelId.mkPower "SUMMON_NEXT_TURN_POWER" then summonNextTurnBehavior
  else if mid == ModelId.mkPower "HIBERNATE_POWER" then hibernateBehavior
  else if mid == ModelId.mkPower "LOOP_POWER" then loopBehavior
  else if mid == ModelId.mkPower "RETAIN_HAND_POWER" then retainHandBehavior
  else if mid == ModelId.mkPower "WELL_LAID_PLANS_POWER" then keepHandBehavior
  else if mid == ModelId.mkPower "BLOCK_NEXT_TURN_POWER" ||
      mid == ModelId.mkPower "SELF_FORMING_CLAY_POWER" then blockNextTurnBehavior
  else if mid == ModelId.mkPower "DEMESNE_POWER" then demesneBehavior
  else if mid == ModelId.mkPower "PYRE_POWER" then pyreBehavior
  else if mid == ModelId.mkPower "SPINNER_POWER" then spinnerBehavior
  else if mid == ModelId.mkPower "ENERGY_NEXT_TURN_POWER" then
    afterOwnerEnergyReset fun owner instanceId amount pid => [.gainEnergy pid amount, .removePower owner instanceId]
  else if mid == ModelId.mkPower "STAR_NEXT_TURN_POWER" then
    afterOwnerEnergyReset fun owner instanceId amount pid => [.gainStars pid amount, .removePower owner instanceId]
  else if mid == ModelId.mkPower "BLACK_HOLE_POWER" then blackHoleBehavior
  else if mid == ModelId.mkPower "DUPLICATION_POWER" then limitedReplayPower (fun _ => true)
  else if mid == ModelId.mkPower "BURST_POWER" then limitedReplayPower (·.cardType == .skill)
  else if mid == ModelId.mkPower "ONE_TWO_PUNCH_POWER" then limitedReplayPower (·.cardType == .attack)
  else if mid == ModelId.mkPower "KI_VERSE_POWER" then
    limitedReplayPower fun c => c.tags.contains .wah || c.tags.contains .cho || c.tags.contains .ki
  else if mid == ModelId.mkPower "SIGNAL_BOOST_POWER" then limitedReplayPower (·.cardType == .power) false
  else if mid == ModelId.mkPower "ECHO_FORM_POWER" then echoFormBehavior
  else if mid == ModelId.mkPower "TAG_TEAM_POWER" then tagTeamReplayBehavior
  else if mid == ModelId.mkPower "CONQUEROR_POWER" then conquerorBehavior
  else if mid == ModelId.mkPower "CHILD_OF_THE_STARS_POWER" then childOfTheStarsBehavior
  else if mid == ModelId.mkPower "AFTERIMAGE_POWER" then afterimageBehavior
  else if mid == stretchPowerId then stretchBehavior cs
  else if mid == ModelId.mkPower "ENRAGE_POWER" then enrageBehavior
  else if mid == ModelId.mkPower "MASTER_PLANNER_POWER" then masterPlannerBehavior
  else if mid == ModelId.mkPower "SNEAKY_POWER" then sneakyBehavior
  else if mid == ModelId.mkPower "SHADOW_STEP_POWER" then shadowStepBehavior
  else if mid == ModelId.mkPower "DOUBLE_DAMAGE_POWER" then doubleDamageBehavior cs
  else if mid == ModelId.mkPower "IMPALED_POWER" then impaledBehavior
  else if mid == ModelId.mkPower "COVERING_FIRE_POWER" then coveringFireBehavior
  else if mid == ModelId.mkPower "EXPLOSIVE_ARROWS_POWER" then explosiveArrowsBehavior
  else if mid == ModelId.mkPower "YAH_POWER" then yahBehavior
  else if mid == ModelId.mkPower "AIM_POWER" then aimBehavior
  else if mid == ModelId.mkPower "QUIETUS_POWER" then quietusBehavior
  else if mid == ModelId.mkPower "HONING_POWER" then arrowPercentDamageBehavior false
  else if mid == ModelId.mkPower "DISLIKE_YOU_POWER" then arrowPercentDamageBehavior true
  else if mid == ModelId.mkPower "HAUNT_POWER" then
    afterOwnerSoul fun ctx _ => .damageRandomEnemy none (Dec.ofInt ctx.amount) DamageProps.nonCardHpLoss
  else if mid == ModelId.mkPower "DEVOUR_LIFE_POWER" then
    afterOwnerSoul fun ctx pid => .summonOsty pid (Dec.ofInt ctx.amount)
  else if mid == ModelId.mkPower "REBOUND_POWER" then reboundBehavior
  else if mid == ModelId.mkPower "CORRUPTION_POWER" then corruptionBehavior cs
  else if mid == Sts2Model.Mechanics.freeCardPowerId then freeCardBehavior cs
  else if mid == Sts2Model.Mechanics.tunePowerId then tuneBehavior
  else if mid == ModelId.mkPower "RADIANCE_POWER" then
    afterOwnerEnergyReset fun owner instanceId _ pid => [.gainEnergy pid 1, .modifyPowerAmount owner instanceId (-1)]
  else if mid == ModelId.mkPower "LIGHTNING_ROD_POWER" then
    afterOwnerEnergyReset fun owner instanceId _ pid => [.channelOrb pid .lightning 1, .modifyPowerAmount owner instanceId (-1)]
  else if mid == ModelId.mkPower "ARSENAL_POWER" then arsenalBehavior
  else if mid == ModelId.mkPower "PILLAR_OF_CREATION_POWER" then pillarOfCreationBehavior
  else if mid == ModelId.mkPower "SMOKESTACK_POWER" then statusGenerationDamageBehavior
  else if mid == ModelId.mkPower "ALL_IS_WELL_POWER" then sadnessGenerationBlockBehavior
  else if mid == ModelId.mkPower "FOCUS_POWER" then focusBehavior
  else if mid == ModelId.mkPower "THUNDER_POWER" then thunderBehavior
  else if mid == ModelId.mkPower "NO_ENERGY_GAIN_POWER" then noEnergyGainBehavior
  else if mid == ModelId.mkPower "NO_DRAW_POWER" then noDrawBehavior
  else if mid == ModelId.mkPower "FEEL_NO_PAIN_POWER" then feelNoPainBehavior
  else if mid == ModelId.mkPower "DARK_EMBRACE_POWER" then darkEmbraceBehavior
  else if mid == ModelId.mkPower "SPEEDSTER_POWER" then speedsterBehavior
  else if mid == ModelId.mkPower "CORROSIVE_WAVE_POWER" then corrosiveWaveBehavior
  else if mid == ModelId.mkPower "AUTOMATION_POWER" then automationBehavior
  else if mid == ModelId.mkPower "CACOPHONY_POWER" then cacophonyBehavior
  else if mid == ModelId.mkPower "PANACHE_POWER" then panacheBehavior
  else if mid == ModelId.mkPower "WITHERING_PRESENCE_POWER" then witheringPresenceBehavior
  else if mid == ModelId.mkPower "CONFUSED_POWER" then confusedBehavior
  else if mid == ModelId.mkPower "MINION_POWER" then { shouldPowerBeRemovedOnDeath := fun _ _ => false }
  else if mid == ModelId.mkPower "ACCURACY_POWER" then accuracyBehavior
  else (Sts2Model.Catalog.temporaryPowerLink mid.entry).elim HookBehavior.neutral
    (fun (stat, sign) => temporaryStatBehavior stat sign)

private def builtinCardBehavior (cs : CombatState) (mid : ModelId) : HookBehavior :=
  if let some discount := Mechanics.melodyDiscount mid then
    { modifyEnergyCostInCombat := fun ctx card amount =>
        match ctx.ref with
        | .card owner id _ =>
            if id == card.instanceId && card.ownerId == owner && Dec.zero < amount then
              Dec.maxZero (Dec.sub amount (Dec.ofNat (discount.amount cs owner)))
            else amount
        | _ => amount }
  else if mid == ModelId.mkCard "SOVEREIGN_BLADE" || mid == ModelId.mkCard "SHIV" then
    let power := ModelId.mkPower (if mid.entry == "SHIV" then "FAN_OF_KNIVES_POWER" else "SEEKING_EDGE_POWER")
    { cardTargetType := fun cs card =>
        let owner := (cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId)
        if !card.isCanonical && owner.any (·.hasPower power) then .allEnemies else .anyEnemy }
  else if mid == ModelId.mkCard "PARTICLE_WALL" then returnFromDefaultDiscard .hand .bottom
  else if mid == ModelId.mkCard "SHINING_STRIKE" then returnFromDefaultDiscard .draw .top
  else if mid == ModelId.mkCard "TRICK_SHOT" then trickShotBehavior
  else if mid == ModelId.mkCard "VOID" then voidCardBehavior
  else if mid == ModelId.mkCard "BURN" || mid == ModelId.mkCard "DECAY" then
    handEndSelfDamage (fun _ => Dec.ofNat 2) DamageProps.cardUnpowered
  else if mid == ModelId.mkCard "INFECTION" then handEndSelfDamage (fun _ => Dec.ofNat 3) DamageProps.cardUnpowered
  else if mid == ModelId.mkCard "WITHER" then handEndSelfDamage (·.baseDamage) DamageProps.cardUnpowered
  else if mid == ModelId.mkCard "TOXIC" then handEndSelfDamage (fun _ => Dec.ofNat 5) DamageProps.cardUnpowered
  else if mid == ModelId.mkCard "BECKON" then handEndSelfDamage (fun _ => Dec.ofNat 6) DamageProps.cardHpLoss
  else if mid == ModelId.mkCard "BAD_LUCK" then handEndSelfDamage (fun _ => Dec.ofNat 13) DamageProps.cardHpLoss
  else if mid == ModelId.mkCard "DOUBT" then handEndDebuff (ModelId.mkPower "WEAK_POWER")
  else if mid == ModelId.mkCard "SHAME" then handEndDebuff (ModelId.mkPower "FRAIL_POWER")
  else if mid == ModelId.mkCard "WHISTLING_ARROWS" then whistlingArrowsBehavior
  else if mid == ModelId.mkCard "EPIC_RETRIEVAL" then epicRetrievalBehavior
  else HookBehavior.neutral

private def builtinRelicBehavior (cs : CombatState) (mid : ModelId) : HookBehavior :=
  if mid == ModelId.mkRelic "VAJRA" then combatRoomPowerRelic (ModelId.mkPower "STRENGTH_POWER") true
  else if mid == ModelId.mkRelic "ODDLY_SMOOTH_STONE" then combatRoomPowerRelic (ModelId.mkPower "DEXTERITY_POWER") true
  else if mid == ModelId.mkRelic "BRONZE_SCALES" then combatRoomPowerRelic (ModelId.mkPower "THORNS_POWER") (amount := 3)
  else if mid == ModelId.mkRelic "DATA_DISK" then combatRoomPowerRelic (ModelId.mkPower "FOCUS_POWER") true
  else if mid == ModelId.mkRelic "RINGING_TRIANGLE" then combatRoomPowerRelic (ModelId.mkPower "RETAIN_HAND_POWER")
  else if mid == ModelId.mkRelic "SELF_FORMING_CLAY" then selfFormingClayBehavior
  else if mid == ModelId.mkRelic "LAVA_LAMP" then lavaLampBehavior
  else if mid == ModelId.mkRelic "DEMON_TONGUE" then demonTongueBehavior
  else if mid == ModelId.mkRelic "BEATING_REMNANT" then beatingRemnantBehavior
  else if mid == ModelId.mkRelic "EMOTION_CHIP" then emotionChipBehavior
  else if mid == ModelId.mkRelic "HAND_DRILL" then handDrillBehavior
  else if mid == ModelId.mkRelic "TWINE" then twineBehavior
  else if mid == ModelId.mkRelic "STURDY_CLAMP" then sturdyClampBehavior
  else if mid == ModelId.mkRelic "TINGSHA" then
    ownSideDiscardRelic (fun owner => .damageRandomEnemy (some owner) (Dec.ofNat 3) DamageProps.nonCardUnpowered)
  else if mid == ModelId.mkRelic "TOUGH_BANDAGES" then
    ownSideDiscardRelic (fun owner => .gainBlock owner (Dec.ofNat 3) BlockProps.nonCardUnpowered)
  else if mid == ModelId.mkRelic "SHURIKEN" then
    turnAttackCountRelic true fun _ owner => .applyPowerById owner (ModelId.mkPower "STRENGTH_POWER") 1 .buff true
  else if mid == ModelId.mkRelic "KUNAI" then
    turnAttackCountRelic true fun _ owner => .applyPowerById owner (ModelId.mkPower "DEXTERITY_POWER") 1 .buff true
  else if mid == ModelId.mkRelic "ORNAMENTAL_FAN" then
    turnAttackCountRelic false fun _ owner => .gainBlock owner (Dec.ofNat 4) BlockProps.nonCardUnpowered
  else if mid == ModelId.mkRelic "NUNCHAKU" then
    cardCountRelic .attack 10 (fun pid _ => .gainEnergy pid 1) (countWhenStopped := true)
  else if mid == ModelId.mkRelic "KUSARIGAMA" then kusarigamaBehavior
  else if mid == ModelId.mkRelic "LETTER_OPENER" then letterOpenerBehavior
  else if mid == ModelId.mkRelic "INTIMIDATING_HELMET" then intimidatingHelmetBehavior
  else if mid == ModelId.mkRelic "IVORY_TILE" then ivoryTileBehavior
  else if mid == ModelId.mkRelic "FERTILIZER" then fertilizerBehavior
  else if mid == ModelId.mkRelic "REGALITE" then regaliteBehavior
  else if mid == ModelId.mkRelic "MINI_REGENT" then miniRegentBehavior
  else if mid == ModelId.mkRelic "GALACTIC_DUST" then galacticDustBehavior
  else if mid == ModelId.mkRelic "ANCHOR" then openingBlockRelic 10
  else if mid == ModelId.mkRelic "FAKE_ANCHOR" then openingBlockRelic 4
  else if mid == ModelId.mkRelic "BLOOD_VIAL" then openingTurnHeal 2
  else if mid == ModelId.mkRelic "FAKE_BLOOD_VIAL" then openingTurnHeal 1
  else if mid == ModelId.mkRelic "BATH_TOWEL" then openingTurnHeal 8
  else if mid == ModelId.mkRelic "NINJA_SCROLL" then
    openingHandGeneration (.generateBatch [("SHIV", 3)] (requireOngoing := true)) true
  else if mid == ModelId.mkRelic "FUNERARY_MASK" then openingHandGeneration (.generate "SOUL" 3 .draw .random)
  else if mid == ModelId.mkRelic "BLESSED_ANTLER" then blessedAntlerBehavior
  else if mid == ModelId.mkRelic "RADIANT_PEARL" then openingHandGeneration (.generateBatch [("LUMINESCE", 1)])
  else if mid == ModelId.mkRelic "BIZARRE_LAMP" then
    openingHandGeneration (.generateBatch [("JOY", 1), ("SADNESS", 1)]) true
  else if mid == ModelId.mkRelic "BURNING_BLOOD" then healOnVictory 6
  else if mid == ModelId.mkRelic "BLACK_BLOOD" then healOnVictory 12
  else if mid == ModelId.mkRelic "MEAT_ON_THE_BONE" then meatOnTheBoneBehavior
  else if mid == ModelId.mkRelic "HORN_CLEAT" then turnBlockRelic 2 14
  else if mid == ModelId.mkRelic "CAPTAINS_WHEEL" then turnBlockRelic 3 18
  else if mid == ModelId.mkRelic "BAG_OF_MARBLES" then openingEnemyDebuffRelic (ModelId.mkPower "VULNERABLE_POWER") 1
  else if mid == ModelId.mkRelic "RED_MASK" then openingEnemyDebuffRelic (ModelId.mkPower "WEAK_POWER") 1
  else if mid == ModelId.mkRelic "TWISTED_FUNNEL" then openingEnemyDebuffRelic (ModelId.mkPower "POISON_POWER") 4
  else if mid == ModelId.mkRelic "SNECKO_SKULL" then sneckoSkullBehavior
  else if mid == ModelId.mkRelic "DIAMOND_DIADEM" then ownerSideStartRelic (fun p =>
    [.gainBlock p.creatureId (Dec.ofNat 20) BlockProps.nonCardUnpowered,
      .applyPowerById p.creatureId (ModelId.mkPower "BLUR_POWER") 1 .buff false (some p.creatureId)]) true
  else if mid == ModelId.mkRelic "AKABEKO" then ownerSideStartRelic (fun p =>
    [.applyPowerById p.creatureId (ModelId.mkPower "VIGOR_POWER") 8 .buff false (some p.creatureId)]) true
  else if mid == ModelId.mkRelic "SAI" then
    ownerSideStartRelic (fun p => [.gainBlock p.creatureId (Dec.ofNat 7) BlockProps.nonCardUnpowered])
  else if mid == ModelId.mkRelic "ORICHALCUM" then orichalcumBehavior 6
  else if mid == ModelId.mkRelic "FAKE_ORICHALCUM" then orichalcumBehavior 3
  else if mid == ModelId.mkRelic "SNECKO_EYE" then sneckoEyeBehavior 2
  else if mid == ModelId.mkRelic "FAKE_SNECKO_EYE" then sneckoEyeBehavior 0
  else if mid == ModelId.mkRelic "PERMAFROST" then permafrostBehavior
  else if mid == ModelId.mkRelic "TUNING_FORK" then tuningForkBehavior
  else if mid == ModelId.mkRelic "RIPPLE_BASIN" then rippleBasinBehavior
  else if mid == ModelId.mkRelic "RAZOR_TOOTH" then
    { afterCardPlayedUpgrade := fun ctx card =>
        ctx.playerId == some card.ownerId && (card.cardType == .attack || card.cardType == .skill) }
  else if mid == ModelId.mkRelic "THROWING_AXE" then throwingAxeBehavior
  else if mid == ModelId.mkRelic "CLOAK_CLASP" then endHandRelic (fun owner count =>
    if count > 0 then [.gainBlock owner (Dec.ofNat count) BlockProps.nonCardUnpowered] else [])
  else if mid == ModelId.mkRelic "SCREAMING_FLAGON" then endHandRelic (fun owner count =>
    if count == 0 then [.damageEnemies owner (Dec.ofNat 20) DamageProps.nonCardUnpowered] else [])
  else if mid == ModelId.mkRelic "OBSIDIAN_VICE" then endHandRelic (fun owner count =>
    if count > 0 then [.damageRandomEnemy (some owner) (Dec.ofNat count) DamageProps.nonCardUnpowered] else [])
  else if mid == ModelId.mkRelic "LUNAR_PASTRY" then lunarPastryBehavior
  else if mid == ModelId.mkRelic "PARRYING_SHIELD" then parryingShieldBehavior
  else if mid == ModelId.mkRelic "BOUND_PHYLACTERY" then boundPhylacteryBehavior
  else if mid == ModelId.mkRelic "PHYLACTERY_UNBOUND" then phylacteryUnboundBehavior
  else if mid == ModelId.mkRelic "STRIKE_DUMMY" then strikeDummyBehavior (Dec.ofNat 3)
  else if mid == ModelId.mkRelic "FAKE_STRIKE_DUMMY" then strikeDummyBehavior Dec.one
  else if mid == ModelId.mkRelic "VITRUVIAN_MINION" then vitruvianMinionBehavior
  else if mid == ModelId.mkRelic "RING_OF_THE_SNAKE" || mid == ModelId.mkRelic "BAG_OF_PREPARATION" then
    openingHandRelicBehavior
  else if mid == ModelId.mkRelic "RING_OF_THE_DRAKE" then relicHandDrawBonus 2 (some 3)
  else if mid == ModelId.mkRelic "PAELS_BLOOD" then relicHandDrawBonus 1
  else if mid == ModelId.mkRelic "FIDDLE" then fiddleBehavior cs
  else if mid == ModelId.mkRelic "CHEMICAL_X" then chemicalXBehavior
  else if mid == ModelId.mkRelic "ICE_CREAM" then iceCreamBehavior
  else if mid == ModelId.mkRelic "RUNIC_PYRAMID" then runicPyramidBehavior
  else if mid == ModelId.mkRelic "LANTERN" then openingRelicEffect (fun pid => .gainEnergy pid 1)
  else if mid == ModelId.mkRelic "RUNIC_CAPACITOR" then openingRelicEffect (fun pid => .addOrbSlots pid 3)
  else if mid == ModelId.mkRelic "INFUSED_CORE" then infusedCoreBehavior
  else if mid == ModelId.mkRelic "GOLD_PLATED_CABLES" then goldPlatedCablesBehavior
  else if mid == ModelId.mkRelic "CHARONS_ASHES" then charonsAshesBehavior
  else if mid == ModelId.mkRelic "BURNING_STICKS" then burningSticksBehavior
  else if mid == ModelId.mkRelic "THE_ABACUS" then
    ownerShuffleRelic fun player => .run (.gainBlock player.creatureId (Dec.ofNat 6) BlockProps.nonCardUnpowered)
  else if mid == ModelId.mkRelic "WHITTLING_KNIFE" then
    ownerShuffleRelic fun player =>
      .run (.applyPowerById player.creatureId (ModelId.mkPower "AIM_POWER") 5 .buff false (some player.creatureId))
  else if mid == ModelId.mkRelic "BIIIG_HUG" then
    ownerShuffleRelic fun _ => .generateInDraw "SOOT" .random
  else if mid == ModelId.mkRelic "JOSS_PAPER" then jossPaperBehavior
  else if mid == ModelId.mkRelic "POCKETWATCH" then pocketwatchBehavior
  else if mid == ModelId.mkRelic "FORGOTTEN_SOUL" then forgottenSoulBehavior
  else if mid == ModelId.mkRelic "HELICAL_DART" then helicalDartBehavior
  else if mid == ModelId.mkRelic "PEN_NIB" then penNibBehavior cs
  else if mid == ModelId.mkRelic "BONE_FLUTE" then boneFluteBehavior
  else if mid == ModelId.mkRelic "REPTILE_TRINKET" then reptileTrinketBehavior
  else if mid == ModelId.mkRelic "TUNGSTEN_ROD" then tungstenRodBehavior
  else if mid == ModelId.mkRelic "METRONOME" then metronomeBehavior
  else if mid == ModelId.mkRelic "THUMBSCREW" then thumbscrewBehavior
  else HookBehavior.neutral

def builtinBehaviorRegistry (cs : CombatState) : BehaviorRegistry := fun mid =>
  if mid.category == ModelCategory.power.slug then builtinPowerBehavior cs mid
  else if mid.category == ModelCategory.card.slug then builtinCardBehavior cs mid
  else if mid.category == ModelCategory.relic.slug then builtinRelicBehavior cs mid
  else if mid == ModelId.mkMonster "AEONGLASS" then aeonglassBehavior
  else if mid == ModelId.mkEnchantment "GLAM" || mid == ModelId.mkEnchantment "VIGOROUS"
       || mid == ModelId.mkEnchantment "SWIFT" || mid == ModelId.mkEnchantment "SOWN" then
    { afterCardPlayed := fun ctx _ card _ =>
        match ctx.ref with
        | .enchantment pid cid _ =>
            if card.instanceId == cid && card.ownerId == pid && card.enchantment.any (!·.disabled) then
              [.disableCardEnchantment pid cid] else []
        | _ => [] }
  else if mid == ModelId.mkEnchantment "GOOPY" then
    { afterCardPlayed := fun ctx _ card _ =>
        match ctx.ref with
        | .enchantment pid cid _ =>
            if card.instanceId == cid && card.ownerId == pid then
              [.advanceGoopy pid cid card.deckVersionId] else []
        | _ => [] }
  else if mid == ModelId.mkEnchantment "SLUMBERING_ESSENCE" then
    { beforeFlush := fun ctx _ player =>
        match ctx.ref with
        | .enchantment pid cid _ =>
            if pid == player.playerId && player.combatState.any (fun pcs =>
                pcs.piles.hand.any (·.instanceId == cid)) then
              [.modifyCardEnergyCost pid cid ⟨-1, .relative, .onlyWhenPlayed, false⟩]
            else []
        | _ => [] }
  else HookBehavior.neutral

end Sts2Model.Hook
