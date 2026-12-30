/- Act 2 room generation, encounter entry and fixed card choices. -/
import Sts2Model

namespace Sts2Tests.HiveWave3B3Tests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def unlocked : ActUnlockContext :=
  { revealedEpochs := ["OROBAS_EPOCH", "EVENT3_EPOCH"]
  , seenEncounters := hiveActSpec.bossDiscoveryOrder }

private def room (kind : RoomType) (asc : Nat := 0) (dread : Bool := false) : Except String Expedition := do
  let deck ← (List.range 12).mapM fun i =>
    (instantiateCard "STRIKE_IRONCLAD" 1 (i+1)).elim (.error "missing Strike") .ok
  let p : Player := { playerId := 1, creatureId := 101, characterId := ironcladCharacterId, deck }
  return { currentHp := 160, maxHp := 160, actCount := 3, phase := .room
         , nav := { actMap := {}, currentCoord := ⟨3, 2⟩
                  , runState := { runSeed := 4242, rngSet := RunRngSet.fromNativeSeed 4242
                                , currentActIndex := 1, totalFloors := 19, currentRoom := kind
                                , ascensionLevel := asc, gameMode := if dread then .dread else .standard, players := [p] } } }

private def start (s : Expedition) (id : String) : Except String Expedition :=
  s.startHiveEncounter vanillaEffectEnv id

private def advance (s : Expedition) : Except String Expedition :=
  s.step vanillaEffectEnv (.combatInput .endTurn)

private def choose (s : Expedition) (idx : Nat) : Except String Expedition :=
  s.step vanillaEffectEnv (.combatInput (.endTurnWithChoices [(1, 0, .index idx)]))

private def battle (s : Expedition) : Except String CombatState :=
  s.combat.elim (.error "expected combat") .ok

private def moves (cs : CombatState) : List String :=
  cs.enemies.filterMap fun c => c.monster.map (·.currentMoveId)

private def slots (cs : CombatState) : List String :=
  cs.enemies.filterMap fun c => c.monster.map (·.slotName)

private def enterDominion : Except String Expedition := do
  let base ← room .monster 8 true
  start { base with nav.runState.dominion := some (ModelId.mkDominion "KNOWLEDGE_DEMON_DOMINION") } "TUNNELER_WEAK"

private def answer (s : Expedition) (idx : Nat) : Except String Expedition :=
  s.step vanillaEffectEnv (.combatInput (.answerCardChoice 1 0 (.index idx)))

private def soloDraw : Bool :=
  let (rs, next) := generateActRooms hiveActSpec unlocked (Rng.ofSeed 0)
  rs.normalEncounters ==
    ["THIEVING_HOPPER_WEAK", "BOWLBUGS_WEAK", "LOUSE_PROGENITOR_NORMAL", "SLUMBERING_BEETLE_NORMAL",
     "THE_OBSCURA_NORMAL", "EXOSKELETONS_NORMAL", "MYTES_NORMAL", "SPINY_TOAD_NORMAL", "OVICOPTER_NORMAL",
     "BOWLBUGS_NORMAL", "CHOMPERS_NORMAL", "HUNTER_KILLER_NORMAL", "OVICOPTER_NORMAL", "LOUSE_PROGENITOR_NORMAL"] &&
    rs.eliteEncounters.take 3 == ["DECIMILLIPEDE_ELITE", "INFESTED_PRISMS_ELITE", "ENTOMANCER_ELITE"] &&
    rs.events.take 4 == ["LOST_WISP", "POTION_COURIER", "FAKE_MERCHANT", "SYMBIOTE"] &&
    rs.boss == some "KAISER_CRAB_BOSS" && rs.ancient == some "TEZCATARA" && next.counter == 33

private def unlocks : Bool :=
  let (locked, _) := generateActRooms hiveActSpec {} (Rng.ofSeed 7)
  let (full, _) := generateActRooms hiveActSpec unlocked (Rng.ofSeed 7)
  !locked.events.contains "COLORFUL_PHILOSOPHERS" && full.events.contains "COLORFUL_PHILOSOPHERS" &&
    locked.events.length == 28 && full.events.length == 29 &&
    hiveActSpec.unlockedAncients {} == ["PAEL", "TEZCATARA"] &&
    hiveActSpec.unlockedAncients unlocked == ["OROBAS", "PAEL", "TEZCATARA"] &&
    (List.range 32).any fun i =>
      let (rs, _) := generateActRooms hiveActSpec unlocked (Rng.ofSeed i.toUInt64)
      rs.ancient == some "OROBAS"

