import Sts2Model
import Sts2Sim.RunReplay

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
  let keywords := if has "keywords" then wc.keywords else base.keywords
  let tags := if has "tags" then wc.tags else base.tags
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

private def materializeRelic (pid : PlayerId) (r : RelicInstance) : Except String RelicInstance := do
  let name := r.modelId.entry
  if (Sts2Model.Catalog.lookupRelic name).isNone then throw s!"unknown relic: {name}"
  let data := r.internalData
  match name with
  | "MAW_BANK" =>
    return { r with internalData := data.setBool InternalKey.mawBankBought (data.getBoolD InternalKey.relicUsedUp) }
  | "BOOK_OF_FIVE_RINGS" =>
    return { r with internalData := data.setNatNonZero InternalKey.bookOfFiveRingsCardsAdded r.counter.toNat }
  | "PAELS_TOOTH" =>
    unless r.counter == (r.storedCards.length : Int) do throw "inconsistent PAELS_TOOTH storage"
    let storedCards ← r.storedCards.mapM fun saved => do
      let some base := instantiateCard saved.modelId.entry pid saved.instanceId
        | throw s!"unknown stored card: {saved.modelId.entry}"
      let mut card := base
      for _ in [:saved.upgradeLevel] do card ← vanillaUpgradeCard card
      return { saved with baseDamage := card.baseDamage, baseBlock := card.baseBlock }
    return { r with storedCards }
  | _ => return r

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
  let relics ← p.relics.mapM (materializeRelic p.playerId)
  pure { p with deck, relics, baseOrbSlots, combatState := some pcs }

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
private def networkId (firstLocal : Nat) (firstNet : Option Nat) (entered : Array Nat)
    (id : CardInstanceId) : Except String Nat := do
  if id < firstLocal then return id
  let some base := firstNet | throw "missing next combat card index for generated card"
  let some offset := entered.idxOf? id | throw s!"unregistered combat card: {id}"
  return base + offset

