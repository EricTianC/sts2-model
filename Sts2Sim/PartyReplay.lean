import Sts2Model.Content.Encounters.PartyCombat
import Sts2Model.Run.PartyTreasure
import Lean.Data.Json

namespace Sts2Sim.PartyReplay

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Multiplayer

private def env := vanillaEffectEnv

private def nat (s : String) : Except String Nat :=
  s.toNat?.elim (.error s!"expected a natural number, got '{s}'") .ok

private def selection (xs : List String) : Except String (Option (List Nat)) := do
  if xs.isEmpty then return none
  return some (← xs.mapM nat)

private def coord (s : String) : Except String MapCoord := do
  let [x,y] := s.splitOn "," | throw "expected col,row"
  return ⟨← nat x, ← nat y⟩

private def ballot (s : String) : Except String (Nat × Option (List Nat)) := do
  let i :: ids := s.splitOn "," | throw "expected option[,card...]"
  return (← nat i, ← selection ids)

private def treasureVote (s : String) : Except String (Option Nat × Option (List Nat)) := do
  if s == "-" then return (none, none)
  let (i, ids) ← ballot s
  return (some i, ids)

private def choice (xs : List String) : Except String ChoiceResult := do
  match xs with
  | ["skip"] => return .skipped
  | ["index",i] => return .index (← nat i)
  | ["creature",i] => return .creature (← nat i)
  | "cards" :: ids => return .cards (← ids.mapM nat)
  | _ => throw "expected skip, index, creature or cards"

private def compactChoice (s : String) : Except String ChoiceResult := do
  match s.splitOn ":" with
  | ["skip"] => return .skipped
  | ["index",i] => return .index (← nat i)
  | ["creature",i] => return .creature (← nat i)
  | ["cards",ids] =>
    let cardIds ← if ids.isEmpty then pure [] else (ids.splitOn "+").mapM nat
    return .cards cardIds
  | _ => throw "expected skip, index:N, creature:N or cards:N+M"

private def combatInput (pid : PlayerId) (xs : List String) : Except String ExpeditionCombatInput := do
  match xs with
  | ["end"] => return .endTurn
  | "end" :: stream =>
    let answers ← stream.mapM fun answer => do
      let [who,id,result] := answer.splitOn "," | throw "expected playerId,choiceId,result"
      pure (← nat who, ← nat id, ← compactChoice result)
    return .endTurnWithChoices answers
  | ["undo"] => return .undoEndTurn
  | ["play",i] => return .playCard (← nat i)
  | ["play",i,t] => return .playCard (← nat i) (some (← nat t))
  | ["use",i] => return .usePotion (← nat i)
  | ["use",i,t] => return .usePotion (← nat i) (some (← nat t))
  | ["discard",i] => return .discardPotion (← nat i)
  | "answer" :: i :: result => return .answerCardChoice pid (← nat i) (← choice result)
  | _ => throw "invalid combat input"

private def personal (xs : List String) : Except String ExpeditionAction := do
  match xs with
  | ["grant"] => return .chooseGrant
  | "ancient" :: i :: ids => return .chooseAncientRelic (← nat i) (← selection ids)
  | "event" :: i :: ids => return .chooseEventOption (← nat i) (← selection ids)
  | ["pick","-"] => return .chooseRelicCard none
  | ["pick",i] => return .chooseRelicCard (some (← nat i))
  | ["bundle",i] => return .chooseRelicBundle (← nat i)
  | "grid" :: ids => return .chooseRelicCards (← ids.mapM nat)
  | ["tool","big"] => return .crystalSphereSetTool .big
  | ["tool","small"] => return .crystalSphereSetTool .small
  | ["click",x,y] => return .crystalSphereClick (← nat x) (← nat y)
  | ["subroom","monster"] => return .enterSubroom .monster
  | ["subroom","elite"] => return .enterSubroom .elite
  | ["subroom","boss"] => return .enterSubroom .boss
  | ["leave"] => return .leaveRoom
  | ["done"] => return .leaveRewards
  | ["skip",i] => return .skipReward (← nat i)
  | ["reroll",i] => return .rerollCardReward (← nat i)
  | ["gold",i] => return .claimGold (← nat i)
  | ["gold",i,j] => return .claimGold (← nat i) (← nat j)
  | ["potion",i] => return .claimPotion (← nat i)
  | ["potion",i,j] => return .claimPotion (← nat i) (← nat j)
  | ["card",i,k] => return .chooseCard (← nat i) (← nat k)
  | ["card",i,k,j] => return .chooseCard (← nat i) (← nat k) (← nat j)
  | ["remove",i,k] => return .claimCardRemoval (← nat i) (← nat k)
  | ["remove",i,k,j] => return .claimCardRemoval (← nat i) (← nat k) (← nat j)
  | ["relic",i] => return .claimRelic (← nat i)
  | "relic" :: i :: j :: ids => return .claimRelic (← nat i) (← nat j) (← selection ids)
  | ["sacrifice",i] => return .sacrificeCardReward (← nat i)
  | "sacrifice" :: i :: j :: ids => return .sacrificeCardReward (← nat i) (← nat j) (← selection ids)
  | ["discard",i] => return .discardPotion (← nat i)
  | ["buy-card",i] => return .buyMerchantCard (← nat i)
  | ["buy-potion",i] => return .buyMerchantPotion (← nat i)
  | "buy-relic" :: i :: ids => return .buyMerchantRelic (← nat i) (← selection ids)
  | ["purge",i] => return .removeMerchantCard (← nat i)
  | ["heal"] => return .restHeal
  | ["smith",i] => return .restSmith (← nat i)
  | ["lift"] => return .restLift
  | "dig" :: ids => return .restDig (← selection ids)
  | "cook" :: ids => return .restCook (← ids.mapM nat)
  | ["clone"] => return .restClone
  | ["kindle"] => return .restKindle
  | ["evolve"] => return .restEvolve
  | ["restore"] => return .restRestore
  | ["hatch"] => return .restHatch
  | _ => throw "invalid personal action"

