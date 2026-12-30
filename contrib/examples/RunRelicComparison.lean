/-
  Compare the run relics whose calibration evidence otherwise came only from
  the native probes. No replay, recorded state or reward is fed into Lean.
  Counterpart: tools/Sts2HeadlessOracle/HeadlessSession.RelicProbes.cs.
-/
import Sts2Model.Content.Encounters.SeededRun
import Sts2Model.Replay.TraceCodec.Wire
import Sts2Model.Run.RoomDecision.Domain

namespace Sts2Model.Examples.RunRelics

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Replay

private def seed := "RELIC155"
private def env := vanillaEffectEnv

private def start : Except String Expedition := do
  -- Reset supplies the native string seed, not lobby text (I must not become 1).
  let run ← prepareRunRequest (.seeded seed (.standard 0) ["IRONCLAD"])
  let s ← (← run.begin).atSeat 0
  let p ← s.singlePlayer
  unless s.currentHp == 80 && s.maxHp == 80 && s.nav.runState.gold == 99 && p.deck.length == 10 &&
      p.deck.all (·.upgradeLevel == 0) && p.relics.map (·.modelId.entry) == ["BURNING_BLOOD"] &&
      p.potions.all Option.isNone do throw "unexpected veteran starting state"
  return s

private def face (card : CardInstance) : Json :=
  Json.mkObj [("entry", toJson card.modelId.entry), ("type", toJson (encodeCardType card.cardType).capitalize),
    ("level", toJson card.upgradeLevel), ("enchantment", toJson (card.enchantment.map (·.modelId.entry))),
    ("amount", toJson (card.enchantment.map (·.amount)))]

/-- Like RewardsCmd.GenerateForRoomEnd: issue rewards without declaring a victory.
    No escaped enemies, gold share adjustment or creature-specific extra drops. -/
private def generate (s : Expedition) (room : RoomType) : Except String Expedition := do
  let p ← s.singlePlayer
  let rngs := s.nav.rngsFor p.playerId
  let (nav, bag, rows, relics, next) ← Expedition.resolveCombatRewards env (s.setRoom room) p rngs.rewards
    { players := [p], isInProgress := false }
  let nav := nav.setPlayerRngs p.playerId { rngs with rewards := next }
  return { s with
    nav := { nav with runState.players := [{ p with relics }] }
    personalRelicBag := bag, rewards := rows, phase := .rewards }

private def cards (owner : PlayerId) : ExpeditionOffer → Except String (Option (List Json))
  | .cards xs .. => pure (some (xs.map face))
  | .rolledCards xs => do
    let ys ← xs.mapM fun x => Expedition.materializeOfferedCard env owner "probe" x.candidate x.upgraded
    return some (ys.map face)
  | _ => pure none

private def rewards (s : Expedition) (room : RoomType) (onlyCards : Bool) : Except String Json := do
  let r ← generate s room
  let p ← r.singlePlayer
  let mut gold := #[]
  let mut relics := #[]
  let mut potions := #[]
  let mut offers := #[]
  for row in r.rewards do
    let item ← row.select 0
    match item with
    | .gold n => gold := gold.push n
    | .relic id => relics := relics.push id.entry
    | .potion id => potions := potions.push id.entry
    | _ =>
      let some xs ← cards p.playerId item | throw "unexpected reward"
      let reroll := match row with | .rerollable .. => true | _ => false
      offers := offers.push (Json.mkObj [("cards", toJson xs), ("reroll", toJson reroll)])
  if onlyCards then
    let [one] := offers.toList | throw "expected one card reward"
    return Json.mkObj [("cards", ← one.getObjVal? "cards")]
  return Json.mkObj [("count", toJson r.rewards.length), ("gold", toJson gold), ("relics", toJson relics),
    ("potions", toJson potions), ("offers", toJson offers)]

