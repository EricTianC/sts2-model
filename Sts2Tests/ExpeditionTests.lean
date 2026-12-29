import Sts2Model.Run.Expedition
import Sts2Model.Content.Registry

namespace Sts2Tests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Combat Sts2Model.Content

private def start : MapCoord := ⟨3, 0⟩
private def roomA : MapCoord := ⟨2, 1⟩
private def roomB : MapCoord := ⟨2, 2⟩
private def boss : MapCoord := ⟨3, 3⟩
private def secondBoss : MapCoord := ⟨3, 4⟩
private def dangling : MapCoord := ⟨4, 2⟩

private def map1 : ActMap :=
  { startPoint := start, bossPoint := boss, secondBossPoint := some secondBoss
    points := [⟨start, .ancient, [roomA]⟩, ⟨roomA, .monster, [roomB, dangling]⟩,
      ⟨roomB, .monster, [boss]⟩, ⟨boss, .boss, [secondBoss]⟩, ⟨secondBoss, .boss, []⟩] }

private def map2 : ActMap :=
  { startPoint := start, bossPoint := boss
    points := [⟨start, .ancient, [boss]⟩, ⟨boss, .boss, []⟩] }

private def strike : CardInstance :=
  { instanceId := 1, ownerId := 1, modelId := ModelId.mkCard "STRIKE_DEFECT", cardType := .attack
    rarity := .basic, targetType := .anyEnemy, energyCost := CardEnergyCost.mkCanonical 1
    baseDamage := Dec.ofNat 6, tags := [.strike] }

private def defend : CardInstance :=
  { instanceId := 2, ownerId := 1, modelId := ModelId.mkCard "DEFEND_DEFECT", cardType := .skill
    rarity := .basic, targetType := .self, energyCost := CardEnergyCost.mkCanonical 1
    baseBlock := Dec.ofNat 5, gainsBlock := true }

private def initial : Expedition :=
  { currentHp := 53, maxHp := 75, actCount := 2
    nav :=
      { actMap := map1, currentCoord := start
        unknownOdds := { monsterOdds := Dec.ofScaled 50 2 }
        runState := { players := [
          { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT"
            baseOrbSlots := 3, deck := [strike, defend] }] } } }

private def target (hp : Nat) (model : String := "CULTIST") : Creature :=
  { id := 200, side := .enemy, modelId := ModelId.mkMonster model, currentHp := hp, maxHp := hp }

private def encounter (rewards : List ExpeditionReward := []) : ExpeditionEncounter :=
  { id := ⟨"ENCOUNTER", "EXPEDITION_EXAMPLE"⟩, enemies := [target 6], rewards := rewards }

private def go (s : Expedition) (a : ExpeditionAction) : Except String Expedition :=
  s.step vanillaEffectEnv a

private def check (test : Bool) (name : String) : Except String Unit :=
  unless test do throw name

private def rejects (s : Expedition) (a : ExpeditionAction) : Bool :=
  match go s a with
  | .error _ => true
  | .ok _ => false

private def play (s : Expedition) (card : CardInstance) (target : Option CreatureId := none) : Except String Expedition := do
  let some pcs := s.combat.bind (·.findPlayer 1) |>.bind (·.combatState) | throw "no combat hand"
  let some c := pcs.piles.hand.find? (·.modelId == card.modelId) | throw s!"missing {card.modelId.entry}"
  go s (.combatInput (.playCard c.instanceId target))

private def atFirstPoint : Except String Expedition := go initial (.enterPoint start .event)

private def advanceToA : Except String Expedition := do
  let s ← atFirstPoint
  let s ← go s .leaveRoom
  go s (.enterPoint roomA .monster)

private def win (s : Expedition) : Except String Expedition := do
  let s ← go s (.startEncounter (encounter []))
  let s ← play s strike (some 200)
  go s .leaveRewards

private def capacitor : CardInstance :=
  { instanceId := 0, ownerId := 1, modelId := ModelId.mkCard "CAPACITOR", cardType := .power
    rarity := .uncommon, targetType := .self, energyCost := CardEnergyCost.mkCanonical 1 }

