import Sts2Model.Examples.SilentTraining
import Sts2Model.Replay.TraceCodec

namespace Sts2Sim.SilentRL

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Command Sts2Model.Combat Sts2Model.Sim
open Sts2Model.Replay (getFieldD getFieldReq encodeRoomType)
open Sts2Model.Examples.SilentTraining

private def coord (j : Json) : Except String MapCoord := do
  let [c, r] ← (fromJson? j : Except String (List Nat)) | throw "expected [column,row]"
  return ⟨c, r⟩

private def coordJson (c : MapCoord) : Json := toJson [c.col, c.row]

private def reward (j : Json) : Except String ExpeditionReward := do
  match (← getFieldReq j "type" : String) with
  | "gold" => return .independent (.gold (← getFieldReq j "amount"))
  | "cards" =>
      let entries : List String ← getFieldReq j "cards"
      unless entries.length == 3 && entries.eraseDups.length == 3 do throw "expected three distinct reward cards"
      return .independent (.cards (← entries.mapM (makeCard ·)))
  | _ => throw "unsupported course reward"

private def stockCard (j : Json) : Except String MerchantCardOffer := do
  let entry : String ← getFieldReq j "card"
  return { card := ← makeCard entry, price := ← getFieldReq j "price" }

private def node (j : Json) : Except String (MapPoint × RoomPlan) := do
  let c ← coord (← getFieldReq j "at")
  let children : List Json ← getFieldD j "to" []
  let parsed : MapPointType × RoomPlan ← match (← getFieldReq j "type" : String) with
    | "neow" => pure (.ancient, .neow (← getFieldReq j "relics"))
    | "monster" =>
        let encounter ← parseEncounter (← getFieldReq j "encounter")
        let rewards : List Json ← getFieldReq j "rewards"
        pure (.monster, .combat encounter (← rewards.mapM reward))
    | "shop" =>
        let stock : List Json ← getFieldReq j "stock"
        pure (.shop, .shop (← stock.mapM stockCard))
    | "rest" => pure (.restSite, .restSite)
    | "boss" => pure (.boss, .unavailable)
    | "elite" => pure (.elite, .unavailable)
    | "unknown" => pure (.unknown, .unavailable)
    | "treasure" => pure (.treasure, .unavailable)
    | _ => throw "unsupported course map-point type"
  return ({ coord := c, pointType := parsed.1, children := ← children.mapM coord }, parsed.2)

private def actPlan (j : Json) : Except String ActPlan := do
  let start ← coord (← getFieldReq j "start")
  let boss ← coord (← getFieldReq j "boss")
  let points : List Json ← getFieldReq j "nodes"
  let parsed ← points.mapM node
  let map : ActMap :=
    { startPoint := start, bossPoint := boss, mapLength := boss.row, points := parsed.map Prod.fst }
  return { map, rooms := parsed.map fun (pt, plan) => (pt.coord, plan) }

private def loadCourse (j : Json) : Except String Course := do
  let acts : List Json ← getFieldReq j "acts"
  acts.mapM actPlan

private def tag (name : String) (fields : List (String × Json) := []) : Json :=
  Json.mkObj (("type", toJson name) :: fields)

private def actionJson : Action → Json
  | .travel c => tag "travel" [("to", coordJson c)]
  | .takeNeow i => tag "takeNeow" [("slot", toJson i)]
  | .play cid target => tag "play" [("card", toJson cid), ("target", toJson target)]
  | .choose id ids => tag "choose" [("choiceId", toJson id), ("cards", toJson ids)]
  | .endTurn => tag "endTurn"
  | .claimGold i => tag "claimGold" [("reward", toJson i)]
  | .claimCard i j => tag "claimCard" [("reward", toJson i), ("slot", toJson j)]
  | .skipReward i => tag "skipReward" [("reward", toJson i)]
  | .buy i => tag "buy" [("slot", toJson i)]
  | .remove cid => tag "remove" [("card", toJson cid)]
  | .heal => tag "heal"
  | .smith cid => tag "smith" [("card", toJson cid)]
  | .proceed => tag "proceed"

private def phaseName : ExpeditionPhase → String
  | .map => "map"
  | .room => "room"
  | .ancient _ => "ancient"
  | .combat => "combat"
  | .rewards => "rewards"
  | .nextAct => "nextAct"
  | .finalEvent => "finalEvent"
  | .terminal _ => "terminal"

private def outcomeName : ExpeditionPhase → Option String
  | .terminal .victory => some "victory"
  | .terminal .defeat => some "defeat"
  | .terminal .abandoned => some "abandoned"
  | _ => none

private def cardJson (c : CardInstance) (cost : Int := c.energyCost.baseCost) : Json :=
  Json.mkObj [("id", toJson c.instanceId), ("entry", toJson c.modelId.entry),
    ("upgrade", toJson c.upgradeLevel), ("energyCost", toJson cost), ("permanentId", toJson c.deckVersionId)]

