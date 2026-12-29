import Sts2Tests.Fixtures.RunFixture
import Sts2Model.Run.PartyTreasure

namespace Sts2Tests.PartySettlementTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Tests.RunFixture (env begin vote first)

-- Actual starter decks, encounters and combat actions from the seed. No state edits.
private def loss (n : Nat) (profile : RunConfig) : Except String Bool := do
  let mut b ← first n profile
  let before := b.run
  if (b.settle env).isOk then return false
  for _ in [:30] do
    if b.outcome != .ongoing then break
    for i in [:n] do
      let some p := b.combat.players[i]? | throw "missing combatant"
      if Driver.waitingFor b.combat p then b ← b.act env i .endTurn
  let r ← b.settle env
  let rs := r.nav.runState
  return b.outcome == .defeat && r.allAt (.terminal .defeat) && r.encounter.isNone &&
    r.seats.all (fun x => x.progress.currentHp == 0 && x.progress.rewards.isEmpty) &&
    rs.players.map (·.gold) == before.nav.runState.players.map (·.gold) &&
    rs.players.map (·.deck) == before.nav.runState.players.map (·.deck) &&
    rs.players.all (fun p => p.combatState.isNone && p.nonCombatGenerationRng.isNone) &&
    r.nav.playerRngs == before.nav.playerRngs && r.nav.grabBag == before.nav.grabBag &&
    r.choiceSync == b.sync && r.nextInstanceId == b.combat.nextInstanceId &&
    r.nextActionId == b.queues.nextActionId && r.nextHookId == b.queues.nextHookId &&
    some rs.rngSet.shuffle == b.combat.shuffleRng && some rs.rngSet.monsterAi == b.combat.monsterAiRng &&
    some rs.rngSet.niche == b.combat.nicheRng && rs.rngSet.combatTargets == b.combat.rng &&
    r.mapSelection.counter == 1 && !(r.choose env 0 .leaveRoom).isOk && !(advancePartyAct r).isOk

-- Breakthrough.cs:23–31: lethal unblocked self-damage skips victory cleanup.
private def blockedLoss : Except String Bool := do
  let b ← first 1 (.standard 0)
  let some hit := instantiateCard "BREAKTHROUGH" 1 1000 | throw "missing Breakthrough"
  let cs := b.combat.updateCreature 101 fun c => { c with currentHp := 1, block := 15 }
  let cs := cs.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [hit] } }
  let lost ← PartyBattle.act { b with combat := cs } env 0 (.playCard hit.instanceId)
  let r ← lost.settle env
  let s ← r.atSeat 0
  return s.phase == .terminal .defeat && s.currentHp == 0 && s.block == 15 &&
    s.rewards.isEmpty && s.battle.isNone

-- Controlled last-hit boundary. Exercise the actual win hooks and action queue,
-- independently of the strategy needed to reach lethal against a particular boss.
private def lethal (b : PartyBattle) : Except String PartyBattle := do
  let enemy :: _ := b.combat.enemies | throw "missing enemy"
  let some p := b.combat.players[0]? | throw "missing attacker"
  let some pcs := p.combatState | throw "missing combat hand"
  let some strike := pcs.piles.allCards.find? (·.modelId.entry == "STRIKE_SILENT") | throw "missing strike"
  let cs := b.combat.updatePlayer p.playerId fun x => { x with
    combatState := some { pcs with piles := { hand := [strike] }, energy := 3 } }
  let last := { enemy with currentHp := 1, block := 0, powers := [] }
  let won ← PartyBattle.act { b with combat := { cs with enemies := [last] } } env 0
    (.playCard strike.instanceId (some last.id))
  unless won.outcome == .victory do throw "lethal did not finish combat"
  return won

private def settleOffers (run : PartyRun) (slot : Nat) : Except String PartyRun := do
  let s ← run.atSeat slot
  let mut cur := run
  for (reward,i) in s.rewards.zipIdx do
    let action := match reward with
      | .independent (.gold _) _ => ExpeditionAction.claimGold i
      | .independent (.rolledCards _) _ | .independent (.cards ..) _ | .rerollable .. => .chooseCard i 0
      | .independent (.potion _) _ => .claimPotion i
      | _ => .skipReward i
    cur ← cur.choose env slot action
  cur.choose env slot .leaveRewards

