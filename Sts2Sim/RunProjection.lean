import Std.Data.HashMap.Basic
import Sts2Model.Content.Encounters.PartyCombat
import Sts2Model.Replay.TraceCodec.Encode

namespace Sts2Sim.RunProjection

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Replay Sts2Model.Content

def coord (c : MapCoord) : Json :=
  Json.mkObj [("col", toJson c.col), ("row", toJson c.row)]

def pointType : MapPointType → String
  | .ancient => "Ancient"
  | .monster => "Monster"
  | .elite => "Elite"
  | .boss => "Boss"
  | .treasure => "Treasure"
  | .restSite => "RestSite"
  | .shop => "Shop"
  | .unknown => "Unknown"
  | .unassigned => "Unassigned"

def graph (m : ActMap) :=
  let before := fun (a b : MapCoord) => a.row < b.row || (a.row == b.row && a.col ≤ b.col)
  let points := m.points.mergeSort fun a b => before a.coord b.coord
  toJson (points.map fun p => Json.mkObj [("col", toJson p.coord.col), ("row", toJson p.coord.row),
    ("point_type", toJson (pointType p.pointType)),
    ("children", toJson ((p.children.mergeSort before).map coord))])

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

private def relic (nav : RunNavigationState) (here : MapCoord) (pid : PlayerId) (turn : Nat)
    (r : RelicInstance) : Json :=
  -- Recorder protocol.relic_counter: saved values (not animated thresholds)
  -- and explicit HUD counters only. Private hook flags such as HadLeftoverEnergy
  -- do not override RelicModel.cs:351's default display amount of zero.
  let count := match r.modelId.entry with
    | "STONE_CALENDAR" | "PAELS_LEGION" => -1
    | "PAELS_FLESH" => Int.ofNat turn
    | "FUR_COAT" => if nav.isMarkedCombatAt pid r here then 1 else 0
    | "BONE_TEA" | "BOOK_OF_FIVE_RINGS" | "BRILLIANT_SCARF" | "BYRDPIP" | "EMBER_TEA"
    | "FAKE_HAPPY_FLOWER" | "FISHING_ROD" | "GALACTIC_DUST" | "GIRYA"
    | "GOLDEN_COMPASS" | "HAPPY_FLOWER" | "IRON_CLUB" | "JOSS_PAPER" | "KUNAI" | "KUSARIGAMA"
    | "LASTING_CANDY" | "LAVA_ROCK" | "LETTER_OPENER" | "METRONOME" | "NUNCHAKU" | "ORNAMENTAL_FAN"
    | "PAELS_TOOTH" | "PAELS_WING" | "PEN_NIB" | "PENDULUM" | "PERMAFROST" | "POCKETWATCH"
    | "POLLINOUS_CORE" | "PUMPKIN_CANDLE" | "SHURIKEN" | "SILKEN_TRESS" | "SILVER_CRUCIBLE"
    | "SWORD_OF_STONE" | "TEA_OF_DISCOURTESY" | "TOY_BOX" | "TUNING_FORK" | "VELVET_CHOKER"
    | "WINGED_BOOTS" | "WONGOS_MYSTERY_TICKET" | "WUPPY" => Int.ofNat r.counter.toNat
    | _ => 0
  Json.mkObj [("entry", toJson r.modelId.entry), ("counter", toJson count), ("is_used_up", toJson (relicUsedUp r)),
    ("is_melted", toJson r.isMelted), ("is_wax", toJson r.isWax)]

private def player (nav : RunNavigationState) (here : MapCoord) (p : Player) (seat : PartySeat)
    (hp : Nat) : Except String Json := do
  return Json.mkObj [("character", toJson p.characterId.entry), ("hp", toJson hp),
    ("max_hp", toJson seat.progress.maxHp), ("gold", toJson p.gold), ("deck", cards p.deck),
    ("relics", toJson (p.relics.map (relic nav here p.playerId seat.progress.lastCombatTurn))),
    ("potions", toJson (p.potions.map (·.map (·.modelId.entry)))),
    ("rarity_bits", toJson seat.rarityOdds.currentValue.toBits.toNat),
    ("potion_bits", toJson seat.potionOdds.currentValue.toBits.toNat), ("rng", ← playerRng (nav.rngsFor p.playerId))]

