import Sts2Model.Run.CombatDecision
import Sts2Model.Run.RoomDecision
import Sts2Model.Run.PartyCombat

/-! Player inputs, distinct from room setup, automatic turns and recorder checkpoints.
    Decisions contain model identities; no UI labels, network card numbers or snapshots. -/
namespace Sts2Model.Run

open Core Model Combat

inductive PlayerAction where
  | room (action : RoomAction)
  | selection (choice : Nat) (positions : List Nat)
  | combat (input : ExpeditionCombatInput)
  deriving Repr, BEq

inductive ActionDomain where
  | room (offers : List RoomDecision)
  | selection (choice : Nat) (options : RoomSelection)
  | combat (options : CombatDecision)
  deriving Repr, BEq

/-- A seat sees a finite domain. A selector keeps the original candidate order;
    playlists with different orders are not identified as the same subset. -/
structure Observation where
  slot : Nat
  player : PlayerId
  domain : ActionDomain
  deriving Repr, BEq

def ActionDomain.admits : ActionDomain → PlayerAction → Bool
  | .room offers, .room action => offers.any (·.action == action)
  | .selection id options, .selection reply positions => id == reply && (options.decode positions).isOk
  | .combat options, .combat input => options.canSubmit input
  | _, _ => false

/-- CardSelectCmd.cs and PlayerChoiceSynchronizer.cs: a submitted room option
    may wait for a deck reply. Retain the pre-effect world, not a half-written
    deck or a hand-picked state to resume from. -/
inductive DecisionPoint where
  | room (run : PartyRun)
  | selection (run : PartyRun) (slot : Nat) (action : RoomAction) (options : RoomSelection)
  | combat (battle : PartyBattle)
  deriving Repr, BEq

structure DecisionRules where
  env : EffectEnv
  rooms : RoomHooks
  setup : PartyRun → Except String PartyBattle

/-- Entry is transient evidence for NetCombatCardDb.StartCombat: registered
    draw order belongs to setup, not the first hand after all opening hooks. -/
structure Transition where
  point : DecisionPoint
  entry : Option PartyBattle := none

namespace DecisionPoint

def run : DecisionPoint → PartyRun
  | .room r | .selection r .. => r
  | .combat b => b.run

def observe (s : DecisionPoint) (env : EffectEnv) (slot : Nat) : Except String Observation := do
  let some p := s.run.nav.runState.players[slot]? | throw "unknown decision seat"
  let domain ← match s with
    | .room r => do pure (ActionDomain.room (← r.roomDecisions env slot))
    | .selection r owner _ options => do
      unless slot == owner do throw "not the active chooser"
      pure (.selection (r.choiceSync.getChoiceId p.playerId) options)
    | .combat b => pure (.combat (CombatDecision.project b.toDriver env p.playerId))
  return ⟨slot, p.playerId, domain⟩

private def afterCombat (env : EffectEnv) (b : PartyBattle) : Except String DecisionPoint := do
  if b.outcome == .ongoing then return .combat b
  return .room (← b.settle env)

/-- A shared encounter is started once, even if the opening kills a player or
    suspends in a player prompt. It can only be settled by its own driver. -/
def enter (rules : DecisionRules) (r : PartyRun) : Except String Transition := do
  if r.encounter.isNone then return { point := .room r }
  let b ← rules.setup r
  let rs := { b.run.nav.runState with runModels := b.combat.runModels }
  let opening ← b.toDriver.opening rules.env rs
  let next := { b with toDriver := ← opening.runToInput rules.env }
  return ⟨← afterCombat rules.env next, some b⟩

-- CardReward.cs:203–253 and SpecialCardReward.cs. Only a card grid
-- synchronizes an index; a special card goes directly to the permanent deck.
private def reservesIndex (run : PartyRun) (slot : Nat) : RoomAction → Except String Bool
  | .relicCard .. | .bundle .. | .cardBack .. | .reroll .. | .sacrifice .. => .ok true
  | .claim i j (some _) => do
    let some r := (← run.atSeat slot).rewards[i]? | throw "missing reward"
    return !Expedition.isSpecialCard (← r.select j)
  | _ => .ok false

private def transact (rules : DecisionRules) (r : PartyRun) (slot : Nat) (action : RoomAction)
    (selection : Option (List Nat)) : Except String Transition := do
  let next ← r.applyRoom rules.env rules.rooms slot action selection
  enter rules next