private def discovery : Bool :=
  let (random, r) := generateActRooms hiveActSpec unlocked (Rng.ofSeed 0)
  ["THE_INSATIABLE_BOSS", "KNOWLEDGE_DEMON_BOSS", "KAISER_CRAB_BOSS"].zipIdx.all fun (id, i) =>
    let ctx := { unlocked with seenEncounters := unlocked.seenEncounters.take i }
    let (rs, next) := generateActRooms hiveActSpec ctx (Rng.ofSeed 0)
    rs.boss == some id && next == r && rs.normalEncounters == random.normalEncounters &&
      rs.ancient == random.ancient && rs.events == random.events

private def tagAndBlitz : Bool :=
  (List.range 64).all fun i =>
    let (rs, _) := generateActRooms hiveActSpec unlocked (Rng.ofSeed i.toUInt64) true true
    let queue := rs.normalEncounters
    queue.length == 13 && (queue.head?.bind findHiveEncounter).any (·.isWeak) &&
      (queue.zip (queue.drop 1)).all fun (a, b) =>
        match findHiveEncounter a, findHiveEncounter b with
        | some left, some right => !right.isWeak && a != b && !left.sharesTagsWith right
        | _, _ => false

private def allOpenings : Bool :=
  hiveEncounters.all fun spec => Id.run do
    let .ok base := room spec.roomType 9 true | return false
    let .ok s := start base spec.id | return false
    let some cs := s.combat | return false
    let .ok t := (if spec.id == "KNOWLEDGE_DEMON_BOSS" then choose s 0 else advance s) | return false
    let some next := t.combat | return false
    return s.encounter == some (ModelId.mkEncounter spec.id) && cs.roomType == spec.roomType &&
      cs.enemies.all (fun c => spec.possibleMonsters.contains c.modelId.entry) &&
      cs.nicheRng.any (·.counter == cs.enemies.length) && next.roundNumber == 2 &&
      cs.enemies.all fun c => ((next.findCreature c.id).bind (·.monster)).any (fun m => !m.stateLog.isEmpty)

private def workers : Bool :=
  (List.range 48).all fun seed => Id.run do
    let rng := Rng.ofSeed seed.toUInt64
    let .ok (bugs, normal) := generateHiveEncounterMembers "BOWLBUGS_NORMAL" rng | return false
    let .ok (pair, weak) := generateHiveEncounterMembers "BOWLBUGS_WEAK" rng | return false
    let [rock, x, y] := bugs.map (·.entry) | return false
    let [other, z] := pair.map (·.entry) | return false
    let (i, r) := rng.nextInt 3
    let (j, _) := r.nextInt 2
    let source := ["BOWLBUG_EGG", "BOWLBUG_SILK", "BOWLBUG_NECTAR"]
    return normal.counter == 2 && weak.counter == 1 && rock == "BOWLBUG_ROCK" && other == rock &&
      source[i]? == some x && (source.eraseIdx i)[j]? == some y && x != y &&
      ["BOWLBUG_EGG", "BOWLBUG_NECTAR"][(rng.nextInt 2).1]? == some z &&
      bugs.map (·.slotName) == ["first", "middle", "last"] && pair.map (·.slotName) == ["odd", "even"]

private def slumbering : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok cs := start base "SLUMBERING_BEETLE_NORMAL" >>= battle | return false
  return cs.enemies.map (·.modelId.entry) == ["BOWLBUG_ROCK", "BOWLBUG_SILK", "SLUMBERING_BEETLE"] &&
    slots cs == ["first", "second", "third"] && moves cs == ["HEADBUTT_MOVE", "TOXIC_SPIT_MOVE", "SNORE_MOVE"] &&
    cs.enemies.map (·.maxHp) == [46, 43, 89]

private def performed (cs : CombatState) : List String :=
  cs.enemies.filterMap fun c => c.monster.bind (·.stateLog.head?)

