import Sts2Sim.RunSession

/-! Party observations use the same network-card registry and selector language
    as solo play. Each player has an independent legal domain and choice cursor. -/
namespace Sts2Sim.PartySession

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Combat Sts2Model.Content
open Sts2Sim.ReplayWorker Sts2Sim.RunSession

structure Ballot where
  votes : List (Option RoomAction)
  prompts : List (Option RoomSelection) := []
  answers : List (Option (List Nat)) := []

structure Session where
  point : DecisionPoint
  fight : Option CombatSession := none
  ballot : Ballot
  options : List (List Offer) := []
  -- A room prompt suspends only its owner. Peers may submit their own
  -- personal decisions, or replace a map vote, before the reply arrives.
  selections : List (Nat × RoomAction × RoomSelection) := []
  seed : String
  acts : List String
  -- Native Proceed opens the map over the last room until travel commits.
  room : RoomType
  roomId : Option String

private def powers (c : Creature) := toJson (c.powers.map fun p =>
  Json.mkObj [("entry", toJson p.modelId.entry), ("amount", toJson p.amount)])

private def creature (c : Creature) : Except String Json := do
  let (move, _, _) ← publishedMove vanillaEffectEnv c
  let slot := c.monster.bind fun m => if m.slotName.isEmpty then none else some m.slotName
  return Json.mkObj [("combat_id", toJson c.id), ("entry", toJson c.modelId.entry),
    ("hp", toJson c.currentHp), ("max_hp", toJson c.maxHp), ("block", toJson c.block),
    ("slot_name", toJson slot), ("next_move", toJson move), ("powers", powers c)]

private def combat (s : CombatSession) : Except String Json := do
  let cs := s.combat
  return Json.mkObj [("round", toJson cs.roundNumber),
    ("side", toJson (Sts2Model.Replay.encodeCombatSide cs.currentSide).capitalize),
    ("enemies", toJson (← cs.enemies.mapM creature))]

private def combatPlayer (s : CombatSession) (net : Nat → Except String Nat) (p : Player) (c : Creature) :
    Except String Json := do
  let some pcs := p.combatState | throw "missing player combat state"
  let phase := match pcs.phase with
    | .none => "None" | .start => "Start" | .autoPrePlay => "AutoPrePlay"
    | .play => "Play" | .autoPostPlay => "AutoPostPlay" | .end => "End"
  let pets ← pcs.petIds.mapM fun id => do
    let some pet := s.combat.findCreature id | throw "missing pet"
    creature pet
  let pile := fun (xs : List CardInstance) => xs.mapM fun x => do
    return Json.arr #[toJson (← net x.instanceId), toJson x.modelId.entry, toJson x.upgradeLevel]
  let ps := pcs.piles
  let orbs := if pcs.orbQueue.orbs.isEmpty then [] else
    let reg := vanillaBehaviorRegistry s.combat
    let modify := Sts2Model.Hook.modifyCombatOrbValue s.combat reg p
    pcs.orbQueue.orbs.map (orbState modify)
  let arrows := pcs.arrows.map fun a => if a.isAvailable then "Retrieved" else "Away"
  return Json.mkObj [("combat_id", toJson c.id), ("phase", toJson phase), ("ready", toJson (Driver.ready s.combat p.playerId)),
    ("turn_number", toJson pcs.turnNumber), ("energy", toJson pcs.energy), ("stars", toJson pcs.stars),
    ("powers", powers c), ("pets", toJson pets), ("orbs", toJson orbs), ("arrows", toJson arrows),
    ("hand", toJson (← pile ps.hand)), ("draw", toJson (← pile ps.draw)),
    ("discard", toJson (← pile ps.discard)), ("exhaust", toJson (← pile ps.exhaust)), ("play", toJson (← pile ps.play))]

private def runRng (r : RunRngSet) :=
  let streams := [("UpFront", r.upfront), ("Shuffle", r.shuffle), ("UnknownMapPoint", r.unknownMap),
    ("CombatCardGeneration", r.combatCardGeneration), ("CombatPotionGeneration", r.combatPotionGeneration),
    ("CombatCardSelection", r.combatCardSelection), ("CombatEnergyCosts", r.combatEnergyCosts),
    ("CombatTargets", r.combatTargets), ("MonsterAi", r.monsterAi), ("Niche", r.niche),
    ("CombatOrbs", r.combatOrbs), ("TreasureRoomRelics", r.treasureRoomRelics)]
  Json.mkObj (streams.map fun (name, rng) => (name, toJson rng.counter))

