/-
  Unified Ironclad card definitions (90 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def ironcladCardsChunk0 : List CardDef := [
  { id := "AGGRESSION"
  , className := "Aggression"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "AGGRESSION_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ANGER"
  , className := "Anger"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 8 else 6))
        EffectM.cloneSourceToDiscard none) },
  { id := "ARMAMENTS"
  , className := "Armaments"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat 5)
        if up then EffectM.upgradeCombatCards (some .hand) else EffectM.chooseHandUpgrade) },
  { id := "ASHEN_STRIKE"
  , className := "AshenStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.strike]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let cnt ← EffectM.getPileCount .exhaust
        EffectM.attack .chosenTarget (Dec.add (Dec.ofInt 6) (Dec.mul (Dec.ofInt 4) (Dec.ofNat cnt))) 1)
      else (do
        let cnt ← EffectM.getPileCount .exhaust
        EffectM.attack .chosenTarget (Dec.add (Dec.ofInt 6) (Dec.mul (Dec.ofInt 3) (Dec.ofNat cnt))) 1)) },
  { id := "BARRICADE"
  , className := "Barricade"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "BARRICADE_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "BASH"
  , className := "Bash"
  , baseCost := 2
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "BATTLE_TRANCE"
  , className := "BattleTrance"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4
        EffectM.applyPower .self (mkGenPower "NO_DRAW_POWER" .debuff .single .none false) (Dec.ofInt 1))
      else (do
        let _ ← EffectM.draw 3
        EffectM.applyPower .self (mkGenPower "NO_DRAW_POWER" .debuff .single .none false) (Dec.ofInt 1))) },
  { id := "BLAZE"
  , className := "Blaze"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 7))
      else (EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 5))) },
  { id := "BLOODLETTING"
  , className := "Bloodletting"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 3) 1 DamageProps.cardHpLoss false
        EffectM.gainEnergy 3)
      else (do
        EffectM.dealDamage .self (Dec.ofInt 3) 1 DamageProps.cardHpLoss false
        EffectM.gainEnergy 2)) },
  { id := "BLOOD_WALL"
  , className := "BloodWall"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 16
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 2) 1 DamageProps.cardHpLoss false
        EffectM.gainBlock .self (Dec.ofInt 20))
      else (do
        EffectM.dealDamage .self (Dec.ofInt 2) 1 DamageProps.cardHpLoss false
        EffectM.gainBlock .self (Dec.ofInt 16))) },
  { id := "BLUDGEON"
  , className := "Bludgeon"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 32
  , upgradeOps := some [.damage (Dec.ofInt 10)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 42) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 32) 1)) },
  { id := "BODY_SLAM"
  , className := "BodySlam"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        let blk ← EffectM.getActorBlock
        EffectM.attack .chosenTarget blk 1)) },
  { id := "BRAND"
  , className := "Brand"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 1) 1 DamageProps.cardHpLoss false
        EffectM.exhaustFromHand 1
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2))
      else (do
        EffectM.dealDamage .self (Dec.ofInt 1) 1 DamageProps.cardHpLoss false
        EffectM.exhaustFromHand 1
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1))) },
  { id := "BREAK"
  , className := "Break"
  , baseCost := 1
  , cardType := .attack
  , rarity := .ancient
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 10)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 30) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 7))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 5))) },
  { id := "BREAKTHROUGH"
  , className := "Breakthrough"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 1) 1 DamageProps.cardHpLoss false
        EffectM.attack .allEnemies (Dec.ofInt 13) 1)
      else (do
        EffectM.dealDamage .self (Dec.ofInt 1) 1 DamageProps.cardHpLoss false
        EffectM.attack .allEnemies (Dec.ofInt 9) 1)) },
  { id := "BULLY"
  , className := "Bully"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (do
        let amt ← EffectM.getChosenPowerAmount (ModelId.mkPower "VULNERABLE_POWER")
        EffectM.attack .chosenTarget (Dec.add (Dec.ofInt 4) (Dec.mul (Dec.ofInt 3) (Dec.ofInt amt))) 1)
      else (do
        let amt ← EffectM.getChosenPowerAmount (ModelId.mkPower "VULNERABLE_POWER")
        EffectM.attack .chosenTarget (Dec.add (Dec.ofInt 4) (Dec.mul (Dec.ofInt 2) (Dec.ofInt amt))) 1)) },
  { id := "BURNING_PACT"
  , className := "BurningPact"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.exhaustFromHand 1
        let _ ← EffectM.draw 3)
      else (do
        EffectM.exhaustFromHand 1
        let _ ← EffectM.draw 2)) },
  { id := "CASCADE"
  , className := "Cascade"
  , baseCost := -1
  , costsX := true
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX (if up then 1 else 0)
        EffectM.autoPlayDrawTop x false) },
  { id := "CINDER"
  , className := "Cinder"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 18
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 24 else 18))
        EffectM.randomCardEffect .hand .all .exhaust none) },
  { id := "COLOSSUS"
  , className := "Colossus"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 4
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.applyPower .self (mkGenPower "COLOSSUS_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 4)
        EffectM.applyPower .self (mkGenPower "COLOSSUS_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "CONFLAGRATION"
  , className := "Conflagration"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 2
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 2) 5)
      else (EffectM.attack .allEnemies (Dec.ofInt 2) 4)) },
  { id := "CORRUPTION"
  , className := "Corruption"
  , baseCost := 3
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "CORRUPTION_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "CRIMSON_MANTLE"
  , className := "CrimsonMantle"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPowerAndPatch .self (mkGenPower "CRIMSON_MANTLE_POWER" .buff .counter .none false)
        (Dec.ofInt (if up then 10 else 7)) fun p =>
          [(InternalKey.crimsonMantleSelfDamage, some (.nat (p.internalData.getNatD InternalKey.crimsonMantleSelfDamage 0 + 1)))]) },
  { id := "CRUELTY"
  , className := "Cruelty"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "CRUELTY_POWER" .buff .counter .none false) (Dec.ofInt 50))
      else (EffectM.applyPower .self (mkGenPower "CRUELTY_POWER" .buff .counter .none false) (Dec.ofInt 25))) },
  { id := "DARK_EMBRACE"
  , className := "DarkEmbrace"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "DARK_EMBRACE_POWER" .buff .counter .none false) (Dec.ofInt 1))) }
]

