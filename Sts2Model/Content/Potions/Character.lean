/-
  Unified character potion definitions (11 potions).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def characterPotionDefs : List PotionDef := [
  { id := "BLOOD_POTION", program := { targetType := .anyPlayer, effect := (EffectM.healMaxHpPercent .chosenTarget (Dec.ofInt 20)) } },
  { id := "BONE_BREW", program := { targetType := .anyPlayer, effect := (EffectM.summonOsty (Dec.ofInt 15)) } },
  { id := "CUNNING_POTION", program := { targetType := .anyPlayer, effect := EffectM.createShivsForChosenPlayer 3 true } },
  { id := "FOCUS_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 2)), powerFromTarget := true } },
  { id := "GHOST_IN_A_JAR", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "INTANGIBLE_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "KINGS_COURAGE", program := { targetType := .anyPlayer, effect := (EffectM.forge (Dec.ofInt 15)) } },
  { id := "POISON_POTION", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 6)) } },
  { id := "POTION_OF_DOOM", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 33)) } },
  { id := "PRECISION_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 21)) } },
  { id := "SOLDIERS_STEW", program := { targetType := .anyPlayer, effect := (EffectM.addTaggedReplay .strike 1) } },
  { id := "STAR_POTION", program := { targetType := .anyPlayer, effect := (EffectM.gainStars 3) } }
]

end Sts2Model.Content
