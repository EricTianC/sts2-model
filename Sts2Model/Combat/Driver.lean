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
  (cs.findCreature p.creatureId).any Creature.isAlive && !ready cs p.playerId

def legalTarget (cs : CombatState) (p : Player) (kind : TargetType) (target : Option CreatureId) : Bool :=
  let living := target.bind cs.findCreature |>.filter Creature.isAlive
  match kind with
  | .anyEnemy => living.any fun c => c.side == .enemy && c.isHittableFlag
  | .anyAlly => living.any fun c => c.isPlayer && c.id != p.creatureId
  | .anyPlayer => living.any Creature.isPlayer
  | .osty => living.any fun c => c.petOwnerId == some p.playerId
  | .self => target.isNone || target == some p.creatureId
  | _ => target.isNone

/-- Only the headless programs are executable, including nested automatic plays. -/
def executable (env : EffectEnv) : EffectEnv :=
  { env with
    cardEffect := fun c => (env.cardEffect c).filter (!·.isOpaque)
    potionEffect := fun id => (env.potionEffect id).filter (!·.isOpaque) }

/-- CombatManager.cs:833–836, 963–983: dead seats cannot undo. -/
private def finishAction (s : Driver) (id : Option Nat) (r : HeadlessCardResult) :
    Except String Driver := do
  if let some err := r.error then throw err
  if let some err := r.combat.deathEffectError then throw err
  unless r.stream.isEmpty do throw "unconsumed combat choices"
  let mut qs := s.queues
  let mut pending := s.pending
  if let some choice := r.pending then
    let actionId ← match id with
      | some current => pure current
      | none => do
        let (q, action, true) := qs.enqueue choice.actionOwner .combat false false (.hookAction qs.nextHookId)
          | throw "cannot queue combat hook"
        qs := { q.beginExecuting action with nextHookId := qs.nextHookId + 1 }
        pure action
    let (paused, true) := qs.pauseActionForPlayerChoice actionId
      { cancelPlayCardActions := choice.action.cancelsOtherPlays } | throw "choice has no executing action"
    qs := paused
    pending := pending ++ [(actionId, choice)]
  else if let some action := id then
    qs := qs.popAction action
  let cs := if r.outcome == .ongoing then r.combat.players.foldl (fun state p =>
      if (state.findCreature p.creatureId).any Creature.isDead then setReadyToEndTurn state p.playerId false
      else state) r.combat else r.combat
  if r.outcome != .ongoing then
    qs := qs.combatEnded
    pending := []
  pure { s with combat := cs, queues := qs, sync := r.sync, pending, outcome := r.outcome }

private def enterPlay (s : Driver) (env : EffectEnv) (pid : PlayerId) :
    Except String Driver := do
  if s.outcome != .ongoing || s.pending.any (fun x => x.2.actionOwner == pid) then pure s
  else
    let some p := s.combat.findPlayer pid | throw "missing turn participant"
    if !waitingFor s.combat p then pure s
    else
      s.finishAction none (← runAutoPhase env s.combat pid false s.queues.nextActionId s.sync)

/-- CombatManager.cs:799–865. Set up every participant to first pause or
    completion. The side starts once, before any paused setup is resumed. -/
private def setupTurn (s : Driver) (env : EffectEnv) : Except String Driver := do
  let active := s.combat.players.filter (waitingFor s.combat)
  let mut next := s
  for p in active do
    let r ← setupPlayerTurnResumable env next.combat p.playerId 5 next.queues.nextActionId [] next.sync
    next ← next.finishAction none r
    if next.outcome != .ongoing then return next
  let (combat, outcome) := runSideTurnStartLifecycle next.combat (env.behaviorReg next.combat)
    .player [] (some (active.map (·.creatureId)))
  next ← next.finishAction none { combat, outcome, sync := next.sync }
  for p in active do
    next ← next.enterPlay env p.playerId
  pure next

def opening (s : Driver) (env : EffectEnv) (run : RunState) : Except String Driver := do
  let combat ← prepareCombatOpening env s.combat run (runMonsterRoomEntry env)
  { s with combat }.setupTurn env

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

private def maybeEndPlayerPhase (s : Driver) (env : EffectEnv) : Except String Driver := do
  unless s.canFlush do return s
  if rippleBasinTurnNeedsHistory s.combat then throw "missing combat history for turn-end Ripple Basin"
  let combat ← prepareEnemyIntents env s.combat
  let mut next := { s with combat }
  for p in combat.players do
    let r ← runAutoPhase env next.combat p.playerId true next.queues.nextActionId next.sync
    next ← next.finishAction none r
    if next.outcome != .ongoing then return next
  next.joinPostPlay env

/-- Resume after BeforeFlush. The enemy's input stream belongs to this
    phase; leftover answers must not leak into the next player setup. -/
