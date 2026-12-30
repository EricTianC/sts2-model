/-
  Headless card, potion, and monster execution over `EffectM`,
  resumable choices, nested auto-plays, and `DamageAttribution` capture.
-/
import Sts2Model.Combat.EffectM
import Sts2Model.Hook.RunBehavior

namespace Sts2Model.Combat

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Mechanics
open Sts2Model.Multiplayer

/-- Play specification for a vanilla or mod card.
    Pre-conditions run before spending energy/stars (`spendResources`). -/
structure CardPlaySpec where
  effect              : EffectM Unit := pure ()
  requiresHistory     : CombatState → PlayerId → Bool := fun _ _ => false
  requiresFlorescence : Bool := false
  isOpaque            : Bool := false

/-- An `OnUse` program with target and applier rules for a potion. -/
structure PotionProgram where
  targetType      : TargetType
  effect          : EffectM Unit
  usage           : PotionUsage := .combatOnly
  powerFromTarget : Bool := false
  isOpaque        : Bool := false
  /-- The resolved-room API only admits potion programs validated for persistent
      pickup. A native party instead checks its live, executable inventory. -/
  verifiedResolvedPickup : Bool := false

/-- Executable monster move paired with its RNG requirements. -/
structure MonsterMove where
  moveId             : StateId
  effect             : EffectM Unit := pure ()
  requiresShuffleRng : Bool := false
  isAttackIntent     : Bool := false

/-- Monster move state machine paired with `EffectM` moves and room-entry setup. -/
structure MonsterBlueprint where
  modelId                 : ModelId
  stateMachine            : MonsterStateMachine
  moveEffects             : StateId → Option MonsterMove
  afterAddedToRoom        : EffectM Unit := pure ()
  shouldDisappearFromDoom : Bool := true

/-- Closed headless simulation environment (no UI / Godot runtime required). -/
structure EffectEnv where
  transformationPool : (inCombat multiplayer : Bool) → Player → CardInstance → Except String (List String) :=
    fun _ _ _ _ => .error "missing transformation pool"
  unlockedClasses : Player → List ModelId := fun _ => []
  multiplayerRewardCards : Player → Except String (List (String × CardRarity)) :=
    fun _ => .error "missing multiplayer reward pool"
  eligibleStartingRelic : Player → ModelId → Except String Bool :=
    fun _ _ => .error "missing starting relic eligibility"
  classRewardCards : Player → ModelId → Except String (List (String × CardRarity)) :=
    fun _ _ => .error "missing class reward pool"
  behaviorReg      : CombatState → BehaviorRegistry := fun _ _ => HookBehavior.neutral
  cardFactory      : CardFactory := fun _ _ _ => none
  upgradeSpec      : CardUpgradeLookup := fun _ => none
  combatCardPool   : CombatCardPoolKind → Player → Bool → CombatCardPoolFilter → List String :=
    fun _ _ _ _ => []
  combatPotionPool : Player → List (String × PotionRarity) := fun _ => []
  outOfCombatPotionPool : Player → List (String × PotionRarity) := fun _ => []
  cardEffect       : CardInstance → Option CardPlaySpec := fun _ => none
  potionEffect     : ModelId → Option PotionProgram := fun _ => none
  monsterBlueprint : ModelId → Option MonsterBlueprint := fun _ => none
  runRelic         : RunRelicRegistry := fun _ => RunRelicBehavior.neutral
  eventSpec        : EventRegistry := fun _ => none
  isRelicTradable  : RelicInstance → Bool := fun _ => true
  isRelicAllowedInShops : ModelId → Bool := fun _ => true
  curseModifierPool : List String := []

def EffectEnv.toEffectCtx (env : EffectEnv) (actorPid : Option PlayerId) (actorCid : CreatureId)
    (chosenTarget : Option CreatureId := none) (cardSource : Option CardInstance := none)
    (cardPlay : Option CardPlay := none) (powerApplier : Option CreatureId := none)
    (stepIdx : Nat := 0) (creatorPid : Option PlayerId := none) : EffectCtx :=
  { behaviorReg := env.behaviorReg
  , cardFactory := env.cardFactory
  , upgradeSpec := env.upgradeSpec
  , combatCardPool := env.combatCardPool
  , combatPotionPool := env.combatPotionPool
  , outOfCombatPotionPool := env.outOfCombatPotionPool
  , actorPid
  , creatorPid
  , actorCid
  , chosenTarget
  , cardSource
  , cardPlay
  , powerApplier
  , stepIdx }

/-- Synchronous projection for noninteractive effects and direct unit tests. -/
def runEffectM (env : EffectEnv) (cs : CombatState) (actorPid : Option PlayerId)
    (actorCid : CreatureId) (chosenTarget : Option CreatureId) (cardSource : Option CardInstance)
    (stepIdx : Nat) (choiceStream : ChoiceStream) (eff : EffectM Unit)
    (powerApplier : Option CreatureId := none) (cardPlay : Option CardPlay := none) :
    CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream :=
  let ctx := env.toEffectCtx actorPid actorCid chosenTarget cardSource cardPlay powerApplier stepIdx
  let st0 : EffectState := { combat := cs, stream := choiceStream }
  match EffectM.runSync ctx st0 eff with
  | .ok st' => (st'.combat, st'.history, st'.attributions, st'.stream)
  | .error _ => (cs, [], [], choiceStream)

/-- Native fresh-room setup only; do not replay on already-running combat snapshots.
    `CombatManager.AfterCreatureAdded` runs before `IsInProgress` and `BeforeCombatStart`. -/
def runMonsterRoomEntry (env : EffectEnv) (cs : CombatState) : CombatState :=
  let prepared := cs.enemies.foldl (fun state enemy =>
    let mid := (enemy.monster.map (·.modelId)).getD enemy.modelId
    match env.monsterBlueprint mid with
    | some bp =>
      let ctx := env.toEffectCtx none enemy.id none none none none 0
      match EffectM.runSync ctx { combat := state } bp.afterAddedToRoom with
      | .ok result => result.combat
      | .error msg => { state with deathEffectError := some msg }
    | none => state) { cs with isInProgress := false }
  { prepared with isInProgress := cs.isInProgress }

/-- Each pass takes a fresh snapshot. A suspension keeps the unvisited suffix,
    not a request to enumerate the listener registry again (Hook.cs:973–1017). -/
inductive AutoPass where
  | early | normal | late | post

inductive AutoPhaseStep where
  | enter (pid : PlayerId) (post : Bool)
  | snapshot (pid : PlayerId) (pass : AutoPass)
  | visit (pid : PlayerId) (pass : AutoPass) (remaining : List ListenerRef)
  | act (action : AutoPhaseAction)
  | leave (pid : PlayerId) (post : Bool)
  | beforeFlush

inductive CardTask where
  | startSegment (info : CardPlay) (source : CardInstance) (initialSpec : Option CardPlaySpec := none)
  | runEffect (ctx : EffectCtx) (eff : EffectM Unit)
  | finishEffect (info : CardPlay) (source : CardInstance)
  | finishEnchantment (info : CardPlay) (source : CardInstance)
  | autoPlay (cards : List CardInstance) (type : AutoPlayType) (forceExhaust : Bool)
      (forcedTarget : Option CreatureId := none) (upgradeBeforePlay : Bool := false)
      (skipXCapture : Bool := false)
  | afterPlay (info : CardPlay) (source : CardInstance) (listeners : List ListenerRef)
  | afterPotion (ownerPid : PlayerId) (pot : PotionInstance) (target : Option CreatureId)
  | finishEmptyHand
  | startTurn (pid : PlayerId) (baseDraw : Nat)
  | continueTurnSetup (pid : PlayerId) (baseDraw : Nat)
      (inStartChoices : Bool) (pendingEffects : List BeforeHandDrawEffect) (pendingRefs : List ListenerRef)
  | turnChoice (request : TurnStartChoiceEffect)
  | turnStep (step : CardPileHookStep)
  | finishHandDraw (pid : PlayerId) (baseDraw : Nat)
  | finishEnemyMove
  | repeatHand (action : AutoPhaseAction)
  | phase (step : AutoPhaseStep)

/-- The suspended enemy move owns its original roster tail, not a new turn. -/
inductive RoundTail where
  | flush (deferSetup : Bool)
  | enemies (remaining : List CreatureId) (deferSetup : Bool)
  deriving BEq

/-- Only the interrupted effect depends on the answer. Enclosing plays and
    unvisited listeners are already fixed when a choice pauses. -/
structure CardChoiceContinuation where
  tail : List CardTask
  effect : Option (EffectCtx × (List CardInstanceId → EffectM Unit)) := none

private def CardChoiceContinuation.resume (k : CardChoiceContinuation)
    (ids : List CardInstanceId) : List CardTask :=
  match k.effect with
  | none => k.tail
  | some (ctx, next) => .runEffect ctx (next ids) :: k.tail

/-- Suspended `CardSelectCmd` request; payment and preceding operations already ran. -/
structure PendingCardChoice where
  actionOwner : PlayerId
  chooser     : PlayerId
  choiceId    : Nat
  action      : CardChoiceAction
  candidates  : List CardInstanceId
  minimum     : Nat
  maximum     : Nat
  fuel        : Nat
  behaviorReg : CombatState → BehaviorRegistry := fun _ _ => HookBehavior.neutral
  upgradeSpec : CardUpgradeLookup := fun _ => none
  continuation : CardChoiceContinuation := { tail := [] }
  resumeRound : Option RoundTail := none

instance : Inhabited PendingCardChoice where
  default := ⟨0, 0, 0, .discardHand, [], 0, 0, 0, (fun _ _ => HookBehavior.neutral), fun _ => none, { tail := [] }, none⟩

instance : BEq PendingCardChoice where
  beq a b :=
    a.actionOwner == b.actionOwner &&
    a.chooser == b.chooser &&
    a.choiceId == b.choiceId &&
    a.action == b.action &&
    a.candidates == b.candidates &&
    a.minimum == b.minimum &&
    a.maximum == b.maximum &&
    a.fuel == b.fuel && a.resumeRound == b.resumeRound

instance : Repr PendingCardChoice where
  reprPrec p _ :=
    s!"PendingCardChoice(owner={p.actionOwner}, chooser={p.chooser}, choiceId={p.choiceId}, min={p.minimum}, max={p.maximum})"

/-- FromHand builds its filtered list only after SignalPlayerChoiceBegun
    returns (CardSelectCmd.cs:666–681). The first hook awaits assignment
    across side-start hooks and orbs (HookPlayerChoiceContext.cs:198–214,
    CombatManager.cs:799–845). Thereafter the displayed list is frozen. -/
