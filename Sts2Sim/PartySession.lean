import Sts2Sim.PartySessionView

/-! A live party is a single seeded model, not a collection of solo replays.
    Individual votes are replaceable until the last one arrives. Only the full,
    seat-ordered ballot can consume the synchronizer RNG and enter a room. -/
namespace Sts2Sim.PartySession

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Combat Sts2Model.Content
open Sts2Sim.ReplayWorker Sts2Sim.RunSession

private def env := vanillaEffectEnv
private def rules := vanillaDecisionRules

private def isBallot : RoomAction → Bool
  | .map _ | .event _ _ _ _ true | .treasure _ | .advanceAct | .confirmVictory => true
  | _ => false

private def menu (session : Session) (slot : Nat) : Except String (List Offer) := do
  let point := session.point
  let r := point.run
  let s ← r.atSeat slot
  let p ← s.singlePlayer
  let id := r.choiceSync.getChoiceId p.playerId
  let ballot := session.ballot
  if !ballot.prompts.isEmpty then
    let some (some prompt) := ballot.prompts[slot]? | return []
    return ← offers s none ⟨slot, p.playerId, .selection id prompt⟩ id
  if let some (_, prompt) := session.selections.lookup slot then
    return ← offers s none ⟨slot, p.playerId, .selection id prompt⟩ id
  let ob ← point.observe env slot
  let .room ds := ob.domain | return ← offers s session.fight ob id
  let some vote := ballot.votes[slot]? | throw "unknown ballot seat"
  let mut standard := []
  let mut extra := []
  for d in ds do
    if vote == some d.action then continue
    match d.action with
    | .mend target =>
      let json := Json.mkObj [("kind", toJson "rest"), ("option", toJson "MEND"), ("target_seat", toJson target)]
      extra := (⟨json, .scalar (.room d.action)⟩ : Offer) :: extra
    | .treasure (some i) =>
      let some relic := r.treasureRelics[i]? | throw "missing chest offer"
      let json := Json.mkObj [("kind", toJson "take_treasure"), ("index", toJson i), ("entry", toJson relic.entry)]
      extra := (⟨json, .scalar (.room d.action)⟩ : Offer) :: extra
    | _ => standard := d :: standard
  return (← offers s none { ob with domain := .room standard.reverse } id) ++ extra.reverse

private def observe (session : Session) : Except String (Session × Json) := do
  let slots := List.range session.point.run.seats.length
  let options ← slots.mapM (menu session)
  let current := { session with options }
  return (current, ← project current)

private def enteredRoom (s : Session) : Except String Session := do
  let r := s.point.run
  let room := r.nav.runState.currentRoom
  let id := match (← r.atSeat 0).phase with
    | .ancient (.choosing id ..) | .event (.active id ..) => some id
    | .finalEvent => some "THE_ARCHITECT"
    | _ => r.encounter
  return { s with room, roomId := id }

/-- A completed event, nested reward or automatic grid has no separate
    player button. Never auto-proceed a combat reward screen. -/
private def settle (session : Session) (t : Transition) (travel := false) : Except String (Session × Json) := do
  let mut point := t.point
  let mut selections := session.selections
  if let .selection r owner command options := point then
    selections := (owner, command, options) :: selections
    point := .room r
  for slot in [:point.run.seats.length] do
    if (selections.lookup slot).isSome then continue
    let s ← point.run.atSeat slot
    for _ in [:s.suspendedRewards.length + 3] do
      let .room r := point | break
      let current ← r.atSeat slot
      match current.phase with
      | .ancient .settled | .event (.settled _) =>
        point := (← point.submit rules slot (.room .leaveRoom)).point
      | .rewards =>
        if current.rewards.any (·.status == .pending) || (current.suspendedRewards.isEmpty &&
            !current.resumeAncient && current.resumeEvent.isNone && !current.resumeParent) then break
        point := (← point.submit rules slot (.room .proceedRewards)).point
      | .ancient (.grid ..) | .relicCardGrid .. | .eventCardGrid .. | .merchantRelicSelection _ | .merchantRemoval =>
        let [command] ← r.roomDecisions env slot | throw "ambiguous automatic selector"
        let .selection reserved owner action options := (← point.submit rules slot (.room command.action)).point
          | throw "automatic selector did not reserve a prompt"
        selections := (owner, action, options) :: selections
        point := .room reserved
        break
      | _ => break
  let fight ← match point with
    | .combat b => do
      let original ← match t.entry, session.fight with
        | some setup, _ => CombatSession.fromSetup setup
        | none, some old => pure old
        | none, none => throw "unregistered party combat"
      pure (some { original with toDriver := b.toDriver })
    | _ => pure none
  let next := { session with point, fight, selections }
  if travel || t.entry.isSome then return ← observe (← enteredRoom next)
  observe next

