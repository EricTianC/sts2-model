import Sts2Model

/-!
  Native JSON-lines replay worker for the recorded-game differential tools.
  Only recorded initial state and explicit external inputs cross this boundary.
-/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat
open Sts2Model.Multiplayer Sts2Model.Replay

private def env : EffectEnv :=
  { vanillaEffectEnv with
    cardEffect := fun c => (vanillaEffectEnv.cardEffect c).filter (!·.isOpaque)
    potionEffect := fun id => (vanillaEffectEnv.potionEffect id).filter (!·.isOpaque) }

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
  pure { base with
    energyCost, baseStarCost, hasStarCostX, temporaryStarCosts
    baseReplayCount, extraReplayThisTurn, singleTurnSly, keywords, tags
    deckVersionId, enchantment, unknownPointQuest, internalData }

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

private structure CombatSession where
  combat : CombatState
  run : RunState
  queues : ActionQueueSet
  sync : PlayerChoiceSynchronizer
  pending : List (Nat × PendingCardChoice) := []
  outcome : CombatOutcome := .ongoing

namespace CombatSession

private def ready (cs : CombatState) (pid : PlayerId) : Bool :=
  cs.turnReady.any fun r => r.playerId == pid && r.readyToEnd

private def waitingFor (cs : CombatState) (p : Player) : Bool :=
  (cs.findCreature p.creatureId).any Creature.isAlive && !ready cs p.playerId

def finishAction (s : CombatSession) (id : Option Nat) (r : HeadlessCardResult) :
    Except String CombatSession := do
  if let some err := r.error then throw err
  if let some err := r.combat.deathEffectError then throw err
  unless r.stream.isEmpty do throw "unconsumed combat choices"
  let mut qs := s.queues
  let mut pending := s.pending
  if let some choice := r.pending then
    let actionId ← match id with
      | some current => pure current
      | none => do
        let (q, action, true) := qs.enqueue choice.actionOwner .combat false false (.hookAction qs.nextHookId)
          | throw "cannot queue turn setup"
        qs := { q.beginExecuting action with nextHookId := qs.nextHookId + 1 }
        pure action
    let (paused, true) := qs.pauseActionForPlayerChoice actionId
      { cancelPlayCardActions := choice.action.cancelsOtherPlays } | throw "choice has no executing action"
    qs := paused
    pending := pending ++ [(actionId, choice)]
  else if let some action := id then
    qs := qs.popAction action
  let cs := if r.outcome == .ongoing then r.combat.players.foldl (fun state p =>
      if (state.findCreature p.creatureId).any Creature.isDead then setReadyToEndTurn state p.playerId false
      else state) r.combat else r.combat
  if r.outcome != .ongoing then
    qs := qs.combatEnded
    pending := []
  pure { s with combat := cs, queues := qs, sync := r.sync, pending, outcome := r.outcome }

private def enterPlay (s : CombatSession) (environment : EffectEnv) (pid : PlayerId) :
    Except String CombatSession := do
  if s.outcome != .ongoing || s.pending.any (fun x => x.2.actionOwner == pid) then pure s
  else
    let some p := s.combat.findPlayer pid | throw "missing turn participant"
    if !waitingFor s.combat p then pure s
    else
      let (cs, _, _, stream) ← runAutoPrePlayPhase environment s.combat pid s.queues.nextActionId
      let (combat, outcome) := checkWinCondition (checkAllPlayersDead cs) (environment.behaviorReg cs)
      s.finishAction none { combat, outcome, stream, sync := s.sync }

def setupPartyTurn (s : CombatSession) (environment : EffectEnv) : Except String CombatSession := do
  let active := s.combat.players.filter (waitingFor s.combat)
  let mut next := s
  for p in active do
    let r ← setupPlayerTurnResumable environment next.combat p.playerId 5 next.queues.nextActionId [] next.sync
    next ← next.finishAction none r
    if next.outcome != .ongoing then return next
  let (combat, outcome) := runSideTurnStartLifecycle next.combat (environment.behaviorReg next.combat)
    .player [] (some (active.map (·.creatureId)))
  next ← next.finishAction none { combat, outcome, sync := next.sync }
  for p in active do
    next ← next.enterPlay environment p.playerId
  pure next