private def sacrifice (s : Expedition) : Except String Json := do
  let before := (← s.singlePlayer).relics.length
  let mut current := s
  let mut alternatives := #[]
  for _ in [:2] do
    let offer ← generate current .monster
    let [i] := offer.rewards.zipIdx.filterMap fun (row, idx) =>
      if Expedition.isCardReward row then some idx else none | throw "expected one card reward"
    let enabled := (Expedition.sacrificeSource env (← offer.singlePlayer)).isSome
    alternatives := alternatives.push (if enabled then ["Skip", "SACRIFICE"] else ["Skip"])
    current ← if enabled then offer.step env (.sacrificeCardReward i 0 none) else pure offer
  let gained := (← current.singlePlayer).relics.drop before
  return Json.mkObj [("alternatives", toJson alternatives), ("gained", toJson (gained.map (·.modelId.entry)))]

/-- Debug room entry, not a claim of map reachability. The shop stocks before
    AfterRoomEntered; the parasol buys everything and pauses on card removal. -/
private def shop (s : Expedition) (inventory : Bool) : Except String Json := do
  let before := (← s.singlePlayer).relics.length
  let room := { s.setRoom .shop with phase := .room, nav.runState.totalFloors := s.nav.runState.totalFloors + 1 }
  let stocked ← room.stockCharacter env
  let entered := stocked.afterRoomEntry env.runRelic .shop false
  let opened ← Expedition.openShop env entered
  let done ← if opened.phase == .merchantRemoval then do
      let some card := (← opened.singlePlayer).deck.find? (·.isRemovable) | throw "no card to remove"
      opened.step env (.removeMerchantCard card.instanceId)
    else pure opened
  unless done.phase == .room do throw "unexpected shop suspension"
  let p ← done.singlePlayer
  let some stock := done.merchantStock | throw "missing shop"
  let some items := stock.native | throw "missing native stock"
  if !inventory then
    let base := merchantRemovalPrice done.nav.runState.config done.shopRemovals
    return Json.mkObj [("removal_price", toJson (effectiveMerchantPrice env.runRelic p base)),
      ("refill", toJson (shouldRefillMerchantEntry env.runRelic p))]
  let forSale := items.cards.filterMap fun c => c.map (·.candidate.modelId.entry)
  let relics := items.relics.filterMap fun c => c.map (·.modelId.entry)
  let potions := items.potions.filterMap fun c => c.map (·.modelId.entry)
  let count := forSale.length + relics.length + potions.length + (if stock.removalUsed then 0 else 1)
  return Json.mkObj [("stocked", toJson count), ("removal", toJson stock.removalUsed),
    ("gold", toJson done.nav.runState.gold), ("deck", toJson (p.deck.map (·.modelId.entry))),
    ("cards_for_sale", toJson forSale), ("relics_for_sale", toJson relics), ("potions_for_sale", toJson potions),
    ("acquired_relics", toJson ((p.relics.drop before).map (·.modelId.entry))),
    ("potions", toJson (p.potions.filterMap fun slot => slot.map (·.modelId.entry)))]

private def measure (entry : String) (s : Expedition) : Except String Json := do
  let p ← s.singlePlayer
  match entry with
  | "MEAT_CLEAVER" | "SHOVEL" =>
    let options := availableRestSiteOptions env.runRelic p
    return Json.mkObj [("enabled", toJson (options.map RoomAction.restOptionId))]
  | "MINIATURE_TENT" =>
    return Json.mkObj [("disable", toJson (shouldDisableRemainingRestSiteOptions env.runRelic p))]
  | "JUZU_BRACELET" =>
    let blocked := effectiveUnknownRoomBlacklist env.runRelic [p]
    let rooms := [.elite, .event, .monster, .shop, .treasure].filter (!blocked.contains ·)
    return Json.mkObj [("rooms", toJson (rooms.map fun r => (encodeRoomType r).capitalize))]
  | "BLACK_STAR" | "WHITE_STAR" => rewards s .elite false
  | "DRIFTWOOD" | "WHITE_BEAST_STATUE" => rewards s .monster false
  | "WING_CHARM" | "LAVA_LAMP" => rewards s .monster true
  | "DINGY_RUG" =>
    -- Compare the pool selection rule, not the result of a random draw.
    let extra := p.isActiveForHooks && p.relics.any fun r => !r.isMelted && (env.runRelic r.modelId).addColorlessToCardRewards
    let main := p.characterId.entry.toLower.capitalize ++ "CardPool"
    return Json.mkObj [("pools", toJson (if extra then [main, "ColorlessCardPool"] else [main]))]
  | "PAELS_WING" => sacrifice s
  | "WAR_HAMMER" =>
    let rngs := s.nav.rngsFor p.playerId
    let owner := { p with nonCombatGenerationRng := rngs.nonCombatGeneration }
    let (after, _) ← applyVictoryRelics env.runRelic env.upgradeSpec env.cardFactory .elite (s.deckState owner) rngs.rewards
    return Json.mkObj [("deck", toJson (after.owner.deck.map face))]
  | "THE_COURIER" | "MEMBERSHIP_CARD" | "LORDS_PARASOL" => shop s (entry == "LORDS_PARASOL")
  | _ => throw s!"unknown comparison: {entry}"

