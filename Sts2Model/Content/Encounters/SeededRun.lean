import Sts2Model.Mechanics.Dread
import Sts2Model.Content.Registry
import Sts2Model.Content.Encounters.Underdocks
import Sts2Model.Content.Encounters.Hive
import Sts2Model.Content.Encounters.Glory
import Sts2Model.Content.Encounters.StandardMaps
import Sts2Model.Run.Party
import Sts2Model.Content.Encounters.Ancients
import Sts2Model.Content.Modifiers.Daily
import Sts2Model.Content.Modifiers.Pools
import Sts2Model.Content.Encounters.ModeMaps
import Sts2Model.Content.Encounters.Tutorial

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
  tutorial : TutorialTable := {}
  deriving Repr, DecidableEq

/-- After RunManager.GenerateRooms, before AfterActEntered or map generation.
    Party order is the native RNG slot order. -/
structure SeededRun where
  stringSeed : String
  profile : RunConfig
  rules : RunRules
  wongoPoints : Nat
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

private def drawAct (profile : RunConfig) (multiplayer custom : Bool) (unlock : ActUnlockContext)
    (act : ActRosterSpec) (shared : List String) (rng : Rng) : SeededAct × Rng :=
  let (rooms, rng) := generateActRooms act { unlock with sharedAncientSubset := shared } rng multiplayer
    (isBlitz := profile.mode == .blitz) (isDoubleBoss := act.actIndex == 2 && profile.has .doubleBoss)
    (applyDiscovery := profile.mode == .standard && !custom)
  (⟨act.actId, rooms⟩, rng)

/-- Public lobby inputs, before any act, card or RNG has been drawn. A daily
    run has no caller-selected character, seed, modifiers or ascension. -/
inductive RunRequest where
  | seeded (seed : String) (profile : RunConfig) (characters : List String)
      (custom : Option (List ModifierSelection) := none)
  | daily (date : DailyDate) (seats : Nat := 1)
  deriving Repr, DecidableEq

structure RunAccount where
  unlocks : ActUnlockContext
  discoveredActs : Option (List String) := none
  wongoPoints : Nat := 0
  maxDailyAscension : Nat := 10
  deriving Repr, DecidableEq

private def startingGrant (m : ModifierSelection) : Option (String × StartingGrant) := do
  let gift ← match m.id.entry with
    | "DRAFT" => some StartingGrant.draft
    | "SEALED_DECK" => some .sealedDeck
    | "INSANITY" => some (.randomCards 30 1 false true)
    | "SPECIALIZED" => some (.randomCards 1 5 false false)
    | "ALL_STAR" => some (.randomCards 5 1 true false)
    | _ => none
  return (m.id.entry, gift)

private def compileRules (cfg : RunConfig) (acts : ActUnlockContext) (custom : Bool)
    (selections : List ModifierSelection) : RunRules :=
  let has := fun key => selections.any (·.id == ModelId.mkModifier key)
  let replacement := selections.any (fun m => deckReplacementModifiers.contains m.id)
  let grants := selections.filterMap startingGrant
  { selections, custom, firstRun := acts.numberOfRuns == 0
    startedWithNeow := acts.revealedEpochs.contains "NEOW_EPOCH"
    startingGrants := if cfg.mode == .blitz then ("BLITZ", .blitz) :: grants else grants
    removeAfterReplacement := if replacement then some (ModelId.mkRelic "PANDORAS_BOX") else none
    freeTravel := has "FLIGHT", deadlyEvents := has "DEADLY_EVENTS", bigGameHunter := has "BIG_GAME_HUNTER"
    cursedRun := has "CURSED_RUN", midas := has "MIDAS", nightTerrors := has "NIGHT_TERRORS"
    vintage := has "VINTAGE", terminal := has "TERMINAL" }

