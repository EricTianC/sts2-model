import Sts2Model.Run.CombatSearch
import Sts2Sim.DecisionWire

/-! Read-only queries on a live combat. The transferable certificate uses only
    the same commands as the player; it contains neither a driver nor a score. -/
namespace Sts2Sim.RunSession

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Multiplayer Sts2Sim.ReplayWorker

private def encodeMove (domain : List Offer) (a : ExpeditionCombatInput) : Except String Json := do
  if let .answerCardChoice pid id answer := a then
    for o in domain do
      let .battle c := o.reply | continue
      unless c.chooser == pid && c.choiceId == id do continue
      let indices ← match answer with
        | .cards ids => ids.mapM fun cid => do
          let some i := c.cards.findIdx? (·.instanceId == cid) | throw "witness card is absent"
          pure i
        | .index i => pure [i]
        | .skipped => pure []
        | .creature _ => throw "unexpected creature selector"
      return Json.mkObj [("kind", toJson "answer_choice"), ("choice_id", toJson id), ("option_indices", toJson indices)]
  else
    for o in domain do
      if let .scalar (.combat b) := o.reply then
        if b == a then return o.json
  throw "witness command is absent from the current menu"

/-- Advance a copy to bind each *subsequent* card index or reservation against
    that decision, not the root. The independent checker starts over at root. -/
private def transcode {α β : Type} (root : CombatSession) (xs : List α)
    (bindMove : List Offer → α → Except String (ExpeditionCombatInput × β)) :
    Except String (List β) := do
  let env := vanillaEffectEnv
  let pid ← CombatSearch.solo root.toDriver env
  let mut cur := root
  let mut result := []
  for x in xs do
    let q := CombatDecision.project cur.toDriver env pid
    let (cmd, val) ← bindMove (← battleOffers cur q) x
    unless q.canSubmit cmd do throw "illegal witness command"
    let next ← cmd.apply cur.toDriver env pid
    cur := { cur with toDriver := next }
    result := val :: result
  return result.reverse

private def stats (s : CombatSearch.Stats) : Json := Json.mkObj [
  ("nodes", toJson s.nodes), ("deepest", toJson s.deepest), ("depth_cuts", toJson s.depthCuts),
  ("cycles", toJson s.cycles), ("rejected", toJson s.rejected), ("dead_ends", toJson s.deadEnds),
  ("defeats", toJson s.defeats), ("first_error", toJson s.firstError)]

private def reason : CombatSearch.Stop → String
  | .nodeLimit => "node_limit"
  | .depthLimit => "depth_limit"
  | .executionError => "execution_error"
  | .noDecisions => "no_decisions"
  | .exhausted => "exhausted"

def solveFight (root : CombatSession) (req : Json) : Except String Json := do
  let limits : CombatSearch.Limits := ⟨← field req "max_nodes", ← field req "max_depth"⟩
  match ← CombatSearch.plan root.toDriver vanillaEffectEnv limits with
  | .incomplete why info =>
    return Json.mkObj [("status", toJson "incomplete"), ("reason", toJson (reason why)), ("stats", stats info)]
  | .won xs _ info =>
    let actions ← transcode root xs fun menu cmd => do pure (cmd, ← encodeMove menu cmd)
    return Json.mkObj [("status", toJson "won"), ("actions", toJson actions), ("stats", stats info)]

def checkFight (root : CombatSession) (req : Json) : Except String Json := do
  let actions : List Json ← field req "actions"
  let xs ← transcode root actions fun menu payload => do
    let .combat cmd ← decode menu payload | throw "not a combat command"
    pure (cmd, cmd)
  let final ← CombatSearch.check root.toDriver vanillaEffectEnv xs
  let [p] := final.combat.players | throw "missing combat owner"
  let some hero := final.combat.findCreature p.creatureId | throw "missing combat hero"
  return Json.mkObj [("status", toJson "verified"), ("outcome", toJson "victory"),
    ("steps", toJson xs.length), ("hp", toJson hero.currentHp), ("round", toJson final.combat.roundNumber)]

end Sts2Sim.RunSession