def ironcladCardsChunk1 : List CardDef := [
  { id := "DEFEND_IRONCLAD"
  , className := "DefendIronclad"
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
  { id := "DEMONIC_SHIELD"
  , className := "DemonicShield"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , keywords := [.exhaust]
  , gainsBlock := true
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        EffectM.dealDamage .self (Dec.ofInt 1) 1 DamageProps.cardHpLoss false
        let blk ← EffectM.getActorBlock
        EffectM.gainBlock .chosenTarget blk)) },
  { id := "DEMON_FORM"
  , className := "DemonForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "DEMON_FORM_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "DEMON_FORM_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "DISMANTLE"
  , className := "Dismantle"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.dealDamageIfPower .chosenTarget (ModelId.mkPower "VULNERABLE_POWER") (Dec.ofInt 10) 2 1 DamageProps.card true)
      else (EffectM.dealDamageIfPower .chosenTarget (ModelId.mkPower "VULNERABLE_POWER") (Dec.ofInt 8) 2 1 DamageProps.card true)) },
  { id := "DOMINATE"
  , className := "Dominate"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofNat (if up then 2 else 1))
        let amt ← EffectM.getChosenPositivePowerAmount (ModelId.mkPower "VULNERABLE_POWER")
        EffectM.applyPower .self (mkStrengthPower 0) (Dec.ofNat amt)) },
  { id := "DRUM_OF_BATTLE"
  , className := "DrumOfBattle"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (constSpec (do let _ ← EffectM.draw 2))
  , hooks := some (fun _ => drumOfBattleBehavior) },
  { id := "EVIL_EYE"
  , className := "EvilEye"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let n := if up then 11 else 8
        let rep := if ← EffectM.hasActorOccurred .ownCardExhausted then 2 else 1
        for _ in [:rep] do EffectM.gainBlock .self (Dec.ofNat n)) },
  { id := "EXPECT_A_FIGHT"
  , className := "ExpectAFight"
  , baseCost := 3
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 15
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 20 else 15))
        EffectM.modifyHandEnergyCosts ⟨-1, .relative, .onlyWhenPlayed, false⟩ (some .attack) true) },
  { id := "FEED"
  , className := "Feed"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      EffectM.fatalAttackForMaxHp (Dec.ofInt (if up then 12 else 10)) (Dec.ofInt (if up then 4 else 3))) },
  { id := "FEEL_NO_PAIN"
  , className := "FeelNoPain"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "FEEL_NO_PAIN_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "FEEL_NO_PAIN_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "FIEND_FIRE"
  , className := "FiendFire"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        let ids ← EffectM.getAllHandIds
        EffectM.exhaustSelectedIds ids
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 10 else 7)) ids.length) },
  { id := "FIGHT_ME"
  , className := "FightMe"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 2
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 4)
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 5) 2
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1))) },
  { id := "FLAME_BARRIER"
  , className := "FlameBarrier"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 12
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 16)
        EffectM.applyPower .self (mkGenPower "FLAME_BARRIER_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 12)
        EffectM.applyPower .self (mkGenPower "FLAME_BARRIER_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "FORGOTTEN_RITUAL"
  , className := "ForgottenRitual"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        if ← EffectM.hasActorOccurred .ownCardExhausted then EffectM.gainEnergy (if up then 4 else 3)) },
  { id := "HAVOC"
  , className := "Havoc"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.autoPlayDrawTop 1 true)) },
  { id := "HEADBUTT"
  , className := "Headbutt"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 12 else 9))
        EffectM.moveFromCombatPile .discard .draw .all true) },
  { id := "HELLRAISER"
  , className := "Hellraiser"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "HELLRAISER_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "HEMOKINESIS"
  , className := "Hemokinesis"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 2) 1 DamageProps.cardHpLoss false
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1)
      else (do
        EffectM.dealDamage .self (Dec.ofInt 2) 1 DamageProps.cardHpLoss false
        EffectM.attack .chosenTarget (Dec.ofInt 15) 1)) },
  { id := "HOWL_FROM_BEYOND"
  , className := "HowlFromBeyond"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 18
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (simpleAttack .allEnemies 18 24)
  , hooks := some (fun _ => howlFromBeyondBehavior) },
  { id := "IMPERVIOUS"
  , className := "Impervious"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , baseBlock := Dec.ofInt 30
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 10)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 40))
      else (EffectM.gainBlock .self (Dec.ofInt 30))) },
  { id := "INFERNAL_BLADE"
  , className := "InfernalBlade"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (effSpec fun _ =>
      EffectM.generatePoolCards .character (.cardType .attack) 1 true false .freeThisTurn) },
  { id := "INFERNO"
  , className := "Inferno"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPowerAndPatch .self (mkGenPower "INFERNO_POWER" .buff .counter .none false)
        (Dec.ofInt (if up then 9 else 6)) fun p =>
          [(InternalKey.infernoSelfDamage, some (.nat (p.internalData.getNatD InternalKey.infernoSelfDamage 0 + 1)))]) },
  { id := "INFLAME"
  , className := "Inflame"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2))) },
  { id := "IRON_WAVE"
  , className := "IronWave"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 2), .block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.attack .chosenTarget (Dec.ofInt 7) 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        EffectM.attack .chosenTarget (Dec.ofInt 5) 1)) },
  { id := "JUGGERNAUT"
  , className := "Juggernaut"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "JUGGERNAUT_POWER" .buff .counter .none false) (Dec.ofInt 8))
      else (EffectM.applyPower .self (mkGenPower "JUGGERNAUT_POWER" .buff .counter .none false) (Dec.ofInt 6))) }
]