private def blank (n : Nat) : Ballot := { votes := List.replicate n none }

private def reset (j : Json) : Except String (Session × Json) := do
  let seed : String ← field j "seed"
  let characters : List String ← field j "characters"
  let gameMode : String ← field j "game_mode"
  let ascension : Nat ← field j "ascension"
  unless j == Json.mkObj [("seed", toJson seed), ("characters", toJson characters),
      ("game_mode", toJson gameMode), ("ascension", toJson ascension)] do throw "unexpected party configuration"
  unless 2 ≤ characters.length && characters.length ≤ 4 do throw "expected 2–4 seats"
  let start ← prepareSeededRun seed (← RunConfig.parse gameMode ascension) characters 0
  let r ← start.begin
  let session : Session :=
    { point := .room r, ballot := blank characters.length, seed := start.stringSeed
      acts := [start.first.id, start.second.id, start.third.id], room := r.nav.runState.currentRoom, roomId := none }
  settle session { point := session.point } true

private def complete (session : Session) : Except String (Session × Json) := do
  let b := session.ballot
  let votes ← b.votes.mapM fun a => a.elim (.error "missing party vote") .ok
  let first :: _ := votes | throw "empty party"
  let next := { session with ballot := blank votes.length }
  match first with
  | .advanceAct | .confirmVictory =>
    unless votes.all (· == first) do throw "inconsistent party confirmation"
    settle next (← session.point.submit rules 0 (.room first)) (first == .advanceAct)
  | _ =>
    if b.prompts.isEmpty then
      let prompts ← session.point.run.ballotSelections env votes
      if prompts.any Option.isSome then
        return ← observe { session with ballot.prompts := prompts }
    let transition ← session.point.ballot rules (votes.zip b.answers)
    settle next transition (match first with | .map _ => true | _ => false)

/-- MapSelectionSynchronizer.cs:101–117,238–269: one queue ID per cast
    (including revisions), plus the host's movement action on the last vote.
    TreasureRoomRelicSynchronizer.PickRelicLocally and ActChangeSynchronizer
    also enqueue votes; shared events exchange messages directly. -/
private def cast (session : Session) (slot : Nat) (action : RoomAction) : Except String (Session × Json) := do
  let .room r := session.point | throw "unexpected ballot outside a room"
  let votes := session.ballot.votes.set slot (some action)
  let ready := votes.all Option.isSome
  let count := match action with
    | .map _ => if ready then 2 else 1
    | .treasure _ | .advanceAct => 1
    | _ => 0
  let point := DecisionPoint.room { r with nextActionId := r.nextActionId + count }
  let ballot := { session.ballot with votes, answers := List.replicate votes.length none }
  let next := { session with point, ballot }
  if ready then complete next else observe next

private def submit (session : Session) (slot : Nat) (input : Json) : Except String (Session × Json) := do
  let some options := session.options[slot]? | throw "unknown party seat"
  let a ← decode options input
  if !session.ballot.prompts.isEmpty then
    let .room r := session.point | throw "unexpected ballot choice"
    let .selection id indices := a | throw "expected a ballot choice"
    let b := session.ballot
    let some (some sel) := b.prompts[slot]? | throw "not a ballot recipient"
    let cards ← sel.decode indices
    let ballot := { b with prompts := b.prompts.set slot none, answers := b.answers.set slot (some cards) }
    let next := { session with point := .room (← r.reserveChoice slot id), ballot }
    if next.ballot.prompts.any Option.isSome then return ← observe next
    return ← complete next
  if let some (command, prompt) := session.selections.lookup slot then
    let point := DecisionPoint.selection session.point.run slot command prompt
    let selections := session.selections.filter (·.1 != slot)
    return ← settle { session with selections } (← point.submit rules slot a)
  if let .room action := a then
    if isBallot action then return ← cast session slot action
  let point := match session.point, a with
    | .room r, .room (.discardPotion _) => DecisionPoint.room { r with nextActionId := r.nextActionId + 1 }
    | p, _ => p
  settle session (← point.submit rules slot a)

/-- No snapshots, partial decks, draw orders or mutable counters are accepted.
    Failed resets invalidate the session; rejected actions retain the old one. -/
def handle (prior : Option Session) (j : Json) : Option Session × Json := Id.run do
  let op := j.getObjValAs? String "op"
  let result : Except String (Session × Json) := do
    match ← op with
    | "reset" => reset (← j.getObjVal? "config")
    | "step" =>
      let some session := prior | throw "party session has not started"
      submit session (← field j "seat") (← j.getObjVal? "action")
    | other => throw s!"unknown party operation: {other}"
  match result with
  | .ok (next, view) => return (some next, Json.mkObj [("view", view)])
  | .error msg => return (if op.toOption == some "reset" then none else prior, Json.mkObj [("error", toJson msg)])

end Sts2Sim.PartySession