private def rewardFlow (profile : RunConfig) : Except String Bool := do
  let b ← first 2 profile
  let won ← lethal b
  let r ← won.settle env
  let [p,q] := r.nav.runState.players | throw "missing recipients"
  let a ← r.atSeat 0
  let z ← r.atSeat 1
  let .independent (.gold ga) _ :: _ := a.rewards | throw "missing first gold"
  let .independent (.gold gz) _ :: _ := z.rewards | throw "missing second gold"
  let one ← settleOffers r 1
  let both ← settleOffers one 0
  let [x,y] := both.nav.runState.players | throw "missing settled players"
  let some cx := x.deck.getLast? | throw "empty deck"
  let some cy := y.deck.getLast? | throw "empty deck"
  let c :: _ ← both.nav.travelable env.runRelic | throw "missing next point"
  let bad := { won with combat.shuffleRng := none }
  return !(bad.settle env).isOk && r.allAt .rewards && !(r.choose env 0 .leaveRewards).isOk &&
    !(vote one c).isOk && (← one.atSeat 0).rewards == a.rewards && both.allAt .map &&
    ga ≥ 7 && ga ≤ 15 && gz ≥ 7 && gz ≤ 15 && x.gold == p.gold + ga && y.gold == q.gold + gz &&
    both.nav.runState.gold == x.gold && x.deck.length == p.deck.length + 1 && y.deck.length == q.deck.length + 1 &&
    cx.ownerId == x.playerId && cy.ownerId == y.playerId && cy.instanceId == won.combat.nextInstanceId &&
    cx.instanceId == cy.instanceId + 1 && both.nextInstanceId == cx.instanceId + 1 &&
    both.nav.playerRngs == r.nav.playerRngs && r.nav.playerRngs != b.run.nav.playerRngs &&
    both.seats.all (·.rarityOdds.isScarcity) && both.nav.runState.rngSet == r.nav.runState.rngSet

-- Two owners lose the same model. Only one takes it back, with its original identity and hooks.
private def swipeRewards : Except String Bool := do
  let start ← begin 2 (.standard 10)
  let c :: _ ← start.nav.travelable env.runRelic | throw "missing first room"
  let room ← vote start c
  let [p,q] := room.nav.runState.players | throw "missing party"
  let some strike := p.deck.find? (·.modelId.entry == "STRIKE_SILENT") | throw "missing Strike"
  let some base := env.cardFactory "DASH" p.playerId room.nextInstanceId | throw "missing Dash"
  let dash ← Sts2Model.Hook.DeckEnchantment.applyToDeckCard .sharp 3
    (← Sts2Model.Command.upgradeCardWith env.upgradeSpec base)
  let other := { base with ownerId := q.playerId, instanceId := room.nextInstanceId + 1 }
  let p := { p with deck := [strike,dash], relics :=
    [{ modelId := ModelId.mkRelic "LUCKY_FYSH" }, { modelId := ModelId.mkRelic "PAELS_WING" }] }
  let q := { q with deck := [other], relics := [{ modelId := ModelId.mkRelic "MOLTEN_EGG" }] }
  let opened ← startPartyCombat { room with
    actId := "HIVE", nav.runState.currentActIndex := 1, encounter := some "THIEVING_HOPPER_WEAK",
    nav.runState.players := [p,q], nextInstanceId := room.nextInstanceId + 2 }
  let stolen ← (← opened.act env 0 .endTurn).act env 1 .endTurn
  let [hopper] := stolen.combat.enemies | throw "missing Hopper"
  let some hand := (stolen.combat.findPlayer p.playerId).bind (·.combatState) | throw "missing hand"
  let some hit := hand.piles.hand.find? (·.deckVersionId == some strike.instanceId) | throw "missing lethal"
  let cs := stolen.combat.updateCreature hopper.id fun e => { e with currentHp := 1 }
  let won ← PartyBattle.act { stolen with combat := cs } env 0 (.playCard hit.instanceId (some hopper.id))
  let pending ← won.settle env
  let [a,b] := pending.nav.runState.players | throw "missing recipients"
  unless a.deck == [strike] && b.deck.isEmpty && a.gold == p.gold do return false
  let specialIndex (s : Expedition) (card : CardInstance) : Except String Nat := do
    let some i := s.rewards.findIdx? (· == .independent (.cards [card] true true))
      | throw "missing owner's special reward"
    match s.rewards[i+1]? with
    | some (.independent (.rolledCards _) _) | some (.independent (.cards _ false false) _) => return i
    | _ => throw "expected special reward immediately before the ordinary card reward"
  let i ← specialIndex (← pending.atSeat 0) dash
  let j ← specialIndex (← pending.atSeat 1) other
  let skipped ← pending.choose env 1 (.skipReward j)
  let taken ← skipped.choose env 0 (.chooseCard i 0)
  let [x,y] := taken.nav.runState.players | throw "missing settled party"
  -- The other player's Egg applies on insertion, never while displaying the stolen card.
  let alternate ← pending.choose env 1 (.chooseCard j 0)
  let upgraded ← Sts2Model.Command.upgradeCardWith env.upgradeSpec other
  return x.deck == [strike,dash] && x.gold == a.gold + 15 && y == b && taken.nextInstanceId == pending.nextInstanceId &&
    alternate.nav.runState.players[1]?.any (·.deck == [upgraded]) &&
    !(pending.choose env 0 (.sacrificeCardReward i)).isOk && !(pending.choose env 0 (.chooseCard i 1)).isOk &&
    !(taken.choose env 0 (.chooseCard i 0)).isOk && !(taken.choose env 1 (.chooseCard j 0)).isOk