def ironcladCardsChunk2 : List CardDef := [
  { id := "JUGGLING"
  , className := "Juggling"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "JUGGLING_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "MANGLE"
  , className := "Mangle"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 26) 1
        EffectM.applyPower .chosenTarget (mkGenPower "MANGLE_POWER" .debuff .counter .none false) (Dec.ofInt 15))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .chosenTarget (mkGenPower "MANGLE_POWER" .debuff .counter .none false) (Dec.ofInt 10))) },
  { id := "MIDNIGHT"
  , className := "Midnight"
  , baseCost := 12
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 60
  , upgradeOps := some [.damage (Dec.ofInt 12)]
  , onPlay := some (effSpec fun up => EffectM.attack .chosenTarget (Dec.ofInt (if up then 72 else 60)))
  , hooks := some (fun _ => midnightBehavior) },
  { id := "MOLTEN_FIST"
  , className := "MoltenFist"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 14 else 10))
        let amt ← EffectM.getChosenPositivePowerAmount (ModelId.mkPower "VULNERABLE_POWER")
        EffectM.applyPower .livingChosenTarget (mkVulnerablePower 0) (Dec.ofNat amt)) },
  { id := "NOT_YET"
  , className := "NotYet"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.heal .self (Dec.ofInt 13))
      else (EffectM.heal .self (Dec.ofInt 10))) },
  { id := "OFFERING"
  , className := "Offering"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 6) 1 DamageProps.cardHpLoss false
        EffectM.gainEnergy 2
        let _ ← EffectM.draw 5)
      else (do
        EffectM.dealDamage .self (Dec.ofInt 6) 1 DamageProps.cardHpLoss false
        EffectM.gainEnergy 2
        let _ ← EffectM.draw 3)) },
  { id := "ONE_TWO_PUNCH"
  , className := "OneTwoPunch"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ONE_TWO_PUNCH_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "ONE_TWO_PUNCH_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "OUTRAGE"
  , className := "Outrage"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 13 else 9))
      EffectM.cloneSourceToLivingAllyDiscards) },
  { id := "PACTS_END"
  , className := "PactsEnd"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 18
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      do
        if (← EffectM.getPileCount .exhaust) ≥ 3 then
          EffectM.attack .allEnemies (Dec.ofNat (if up then 24 else 18))) },
  { id := "PERFECTED_STRIKE"
  , className := "PerfectedStrike"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , onPlay := some (effSpec fun up =>
      do
        let n ← EffectM.getCountTaggedCards .strike
        EffectM.attack .chosenTarget (Dec.ofNat (6 + (if up then 3 else 2) * n))) },
  { id := "PILLAGE"
  , className := "Pillage"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 9 else 6))
        EffectM.drawThroughType .attack) },
  { id := "POMMEL_STRIKE"
  , className := "PommelStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        let _ ← EffectM.draw 2)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        let _ ← EffectM.draw 1)) },
  { id := "PRIMAL_FORCE"
  , className := "PrimalForce"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.transformAllInHand (·.cardType == .attack) "GIANT_ROCK" (if up then .beforeTransform else .none)) },
  { id := "PYRE"
  , className := "Pyre"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PYRE_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "PYRE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "RAGE"
  , className := "Rage"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "RAGE_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "RAGE_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "RAMPAGE"
  , className := "Rampage"
  , growthOnDowngrade := .damage
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , onPlay := some (effSpec fun up => do
      EffectM.attackWithSourceDamage
      EffectM.addCombatDamageToSource (Dec.ofInt (if up then 10 else 5)) false) },
  { id := "RUPTURE"
  , className := "Rupture"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "RUPTURE_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "RUPTURE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SECOND_WIND"
  , className := "SecondWind"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      EffectM.exhaustNonAttacksForBlock (Dec.ofNat (if up then 7 else 5))) },
  { id := "SETUP_STRIKE"
  , className := "SetupStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.applyPower .self (mkGenPower "SETUP_STRIKE_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 7) 1
        EffectM.applyPower .self (mkGenPower "SETUP_STRIKE_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "SHRUG_IT_OFF"
  , className := "ShrugItOff"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        let _ ← EffectM.draw 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        let _ ← EffectM.draw 1)) },
  { id := "SPITE"
  , className := "Spite"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let hits := if ← EffectM.hasTurnOccurred .ownHpLoss then (if up then 3 else 2) else 1
        EffectM.attack .chosenTarget (Dec.ofNat 5) hits) },
  { id := "STAMPEDE"
  , className := "Stampede"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "STAMPEDE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "STOKE"
  , className := "Stoke"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up => do
      let count ← EffectM.exhaustHandMatching (fun _ => true)
      EffectM.generatePoolCards .character .all count false up .none) },
  { id := "STOMP"
  , className := "Stomp"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => EffectM.attack .allEnemies (Dec.ofInt (if up then 15 else 12)))
  , hooks := some (fun _ => stompBehavior) },
  { id := "STONE_ARMOR"
  , className := "StoneArmor"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 4))) }
]