private def discoveredFor (profile : Option RunAccount) (multi : Bool) : Except String (List String) := do
  let all := [overgrowthActSpec.actId, underdocksActSpec.actId]
  let some account := profile | return all
  if let some ids := account.discoveredActs then return ids
  -- A recording omits Progress.DiscoveredActs. An act-specific encounter
  -- witnesses a previous visit. Absence does not distinguish a forced visit.
  if !multi && isUnderdocksUnlocked account.unlocks &&
      !underdocksActSpec.encounters.any (fun e => account.unlocks.seenEncounters.contains e.id) then
    throw "Underdocks unlocked but act discovery is unknown"
  return all

private def canonicalSeed (seed : String) : String :=
  seed.toUpper.replace "O" "0" |>.replace "I" "1" |>.trimAscii.toString

private def prepareRun (seed : String) (profile : RunConfig) (characters : List String)
    (acts : ActUnlockContext) (rules : RunRules) (discovered : List String) (recorded : Bool)
    (firstCreature : CreatureId) (wongoPoints : Nat) : Except String SeededRun := do
  profile.validate
  let count := characters.length
  unless 1 ≤ count && count ≤ 4 do throw "expected 1–4 characters in slot order"
  let multiplayer : Bool := count > 1
  if seed.trimAscii.isEmpty || !seed.toList.all (·.toNat < 128) then throw "expected a nonempty ASCII seed"
  let stringSeed := seed
  let seed64 := xxh64String stringSeed
  let selection := Rng.ofSeed (seed64 + xxh64String "act_selection")
  let (firstSpec, _) := selectFirstAct acts discovered
    selection multiplayer
  let streams := RunRngSet.fromNativeSeed seed64
  let unlocksFor := fun id => if recorded then recordedUnlocks id acts.revealedEpochs else fullUnlocks
  let (sharedBag, initial) ← initializeSharedRelicBag (unlocksFor "").relics streams.upfront
  let mut upfront := initial
  let mut nextInstanceId := 1
  let mut seats : Array SeededPlayer := #[]
  for character in characters do
    let some data := lookupCharacterPoolData character.toUpper | throw s!"unknown character: {character}"
    let slot := seats.size
    let creatureId := firstCreature + slot
    let some (player, nextId) := data.toTemplate.mkStarterPlayer vanillaEffectEnv (slot + 1) creatureId nextInstanceId
      | throw s!"cannot instantiate {data.label} starter deck"
    let player := if recorded then { player with unlockedEpochIds := some acts.revealedEpochs } else player
    if recorded && profile.mode != .daily && !(unlockedClassIds player).contains player.characterId then
      throw s!"locked character: {character}"
    let unlocks := unlocksFor player.characterId.entry
    let (personalBag, next) ← data.initializePersonalRelicBag unlocks.relics upfront
    let tutorial := tutorialRewards acts.numberOfRuns acts.revealedEpochs player.characterId
    seats := seats.push ({ player, startingHp := data.startingHp, personalBag, unlocks, tutorial
                           rngs := PlayerRngSet.fromNativeSeed seed64 slot } : SeededPlayer)
    upfront := next
    nextInstanceId := nextId
  -- Complete every shuffle first. Deck.Clear precedes Ascension's AddInternal.
  let sharedBag := applyModifierRelicRemovals rules.selections sharedBag
  if !rules.selections.isEmpty then
    let copies := if rules.selections.any (·.id == ModelId.mkModifier "HOARDER") then 2 else 0
    seats := seats.map fun seat =>
      let deck := if rules.removeAfterReplacement.isSome then [] else seat.player.deck
      { seat with player := { seat.player with deck, extraDeckCopies := copies }
                  personalBag := applyModifierRelicRemovals rules.selections seat.personalBag }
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
  let draw := drawAct profile multiplayer rules.custom acts
  let (first, rng) := draw firstSpec [] rng
  let (second, rng) := draw hiveActSpec secondShared rng
  let (third, rng) := draw gloryActSpec thirdShared rng
  return { stringSeed, profile, rngSet := { streams with upfront := rng }, party := seats.toList
           nextInstanceId, sharedBag, first, second, third, rules, wongoPoints }

