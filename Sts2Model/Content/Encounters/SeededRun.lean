import Sts2Model.Mechanics.Dread
import Sts2Model.Content.Registry
import Sts2Model.Content.Encounters.Underdocks
import Sts2Model.Content.Encounters.Hive
import Sts2Model.Content.Encounters.Glory
import Sts2Model.Content.Encounters.StandardMaps
import Sts2Model.Run.Party
import Sts2Model.Content.Encounters.Ancients

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

structure SeededAct where
  id : String
  rooms : ActRoomSet
  deriving Repr, DecidableEq

structure SeededPlayer where
  player : Player
  startingHp : Nat
  rngs : PlayerRngSet
  personalBag : RelicGrabBag
  unlocks : CharacterNativeUnlocks
  deriving Repr, DecidableEq

/-- After RunManager.GenerateRooms, before AfterActEntered or map generation.
    Party order is the native RNG slot order. -/
structure SeededRun where
  stringSeed : String
  profile : RunConfig
  rngSet : RunRngSet
  party : List SeededPlayer
  nextInstanceId : CardInstanceId
  sharedBag : RelicGrabBag
  first : SeededAct
  second : SeededAct
  third : SeededAct
  deriving Repr, DecidableEq

private def fullUnlocks : CharacterNativeUnlocks :=
  { rewards := ⟨true, true, true, true, true, true⟩
    colorless := ⟨true, true, true, true, true⟩
    relics := ⟨true, true, true, true, true, true, true⟩ }

private def fullActUnlocks : ActUnlockContext :=
  { revealedEpochs := ["UNDERDOCKS_EPOCH", "NEOW_EPOCH", "OROBAS_EPOCH", "DARV_EPOCH",
                       "EVENT1_EPOCH", "EVENT2_EPOCH", "EVENT3_EPOCH"]
    seenEncounters := [overgrowthActSpec, underdocksActSpec, hiveActSpec, gloryActSpec].flatMap (·.bossDiscoveryOrder) }

/-- Character card epochs are 2/5/7, potions 4, and relics 3/6. Shared pools
    have their own independent gates (Models.{Card,Potion,Relic}Pools). -/
private def recordedUnlocks (character : String) (epochs : List String) : CharacterNativeUnlocks :=
  let has := fun (group : String) (n : Nat) => epochs.contains s!"{group}{n}_EPOCH"
  let hero := has character
  let colorless := has "COLORLESS"
  let relic := has "RELIC"
  { rewards := ⟨hero 2, hero 4, hero 5, hero 7, has "POTION" 1, has "POTION" 2⟩
    colorless := ⟨colorless 1, colorless 2, colorless 3, colorless 4, colorless 5⟩
    relics := ⟨relic 1, relic 2, relic 3, relic 4, relic 5, hero 3, hero 6⟩ }

/-- RunManager.cs:808–817. Both subset sizes are drawn before generating any rooms.
    The second draw still consumes NextInt(1) when the first took the whole pool. -/
def allocateSharedAncients (shared : List String) (rng : Rng) : List String × List String × Rng :=
  let (shuffled, rng) := Rng.unstableShuffle shared rng
  let (n, rng) := rng.nextInt (shuffled.length + 1)
  let remaining := shuffled.drop n
  let (m, rng) := rng.nextInt (remaining.length + 1)
  (shuffled.take n, remaining.take m, rng)

private def drawAct (profile : RunConfig) (multiplayer : Bool) (unlock : ActUnlockContext)
    (act : ActRosterSpec) (shared : List String) (rng : Rng) : SeededAct × Rng :=
  let (rooms, rng) := generateActRooms act { unlock with sharedAncientSubset := shared } rng multiplayer
    (isBlitz := profile.mode == .blitz) (isDoubleBoss := act.actIndex == 2 && profile.has .doubleBoss)
    (applyDiscovery := profile.mode == .standard)
  (⟨act.actId, rooms⟩, rng)

/-- StartRunLobby.cs:544–548,877 and SeedHelper.cs:36–43. The lobby's act_selection
    stream is independent of UpFront. The two later acts have no alternatives. -/