def advanceTurn (s : Driver) (env : EffectEnv) (stream : ChoiceStream) :
    Except String Driver := do
  unless s.awaitingFlush do throw "players are not ready to switch sides"
  for e in s.combat.enemies do
    let mid := (e.monster.map (·.modelId)).getD e.modelId
    if e.isAlive && (env.monsterBlueprint mid).isNone then
      throw s!"unknown enemy: {mid.entry}"
  let r ← execAfterPlayerTurnPhaseOne env { combat := s.combat, sync := s.sync, stream }
    s.queues.nextActionId true
  let post ← finishAction { s with awaitingFlush := false } none r
  if post.outcome == .ongoing then post.setupTurn env else pure post

def checkInput (s : Driver) : Except String Unit := do
  if s.awaitingFlush then throw "expected advance_turn before next input"
  unless s.outcome == .ongoing && s.combat.isInProgress do throw "combat is over"

/-- Queue and execute one externally supplied player action. -/
def step (s : Driver) (env : EffectEnv) (pid : PlayerId) (payload : ReplayActionPayload) :
    Except String Driver := do
  s.checkInput
  let cs := s.combat
  let some p := cs.findPlayer pid | throw s!"unknown player {pid}"
  unless (cs.findCreature p.creatureId).any Creature.isAlive do throw "player is down"
  let some pcs := p.combatState | throw "missing player combat state"
  unless cs.currentSide == .player && pcs.phase == .play do throw "not in play phase"
  if let some (_, pending) := s.pending.find? (fun x => x.2.actionOwner == pid) then
    throw s!"missing choice {pending.choiceId} for {pending.chooser}"
  if ready cs pid && payload != .undoEndPlayerTurn then throw "player already ended turn"
  let isCard := match payload with | .playCard .. => true | _ => false
  let (qs, id, true) := s.queues.enqueue pid .combatPlayPhaseOnly true isCard payload
    | throw "action rejected"
  let (qs, some action) := qs.getReadyAction | throw "queue is paused"
  unless action.actionId == id do throw "earlier action must execute first"
  let base := { s with queues := qs.beginExecuting id }
  let r ← match action.payload with
    | .playCard id target =>
        let some card := pcs.piles.hand.find? (·.instanceId == id) | throw "card instance is not in hand"
        let targetType := (env.behaviorReg cs card.modelId).cardTargetType cs card
        unless legalTarget cs p targetType target do throw s!"invalid target for {card.modelId.entry}"
        let some spec := env.cardEffect card | throw s!"unmodeled card: {card.modelId.entry}"
        if spec.isOpaque then throw s!"unmodeled card operation: {card.modelId.entry}"
        let r := execPlayCardHeadless (executable env) cs p.playerId id
          (if targetType == .self then some p.creatureId else target) 0 [] s.sync
        if !r.accepted && r.error.isNone then throw s!"card cannot be played: {card.modelId.entry}"
        pure r
    | .usePotion slot target =>
        let some pot := p.potions[slot]?.join | throw "empty potion slot"
        let some prog := env.potionEffect pot.modelId | throw s!"unmodeled potion: {pot.modelId.entry}"
        if prog.isOpaque then throw s!"unmodeled potion operation: {pot.modelId.entry}"
        let r := execUsePotionResumable (executable env) cs p.playerId slot target 0 [] s.sync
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
  let next ← base.finishAction (some id) r
  next.maybeEndPlayerPhase env

/-- The answering player can differ from the owner of the continuation. -/
def answer (s : Driver) (env : EffectEnv) (pid : PlayerId)
    (choiceId : Nat) (result : ChoiceResult) : Except String Driver := do
  s.checkInput
  let some (old, choice) := s.pending.find? (fun x => x.2.accepts s.combat pid choiceId result)
    | throw s!"invalid choice {choiceId} for player {pid}"
  let (qs, id) := s.queues.resumeAction old
  let (qs, some action) := qs.getReadyAction | throw "no action to resume"
  unless action.actionId == id do throw "resumption out of order"
  let sync := s.sync.recordChoice pid choiceId result
  let r ← resumeCardPlay (executable env) s.combat choice id [(pid, choiceId, result)] sync
  let resumed ← finishAction
    { s with queues := qs.beginExecuting id, pending := s.pending.filter (·.1 != old) } (some id) r
  if let .hookAction _ := action.payload then
    let some pcs := (s.combat.findPlayer action.ownerId).bind (·.combatState)
      | throw "missing suspended player"
    if pcs.phase == .autoPostPlay then return ← resumed.joinPostPlay env
    if pcs.phase != .autoPrePlay then
      return ← (← resumed.enterPlay env action.ownerId).maybeEndPlayerPhase env
  resumed.maybeEndPlayerPhase env

end Driver
end Sts2Model.Combat