private def playerRng (r : PlayerRunRngs) (p : Player) : Except String Json := do
  let ncg := if p.combatState.isSome then p.nonCombatGenerationRng else r.nonCombatGeneration
  let streams := [("Rewards", r.rewards), ("Shops", r.shops), ("Transformations", r.transformations),
    ("NonCombatGeneration", ncg)]
  return Json.mkObj (← streams.mapM fun (name, stream) => do
    let some rng := stream | throw s!"missing player RNG: {name}"
    return (name, toJson rng.counter))

private def card (entry : String) (level : Nat) := Json.arr #[toJson entry, toJson level]

private def reward (r : ExpeditionReward) : Except String Json := do
  if r.status != .pending then return .null
  let offer ← r.select 0
  match offer with
  | .cards [c] true true => return Json.mkObj [("special_card", card c.modelId.entry c.upgradeLevel)]
  | .cards xs .. => return Json.mkObj [("cards", toJson (xs.map fun c => card c.modelId.entry c.upgradeLevel))]
  | .rolledCards xs => return Json.mkObj [("cards", toJson (xs.map fun c => card c.modelId.entry (if c.upgraded then 1 else 0)))]
  | _ => return RunProjection.offerView offer

private def eventView (s : Expedition) (vote : Option RoomAction) : Except String Json := do
  let index := match vote with | some (.event i ..) => some i | _ => none
  match s.phase with
  | .finalEvent =>
    if vote == some .confirmVictory then return .null
    return Json.mkObj [("entry", toJson "THE_ARCHITECT"), ("shared", toJson false), ("vote", Json.null),
      ("options", toJson ["confirm_victory"])]
  | .ancient (.grants ((key, _) :: _)) =>
    return Json.mkObj [("entry", toJson neowAncient.id), ("shared", toJson false), ("vote", Json.null),
      ("options", toJson [key])]
  | .ancient (.choosing id offers ..) =>
    return Json.mkObj [("entry", toJson id), ("shared", toJson false), ("vote", toJson index),
      ("options", toJson (offers.map (·.entry)))]
  | .event (.active ..) =>
    let page ← s.eventPage vanillaEffectEnv
    return Json.mkObj [("entry", toJson page.id), ("shared", toJson page.spec.isShared), ("vote", toJson index),
      ("options", toJson (page.options.map fun o => if o.isLocked then none else some o.optionId))]
  | _ => return .null

private def player (session : Session) (entered : CardOffsets) (slot : Nat) (p : Player) (menu : List Offer) :
    Except String Json := do
  let r := session.point.run
  let s ← r.atSeat slot
  let some vote := session.ballot.votes[slot]? | throw "missing voter"
  let coord := match vote with | some (.map c) => RunProjection.coord c | _ => .null
  let choice := menu.any fun o => match o.reply with | .scalar _ => false | _ => true
  let choiceId := match session.fight with
    | some f => f.sync.getChoiceId p.playerId
    | none => r.choiceSync.getChoiceId p.playerId + (if choice || s.activeCardReward.isSome then 1 else 0)
  let fields := [("seat", toJson slot), ("net_id", toJson p.playerId), ("character", toJson p.characterId.entry),
    ("rng_seed", toJson (r.nav.runState.runSeed + slot.toUInt64).toNat), ("next_choice_id", toJson choiceId),
    ("map_vote", coord), ("legal", toJson (menu.map (·.json)))]
  -- A deck selector suspends a room transaction. The engine commits its
  -- permanent effects together on return; other seats remain observable.
  if choice && session.fight.isNone then return Json.mkObj fields
  let (hp, mx, block, battle) ← match session.fight with
    | none =>
      -- TheArchitect.WinRun calls WinRun only on the owning peer.
      let won := r.allAt (.terminal .victory) || vote == some .confirmVictory
      pure (if won then 0 else s.currentHp, s.maxHp, s.block, Json.null)
    | some f => do
      let some c := f.combat.findCreature p.creatureId | throw "missing player creature"
      pure (c.currentHp, c.maxHp, c.block, ← combatPlayer f (f.cardIndex entered) p c)
  let treasure := match vote with
    | some (.treasure i) => Json.mkObj [("index", toJson i)]
    | _ => Json.null
  let shop ← match s.phase with
    | .room => if session.room == .shop then stock s else pure Json.null
    | .event (.active "FAKE_MERCHANT" ..) => stock s
    | _ => pure Json.null
  let fields := if shop == Json.null then fields else fields ++
    s.blitzShop.toList.map fun b => ("choices_remaining", toJson b.choicesRemaining)
  let rewards ← if s.phase == .rewards then s.rewards.mapM reward else pure []
  let active := if s.phase == .rewards then s.activeCardReward else none
  return Json.mkObj (fields ++ [("hp", toJson hp), ("max_hp", toJson mx), ("block", toJson block),
    ("gold", toJson p.gold), ("deck", toJson (p.deck.map fun c => card c.modelId.entry c.upgradeLevel)),
    ("relics", toJson (p.relics.map (·.modelId.entry))), ("potions", toJson (p.potions.map (·.map (·.modelId.entry)))),
    ("rng", ← playerRng (r.nav.rngsFor p.playerId) p), ("combat", battle), ("event", ← eventView s vote),
    ("rewards", toJson rewards), ("active_reward", toJson active), ("treasure_vote", treasure), ("stock", shop)])

