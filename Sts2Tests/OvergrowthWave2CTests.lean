/-
  Executable behavior tests covering Stage 2 Wave 2C:
  - Pure-kernel XXH64 matching all 16 native RNG stream offsets + 32+ byte stripe path
  - Encounter-local RNG formula (`Rng.forEncounter`)
  - Generic `GrabBag`, tag-non-repetition, `ActRoomSet`, `generateActRooms` (solo/MP/Blitz/DoubleBoss/epochs/first-run)
  - All 22 Act 1 Overgrowth encounters, randomized generators, Dread scaling, and `Expedition.startOvergrowthEncounter`
-/
import Sts2Model

namespace Sts2Tests.OvergrowthWave2CTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Combat
open Sts2Model.Run
open Sts2Model.Content

private def fullUnlock : ActUnlockContext :=
  { revealedEpochs := ["NEOW_EPOCH", "EVENT1_EPOCH", "EVENT2_EPOCH", "EVENT3_EPOCH"]
  , seenEncounters := ["VANTOM_BOSS", "CEREMONIAL_BEAST_BOSS", "THE_KIN_BOSS"]
  , numberOfRuns := 5 }

private def xxh64NativeStreamsAndLongInputTest : Bool :=
  let nativeOk :=
    xxh64String "up_front" == 0x1a8a7b60da243e80 &&
    xxh64String "shuffle" == 0x2ad1d778c87c9714 &&
    xxh64String "unknown_map_point" == 0x9800ef3164594356 &&
    xxh64String "combat_card_generation" == 0xa2a21eef44216b8e &&
    xxh64String "combat_potion_generation" == 0x9ea3163cfeb05ac2 &&
    xxh64String "combat_card_selection" == 0x54a326ec000e7a0a &&
    xxh64String "combat_energy_costs" == 0xb2aee0c22bb1887f &&
    xxh64String "combat_targets" == 0x5ff62452ac6b3ac2 &&
    xxh64String "monster_ai" == 0x5aceec82dac3a1a7 &&
    xxh64String "niche" == 0x1713d477d45afac5 &&
    xxh64String "combat_orbs" == 0x917d243addb36d52 &&
    xxh64String "treasure_room_relics" == 0x5e4180a0a992aed6 &&
    xxh64String "rewards" == 0x20f3bf5504146bb3 &&
    xxh64String "shops" == 0xda13890c3383cb6b &&
    xxh64String "transformations" == 0xb8623d6522d877f5 &&
    xxh64String "non_combat_generation" == 0xb19cddd49c062d88
  let emptyOk := xxh64String "" == 0xEF46DB3751D8E999
  let longA := "OVERGROWTH_LONG_TEST_STRING_32_BYTES!"
  let longB := "OVERGROWTH_LONG_TEST_STRING_32_BYTES?"
  let longOk :=
    longA.length ≥ 32 &&
    xxh64String longA != 0 &&
    xxh64String longA == xxh64String longA &&
    xxh64String longA != xxh64String longB &&
    xxh64String longA 0 != xxh64String longA 1
  nativeOk && emptyOk && longOk

private def encounterRngSeedFormulaTest : Bool :=
  let seed : UInt64 := 0x123456789ABCDEF0
  let r1 := Rng.forEncounter seed 3 "RUBY_RAIDERS_NORMAL"
  let expected := Rng.ofSeed (seed + 3 + xxh64String "RUBY_RAIDERS_NORMAL")
  let rFloor := Rng.forEncounter seed 4 "RUBY_RAIDERS_NORMAL"
  let rOther := Rng.forEncounter seed 3 "SLIMES_NORMAL"
  r1 == expected && r1.nextULong.1 != rFloor.nextULong.1 && r1.nextULong.1 != rOther.nextULong.1

