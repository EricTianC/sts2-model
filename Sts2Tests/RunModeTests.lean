import Sts2Tests.Fixtures.RunFixture

namespace Sts2Tests.RunModeTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content
open Sts2Tests.RunFixture (env)

private def custom (ids : List String) (profile : RunConfig := .standard 0) : Except String PartyRun := do
  let mods := ids.map fun id => ModifierSelection.mk (ModelId.mkModifier id) none
  (← prepareRunRequest (.seeded "ABC122" profile ["IRONCLAD"] (some mods))).begin

private def fresh : RunAccount :=
  { unlocks := { numberOfRuns := 0, revealedEpochs := [], seenEncounters := [] }, discoveredActs := some [] }

private def firstFight (r : PartyRun) : Except String PartyRun := do
  let c :: _ ← r.nav.travelable env.runRelic | throw "no opening room"
  travelParty r [c]

private def drops (s : Expedition) : Except String (List ExpeditionOffer × Rng) := do
  let p ← s.singlePlayer
  let streams := s.nav.rngsFor p.playerId
  let (_, _, rows, _, some rng) ← Expedition.resolveCombatRewards env s p streams.rewards {}
    | throw "missing rewards stream"
  return (← rows.mapM (·.select 0), rng)

private def cards (rows : List ExpeditionOffer) : List (String × CardRarity × Bool) := rows.flatMap fun
  | .cards cs .. => cs.map fun c => (c.modelId.entry, c.rarity, c.upgradeLevel > 0)
  | .rolledCards cs => cs.map fun c => (c.candidate.modelId.entry, c.candidate.rarity, c.upgraded)
  | _ => []

-- The intro starts on an unvisited Monster, not a synthetic Neow room.
private def tutorial : Except String Bool := do
  let seed ← prepareRunRequest (.seeded "ABC122" (.standard 0) ["IRONCLAD"]) (some fresh)
  let r ← seed.begin
  let s ← (← firstFight r).atSeat 0
  let (rows, rng) ← drops s
  let some before := (s.nav.rngsFor 1).rewards | throw "no player RNG"
  return r.nav.visited.isEmpty && s.nav.runState.totalFloors == 1 && s.nav.counts.monsters == 1 &&
    (cards rows).map Prod.fst == ["SETUP_STRIKE", "TREMBLE", "BLOOD_WALL"] &&
    rng == (before.nextInt 11).2 && !(prepareRunRequest (.seeded "A" ⟨.blitz,0⟩ ["IRONCLAD"]) fresh).isOk &&
    !(prepareRunRequest (.seeded "A" (.standard 1) ["IRONCLAD"]) fresh).isOk

private def daily : Except String Bool := do
  let lobby ← prepareRunRequest (.daily ⟨2026,1,2⟩)
  let s ← (← lobby.begin).atSeat 0
  let p ← s.singlePlayer
  let granted ← s.step env .chooseGrant
  let deck := (← granted.singlePlayer).deck
  return s.nav.runState.runSeed == xxh64String "02_01_2026_1P" && s.nav.runState.ascensionLevel == 1 &&
    p.characterId.entry == "DEFECT" && p.deck.isEmpty && !s.nav.rules.custom &&
    s.nav.rules.selections == [⟨.mkModifier "CHARACTER_CARDS", some (.mkCharacter "IRONCLAD")⟩,
      ⟨.mkModifier "INSANITY",none⟩, ⟨.mkModifier "DEADLY_EVENTS",none⟩] &&
    deck.length == 30 && (deck.map (·.instanceId)).eraseDups.length == 30 &&
    (deck.map (·.modelId.entry)) ==
      ["SHATTER", "BULK_UP", "FUSION", "DEFRAGMENT", "SCAVENGE", "GUNK_UP", "SMOKESTACK", "GO_FOR_THE_EYES",
       "METEOR_STRIKE", "FTL", "BOOST_AWAY", "METEOR_STRIKE", "MODDED", "COOLANT", "TURBO", "CONSUMING_SHADOW",
       "SUBROUTINE", "HYPERBEAM", "SWEEPING_BEAM", "BALL_LIGHTNING", "BULK_UP", "HOLOGRAM", "SYNCHRONIZE",
       "COOLHEADED", "GO_FOR_THE_EYES", "BUFFER", "COMPACT", "CHAOS", "LIGHTNING_ROD", "MULTI_CAST"] &&
    (granted.nav.rngsFor p.playerId).rewards.any (·.counter == 30) &&
    granted.phase == .ancient .settled && granted.nav.rules.removeAfterReplacement.isNone