private def csv (xs : List Nat) : String := String.intercalate "," (xs.map toString)
private def bit (b : Bool) : Nat := if b then 1 else 0

/-- Two ordinary fights and separate Boss, act and final-event transitions. -/
private def expeditionRoute : Except String (List String) := do
  let aRoom ← advanceToA
  let a ← go aRoom (.startEncounter (encounter [.independent (.gold 12), .independent (.cards [strike, capacitor])]))
  let a ← play a defend
  let aBlock := (a.combat.bind (·.findCreature 101)).map (·.block) |>.getD 0
  check (aBlock == 5) "block in A"
  let a ← play a strike (some 200)
  check (a.phase == .rewards && a.combat.isNone && a.currentHp == 53 && a.maxHp == 75) "won A"
  let pendingRejected := rejects a .leaveRewards
  let invalidChoiceRejected := rejects a (.chooseCard 1 2)
  check (pendingRejected && invalidChoiceRejected) "unresolved and invalid card index"
  let a ← go a (.claimGold 0)
  let duplicateGold := rejects a (.claimGold 0)
  check (a.nav.runState.gold == 111 && duplicateGold) "gold only once"
  let a ← go a (.chooseCard 1 1)
  let duplicateCard := rejects a (.chooseCard 1 0)
  check duplicateCard "card only once"
  let aEvidence := csv [initial.nav.runState.gold, aBlock, a.nav.runState.gold, bit invalidChoiceRejected,
    bit duplicateGold, bit duplicateCard, bit pendingRejected]
  let a ← go a .leaveRewards
  let danglingRejected := rejects a (.enterPoint dangling .monster)
  let absentRejected := rejects a (.enterPoint boss .boss)
  check (danglingRejected && absentRejected) "dangling and absent edges"
  let b ← go a (.enterPoint roomB .monster)
  let b ← go b (.startEncounter (encounter [.independent (.cards [strike])]))
  let some player := b.combat.bind (·.findPlayer 1) | throw "no B player"
  let some pcs := player.combatState | throw "no B combat state"
  let decks := player.deck.map (·.modelId)
  let fresh := pcs.piles.draw.isEmpty && pcs.piles.discard.isEmpty && pcs.piles.exhaust.isEmpty && pcs.piles.play.isEmpty &&
    pcs.piles.hand.all (fun c => c.energyCost.localModifiers.isEmpty && !player.deck.any (·.instanceId == c.instanceId))
  let bBlock := (b.combat.bind (·.findCreature 101)).map (·.block) |>.getD 999
  check (decks == [strike.modelId, defend.modelId, capacitor.modelId] &&
    pcs.piles.hand.length == 3 && fresh && bBlock == 0 && b.currentHp == 53 && b.maxHp == 75 &&
    pcs.orbQueue.capacity == 3 && pcs.energy == 3 && b.nav.runState.gold == 111) "fresh B combat"
  let combatHp := (b.combat.bind (·.findCreature 101)).map (·.currentHp) |>.getD 0
  check (combatHp == b.currentHp) "combat HP carries across rooms"
  let bHp := b.currentHp
  let bMax := b.maxHp
  let b ← play b capacitor
  let some charged := b.combat.bind (·.findPlayer 1) |>.bind (·.combatState) | throw "missing charged player"
  check (charged.orbQueue.capacity == 5) "CAPACITOR in B"
  let b ← play b strike (some 200)
  let b ← go b (.skipReward 0)
  let skipRejected := rejects b (.chooseCard 0 0)
  let afterSkip := b.nav.runState.players.head?.map (·.deck.length) |>.getD 0
  check (skipRejected && afterSkip == 3) "B skip"
  let bEvidence := csv [bHp, bMax, bBlock, pcs.energy, pcs.piles.hand.length, pcs.orbQueue.capacity,
    charged.orbQueue.capacity, decks.length, (decks.filter (· == capacitor.modelId)).length, bit fresh,
    bit skipRejected, afterSkip]
  let b ← go b .leaveRewards
  let c ← go b (.enterPoint boss .boss)
  let c ← win c
  let firstBossMap := c.phase == .map && rejects c (.enterNextAct map2)
  check firstBossMap "first Boss does not skip second"
  let c ← go c (.enterPoint secondBoss .boss)
  let c ← win c
  let act1Floors := c.nav.runState.totalFloors
  check (c.phase == .nextAct && act1Floors == 5) "second Boss completes act"
  let c ← go c (.enterNextAct map2)
  let actReset := c.nav.visited.isEmpty && c.nav.currentCoord == map2.startPoint &&
    c.nav.runState.totalFloors == act1Floors && c.nav.unknownOdds.monsterOdds == c.nav.unknownOdds.baseMonsterOdds
  check actReset "reset act navigation"
  let c ← go c (.enterPoint start .event)
  let c ← go c .leaveRoom
  let c ← go c (.enterPoint boss .boss)
  let c ← win c
  let earlyVictoryRejected := c.phase == .nextAct && rejects c .confirmVictory
  check earlyVictoryRejected "cannot win from rewards or Boss"
  let c ← go c .enterFinalEvent
  let reachedEvent := c.phase == .finalEvent
  check (reachedEvent && c.nav.runState.totalFloors == 7) "final event adds no map floor"
  let c ← go c .confirmVictory
  let victory := c.phase == .terminal .victory
  let closed := rejects c .abandon
  check (victory && closed) "terminal is closed"
  pure [aEvidence, bEvidence, csv [bit danglingRejected, bit absentRejected, bit firstBossMap,
    act1Floors, bit actReset, bit earlyVictoryRejected, bit reachedEvent, c.nav.runState.totalFloors,
    bit victory, bit closed]]