private def showPile (net : CardInstanceId → Except String Nat)
    (cards : List CardInstance) : Except String Json := do
  let values ← cards.mapM fun c => do
    let index ← net c.instanceId
    pure (Json.arr #[toJson index, toJson c.modelId.entry, toJson c.upgradeLevel])
  return toJson values

private structure CombatSession extends Driver where
  firstNewCard : Nat
  -- Restored combat snapshots already use network IDs. Seeded runs keep
  -- local deck links intact and register the shuffled draw pile in order.
  initialCards : Option (Array CardInstanceId) := none
  run : RunState
  -- Victory can advance Rewards; NonCombatGeneration lives on the player.
  playerStreams : List (Nat × List (String × Rng))
  monsterStreams : List (Nat × Rng)
  monsterSeed : UInt64

namespace CombatSession

private def cardIndex (s : CombatSession) (id : CardInstanceId) : Except String Nat := do
  if let some cards := s.initialCards then
    if let some i := cards.idxOf? id then return i
    return ← networkId 0 (some s.firstNewCard) s.combat.enteredCardIds id
  networkId s.firstNewCard (some s.firstNewCard) s.combat.enteredCardIds id

private def resolveCard (s : CombatSession) (index : Nat) : Except String CardInstanceId := do
  if index < s.firstNewCard then
    let some cards := s.initialCards | return index
    let some id := cards[index]? | throw s!"missing initial card {index}"
    return id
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

private def powerState (s : CombatSession) (p : PowerInstance) : Except String Json := do
  let net := s.cardIndex
  let d := p.internalData
  let bound := (d.getOptOptNat InternalKey.boundAttackSource).isSome
  let extra : List (String × Json) ← match p.modelId.entry with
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
  let used := match name with
    | "LIZARD_TAIL" => data.getBoolD InternalKey.lizardTailUsed
    | "BATH_ROBES" => n == 1
    | "TOY_BOX" => data.getNatD InternalKey.waxCombats >= 15
    | "WINGED_BOOTS" => n >= 3
    | "SILVER_CRUCIBLE" => n >= 3 && data.getNatD InternalKey.treasureRoomsEntered > 0
    | "BONE_TEA" | "EMBER_TEA" | "TEA_OF_DISCOURTESY" => n == 0
    | _ => data.getBoolD InternalKey.relicUsedUp
  -- Persistent counters keep their armed state across victory. Only the
  -- combat-scoped group below receives AfterCombatEnd; PendingLoss skips it.
  let active := data.getBoolD InternalKey.venerableTeaSetArmed || match name with
    | "IRON_CLUB" => display == 3
    | "NUNCHAKU" | "PEN_NIB" | "TUNING_FORK" => display == 9
    | "JOSS_PAPER" => n == 4
    | _ => outcome != .victory && match name with
      | "KUNAI" | "KUSARIGAMA" | "SHURIKEN" | "ORNAMENTAL_FAN" | "LETTER_OPENER" => display == 2
      | "BRILLIANT_SCARF" => n == 5
      | "METRONOME" => n == 6
      | "PENDULUM" | "HAPPY_FLOWER" => n == 2
      | "POLLINOUS_CORE" => n == 3
      | "FAKE_HAPPY_FLOWER" => n == 4
      | "POCKETWATCH" => n ≤ 3
      | "BELT_BUCKLE" => p.potions.all Option.isNone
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
  let disabled := used || r.isMelted || (name == "PAELS_TOOTH" && r.storedCards.isEmpty) ||
    (name == "WUPPY" && n == 0)
  Json.mkObj [("entry", toJson name), ("display_amount", toJson display),
    ("status", toJson (if disabled then "Disabled" else if active then "Active" else "Normal")),
    ("is_used_up", toJson used), ("is_melted", toJson r.isMelted), ("is_wax", toJson r.isWax)]


-- MoveState.Intents, in declared order (v0.115.0 Models.Monsters/*, Creature.StunInternal,
-- IllusionPower, MoveState()). Qualify IDs shared by monsters with different intents.
private def intentTypes : Std.HashMap String (List String) := Id.run do
  let groups : List (List String × List String) := [
    (["Attack", "Defend"], ["BOWLBUG_EGG.BITE_MOVE", "EBB_MOVE", "GUARDED_STRIKE_MOVE",
      "HARDENING_STRIKE_MOVE", "POWER_SHIELD_MOVE", "SLASH2_MOVE", "SLICE_MOVE", "SWING_1", "SWING_2",
      "THWACK"]),
    (["Attack"], ["ACID_GOOP", "BASH_MOVE", "BEAM_MOVE", "BEAT_MOVE", "BEES_MOVE", "BEETLE_CHARGE",
      "BIG_POUNCE", "BIG_SWING", "BOOMERANG_MOVE", "BOWLBUG_NECTAR.THRASH_MOVE",
      "BOWLBUG_SILK.THRASH_MOVE", "BUTT_MOVE", "CALCULATING_MOVE", "CEREMONIAL_BEAST.STOMP_MOVE",
      "CHARGE_MOVE", "CHEW", "CHOMP", "CHOMP_MOVE", "CLAMP_MOVE", "CLAW_MOVE", "CLUMP_SHOT", "CRASH_MOVE",
      "CRUSHER.THRASH_MOVE", "DARK_STRIKE_MOVE", "DE_GAS_MOVE", "DISEASE_BITE_MOVE", "DISEMBOWEL_MOVE",
      "DISINTEGRATE_MOVE", "DREAD", "ENLARGING_STRIKE_MOVE", "EXECUTION_MOVE", "EXPEL_MOVE", "EYE_LASERS",
      "EYE_LASERS_MOVE", "FAKE_MERCHANT_MONSTER.SWIPE_MOVE", "FIRE_MOVE", "FIRST_ACID_GOOP",
      "FLAIL_KNIGHT.RAM_MOVE", "FLAIL_MOVE", "FLAME_BEAM_MOVE", "FLYCONID.SMASH_MOVE", "FROM_BELOW_MOVE",
      "FURIOUS_PUMMELING_MOVE", "GIMME_MOVE", "GLOMP_MOVE", "HAT_TRICK_MOVE", "HAUNTED_SHIP.STOMP_MOVE",
      "HAUNTED_SHIP.SWIPE_MOVE", "HEADBUTT_MOVE", "HEAVY_CLEAVE_MOVE", "HOUNDS_MOVE",
      "HUNTER_KILLER.BITE_MOVE", "INKY_LANCE_MOVE", "INK_BLOT_MOVE", "JAB_MOVE", "JAB_MOVE_2", "JET_MOVE",
      "KILLSHOT_MOVE", "KNOWLEDGE_OVERWHELMING_MOVE", "LASH", "LASH_MOVE", "LATCH_MOVE",
      "LEAF_SLIME_S.TACKLE_MOVE", "LUNGING_BITE_MOVE", "MAELSTROM_MOVE", "MAGIC_BOMB",
      "MAGISTRATE_SCRUTINY", "MAGI_KNIGHT.RAM_MOVE", "MANDIBLES_MOVE", "MULTI_CLAW_MOVE",
      "MYTE.BITE_MOVE", "NAB_MOVE", "NASTY_BITE_MOVE", "NIBBLE_MOVE", "OFF_WITH_YOUR_HEAD_MOVE",
      "ONE_TWO_MOVE", "OVICOPTER.SMASH_MOVE", "PECK_ASSAULT", "PECK_MOVE",
      "PHANTASMAL_GARDENER.BITE_MOVE", "PHASE3_LACERATE_MOVE", "PIERCING_GAZE_MOVE",
      "PIERCING_STABS_MOVE", "POKE", "POKEY_POUNCE_MOVE", "POUNCE_MOVE", "PRECISE_SMASH_MOVE",
      "PRECISE_SMASH_MOVE_2", "PUNCTURE_MOVE", "QUICK_SLASH_MOVE", "RIP_AND_TEAR_MOVE",
      "ROCKET_CLAW_MOVE", "SAVAGE_MOVE", "SCRATCH_MOVE", "SEA_KICK_MOVE", "SHIELD_SLAM_MOVE",
      "SHRINKER_BEETLE.STOMP_MOVE", "SKITTER_MOVE", "SLAM_MOVE", "SLAP_MOVE", "SLASHES_MOVE",
      "SLASH_MOVE", "SMOTHER_MOVE", "SNEAKY_GREMLIN.TACKLE_MOVE", "SOUL_BURN_MOVE", "SOUL_FLAME",
      "SOUL_SLASH", "SPEAR_MOVE", "SPEW_COINS_MOVE", "SPIKE_EXPLOSION_MOVE", "SPIKE_SPIT_MOVE",
      "SPINNING_KICK_MOVE", "STRIKE_DOWN_EVIL", "STRONG_PUNCH_MOVE", "STRONG_TACKLE_MOVE",
      "SUPER_GAS_BLAST_MOVE", "SWOOP_MOVE", "TACKLE_2_MOVE", "TACKLE_3_MOVE", "TACKLE_4_MOVE",
      "TEST_SUBJECT.BITE_MOVE", "THE_ADVERSARY_MK_ONE.SMASH_MOVE", "THE_INSATIABLE.THRASH_MOVE",
      "THRASH2_MOVE", "THRASH_MOVE_2", "THUNDER_STRIKE", "TONGUE_LASH_MOVE", "TUNNELER.BITE_MOVE",
      "TWIG_SLIME_S.TACKLE_MOVE", "UNLOAD_MOVE", "UNLOAD_MOVE_2", "VINE_SHAMBLER.SWIPE_MOVE",
      "WHIP_SLAP_MOVE", "WHIRLWIND_MOVE", "WHIRL_MOVE", "WRITHE_MOVE", "ZAP", "ZOOM_MOVE", "ZOOM_MOVE_2"]),
    (["StatusCard", "Buff"], ["BURNING_GROWL_MOVE", "INCREASING_INTENSITY_MOVE"]),
    (["Hidden"], ["NOTHING", "STUB"]),
    (["Defend", "Buff"], ["BOOT_UP_MOVE", "CURL_AND_GROW_MOVE", "WINDUP_MOVE"]),
    (["Attack", "Debuff"], ["BUG_STING_MOVE", "CONSTRICT_MOVE", "DOUBLE_SMASH_MOVE", "FAST_PUNCH_MOVE",
      "FOSSIL_STALKER.TACKLE_MOVE", "FRAIL_SPORES_MOVE", "HAMMER_UPPERCUT_MOVE", "OIL_SPRAY_MOVE",
      "ORB_OF_FRAILTY_MOVE", "ORB_OF_WEAKNESS_MOVE", "SCREAM_MOVE", "SHOCKING_SLAP", "SKULL_BASH_MOVE",
      "STAB_MOVE", "TENDERIZER_MOVE", "THROW_RELIC_MOVE", "TONGUE_LASH", "VERDICT", "WEB_CANNON_MOVE"]),
    ([], ["DEAD_MOVE", "NOTHING_MOVE", "UNSET_MOVE"]),
    (["Buff"], ["ADAPT_MOVE", "BRUTE_RUBY_RAIDER.ROAR_MOVE", "BUFF_MOVE", "CHARGE_UP_MOVE",
      "ENLARGE_MOVE", "ENRAGE_MOVE", "FADE_MOVE", "FLUTTER_MOVE", "FORBIDDEN_INCANTATION_MOVE",
      "FOR_THE_QUEEN", "HISS_MOVE", "INCANTATION_MOVE", "INHALE", "JUDICIAL_FLIGHT", "MORE_TEETH",
      "NUTRITIONAL_PASTE_MOVE", "PHEROMONE_SPIT_MOVE", "POWER_DANCE_MOVE", "PREPARE_MOVE",
      "PRESSURIZE_MOVE", "PROTRUDING_SPIKES_MOVE", "RITUAL_MOVE", "SAIL_MOVE", "SALIVATE_MOVE",
      "SPIKEN_MOVE", "STAMP_MOVE", "TURRET_OPERATOR.RELOAD_MOVE", "WAKE_MOVE", "WAR_CHANT"]),
    (["Stun"], ["ABOUT_TO_BLOW_MOVE", "DIZZY_MOVE", "SPAWNED_MOVE", "STUNNED", "STUN_MOVE"]),
    (["Debuff"], ["BEAST_CRY_MOVE", "CONSTRICT", "CORPSE_SLUG.GOOP_MOVE", "CURSE_OF_KNOWLEDGE_MOVE",
      "DAMPEN_MOVE", "HEX", "MAWLER.ROAR_MOVE", "TENDERIZING_GOOP_MOVE", "TERROR_MOVE", "TOXIC_SPIT_MOVE",
      "TRACK_MOVE", "TWO_TAILED_RAT.SCREECH_MOVE", "VULNERABLE_SPORES_MOVE", "YOU_ARE_MINE_MOVE"]),
    (["Sleep"], ["RECHARGE_MOVE", "SLEEP_MOVE", "SLEEP_MOVE_2", "SNORE_MOVE"]),
    (["Attack", "Buff"], ["BARRAGE_MOVE", "BULK_MOVE", "CRUSH_MOVE", "ENERGY_ORB_MOVE",
      "FOGMOG.SWIPE_MOVE", "GALVANIC_BURST", "HEHE_MOVE", "INERTIA_MOVE", "LIVING_SHIELD.SMASH_MOVE",
      "PLOW_MOVE", "PRESSURE_GUN_MOVE", "PRESSURE_UP_MOVE", "RAGE_MOVE", "REPEATER_BLAST_MOVE",
      "REPEATER_BLAST_MOVE_2", "ROLL_OUT_MOVE", "SUCK_MOVE", "SWIPE_RANDOM_MOVE",
      "TERROR_EEL.THRASH_MOVE", "WATERFALL_GIANT.RAM_MOVE"]),
    (["StatusCard"], ["BECKON_MOVE", "CHOMPER.SCREECH_MOVE", "DISTRACT_MOVE", "INFECT_MOVE",
      "LEAF_SLIME_S.GOOP_MOVE", "NOISE_MOVE", "STICKY_SHOT", "STICKY_SHOT_MOVE", "TOXIC_MOVE",
      "VOMIT_ICHOR_MOVE"]),
    (["Defend"], ["CROSSBOW_RUBY_RAIDER.RELOAD_MOVE", "GUARD_MOVE", "PREP_MOVE", "READY_MOVE"]),
    (["Heal"], ["REATTACH_MOVE", "REVIVE_MOVE"]),
    (["Summon"], ["CALL_FOR_BACKUP_MOVE", "FABRICATE_MOVE", "HATCH_MOVE", "ILLUSION_MOVE",
      "LAY_EGGS_MOVE"]),
    (["Attack", "Summon"], ["BLOAT_MOVE", "FABRICATING_STRIKE_MOVE"]),
    (["Escape"], ["ESCAPE_MOVE", "FLEE_MOVE"]),
    (["DeathBlow"], ["EXPLODE_MOVE"]),
    (["Debuff", "StatusCard"], ["HAUNT_MOVE"]),
    (["Attack", "Debuff", "Buff"], ["PULSATE_MOVE", "WATERFALL_GIANT.STOMP_MOVE"]),
    (["Attack", "Heal", "Buff"], ["PONDER_MOVE"]),
    (["Debuff", "Buff"], ["DEBILITATING_SMOG", "LEECHING_HUG_MOVE", "SOUL_SIPHON_MOVE"]),
    (["Attack", "CardDebuff"], ["ADVANCED_GAS_MOVE", "GRASPING_VINES_MOVE", "THIEVERY_MOVE"]),
    (["Attack", "StatusCard"], ["DISMEMBER_MOVE", "FLAMETHROWER_MOVE", "GAZE_MOVE"]),
    (["CardDebuff"], ["PUPPET_STRINGS_MOVE"]),
    (["CardDebuff", "Debuff"], ["DREAD_INITIAL_MOVE"]),
    (["Buff", "Defend"], ["BUBBLE_BURP_MOVE", "BURN_BRIGHT_FOR_ME_MOVE", "BURROW_MOVE"]),
    (["DebuffStrong"], ["SHRINKER_MOVE"]),
    (["Attack", "DebuffStrong"], ["DRAIN_LIFE_MOVE"]),
    (["Heal", "Buff"], ["RESPAWN_MOVE", "SIPHON_MOVE"]),
    (["Debuff", "Defend", "Buff"], ["MIASMA"]),
    (["Buff", "StatusCard"], ["LIQUIFY_GROUND_MOVE", "WRIGGLE_MOVE"])]
  let mut result := {}
  for (types, ids) in groups do
    for id in ids do result := result.insert id types
  return result

private def publishedMove (c : Creature) : Except String (String × Bool × List String) := do
  -- MonsterModel.PerformMove (439–471) leaves NextMove published until the next roll.
  -- The driver consumes its queue immediately, retaining that move in currentMoveId.
  let (move, attack) ← match c.monster with
    | none => pure ("UNSET_MOVE", false)
    | some m => do
      if !m.nextMoveId.isEmpty then pure (m.nextMoveId, m.intendsToAttack)
      -- CombatManager.cs:1191–1197: enemy-side summons have an initial AI
      -- state (possibly a branch), but no NextMove until the player-side roll.
      else if m.spawnedThisTurn || m.currentMoveId.isEmpty then pure ("UNSET_MOVE", false)
      else if m.currentMoveId == "STUNNED" || m.currentMoveId == "REVIVE_MOVE" then pure (m.currentMoveId, false)
      else
        let some bp := env.monsterBlueprint m.modelId | throw s!"unknown monster {m.modelId.entry}"
        let some action := bp.moveEffects m.currentMoveId | throw s!"unknown performed move {m.currentMoveId}"
        pure (m.currentMoveId, action.isAttackIntent)
  let some types := intentTypes[move]?.orElse (fun _ => intentTypes[c.modelId.entry ++ "." ++ move]?)
    | throw s!"unmapped intents {c.modelId.entry}/{move}"
  return (move, attack, types)

-- Native snapshots expose live words and counter, not the initial seed.
private def rngState (r : Rng) : Json :=
  let w := encodeRng r
  Json.mkObj [("counter", toJson w.counter), ("s0", toJson w.s0), ("s1", toJson w.s1),
              ("s2", toJson w.s2), ("s3", toJson w.s3)]

private def orbState (modify : OrbKind → Dec → Dec) (orb : OrbInstance) : Json :=
  let passive := if orb.kind == .plasma then orb.basePassive else modify orb.kind orb.basePassive
  let evoke := match orb.kind with
    | .dark | .plasma => orb.baseEvoke
    | .glass => passive.mul (Dec.ofInt 2)
    | _ => modify orb.kind orb.baseEvoke
  Json.arr #[toJson orb.modelId.entry, toJson passive.truncate, toJson evoke.truncate]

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
    pure (name, rngState v)
  let outcome := match s.outcome with
    | .victory => "victory"
    | .defeat => "defeat"
    | .ongoing => "ongoing"
  let pile := showPile s.cardIndex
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
        let (move, attack, intents) ← publishedMove c
        pure [("monster", Json.mkObj [("rng", rngState privateRng), ("next_move_id", toJson move),
          ("intends_to_attack", toJson attack), ("intents", toJson intents)])]
      else pure []
    pure (toString c.id, Json.mkObj (monster ++ [("model", toJson c.modelId.entry), ("current_hp", toJson c.currentHp),
      ("max_hp", toJson c.maxHp), ("block", toJson c.block), ("power_state", toJson (← c.powers.mapM (powerState s))),
      ("powers", toJson (← c.powers.mapM projectPower))]))
  pure (Json.mkObj [("outcome", toJson outcome), ("round_number", toJson cs.roundNumber),
    ("current_side", toJson (encodeCombatSide cs.currentSide).capitalize), ("rng", Json.mkObj rng),
    ("escaped_creatures", toJson (cs.escapedCreatures.map fun c => Json.arr #[toJson c.id, toJson c.modelId.entry, toJson c.currentHp])),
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

/-- Both recording boundaries carry live run context. A Dread boss can have
    no dominion (DreadRunModel.cs:43–74); its mode still affects monster moves. -/
private def recordedCombat (j : Json) (wire : WireCombatSnapshot) : Except String CombatState := do
  unless wire.gameMode.isSome && wire.ascensionLevel.isSome do
    throw "missing combat gameMode or ascensionLevel"
  let cs ← decodeCombatSnapshot wire
  let actN : Nat ← getFieldReq j "actIndex"
  let act : Fin 3 ← if h : actN < 3 then pure ⟨actN, h⟩ else throw "invalid combat act"
  let dominionEntry : Option String ← getFieldOpt j "dominionEntry"
  let dominion ← dominionEntry.mapM fun entry => do
    unless cs.isDread do throw "dominion requires Dread mode"
    let some _ := dominionBehavior entry | throw s!"unknown dominion: {entry}"
    return ModelId.mkDominion entry
  -- RunState.CreateShared (RunState.cs:346–361), including solo runs.
  let runModels := multiplayerScalingId :: (match cs.gameMode with
    | .dread => [⟨"RUN", "DREAD_RUN_MODEL"⟩]
    | .blitz => [⟨"RUN", "BLITZ_RUN_MODEL"⟩]
    | _ => [])
  return { cs with actIndex := act, dominion, runModels, encounterSlots := ← recordedSlots j cs.isDread }

private def openSession (initial : Json) : Except String CombatSession := do
  let wire : WireCombatSnapshot ← fromJson? initial
  let cs0 ← recordedCombat initial wire
  unless cs0.enteredCardIds.isEmpty do throw "expected fresh combat card registry"
  let roomStr : String ← getFieldReq initial "roomType"
  let room ← decodeRoomType roomStr
  let mut cs := cs0
  let floor : Nat ← getFieldReq initial "totalFloors"
  let gold : List (Nat × Nat) ← getFieldReq initial "gold"
  let seedText : String ← getFieldReq initial "seed"
  let seed ← parseUInt64Str seedText
  let actN := cs0.actIndex.val
  let encounterIsWeak : Bool ← getFieldD initial "encounterIsWeak" false
  let shuffle : WireRng ← getFieldReq initial "shuffleRng"
  let ai : WireRng ← getFieldReq initial "monsterAiRng"
  let rawPlayerArr ← arrayField initial "players"
  unless rawPlayerArr.length == cs0.players.length do throw "player array length mismatch"
  let mut players : List Player := []
  let mut playerStreams := []
  let rawMonsters : List (Nat × WireRng) ← getFieldReq initial "monsterStreams"
  let monsterStreams ← rawMonsters.mapM fun (id, rng) => do pure (id, ← decodeRng rng)
  let offset : Nat ← getFieldReq initial "monsterSeedOffset"
  let monsterSeed := seed + (offset + actN).toUInt64
  for (p, rj) in cs0.players.zip rawPlayerArr do
    let streams : List (String × WireRng) ← getFieldReq rj "playerStreams"
    unless streams.map Prod.fst == ["Rewards", "Shops", "Transformations"] do throw "missing player RNG streams"
    playerStreams := (p.playerId, ← streams.mapM fun (name, rng) => do pure (name, ← decodeRng rng)) :: playerStreams
    for pot in p.potions do
      if let some potion := pot then
        if (env.potionEffect potion.modelId).isNone then
          throw s!"unknown potion: {potion.modelId.entry}"
    let orbCap : Nat ← getFieldReq rj "orbCapacity"
    let p ← materializePlayer rj p (some orbCap)
    let some balance := gold.lookup p.playerId | throw s!"missing player gold: {p.playerId}"
    -- CombatRoom.cs:225–230: CombatSetUp precedes AfterRoomEntered and the first draw.
    let mut owner := { p with gold := balance }
    if p.relics.any (fun r => !r.isMelted && !(env.runRelic r.modelId).roomEntered.isEmpty) then
      let point ← decodeMapPointType (← getFieldReq initial "mapPointType")
      let subroom : Bool ← getFieldReq initial "isSubroom"
      let some hero := cs.findCreature p.creatureId | throw "missing player creature"
      let (entered, gold, hp, cap) := Sts2Model.Run.afterRunRoomEnteredFull env.runRelic room point subroom
        false owner balance hero.currentHp hero.maxHp
      owner := { entered with gold }
      if hp != hero.currentHp || cap != hero.maxHp then
        cs := cs.updateCreature hero.id fun c => { c with currentHp := hp, maxHp := cap }
    players := players ++ [owner]
  for enemy in cs0.enemies do
    let some bp := env.monsterBlueprint enemy.modelId | throw s!"unmodeled enemy: {enemy.modelId.entry}"
    let some m := enemy.monster | throw "missing monster state"
    if (bp.stateMachine.nodes m.currentMoveId).isNone then
      throw s!"unknown initial move: {m.currentMoveId}"
  let ready := { cs with
    players := players
    shuffleRng := some (← decodeRng shuffle)
    monsterAiRng := some (← decodeRng ai)
    roomType := room, totalFloors := floor
    encounterSize := cs0.enemies.length, encounterIsWeak := encounterIsWeak }
  checkNamedCombatRng ready
  let run : RunState :=
    { runSeed := seed, currentActIndex := actN, gameMode := ready.gameMode, ascensionLevel := ready.ascensionLevel
      players := players, runModels := ready.runModels, dominion := ready.dominion
      currentRoom := room, totalFloors := floor }
  let choiceIds : List (Nat × Nat) ← getFieldReq initial "nextChoiceIds"
  return { toDriver := Driver.init ready { nextChoiceIds := choiceIds }, firstNewCard := cs0.nextInstanceId, run,
           playerStreams, monsterStreams, monsterSeed }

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

-- CombatManager.cs:1404–1450. Observe victory after persistent effects but
-- before reward generation. PartyBattle.settle must get the original driver,
-- never the projection with e.g. Burning Blood already applied.
private def victoryView (s : CombatSession) : Except String CombatSession := do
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
      s.toDriver.step vanillaEffectEnv pid payload (queued := ← getFieldD step "queued" false)
  pure ({ s with toDriver := d }, first || kind == "advance_turn")

private def checkpointFrame (s : CombatSession) (stepId seq : Nat) : Except String Json := do
  let state ← project (← victoryView s)
  pure (Json.mkObj [("stepId", toJson stepId), ("seq", toJson seq),
    ("state", state), ("pending_count", toJson s.pending.length)])

open Sts2Sim.RunReplay in
private def playSteps (initial : CombatSession) (steps : List Json) : Playback Driver := do
  let mut session := initial
  let mut first := true
  let mut lastLabel := 0
  for step in steps do
    let stepId ← checked (stepIdOf step)
    let observe : Bool ← checked (getFieldD step "observe" true)
    let checkpoint : Option Nat ← checked (getFieldOpt step "checkpointSeq")
    let afterTurn : Option Nat ← checked (getFieldOpt step "afterTurnSeq")
    lastLabel := checkpoint.getD stepId
    let label := match checkpoint with
      | some cp => s!"seq {cp}"
      | none => s!"seq {stepId}"
    match applyCombatStep session step first with
    | .error msg =>
        throw s!"{label}: {msg}"
    | .ok (next, turnStarted) =>
        session := next
        first := false
        if observe then
          let frame ← checked (checkpointFrame session stepId lastLabel)
          modify (·.push frame)
        -- CombatManager.cs:858–865,1648–1701. Only a forced turn end has
        -- another transition here. An observation must never cause a flush.
        if let some seq := afterTurn then
          unless observe && checkpoint.isSome && lastLabel < seq && turnStarted && session.toDriver.canFlush do
            throw s!"seq {seq}: no automatic turn end after {label}"
        if turnStarted then
          match session.toDriver.maybeEndPlayerPhase vanillaEffectEnv with
          | .ok d => session := { session with toDriver := d }
          | .error msg => throw s!"{label}: {msg}"
          if let some seq := afterTurn then
            lastLabel := seq
            let frame ← checked (checkpointFrame session stepId seq)
            modify (·.push frame)
  if first then throw "no replay steps"
  if let some (_, pending) := session.pending.head? then
    throw s!"seq {lastLabel}: missing choice {pending.choiceId} for {pending.chooser}"
  return session.toDriver

private def replayCombat (j : Json) : Except String Json := do
  let schema : String ← getFieldReq j "schema"
  unless schema == "sts2.replay-input.v4" do throw "unsupported replay input schema"
  let session ← openSession (← objectField j "initial")
  let steps ← getFieldReq j "steps"
  return RunReplay.response (playSteps session steps)

private def playRoom (b : Sts2Model.Run.PartyBattle) (steps : List Json) : RunReplay.Playback Driver := do
  let [p] := b.combat.players | throw "expected solo battle"
  let some pcs := p.combatState | throw "missing combat state"
  let nav := b.run.nav
  let rng := nav.rngsFor p.playerId
  let some rewards := rng.rewards | throw "missing Rewards RNG"
  let some shops := rng.shops | throw "missing Shops RNG"
  let some transformations := rng.transformations | throw "missing Transformations RNG"
  let streams := [("Rewards", rewards), ("Shops", shops), ("Transformations", transformations)]
  let ids := pcs.piles.draw.toArray.map (·.instanceId)
  let offset := nav.currentCoord.col + nav.currentCoord.row + nav.runState.currentActIndex
  playSteps {
    toDriver := b.toDriver, firstNewCard := ids.size, initialCards := some ids
    run := nav.runState, playerStreams := [(p.playerId, streams)], monsterStreams := []
    monsterSeed := nav.runState.runSeed + offset.toUInt64 } steps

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
  let cs ← recordedCombat stateJson { wire with players := [empty] }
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
  let pile := showPile (networkId wire.nextInstanceId firstNet cs.enteredCardIds)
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
  | .ok "run" => RunReplay.replay j playRoom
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
