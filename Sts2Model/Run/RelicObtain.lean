import Sts2Model.Run.RunLoop

namespace Sts2Model.Run

open Sts2Model.Core Sts2Model.Model

/-- Permanent enchantments implemented by the run command. All are nonstackable. -/
inductive DeckEnchantment where
  | goopy | instinct | momentum | sharp | adroit | nimble | swift | glam
  deriving DecidableEq

namespace DeckEnchantment

private def modelId : DeckEnchantment → ModelId
  | .goopy => ModelId.mkEnchantment "GOOPY"
  | .instinct => ModelId.mkEnchantment "INSTINCT"
  | .momentum => ModelId.mkEnchantment "MOMENTUM"
  | .sharp => ModelId.mkEnchantment "SHARP"
  | .adroit => ModelId.mkEnchantment "ADROIT"
  | .nimble => ModelId.mkEnchantment "NIMBLE"
  | .swift => ModelId.mkEnchantment "SWIFT"
  | .glam => ModelId.mkEnchantment "GLAM"

/-- `EnchantmentModel.CanEnchant` plus the concrete tag/type restriction. -/
def canEnchant (kind : DeckEnchantment) (card : CardInstance) (inDeck : Bool := true) : Bool :=
  card.enchantment.isNone && !(inDeck && card.hasKeyword .unplayable) &&
    (match card.cardType with | .status | .curse | .quest => false | _ => true) &&
    (match kind with
     | .goopy => card.hasTag .defend
     | .adroit | .swift | .glam => true
     | .nimble => card.gainsBlock
     | .instinct | .momentum | .sharp => card.cardType == .attack)

/-- `CardCmd.Enchant` first attaches, then invokes `ModifyCard` (`Goopy.OnEnchant` adds Exhaust). -/
def applyToCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance)
    (inDeck : Bool) : Except String CardInstance :=
  if kind.canEnchant card inDeck then
    let attached := { card with enchantment := some { modelId := kind.modelId, amount } }
    .ok (if kind == .goopy then attached.addKeyword .exhaust else attached)
  else .error s!"cannot enchant deck card {card.instanceId}"

def applyToDeckCard (kind : DeckEnchantment) (amount : Int) (card : CardInstance) : Except String CardInstance :=
  kind.applyToCard amount card true

/-- Applying an enchantment cannot change the identity referenced by future combat copies. -/
theorem applyToDeckCard_preserves_identity (kind : DeckEnchantment) (amount : Int)
    (card next : CardInstance) (applied : kind.applyToDeckCard amount card = .ok next) :
    next.instanceId = card.instanceId ∧ next.ownerId = card.ownerId := by
  unfold applyToDeckCard applyToCard at applied
  split at applied
  · split at applied
    · cases applied
      unfold CardInstance.addKeyword
      split <;> exact ⟨rfl, rfl⟩
    · cases applied
      exact ⟨rfl, rfl⟩
  · contradiction

end DeckEnchantment

private inductive DeckSelection where
  | all
  | range (minimum maximum : Nat)
  | random (count : Nat)

private structure EnchantPickup where
  rarity : RelicRarity
  kind : DeckEnchantment
  amount : Int
  selection : DeckSelection

private def enchantPickup (mid : ModelId) : Option EnchantPickup :=
  if mid.category != ModelCategory.relic.slug then none else
    match mid.entry with
    | "PAELS_CLAW" => some ⟨.ancient, .goopy, 1, .all⟩
    | "TRI_BOOMERANG" => some ⟨.ancient, .instinct, 1, .range 3 3⟩
    | "PUNCH_DAGGER" => some ⟨.shop, .momentum, 5, .range 1 1⟩
    | "GNARLED_HAMMER" => some ⟨.shop, .sharp, 3, .range 0 3⟩
    | "KIFUDA" => some ⟨.shop, .adroit, 3, .range 0 3⟩
    | "BEAUTIFUL_BRACELET" => some ⟨.ancient, .swift, 2, .random 4⟩
    | _ => none