-- Initial cards and Ascender's Bane bypass AfterCardChangedPiles. A curse and
-- each of the five independent Specialized grants do not; clones cannot recurse.
private def hoarder : Except String Bool := do
  let start ← (← custom ["SPECIALIZED", "CURSED_RUN", "HOARDER"] (.standard 10)).atSeat 0
  let before := (← start.singlePlayer).deck
  let grants ← start.step env .chooseGrant
  let after := (← grants.singlePlayer).deck
  let first :: copies := after.drop before.length | throw "missing specialized cards"
  let curse :: more := before.drop 11 | throw "missing curse"
  return before.length == 14 && before[10]?.any (·.modelId.entry == "ASCENDERS_BANE") &&
    more.all (·.modelId == curse.modelId) && after.take 14 == before &&
    copies.length == 14 && copies.all (·.modelId == first.modelId) &&
    first.modelId.entry == "DISMANTLE" && (grants.nav.rngsFor 1).rewards.any (·.counter == 1) &&
    (after.map (·.instanceId)).eraseDups.length == after.length

private def draft : Except String Bool := do
  let start ← (← custom ["DRAFT"]).atSeat 0
  let mut s ← start.step env .chooseGrant
  let mut picked := []
  for i in [:10] do
    let .ancient (.grid .draft choices 1 ..) := s.phase | throw "missing draft prompt"
    let some card := choices[i % 3]? | throw "missing draft option"
    picked := card.modelId :: picked
    s ← s.step env (.chooseRelicCards [i % 3])
  return s.phase == .ancient .settled && (← s.singlePlayer).deck.map (·.modelId) == picked.reverse &&
    !(s.step env .chooseGrant).isOk && !(custom ["SEALED_DECK", "DRAFT"]).isOk

private def blitz : Except String Bool := do
  let s ← (← custom ["SEALED_DECK"] ⟨.blitz, 5⟩).atSeat 0
  let grid ← s.step env .chooseGrant
  let .ancient (.grid .blitz options 3 ..) := grid.phase | throw "missing Blitz options"
  let second ← grid.step env (.chooseRelicCards [2,0,1])
  let sealed ← second.step env .chooseGrant
  let .ancient (.grid .sealedDeck pool 10 ..) := sealed.phase | throw "missing sealed pool"
  let settled ← sealed.step env (.chooseRelicCards (List.range 10))
  return options.length == 10 && pool.length == 30 && !(grid.step env (.chooseRelicCards [1,1,2])).isOk &&
    !(sealed.step env (.chooseRelicCards [1])).isOk && settled.phase == .ancient .settled &&
    (← settled.singlePlayer).deck.length == (← s.singlePlayer).deck.length + 13

private def rest : Except String Bool := do
  let base ← (← custom ["NIGHT_TERRORS", "MIDAS"]).atSeat 0
  let s := { base with phase := .room, nav.runState.currentRoom := .restSite, currentHp := 3 }
  let p ← s.singlePlayer
  let heal ← s.step env .restHeal
  let mimic ← s.healAtRest env p true
  let some card := p.deck.head? | throw "missing starter card"
  return mimic.currentHp == s.maxHp && mimic.maxHp == s.maxHp && heal.maxHp + 5 == s.maxHp &&
    heal.currentHp == heal.maxHp && !(s.step env (.restSmith card.instanceId)).isOk

