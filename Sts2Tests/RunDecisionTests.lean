import Sts2Tests.Fixtures.RunFixture

namespace Sts2Tests.RunDecisionTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content
open Sts2Tests.RunFixture (env begin first vote)

-- A populated offer is the input here. Dropping a reward and choosing it
-- are different operations; the latter must not draw new random numbers.
private def withReward (offer : ExpeditionOffer) (setUp : Player → Player) : Except String PartyRun := do
  let r ← begin 2 (.standard 10)
  let s ← r.atSeat 0
  let [p] := s.nav.runState.players | throw "missing reward owner"
  r.updateSeat 0 { s with phase := .rewards, rewards := [.independent offer], nav.runState.players := [setUp p] }

/-- PotionReward.OnSelect returns false on TooFull, permitting a second attempt. -/
private def fullInventory : Except String Bool := do
  let potion := ModelId.mkPotion "ENERGY_POTION"
  let old : Option PotionInstance := some ⟨ModelId.mkPotion "BLOCK_POTION"⟩
  let r ← withReward (.potion potion) fun p => { p with potions := [old, old] }
  let waiting ← r.selectReward env 0 0 none
  let freed ← waiting.choose env 0 (.discardPotion 1)
  let taken ← freed.selectReward env 0 0 none
  let [owner,other] := taken.nav.runState.players | throw "missing player"
  return !(r.choose env 0 (.claimPotion 0)).isOk && waiting == r &&
    owner.potions == [old, some ⟨potion⟩] && taken.nav.runState.rngSet == r.nav.runState.rngSet &&
    taken.nav.playerRngs == r.nav.playerRngs && some other == r.nav.runState.players[1]? &&
    !(taken.selectReward env 0 0 none).isOk && taken.choiceSync == r.choiceSync

/-- NotAllowed is consumed even though no potion enters a slot. -/
private def prohibitedPotion : Except String Bool := do
  let offer := ExpeditionOffer.potion (ModelId.mkPotion "ENERGY_POTION")
  let r ← withReward offer fun p => { p with potions := [none], relics := [{ modelId := ModelId.mkRelic "SOZU" }] }
  let result ← r.selectReward env 0 0 none
  return !(r.choose env 0 (.claimPotion 0)).isOk && (← result.atSeat 0).rewards == [.independent offer (.claimed 0 none)] &&
    result.nav == r.nav && !(result.choose env 0 (.skipReward 0)).isOk &&
    !(result.selectReward env 0 0 none).isOk

/-- UDAY7FP3EKAR: Toxic Egg is taken while the elite's card grid is open.
    Do not re-run old relics, re-roll the grid or change a fixed reward. -/
private def relicRefresh : Except String Bool := do
  let egg := ExpeditionOffer.relic (ModelId.mkRelic "TOXIC_EGG")
  let run ← withReward egg fun p => { p with relics := [{ modelId := ModelId.mkRelic "SILVER_CRUCIBLE" }] }
  let s ← run.atSeat 0
  let some attack := env.cardFactory "LEADING_STRIKE" 1 4000 | throw "missing attack"
  let some skill := env.cardFactory "BACKFLIP" 1 4001 | throw "missing skill"
  let fixed := ExpeditionReward.independent (.cards [skill] true true)
  let rolled := ExpeditionReward.rerollable (.cards [attack, skill]) (.encounter .eliteEncounter true) 2
  let ready ← run.updateSeat 0 { s with rewards := s.rewards ++ [fixed, rolled] }
  let taken ← ready.selectReward env 0 0 none
  let after ← taken.atSeat 0
  let [_, untouched, .rerollable (.cards [a, b] ..) (.encounter .eliteEncounter true) 2] := after.rewards
    | throw "reward source or position changed"
  let owner ← after.singlePlayer
  return untouched == fixed && a == attack && b.modelId == skill.modelId && b.upgradeLevel == 1 &&
    owner.relics.head? == (← s.singlePlayer).relics.head? && taken.nav.playerRngs == run.nav.playerRngs &&
    taken.nav.runState.rngSet == run.nav.runState.rngSet && after.nav.rarityOdds == s.nav.rarityOdds

/-- The index immediately after a card grid is Skip. A replay may not use a
    future choice ID, skip twice, or reserve an ID on a non-grid reward. -/
private def cardGrid : Except String Bool := do
  let some card := env.cardFactory "DASH" 1 4000 | throw "missing Dash"
  let offer := ExpeditionOffer.cards [card]
  let r ← withReward offer id
  let skipped ← r.selectReward env 0 0 (some (0,1))
  let gold ← withReward (.gold 8) id
  return skipped.nav == r.nav && (← skipped.atSeat 0).rewards == [.independent offer .skipped] &&
    skipped.choiceSync.getChoiceId 1 == 1 && skipped.choiceSync.getChoiceId 2 == 0 &&
    !(r.selectReward env 0 0 none).isOk && !(r.selectReward env 0 0 (some (0,2))).isOk &&
    !(r.selectReward env 0 0 (some (1,0))).isOk && !(skipped.selectReward env 0 0 (some (1,0))).isOk &&
    !(gold.selectReward env 0 0 (some (0,0))).isOk

/-- MerchantInventory.Setup precedes AfterRoomEntered. The Maw Bank owner
    earns 12 gold exactly once, without rolling the stock a second time. -/
