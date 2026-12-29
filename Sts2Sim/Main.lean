/-
  Minimal Simulator CLI (`lake exe sts2sim`).
  `--inspect` and `--export-sample-trace` use wire schema v1.
  Native save audits (`--audit-run-history`, `--audit-act-map`) are read-only.
-/
import Sts2Model
import Sts2Sim.RunHistoryAudit
import Sts2Sim.ActMapAudit
import Sts2Sim.SampleTrace
import Sts2Sim.PartyReplay
import Sts2Sim.ReplayWorker

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Replay

private structure InspectOpts where
  seekStep : Option Nat := none
  viewerId : Option PlayerId := none
  doVerify : Bool := false
  approximate : Bool := false

private def parseInspectOpts (args : List String) (acc : InspectOpts := {}) : Except String InspectOpts :=
  match args with
  | [] => .ok acc
  | "--verify" :: rest => parseInspectOpts rest { acc with doVerify := true }
  | "--approximate" :: rest => parseInspectOpts rest { acc with approximate := true }
  | "--seek" :: kStr :: rest =>
      match kStr.toNat? with
      | some k => parseInspectOpts rest { acc with seekStep := some k }
      | none   => .error s!"Invalid --seek step: {kStr}"
  | "--viewer" :: vStr :: rest =>
      match vStr.toNat? with
      | some v => parseInspectOpts rest { acc with viewerId := some v }
      | none   => .error s!"Invalid --viewer playerId: {vStr}"
  | flag :: _ => .error s!"Unknown --inspect option: {flag}"

private def runInspectCommand (tracePath : String) (optArgs : List String) : IO UInt32 := do
  match parseInspectOpts optArgs with
  | .error e =>
      IO.eprintln s!"Error: {e}"
      return 2
  | .ok opts =>
      if opts.approximate && opts.doVerify then
        IO.eprintln "Error: --approximate cannot be used with --verify"
        return 2
      let env := if opts.approximate then exploratoryVanillaEffectEnv else vanillaEffectEnv
      let raw ← IO.FS.readFile tracePath
      match parseTraceJson raw with
      | .error e =>
          IO.eprintln s!"Trace JSON parse error: {e}"
          return 1
      | .ok bundle =>
          match decodeArchiveBundle env bundle with
          | .error e =>
              IO.eprintln s!"Trace bundle decode error: {e}"
              return 1
          | .ok baseArch =>
              let arch := match opts.viewerId with
                | some v => switchViewer baseArch v
                | none   => baseArch
              let checkedStep := if opts.doVerify then arch.events.length
                else opts.seekStep.getD arch.events.length
              if let some err := (seek env arch checkedStep).actionError then
                IO.eprintln err
                return 1
              let mut exitCode : UInt32 := 0
              if opts.doVerify then
                let audit := verifyTraceChecksums env arch bundle.expectedChecksums
                IO.println s!"ChecksumsVerified={audit.allMatched} (checked={audit.totalChecked}, mismatches={audit.mismatches.length})"
                if !audit.allMatched then
                  for m in audit.mismatches do
                    IO.eprintln s!"  Checksum mismatch at step #{m.eventIndex}: expected={m.expected}, actual={m.actual}"
                  exitCode := 1
              match opts.seekStep with
              | some k => IO.println (inspectArchiveStep env arch k)
              | none   => IO.println (formatTimelineSummary env arch)
              return exitCode

private def auditCardPrograms : IO UInt32 := do
  let mut complete := 0
  let mut missing := 0
  for defn in allCardDefs do
    let card : CardInstance :=
      { defn.instantiate 0 0 with isCanonical := false }
    let base := (vanillaCardEffect card).isSome
    let upgraded := (vanillaCardEffect { card with upgradeLevel := 1 }).isSome
    if base && upgraded then
      complete := complete + 1
    else
      missing := missing + 1
      IO.println s!"{defn.id}\t{if !base && !upgraded then "both" else if !base then "base" else "upgraded"}"
  IO.println s!"OnPlay: {complete}/{complete + missing} with both variants; {missing} missing"
  return 0