private inductive Session where
  | room (r : PartyRun)
  | battle (b : PartyBattle)

private def Session.after (b : PartyBattle) : Except String Session := do
  if b.outcome == .ongoing then return .battle b
  return .room (← b.settle env)

private def Session.step (s : Session) (xs : List String) : Except String Session := do
  match s, xs with
  | .battle b, slot :: input =>
    let i ← nat slot
    let some p := b.combat.players[i]? | throw "invalid combat slot"
    Session.after (← b.act env i (← combatInput p.playerId input))
  | .room r, ["battle"] => Session.after (← startPartyCombat r)
  | .room r, "travel" :: votes => return .room (← travelParty r (← votes.mapM coord))
  | .room r, "vote" :: votes => return .room (← r.sharedEvent env (← votes.mapM ballot))
  | .room r, ["open"] => return .room (← r.openTreasure env)
  | .room r, "treasure" :: votes => return .room (← r.resolveTreasure env (← votes.mapM treasureVote))
  | .room r, ["advance"] =>
    if r.allAt .finalEvent then return .room (← r.confirmVictory env)
    return .room (← advanceParty r)
  | .room r, [slot,"mend",target] => return .room (← r.mend env (← nat slot) (← nat target))
  | .room r, slot :: "buy-blitz" :: id :: ids =>
    let i ← nat slot
    let index ← nat id
    let (some (_, e, _)) := (← Expedition.blitzChoices env (← r.atSeat i)).find? (·.1 == index)
      | throw "unavailable Blitz merchant service"
    return .room (← r.choose env i (.buyBlitz index e.kind (← selection ids)))
  | .room r, slot :: action => return .room (← r.choose env (← nat slot) (← personal action))
  | _, [] => throw "empty action"

private def card (c : CardInstance) : Json := Json.mkObj
  [("id",toJson c.instanceId), ("card",toJson c.modelId.entry), ("upgrade",toJson c.upgradeLevel)]

private def offer : ExpeditionOffer → Json
  | .gold n => Json.mkObj [("gold",toJson n)]
  | .cards xs .. => Json.mkObj [("cards",toJson (xs.map card))]
  | .rolledCards xs => Json.mkObj [("cards",toJson (xs.map fun x => Json.mkObj
    [("card",toJson x.candidate.modelId.entry),("upgraded",toJson x.upgraded)]))]
  | .potion id => Json.mkObj [("potion",toJson id.entry)]
  | .relic id => Json.mkObj [("relic",toJson id.entry)]
  | .waxRelic id => Json.mkObj [("wax_relic",toJson id.entry)]
  | .cardRemoval => toJson "remove"

private def reward (r : ExpeditionReward) : Json :=
  let options := match r with
    | .independent x _ | .rerollable x .. => [offer x]
    | .linked xs _ => xs.map offer
  Json.mkObj [("offers",toJson options),("pending",toJson (r.status == .pending))]

