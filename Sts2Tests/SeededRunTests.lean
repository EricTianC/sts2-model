import Sts2Model

namespace Sts2Tests.SeededRunTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Replay

-- Native full_recorder.v1, FOOL A0. Compare generated data, not the later visit counters.
private def sampleSeed := "05MF1ERX5VEU"
private def recorded := prepareSeededRun sampleSeed (.standard 0) ["FOOL"]

private def digest (ids : List String) := ids.foldl fnv1aString fnvOffsetBasis

private def roomDigest (a : SeededAct) :=
  (a.id, a.rooms.ancient, a.rooms.boss, digest a.rooms.normalEncounters,
   digest a.rooms.eliteEncounters, digest a.rooms.events)

private def recordedRooms : Except String Bool := do
  let r ← recorded
  return [r.first, r.second, r.third].map roomDigest ==
    [("OVERGROWTH", some "NEOW", some "VANTOM_BOSS", 119189963019736456, 8679499470445356243, 18304159116955503405),
     ("HIVE", some "PAEL", some "KAISER_CRAB_BOSS", 11211593657228811130, 1483432140724033342, 4447362527243921072),
     ("GLORY", some "VAKUU", some "QUEEN_BOSS", 10874692565187975872, 17037177284712521607, 64075065934301880)]

private def bagDigest (b : RelicGrabBag) :=
  digest ((b.common ++ b.uncommon ++ b.rare ++ b.shop ++ b.event ++ b.ancient).map (·.entry))

private def recordedBags : Except String Bool := do
  let r ← recorded
  let [seat] := r.party | return false
  return bagDigest r.sharedBag == 12094231766871870095 && bagDigest seat.personalBag == 9440918754739787921

private def recordedStreams : Except String Bool := do
  let r ← recorded
  let initial := RunRngSet.fromNativeSeed 16609357154948683727
  let upfront : Rng := ⟨115, 18400131349330588309, 12192751158284898022, 10506238537935429960, 16098724826518544483⟩
  return r.rngSet == { initial with upfront }

private def normalization : Except String Bool := do
  let r ← prepareSeededRun "  oi\t" (.standard 0) ["silent"]
  let canonical ← prepareSeededRun "01" (.standard 0) ["SILENT"]
  return r == canonical && r.rngSet.seed == 7985175132151673077 &&
    r.first.rooms.normalEncounters.take 3 == ["NIBBITS_WEAK", "SLIMES_WEAK", "SHRINKER_BEETLE_WEAK"]

private def alternate : Except String Bool := do
  let r ← prepareSeededRun "test" (.standard 0) ["DEFECT"]
  return r.first.id == "UNDERDOCKS" && r.first.rooms.ancient == some "NEOW" &&
    r.first.rooms.normalEncounters.take 3 == ["SLUDGE_SPINNER_WEAK", "TOADPOLES_WEAK", "SEAPUNK_WEAK"]

private def split : Bool :=
  -- 10 UpFront draws for the two bags. A shared ancient may also go unused.
  [("01", ["DARV"], []), ("0", [], ["DARV"]), ("TEST", [], [])].all fun (seed, hive, glory) =>
    let rng := (RunRngSet.fromNativeSeed (xxh64String seed)).upfront
    let start := (List.range 10).foldl (fun r _ => r.nextULong.2) rng
    let (a, b, out) := allocateSharedAncients ["DARV"] start
    a == hive && b == glory && out.counter == 13

