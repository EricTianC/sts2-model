import Sts2Model.Run.RelicObtain

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

private def card (id : Nat) (defend : Bool := false) : CardInstance :=
  { instanceId := id, modelId := ModelId.mkCard (if defend then "DEFEND_SILENT" else "STRIKE_SILENT")
  , ownerId := 1, cardType := if defend then .skill else .attack, rarity := .basic
  , targetType := if defend then .self else .anyEnemy, energyCost := { canonical := 1, baseCost := 1 }
  , tags := if defend then [.defend] else [.strike] }

private def pickup (mode : String) : Except String String := do
  let (entry, selected) ← match mode with
    | "claw" => pure ("PAELS_CLAW", none)
    | "bracelet" | "bracelet-empty" | "bracelet-missing" => pure ("BEAUTIFUL_BRACELET", none)
    | "kifuda" => pure ("KIFUDA", some [6, 2])
    | "duplicate" => pure ("KIFUDA", some [6, 6])
    | "pearl" => pure ("GOLDEN_PEARL", none)
    | "tress" => pure ("SILKEN_TRESS", none)
    | _ => throw "unknown pickup fixture"
  let mid := ModelId.mkRelic entry
  let deck := [card 1, card 2 true, { card 7 true with keywords := [.unplayable] }, card 3 true,
    card 4, card 5 true, card 6, { card 8 true with enchantment := some { modelId := ModelId.mkEnchantment "SWIFT", amount := 2 } }]
  let deck := if mode == "claw" then deck ++ [card 9 true] else if mode == "bracelet-empty" then [] else deck
  let owner : Player := {
    playerId := 1, creatureId := 1, characterId := ModelId.mkCharacter "SILENT"
    deck := deck, relics := [{ modelId := ModelId.mkRelic "RING_OF_THE_SNAKE" }] }
  let nav : RunNavigationState := {
    runState := { players := [owner], gold := 69 }, actMap := {}, currentCoord := ⟨3, 0⟩
    grabBag := { ancient := [mid, ModelId.mkRelic "PAELS_BLOOD"] } }
  let nav := if mode == "bracelet-missing" then nav else
    nav.setPlayerRngs 1 { nonCombatGeneration := some { Rng.ofSeed 1 with counter := 7 } }
  let next ← obtainRunRelic nav 1 mid selected
  let some player := next.runState.players.head? | throw "missing relic owner"
  let some rng := (next.rngsFor 1).nonCombatGeneration | throw "missing output RNG"
  let state := player.deck.map fun c =>
    let enchantment := c.enchantment.elim "-" fun e => s!"{e.modelId.entry}:{e.amount}"
    s!"{c.instanceId}@{enchantment}{if c.hasKeyword .exhaust then "!" else ""}"
  let ids := fun (xs : List ModelId) => String.intercalate "," (xs.map (·.entry))
  return s!"{ids (player.relics.map (·.modelId))}|{ids next.grabBag.ancient}|{next.runState.gold}|{rng.counter}:{rng.nextULong.1}|{String.intercalate "," state}"

private def visit (mode : String) : Except String String := do
  let crucible : RelicInstance := {
    modelId := ModelId.mkRelic "SILVER_CRUCIBLE", counter := 3, isMelted := mode == "melted" }
  let lamp : RelicInstance := { modelId := ModelId.mkRelic "LAVA_LAMP", counter := 1 }
  let owner : Player := {
    playerId := 1, creatureId := 1, characterId := ModelId.mkCharacter "SILENT"
    isActiveForHooks := mode != "inactive", relics := [crucible, lamp] }
  let coord := fun i => MapCoord.mk 3 i
  let points := (List.range 3).map fun i => (⟨coord i, .unassigned, [coord (i + 1)]⟩ : MapPoint)
  let mut nav : RunNavigationState := { runState := { players := [owner] }, actMap := { points }, currentCoord := coord 0 }
  let mut rows := []
  for (room, i) in ([RoomType.treasure, .shop, .treasure]).zipIdx do
    let (next, true) := enterMapPoint nav (coord (i + 1)) room | throw "room edge rejected"
    let [p] := next.runState.players | throw "room players changed"
    let [crucible, lamp] := p.relics | throw "room relics changed"
    rows := s!"{if shouldGenerateTreasure p then 1 else 0}:{crucible.treasureRoomsEntered}:{crucible.counter}:{lamp.counter}" :: rows
    nav := next
  return String.intercalate "," rows.reverse

private def evalLine (line : String) : Except String String := do
  let ["RUN_RELICS", kind, mode] := line.trimAscii.toString.splitOn "\t" | throw "invalid run relic vector"
  let result ← match kind with
    | "obtain" => pure (pickup mode)
    | "visit" => pure (visit mode)
    | _ => throw "unknown run relic vector"
  return match result with | .ok out => out | .error why => s!"ERR:{why}"

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected path to run relic vectors")
  for line in ← IO.FS.lines path do
    if line.isEmpty then continue
    match evalLine line with
    | .ok out => IO.println out
    | .error reason => throw (IO.userError reason)
