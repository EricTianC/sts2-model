import Sts2Model

namespace Sts2Sim.RoomActions

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

def reserve (run : PartyRun) (choice : Nat) : Except String PartyRun := do
  let [p] := run.nav.runState.players | throw "expected one player"
  let (sync, expected) := run.choiceSync.reserveChoiceId p.playerId
  unless choice == expected do throw s!"expected choice {expected}, got {choice}"
  return { run with choiceSync := sync }

def selectDeck (run : PartyRun) (choice : Option Nat) (indices : List Nat) :
    Except String (PartyRun × Option (List CardInstanceId)) := do
  let some id := choice | do
    unless indices.isEmpty do throw "deck selection without a choice"
    return (run, none)
  let [p] := run.nav.runState.players | throw "expected one player"
  let ids ← indices.mapM fun i => do
    let some c := p.deck[i]? | throw s!"invalid deck selection {i}"
    pure c.instanceId
  return (← reserve run id, some ids)

private def activeEvent (s : ExpeditionProgress) : Except String String := do
  let .event (.active id ..) := s.phase | throw "no active event"
  return id

private def nativeStock (s : ExpeditionProgress) : Except String RolledMerchantStock := do
  let some stock := s.merchantStock.bind (·.native) | throw "missing native merchant stock"
  return stock

/-- MerchantInventory.cs:72–87,139–146. Sold slots retain their IDs. -/
private def purchase (stock : RolledMerchantStock) (id : Nat) (cards : Option (List CardInstanceId)) :
    Except String ExpeditionAction := do
  if id < stock.cards.length then
    if cards.isSome then throw "unexpected deck choice for merchant card"
    return .buyMerchantCard id
  let id := id - stock.cards.length
  if id < stock.relics.length then return .buyMerchantRelic id cards
  let id := id - stock.relics.length
  if id < stock.potions.length then
    if cards.isSome then throw "unexpected deck choice for merchant potion"
    return .buyMerchantPotion id
  unless id == stock.potions.length do throw "merchant entry out of range"
  let some [card] := cards | throw "merchant removal requires one deck card"
  return .removeMerchantCard card

/-- FakeMerchant.cs:93–98,113–125: the custom inventory has no native event
    ballot. Resolve the modeled leave option without advancing EventSelection. -/
private def leaveCustomEvent (run : PartyRun) : Except String PartyRun := do
  let s ← run.atSeat 0
  let .event (.active id page _ vars) := s.phase | throw "no active event"
  unless id == fakeMerchantEvent.id do throw "expected an event option"
  let options := fakeMerchantEvent.options page s.eventContext s.currentHp s.maxHp vars
  let some slot := options.findIdx? (·.optionId == "LEAVE") | throw "missing custom event exit"
  run.updateSeat 0 (← s.step vanillaEffectEnv (.chooseEventOption slot))

def apply (run : PartyRun) (j : Json) : Except String PartyRun := do
  let [seat] := run.seats | throw "expected one seat"
  let (run, cards) ← match (j.getObjVal? "selection").toOption with
    | none => pure (run, none)
    | some sel => do selectDeck run (some (← sel.getObjValAs? Nat "choice")) (← sel.getObjValAs? (List Nat) "deck")
  match ← j.getObjValAs? String "kind" with
  | "event" =>
    let id ← activeEvent seat.progress
    let some spec := vanillaEffectEnv.eventSpec id | throw s!"unknown event: {id}"
    let some option ← j.getObjValAs? (Option Nat) "option" | do
      if cards.isSome || (j.getObjVal? "grid").isOk then throw "unexpected selection on event exit"
      return ← leaveCustomEvent run
    let next ← if spec.isShared then run.sharedEvent vanillaEffectEnv [(option, cards)]
      else run.choose vanillaEffectEnv 0 (.chooseEventOption option cards)
    -- EventModel.cs:691–698: grid positions refer to the generated offer,
    -- not to cards in the player's deck before the event.
    if let some grid := (j.getObjVal? "grid").toOption then
      if cards.isSome then throw "multiple event selections"
      let next ← reserve next (← grid.getObjValAs? Nat "choice")
      next.choose vanillaEffectEnv 0 (.chooseRelicCards (← grid.getObjValAs? (List Nat) "indices"))
    else return next
  | "rest" =>
    match ← j.getObjValAs? String "option", cards with
    | "HEAL", none => run.choose vanillaEffectEnv 0 .restHeal
    | "SMITH", some [card] => run.choose vanillaEffectEnv 0 (.restSmith card)
    | "SMITH", some [] =>
      -- SmithRestSiteOption.cs:35–51: cancellation still consumed a choice ID,
      -- but did not use an option or fire the smith hooks.
      let [p] := run.nav.runState.players | throw "expected one player"
      unless run.nav.runState.currentRoom == .restSite && seat.progress.phase == .room &&
          !seat.progress.usedRestSite && !seat.progress.usedRestOptions.contains .smith &&
          p.deck.any (Sts2Model.Command.canOfferCardUpgradeWith vanillaEffectEnv.upgradeSpec) do
        throw "smith option unavailable"
      return run
    | option, _ => throw s!"invalid rest choice: {option}"
  | "take" =>
    let index ← j.getObjValAs? (Option Nat) "index"
    run.resolveTreasure vanillaEffectEnv [(index, cards)]
  | "buy" =>
    let stock ← nativeStock seat.progress
    run.choose vanillaEffectEnv 0 (← purchase stock (← j.getObjValAs? Nat "entry") cards)
  | kind => throw s!"unknown room action: {kind}"

private def shop (stock : RolledMerchantStock) (p : Player) (removal : Nat) : Except String Json := do
  let quote := fun (id : Nat) (entry : Option String) (base : Nat) => Json.mkObj
    [("id", toJson id), ("entry", toJson entry), ("cost", toJson (effectiveMerchantPrice vanillaEffectEnv.runRelic p base))]
  let mut entries := #[]
  for item in stock.cards do
    let some c := item | throw "unstocked card on merchant entry"
    entries := entries.push (quote entries.size (some c.candidate.modelId.entry) c.price)
  for group in [stock.relics, stock.potions] do
    for item in group do
      let some q := item | throw "unstocked item on merchant entry"
      entries := entries.push (quote entries.size (some q.modelId.entry) q.price)
  return .arr (entries.push (quote entries.size none removal))

def project (run : PartyRun) (kind : String) : Except String (String × Json) := do
  let [seat] := run.seats | throw "expected one seat"
  let s := seat.progress
  match kind with
  | "event" => return ("event", toJson (← activeEvent s))
  | "treasure" =>
    unless run.nav.runState.currentRoom == .treasure && s.openedTreasureChest do throw "expected opened treasure"
    return ("treasure", toJson (run.treasureRelics.map (·.entry)))
  | "shop" =>
    let [p] := run.nav.runState.players | throw "expected one player"
    return ("stock", ← shop (← nativeStock s) p (merchantRemovalPrice run.nav.runState.config s.shopRemovals))
  | _ => throw s!"unknown room projection: {kind}"

end Sts2Sim.RoomActions