private def starters : Except String Bool := do
  let r ← recorded
  let cases : List (String × Nat × String × String) :=
    [("IRONCLAD", 80, "BASH", "BURNING_BLOOD"), ("SILENT", 70, "SURVIVOR", "RING_OF_THE_SNAKE"),
     ("DEFECT", 75, "DUALCAST", "CRACKED_CORE"), ("REGENT", 75, "VENERATE", "DIVINE_RIGHT"),
     ("NECROBINDER", 66, "UNLEASH", "BOUND_PHYLACTERY"), ("FOOL", 77, "FOOLISH_SHOT", "SONG_BOW")]
  cases.allM fun (hero, hp, last, starter) => do
    let s ← prepareSeededRun r.stringSeed (.standard 0) [hero]
    let [seat] := s.party | return false
    let [refSeat] := r.party | return false
    let exp ← s.toExpedition {}
    let p := seat.player
    return seat.startingHp == hp && p.gold == 99 && p.characterId.entry == hero &&
      p.deck.getLast?.any (·.modelId.entry == last) && s.nextInstanceId == (if hero == "SILENT" then 13 else 11) &&
      p.relics.map (·.modelId.entry) == [starter] && exp.nativeCharacterPools.any (·.characterId == p.characterId) &&
      s.sharedBag == r.sharedBag && (seat.personalBag == refSeat.personalBag) == (hero == "FOOL") &&
      s.first == r.first && s.second == r.second && s.third == r.third && s.rngSet == r.rngSet

private def neow : Except String Bool := do
  let r ← recorded
  let [seat] := r.party | return false
  let s ← r.toExpedition { points := [⟨⟨3,0⟩, .ancient, [⟨3,1⟩]⟩, ⟨⟨3,1⟩, .monster, []⟩] }
  let v ← s.enterNativeAncient r.first.rooms
  let .ancient (.choosing "NEOW" offers _ _) := v.phase | return false
  let some rewards := (v.nav.rngsFor seat.player.playerId).rewards | return false
  return offers.map (·.entry) == ["LAVA_ROCK", "PHIAL_HOLSTER", "NEOWS_BONES"] && v.currentHp == 77 &&
    v.nav.runState.rngSet == r.rngSet && rewards.counter == 0 && rewards.state.s0 == 13294626903010998300

private def progress (epochs seen : List String) (runs : Nat) : RunAccount :=
  { unlocks := { revealedEpochs := epochs, seenEncounters := seen, numberOfRuns := runs } }

-- Partial progression: no alternate act, one boss already seen, independent
-- shared / class gates. The same unlocks must survive the transition to Neow.
private def recordedProgress : Except String Bool := do
  let epochs := ["NEOW_EPOCH", "IRONCLAD2_EPOCH", "IRONCLAD3_EPOCH", "POTION1_EPOCH", "EVENT3_EPOCH"]
  let r ← prepareRunRequest (.seeded "TEST" (.standard 0) ["IRONCLAD"])
    (progress epochs ["VANTOM_BOSS"] 1)
  let [seat] := r.party | return false
  let s ← (← r.begin).atSeat 0
  let .ancient (.choosing "NEOW" _ _ _) := s.phase | return false
  let some pools := s.standardRewardPools | return false
  let cards := pools.cards.map (·.modelId.entry)
  let potions := pools.potions.map (·.modelId.entry)
  return r.first.id == "OVERGROWTH" && r.first.rooms.boss == some "CEREMONIAL_BEAST_BOSS" &&
    r.second.rooms.events.contains "COLORFUL_PHILOSOPHERS" && !r.third.rooms.events.contains "REFLECTIONS" &&
    !r.sharedBag.rare.contains (ModelId.mkRelic "ICE_CREAM") &&
    seat.personalBag.common.contains (ModelId.mkRelic "RED_SKULL") &&
    !seat.personalBag.rare.contains (ModelId.mkRelic "DEMON_TONGUE") &&
    seat.player.playerId == 1 && seat.player.creatureId == 0 && !allCharacterPoolsUnlocked seat.player &&
    cards.contains "MOLTEN_FIST" && !cards.contains "BLOOD_WALL" &&
    potions.contains "BEETLE_JUICE" && !potions.contains "BLOOD_POTION" &&
    !(prepareRunRequest (.seeded "TEST" (.standard 0) ["SILENT"]) (progress epochs [] 1)).isOk &&
    !(prepareRunRequest (.seeded "TEST" (.standard 0) ["IRONCLAD"])
      (progress ("UNDERDOCKS_EPOCH" :: epochs) [] 1)).isOk