def ironcladCardsChunk3 : List CardDef := [
  { id := "STRIKE_IRONCLAD"
  , className := "StrikeIronclad"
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
  { id := "SWORD_BOOMERANG"
  , className := "SwordBoomerang"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .randomEnemy
  , baseDamage := Dec.ofInt 3
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .randomEnemy (Dec.ofInt 3) 4)
      else (EffectM.attack .randomEnemy (Dec.ofInt 3) 3)) },
  { id := "TANK"
  , className := "Tank"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TANK_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "TAUNT"
  , className := "Taunt"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 6)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "TEAR_ASUNDER"
  , className := "TearAsunder"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget .ownUnblockedDamageHits 5 7 1) },
  { id := "THRASH"
  , className := "Thrash"
  , growthOnDowngrade := .damage
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (constSpec (do
      EffectM.attackWithSourceDamageHits 2
      EffectM.exhaustRandomHandAttackAndAddDamage)) },
  { id := "THUNDERCLAP"
  , className := "Thunderclap"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .allEnemies (Dec.ofInt 7) 1
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .allEnemies (Dec.ofInt 4) 1
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "TREMBLE"
  , className := "Tremble"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "TRUE_GRIT"
  , className := "TrueGrit"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 9 else 7))
        if up then EffectM.exhaustFromHand 1 else EffectM.randomCardEffect .hand .all .exhaust none) },
  { id := "TWIN_STRIKE"
  , className := "TwinStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 7) 2)
      else (EffectM.attack .chosenTarget (Dec.ofInt 5) 2)) },
  { id := "UNMOVABLE"
  , className := "Unmovable"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "UNMOVABLE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "UNRELENTING"
  , className := "Unrelenting"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .self (mkGenPower "FREE_ATTACK_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.applyPower .self (mkGenPower "FREE_ATTACK_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "UPPERCUT"
  , className := "Uppercut"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 13
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "VICIOUS"
  , className := "Vicious"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "VICIOUS_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "VICIOUS_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "WHIRLWIND"
  , className := "Whirlwind"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (energyXAttack .allEnemies 5 8) }
]

def ironcladCards : List CardDef :=
  ironcladCardsChunk0 ++ (ironcladCardsChunk1 ++ (ironcladCardsChunk2 ++ (ironcladCardsChunk3)))

end Sts2Model.Content