private def rewardJson (r : ExpeditionReward) : Json :=
  let pending := ("pending", toJson (r.status == .pending))
  match r with
  | .independent (.gold n) _ => tag "gold" [pending, ("amount", toJson n)]
  | .independent (.cards cards ..) _ => tag "cards" [pending, ("cards", toJson (cards.map (cardJson ·)))]
  | _ => tag "unsupported" [pending]

private def intent (c : Creature) : Option String := do
  let monster ← c.monster
  let bp ← fullVanillaMonsterBlueprint monster.modelId
  if monster.stateLog.isEmpty then return bp.stateMachine.initialStateId
  let node ← bp.stateMachine.nodes monster.currentMoveId
  let .move next _ _ := node.kind | none
  let n ← bp.stateMachine.nodes next
  let .move .. := n.kind | none
  return next

private def powers (c : Creature) : List Json := c.powers.map fun p =>
  Json.mkObj [("entry", toJson p.modelId.entry), ("amount", toJson p.amount)]

private def enemyJson (c : Creature) : Json :=
  Json.mkObj [("id", toJson c.id), ("entry", toJson c.modelId.entry), ("hp", toJson c.currentHp),
    ("maxHp", toJson c.maxHp), ("block", toJson c.block), ("intent", toJson (if c.isAlive then intent c else none)),
    ("powers", toJson (powers c))]

private def combatJson (cs : CombatState) : Option Json := do
  let p ← cs.findPlayer 1
  let pcs ← p.combatState
  let owner ← cs.findCreature p.creatureId
  let reg := vanillaEffectEnv.behaviorReg cs
  return Json.mkObj [("turn", toJson pcs.turnNumber), ("energy", toJson pcs.energy), ("block", toJson owner.block),
    ("powers", toJson (powers owner)), ("enemies", toJson (cs.enemies.map enemyJson)),
    ("hand", toJson (pcs.piles.hand.map (fun c => cardJson c (effectiveEnergyCost cs reg c)))),
    ("drawCount", toJson pcs.piles.draw.length), ("discard", toJson (pcs.piles.discard.map (cardJson ·))),
    ("exhaust", toJson (pcs.piles.exhaust.map (cardJson ·))), ("play", toJson (pcs.piles.play.map (cardJson ·)))]

/-- Projection, not a wire snapshot. No RNG state, draw order, unrevealed encounters,
    future rewards or other acts are serialized. -/
private def observation (s : Episode) (revision : Nat) : Json :=
  let run := s.run
  let player := run.nav.runState.players.head?
  let combat := run.combat.bind combatJson
  let health := run.combat.bind (fun cs => cs.findCreature 1)
  let actions := offered s
  let map := run.nav.actMap.points.map fun p =>
    Json.mkObj [("at", coordJson p.coord), ("type", toJson (reprStr p.pointType)),
      ("to", toJson (p.children.map coordJson))]
  let shop := run.merchantStock.map fun stock =>
    let stock := stock.cards.map (·.map fun c =>
      Json.mkObj [("card", cardJson c.card), ("price", toJson c.price)])
    Json.mkObj [("cards", toJson stock), ("removalPrice", toJson (merchantRemovalPrice 0 run.shopRemovals))]
  Json.mkObj [("ok", toJson true), ("revision", toJson revision),
    ("phase", toJson (phaseName run.phase)), ("outcome", toJson (outcomeName run.phase)),
    ("room", toJson (encodeRoomType run.nav.runState.currentRoom)), ("at", coordJson run.nav.currentCoord),
    ("act", toJson (run.nav.runState.currentActIndex + 1)), ("floor", toJson run.nav.runState.totalFloors),
    ("hp", toJson (health.elim run.currentHp (·.currentHp))), ("maxHp", toJson (health.elim run.maxHp (·.maxHp))),
    ("gold", toJson run.nav.runState.gold), ("map", toJson map),
    ("deck", toJson (player.elim [] (fun p => p.deck.map (cardJson ·)))),
    ("relics", toJson (player.elim [] (fun p => p.relics.map (·.modelId.entry)))),
    ("neow", toJson (if !s.neowResolved then s.neowOffers else [])), ("shop", toJson shop),
    ("rewards", toJson (if run.phase == .rewards then run.rewards.map rewardJson else [])), ("combat", toJson combat),
    ("actions", toJson (actions.map (actionJson ∘ OfferedAction.input))),
    ("legalMask", toJson (actions.map (·.blocked.isNone))),
    ("blocked", toJson (actions.map (·.blocked)))]