private def maybeAdvanceTurn (s : CombatSession) (environment : EffectEnv) : Except String CombatSession := do
  if s.outcome != .ongoing || !s.pending.isEmpty then return s
  if s.combat.players.any (waitingFor s.combat) then return s
  if rippleBasinTurnNeedsHistory s.combat then throw "missing combat history for turn-end Ripple Basin"
  for e in s.combat.enemies do
    let mid := (e.monster.map (·.modelId)).getD e.modelId
    if e.isAlive && (environment.monsterBlueprint mid).isNone then
      throw s!"unknown enemy: {mid.entry}"
  let team := s.combat.players.length > 1
  let r ← execEnemyTurnResumable environment s.combat s.queues.nextActionId [] s.sync team
  let post ← s.finishAction none r
  if team && post.outcome == .ongoing then post.setupPartyTurn environment else pure post

private def executeAction (s : CombatSession) (environment : EffectEnv) (pid : PlayerId)
    (kind : String) (step : Json) : Except String CombatSession := do
  unless s.outcome == .ongoing && s.combat.isInProgress do throw "combat is over"
  let cs := s.combat
  let some p := cs.findPlayer pid | throw s!"unknown player {pid}"
  unless (cs.findCreature p.creatureId).any Creature.isAlive do throw "player is down"
  let some pcs := p.combatState | throw "missing player combat state"
  unless cs.currentSide == .player && pcs.phase == .play do throw "not in play phase"
  if let some (_, pending) := s.pending.find? (fun x => x.2.actionOwner == pid) then
    throw s!"missing choice {pending.choiceId} for {pending.chooser}"
  if ready cs pid && kind != "undo_end_turn" then throw "player already ended turn"
  let payload ← match kind with
    | "play_card" =>
        let cid : Nat ← getFieldReq step "card"
        let entry : String ← getFieldReq step "entry"
        let some card := pcs.piles.hand.find? (·.instanceId == cid) | throw s!"card {cid} not in hand"
        unless card.modelId.entry == entry do
          throw s!"card {cid}: expected {entry}, found {card.modelId.entry}"
        let tt := (environment.behaviorReg cs card.modelId).cardTargetType cs card
        let target : Option Nat ← getFieldOpt step "target"
        unless Sts2Model.Run.Expedition.legalTarget cs p tt target do throw s!"invalid target for {entry}"
        let some spec := environment.cardEffect card | throw s!"unmodeled card: {card.modelId.entry}"
        if spec.isOpaque then throw s!"unmodeled card operation: {card.modelId.entry}"
        pure (.playCard cid (if tt == .self then some p.creatureId else target))
    | "use_potion" =>
        let slot : Nat ← getFieldReq step "slot"
        let some pot := p.potions[slot]?.join | throw "empty potion slot"
        let some prog := environment.potionEffect pot.modelId | throw s!"unmodeled potion: {pot.modelId.entry}"
        if prog.isOpaque then throw s!"unmodeled potion operation: {pot.modelId.entry}"
        let target : Option Nat ← getFieldOpt step "target"
        pure (.usePotion slot target)
    | "discard_potion" =>
        let slot : Nat ← getFieldReq step "slot"
        pure (.discardPotion slot)
    | "end_turn" => pure (.endPlayerTurn true)
    | "undo_end_turn" => pure .undoEndPlayerTurn
    | _ => throw s!"unsupported external input {kind}"
  let isCard := kind == "play_card"
  let (qs, id, true) := s.queues.enqueue pid .combatPlayPhaseOnly true isCard payload
    | throw "action rejected"
  let (qs, some action) := qs.getReadyAction | throw "queue is paused"
  unless action.actionId == id do throw "earlier action must execute first"
  let base := { s with queues := qs.beginExecuting id }
  let r ← match kind with
    | "play_card" =>
        match payload with
        | .playCard cid target =>
            let r := execPlayCardHeadless environment cs pid cid target 0 [] base.sync
            if !r.accepted && r.error.isNone then
              let entry : String ← getFieldReq step "entry"
              throw s!"card cannot be played: {entry}"
            pure r
        | _ => throw "internal action mismatch"
    | "use_potion" =>
        match payload with
        | .usePotion slot target =>
            let r := execUsePotionResumable environment cs pid slot target 0 [] base.sync
            if !r.accepted && r.error.isNone then
              let some pot := p.potions[slot]?.join | throw "empty potion slot"
              throw s!"potion cannot be used: {pot.modelId.entry}"
            pure r
        | _ => throw "internal action mismatch"
    | "discard_potion" =>
        let slot : Nat ← getFieldReq step "slot"
        let (next, ok) := Sts2Model.Command.discardCombatPotion cs environment.behaviorReg pid slot
        unless ok do throw "empty potion slot"
        let (checked, outcome) := checkWinCondition (checkAllPlayersDead next) (environment.behaviorReg next)
        pure { combat := checked, outcome, sync := base.sync, accepted := true }
    | "end_turn" =>
        pure { combat := setReadyToEndTurn cs pid true, sync := base.sync, accepted := true }
    | "undo_end_turn" => do
        let (next, ok) := tryUndoReadyToEndTurn cs pid
        unless ok do throw "cannot undo end turn"
        pure { combat := next, sync := base.sync, accepted := true }
    | _ => throw s!"unsupported external input {kind}"
  let next ← base.finishAction (some id) r
  next.maybeAdvanceTurn environment

