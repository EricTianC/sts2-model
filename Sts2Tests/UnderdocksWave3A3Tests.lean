/- Underdocks room draws, native formations and Expedition combat integration. -/
import Sts2Model

namespace Sts2Tests.UnderdocksWave3A3Tests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def unlocked : ActUnlockContext :=
  { revealedEpochs := ["UNDERDOCKS_EPOCH", "NEOW_EPOCH", "EVENT1_EPOCH"]
  , seenEncounters := underdocksActSpec.bossDiscoveryOrder }

private def room (kind : RoomType) (asc : Nat := 0) (dread : Bool := false) : Except String Expedition := do
  let some card := instantiateCard "BLUDGEON" 1 1 | throw "missing Bludgeon"
  let p : Player := { playerId := 1, creatureId := 101, characterId := ironcladCharacterId, deck := [card] }
  return { currentHp := 80, maxHp := 80, actCount := 3, phase := .room
         , nav := { actMap := {}, currentCoord := ⟨3, 2⟩
                  , playerRngs := [(1, { rewards := some (Rng.ofSeed 0) })]
                  , runState := { runSeed := 4242, rngSet := RunRngSet.fromNativeSeed 4242
                                , totalFloors := 2, currentRoom := kind, ascensionLevel := asc, gameMode := if dread then .dread else .standard
                                , gold := 99, players := [p] } } }

private def start (s : Expedition) (id : String) : Except String Expedition :=
  s.startUnderdocksEncounter vanillaEffectEnv id

private def advance (s : Expedition) : Except String Expedition :=
  s.step vanillaEffectEnv (.combatInput .endTurn)

private def battle (s : Expedition) : Except String CombatState :=
  s.combat.elim (.error "expected combat") .ok

private def strike (s : Expedition) (entry : String) : Except String Expedition := do
  let cs ← battle s
  let some pc := (cs.findPlayer 1).bind (·.combatState) | throw "missing player"
  let some card := pc.piles.hand.find? (·.modelId.entry == "BLUDGEON") | throw "missing attack"
  let some target := cs.enemies.find? (fun c => c.isAlive && c.modelId.entry == entry)
    | throw s!"missing {entry}"
  s.step vanillaEffectEnv (.combatInput (.playCard card.instanceId (some target.id)))

private def mercVictory (blitz escape : Bool) : Except String Expedition := do
  let base ← room .monster
  let pools ← ironcladPoolData.rewardPools {}
  let opened ← start { base with
    nav.runState.gameMode := if blitz then .blitz else .standard
    standardRewardPools := some pools } "GREMLIN_MERC_NORMAL"
  let [merc] := (← battle opened).enemies | throw "unexpected starting gremlins"
  unless merc.monster.any (·.slotName == "merc") do throw "missing merc slot"
  let first ← advance (← strike opened "GREMLIN_MERC")
  let wake ← advance (← strike first "GREMLIN_MERC")
  let last ← if escape then advance wake else advance (← strike wake "FAT_GREMLIN")
  strike last "SNEAKY_GREMLIN"

private def goldOffers (s : Expedition) : List Nat :=
  s.rewards.filterMap fun
    | .independent (.gold n) .pending => some n
    | _ => none

private def escapeWithLoot : Bool := Id.run do
  let .ok endState := mercVictory false true | return false
  return endState.phase == .rewards && endState.nav.runState.gold == 79 &&
    (endState.nav.rngsFor 1).rewards.any (·.counter == 10) &&
    (goldOffers endState).isEmpty && endState.rewards.any fun
      | .independent (.rolledCards cards) .pending => cards.length == 3
      | _ => false

private def escapeEmpty : Bool := Id.run do
  let .ok endState := mercVictory true true | return false
  -- BlitzRunModel.cs:90–100,124–133. Draw three common cards before the potion;
  -- RewardsSet displays the potion first. Neither escape nor victory gives gold.
  let [.independent (.potion _) .pending, .independent (.rolledCards cards) .pending] := endState.rewards
    | return false
  return endState.phase == .rewards && endState.nav.runState.gold == 99 && (goldOffers endState).isEmpty &&
    (endState.nav.rngsFor 1).rewards.any (·.counter == 5) &&
    cards.length == 3 && cards.all (fun c => !c.upgraded && c.candidate.rarity == .common)