private def phase (session : Session) : Except String String := do
  let r := session.point.run
  if r.allAt (.terminal .victory) then return "victory"
  if r.allAt (.terminal .defeat) then return "defeat"
  if r.seats.any (·.progress.phase == .terminal .abandoned) then throw "abandon is not a natural outcome"
  if session.options.any (fun xs => xs.any fun o => match o.reply with | .scalar _ => false | _ => true) then
    return "choice"
  if session.fight.isSome then return "combat"
  if r.seats.any (·.progress.phase == .rewards) then return "rewards"
  if r.seats.any (fun seat => match seat.progress.phase with
    | .event (.active ..) | .ancient (.grants _) | .ancient (.choosing ..) | .finalEvent => true | _ => false) then return "event"
  if session.options.any (fun xs => xs.any fun o => match o.reply with
    | .scalar (.room (.map _)) => true | _ => false) then return "map"
  return "room"

private def roomName : RoomType → Except String String
  | .map => .ok "Map"
  | .event => .ok "Event"
  | .shop => .ok "Shop"
  | .restSite => .ok "RestSite"
  | .treasure => .ok "Treasure"
  | .monster => .ok "Monster"
  | .elite => .ok "Elite"
  | .boss => .ok "Boss"
  | x => .error s!"unsupported room: {repr x}"


def project (session : Session) : Except String Json := do
  let r := session.point.run
  let rs := r.nav.runState
  let (streams, actionId, hookId, actors, entered, fight) ← match session.fight with
    | none => pure (rs.rngSet, r.nextActionId, r.nextHookId, rs.players, ({} : CardOffsets), Json.null)
    | some f => do pure (← Expedition.combatRngs rs.rngSet f.combat, f.queues.nextActionId,
        f.queues.nextHookId, f.combat.players, indexCards f.combat.enteredCardIds, ← combat f)
  let mut players := #[]
  for p in actors, menu in session.options do
    players := players.push (← player session entered players.size p menu)
  -- BlitzActMap is a fixed path: it owns no native map RNG.
  let mapCounter ← if rs.isBlitz then pure Json.null else do
    let some mapRng := r.mapRng | throw "missing generated map RNG"
    pure (toJson mapRng.counter)
  let here := if r.nav.visited.isEmpty then Json.null else RunProjection.coord r.nav.currentCoord
  let final := r.allAt .finalEvent || r.allAt (.terminal .victory)
  let floor := if r.nav.visited.isEmpty then 0 else r.nav.currentCoord.row + (if final then 2 else 1)
  return Json.mkObj (modifierFields r.nav.rules ++ [
    ("phase", toJson (← phase session)), ("seed", toJson session.seed),
    ("seed_hash", toJson rs.runSeed.toNat), ("game_mode", toJson rs.gameMode.name),
    ("ascension", toJson rs.ascensionLevel), ("act", toJson rs.currentActIndex), ("acts", toJson session.acts),
    ("floor", toJson rs.totalFloors), ("act_floor", toJson floor), ("current", here),
    ("room", toJson (← roomName session.room)), ("room_id", toJson session.roomId),
    ("dominion", toJson (rs.dominion.map (·.entry))), ("map", RunProjection.graph r.nav.actMap),
    ("rng", runRng streams), ("players", .arr players), ("combat", fight),
    ("sync", Json.mkObj [("map_rng", mapCounter), ("map_generation", toJson (rs.currentActIndex + 1)),
      ("map_selection", toJson r.mapSelection.counter),
      ("event_selection", toJson r.eventSelection.counter), ("next_action_id", toJson actionId),
      ("next_hook_id", toJson hookId)])])

end Sts2Sim.PartySession