private def lateEpochs :=
  ["UNDERDOCKS_EPOCH", "NEOW_EPOCH", "OROBAS_EPOCH", "DARV_EPOCH",
    "EVENT1_EPOCH", "EVENT2_EPOCH", "EVENT3_EPOCH", "DEFECT1_EPOCH", "FOOL1_EPOCH",
    "NECROBINDER1_EPOCH", "REGENT1_EPOCH", "POTION1_EPOCH", "POTION2_EPOCH"] ++
    [("SILENT", 7), ("COLORLESS", 5), ("RELIC", 5)].flatMap fun (group, n) =>
      (List.range n).map fun i => s!"{group}{i + 1}_EPOCH"

private def seenBosses :=
  [overgrowthActSpec, underdocksActSpec, hiveActSpec, gloryActSpec].flatMap (·.bossDiscoveryOrder)

-- Standard A10 Silent, run_20261229_031017. Only the relevant account gates
-- and discovery history are inputs; the choices remove deck indices 4 and 9.
private def recordedA10 : Except String Bool := do
  let r ← prepareRunRequest (.seeded "QJU5D2Y0S3ZD" (.standard 10) ["SILENT"])
    (progress lateEpochs seenBosses 91)
  let party ← r.begin
  let before ← party.atSeat 0
  let .ancient (.choosing "NEOW" offers _ _) := before.phase | return false
  let chosen ← party.choose vanillaEffectEnv 0 (.chooseAncientRelic 2 (some [5, 10]))
  let after ← (← chosen.choose vanillaEffectEnv 0 .leaveRoom).atSeat 0
  let rs := after.nav.runState
  let [p] := rs.players | return false
  return r.first.id == "UNDERDOCKS" && r.third.rooms.secondBoss.isSome && rs.rngSet.upfront.counter == 112 &&
    rs.ascensionLevel == 10 && !rs.isDread && after.nav.rarityOdds.isScarcity &&
    offers.map (·.entry) == ["WINGED_BOOTS", "LAVA_ROCK", "PRECARIOUS_SHEARS"] &&
    before.currentHp == 56 && after.currentHp == 40 && after.maxHp == 70 && after.phase == .map &&
    p.potions == [none, none] && p.relics.map (·.modelId.entry) == ["RING_OF_THE_SNAKE", "PRECARIOUS_SHEARS"] &&
    p.deck.map (·.instanceId) == [1, 2, 3, 4, 6, 7, 8, 9, 11, 12, 13] &&
    p.deck.getLast?.any (fun c => c.modelId.entry == "ASCENDERS_BANE" && c.currentStarCost == -1)

private def a5Epochs := lateEpochs ++ (List.range 6).map fun i => s!"DEFECT{i + 2}_EPOCH"

-- run_20261229_044223 and run_20261229_051004, run_started and event_began.
private def recordedA5 : Except String Bool := do
  let cases : List (String × String × Nat × Nat × Nat × List String × List String) :=
    [("MJHXZR7MVPYZ", "DEFECT", 92, 117, 60, ["SOUL_FYSH_BOSS", "THE_INSATIABLE_BOSS", "QUEEN_BOSS"],
        ["LAVA_ROCK", "LOST_COFFER", "SILKEN_TRESS"]),
     ("UDAY7FP3EKAR", "SILENT", 93, 114, 56, ["THE_KIN_BOSS", "KAISER_CRAB_BOSS", "AEONGLASS_BOSS"],
        ["FISHING_ROD", "STONE_HUMIDIFIER", "NEOWS_BONES"])]
  cases.allM fun (seed, hero, runs, draws, hp, bosses, relics) => do
    let r ← prepareRunRequest (.seeded seed (.standard 5) [hero]) (progress a5Epochs seenBosses runs)
    let s ← (← r.begin).atSeat 0
    let .ancient (.choosing "NEOW" offers _ _) := s.phase | return false
    let [p] := s.nav.runState.players | return false
    return s.nav.runState.config == .standard 5 && !s.nav.rarityOdds.isScarcity &&
      s.currentHp == hp && p.potions == [none, none] && p.deck.getLast?.any (·.modelId.entry == "ASCENDERS_BANE") &&
      r.rngSet.upfront.counter == draws && [r.first,r.second,r.third].map (·.rooms.boss) == bosses.map some &&
      r.third.rooms.secondBoss.isNone && offers.map (·.entry) == relics