private def prepareRun (seed : String) (profile : RunConfig) (characters : List String)
    (acts : ActUnlockContext) (unlocks : CharacterNativeUnlocks) (recorded : Bool) : Except String SeededRun := do
  profile.validate
  -- NDailyRunScreen.cs:462–476 always selects two positive and one negative modifier.
  if profile.mode == .daily then throw "Daily startup requires daily modifiers"
  let count := characters.length
  unless 1 ≤ count && count ≤ 4 do throw "expected 1–4 characters in slot order"
  let multiplayer : Bool := count > 1
  let text := seed.trimAscii.toString
  if text.isEmpty || !text.toList.all (·.toNat < 128) then throw "expected a nonempty ASCII seed"
  let stringSeed := text.toUpper.replace "O" "0" |>.replace "I" "1"
  let seed64 := xxh64String stringSeed
  let selection := Rng.ofSeed (seed64 + xxh64String "act_selection")
  let (firstSpec, _) := selectFirstAct acts [overgrowthActSpec.actId, underdocksActSpec.actId]
    selection multiplayer
  let streams := RunRngSet.fromNativeSeed seed64
  let (sharedBag, initial) ← initializeSharedRelicBag unlocks.relics streams.upfront
  let mut upfront := initial
  let mut nextInstanceId := 1
  let mut seats : Array SeededPlayer := #[]
  for character in characters do
    let some data := lookupCharacterPoolData character.toUpper | throw s!"unknown character: {character}"
    let slot := seats.size
    let creatureId := if recorded then slot else slot + 101
    let some (player, nextId) := data.toTemplate.mkStarterPlayer vanillaEffectEnv (slot + 1) creatureId nextInstanceId
      | throw s!"cannot instantiate {data.label} starter deck"
    let player := if recorded then { player with unlockedEpochIds := some acts.revealedEpochs } else player
    if recorded && !(unlockedClassIds player).contains player.characterId then
      throw s!"locked character: {character}"
    let (personalBag, next) ← data.initializePersonalRelicBag unlocks.relics upfront
    seats := seats.push ({ player, startingHp := data.startingHp, personalBag, unlocks
                           rngs := PlayerRngSet.fromNativeSeed seed64 slot } : SeededPlayer)
    upfront := next
    nextInstanceId := nextId
  -- RunManager.cs:592–595: after creating all starter decks, in player order.
  let tightBelt := profile.has .tightBelt
  let bane := profile.has .ascendersBane
  if tightBelt || bane then
    seats := seats.mapIdx fun i seat =>
      let p := seat.player
      let potions := if tightBelt then p.potions.dropLast else p.potions
      let deck := if bane then p.deck ++ [Mechanics.mkAscendersBane (nextInstanceId + i) p.playerId] else p.deck
      { seat with player := { p with potions, deck } }
    if bane then nextInstanceId := nextInstanceId + seats.size
  let shared := if acts.revealedEpochs.contains "DARV_EPOCH" then ["DARV"] else []
  let (secondShared, thirdShared, rng) := allocateSharedAncients shared upfront
  let draw := drawAct profile multiplayer acts
  let (first, rng) := draw firstSpec [] rng
  let (second, rng) := draw hiveActSpec secondShared rng
  let (third, rng) := draw gloryActSpec thirdShared rng
  return { stringSeed, profile, rngSet := { streams with upfront := rng }, party := seats.toList
           nextInstanceId, sharedBag, first, second, third }

/-- Seeded starts assume all unlocks and discoveries. -/
def prepareSeededRun (seed : String) (profile : RunConfig) (characters : List String) :
    Except String SeededRun :=
  prepareRun seed profile characters fullActUnlocks fullUnlocks false

/-- Solo run with the account inputs in SerializableUnlockState. Unlike
    encounter history, Progress.DiscoveredActs isn't serialized there. An act-specific
    encounter witnesses an earlier visit (ProgressSaveManager.cs:220–232); absence
    cannot distinguish a forced first Underdocks from normal act selection. -/
def prepareRecordedRun (seed character : String) (epochs seen : List String) (runs : Nat)
    (profile : RunConfig) : Except String SeededRun := do
  if runs == 0 then throw "first-run tutorial odds and rewards are unsupported"
  unless epochs.contains "NEOW_EPOCH" do throw "recorded startup requires Neow"
  let acts : ActUnlockContext := { revealedEpochs := epochs, seenEncounters := seen, numberOfRuns := runs }
  if isUnderdocksUnlocked acts && !underdocksActSpec.encounters.any (fun e => seen.contains e.id) then
    throw "Underdocks unlocked but act discovery is unknown"
  let id := character.toUpper
  prepareRun seed profile [id] acts (recordedUnlocks id epochs) true

private def navigationRngs (seeded : PlayerRngSet) : PlayerRunRngs :=
  { rewards := some seeded.rewards, shops := some seeded.shops, transformations := some seeded.transformations
    nonCombatGeneration := some seeded.nonCombatGeneration }

