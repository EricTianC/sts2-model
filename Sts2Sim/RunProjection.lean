import Sts2Model
import Sts2Sim.RoomActions

namespace Sts2Sim.RunProjection

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Replay

private def coord (c : MapCoord) : Json :=
  Json.mkObj [("col", toJson c.col), ("row", toJson c.row)]

private def pointType : MapPointType → String
  | .ancient => "Ancient"
  | .monster => "Monster"
  | .elite => "Elite"
  | .boss => "Boss"
  | .treasure => "Treasure"
  | .restSite => "RestSite"
  | .shop => "Shop"
  | .unknown => "Unknown"
  | .unassigned => "Unassigned"

private def rng (r : Rng) : Json :=
  let w := encodeRng r
  Json.mkObj [("counter", toJson w.counter), ("s0", toJson w.s0), ("s1", toJson w.s1),
    ("s2", toJson w.s2), ("s3", toJson w.s3)]

private def runRng (r : RunRngSet) : Json := Json.mkObj
  [("UpFront", rng r.upfront), ("Shuffle", rng r.shuffle), ("UnknownMapPoint", rng r.unknownMap),
   ("CombatCardGeneration", rng r.combatCardGeneration), ("CombatPotionGeneration", rng r.combatPotionGeneration),
   ("CombatCardSelection", rng r.combatCardSelection), ("CombatEnergyCosts", rng r.combatEnergyCosts),
   ("CombatTargets", rng r.combatTargets), ("MonsterAi", rng r.monsterAi), ("Niche", rng r.niche),
   ("CombatOrbs", rng r.combatOrbs), ("TreasureRoomRelics", rng r.treasureRoomRelics)]

private def playerRng (r : PlayerRunRngs) : Except String Json := do
  let streams := [("Rewards", r.rewards), ("Shops", r.shops), ("Transformations", r.transformations),
    ("NonCombatGeneration", r.nonCombatGeneration)]
  let fields ← streams.mapM fun (name, stream) => do
    let some value := stream | throw s!"missing player RNG: {name}"
    return (name, rng value)
  return Json.mkObj fields

private def card (id : ModelId) (upgrade : Nat) (enchantment : Option EnchantmentInstance) : Json :=
  let enchant := enchantment.map fun e => Json.arr #[toJson e.modelId.entry, toJson e.amount,
    toJson e.disabled, if e.modelId.entry == "MOMENTUM" then toJson e.momentumDamage else .null]
  Json.mkObj [("entry", toJson id.entry), ("upgrade", toJson upgrade), ("enchantment", toJson enchant)]

private def cards (xs : List CardInstance) : Json :=
  toJson (xs.map fun c => card c.modelId c.upgradeLevel c.enchantment)

private def relic (r : RelicInstance) : Json :=
  let w := encodeRelic r
  -- RelicModel.cs:349–351: the default display amount is zero. The internal
  -- -1 denotes an uninitialized counter, not a negative number of charges.
  let count := if w.counter == -1 then 0 else w.counter
  Json.mkObj [("entry", toJson w.modelEntry), ("counter", toJson count), ("is_used_up", toJson w.isUsedUp),
    ("is_melted", toJson w.isMelted), ("is_wax", toJson w.isWax)]

private def player (p : Player) (seat : PartySeat) (streams : PlayerRunRngs) : Except String Json := do
  return Json.mkObj [("character", toJson p.characterId.entry), ("hp", toJson seat.progress.currentHp),
    ("max_hp", toJson seat.progress.maxHp), ("gold", toJson p.gold), ("deck", cards p.deck),
    ("relics", toJson (p.relics.map relic)), ("potions", toJson (p.potions.map (·.map (·.modelId.entry)))),
    ("rarity_bits", toJson seat.rarityOdds.currentValue.toBits.toNat),
    ("potion_bits", toJson seat.potionOdds.currentValue.toBits.toNat), ("rng", ← playerRng streams)]

private def bag (b : RelicGrabBag) : Json :=
  let entries := fun (xs : List ModelId) => toJson (xs.map (·.entry))
  Json.mkObj [("Common", entries b.common), ("Uncommon", entries b.uncommon), ("Rare", entries b.rare),
    ("Shop", entries b.shop), ("Event", entries b.event), ("Ancient", entries b.ancient),
    ("mp_fallback", entries b.fallback)]

private def reward (r : ExpeditionReward) : Except String Json := do
  unless r.status == .pending do throw "expected unresolved combat rewards"
  let offer ← match r with
    | .independent x _ | .rerollable x .. => pure x
    | .linked .. => throw "unsupported linked combat reward"
  match offer with
  | .gold n => return Json.mkObj [("gold", toJson n)]
  | .potion id => return Json.mkObj [("potion", toJson id.entry)]
  | .relic id => return Json.mkObj [("relic", toJson id.entry)]
  | .cards xs .. => return Json.mkObj [("cards", cards xs)]
  | .rolledCards xs =>
    let options := xs.map fun c => card c.modelId (if c.upgraded then 1 else 0) none
    return Json.mkObj [("cards", toJson options)]
  | _ => throw "unsupported combat reward"

