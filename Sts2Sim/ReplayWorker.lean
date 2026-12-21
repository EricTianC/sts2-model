import Sts2Model

/-!
  Native JSON-lines replay worker for the recorded-game differential tools.
  Only recorded initial state and explicit external inputs cross this boundary.
-/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat
open Sts2Model.Multiplayer Sts2Model.Replay

private def env := Driver.executable vanillaEffectEnv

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
  let keywords := if has "keywords" then (base.keywords ++ wc.keywords).eraseDups else base.keywords
  let tags := if has "tags" then (base.tags ++ wc.tags).eraseDups else base.tags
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

private def materializePlayer (rj : Json) (p : Player) (orbCapacity : Option Nat) :
    Except String Player := do
  let some pcs := p.combatState | throw "missing player combat state"
  let hand ← if hasField rj "hand" then materializeCards rj "hand" else pure pcs.piles.hand
  let draw ← if hasField rj "draw" then materializeCards rj "draw" else pure pcs.piles.draw
  let discard ← if hasField rj "discard" then materializeCards rj "discard" else pure pcs.piles.discard
  let exhaust ← if hasField rj "exhaust" then materializeCards rj "exhaust" else pure pcs.piles.exhaust
  let deck ← if hasField rj "deck" then materializeCards rj "deck" else pure p.deck
  let pcs := { pcs with piles := { hand, draw, discard, exhaust, play := pcs.piles.play } }
  let pcs := match orbCapacity with
    | some cap => { pcs with orbQueue := { pcs.orbQueue with capacity := cap } }
    | none => pcs
  let baseOrbSlots := match orbCapacity with | some cap => cap | none => p.baseOrbSlots
  pure { p with deck, baseOrbSlots, combatState := some pcs }

private def checkNamedCombatRng (cs : CombatState) : Except String Unit := do
  let streams :=
    [ ("Shuffle", cs.shuffleRng), ("MonsterAi", cs.monsterAiRng)
    , ("CombatTargets", some cs.rng), ("CombatCardSelection", cs.combatCardSelectionRng)
    , ("CombatEnergyCosts", cs.combatEnergyCostsRng), ("CombatPotionGeneration", cs.combatPotionGenerationRng)
    , ("CombatCardGeneration", cs.combatCardGenerationRng), ("CombatOrbs", cs.combatOrbsRng)
    , ("Niche", cs.nicheRng) ]
  for (name, value) in streams do
    if value.isNone then throw s!"missing RNG: {name}"

/-- At a recorded boundary the existing instances use their network IDs.
    New internal IDs can skip values (powers, orbs, unchosen candidates) and
    can enter in a different order than they were allocated. -/