def prepareRunRequest (request : RunRequest) (account : Option RunAccount := none)
    (firstCreature : CreatureId := 0) : Except String SeededRun := do
  let epochs := account.map (·.unlocks.revealedEpochs)
  let acts := (account.map (·.unlocks)).getD fullActUnlocks
  let (seed, cfg, characters, custom, mods) ← match request with
    | .daily date n => do
      let setup ← admitDaily (← dailySetup date n) epochs ((account.map (·.maxDailyAscension)).getD 10)
      pure (setup.seed, setup.config, setup.characters.map (·.entry), false, setup.modifiers)
    | .seeded seed cfg characters modifiers => do
      if cfg.mode == .daily then throw "Daily startup requires a daily date"
      if cfg.mode == .standard && cfg.ascension > 0 then
        if let [character] := characters then
          if epochs.any (!·.contains (character.toUpper ++ "4_EPOCH")) then throw "character ascension locked"
      let mods ← match modifiers with
        | none => pure []
        | some xs => validateCustomSetup cfg (characters.map fun id =>
          { character := ModelId.mkCharacter id.toUpper, revealedEpochs := epochs }) xs
      let seed := if modifiers.isSome then canonicalSeed seed else seed
      pure (seed, cfg, characters, modifiers.isSome, mods)
  let rules := compileRules cfg acts custom mods
  if !rules.startedWithNeow && (custom || cfg.mode != .standard) then
    throw "advanced modes require Neow"
  if cfg.mode == .blitz && epochs.any (!·.contains "BLITZ_EPOCH") then throw "Blitz locked"
  if cfg.mode == .dread && epochs.any (!·.contains "DREAD_EPOCH") then throw "Dread locked"
  let discovered ← discoveredFor account (characters.length > 1)
  prepareRun seed cfg characters acts rules discovered account.isSome firstCreature
    ((account.map (·.wongoPoints)).getD 0)

/-- Seeded CLI starts use lobby text and a separate creature ID namespace. -/
def prepareSeededRun (seed : String) (profile : RunConfig) (characters : List String)
    (firstCreature : CreatureId := 101) : Except String SeededRun :=
  prepareRunRequest (.seeded (canonicalSeed seed) profile characters) none firstCreature

/-- Original recordings expose SerializableUnlockState but not the account's
    discovered-act list. Require an encounter witness when ambiguous. -/
def prepareRecordedRun (seed character : String) (epochs seen : List String) (runs : Nat)
    (profile : RunConfig) : Except String SeededRun :=
  prepareRunRequest (.seeded seed profile [character])
    (some { unlocks := { revealedEpochs := epochs, seenEncounters := seen, numberOfRuns := runs } })

private def SeededRun.initialState (run : SeededRun) (index : Nat) : Except String RunState := do
  let first :: _ := run.party | throw "missing starting player"
  return { runSeed := run.rngSet.seed, rngSet := run.rngSet, players := run.party.map (·.player)
           currentActIndex := index, gameMode := run.profile.mode, ascensionLevel := run.profile.ascension
           modifiers := run.rules.selections.map (·.id), wongoPoints := run.wongoPoints
           gold := first.player.gold }

private def SeededRun.initialNavigation (run : SeededRun) (state : RunState) (map : ActMap) : RunNavigationState :=
  let unknownOdds : UnknownMapPointOdds := if run.rules.deadlyEvents then
      { eliteOdds := Dec.ofScaled 10 2, baseEliteOdds := Dec.ofScaled 10 2 }
    else {}
  { runState := state, actMap := map, currentCoord := map.startPoint, grabBag := run.sharedBag
    rules := run.rules, unknownOdds
    rarityOdds.isScarcity := run.profile.has .scarcity
    playerRngs := run.party.map fun seat => (seat.player.playerId, PlayerRunRngs.ofSeeded seat.rngs) }