private def execute (s : DecisionPoint) (rules : DecisionRules) (ob : Observation) (input : PlayerAction) :
    Except String Transition := do
  match s, ob.domain, input with
  | .room r, .room offers, .room action =>
    let some offer := offers.find? (·.action == action) | throw "unavailable room option"
    let r ← if ← reservesIndex r ob.slot action then
        r.reserveChoice ob.slot (r.choiceSync.getChoiceId ob.player)
      else pure r
    if let some options := offer.deck then
      return { point := .selection r ob.slot action options }
    transact rules r ob.slot action none
  | .selection r slot action options, .selection .., .selection id positions =>
    let selected ← options.decode positions
    transact rules (← r.reserveChoice slot id) slot action (some selected)
  | .combat b, .combat _, .combat action =>
    let next ← b.act rules.env ob.slot action
    return { point := ← afterCombat rules.env next }
  | _, _, _ => throw "wrong decision kind"

/-- A strategy may propose an action, never a replacement world or its own
    legality predicate. Even an old observation from the same seat is not authority. -/
def submit (s : DecisionPoint) (rules : DecisionRules) (slot : Nat) (input : PlayerAction) :
    Except String Transition := do
  let ob ← s.observe rules.env slot
  unless ob.domain.admits input do throw "action outside legal domain"
  s.execute rules ob input

/-- PlayCardAction.cs:61–90. Admission precedes execution: two clicks made
    before the first effect settles must each be presently legal. The queued
    play is rechecked in the new state, where it can cancel and consume an ID.
    The final click can also be EndPlayerTurnAction during the last play. -/
def submitQueue (s : DecisionPoint) (rules : DecisionRules) (slot : Nat) (plays : List PlayerAction)
    (endTurn : Bool := false) : Except String Transition := do
  let .combat battle := s | throw "card queue outside combat"
  let ob ← s.observe rules.env slot
  unless plays.length ≥ (if endTurn then 1 else 2) && plays.all ob.domain.admits &&
    (!endTurn || ob.domain.admits (.combat .endTurn)) do throw "unavailable card queue"
  let pairs ← plays.mapM fun a => do
    let .combat (.playCard cid target) := a | throw "not a card play"
    pure (cid, target)
  let ids := pairs.map Prod.fst
  unless ids.eraseDups.length == ids.length do throw "duplicate card in queue"
  let mut driver := battle.toDriver
  let turn := fun (d : Driver) => ((d.combat.findPlayer ob.player).bind (·.combatState)).map (·.turnNumber)
  for (card, target) in pairs do
    if driver.outcome != .ongoing then
      -- CombatEnded cancels the admitted tail; IDs survive room settlement.
      let (qs, _, _) := driver.queues.enqueue ob.player .combatPlayPhaseOnly true true (.playCard card target)
      driver := { driver with queues := qs }
    else
      unless driver.pending.isEmpty do throw "queue interrupted by selection"
      let queued ← driver.step rules.env ob.player (.playCard card target) true
      driver ← queued.runToInput rules.env
  if endTurn then
    unless driver.pending.isEmpty do throw "queue interrupted by selection"
    if driver.outcome != .ongoing || turn driver != turn battle.toDriver then
      -- EndPlayerTurnAction.cs:29–44 ignores a click from an earlier turn.
      let (qs, id, _) := driver.queues.enqueue ob.player .combatPlayPhaseOnly true false (.endPlayerTurn true)
      driver := { driver with queues := qs.popAction id }
    else
      driver ← ExpeditionCombatInput.endTurn.apply driver rules.env ob.player
  return { point := ← afterCombat rules.env { battle with toDriver := driver } }

/-- One shared operation joins the complete ballot in native seat order. -/
def ballot (s : DecisionPoint) (rules : DecisionRules) (votes : List (RoomAction × Option (List Nat))) :
    Except String Transition := do
  let .room r := s | throw "not waiting for room votes"
  enter rules (← r.applyBallot rules.env rules.rooms votes)

/-- Replay does not retain projections. A cut after any number of accepted
    actions can be continued without reinjecting model state or random draws. -/
def replay (rules : DecisionRules) (s : DecisionPoint) : List (Nat × PlayerAction) → Except String DecisionPoint
  | [] => .ok s
  | (slot, input) :: tail => do
    let next ← s.submit rules slot input
    replay rules next.point tail

end DecisionPoint
end Sts2Model.Run
