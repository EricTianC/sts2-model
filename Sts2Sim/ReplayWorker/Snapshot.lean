import Sts2Model.Content.Registry
import Sts2Model.Content.Encounters.Underdocks
import Sts2Model.Content.Encounters.Hive
import Sts2Model.Content.Encounters.Glory
import Sts2Model.Replay.TraceCodec.Decode
import Sts2Model.Run.Acquisition
import Sts2Sim.ReplayWorker.Session

/-! Restore recorded combat and single-play snapshots before executing any input. -/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat
open Sts2Model.Replay

private def objectField (j : Json) (k : String) : Except String Json :=
  match j.getObjVal? k with
  | .ok v => pure v
  | .error _ => throw s!"missing field {k}"

private def arrayField (j : Json) (k : String) : Except String (List Json) := do
  let v ← objectField j k
  match v with
  | .arr xs => pure xs.toList
  | _ => throw s!"field {k} must be an array"

private def hasField (j : Json) (k : String) : Bool :=
  match j.getObjVal? k with
  | .ok .null => false
  | .ok _ => true
  | .error _ => false

private def materializeCardJson (j : Json) : Except String CardInstance := do
  let w : WireCard ← fromJson? j
  let wc ← decodeCard w
  let some base0 := instantiateCard w.modelEntry w.ownerId w.instanceId
    | throw s!"unknown card: {w.modelEntry}"
  let mut base := base0
  for _ in [:w.upgradeLevel] do
    base ← vanillaUpgradeCard base
  unless base.energyCost.costsX == w.costsX do
    throw s!"unexpected X cost: {w.modelEntry}"
  let has := hasField j
  let energyCost := if has "baseCost" then { base.energyCost with baseCost := w.baseCost } else base.energyCost
  let energyCost := if has "canonicalCost" then
      { energyCost with canonical := w.canonicalCost.getD energyCost.canonical }
    else energyCost
  let energyCost := if has "energyCostModifiers" then
      { energyCost with localModifiers := wc.energyCost.localModifiers }
    else energyCost
  let baseStarCost := if has "starCost" then w.starCost else base.baseStarCost
  let hasStarCostX := if has "starCostX" then w.starCostX else base.hasStarCostX
  let temporaryStarCosts := if has "temporaryStarCosts" then wc.temporaryStarCosts else base.temporaryStarCosts
  let baseReplayCount := if has "baseReplayCount" then w.baseReplayCount else base.baseReplayCount
  let extraReplayThisTurn := if has "extraReplayThisTurn" then w.extraReplayThisTurn else base.extraReplayThisTurn
  let singleTurnSly := if has "singleTurnSly" then w.singleTurnSly else base.singleTurnSly
  let keywords := if has "keywords" then wc.keywords else base.keywords
  let tags := if has "tags" then wc.tags else base.tags
  let deckVersionId := if has "deckVersionId" then w.deckVersionId else base.deckVersionId
  let enchantment := if has "enchantment" || has "replayEnchantment" then wc.enchantment else base.enchantment
  let unknownPointQuest := if has "unknownPointQuest" then wc.unknownPointQuest else base.unknownPointQuest
  let internalData := if has "florescenceExhausted" || has "unknownPointQuest" then wc.internalData else base.internalData
  let card := { base with
    energyCost, baseStarCost, hasStarCostX, temporaryStarCosts
    baseReplayCount, extraReplayThisTurn, singleTurnSly, keywords, tags
    deckVersionId, enchantment, unknownPointQuest, internalData }
  if w.modelEntry == "MAD_SCIENCE" then
    let rider : String ← fromJson? (← objectField j "tinkerTimeRider")
    unless has "cardType" && (tinkerRidersFor w.cardType.toUpper).contains rider do
      throw "invalid MAD_SCIENCE TinkerTime configuration"
    return configureMadScience card wc.cardType rider
  return card

private def materializeCards (j : Json) (k : String) : Except String (List CardInstance) := do
  let xs ← arrayField j k
  xs.mapM materializeCardJson

