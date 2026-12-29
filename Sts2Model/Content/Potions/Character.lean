/-
  Unified character potion definitions (18 potions).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def characterPotionDefs : List PotionDef := [
  { id := "ASHWATER", program := { targetType := .anyPlayer, effect := (EffectM.exhaustUpToFromHand 999999999) } },
  { id := "BLOOD_POTION", program := { targetType := .anyPlayer, usage := .anyTime, effect := (EffectM.healMaxHpPercent .chosenTarget (Dec.ofInt 20)) } },
  { id := "BONE_BREW", program := { targetType := .anyPlayer, effect := (EffectM.summonOsty (Dec.ofInt 15)) } },
  { id := "BOTTLED_SONG", program := { targetType := .anyPlayer, effect := (EffectM.generatePoolCardGroups [(.allCharacters, .hasTag .wah, 1), (.allCharacters, .hasTag .cho, 1), (.allCharacters, .hasTag .ki, 1)] false .freeThisTurn) } },
  { id := "COSMIC_CONCOCTION", program := { targetType := .anyPlayer, effect := (EffectM.generatePoolCards .colorless .all 3 true true .none .hand .bottom) } },
  { id := "CRYSTALLINE_EUPHORIA", program := { targetType := .anyPlayer, effect := (do
        EffectM.addGeneratedCard "JOY" .hand 3 .bottom false
        let space ← EffectM.getHandSpace
        if space > 0 then EffectM.addGeneratedCard "SADNESS" .hand space .bottom false) } },
  { id := "CUNNING_POTION", program := { verifiedResolvedPickup := true, targetType := .anyPlayer, effect := EffectM.createShivsForChosenPlayer 3 true } },
  { id := "ESSENCE_OF_DARKNESS", program := { targetType := .anyPlayer, effect := (do
        let cap ← EffectM.getOrbCapacity
        EffectM.channelOrb .dark cap) } },
  { id := "FOCUS_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 2)), powerFromTarget := true } },
  { id := "GHOST_IN_A_JAR", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "INTANGIBLE_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "KINGS_COURAGE", program := { targetType := .anyPlayer, effect := (EffectM.forge (Dec.ofInt 15)) } },
  { id := "POISON_POTION", program := { verifiedResolvedPickup := true, targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 6)) } },
  { id := "POTION_OF_CAPACITY", program := { targetType := .anyPlayer, effect := (EffectM.addOrbSlots 2) } },
  { id := "POTION_OF_DOOM", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 33)) } },
  { id := "POT_OF_GHOULS", program := { targetType := .anyPlayer, effect := (EffectM.addGeneratedCard "SOUL" .hand 2 .bottom false) } },
  { id := "PRECISION_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 21)) } },
  { id := "SOLDIERS_STEW", program := { targetType := .anyPlayer, effect := (EffectM.addTaggedReplay .strike 1) } },
  { id := "STAR_POTION", program := { targetType := .anyPlayer, effect := (EffectM.gainStars 3) } }
]

end Sts2Model.Content
