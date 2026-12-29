import Sts2Model.Run.Party.State
import Sts2Model.Run.Expedition

namespace Sts2Model.Run.PartyRun

open Core Model Combat Hook Mechanics

/-- EventSynchronizer.cs:146–195. Resolve a shared page only after every
    player has voted. A selector belongs to the winning option, not the vote. -/
def eventBallot (run : PartyRun) (env : EffectEnv) (votes : List Nat) : Except String (Nat × Rng) := do
  unless votes.length == run.seats.length do throw "expected one event vote per seat"
  let mut current := none
  for (choice,slot) in votes.zipIdx do
    let view ← (← run.atSeat slot).eventPage env
    discard (view.unlocked choice)
    let key := (view.id, view.page)
    unless view.spec.isShared && (current.isNone || current == some key) do throw "not a shared event page"
    current := some key
  let (some winner, next) := run.eventSelection.nextItem votes | throw "empty event ballot"
  return (winner, next)

def sharedEvent (run : PartyRun) (env : EffectEnv)
    (votes : List (Nat × Option (List CardInstanceId))) : Except String PartyRun := do
  let (winner, next) ← run.eventBallot env (votes.map Prod.fst)
  let mut cur := { run with eventSelection := next }
  for ((_,selected),slot) in votes.zipIdx do
    let s ← cur.atSeat slot
    let next ← { s with eventEnemies := cur.eventEnemies, nav.runState.currentRoom := .event }.step env
      (.chooseEventOption winner selected)
    cur ← cur.updateSeat slot next
    if next.nav.runState.currentRoom == .monster then
      let some enemies := next.eventEnemies | throw "event did not supply enemies"
      let some id := next.encounter | throw "event did not supply a combat ID"
      if cur.encounter.any (· != id.entry) then throw "event combat mismatch"
      cur := { cur with encounter := some id.entry, eventEnemies := some enemies }
  return cur

/-- Only actions that resolve an existing offer may be submitted by a seat.
    Room, encounter, item and reward injection belong to the resolved API. -/
def choose (run : PartyRun) (env : EffectEnv) (slot : Nat) (action : ExpeditionAction) :
    Except String PartyRun := do
  let s ← run.atSeat slot
  match action with
  | .chooseEventOption .. =>
    let .event (.active id ..) := s.phase | throw "no active event"
    let some spec := env.eventSpec id | throw s!"unknown event: {id}"
    if spec.isShared then throw "shared event requires a ballot"
  | .chooseGrant | .buyBlitz ..
  | .chooseAncientRelic .. | .chooseRelicCard .. | .chooseRelicBundle .. | .chooseRelicCards ..
  | .buyMerchantCard .. | .buyMerchantPotion .. | .buyMerchantRelic .. | .removeMerchantCard ..
  | .restHeal | .restSmith .. | .cancelSmith | .restLift | .restDig .. | .restCook .. | .restClone | .restKindle
  | .restEvolve | .restRestore | .restHatch
  | .crystalSphereSetTool .. | .crystalSphereClick .. | .claimGold .. | .chooseCard ..
  | .rerollCardReward .. | .sacrificeCardReward .. | .claimPotion .. | .selectPotion .. | .claimRelic ..
  | .claimCardRemoval .. | .discardPotion .. | .skipReward .. | .leaveRewards => pure ()
  | .leaveRoom =>
    if run.nav.runState.currentRoom == .treasure && (!s.openedTreasureChest || !run.treasureRelics.isEmpty) then
      throw "unresolved treasure chest"
  | _ => throw "not a personal room choice"
  let updated ← run.updateSeat slot (← s.step env action)
  let updated := match run.nav.rules.removeAfterReplacement, updated.nav.rules.removeAfterReplacement with
    | some id, none =>
      { updated with seats := updated.seats.map fun seat =>
          { seat with progress.personalRelicBag := seat.progress.personalRelicBag.map (·.removeRelic id) } }
    | _, _ => updated
  let updated := if updated.nav.eventOnlyAct != run.nav.eventOnlyAct then
      let (players, m) := attachSpoilsMapToActMap updated.nav.runState.players updated.nav.actMap
        updated.nav.runState.currentActIndex
      { updated with nav.runState.players := players, nav.actMap := m }
    else updated
  -- One player finishing early does not close the room for their teammates.
  if updated.allAt .map || updated.allAt .nextAct then return updated
  return { updated with nav.runState.currentRoom := run.nav.runState.currentRoom }