private def phase (s : Expedition) : Except String Json := do
  match s.phase with
  | .ancient (.choosing id xs _ _) => return Json.mkObj [("ancient",toJson id),("offers",toJson (xs.map (·.entry)))]
  | .ancient (.grants ((key,_) :: _)) => return Json.mkObj [("grant",toJson key)]
  | .ancient (.grants []) => throw "missing starting grant"
  | .event (.active ..) =>
    let view ← s.eventPage env
    return Json.mkObj [("event",toJson view.id),("shared",toJson view.spec.isShared),("page",toJson view.page),
      ("options",toJson (view.options.map fun x => if x.isLocked then none else some x.optionId))]
  | .relicCardChoice cards _ _ => return Json.mkObj [("pick",toJson (cards.map card))]
  | .relicBundleChoice xs _ => return Json.mkObj [("bundles",toJson (xs.map (·.map card)))]
  | .ancient (.grid _ xs ..)
  | .relicCardGrid xs _ | .eventCardGrid xs .. => return Json.mkObj [("grid",toJson (xs.map card))]
  | .map => return toJson "map"
  | .room => return toJson "room"
  | .combat => return toJson "combat"
  | .rewards => return toJson "rewards"
  | .nextAct => return toJson "next_act"
  | .finalEvent => return toJson "final_event"
  | .merchantRelicSelection slot => return Json.mkObj [("choose_relic",toJson slot)]
  | .merchantRemoval => return toJson "remove_card"
  | .ancient .settled => return toJson "ancient_settled"
  | .event (.settled id) => return Json.mkObj [("event_settled",toJson id)]
  | .event (.resumingCombat id page _ escaped) =>
    return Json.mkObj [("event_combat",toJson id),("page",toJson page),("escaped",toJson escaped)]
  | .crystalSphere game _ => return Json.mkObj [("cleared",toJson game.cleared)]
  | .terminal .victory => return toJson "victory"
  | .terminal .defeat => return toJson "defeat"
  | .terminal .abandoned => return toJson "abandoned"

private def shop (s : Expedition) (p : Player) : Json := Id.run do
  if let some blitz := s.blitzShop then
    let slots := blitz.entries.mapIdx fun i (e : BlitzMerchantEntry) => Json.mkObj [
      ("id", toJson i), ("entry", toJson e.kind.name), ("available", toJson (e.status == .available)),
      ("cursed", toJson e.kind.isCursed), ("model", toJson (e.modelId.map (·.entry))), ("amount", toJson e.amount)]
    return Json.mkObj [("choices_remaining", toJson blitz.choicesRemaining), ("slots", toJson slots)]
  let some stock := s.merchantStock | return .null
  let some items := stock.native | return .null
  let price := effectiveMerchantPrice env.runRelic p
  let quote := fun (q : MerchantItemQuote) => (q.modelId.entry, price q.price)
  let removal := merchantRemovalPrice s.nav.runState.config s.shopRemovals
  return Json.mkObj [("cards",toJson (items.cards.map (·.map fun q => (q.candidate.modelId.entry, price q.price)))),
    ("potions",toJson (items.potions.map (·.map quote))),("relics",toJson (items.relics.map (·.map quote))),
    ("purge",if stock.removalUsed then .null else toJson (price removal))]

private def playerJson (r : PartyRun) (slot : Nat) (p : Player) (cs : Option CombatState) : Except String Json := do
  let s ← r.atSeat slot
  let rngs := r.nav.rngsFor p.playerId
  let c := cs.bind (·.findCreature p.creatureId)
  let streams := Json.mkObj [("rewards",toJson (rngs.rewards.map (·.counter))), ("shops",toJson (rngs.shops.map (·.counter))),
    ("non_combat_generation",toJson ((p.nonCombatGenerationRng.orElse fun _ => rngs.nonCombatGeneration).map (·.counter))),
    ("transformations",toJson (rngs.transformations.map (·.counter)))]
  return Json.mkObj [("slot",toJson slot),("character",toJson p.characterId.entry),("player",toJson p.playerId),
    ("creature",toJson p.creatureId),("hp",toJson ((c.map (·.currentHp)).getD s.currentHp)),
    ("max_hp",toJson ((c.map (·.maxHp)).getD s.maxHp)),("gold",toJson p.gold),("deck",toJson (p.deck.map card)),
    ("relics",toJson (p.relics.map fun x => (x.modelId.entry,x.counter))),
    ("potions",toJson (p.potions.map (·.map (·.modelId.entry)))),("phase",← phase s),
    ("rewards",toJson (s.rewards.map reward)),("merchant",shop s p),("rng",streams),
    ("energy",toJson (p.combatState.map (·.energy))),("hand",toJson (p.combatState.map (·.piles.hand.map card))),
    ("rarity_bits",toJson s.nav.rarityOdds.currentValue.toBits.toNat),("potion_bits",toJson s.nav.potionOdds.currentValue.toBits.toNat)]