private def pairs : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok s := start base "CHOMPERS_NORMAL" | return false
  let .ok cs := advance s >>= battle | return false
  let .ok mytes := start base "MYTES_NORMAL" >>= advance >>= battle | return false
  return cs.enemies.map (·.maxHp) == [63, 66] && performed cs == ["CLAMP_MOVE", "SCREECH_MOVE"] &&
    slots mytes == ["first", "second"] && performed mytes == ["TOXIC_MOVE", "SUCK_MOVE"] &&
    mytes.monsterAiRng.any (·.counter == 0)

private def exoskeletons : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok weakRoom := start base "EXOSKELETONS_WEAK" | return false
  let .ok normalRoom := start base "EXOSKELETONS_NORMAL" | return false
  let .ok weakOpening := battle weakRoom | return false
  let .ok normalOpening := battle normalRoom | return false
  let .ok weak := advance weakRoom >>= battle | return false
  let .ok normal := advance normalRoom >>= battle | return false
  let planned := fun (cs : CombatState) => cs.enemies.filterMap fun c => c.monster.map (·.nextMoveId)
  -- Only slot four opens on RAND. Next turn both Skitters and Enrage lead to RAND.
  return weakOpening.monsterAiRng.any (·.counter == 0) &&
    normalOpening.monsterAiRng.any (·.counter == 1) &&
    planned weakOpening == ["SKITTER_MOVE", "MANDIBLES_MOVE", "ENRAGE_MOVE"] &&
    planned normalOpening == planned weakOpening ++ ["SKITTER_MOVE"] &&
    moves weak == planned weakOpening && moves normal == planned normalOpening &&
    weak.monsterAiRng.any (·.counter == 2) && normal.monsterAiRng.any (·.counter == 4) &&
    normal.enemies.map (·.maxHp) == [26, 29, 28, 27]

private def segments : Bool := Id.run do
  let .ok base := room .elite 9 | return false
  let .ok cs := start base "DECIMILLIPEDE_ELITE" >>= battle | return false
  let .ok (group, r) := generateHiveEncounterMembers "DECIMILLIPEDE_ELITE" (Rng.ofSeed 1) | return false
  return slots cs == ["segment1", "segment2", "segment3"] && cs.enemies.map (·.maxHp) == [46, 50, 52] &&
    moves cs == ["BULK_MOVE", "CONSTRICT_MOVE", "WRITHE_MOVE"] && r.counter == 1 &&
    group.filterMap (·.openingMove) == ["CONSTRICT_MOVE", "WRITHE_MOVE", "BULK_MOVE"] &&
    cs.monsterAiRng.any (·.counter == 0)

private def summoned : Bool := Id.run do
  let .ok base := room .monster 9 | return false
  let .ok s := start base "OVICOPTER_NORMAL" | return false
  let some initial := s.combat | return false
  let .ok t := advance s | return false
  let some laid := t.combat | return false
  let .ok hatched := advance t >>= battle | return false
  let .ok illusion := start base "THE_OBSCURA_NORMAL" >>= advance >>= battle | return false
  let eggs := laid.enemies.take 3
  return slots initial == ["ovicopter"] && slots laid == ["egg3", "egg4", "egg5", "ovicopter"] &&
    (eggs.map (·.maxHp)).eraseDups.length == 3 && eggs.all (fun c => 15 ≤ c.maxHp && c.maxHp ≤ 19) &&
    laid.nicheRng.any (·.counter == 4) && laid.rng == initial.rng && hatched.nicheRng.any (·.counter == 7) &&
    slots illusion == ["illusion", "obscura"] && illusion.nicheRng.any (·.counter == 2) &&
    !(advance { s with battle := s.battle.map fun (d : Sts2Model.Combat.Driver) => { d with combat := { initial with nicheRng := none } } }).isOk &&
    !(advance { t with battle := t.battle.map fun (d : Sts2Model.Combat.Driver) => { d with combat := { laid with nicheRng := none } } }).isOk