-- Leave one boss undiscovered. RunManager.ShouldApplyTutorialModifications
-- overrides the Standard draw but never the Dread draw, even with the same account.
private def modeDiscovery : Except String Bool := do
  let seen := seenBosses.erase "WATERFALL_GIANT_BOSS"
  let account := progress ("DREAD_EPOCH" :: a5Epochs) seen 92
  let start := fun cfg => prepareRunRequest (.seeded "MJHXZR7MVPYZ" cfg ["DEFECT"]) account
  let standard ← start (.standard 10)
  let dread ← start ⟨.dread,10⟩
  return standard.first.rooms.boss == some "WATERFALL_GIANT_BOSS" &&
    dread.first.rooms.boss == some "SOUL_FYSH_BOSS" && standard.rngSet == dread.rngSet &&
    standard.third == dread.third && (← dread.begin).nav.runState.dominion == some (ModelId.mkDominion "SOUL_FYSH_DOMINION")

-- Independent Xoshiro draws in C# GenerateAllEncounters order; not A10 recordings.
private def partyMatrix : Except String Bool := do
  let heroes := ["FOOL", "SILENT", "REGENT", "DEFECT"]
  let vectors : List (Nat × Nat × String × String × String) :=
    [(1, 116, "SHRINKER_BEETLE_WEAK", "QUEEN_BOSS", "AEONGLASS_BOSS"),
     (2, 116, "FUZZY_WURM_CRAWLER_WEAK", "QUEEN_BOSS", "AEONGLASS_BOSS"),
     (3, 121, "SLIMES_WEAK", "TEST_SUBJECT_BOSS", "AEONGLASS_BOSS"),
     (4, 127, "NIBBITS_WEAK", "AEONGLASS_BOSS", "QUEEN_BOSS")]
  vectors.allM fun (n, count, opening, boss, extra) => do
    let standard ← prepareSeededRun sampleSeed (.standard 10) (heroes.take n)
    let dread ← prepareSeededRun sampleSeed ⟨.dread,10⟩ (heroes.take n)
    let lengths := [standard.first, standard.second, standard.third].map (·.rooms.normalEncounters.length)
    return standard.profile == .standard 10 && dread.profile == ⟨.dread,10⟩ &&
      { dread with profile := .standard 10 } == standard && standard.rngSet.upfront.counter == count &&
      lengths == (if n == 1 then [15, 14, 13] else [14, 13, 12]) &&
      standard.first.rooms.normalEncounters.head? == some opening &&
      standard.first.rooms.secondBoss.isNone && standard.second.rooms.secondBoss.isNone &&
      standard.third.rooms.boss == some boss && standard.third.rooms.secondBoss == some extra

private def soloA10 : Except String Bool := do
  let base ← recorded
  let high ← prepareSeededRun sampleSeed (.standard 10) ["FOOL"]
  let [p] := high.party | return false
  let [before] := base.party | return false
  return high.first == base.first && high.second == base.second &&
    { high.third.rooms with secondBoss := none } == base.third.rooms &&
    high.rngSet == { base.rngSet with upfront := base.rngSet.upfront.nextULong.2 } &&
    p.player.deck.dropLast == before.player.deck && p.player.potions == [none, none] &&
    p.player.deck.getLast?.any (fun c => c.modelId.entry == "ASCENDERS_BANE" && c.keywords.contains .eternal)

