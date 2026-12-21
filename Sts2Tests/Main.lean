/-
  Standalone Lean test runner (`lake test` / `lake exe sts2test`).
  Runs all unit/witness suites plus the 5 golden regression corpora under `Sts2Tests/Data/*.tsv`.
  Also provides `--eval-vectors <tsv>` for vector corpus evaluation.
-/
import Sts2Tests.Core
import Sts2Tests.Combat
import Sts2Tests.Cards
import Sts2Tests.Replay
import Sts2Tests.Run

private def runCorpora (mode : Sts2Tests.Corpus.CorpusMode) : IO UInt32 := do
  let corpora :=
    [ Sts2Tests.Corpus.microV01150Corpus
    , Sts2Tests.CoreDomain.corpus
    , Sts2Tests.CombatDomain.corpus
    , Sts2Tests.CardsDomain.corpus
    , Sts2Tests.ReplayDomain.corpus
    , Sts2Tests.RunDomain.corpus ]
  let mut corpusFailed : Nat := 0
  let mut corpusPassed : Nat := 0
  let mut corpusEval : Nat := 0
  let mut corpusDeferred : Nat := 0
  for spec in corpora do
    let stats ← Sts2Tests.Corpus.runCorpusSpecMode spec mode
    corpusPassed := corpusPassed + stats.passed
    corpusEval := corpusEval + stats.evaluated
    corpusDeferred := corpusDeferred + stats.deferredLegacy
    if !stats.ok then
      corpusFailed := corpusFailed + 1
  let label := match mode with
    | .activeOnly => "Active corpus (Native v0.115.0 Micro + InternalContract + synthetic QUEUE_SET)"
    | .legacyOnly => "Legacy v0.113.1 corpus"
    | .all => "Full corpus (Active + Legacy v0.113.1)"
  IO.println s!"{label} summary: {corpusPassed}/{corpusEval} vectors passed across {corpora.length} domains (failed_domains={corpusFailed})"
  if corpusDeferred > 0 then
    IO.println s!"Legacy v0.113.1 corpus deferred: {corpusDeferred} vectors (not counted as PASS; run `lake exe sts2test --legacy` for diagnostics)"
  return if corpusFailed == 0 then 0 else 1

private def runAllTests (mode : Sts2Tests.Corpus.CorpusMode) : IO UInt32 := do
  let suite :=
    Sts2Tests.CoreDomain.unitTests ++
      Sts2Tests.CombatDomain.unitTests ++
      Sts2Tests.CardsDomain.unitTests ++
      Sts2Tests.ReplayDomain.unitTests ++
      Sts2Tests.RunDomain.unitTests
  let mut unitFailed : Nat := 0
  for (name, ok) in suite do
    if ok then
      IO.println s!"[PASS] {name}"
    else
      IO.println s!"[FAIL] {name}"
      unitFailed := unitFailed + 1
  IO.println s!"Unit/Witness summary: {suite.length - unitFailed}/{suite.length} passed (failed={unitFailed})"
  let corpusCode ← runCorpora mode
  return if unitFailed == 0 && corpusCode == 0 then 0 else 1

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--eval-vectors", path] =>
      let content ← IO.FS.readFile path
      for line in content.splitOn "\n" do
        let t := line.trimAscii.toString
        if !t.isEmpty then
          IO.println (Sts2Tests.VectorEval.evalLine t)
      return 0
  | [] =>
      runAllTests .activeOnly
  | ["--legacy"] =>
      runCorpora .legacyOnly
  | ["--all"] =>
      runAllTests .all
  | _ =>
      IO.eprintln "Usage: sts2test [--legacy | --all | --eval-vectors <tsv>]"
      return 2
