import Sts2Model.Combat.CardExec

namespace Sts2Model.Combat

open Sts2Model.Core Sts2Model.Model Sts2Model.Command Sts2Model.Multiplayer

/-- The queue, suspended actions, choice cursor and combat advance together.
    BeforeFlush is an observation boundary, not a second end-turn command. -/
structure Driver where
  combat : CombatState
  queues : ActionQueueSet
  sync : PlayerChoiceSynchronizer
  pending : List (Nat × PendingCardChoice) := []
  waitingHooks : List (Nat × PendingCardChoice) := []
  outcome : CombatOutcome := .ongoing
  awaitingFlush : Bool := false
  deriving Repr, BEq

namespace Driver

def init (cs : CombatState) (sync : PlayerChoiceSynchronizer)
    (actionId hookId : Nat := 0) : Driver :=
  let qs := ActionQueueSet.init (cs.players.map (·.playerId)) actionId hookId
  { combat := cs, queues := qs.setUpForCombat.combatStarted, sync }

def ready (cs : CombatState) (pid : PlayerId) : Bool :=
  cs.turnReady.any fun r => r.playerId == pid && r.readyToEnd

def waitingFor (cs : CombatState) (p : Player) : Bool :=
  cs.takesPlayerTurn p.playerId && (cs.findCreature p.creatureId).any Creature.isAlive && !ready cs p.playerId

/-- CardModel.cs:1954–1978 and NTargetManager.cs:399–403,509–536: only
    AnyEnemy and AnyAlly prompt for a creature. A self card has no picker. -/
def legalTarget (cs : CombatState) (p : Player) (kind : TargetType) (target : Option CreatureId) : Bool :=
  let living := target.bind cs.findCreature |>.filter Creature.isAlive
  match kind with
  | .anyEnemy => living.any fun c => c.side == .enemy && c.isHittableFlag
  | .anyAlly => living.any fun c => c.isPlayer && c.id != p.creatureId
  | .self => target.isNone || target == some p.creatureId
  | _ => target.isNone

/-- Only the headless programs are executable, including nested automatic plays. -/
def executable (env : EffectEnv) : EffectEnv :=
  { env with
    cardEffect := fun c => (env.cardEffect c).filter (!·.isOpaque)
    potionEffect := fun id => (env.potionEffect id).filter (!·.isOpaque) }

private def finishAction (s : Driver) (parent : Option QueuedAction) (r : HeadlessCardResult) :
    Except String Driver := do
  if let some err := r.error then throw err
  if let some err := r.combat.deathEffectError then throw err
  if let (pid, cid, _) :: _ := r.stream then
    if let some p := r.pending then
      throw s!"invalid player choice {cid} for {pid}: expected {p.choiceId} for {p.chooser}"
    throw "unconsumed combat choices"
  let (queues, hooks) ← enqueueBranches s.queues (parent.elim .combat (·.actionType)) s.waitingHooks r.branches
  let mut qs := queues
  let mut pending := s.pending
  if let some choice := r.pending then
    let actionId ← match parent with
      | some current => pure current.actionId
      | none => do
        let (q, action) ← enqueueChoiceHook qs choice.actionOwner .combat
        qs := q.beginExecuting action
        pure action
    let (paused, true) := qs.pauseActionForPlayerChoice actionId
      { cancelPlayCardActions := choice.action.cancelsOtherPlays } | throw "choice has no executing action"
    qs := paused
    pending := pending ++ [(actionId, choice)]
  else if let some action := parent then
    qs := qs.popAction action.actionId
  let mut waitingHooks := []
  if r.outcome != .ongoing then
    qs := qs.combatEnded
    pending := []
  else
    for (action, choice) in hooks do
      -- A second hook for the same seat cannot open a second selector while
      -- the first is still up. Revisit it when the earlier action is popped.
      if qs.queues.any (fun q => q.actions.head?.any (·.actionId == action)) then
        let (paused, true) := (qs.beginExecuting action).pauseActionForPlayerChoice action
          { cancelPlayCardActions := choice.action.cancelsOtherPlays } | throw "cannot pause choice hook"
        qs := paused
        pending := pending ++ [(action, choice.openHook r.combat)]
      else waitingHooks := (action, choice) :: waitingHooks
  pure { s with combat := r.combat, queues := qs, sync := r.sync, pending, outcome := r.outcome,
                waitingHooks := waitingHooks.reverse }

