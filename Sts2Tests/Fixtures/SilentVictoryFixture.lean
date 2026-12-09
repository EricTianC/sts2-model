import Sts2Tests.SilentHarness

namespace Sts2Tests.Fixtures.SilentVictoryFixture

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Sim Sts2Model.Multiplayer
open Sts2Tests.SilentHarness (ActPlan reset step makeCard)

private def env := vanillaEffectEnv
private def send (s : Expedition) (a : ExpeditionAction) := s.step env a
private def room (s : Expedition) (row : Nat) (r : RoomType) := send s (.enterPoint ⟨3, row⟩ r)
private def player (s : Expedition) : Except String Player :=
  s.nav.runState.players.head?.elim (.error "missing run player") .ok
private def mapFor (types : List MapPointType) : ActMap :=
  { startPoint := ⟨3, 0⟩, bossPoint := ⟨3, types.length + 1⟩, mapLength := types.length + 1
    points := ((MapPointType.ancient :: types) ++ [MapPointType.boss]).zipIdx |>.map fun (kind, i) =>
      ⟨⟨3, i⟩, kind, if i ≤ types.length then [⟨3, i + 1⟩] else []⟩ }

def makeRewardCard (entry : String) : Except String CardInstance := do
  if let .ok c := makeCard entry then return c
  let some m := Sts2Model.Catalog.allCards.find? (·.id == entry) | throw s!"missing {entry} metadata"
  let c : CardInstance :=
    { instanceId := 0, ownerId := 1, modelId := ModelId.mkCard entry
    , energyCost := CardEnergyCost.mkCanonical m.baseCost m.costsX
    , baseStarCost := -1, cardType := m.cardType, rarity := m.rarity, targetType := m.targetType
    , keywords := m.keywords, tags := m.tags }
  unless (env.cardEffect c).isSome do throw s!"missing {entry} effect"
  return c

-- Resolved loot, not a reward generator. Bosses offer three distinct rare cards.
private def loot (entries : List String) (gold : Nat) (potion : String) :
    Except String (List ExpeditionReward) := do
  return [.independent (.gold gold), .independent (.potion (ModelId.mkPotion potion)),
    .independent (.cards (← entries.mapM makeRewardCard))]

private def takeLoot (s : Expedition) : Except String Expedition := do
  let claimed ← send (← send (← send s (.claimGold 0)) (.claimPotion 1)) (.chooseCard 2 0)
  send claimed .leaveRewards

private def buy (s : Expedition) (row : Nat) (offers : List (String × Nat)) : Except String Expedition := do
  let shop ← room s row .shop
  let stock ← offers.mapM fun (key, price) => do return (⟨← makeRewardCard key, price⟩ : MerchantCardOffer)
  let mut bought ← send shop (.stockMerchant stock)
  for i in [:stock.length] do
    bought ← send bought (.buyMerchantCard i)
  let before ← player s
  let after ← player bought
  unless after.deck.take before.deck.length == before.deck &&
      after.deck.length == before.deck.length + offers.length &&
      bought.nav.runState.gold + (offers.map (·.2)).foldl (· + ·) 0 == s.nav.runState.gold do
    throw "merchant changed an existing card or charged the wrong amount"
  send bought .leaveRoom

private inductive Input where
  | play (card : CardInstanceId)
  | hit (card : CardInstanceId)
  | potion (slot : Nat)
  | discard (card : CardInstanceId)

private def applyInput (s : Expedition) (x : Input) : Except String Expedition := do
  match x with
  | .play c => send s (.combatInput (.playCard c))
  | .hit c => send s (.combatInput (.playCard c (some 2)))
  | .potion i => send s (.combatInput (.usePotion i (some 2)))
  | .discard c =>
      let some choice := s.pendingCard | throw "recorded discard without a pending choice"
      send s (.combatInput (.answerCardChoice 1 choice.choiceId (.cards [c])))

