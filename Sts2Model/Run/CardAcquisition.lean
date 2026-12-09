import Sts2Model.Command.CardCmd
import Sts2Model.Run.RelicObtain

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

/-- Original hooks operate on detached reward/merchant options or a previously unpiled card. -/
inductive RunCardStage where
  | reward (noHookUpgrades : Bool := false) (isCardReward : Bool := true) (noModifyHooks : Bool := false)
      (inCombatRoom : Bool := true)
  | merchant
  | addToDeck

structure RunCardResolution where
  cards : List CardInstance
  rewardsRng : Option Rng
  relics : List RelicInstance

private def upgradeFromEgg (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage)
    (cardType : CardType) (baseOnly : Bool) (card : CardInstance) : Except String CardInstance :=
  if card.cardType != cardType then .ok card
  else
    match stage with
    | .reward true .. => .ok card
    | .addToDeck =>
        if baseOnly && card.upgradeLevel > 0 then .ok card
        else Command.upgradeCardWith upgradeSpec card
    | _ => Command.upgradeCardWith upgradeSpec card

private def enchantDetached (kind : DeckEnchantment) (amount : Int) (card : CardInstance) :
    Except String CardInstance :=
  if kind.canEnchant card false then kind.applyToCard amount card false else .ok card

private def cardModifier (upgradeSpec : CardUpgradeLookup) (stage : RunCardStage) (relic : RelicInstance) :
    Option (CardInstance → Except String CardInstance) :=
  if relic.isMelted || relic.modelId.category != ModelCategory.relic.slug then none else
    match relic.modelId.entry with
    | "FRESNEL_LENS" => some (enchantDetached .nimble 2)
    | "GLITTER" =>
        match stage with
        | .reward .. => some (enchantDetached .glam 1)
        | _ => none
    | "MOLTEN_EGG" => some (upgradeFromEgg upgradeSpec stage .attack true)
    | "FROZEN_EGG" => some (upgradeFromEgg upgradeSpec stage .power false)
    | "TOXIC_EGG" => some (upgradeFromEgg upgradeSpec stage .skill true)
    | _ => none

private def consumeOnCardReward (upgradeSpec : CardUpgradeLookup) (r : RelicInstance) :
    Option ((CardInstance → Except String CardInstance) × Int) :=
  if r.isMelted || r.modelId.category != ModelCategory.relic.slug then none else
    if r.modelId.entry == "SILKEN_TRESS" && r.counter ≤ 0 then
      some (enchantDetached .glam 1, 1)
    else if r.modelId.entry == "SILVER_CRUCIBLE" && r.counter < 3 then
      some (Command.upgradeCardWith upgradeSpec, Int.ofNat r.counter.toNat + 1)
    else none

private def lavaLampRewards (upgradeSpec : CardUpgradeLookup) (relic : RelicInstance)
    (cards : List CardInstance) : Except String (List CardInstance) :=
  if relic.counter == 0 then cards.mapM (Command.upgradeCardWith upgradeSpec)
  else if relic.counter == 1 || !(cards.any fun c =>
    (upgradeSpec c.modelId.entry).elim true (fun spec => c.upgradeLevel < spec.1)) then
    pure cards
  else throw "missing Lava Lamp damage state"

private def modifyNewDeckCard (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (card : CardInstance) : Except String CardInstance :=
  if !owner.isActiveForHooks || card.ownerId != owner.playerId then .ok card else
    owner.relics.foldlM (fun current relic =>
      match cardModifier upgradeSpec .addToDeck relic with
      | none => pure current
      | some modify => modify current) card

private def enchantRandomReward (cards : List CardInstance) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let candidates := cards.zipIdx.filter (fun (c, _) => DeckEnchantment.swift.canEnchant c false)
  if h : candidates.length > 0 then
    let some rng := rng | throw "missing player rewards RNG"
    let sample := rng.nextInt candidates.length
    let (card, index) := candidates[sample.1]'(Rng.nextInt_lt rng h)
    let enchanted ← DeckEnchantment.swift.applyToCard 1 card false
    return (cards.set index enchanted, some sample.2)
  else return (cards, rng)

/-- Modeled late reward and merchant hooks process lists in relic order; actual acquisition
    dispatches all hooks for each fresh card before inserting it. Offer indices remain stable. -/
def modifyRunCards (upgradeSpec : CardUpgradeLookup) (owner : Player) (stage : RunCardStage)
    (cards : List CardInstance) (rewardsRng : Option Rng := none) :
    Except String RunCardResolution := do
  let mut result : RunCardResolution := { cards, rewardsRng, relics := owner.relics }
  if !owner.isActiveForHooks then return result
  match stage with
  | .addToDeck => return { result with cards := ← cards.mapM (modifyNewDeckCard upgradeSpec owner) }
  | .reward _ _ true _ => return result
  | _ =>
      let mut consumed : List (Nat × Int) := []
      for (relic, index) in owner.relics.zipIdx do
        if let .reward _ isCardReward _ inCombatRoom := stage then
          if inCombatRoom && !relic.isMelted && relic.modelId == ModelId.mkRelic "LAVA_LAMP" then
            result := { result with cards := ← lavaLampRewards upgradeSpec relic result.cards }
            continue
          if !relic.isMelted && relic.modelId == ModelId.mkRelic "WING_CHARM" then
            let (cards, rewardsRng) ← enchantRandomReward result.cards result.rewardsRng
            result := { result with cards, rewardsRng }
            continue
          if isCardReward then
            if let some (modify, next) := consumeOnCardReward upgradeSpec relic then
              result := { result with cards := ← result.cards.mapM modify }
              consumed := (index, next) :: consumed
              continue
        if let some modify := cardModifier upgradeSpec stage relic then
          result := { result with cards := ← result.cards.mapM modify }
      -- Successful modifiers consume their charge in AfterModifyingCardRewardOptions.
      let relics := consumed.reverse.foldl (fun rs (index, counter) =>
        rs.modify index fun r => { r with counter }) result.relics
      return { result with relics }

/-- Assign the acquired card its permanent identity, applying the pre-insertion hooks to the fresh instance. -/
def addNewCardToDeck (upgradeSpec : CardUpgradeLookup) (owner : Player)
    (source : CardInstance) (id : CardInstanceId) : Except String Player := do
  let fresh := { source with instanceId := id, ownerId := owner.playerId, deckVersionId := none, isCanonical := false }
  let card ← modifyNewDeckCard upgradeSpec owner fresh
  return { owner with deck := owner.deck ++ [card] }

end Sts2Model.Run
