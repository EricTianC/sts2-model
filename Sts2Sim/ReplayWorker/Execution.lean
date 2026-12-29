import Sts2Sim.ReplayWorker.Snapshot
import Sts2Sim.ReplayWorker.Projection
import Sts2Sim.RunReplay

/-! Decode external inputs, drive combat, and retain already observed frames on failure. -/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat
open Sts2Model.Multiplayer Sts2Model.Replay

private def env := Driver.executable vanillaEffectEnv

namespace CombatSession

private def decodePayload (s : CombatSession) (pid : PlayerId) (kind : String) (step : Json) :
    Except String ReplayActionPayload := do
  match kind with
  | "play_card" =>
      let index : Nat ← getFieldReq step "card"
      let cid ← s.resolveCard index
      let entry : String ← getFieldReq step "entry"
      let some p := s.combat.findPlayer pid | throw s!"unknown player {pid}"
      let some pcs := p.combatState | throw "missing player combat state"
      let some card := pcs.piles.hand.find? (·.instanceId == cid) | throw s!"card {index} not in hand"
      unless card.modelId.entry == entry do
        throw s!"card {index}: expected {entry}, found {card.modelId.entry}"
      let target : Option Nat ← getFieldOpt step "target"
      pure (.playCard cid target)
  | "use_potion" =>
      let slot : Nat ← getFieldReq step "slot"
      let target : Option Nat ← getFieldOpt step "target"
      pure (.usePotion slot target)
  | "discard_potion" =>
      let slot : Nat ← getFieldReq step "slot"
      pure (.discardPotion slot)
  | "end_turn" => pure (.endPlayerTurn true)
  | "undo_end_turn" => pure .undoEndPlayerTurn
  | _ => throw s!"unsupported external input {kind}"

end CombatSession

private def stepIdOf (step : Json) : Except String Nat := do
  match ← getFieldOpt step "stepId" with
  | some id => pure id
  | none => getFieldReq step "seq"

private def decodeAnswer (s : CombatSession) (step : Json) : Except String (PlayerId × Nat × ChoiceResult) := do
  let pid ← getFieldReq step "player"
  let choiceId ← getFieldReq step "choice"
  let result ← decodeChoiceResult (← getFieldReq step "result")
  let result ← match result with
    | .cards ids => pure (ChoiceResult.cards (← ids.mapM s.resolveCard))
    | other => pure other
  return (pid, choiceId, result)

private def applyCombatStep (s : CombatSession) (step : Json) (first : Bool) :
    Except String (CombatSession × Bool) := do
  let kind : String ← getFieldReq step "kind"
  if !first && kind != "advance_turn" then s.toDriver.checkInput
  let d ← if first then
      unless kind == "begin" do throw "first step must be begin"
      s.toDriver.opening vanillaEffectEnv s.run (deferEnd := true)
    else if kind == "begin" then
      throw "begin must be the first step"
    else if kind == "advance_turn" then
      let choices : List Json ← getFieldD step "choices" []
      s.toDriver.advanceTurn vanillaEffectEnv (← choices.mapM (decodeAnswer s)) (deferEnd := true)
    else if kind == "resume_auto" then
      if (← getFieldOpt (α := Json) step "result").isSome then throw "automatic resume cannot supply an answer"
      s.toDriver.resumeAutomatic vanillaEffectEnv (← getFieldReq step "player") (← getFieldReq step "choice")
    else if kind == "answer" then
      let (pid, choiceId, result) ← decodeAnswer s step
      s.toDriver.answer vanillaEffectEnv pid choiceId result
    else
      let pid : Nat ← getFieldReq step "player"
      let payload ← s.decodePayload pid kind step
      s.toDriver.step vanillaEffectEnv pid payload (queued := ← getFieldD step "queued" false)
  pure ({ s with toDriver := d }, first || kind == "advance_turn")

open Sts2Sim.RunReplay in
private def playSteps (initial : CombatSession) (steps : List Json) : Playback Driver := do
  let mut session := initial
  let mut first := true
  let mut lastLabel := 0
  for step in steps do
    let stepId ← checked (stepIdOf step)
    let observe : Bool ← checked (getFieldD step "observe" true)
    let checkpoint : Option Nat ← checked (getFieldOpt step "checkpointSeq")
    let afterTurn : Option Nat ← checked (getFieldOpt step "afterTurnSeq")
    lastLabel := checkpoint.getD stepId
    let label := match checkpoint with
      | some cp => s!"seq {cp}"
      | none => s!"seq {stepId}"
    match applyCombatStep session step first with
    | .error msg =>
        throw s!"{label}: {msg}"
    | .ok (next, turnStarted) =>
        session := next
        first := false
        if observe then
          let frame ← checked (checkpointFrame env session stepId lastLabel)
          modify (·.push frame)
        -- CombatManager.cs:858–865,1648–1701. Only a forced turn end has
        -- another transition here. An observation must never cause a flush.
        if let some seq := afterTurn then
          unless observe && checkpoint.isSome && lastLabel < seq && turnStarted && session.toDriver.canFlush do
            throw s!"seq {seq}: no automatic turn end after {label}"
        if turnStarted then
          match session.toDriver.maybeEndPlayerPhase vanillaEffectEnv with
          | .ok d => session := { session with toDriver := d }
          | .error msg => throw s!"{label}: {msg}"
          if let some seq := afterTurn then
            lastLabel := seq
            let frame ← checked (checkpointFrame env session stepId seq)
            modify (·.push frame)
  if first then throw "no replay steps"
  if let some (_, pending) := session.pending.head? then
    throw s!"seq {lastLabel}: missing choice {pending.choiceId} for {pending.chooser}"
  return session.toDriver

def replayCombat (j : Json) : Except String Json := do
  let (session, steps) ← restoreCombat env j
  return RunReplay.response (playSteps session steps)

def playRoom (b : Sts2Model.Run.PartyBattle) (steps : List Json) : RunReplay.Playback Driver := do
  let [p] := b.combat.players | throw "expected solo battle"
  let some pcs := p.combatState | throw "missing combat state"
  let nav := b.run.nav
  let rng := nav.rngsFor p.playerId
  let some rewards := rng.rewards | throw "missing Rewards RNG"
  let some shops := rng.shops | throw "missing Shops RNG"
  let some transformations := rng.transformations | throw "missing Transformations RNG"
  let streams := [("Rewards", rewards), ("Shops", shops), ("Transformations", transformations)]
  let offset := nav.currentCoord.col + nav.currentCoord.row + nav.runState.currentActIndex
  playSteps {
    toDriver := b.toDriver, initialCards := .fromDraw pcs.piles.draw
    run := nav.runState, playerStreams := [(p.playerId, streams)], monsterStreams := []
    monsterSeed := nav.runState.runSeed + offset.toUInt64 } steps

def runStep (j : Json) : Except String Json := do
  let input ← restoreStep env j
  let result := execPlayCardHeadless env input.before input.pid input.cardId input.targetId
  if let some e := result.error then throw e
  unless result.accepted do
    return Json.mkObj [("status", .str "rejected"), ("error", .str "Lean rejected a completed play")]
  if result.pending.isSome then throw "play requires a choice"
  projectStep result.combat input.pid input.firstLocal input.firstNet

end Sts2Sim.ReplayWorker