-- Each row is one player turn, identified by its actual combat instance IDs, not by deck slots.
private def fuzzy : List (List Input) := [
  [.play 1011, .discard 1005, .hit 1003, .hit 1002],
  [.hit 1010, .hit 1000, .hit 1004],
  [.hit 1010, .play 1005, .play 1006, .hit 1003],
  [.play 1011, .discard 1008, .play 1009, .hit 1001],
  [.hit 1000, .hit 1002, .hit 1001]]

private def nibbit : List (List Input) := [
  [.hit 1029, .play 1033, .play 1024],
  [.hit 1034, .hit 1031, .play 1030, .discard 1020],
  [.play 1032, .hit 1021, .hit 1020]]

private def beetle : List (List Input) := [
  [.hit 1049, .play 1052, .hit 1054, .hit 1051],
  [.play 1055, .play 1053]]

private def vantom : List (List Input) := [
  [.potion 0, .potion 1, .potion 2, .hit 1073, .play 1076, .hit 1075, .hit 1078],
  [.play 1081, .hit 1080],
  [.play 1070, .play 1072, .play 1079],
  [.hit 1073, .play 1077, .hit 1067]]

private def tunneler : List (List Input) := [
  [.play 1107, .play 1104, .discard 1098],
  [.play 1113, .hit 1103, .play 1106, .hit 1108, .hit 1110, .hit 1094],
  [.play 1109, .hit 1112, .hit 1105]]

private def insatiable : List (List Input) := [
  [.potion 0, .play 1134, .play 1137, .hit 1144],
  [.hit 1138, .hit 1136, .play 1126],
  [.play 1141, .hit 1131, .play 1130, .play 1143, .hit 1140, .hit 1123],
  [.hit 1133, .hit 1125]]

private def aeonglass : List (List Input) := [
  [.potion 1, .play 1178, .play 1171, .play 1179, .hit 1181],
  [.potion 0, .play 1165, .play 1180, .play 1174],
  [.play 1183, .hit 1177, .hit 1175],
  [.play 1182, .hit 1168, .play 1163, .play 1164],
  [.play 1169, .discard 1162, .play 1165, .hit 1177],
  [.hit 1184, .hit 1181, .hit 1175]]

private def fight (arrived opened : Expedition) (rounds : List (List Input)) (hp : Nat) :
    Except String Expedition := do
  let label := opened.encounter.elim "unknown encounter" (·.entry)
  let some cs := opened.combat | throw s!"{label}: combat missing"
  let before ← player arrived
  let some p := cs.findPlayer 1 | throw s!"{label}: missing live player"
  let some pcs := p.combatState | throw s!"{label}: missing live deck"
  let rs := arrived.nav.runState.rngSet
  let cards := pcs.piles.allCards
  let linked := cards.filterMap (·.deckVersionId)
  unless linked.mergeSort == (before.deck.map (·.instanceId)).mergeSort &&
      cards.all (fun c => c.instanceId ≥ arrived.nextInstanceId) && p.potions == before.potions &&
      (cs.findCreature 1).any (·.currentHp == arrived.currentHp) &&
      cs.shuffleRng == some rs.shuffle.nextULong.2 && cs.rng == rs.combatTargets &&
      cs.monsterAiRng == some rs.monsterAi && opened.nav.runState.rngSet.niche == rs.niche.nextULong.2 do
    throw s!"{label}: opening changed persistent health, inventory, deck links or RNG"
  let mut run := opened
  for (actions, i) in rounds.zipIdx do
    let contextualize := fun e : String => s!"{label} turn {i + 1}: {e}"
    let played ← (actions.foldlM applyInput run).mapError contextualize
    run ← if played.phase == .combat then
      (send played (.combatInput .endTurn)).mapError contextualize
    else pure played
  let after ← player run
  let streams := run.nav.runState.rngSet
  unless run.phase == .rewards && run.currentHp == hp && run.combat.isNone && run.pendingCard.isNone &&
      after.deck == before.deck && after.combatState.isNone && run.nextInstanceId ≥ cs.nextInstanceId &&
      streams.niche == opened.nav.runState.rngSet.niche && streams.monsterAi == rs.monsterAi &&
      streams.shuffle.counter > rs.shuffle.counter do
    throw s!"{label}: combat did not settle at {hp} HP with its original deck and streams"
  return run