-- A5 three-player recording, floor zero. The third account is partially unlocked.
private def recordedSlots : Except String Bool := do
  let r ← prepareSeededRun "FJCF0ZF4J1M1" (.standard 5) ["SILENT", "FOOL", "IRONCLAD"]
  let [a, b, _] := r.party | return false
  return r.party.map (·.rngs.rewards.state.s0) ==
      [6904118246954050026, 14006048896321650447, 13786077438254755371] &&
    bagDigest a.personalBag == 17235398265992558339 && bagDigest b.personalBag == 16425327343552965267 &&
    r.party.map (·.player.deck.length) == [13, 11, 11] &&
    r.party.all (fun s => s.player.potions == [none, none] &&
      s.player.deck.getLast?.any (·.modelId.entry == "ASCENDERS_BANE")) &&
    r.first.id == "UNDERDOCKS" && r.first.rooms.boss == some "WATERFALL_GIANT_BOSS" &&
    r.second.rooms.boss == some "THE_INSATIABLE_BOSS" && r.third.rooms.boss == some "AEONGLASS_BOSS" &&
    r.third.rooms.secondBoss.isNone

private def teamOwnership : Except String Bool := do
  let r ← prepareSeededRun "TEST" ⟨.dread,10⟩ ["SILENT", "IRONCLAD", "NECROBINDER", "REGENT"]
  let cards := r.party.flatMap (·.player.deck)
  let ids := cards.map (·.instanceId)
  return r.party.map (·.player.characterId.entry) == ["SILENT", "IRONCLAD", "NECROBINDER", "REGENT"] &&
    r.party.map (·.startingHp) == [70, 80, 66, 75] &&
    (r.party.map (·.player.creatureId)).eraseDups.length == 4 &&
    (r.party.map (·.player.playerId)).eraseDups.length == 4 &&
    ids.eraseDups.length == 46 && ids.all (· < r.nextInstanceId) &&
    r.party.all (fun s => s.player.deck.all (·.ownerId == s.player.playerId) &&
      (s.player.deck.filter (·.cardType == .curse)).length == 1 && s.player.potions == [none, none])

private def repeatedHero : Except String Bool := do
  let r ← prepareSeededRun sampleSeed ⟨.dread,10⟩ ["FOOL", "FOOL"]
  let [a, b] := r.party | return false
  return bagDigest r.sharedBag == 12094231766871870095 &&
    bagDigest a.personalBag == 9440918754739787921 && bagDigest b.personalBag == 9981638729055682921 &&
    a.player.playerId != b.player.playerId && a.player.characterId == b.player.characterId

private def swapSeats : Except String Bool := do
  let r ← prepareSeededRun "TEST" (.standard 10) ["SILENT", "FOOL"]
  let t ← prepareSeededRun "TEST" (.standard 10) ["FOOL", "SILENT"]
  let [a, b] := r.party | return false
  let [c, d] := t.party | return false
  return r.rngSet == t.rngSet && r.sharedBag == t.sharedBag && r.first == t.first && r.third == t.third &&
    a.rngs == c.rngs && b.rngs == d.rngs && a.rngs != b.rngs &&
    a.player.characterId == d.player.characterId && a.personalBag != d.personalBag &&
    r.first.rooms.normalEncounters.head? == some "TOADPOLES_WEAK" && r.rngSet.upfront.counter == 126

private def standardThresholds : Except String Bool :=
  (List.range 11).allM fun n => do
    let r ← prepareSeededRun sampleSeed (.standard n) ["FOOL", "SILENT"]
    let party ← r.begin
    let rs := party.nav.runState
    let expectedGrowth : Float32 := if n < 7 then 0.01 else 0.005
    return rs.config == .standard n && rs.dominion.isNone &&
      party.seats.map (·.progress.currentHp) == (if n < 2 then [77,70] else [61,56]) &&
      rs.players.map (·.potions.length) == (if n < 4 then [3,3] else [2,2]) &&
      rs.players.map (·.deck.length) == (if n < 5 then [10,12] else [11,13]) &&
      rs.players.map (·.deck.getLast?.map (·.instanceId)) == (if n < 5 then [some 10,some 22] else [some 23,some 24]) &&
      party.nextInstanceId == (if n < 5 then 23 else 25) &&
      party.seats.all (fun seat =>
        let (_, odds, _) := seat.rarityOdds.roll .regularEncounter r.rngSet.upfront
        odds.currentValue == (-0.05 : Float32) + expectedGrowth) &&
      r.third.rooms.secondBoss.isSome == (n == 10) && r.rngSet.upfront.counter == (if n == 10 then 116 else 115)