private def bosses : Bool := Id.run do
  let .ok plain := room .boss | return false
  let .ok dread := room .boss 10 true | return false
  let .ok standard := room .boss 10 | return false
  let .ok crab := start dread "KAISER_CRAB_BOSS" >>= battle | return false
  let .ok normal := start plain "THE_INSATIABLE_BOSS" >>= battle | return false
  let .ok tough := start dread "THE_INSATIABLE_BOSS" >>= battle | return false
  let .ok liquid := start standard "THE_INSATIABLE_BOSS" >>= advance >>= battle | return false
  let .ok faster := start dread "THE_INSATIABLE_BOSS" >>= advance >>= battle | return false
  let sandpit := fun (cs : CombatState) => cs.enemies.map (·.getPowerAmount (.mkPower "SANDPIT_POWER"))
  return slots crab == ["crusher", "rocket"] && moves crab == ["THRASH_MOVE", "CALCULATING_MOVE"] &&
    crab.enemies.map (·.maxHp) == [219, 209] && crab.enemies.all (·.hasPower (ModelId.mkPower "PLATING_POWER")) &&
    normal.enemies.map (·.maxHp) == [321] && tough.enemies.map (·.maxHp) == [361] &&
    sandpit liquid == [4] && sandpit faster == [3] && moves faster == ["LIQUIFY_GROUND_MOVE"] &&
    faster.enemies.filterMap (fun c => c.monster.map (·.nextMoveId)) == ["THRASH_MOVE"]

private def hand (cs : CombatState) : Option (Nat × Nat) := do
  let pc ← (cs.findPlayer 1).bind (·.combatState)
  return (pc.energy, pc.piles.hand.length)

private def curse : Bool := Id.run do
  let .ok base := room .boss 9 true | return false
  let .ok opened := start base "KNOWLEDGE_DEMON_BOSS" | return false
  let .ok rot := choose opened 1 >>= battle | return false
  let .ok damage := choose opened 0 >>= battle | return false
  let .ok paused := advance opened | return false
  let some d := paused.battle | return false
  let decision := CombatDecision.project d vanillaEffectEnv 1
  let [q] := decision.choices | return false
  let .ok chosen := answer paused 1 | return false
  let .ok disintegrated := answer paused 0 | return false
  let extra := opened.step vanillaEffectEnv (.combatInput (.endTurnWithChoices [(1,0,.index 0), (1,1,.index 1)]))
  let missing := opened.step { vanillaEffectEnv with cardFactory := fun _ _ _ => none }
    (.combatInput (.endTurnWithChoices [(1, 0, .index 0)]))
  let .error msg := missing | return false
  return msg == "unknown choice card: DISINTEGRATION" &&
    d.combat.currentSide == .enemy && d.combat.roundNumber == 1 &&
    d.combat.enemies.any (fun c => c.monster.any (·.escalation == 0)) &&
    decision.actions.isEmpty && q.chooser == 1 && q.choiceId == 0 && q.indexed && !q.canSkip &&
    q.minimum == 1 && q.maximum == 1 && q.cards.map (·.modelId.entry) == ["DISINTEGRATION", "MIND_ROT"] &&
    d.sync.getChoiceId 1 == 1 && d.sync.recordedChoices.isEmpty &&
    !(advance paused).isOk && !(answer paused 2).isOk &&
    !(paused.step vanillaEffectEnv (.combatInput (.answerCardChoice 1 0 .skipped))).isOk &&
    !(choose opened 2).isOk && !extra.isOk &&
    chosen.combat == some rot && disintegrated.combat == some damage && chosen.pendingCard.isNone &&
    chosen.choiceSync.recordedChoices == [(1, 0, .index 1)] && chosen.choiceSync.getChoiceId 1 == 1 &&
    rot.roundNumber == 2 && rot.currentSide == .player &&
    rot.enemies.any (fun c => c.monster.any (·.escalation == 1)) &&
    (damage.findCreature 101).any (fun c => c.getPowerAmount (ModelId.mkPower "DISINTEGRATION_POWER") == 8) &&
    (rot.findCreature 101).any (·.hasPower (ModelId.mkPower "MIND_ROT_POWER")) &&
    hand damage == some (3, 5) && hand rot == some (3, 4)