/-- A double-boss boundary witness with already resolved offers, not a generated act. -/
def bossRewardProjection (lastAct : Bool) : Except String String := do
  let route : ActMap :=
    { map1 with points := [⟨start, .ancient, [boss]⟩, ⟨boss, .boss, [secondBoss]⟩,
                          ⟨secondBoss, .boss, []⟩] }
  let seed := { initial with nav.actMap := route, nav.runState.currentActIndex := if lastAct then 1 else 0 }
  let atStart ← go seed (.enterPoint start .event)
  let first ← go (← go atStart .leaveRoom) (.enterPoint boss .boss)
  let defaults : List ExpeditionReward := [.independent (.gold 100)]
  let runBoss (room : Expedition) (extra : List ExpeditionReward) : Except String (Nat × Expedition) := do
    let resolved := encounter extra
    if lastAct then
      match go room (.startEncounter { resolved with defaultBossRewards := defaults }) with
      | .error "default boss rewards require a boss before the last act" => pure ()
      | _ => throw "last-act boss accepted default rewards"
    let opened ← go room (.startEncounter { resolved with defaultBossRewards := if lastAct then [] else defaults })
    let won ← play opened strike (some 200)
    check (won.phase == .rewards && rejects won .enterFinalEvent) "boss bypassed Proceed"
    let mut settled := won
    for i in [:won.rewards.length] do
      settled ← go settled (.claimGold i)
    return (won.rewards.length, ← go settled .leaveRewards)
  let (firstRewards, between) ← runBoss first []
  check (between.phase == .map && rejects between .enterFinalEvent &&
    rejects between (.enterNextAct map2)) "first boss skipped the second"
  let second ← go between (.enterPoint secondBoss .boss)
  -- RoyaltiesPower.cs:14–17 permits extra gold on a last-act boss; it is already resolved here.
  let (secondRewards, after) ← runBoss second [.independent (.gold 30)]
  check (after.phase == .nextAct && rejects after .confirmVictory) "second boss skipped Architect"
  let label ← if lastAct then do
    check (rejects after (.enterNextAct map2)) "last act opened another map"
    let architect ← go after .enterFinalEvent
    let done ← go architect .confirmVictory
    check (done.phase == .terminal .victory && done.nav.runState.gold == after.nav.runState.gold &&
      done.nav.runState.totalFloors == 3) "wrong Architect terminal"
    pure "victory"
  else do
    check (rejects after .enterFinalEvent) "earlier boss opened Architect"
    let next ← go after (.enterNextAct map2)
    check (next.phase == .map && next.nav.runState.currentActIndex == 1) "earlier boss did not open next act"
    pure "nextAct"
  return s!"{firstRewards}:{between.nav.runState.gold}|{secondRewards}:{after.nav.runState.gold}|{label}"

