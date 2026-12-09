/-
  Unified common potion definitions (30 potions).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def commonPotionDefs : List PotionDef := [
  { id := "BEETLE_JUICE", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "SHRINK_POWER" .debuff .counter .none true) (Dec.ofInt 4)) } },
  { id := "BLOCK_POTION", program := { targetType := .anyPlayer, effect := (EffectM.gainBlock .chosenTarget (Dec.ofInt 12) BlockProps.nonCardUnpowered) } },
  { id := "CLARITY", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 1
        EffectM.applyPower .chosenTarget (mkGenPower "CLARITY_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "CURE_ALL", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 2) } },
  { id := "DEXTERITY_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 2)) } },
  { id := "DUPLICATOR", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DUPLICATION_POWER" .buff .counter .none false) (Dec.ofInt 1)), powerFromTarget := true } },
  { id := "ENERGY_POTION", program := { targetType := .anyPlayer, effect := (EffectM.gainEnergy 2) } },
  { id := "EXPLOSIVE_AMPOULE", program := { targetType := .allEnemies, effect := (EffectM.dealDamage .allEnemies (Dec.ofInt 10) 1 DamageProps.nonCardUnpowered false) } },
  { id := "FIRE_POTION", program := { targetType := .anyEnemy, effect := (EffectM.dealDamage .chosenTarget (Dec.ofInt 20) 1 DamageProps.nonCardUnpowered false) } },
  { id := "FLEX_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "FLEX_POTION_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "FRUIT_JUICE", program := { targetType := .anyPlayer, effect := (EffectM.gainMaxHp .chosenTarget (Dec.ofInt 5)) } },
  { id := "FYSH_OIL", program := { targetType := .anyPlayer, effect := (do
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 1)) } },
  { id := "GIGANTIFICATION_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "GIGANTIFICATION_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "HEART_OF_IRON", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 7)) } },
  { id := "LIQUID_BRONZE", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "THORNS_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "LUCKY_TONIC", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "BUFFER_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "MAZALETHS_GIFT", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "RITUAL_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "POTION_OF_BINDING", program := { targetType := .allEnemies, effect := (do
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1)) } },
  { id := "POWDERED_DEMISE", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DEMISE_POWER" .debuff .counter .none false) (Dec.ofInt 9)) } },
  { id := "RADIANT_TINCTURE", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainEnergy 1
        EffectM.applyPower .chosenTarget (mkGenPower "RADIANCE_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "REGEN_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "REGEN_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "SHACKLING_POTION", program := { targetType := .allEnemies, effect := (EffectM.applyPower .allEnemies (mkGenPower "SHACKLING_POTION_POWER" .debuff .counter .none false) (Dec.ofInt 7)) } },
  { id := "SHIP_IN_A_BOTTLE", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainBlock .chosenTarget (Dec.ofInt 10) BlockProps.nonCardUnpowered
        EffectM.applyPower .chosenTarget (mkGenPower "BLOCK_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 10)) } },
  { id := "SNECKO_OIL", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 7
        EffectM.randomizeHandEnergyCosts) } },
  { id := "SPEED_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "SPEED_POTION_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "STABLE_SERUM", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 2)) } },
  { id := "STRENGTH_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2)) } },
  { id := "SWIFT_POTION", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 3) } },
  { id := "VULNERABLE_POTION", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3)) } },
  { id := "WEAK_POTION", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)) } }
]

end Sts2Model.Content