private def resolvePickupCards (spec : EnchantPickup) (deck : List CardInstance)
    (selected : Option (List CardInstanceId)) (rng : Option Rng) :
    Except String (List CardInstance × Option Rng) := do
  let enchant := spec.kind.applyToDeckCard spec.amount
  match spec.selection with
  | .all =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let deck ← deck.mapM fun c => if spec.kind.canEnchant c then enchant c else pure c
      return (deck, rng)
  | .random count =>
      unless selected.isNone do throw "unexpected deck enchantment selection"
      let some parent := rng | throw "missing player non-combat generation RNG"
      let candidates := deck.zipIdx.filter (fun (c, _) => spec.kind.canEnchant c)
      let (shuffled, next) := Rng.unstableShuffle candidates parent
      let deck ← (shuffled.take count).foldlM (fun current (c, index) => do
        let updated ← enchant c
        pure (current.set index updated)) deck
      return (deck, some next)
  | .range min max =>
      let candidates := deck.filter (spec.kind.canEnchant ·)
      if candidates.length ≤ min then
        unless selected.isNone do throw "unexpected deck enchantment selection"
        let deck ← deck.mapM fun c => if spec.kind.canEnchant c then enchant c else pure c
        return (deck, rng)
      else
        let some ids := selected | throw "missing deck enchantment selection"
        unless min ≤ ids.length && ids.length ≤ max && ids.eraseDups.length == ids.length do
          throw "invalid deck enchantment selection"
        -- `FromDeckForEnchantment` returns the submitted instances in selection order.
        let deck ← ids.foldlM (fun current id => do
          let some card := candidates.find? (·.instanceId == id) | throw "invalid deck enchantment selection"
          let updated ← enchant card
          return current.set (current.findIdx (·.instanceId == id)) updated) deck
        return (deck, rng)

private def passivePickupRarity (mid : ModelId) : Option RelicRarity :=
  if mid.category != ModelCategory.relic.slug then none else
    match mid.entry with
    | "FRESNEL_LENS" => some .event
    | "GLITTER" | "GOLDEN_PEARL" | "SILKEN_TRESS" | "SILVER_CRUCIBLE" | "PAELS_BLOOD"
    | "BLESSED_ANTLER" | "DIAMOND_DIADEM" => some .ancient
    | "WING_CHARM" | "LAVA_LAMP" => some .shop
    | "MOLTEN_EGG" | "FROZEN_EGG" | "TOXIC_EGG" | "WHITE_BEAST_STATUE" => some .rare
    | _ => none

/-- Obtain a resolved run relic and apply its pickup program to the owning player's permanent deck.
    The caller supplies any confirmed selection and owns personal-bag bookkeeping. This command
    appends the relic, removes it from the shared bag, then applies the modeled `AfterObtained`. -/
def obtainRunRelic (nav : RunNavigationState) (pid : PlayerId) (mid : ModelId)
    (selected : Option (List CardInstanceId) := none) : Except String RunNavigationState := do
  let spec := enchantPickup mid
  let some rarity := (spec.map (·.rarity)).orElse (fun _ => passivePickupRarity mid) |
    throw s!"unsupported relic obtain: {mid.entry}"
  let some owner := nav.runState.players.find? (·.playerId == pid) | throw s!"unknown relic recipient: {pid}"
  let relic : RelicInstance :=
    { modelId := mid, rarity, counter := if mid == ModelId.mkRelic "LAVA_LAMP" then 0 else -1 }
  let owner := { owner with relics := owner.relics ++ [relic] }
  let nav := { nav with grabBag := nav.grabBag.removeRelic mid }
  let rngs := nav.rngsFor pid
  let (deck, next) ← match spec with
    | some op => resolvePickupCards op owner.deck selected rngs.nonCombatGeneration
    | none => do
        unless selected.isNone do throw "unexpected deck enchantment selection"
        pure (owner.deck, rngs.nonCombatGeneration)
  let nav := if next.isSome then nav.setPlayerRngs pid { rngs with nonCombatGeneration := next } else nav
  let nav ← if mid == ModelId.mkRelic "SILKEN_TRESS" then do
    unless nav.runState.players.length == 1 do throw "unsupported multiplayer gold for Silken Tress"
    pure { nav with runState.gold := 0 }
  else if mid == ModelId.mkRelic "GOLDEN_PEARL" then do
    unless nav.runState.players.length == 1 do throw "unsupported multiplayer gold for Golden Pearl"
    pure { nav with runState.gold := nav.runState.gold + 150 }
  else pure nav
  return { nav with runState.players := nav.runState.players.map fun p =>
    if p.playerId == pid then { owner with deck } else p }

end Sts2Model.Run
