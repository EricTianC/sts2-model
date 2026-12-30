import Sts2Sim.RunSearch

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

private def fieldsOnly (j : Json) (allowed : List String) : Except String Unit := do
  for (key, _) in ← j.getObj? do
    unless allowed.contains key do throw s!"unexpected field: {key}"

private def entries (j : Json) (key tag : String) : Except String (List String) := do
  let values : List String ← field j key
  values.mapM fun mid => do
    unless mid.startsWith tag do throw s!"invalid {key}: {mid}"
    pure (mid.drop tag.length).toString

private def account (j : Json) : Except String RunAccount := do
  fieldsOnly j ["number_of_runs", "unlocked_epochs", "encounters_seen", "discovered_acts", "wongo_points"]
  let runs : Nat ← field j "number_of_runs"
  let epochs : List String ← field j "unlocked_epochs"
  let seen ← entries j "encounters_seen" "ENCOUNTER."
  let discovered ← if (j.getObjVal? "discovered_acts").isOk then
      some <$> entries j "discovered_acts" "ACT."
    else pure none
  let points : Nat ← field j "wongo_points"
  if runs == 0 && discovered.isNone then throw "missing act discoveries for new account"
  unless epochs.eraseDups.length == epochs.length && seen.eraseDups.length == seen.length &&
      discovered.all (fun acts => acts.eraseDups.length == acts.length) do throw "duplicate progress ID"
  if runs == 0 && (!epochs.isEmpty || !seen.isEmpty || discovered.any (!·.isEmpty) || points > 0) then
    throw "new account already has progress"
  return { unlocks := { revealedEpochs := epochs, seenEncounters := seen, numberOfRuns := runs }
           discoveredActs := discovered, wongoPoints := points }

private def modifier (j : Json) : Except String ModifierSelection := do
  fieldsOnly j ["id", "character"]
  let id := ModelId.mkModifier (← field j "id")
  if (j.getObjVal? "character").isOk then
    return ⟨id, some (ModelId.mkCharacter (← field j "character"))⟩
  return ⟨id, none⟩

private def partySize (count : Nat) : Except String Unit := do
  unless 2 ≤ count && count ≤ 4 do throw "expected 2–4 seats"

/-- Party sessions use the unlocked lobby. Only solo recordings can supply
    account progress; a supplied profile is always parsed, never inferred. -/
def prepareSession (j : Json) (party : Bool) : Except String SeededRun := do
  let mode : String ← field j "game_mode"
  let request ← if mode == "Daily" then do
      fieldsOnly j ["game_mode", "daily_date", if party then "player_count" else "ui_unlock_state"]
      let count ← if party then field j "player_count" else pure 1
      if party then partySize count
      let date : String ← field j "daily_date"
      let [y, m, d] := date.splitOn "-" | throw "expected YYYY-MM-DD"
      unless y.length == 4 && m.length == 2 && d.length == 2 do throw "invalid date length"
      let some day := DailyDate.ofSeed? s!"{d}_{m}_{y}" | throw "invalid daily date"
      pure (RunRequest.daily day count)
    else do
      fieldsOnly j (["game_mode", "seed", "ascension", "is_custom", "modifiers"] ++
        if party then ["characters"] else ["character", "ui_unlock_state"])
      let cfg ← RunConfig.parse mode (← field j "ascension")
      let characters : List String ← if party then do
          let roster : List String ← field j "characters"
          partySize roster.length
          unless roster.all (fun id => id == id.toUpper) do throw "expected uppercase character IDs"
          pure roster
        else pure [← field j "character"]
      let custom ← match j.getObjVal? "is_custom" with
        | .error _ => pure false
        | .ok value => do
          let enabled : Bool ← fromJson? value
          if party && !enabled then throw "omit is_custom outside custom mode"
          pure enabled
      let mods ← if custom then do
          let xs : List Json ← if party || (j.getObjVal? "modifiers").isOk then field j "modifiers" else pure []
          some <$> xs.mapM modifier
        else do
          if (j.getObjVal? "modifiers").isOk then throw "modifiers require custom mode"
          pure none
      pure (.seeded (← field j "seed") cfg characters mods)
  let profile ← match j.getObjVal? "ui_unlock_state" with
    | .error _ => pure none
    | .ok input => some <$> account input
  prepareRunRequest request profile