private def shopRest : Except String Bool := do
  let start ← begin 2 ⟨.dread,10⟩
  let r ← vote { start with nav.actMap := linearActMap [.shop,.restSite] } ⟨3,1⟩
  let a ← r.atSeat 0
  let b ← r.atSeat 1
  let some stock := a.merchantStock.bind (·.native) | throw "missing shop"
  let some (quote,i) := stock.cards.zipIdx.findSome? fun (x,i) => x.bind fun q =>
    if q.onSale then some (q,i) else none | throw "missing sale"
  let paid ← r.choose env 0 (.buyMerchantCard i)
  let firstLeft ← paid.choose env 0 .leaveRoom
  let left ← firstLeft.choose env 1 .leaveRoom
  let camp ← vote left ⟨3,2⟩
  let mend ← camp.mend env 1 0
  let some p := mend.nav.runState.players[0]? | throw "missing recipient"
  let some card := p.deck.find? (Sts2Model.Command.canOfferCardUpgradeWith env.upgradeSpec) | throw "nothing to smith"
  let smith ← mend.choose env 0 (.restSmith card.instanceId)
  let [x,y] := smith.seats | throw "missing team"
  return a.merchantStock != b.merchantStock && (← paid.atSeat 1).merchantStock == b.merchantStock &&
    (← paid.atSeat 0).nav.runState.gold + quote.price == a.nav.runState.gold &&
    !(paid.choose env 0 (.buyMerchantCard i)).isOk && !(vote firstLeft ⟨3,2⟩).isOk &&
    r.nav.playerRngs.all (fun (_,streams) => streams.shops.any (·.counter == 42)) &&
    !(camp.mend env 0 0).isOk && !(mend.choose env 1 .restHeal).isOk &&
    x.progress.currentHp == x.progress.maxHp && y.progress.currentHp == b.currentHp &&
    smith.choiceSync.getChoiceId 2 == 1 && smith.nav.runState.players.any (fun owner =>
      owner.deck.any fun c => c.instanceId == card.instanceId && c.upgradeLevel == card.upgradeLevel + 1)

private def chest (n : Nat) : Except String Bool := do
  let start ← begin n (.standard 10)
  let r ← vote { start with nav.actMap := linearActMap [.treasure] } ⟨3,1⟩
  let opened ← r.openTreasure env
  let done ← opened.resolveTreasure env (List.replicate n (none,none))
  let expected := if n == 1 then 1 else n + 1
  return !(r.choose env 0 .leaveRoom).isOk && !(opened.choose env 0 .leaveRoom).isOk &&
    !(opened.openTreasure env).isOk && !(opened.resolveTreasure env []).isOk &&
    r.treasureRelics.length == n && r.nav.grabBag.totalCount + n == start.nav.grabBag.totalCount &&
    r.nav.runState.rngSet.treasureRoomRelics.counter == n && opened.treasureRelics == r.treasureRelics &&
    opened.nav.grabBag == r.nav.grabBag && opened.nav.runState.rngSet.treasureRoomRelics == r.nav.runState.rngSet.treasureRoomRelics &&
    done.treasureRelics.isEmpty && done.nav.runState.rngSet.treasureRoomRelics.counter == expected &&
    (done.nav.runState.players.zip r.nav.runState.players).all (fun (p,q) =>
      p.gold ≥ q.gold + 31 && p.gold ≤ q.gold + 39 && p.relics == q.relics) &&
    (done.choose env 0 .leaveRoom).isOk && !(done.openTreasure env).isOk

private def contest : Except String Bool := do
  let start ← begin 2 ⟨.dread,10⟩
  let r ← vote { start with nav.actMap := linearActMap [.treasure] } ⟨3,1⟩
  let opened ← r.openTreasure env
  let done ← opened.resolveTreasure env [(some 0,none),(some 0,none)]
  let winners := done.nav.runState.players.flatMap fun p => p.relics.map (·.modelId)
  return done.nav.runState.rngSet.treasureRoomRelics.counter ≥ 5 &&
    opened.treasureRelics.all (fun id => winners.count id == 1) &&
    !(opened.resolveTreasure env [(some 2,none),(none,none)]).isOk && done.treasureRelics.isEmpty