private def enterPlay (s : Driver) (env : EffectEnv) (pid : PlayerId) :
    Except String Driver := do
  if s.outcome != .ongoing || s.pending.any (fun x => x.2.actionOwner == pid) then pure s
  else
    let some p := s.combat.findPlayer pid | throw "missing turn participant"
    if !waitingFor s.combat p then pure s
    else
      s.finishAction none (← runAutoPhase env s.combat pid false s.queues.nextActionId s.sync true)

/-- CombatManager.cs:799–865. Set up every participant to first pause or
    completion. The side starts once, before any paused setup is resumed. -/
private def setupTurn (s : Driver) (env : EffectEnv) : Except String Driver := do
  let active := s.combat.turnPlayers
  let mut next := s
  for p in active do
    let r ← setupPlayerTurnResumable env next.combat p.playerId 5 next.queues.nextActionId [] next.sync true
    next ← next.finishAction none r
    if next.outcome != .ongoing then return next
  let (combat, outcome) := runSideTurnStartLifecycle next.combat (env.behaviorReg next.combat)
    .player [] (some (active.map (·.creatureId)))
  next ← next.finishAction none { combat, outcome, sync := next.sync }
  if !next.pending.isEmpty then
    next := { next with pending := next.pending.map fun (id, p) => (id, p.openAfterSetup combat) }
  for p in active do
    next ← next.enterPlay env p.playerId
  pure next

/-- Only the last ready seat may cross the flush barrier, and no choice
    may be abandoned, even when its chooser is not the action owner. -/
def canFlush (s : Driver) : Bool :=
  s.outcome == .ongoing && !s.awaitingFlush && s.pending.isEmpty && !s.combat.players.any (waitingFor s.combat)

/-- Once post-play has started, an internal card selector may undo ready
    (CardSelectCmd.cs:862). Its completion, not a second ready vote, joins
    the post-play contexts before BeforeFlush (CombatManager.cs:1648–1668). -/
def postPlayComplete (s : Driver) : Bool :=
  s.outcome == .ongoing && s.pending.isEmpty && !s.awaitingFlush

private def joinPostPlay (s : Driver) (env : EffectEnv) : Except String Driver := do
  unless s.postPlayComplete do return s
  let ready ← s.finishAction none (← finishPlayerTurnEndPhaseOne env s.combat s.sync)
  pure { ready with awaitingFlush := ready.outcome == .ongoing }

def maybeEndPlayerPhase (s : Driver) (env : EffectEnv) : Except String Driver := do
  unless s.canFlush do return s
  if rippleBasinTurnNeedsHistory s.combat then throw "missing combat history for turn-end Ripple Basin"
  let combat ← prepareEnemyIntents env s.combat
  let mut next := { s with combat }
  for p in combat.turnPlayers do
    let r ← runAutoPhase env next.combat p.playerId true next.queues.nextActionId next.sync true
    next ← next.finishAction none r
    if next.outcome != .ongoing then return next
  next.joinPostPlay env

/-- CombatManager.cs:865 publishes TurnStarted before processing a forced end.
    A recorder projects this boundary and then calls maybeEndPlayerPhase. -/
private def startPlayerSide (s : Driver) (env : EffectEnv) (deferEnd : Bool) : Except String Driver := do
  let started ← s.setupTurn env
  if deferEnd then pure started else started.maybeEndPlayerPhase env

def opening (s : Driver) (env : EffectEnv) (run : RunState) (deferEnd : Bool := false) : Except String Driver := do
  let combat ← prepareCombatOpening env s.combat run (runMonsterRoomEntry env)
  { s with combat }.startPlayerSide env deferEnd

/-- Resume after BeforeFlush. The enemy's input stream belongs to this
    phase; leftover answers must not leak into the next player setup. -/
def advanceTurn (s : Driver) (env : EffectEnv) (stream : ChoiceStream)
    (deferEnd : Bool := false) : Except String Driver := do
  unless s.awaitingFlush do throw "players are not ready to switch sides"
  let r ← execAfterPlayerTurnPhaseOne env { combat := s.combat, sync := s.sync, stream }
    s.queues.nextActionId true
  let post ← finishAction { s with awaitingFlush := false } none r
  if post.outcome == .ongoing && post.pending.isEmpty then post.startPlayerSide env deferEnd else pure post

def checkInput (s : Driver) : Except String Unit := do
  if s.awaitingFlush then throw "expected advance_turn before next input"
  unless s.outcome == .ongoing && s.combat.isInProgress do throw "combat is over"