private def nextAct (party : PartyRun) : Except String PartyRun :=
  advancePartyAct { party with seats := party.seats.map fun seat => { seat with progress.phase := .nextAct } }

-- A1 has A10's elite quota but not its second boss. Compare live act changes
-- to the independent map preview, including the C# A0/A10 generation counters.
private def eliteMaps : Except String Bool := do
  let start := fun n => prepareSeededRun sampleSeed (.standard n) ["FOOL"]
  let low ← start 0
  let r ← start 1
  let high ← start 10
  let first ← r.generateMap 0
  let second ← nextAct (← r.begin)
  let third ← nextAct second
  return (← low.generateMap 0).mapRng.counter == 121 && first.mapRng.counter == 120 &&
    first.nav.actMap == (← high.generateMap 0).nav.actMap &&
    second.nav.actMap == (← high.generateMap 1).nav.actMap && second.nav.runState.config == .standard 1 &&
    third.nav.actMap == (← r.generateMap 2).nav.actMap && third.nav.actMap.secondBossPoint.isNone &&
    third.nav.runState.rngSet == low.rngSet && third.nav.visited.isEmpty && third.nav.currentCoord == third.nav.actMap.startPoint

-- CardPileCmd.AddCursesToDeck notifies relics including the copy's listeners.
-- Both curse IDs are allocated before the second player's new curse.
private def dreadActHooks : Except String Bool := do
  let r ← prepareSeededRun sampleSeed ⟨.dread,10⟩ ["SILENT","DEFECT"]
  let first ← r.begin
  let [a,b] := first.nav.runState.players | return false
  let extra : List RelicInstance := ["BING_BONG","DARKSTONE_PERIAPT","LUCKY_FYSH"].map fun id =>
    { modelId := ModelId.mkRelic id }
  let second ← nextAct { first with nav.runState.players := [{ a with relics := a.relics ++ extra }, b] }
  let [p,q] := second.nav.runState.players | return false
  let id := first.nextInstanceId
  return (p.deck.drop a.deck.length).map (·.instanceId) == [id,id+1] &&
    (q.deck.drop b.deck.length).map (·.instanceId) == [id+2] && second.nextInstanceId == id+3 &&
    p.gold == 129 && second.nav.runState.gold == 129 && q.gold == 99 &&
    second.seats.map (·.progress.maxHp) == [82,75] && second.seats.map (·.progress.currentHp) == [68,60]

private def blitzStartup : Except String Bool :=
  (List.range 6).allM fun n => do
    let r ← prepareSeededRun sampleSeed ⟨.blitz,n⟩ ["FOOL","SILENT"]
    let queues := [(r.first,overgrowthActSpec), (r.second,hiveActSpec), (r.third,gloryActSpec)]
    return r.party.map (·.player.potions.length) == (if n < 2 then [3,3] else [2,2]) &&
      r.party.map (·.player.deck.length) == (if n < 5 then [10,12] else [11,13]) &&
      queues.all (fun (act,spec) =>
        let weak := spec.weakEncounters.map (·.id)
        act.rooms.normalEncounters.head?.any weak.contains && (act.rooms.normalEncounters.filter weak.contains).length == 1 &&
        act.rooms.normalEncounters.length == spec.baseNumberOfRooms - 1 && act.rooms.secondBoss.isNone) &&
      (← r.generateMap 0).nav.actMap == blitzActMap false &&
      (← r.begin).allAt (.ancient (.grants [("BLITZ", .blitz)]))

