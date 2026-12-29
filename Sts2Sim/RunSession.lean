import Sts2Sim.DecisionWire

/-! A solo session keeps one pure world, the current finite menu, and the
    last room-entry save. Neither steps nor resumes accept an external state. -/
namespace Sts2Sim.RunSession

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Sim.ReplayWorker

structure Session where
  point : DecisionPoint
  fight : Option CombatSession
  combatIndex : Nat
  saved : Option (PartyRun × MapCoord)
  options : List Offer

private def config (j : Json) : Except String PartyRun := do
  let seed : String ← field j "seed"
  let character : String ← field j "character"
  let cfg ← RunConfig.parse (← field j "game_mode") (← field j "ascension")
  let start ← match j.getObjVal? "ui_unlock_state" with
    | .error _ => prepareSeededRun seed cfg [character] 0
    | .ok profile => do
      let seen : List String ← field profile "encounters_seen"
      let ids ← seen.mapM fun mid => do
        unless mid.startsWith "ENCOUNTER." do throw s!"invalid encounter: {mid}"
        pure (mid.drop 10).toString
      prepareRecordedRun seed character (← field profile "unlocked_epochs") ids (← field profile "number_of_runs") cfg
  start.begin

private def phase (s : Expedition) : Except String String := do
  match s.phase with
  | .map => return "map"
  | .ancient _ => return "ancient"
  | .event (.active "FAKE_MERCHANT" ..) => return "shop"
  | .event _ => return "event"
  | .room =>
    match s.nav.runState.currentRoom with
    | .shop => return "shop"
    | .restSite => return "rest"
    | .treasure => return "treasure"
    | other => throw s!"unhandled room: {repr other}"
  | .combat => return "combat"
  | .rewards => return "rewards"
  | .nextAct => return "next_act"
  | .finalEvent => return "final"
  | .terminal _ => return "terminal"
  | .relicCardChoice .. | .relicBundleChoice .. => return "choice"
  | _ => throw s!"unsupported room boundary: {repr s.phase}"

private def stock (s : Expedition) : Except String Json := do
  let mut entries := #[]
  if let .event (.active "FAKE_MERCHANT" _ _ vars) := s.phase then
    for i in [:6] do
      let some (.bool stocked) := vars.get? s!"stocked{i}" | throw "missing fake merchant stock flag"
      if stocked then
        entries := entries.push (Json.mkObj (← fakeQuote vars i))
    return .arr entries
  let some inventory := s.merchantStock.bind (·.native) | throw "missing merchant stock"
  let price := effectiveMerchantPrice vanillaEffectEnv.runRelic (← s.singlePlayer)
  let quote := fun i entry amount => Json.mkObj (quoteFields i entry (price amount))
  let mut id := 0
  for c in inventory.cards do
    if let some card := c then entries := entries.push (quote id card.candidate.modelId.entry card.price)
    id := id + 1
  for group in [inventory.relics, inventory.potions] do
    for item in group do
      if let some q := item then entries := entries.push (quote id q.modelId.entry q.price)
      id := id + 1
  let some shop := s.merchantStock | throw "missing merchant stock"
  if !shop.removalUsed then
    entries := entries.push (quote id "CARD_REMOVAL" (merchantRemovalPrice s.nav.runState.config s.shopRemovals))
  return .arr entries

private def details (r : PartyRun) (s : Expedition) (name : String) : Except String Fields := do
  match name with
  | "ancient" =>
    let .ancient (.choosing id relics ..) := s.phase | throw "no active ancient"
    return [("event", toJson id), ("offers", toJson (relics.map (·.entry)))]
  | "event" =>
    let .event (.active id ..) := s.phase | throw "no active event"
    return [("event", toJson id)]
  | "shop" => return [("stock", ← stock s)]
  | "treasure" =>
    let ids := if s.openedTreasureChest then r.treasureRelics.map (·.entry) else []
    return [("treasure", toJson ids)]
  | "combat" => return [("encounter", toJson r.encounter)]
  | "rewards" =>
    let xs ← s.rewards.mapM fun reward => do
      if reward.status != .pending then return Json.null
      return RunProjection.offerView (← reward.select 0)
    return [("rewards", toJson xs)]
  | _ => return []

