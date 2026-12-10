/-
  Unified Fool card definitions (90 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def foolCardsChunk0 : List CardDef := [
  { id := "ALL_IS_WELL"
  , className := "AllIsWell"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ALL_IS_WELL_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "ALL_IS_WELL_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "ANGUISH"
  , className := "Anguish"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (historyAttackSpec (HistoryCount.generated (some (ModelId.mkCard "SADNESS"))) 6 6 7 7) },
  { id := "ARCHERY"
  , className := "Archery"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ARCHERY_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "ARCHERY_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "ARROW_STAB"
  , className := "ArrowStab"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 12 else 9))
      if (← EffectM.playerHasAnyArrows) && (← EffectM.getHandSpace) > 0 then
        EffectM.moveFromCombatPile .discard .hand (.tagged .shoot)) },
  { id := "BLOSSOM_SHOT"
  , className := "BlossomShot"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.shootArrow .chosenTarget (Dec.ofNat (if up then 14 else 11)) (.command 1) [] (some (mkGenPower "STRETCH_POWER" .buff .counter .none false))) },
  { id := "BLOT_OUT_THE_SKY"
  , className := "BlotOutTheSky"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (effSpec fun _ =>
      EffectM.generatePoolCards .character (.hasTag .shoot) 1 true false .freeThisTurn) },
  { id := "BOUNCE"
  , className := "Bounce"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPower .self (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofInt (if up then 13 else 10)))
  , hooks := some (fun _ => returnCardIfPlayedLastTurn) },
  { id := "BOW_SMACK"
  , className := "BowSmack"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      let wasImpaled ← EffectM.targetHasPower impaledPowerModelId
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 11 else 8))
      if wasImpaled then EffectM.gainEnergy 1) },
  { id := "BRACE"
  , className := "Brace"
  , baseCost := 0
  , costsX := true
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up => do
      let x ← EffectM.evalEnergyX
      for _ in [:x] do
        EffectM.applyPower .self (mkGenPower "AIM_POWER" .buff .counter .none false)
          (Dec.ofInt (if up then 11 else 8))) },
  { id := "BRIGHTEN_UP"
  , className := "BrightenUp"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.addGeneratedCard "SADNESS" .hand 2 .bottom false
        EffectM.addGeneratedCard "JOY" .hand 3 .bottom false)
      else (do
        EffectM.addGeneratedCard "SADNESS" .hand 2 .bottom false
        EffectM.addGeneratedCard "JOY" .hand 2 .bottom false)) },
  { id := "CHO_BARBS"
  , className := "ChoBarbs"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , tags := [.cho]
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.applyPower .self (mkGenPower "CHO_BARBS_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.applyPower .self (mkGenPower "CHO_BARBS_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "CHO_CHORUS"
  , className := "ChoChorus"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , tags := [.cho]
  , baseBlock := Dec.ofInt 12
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.gainBlock .self (Dec.ofInt (if up then 15 else 12))
      EffectM.autoPlayFromPile .hand (fun c => c.hasTag .wah || c.hasTag .ki)) },
  { id := "CHO_FIRM"
  , className := "ChoFirm"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , tags := [.cho]
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up => do
      let hits := if (← EffectM.playerHasAnyArrows) then 2 else 1
      for _ in [:hits] do
        EffectM.gainBlock .self (Dec.ofInt (if up then 8 else 6))) },
  { id := "CHO_KI"
  , className := "ChoKi"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , tags := [.cho, .ki]
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.gainBlockThenReapplyPower (Dec.ofNat (if up then 11 else 8)) (mkGenPower "STRETCH_POWER" .buff .counter .none false)) },
  { id := "CHO_LIMBS"
  , className := "ChoLimbs"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , tags := [.cho]
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      for _ in [:2] do EffectM.gainBlock .self (Dec.ofNat (if up then 7 else 5)))
  , hooks := some (fun cs => mkMelodyDiscountBehavior .wahOrKi cs) },
  { id := "CHO_READY"
  , className := "ChoReady"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , tags := [.cho]
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        EffectM.applyPower .self (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.applyPower .self (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "CODA"
  , className := "Coda"
  , baseCost := 6
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 40
  , upgradeOps := some [.damage (Dec.ofInt 15)]
  , onPlay := some (simpleAttack .chosenTarget 40 55)
  , hooks := some (fun cs => mkMelodyDiscountBehavior .distinct cs) },
  { id := "COMPOST"
  , className := "Compost"
  , baseCost := 0
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "COMPOST_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "COMPOST_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "COVERING_FIRE"
  , className := "CoveringFire"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "COVERING_FIRE_POWER" .buff .counter .none false) (Dec.ofInt 11))
      else (EffectM.applyPower .self (mkGenPower "COVERING_FIRE_POWER" .buff .counter .none false) (Dec.ofInt 8))) },
  { id := "DEEP_STRETCH"
  , className := "DeepStretch"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofInt 10)
        let _ ← EffectM.draw 1)
      else (do
        EffectM.applyPower .self (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofInt 7)
        let _ ← EffectM.draw 1)) },
  { id := "DEFEND_FOOL"
  , className := "DefendFool"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , tags := [.defend]
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 8))
      else (EffectM.gainBlock .self (Dec.ofInt 5))) },
  { id := "DISLIKE_YOU"
  , className := "DislikeYou"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.applyPower .chosenTarget (mkGenPower "DISLIKE_YOU_POWER" .debuff .counter .none false) (Dec.ofInt 75))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "DISLIKE_YOU_POWER" .debuff .counter .none false) (Dec.ofInt 50))) },
  { id := "DIVINE_SHOT"
  , className := "DivineShot"
  , baseCost := 0
  , cardType := .attack
  , rarity := .ancient
  , targetType := .anyEnemy
  , keywords := [.retain]
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 40
  , upgradeOps := some [.damage (Dec.ofInt 10)]
  , onPlay := some (simpleShot 40 50) },
  { id := "ECSTASY"
  , className := "Ecstasy"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "ECSTASY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ENCORE"
  , className := "Encore"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 3
        EffectM.applyPower .self (mkGenPower "ENCORE_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 2
        EffectM.applyPower .self (mkGenPower "ENCORE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) }
]

def foolCardsChunk1 : List CardDef := [
  { id := "ENNUI"
  , className := "Ennui"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPowerAndPatch .self (mkGenPower "ENNUI_POWER" .buff .counter .none false)
        (Dec.ofInt (if up then 3 else 2)) fun p =>
          [(InternalKey.ennuiSadnessAmount, some (.nat (p.internalData.getNatD InternalKey.ennuiSadnessAmount 0 + 1)))]) },
  { id := "ENRAPTURE"
  , className := "Enrapture"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .chosenTarget (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 9)
        EffectM.applyPower .chosenTarget (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofInt 9))
      else (do
        EffectM.applyPower .chosenTarget (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 6)
        EffectM.applyPower .chosenTarget (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofInt 6))) },
  { id := "ENSEMBLE"
  , className := "Ensemble"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ENSEMBLE_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "ENSEMBLE_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "EPIC_RETRIEVAL"
  , className := "EpicRetrieval"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (simpleAttack .chosenTarget 15 20)
  , hooks := some (fun _ => epicRetrievalBehavior) },
  { id := "EXPLOSIVE_ARROWS"
  , className := "ExplosiveArrows"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "EXPLOSIVE_ARROWS_POWER" .buff .counter .none false) (Dec.ofInt 8))
      else (EffectM.applyPower .self (mkGenPower "EXPLOSIVE_ARROWS_POWER" .buff .counter .none false) (Dec.ofInt 6))) },
  { id := "FLORESCENCE"
  , className := "Florescence"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.exhaustTaggedForShot .shoot up) },
  { id := "FOOLISH_SHOT"
  , className := "FoolishShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (simpleShot 15 20) },
  { id := "GROWTH"
  , className := "Growth"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up => do
      let count ← EffectM.exhaustHandMatching (·.modelId == ModelId.mkCard "SADNESS")
      if count > 0 then
        EffectM.applyPower .self (mkGenPower "STRETCH_POWER" .buff .counter .none false)
          (Dec.ofNat (count * (if up then 6 else 4)))) },
  { id := "HARMONIC_SHIELD"
  , className := "HarmonicShield"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , gainsBlock := true
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let m ← EffectM.getHistoryCount .melodiesThisTurn
        EffectM.gainBlock .self (Dec.ofNat ((if up then 7 else 5) * m))) },
  { id := "HEAVY_SHOT"
  , className := "HeavyShot"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (simpleShot 20 25) },
  { id := "HIDDEN_ROOTS"
  , className := "HiddenRoots"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "HIDDEN_ROOTS_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "HIDDEN_ROOTS_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "HOBBLING_SHOT"
  , className := "HobblingShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      do
        let (dmg, stacks) := if up then (14, 2) else (13, 1)
        let amt := Dec.ofNat stacks
        EffectM.shootArrow .chosenTarget (Dec.ofNat dmg) (.command 1) [((mkWeakPower 0), amt), ((mkVulnerablePower 0), amt)]) },
  { id := "HONING"
  , className := "Honing"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "HONING_POWER" .buff .counter .none false) (Dec.ofInt 50))) },
  { id := "JEST"
  , className := "Jest"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 14
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 18)
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 14)
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)) },
  { id := "KI_CHANT"
  , className := "KiChant"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , tags := [.ki]
  , onPlay := some (effSpec fun up => EffectM.scryTopDrawPickOneDiscardRest (if up then 4 else 3)) },
  { id := "KI_HOP"
  , className := "KiHop"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.ki]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      let wasImpaled ← EffectM.targetHasPower impaledPowerModelId
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 8 else 7))
      if wasImpaled then
        let _ ← EffectM.draw (if up then 3 else 2)) },
  { id := "KI_REST"
  , className := "KiRest"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , tags := [.ki]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofNat (if up then 6 else 5))
        if ← EffectM.hasFinishedWithAnyTag [.wah, .cho] then EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) Dec.one) },
  { id := "KI_VERSE"
  , className := "KiVerse"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , tags := [.ki]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "KI_VERSE_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "KI_VERSE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "KI_WHIP"
  , className := "KiWhip"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 5) 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "LOCKED_IN"
  , className := "LockedIn"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (findInDrawSpec (.tagged .shoot)) },
  { id := "LOST_LUTE"
  , className := "LostLute"
  , baseCost := 3
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "LOST_LUTE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "LULLABY"
  , className := "Lullaby"
  , baseCost := 0
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "LULLABY_POWER" .buff .counter .none false) (Dec.ofInt 20))) },
  { id := "MELODIC_SHOT"
  , className := "MelodicShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.energy (-1), .damage (Dec.ofInt 1)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let hits := (← EffectM.getHistoryCount .melodiesThisTurn) + 1
        EffectM.shootArrow .chosenTarget (Dec.ofNat (if up then 13 else 12)) (.command hits)) },
  { id := "MOTIF"
  , className := "Motif"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "MOTIF_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "MOURNING_BLOW"
  , className := "MourningBlow"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 15 else 10))
      EffectM.setTransformAfterPlayIfLast "SADNESS")
  , hooks := some (fun _ => returnFromDefaultDiscard .hand .bottom) }
]