private def bosses (n : Nat) (profile : RunConfig) : Except String Bool := do
  let mut r ← begin n profile
  for k in [:3] do
    let map := r.nav.actMap
    let some prev := map.points.find? (·.children.contains map.bossPoint) | throw "missing boss approach"
    let room ← vote { r with nav.currentCoord := prev.coord, nav.visited := [prev.coord] } map.bossPoint
    let win ← lethal (← startPartyCombat room)
    let rewards ← win.settle env
    if k < 2 then
      unless rewards.seats.all (fun x => x.progress.rewards.contains (.independent (.gold 75))) do return false
    else if rewards.nav.playerRngs != room.nav.playerRngs || !rewards.seats.all (·.progress.rewards.isEmpty) then return false
    r := rewards
    for i in [:n] do r ← settleOffers r i
    if k < 2 then
      if !r.allAt .nextAct || (enterArchitect r).isOk then return false
      r ← advancePartyAct r
      let ancient ← vote r r.nav.actMap.startPoint
      -- Resume the controlled boss approach after the native ancient entry heal.
      r := { ancient with seats := ancient.seats.map fun seat => { seat with progress.phase := .map } }
    else
      let some second := map.secondBossPoint | throw "missing second boss"
      if !r.allAt .map || (enterArchitect r).isOk then return false
      let endRoom ← vote r second
      if endRoom.encounter != r.rooms.secondBoss || endRoom.encounter == room.encounter then return false
      r ← (← lethal (← startPartyCombat endRoom)).settle env
      if r.nav.playerRngs != endRoom.nav.playerRngs then return false
      for i in [:n] do r ← r.choose env i .leaveRewards
  let (began, architect) ← enterArchitect r
  let win ← architect.confirmVictory env
  let rng := r.nav.runState.rngSet
  return r.allAt .nextAct && r.rooms.bossEncountersVisited == 2 && architect.allAt .finalEvent &&
    began.rooms == r.rooms && began.nav.runState.rngSet == rng && architect.rooms == r.rooms.markVisited .event &&
    architect.nav.runState.rngSet == win.nav.runState.rngSet && win.allAt (.terminal .victory) && win.rooms == architect.rooms &&
    win.nav.runState.rngSet == { rng with niche := rng.niche.nextULong.2 } &&
    win.nav.runState.players.all (fun p => p.deck.countP (·.modelId.entry == "ASCENDERS_BANE") ==
      (if profile.mode == .dread then 3 else 1)) && !(win.confirmVictory env).isOk

private def economy : Except String Bool := do
  let r ← begin 2 (.standard 10)
  let some spec := (← r.atSeat 0).nativeCharacterPools | throw "missing pools"
  let some row := spec.sharedRelics.find? (·.lateBanned) | throw "missing late ban"
  let id := ModelId.mkRelic row.id
  let bag : RelicGrabBag := { common := [id], fallback := [id] }
  let solo := { spec with multiplayer := false }
  return rollsCombatRewardUpgrade 1 .common (Float32.ofBits 0x3E000003) true &&
    !rollsCombatRewardUpgrade 1 .common (Float32.ofBits 0x3E000004) true &&
    spec.pruneRelicBag 37 bag == bag && (spec.pruneRelicBag 38 bag).totalCount == 0 &&
    solo.pruneRelicBag 40 bag == bag && (solo.pruneRelicBag 41 bag).totalCount == 0

def allPartySettlementTests : List (String × Bool) :=
  let modes := [("standard",RunConfig.standard 10),("dread",⟨.dread,10⟩)]
  let losses := modes.flatMap fun (name,mode) => [1,2,3,4].map fun n =>
    (s!"settlement_{name}_{n}_defeat", loss n mode)
  let wins := modes.flatMap fun (name,mode) => [1,2].map fun n =>
    (s!"settlement_{name}_{n}_double_boss", bosses n mode)
  (losses ++ wins ++ [("settlement_defeat_retains_block",blockedLoss),
    ("settlement_personal_rewards",rewardFlow (.standard 10)),
    ("settlement_swipe_owner_claim_and_skip",swipeRewards),
    ("settlement_dread_rewards",rewardFlow ⟨.dread,10⟩),("settlement_shop_and_mend",shopRest),
    ("settlement_chest_skip",do return (← chest 1) && (← chest 3)),
    ("settlement_contested_chest",contest),("settlement_scarcity_cutoffs",economy)])
    |>.map fun (name,result) => (name,result.toOption == some true)

end Sts2Tests.PartySettlementTests