private def recoverLoot : Bool := Id.run do
  let .ok endState := mercVictory false false | return false
  let some idx := endState.rewards.findIdx? (· == .independent (.gold 20)) | return false
  let .ok paid := endState.step vanillaEffectEnv (.claimGold idx) | return false
  return goldOffers endState == [18, 20] && endState.nav.runState.gold == 79 &&
    (endState.nav.rngsFor 1).rewards.any (·.counter == 12) && paid.nav.playerRngs == endState.nav.playerRngs &&
    paid.nav.runState.gold == 99 && goldOffers paid == [18]

private def soloQueues : Bool :=
  let (rs, next) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed 0)
  rs.normalEncounters ==
    ["SLUDGE_SPINNER_WEAK", "CORPSE_SLUGS_WEAK", "SEAPUNK_WEAK", "TWO_TAILED_RATS_NORMAL",
     "GREMLIN_MERC_NORMAL", "LIVING_FOG_NORMAL", "SEAPUNK_NORMAL", "SEWER_CLAM_NORMAL",
     "CORPSE_SLUGS_NORMAL", "CULTISTS_NORMAL", "FOSSIL_STALKER_NORMAL", "PUNCH_CONSTRUCT_NORMAL",
     "HAUNTED_SHIP_NORMAL", "FOSSIL_STALKER_NORMAL", "SEAPUNK_NORMAL"] &&
    rs.eliteEncounters.take 3 == ["PHANTASMAL_GARDENERS_ELITE", "TERROR_EEL_ELITE", "SKULKING_COLONY_ELITE"] &&
    rs.events.take 5 == ["BRAIN_LEECH", "WAR_HISTORIAN_REPY", "POTION_COURIER", "DOLL_ROOM", "SUNKEN_TREASURY"] &&
    rs.ancient == some "NEOW" && rs.boss == some "WATERFALL_GIANT_BOSS" && next.counter == 34

private def blitzAndMultiplayer : Bool :=
  let (solo, _) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed 1) false true
  let (multi, _) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed 1) true
  let valid := fun (rs : ActRoomSet) (weak : Nat) =>
    (rs.normalEncounters.take weak).all (fun id => (findUnderdocksEncounter id).any (·.isWeak)) &&
    (rs.normalEncounters.drop weak).all (fun id => (findUnderdocksEncounter id).any (!·.isWeak)) &&
    rs.eliteEncounters.length == 15
  solo.normalEncounters.length == 15 && valid solo 1 && multi.normalEncounters.length == 14 && valid multi 3

private def epochGates : Bool :=
  let locked : ActUnlockContext := { sharedAncientSubset := ["DARV"] }
  let (initial, _) := generateActRooms underdocksActSpec locked (Rng.ofSeed 4)
  let (later, _) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed 4)
  let seed := Rng.ofSeed 2
  let (onlyDefault, r1) := selectFirstAct locked [] seed
  let (discovery, r2) := selectFirstAct unlocked [] seed
  let (shared, r3) := selectFirstAct unlocked [] seed true
  let (testing, r4) := selectFirstAct unlocked [] seed false true
  let (seen, r5) := selectFirstAct unlocked ["UNDERDOCKS"] (Rng.ofSeed 0)
  onlyDefault.actId == "OVERGROWTH" && r1.counter == 1 &&
    discovery.actId == "UNDERDOCKS" && r2 == seed &&
    shared.actId == "OVERGROWTH" && testing == shared && r3 == r4 && r3.counter == 1 &&
    seen.actId == "UNDERDOCKS" && r5.counter == 1 &&
    initial.ancient == some "DARV" && !initial.events.contains "TRASH_HEAP" &&
    later.ancient == some "NEOW" && later.events.contains "TRASH_HEAP" &&
    initial.events.length == 30 && later.events.length == 31

private def bossOrder : Bool :=
  let bosses := ["WATERFALL_GIANT_BOSS", "SOUL_FYSH_BOSS", "LAGAVULIN_MATRIARCH_BOSS"]
  let (random, stream) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed 2)
  random.boss == some "LAGAVULIN_MATRIARCH_BOSS" && bosses.zipIdx.all fun (expected, n) =>
    let u := { unlocked with seenEncounters := bosses.take n, numberOfRuns := n }
    let (rooms, r) := generateActRooms underdocksActSpec u (Rng.ofSeed 2)
    let (two, next) := generateActRooms underdocksActSpec u (Rng.ofSeed 2) false false true
    let (first, remaining) := two.pullNextEncounter .boss
    rooms.boss == some expected && rooms.normalEncounters == random.normalEncounters &&
      rooms.events == random.events && rooms.eliteEncounters == random.eliteEncounters && r == stream &&
      first == some expected && remaining.nextBossEncounter?.any (fun id => id != expected && bosses.contains id) &&
      next.counter == r.counter + 1