private def expeditionBoundaryCases : Except String (List String) := do
  let event ← atFirstPoint
  let wrongPhase := rejects event (.enterPoint roomA .monster)
  check wrongPhase "must finish room before moving"
  let child ← go event (.enterSubroom .monster)
  let child ← go child (.restoreRewards [.linked [.gold 2, .cards [defend]]] true)
  let restoreFloor := child.nav.runState.totalFloors
  let noRestart := child.combat.isNone && rejects child (.startEncounter (encounter []))
  check (restoreFloor == 1 && noRestart) "restore combat reward boundary without another floor or battle"
  let child ← go child (.claimGold 0)
  let linkedGold := child.nav.runState.gold
  let linkedClosed := rejects child (.chooseCard 0 0 1)
  check (linkedClosed && linkedGold == 101) "linked alternative is closed"
  let parent ← go child .leaveRewards
  let parentResumed := parent.phase == .room && parent.nav.runState.currentRoom == .event && parent.nav.visited == [start]
  check parentResumed "resume parent"
  let a ← advanceToA
  let lethalEnemy := { target 80 "COOP_GUARDIAN" with monster := some { modelId := ModelId.mkMonster "COOP_GUARDIAN" } }
  let a ← go { a with currentHp := 1 } (.startEncounter { encounter [.independent (.gold 12)] with enemies := [lethalEnemy] })
  let lost ← go a (.combatInput .endTurn)
  let defeat := lost.phase == .terminal .defeat && rejects lost (.claimGold 0)
  check (defeat && lost.currentHp == 0 && lost.rewards.isEmpty && lost.nav.runState.gold == 99)
    "defeat does not offer rewards"
  pure [csv [bit wrongPhase, restoreFloor, bit noRestart, linkedGold, bit linkedClosed, bit parentResumed],
    csv [lost.currentHp, lost.nav.runState.gold, lost.rewards.length, bit defeat]]

def expeditionReferenceProjection : String :=
  match expeditionRoute, expeditionBoundaryCases with
  | .ok route, .ok boundaries => String.intercalate "|" (route ++ boundaries)
  | .error e, _ | _, .error e => s!"EXPEDITION_ERROR: {e}"

/-- Projection of a resolved room relic acquisition through `Expedition.step`. -/
def expeditionPickupProjection (player : Player) (mid : ModelId)
    (selected : Option (List CardInstanceId)) (nonCombatRng : Option Rng) (gold : Nat) :
    Except String (String × Option Rng × Nat) := do
  let event ← atFirstPoint
  let player := { player with combatState := none }
  let nav := { event.nav with runState.players := [player], runState.gold := gold }
  let nav := nav.setPlayerRngs player.playerId { nonCombatGeneration := nonCombatRng }
  let result ← go { event with nav } (.obtainRelic mid selected)
  let some owner := result.nav.runState.players.head? | throw "missing relic owner"
  let list := fun xs : List String => if xs.isEmpty then "-" else String.intercalate "," xs
  let deck := owner.deck.map fun c =>
    let entry := c.enchantment.elim "-" (·.modelId.entry)
    let amount := c.enchantment.elim 0 (·.amount)
    s!"{c.instanceId}@{entry}:{amount}:{bit (c.hasKeyword .exhaust)}"
  return (s!"{list (owner.relics.map (·.modelId.entry))}|{list deck}",
    (result.nav.rngsFor owner.playerId).nonCombatGeneration, result.nav.runState.gold)

