import Sts2Model.Content.Registry
import Sts2Model.Run.PartyTreasure
import Lean.Data.Json

/-! Translate recording indices into persistent deck IDs and dispatch explicit
    actions. The model validates offers, phases, votes and cancellations. -/
namespace Sts2Sim.RoomActions

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

def selectDeck (run : PartyRun) (choice : Option Nat) (indices : List Nat) :
    Except String (PartyRun × Option (List CardInstanceId)) := do
  let some id := choice | do
    unless indices.isEmpty do throw "deck selection without a choice"
    return (run, none)
  let [p] := run.nav.runState.players | throw "expected one player"
  let ids ← indices.mapM fun i => do
    let some c := p.deck[i]? | throw s!"invalid deck selection {i}"
    pure c.instanceId
  return (← run.reserveChoice 0 id, some ids)

def apply (run : PartyRun) (j : Json) : Except String PartyRun := do
  let [_] := run.seats | throw "expected one seat"
  let (run, cards) ← match (j.getObjVal? "selection").toOption with
    | none => pure (run, none)
    | some sel => do selectDeck run (some (← sel.getObjValAs? Nat "choice")) (← sel.getObjValAs? (List Nat) "deck")
  match ← j.getObjValAs? String "kind" with
  | "event" =>
    let option ← j.getObjValAs? (Option Nat) "option"
    let next ← run.soloEvent vanillaEffectEnv option cards
    -- EventModel.cs:691–698: grid indices refer to the generated offer,
    -- not to the deck before the event.
    if let some grid := (j.getObjVal? "grid").toOption then
      if option.isNone then throw "unexpected selection on event exit"
      if cards.isSome then throw "multiple event selections"
      let next ← next.reserveChoice 0 (← grid.getObjValAs? Nat "choice")
      next.choose vanillaEffectEnv 0 (.chooseRelicCards (← grid.getObjValAs? (List Nat) "indices"))
    else return next
  | "rest" =>
    match ← j.getObjValAs? String "option", cards with
    | "HEAL", none => run.choose vanillaEffectEnv 0 .restHeal
    | "SMITH", some [card] => run.choose vanillaEffectEnv 0 (.restSmith card)
    | "SMITH", some [] => run.choose vanillaEffectEnv 0 .cancelSmith
    | option, _ => throw s!"invalid rest choice: {option}"
  | "take" =>
    let index ← j.getObjValAs? (Option Nat) "index"
    run.resolveTreasure vanillaEffectEnv [(index, cards)]
  | "buy" => run.buy vanillaEffectEnv 0 (← j.getObjValAs? Nat "entry") cards
  | kind => throw s!"unknown room action: {kind}"

end Sts2Sim.RoomActions