def foolCardsChunk2 : List CardDef := [
  { id := "MYTHIC_FORM"
  , className := "MythicForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPowerAndPatch .self (mkGenPower "MYTHIC_FORM_POWER" .buff .counter .none false)
        (Dec.ofInt 1) fun p =>
          if up then [(InternalKey.mythicFormUpgraded, some (.nat (p.internalData.getNatD InternalKey.mythicFormUpgraded 0 + 1)))]
          else []) },
  { id := "NAIL"
  , className := "Nail"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up => do
      if (← EffectM.targetHasPower impaledPowerModelId) then
        EffectM.attack .chosenTarget (Dec.ofInt (if up then 25 else 20))
        EffectM.applyPower .chosenTarget (mkWeakPower 0) (Dec.ofInt (if up then 3 else 2))
        EffectM.applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofInt (if up then 3 else 2))) },
  { id := "NOCK"
  , className := "Nock"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 7))
      else (EffectM.applyPower .self (mkGenPower "AIM_POWER" .buff .counter .none false) (Dec.ofInt 5))) },
  { id := "PUNCH_OF_JOY"
  , className := "PunchOfJoy"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 17 else 13))
      EffectM.transformRandomInHand (·.modelId == ModelId.mkCard "SADNESS") "JOY") },
  { id := "QUICK_SHOT"
  , className := "QuickShot"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (simpleShot 10 13) },
  { id := "QUIETUS"
  , className := "Quietus"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "QUIETUS_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "QUIETUS_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "QUIVER"
  , className := "Quiver"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainArrowSlot
        EffectM.gainArrowSlot)
      else (EffectM.gainArrowSlot)) },
  { id := "RAIN_SHOT"
  , className := "RainShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.shootArrow .chosenTarget (Dec.ofNat (if up then 15 else 12)) (.receiptSplash [ModelId.mkPower "AIM_POWER", ModelId.mkPower "QUIETUS_POWER"])) },
  { id := "RAPID_SHOT"
  , className := "RapidShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 3
  , onPlay := some (effSpec fun up =>
      EffectM.shootArrow .chosenTarget (Dec.ofNat 3) (.command (if up then 4 else 3))) },
  { id := "RECALL"
  , className := "Recall"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        if ← EffectM.dislodgeOwnArrows then
          EffectM.moveFromCombatPile .discard .draw .all true)) },
  { id := "REPEAT_SHOT"
  , className := "RepeatShot"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX
        EffectM.shootArrow .chosenTarget (Dec.ofNat (if up then 20 else 15)) (.command x)) },
  { id := "RHYTHM_STRIKE"
  , className := "RhythmStrike"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget .melodiesThisTurn 4 5 1) },
  { id := "RUMMAGE"
  , className := "Rummage"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)
      else (do
        let _ ← EffectM.draw 3
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)) },
  { id := "SELF_DEPRECATE"
  , className := "SelfDeprecate"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .allAllies
  , onPlay := some (effSpec fun up =>
      do
        EffectM.addGeneratedCard "SADNESS" .hand
        let joy := if up then 3 else 2
        EffectM.forEachTeamPlayer false fun pid _ =>
          EffectM.addGeneratedCardFor pid "JOY" .hand joy .bottom false) },
  { id := "SERRATED_ARROWS"
  , className := "SerratedArrows"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SERRATED_ARROWS_POWER" .buff .counter .none false) (Dec.ofInt 50))
      else (EffectM.applyPower .self (mkGenPower "SERRATED_ARROWS_POWER" .buff .counter .none false) (Dec.ofInt 25))) },
  { id := "SHOW_OFF"
  , className := "ShowOff"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some []
  , onPlay := some (effSpec fun up => EffectM.playShowOff (if up then 3 else 2)) },
  { id := "SIMPLETON"
  , className := "Simpleton"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SIMPLETON_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SKY_SHOT"
  , className := "SkyShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust, .innate]
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 30
  , upgradeOps := some [.damage (Dec.ofInt 10)]
  , onPlay := some (simpleShot 30 40) },
  { id := "SONG_PATH"
  , className := "SongPath"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SONG_PATH_POWER" .buff .counter .none false) (Dec.ofInt 7))
      else (EffectM.applyPower .self (mkGenPower "SONG_PATH_POWER" .buff .counter .none false) (Dec.ofInt 5))) },
  { id := "SORROWFUL_STRIKE"
  , className := "SorrowfulStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 17) 1
        EffectM.addGeneratedCard "SADNESS" .hand 2 .bottom false)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.addGeneratedCard "SADNESS" .hand 2 .bottom false)) },
  { id := "STEADY_CADENCE"
  , className := "SteadyCadence"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 13 else 10))
        let n ← EffectM.getHistoryCount .melodiesThisTurn
        let _ ← EffectM.draw n) },
  { id := "STRIKE_FOOL"
  , className := "StrikeFool"
  , baseCost := 1
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 9) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 6) 1)) },
  { id := "TIMBER"
  , className := "Timber"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (attackFollowUpSpec 20 25 fun up results => do
        if results.any (·.wasTargetKilled) then
          EffectM.attack .allEnemies (Dec.ofNat (if up then 35 else 30))) },
  { id := "TRICK_SHOT"
  , className := "TrickShot"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (simpleShot 12 15)
  , hooks := some (fun _ => trickShotBehavior) },
  { id := "TUNE"
  , className := "Tune"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TUNE_POWER" .buff .counter .none false) (Dec.ofInt 1))) }
]

