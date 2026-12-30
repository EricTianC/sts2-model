import Sts2Model.Content.Registry
import Sts2Model.Replay.TraceCodec.Encode
import Sts2Model.Run.Acquisition
import Sts2Sim.ReplayWorker.Session
import Sts2Sim.ReplayWorker.Intents

/-! Recorder-visible combat checkpoints and single-step predictions. Projection never advances the driver. -/
namespace Sts2Sim.ReplayWorker

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Content Sts2Model.Combat
open Sts2Model.Replay

private def showPile (net : CardInstanceId → Except String Nat)
    (cards : List CardInstance) : Except String Json := do
  let values ← cards.mapM fun c => do
    let index ← net c.instanceId
    pure (Json.arr #[toJson index, toJson c.modelId.entry, toJson c.upgradeLevel])
  return toJson values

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

private def cardState (c : CardInstance) : Json :=
  let w := encodeCard c
  let enchant := c.enchantment.map fun e => Json.arr #[toJson e.modelId.entry, toJson e.amount,
    toJson e.disabled, if e.modelId.entry == "MOMENTUM" then toJson e.momentumDamage else .null]
  Json.mkObj [("entry", toJson c.modelId.entry), ("upgrade", toJson c.upgradeLevel),
    ("energy", Json.arr #[toJson w.baseCost, toJson w.costsX, toJson w.energyCostModifiers]),
    ("star", Json.arr #[toJson w.starCost, toJson w.starCostX, toJson w.temporaryStarCosts]),
    ("keywords", toJson w.keywords.mergeSort), ("tags", toJson w.tags.mergeSort),
    ("enchantment", toJson enchant), ("affliction", toJson (c.affliction.map (·.modelId.entry))),
    ("replay", toJson [w.baseReplayCount, w.extraReplayThisTurn]), ("single_turn_sly", toJson c.singleTurnSly),
    ("exhaust_on_next_play", toJson c.exhaustOnNextPlay)]

-- CardModel.cs:1302–1329. Resolve the global keyword sources once per
-- checkpoint. Only combat copies see their grants; never mutate local keywords.
private def combatCardState (cs : CombatState) : CardInstance → Json :=
  let reg := vanillaBehaviorRegistry cs
  let grants := (Sts2Model.Hook.snapshotCombatListeners cs).map fun ref =>
    (reg ref.modelId).tryModifyKeywordsInCombat (Sts2Model.Hook.resolveListenerCtx cs ref) cs
  fun card => cardState (grants.foldl (fun acc grant =>
    (grant card).foldl CardInstance.addKeyword acc) card)

-- CardModel.cs:2123–2163, Hook.cs:329–344. Each power removes its own
-- capture in AfterCardPlayed, possibly before a later listener pauses.
private def playedAmounts (net : CardInstanceId → Except String Nat)
    (pending : List (Nat × PendingCardChoice)) (p : PowerInstance) : Except String Json := do
  let mut amounts : List (String × Json) := []
  for (_, choice) in pending do
    for task in choice.continuation.tail do
      let active := match task with
        | .finishEffect play _ | .finishEnchantment play _ => some play
        | .afterPlay play _ remaining =>
          if remaining.contains (.power p.ownerId p.instanceId p.modelId) then some play else none
        | _ => none
      let some play := active | continue
      let some (_, amount) := play.capturedPowerAmounts.find? (·.1 == p.instanceId) | continue
      let index := toString (← net play.cardId)
      if amounts.any (·.1 == index) then throw s!"duplicate {p.modelId.entry} capture for card {index}"
      amounts := (index, toJson amount) :: amounts
  return Json.mkObj amounts

private def powerState (net : CardInstanceId → Except String Nat)
    (pending : List (Nat × PendingCardChoice)) (p : PowerInstance) : Except String Json := do
  let d := p.internalData
  let bound := (d.getOptOptNat InternalKey.boundAttackSource).isSome
  let extra : List (String × Json) ← match p.modelId.entry with
    | "AFTERIMAGE_POWER" | "CALAMITY_POWER" | "GRAVITY_POWER" | "MONOLOGUE_POWER" | "OBLIVION_POWER"
    | "SERPENT_FORM_POWER" | "STORM_POWER" | "STRANGLE_POWER" | "SUBROUTINE_POWER" => do
      pure [("amountsForPlayedCards", ← playedAmounts net pending p)]
    | "RUPTURE_POWER" => do
      -- RupturePower.cs:41–64: each active card holds its own accumulated
      -- Strength, including zero until the first hit. This is not a captured stack count.
      let played ← d.entries.filterMapM fun (key, value) => do
        unless key.startsWith InternalKey.rupturePlayedCardPrefix do return none
        let some id := (key.drop InternalKey.rupturePlayedCardPrefix.length).toString.toNat?
          | throw "invalid Rupture card"
        let .int amount := value | throw "invalid Rupture amount"
        return some (toString (← net id), toJson amount)
      pure [("playedCards", Json.mkObj played)]
    | "DAMPEN_POWER" => do
      let levels ← d.entries.filterMapM fun (key, value) => do
        unless key.startsWith InternalKey.dampenLevelPrefix do return none
        let some id := (key.drop InternalKey.dampenLevelPrefix.length).toString.toNat? | throw "invalid Dampen card"
        let .nat level := value | throw "invalid Dampen level"
        return some (toString (← net id), toJson level)
      pure [("casters", toJson (d.getNatListD InternalKey.dampenCasters).mergeSort), ("levels", Json.mkObj levels)]
    | "ENCORE_POWER" => do
      let playing ← (d.getNatListD InternalKey.encoreBeingPlayed).mapM net
      pure [("cardsBeingPlayed", toJson playing), ("numberOfCardsPlayedSinceApplied", toJson (d.getNatD InternalKey.encoreCardsPlayed))]
    | _ => pure <| match p.modelId.entry with
      | "IMPALED_POWER" => (ImpaledArrows.fromData d).elim [] fun arrows => [("impaled", toJson arrows)]
      | "DARK_EMBRACE_POWER" => [("etherealCount", toJson (d.getNatD InternalKey.darkEmbraceEtherealCount))]
      | "SKITTISH_POWER" => [("hasGainedBlockThisTurn", toJson (d.getBoolD InternalKey.skittishTriggered))]
      | "LULLABY_POWER" => [("paidCompletions", toJson (d.getNatListD InternalKey.lullabyPaidCompletions).mergeSort)]
      | "AUTOMATION_POWER" => [("cardsLeft", toJson (d.getNatD InternalKey.drawsUntilTrigger 10))]
      | "CACOPHONY_POWER" => [("cardsLeft", toJson (d.getNatD InternalKey.drawsUntilTrigger 33))]
      | "WITHERING_PRESENCE_POWER" => [("cardsLeft", toJson (d.getNatD InternalKey.playsUntilTrigger 6))]
      | "PANACHE_POWER" => [("cardsLeft", toJson (d.getNatD InternalKey.playsUntilTrigger 5)),
                            ("alreadyApplied", toJson (d.getNat? InternalKey.playsUntilTrigger).isSome)]
      | "AIM_POWER" | "VIGOR_POWER" => [("amountWhenAttackStarted", toJson (if bound then p.amount else 0)),
        ("pendingAttack", toJson bound)]
      | "QUIETUS_POWER" | "DISLIKE_YOU_POWER" | "GIGANTIFICATION_POWER" => [("pendingAttack", toJson bound)]
      | "SHOW_OFF_POWER" => [("pendingAttack", toJson bound), ("shotSource", toJson (d.getNat? InternalKey.showOffShotSource).isSome)]
      | "ADAPTABLE_POWER" => [("isReviving", toJson (d.getBoolD InternalKey.adaptableReviving))]
      | "ILLUSION_POWER" => [("isReviving", toJson (d.getBoolD InternalKey.illusionReviving))]
      | "REATTACH_POWER" => [("isReviving", toJson (d.getBoolD InternalKey.reattachReviving))]
      | "CHAINS_OF_BINDING_POWER" => [("boundCardPlayed", toJson (d.getBoolD "chains.boundCardPlayed"))]
      | "CURL_UP_POWER" => [("playedCard", toJson (d.getNat? InternalKey.curlUpCardId).isSome)]
      | "FERAL_POWER" => [("zeroCostAttacksPlayed", toJson (d.getNatD InternalKey.feralZeroAttacks))]
      | "HARDENED_SHELL_POWER" => [("damageReceivedThisTurn", toJson (d.getNatD "damageReceivedThisTurn"))]
      | "HELLRAISER_POWER" => [("infiniteAutoPlaysThisTurn", toJson (d.getNatD InternalKey.hellraiserInfinitePlays)),
        ("showedCapReachedMessage", toJson (d.getNatD InternalKey.hellraiserInfinitePlays > 9 : Bool))]
      | "INTERCEPT_POWER" => [("coveredCreatures", toJson (d.getNatListD InternalKey.interceptCovered))]
      | "JUGGLING_POWER" => [("attacksPlayedThisTurn", toJson (d.getNatD InternalKey.jugglingAttacks)),
        ("cardToClone", toJson (d.getNat? InternalKey.jugglingCardToClone).isSome)]
      | "NIGHTMARE_POWER" => [("selectedCard", toJson (p.storedCard.map fun c => (c.modelId.entry, c.upgradeLevel)))]
      | "ORBIT_POWER" => [("energySpent", toJson (d.getNatD InternalKey.orbitEnergySpent)),
        ("triggerCount", toJson (d.getNatD InternalKey.orbitTriggerCount))]
      | "PALE_BLUE_DOT_POWER" => [("alreadyActivatedThisTurn", toJson (d.getBoolD InternalKey.paleBlueDotActivated))]
      | "POSSESS_SPEED_POWER" | "POSSESS_STRENGTH_POWER" =>
        [("stolen", Json.mkObj (d.entries.filterMap fun (key, v) => match v with
          | .dec amount => let a := amount.normalize; some (key, toJson (a.mantissa, a.scale))
          | _ => none))]
      | "STRETCH_POWER" => [("hasPlay", toJson (d.getNat? InternalKey.stretchCardId).isSome),
        ("amountWhenCardStarted", toJson (d.getIntD InternalKey.stretchStartedAmount)),
        ("gaveBonusBlock", toJson (d.getBoolD InternalKey.stretchUsed))]
      | "VOID_FORM_POWER" => [("cardsPlayedThisTurn", toJson (d.getNatD InternalKey.voidFormCardsPlayed))]
      | _ => []
  return Json.mkObj (("skip", toJson p.skipNextDurationTick) :: extra)

/-- Player.cs:532–533 sets Disabled, then the already captured listeners
    in Hook.cs:379–385 still execute. These relics acquired from Toy Box
    reset their own status in AfterCombatEnd (e.g. Pendulum.cs:112–116).
    They remain melted and do not participate in subsequent combats. -/
private def resetsAfterMelting : String → Bool
  | "ART_OF_WAR" | "BELT_BUCKLE" | "BURNING_STICKS" | "EMOTION_CHIP" | "HAPPY_FLOWER"
  | "JOSS_PAPER" | "KUNAI" | "KUSARIGAMA" | "LETTER_OPENER" | "METRONOME" | "ORNAMENTAL_FAN"
  | "PENDULUM" | "POCKETWATCH" | "POLLINOUS_CORE" | "RAINBOW_RING" | "RED_SKULL"
  | "RIPPLE_BASIN" | "SHURIKEN" | "STONE_CALENDAR" | "THROWING_AXE" | "UNSETTLING_LAMP"
  | "VAMBRACE" => true
  | _ => false

private def relicState (cs : CombatState) (p : Player) (hero : Creature) (turn : Nat) (outcome : CombatOutcome)
    (r : RelicInstance) : Json :=
  let ended := outcome != .ongoing
  let name := r.modelId.entry
  let n := r.counter.toNat
  let data := r.internalData
  let display : Int := match name with
    | "KUNAI" | "KUSARIGAMA" | "LETTER_OPENER" | "ORNAMENTAL_FAN" | "SHURIKEN" | "FISHING_ROD" | "TOY_BOX" => ↑(n % 3)
    | "NUNCHAKU" | "PEN_NIB" | "GALACTIC_DUST" => ↑(n % 10)
    | "LASTING_CANDY" | "PAELS_WING" => ↑(n % 2)
    | "BOOK_OF_FIVE_RINGS" => ↑(n % 5)
    | "IRON_CLUB" => ↑(n % 4)
    | "SILVER_CRUCIBLE" | "WINGED_BOOTS" => 3 - (n : Int)
    | "WONGOS_MYSTERY_TICKET" => 5 - (n : Int)
    | "BYRDPIP" => ↑(min 6 n)
    | "METRONOME" => ↑(min 7 n)
    | "PAELS_FLESH" => ↑turn
    | "PAELS_LEGION" => if ended || n == 0 then -1 else ↑n
    | "STONE_CALENDAR" => if ended || turn >= 7 then -1 else ↑turn
    | "VELVET_CHOKER" => ↑(velvetChokerPlays cs p.playerId)
    | "HAPPY_FLOWER" | "FAKE_HAPPY_FLOWER" | "GIRYA" | "JOSS_PAPER" | "PENDULUM" | "POLLINOUS_CORE"
    | "BONE_TEA" | "EMBER_TEA" | "POCKETWATCH" | "TUNING_FORK" | "PUMPKIN_CANDLE" | "SWORD_OF_STONE"
    | "BRILLIANT_SCARF" | "PAELS_TOOTH" | "WUPPY" => ↑n
    | _ => 0
  let used := relicUsedUp r
  -- Persistent counters keep their armed state across victory. Only the
  -- combat-scoped group below receives AfterCombatEnd; PendingLoss skips it.
  let active := data.getBoolD InternalKey.venerableTeaSetArmed || match name with
    | "IRON_CLUB" => display == 3
    | "NUNCHAKU" | "PEN_NIB" | "TUNING_FORK" => display == 9
    | "JOSS_PAPER" => n == 4
    | "BYRDPIP" => n ≥ 6  -- Byrdpip.UpdateDisplay: armed until evolved, even between combats.
    | _ => outcome != .victory && match name with
      | "KUNAI" | "KUSARIGAMA" | "SHURIKEN" | "ORNAMENTAL_FAN" | "LETTER_OPENER" => display == 2
      | "BRILLIANT_SCARF" => n == 5
      | "METRONOME" => n == 6
      | "PENDULUM" | "HAPPY_FLOWER" => n == 2
      | "POLLINOUS_CORE" => n == 3
      | "FAKE_HAPPY_FLOWER" => n == 4
      | "POCKETWATCH" => n ≤ 3
      -- PotionModel removes the bottle before OnUse may pause. BeltBuckle
      -- refreshes its status only when AfterPotionUsed applies Dexterity.
      | "BELT_BUCKLE" => data.getBoolD InternalKey.beltBuckleApplied
      | "MEAT_ON_THE_BONE" => hero.currentHp ≤ hero.maxHp / 2
      | "RED_SKULL" => data.getBoolD InternalKey.redSkullStrengthApplied
      | "RAINBOW_RING" => data.getBoolD InternalKey.rainbowRingActivated
      | "UNSETTLING_LAMP" => !data.getBoolD InternalKey.unsettlingLampFinished
      | "VAMBRACE" => (data.getNat? InternalKey.vambraceCardId).isNone
      | "PAELS_FLESH" => turn ≥ 3
      | "PAELS_LEGION" => n == 0
      | "THROWING_AXE" | "BURNING_STICKS" => n == 0
      | "ART_OF_WAR" => !data.getBoolD InternalKey.artOfWarAttacksThisTurn &&
          !data.getBoolD InternalKey.artOfWarAttacksLastTurn
      | _ => data.getBoolD InternalKey.relicActive
  -- PumpkinCandle.cs:35–46 derives the status from KindleCount. It is
  -- disabled at zero, not spent: a later rest can light it again.
  let disabled := used || r.disabledUntilReload || match name with
    | "PAELS_TOOTH" => r.storedCards.isEmpty
    | "WUPPY" | "PUMPKIN_CANDLE" => n == 0
    | _ => false
  let status := if r.isMelted then (if resetsAfterMelting name then "Normal" else "Disabled")
    else if disabled then "Disabled" else if active then "Active" else "Normal"
  Json.mkObj [("entry", toJson name), ("display_amount", toJson display),
    ("status", toJson status),
    ("is_used_up", toJson used), ("is_melted", toJson r.isMelted), ("is_wax", toJson r.isWax)]

-- Native snapshots expose live words and counter, not the initial seed.
private def rngState (r : Rng) : Json :=
  let w := encodeRng r
  Json.mkObj [("counter", toJson w.counter), ("s0", toJson w.s0), ("s1", toJson w.s1),
              ("s2", toJson w.s2), ("s3", toJson w.s3)]

def orbState (modify : OrbKind → Dec → Dec) (orb : OrbInstance) : Json :=
  let passive := if orb.kind == .plasma then orb.basePassive else modify orb.kind orb.basePassive
  let evoke := match orb.kind with
    | .dark | .plasma => orb.baseEvoke
    | .glass => passive.mul (Dec.ofInt 2)
    | _ => modify orb.kind orb.baseEvoke
  Json.arr #[toJson orb.modelId.entry, toJson passive.truncate, toJson evoke.truncate]

private def project (env : EffectEnv) (s : CombatSession) : Except String Json := do
  let cs := s.combat
  let rng ← (namedCombatRng cs).mapM fun (name, value) => do
    let some v := value | throw s!"missing RNG: {name}"
    pure (name, rngState v)
  let outcome := match s.outcome with
    | .victory => "victory"
    | .defeat => "defeat"
    | .ongoing => "ongoing"
  let entered := indexCards cs.enteredCardIds
  let net := s.cardIndex entered
  let pile := showPile net
  let inCombat := combatCardState cs
  let playerJson := fun (p : Player) => do
    let some pcs := p.combatState | throw "missing player combat state"
    let ps := pcs.piles
    let some streams := s.playerStreams.lookup p.playerId | throw "missing player RNG"
    let some ncg := p.nonCombatGenerationRng | throw "missing NonCombatGeneration RNG"
    let some hero := cs.findCreature p.creatureId | throw "missing player creature"
    -- Hook.cs:56–65,1952–1959: end snapshots retain stored charges but skip all combat listeners.
    let orbs := if pcs.orbQueue.orbs.isEmpty then [] else
      let reg := vanillaBehaviorRegistry cs
      let modify := if cs.isEnding || !cs.isInProgress || Sts2Model.Hook.isCombatEnding cs reg then
          fun _ amount => amount
        else fun kind amount => Sts2Model.Hook.modifyCombatOrbValue cs reg p kind amount
      pcs.orbQueue.orbs.map (orbState modify)
    let arrows := pcs.arrows.map fun a => Json.arr #[toJson (if a.isAvailable then "Retrieved" else "Away"),
      toJson a.isAvailable]
    pure (toString p.playerId, Json.mkObj [
      ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("turn_number", toJson pcs.turnNumber),
      ("gold", toJson p.gold), ("master_deck", toJson (p.deck.map cardState)),
      ("player_rng_set", Json.mkObj ((("NonCombatGeneration", ncg) :: streams).map fun (k, v) => (k, rngState v))),
      ("orb_queue", Json.mkObj [("capacity", toJson pcs.orbQueue.capacity), ("orbs", toJson orbs)]),
      ("arrows", toJson arrows), ("relics", toJson (p.relics.map (relicState cs p hero pcs.turnNumber s.outcome))),
      ("card_state", Json.mkObj [("Hand", toJson (ps.hand.map inCombat)), ("Draw", toJson (ps.draw.map inCombat)),
        ("Discard", toJson (ps.discard.map inCombat)), ("Exhaust", toJson (ps.exhaust.map inCombat)),
        ("Play", toJson (ps.play.map inCombat))]),
      ("potions", toJson (p.potions.map (·.map fun pot => pot.modelId.entry))),
      ("piles", Json.mkObj [("Hand", ← pile ps.hand), ("Draw", ← pile ps.draw), ("Discard", ← pile ps.discard),
        ("Exhaust", ← pile ps.exhaust), ("Play", ← pile ps.play)])])
  let creatureJson := fun (c : Creature) => do
    let monster ← if c.isMonster || c.isPet then do
        -- CombatState.cs:252 seeds each summoned creature independently.
        let privateRng := match s.monsterStreams.lookup c.id with
          | some r => r
          | none => Rng.ofSeed (s.monsterSeed + c.id.toUInt64)
        let (move, attack, intents) ← publishedMove env c
        pure [("monster", Json.mkObj [("rng", rngState privateRng), ("next_move_id", toJson move),
          ("intends_to_attack", toJson attack), ("intents", toJson intents)])]
      else pure []
    pure (toString c.id, Json.mkObj (monster ++ [("model", toJson c.modelId.entry), ("current_hp", toJson c.currentHp),
      ("max_hp", toJson c.maxHp), ("block", toJson c.block), ("power_state", toJson (← c.powers.mapM (powerState net s.pending))),
      ("powers", toJson (← c.powers.mapM projectPower))]))
  pure (Json.mkObj [("outcome", toJson outcome), ("round_number", toJson cs.roundNumber),
    ("current_side", toJson (encodeCombatSide cs.currentSide).capitalize), ("rng", Json.mkObj rng),
    ("escaped_creatures", toJson (cs.escapedCreatures.map fun c => Json.arr #[toJson c.id, toJson c.modelId.entry, toJson c.currentHp])),
    ("creatures", Json.mkObj (← cs.allCreatures.mapM creatureJson)),
    ("players", Json.mkObj (← cs.players.mapM playerJson))])

-- CombatManager.cs:1404–1450. Observe victory after persistent effects but
-- before reward generation. PartyBattle.settle must get the original driver,
-- never the projection with e.g. Burning Blood already applied.
private def victoryView (env : EffectEnv) (s : CombatSession) : Except String CombatSession := do
  if s.outcome != .victory then return s
  let d := s.toDriver
  let mut cs := d.combat
  let mut playerStreams := []
  let mut nextId := cs.nextInstanceId
  for p in cs.players do
    let some hero := cs.findCreature p.creatureId | throw "missing player creature"
    let some (("Rewards", rewards) :: rest) := s.playerStreams.lookup p.playerId | throw "missing player Rewards RNG"
    let initial : Sts2Model.Run.DeckAcquisition := ⟨p, p.gold, hero.currentHp, hero.maxHp, nextId⟩
    let (after, stream) ← Sts2Model.Run.applyVictoryRelics env.runRelic env.upgradeSpec env.cardFactory
      cs.roomType initial (some rewards)
    let some rng := stream | throw "lost player Rewards RNG"
    playerStreams := (p.playerId, ("Rewards", rng) :: rest) :: playerStreams
    nextId := after.nextId
    cs := cs.updatePlayer p.playerId fun _ => { after.owner with gold := after.gold }
    if after.hp != hero.currentHp || after.maxHp != hero.maxHp then
      cs := cs.updateCreature hero.id fun c => { c with currentHp := after.hp, maxHp := after.maxHp }
  return { s with toDriver := { d with combat := cs }, playerStreams }

def checkpointFrame (env : EffectEnv) (s : CombatSession) (stepId seq : Nat) : Except String Json := do
  let state ← project env (← victoryView env s)
  pure (Json.mkObj [("stepId", toJson stepId), ("seq", toJson seq),
    ("state", state), ("pending_count", toJson s.pending.length)])

private def showCreature (c : Creature) : Except String (String × Json) := do
  pure (toString c.id, Json.mkObj [
    ("model", toJson (c.modelId.category ++ "." ++ c.modelId.entry)), ("hp", toJson c.currentHp),
    ("maxHp", toJson c.maxHp), ("block", toJson c.block),
    ("powers", toJson (← c.powers.mapM projectPower))])

private def showRng (rng : Option Rng) : Json :=
  match rng with
  | none => .null
  | some r => rngState r

def projectStep (cs : CombatState) (pid : PlayerId) (firstLocal : Nat) (firstNet : Option Nat) : Except String Json := do
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | throw "missing final player state"
  let rng := Json.mkObj [
    ("rng", showRng (some cs.rng)), ("shuffleRng", showRng cs.shuffleRng),
    ("monsterAiRng", showRng cs.monsterAiRng), ("combatCardSelectionRng", showRng cs.combatCardSelectionRng),
    ("combatCardGenerationRng", showRng cs.combatCardGenerationRng), ("nicheRng", showRng cs.nicheRng),
    ("combatEnergyCostsRng", showRng cs.combatEnergyCostsRng), ("combatOrbsRng", showRng cs.combatOrbsRng),
    ("combatPotionGenerationRng", showRng cs.combatPotionGenerationRng)]
  let entered := if firstNet.isSome then indexCards cs.enteredCardIds else {}
  let pile := showPile (networkId firstLocal firstNet entered)
  let prediction := Json.mkObj [
    ("energy", toJson pcs.energy), ("stars", toJson pcs.stars), ("rng", rng),
    ("creatures", Json.mkObj (← (cs.allies ++ cs.enemies).mapM showCreature)),
    ("hand", ← pile pcs.piles.hand), ("draw", ← pile pcs.piles.draw),
    ("discard", ← pile pcs.piles.discard), ("exhaust", ← pile pcs.piles.exhaust),
    ("play", ← pile pcs.piles.play)]
  pure (Json.mkObj [("prediction", prediction)])

end Sts2Sim.ReplayWorker
