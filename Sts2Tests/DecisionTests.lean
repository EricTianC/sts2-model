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

def allDecisionTests : List (String × Bool) :=
  [("decision_reservation_owner_and_commit", choose), ("decision_split_replay_from_map_to_combat", cut)]
  |>.map fun (name, check) => (name, check.toOption == some true)

end Sts2Tests.DecisionTests