/-- Room cursors advance after entering the room, not at combat setup. -/
def project (run : PartyRun) (kind : String) : Except String Json := do
  let nav := run.nav
  let rs := nav.runState
  let some point := nav.actMap.getPoint nav.currentCoord | throw "current point missing from act map"
  let unloaded := kind == "advance" || kind == "load"
  let final := run.allAt .finalEvent || run.allAt (.terminal .victory)
  let floor := if unloaded then 0 else nav.currentCoord.row + (if final then 2 else 1)
  let location := [("act", toJson run.actId), ("act_index", toJson rs.currentActIndex),
    ("floor", toJson rs.totalFloors), ("act_floor", toJson floor),
    ("coord", if kind == "advance" then Json.null else coord nav.currentCoord),
    ("point_type", if unloaded then Json.null else toJson (pointType point.pointType)),
    ("visited", toJson (nav.visited.map coord))]
  let [p] := rs.players | throw "run projection requires one player"
  let [seat] := run.seats | throw "run projection requires one seat"
  let fields := ("player", ← player p seat (nav.rngsFor p.playerId)) :: ("rng", runRng rs.rngSet) ::
    ("seed_u64", toJson (uInt64ToStr rs.runSeed)) :: ("ascension_level", toJson rs.ascensionLevel) ::
    ("game_mode", toJson rs.gameMode.name) :: location
  if kind == "travel" then
    let some encounter := run.encounter | throw "travel did not select an encounter"
    return Json.mkObj (("encounter", toJson encounter) :: fields)
  if kind == "start" then
    let .ancient (.choosing id offers ..) := seat.progress.phase | throw "expected ancient offers"
    let some personal := seat.progress.personalRelicBag | throw "missing personal relic bag"
    return Json.mkObj (("ancient", toJson id) :: ("offers", toJson (offers.map (·.entry))) ::
      ("shared_relic_grab_bag", bag nav.grabBag) :: ("relic_grab_bag", bag personal) :: fields)
  -- RunManager.cs:1327–1334 marks the room visited after event_began/combat_setup.
  if kind == "event" then
    return Json.mkObj ((← RoomActions.project run kind) :: fields)
  let rooms := run.rooms
  let cursors := Json.mkObj [("events", toJson rooms.eventsVisited), ("normal", toJson rooms.normalEncountersVisited),
    ("elite", toJson rooms.eliteEncountersVisited), ("boss", toJson rooms.bossEncountersVisited)]
  let fields := ("room_cursors", cursors) :: fields
  match kind with
  | "final" => return Json.mkObj (("event", toJson "THE_ARCHITECT") :: fields)
  | "ended" => return Json.mkObj (("victory", toJson (run.allAt (.terminal .victory))) :: fields)
  | "advance" | "load" => return Json.mkObj fields
  | "rewards" => return Json.mkObj (("rewards", toJson (← seat.progress.rewards.mapM reward)) :: fields)
  | "shop" | "treasure" => return Json.mkObj ((← RoomActions.project run kind) :: fields)
  | "ancient" | "claim" | "cleanup" | "rest" | "option" | "buy" | "take" => return Json.mkObj fields
  | _ => throw s!"unknown run checkpoint: {kind}"

/-- CombatRoom.cs:225–228. Compare the shuffled clones before turn-start
    effects. Resolve DeckVersion by deck position, never by matching names. -/
def setup (b : PartyBattle) : Except String Json := do
  let [p] := b.combat.players | throw "expected solo battle"
  let some pcs := p.combatState | throw "missing combat state"
  let rngs ← Expedition.combatRngs b.run.nav.runState.rngSet b.combat
  let room ← project { b.run with nav.runState.rngSet := rngs } "travel"
  let draw ← pcs.piles.draw.zipIdx.mapM fun (c, i) => do
    let some index := p.deck.findIdx? (fun d => c.deckVersionId == some d.instanceId)
      | throw "missing initial deck version"
    pure (Json.arr #[toJson i, toJson index, card c.modelId c.upgradeLevel c.enchantment])
  let enemies := b.combat.enemies.map fun c =>
    Json.arr #[toJson c.id, toJson c.modelId.entry, toJson c.currentHp, toJson c.maxHp]
  let room := room.setObjVal! "next_choice" (toJson (b.sync.getChoiceId p.playerId))
  return (room.setObjVal! "draw" (toJson draw)).setObjVal! "enemies" (toJson enemies)

end Sts2Sim.RunProjection
