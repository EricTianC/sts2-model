import Sts2Tests.Fixtures.RunFixture
import Sts2Model.Content.Encounters.Decisions

namespace Sts2Tests.RoomDecisionTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content
open Sts2Tests.RunFixture (env start begin room vote)

private def hooks := vanillaDecisionRules.rooms

private def prompt (r : PartyRun) (slot : Nat) (action : RoomAction) : Except String RoomSelection := do
  let some d := (← r.roomDecisions env slot).find? (·.action == action) | throw "choice not offered"
  let some deck := d.deck | throw "expected card selector"
  return deck

/-- The same seed has a mandatory reward overlay solo but a personal deck
    selector in co-op. A teammate's card cannot answer the latter. -/
private def neow : Except String Bool := do
  let solo ← start "05MF1ERX5VEU" 1 (.standard 10)
  let bones ← solo.applyRoom env hooks 0 (.ancient 2 (ModelId.mkRelic "NEOWS_BONES"))
  let team ← start "05MF1ERX5VEU" 2 ⟨.dread, 10⟩
  let action := RoomAction.ancient 0 (ModelId.mkRelic "PRECISE_SCISSORS")
  let selector ← prompt team 0 action
  let [p,q] := team.nav.runState.players | throw "missing players"
  let some other := q.deck.head? | throw "missing teammate card"
  let [cid] ← selector.decode [1] | throw "expected one selection"
  let taken ← team.applyRoom env hooks 0 action (some [cid])
  let left ← taken.applyRoom env hooks 0 .leaveRoom
  let [after, teammate] := left.nav.runState.players | throw "missing players"
  let some early := (← left.roomDecisions env 0).find? (fun d => match d.action with | .map _ => true | _ => false)
    | throw "missing early vote"
  return !(bones.applyRoom env hooks 0 .proceedRewards).isOk && !(bones.applyRoom env hooks 0 (.skip 0)).isOk &&
    !(team.applyRoom env hooks 0 action).isOk && !(team.applyRoom env hooks 0 action (some [other.instanceId])).isOk &&
    after.deck == p.deck.filter (·.instanceId != cid) && teammate == q &&
    !(left.applyRoom env hooks 0 early.action).isOk &&
    !(left.applyBallot env hooks [(early.action, none), (early.action, none)]).isOk

/-- Card IDs in a generated grid can coincide. Click order, not model ID or
    ascending slot order, determines the order of permanent additions. -/
private def generatedGrid : Except String Bool := do
  let run ← begin 1 (.standard 10)
  let s ← run.atSeat 0
  let base := { s with phase := .room, nav.runState.currentRoom := .event }
  let event ← run.updateSeat 0 (← base.step env (.enterEvent "ROOM_FULL_OF_CHEESE"))
  let choose := RoomAction.event 0 "ROOM_FULL_OF_CHEESE" "INITIAL" "GORGE" false
  let waiting ← event.applyRoom env hooks 0 choose
  let .eventCardGrid cards _ _ := (← waiting.atSeat 0).phase | throw "missing card offer"
  let some a := cards[7]? | throw "missing last card"
  let some b := cards[1]? | throw "missing second card"
  let selector ← prompt waiting 0 .grid
  let done ← waiting.applyRoom env hooks 0 .grid (some (← selector.decode [7,1]))
  let [owner] := done.nav.runState.players | throw "missing owner"
  return selector.isGrid && !(selector.decode [7,7]).isOk && !(selector.decode [7]).isOk &&
    !(selector.decode [7,8]).isOk && !(waiting.applyRoom env hooks 0 choose).isOk &&
    (owner.deck.drop (owner.deck.length - 2)).map (·.modelId) == [a.modelId, b.modelId] &&
    (← done.atSeat 0).phase == .event (.settled "ROOM_FULL_OF_CHEESE")

/-- The automatic discount changes the quote, not the entry ID. A canceled
    purge is still available after another entry has sold. -/