private def tagBoundary : Bool :=
  (List.range 64).all fun seed =>
    let (rs, _) := generateActRooms underdocksActSpec unlocked (Rng.ofSeed seed.toUInt64)
    let adjacent := rs.normalEncounters.zip (rs.normalEncounters.drop 1)
    adjacent.all fun (a, b) =>
      match findUnderdocksEncounter a, findUnderdocksEncounter b with
      | some left, some right => a != b && !left.sharesTagsWith right
      | _, _ => false

private def allOpenings : Bool :=
  underdocksEncounters.all fun spec => Id.run do
    let .ok base := room spec.roomType 9 | return false
    let .ok opened := start base spec.id | return false
    let some cs := opened.combat | return false
    let .ok played := advance opened | return false
    let some next := played.combat | return false
    let count := cs.enemies.length
    return opened.encounter == some (ModelId.mkEncounter spec.id) && opened.phase == .combat &&
      cs.roomType == spec.roomType && cs.enemies.all (fun e => spec.possibleMonsters.contains e.modelId.entry) &&
      cs.nicheRng.any (·.counter == count) && opened.nav.runState.rngSet.niche.counter == count &&
      next.roundNumber == 2 && next.enemies.all (fun c => c.monster.any (fun m => !m.stateLog.isEmpty))

private def openingMoves (cs : CombatState) : List String :=
  cs.enemies.filterMap fun c => c.monster.map (·.currentMoveId)

private def slugs : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok normal := start base "CORPSE_SLUGS_NORMAL" >>= battle | return false
  let .ok weak := start base "CORPSE_SLUGS_WEAK" >>= battle | return false
  let .ok (entries, r) := generateUnderdocksEncounterMembers "CORPSE_SLUGS_NORMAL" (Rng.ofSeed 1) | return false
  return normal.enemies.map (·.maxHp) == [27, 29, 28] &&
    openingMoves normal == ["GLOMP_MOVE", "GOOP_MOVE", "WHIP_SLAP_MOVE"] &&
    openingMoves weak == ["GOOP_MOVE", "WHIP_SLAP_MOVE"] &&
    entries.filterMap (·.openingMove) == ["GOOP_MOVE", "WHIP_SLAP_MOVE", "GLOMP_MOVE"] &&
    r.counter == 1 && normal.monsterAiRng.any (·.counter == 0)

private def ratSlots : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok opened := start base "TWO_TAILED_RATS_NORMAL" | return false
  let some cs := opened.combat | return false
  let .ok next := advance opened >>= battle | return false
  let .ok other := start { base with nav.runState.totalFloors := 4 } "TWO_TAILED_RATS_NORMAL" >>= battle
    | return false
  return cs.enemies.filterMap (fun c => c.monster.map (·.slotName)) == ["third", "fourth", "fifth"] &&
    openingMoves cs == ["SCREECH_MOVE", "SCRATCH_MOVE", "DISEASE_BITE_MOVE"] &&
    openingMoves other == ["SCRATCH_MOVE", "DISEASE_BITE_MOVE", "SCREECH_MOVE"] &&
    cs.enemies.map (·.maxHp) == other.enemies.map (·.maxHp) &&
    cs.monsterAiRng.any (·.counter == 0) && next.monsterAiRng.any (·.counter == 3)

private def fixedGroups : Bool := Id.run do
  let .ok base := room .monster | return false
  let .ok team := start base "CULTISTS_NORMAL" >>= battle | return false
  let .ok mixed := start base "SEAPUNK_NORMAL" >>= battle | return false
  let .ok started := start base "TOADPOLES_WEAK" | return false
  let .ok formation := battle started | return false
  let .ok pair := advance started >>= battle | return false
  return team.enemies.map (·.modelId.entry) == ["CALCIFIED_CULTIST", "DAMP_CULTIST"] &&
    mixed.enemies.map (·.modelId.entry) == ["CALCIFIED_CULTIST", "SEAPUNK"] &&
    openingMoves formation == ["INIT_MOVE", "INIT_MOVE"] &&
    formation.enemies.filterMap (fun c => c.monster.map (·.nextMoveId)) == ["SPIKEN_MOVE", "WHIRL_MOVE"] &&
    formation.monsterAiRng == pair.monsterAiRng &&
    openingMoves pair == ["SPIKEN_MOVE", "WHIRL_MOVE"] &&
    pair.enemies.map (·.getPowerAmount (ModelId.mkPower "THORNS_POWER")) == [2, 0]