private def observe (point : DecisionPoint) (fight : Option CombatSession) (index : Nat)
    (saved : Option (PartyRun × MapCoord)) : Except String (Session × Json) := do
  let r := point.run
  let s ← r.atSeat 0
  let rs := r.nav.runState
  let ob ← point.observe vanillaEffectEnv 0
  let id := r.choiceSync.getChoiceId ob.player
  let name ← match point with | .selection .. => pure "choice" | _ => phase s
  let next := match point with
    | .combat b => b.sync.getChoiceId ob.player
    | _ => if name == "choice" || s.activeCardReward.isSome then id + 1 else id
  let outcome ← match s.phase with
    | .terminal .victory => pure (some "victory")
    | .terminal .defeat => pure (some "defeat")
    | .terminal .abandoned => throw "abandon is not a natural outcome"
    | _ => pure none
  let options ← offers s fight ob id
  let location := if r.nav.visited.isEmpty then Json.null else RunProjection.coord r.nav.currentCoord
  let state ← match fight with
    | some cs => do
      let frame ← checkpointFrame (Driver.executable vanillaEffectEnv) cs 0 0
      frame.getObjVal? "state"
    | none => do
      -- A room selection suspends in the middle of a command. Its ordered
      -- options are observable, but the permanent state commits on the reply.
      if name == "choice" then
        pure (Json.mkObj [("seed_u64", toJson (Sts2Model.Replay.uInt64ToStr rs.runSeed)),
          ("ascension_level", toJson rs.ascensionLevel), ("game_mode", toJson rs.gameMode.name)])
      else RunProjection.project r (if outcome.isSome then .cleanup else if r.nav.visited.isEmpty then .advance else .afterChoice)
  let view := Json.mkObj ([("phase", toJson name), ("act", toJson rs.currentActIndex),
    ("floor", toJson rs.totalFloors), ("coord", location), ("combat_index", toJson index),
    ("terminal", toJson outcome), ("dominion", toJson (rs.dominion.map (·.entry))),
    ("next_choice", toJson next), ("state", state), ("legal", toJson (options.map (·.json)))] ++ (← details r s name))
  return (⟨point, fight, index, saved, options⟩, view)

/-- Only actions with no player input are advanced here. A combat reward
    screen remains open even when nothing is left to claim. -/
private def settle (t : Transition) (prior : Option CombatSession) (index : Nat)
    (saved : Option (PartyRun × MapCoord)) : Except String (Session × Json) := do
  let rules := vanillaDecisionRules
  let mut point := t.point
  let first ← point.run.atSeat 0
  -- One close per already suspended set, followed by at most one event exit
  -- and one programmatic selector launch.
  for _ in [:first.suspendedRewards.length + 3] do
    let .room r := point | break
    let s ← r.atSeat 0
    match s.phase with
    | .ancient .settled | .event (.settled _) => point := .room (← r.choose rules.env 0 .leaveRoom)
    | .rewards =>
      if s.rewards.any (·.status == .pending) ||
          (s.suspendedRewards.isEmpty && !s.resumeAncient && s.resumeEvent.isNone && !s.resumeParent) then break
      point := .room (← r.choose rules.env 0 .leaveRewards)
    | .relicCardGrid .. | .eventCardGrid .. | .merchantRelicSelection _ | .merchantRemoval =>
      let [command] ← r.roomDecisions rules.env 0 | throw "ambiguous automatic selector"
      point := (← point.submit rules 0 (.room command.action)).point
    | _ => break
  let fight ← match point with
    | .combat b => do
      let original ← match t.entry, prior with
        | some setup, _ => CombatSession.fromSetup setup
        | none, some old => pure old
        | none, none => throw "unregistered battle"
      pure (some { original with toDriver := b.toDriver })
    | _ => pure none
  observe point fight (if t.entry.isSome then index + 1 else index) saved

private def submit (session : Session) (input : Json) : Except String (Session × Json) := do
  let rules := vanillaDecisionRules
  let kind : String ← field input "kind"
  let point := session.point
  if kind == "reload_room" then
    let .combat b := point | throw "cannot restart a settled room"
    unless b.pending.isEmpty && input == Json.mkObj [("kind", toJson kind)] do throw "invalid reload"
    let some (r, coord) := session.saved | throw "no room save"
    -- Only the map voter changed between these worlds. Its stream, like
    -- both action counters, is recreated by RunManager.LoadIntoLatestSave.
    let arrival ← arriveParty r.newSession coord
    let t ← DecisionPoint.enter rules (← arrival.finish rules.env)
    return ← settle t none session.combatIndex session.saved
  if kind == "play_cards" then
    let plays : List Json ← field input "plays"
    unless input == Json.mkObj [("kind", toJson kind), ("plays", toJson plays)] do throw "invalid play queue"
    let t ← point.submitQueue rules 0 (← plays.mapM (decode session.options))
    return ← settle t session.fight session.combatIndex session.saved
  let a ← decode session.options input
  let saved := match a with | .room (.map c) => some (point.run, c) | _ => session.saved
  let t ← point.submit rules 0 a
  settle t session.fight session.combatIndex saved

/-- Reset failures invalidate the old session. A rejected step never commits. -/
def handle (prior : Option Session) (j : Json) : Option Session × Json := Id.run do
  let op := j.getObjValAs? String "op"
  let result : Except String (Session × Json) := do
    match ← op with
    | "reset" => settle { point := .room (← config (← j.getObjVal? "config")) } none 0 none
    | "step" =>
      let some session := prior | throw "decision session has not started"
      submit session (← j.getObjVal? "action")
    | other => throw s!"unknown session operation: {other}"
  match result with
  | .ok (next, view) => return (some next, Json.mkObj [("view", view)])
  | .error e => return (if op.toOption == some "reset" then none else prior, Json.mkObj [("error", toJson e)])

end Sts2Sim.RunSession
