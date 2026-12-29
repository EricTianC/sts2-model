import Sts2Sim.RunProjection
import Sts2Sim.RoomActions

/-! Recorder actions only. The worker rolls every room and reward from the original
    seed. A failed later action must not discard earlier differential evidence. -/
namespace Sts2Sim.RunReplay

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat Sts2Model.Run

abbrev Playback := EStateM String (Array Json)

def checked {α : Type} (result : Except String α) : Playback α :=
  match result with
  | .ok x => pure x
  | .error e => throw e

def response {α : Type} (play : Playback α) : Json :=
  match play #[] with
  | .ok _ frames => Json.mkObj [("frames", .arr frames)]
  | .error e frames => Json.mkObj [("frames", .arr frames), ("error", toJson e)]

private structure Ancient where
  seq : Nat
  option : Nat
  choice : Option Nat
  deck : List Nat
  deriving FromJson

private structure Claim where
  seq : Nat
  reward : Nat
  choice : Option Nat
  index : Option Nat
  deriving FromJson

private structure Restart where
  seq : Nat
  steps : List Json
  loadSeq : Nat
  deriving FromJson

private structure Room where
  seq : Nat
  col : Nat
  row : Nat
  ancient : Option Ancient
  restart : Option Restart
  advanceSeq : Option Nat
  actions : Option (List Json)
  steps : Option (List Json)
  rewardsSeq : Option Nat
  claims : Option (List Claim)
  deriving FromJson

private structure Request where
  schema : String
  seed : String
  character : String
  gameMode : String
  ascension : Nat
  epochs : List String
  seen : List String
  runs : Nat
  startSeq : Nat
  ancient : Ancient
  rooms : List Room
  finalSeq : Option Nat
  endedSeq : Option Nat
  cleanupSeq : Nat
  deriving FromJson

private def chooseAncient (run : PartyRun) (a : Ancient) : Except String PartyRun := do
  let (run, selection) ← RoomActions.selectDeck run a.choice a.deck
  run.choose vanillaEffectEnv 0 (.chooseAncientRelic a.option selection)

private def claim (run : PartyRun) (c : Claim) : Except String PartyRun := do
  let some r := (← run.atSeat 0).rewards[c.reward]? | throw "invalid reward index"
  let offer ← match r with
    | .independent x _ | .rerollable x .. => pure x
    | .linked .. => throw "linked rewards not supported"
  -- PotionReward.cs:78–91: TooFull leaves this specific offer pending.
  if let (.potion mid, none, none) := (offer, c.choice, c.index) then
    let [p] := run.nav.runState.players | throw "expected solo inventory"
    if r.status == .pending && !p.potions.contains none &&
        !preventsPotionProcurement vanillaEffectEnv.runRelic p &&
        (vanillaEffectEnv.potionEffect mid).any (!·.isOpaque) then
      return run
  let (run, action) ← match offer, c.choice, c.index with
    | .gold _, none, none => pure (run, ExpeditionAction.claimGold c.reward)
    | .potion _, none, none => pure (run, ExpeditionAction.claimPotion c.reward)
    | .relic _, none, none => pure (run, ExpeditionAction.claimRelic c.reward)
    | _, some id, some index => do
      let count ← match offer with
        | .rolledCards xs => pure xs.length
        | .cards xs .. => pure xs.length
        | _ => throw "unexpected card selection"
      -- CardReward.cs:203–256 / CardRewardAlternative.cs:59–63. Skip is
      -- the first alternative, after the generated cards, and reserves an ID.
      if index > count then throw "unsupported card reward alternative"
      let action := if index == count then ExpeditionAction.skipReward c.reward
        else ExpeditionAction.chooseCard c.reward index
      pure (← RoomActions.reserve run id, action)
    | _, _, _ => throw "unsupported or incomplete reward selection"
  run.choose vanillaEffectEnv 0 action

private def observe (run : PartyRun) (seq : Nat) (kind : String) (reward : Option Nat := none) : Playback Unit := do
  let mut state ← checked (RunProjection.project run kind)
  if let some i := reward then
    let some r := (← checked (run.atSeat 0)).rewards[i]? | throw "resolved reward missing"
    let success ← match r.status with
      | .claimed .. => pure true
      | .skipped => pure false
      | .pending => pure false -- TooFull retains the potion offer until room exit.
    state := state.setObjVal! "success" (toJson success)
  modify (·.push (Json.mkObj [("seq", toJson seq), ("state", state)]))

private def rewards (run : PartyRun) (seq : Nat) (claims : List Claim) : Playback PartyRun := do
  observe run seq "rewards"
  let mut run := run
  for c in claims do
    run ← checked ((claim run c).mapError fun e => s!"seq {c.seq}: {e}")
    observe run c.seq "claim" c.reward
  for (r, i) in (← checked (run.atSeat 0)).rewards.zipIdx do
    if r.status == .pending then
      unless claims.any (·.reward == i) do throw "missing reward decision"
      run ← checked (run.choose vanillaEffectEnv 0 (.skipReward i))
  checked (run.choose vanillaEffectEnv 0 .leaveRewards)