def foolCardsChunk3 : List CardDef := [
  { id := "UPROOT"
  , className := "Uproot"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        if ← EffectM.dislodgeOwnArrows then
          EffectM.applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofNat (if up then 4 else 3))) },
  { id := "VIOLENT_CHORD"
  , className := "ViolentChord"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "VIOLENT_CHORD_POWER" .buff .counter .none false) (Dec.ofInt 12))
      else (EffectM.applyPower .self (mkGenPower "VIOLENT_CHORD_POWER" .buff .counter .none false) (Dec.ofInt 9))) },
  { id := "VITRIOL"
  , className := "Vitriol"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)
      else (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.addGeneratedCard "SADNESS" .hand 1 .bottom false)) },
  { id := "WAH_BLAST"
  , className := "WahBlast"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , tags := [.wah]
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let hits := if ← EffectM.hasFinishedWithAnyTag [.cho, .ki] then 2 else 1
        EffectM.attack .allEnemies (Dec.ofNat (if up then 18 else 14)) hits) },
  { id := "WAH_CHO"
  , className := "WahCho"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.wah, .cho]
  , baseDamage := Dec.ofInt 3
  , baseBlock := Dec.ofInt 3
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 2), .block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        EffectM.attack .chosenTarget (Dec.ofInt 5) 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 3)
        EffectM.attack .chosenTarget (Dec.ofInt 3) 1)) },
  { id := "WAH_CHO_KI"
  , className := "WahChoKi"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.wah, .cho, .ki]
  , baseDamage := Dec.ofInt 9
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 3), .block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 12)
        EffectM.attack .chosenTarget (Dec.ofInt 12) 1
        let _ ← EffectM.draw 2)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        let _ ← EffectM.draw 1)) },
  { id := "WAH_HAMMER"
  , className := "WahHammer"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.wah]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => EffectM.attack .chosenTarget (Dec.ofInt (if up then 12 else 9)))
  , hooks := some (fun _ => wahHammerBehavior) },
  { id := "WAH_KI"
  , className := "WahKi"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.wah, .ki]
  , baseDamage := Dec.ofInt 2
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 4) 2
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 2) 2
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "WAH_SWEEP"
  , className := "WahSweep"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , tags := [.wah]
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 11) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 8) 1)) },
  { id := "WAH_SYMPHONY"
  , className := "WahSymphony"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , tags := [.wah]
  , onPlay := some (effSpec fun up => do
      let n ← EffectM.countAllCombatCards (fun c => c.hasTag .wah || c.hasTag .cho || c.hasTag .ki)
      EffectM.attack .allEnemies (Dec.ofNat (6 + (if up then 6 else 4) * n))) },
  { id := "WAH_TOUCH"
  , className := "WahTouch"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.wah]
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "WHISTLING_ARROWS"
  , className := "WhistlingArrows"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 3
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (simpleBlock 3 4)
  , hooks := some (fun _ => whistlingArrowsBehavior) },
  { id := "WREST"
  , className := "Wrest"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        if ← EffectM.dislodgeOwnArrows then
          let _ ← EffectM.draw (if up then 3 else 2)) },
  { id := "YAH"
  , className := "Yah"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "YAH_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "YAH_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "YOGA"
  , className := "Yoga"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , onPlay := some (effSpec fun up =>
      EffectM.applyPower .livingTeammatePlayers (mkGenPower "STRETCH_POWER" .buff .counter .none false) (Dec.ofNat (if up then 8 else 6))) }
]

def foolCards : List CardDef :=
  foolCardsChunk0 ++ (foolCardsChunk1 ++ (foolCardsChunk2 ++ (foolCardsChunk3)))

end Sts2Model.Content