private def nextAct (s : Expedition) (map : ActMap) : Except String Expedition := do
  let next ← send s (.enterNextAct map)
  unless next.nav.runState.currentActIndex == s.nav.runState.currentActIndex + 1 &&
      next.nav.runState.rngSet == s.nav.runState.rngSet && next.nav.playerRngs == s.nav.playerRngs &&
      next.nav.runState.gold == s.nav.runState.gold && next.currentHp == s.currentHp &&
      next.nextInstanceId == s.nextInstanceId && (← player next) == (← player s) do
    throw "changing acts rewrote carried state"
  return next

private def relics := List.map ModelId.mkRelic
private def baseOffers := ["DEADLY_POISON", "DAGGER_SPRAY", "BACKFLIP"]
private def bossOffers (pick : String) := [pick, "CORROSIVE_WAVE", "ENVENOM"]

/-- Fixed resolved rooms and inputs. No deck, health or RNG is injected after the native Silent reset. -/
def replay : Except String String := do
  let first := mapFor [.monster, .shop, .monster, .monster, .restSite, .shop]
  let second := mapFor [.monster, .shop]
  let third := mapFor [.shop]
  let start : ActPlan :=
    { map := first, rooms := [(⟨3, 0⟩, .neow ["GOLDEN_PEARL", "FISHING_ROD", "HEFTY_TABLET"])] }
  let initial ← reset [start, { map := second, rooms := [] }, { map := third, rooms := [] }] 43
  let started ← step (← step initial (.takeNeow 0)) .proceed
  let arrived ← room started.run 1 .monster
  let won1 ← fight arrived (← arrived.startFuzzyWurmCrawlerWeak env (← loot baseOffers 14 "FIRE_POTION")) fuzzy 70
  let skipped ← send won1 (.skipReward 1)
  unless !(send won1 .leaveRewards).isOk && !(send skipped (.claimPotion 1)).isOk &&
      (← player skipped).potions == [none, none, none] do throw "skipping an offer did not settle only that offer"
  let bought ← buy (← takeLoot won1) 2 [("ACCELERANT", 75), ("BOUNCING_FLASK", 37), ("DEADLY_POISON", 50)]
  let arrived ← room bought 3 .monster
  let won2 ← fight arrived (← arrived.startNibbits env .weak
    (← loot ["ACCELERANT", "DEADLY_POISON", "BACKFLIP"] 13 "POISON_POTION")) nibbit 66
  let arrived ← room (← takeLoot won2) 4 .monster
  let won3 ← fight arrived (← arrived.startShrinkerBeetleWeak env (← loot baseOffers 12 "BEETLE_JUICE")) beetle 66
  let camp ← room (← takeLoot won3) 5 .restSite
  let deck := (← player camp).deck
  let some accelerant := deck.find? (·.modelId.entry == "ACCELERANT") | throw "missing bought Accelerant"
  let rested ← send camp .restHeal
  let smithed ← send camp (.restSmith accelerant.instanceId)
  unless rested.currentHp == 70 && rested.usedRestSite && (← player rested).deck == deck &&
      !(send rested (.restSmith accelerant.instanceId)).isOk &&
      (← player smithed).deck.map (·.instanceId) == deck.map (·.instanceId) && smithed.currentHp == camp.currentHp &&
      (← player smithed).deck.any (fun c => c.instanceId == accelerant.instanceId && c.upgradeLevel == 1) do
    throw "rest and smith did not produce their distinct legal outcomes"
  let stocked ← buy (← send smithed .leaveRoom) 6 [("BOUNCING_FLASK", 37), ("BUBBLE_BUBBLE", 75)]
  let arrived ← room stocked 7 .boss
  let firstBoss ← fight arrived (← arrived.startVantomBoss env
    (← loot (bossOffers "ADRENALINE") 100 "POISON_POTION")) vantom 47
  unless (← player firstBoss).potions == [none, none, none] do throw "Vantom did not consume the three carried potions"
  let act2 ← nextAct (← takeLoot firstBoss) second
  let pael ← send act2 (.enterPael (relics ["PAELS_FLESH", "PAELS_CLAW", "PAELS_BLOOD"]))
  let arrived ← room (← send (← send pael (.chooseAncientRelic 2)) .leaveRoom) 1 .monster
  let won4 ← fight arrived (← arrived.startTunnelerWeak env
    (← loot ["BOUNCING_FLASK", "DEADLY_POISON", "BACKFLIP"] 14 "BEETLE_JUICE")) tunneler 65
  let stocked ← buy (← takeLoot won4) 2 [("ACCELERANT", 37), ("BUBBLE_BUBBLE", 75)]
  let arrived ← room stocked 3 .boss
  let secondBoss ← fight arrived (← arrived.startInsatiableBoss env
    (← loot (bossOffers "AFTERIMAGE") 100 "POISON_POTION")) insatiable 38
  let act3 ← nextAct (← takeLoot secondBoss) third
  let nonupeipe ← send act3 (.enterNonupeipe (relics ["DIAMOND_DIADEM", "BLESSED_ANTLER", "GLITTER"]))
  let stocked ← buy (← send (← send nonupeipe (.chooseAncientRelic 0)) .leaveRoom)
    1 [("ACCELERANT", 75), ("BUBBLE_BUBBLE", 37)]
  let arrived ← room stocked 2 .boss
  let juice : PotionInstance := ⟨ModelId.mkPotion "BEETLE_JUICE"⟩
  let poison : PotionInstance := ⟨ModelId.mkPotion "POISON_POTION"⟩
  unless (← player arrived).potions == [some poison, some juice, none] do
    throw "Tunneler's Beetle Juice did not survive the second boss and act change"
  let thirdBoss ← fight arrived (← arrived.startAeonglassBoss env) aeonglass 16
  unless thirdBoss.rewards.isEmpty && !(send thirdBoss .confirmVictory).isOk do
    throw "final rewards invented loot or skipped The Architect"
  let architect ← send (← send thirdBoss .leaveRewards) .enterFinalEvent
  let won ← send architect .confirmVictory
  let finalPlayer ← player won
  let streams := won.nav.runState.rngSet
  unless won.phase == .terminal .victory && won.currentHp == thirdBoss.currentHp && won.nav.runState.gold == 4 &&
      won.nav.runState.rngSet == thirdBoss.nav.runState.rngSet && finalPlayer.deck == (← player thirdBoss).deck &&
      finalPlayer.deck.length == 27 && finalPlayer.deck.take 12 == (← player initial.run).deck &&
      finalPlayer.relics.map (·.modelId) == relics ["RING_OF_THE_SNAKE", "GOLDEN_PEARL", "PAELS_BLOOD", "DIAMOND_DIADEM"] &&
      finalPlayer.potions == [none, none, none] && !(send won .confirmVictory).isOk do
    throw "The Architect did not preserve the won run"
  return s!"Silent A0 seed=43: Fuzzy Wurm → Nibbit → Shrinker Beetle → Vantom → Tunneler → The Insatiable → Aeonglass → The Architect\nvictory hp={won.currentHp} gold={won.nav.runState.gold} permanentCards={finalPlayer.deck.length} niche={streams.niche.counter} shuffle={streams.shuffle.counter} combatTargets={streams.combatTargets.counter}"

end Sts2Tests.Fixtures.SilentVictoryFixture
