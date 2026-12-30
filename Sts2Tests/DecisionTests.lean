import Sts2Tests.Fixtures.RunFixture
import Sts2Model.Content.Encounters.Decisions

namespace Sts2Tests.DecisionTests

open Sts2Model.Core Sts2Model.Run Sts2Model.Content
open Sts2Tests.RunFixture (start begin env)

private def choose : Except String Bool := do
  let r ← start "05MF1ERX5VEU" 2 ⟨.dread, 10⟩
  let [p, other] := r.nav.runState.players | throw "expected two players"
  let action := PlayerAction.room (.ancient 0 (ModelId.mkRelic "PRECISE_SCISSORS"))
  let rules := vanillaDecisionRules
  let waiting := (← (DecisionPoint.room r).submit rules 0 action).point
  let .selection id domain := (← waiting.observe env 0).domain | throw "missing prompt"
  let [cid] ← domain.decode [1] | throw "missing card"
  let reply := PlayerAction.selection id [1]
  let committed := (← waiting.submit rules 0 reply).point
  let [after, untouched] := committed.run.nav.runState.players | throw "missing players"
  return waiting.run == r && !(waiting.submit rules 1 reply).isOk &&
    !(waiting.submit rules 0 (.selection (id + 1) [1])).isOk && !(waiting.submit rules 0 (.selection id [])).isOk &&
    !(committed.submit rules 0 reply).isOk && committed.run.choiceSync.getChoiceId p.playerId == id + 1 &&
    after.deck == p.deck.filter (·.instanceId != cid) && other == untouched

private def cut : Except String Bool := do
  let r ← begin 1 (.standard 10)
  let c :: _ ← r.nav.travelable env.runRelic | throw "missing first map vote"
  let rules := vanillaDecisionRules
  let here := DecisionPoint.room r
  let travel := PlayerAction.room (.map c)
  let first ← here.submit rules 0 travel
  let .combat b := first.point | throw "expected combat"
  let some setup := first.entry | throw "missing setup"
  let .combat q := (← first.point.observe env 0).domain | throw "missing combat decisions"
  let some card := q.actions.find? (fun a => match a with | .playCard .. => true | _ => false)
    | throw "no playable card"
  let next ← first.point.submit rules 0 (.combat card)
  let full ← DecisionPoint.replay rules here [(0, travel), (0, .combat card)]
  return setup.run.nav.currentCoord == c && b.run.mapSelection.counter == r.mapSelection.counter + 1 &&
    next.entry.isNone && next.point == full && !(first.point.submit rules 0 travel).isOk &&
    !(here.submit rules 0 (.combat card)).isOk

private def queuedEnd : Except String Bool := do
  let b ← Sts2Tests.RunFixture.first 1 (.standard 10)
  let some spray := instantiateCard "DAGGER_SPRAY" 1 1000 | throw "missing attack"
  let some block := instantiateCard "DEFEND_SILENT" 1 1001 | throw "missing skill"
  let cs := b.combat.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [spray, block] } }
  let lethal := { cs with enemies := cs.enemies.map fun c => { c with currentHp := 1, block := 0 } }
  let here := DecisionPoint.combat { b with combat := lethal }
  let rules := vanillaDecisionRules
  let attack := PlayerAction.combat (.playCard 1000)
  let skill := PlayerAction.combat (.playCard 1001)
  let .room won := (← here.submit rules 0 attack).point | throw "expected victory"
  let .room cancelled := (← here.submitQueue rules 0 [attack] true).point | throw "expected cancellation"
  let .room tail := (← here.submitQueue rules 0 [attack, skill]).point | throw "expected queued victory"
  let live := DecisionPoint.combat { b with combat := cs }
  let .combat next := (← live.submitQueue rules 0 [skill] true).point | throw "expected next turn"
  let normal ← live.submit rules 0 skill
  let ended ← normal.point.submit rules 0 (.combat .endTurn)
  return cancelled == { won with nextActionId := won.nextActionId + 1 } && tail == cancelled &&
    next.combat.roundNumber == cs.roundNumber + 1 && ended.point == .combat next &&
    !(live.submitQueue rules 0 [skill]).isOk && !(live.submitQueue rules 0 [skill, skill]).isOk &&
    !(live.submitQueue rules 0 [.combat .endTurn, skill]).isOk

def allDecisionTests : List (String × Bool) :=
  [("decision_reservation_owner_and_commit", choose), ("decision_split_replay_from_map_to_combat", cut),
   ("decision_queued_end_turn_or_combat_cancellation", queuedEnd)]
  |>.map fun (name, check) => (name, check.toOption == some true)

end Sts2Tests.DecisionTests