-- Non-rerollable Lean offers retain the rolled cards but not the source odds label.
private def observed (arm : Json) : Except String Json := do
  let fields ← arm.getObj?
  let some rows := fields.get? "offers" | return arm
  let offers ← (← rows.getArr?).mapM fun row => do
    let values ← row.getObj?
    return Json.obj (values.erase "odds")
  return Json.obj (fields.insert "offers" (.arr offers))

private def entries := ["MEAT_CLEAVER", "SHOVEL", "MINIATURE_TENT", "JUZU_BRACELET", "BLACK_STAR",
  "WHITE_STAR", "DRIFTWOOD", "WHITE_BEAST_STATUE", "DINGY_RUG", "WING_CHARM", "LAVA_LAMP",
  "PAELS_WING", "WAR_HAMMER", "MEMBERSHIP_CARD", "THE_COURIER", "LORDS_PARASOL"]

def compare (native : Json) : Except String (List String) := do
  let runtime ← (← native.getObjVal? "identity").getObjVal? "runtime"
  unless (← native.getObjVal? "schema") == .str "sts2.run-relic-probes.v1" &&
      (← runtime.getObjVal? "game_commit") == .str "5b7e59a8" do throw "wrong probe schema or game build"
  let rows ← (← native.getObjVal? "probes").getArr?
  let mut probes : Std.HashMap String Json := {}
  for row in rows do
    let id ← (← row.getObjVal? "entry").getStr?
    if probes.contains id then throw s!"duplicate native probe: {id}"
    probes := probes.insert id row
  let base ← start
  let p ← base.singlePlayer
  for entry in entries do
    let some row := probes[entry]? | throw s!"missing native probe: {entry}"
    unless (← row.getObjVal? "seed") == .str seed &&
        (← (← row.getObjVal? "health").getObjVal? "healthy") == .bool true do throw s!"invalid probe: {entry}"
    let obtained ← Expedition.applyRelicPickupWithCustomRewards env base p.playerId (ModelId.mkRelic entry) none
    let control ← measure entry base
    let treatment ← measure entry obtained
    for (key, predicted) in [("control", control), ("treatment", treatment)] do
      let actual ← observed (← row.getObjVal? key)
      unless actual == predicted do throw s!"{entry} {key}: native {actual.compress}, Lean {predicted.compress}"
    if control == treatment then throw s!"no observed effect: {entry}"
  return entries

end Sts2Model.Examples.RunRelics

def main : IO Unit := do
  let proc ← IO.Process.output { cmd := "dotnet", args := #["run", "--no-build", "--project",
    "tools/Sts2HeadlessOracle", "--", "--probe-run-relics"] }
  unless proc.exitCode == 0 do throw (IO.userError proc.stderr)
  match Lean.Json.parse proc.stdout >>= Sts2Model.Examples.RunRelics.compare with
  | .error msg => throw (IO.userError msg)
  | .ok names => IO.println s!"{names.length} matched control/treatment pairs: {String.intercalate ", " names}"