private def bag (b : RelicGrabBag) : Json :=
  let entries := fun (xs : List ModelId) => toJson (xs.map (·.entry))
  Json.mkObj [("Common", entries b.common), ("Uncommon", entries b.uncommon), ("Rare", entries b.rare),
    ("Shop", entries b.shop), ("Event", entries b.event), ("Ancient", entries b.ancient),
    ("mp_fallback", entries b.fallback)]

def offerView (offer : ExpeditionOffer) : Json :=
  match offer with
  | .gold n => Json.mkObj [("gold", toJson n)]
  | .potion id => Json.mkObj [("potion", toJson id.entry)]
  | .relic id => Json.mkObj [("relic", toJson id.entry)]
  | .waxRelic id => Json.mkObj [("wax_relic", toJson id.entry)]
  | .cardRemoval => Json.mkObj [("remove", toJson true)]
  | .cards [c] true true => Json.mkObj [("special_card", card c.modelId c.upgradeLevel c.enchantment)]
  | .cards xs .. => Json.mkObj [("cards", cards xs)]
  | .rolledCards xs =>
    let options := xs.map fun c => card c.modelId (if c.upgraded then 1 else 0) none
    Json.mkObj [("cards", toJson options)]

private def reward (r : ExpeditionReward) : Except String Json := do
  unless r.status == .pending do throw "expected unresolved combat rewards"
  match r with
  | .independent x _ | .rerollable x .. => return offerView x
  | .linked .. => throw "unsupported linked combat reward"

private def shop (stock : RolledMerchantStock) (p : Player) (removal : Nat) : Except String Json := do
  let quote := fun (id : Nat) (entry : Option String) (base : Nat) => Json.mkObj
    [("id", toJson id), ("entry", toJson entry), ("cost", toJson (effectiveMerchantPrice vanillaEffectEnv.runRelic p base))]
  let mut entries := #[]
  for item in stock.cards do
    let some c := item | throw "unstocked card on merchant entry"
    entries := entries.push (quote entries.size (some c.candidate.modelId.entry) c.price)
  for group in [stock.relics, stock.potions] do
    for item in group do
      let some q := item | throw "unstocked item on merchant entry"
      entries := entries.push (quote entries.size (some q.modelId.entry) q.price)
  return .arr (entries.push (quote entries.size none removal))

/-- Checkpoints name observable moments, never actions to replay. The load
    coordinate is saved before room creation, and travel samples combat RNGs
    after the shuffle but before the opening hooks. -/
inductive Checkpoint where
  | start | event | shop | rest | treasure | afterChoice
  | load (destination : MapCoord)
  | travel (streams : RunRngSet)
  | advance | final | ended | cleanup | rewards
  | claim (reward : Nat)

private def location (run : PartyRun) (checkpoint : Checkpoint) (here : MapCoord) :
    Except String (List (String × Json)) := do
  let nav := run.nav
  let visited := match checkpoint with | .load _ => nav.visited ++ [here] | _ => nav.visited
  let some point := nav.actMap.getPoint here | throw "current point missing from act map"
  let unloaded := match checkpoint with | .advance | .load _ => true | _ => false
  let final := run.allAt .finalEvent || run.allAt (.terminal .victory)
  let floor := if unloaded then 0 else here.row + (if final then 2 else 1)
  let pos := match checkpoint with | .advance => Json.null | _ => coord here
  return [("act", toJson run.actId), ("act_index", toJson nav.runState.currentActIndex),
    ("floor", toJson nav.runState.totalFloors), ("act_floor", toJson floor), ("coord", pos),
    ("point_type", if unloaded then Json.null else toJson (pointType point.pointType)),
    ("visited", toJson (visited.map coord))]