def PendingCardChoice.openAfterSetup (p : PendingCardChoice) (cs : CombatState) : PendingCardChoice :=
  if !p.action.cancelsOtherPlays then p else
  { p with candidates := p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs p.chooser }

def PendingCardChoice.automatic (p : PendingCardChoice) : Bool :=
  match p.action with
  | .choosePower .. | .chooseOfferedCard .. => false
  | _ => automaticCardChoice p.candidates p.minimum p.maximum

def PendingCardChoice.accepts (p : PendingCardChoice) (cs : CombatState)
    (pid : PlayerId) (id : Nat) (choice : ChoiceResult) : Bool :=
  !p.automatic && pid == p.chooser && id == p.choiceId &&
  match p.action, choice with
  | .choosePower offers, .index idx => idx < offers.length
  | .choosePower .., _ => false
  | .chooseOfferedCard offered _ _, .index idx => idx < offered.length
  | .chooseOfferedCard _ canSkip _, .skipped => canSkip
  | .chooseOfferedCard .., _ => false
  | _, .cards ids =>
      let current := p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs pid
      let count := ids.length
      p.minimum ≤ count && count ≤ p.maximum && ids.eraseDups.length == count &&
        ids.all (fun cid => p.candidates.contains cid && current.contains cid)
  | _, _ => false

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
  /-- BranchingPlayerChoiceContext.cs:25–43. These selectors have their own
      queue; their source play/potion must finish without awaiting an answer. -/
  branches : List PendingCardChoice := []

/-- A selection starts reading its pile only when the hook actually executes,
    not when another seat reserves the choice (CardSelectCmd.cs:287–308). -/
def PendingCardChoice.openHook (p : PendingCardChoice) (cs : CombatState) : PendingCardChoice :=
  { p with candidates := p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs p.chooser }

/-- HookPlayerChoiceContext.cs:188–215. The new action inherits the original
    context's type, but is neither a card play nor a player-driven action. -/
def enqueueChoiceHook (qs : ActionQueueSet) (pid : PlayerId) (kind : GameActionType) :
    Except String (ActionQueueSet × Nat) := do
  let (q, id, true) := qs.enqueue pid kind false false (.hookAction qs.nextHookId)
    | throw "cannot queue combat hook"
  return ({ q with nextHookId := qs.nextHookId + 1 }, id)

def enqueueBranches (qs : ActionQueueSet) (kind : GameActionType)
    (waiting : List (Nat × PendingCardChoice)) (choices : List PendingCardChoice) :
    Except String (ActionQueueSet × List (Nat × PendingCardChoice)) := do
  let mut queues := qs
  let mut hooks := waiting
  for choice in choices do
    let (q, id) ← enqueueChoiceHook queues choice.chooser kind
    queues := q
    hooks := hooks ++ [(id, choice)]
  return (queues, hooks)

private def resolveCardPlaySpec (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (card : CardInstance) : Except String CardPlaySpec := do
  let some spec := env.cardEffect card | throw s!"unmodeled card: {card.modelId.entry}"
  if (card.internalData.getNat? InternalKey.florescenceExhausted).isNone && spec.requiresFlorescence then
    throw s!"missing Florescence count for card: {card.modelId.entry}"
  if !cs.historyComplete &&
      (Mechanics.melodyCostNeedsHistory card || Mechanics.lostLuteNeedsHistory cs card ||
        Mechanics.melodyListenerNeedsHistory cs card ||
        spec.requiresHistory cs pid) then
    throw s!"missing combat history for card: {card.modelId.entry}"
  return spec

/-- Enter Play after the caller has resolved payment or chosen auto-play captures. -/
private def enterCardPlay (env : EffectEnv) (cs : CombatState) (player : Player)
    (card : CardInstance) (play : CardPlay) (capture : CardInstance → CardInstance)
    (skipXCapture : Bool := false) :
    CombatState × CardPlay × CardInstance :=
  let inPlay := cs.updatePlayer player.playerId fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        let moved := moveCombatCard cs p pcs card.instanceId .play .bottom capture
        { moved with playedTagsThisTurn := moved.playedTagsThisTurn ++ card.tags } }
  let play :=
    if play.isAutoPlay then
      let cost := if card.energyCost.costsX then
        if skipXCapture then card.energyCost.capturedXValue
        else ((inPlay.findPlayer card.ownerId).bind (·.combatState)).elim 0 (·.energy)
      else (effectiveEnergyCost inPlay (env.behaviorReg inPlay) card).toNat
      { play with energyValue := some cost }
    else play
  let (resolved, play) := resolveCardPlayResultLocation inPlay (env.behaviorReg inPlay) player card play
  let source := resolved.cardAtPlayFinish play card
  let (prepared, play) := resolveCardPlayCount resolved (env.behaviorReg resolved) source play
  (prepared.beginCardOrPotionEffect player.playerId, play, source)

