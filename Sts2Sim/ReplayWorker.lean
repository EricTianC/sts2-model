import Sts2Sim.ReplayWorker.Execution
import Sts2Sim.RunSession
import Sts2Sim.PartySession

/-!
  Native JSON-lines replay worker for the recorded-game differential tools.
  Only recorded initial state and explicit external inputs cross this boundary.
-/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Replay

private def handle (j : Json) : Json :=
  match (do let mode : String ← getFieldReq j "mode"; pure mode) with
  | .error e => Json.mkObj [("error", toJson s!"unsupported worker mode: {e}"), ("frames", .arr #[])]
  | .ok "run" => RunReplay.replay j playRoom
  | .ok "combat" =>
      match replayCombat j with
      | .ok out => out
      | .error msg => Json.mkObj [("error", toJson msg), ("frames", .arr #[])]
  | .ok "step" =>
      match runStep j with
      | .ok out => out
      | .error msg => Json.mkObj [("status", .str "unsupported"), ("error", toJson msg)]
  | .ok mode => Json.mkObj [("error", toJson s!"unsupported worker mode: {mode}"), ("frames", .arr #[])]

def serve : IO Unit := do
  let input ← IO.getStdin
  let output ← IO.getStdout
  let mut session := none
  let mut party := none
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let response ← match Json.parse line with
      | .ok j => do
        match (j.getObjValAs? String "mode").toOption with
        | some "decision" =>
          let (next, result) := RunSession.handle session j
          session := next
          pure result
        | some "party" =>
          let (next, result) := PartySession.handle party j
          party := next
          pure result
        | _ => pure (handle j)
      | .error msg => pure (Json.mkObj [("error", toJson msg), ("frames", .arr #[])])
    output.putStrLn response.compress
    output.flush

end Sts2Sim.ReplayWorker

def Sts2Sim.ReplayWorker.run : IO UInt32 := do
  Sts2Sim.ReplayWorker.serve
  pure 0