def project (run : PartyRun) (checkpoint : Checkpoint) : Except String Json := do
  let nav := run.nav
  let rs := nav.runState
  let [p] := rs.players | throw "run projection requires one player"
  let [seat] := run.seats | throw "run projection requires one seat"
  -- RunManager.WinRun reports victory, then kills the presentation actors.
  let hp := match checkpoint with
    | .cleanup => if run.allAt (.terminal .victory) then 0 else seat.progress.currentHp
    | _ => seat.progress.currentHp
  let streams := match checkpoint with | .travel rngs => rngs | _ => rs.rngSet
  let here := match checkpoint with | .load dest => dest | _ => nav.currentCoord
  let fields := ("player", ← player nav here p seat hp) :: ("rng", runRng streams) ::
    ("seed_u64", toJson (uInt64ToStr rs.runSeed)) :: ("ascension_level", toJson rs.ascensionLevel) ::
    ("game_mode", toJson rs.gameMode.name) :: (← location run checkpoint here)
  -- RunManager.cs:1327–1334 marks the room visited after event_began/combat_setup.
  let fields := match checkpoint with
    | .start | .event | .travel _ => fields
    | _ =>
      let rooms := run.rooms
      let cursors := Json.mkObj [("events", toJson rooms.eventsVisited), ("normal", toJson rooms.normalEncountersVisited),
        ("elite", toJson rooms.eliteEncountersVisited), ("boss", toJson rooms.bossEncountersVisited)]
      ("room_cursors", cursors) :: fields
  match checkpoint with
  | .travel _ =>
    let some encounter := run.encounter | throw "travel did not select an encounter"
    return Json.mkObj (("encounter", toJson encounter) :: fields)
  | .start =>
    let .ancient (.choosing id offers ..) := seat.progress.phase | throw "expected ancient offers"
    let some personal := seat.progress.personalRelicBag | throw "missing personal relic bag"
    return Json.mkObj (("ancient", toJson id) :: ("offers", toJson (offers.map (·.entry))) ::
      ("shared_relic_grab_bag", bag nav.grabBag) :: ("relic_grab_bag", bag personal) :: fields)
  | .event =>
    let .event (.active id ..) := seat.progress.phase | throw "no active event"
    return Json.mkObj (("event", toJson id) :: fields)
  | .treasure =>
    unless rs.currentRoom == .treasure && seat.progress.openedTreasureChest do throw "expected opened treasure"
    return Json.mkObj (("treasure", toJson (run.treasureRelics.map (·.entry))) :: fields)
  | .shop =>
    let some stock := seat.progress.merchantStock.bind (·.native) | throw "missing native merchant stock"
    let price := merchantRemovalPrice rs.config seat.progress.shopRemovals
    return Json.mkObj (("stock", ← shop stock p price) :: fields)
  | .final => return Json.mkObj (("event", toJson "THE_ARCHITECT") :: fields)
  | .ended => return Json.mkObj (("victory", toJson (run.allAt (.terminal .victory))) :: fields)
  | .rewards => return Json.mkObj (("rewards", toJson (← seat.progress.rewards.mapM reward)) :: fields)
  | .claim i =>
    let some r := seat.progress.rewards[i]? | throw "resolved reward missing"
    let taken := match r.status with | .claimed .. => true | .pending | .skipped => false
    return Json.mkObj (("success", toJson taken) :: fields)
  | .advance | .load _ | .cleanup | .rest | .afterChoice => return Json.mkObj fields

/-- CombatRoom.cs:225–228. Compare the shuffled clones before turn-start
    effects. Resolve DeckVersion by deck position, never by matching names. -/
def setup (b : PartyBattle) : Except String Json := do
  let [p] := b.combat.players | throw "expected solo battle"
  let some pcs := p.combatState | throw "missing combat state"
  let rngs ← Expedition.combatRngs b.run.nav.runState.rngSet b.combat
  let room ← project b.run (.travel rngs)
  let deckSize := p.deck.length
  let mut positions : Std.HashMap CardInstanceId Nat := .emptyWithCapacity deckSize
  for d in p.deck, i in [:deckSize] do
    positions := positions.insertIfNew d.instanceId i
  let mut draw := #[]
  for c in pcs.piles.draw do
    let some index := c.deckVersionId.bind (fun id => positions[id]?) | throw "missing initial deck version"
    draw := draw.push (Json.arr #[toJson draw.size, toJson index, card c.modelId c.upgradeLevel c.enchantment])
  let enemies := b.combat.enemies.map fun c =>
    Json.arr #[toJson c.id, toJson c.modelId.entry, toJson c.currentHp, toJson c.maxHp]
  let room := room.setObjVal! "next_choice" (toJson (b.sync.getChoiceId p.playerId))
  return (room.setObjVal! "draw" (toJson draw)).setObjVal! "enemies" (toJson enemies)

end Sts2Sim.RunProjection