private def SeededRun.initialState (run : SeededRun) (index : Nat) : Except String RunState := do
  let first :: _ := run.party | throw "missing starting player"
  return { runSeed := run.rngSet.seed, rngSet := run.rngSet, players := run.party.map (·.player)
           currentActIndex := index, gameMode := run.profile.mode, ascensionLevel := run.profile.ascension
           gold := first.player.gold }

private def SeededRun.initialNavigation (run : SeededRun) (state : RunState) (map : ActMap) : RunNavigationState :=
  { runState := state, actMap := map, currentCoord := map.startPoint, grabBag := run.sharedBag
    rarityOdds.isScarcity := run.profile.has .scarcity
    playerRngs := run.party.map fun seat => (seat.player.playerId, navigationRngs seat.rngs) }

private def SeededPlayer.progress (seat : SeededPlayer) (multiplayer : Bool) : Except String ExpeditionProgress := do
  let id := seat.player.characterId.entry
  let some data := lookupCharacterPoolData id | throw s!"unknown character: {id}"
  let pools ← data.partyPoolSpec seat.unlocks multiplayer
  return { currentHp := seat.startingHp, maxHp := seat.startingHp, personalRelicBag := some seat.personalBag
           nativeCharacterPools := some pools, standardRewardPools := some pools.combatRewardPools }

/-- Resolved solo map. Dread requires `begin` to attach the act's dominion. -/
def SeededRun.toExpedition (run : SeededRun) (map : ActMap) : Except String Expedition := do
  run.profile.validate
  unless run.profile.mode == .standard do throw "resolved expedition requires Standard mode"
  let [seat] := run.party | throw "expedition requires a single player"
  let state ← run.initialState 0
  return { toExpeditionProgress := ← seat.progress false, nav := run.initialNavigation state map
           actCount := 3, nextInstanceId := run.nextInstanceId }

/-- Generated map and independent RNGs after applying the run's map hooks. -/
structure SeededMap where
  act : SeededAct
  nav : RunNavigationState
  mapRng : Rng
  spoilsRng : Option Rng

/-- Preview and live act changes use the same quotas, per-act stream and hook order.
    BlitzActMap is not a StandardActMap (RunManager.cs:883–893). -/
private def generateActMap (state : RunState) (act : SeededAct) (navigation : ActMap → RunNavigationState) :
    Except String SeededMap := do
  state.config.validate
  unless state.gameMode == .standard || state.isDread do throw s!"unsupported {state.gameMode.name} map"
  let index := state.currentActIndex
  let spec ← standardMapSpec act.id index
  let moreElites := state.config.has .swarmingElites
  let raw ← StandardMap.generateRaw state.rngSet.seed index spec (state.players.length > 1) moreElites
    act.rooms.secondBoss.isSome
  let (m, mapRng) ← StandardMap.finish raw false
  let nav := navigation m
  let (nav, spoilsRng) ← nav.applyGeneratedMapHooks vanillaRunRelicRegistry spec moreElites
  return { act, nav, mapRng, spoilsRng }

/-- Preview any act from the immutable post-draw snapshot, consuming no rooms. -/
def SeededRun.generateMap (run : SeededRun) (index : Nat) : Except String SeededMap := do
  let some act := [run.first, run.second, run.third][index]? | throw "map act index must be 0, 1 or 2"
  let state ← run.initialState index
  generateActMap state act (run.initialNavigation state)

/-- EncounterModel.GetDominion overrides. Two of the native encounter IDs
    have a THE_ prefix absent from their associated dominion IDs. -/
def bossDominion (boss : String) : Except String ModelId := do
  let id ← match boss with
    | "THE_KIN_BOSS" => pure "KIN_DOMINION"
    | "THE_INSATIABLE_BOSS" => pure "INSATIABLE_DOMINION"
    | "AEONGLASS_BOSS" => pure "AEONGLASS_DOMINION"
    | "CEREMONIAL_BEAST_BOSS" => pure "CEREMONIAL_BEAST_DOMINION"
    | "KAISER_CRAB_BOSS" => pure "KAISER_CRAB_DOMINION"
    | "KNOWLEDGE_DEMON_BOSS" => pure "KNOWLEDGE_DEMON_DOMINION"
    | "LAGAVULIN_MATRIARCH_BOSS" => pure "LAGAVULIN_MATRIARCH_DOMINION"
    | "QUEEN_BOSS" => pure "QUEEN_DOMINION"
    | "SOUL_FYSH_BOSS" => pure "SOUL_FYSH_DOMINION"
    | "TEST_SUBJECT_BOSS" => pure "TEST_SUBJECT_DOMINION"
    | "VANTOM_BOSS" => pure "VANTOM_DOMINION"
    | "WATERFALL_GIANT_BOSS" => pure "WATERFALL_GIANT_DOMINION"
    | _ => throw s!"missing dominion for boss: {boss}"
  return ModelId.mkDominion id

