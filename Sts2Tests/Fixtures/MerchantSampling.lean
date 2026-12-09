import Sts2Model.Run.SilentNativePools

namespace Sts2Tests.Fixtures.MerchantSampling

open Sts2Model.Core Sts2Model.Run

/-- Resolved fixture candidates in source order; not an unlocked shop pool. -/
def pool : StandardMerchantPools :=
  let card (id : String) (rarity : CardRarity) (kind : CardType) : MerchantCardCandidate :=
    ⟨⟨ModelId.mkCard id, rarity, none⟩, kind⟩
  let potion (id : String) (rarity : PotionRewardRarity) : RewardPotionCandidate := ⟨ModelId.mkPotion id, rarity⟩
  let relic (id : String) (price : Nat) : MerchantRelicRule := ⟨ModelId.mkRelic id, price, true, true⟩
  { colored := [card "ACROBATICS" .uncommon .skill, card "ADRENALINE" .rare .skill,
      card "AFTERIMAGE" .rare .power, card "BACKFLIP" .common .skill, card "BACKSTAB" .uncommon .attack,
      card "DAGGER_SPRAY" .common .attack, card "DAGGER_THROW" .common .attack, card "DEADLY_POISON" .common .skill,
      card "ENVENOM" .rare .power, card "FLECHETTES" .uncommon .attack, card "SLICE" .common .attack]
    colorless := [card "DARK_SHACKLES" .uncommon .skill, card "FLASH_OF_STEEL" .uncommon .attack,
      card "HAND_OF_GREED" .rare .attack, card "MASTER_OF_STRATEGY" .rare .skill]
    potions := [potion "BEETLE_JUICE" .rare, potion "BLOCK_POTION" .common, potion "ENERGY_POTION" .common,
      potion "FRUIT_JUICE" .rare, potion "GHOST_IN_A_JAR" .rare, potion "POISON_POTION" .common,
      potion "POWDERED_DEMISE" .uncommon, potion "SPEED_POTION" .common, potion "VULNERABLE_POTION" .common,
      potion "LIQUID_BRONZE" .uncommon]
    relicRules := [{ relic "ANCHOR" 175 with allowedInRun := false }, relic "BAG_OF_PREPARATION" 175,
      relic "HAPPY_FLOWER" 175, relic "ORICHALCUM" 225, relic "MANGO" 275, relic "WHITE_BEAST_STATUE" 275,
      { relic "OLD_COIN" 275 with allowedInShop := false }, relic "LAVA_LAMP" 200, relic "WING_CHARM" 200] }

def bags : RelicGrabBag :=
  let ids := List.map ModelId.mkRelic
  { common := ids ["ANCHOR", "BAG_OF_PREPARATION", "HAPPY_FLOWER"], uncommon := ids ["ORICHALCUM"],
    rare := ids ["MANGO", "WHITE_BEAST_STATUE", "OLD_COIN"], shop := ids ["LAVA_LAMP", "WING_CHARM"] }

def project (stock : RolledMerchantStock) (bag : RelicGrabBag) (draws : Nat) : String :=
  let card := fun (v : Option RolledMerchantCard) => v.elim "-" fun q =>
    s!"{q.candidate.modelId.entry}:{q.price}:{if q.onSale then 1 else 0}"
  let item := fun (v : Option MerchantItemQuote) => v.elim "-" fun q => s!"{q.modelId.entry}:{q.price}"
  let contents := fun (ids : List ModelId) => if ids.isEmpty then "-" else String.intercalate "," (ids.map (·.entry))
  String.intercalate "|" [String.intercalate "," (stock.cards.map card),
    String.intercalate "," (stock.relics.map item), String.intercalate "," (stock.potions.map item), toString draws,
    String.intercalate ";" ([bag.common, bag.uncommon, bag.rare, bag.shop].map contents)]

end Sts2Tests.Fixtures.MerchantSampling
