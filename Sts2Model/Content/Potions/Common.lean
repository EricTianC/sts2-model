/-
  Unified common, event, token, and deprecated potion definitions (50 potions).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def commonPotionDefs : List PotionDef := [
  { id := "AMBERGRIS", program := { targetType := .anyPlayer, usage := .anyTime, effect := (do
        EffectM.healMaxHpPercent .chosenTarget (Dec.ofInt 50)
        EffectM.applyPower .chosenTarget (mkGenPower "EXTRA_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "ATTACK_POTION", program := { targetType := .anyPlayer, effect := (EffectM.chooseFromGeneratedPool .character (.cardType .attack) 3 false true true) } },
  { id := "BEETLE_JUICE", program := { verifiedResolvedPickup := true, targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "SHRINK_POWER" .debuff .counter .none true) (Dec.ofInt 4)) } },
  { id := "BLESSING_OF_THE_FORGE", program := { targetType := .anyPlayer, effect := (EffectM.upgradeCombatCards (some .hand)) } },
  { id := "BLOCK_POTION", program := { verifiedResolvedPickup := true, targetType := .anyPlayer, effect := (EffectM.gainBlock .chosenTarget (Dec.ofInt 12) BlockProps.nonCardUnpowered) } },
  { id := "BOTTLED_POTENTIAL", program := { targetType := .anyPlayer, effect := (EffectM.rebootHand 5) } },
  { id := "CLARITY", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 1
        EffectM.applyPower .chosenTarget (mkGenPower "CLARITY_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "COLORLESS_POTION", program := { targetType := .anyPlayer, effect := (EffectM.chooseFromGeneratedPool .colorless .all 3 false true true) } },
  { id := "CURE_ALL", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 2) } },
  { id := "DEPRECATED_POTION", program := { targetType := .anyEnemy, effect := pure () } },
  { id := "DEXTERITY_POTION", program := { verifiedResolvedPickup := true, targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 2)) } },
  { id := "DISTILLED_CHAOS", program := { targetType := .anyPlayer, effect := (EffectM.autoPlayDrawTop 3 false) } },
  { id := "DROPLET_OF_PRECOGNITION", program := { targetType := .anyPlayer, effect := (EffectM.moveFromCombatPile .draw .hand .all false) } },
  { id := "DUPLICATOR", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DUPLICATION_POWER" .buff .counter .none false) (Dec.ofInt 1)), powerFromTarget := true } },
  { id := "ENERGY_POTION", program := { verifiedResolvedPickup := true, targetType := .anyPlayer, effect := (EffectM.gainEnergy 2) } },
  { id := "ENTROPIC_BREW", program := { targetType := .anyPlayer, usage := .anyTime, effect := EffectM.fillOpenPotionSlotsOutOfCombat } },
  { id := "EXPLOSIVE_AMPOULE", program := { verifiedResolvedPickup := true, targetType := .allEnemies, effect := (EffectM.dealDamage .allEnemies (Dec.ofInt 10) 1 DamageProps.nonCardUnpowered false) } },
  { id := "FAIRY_IN_A_BOTTLE", program := { targetType := .self, usage := .automatic, effect := (EffectM.healMaxHpPercentMin .chosenTarget (Dec.ofInt 30) Dec.one) } },
  { id := "FIRE_POTION", program := { verifiedResolvedPickup := true, targetType := .anyEnemy, effect := (EffectM.dealDamage .chosenTarget (Dec.ofInt 20) 1 DamageProps.nonCardUnpowered false) } },
  { id := "FLEX_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "FLEX_POTION_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "FORTIFIER", program := { targetType := .anyPlayer, effect := EffectM.tripleChosenBlockUnpowered } },
  { id := "FOUL_POTION", program := { targetType := .allEnemies, usage := .anyTime, effect := (EffectM.dealDamage .allNonPetCreatures (Dec.ofInt 12) 1 DamageProps.nonCardUnpowered false) } },
  { id := "FRUIT_JUICE", program := { targetType := .anyPlayer, usage := .anyTime, effect := (EffectM.gainMaxHp .chosenTarget (Dec.ofInt 5)) } },
  { id := "FYSH_OIL", program := { targetType := .anyPlayer, effect := (do
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 1)) } },
  { id := "GAMBLERS_BREW", program := { targetType := .anyPlayer, effect := EffectM.discardChosenHandAndDraw } },
  { id := "GIGANTIFICATION_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "GIGANTIFICATION_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "GLOWWATER_POTION", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.exhaustHandMatching (fun _ => true)
        let _ ← EffectM.draw 10) } },
  { id := "HEART_OF_IRON", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 7)) } },
  { id := "LIQUID_BRONZE", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "THORNS_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "LIQUID_MEMORIES", program := { targetType := .anyPlayer, effect := (EffectM.moveFromCombatPileFreeThisTurn .discard .hand .all false) } },
  { id := "LUCKY_TONIC", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "BUFFER_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "MAZALETHS_GIFT", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "RITUAL_POWER" .buff .counter .none false) (Dec.ofInt 1)) } },
  { id := "OROBIC_ACID", program := { targetType := .anyPlayer, effect := (EffectM.generatePoolCardGroups [(.character, .cardType .attack, 1), (.character, .cardType .skill, 1), (.character, .cardType .power, 1)] false .freeThisTurn) } },
  { id := "POTION_OF_BINDING", program := { targetType := .allEnemies, effect := (do
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1)) } },
  { id := "POTION_SHAPED_ROCK", program := { targetType := .anyEnemy, effect := (EffectM.dealDamage .chosenTarget (Dec.ofInt 15) 1 DamageProps.nonCardUnpowered false) } },
  { id := "POWDERED_DEMISE", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "DEMISE_POWER" .debuff .counter .none false) (Dec.ofInt 9)) } },
  { id := "POWER_POTION", program := { targetType := .anyPlayer, effect := (EffectM.chooseFromGeneratedPool .character (.cardType .power) 3 false true true) } },
  { id := "RADIANT_TINCTURE", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainEnergy 1
        EffectM.applyPower .chosenTarget (mkGenPower "RADIANCE_POWER" .buff .counter .none false) (Dec.ofInt 3)) } },
  { id := "REGEN_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "REGEN_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "SHACKLING_POTION", program := { targetType := .allEnemies, effect := (EffectM.applyPower .allEnemies (mkGenPower "SHACKLING_POTION_POWER" .debuff .counter .none false) (Dec.ofInt 7)) } },
  { id := "SHIP_IN_A_BOTTLE", program := { targetType := .anyPlayer, effect := (do
        EffectM.gainBlock .chosenTarget (Dec.ofInt 10) BlockProps.nonCardUnpowered
        EffectM.applyPower .chosenTarget (mkGenPower "BLOCK_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 10)) } },
  { id := "SKILL_POTION", program := { targetType := .anyPlayer, effect := (EffectM.chooseFromGeneratedPool .character (.cardType .skill) 3 false true true) } },
  { id := "SNECKO_OIL", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 7
        EffectM.randomizeHandEnergyCosts) } },
  { id := "SPEED_POTION", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "SPEED_POTION_POWER" .buff .counter .none false) (Dec.ofInt 5)) } },
  { id := "STABLE_SERUM", program := { targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 2)) } },
  { id := "STRENGTH_POTION", program := { verifiedResolvedPickup := true, targetType := .anyPlayer, effect := (EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2)) } },
  { id := "SWIFT_POTION", program := { targetType := .anyPlayer, effect := (do
        let _ ← EffectM.draw 3) } },
  { id := "TOUCH_OF_INSANITY", program := { targetType := .anyPlayer, effect := EffectM.chooseHandFreeThisCombat } },
  { id := "VULNERABLE_POTION", program := { verifiedResolvedPickup := true, targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3)) } },
  { id := "WEAK_POTION", program := { targetType := .anyEnemy, effect := (EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)) } }
]

end Sts2Model.Content