/-- All seeded commands take the same option prefix, before characters or the replay path. -/
private def seededOptions (args : List String) (mode : Option GameMode := none)
    (level : Option Nat := none) : Except String (RunConfig × List String) := do
  match args with
  | "--ascension" :: value :: rest =>
    if level.isSome then throw "duplicate ascension option"
    let some n := value.toNat? | throw s!"invalid --ascension: {value}"
    seededOptions rest mode (some n)
  | ["--ascension"] => throw "expected a level after --ascension"
  | "--a10" :: rest =>
    if level.isSome then throw "duplicate ascension option"
    seededOptions rest mode (some 10)
  | "--dread" :: rest =>
    if mode.isSome then throw "duplicate game mode"
    seededOptions rest (some .dread) level
  | "--blitz" :: rest =>
    if mode.isSome then throw "duplicate game mode"
    seededOptions rest (some .blitz) level
  | flag :: _ =>
    if flag.startsWith "--" then throw s!"unknown seeded option: {flag}"
    let game := mode.getD .standard
    let cfg : RunConfig := ⟨game, level.getD (if game == .dread then 10 else 0)⟩
    cfg.validate
    return (cfg, args)
  | [] => throw "missing seeded command arguments"

private def withSeededOptions (args : List String) (go : RunConfig → List String → IO UInt32) : IO UInt32 := do
  match seededOptions args with
  | .ok (cfg, rest) => go cfg rest
  | .error msg => IO.eprintln msg; return 2

open Lean in
private def seededStartJson (run : SeededRun) : Json :=
  let ids := fun (xs : List ModelId) => toJson (xs.map (·.entry))
  let bag := fun (b : Sts2Model.Run.RelicGrabBag) =>
    Json.mkObj [("common", ids b.common), ("uncommon", ids b.uncommon), ("rare", ids b.rare),
                ("shop", ids b.shop), ("event", ids b.event), ("ancient", ids b.ancient)]
  let act := fun (a : SeededAct) =>
    Json.mkObj [("id", toJson a.id), ("ancient", toJson a.rooms.ancient), ("boss", toJson a.rooms.boss),
                ("second_boss", toJson a.rooms.secondBoss),
                ("normal", toJson a.rooms.normalEncounters), ("elite", toJson a.rooms.eliteEncounters),
                ("events", toJson a.rooms.events)]
  let fields := fun (seat : SeededPlayer) =>
    let p := seat.player
    [("character", toJson p.characterId.entry), ("hp", toJson seat.startingHp),
     ("gold", toJson p.gold), ("deck", ids (p.deck.map (·.modelId))),
     ("relics", ids (p.relics.map (·.modelId))), ("personal_bag", bag seat.personalBag),
     ("potion_slots", toJson p.potions.length), ("player_seed_u64", toJson (toString seat.rngs.seed))]
  let (mode, party) := match run.profile, run.party with
    | ⟨.standard,0⟩, [seat] => ("solo", fields seat)
    | cfg, seats => (cfg.mode.name.toLower, [("players", toJson (seats.map fun seat => Json.mkObj (fields seat)))])
  let profile := s!"{mode}-a{run.profile.ascension}-all-unlocked-discovered"
  Json.mkObj ([("profile", toJson profile), ("seed", toJson run.stringSeed),
               ("seed_u64", toJson (toString run.rngSet.seed)), ("upfront_counter", toJson run.rngSet.upfront.counter),
               ("shared_bag", bag run.sharedBag), ("acts", toJson [act run.first, act run.second, act run.third])] ++ party)

private def seededStart (seed : String) (profile : RunConfig) (characters : List String) : IO UInt32 := do
  match prepareSeededRun seed profile characters with
  | .ok run =>
      IO.println (seededStartJson run).pretty
      return 0
  | .error message =>
      IO.eprintln message
      return 2

private def mapKind : MapPointType → String
  | .unassigned => "unassigned" | .unknown => "unknown" | .shop => "shop"
  | .treasure => "treasure" | .restSite => "rest_site" | .monster => "monster"
  | .elite => "elite" | .boss => "boss" | .ancient => "ancient"