private def visit (before run : PartyRun) (room : Room) : Playback PartyRun := do
  let some actions := room.actions | throw s!"seq {room.seq}: expected a combat room"
  unless room.steps.isNone && room.claims.isNone && room.rewardsSeq.isNone do
    throw s!"seq {room.seq}: unexpected combat actions"
  let mut run := run
  match run.nav.runState.currentRoom with
  | .event => observe run room.seq "event"
  | .shop =>
    -- MerchantRoom.cs:47–65 publishes stock before AfterRoomEntered.
    let prior ← checked (before.atSeat 0)
    let current ← checked (run.atSeat 0)
    let preview ← checked (run.updateSeat 0 { current with
      currentHp := prior.currentHp, maxHp := prior.maxHp,
      nav.runState.players := prior.nav.runState.players, nav.runState.gold := prior.nav.runState.gold })
    observe preview room.seq "shop"
  | .restSite => observe run room.seq "rest"
  | .treasure =>
    run ← checked (run.openTreasure vanillaEffectEnv)
    observe run room.seq "treasure"
  | _ => throw "unsupported non-combat room"
  for action in actions do
    let seq : Nat ← checked (action.getObjValAs? Nat "seq")
    let kind : String ← checked (action.getObjValAs? String "kind")
    run ← checked ((RoomActions.apply run action).mapError fun e => s!"seq {seq}: {e}")
    if let .ok j := action.getObjVal? "rewardsSeq" then
      run ← rewards run (← checked (fromJson? j)) (← checked (action.getObjValAs? (List Claim) "claims"))
    observe run seq (if kind == "event" then "option" else kind)
  checked (run.choose vanillaEffectEnv 0 .leaveRoom)

private def battleAt (run : PartyRun) (seq : Nat) : Playback PartyBattle := do
  let battle ← checked (setupPartyCombat run)
  let setup ← checked (RunProjection.setup battle)
  modify (·.push (Json.mkObj [("seq", toJson seq), ("state", setup)]))
  return battle

private def ancientVisit (run : PartyRun) (seq : Nat) (a : Ancient) : Playback PartyRun := do
  observe run seq "start"
  let run ← checked (chooseAncient run a)
  observe run a.seq "ancient"
  checked (run.choose vanillaEffectEnv 0 .leaveRoom)

private def play (request : Request) (fight : PartyBattle → List Json → Playback Driver) : Playback Unit := do
  unless request.schema == "sts2.run-input.v2" && !request.rooms.isEmpty do throw "invalid run request"
  let cfg ← checked (RunConfig.parse request.gameMode request.ascension)
  let start ← checked (prepareRecordedRun request.seed request.character request.epochs request.seen request.runs cfg)
  let initial ← checked start.begin
  let mut run ← ancientVisit initial request.startSeq request.ancient
  for room in request.rooms do
    let before := run
    let coord : MapCoord := ⟨room.col, room.row⟩
    run ← checked ((travelParty run [coord]).mapError fun e => s!"seq {room.seq}: {e}")
    if let some a := room.ancient then
      run ← ancientVisit run room.seq a
      continue
    if run.encounter.isNone then
      run ← visit before run room
      continue
    let (none, some steps, some claims) := (room.actions, room.steps, room.claims)
      | throw s!"seq {room.seq}: expected combat actions"
    if let some restart := room.restart then
      let attempt ← fight (← battleAt run restart.seq) restart.steps
      unless attempt.outcome == .ongoing do throw "cannot restart a completed battle"
      -- RunManager.cs:533,922–930,974–1003. The save contains the vote,
      -- not the new room's history, rolls, or session-local synchronizers.
      observe { before with nav.currentCoord := coord, nav.visited := before.nav.visited ++ [coord] }
        restart.loadSeq "load"
      run := { run with
        choiceSync := {}, nextActionId := 0, nextHookId := 0
        mapSelection := initial.mapSelection, eventSelection := initial.eventSelection }
    let battle ← battleAt run room.seq
    let driver ← fight battle steps
    let finished := { battle with toDriver := driver }
    run ← checked (finished.settle vanillaEffectEnv)
    if driver.outcome == .defeat then
      unless room.rewardsSeq.isNone && claims.isEmpty do throw "unexpected rewards on defeat"
      continue
    let some seq := room.rewardsSeq | throw "missing victory rewards"
    run ← rewards run seq claims
    if let some next := room.advanceSeq then
      run ← checked (advancePartyAct run)
      observe run next "advance"
  if let some seq := request.finalSeq then
    let some ended := request.endedSeq | throw "missing victory observation"
    run ← checked (run.finishAct vanillaEffectEnv enterArchitectEncounter)
    observe run seq "final"
    run ← checked (run.finishAct vanillaEffectEnv enterArchitectEncounter)
    observe run ended "ended"
    -- RunManager.WinRun reports victory before GuaranteeKillAllPlayers.
    run := { run with seats := run.seats.map fun s => { s with progress.currentHp := 0 } }
  else if request.endedSeq.isSome || run.allAt .nextAct then throw "missing act transition"
  observe run request.cleanupSeq "cleanup"

def replay (j : Json) (fight : PartyBattle → List Json → Playback Driver) : Json :=
  response (do play (← checked (fromJson? j)) fight)

end Sts2Sim.RunReplay