private def profileBoundary : Except String Bool := do
  let solo ← prepareSeededRun "TEST" (.standard 7) ["DEFECT"]
  let exp ← solo.toExpedition {}
  let team ← prepareSeededRun "TEST" (.standard 0) ["DEFECT", "REGENT"]
  let dread ← prepareSeededRun "TEST" ⟨.dread,10⟩ ["DEFECT"]
  let blitz ← prepareSeededRun "TEST" ⟨.blitz,5⟩ ["DEFECT"]
  return exp.nav.runState.config == .standard 7 && exp.nav.rarityOdds.isScarcity &&
    !(team.toExpedition {}).isOk && !(dread.toExpedition {}).isOk && !(blitz.toExpedition {}).isOk &&
    [RunConfig.standard 11, ⟨.dread,9⟩, ⟨.blitz,6⟩, ⟨.daily,0⟩].all fun cfg =>
      !(prepareSeededRun "TEST" cfg ["IRONCLAD"]).isOk &&
      !(prepareRunRequest (.seeded "TEST" cfg ["IRONCLAD"]) (progress ["NEOW_EPOCH"] [] 1)).isOk

private def invalidParty : Bool :=
  [RunConfig.standard 0, .standard 10, ⟨.dread,10⟩].all fun profile =>
    [[], List.replicate 5 "FOOL", ["IRONCLAD", "UNKNOWN"]].all fun heroes =>
      !(prepareSeededRun sampleSeed profile heroes).isOk

def allSeededRunTests : List (String × Bool) :=
  [ ("seeded_recorded_three_act_queues", recordedRooms.toOption == some true)
  , ("seeded_recorded_shared_personal_bags", recordedBags.toOption == some true)
  , ("seeded_recorded_upfront_and_isolation", recordedStreams.toOption == some true)
  , ("seeded_lobby_normalization", normalization.toOption == some true)
  , ("seeded_underdocks_weak_queue", alternate.toOption == some true)
  , ("seeded_shared_ancient_all_placements", split)
  , ("seeded_six_starters_same_world", starters.toOption == some true)
  , ("seeded_enter_neow_with_slot_zero", neow.toOption == some true)
  , ("seeded_recorded_progress_at_neow", recordedProgress.toOption == some true)
  , ("seeded_recorded_a10_neow_shears", recordedA10.toOption == some true)
  , ("seeded_recorded_a5_defect_silent", recordedA5.toOption == some true)
  , ("seeded_discovery_only_standard", modeDiscovery.toOption == some true)
  , ("seeded_standard_ascension_thresholds", standardThresholds.toOption == some true)
  , ("seeded_a1_elites_across_acts", eliteMaps.toOption == some true)
  , ("seeded_dread_act_curse_hooks", dreadActHooks.toOption == some true)
  , ("seeded_blitz_queues_and_map_boundary", blitzStartup.toOption == some true)
  , ("seeded_invalid_input", !(prepareSeededRun " " (.standard 0) ["FOOL"]).isOk &&
      !(prepareSeededRun "测试" (.standard 0) ["FOOL"]).isOk && !(prepareSeededRun "TEST" (.standard 0) ["UNKNOWN"]).isOk)
  , ("seeded_a10_dread_all_party_sizes", partyMatrix.toOption == some true)
  , ("seeded_a10_solo_final_boss_draw", soloA10.toOption == some true)
  , ("seeded_three_native_slots", recordedSlots.toOption == some true)
  , ("seeded_dread_deck_ownership", teamOwnership.toOption == some true)
  , ("seeded_repeated_hero_distinct_bags", repeatedHero.toOption == some true)
  , ("seeded_swap_slots_preserves_world", swapSeats.toOption == some true)
  , ("seeded_no_silent_a0_downgrade", profileBoundary.toOption == some true)
  , ("seeded_invalid_party", invalidParty) ]

end Sts2Tests.SeededRunTests
