import Sts2Model.Hook.RunBehavior
import Sts2Model.Run.Odds

namespace Sts2Model.Run

open Core Model Hook

/-- `BlitzMerchantEntryType.cs:3–25`. Order matters to both kinds of draw. -/
inductive BlitzMerchantEntryType where
  | cardUpgrade | upgradedCardReward | randomUpgrades | cardTransform | cardRemoval
  | cardRewards | colorlessCardReward | potions | cardEnchant | enchantedCardReward
  | prismaticCardReward | rareCardReward | upgradedRareCard | relic
  | glam | twoMoreChoices | cardRewardOfEachRarity | upgradedRareCardReward | twoRelics | fullHealAndMaxHp
  deriving Repr, DecidableEq

namespace BlitzMerchantEntryType

def name : BlitzMerchantEntryType → String
  | .cardUpgrade => "CardUpgrade"
  | .upgradedCardReward => "UpgradedCardReward"
  | .randomUpgrades => "RandomUpgrades"
  | .cardTransform => "CardTransform"
  | .cardRemoval => "CardRemoval"
  | .cardRewards => "CardRewards"
  | .colorlessCardReward => "ColorlessCardReward"
  | .potions => "Potions"
  | .cardEnchant => "CardEnchant"
  | .enchantedCardReward => "EnchantedCardReward"
  | .prismaticCardReward => "PrismaticCardReward"
  | .rareCardReward => "RareCardReward"
  | .upgradedRareCard => "UpgradedRareCard"
  | .relic => "Relic"
  | .glam => "Glam"
  | .twoMoreChoices => "TwoMoreChoices"
  | .cardRewardOfEachRarity => "CardRewardOfEachRarity"
  | .upgradedRareCardReward => "UpgradedRareCardReward"
  | .twoRelics => "TwoRelics"
  | .fullHealAndMaxHp => "FullHealAndMaxHp"

def ordinary : List BlitzMerchantEntryType :=
  [.cardUpgrade, .upgradedCardReward, .randomUpgrades, .cardTransform, .cardRemoval,
   .cardRewards, .colorlessCardReward, .potions, .cardEnchant, .enchantedCardReward,
   .prismaticCardReward, .rareCardReward, .upgradedRareCard, .relic]

def cursed : List BlitzMerchantEntryType :=
  [.glam, .twoMoreChoices, .cardRewardOfEachRarity, .upgradedRareCardReward, .twoRelics, .fullHealAndMaxHp]

def isCursed (kind : BlitzMerchantEntryType) : Bool := cursed.contains kind

def isRare : BlitzMerchantEntryType → Bool
  | .prismaticCardReward | .rareCardReward | .upgradedRareCard => true
  | _ => false

end BlitzMerchantEntryType

inductive BlitzEntryStatus where
  | available | used | disabled
  deriving Repr, DecidableEq

/-- The constructor draws the enchantment or character when stocking, not when buying. -/
structure BlitzMerchantEntry where
  kind : BlitzMerchantEntryType
  status : BlitzEntryStatus := .available
  modelId : Option ModelId := none
  amount : Nat := 0
  deriving Repr, DecidableEq

structure BlitzMerchantChoice where
  kind : BlitzMerchantEntryType
  modelId : Option ModelId
  wasPicked : Bool
  deriving Repr, DecidableEq

structure BlitzMerchantVisit where
  act : Nat
  floor : Nat
  choices : List BlitzMerchantChoice := []
  deriving Repr, DecidableEq

/-- Local to one customer. `pending` spans the complete nested RewardsCmd call;
    the entry is still available until the purchase has actually completed. -/
structure BlitzShop where
  entries : List BlitzMerchantEntry
  choicesRemaining : Nat := 3
  pending : Option Nat := none
  deriving Repr, DecidableEq

/-- `BlitzRunModel.cs` static initializer. Both enchantment rolls use this order. -/
def blitzEnchantments : List (DeckEnchantment × Nat) :=
  [(.sharp, 2), (.nimble, 3), (.adroit, 3), (.steady, 1), (.swift, 2), (.vigorous, 5)]

private def generateBlitzEntry (p : Player) (classes : List ModelId) (kind : BlitzMerchantEntryType)
    (rng : Rng) : Except String (BlitzMerchantEntry × Rng) := do
  match kind with
  | .cardEnchant =>
      let eligible := blitzEnchantments.filter fun (e, _) => p.deck.any (e.canEnchant ·)
      let (some (e, amount), next) := rng.nextItem eligible | throw "no eligible Blitz shop enchantment"
      return ({ kind, modelId := some e.modelId, amount }, next)
  | .prismaticCardReward =>
      -- UnlockState.cs:57–85: when the alternatives are empty, the only
      -- unlocked character is the native fallback. NextItem consumes no draw.
      let (picked, next) := rng.nextItem (classes.filter (· != p.characterId))
      let some id := picked.orElse (fun _ => classes.head?) | throw "missing unlocked Blitz characters"
      return ({ kind, modelId := some id }, next)
  | .glam => return ({ kind, modelId := some DeckEnchantment.glam.modelId, amount := 1 }, rng)
  | _ => return ({ kind }, rng)

/-- `Rng.cs:333–347`: subtract weights in enum order; an exact boundary
    belongs to the earlier entry, unlike `NextInt` on a duplicated list. -/
private def weightedEntry (pool : List BlitzMerchantEntryType) (sample : Float32) :
    Except String BlitzMerchantEntryType := do
  let weight := fun (k : BlitzMerchantEntryType) => if k.isRare then (0.5 : Float32) else 1
  let mut remaining := sample * pool.foldl (fun sum k => sum + weight k) 0
  for kind in pool do
    remaining := remaining - weight kind
    if remaining ≤ 0 then return kind
  throw "empty Blitz merchant entry pool"

/-- `MerchantInventory.cs:132–155,209–236`. The five weighted picks are without
    replacement. Their constructors may advance Shops before the next pick. -/
def rollBlitzShop (p : Player) (classes : List ModelId) (shops : Rng) : Except String (BlitzShop × Rng) := do
  let mut pool := BlitzMerchantEntryType.ordinary
  let mut entries := []
  let mut rng := shops
  for _ in [:5] do
    let (sample, next) := CardRarityOddsF32.nextFloat rng
    let kind ← weightedEntry pool sample
    pool := pool.erase kind
    let (entry, after) ← generateBlitzEntry p classes kind next
    entries := entry :: entries
    rng := after
  let (some kind, next) := rng.nextItem BlitzMerchantEntryType.cursed | throw "empty cursed Blitz entry pool"
  let (entry, after) ← generateBlitzEntry p classes kind next
  return ({ entries := (entry :: entries).reverse }, after)

def BlitzMerchantEntry.history (entry : BlitzMerchantEntry) (picked : Bool) : BlitzMerchantChoice :=
  ⟨entry.kind, if entry.kind == .glam then none else entry.modelId, picked⟩

/-- `MerchantInventory.UpdateEntries`: the purchased slot becomes Used, not
    Disabled. Previously used entries are untouched, even on the last pick. -/
def BlitzShop.complete (shop : BlitzShop) (slot : Nat) : BlitzShop :=
  let left := shop.choicesRemaining - 1
  let used := shop.entries.modify slot fun e => { e with status := .used }
  let entries := if left == 0 then used.map fun e =>
      if e.status == .available then { e with status := .disabled } else e
    else used
  { entries, choicesRemaining := left, pending := none }

end Sts2Model.Run