theorem allActBosses_haveDominions :
    [overgrowthActSpec,underdocksActSpec,hiveActSpec,gloryActSpec].all (fun act =>
      act.bossEncounters.all fun e => (bossDominion e.id).toOption.isSome) = true := by decide

/-- DreadRunModel.cs:17–35: the dominion precedes room entry. Only subsequent
    acts add a curse, via the ordinary permanent deck hooks rather than AddInternal. -/
private def enterAct (run : PartyRun) : Except String PartyRun := do
  let rs := run.nav.runState
  let mut cur := run
  if rs.isDread then
    let some boss := run.rooms.boss | throw "act has no boss"
    let dominion ← bossDominion (run.rooms.secondBoss.getD boss)
    cur := { cur with nav.runState.dominion := some dominion }
  if rs.currentActIndex == 0 then
    return ← cur.enter vanillaEffectEnv cur.nav.actMap.startPoint Expedition.enterNativeAncient
  if rs.isDread then
    for i in [:run.seats.length] do
      let s ← cur.atSeat i
      let [p] := s.nav.runState.players | throw "missing curse recipient"
      let deck : DeckAcquisition := ⟨p, p.gold, s.currentHp, s.maxHp, cur.nextInstanceId⟩
      let curse := Mechanics.mkAscendersBane cur.nextInstanceId p.playerId
      let added ← deck.add vanillaRunRelicRegistry vanillaEffectEnv.upgradeSpec curse
      cur ← cur.updateSeat i { s with
        nav.runState.players := [added.owner], nav.runState.gold := added.gold
        currentHp := added.hp, maxHp := added.maxHp, nextInstanceId := added.nextId }
  return cur

/-- RunManager.EnterAct enters Neow before AfterActEntered. Later acts open
    on the map and the party must vote to enter the ancient. -/
def SeededRun.begin (run : SeededRun) : Except String PartyRun := do
  let map ← run.generateMap 0
  let multiplayer := decide (run.party.length > 1)
  let seats ← run.party.mapM fun seat => do
    pure ({ progress := ← seat.progress multiplayer, rarityOdds := map.nav.rarityOdds } : PartySeat)
  let stream := fun label => Rng.ofSeed (run.rngSet.seed + xxh64String label)
  let party : PartyRun :=
    { nav := map.nav, seats, rooms := run.first.rooms, actId := run.first.id
      remainingActs := [(run.second.id,run.second.rooms),(run.third.id,run.third.rooms)]
      nextInstanceId := run.nextInstanceId, mapSelection := stream "map_point_selection"
      eventSelection := stream "event_synchronizer" }
  enterAct party

/-- Consume the already allocated next act without drawing new room queues or bags. -/
def advancePartyAct (run : PartyRun) : Except String PartyRun := do
  unless run.allAt .nextAct do throw "party has not finished the current act"
  let (id, rooms) :: rest := run.remainingActs | throw "no further acts"
  let state := { run.nav.runState with
    currentActIndex := run.nav.runState.currentActIndex + 1, currentActAncient := none, currentRoom := .map }
  let map ← generateActMap state ⟨id, rooms⟩ fun m =>
    { run.nav with runState := state, actMap := m, currentCoord := m.startPoint, visited := []
                   markedCombats := [], unknownOdds := run.nav.unknownOdds.resetToBase }
  let seats := run.seats.map fun seat => { seat with progress.phase := .map }
  enterAct { run with
    nav := map.nav, seats, rooms, actId := id, remainingActs := rest
    previousRoom := none, encounter := none, eventEnemies := none }

def travelParty (run : PartyRun) (votes : List MapCoord) : Except String PartyRun := do
  let (coord, next) ← run.resolveMapVote vanillaRunRelicRegistry votes
  let entered ← next.enter vanillaEffectEnv coord Expedition.enterNativeAncient
  if let some id := entered.encounter then
    let some act := [overgrowthActSpec,underdocksActSpec,hiveActSpec,gloryActSpec].find? (·.actId == run.actId)
      | throw s!"unknown act: {run.actId}"
    unless act.encounters.any (fun e => e.id == id && e.roomType == entered.nav.runState.currentRoom) do
      throw s!"invalid encounter for {run.actId}: {id}"
  return entered

end Sts2Model.Content