/-- ActionQueueSet.cs:195–235. Check the player and queue at the input
    boundary without beginning execution or committing the new action ID. -/
def prepareAction (s : Driver) (pid : PlayerId) (payload : ReplayActionPayload) :
    Except String (Player × PlayerCombatState × ActionQueueSet × QueuedAction) := do
  s.checkInput
  let cs := s.combat
  let some p := cs.findPlayer pid | throw s!"unknown player {pid}"
  unless (cs.findCreature p.creatureId).any Creature.isAlive do throw "player is down"
  let some pcs := p.combatState | throw "missing player combat state"
  unless cs.currentSide == .player && cs.takesPlayerTurn pid && pcs.phase == .play do throw "not in play phase"
  if let some (_, pending) := s.pending.find? (fun x => x.2.actionOwner == pid) then
    throw s!"missing choice {pending.choiceId} for {pending.chooser}"
  if ready cs pid && payload != .undoEndPlayerTurn then throw "player already ended turn"
  let isCard := match payload with | .playCard .. => true | _ => false
  let (qs, id, true) := s.queues.enqueue pid .combatPlayPhaseOnly true isCard payload
    | throw "action rejected"
  let (qs, some action) := qs.getReadyAction | throw "queue is paused"
  unless action.actionId == id do throw "earlier action must execute first"
  return (p, pcs, qs, action)

/-- Queue and execute one externally supplied player action. -/
def step (s : Driver) (env : EffectEnv) (pid : PlayerId) (payload : ReplayActionPayload)
    (queued : Bool := false) : Except String Driver := do
  let (p, pcs, qs, action) ← s.prepareAction pid payload
  let cs := s.combat
  let id := action.actionId
  let base := { s with queues := qs.beginExecuting id }
  -- CardSelectCmd.cs:663–704 signals both boundaries even for empty or
  -- forced picks. A party action must resume through the shared queue;
  -- solo inputs retain their inline automatic selections.
  let deferAutomatic := cs.players.length > 1
  let r ← match action.payload with
    | .playCard id target =>
        -- PlayCardAction.cs:63–90. Admission was checked at enqueue time.
        -- A preceding action can move the card or kill its target.
        let some card := pcs.piles.hand.find? (·.instanceId == id) | do
          if !queued then throw "card instance is not in hand"
          return { s with queues := qs.popAction action.actionId }
        let targetType := (env.behaviorReg cs card.modelId).cardTargetType cs card
        unless legalTarget cs p targetType target do
          if !queued then throw s!"invalid target for {card.modelId.entry}"
          return { s with queues := qs.popAction action.actionId }
        let some spec := env.cardEffect card | throw s!"unmodeled card: {card.modelId.entry}"
        if spec.isOpaque then throw s!"unmodeled card operation: {card.modelId.entry}"
        let r := execPlayCardHeadless (executable env) cs p.playerId id
          (if targetType == .self then some p.creatureId else target) 0 [] s.sync deferAutomatic
        -- PlayCardAction.cs:85–89 rechecks playability when the action reaches
        -- the front. A cancelled play still consumes the queued action ID.
        if !queued && !r.accepted && r.error.isNone then throw s!"card cannot be played: {card.modelId.entry}"
        pure r
    | .usePotion slot target =>
        let some pot := p.potions[slot]?.join | throw "empty potion slot"
        let some prog := env.potionEffect pot.modelId | throw s!"unmodeled potion: {pot.modelId.entry}"
        if prog.isOpaque then throw s!"unmodeled potion operation: {pot.modelId.entry}"
        let r := execUsePotionResumable (executable env) cs p.playerId slot target 0 [] s.sync deferAutomatic
        if !r.accepted && r.error.isNone then throw s!"potion cannot be used: {pot.modelId.entry}"
        pure r
    | .discardPotion slot =>
        let (next, ok) := discardCombatPotion cs env.behaviorReg p.playerId slot
        unless ok do throw "empty potion slot"
        let (checked, outcome) := checkWinCondition (checkAllPlayersDead next) (env.behaviorReg next)
        pure { combat := checked, outcome, sync := s.sync, accepted := true }
    | .endPlayerTurn canBackOut =>
        pure { combat := setReadyToEndTurn cs pid canBackOut, sync := s.sync, accepted := true }
    | .undoEndPlayerTurn => do
        let (next, ok) := tryUndoReadyToEndTurn cs pid
        unless ok do throw "cannot undo end turn"
        pure { combat := next, sync := s.sync, accepted := true }
    | _ => throw "not a player combat action"
  let next ← base.finishAction (some action) r
  next.maybeEndPlayerPhase env