private def materializeRelic (pid : PlayerId) (r : RelicInstance) : Except String RelicInstance := do
  let name := r.modelId.entry
  if (Sts2Model.Catalog.lookupRelic name).isNone then throw s!"unknown relic: {name}"
  let data := r.internalData
  match name with
  | "MAW_BANK" =>
    return { r with internalData := data.setBool InternalKey.mawBankBought (data.getBoolD InternalKey.relicUsedUp) }
  | "BOOK_OF_FIVE_RINGS" =>
    return { r with internalData := data.setNatNonZero InternalKey.bookOfFiveRingsCardsAdded r.counter.toNat }
  | "PAELS_TOOTH" =>
    unless r.counter == (r.storedCards.length : Int) do throw "inconsistent PAELS_TOOTH storage"
    let storedCards ← r.storedCards.mapM fun saved => do
      let some base := instantiateCard saved.modelId.entry pid saved.instanceId
        | throw s!"unknown stored card: {saved.modelId.entry}"
      let mut card := base
      for _ in [:saved.upgradeLevel] do card ← vanillaUpgradeCard card
      return { saved with baseDamage := card.baseDamage, baseBlock := card.baseBlock }
    return { r with storedCards }
  | _ => return r

private def materializePlayer (rj : Json) (p : Player) (orbCapacity : Nat) :
    Except String Player := do
  let some pcs := p.combatState | throw "missing player combat state"
  let hand ← if hasField rj "hand" then materializeCards rj "hand" else pure pcs.piles.hand
  let draw ← if hasField rj "draw" then materializeCards rj "draw" else pure pcs.piles.draw
  let discard ← if hasField rj "discard" then materializeCards rj "discard" else pure pcs.piles.discard
  let exhaust ← if hasField rj "exhaust" then materializeCards rj "exhaust" else pure pcs.piles.exhaust
  let deck ← if hasField rj "deck" then materializeCards rj "deck" else pure p.deck
  let pcs := { pcs with piles := { hand, draw, discard, exhaust, play := pcs.piles.play } }
  let pcs := { pcs with orbQueue := { pcs.orbQueue with capacity := orbCapacity } }
  let relics ← p.relics.mapM (materializeRelic p.playerId)
  pure { p with deck, relics, baseOrbSlots := orbCapacity, combatState := some pcs }

/-- The recording carries the encounter ID, not just the currently occupied slots.
    Standalone Lean traces instead persist the resolved formation in the snapshot. -/
private def recordedSlots (j : Json) (dread : Bool) : Except String (List String) := do
  let entry : String ← getFieldReq j "encounterEntry"
  let events := ["DENSE_VEGETATION_EVENT_ENCOUNTER", "FAKE_MERCHANT_EVENT_ENCOUNTER",
    "MYSTERIOUS_KNIGHT_EVENT_ENCOUNTER", "PUNCH_OFF_EVENT_ENCOUNTER",
    "BATTLEWORN_DUMMY_EVENT_V1_ENCOUNTER", "BATTLEWORN_DUMMY_EVENT_V2_ENCOUNTER",
    "BATTLEWORN_DUMMY_EVENT_V3_ENCOUNTER"]
  unless events.contains entry ||
      [overgrowthActSpec, underdocksActSpec, hiveActSpec, gloryActSpec].any
        (fun act => act.encounters.any (·.id == entry)) do
    throw s!"unknown encounter: {entry}"
  return vanillaEncounterSlots entry dread

/-- Both recording boundaries carry live run context. A Dread boss can have
    no dominion (DreadRunModel.cs:43–74); its mode still affects monster moves. -/
private def recordedCombat (j : Json) (wire : WireCombatSnapshot) : Except String CombatState := do
  unless wire.gameMode.isSome && wire.ascensionLevel.isSome do
    throw "missing combat gameMode or ascensionLevel"
  let cs ← decodeCombatSnapshot wire
  let actN : Nat ← getFieldReq j "actIndex"
  let act : Fin 3 ← if h : actN < 3 then pure ⟨actN, h⟩ else throw "invalid combat act"
  let dominionEntry : Option String ← getFieldOpt j "dominionEntry"
  let dominion ← dominionEntry.mapM fun entry => do
    unless cs.isDread do throw "dominion requires Dread mode"
    let some _ := dominionBehavior entry | throw s!"unknown dominion: {entry}"
    return ModelId.mkDominion entry
  -- RunState.CreateShared (RunState.cs:346–361), including solo runs.
  let runModels := multiplayerScalingId :: (match cs.gameMode with
    | .dread => [⟨"RUN", "DREAD_RUN_MODEL"⟩]
    | .blitz => [⟨"RUN", "BLITZ_RUN_MODEL"⟩]
    | _ => [])
  return { cs with actIndex := act, dominion, runModels, encounterSlots := ← recordedSlots j cs.isDread }