private def expeditionCombatPersistence : Except String Unit := do
  let modded : CardInstance :=
    { instanceId := 3, ownerId := 1, modelId := ModelId.mkCard "MODDED", cardType := .skill
      rarity := .rare, targetType := .self, energyCost := CardEnergyCost.mkCanonical 0 }
  let room ← advanceToA
  let some p := room.nav.runState.players.head? | throw "missing deck"
  let p := { p with
    deck := p.deck ++ [modded, { modded with instanceId := 4 }]
    potions := [some { modelId := ModelId.mkPotion "BLOCK_POTION" }, some { modelId := ModelId.mkPotion "FRUIT_JUICE" }] }
  let a ← go { room with nav.runState.players := [p] }
    (.startEncounter { encounter [] with enemies := [target 6 "SEAPUNK"] })
  let a ← go a (.combatInput .endTurn)
  let a ← go a (.combatInput (.usePotion 0))
  let a ← go a (.combatInput (.usePotion 1))
  let a ← play a modded
  let some aP := a.combat.bind (·.findPlayer 1) | throw "missing A combat player"
  let some aPcs := aP.combatState | throw "missing A combat state"
  let cost (c : CardInstance) := c.energyCost.getWithModifiers c.isCanonical
  check ((aPcs.piles.hand.find? (·.modelId == modded.modelId)).map cost == some 0 &&
    (aPcs.piles.discard.find? (·.modelId == modded.modelId)).map cost == some 1 &&
    aPcs.orbQueue.capacity == 4 && (aP.deck.filter (·.modelId == modded.modelId)).all (fun c => cost c == 0))
    "MODDED updates only the played instance"
  let a ← play a strike (some 200)
  let some after := a.nav.runState.players.head? | throw "missing committed player"
  check (a.currentHp == 47 && a.maxHp == 80 && after.potions == [none, none] && after.deck == p.deck &&
    after.combatState.isNone && a.combat.isNone) "victory commits HP, max HP and used potions, not combat cards"
  let a ← go a .leaveRewards
  let b ← go a (.enterPoint roomB .monster)
  let b ← go b (.startEncounter (encounter []))
  let some bc := b.combat | throw "missing next combat"
  let some bcPlayer := bc.findPlayer 1 | throw "missing next combat player"
  let some bPcs := bcPlayer.combatState | throw "missing next combat piles"
  let twins := bPcs.piles.hand.filter (·.modelId == modded.modelId)
  check ((bc.findCreature 101).map (fun c => (c.currentHp, c.maxHp)) == some (47, 80) &&
    bcPlayer.potions == [none, none] &&
    twins.length == 2 && twins.all (fun c => cost c == 0) && bPcs.orbQueue.capacity == 3 &&
    bc.shuffleRng == some (a.nav.runState.rngSet.shuffle.nextULong).2)
    "fresh fight resets both costs and orb capacity, advances run shuffle, and carries health/items"

private def expeditionSovereignBladeTargeting : Except String Unit := do
  let seeking :=
    { capacitor with modelId := ModelId.mkCard "SEEKING_EDGE", instanceId := 3 }
  let room ← advanceToA
  let some p := room.nav.runState.players.head? | throw "missing deck"
  let other := { target 40 with id := 201 }
  let s ← go { room with nav.runState.players := [{ p with deck := seeking :: p.deck }] }
    (.startEncounter { encounter [] with enemies := [target 40, other] })
  let s ← play s seeking
  let some pcs := s.combat.bind (·.findPlayer 1) |>.bind (·.combatState) | throw "missing combat hand"
  let some blade := pcs.piles.hand.find? (·.modelId.entry == "SOVEREIGN_BLADE") | throw "missing generated blade"
  let s ← go s (.combatInput (.playCard blade.instanceId none))
  check (s.combat.any (fun cs => cs.enemies.map (·.currentHp) == [23, 23]))
    "Seeking Edge targets the whole enemy side without a selected target"