private def battle : Except String Bool := do
  let r ← custom ["TERMINAL", "MURDEROUS"]
  let map ← r.choose env 0 .leaveRoom
  let start ← map.atSeat 0
  let run ← firstFight map
  let b ← startPartyCombat run
  let some hero := b.combat.allies.head? | throw "missing hero"
  let some enemy := b.combat.enemies.head? | throw "missing monster"
  return start.maxHp == 79 && (← run.atSeat 0).maxHp == 78 &&
    hero.getPowerAmount (.mkPower "PLATING_POWER") == 5 &&
    hero.getPowerAmount (.mkPower "STRENGTH_POWER") == 3 && enemy.getPowerAmount (.mkPower "STRENGTH_POWER") == 3

private def candy : RelicInstance :=
  let id := ModelId.mkRelic "LASTING_CANDY"
  { modelId := id, rarity := .uncommon, counter := (env.runRelic id).initialCounter }

private def rewards : Except String Bool := do
  let normal ← (← custom []).atSeat 0
  let s ← (← custom ["VINTAGE", "MIDAS", "BIG_GAME_HUNTER"]).atSeat 0
  let (orig, _) ← drops (normal.setRoom .monster)
  let (replaced, _) ← drops (s.setRoom .monster)
  let (elite, _) ← drops (s.setRoom .elite)
  let .gold value :: _ := orig | throw "normal encounter has no gold"
  let p ← s.singlePlayer
  let count (kind : RoomType) : Except String Int := do
    let (_, _, _, [item], _) ← Expedition.resolveCombatRewards env (s.setRoom kind)
      { p with relics := [candy] } (s.nav.rngsFor p.playerId).rewards {} | throw "missing Candy"
    pure item.counter
  let monster ← count .monster
  let eliteCounter ← count .elite
  return replaced.contains (.gold (2 * value)) && (cards replaced).isEmpty &&
    replaced.any (fun row => match row with | .relic _ => true | _ => false) &&
    (cards elite).map (·.2.1) == [.rare, .rare, .rare] && monster == 0 && eliteCounter == 1

/-- C0URT1178, floor 14. A hook-added card row is replaced before population;
    only the original menu affects rarity and only one further relic is drawn. -/
private def vintageWheel : Except String Bool := do
  let s := (← (← custom ["VINTAGE"]).atSeat 0).setRoom .monster
  let p ← s.singlePlayer
  let wheel : RelicInstance := { modelId := ModelId.mkRelic "PRAYER_WHEEL", rarity := .rare }
  let rng := (s.nav.rngsFor p.playerId).rewards
  let (base, bag, original, _, some after) ← Expedition.resolveCombatRewards env s
    { p with relics := [candy] } rng {} | throw "missing first replacement"
  let (id, common, personal, expected) := s.pullRewardRelic base.grabBag bag after
  let (nav, nextBag, rows, [counter, _], some actual) ← Expedition.resolveCombatRewards env s
    { p with relics := [candy, wheel] } rng {} | throw "missing wheel replacement"
  return rows == original ++ [.independent (.relic id)] && nav.grabBag == common &&
    nextBag == personal && nav.rarityOdds.currentValue == base.rarityOdds.currentValue &&
    actual == expected && counter.counter == 0 && !rows.any Expedition.isCardReward

def allRunModeTests : List (String × Bool) :=
  [("mode_first_encounter_without_neow", tutorial), ("mode_daily_date_to_deck", daily),
   ("mode_hoarder_nonrecursive_grants", hoarder), ("mode_draft_ten_choices", draft),
   ("mode_blitz_then_sealed", blitz), ("mode_midas_night_terrors_rest", rest),
   ("mode_terminal_murderous_entry", battle), ("mode_vintage_midas_hunter_rewards", rewards),
   ("mode_vintage_replaces_unpopulated_wheel", vintageWheel)]
  |>.map fun (name, test) => (name, test.toOption == some true)

end Sts2Tests.RunModeTests