open Lean in
private def seededMapJson (seed act : String) (profile : RunConfig) (rest : List String) : Except String Json := do
  let some (index + 1) := act.toNat? | throw "expected act number 1, 2 or 3"
  let characters := rest.takeWhile (· != "--path")
  let run ← prepareSeededRun seed profile characters
  let generated ← run.generateMap index
  let mut nav := generated.nav
  match rest.drop characters.length with
  | [] => pure ()
  | [_] => throw "expected a path after --path"
  | _ :: steps =>
    for step in steps do
      let [x,y] := step.splitOn "," | throw s!"expected col,row, got {step}"
      let some col := x.toNat? | throw s!"invalid map column: {x}"
      let some row := y.toNat? | throw s!"invalid map row: {y}"
      nav ← nav.previewStep vanillaRunRelicRegistry ⟨col,row⟩
  let next ← nav.travelable vanillaRunRelicRegistry
  let coord := fun (c : Sts2Model.Run.MapCoord) => Json.mkObj [("col", toJson c.col), ("row", toJson c.row)]
  let point := fun (p : Sts2Model.Run.MapPoint) => Json.mkObj
    [("coord", coord p.coord), ("type", toJson (mapKind p.pointType)), ("children", toJson (p.children.map coord))]
  return Json.mkObj [
    ("seed", toJson run.stringSeed), ("ascension", toJson profile.ascension),
    ("dread", toJson (profile.mode == .dread)), ("characters", toJson (run.party.map (·.player.characterId.entry))),
    ("act_number", toJson (index + 1)), ("act", toJson generated.act.id),
    ("boss", toJson generated.act.rooms.boss), ("second_boss", toJson generated.act.rooms.secondBoss),
    ("upfront_counter", toJson nav.runState.rngSet.upfront.counter), ("map_counter", toJson generated.mapRng.counter),
    ("points", toJson (nav.actMap.points.map point)), ("visited", toJson (nav.visited.map coord)),
    ("current", toJson (nav.visited.getLast?.map coord)), ("next", toJson (next.map coord))]

private def usage : String :=
  String.intercalate "\n"
    [ "Usage: sts2sim <command>"
    , "  --audit-card-programs"
    , "  --seeded-start <seed> [options] <character>...  (1–4 in slot order, all unlocked and discovered)"
    , "  --seeded-map <seed> <act 1–3> [options] <character>... [--path col,row ...]"
    , "  --seeded-replay <seed> [options] <actions-file|-> <character>...  (one action per line)"
    , "  Seeded options: [--ascension N|--a10] [--dread|--blitz]"
    , "    Standard: 0–10 (default 0); Dread: 10 only; Blitz: 0–5, --seeded-start only"
    , "  --worker  (JSON-lines replay worker on stdin/stdout)"
    , "  --export-sample-trace <out.json>"
    , "  --inspect <trace.json> [--verify] [--seek N] [--viewer P] [--approximate]"
    , "  --audit-run-history <history.run>"
    , "  --audit-act-map <current_run.save>"
    , "(Run `lake test` for the Lean regression test suite.)" ]

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--audit-card-programs"] => auditCardPrograms
  | "--seeded-start" :: seed :: rest => withSeededOptions rest (seededStart seed)
  | "--seeded-replay" :: seed :: rest =>
      withSeededOptions rest fun profile args => do
        let path :: characters := args
          | IO.eprintln "missing replay path"; return 2
        Sts2Sim.PartyReplay.run seed profile path characters
  | ["--worker"] => Sts2Sim.ReplayWorker.run
  | "--seeded-map" :: seed :: act :: rest =>
      withSeededOptions rest fun profile args => do
        match seededMapJson seed act profile args with
        | .ok json => IO.println json.pretty; return 0
        | .error msg => IO.eprintln msg; return 2
  | ["--export-sample-trace", outPath] =>
      IO.FS.writeFile outPath (serializeTraceJson Sts2Sim.SampleTrace.sampleTraceBundle true)
      IO.println s!"Exported sample trace bundle (schemaVersion={traceSchemaVersion}) to {outPath}"
      return 0
  | "--inspect" :: tracePath :: rest =>
      runInspectCommand tracePath rest
  | ["--audit-run-history", path] =>
      Sts2Sim.RunHistoryAudit.run path
  | ["--audit-act-map", path] =>
      Sts2Sim.ActMapAudit.run path
  | ["--help"] | ["-h"] | [] =>
      IO.println usage
      return 0
  | _ =>
      IO.eprintln usage
      return 2