private def shop : Except String Bool := do
  let r ← begin 1 (.standard 10)
  let stocked ← vote { r with nav.actMap := linearActMap [.shop] } ⟨3,1⟩
  let before ← stocked.atSeat 0
  let some inv := before.merchantStock.bind (·.native) | throw "missing inventory"
  let some (q,i) := inv.cards.zipIdx.findSome? fun (item,i) => item.bind fun q =>
    if q.onSale then some (q,i) else none | throw "missing sale"
  let member ← stocked.updateSeat 0 (← before.step env (.obtainRelic (ModelId.mkRelic "MEMBERSHIP_CARD")))
  let buy := RoomAction.buy i (some q.candidate.modelId) (q.price / 2)
  let purge := RoomAction.buy 13 none 50
  let cancel ← member.applyRoom env hooks 0 purge (some [])
  let bought ← cancel.applyRoom env hooks 0 buy
  let selector ← prompt bought 0 purge
  let removed ← bought.applyRoom env hooks 0 purge (some (← selector.decode [0]))
  return member == cancel && !(stocked.applyRoom env hooks 0 buy).isOk && !(bought.applyRoom env hooks 0 buy).isOk &&
    !(removed.applyRoom env hooks 0 purge (some [])).isOk && (← removed.atSeat 0).shopRemovals == 1 &&
    removed.nav.runState.gold + 50 + q.price / 2 == member.nav.runState.gold

/-- A third player's Mend spends only that seat's option. Confirming an
    upgrade after cancel uses the recipient's original permanent identity. -/
private def camp : Except String Bool := do
  let start ← begin 3 ⟨.dread,10⟩
  let r := { start with nav.actMap := linearActMap [.restSite] }
  let vote := RoomAction.map ⟨3,1⟩
  let camp ← r.applyBallot env hooks (List.replicate 3 (vote, none))
  let reserved ← camp.reserveChoice 0 0
  let canceled ← reserved.applyRoom env hooks 0 (.rest .smith) (some [])
  let mended ← canceled.applyRoom env hooks 2 (.mend 0)
  let selector ← prompt mended 0 (.rest .smith)
  let [cid] ← selector.decode [0] | throw "missing upgrade"
  let done ← mended.applyRoom env hooks 0 (.rest .smith) (some [cid])
  let owner ← (← done.atSeat 0).singlePlayer
  return !(r.applyRoom env hooks 0 vote).isOk && canceled == reserved &&
    !(canceled.applyRoom env hooks 0 .leaveRoom).isOk && (done.applyRoom env hooks 0 .leaveRoom).isOk &&
    !(mended.applyRoom env hooks 2 (.rest .heal)).isOk && !(done.applyRoom env hooks 0 (.rest .heal)).isOk &&
    (← done.atSeat 0).currentHp > (← camp.atSeat 0).currentHp &&
    owner.deck.any (fun c => c.instanceId == cid && c.upgradeLevel == 1)

/-- Back leaves the linked set pending, but claiming a sibling consumes all
    its options. Proceed skips the other pending indices and exits once. -/
private def linked : Except String Bool := do
  let r ← room 1 (.standard 10)
  let s ← r.atSeat 0
  let some card := env.cardFactory "DASH" 1 0 | throw "missing Dash"
  let rewards : List ExpeditionReward := [.linked [.gold 19, .cards [card]], .independent (.gold 5)]
  let offers ← r.updateSeat 0 (← s.step env (.restoreRewards rewards))
  let reserved ← offers.reserveChoice 0 0
  let back ← reserved.applyRoom env hooks 0 (.cardBack 0 1)
  let taken ← back.applyRoom env hooks 0 (.claim 0 0 none)
  let left ← taken.applyRoom env hooks 0 .proceedRewards
  return back == reserved && !(back.applyRoom env hooks 0 (.cardBack 0 0)).isOk &&
    !(taken.applyRoom env hooks 0 (.claim 0 1 (some 0))).isOk && left.allAt .map &&
    left.nav.runState.gold == r.nav.runState.gold + 19 && left.choiceSync.getChoiceId 1 == 1

/-- A Driftwood reroll is still inside the chooser. Back enables Proceed
    without restoring the reroll or consuming the refreshed offer. -/
private def reroll : Except String Bool := do
  let r ← begin 1 (.standard 10)
  let s ← r.atSeat 0
  let base := { s with phase := .room, nav.runState.currentRoom := .event }
  let drift ← base.step env (.obtainRelic (ModelId.mkRelic "DRIFTWOOD"))
  let event ← r.updateSeat 0 (← drift.step env (.enterEvent "BRAIN_LEECH"))
  let initial ← event.applyRoom env hooks 0 (.event 1 "BRAIN_LEECH" "INITIAL" "RIP" false)
  let active ← initial.applyRoom env hooks 0 (.reroll 0)
  let back ← active.applyRoom env hooks 0 (.cardBack 0 0)
  let done ← back.applyRoom env hooks 0 (.claim 0 0 (some 0))
  return !(active.applyRoom env hooks 0 .proceedRewards).isOk && !(active.applyRoom env hooks 0 (.skip 0)).isOk &&
    !(back.applyRoom env hooks 0 (.reroll 0)).isOk && (back.applyRoom env hooks 0 .proceedRewards).isOk &&
    (← done.atSeat 0).rewards.head?.any (·.status == .claimed 0 (some 0))