def modifierFields (rules : RunRules) : Fields :=
  let mods := rules.selections.map fun m => Json.mkObj (("id", toJson m.id.entry) ::
    m.character.toList.map fun id => ("character", toJson id.entry))
  [("is_custom", toJson rules.custom), ("modifiers", toJson mods)]

private def phase (s : Expedition) : Except String String := do
  match s.phase with
  | .map => return "map"
  | .ancient (.grants _) => return "event"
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
  | .crystalSphere .. => return "sphere"
  | .relicCardChoice .. | .relicBundleChoice .. => return "choice"
  | _ => throw s!"unsupported room boundary: {repr s.phase}"

def stock (s : Expedition) : Except String Json := do
  let mut entries := #[]
  if let .event (.active "FAKE_MERCHANT" _ _ vars) := s.phase then
    for i in [:6] do
      let some (.bool stocked) := vars.get? s!"stocked{i}" | throw "missing fake merchant stock flag"
      if stocked then
        entries := entries.push (Json.mkObj (← fakeQuote vars i))
    return .arr entries
  if let some shop := s.blitzShop then
    for (item, i) in shop.entries.zipIdx do
      if item.status == .available then
        let fields := quoteFields i item.kind.name 0 ++ [("is_cursed", toJson item.kind.isCursed)]
        let bonus : Fields ← match item.kind with
          | .cardEnchant => do
            let some id := item.modelId | throw "missing enchantment"
            pure [("enchantment", toJson id.entry), ("amount", toJson item.amount)]
          | .prismaticCardReward => do
            let some id := item.modelId | throw "missing prismatic character"
            pure [("character", toJson id.entry)]
          | _ => pure []
        entries := entries.push (Json.mkObj (fields ++ bonus))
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

private def sphereItem (item : CrystalSpherePlacedItem) : Except String Json := do
  let kind ← match item.kind with
    | .relic => pure "relic"
    | .curse => pure "curse"
    | .gold big => pure (if big then "gold_big" else "gold_small")
    | .potion .common => pure "potion_common"
    | .potion .uncommon => pure "potion_uncommon"
    | .potion .rare => pure "potion_rare"
    | .cardReward .common => pure "card_common"
    | .cardReward .uncommon => pure "card_uncommon"
    | .cardReward .rare => pure "card_rare"
    | other => throw s!"unexpected sphere item: {repr other}"
  return Json.mkObj [("kind", toJson kind), ("x", toJson item.posX), ("y", toJson item.posY),
    ("revealed", toJson item.revealed)]

private def details (r : PartyRun) (s : Expedition) (name : String) : Except String Fields := do
  match name with
  | "sphere" =>
    let .crystalSphere g _ := s.phase | throw "missing crystal sphere"
    let cells := g.cleared.mergeSort fun a b => a.1 < b.1 || (a.1 == b.1 && a.2 ≤ b.2)
    return [("crystal_sphere", Json.mkObj [("width", toJson g.width), ("height", toJson g.height),
      ("remaining", toJson g.divinationCount), ("tool", toJson (toolName g.tool)),
      ("cleared", toJson cells), ("items", toJson (← g.items.mapM sphereItem)), ("placed_all", toJson g.placedAllItems)])]
  | "ancient" =>
    let .ancient (.choosing id relics ..) := s.phase | throw "no active ancient"
    return [("event", toJson id), ("offers", toJson (relics.map (·.entry)))]
  | "event" =>
    if let .ancient (.grants ((key, _) :: _)) := s.phase then
      return [("event", toJson neowAncient.id), ("grant", toJson key)]
    let .event (.active id ..) := s.phase | throw "no active event"
    return [("event", toJson id)]
  | "shop" =>
    let remaining := s.blitzShop.toList.map fun shop => ("choices_remaining", toJson shop.choicesRemaining)
    return ("stock", ← stock s) :: remaining
  | "map" | "rest" => return [("map", RunProjection.graph r.nav.actMap)]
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
  let mut identity := []
  if s.nav.rules.custom || rs.gameMode == .daily then
    identity := [("setup", Json.mkObj ([("character", toJson (← s.singlePlayer).characterId.entry),
      ("ascension", toJson rs.ascensionLevel)] ++ modifierFields s.nav.rules))]
  if outcome.isSome then identity := ("terminal_block", toJson s.block) :: identity
  let view := Json.mkObj ([("phase", toJson name), ("act", toJson rs.currentActIndex),
    ("floor", toJson rs.totalFloors), ("coord", location), ("combat_index", toJson index),
    ("terminal", toJson outcome), ("dominion", toJson (rs.dominion.map (·.entry))),
    ("next_choice", toJson next), ("state", state), ("legal", toJson (options.map (·.json)))] ++ identity ++ (← details r s name))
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
    | .ancient (.grid ..) | .relicCardGrid .. | .eventCardGrid .. | .merchantRelicSelection _ | .merchantRemoval =>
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