private def answer (s : CombatSession) (environment : EffectEnv) (pid : PlayerId)
    (choiceId : Nat) (result : ChoiceResult) : Except String CombatSession := do
  unless s.outcome == .ongoing && s.combat.isInProgress do throw "combat is over"
  let some (old, choice) := s.pending.find? (fun x => x.2.accepts s.combat pid choiceId result)
    | throw s!"invalid choice {choiceId} for player {pid}"
  let (qs, id) := s.queues.resumeAction old
  let (qs, some action) := qs.getReadyAction | throw "no action to resume"
  unless action.actionId == id do throw "resumption out of order"
  let sync := s.sync.recordChoice pid choiceId result
  let r ← resumeCardPlay environment s.combat choice id [(pid, choiceId, result)] sync
  let resumed ← finishAction
    { s with queues := qs.beginExecuting id, pending := s.pending.filter (·.1 != old) } (some id) r
  let resumed ← match action.payload with
    | .hookAction _ =>
        if s.combat.players.length > 1 then resumed.enterPlay environment action.ownerId else pure resumed
    | _ => pure resumed
  resumed.maybeAdvanceTurn environment

end CombatSession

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
  let pile := fun (cards : List CardInstance) =>
    toJson (cards.map fun c => (c.modelId.entry, c.upgradeLevel))
  let playerJson := fun (p : Player) => do
    let some pcs := p.combatState | throw "missing player combat state"
    let ps := pcs.piles
    pure (toString p.playerId, Json.mkObj [
      ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("turn_number", toJson pcs.turnNumber),
      ("potions", toJson (p.potions.map (·.map fun pot => pot.modelId.entry))),
      ("piles", Json.mkObj [("Hand", pile ps.hand), ("Draw", pile ps.draw), ("Discard", pile ps.discard),
        ("Exhaust", pile ps.exhaust), ("Play", pile ps.play)])])
  let creatureJson := fun (c : Creature) =>
    (toString c.id, Json.mkObj [ ("model", toJson c.modelId.entry), ("current_hp", toJson c.currentHp),
      ("max_hp", toJson c.maxHp), ("block", toJson c.block),
      ("powers", Json.mkObj (c.powers.map fun p => (p.modelId.entry, toJson p.amount))) ])
  pure (Json.mkObj [("outcome", toJson outcome), ("round_number", toJson cs.roundNumber),
    ("current_side", toJson (encodeCombatSide cs.currentSide).capitalize), ("rng", Json.mkObj rng),
    ("creatures", Json.mkObj (cs.allCreatures.map creatureJson)),
    ("players", Json.mkObj (← cs.players.mapM playerJson))])