/-- A stale index cannot open a confirmation on a different page. Dismissing
    it leaves both options enabled; a separate abandon command ends the run. -/
private def stalePage : Except String Bool := do
  let r ← begin 1 (.standard 10)
  let s ← r.atSeat 0
  let base := { s with phase := .room, nav.runState.currentRoom := .event }
  let event ← r.updateSeat 0 (← base.step env (.enterEvent "TRIAL"))
  let reject := RoomAction.event 1 "TRIAL" "INITIAL" "REJECT" false
  let page ← event.applyRoom env hooks 0 reject
  let double := RoomAction.event 1 "TRIAL" "REJECT" "DOUBLE_DOWN" false
  let dismissed ← page.applyRoom env hooks 0 double
  let repeated ← dismissed.applyRoom env hooks 0 double
  let terminal ← repeated.updateSeat 0 (← (← repeated.atSeat 0).step env .abandon)
  return !(page.applyRoom env hooks 0 reject).isOk &&
    (← repeated.roomDecisions env 0).map (·.action) == [.event 0 "TRIAL" "REJECT" "ACCEPT" false, double] &&
    terminal.allAt (.terminal .abandoned) &&
    (← terminal.roomDecisions env 0).map (·.action) == [.terminal .abandoned] &&
    !(terminal.applyRoom env hooks 0 (.terminal .abandoned)).isOk

/-- A contested four-seat ballot awards a second relic to the loser. Preview
    cannot consume the fight or the shuffle, or unlock leave prematurely. -/
private def treasure : Except String Bool := do
  let r ← begin 4 ⟨.dread,10⟩
  let chest ← vote { r with nav.actMap := linearActMap [.treasure] } ⟨3,1⟩
  let first ← chest.applyRoom env hooks 2 .openChest
  let others ← first.applyRoom env hooks 0 .openChest
  let others ← others.applyRoom env hooks 3 .openChest
  let picking ← others.applyRoom env hooks 1 .openChest
  let votes := [RoomAction.treasure (some 0), .treasure (some 0), .treasure none, .treasure none]
  let prompts ← picking.ballotSelections env votes
  let selections ← prompts.mapM fun d => d.mapM fun sel => sel.decode (List.range sel.minCount)
  let awarded ← picking.applyBallot env hooks (votes.zip selections)
  let [a,b,c,d] := awarded.nav.runState.players | throw "missing party"
  let gained := fun (p : Player) => p.relics.any (fun x => picking.treasureRelics.contains x.modelId)
  return (← first.atSeat 2).openedTreasureChest && !(← first.atSeat 0).openedTreasureChest &&
    (← first.atSeat 0).nav.runState.gold == (← chest.atSeat 0).nav.runState.gold &&
    !(first.applyRoom env hooks 2 .openChest).isOk && !(others.ballotSelections env votes).isOk &&
    !(picking.applyRoom env hooks 0 .leaveRoom).isOk && !(picking.applyBallot env hooks [(.treasure none,none)]).isOk &&
    awarded.treasureRelics.isEmpty && gained a && gained b && !gained c && !gained d &&
    awarded.nav.runState.rngSet.treasureRoomRelics.counter > picking.nav.runState.rngSet.treasureRoomRelics.counter

def allRoomDecisionTests : List (String × Bool) :=
  [ ("room_neow_mandatory_and_personal_decks", neow)
  , ("room_generated_grid_click_order", generatedGrid)
  , ("room_shop_live_discount_stable_purge_id", shop)
  , ("room_camp_mend_then_smith", camp)
  , ("room_linked_back_sibling_and_proceed", linked)
  , ("room_reroll_modal_back_and_reopen", reroll)
  , ("room_stale_page_cannot_abandon", stalePage)
  , ("room_ballot_contested_treasure", treasure) ]
  |>.map fun (name,result) => (name,result.toOption == some true)

end Sts2Tests.RoomDecisionTests