private def SeededPlayer.progress (seat : SeededPlayer) (run : SeededRun) : Except String ExpeditionProgress := do
  let pools ← modeCharacterPools run.profile seat.player seat.unlocks (run.party.length > 1) run.rules.selections
  let pools := if run.rules.firstRun && run.party.any (·.player.characterId.entry == "IRONCLAD") then
      { pools with bannedRelics := ModelId.mkRelic "LASTING_CANDY" :: pools.bannedRelics }
    else pools
  return { currentHp := seat.startingHp, maxHp := seat.startingHp, personalRelicBag := some seat.personalBag
           tutorial := seat.tutorial
           nativeCharacterPools := some pools, standardRewardPools := some pools.combatRewardPools }

/-- Resolved solo map. Dread requires `begin` to attach the act's dominion. -/
def SeededRun.toExpedition (run : SeededRun) (map : ActMap) : Except String Expedition := do
  run.profile.validate
  unless run.profile.mode == .standard do throw "resolved expedition requires Standard mode"
  let [seat] := run.party | throw "expedition requires a single player"
  let state ← run.initialState 0
  return { toExpeditionProgress := ← seat.progress run, nav := run.initialNavigation state map
           actCount := 3, nextInstanceId := run.nextInstanceId }

/-- Generated map and independent RNGs after applying the run's map hooks. -/
structure SeededMap where
  act : SeededAct
  nav : RunNavigationState
  mapRng : Rng
  spoilsRng : Option Rng

private def generateActMap (state : RunState) (act : SeededAct) (rules : RunRules)
    (navigation : ActMap → RunNavigationState) : Except String SeededMap := do
  let spec ← standardMapSpec act.id state.currentActIndex
  let (nav, mapRng, spoilsRng) ← modeActMap state act.rooms.secondBoss.isSome spec
    rules.bigGameHunter rules.startedWithNeow navigation vanillaRunRelicRegistry
  return { act, nav, mapRng, spoilsRng }

/-- Preview any act from the immutable post-draw snapshot, consuming no rooms. -/
def SeededRun.generateMap (run : SeededRun) (index : Nat) : Except String SeededMap := do
  let some act := [run.first, run.second, run.third][index]? | throw "map act index must be 0, 1 or 2"
  let state ← run.initialState index
  generateActMap state act run.rules (run.initialNavigation state)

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

/-- A nonempty modifier list suppresses the ordinary three-relic Neow page.
    Blitz contributes a mandatory grid first, before modifier options. -/
private def startAncient (s : Expedition) (rooms : ActRoomSet) : Except String Expedition := do
  let rules := s.nav.rules
  if s.nav.runState.currentActIndex != 0 || (rules.selections.isEmpty && !s.nav.runState.isBlitz) then
    return ← s.enterNativeAncient rooms
  unless rooms.ancient == some neowAncient.id do throw "expected the starting ancient"
  let entered ← Expedition.enterPoint vanillaEffectEnv s s.nav.actMap.startPoint .event
  let grants := rules.startingGrants
  return { entered with
    phase := .ancient (if grants.isEmpty then .settled else .grants grants)
    nav.runState.currentActAncient := some (ModelId.mkEvent neowAncient.id)
    currentHp := neowAncient.entryHp s.nav.runState.config entered.currentHp entered.maxHp }

/-- RunManager.cs:1466–1483: enter automatic ancients before AfterActEntered.
    RunState.cs:604–606 dispatches modifiers before the mode's own hooks. -/