private def expeditionGoopyPersistence : Except String Unit := do
  let amount (c : CardInstance) := c.enchantment.map (·.amount)
  let enchanted := { defend with tags := [.defend] }
  let other := { enchanted with instanceId := 3 }
  let claw := ModelId.mkRelic "PAELS_CLAW"
  let event ← atFirstPoint
  let some p := event.nav.runState.players.head? | throw "missing deck"
  let event ← go { event with nav.runState.players := [{ p with deck := [strike, enchanted, other] }] }
    (.obtainRelic claw)
  let map ← go event .leaveRoom
  let a ← go map (.enterPoint roomA .monster)
  let a ← go a (.startEncounter (encounter []))
  check (rejects a (.obtainRelic claw)) "cannot run a room pickup from combat"
  let findCopy (s : Expedition) : Except String CardInstance := do
    let some p := s.combat.bind (·.findPlayer 1) | throw "missing combat player"
    let some c := p.combatState.bind (fun pcs =>
      pcs.piles.hand.find? (·.deckVersionId == some enchanted.instanceId)) | throw "missing linked copy"
    return c
  let copy ← findCopy a
  let a ← go a (.combatInput (.playCard copy.instanceId))
  check (a.combat.any (fun cs => (cs.findCreature 101).any (·.block == 5))) "initial Goopy block"
  let a ← play a strike (some 200)
  let some p := a.nav.runState.players.head? | throw "missing persistent player"
  check (p.deck.map amount == [none, some 2, some 1]) "only the linked deck card grows"
  let a ← go a .leaveRewards
  let b ← go a (.enterPoint roomB .monster)
  let b ← go b (.startEncounter (encounter []))
  let fresh ← findCopy b
  check (fresh.instanceId != copy.instanceId && amount fresh == some 2) "new combat copies persisted Goopy"
  let b ← go b (.combatInput (.playCard fresh.instanceId))
  check (b.combat.any (fun cs => (cs.findCreature 101).any (·.block == 6))) "persisted Goopy block"

private def expeditionRewardDeckModifiers : Except String Unit := do
  let event ← atFirstPoint
  let event ← go event (.obtainRelic (ModelId.mkRelic "FRESNEL_LENS"))
  let event ← go event (.obtainRelic (ModelId.mkRelic "TOXIC_EGG"))
  let event ← go event .leaveRoom
  let room ← go event (.enterPoint roomA .monster)
  let reward := ExpeditionReward.independent (.cards [defend] true)
  let restored ← go room (.restoreRewards [reward])
  check (restored.rewards == [reward]) "restored offers are not generated a second time"
  let a ← go room (.startEncounter (encounter [reward]))
  let a ← play a strike (some 200)
  let nimble (c : CardInstance) :=
    c.enchantment.any (fun e => e.modelId == ModelId.mkEnchantment "NIMBLE" && e.amount == 2)
  let [.independent (.cards [offered] true false) .pending] := a.rewards
    | throw "missing populated reward"
  check (nimble offered && offered.upgradeLevel == 0) "NoHookUpgrades skips Egg but not lens"
  let a ← go a (.chooseCard 0 0)
  let some owner := a.nav.runState.players.head? | throw "missing owner"
  let some acquired := owner.deck.getLast? | throw "missing acquired card"
  check (nimble acquired && acquired.upgradeLevel == 1 && acquired.baseBlock.truncate == 8)
    "add-to-deck Egg upgrades without overwriting the offered enchantment"
  let a ← go a .leaveRewards
  let b ← go a (.enterPoint roomB .monster)
  let b ← go b (.startEncounter (encounter []))
  let some pcs := b.combat.bind (·.findPlayer 1) |>.bind (·.combatState) | throw "missing hand"
  let some card := pcs.piles.hand.find? (·.deckVersionId == some acquired.instanceId) | throw "missing reward copy"
  let b ← go b (.combatInput (.playCard card.instanceId))
  check (b.combat.any (fun cs => (cs.findCreature 101).any (·.block == 10)))
    "reward and insertion effects both reach the next battle"