private def handle (course : Course) (state : Option (Episode × Nat)) (j : Json) : Except String (Episode × Nat) := do
  match (← getFieldReq j "op" : String) with
  | "reset" =>
      let raw : String ← getFieldReq j "seed"
      let some n := raw.toNat? | throw "seed must be a decimal UInt64 string"
      unless n < 18446744073709551616 do throw "seed exceeds UInt64"
      return (← reset course (UInt64.ofNat n), state.elim 0 (·.2 + 1))
  | "step" =>
      let some (episode, current) := state | throw "reset required"
      let revision : Nat ← getFieldReq j "revision"
      unless revision == current do throw "stale action revision"
      let idx : Nat ← getFieldReq j "action"
      let some choice := (offered episode)[idx]? | throw "action index out of range"
      return (← step episode choice.input, current + 1)
  | _ => throw "unsupported operation; use reset or step"

private def serve (course : Course) : IO UInt32 := do
  let input ← IO.getStdin
  let output ← IO.getStdout
  let mut state := none
  repeat
    let line ← input.getLine
    if line.isEmpty then break
    let reply := Json.parse (line.trimAscii.toString) >>= handle course state
    match reply with
    | .error reason => output.putStrLn (Json.mkObj [("ok", toJson false), ("error", toJson reason)]).compress
    | .ok (episode, revision) =>
        state := some (episode, revision)
        output.putStrLn (observation episode revision).compress
    output.flush
  return 0

def run (path : String) : IO UInt32 := do
  let source ← IO.FS.readFile path
  match (Json.parse source).bind loadCourse with
  | .ok course => serve course
  | .error reason => IO.eprintln reason; return 2

def encounterHpVector (seed : UInt64) : Except String String := do
  let (pair, rng) ← Encounter.seapunkNormal.prepare (RunRngSet.fromNativeSeed seed).niche
  let (single, rng) ← Encounter.devotedSculptorWeak.prepare rng
  let (last, rng) ← Encounter.seapunkWeak.prepare rng
  let hps := fun xs : List Creature => String.intercalate "," (xs.map (toString ∘ Creature.maxHp))
  return s!"{hps pair}|{hps single}|{hps last}|{rng.counter}"

def roomRuleVector : Except String String := do
  let first ← makeCard "STRIKE_SILENT" 11
  let second ← makeCard "STRIKE_SILENT" 12
  let eternal : CardInstance :=
    { instanceId := 13, ownerId := 1, modelId := ModelId.mkCard "ASCENDERS_BANE", cardType := .curse
      rarity := .curse, targetType := .none, energyCost := CardEnergyCost.mkCanonical (-1)
      keywords := [.eternal, .unplayable, .ethereal] }
  let p : Player := { playerId := 1, creatureId := 1, characterId := ModelId.mkCharacter "SILENT"
                      deck := [first, second, eternal] }
  let stock : MerchantStock := { cards := [
    some ⟨← makeCard "BACKFLIP" 90, 51⟩, some ⟨← makeCard "DAGGER_THROW" 91, 49⟩] }
  let ids := fun (p : Player) => String.intercalate "," (p.deck.map (toString ∘ CardInstance.instanceId))
  let rejected := fun (r : Except String (Player × MerchantStock × Nat)) => match r with
    | .ok _ => 0
    | .error _ => 1
  let (bought, stock, gold) ← buyMerchantCard p stock 1 200 1000
  let prices := String.intercalate "," (stock.cards.map (·.elim "-" (toString ∘ MerchantCardOffer.price)))
  let buy := s!"buy={gold}:{ids bought}:{prices}"
  let rebuy := rejected (buyMerchantCard bought stock 1 gold 1001)
  let eternalRejected := rejected (removeMerchantCard bought stock 13 5 0 gold)
  let (removed, used, gold) ← removeMerchantCard bought stock 12 5 0 gold
  let repeatRemoval := rejected (removeMerchantCard removed used 11 5 1 200)
  let nextRemoval := rejected (removeMerchantCard removed {} 11 5 1 gold)
  let smithed ← smithRestSiteCard removed first.instanceId
  let some after := smithed.deck.head? | throw "smith lost the deck"
  let nav ← obtainRunRelic { runState := { players := [p] }, actMap := {}, currentCoord := ⟨0, 0⟩ }
    1 (ModelId.mkRelic "GOLDEN_PEARL")
  return s!"{buy}|rebuy={rebuy}|remove={merchantRemovalPrice 5 0}:{gold}:{ids removed}|repeatRemove={repeatRemoval}|nextRemove={merchantRemovalPrice 5 1}:{gold}:{nextRemoval}|eternal={eternalRejected}|inflation={merchantRemovalPrice 6 0},{merchantRemovalPrice 6 1}|heal={restSiteBaseHeal 37 71},{restSiteBaseHeal 70 71}|smith={after.instanceId}:{first.baseDamage.truncate}>{after.baseDamage.truncate}:{ids smithed}|pearl={nav.runState.gold}"

end Sts2Sim.SilentRL