private def openSession (env : EffectEnv) (initial : Json) : Except String CombatSession := do
  let wire : WireCombatSnapshot ← fromJson? initial
  let cs0 ← recordedCombat initial wire
  unless cs0.enteredCardIds.isEmpty do throw "expected fresh combat card registry"
  let roomStr : String ← getFieldReq initial "roomType"
  let room ← decodeRoomType roomStr
  let mut cs := cs0
  let floor : Nat ← getFieldReq initial "totalFloors"
  let gold : List (Nat × Nat) ← getFieldReq initial "gold"
  let seedText : String ← getFieldReq initial "seed"
  let seed ← parseUInt64Str seedText
  let actN := cs0.actIndex.val
  let encounterIsWeak : Bool ← getFieldD initial "encounterIsWeak" false
  let shuffle : WireRng ← getFieldReq initial "shuffleRng"
  let ai : WireRng ← getFieldReq initial "monsterAiRng"
  let rawPlayerArr ← arrayField initial "players"
  unless rawPlayerArr.length == cs0.players.length do throw "player array length mismatch"
  let mut players : List Player := []
  let mut playerStreams := []
  let rawMonsters : List (Nat × WireRng) ← getFieldReq initial "monsterStreams"
  let monsterStreams ← rawMonsters.mapM fun (id, rng) => do pure (id, ← decodeRng rng)
  let offset : Nat ← getFieldReq initial "monsterSeedOffset"
  let monsterSeed := seed + (offset + actN).toUInt64
  for p in cs0.players, rj in rawPlayerArr do
    let streams : List (String × WireRng) ← getFieldReq rj "playerStreams"
    unless streams.map Prod.fst == ["Rewards", "Shops", "Transformations"] do throw "missing player RNG streams"
    playerStreams := (p.playerId, ← streams.mapM fun (name, rng) => do pure (name, ← decodeRng rng)) :: playerStreams
    for pot in p.potions do
      if let some potion := pot then
        if (env.potionEffect potion.modelId).isNone then
          throw s!"unknown potion: {potion.modelId.entry}"
    let orbCap : Nat ← getFieldReq rj "orbCapacity"
    let p ← materializePlayer rj p orbCap
    let some balance := gold.lookup p.playerId | throw s!"missing player gold: {p.playerId}"
    -- CombatRoom.cs:225–230: CombatSetUp precedes AfterRoomEntered and the first draw.
    let mut owner := { p with gold := balance }
    if p.relics.any (fun r => !r.isMelted && !(env.runRelic r.modelId).roomEntered.isEmpty) then
      let point ← decodeMapPointType (← getFieldReq initial "mapPointType")
      let subroom : Bool ← getFieldReq initial "isSubroom"
      let some hero := cs.findCreature p.creatureId | throw "missing player creature"
      let (entered, gold, hp, cap) := Sts2Model.Run.afterRunRoomEnteredFull env.runRelic room point subroom
        false owner balance hero.currentHp hero.maxHp
      owner := { entered with gold }
      if hp != hero.currentHp || cap != hero.maxHp then
        cs := cs.updateCreature hero.id fun c => { c with currentHp := hp, maxHp := cap }
    players := players ++ [owner]
  for enemy in cs0.enemies do
    let some bp := env.monsterBlueprint enemy.modelId | throw s!"unmodeled enemy: {enemy.modelId.entry}"
    let some m := enemy.monster | throw "missing monster state"
    if (bp.stateMachine.nodes m.currentMoveId).isNone then
      throw s!"unknown initial move: {m.currentMoveId}"
  let ready := { cs with
    players := players
    shuffleRng := some (← decodeRng shuffle)
    monsterAiRng := some (← decodeRng ai)
    roomType := room, totalFloors := floor
    encounterSize := cs0.enemies.length, encounterIsWeak := encounterIsWeak }
  for (name, value) in namedCombatRng ready do
    if value.isNone then throw s!"missing RNG: {name}"
  let run : RunState :=
    { runSeed := seed, currentActIndex := actN, gameMode := ready.gameMode, ascensionLevel := ready.ascensionLevel
      players := players, runModels := ready.runModels, dominion := ready.dominion
      currentRoom := room, totalFloors := floor }
  let choiceIds : List (Nat × Nat) ← getFieldReq initial "nextChoiceIds"
  return {
    toDriver := Driver.init ready { nextChoiceIds := choiceIds }
    initialCards := .recorded cs0.nextInstanceId
    run, playerStreams, monsterStreams, monsterSeed }