private def openSession (initial : Json) : Except String CombatSession := do
  let wire : WireCombatSnapshot ← fromJson? initial
  let cs0 ← decodeCombatSnapshot wire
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
    players := players ++ [{ p with gold := balance }]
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
    isDread := isDread, dominion := dominion, runModels := runModels }
  checkNamedCombatRng ready
  let run : RunState :=
    { runSeed := seed, currentActIndex := actN, ascensionLevel := asc, isDread := isDread
      players := players, runModels := runModels, dominion := dominion
      currentRoom := room, totalFloors := floor }
  let choiceIds : List (Nat × Nat) ← getFieldReq initial "nextChoiceIds"
  let ids := players.map (·.playerId)
  let qs := (ActionQueueSet.init ids 0 0).setUpForCombat.combatStarted
  pure { combat := ready, run, queues := qs, sync := { nextChoiceIds := choiceIds } }

private def opening (s : CombatSession) : Except String CombatSession := do
  let ids := s.combat.players.map (·.playerId)
  if ids.length > 1 then
    let combat ← prepareCombatOpening env s.combat s.run (runMonsterRoomEntry env)
    { s with combat := combat }.setupPartyTurn env
  else
    let r ← beginCombatResumable env s.combat s.run (runMonsterRoomEntry env) [] s.sync
    s.finishAction none r

private def stepIdOf (step : Json) : Except String Nat := do
  match ← getFieldOpt step "stepId" with
  | some id => pure id
  | none => getFieldReq step "seq"

private def applyCombatStep (s : CombatSession) (step : Json) (first : Bool) :
    Except String (CombatSession × Bool) := do
  let kind : String ← getFieldReq step "kind"
  if first then
    unless kind == "begin" do throw "first step must be begin"
    pure (← opening s, false)
  else
    if kind == "begin" then throw "begin must be the first step"
    let next ← if kind == "answer" then
        let pid : Nat ← getFieldReq step "player"
        let choiceId : Nat ← getFieldReq step "choice"
        let wresult : WireChoiceResult ← getFieldReq step "result"
        let result ← decodeChoiceResult wresult
        s.answer env pid choiceId result
      else
        let pid : Nat ← getFieldReq step "player"
        s.executeAction env pid kind step
    pure (next, false)

private def replayCombat (j : Json) : Except String Json := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.replay-input.v2" do throw "unsupported replay input schema"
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
    | .ok (next, nextFirst) =>
        session := next
        first := nextFirst
        if observe then
          let state ← project session
          frames := frames.push (Json.mkObj
            [ ("stepId", toJson stepId), ("seq", toJson (checkpoint.getD stepId))
            , ("state", state), ("pending_count", toJson session.pending.length) ])
  if first then throw "no replay steps"
  if let some (_, pending) := session.pending.head? then
    return Json.mkObj [("frames", .arr frames),
      ("error", toJson s!"seq {lastLabel}: missing choice {pending.choiceId} for {pending.chooser}")]
  pure (Json.mkObj [("frames", .arr frames)])

private def showPile (cards : List CardInstance) : Json :=
  toJson (cards.map fun c => Json.arr #[toJson c.instanceId, toJson c.modelId.entry, toJson c.upgradeLevel])

private def showCreature (c : Creature) : String × Json :=
  (toString c.id, Json.mkObj [
    ("model", toJson (c.modelId.category ++ "." ++ c.modelId.entry)), ("hp", toJson c.currentHp),
    ("maxHp", toJson c.maxHp), ("block", toJson c.block),
    ("powers", toJson (c.powers.map fun p => (p.modelId.entry, p.amount)))])

private def showRng (rng : Option Rng) : Json :=
  match rng with
  | none => .null
  | some r => Json.mkObj [("counter", toJson r.counter), ("s0", toJson (toString r.state.s0)),
      ("s1", toJson (toString r.state.s1)), ("s2", toJson (toString r.state.s2)),
      ("s3", toJson (toString r.state.s3))]

private def runStep (j : Json) : Except String Json := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.step-input.v2" do throw "unsupported step input schema"
  let stateJson ← objectField j "state"
  let wire : WireCombatSnapshot ← fromJson? stateJson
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
  let prediction := Json.mkObj [
    ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("rng", rng),
    ("creatures", Json.mkObj ((cs.allies ++ cs.enemies).map showCreature)),
    ("hand", showPile pcs.piles.hand), ("draw", showPile pcs.piles.draw),
    ("discard", showPile pcs.piles.discard), ("exhaust", showPile pcs.piles.exhaust),
    ("play", showPile pcs.piles.play)]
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