private def showPile (firstLocal : Nat) (firstNet : Option Nat) (entered : Array Nat)
    (cards : List CardInstance) : Except String Json := do
  let values ← cards.mapM fun c => do
    let index ← if c.instanceId < firstLocal then pure c.instanceId else do
      let some base := firstNet | throw "missing next combat card index for generated card"
      let some offset := entered.idxOf? c.instanceId | throw s!"unregistered combat card: {c.instanceId}"
      pure (base + offset)
    pure (Json.arr #[toJson index, toJson c.modelId.entry, toJson c.upgradeLevel])
  return toJson values

private structure CombatSession extends Driver where
  firstNewCard : Nat
  run : RunState

namespace CombatSession

private def resolveCard (s : CombatSession) (index : Nat) : Except String CardInstanceId := do
  if index < s.firstNewCard then return index
  let some id := s.combat.enteredCardIds[index - s.firstNewCard]?
    | throw s!"unassigned combat card index: {index}"
  return id

private def decodePayload (s : CombatSession) (pid : PlayerId) (kind : String) (step : Json) :
    Except String ReplayActionPayload := do
  match kind with
  | "play_card" =>
      let index : Nat ← getFieldReq step "card"
      let cid ← s.resolveCard index
      let entry : String ← getFieldReq step "entry"
      let some p := s.combat.findPlayer pid | throw s!"unknown player {pid}"
      let some pcs := p.combatState | throw "missing player combat state"
      let some card := pcs.piles.hand.find? (·.instanceId == cid) | throw s!"card {index} not in hand"
      unless card.modelId.entry == entry do
        throw s!"card {index}: expected {entry}, found {card.modelId.entry}"
      let target : Option Nat ← getFieldOpt step "target"
      pure (.playCard cid target)
  | "use_potion" =>
      let slot : Nat ← getFieldReq step "slot"
      let target : Option Nat ← getFieldOpt step "target"
      pure (.usePotion slot target)
  | "discard_potion" =>
      let slot : Nat ← getFieldReq step "slot"
      pure (.discardPotion slot)
  | "end_turn" => pure (.endPlayerTurn true)
  | "undo_end_turn" => pure .undoEndPlayerTurn
  | _ => throw s!"unsupported external input {kind}"

end CombatSession

-- Positions are listener order. Recorder and simulator instance IDs are local to each process.
private def projectPower (p : PowerInstance) : Except String Json := do
  let mut fields := [("entry", toJson p.modelId.entry), ("amount", toJson p.amount)]
  if p.instanceType != .none then
    let kind := if p.instanceType == .instanced then "Instanced" else "InstancedPerApplier"
    fields := ("instanceType", toJson kind) :: ("applierId", toJson p.applierId) ::
      ("targetId", toJson p.targetId) :: fields
  match p.modelId.entry with
  | "THE_BOMB_POWER" =>
    let some damage := p.internalData.getInt? InternalKey.theBombDamage | throw "missing bombDamage"
    fields := ("bombDamage", toJson damage) :: fields
  | "TORIC_TOUGHNESS_POWER" =>
    let some block := p.internalData.getDec? InternalKey.toricToughnessBlock | throw "missing toricBlock"
    let b := block.normalize
    fields := ("toricBlock", toJson (b.mantissa, b.scale)) :: fields
  | _ => pure ()
  return Json.mkObj fields

private def project (s : CombatSession) : Except String Json := do
  let cs := s.combat
  let streams :=
    [ ("Shuffle", cs.shuffleRng), ("MonsterAi", cs.monsterAiRng), ("CombatTargets", some cs.rng)
    , ("CombatCardSelection", cs.combatCardSelectionRng), ("CombatEnergyCosts", cs.combatEnergyCostsRng)
    , ("CombatPotionGeneration", cs.combatPotionGenerationRng)
    , ("CombatCardGeneration", cs.combatCardGenerationRng), ("CombatOrbs", cs.combatOrbsRng)
    , ("Niche", cs.nicheRng) ]
  let rng ← streams.mapM fun (name, value) => do
    let some v := value | throw s!"missing RNG: {name}"
    pure (name, toJson (encodeRng v))
  let outcome := match s.outcome with
    | .victory => "victory"
    | .defeat => "defeat"
    | .ongoing => "ongoing"
  let pile := showPile s.firstNewCard (some s.firstNewCard) cs.enteredCardIds
  let playerJson := fun (p : Player) => do
    let some pcs := p.combatState | throw "missing player combat state"
    let ps := pcs.piles
    pure (toString p.playerId, Json.mkObj [
      ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("turn_number", toJson pcs.turnNumber),
      ("potions", toJson (p.potions.map (·.map fun pot => pot.modelId.entry))),
      ("piles", Json.mkObj [("Hand", ← pile ps.hand), ("Draw", ← pile ps.draw), ("Discard", ← pile ps.discard),
        ("Exhaust", ← pile ps.exhaust), ("Play", ← pile ps.play)])])
  let creatureJson := fun (c : Creature) => do
    pure (toString c.id, Json.mkObj [ ("model", toJson c.modelId.entry), ("current_hp", toJson c.currentHp),
      ("max_hp", toJson c.maxHp), ("block", toJson c.block),
      ("powers", toJson (← c.powers.mapM projectPower)) ])
  pure (Json.mkObj [("outcome", toJson outcome), ("round_number", toJson cs.roundNumber),
    ("current_side", toJson (encodeCombatSide cs.currentSide).capitalize), ("rng", Json.mkObj rng),
    ("creatures", Json.mkObj (← cs.allCreatures.mapM creatureJson)),
    ("players", Json.mkObj (← cs.players.mapM playerJson))])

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

private def openSession (initial : Json) : Except String CombatSession := do
  let wire : WireCombatSnapshot ← fromJson? initial
  let cs0 ← decodeCombatSnapshot wire
  unless cs0.enteredCardIds.isEmpty do throw "expected fresh combat card registry"
  let roomStr : String ← getFieldReq initial "roomType"
  let room ← decodeRoomType roomStr
  let floor : Nat ← getFieldReq initial "totalFloors"
  let gold : List (Nat × Nat) ← getFieldReq initial "gold"
  let seedText : String ← getFieldReq initial "seed"
  let seed ← parseUInt64Str seedText
  let actN : Nat ← getFieldReq initial "actIndex"
  let act : Fin 3 ← if h : actN < 3 then pure ⟨actN, h⟩ else throw "invalid combat act"
  let isDreadRaw : Bool ← getFieldD initial "isDread" false
  let isDread := wire.isDread || isDreadRaw
  let runModelsRaw : List String ← getFieldD initial "runModels" []
  let runModels := runModelsRaw.map fun e =>
    if e == "MULTIPLAYER_SCALING_MODEL" then multiplayerScalingId else (⟨"RUN", e⟩ : ModelId)
  let runModels := if cs0.players.length > 1 && !runModels.contains multiplayerScalingId then
      multiplayerScalingId :: runModels else runModels
  let dominionEntry : Option String ← getFieldOpt initial "dominionEntry"
  let dominion ← match dominionEntry with
    | none => pure none
    | some entry => do
        unless isDread do throw "dominion requires isDread"
        let some _ := dominionBehavior entry | throw s!"unknown dominion: {entry}"
        pure (some (ModelId.mkDominion entry))
  let encounterIsWeak : Bool ← getFieldD initial "encounterIsWeak" false
  let shuffle : WireRng ← getFieldReq initial "shuffleRng"
  let ai : WireRng ← getFieldReq initial "monsterAiRng"
  let asc : Nat ← getFieldD initial "ascensionLevel" cs0.ascensionLevel
  let rawPlayerArr ← arrayField initial "players"
  unless rawPlayerArr.length == cs0.players.length do throw "player array length mismatch"
  let mut players : List Player := []
  for (p, rj) in cs0.players.zip rawPlayerArr do
    for r in p.relics do
      if (Sts2Model.Catalog.lookupRelic r.modelId.entry).isNone then
        throw s!"unknown relic: {r.modelId.entry}"
    for pot in p.potions do
      if let some potion := pot then
        if (env.potionEffect potion.modelId).isNone then
          throw s!"unknown potion: {potion.modelId.entry}"
    let orbCap : Nat ← getFieldReq rj "orbCapacity"
    let p ← materializePlayer rj p (some orbCap)
    let some balance := gold.lookup p.playerId | throw s!"missing player gold: {p.playerId}"
    -- CombatSetUp has cloned the deck, but BeforeCombatStart has not run yet.
    let entering ← Sts2Model.Run.Expedition.fillBeforeCombat env { p with gold := balance } fun _ =>
      (env.outOfCombatPotionPool p).mapM fun (entry, rarity) => do
        let tier ← match rarity with
          | .common => pure Sts2Model.Run.PotionRewardRarity.common
          | .uncommon => pure .uncommon
          | .rare => pure .rare
          | _ => throw s!"invalid generated potion rarity: {entry}"
        return ⟨ModelId.mkPotion entry, tier⟩
    players := players ++ [entering]
  for enemy in cs0.enemies do
    let some bp := env.monsterBlueprint enemy.modelId | throw s!"unmodeled enemy: {enemy.modelId.entry}"
    let some m := enemy.monster | throw "missing monster state"
    if (bp.stateMachine.nodes m.currentMoveId).isNone then
      throw s!"unknown initial move: {m.currentMoveId}"
  let ready := { cs0 with
    players := players
    shuffleRng := some (← decodeRng shuffle)
    monsterAiRng := some (← decodeRng ai)
    roomType := room, totalFloors := floor, ascensionLevel := asc
    actIndex := act, encounterSize := cs0.enemies.length, encounterIsWeak := encounterIsWeak
    encounterSlots := ← recordedSlots initial isDread
    isDread := isDread, dominion := dominion, runModels := runModels }
  checkNamedCombatRng ready
  let run : RunState :=
    { runSeed := seed, currentActIndex := actN, ascensionLevel := asc, isDread := isDread
      players := players, runModels := runModels, dominion := dominion
      currentRoom := room, totalFloors := floor }
  let choiceIds : List (Nat × Nat) ← getFieldReq initial "nextChoiceIds"
  return { toDriver := Driver.init ready { nextChoiceIds := choiceIds }, firstNewCard := cs0.nextInstanceId, run }

private def stepIdOf (step : Json) : Except String Nat := do
  match ← getFieldOpt step "stepId" with
  | some id => pure id
  | none => getFieldReq step "seq"

private def decodeAnswer (s : CombatSession) (step : Json) : Except String (PlayerId × Nat × ChoiceResult) := do
  let pid ← getFieldReq step "player"
  let choiceId ← getFieldReq step "choice"
  let result ← decodeChoiceResult (← getFieldReq step "result")
  let result ← match result with
    | .cards ids => pure (ChoiceResult.cards (← ids.mapM s.resolveCard))
    | other => pure other
  return (pid, choiceId, result)

private def applyCombatStep (s : CombatSession) (step : Json) (first : Bool) :
    Except String (CombatSession × Bool) := do
  let kind : String ← getFieldReq step "kind"
  if !first && kind != "advance_turn" then s.toDriver.checkInput
  let d ← if first then
      unless kind == "begin" do throw "first step must be begin"
      s.toDriver.opening vanillaEffectEnv s.run (deferEnd := true)
    else if kind == "begin" then
      throw "begin must be the first step"
    else if kind == "advance_turn" then
      let choices : List Json ← getFieldD step "choices" []
      s.toDriver.advanceTurn vanillaEffectEnv (← choices.mapM (decodeAnswer s)) (deferEnd := true)
    else if kind == "resume_auto" then
      if hasField step "result" then throw "automatic resume cannot supply an answer"
      s.toDriver.resumeAutomatic vanillaEffectEnv (← getFieldReq step "player") (← getFieldReq step "choice")
    else if kind == "answer" then
      let (pid, choiceId, result) ← decodeAnswer s step
      s.toDriver.answer vanillaEffectEnv pid choiceId result
    else
      let pid : Nat ← getFieldReq step "player"
      let payload ← s.decodePayload pid kind step
      s.toDriver.step vanillaEffectEnv pid payload
  pure ({ s with toDriver := d }, first || kind == "advance_turn")

private def replayCombat (j : Json) : Except String Json := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.replay-input.v4" do throw "unsupported replay input schema"
  let initialJson ← objectField j "initial"
  let mut session ← openSession initialJson
  let steps : List Json ← getFieldReq j "steps"
  let mut frames := #[]
  let mut first := true
  let mut lastLabel := 0
  for step in steps do
    let stepId ← stepIdOf step
    let observe : Bool ← getFieldD step "observe" true
    let checkpoint : Option Nat ← getFieldOpt step "checkpointSeq"
    lastLabel := checkpoint.getD stepId
    let label := match checkpoint with
      | some cp => s!"seq {cp}"
      | none => s!"seq {stepId}"
    match applyCombatStep session step first with
    | .error msg =>
        return Json.mkObj [("frames", .arr frames), ("error", toJson s!"{label}: {msg}")]
    | .ok (next, turnStarted) =>
        session := next
        first := false
        if observe then
          let state ← project session
          frames := frames.push (Json.mkObj
            [ ("stepId", toJson stepId), ("seq", toJson (checkpoint.getD stepId))
            , ("state", state), ("pending_count", toJson session.pending.length) ])
        if turnStarted then
          match session.toDriver.maybeEndPlayerPhase vanillaEffectEnv with
          | .ok d => session := { session with toDriver := d }
          | .error msg => return Json.mkObj [("frames", .arr frames), ("error", toJson s!"{label}: {msg}")]
  if first then throw "no replay steps"
  if let some (_, pending) := session.pending.head? then
    return Json.mkObj [("frames", .arr frames),
      ("error", toJson s!"seq {lastLabel}: missing choice {pending.choiceId} for {pending.chooser}")]
  pure (Json.mkObj [("frames", .arr frames)])

private def showCreature (c : Creature) : Except String (String × Json) := do
  pure (toString c.id, Json.mkObj [
    ("model", toJson (c.modelId.category ++ "." ++ c.modelId.entry)), ("hp", toJson c.currentHp),
    ("maxHp", toJson c.maxHp), ("block", toJson c.block),
    ("powers", toJson (← c.powers.mapM projectPower))])

private def showRng (rng : Option Rng) : Json :=
  match rng with
  | none => .null
  | some r => Json.mkObj [("counter", toJson r.counter), ("s0", toJson (toString r.state.s0)),
      ("s1", toJson (toString r.state.s1)), ("s2", toJson (toString r.state.s2)),
      ("s3", toJson (toString r.state.s3))]

private def runStep (j : Json) : Except String Json := do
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
  let cs ← decodeCombatSnapshot { wire with players := [empty] }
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
    encounterSlots := ← recordedSlots stateJson cs.isDread
    players := [player], totalFloors := totalFloors, roomType := ← decodeRoomType room }
  let cardId : Nat ← getFieldReq j "cardId"
  let targetId : Option Nat ← getFieldOpt j "targetId"
  let result := execPlayCardHeadless env before player.playerId cardId targetId
  if let some e := result.error then throw e
  unless result.accepted do
    return Json.mkObj [("status", .str "rejected"), ("error", .str "Lean rejected a completed play")]
  if result.pending.isSome then throw "play requires a choice"
  let cs := result.combat
  let some pcs := (cs.findPlayer player.playerId).bind (·.combatState) | throw "missing final player state"
  let rng := Json.mkObj [
    ("rng", showRng (some cs.rng)), ("shuffleRng", showRng cs.shuffleRng),
    ("monsterAiRng", showRng cs.monsterAiRng), ("combatCardSelectionRng", showRng cs.combatCardSelectionRng),
    ("combatCardGenerationRng", showRng cs.combatCardGenerationRng), ("nicheRng", showRng cs.nicheRng),
    ("combatEnergyCostsRng", showRng cs.combatEnergyCostsRng), ("combatOrbsRng", showRng cs.combatOrbsRng),
    ("combatPotionGenerationRng", showRng cs.combatPotionGenerationRng)]
  let pile := showPile wire.nextInstanceId firstNet cs.enteredCardIds
  let prediction := Json.mkObj [
    ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("rng", rng),
    ("creatures", Json.mkObj (← (cs.allies ++ cs.enemies).mapM showCreature)),
    ("hand", ← pile pcs.piles.hand), ("draw", ← pile pcs.piles.draw),
    ("discard", ← pile pcs.piles.discard), ("exhaust", ← pile pcs.piles.exhaust),
    ("play", ← pile pcs.piles.play)]
  pure (Json.mkObj [("prediction", prediction)])

private def handle (j : Json) : Json :=
  match (do let mode : String ← getFieldReq j "mode"; pure mode) with
  | .error e => Json.mkObj [("error", toJson s!"unsupported worker mode: {e}"), ("frames", .arr #[])]
  | .ok "combat" =>
      match replayCombat j with
      | .ok out => out
      | .error msg => Json.mkObj [("error", toJson msg), ("frames", .arr #[])]
  | .ok "step" =>
      match runStep j with
      | .ok out => out
      | .error msg => Json.mkObj [("status", .str "unsupported"), ("error", toJson msg)]
  | .ok mode => Json.mkObj [("error", toJson s!"unsupported worker mode: {mode}"), ("frames", .arr #[])]

def serve : IO Unit := do
  let input ← IO.getStdin
  let output ← IO.getStdout
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let response := match Json.parse line with
      | .ok j => handle j
      | .error msg => Json.mkObj [("error", toJson msg), ("frames", .arr #[])]
    output.putStrLn response.compress
    output.flush

end Sts2Sim.ReplayWorker

def Sts2Sim.ReplayWorker.run : IO UInt32 := do
  Sts2Sim.ReplayWorker.serve
  pure 0