def restoreCombat (env : EffectEnv) (j : Json) : Except String (CombatSession × List Json) := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.replay-input.v4" do throw "unsupported replay input schema"
  let session ← openSession env (← objectField j "initial")
  let steps ← getFieldReq j "steps"
  return (session, steps)

-- The single-step boundary can have a simulator allocator and an independent
-- network cursor. A missing cursor is only an error for a generated card.
structure StepInput where
  before : CombatState
  pid : PlayerId
  cardId : CardInstanceId
  targetId : Option Nat
  firstLocal : Nat
  firstNet : Option Nat

def restoreStep (env : EffectEnv) (j : Json) : Except String StepInput := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.step-input.v3" do throw "unsupported step input schema"
  let stateJson ← objectField j "state"
  let wire : WireCombatSnapshot ← fromJson? stateJson
  let firstNet : Option Nat ← getFieldOpt stateJson "nextCombatCardIndex"
  let [wp] := wire.players | throw "expected one player"
  let some _ := lookupCharacterPoolData wp.characterEntry | throw s!"unknown character {wp.characterEntry}"
  for relic in wp.relics do
    if (Sts2Model.Catalog.lookupRelic relic.modelEntry).isNone then
      throw s!"unknown relic {relic.modelEntry}"
  for potion in wp.potions do
    if let some name := potion.modelEntry then
      if (env.potionEffect (ModelId.mkPotion name)).isNone then
        throw s!"unknown potion {name}"
  for c in wire.allies ++ wire.enemies do
    let mid : ModelId := { category := c.modelCategory, entry := c.modelEntry }
    if c.modelCategory == "MONSTER" && (env.monsterBlueprint mid).isNone then
      throw s!"unknown monster {c.modelEntry}"
    for p in c.powers do
      if (Sts2Model.Catalog.lookupPower p.modelEntry).isNone then
        throw s!"unknown power {p.modelEntry}"
  let rawPlayers ← arrayField stateJson "players"
  let [rawPlayer] ← pure rawPlayers | throw "expected one player"
  let empty := { wp with hand := [], draw := [], discard := [], exhaust := [], deck := [] }
  let cs ← recordedCombat stateJson { wire with players := [empty] }
  let [player] := cs.players | throw "missing player"
  let some pcs := player.combatState | throw "missing player combat state"
  let hand ← materializeCards rawPlayer "hand"
  let draw ← materializeCards rawPlayer "draw"
  let discard ← materializeCards rawPlayer "discard"
  let exhaust ← materializeCards rawPlayer "exhaust"
  let deck ← materializeCards rawPlayer "deck"
  let orbCapacity : Nat ← getFieldReq j "orbCapacity"
  let gold : Nat ← getFieldReq j "gold"
  let totalFloors : Nat ← getFieldReq j "totalFloors"
  let room : String ← getFieldReq j "room"
  let player := { player with
    deck, gold, baseOrbSlots := orbCapacity
    combatState := some { pcs with
      piles := { hand, draw, discard, exhaust, play := pcs.piles.play }
      phase := .play, orbQueue := { pcs.orbQueue with capacity := orbCapacity } } }
  let before := { cs with
    players := [player], totalFloors := totalFloors, roomType := ← decodeRoomType room }
  let cardId : Nat ← getFieldReq j "cardId"
  let targetId : Option Nat ← getFieldOpt j "targetId"
  return { before, pid := player.playerId, cardId, targetId, firstLocal := wire.nextInstanceId, firstNet }

end Sts2Sim.ReplayWorker