private def grabBagNoRepeatTagsAndFallbackTest : Bool :=
  let slimeA : EncounterSpec := { id := "SLIMES_WEAK", roomType := .monster, isWeak := true, tags := [.slimes] }
  let slimeB : EncounterSpec := { id := "SLIMES_NORMAL", roomType := .monster, tags := [.slimes] }
  let crawler : EncounterSpec := { id := "FUZZY_WURM_CRAWLER_WEAK", roomType := .monster, isWeak := true, tags := [.crawler] }
  let bag := GrabBag.ofUniformList [slimeA, slimeB, crawler]
  let avoidsRepeat := (List.range 20).all fun s =>
    let (acc', _, _) := addWithoutRepeatingTags [slimeA] bag (Rng.ofSeed (UInt64.ofNat (100 + s)))
    acc'.getLast?.map (·.id) == some "FUZZY_WURM_CRAWLER_WEAK"
  let onlySlimes := GrabBag.ofUniformList [slimeA, slimeB]
  let (accFallback, bagAfter, _) := addWithoutRepeatingTags [slimeA] onlySlimes (Rng.ofSeed 42)
  avoidsRepeat && accFallback.length == 2 && bagAfter.entries.length == 1

private def generateActRoomsSoloCountsAndPoolsTest : Bool :=
  let (rooms, _) := generateActRooms overgrowthActSpec fullUnlock (Rng.ofSeed 9001)
  let weakIds := overgrowthActSpec.weakEncounters.map (·.id)
  let regIds := overgrowthActSpec.regularEncounters.map (·.id)
  let eliteIds := overgrowthActSpec.eliteEncounters.map (·.id)
  let bossIds := overgrowthActSpec.bossEncounters.map (·.id)
  rooms.normalEncounters.length == 15 &&
  rooms.eliteEncounters.length == 15 &&
  rooms.events.length == 32 &&
  (rooms.normalEncounters.take 3).all (weakIds.contains ·) &&
  (rooms.normalEncounters.drop 3).all (regIds.contains ·) &&
  rooms.eliteEncounters.all (eliteIds.contains ·) &&
  rooms.boss.any (bossIds.contains ·) &&
  rooms.secondBoss.isNone &&
  rooms.ancient == some "NEOW"

private def generateActRoomsMultiplayerAndBlitzTest : Bool :=
  let (mpRooms, _) := generateActRooms overgrowthActSpec fullUnlock (Rng.ofSeed 1234) true false false
  let (blitzRooms, _) := generateActRooms overgrowthActSpec fullUnlock (Rng.ofSeed 1234) false true false
  let weakIds := overgrowthActSpec.weakEncounters.map (·.id)
  let regIds := overgrowthActSpec.regularEncounters.map (·.id)
  mpRooms.normalEncounters.length == 14 &&
  mpRooms.eliteEncounters.length == 15 &&
  blitzRooms.normalEncounters.length == 15 &&
  (blitzRooms.normalEncounters[0]?).any (weakIds.contains ·) &&
  (blitzRooms.normalEncounters.drop 1).all (regIds.contains ·)

private def generateActRoomsFirstRunDiscoveryOrderTest : Bool :=
  let firstRun : ActUnlockContext :=
    { revealedEpochs := ["NEOW_EPOCH"], seenEncounters := [], numberOfRuns := 0 }
  let (rooms, _) := generateActRooms overgrowthActSpec firstRun (Rng.ofSeed 5555)
  rooms.boss == some "VANTOM_BOSS" &&
  rooms.normalEncounters.length == 15 &&
  rooms.eliteEncounters.length == 15 &&
  rooms.normalEncounters.take 7 ==
    [ "NIBBITS_WEAK", "SLIMES_WEAK", "SHRINKER_BEETLE_WEAK"
    , "INKLETS_NORMAL", "MAWLER_NORMAL", "RUBY_RAIDERS_NORMAL", "NIBBITS_NORMAL" ] &&
  rooms.events.take 2 == ["BYRDONIS_NEST", "SAPPHIRE_SEED"] &&
  rooms.eliteEncounters.take 2 == ["BYRDONIS_ELITE", "PHROG_PARASITE_ELITE"]

private def generateActRoomsBossDiscoveryAndDoubleBossTest : Bool :=
  let seenVantom : ActUnlockContext :=
    { fullUnlock with seenEncounters := ["VANTOM_BOSS"] }
  let seenTwo : ActUnlockContext :=
    { fullUnlock with seenEncounters := ["VANTOM_BOSS", "CEREMONIAL_BEAST_BOSS"] }
  let (r1, _) := generateActRooms overgrowthActSpec seenVantom (Rng.ofSeed 7)
  let (r2, _) := generateActRooms overgrowthActSpec seenTwo (Rng.ofSeed 7)
  let bossIds := overgrowthActSpec.bossEncounters.map (·.id)
  let doubleOk := (List.range 12).all fun i =>
    let (rDb, _) := generateActRooms overgrowthActSpec fullUnlock (Rng.ofSeed (UInt64.ofNat (200 + i))) false false true
    match rDb.boss, rDb.secondBoss with
    | some b1, some b2 => b1 != b2 && bossIds.contains b1 && bossIds.contains b2
    | _, _ => false
  r1.boss == some "CEREMONIAL_BEAST_BOSS" && r2.boss == some "THE_KIN_BOSS" && doubleOk

private def generateActRoomsEpochGatingTest : Bool :=
  let noNeow : ActUnlockContext :=
    { revealedEpochs := [], seenEncounters := fullUnlock.seenEncounters, numberOfRuns := 3
    , sharedAncientSubset := ["DARV"] }
  let (roomsNoNeow, _) := generateActRooms overgrowthActSpec noNeow (Rng.ofSeed 88)
  let gatedSpec : ActRosterSpec :=
    { overgrowthActSpec with sharedEvents := "TRASH_HEAP" :: overgrowthActSpec.sharedEvents }
  let (roomsLocked, _) := generateActRooms gatedSpec { fullUnlock with revealedEpochs := ["NEOW_EPOCH"] } (Rng.ofSeed 88)
  let (roomsUnlocked, _) := generateActRooms gatedSpec fullUnlock (Rng.ofSeed 88)
  roomsNoNeow.ancient == some "DARV" &&
  !roomsLocked.events.contains "TRASH_HEAP" &&
  roomsUnlocked.events.contains "TRASH_HEAP"

private def roomSetPullAndWraparoundTest : Bool :=
  let (rooms0, _) := generateActRooms overgrowthActSpec fullUnlock (Rng.ofSeed 31415) false false true
  let (firstNorm, rAfter1) := rooms0.pullNextEncounter .monster
  let rec pullN (rs : ActRoomSet) (rt : RoomType) : Nat → Option String × ActRoomSet
    | 0 => (none, rs)
    | 1 => rs.pullNextEncounter rt
    | n + 1 =>
        let (_, rs') := rs.pullNextEncounter rt
        pullN rs' rt n
  let (sixteenthNorm, rAfter16) := pullN rAfter1 .monster 15
  let (firstElite, rE1) := rooms0.pullNextEncounter .elite
  let (sixteenthElite, _) := pullN rE1 .elite 15
  let (b1, rB1) := rooms0.pullNextEncounter .boss
  let (b2, rB2) := rB1.pullNextEncounter .boss
  firstNorm.isSome && firstNorm == sixteenthNorm && rAfter16.normalEncountersVisited == 16 &&
  firstElite.isSome && firstElite == sixteenthElite &&
  b1 == rooms0.boss && b2 == rooms0.secondBoss && b1 != b2 && rB2.bossEncountersVisited == 2

private def all22EncountersGenerateAndPrepareTest : Bool :=
  overgrowthEncounters.all fun spec =>
    [0, 8].all fun asc =>
      [1, 17, 99].all fun seed =>
        let encRng := Rng.forEncounter (UInt64.ofNat seed) 2 spec.id
        match generateOvergrowthEncounterMembers spec.id encRng (.standard asc) with
        | .error _ => false
        | .ok (entries, _) =>
            match prepareSpawnEntries vanillaEffectEnv entries (Rng.ofSeed (UInt64.ofNat seed)) 200 with
            | .error _ => false
            | .ok (enemies, _) =>
                !enemies.isEmpty &&
                enemies.length == entries.length &&
                (enemies.zip entries).all fun (c, e) =>
                  c.isAlive &&
                  spec.possibleMonsters.contains e.entry &&
                  e.minHp ≤ c.maxHp && c.maxHp ≤ e.maxHp

private def inkletsMiddleWhirlwindAndNibbitsSlotsTest : Bool :=
  let inkOk :=
    match generateOvergrowthEncounterMembers "INKLETS_NORMAL" (Rng.ofSeed 1) (.standard 0) with
    | .ok (entries, _) =>
        match prepareSpawnEntries vanillaEffectEnv entries (Rng.ofSeed 1) 200 with
        | .ok (cs, _) =>
            cs.length == 3 &&
            cs.map (fun c => c.monster.map (·.currentMoveId)) ==
              [some "JAB_MOVE", some "WHIRLWIND_MOVE", some "JAB_MOVE"]
        | .error _ => false
    | .error _ => false
  let nibOk :=
    match generateOvergrowthEncounterMembers "NIBBITS_NORMAL" (Rng.ofSeed 1) (.standard 0) with
    | .ok (entries, _) =>
        match prepareSpawnEntries vanillaEffectEnv entries (Rng.ofSeed 1) 200 with
        | .ok (cs, _) =>
            let state : CombatState := { enemies := cs, encounterSlots := vanillaEncounterSlots "NIBBITS_NORMAL" }
            match prepareEnemyIntents vanillaEffectEnv state with
            | .error _ => false
            | .ok planned =>
              planned.enemies.filterMap (fun c => c.monster.map (·.nextMoveId)) == ["SLICE_MOVE", "HISS_MOVE"] &&
              planned.enemies.map (fun c => c.monster.map (·.slotName)) == [some "front", some "back"] &&
              !(prepareEnemyIntents vanillaEffectEnv { state with enemies := cs.map fun c =>
                { c with monster := c.monster.map fun m => { m with slotName := "" } } }).isOk
        | .error _ => false
    | .error _ => false
  let fogOk :=
    match generateOvergrowthEncounterMembers "FOGMOG_NORMAL" (Rng.ofSeed 1) (.standard 0) with
    | .ok ([e], _) => e.slotName == "fogmog"
    | _ => false
  let phrogOk :=
    match generateOvergrowthEncounterMembers "PHROG_PARASITE_ELITE" (Rng.ofSeed 1) (.standard 0) with
    | .ok ([e], _) => e.slotName == "phrog"
    | _ => false
  inkOk && nibOk && fogOk && phrogOk

private def rubyRaidersDistinctThreeTest : Bool :=
  let valid := ["AXE_RUBY_RAIDER", "ASSASSIN_RUBY_RAIDER", "BRUTE_RUBY_RAIDER",
                "CROSSBOW_RUBY_RAIDER", "TRACKER_RUBY_RAIDER"]
  let results := (List.range 25).map fun s =>
    match generateOvergrowthEncounterMembers "RUBY_RAIDERS_NORMAL" (Rng.ofSeed (UInt64.ofNat (10 + s))) (.standard 0) with
    | .ok (es, r') => (es.map EncounterSpawnEntry.entry, r'.counter == 3)
    | .error _ => ([], false)
  let allValid := results.all fun (ids, cntOk) =>
    cntOk && ids.length == 3 && ids.all (valid.contains ·) && ids.eraseDups.length == 3
  let seenAll := valid.all fun v => results.any fun (ids, _) => ids.contains v
  allValid && seenAll

private def slimesWeakAndNormalVariantsTest : Bool :=
  let weakOk := (List.range 15).all fun s =>
    match generateOvergrowthEncounterMembers "SLIMES_WEAK" (Rng.ofSeed (UInt64.ofNat (50 + s))) (.standard 0) with
    | .ok ([e1, e2, e3], r') =>
        r'.counter == 3 &&
        (e1.entry == "LEAF_SLIME_S" || e1.entry == "TWIG_SLIME_S") &&
        (e3.entry == "LEAF_SLIME_S" || e3.entry == "TWIG_SLIME_S") &&
        e1.entry != e3.entry &&
        (e2.entry == "LEAF_SLIME_M" || e2.entry == "TWIG_SLIME_M")
    | _ => false
  let normRes := (List.range 20).map fun s =>
    match generateOvergrowthEncounterMembers "SLIMES_NORMAL" (Rng.ofSeed (UInt64.ofNat (70 + s))) (.standard 0) with
    | .ok (es, r') => (es.map EncounterSpawnEntry.entry, r'.counter == 1)
    | .error _ => ([], false)
  let normShape := normRes.all fun (ids, cntOk) =>
    cntOk &&
    (ids == ["TWIG_SLIME_M", "LEAF_SLIME_M", "LEAF_SLIME_S", "TWIG_SLIME_S"] ||
     ids == ["TWIG_SLIME_M", "LEAF_SLIME_M", "TWIG_SLIME_S", "LEAF_SLIME_S"])
  let bothNorm :=
    normRes.any (fun (ids, _) => ids[2]? == some "LEAF_SLIME_S") &&
    normRes.any (fun (ids, _) => ids[2]? == some "TWIG_SLIME_S")
  weakOk && normShape && bothNorm

private def slitheringStranglerAndFlyconidVariantsTest : Bool :=
  let stranglerRuns := (List.range 30).map fun s =>
    match generateOvergrowthEncounterMembers "SLITHERING_STRANGLER_NORMAL" (Rng.ofSeed (UInt64.ofNat (300 + s))) (.standard 0) with
    | .ok (es, _) => es.map EncounterSpawnEntry.entry
    | .error _ => []
  let hitJax := stranglerRuns.any (· == ["SNAPPING_JAXFRUIT", "SLITHERING_STRANGLER"])
  let hitMed := stranglerRuns.any fun ids =>
    ids.length == 2 && (ids[0]? == some "LEAF_SLIME_M" || ids[0]? == some "TWIG_SLIME_M") &&
    ids[1]? == some "SLITHERING_STRANGLER"
  let hitTwoSmall := stranglerRuns.any fun ids =>
    ids.length == 3 &&
    (ids[0]? == some "LEAF_SLIME_S" || ids[0]? == some "TWIG_SLIME_S") &&
    (ids[1]? == some "LEAF_SLIME_S" || ids[1]? == some "TWIG_SLIME_S") &&
    ids[2]? == some "SLITHERING_STRANGLER"
  let flyRuns := (List.range 20).map fun s =>
    match generateOvergrowthEncounterMembers "FLYCONID_NORMAL" (Rng.ofSeed (UInt64.ofNat (400 + s))) (.standard 0) with
    | .ok (es, _) => es.map EncounterSpawnEntry.entry
    | .error _ => []
  let flyBoth :=
    flyRuns.any (· == ["LEAF_SLIME_M", "FLYCONID"]) &&
    flyRuns.any (· == ["TWIG_SLIME_M", "FLYCONID"])
  hitJax && hitMed && hitTwoSmall && flyBoth

private def dreadScalingKinAndCeremonialBeastTest : Bool :=
  let kinNormalOk :=
    match generateOvergrowthEncounterMembers "THE_KIN_BOSS" (Rng.ofSeed 1) (.standard 0) with
    | .ok (es, _) =>
        es.map EncounterSpawnEntry.entry == ["KIN_FOLLOWER", "KIN_FOLLOWER", "KIN_PRIEST"] &&
        es.map EncounterSpawnEntry.slotName == ["slot1", "slot2", "leaderSlot"]
    | _ => false
  let kinDreadOk :=
    match generateOvergrowthEncounterMembers "THE_KIN_BOSS" (Rng.ofSeed 1) ⟨.dread, 0⟩ with
    | .ok (es, _) =>
        es.map EncounterSpawnEntry.entry == ["KIN_FOLLOWER", "KIN_FOLLOWER", "KIN_FOLLOWER", "KIN_PRIEST"] &&
        es.map EncounterSpawnEntry.slotName == ["slot1", "slot2", "slot3", "leaderSlot"]
    | _ => false
  let beastOk :=
    overgrowthMonsterHpRange "CEREMONIAL_BEAST" (.standard 0) == some (252, 252) &&
    overgrowthMonsterHpRange "CEREMONIAL_BEAST" (.standard 8) == some (262, 262) &&
    overgrowthMonsterHpRange "CEREMONIAL_BEAST" ⟨.dread, 0⟩ == some (282, 282) &&
    overgrowthMonsterHpRange "CEREMONIAL_BEAST" ⟨.dread, 8⟩ == some (292, 292)
  kinNormalOk && kinDreadOk && beastOk

private def expeditionStartOvergrowthEncounterEndToEndTest : Bool :=
  let start : MapCoord := ⟨3, 0⟩
  let mRoom : MapCoord := ⟨3, 1⟩
  let bRoom : MapCoord := ⟨3, 2⟩
  let actMap : ActMap :=
    { startPoint := start, bossPoint := bRoom
    , points := [⟨start, .ancient, [mRoom]⟩, ⟨mRoom, .monster, [bRoom]⟩, ⟨bRoom, .boss, []⟩] }
  let strike := (instantiateCard "STRIKE_IRONCLAD" 1 1).getD default
  let mkExp (room : RoomType) (actIdx : Nat := 0) (dread : Bool := false) : Expedition :=
    { currentHp := 80, maxHp := 80, actCount := 3, phase := .room
    , nav :=
        { actMap, currentCoord := if room == .boss then bRoom else mRoom
        , runState :=
            { runSeed := 4242, rngSet := RunRngSet.fromNativeSeed 4242
            , currentActIndex := actIdx, totalFloors := 2, currentRoom := room, gameMode := if dread then .dread else .standard
            , players :=
                [{ playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
                 , deck := [strike] }] } } }
  let monsterOk :=
    match (mkExp .monster).startOvergrowthEncounter vanillaEffectEnv "RUBY_RAIDERS_NORMAL" with
    | .ok exp' =>
        exp'.phase == .combat &&
        exp'.encounter == some (ModelId.mkEncounter "RUBY_RAIDERS_NORMAL") &&
        exp'.nav.runState.rngSet.niche.counter == 3 &&
        (exp'.combat.map fun cs => cs.enemies.length == 3 && cs.enemies.all (·.isAlive)) == some true
    | .error _ => false
  let dreadBossOk :=
    match (mkExp .boss 0 true).startOvergrowthEncounter vanillaEffectEnv "THE_KIN_BOSS" with
    | .ok exp' =>
        exp'.phase == .combat &&
        (exp'.combat.map fun cs =>
          cs.isDread &&
          cs.enemies.length == 4 &&
          cs.enemies.map (fun c => c.monster.map (·.slotName)) ==
            [some "slot1", some "slot2", some "slot3", some "leaderSlot"]) == some true
    | .error _ => false
  let wrongRoomRejected :=
    match (mkExp .monster).startOvergrowthEncounter vanillaEffectEnv "THE_KIN_BOSS" with
    | .error _ => true
    | .ok _ => false
  let wrongActRejected :=
    match (mkExp .monster 1).startOvergrowthEncounter vanillaEffectEnv "MAWLER_NORMAL" with
    | .error _ => true
    | .ok _ => false
  monsterOk && dreadBossOk && wrongRoomRejected && wrongActRejected

def allWave2CTests : List (String × Bool) :=
  [ ("wave2c_xxh64_native_streams_and_long_input", xxh64NativeStreamsAndLongInputTest)
  , ("wave2c_encounter_rng_seed_formula", encounterRngSeedFormulaTest)
  , ("wave2c_grabbag_no_repeat_tags_and_fallback", grabBagNoRepeatTagsAndFallbackTest)
  , ("wave2c_generate_act_rooms_solo_counts_and_pools", generateActRoomsSoloCountsAndPoolsTest)
  , ("wave2c_generate_act_rooms_mp_and_blitz", generateActRoomsMultiplayerAndBlitzTest)
  , ("wave2c_generate_act_rooms_first_run_discovery_order", generateActRoomsFirstRunDiscoveryOrderTest)
  , ("wave2c_generate_act_rooms_boss_discovery_and_double_boss", generateActRoomsBossDiscoveryAndDoubleBossTest)
  , ("wave2c_generate_act_rooms_epoch_gating", generateActRoomsEpochGatingTest)
  , ("wave2c_room_set_pull_and_wraparound", roomSetPullAndWraparoundTest)
  , ("wave2c_all_22_encounters_generate_and_prepare", all22EncountersGenerateAndPrepareTest)
  , ("wave2c_inklets_middle_whirlwind_and_nibbits_slots", inkletsMiddleWhirlwindAndNibbitsSlotsTest)
  , ("wave2c_ruby_raiders_distinct_three", rubyRaidersDistinctThreeTest)
  , ("wave2c_slimes_weak_and_normal_variants", slimesWeakAndNormalVariantsTest)
  , ("wave2c_slithering_strangler_and_flyconid_variants", slitheringStranglerAndFlyconidVariantsTest)
  , ("wave2c_dread_scaling_kin_and_ceremonial_beast", dreadScalingKinAndCeremonialBeastTest)
  , ("wave2c_expedition_start_overgrowth_encounter_end_to_end", expeditionStartOvergrowthEncounterEndToEndTest) ]

end Sts2Tests.OvergrowthWave2CTests