private def enterAct (run : PartyRun) : Except String PartyRun := do
  let rs := run.nav.runState
  let mut cur := run
  if rs.isDread then
    let some boss := run.rooms.boss | throw "act has no boss"
    let dominion ← bossDominion (run.rooms.secondBoss.getD boss)
    cur := { cur with nav.runState.dominion := some dominion }
  if (rs.currentActIndex == 0 && cur.nav.rules.startedWithNeow) || rs.isBlitz then
    let arrival ← cur.arrive vanillaEffectEnv cur.nav.actMap.startPoint startAncient
    cur ← arrival.finish vanillaEffectEnv
  if run.nav.rules.cursedRun then
    for i in [:cur.seats.length] do
      let s ← cur.atSeat i
      let p ← s.singlePlayer
      let granted ← Expedition.grantSampledCards vanillaEffectEnv s p.playerId vanillaEffectEnv.curseModifierPool 1 []
      cur ← cur.updateSeat i granted
  if rs.isDread && rs.currentActIndex != 0 then
    for i in [:run.seats.length] do
      let s ← cur.atSeat i
      let p ← s.singlePlayer
      let curse := Mechanics.mkAscendersBane cur.nextInstanceId p.playerId
      let added ← (s.deckState p).add vanillaRunRelicRegistry vanillaEffectEnv.upgradeSpec curse
      cur ← cur.updateSeat i (s.commitDeck added)
  return cur

/-- Construct each seat once, then dispatch the first act’s entry hooks. -/
def SeededRun.begin (run : SeededRun) : Except String PartyRun := do
  let map ← run.generateMap 0
  let seats ← run.party.mapM fun seat => do
    pure ({ progress := ← seat.progress run, rarityOdds := map.nav.rarityOdds } : PartySeat)
  let party : PartyRun :=
    { nav := map.nav, mapRng := some map.mapRng, seats, rooms := run.first.rooms, actId := run.first.id
      remainingActs := [(run.second.id,run.second.rooms),(run.third.id,run.third.rooms)]
      nextInstanceId := run.nextInstanceId, toRunSession := RunSession.start run.rngSet.seed }
  enterAct party

/-- Consume the already allocated next act without drawing new room queues or bags. -/
def advancePartyAct (run : PartyRun) : Except String PartyRun := do
  unless run.allAt .nextAct do throw "party has not finished the current act"
  let (id, rooms) :: rest := run.remainingActs | throw "no further acts"
  let state := { run.nav.runState with
    currentActIndex := run.nav.runState.currentActIndex + 1, currentActAncient := none, currentRoom := .map }
  let map ← generateActMap state ⟨id, rooms⟩ run.nav.rules fun m =>
    { run.nav with runState := state, actMap := m, currentCoord := m.startPoint, visited := []
                   markedCombats := [], unknownOdds := run.nav.unknownOdds.resetToBase }
  let seats := run.seats.map fun seat => { seat with progress.phase := .map }
  enterAct { run with
    nav := map.nav, mapRng := some map.mapRng, seats, rooms, actId := id, remainingActs := rest
    previousRoom := none, encounter := none, eventEnemies := none }

/-- Arrival after the map vote, including room creation, before shop entry hooks. -/
def arriveParty (run : PartyRun) (coord : MapCoord) : Except String PartyRun.Arrival := do
  let arrival ← run.arrive vanillaEffectEnv coord Expedition.enterNativeAncient
  if let .ready entered := arrival then
    if let some id := entered.encounter then
      let some act := [overgrowthActSpec,underdocksActSpec,hiveActSpec,gloryActSpec].find? (·.actId == run.actId)
        | throw s!"unknown act: {run.actId}"
      unless act.encounters.any (fun e => e.id == id && e.roomType == entered.nav.runState.currentRoom) do
        throw s!"invalid encounter for {run.actId}: {id}"
  return arrival

def travelParty (run : PartyRun) (votes : List MapCoord) : Except String PartyRun := do
  let (coord, next) ← run.resolveMapVote vanillaRunRelicRegistry votes
  (← arriveParty next coord).finish vanillaEffectEnv

end Sts2Model.Content