private def Session.players : Session → List Player
  | .room r => r.nav.runState.players
  | .battle b => b.combat.players

private def snapshot (session : Session) (seed : String) (ledger : Array Json) : Except String Json := do
  let (r,battle) := match session with | .room r => (r,none) | .battle b => (b.run,some b)
  let rs := r.nav.runState
  let (streams,nextId,actionId,hookId,sync) ← match battle with
    | none => pure (rs.rngSet,r.nextInstanceId,r.nextActionId,r.nextHookId,r.choiceSync)
    | some b => pure (← Expedition.combatRngs rs.rngSet b.combat,b.combat.nextInstanceId,
        b.queues.nextActionId,b.queues.nextHookId,b.sync)
  let rng : List (String × Rng) := [("upfront",streams.upfront),("shuffle",streams.shuffle),("niche",streams.niche),
    ("monster_ai",streams.monsterAi),("unknown_map",streams.unknownMap),("combat_targets",streams.combatTargets),
    ("combat_card_generation",streams.combatCardGeneration),("combat_potion_generation",streams.combatPotionGeneration),
    ("combat_card_selection",streams.combatCardSelection),("combat_energy_costs",streams.combatEnergyCosts),
    ("combat_orbs",streams.combatOrbs),("treasure",streams.treasureRoomRelics),("map_selection",r.mapSelection),
    ("event_selection",r.eventSelection)]
  let players ← session.players.zipIdx.mapM fun (p,i) => playerJson r i p (battle.map (·.combat))
  let next ← if r.allAt .map then r.nav.travelable env.runRelic else pure []
  let combat := battle.map fun b => Json.mkObj [("round",toJson b.combat.roundNumber),
    ("enemies",toJson (b.combat.enemies.map fun e => Json.mkObj [("id",toJson e.id),("enemy",toJson e.modelId.entry),
      ("hp",toJson e.currentHp),("block",toJson e.block)])),
    ("pending",toJson (b.pending.map fun (_,x) => Json.mkObj [("player",toJson x.chooser),("choice",toJson x.choiceId),
      ("candidates",toJson x.candidates),("min",toJson x.minimum),("max",toJson x.maximum)]))]
  return Json.mkObj [("seed",toJson seed),("dread",toJson rs.isDread),("act",toJson r.actId),
    ("floor",toJson rs.totalFloors),("room",toJson (reprStr rs.currentRoom)),("encounter",toJson r.encounter),
    ("next",toJson (next.map fun c => s!"{c.col},{c.row}")),("dominion",toJson (rs.dominion.map (·.entry))),
    ("treasure",toJson (r.treasureRelics.map (·.entry))),("players",toJson players),("combat",toJson combat),
    ("next_instance",toJson nextId),("next_action",toJson actionId),("next_hook",toJson hookId),
    ("choices",toJson sync.nextChoiceIds),("ledger",toJson ledger),
    ("rng",Json.mkObj (rng.map fun (name,x) => (name,toJson x.counter)))]

private def replay (seed : String) (party : PartyRun) (text : String) : Except String Json := do
  let mut cur := Session.room party
  let mut ledger := #[]
  for (line,i) in (text.splitOn "\n").zipIdx do
    let raw := line.trimAscii.toString
    if raw.isEmpty || raw.startsWith "#" then continue
    let next ← (cur.step ((raw.splitOn " ").filter (!·.isEmpty))).mapError fun msg => s!"line {i+1} ({raw}): {msg}"
    for before in cur.players, after in next.players, slot in [:cur.players.length] do
      if before.gold != after.gold then
        ledger := ledger.push (Json.mkObj [("line",toJson (i+1)),("slot",toJson slot),("action",toJson raw),
          ("delta",toJson (Int.ofNat after.gold - Int.ofNat before.gold)),("balance",toJson after.gold)])
    cur := next
  snapshot cur seed ledger

def run (seed : String) (profile : RunConfig) (path : String) (characters : List String) : IO UInt32 := do
  let start ← match prepareSeededRun seed profile characters with
    | .ok start => pure start
    | .error msg => IO.eprintln msg; return 2
  let party ← match start.begin with
    | .ok party => pure party
    | .error msg => IO.eprintln msg; return 2
  let text ← if path == "-" then (← IO.getStdin).readToEnd else IO.FS.readFile path
  match replay start.stringSeed party text with
  | .ok json => IO.println json.pretty; return 0
  | .error msg => IO.eprintln msg; return 2

end Sts2Sim.PartyReplay