/-- A single voter still consumes EventSelection. A custom inventory instead
    reports a close action, with no option index and no synchronizer ballot. -/
def soloEvent (run : PartyRun) (env : EffectEnv) (option : Option Nat) (cards : Option (List CardInstanceId)) :
    Except String PartyRun := do
  unless run.seats.length == 1 do throw "expected one event participant"
  let s ← run.atSeat 0
  let view ← s.eventPage env
  if let some i := option then
    if view.spec.isShared then return ← run.sharedEvent env [(i, cards)]
    return ← run.choose env 0 (.chooseEventOption i cards)
  if cards.isSome then throw "unexpected selection on event exit"
  let some exit := view.spec.customExit | throw "expected an event option"
  let some i := view.options.findIdx? (·.optionId == exit) | throw "missing custom event exit"
  run.updateSeat 0 (← s.step env (.chooseEventOption i))

/-- MerchantInventory.cs:72–87,139–146: sold entries keep their original
    indices. Purge is the final entry, never the last visible item. -/
def buy (run : PartyRun) (env : EffectEnv) (slot id : Nat) (cards : Option (List CardInstanceId)) :
    Except String PartyRun := do
  let some seat := run.seats[slot]? | throw "invalid player slot"
  let some stock := seat.progress.merchantStock.bind (·.native) | throw "missing native merchant stock"
  let purchase := run.choose env slot
  let cardCount := stock.cards.length
  if id < cardCount then
    if cards.isSome then throw "unexpected deck choice for merchant card"
    return ← purchase (.buyMerchantCard id)
  let id := id - cardCount
  let relicCount := stock.relics.length
  if id < relicCount then return ← purchase (.buyMerchantRelic id cards)
  let id := id - relicCount
  let potionCount := stock.potions.length
  if id < potionCount then
    if cards.isSome then throw "unexpected deck choice for merchant potion"
    return ← purchase (.buyMerchantPotion id)
  unless id == potionCount do throw "merchant entry out of range"
  let some [card] := cards | throw "merchant removal requires one deck card"
  purchase (.removeMerchantCard card)

/-- CardReward.cs:203–256: a grid choice includes the first alternative
    immediately after the last card. Non-card rewards do not reserve an ID. -/
def selectReward (run : PartyRun) (env : EffectEnv) (slot reward : Nat)
    (selection : Option (Nat × Nat)) : Except String PartyRun := do
  let some seat := run.seats[slot]? | throw "invalid player slot"
  let some r := seat.progress.rewards[reward]? | throw "invalid reward index"
  let offer ← match r with
    | .independent x _ | .rerollable x .. => pure x
    | .linked .. => throw "linked rewards not supported"
  match offer, selection with
  | .gold _, none => run.choose env slot (.claimGold reward)
  | .potion _, none => run.choose env slot (.selectPotion reward)
  | .relic _, none => run.choose env slot (.claimRelic reward)
  | _, some (choice, index) => do
    let count ← match offer with
      | .rolledCards xs => pure xs.length
      | .cards xs .. => pure xs.length
      | _ => throw "unexpected card selection"
    if index > count then throw "unsupported card reward alternative"
    let action := if index == count then ExpeditionAction.skipReward reward else .chooseCard reward index
    (← run.reserveChoice slot choice).choose env slot action
  | _, _ => throw "unsupported or incomplete reward selection"

/-- MendRestSiteOption.cs:76–151: the giver spends the option and reserves
    the choice ID; the target gets AfterRestSiteHeal, not Heal's reward set. -/
def mend (run : PartyRun) (env : EffectEnv) (slot target : Nat) : Except String PartyRun := do
  let giver ← run.atSeat slot
  let recipient ← run.atSeat target
  unless run.nav.runState.currentRoom == .restSite && giver.phase == .room && slot != target do
    throw "mend requires a teammate at a rest site"
  if giver.usedRestSite || giver.usedRestOptions.contains .mend then throw "mend already used"
  let [owner] := giver.nav.runState.players | throw "missing mend owner"
  let [player] := recipient.nav.runState.players | throw "missing mend target"
  let sync := run.choicesFor (run.nav.runState.players.map (·.playerId))
  let (sync,id) := sync.reserveChoiceId owner.playerId
  let sync := sync.recordChoice owner.playerId id (.creature player.creatureId)
  let cur ← run.updateSeat slot (giver.spendRest env owner .mend)
  let healed ← (← cur.atSeat target).healAtRest env player
  let next ← cur.updateSeat target healed
  return { next with choiceSync := sync }

end Sts2Model.Run.PartyRun