private def expeditionRewardRngThreadsAcrossOffers : Except String Unit := do
  let event ← atFirstPoint
  let rewardsSeed := Rng.ofSeed 1
  let pickupSeed := Rng.ofSeed 64
  let event := { event with nav := event.nav.setPlayerRngs 1 {
    rewards := some rewardsSeed, nonCombatGeneration := some pickupSeed } }
  let event ← go event (.obtainRelic (ModelId.mkRelic "BEAUTIFUL_BRACELET"))
  let rngs := event.nav.rngsFor 1
  check (rngs.rewards == some rewardsSeed && rngs.nonCombatGeneration == some pickupSeed.nextULong.2)
    "Bracelet advances only NonCombatGeneration"
  let event ← go event (.obtainRelic (ModelId.mkRelic "WING_CHARM"))
  let map ← go event .leaveRoom
  let room ← go map (.enterPoint roomA .monster)
  let offers := [ExpeditionReward.independent (.cards [strike, defend, capacitor]),
    .linked [.gold 3, .cards [defend, strike]]]
  let a ← go room (.startEncounter (encounter offers))
  let a ← play a strike (some 200)
  let swift (c : CardInstance) := c.enchantment.any (fun e => e.modelId == ModelId.mkEnchantment "SWIFT" && e.amount == 1)
  let [.independent (.cards [offeredStrike, offeredDefend, offeredCapacitor] _ _) _,
       .linked [_, .cards [secondDefend, secondStrike] _ _] _] := a.rewards
    | throw "missing reward slots"
  check (!swift offeredStrike && !swift offeredDefend && swift offeredCapacitor &&
    !swift secondDefend && swift secondStrike) "Wing Charm samples each live reward once in order"
  let streams := a.nav.rngsFor 1
  check (streams.rewards == some rewardsSeed.nextULong.2.nextULong.2 &&
    streams.nonCombatGeneration == rngs.nonCombatGeneration) "only Rewards advances twice"
  let a ← go a (.chooseCard 1 1 1)
  check ((a.nav.runState.players.head?.bind (·.deck.getLast?)).any swift) "claimed card keeps reward enchantment"
  check ((a.nav.rngsFor 1).rewards == streams.rewards) "claim does not sample the reward again"

private def expeditionConsumableRewardRelics : Except String Unit := do
  let first : MapCoord := ⟨1, 1⟩
  let second : MapCoord := ⟨1, 2⟩
  let map := { map1 with points := [⟨start, .ancient, [first]⟩,
    ⟨first, .treasure, [second]⟩, ⟨second, .treasure, [roomA]⟩] ++ map1.points.drop 1 }
  let tress := ModelId.mkRelic "SILKEN_TRESS"
  let silver := ModelId.mkRelic "SILVER_CRUCIBLE"
  let event ← atFirstPoint
  let s ← go { event with nav.actMap := map } (.obtainRelic tress)
  check (s.nav.runState.gold == 0) "Silken Tress removes all gold on pickup"
  let s ← go s (.obtainRelic silver)
  let s ← go s .leaveRoom
  let s ← go s (.enterPoint first .treasure)
  check (rejects s (.obtainRelic (ModelId.mkRelic "GLITTER"))) "the first chest cannot grant a relic"
  let s ← go s .leaveRoom
  let s ← go s (.enterPoint second .treasure)
  check (s.nav.runState.players.head?.any (shouldGenerateTreasure vanillaRunRelicRegistry)) "the second chest is enabled"
  let s ← go s .leaveRoom
  let room ← go s (.enterPoint roomA .monster)
  let offers := ([ [defend], [strike], [], [defend] ] : List (List CardInstance)).map fun cs =>
    ExpeditionReward.independent (.cards cs true)
  let restored ← go room (.restoreRewards offers)
  check (restored.nav.runState.players == room.nav.runState.players && restored.rewards == offers)
    "restored rewards do not spend charges"
  let a ← go room (.startEncounter (encounter offers))
  let a ← play a strike (some 200)
  let [.independent (.cards [firstCard] ..) _, .independent (.cards [secondCard] ..) _,
    .independent (.cards [] ..) _, .independent (.cards [lastCard] ..) _] := a.rewards
    | throw "missing reward batches"
  check (firstCard.upgradeLevel == 1 && firstCard.enchantment.any (·.modelId == ModelId.mkEnchantment "GLAM") &&
      secondCard.upgradeLevel == 1 && secondCard.enchantment.isNone && lastCard.upgradeLevel == 0 &&
      lastCard.enchantment.isNone)
    "Tress is spent once and Silver upgrades only the first three batches, including the empty batch"
  let some p := a.nav.runState.players.head? | throw "missing reward owner"
  check ((p.relics.find? (·.modelId == tress)).any (·.internalData.getBoolD InternalKey.relicUsedUp))
    "Silken Tress stays disabled after the first card reward"
  check ((p.relics.find? (·.modelId == silver)).any (fun r => r.counter == 3 && r.internalData.getNatD InternalKey.treasureRoomsEntered 0 == 2))
    "reward and treasure counters both persist out of combat"