private def gardenerSlots : Bool := Id.run do
  let .ok base := room .elite 8 | return false
  let .ok first := start base "PHANTASMAL_GARDENERS_ELITE" >>= advance >>= battle | return false
  return first.enemies.map (·.maxHp) == [27, 30, 29, 28] &&
    first.enemies.filterMap (fun c => c.monster.map (·.slotName)) == ["first", "second", "third", "fourth"] &&
    openingMoves first == ["FLAIL_MOVE", "BITE_MOVE", "LASH_MOVE", "ENLARGE_MOVE"] &&
    first.enemies.all (fun c => c.getPowerAmount (ModelId.mkPower "SKITTISH_POWER") == 7)

private def fogSummons : Bool := Id.run do
  let .ok base := room .monster | return false
  let .ok first := start base "LIVING_FOG_NORMAL" | return false
  let some cs := first.combat | return false
  let .ok second := advance first >>= advance >>= battle | return false
  return cs.enemies.map (·.modelId.entry) == ["LIVING_FOG"] &&
    second.enemies.filterMap (fun c => c.monster.map (·.slotName)) == ["bomb1", "livingFog"] &&
    second.nicheRng.any (·.counter == 2) && second.rng == cs.rng &&
    second.enemies.any (fun c => c.modelId.entry == "GAS_BOMB" && c.maxHp == 7)

private def dreadMatriarch : Bool :=
  [(0, false, 222), (7, true, 244), (8, false, 233), (8, true, 255)].all fun (asc, dread, hp) => Id.run do
    let .ok base := room .boss asc dread | return false
    let .ok opened := base.startUnderdocksEncounter vanillaEffectEnv "LAGAVULIN_MATRIARCH_BOSS"
      [.independent (.gold 4)] [.independent (.gold 100)] | return false
    let some cs := opened.combat | return false
    return cs.isDread == dread && cs.enemies.map (·.maxHp) == [hp] &&
      cs.enemies.any (fun c => c.getPowerAmount (ModelId.mkPower "ASLEEP_POWER") == 3) &&
      goldOffers opened == [100, 4]

private def rejectedInputs : Bool := Id.run do
  let .ok base := room .monster | return false
  let id := "CULTISTS_NORMAL"
  let missing := { vanillaEffectEnv with monsterBlueprint := fun _ => none }
  return !(start base "UNKNOWN").isOk && !(start base "TERROR_EEL_ELITE").isOk &&
    !(start { base with nav.runState.currentActIndex := 1 } id).isOk &&
    !(start { base with nav.runState.players := [] } id).isOk &&
    !(start { base with phase := .map } id).isOk &&
    !(base.startUnderdocksEncounter missing id).isOk &&
    !(generateUnderdocksEncounterMembers "VANTOM_BOSS" (Rng.ofSeed 0)).isOk

def allUnderdocksWave3A3Tests : List (String × Bool) :=
  [ ("underdocks_solo_draw_and_refill", soloQueues)
  , ("underdocks_blitz_and_multiplayer_rooms", blitzAndMultiplayer)
  , ("underdocks_epoch_gates", epochGates)
  , ("underdocks_boss_discovery_and_second_boss", bossOrder)
  , ("underdocks_tags_across_bag_boundaries", tagBoundary)
  , ("underdocks_all_twenty_openings", allOpenings)
  , ("underdocks_slug_group_rotation", slugs)
  , ("underdocks_rat_slots_and_streams", ratSlots)
  , ("underdocks_cultists_seapunk_and_toadpoles", fixedGroups)
  , ("underdocks_gardener_slots_and_hp", gardenerSlots)
  , ("underdocks_fog_delayed_bomb", fogSummons)
  , ("underdocks_dread_matriarch_and_rewards", dreadMatriarch)
  , ("underdocks_merc_escape_with_loot", escapeWithLoot)
  , ("underdocks_merc_escape_empty_blitz", escapeEmpty)
  , ("underdocks_merc_recover_and_claim", recoverLoot)
  , ("underdocks_reject_invalid_entry", rejectedInputs) ]

end Sts2Tests.UnderdocksWave3A3Tests