/-- Only the selector at the front of its seat's queue can consume an answer. -/
def prepareResume (s : Driver) (old : Nat) : Except String (ActionQueueSet × QueuedAction) := do
  let (qs, id) := s.queues.resumeAction old
  let (qs, some action) := qs.getReadyAction | throw "no action to resume"
  unless action.actionId == id do throw "resumption out of order"
  return (qs, action)

/-- HookPlayerChoiceContext.cs:178–227. A queued automatic pick resumes without
    a network answer. Only a real answer may be added to the choice log. -/
private def resumeChoice (s : Driver) (env : EffectEnv) (pid : PlayerId)
    (choiceId : Nat) (result : Option ChoiceResult) : Except String Driver := do
  s.checkInput
  let some (old, choice) := s.pending.find? (fun x => match result with
    | some answer => x.2.accepts s.combat pid choiceId answer
    | none => x.2.automatic && x.2.chooser == pid && x.2.choiceId == choiceId)
    | throw s!"invalid choice {choiceId} for player {pid}"
  let (qs, action) ← s.prepareResume old
  let id := action.actionId
  let phase := ((s.combat.findPlayer action.ownerId).bind (·.combatState)).map (·.phase)
  -- Setup uses the same hook context across *all* start listeners. Even an
  -- empty second selector pauses the resumed action (CombatManager.cs:799–845;
  -- HookPlayerChoiceContext.cs:178–227). Solo plays still select inline.
  let deferAutomatic := phase == some .start || phase == some .autoPrePlay || phase == some .autoPostPlay ||
    (action.actionType == .combatPlayPhaseOnly && s.combat.players.length > 1)
  let stream := result.toList.map (fun answer => (pid, choiceId, answer))
  let r ← resumeCardPlay (executable env) s.combat choice id stream s.sync deferAutomatic
  let resumed ← finishAction
    { s with queues := qs.beginExecuting id, pending := s.pending.filter (·.1 != old) } (some action) r
  if s.combat.currentSide == .enemy then
    if resumed.outcome != .ongoing || !resumed.pending.isEmpty then return resumed
    return ← resumed.startPlayerSide env false
  if let .hookAction _ := action.payload then
    let some current := phase | throw "missing suspended player"
    if current == .autoPostPlay then return ← resumed.joinPostPlay env
    if current != .autoPrePlay && current != .play then
      return ← (← resumed.enterPlay env action.ownerId).maybeEndPlayerPhase env
  resumed.maybeEndPlayerPhase env

def answer (s : Driver) (env : EffectEnv) (pid : PlayerId)
    (choiceId : Nat) (result : ChoiceResult) : Except String Driver :=
  s.resumeChoice env pid choiceId (some result)

def resumeAutomatic (s : Driver) (env : EffectEnv) (pid : PlayerId) (choiceId : Nat) : Except String Driver :=
  s.resumeChoice env pid choiceId none

/-- CombatManager.cs:1068–1090,1563–1569: after phase one completes, every
    non-replay peer (including downed and extra-turn spectators) enqueues a
    ReadyToBeginEnemyTurnAction. At the barrier these non-player actions only
    join the same signal. Drain the batch without constructing temporary queues. -/
def enemyReadyQueues (s : Driver) : ActionQueueSet :=
  if s.awaitingFlush then
    { s.queues with nextActionId := s.queues.nextActionId + s.combat.players.length }
  else s.queues

/-- Non-recording hosts drain internal hook resumes and forced turns until the
    next player input. Enemy answers belong to the first flush only. -/
def runToInput (s : Driver) (env : EffectEnv) (stream : ChoiceStream := []) (fuel : Nat := 2048) :
    Except String Driver := do
  match fuel with
  | 0 => throw "automatic combat steps exceeded the execution limit"
  | n + 1 =>
    if let some (_, p) := s.pending.find? (·.2.automatic) then
      return ← (← s.resumeAutomatic env p.chooser p.choiceId).runToInput env stream n
    if s.awaitingFlush then
      let next ← { s with queues := s.enemyReadyQueues }.advanceTurn env stream
      return ← next.runToInput env [] n
    unless stream.isEmpty do throw "enemy choices before all players ready"
    return s

end Driver
end Sts2Model.Combat