private def expeditionLavaLampRewards : Except String Unit := do
  let lamp := ModelId.mkRelic "LAVA_LAMP"
  let state (s : Expedition) : Option Int := do
    let owner ← (s.combat.map (·.players) |>.getD s.nav.runState.players).head?
    return (← owner.relics.find? (·.modelId == lamp)).counter
  let event ← atFirstPoint
  let s ← go event (.obtainRelic lamp)
  check (state s == some 0) "obtained Lava Lamp is clean"
  let s ← go s .leaveRoom
  let s ← go s (.enterPoint roomA .monster)
  let mid := ModelId.mkMonster "DAMP_CULTIST"
  let rewards := [ExpeditionReward.independent (.cards [defend])]
  let fight := { encounter rewards with enemies := [
    { target 6 "DAMP_CULTIST" with monster := some { modelId := mid, currentMoveId := "DARK_STRIKE_MOVE" } }] }
  let s ← go s (.startEncounter fight)
  let s ← go s (.combatInput .endTurn)
  check (state s == some 1) "enemy attack spoils only the current combat"
  let s ← play s strike (some 200)
  check (state s == some 1 && s.rewards == rewards) "damaged victory offers the unupgraded card"
  let s ← go s (.skipReward 0)
  let s ← go s .leaveRewards
  let s ← go s (.enterPoint roomB .monster)
  let restored ← go s (.restoreRewards rewards)
  check (restored.rewards == rewards && state restored == some 1) "restored rewards do not reset or reapply Lava Lamp"
  let s ← go s (.startEncounter fight)
  check (state s == some 0) "a new combat resets Lava Lamp after setup"
  let s ← play s strike (some 200)
  let [.independent (.cards [upgraded] ..) _] := s.rewards | throw "missing Lava Lamp offer"
  check (state s == some 0 && upgraded.upgradeLevel == 1 && upgraded.baseBlock == Dec.ofNat 8)
    "clean victory offers an upgrade"

private def passed (result : Except String α) : Bool :=
  match result with
  | .ok _ => true
  | .error _ => false

def allExpeditionTests : List (String × Bool) :=
  [("expedition_cross_room_act_and_final_event", passed expeditionRoute),
   ("expedition_restore_linked_subroom_and_defeat", passed expeditionBoundaryCases),
   ("expedition_persists_hp_items_not_combat_costs", passed expeditionCombatPersistence),
   ("expedition_sovereign_blade_targeting", passed expeditionSovereignBladeTargeting),
   ("expedition_goopy_persists_linked_deck_amount", passed expeditionGoopyPersistence),
   ("expedition_reward_modifier_then_fresh_deck_add", passed expeditionRewardDeckModifiers),
   ("expedition_independent_reward_enchantment_rng", passed expeditionRewardRngThreadsAcrossOffers),
   ("expedition_consumable_reward_relics", passed expeditionConsumableRewardRelics),
   ("expedition_lava_lamp_rewards", passed expeditionLavaLampRewards)]

end Sts2Tests