private def stockBeforeHooks : Except String Bool := do
  let start ← begin 2 ⟨.dread,10⟩
  let [p,q] := start.nav.runState.players | throw "missing players"
  let p := { p with relics := { modelId := ModelId.mkRelic "MAW_BANK", rarity := .event } :: p.relics }
  let r := { start with nav.actMap := linearActMap [.shop], nav.runState.players := [p,q] }
  let (coord,saved) ← r.resolveMapVote env.runRelic [⟨3,1⟩,⟨3,1⟩]
  let arrival ← arriveParty saved coord
  let .merchant stock .. := arrival | throw "missing shop observation"
  let before ← stock.atSeat 0
  let some invoice := before.merchantStock.bind (·.native) | throw "missing shop stock"
  let ready ← arrival.finish env
  let after ← ready.atSeat 0
  let some (price,i) := invoice.cards.zipIdx.findSome? fun (item,i) => item.bind fun card =>
    if card.onSale then some (card.price,i) else none | throw "no sale"
  let paid ← ready.buy env 0 i none
  let outOfRange := invoice.cards.length + invoice.relics.length + invoice.potions.length + 1
  return before.nav.runState.gold == p.gold && after.nav.runState.gold == p.gold + 12 &&
    (← ready.atSeat 1).nav.runState.gold == q.gold && after.merchantStock == before.merchantStock &&
    ready.nav.playerRngs == stock.nav.playerRngs && (← paid.atSeat 0).nav.runState.gold + price == p.gold + 12 &&
    !(ready.buy env 0 i (some [])).isOk && !(ready.buy env 0 outOfRange none).isOk && !(paid.buy env 0 i none).isOk

/-- SmithRestSiteOption: cancellation advances only the grid choice ID. -/
private def cancelSmith : Except String Bool := do
  let start ← begin 2 ⟨.dread,10⟩
  let camp ← vote { start with nav.actMap := linearActMap [.restSite] } ⟨3,1⟩
  let p :: _ := camp.nav.runState.players | throw "missing smith"
  let some c := p.deck.find? (Sts2Model.Command.canOfferCardUpgradeWith env.upgradeSpec) | throw "no upgrade"
  let reserved ← camp.reserveChoice 0 0
  let cancel ← reserved.choose env 0 .cancelSmith
  let used ← (← cancel.reserveChoice 0 1).choose env 0 (.restSmith c.instanceId)
  let some owner := used.nav.runState.players[0]? | throw "missing smith"
  return !(start.choose env 0 .cancelSmith).isOk && cancel == reserved && !(cancel.reserveChoice 0 0).isOk &&
    used.choiceSync.getChoiceId p.playerId == 2 && !(used.choose env 0 .cancelSmith).isOk &&
    owner.deck.any (fun card => card.instanceId == c.instanceId && card.upgradeLevel == c.upgradeLevel + 1)

/-- A custom exit is neither a numbered ballot nor a generic way to leave any event. -/
private def exitEvent : Except String Bool := do
  let r ← begin 1 (.standard 10)
  let s ← r.atSeat 0
  let room := { s with phase := .room, nav.runState.currentActIndex := 1,
                       nav.runState.currentRoom := .event, nav.runState.gold := 250 }
  let shop ← r.updateSeat 0 (← room.step env (.enterEvent "FAKE_MERCHANT"))
  let closed ← shop.soloEvent env none none
  let ordinary ← r.updateSeat 0 (← room.step env (.enterEvent "BRAIN_LEECH"))
  return (← closed.atSeat 0).phase == .event (.settled "FAKE_MERCHANT") &&
    closed.eventSelection == shop.eventSelection && closed.nav.runState.gold == 250 &&
    !(shop.soloEvent env none (some [])).isOk && !(ordinary.soloEvent env none none).isOk

/-- Room restart replays the same encounter from the saved world, without
    consuming a second map vote or inheriting pre-load synchronizer IDs. -/
private def roomRestart : Except String Bool := do
  let r ← begin 2 ⟨.dread,10⟩
  let c :: _ ← r.nav.travelable env.runRelic | throw "no first room"
  let (coord,world) ← r.resolveMapVote env.runRelic [c,c]
  let s ← world.reserveChoice 1 0
  let saved := { s with nextActionId := 42, nextHookId := 17, eventSelection := s.eventSelection.nextULong.2 }
  let entered ← (← arriveParty saved coord).finish env
  let again ← (← arriveParty saved.newSession coord).finish env
  return entered.nav == again.nav && entered.rooms == again.rooms && entered.encounter == again.encounter &&
    entered.seats == again.seats && entered.nextInstanceId == again.nextInstanceId &&
    entered.mapSelection.counter == 1 && entered.choiceSync.getChoiceId 2 == 1 &&
    again.toRunSession == r.toRunSession && again.choiceSync.getChoiceId 2 == 0

/-- A missing stream must fail before accepting even a nonrandom action. -/
private def incompleteBattle : Except String Bool := do
  let b ← first 2 (.standard 10)
  let incomplete := { b with combat.nicheRng := none }
  let .error reason := incomplete.act env 1 .endTurn | throw "missing Niche accepted"
  let next ← b.act env 1 .endTurn
  return reason == "missing Niche RNG" && next.combat.nicheRng == b.combat.nicheRng &&
    Sts2Model.Combat.Driver.ready next.combat 2

def allRunDecisionTests : List (String × Bool) :=
  [ ("run_reward_full_inventory_then_retry", fullInventory)
  , ("run_reward_prohibited_potion_consumed", prohibitedPotion)
  , ("run_card_grid_skip_and_choice_ids", cardGrid)
  , ("run_live_card_grid_notified_on_pickup", relicRefresh)
  , ("run_shop_before_enter_hooks", stockBeforeHooks)
  , ("run_smith_cancel_then_upgrade", cancelSmith)
  , ("run_event_custom_exit", exitEvent)
  , ("run_session_reenter_same_world", roomRestart)
  , ("run_battle_reject_missing_stream", incompleteBattle) ]
  |>.map fun (name,result) => (name,result.toOption == some true)

end Sts2Tests.RunDecisionTests