/-- RunManager.cs:1543–1608. Proceed on a Blitz map casts the owner's
    vote immediately. Nested rewards can instead resume a room or event. -/
def blitzVote (r : PartyRun) (slot : Nat) (a : PlayerAction) : Except String (Option MapCoord) := do
  unless r.nav.runState.isBlitz && (a == .room .leaveRoom || a == .room .proceedRewards) do return none
  let some seat := r.seats[slot]? | throw "missing Blitz voter"
  unless seat.progress.phase == .map do return none
  let [coord] ← r.nav.travelable vanillaEffectEnv.runRelic | throw "expected one Blitz destination"
  return some coord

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
    fieldsOnly input ["kind", "plays", "end_turn_after"]
    -- The native executor inserts End on this history callback. Lean replays
    -- the admitted click at the action boundary, not the recorder's animation clock.
    let endTurn := (input.getObjVal? "end_turn_after").isOk
    if endTurn then
      let ordinal : Nat ← field input "end_turn_after"
      unless 0 < ordinal && ordinal ≤ 2147483647 do throw "invalid end turn history ordinal"
    let t ← point.submitQueue rules 0 (← plays.mapM (decode session.options)) endTurn
    return ← settle t session.fight session.combatIndex session.saved
  let a ← decode session.options input
  let saved := match a with | .room (.map c) => some (point.run, c) | _ => session.saved
  let t ← point.submit rules 0 a
  if let .room r := t.point then
    let skipChest := r.nav.runState.isBlitz && a == .room (.treasure none)
    let next ← if skipChest then r.choose rules.env 0 .leaveRoom else pure r
    if let some coord ← blitzVote next 0 (if skipChest then .room .leaveRoom else a) then
      let move ← (DecisionPoint.room next).submit rules 0 (.room (.map coord))
      return ← settle move none session.combatIndex (some (next, coord))
  settle t session.fight session.combatIndex saved

/-- Reset failures invalidate the old session. A rejected step never commits. -/
def handle (prior : Option Session) (j : Json) : Option Session × Json := Id.run do
  let op := j.getObjValAs? String "op"
  if let .ok cmd := op then
    if cmd == "solve" || cmd == "check" then
      let query : Except String Json := do
        let some fight := prior.bind (·.fight) | throw "no active solo combat"
        if cmd == "solve" then solveFight fight j else checkFight fight j
      return (prior, match query with
        | .ok result => result
        | .error e => Json.mkObj [("error", toJson e)])
  let result : Except String (Session × Json) := do
    match ← op with
    | "reset" =>
      let start ← prepareSession (← j.getObjVal? "config") (party := false)
      settle { point := .room (← start.begin) } none 0 none
    | "step" =>
      let some session := prior | throw "decision session has not started"
      submit session (← j.getObjVal? "action")
    | other => throw s!"unknown session operation: {other}"
  match result with
  | .ok (next, view) => return (some next, Json.mkObj [("view", view)])
  | .error e => return (if op.toOption == some "reset" then none else prior, Json.mkObj [("error", toJson e)])

end Sts2Sim.RunSession