private def playerEffect (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (eff : EffectM Unit) : Except String CardTask := do
  let some p := cs.findPlayer pid | throw "missing effect owner"
  return .runEffect (env.toEffectCtx (some pid) p.creatureId) eff

private def beginAfterPlay (env : EffectEnv) (r : HeadlessCardResult) (play : CardPlay)
    (source : CardInstance) (rest : List CardTask) : HeadlessCardResult × List CardTask :=
  if r.combat.playerIsDead play.playerId then (r, .afterPlay play source [] :: rest)
  else
    let (cs, wasEthereal) := finishCardSegment r.combat (env.behaviorReg r.combat) play source
    let done := CombatHistoryEntryEx.cardPlayFinished cs.roundNumber cs.currentSide play wasEthereal
    let listeners := if cs.isInProgress then snapshotCombatListeners cs else []
    ({ r with combat := cs, history := r.history ++ [done] }, .afterPlay play source listeners :: rest)

private def resolveEnchantment (env : EffectEnv) (stepIdx : Nat) (r : HeadlessCardResult)
    (play : CardPlay) (source : CardInstance) (rest : List CardTask) :
    Except String (HeadlessCardResult × List CardTask) := do
  if r.combat.playerIsDead play.playerId then return (r, .afterPlay play source [] :: rest)
  let played := r.combat.cardAtPlayFinish play source
  let reg := env.behaviorReg r.combat
  let (enchanted, step) := runCardEnchantmentOnPlay r.combat reg played play
  let finish := fun (events : List CombatHistoryEntryEx) (attrs : List DamageAttribution) =>
    let resolved := { r with combat := enchanted, history := r.history ++ events,
                             attributions := r.attributions ++ attrs }
    beginAfterPlay env resolved play played rest
  match step with
  | some (.awaitDraw owner count) =>
    let draw ← playerEffect env enchanted owner (discard (EffectM.drawFor owner count))
    return ({ r with combat := enchanted }, draw :: .finishEnchantment play played :: rest)
  | none => return beginAfterPlay env { r with combat := enchanted } play played rest
  | some (.draw owner cards) => return finish (cards.map (drawEffectEntry enchanted owner)) []
  | some (.block owner amount) =>
    return finish [.blockGained enchanted.roundNumber enchanted.currentSide owner amount
      BlockProps.card (some played.instanceId)] []
  | some (.selfDamage owner amount props results) =>
    let some target := r.combat.findCreature owner | return beginAfterPlay env { r with combat := enchanted } play played rest
    let (hist, attr) := describeDamageHit r.combat enchanted reg stepIdx (some owner) target
      amount props (some played) .all results
    let active := r.combat.isInProgress && !r.combat.isEnding && !isCombatEnding r.combat reg
    return finish (if active then hist else []) [attr]

private def dispatchLateAfterPlay (env : EffectEnv) (state : CombatState) (play : CardPlay)
    (source : CardInstance) : CombatState :=
  if !state.isInProgress || state.playerIsDead play.playerId then state
  else runSnapshotHooks (snapshotCombatListeners state) state fun cs ref =>
    runAfterCardPlayedLateListener cs (env.behaviorReg cs) ref source play

/-- Neither a phase cursor nor an awaiting AfterHandEmptied listener is an
    enclosing card/potion. A Strike drawn by the latter can empty the hand again. -/
def CardTask.seriesBoundary : List CardTask → Bool
  | [] | .phase _ :: _ | .repeatHand _ :: _ | .runEffect _ _ :: .finishEmptyHand :: _ => true
  | _ => false

private def afterHandEmptied (pid : PlayerId) : EffectM Unit := do
  let ctx ← EffectM.getCtx
  for ref in snapshotCombatListeners (← EffectM.getCombat) do
    let state ← EffectM.getCombat
    if !containsListener state ref then continue
    let some player := state.findPlayer pid | continue
    let hook := ctx.behaviorReg state ref.modelId
    for step in hook.afterHandEmptied (resolveListenerCtx state ref) state player do
      match step with
      | .draw target count => discard (EffectM.drawFor target count)
      | _ => EffectM.modifyCombat fun cs => executeCardPileHookSteps cs (ctx.behaviorReg cs) [step]

private def scheduleEmptyHand (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (rest : List CardTask) : List CardTask :=
  match emptyHandOwner? cs (env.behaviorReg cs) pid with
  | none => rest
  | some p => .runEffect (env.toEffectCtx (some pid) p.creatureId) (afterHandEmptied pid) ::
      .finishEmptyHand :: rest

private def settleAction (env : EffectEnv) (pid : PlayerId) (rest : List CardTask)
    (r : HeadlessCardResult) : List CardTask × HeadlessCardResult :=
  if !CardTask.seriesBoundary rest then (rest, r) else
  -- CardModel.cs:2214 still checks the hand between auto-plays, but the
  -- enclosing post-play hook has not returned to CombatManager.cs:1668 yet.
  let (cs, outcome) := match rest with
    | .repeatHand _ :: _ => (r.combat, r.outcome)
    | _ => checkWinCondition (checkAllPlayersDead r.combat) (env.behaviorReg r.combat)
  let work := if r.combat.playerIsDead pid then rest else scheduleEmptyHand env cs pid rest
  (work, { r with combat := cs, outcome })

private def finishCardSeries (env : EffectEnv) (play : CardPlay)
    (r : HeadlessCardResult) (rest : List CardTask) : List CardTask × HeadlessCardResult :=
  let after := endCardOrPotionEffect r.combat play.playerId
  let (moved, post) :=
    if after.playerIsDead play.playerId then (after, [])
    else
        let (moved, exhausted) := movePlayedCard after (env.behaviorReg after) play
        (moved, if exhausted.isSome then
          [.cardExhausted moved.roundNumber moved.currentSide play.playerId play.cardId] else [])
  settleAction env play.playerId rest { r with combat := moved, history := r.history ++ post }

private def prependAutoPlay (cards : List CardInstance) (type : AutoPlayType) (forceExhaust : Bool)
    (forcedTarget : Option CreatureId := none) (upgradeBeforePlay : Bool := false)
    (rest : List CardTask) (skipXCapture : Bool := false) : List CardTask :=
  if cards.isEmpty then rest else .autoPlay cards type forceExhaust forcedTarget upgradeBeforePlay skipXCapture :: rest

private def runOrdinaryAfterPlay (env : EffectEnv) (play : CardPlay) (source : CardInstance)
    (cs : CombatState) (listeners : List ListenerRef) :
    Except String (CombatState × Option (CardTask × List ListenerRef)) :=
  match listeners with
  | [] => .ok (cs, none)
  | ref :: tail => do
      if !containsListener cs ref then return ← runOrdinaryAfterPlay env play source cs tail
      let reg := env.behaviorReg cs
      let next ← runAfterCardPlayedListener cs reg ref source play
      let hook := (env.behaviorReg next ref.modelId).afterCardPlayedAutoPlayTop
      let count ← hook (resolveListenerCtx next ref) next (next.cardAtPlayFinish play source) play
      if count > 0 then
        return (next, some (← playerEffect env next play.playerId (EffectM.autoPlayDrawTop count), tail))
      let ap ← (env.behaviorReg next ref.modelId).afterCardPlayedAutoPlay (resolveListenerCtx next ref) next
        (next.cardAtPlayFinish play source) play
      match ap with
      | .none => runOrdinaryAfterPlay env play source next tail
      | .drawTop n => return (next, some (← playerEffect env next play.playerId (EffectM.autoPlayDrawTop n), tail))
      | .cloneForOwner powerOwner powerId recipient template pendingKey =>
          let updated := match (next.findCreature powerOwner).bind (fun c => c.powers.find? (·.instanceId == powerId)) with
            | none => next
            | some pow =>
                let ids := pow.internalData.getNatListD pendingKey []
                let restIds := ids.erase template.instanceId
                next.patchPowerData powerOwner powerId [(pendingKey, some (.natList restIds))]
          let (rawClone, allocated) := allocCombatCardClone updated template
          let clone := { rawClone with ownerId := recipient }
          let afterDec :=
            if (shouldPlay allocated (env.behaviorReg allocated) clone .default).1 then
              modifyPowerCommand allocated (env.behaviorReg allocated) powerOwner powerId (Dec.ofInt (-1)) none []
            else allocated
          unless ((afterDec.findPlayer recipient).bind (·.combatState)).isSome do
            throw s!"missing clone recipient: {recipient}"
          let withClone := enterCombatPile afterDec recipient .play (.bottom clone)
          return (withClone, some (.autoPlay [clone] .default false, tail))

private def applyChoiceTask (env : EffectEnv) (actionOwner pid : PlayerId) (action : CardChoiceAction)
    (ids : List CardInstanceId) (rest : List CardTask) (r : HeadlessCardResult) :
    List CardTask × HeadlessCardResult :=
  match action with
  | .discardHand =>
      let (next, hist, sly) := execDiscard r.combat env.behaviorReg
        (selectedHandCards r.combat pid ids)
      (prependAutoPlay sly .slyDiscard false none false rest, { r with combat := next, history := r.history ++ hist })
  | .discardOrExhaustCurseHand =>
      let (next, hist, sly) := discardOrExhaustCurseCards r.combat env.behaviorReg pid ids
      (prependAutoPlay sly .slyDiscard false none false rest, { r with combat := next, history := r.history ++ hist })
  | .transformHandRandom =>
      let res : Except String (CombatState × List CombatHistoryEntryEx) := do
        let mut s := r.combat
        let mut hist : Array CombatHistoryEntryEx := #[]
        for cid in ids do
          let some player := s.findPlayer pid | throw "missing transform player"
          let some pcs := player.combatState | throw "missing transform player combat state"
          let some card := pcs.piles.hand.find? (·.instanceId == cid) | continue
          let pool ← env.transformationPool true (s.players.length > 1) player card
          if pool.isEmpty then throw s!"empty transformation pool for {card.modelId.entry}"
          let some rng := s.combatCardGenerationRng | throw "missing combat card generation RNG"
          let (idx, nextRng) := rng.nextInt pool.length
          let withRng := { s with combatCardGenerationRng := some nextRng }
          let some entry := pool[idx]? | throw "invalid transformation pool index"
          let (next, repl) ← transformCombatCard env.behaviorReg withRng pid cid entry .none
          s := next
          if let some rid := repl then
            hist := hist.push (.cardGenerated s.roundNumber s.currentSide pid rid (some pid))
        return (s, hist.toList)
      match res with
      | .ok (next, hist) => (rest, { r with combat := next, history := r.history ++ hist })
      | .error e => ([], { r with error := some e })
  | _ =>
      match applyCardChoice r.combat env.behaviorReg env.upgradeSpec pid action ids (some actionOwner) with
      | .ok (next, hist) => (rest, { r with combat := next, history := r.history ++ hist })
      | .error e => ([], { r with error := some e })

private def skipAutoPlay (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (r : HeadlessCardResult) : HeadlessCardResult :=
  let pid := card.ownerId
  let cs := cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        moveCombatCard cs p pcs card.instanceId .play .bottom (fun _ => card) }
  if !card.isDupe && (card.exhaustOnNextPlay || card.hasKeyword .exhaust) then
    let (next, exhausted) := exhaustCard cs reg pid card.instanceId
    let history := if exhausted.isSome then
      r.history ++ [.cardExhausted cs.roundNumber cs.currentSide pid card.instanceId] else r.history
    { r with combat := next, history }
  else
    let pile := if card.isDupe then .none else .discard
    { r with combat := cs.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs =>
            moveCombatCard cs p pcs card.instanceId pile } }

private def prepareAutoPlay (env : EffectEnv) (r : HeadlessCardResult) (candidate : CardInstance)
    (type : AutoPlayType) (forceExhaust : Bool) (forcedTarget : Option CreatureId := none)
    (upgradeBeforePlay : Bool := false) (skipXCapture : Bool := false) : Option CardTask × HeadlessCardResult := Id.run do
  let cs := r.combat
  let reg := env.behaviorReg cs
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then return (none, r)
  let pid := candidate.ownerId
  let some player := cs.findPlayer pid | return (none, r)
  let some owner := cs.findCreature player.creatureId | return (none, r)
  if owner.isDead then return (none, r)
  let some pcs := player.combatState | return (none, r)
  let some current := pcs.piles.findCard candidate.instanceId | return (none, r)
  let (cs, current) ←
    if !upgradeBeforePlay then pure (cs, current)
    else match upgradeCardWith env.upgradeSpec current with
      | .error e => return (none, { r with error := some e })
      | .ok upgraded =>
          let next := cs.updatePlayer pid fun p =>
            { p with combatState := p.combatState.map fun st =>
                { st with piles := st.piles.mapCards fun c =>
                    if c.instanceId == upgraded.instanceId then upgraded else c } }
          pure (next, upgraded)
  let reg := env.behaviorReg cs
  let card := if type == .default then { current with exhaustOnNextPlay := forceExhaust } else current
  if card.hasKeyword .unplayable || !(shouldPlay cs reg card type).1 then
    return (none, skipAutoPlay cs reg card r)
  let targets : Option (List Creature) := match (reg card.modelId).cardTargetType cs card with
    | .anyEnemy => some cs.hittableEnemies
    | .anyAlly => some (cs.allies.filter fun c => c.isAlive && c.isPlayer && c.id != owner.id)
    | _ => none
  let (picked, cs) := match targets, forcedTarget with
    | none, tid => (tid, cs)
    | some _, some tid => (some tid, cs)
    | some [], none => (none, cs)
    | some eligible, none =>
        let (i, rng) := cs.rng.nextInt eligible.length
        ((eligible[i]?).map Creature.id, { cs with rng })
  if targets.isSome && picked.isNone then return (none, skipAutoPlay cs reg card r)
  if cardSeriesNeedsHistory cs card then
    return (none, { r with error := some s!"missing combat history for card: {card.modelId.entry}" })
  match resolveCardPlaySpec env cs pid card with
  | .error e => return (none, { r with error := some e })
  | .ok spec =>
      let play : CardPlay := { cardId := card.instanceId, playerId := pid, targetId := picked, isAutoPlay := true }
      let capture := if skipXCapture then id else
        fun (c : CardInstance) => c.capturePayments pcs.energy (effectiveStarCost cs reg pcs card).toNat
      let (prepared, play, source) := enterCardPlay env cs player card play capture skipXCapture
      return (some (.startSegment play source (some spec)), { r with combat := prepared })

/-- Automatic picks consume no input. Both inline and resumed selectors record
    a submitted answer once; replay may already have logged it on receipt. -/
def PendingCardChoice.selection (p : PendingCardChoice) (cs : CombatState) (stream : ChoiceStream)
    (sync : PlayerChoiceSynchronizer) :
    Except String (List CardInstanceId × ChoiceStream × PlayerChoiceSynchronizer) := do
  let pid := p.chooser
  if p.automatic then
    let current := p.action.candidates (p.behaviorReg cs) p.upgradeSpec cs pid
    unless p.candidates.all (current.contains ·) do throw "automatic choice candidate left its source pile"
    pure (p.candidates, stream, sync)
  else
    let (some result, rest) := PlayerChoiceSynchronizer.consumeFromStream pid p.choiceId stream
      | throw s!"missing or invalid card choice for player {pid}, choice {p.choiceId}"
    if rest.any (fun (p', i, _) => p' == pid && i == p.choiceId) then
      throw s!"invalid card choice for player {pid}, choice {p.choiceId}"
    let ids ← match p.action, result with
      | .choosePower cards, .index idx =>
          let some (card, _, _) := cards[idx]? | throw "invalid power choice index"
          pure [card.instanceId]
      | .choosePower .., _ => throw "expected power choice index"
      | .chooseOfferedCard offered _ _, .index idx =>
          let some card := offered[idx]? | throw s!"invalid card choice for player {pid}, choice {p.choiceId}"
          pure [card.instanceId]
      | .chooseOfferedCard _ canSkip _, .skipped =>
          unless canSkip do throw s!"invalid card choice for player {pid}, choice {p.choiceId}"
          pure []
      | .chooseOfferedCard .., _ =>
          throw s!"missing or invalid card choice for player {pid}, choice {p.choiceId}"
      | _, .cards ids =>
          unless p.accepts cs pid p.choiceId result do
            throw s!"invalid card choice for player {pid}, choice {p.choiceId}"
          pure ids
      | _, _ => throw s!"missing or invalid card choice for player {pid}, choice {p.choiceId}"
    if let some (_, _, prior) := sync.recordedChoices.find? (fun (who, id, _) => who == pid && id == p.choiceId) then
      unless prior == result do throw s!"conflicting answer for player {pid}, choice {p.choiceId}"
      return (ids, rest, sync)
    return (ids, rest, sync.recordChoice pid p.choiceId result)

/-- CardSelectCmd.cs:208–233,285–315,663–683. A selector on the chooser's stack
    bypasses synchronization. Otherwise reserve even for zero or forced picks.
    A queue can pause at that reservation; inline execution takes the same cards. -/
private def selectCards (env : EffectEnv) (r : HeadlessCardResult) (fuel : Nat)
    (pid : PlayerId) (action : CardChoiceAction) (ids : List CardInstanceId) (lo hi : Nat)
    (k : CardChoiceContinuation) (owner : PlayerId := pid)
    (deferAutomatic vakuuAutoSelect : Bool := false) :
    Except String (List CardTask × HeadlessCardResult) := do
  let r := if r.combat.currentSide == .player then
      { r with combat := (tryUndoReadyToEndTurn r.combat pid).1 } else r
  let apply := fun chosen state => applyChoiceTask env owner pid action chosen (k.resume chosen) state
  if vakuuAutoSelect && pid == owner then return apply (ids.take hi) r
  let (sync, id) := r.sync.reserveChoiceId pid
  let ready := { r with sync }
  let p : PendingCardChoice :=
    ⟨owner, pid, id, action, ids, lo, hi, fuel, env.behaviorReg, env.upgradeSpec, k, none⟩
  if !deferAutomatic && p.automatic then return apply ids ready
  if deferAutomatic || !ready.stream.any (fun (player, i, _) => player == pid && i == id) then
    return ([], { ready with pending := some p })
  let (chosen, stream, sync) ← p.selection ready.combat ready.stream ready.sync
  return apply chosen { ready with stream, sync }

private def selectEffectCards (env : EffectEnv) (next : HeadlessCardResult)
    (owner : PlayerId) (fuel : Nat) (req : CardChoiceRequest) (deferAutomatic vakuuAutoSelect : Bool)
    (k : CardChoiceContinuation) : List CardTask × HeadlessCardResult := Id.run do
  let cs := next.combat
  let reg := env.behaviorReg cs
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg ||
      !((cs.findPlayer req.chooser).bind (fun p => cs.findCreature p.creatureId)).any Creature.isAlive then
    return (k.resume [], next)
  let ids := req.action.candidates reg env.upgradeSpec cs req.chooser
  match selectCards env next fuel req.chooser req.action ids req.minimum req.maximum k owner
      deferAutomatic vakuuAutoSelect with
  | .ok result => return result
  | .error msg => return ([], { next with error := some msg })

/-- `CardFactory.cs:120–130` and `ChoicesParadox.cs:34–48`: generate all
    offered instances once; the selected instance goes through normal pile insertion. -/
private def selectTurnGrid (env : EffectEnv) (r : HeadlessCardResult) (fuel : Nat)
    (pid : PlayerId) (entries : List String) (count : Nat) (canSkip : Bool)
    (keyword : Option CardKeyword) (rest : List CardTask) :
    Except String (List CardTask × HeadlessCardResult) := do
  let some rng := r.combat.combatCardGenerationRng | throw "missing combat card generation RNG"
  let (picked, nextRng) := Rng.takeRandom entries count rng
  let mut state := { r.combat with combatCardGenerationRng := some nextRng }
  let mut cards := []
  for entry in picked do
    let (id, next) := state.allocInstanceId
    let some card := env.cardFactory entry pid id | throw s!"unmodeled generated choice card: {entry}"
    cards := keyword.elim card card.addKeyword :: cards
    state := next
  let ready := { r with combat := state }
  if cards.isEmpty then return (rest, ready)
  let offered := cards.reverse
  selectCards env ready fuel pid (.chooseOfferedCard offered canSkip false)
    (offered.map (·.instanceId)) (if canSkip then 0 else 1) 1 { tail := rest }

private def runTurnChoice (env : EffectEnv) (r : HeadlessCardResult) (fuel : Nat)
    (deferAutomatic : Bool) (request : TurnStartChoiceEffect) (rest : List CardTask) :
    Except String (List CardTask × HeadlessCardResult) := do
  let cs := r.combat
  let reg := env.behaviorReg cs
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then return (rest, r)
  match request with
  | .discardHand pid count =>
      let ids := CardChoiceAction.candidates reg env.upgradeSpec .discardHand cs pid
      selectCards env r fuel pid .discardHand ids count count { tail := rest }
        (deferAutomatic := deferAutomatic)
  | .discardAndDrawAny pid =>
      return ((← playerEffect env cs pid EffectM.discardChosenHandAndDraw) :: rest, r)
  | .exhaustHandThen pid count effect =>
      let ids := CardChoiceAction.candidates reg env.upgradeSpec .exhaustHand cs pid
      selectCards env r fuel pid .exhaustHand ids count count { tail := .turnStep (.run effect) :: rest }
        (deferAutomatic := deferAutomatic)
  | .chooseDistinctCharacterCard pid count keyword =>
      let some player := cs.findPlayer pid | throw "missing turn choice player"
      let entries := env.combatCardPool .character player (cs.players.length > 1) .all
      selectTurnGrid env r fuel pid entries count false (some keyword) rest
  | .transformHandRandom pid count =>
      let ids := CardChoiceAction.candidates reg env.upgradeSpec .transformHandRandom cs pid
      selectCards env r fuel pid .transformHandRandom ids count count { tail := rest }
        (deferAutomatic := deferAutomatic)

private def cardWorkLimit : Nat := 2048

/-- SimpletonPower.cs:26–33. Resolve each cost once per pick; ties retain hand order. -/
private def lowestCostCards (cs : CombatState) (reg : BehaviorRegistry)
    (hand : List CardInstance) : List CardInstance :=
  let collect := fun (card : CardInstance) (acc : Nat × List CardInstance) =>
    if cardHasKeywordInCombat cs reg card .unplayable then acc
    else
      let cost := if card.energyCost.costsX then 999999999 else (effectiveEnergyCost cs reg card).toNat
      if acc.2.isEmpty || cost < acc.1 then (cost, [card])
      else if cost == acc.1 then (cost, card :: acc.2)
      else acc
  (hand.foldr collect (0, [])).2

/-- Schedule a single batch. Repeated hand selectors must read the *next*
    hand and RNG only after this batch (including any answer) has finished. -/
private def scheduleAuto (env : EffectEnv) (r : HeadlessCardResult) (act : AutoPhaseAction)
    (rest : List CardTask) : Except String (List CardTask × HeadlessCardResult) := do
  let cs := r.combat
  let reg := env.behaviorReg cs
  let batch := fun (s : CombatState) (cards : List CardInstance) =>
    (prependAutoPlay cards .default false none false rest, { r with combat := s })
  let repeatHand := fun (pid : PlayerId) (count : Nat) (pick : List CardInstance → List CardInstance)
      (again : Nat → AutoPhaseAction) => show Except String (List CardTask × HeadlessCardResult) from do
    if count == 0 then return (rest, r)
    let some p := cs.findPlayer pid | throw "missing auto-play owner"
    unless (cs.findCreature p.creatureId).any Creature.isAlive do return (rest, r)
    let some pcs := p.combatState | throw "missing auto-play hand"
    let (next, card?) ← sampleCombatCard cs (pick pcs.piles.hand)
    let some card := card? | return (rest, { r with combat := next })
    let tail := if count == 1 then rest else CardTask.repeatHand (again (count - 1)) :: rest
    return (CardTask.autoPlay [card] .default false :: tail, { r with combat := next })
  match act with
  | .autoPlayCard pid cid =>
      let card? := ((cs.findPlayer pid).bind (·.combatState)).bind (·.piles.findCard cid)
      return batch cs card?.toList
  | .autoPlayDrawTop pid count =>
      return ((← playerEffect env cs pid (EffectM.autoPlayDrawTop count)) :: rest, r)
  | .autoPlayRandomHandAttack pid count =>
      repeatHand pid count (·.filter fun c => c.cardType == .attack && !c.hasKeyword .unplayable)
        (.autoPlayRandomHandAttack pid)
  | .autoPlayLowestCostHand pid count =>
      repeatHand pid count (lowestCostCards cs reg) (.autoPlayLowestCostHand pid)
  | .autoPlayLastTurnAttackDupe pid =>
      let some player := cs.findPlayer pid | return (rest, r)
      let some pcs := player.combatState | return (rest, r)
      if pcs.turnNumber == 1 then return (rest, r)
      let lastMatch : Option (CardInstanceId × Option CardInstance) := cs.history.foldl (fun acc entry =>
        match entry with
        | .cardPlayFinished stamp play _ kind _ =>
            if play.playerId == pid &&
                stamp.happenedLastPlayerTurn pid pcs.turnNumber &&
                kind == .attack &&
                !play.cardSnapshot.any (·.isDupe) then
              some (play.cardId, play.cardSnapshot)
            else acc
        | _ => acc) none
      match lastMatch with
      | none => return (rest, r)
      | some (cid, snap?) =>
          let template? := (pcs.piles.findCard cid).orElse fun _ =>
            snap?.map fun c => c.endOfTurnCleanup.afterCardPlayedCleanup
          match template? with
          | none => return (rest, r)
          | some template =>
              let (dupe, allocated) := allocCombatCardDupe cs template pid
              let withDupe := enterCombatPile allocated pid .play (.bottom dupe)
              return batch withDupe [dupe]
  | .autoPlayWhisperingEarring pid maxCards =>
      if maxCards == 0 || cs.turnReady.any (fun x => x.playerId == pid && x.readyToEnd) then return (rest, r)
      let some player := cs.findPlayer pid | throw "missing auto-play owner"
      let some owner := cs.findCreature player.creatureId | throw "missing auto-play creature"
      if owner.isDead then return (rest, r)
      let some pcs := player.combatState | throw "missing auto-play hand"
      let some card := pcs.piles.hand.find? (fun c => (Sts2Model.Command.canPlay cs reg pid c .none []).1)
        | return (rest, r)
      let (target?, sTarget) := match (reg card.modelId).cardTargetType cs card with
        | .anyEnemy => (cs.hittableEnemies.head?.map Creature.id, cs)
        | .anyAlly =>
            let allies := cs.allies.filter fun (c : Creature) => c.isAlive && c.isPlayer && c.id != owner.id
            let (picked, nextRng) := cs.rng.nextItem allies
            (picked.map Creature.id, { cs with rng := nextRng })
        | .anyPlayer => (some owner.id, cs)
        | _ => (none, cs)
      let (csSpent, eSpent, sSpent) := spendResources sTarget reg pid card
      let preHist : List CombatHistoryEntryEx :=
        (if eSpent > 0 then [CombatHistoryEntryEx.energySpent sTarget.roundNumber sTarget.currentSide pid eSpent] else []) ++
        (if sSpent > 0 then [CombatHistoryEntryEx.starsModified sTarget.roundNumber sTarget.currentSide pid (-(sSpent : Int))] else [])
      let csCaptured := modifyCardInPiles csSpent pid card.instanceId (·.capturePayments eSpent sSpent)
      let cardCaptured := ((csCaptured.findPlayer pid).bind (·.combatState)).bind
        (·.piles.findCard card.instanceId) |>.getD (card.capturePayments eSpent sSpent)
      let tail := if maxCards == 1 then rest else
        CardTask.phase (.act (.autoPlayWhisperingEarring pid (maxCards - 1))) :: rest
      return (.autoPlay [cardCaptured] .default false target? false true :: tail,
        { r with combat := csCaptured, history := r.history ++ preHist })

private def phaseStep (env : EffectEnv) (step : AutoPhaseStep) (rest : List CardTask)
    (r : HeadlessCardResult) : Except String (List CardTask × HeadlessCardResult) := do
  let cs := r.combat
  let reg := env.behaviorReg cs
  if let some err := cs.deathEffectError then throw err
  if !cs.isInProgress then return ([], r)
  if cs.isEnding || isCombatEnding cs reg then
    let (combat, outcome) := checkWinCondition (checkAllPlayersDead cs) reg
    return ([], { r with combat, outcome })
  match step with
  | .enter pid post =>
      let some p := cs.findPlayer pid | throw "missing phase owner"
      if !post && !(cs.findCreature p.creatureId).any Creature.isAlive then return (rest, r)
      let s := setPlayerPhase cs pid (if post then .autoPostPlay else .autoPrePlay)
      -- CombatManager.cs:894: await empty-hand listeners before taking the first phase snapshot.
      let passes : List AutoPass := if post then [.post] else [.early, .normal, .late]
      let tail := CardTask.phase (.leave pid post) :: rest
      let work := passes.foldr (fun pass acc => .phase (.snapshot pid pass) :: acc) tail
      return (if post then work else scheduleEmptyHand env s pid work, { r with combat := s })
  | .snapshot pid pass =>
      return (.phase (.visit pid pass (snapshotCombatListeners cs)) :: rest, r)
  | .visit pid pass refs =>
      let some player := cs.findPlayer pid | throw "missing phase owner"
      let mut remaining := refs
      for ref in refs do
        remaining := remaining.drop 1
        unless containsListener cs ref do continue
        let hook := reg ref.modelId
        let select := match pass with
          | .early => hook.afterAutoPrePlayEarly
          | .normal => hook.afterAutoPrePlay
          | .late => hook.afterAutoPrePlayLate
          | .post => hook.afterAutoPostPlay
        let actions := select (resolveListenerCtx cs ref) cs player
        unless actions.isEmpty do
          let tail := CardTask.phase (.visit pid pass remaining) :: rest
          return (actions.foldr (fun a acc => .phase (.act a) :: acc) tail, r)
      return (rest, r)
  | .act action => scheduleAuto env r action rest
  | .leave pid post =>
      let next := setPlayerPhase cs pid (if post then .«end» else .play)
      let (combat, outcome) := checkWinCondition (checkAllPlayersDead next) (env.behaviorReg next)
      return (rest, { r with combat, outcome })
  | .beforeFlush =>
      let (combat, outcome) := runSideTurnEndHooks cs reg .player
      return (rest, { r with combat, outcome })

private def runCardTasksCore (env : EffectEnv) (actionOwner : PlayerId) (stepIdx : Nat)
    (deferAutomatic vakuuAutoSelect : Bool) : Nat → List CardTask → HeadlessCardResult → HeadlessCardResult
  | _, [], r =>
      match r.combat.deathEffectError with
      | some msg => { r with error := some msg, accepted := false }
      | none => r
  | 0, _ :: _, r => { r with error := some "card effect exceeded the execution limit" }
  | n + 1, .autoPlay [] _ _ _ _ _ :: rest, r => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest r
  | n + 1, .autoPlay (card :: cards) type forceExhaust forcedTarget upgradeBeforePlay skipXCapture :: rest, r =>
      let (task, next) := prepareAutoPlay env r card type forceExhaust forcedTarget upgradeBeforePlay skipXCapture
      if next.error.isSome then next
      else
        let rest := prependAutoPlay cards type forceExhaust forcedTarget upgradeBeforePlay rest skipXCapture
        runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n (task.elim rest (· :: rest)) next
  | n + 1, .startSegment play source initialSpec :: rest, r =>
      let cs := r.combat
      let reg := env.behaviorReg cs
      match cs.findPlayer play.playerId with
      | some player =>
          if play.playIndex >= play.playCount || !mayStartCardSegment cs reg player.creatureId then
            let (work, next) := finishCardSeries env play r rest
            runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
          else
            let card := cs.cardAtPlayFinish play source
            let specRes : Except String CardPlaySpec := match initialSpec with
              | some spec => .ok spec
              | none => resolveCardPlaySpec env cs play.playerId card
            match specRes with
            | .error message => { r with error := some message }
            | .ok spec =>
                let (started, startedPlay) := startCardSegment cs reg card play
                let ctx := env.toEffectCtx (some startedPlay.playerId) player.creatureId
                  startedPlay.targetId (some card) (some startedPlay) none stepIdx
                let work := CardTask.runEffect ctx spec.effect :: .finishEffect startedPlay card :: rest
                let history := r.history ++ [CombatHistoryEntryEx.cardPlayStarted started.roundNumber started.currentSide startedPlay]
                runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work { r with combat := started, history }
      | none => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest r
  | n + 1, .afterPlay play source listeners :: rest, r =>
      match runOrdinaryAfterPlay env play source r.combat listeners with
      | .error message => { r with error := some message }
      | .ok (combat, none) =>
          let after := dispatchLateAfterPlay env combat play source
          let next := { r with combat := after }
          let liveCard := if after.playerIsDead play.playerId then none else
            ((after.findPlayer play.playerId).bind (·.combatState)).bind
              (·.piles.play.find? (·.instanceId == play.cardId))
          match liveCard.bind (fun c => c.internalData.getStr? InternalKey.transformAfterPlay) with
          | some entry =>
              match transformCombatCard env.behaviorReg after play.playerId play.cardId entry .none with
              | .error message => { next with error := some message }
              | .ok (transformed, some newId) =>
                  let gen := CombatHistoryEntryEx.cardGenerated
                    transformed.roundNumber transformed.currentSide play.playerId newId (some play.playerId)
                  let next' := { next with combat := transformed, history := next.history ++ [gen] }
                  let (work, done) := finishCardSeries env { play with cardId := newId } next' rest
                  runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work done
              | .ok (transformed, none) =>
                  let next' := { next with combat := transformed }
                  let (work, done) := finishCardSeries env play next' rest
                  runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work done
          | none =>
              if play.playIndex + 1 < play.playCount then
                let step := CardTask.startSegment { play with playIndex := play.playIndex + 1 } source
                runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n (step :: rest) next
              else
                let (work, done) := finishCardSeries env play next rest
                runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work done
      | .ok (combat, some (task, tail)) =>
          let work := task :: .afterPlay play source tail :: rest
          runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work { r with combat }
  | n + 1, .runEffect ctx eff :: rest, r =>
      let commit := fun (st : EffectState) => { r with
        combat := st.combat, history := r.history ++ st.history,
        attributions := r.attributions ++ st.attributions, stream := st.stream, sync := st.sync }
      match eff ctx { combat := r.combat, stream := r.stream, sync := r.sync } with
      | .done () st =>
          if let some msg := st.combat.deathEffectError then { r with error := some msg, accepted := false }
          else runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest (commit st)
      | .fail message _ => { r with error := some message }
      | .autoPlay cards tp exh target upg st resume =>
          let tail := CardTask.runEffect ctx resume :: rest
          let work := prependAutoPlay cards tp exh target upg tail
          runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work (commit st)
      | .awaitChoice req st resume =>
          let owner := if st.combat.currentSide == .enemy then req.chooser else actionOwner
          let (queue, next) := selectEffectCards env (commit st) owner n req deferAutomatic vakuuAutoSelect
            { tail := rest, effect := some (ctx, resume) }
          -- CardModel.cs:2128–2131, PotionModel.cs:337–340. OnPlay/OnUse
          -- splits off at the first remote pause. Keep the effect continuation
          -- on the target, but run the wrapper and all enclosing tasks now.
          let branching := match rest with
            | .finishEffect .. :: _ | .afterPotion .. :: _ => true
            | _ => false
          match next.pending with
          | some p =>
            if deferAutomatic && branching && p.chooser != owner then
              let hook := { p with actionOwner := p.chooser, continuation.tail := [] }
              runCardTasksCore env owner stepIdx deferAutomatic vakuuAutoSelect n rest
                { next with pending := none, branches := next.branches ++ [hook] }
            else next
          | none => runCardTasksCore env owner stepIdx deferAutomatic vakuuAutoSelect n queue next
  | n + 1, .finishEffect play source :: rest, r =>
      match resolveEnchantment env stepIdx r play source rest with
      | .error msg => { r with error := some msg }
      | .ok (next, work) => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
  | n + 1, .finishEnchantment play source :: rest, r =>
      let (next, work) := beginAfterPlay env r play source rest
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
  | n + 1, .finishEnemyMove :: rest, r =>
      let finished := endCreatureAction r.combat (env.behaviorReg r.combat)
      let (combat, outcome) := checkWinCondition (checkAllPlayersDead finished) (env.behaviorReg finished)
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest { r with combat, outcome }
  | n + 1, .finishEmptyHand :: rest, r =>
      if r.outcome != .ongoing then r else
      let (combat, outcome) := checkWinCondition (checkAllPlayersDead r.combat) (env.behaviorReg r.combat)
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest { r with combat, outcome }
  | n + 1, .afterPotion ownerPid pot target :: rest, r =>
      let csAfterEff := endCardOrPotionEffect r.combat ownerPid
      let (afterUse, extraHist) :=
        if csAfterEff.playerIsDead ownerPid then (csAfterEff, [])
        else
          let refs := snapshotRunListeners { players := csAfterEff.players } (some csAfterEff)
          let afterHook := refs.foldl (fun state ref =>
            if containsRunDeckListener state ref || containsListener state ref then
              let reg := env.behaviorReg state
              let effects := (reg ref.modelId).afterPotionUsed
                (resolveListenerCtx state ref) state ownerPid pot target
              executeHookEffects state reg effects
            else state) csAfterEff
          let hist := if csAfterEff.isInProgress then
            [CombatHistoryEntryEx.potionUsed csAfterEff.roundNumber csAfterEff.currentSide ownerPid pot.modelId target]
          else []
          (afterHook, hist)
      let (work, next) := settleAction env ownerPid rest
        { r with combat := afterUse, history := r.history ++ extraHist }
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
  | n + 1, .startTurn pid baseDraw :: rest, r =>
      let cs := r.combat
      if cs.isInProgress && (cs.findPlayer pid).any (fun p =>
          p.combatState.isSome && !(cs.findCreature p.creatureId).any Creature.isDead) then
        let energized := setupPlayerTurnEnergy cs (env.behaviorReg cs) pid []
        let refs := snapshotCombatListeners energized []
        runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
          (.continueTurnSetup pid baseDraw false [] refs :: rest) { r with combat := energized }
      else runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest r
  | n + 1, .turnStep step :: rest, r =>
      let combat := executeCardPileHookSteps r.combat (env.behaviorReg r.combat) [step]
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest { r with combat }
  | n + 1, .turnChoice request :: rest, r =>
      match runTurnChoice env r n deferAutomatic request rest with
      | .error msg => { r with error := some msg }
      | .ok (work, next) => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
  | n + 1, .finishHandDraw pid baseDraw :: rest, r =>
      let early := runPlayerTurnStartEarly r.combat (env.behaviorReg r.combat) pid []
      let task := CardTask.continueTurnSetup pid baseDraw true [] (snapshotCombatListeners early [])
      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n (task :: rest) { r with combat := early }
  | n + 1, .continueTurnSetup pid baseDraw inStartChoices pendingEffects pendingRefs :: rest, r =>
      let cs0 := r.combat
      if !cs0.isInProgress then
        runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest r
      else if !inStartChoices then
        let reg := env.behaviorReg cs0
        match pendingEffects with
        | .choosePower offers :: effTail =>
            match preparePowerOffers env.cardFactory cs0 pid offers with
            | .error msg => { r with error := some msg }
            | .ok (allocated, cards) =>
                let cont := CardTask.continueTurnSetup pid baseDraw false effTail pendingRefs :: rest
                match selectCards env { r with combat := allocated } n pid (.choosePower cards)
                    (cards.map (·.1.instanceId)) 1 1 { tail := cont } with
                | .error msg => { r with error := some msg }
                | .ok (queue, next) => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n queue next
        | .chooseDistinctFromListToHand entries count canSkip :: effTail =>
            let work := CardTask.continueTurnSetup pid baseDraw false effTail pendingRefs :: rest
            if cs0.isEnding || isCombatEnding cs0 reg [] || entries.isEmpty || count == 0 then
              runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work r
            else
              match selectTurnGrid env r n pid entries count canSkip none work with
              | .error msg => { r with error := some msg }
              | .ok (queue, next) => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n queue next
        | .chooseDrawToHandAndRemovePower targetPid count powerOwner powerId :: effTail =>
            let cont := CardTask.turnStep (.run (.removePower powerOwner powerId)) ::
              .continueTurnSetup pid baseDraw false effTail pendingRefs :: rest
            if cs0.isEnding || isCombatEnding cs0 reg [] then
              runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n cont r
            else
              let pick : EffectM Unit := do
                EffectM.shuffleIfNecessary targetPid
                let _ ← EffectM.awaitChoice targetPid (.moveFromPile .draw .hand .all false) count count
              match playerEffect env cs0 targetPid pick with
              | .error msg => { r with error := some msg }
              | .ok task => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n (task :: cont) r
        | eff :: effTail =>
            match applyOneBeforeHandDrawEffect cs0 reg pid [] eff with
            | .error msg => { r with error := some msg }
            | .ok cs1 =>
                runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                  (.continueTurnSetup pid baseDraw false effTail pendingRefs :: rest)
                  { r with combat := cs1 }
        | [] =>
            match pendingRefs with
            | ref :: refTail =>
                if !cs0.isEnding && !isCombatEnding cs0 reg [] && containsListener cs0 ref then
                  match cs0.findPlayer pid with
                  | none =>
                      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                        (.continueTurnSetup pid baseDraw false [] refTail :: rest) r
                  | some player =>
                      let effs := (reg ref.modelId).beforeHandDraw (resolveListenerCtx cs0 ref) cs0 player
                      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                        (.continueTurnSetup pid baseDraw false effs refTail :: rest) r
                else
                  runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                    (.continueTurnSetup pid baseDraw false [] refTail :: rest) r
            | [] =>
                if hasInteractiveDrawOrShuffleHook cs0 reg [] then
                  let (beforeDraw, drawCount) := preparePlayerTurnHandDraw cs0 reg pid baseDraw []
                  match playerEffect env beforeDraw pid (discard (EffectM.drawFor pid drawCount true)) with
                  | .error msg => { r with error := some msg }
                  | .ok task =>
                      runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                        (task :: .finishHandDraw pid baseDraw :: rest) { r with combat := beforeDraw }
                else
                  let drawn := drawPlayerTurnHand cs0 reg pid baseDraw []
                  let early := runPlayerTurnStartEarly drawn (env.behaviorReg drawn) pid []
                  runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                    (.continueTurnSetup pid baseDraw true [] (snapshotCombatListeners early []) :: rest)
                    { r with combat := early }
      else
        let reg := env.behaviorReg cs0
        match pendingRefs with
        | ref :: refTail =>
            if cs0.isEnding || isCombatEnding cs0 reg then
              runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n
                (.continueTurnSetup pid baseDraw true [] [] :: rest) r
            else
              match runPlayerTurnStartListener cs0 reg pid ref [] with
              | .error msg => { r with error := some msg }
              | .ok (combat, requests) =>
                  let tail := CardTask.continueTurnSetup pid baseDraw true [] refTail :: rest
                  let work := requests.foldr (fun req acc => .turnChoice req :: acc) tail
                  runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work { r with combat }
        | [] =>
            match finishPlayerTurnSetup cs0 reg pid [] with
            | .error msg => { r with error := some msg }
            | .ok combat => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n rest { r with combat }
  | n + 1, .repeatHand action :: rest, r =>
      -- SimpletonPower.cs:24–36 / StampedePower.cs:25–31 sample the live
      -- hand before CardCmd.AutoPlay's ending guard, even after a lethal hit.
      if r.outcome != .ongoing then r else
      match scheduleAuto env r action rest with
      | .error msg => { r with error := some msg }
      | .ok (work, next) => runCardTasksCore env actionOwner stepIdx deferAutomatic vakuuAutoSelect n work next
  | n + 1, .phase step :: rest, r =>
      if r.outcome != .ongoing then r else
      match phaseStep env step rest r with
      | .error msg => { r with error := some msg }
      | .ok (work, next) =>
          let owner := match work with
            | .autoPlay (c :: _) _ _ _ _ _ :: _ => c.ownerId
            | .runEffect ctx _ :: _ => ctx.actorPid.getD actionOwner
            | _ => actionOwner
          let localSelector := match step with
            | .act (.autoPlayWhisperingEarring ..) => true
            | _ => false
          runCardTasksCore env owner stepIdx deferAutomatic localSelector n work next

private def runCardTasks (env : EffectEnv) (actionOwner : PlayerId) (stepIdx : Nat)
    (deferAutomatic : Bool) (fuel : Nat) (tasks : List CardTask) (r : HeadlessCardResult) :
    HeadlessCardResult :=
  runCardTasksCore env actionOwner stepIdx deferAutomatic false fuel tasks r

/-- CardModel.cs:1916–1946, PlayCardAction.cs:85–89. Check the card once,
    before choosing among legal targets. A rule veto cancels a queued play;
    missing history or an unmodeled program is an execution error instead. -/
def preflightCardPlay (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (card : CardInstance) : Except String (Option CardPlaySpec) := do
  if cardSeriesNeedsHistory cs card || (!cs.historyComplete && Mechanics.melodyCostNeedsHistory card) then
    throw s!"missing combat history for card: {card.modelId.entry}"
  unless (Sts2Model.Command.canPlay cs (env.behaviorReg cs) pid card).1 do return none
  return some (← resolveCardPlaySpec env cs pid card)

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
              match preflightCardPlay env cs pid card with
              | .error e => { rejected with error := some e }
              | .ok none => rejected
              | .ok (some spec) =>
                if (reg card.modelId).cardTargetType cs card == .anyAlly &&
                    (livingAllyPlayer cs pid targetId).isNone then rejected
                else
                  let (csSpent, eSpent, sSpent) := spendResources cs reg pid card
                  let play : CardPlay :=
                    { cardId := cid, playerId := pid, targetId, energySpent := eSpent, starsSpent := sSpent }
                  let (prepared, play, source) := enterCardPlay env csSpent player card play (·.capturePayments eSpent sSpent)
                  let preHist : List CombatHistoryEntryEx :=
                    (if eSpent > 0 then [.energySpent cs.roundNumber cs.currentSide pid eSpent] else []) ++
                    (if sSpent > 0 then [.starsModified cs.roundNumber cs.currentSide pid (-(sSpent : Int))] else [])
                  runCardTasks env pid stepIdx deferAutomatic cardWorkLimit [.startSegment play source (some spec)]
                    { combat := prepared, accepted := true, history := preHist, stream := choiceStream, sync := sync }

/-- Execute using a potion at `slotIdx`, supporting resumable `awaitChoice` and nested `autoPlay`. -/
def execUsePotionResumable (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (slotIdx : Nat) (targetId : Option CreatureId) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) (sync : PlayerChoiceSynchronizer := {})
    (deferAutomatic : Bool := false) : HeadlessCardResult :=
  let rejected : HeadlessCardResult := { combat := cs, stream := choiceStream, sync := sync }
  match cs.findPlayer pid with
  | none => rejected
  | some player =>
      if !cs.isInProgress then rejected
      else
        let resolved := do
          let pot ← player.potions[slotIdx]?.join
          let prog ← env.potionEffect pot.modelId
          if prog.usage == PotionUsage.automatic then none
          else
            let target ← resolvePotionTarget cs player.creatureId prog.targetType targetId
            pure (pot, prog, target)
        match resolved with
        | some (pot, prog, target) =>
            let csConsumed := cs.updatePlayer pid fun p =>
              { p with potions := p.potions.zipIdx.map fun (opt, idx) => if idx == slotIdx then none else opt }
            let beforeRefs := snapshotRunListeners { players := csConsumed.players } (some csConsumed)
            let csBefore := beforeRefs.foldl (fun state ref =>
              if containsRunDeckListener state ref || containsListener state ref then
                let reg := env.behaviorReg state
                let effects := (reg ref.modelId).beforePotionUsed
                  (resolveListenerCtx state ref) state pid pot target
                executeHookEffects state reg effects
              else state) csConsumed
            let recipient := match prog.targetType with
              | .anyPlayer | .anyAlly | .self =>
                  target.bind (csBefore.findCreature ·) |>.bind (·.playerId)
              | _ => some pid
            let applier := if prog.powerFromTarget then target else none
            let ctx := env.toEffectCtx recipient player.creatureId target none none applier stepIdx (some pid)
            runCardTasks env pid stepIdx deferAutomatic cardWorkLimit
              [.runEffect ctx prog.effect, .afterPotion pid pot target]
              { combat := csBefore.beginCardOrPotionEffect pid, accepted := true, stream := choiceStream, sync := sync }
        | none => rejected

/-- Execute using a potion at `slotIdx` headlessly (synchronous wrapper over `execUsePotionResumable`). -/
def execUsePotionHeadless (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (slotIdx : Nat) (targetId : Option CreatureId) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) :
    CombatState × Bool × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream × CombatOutcome :=
  let r := execUsePotionResumable env cs pid slotIdx targetId stepIdx choiceStream
  (r.combat, r.accepted && r.error.isNone, r.history, r.attributions, r.stream, r.outcome)

private def runPhases (env : EffectEnv) (pid : PlayerId) (stepIdx : Nat)
    (tasks : List CardTask) (r : HeadlessCardResult) (deferAutomatic : Bool := false) :
    Except String HeadlessCardResult := do
  let res := runCardTasks env pid stepIdx deferAutomatic cardWorkLimit tasks r
  if let some msg := res.error then throw msg
  return res

/-- CombatManager.cs:890–898,1640–1659: each seat runs to completion or
    its first pause. Only the driver joins the post-play tasks at BeforeFlush. -/
def runAutoPhase (env : EffectEnv) (cs : CombatState) (pid : PlayerId) (post : Bool)
    (stepIdx : Nat) (sync : PlayerChoiceSynchronizer) (deferAutomatic : Bool := false) :
    Except String HeadlessCardResult :=
  runPhases env pid stepIdx [.phase (.enter pid post)] { combat := cs, accepted := true, sync } deferAutomatic

def finishPlayerTurnEndPhaseOne (env : EffectEnv) (cs : CombatState)
    (sync : PlayerChoiceSynchronizer) : Except String HeadlessCardResult := do
  let p :: _ := cs.players | throw "missing combat players"
  runPhases env p.playerId 0 [.phase .beforeFlush] { combat := cs, sync, accepted := true }

private def transientMove (id : StateId) : Bool := id == "STUNNED" || id == "REVIVE_MOVE"

private def rollEnemyMove (cs : CombatState) (enemy : Creature) (bp : MonsterBlueprint)
    (mi : MonsterInfo) : Except String (StateId × MonsterStateMachine × Rng) := do
  let baseSm := bp.stateMachine
  let current := if mi.nextMoveId != "" then mi.nextMoveId
    else if mi.currentMoveId == "" then baseSm.initialStateId else mi.currentMoveId
  let runtimeSm :=
    { baseSm with
      currentStateId := current
      -- StunInternal and IllusionPower install moves outside the blueprint.
      -- Only the transition out of them publishes/logs the successor.
      nodes := if transientMove current then fun id =>
          if id == current then mi.stunFollowUp.map fun target => { id, kind := .move target }
          else baseSm.nodes id
        else baseSm.nodes
      performedFirstMove := transientMove current || !mi.stateLog.isEmpty
      stateLog := mi.stateLog }
  let rng := cs.monsterAiRng.getD cs.rng
  let some rolled := MonsterStateMachine.rollMoveFuel 16 runtimeSm cs enemy rng
    | throw s!"missing or invalid monster move state: {bp.modelId.entry}"
  if cs.monsterAiRng.isNone && rolled.2.2.counter != rng.counter then
    throw "missing MonsterAi stream"
  return rolled

/-- `CombatManager.cs:767–773`: publish for the whole attached roster. Only
    the ordinary player-turn boundary may advance a pending forced state;
    repeated preparation during player actions must preserve the intent. -/
def prepareEnemyIntents (env : EffectEnv) (cs : CombatState) (newRound : Bool := false) : Except String CombatState :=
  cs.enemies.foldlM (fun state initial => do
    let some enemy := state.findCreature initial.id | return state
    let some mi := enemy.monster | return state
    let some bp := env.monsterBlueprint mi.modelId | return state
    unless bp.stateMachine.needsIntent mi newRound do return state
    let (moveId, sm, rng) ← rollEnemyMove state enemy bp mi
    let some move := bp.moveEffects moveId | throw s!"unmodeled monster move: {mi.modelId.entry}/{moveId}"
    let log := if sm.stateLog.isEmpty then [moveId] else sm.stateLog
    let planned :=
      { mi with nextMoveId := moveId, stateLog := log, intendsToAttack := move.isAttackIntent, stunFollowUp := none }
    let rolled := { state with monsterAiRng := state.monsterAiRng.map (fun _ => rng) }
    return rolled.updateCreature enemy.id fun c =>
      { c with monster := some planned }) cs

/-- `CombatManager.cs:799–845`: the side starts at setup's first pause or
    completion. Only auto-pre-play waits for the suspended listener tail. -/
private def setupTurns (env : EffectEnv) (cs : CombatState) (players : List PlayerId)
    (baseDraw stepIdx : Nat) (choiceStream : ChoiceStream) (sync : PlayerChoiceSynchronizer)
    (deferAutomatic finishLifecycle : Bool) : Except String HeadlessCardResult := do
  let pid :: _ := players |
    let (checked, outcome) := checkWinCondition (checkAllPlayersDead cs) (env.behaviorReg cs)
    return { combat := checked, accepted := true, stream := choiceStream, sync, outcome }
  let tasks := players.map fun p => CardTask.startTurn p baseDraw
  let res := runCardTasks env pid stepIdx (deferAutomatic || finishLifecycle) cardWorkLimit tasks
    { combat := cs, accepted := true, stream := choiceStream, sync }
  if let some err := res.error then throw err
  if !finishLifecycle then return res
  let active := players.filterMap fun id => (res.combat.findPlayer id).map (·.creatureId)
  let (combat, outcome) := runSideTurnStartLifecycle res.combat (env.behaviorReg res.combat) .player [] (some active)
  if let some msg := combat.deathEffectError then throw msg
  if outcome != .ongoing || !combat.isInProgress then return { res with combat, outcome, pending := none }
  let after := players.map fun player => CardTask.phase (.enter player false)
  let ready ← if let some pause := res.pending then do
      let pending := { (pause.openAfterSetup combat) with continuation.tail := pause.continuation.tail ++ after }
      if deferAutomatic || (!pending.automatic && !res.stream.any (fun (who, id, _) =>
          who == pending.chooser && id == pending.choiceId)) then
        pure { res with combat, pending := some pending }
      else
        let (ids, stream, sync) ← pending.selection combat res.stream res.sync
        let (work, next) := applyChoiceTask env pending.actionOwner pending.chooser pending.action ids
          (pending.continuation.resume ids) { res with combat, stream, sync, pending := none }
        pure (runCardTasks env pending.actionOwner stepIdx deferAutomatic pending.fuel work next)
    else pure (runCardTasks env pid stepIdx deferAutomatic cardWorkLimit after { res with combat })
  if let some err := ready.error then throw err
  return ready

/-- Settle automatic plays, in-hand effects and BeforeFlush, but keep the hand
    visible until all clients can switch to the enemy turn. -/
def execPlayerTurnEndPhaseOne (env : EffectEnv) (cs : CombatState) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) (sync : PlayerChoiceSynchronizer := {}) :
    Except String HeadlessCardResult := do
  let r : HeadlessCardResult := { combat := cs, accepted := true, stream := choiceStream, sync }
  unless cs.isInProgress do return r
  let combat ← prepareEnemyIntents env cs
  let players := if combat.currentSide == .player then combat.turnPlayers else []
  let work := players.foldr (fun p tail => CardTask.phase (.enter p.playerId true) :: tail)
    [.phase .beforeFlush]
  let p :: _ := combat.players | throw "missing combat players"
  runPhases env p.playerId stepIdx work { r with combat }

/-- `IllusionPower.cs:125–130` supplies a temporary move, not a separate turn. -/
private def reviveIllusion : EffectM Unit := do
  let ctx ← EffectM.getCtx
  let cs ← EffectM.getCombat
  let some actor := cs.findCreature ctx.actorCid | EffectM.fail "missing illusion actor"
  let cleared := cs.updateCreature actor.id fun c =>
    { c with powers := c.powers.map fun p =>
      { p with internalData := p.internalData.erase InternalKey.illusionReviving } }
  EffectM.setCombat (healWithHooks cleared (ctx.behaviorReg cleared) actor.id
    (Dec.ofNat (actor.maxHp - actor.currentHp)))

private def enemyMove (bp : MonsterBlueprint) (mi : MonsterInfo) (id : StateId) : Except String MonsterMove := do
  if id == "REVIVE_MOVE" then return { moveId := id, effect := reviveIllusion }
  let some effectId := (if id == "STUNNED" then mi.stunMoveId else some id) | return { moveId := id }
  let some move := bp.moveEffects effectId | throw s!"unmodeled monster move: {mi.modelId.entry}/{effectId}"
  return move

/-- `CombatManager.cs:1515–1532`, `Creature.cs:727–736`: iterate the original
    roster in order, but resolve each actor and its move at its own turn.
    Retained enemies can act at zero HP, unlike detached enemies and new summons. -/
private def takeEnemyTurn (env : EffectEnv) (stepIdx : Nat) (acc : HeadlessCardResult)
    (eid : CreatureId) : Except String HeadlessCardResult := do
  let s := acc.combat
  unless s.isInProgress do return acc
  let some enemy := s.enemies.find? (·.id == eid) | return acc
  let mi := enemy.monster.getD { modelId := enemy.modelId }
  if mi.spawnedThisTurn then return acc
  let some bp := env.monsterBlueprint mi.modelId | throw s!"unknown enemy: {mi.modelId.entry}"
  let (moveId, log, state) ← if mi.nextMoveId != "" then
      pure (mi.nextMoveId, mi.stateLog, s)
    else do
      let (id, sm, rng) ← rollEnemyMove s enemy bp mi
      pure (id, sm.stateLog, { s with monsterAiRng := s.monsterAiRng.map (fun _ => rng) })
  let move ← enemyMove bp mi moveId
  if state.shuffleRng.isNone && move.requiresShuffleRng then
    throw "missing Shuffle stream for enemy card placements"
  let acting := state.updateCreature eid fun c =>
    { c with monster := some { mi with
        currentMoveId := moveId, nextMoveId := "", intendsToAttack := false
        stunFollowUp := if transientMove moveId then mi.stunFollowUp else none
        stunMoveId := none, stateLog := if log.isEmpty && !transientMove moveId then [moveId] else log } }
  let target := (acting.allies.find? (fun c => c.isAlive && c.isPlayer)).map (·.id)
  let ctx := env.toEffectCtx none eid target (stepIdx := stepIdx)
  let targets := monsterPlayerTargets acting
  let entry := CombatHistoryEntryEx.monsterPerformedMove acting.roundNumber .enemy eid mi.modelId moveId targets
  let some first := acting.players.head? | throw "missing combat players"
  runPhases env first.playerId stepIdx [.runEffect ctx move.effect, .finishEnemyMove]
    { acc with combat := acting.beginCreatureAction eid, history := acc.history ++ [entry] }

private def runEnemyRoster (env : EffectEnv) (stepIdx : Nat) (deferPlayerSetup : Bool)
    (remaining : List CreatureId) (moved : HeadlessCardResult) : Except String HeadlessCardResult := do
  if let some pause := moved.pending then
    return { moved with pending := some { pause with resumeRound := some (.enemies remaining deferPlayerSetup) } }
  match remaining with
  | eid :: rest =>
      if !moved.combat.isInProgress then return moved
      let next ← takeEnemyTurn env stepIdx moved eid
      runEnemyRoster env stepIdx deferPlayerSetup rest next
  | [] =>
      let (csChecked, outcome) := if moved.outcome != .ongoing then (moved.combat, moved.outcome)
        else checkWinCondition (checkAllPlayersDead moved.combat) (env.behaviorReg moved.combat)
      if outcome != .ongoing || !csChecked.isInProgress then
        return { moved with combat := csChecked, outcome }
      else
        let (csEnemyEnd, outcome) ← runSideTurnEndLifecycle csChecked (env.behaviorReg csChecked) .enemy []
        if let some msg := csEnemyEnd.deathEffectError then throw msg
        if !csEnemyEnd.isInProgress then
          return { moved with combat := csEnemyEnd, outcome }
        else
          let csNextRound ← prepareEnemyIntents env (endEnemyTurn csEnemyEnd (env.behaviorReg csEnemyEnd) [])
            (newRound := true)
          if deferPlayerSetup then return { moved with combat := csNextRound }
          let next ← setupTurns env csNextRound (csNextRound.players.map (·.playerId)) 5 stepIdx
            moved.stream moved.sync false true
          return { next with
            history := moved.history ++ next.history, attributions := moved.attributions ++ next.attributions }

/-- Resume the round at the native flush barrier without rerunning turn-end hooks. -/
def execAfterPlayerTurnPhaseOne (env : EffectEnv) (phaseOne : HeadlessCardResult)
    (stepIdx : Nat := 0) (deferPlayerSetup : Bool := false) : Except String HeadlessCardResult := do
  if let some p := phaseOne.pending then
    return { phaseOne with pending := some { p with resumeRound := some (.flush deferPlayerSetup) } }
  let csPostChecked := phaseOne.combat
  if !csPostChecked.isInProgress then return phaseOne
  else
    let postHist := phaseOne.history
    let postAttrs := phaseOne.attributions
    let postStream := phaseOne.stream
    let sync := phaseOne.sync
    let result := fun combat history attributions stream outcome =>
      ({ combat, accepted := true, history, attributions, stream, sync, outcome } : HeadlessCardResult)
    let (csSide, outcome) ← endPlayerTurnPhaseTwo csPostChecked (env.behaviorReg csPostChecked)
    if let some msg := csSide.deathEffectError then throw msg
    if !csSide.isInProgress then
      return result csSide postHist postAttrs postStream outcome
    else if csSide.currentSide == .player then
      let activePids := csSide.extraTurnPlayers
      if deferPlayerSetup then return result csSide postHist postAttrs postStream .ongoing
      let next ← setupTurns env csSide activePids 5 stepIdx postStream sync false true
      return { next with history := postHist ++ next.history, attributions := postAttrs ++ next.attributions }
    else if csSide.currentSide != .enemy then
      return result csSide postHist postAttrs postStream outcome
    else
        let (csEnemyStart, outcome) := runSideTurnStartLifecycle csSide (env.behaviorReg csSide) .enemy []
        if let some msg := csEnemyStart.deathEffectError then throw msg
        if !csEnemyStart.isInProgress then return result csEnemyStart postHist postAttrs postStream outcome
        else
          runEnemyRoster env stepIdx deferPlayerSetup (csEnemyStart.enemies.map (·.id))
            (result csEnemyStart postHist postAttrs postStream .ongoing)

/-- Resume only the suspended tail, in the original action's resume slot. -/
def resumeCardPlay (env : EffectEnv) (cs : CombatState) (p : PendingCardChoice)
    (stepIdx : Nat) (stream : ChoiceStream) (sync : PlayerChoiceSynchronizer)
    (deferAutomatic : Bool := false) : Except String HeadlessCardResult := do
  let (ids, rest, sync) ← p.selection cs stream sync
  -- A thrown potion still credits its creator, not the new hook's owner.
  let creator := (p.continuation.effect.bind fun (ctx, _) => ctx.creatorPid).getD p.actionOwner
  let (work, next) := applyChoiceTask env creator p.chooser p.action ids (p.continuation.resume ids)
    { combat := cs, accepted := true, stream := rest, sync }
  let r := runCardTasks env p.actionOwner stepIdx deferAutomatic p.fuel work next
  if let some msg := r.error then throw msg
  match p.resumeRound with
  | none => pure r
  | some (.flush deferSetup) => execAfterPlayerTurnPhaseOne env r stepIdx deferSetup
  | some (.enemies remaining deferSetup) => runEnemyRoster env stepIdx deferSetup remaining r

/-- End the round and run enemy AI, retaining the next turn's choice continuation. -/
def execEnemyTurnResumable (env : EffectEnv) (cs : CombatState) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) (sync : PlayerChoiceSynchronizer := {})
    (deferPlayerSetup : Bool := false) : Except String HeadlessCardResult := do
  let phaseOne ← execPlayerTurnEndPhaseOne env cs stepIdx choiceStream sync
  execAfterPlayerTurnPhaseOne env phaseOne stepIdx deferPlayerSetup

/-- A synchronous round requires every nonautomatic turn choice in the supplied stream. -/
def execEnemyTurnHeadless (env : EffectEnv) (cs : CombatState) (stepIdx : Nat := 0)
    (choiceStream : ChoiceStream := []) :
    Except String (CombatState × List CombatHistoryEntryEx × List DamageAttribution × ChoiceStream × CombatOutcome) := do
  let r ← execEnemyTurnResumable env cs stepIdx choiceStream
  if let some p := r.pending then throw s!"missing card choice for player {p.chooser}, choice {p.choiceId}"
  return (r.combat, r.history, r.attributions, r.stream, r.outcome)

/-- Resumable player-turn setup supporting choices both before and after drawing. -/
def setupPlayerTurnResumable (env : EffectEnv) (cs : CombatState) (pid : PlayerId)
    (baseDraw : Nat := 5) (stepIdx : Nat := 0) (choiceStream : ChoiceStream := [])
    (sync : PlayerChoiceSynchronizer := {}) (deferAutomatic : Bool := false)
    (finishOpeningLifecycle : Bool := false) : Except String HeadlessCardResult :=
  setupTurns env cs [pid] baseDraw stepIdx choiceStream sync deferAutomatic finishOpeningLifecycle

/-- Stop before per-player setup so independent queues can reach their
    first pause in seat order (CombatManager.cs:793–805). -/
def prepareCombatOpening (env : EffectEnv) (cs : CombatState) (rs : RunState)
    (afterCreatureAdded : CombatState → CombatState) : Except String CombatState := do
  let cs ← prepareCombatRoom cs rs
  let cs := { cs with enemies := CombatState.orderEnemies cs.encounterSlots cs.enemies }
  -- DelicateFrond.cs:12–23 runs inside the ordinary listener snapshot, after
  -- creature setup. Each procurement can change subsequent listeners' state.
  let onStart := fun (s : CombatState) (ctx : ListenerCtx) => Id.run do
    if !(env.runRelic ctx.ref.modelId).fillPotionsBeforeCombat then return s
    let some pid := ctx.playerId | return { s with deathEffectError := some "missing procurement owner" }
    let some cid := ctx.ownerId | return { s with deathEffectError := some "missing procurement creature" }
    match EffectM.runSync (env.toEffectCtx (some pid) cid) { combat := s } EffectM.fillOpenPotionSlotsOutOfCombat with
    | .error msg => return { s with deathEffectError := some msg }
    | .ok state => return state.combat
  let opening := runCombatOpeningHooks cs rs env.behaviorReg afterCreatureAdded onStart
  if let some msg := opening.deathEffectError then throw msg
  prepareEnemyIntents env (prepareSideTurn opening (env.behaviorReg opening) .player)

/-- Resumable combat entry, including turn setup for each player and auto-pre-play. -/
def beginCombatResumable (env : EffectEnv) (cs : CombatState) (rs : RunState)
    (afterCreatureAdded : CombatState → CombatState := id)
    (choiceStream : ChoiceStream := []) (sync : PlayerChoiceSynchronizer := {}) :
    Except String HeadlessCardResult := do
  let start ← prepareCombatOpening env cs rs afterCreatureAdded
  setupTurns env start (start.players.map (·.playerId)) 5 0 choiceStream sync false true

end Sts2Model.Combat