private def amnesia : Bool := Id.run do
  let .ok s := enterDominion | return false
  let some pending := s.pendingCard | return false
  let .choosePower offers := pending.action | return false
  let .ok t := answer s 1 | return false
  let some cs := t.combat | return false
  let .ok next := advance t >>= battle | return false
  let some pc := (cs.findPlayer 1).bind (·.combatState) | return false
  return pc.piles.allCards.length == 12 && pc.piles.allCards.all (·.modelId.entry == "STRIKE_IRONCLAD") &&
    offers.map (·.1.modelId.entry) == ["SLOTH", "AMNESIA"] && !(answer s 2).isOk &&
    !(s.step vanillaEffectEnv (.combatInput (.answerCardChoice 1 0 .skipped))).isOk &&
    hand cs == some (2, 3) && hand next == some (3, 5) &&
    (cs.findCreature 101).any (·.hasPower (ModelId.mkPower "AMNESIA_POWER")) &&
    (next.findCreature 101).any (fun c => !c.hasPower (ModelId.mkPower "AMNESIA_POWER"))

private def sloth : Bool := Id.run do
  let .ok s := enterDominion >>= (answer · 0) | return false
  let some cs := s.combat | return false
  let some pc := (cs.findPlayer 1).bind (·.combatState) | return false
  let some enemy := cs.enemies.head? | return false
  let mut t := s
  for card in pc.piles.hand.take 3 do
    let .ok next := t.step vanillaEffectEnv (.combatInput (.playCard card.instanceId (some enemy.id))) | return false
    t := next
  let some played := t.combat | return false
  let some hero := played.findCreature 101 | return false
  let some power := hero.getPower (ModelId.mkPower "SLOTH_POWER") | return false
  return hand cs == some (3, 5) && hand played == some (0, 2) && power.amount == 3 &&
    power.internalData.getNatD InternalKey.slothCardsPlayed 0 == 3 && t.pendingCard.isNone

/-- EncounterModel.cs:384: a sole escaped Hopper leaves no gold draw.
    Verify ties-to-even independently on a split spawn after Poverty. -/
private def hopperEscape : Bool := Id.run do
  let .ok base := room .monster | return false
  let .ok pools := ironcladPoolData.rewardPools {} | return false
  let initial := { base with
    standardRewardPools := some pools
    nav.playerRngs := [(1, { rewards := some (Rng.ofSeed 0) })] }
  let .ok opened := start initial "THIEVING_HOPPER_WEAK" | return false
  let mut s := opened
  for _ in [:5] do
    if s.phase == .rewards then break
    let .ok next := advance s | return false
    s := next
  let [.independent (.rolledCards cards) .pending] := s.rewards | return false
  return s.phase == .rewards && cards.length == 3 && (s.nav.rngsFor 1).rewards.any (·.counter == 10) &&
    escapeGoldRange 1 3 false == (8, 7) && escapeGoldRange 1 1 true == (4, 4)

private def rejectInvalid : Bool := Id.run do
  let .ok base := room .monster | return false
  let id := "BOWLBUGS_WEAK"
  return !(start base "UNKNOWN").isOk && !(start base "ENTOMANCER_ELITE").isOk &&
    !(start { base with nav.runState.currentActIndex := 0 } id).isOk &&
    !(start { base with nav.runState.dominion := some (ModelId.mkDominion "UNKNOWN") } id).isOk &&
    !(base.startHiveEncounter { vanillaEffectEnv with monsterBlueprint := fun _ => none } id).isOk

def allHiveWave3B3Tests : List (String × Bool) :=
  [ ("hive_room_draw_and_refill", soloDraw)
  , ("hive_event_and_ancient_epochs", unlocks)
  , ("hive_boss_discovery_order", discovery)
  , ("hive_blitz_tags_and_multiplayer", tagAndBlitz)
  , ("hive_twenty_enemy_openings", allOpenings)
  , ("hive_worker_draw_without_replacement", workers)
  , ("hive_slumbering_beetle_formation", slumbering)
  , ("hive_chomper_and_myte_openers", pairs)
  , ("hive_exoskeleton_fourth_slot_rng", exoskeletons)
  , ("hive_segment_rotation_and_hp", segments)
  , ("hive_summon_niche_and_slots", summoned)
  , ("hive_dread_boss_entry", bosses)
  , ("hive_hopper_escape_omits_gold", hopperEscape)
  , ("hive_knowledge_blocking_choice", curse)
  , ("hive_dominion_amnesia_hand_and_expiry", amnesia)
  , ("hive_dominion_sloth_plays", sloth)
  , ("hive_invalid_room_and_monster", rejectInvalid) ]

end Sts2Tests.HiveWave3B3Tests
