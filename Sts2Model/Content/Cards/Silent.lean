/-
  Unified Silent card definitions (91 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def silentCardsChunk0 : List CardDef := [
  { id := "ABRASIVE"
  , className := "Abrasive"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , keywords := [.sly]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "THORNS_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (do
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "THORNS_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "ACCELERANT"
  , className := "Accelerant"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ACCELERANT_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "ACCELERANT_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ACCURACY"
  , className := "Accuracy"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ACCURACY_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "ACCURACY_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "ACROBATICS"
  , className := "Acrobatics"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4
        EffectM.discardFromHand 1)
      else (do
        let _ ← EffectM.draw 3
        EffectM.discardFromHand 1)) },
  { id := "ADRENALINE"
  , className := "Adrenaline"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 2
        let _ ← EffectM.draw 2)
      else (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 2)) },
  { id := "AFTERIMAGE"
  , className := "Afterimage"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "AFTERIMAGE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ANTICIPATE"
  , className := "Anticipate"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ANTICIPATE_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "ANTICIPATE_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "ASSASSINATE"
  , className := "Assassinate"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.innate, .exhaust]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "BACKFLIP"
  , className := "Backflip"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        let _ ← EffectM.draw 2)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        let _ ← EffectM.draw 2)) },
  { id := "BACKSTAB"
  , className := "Backstab"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.exhaust, .innate]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 15) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 11) 1)) },
  { id := "BLADE_DANCE"
  , className := "BladeDance"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      for _ in [:if up then 4 else 3] do EffectM.createShivs 1) },
  { id := "BLADE_OF_INK"
  , className := "BladeOfInk"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy 0]
  , onPlay := some (effSpec fun up =>
      EffectM.createShivs (if up then 3 else 2) false (some { modelId := ModelId.mkEnchantment "INKY", amount := 1 })) },
  { id := "BLADE_SYMPHONY"
  , className := "BladeSymphony"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.forEachTeamPlayer true fun pid cid =>
          EffectM.withCtx (fun c => { c with actorPid := some pid, actorCid := cid }) (for _ in [:2] do EffectM.createShivs 1))) },
  { id := "BLUR"
  , className := "Blur"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.applyPower .self (mkGenPower "BLUR_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        EffectM.applyPower .self (mkGenPower "BLUR_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "BOUNCING_FLASK"
  , className := "BouncingFlask"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .randomEnemy
  , onPlay := some (effSpec fun up =>
      for _ in [:(if up then 4 else 3)] do EffectM.applyPower .randomEnemy (mkPoisonPower 0) (Dec.ofNat 3)) },
  { id := "BUBBLE_BUBBLE"
  , className := "BubbleBubble"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPowerIfPresent .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 12))
      else (EffectM.applyPowerIfPresent .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 9))) },
  { id := "BULLET_TIME"
  , className := "BulletTime"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        EffectM.freeHandThisTurn
        EffectM.applyPower .self { instanceId := 0, modelId := ModelId.mkPower "NO_DRAW_POWER", ownerId := 0, powerType := .debuff, stackType := .single, amount := 1 } Dec.one)) },
  { id := "BURST"
  , className := "Burst"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "BURST_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "BURST_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "CALCULATED_GAMBLE"
  , className := "CalculatedGamble"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.discardAllHand true)) },
  { id := "CLOAK_AND_DAGGER"
  , className := "CloakAndDagger"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat 6)
        for _ in [:if up then 2 else 1] do EffectM.createShivs 1) },
  { id := "CONCOCT"
  , className := "Concoct"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "CONCOCT_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .chosenTarget (mkGenPower "CONCOCT_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "CORROSIVE_WAVE"
  , className := "CorrosiveWave"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "CORROSIVE_WAVE_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "CORROSIVE_WAVE_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "DAGGER_SPRAY"
  , className := "DaggerSpray"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 6) 2)
      else (EffectM.attack .allEnemies (Dec.ofInt 4) 2)) },
  { id := "DAGGER_THROW"
  , className := "DaggerThrow"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 12) 1
        let _ ← EffectM.draw 1
        EffectM.discardFromHand 1)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        let _ ← EffectM.draw 1
        EffectM.discardFromHand 1)) },
  { id := "DASH"
  , className := "Dash"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , baseBlock := Dec.ofInt 10
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 3), .block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 13)
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 10)
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1)) }
]

def silentCardsChunk1 : List CardDef := [
  { id := "DEADLY_POISON"
  , className := "DeadlyPoison"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 7))
      else (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 5))) },
  { id := "DEFEND_SILENT"
  , className := "DefendSilent"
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
  { id := "DEFLECT"
  , className := "Deflect"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 4
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 7))
      else (EffectM.gainBlock .self (Dec.ofInt 4))) },
  { id := "DODGE_AND_ROLL"
  , className := "DodgeAndRoll"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 4
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      EffectM.blockNextTurn (.repeatGain (Dec.ofInt (if up then 6 else 4)))) },
  { id := "ECHOING_SLASH"
  , className := "EchoingSlash"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.attackWithKillWaves (Dec.ofNat (if up then 13 else 10))) },
  { id := "ENVENOM"
  , className := "Envenom"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ENVENOM_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "ENVENOM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ESCAPE_PLAN"
  , className := "EscapePlan"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 3
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      EffectM.drawThenBlockIfType .skill (Dec.ofNat (if up then 5 else 3))) },
  { id := "EXPERTISE"
  , className := "Expertise"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 3
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        let _ ← EffectM.draw 2
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "EXPOSE"
  , className := "Expose"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.loseAllBlock .chosenTarget
        EffectM.removePower .chosenTarget (ModelId.mkPower "ARTIFACT_POWER")
        EffectM.applyPower .chosenTarget (mkVulnerablePower 0) (Dec.ofNat (if up then 3 else 2))) },
  { id := "FADE"
  , className := "Fade"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , keywords := [.retain]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "FADE_POWER" .buff .counter .none false) (Dec.ofInt 9))
      else (EffectM.applyPower .chosenTarget (mkGenPower "FADE_POWER" .buff .counter .none false) (Dec.ofInt 6))) },
  { id := "FAN_OF_KNIVES"
  , className := "FanOfKnives"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        EffectM.applyPower .self (mkGenPower "FAN_OF_KNIVES_POWER" .buff .single .none false) Dec.one
        for _ in [:if up then 5 else 4] do EffectM.createShivs 1) },
  { id := "FINISHER"
  , className := "Finisher"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget (.ownFinishedThisTurn (some .attack)) 6 8) },
  { id := "FLANKING"
  , className := "Flanking"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .chosenTarget (mkGenPower "FLANKING_POWER" .debuff .counter .instanced false) (Dec.ofInt 2))) },
  { id := "FLECHETTES"
  , className := "Flechettes"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        let hits ← EffectM.getHandCardsOfType .skill
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 7 else 5)) hits) },
  { id := "FLICK_FLACK"
  , className := "FlickFlack"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , keywords := [.sly]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 9) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 7) 1)) },
  { id := "FOOTWORK"
  , className := "Footwork"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 2))) },
  { id := "GRAND_FINALE"
  , className := "GrandFinale"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 60
  , upgradeOps := some [.damage (Dec.ofInt 15)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 75) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 60) 1)) },
  { id := "HAND_TRICK"
  , className := "HandTrick"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 10 else 7))
        EffectM.giveSingleTurnSly) },
  { id := "HAZE"
  , className := "Haze"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allEnemies
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .allEnemies (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 6)
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.applyPower .allEnemies (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 4)
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "HIDDEN_DAGGERS"
  , className := "HiddenDaggers"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        EffectM.discardFromHand 2
        EffectM.createShivs 2 up) },
  { id := "INFINITE_BLADES"
  , className := "InfiniteBlades"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "INFINITE_BLADES_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "KNIFE_TRAP"
  , className := "KnifeTrap"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up => EffectM.autoPlayExhaustedTagged .shiv up) },
  { id := "LEADING_STRIKE"
  , className := "LeadingStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 6 else 3))
        for _ in [:2] do EffectM.createShivs 1) },
  { id := "LEG_SWEEP"
  , className := "LegSweep"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 14)
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "MALAISE"
  , className := "Malaise"
  , baseCost := 0
  , costsX := true
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX (if up then 1 else 0)
        EffectM.applyPower .chosenTarget (mkStrengthPower 0) (Dec.ofInt (-(x : Int)))
        EffectM.applyPower .chosenTarget (mkWeakPower 0) (Dec.ofInt (x : Int))) }
]

def silentCardsChunk2 : List CardDef := [
  { id := "MASTER_PLANNER"
  , className := "MasterPlanner"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "MASTER_PLANNER_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "MEMENTO_MORI"
  , className := "MementoMori"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .randomEnemy
  , keywords := [.sly]
  , baseDamage := Dec.ofInt 19
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (simpleAttack .lowestHpEnemy 19 23) },
  { id := "MIRAGE"
  , className := "Mirage"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , gainsBlock := true
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        let total ← EffectM.getLivingEnemyPowerTotal (ModelId.mkPower "POISON_POWER")
        EffectM.gainBlock .self (Dec.ofInt total))) },
  { id := "MURDER"
  , className := "Murder"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (historyAttackSpec .draws 1 1 1 1) },
  { id := "NEUTRALIZE"
  , className := "Neutralize"
  , baseCost := 0
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 4) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 3) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "NIGHTMARE"
  , className := "Nightmare"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.chooseHandForNightmare (ModelId.mkPower "NIGHTMARE_POWER") 3)) },
  { id := "NOXIOUS_FUMES"
  , className := "NoxiousFumes"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "NOXIOUS_FUMES_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "NOXIOUS_FUMES_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "OUTBREAK"
  , className := "Outbreak"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .allEnemies
  , onPlay := some (effSpec fun up => do
      EffectM.applyPower .allEnemies (mkGenPower "POISON_POWER" .debuff .counter .none false)
        (Dec.ofNat (if up then 12 else 9))
      EffectM.triggerPoisonAllHittableEnemies) },
  { id := "PHANTOM_BLADES"
  , className := "PhantomBlades"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PHANTOM_BLADES_POWER" .buff .counter .none false) (Dec.ofInt 11))
      else (EffectM.applyPower .self (mkGenPower "PHANTOM_BLADES_POWER" .buff .counter .none false) (Dec.ofInt 8))) },
  { id := "PIERCING_WAIL"
  , className := "PiercingWail"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .allEnemies
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .allEnemies (mkGenPower "PIERCING_WAIL_POWER" .debuff .counter .none false) (Dec.ofInt 8))
      else (EffectM.applyPower .allEnemies (mkGenPower "PIERCING_WAIL_POWER" .debuff .counter .none false) (Dec.ofInt 6))) },
  { id := "PINPOINT"
  , className := "Pinpoint"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (simpleAttack .chosenTarget 15 19) },
  { id := "POISONED_STAB"
  , className := "PoisonedStab"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 1
        EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "POUNCE"
  , className := "Pounce"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .self (mkGenPower "FREE_SKILL_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.applyPower .self (mkGenPower "FREE_SKILL_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "PRECISE_CUT"
  , className := "PreciseCut"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        let n ← EffectM.getPileCount .hand
        let b := Dec.ofInt (if up then 16 else 13)
        EffectM.attack .chosenTarget (b.add (Dec.mul (Dec.ofInt (-2)) (Dec.ofNat n)))) },
  { id := "PREDATOR"
  , className := "Predator"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 15) 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "PREPARED"
  , className := "Prepared"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        let n := if up then 2 else 1
        let _ ← EffectM.draw n
        EffectM.discardFromHand n) },
  { id := "REFLEX"
  , className := "Reflex"
  , baseCost := 3
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.sly]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 3)
      else (do
        let _ ← EffectM.draw 2)) },
  { id := "RICOCHET"
  , className := "Ricochet"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .randomEnemy
  , keywords := [.sly]
  , baseDamage := Dec.ofInt 3
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .randomEnemy (Dec.ofInt 3) 5)
      else (EffectM.attack .randomEnemy (Dec.ofInt 3) 4)) },
  { id := "SERPENT_FORM"
  , className := "SerpentForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SERPENT_FORM_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "SERPENT_FORM_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "SHADOWMELD"
  , className := "Shadowmeld"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SHADOWMELD_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SHADOW_STEP"
  , className := "ShadowStep"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        EffectM.discardAllHand
        EffectM.applyPower .self (mkGenPower "SHADOW_STEP_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SIDESTEP"
  , className := "Sidestep"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SKEWER"
  , className := "Skewer"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (energyXAttack .chosenTarget 8 11) },
  { id := "SLICE"
  , className := "Slice"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 9) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 6) 1)) },
  { id := "SNAKEBITE"
  , className := "Snakebite"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.retain]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 10))
      else (EffectM.applyPower .chosenTarget (mkGenPower "POISON_POWER" .debuff .counter .none false) (Dec.ofInt 7))) }
]

def silentCardsChunk3 : List CardDef := [
  { id := "SNEAKY"
  , className := "Sneaky"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , keywords := [.sly]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SNEAKY_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "SNEAKY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SPEEDSTER"
  , className := "Speedster"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SPEEDSTER_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "STORM_OF_STEEL"
  , className := "StormOfSteel"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up => EffectM.discardAllHandForShivs up) },
  { id := "STRANGLE"
  , className := "Strangle"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "STRANGLE_POWER" .debuff .counter .instancedPerApplier false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "STRANGLE_POWER" .debuff .counter .instancedPerApplier false) (Dec.ofInt 2))) },
  { id := "STRIKE_SILENT"
  , className := "StrikeSilent"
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
  { id := "SUCKER_PUNCH"
  , className := "SuckerPunch"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "SUPPRESS"
  , className := "Suppress"
  , baseCost := 0
  , cardType := .attack
  , rarity := .ancient
  , targetType := .anyEnemy
  , keywords := [.innate]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 17) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 5))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 11) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "SURVIVOR"
  , className := "Survivor"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        EffectM.discardFromHand 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.discardFromHand 1)) },
  { id := "TACTICIAN"
  , className := "Tactician"
  , baseCost := 3
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.sly]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 2)
      else (EffectM.gainEnergy 1)) },
  { id := "THE_HUNT"
  , className := "TheHunt"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      EffectM.fatalAttackForCardReward (Dec.ofNat (if up then 15 else 10)) (ModelId.mkPower "THE_HUNT_POWER")) },
  { id := "TOOLS_OF_THE_TRADE"
  , className := "ToolsOfTheTrade"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TOOLS_OF_THE_TRADE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "TRACKING"
  , className := "Tracking"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TRACKING_POWER" .buff .counter .none false) (Dec.ofInt 50))) },
  { id := "UNTOUCHABLE"
  , className := "Untouchable"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.sly]
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 9))
      else (EffectM.gainBlock .self (Dec.ofInt 6))) },
  { id := "UP_MY_SLEEVE"
  , className := "UpMySleeve"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        for _ in [:if up then 4 else 3] do EffectM.createShivs 1
        EffectM.addPlayedCardCombatCost (-1)) },
  { id := "WELL_LAID_PLANS"
  , className := "WellLaidPlans"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "WELL_LAID_PLANS_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "WRAITH_FORM"
  , className := "WraithForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "INTANGIBLE_POWER" .buff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .self (mkGenPower "WRAITH_FORM_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.applyPower .self (mkGenPower "INTANGIBLE_POWER" .buff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .self (mkGenPower "WRAITH_FORM_POWER" .debuff .counter .none false) (Dec.ofInt 1))) }
]

def silentCards : List CardDef :=
  silentCardsChunk0 ++ (silentCardsChunk1 ++ (silentCardsChunk2 ++ (silentCardsChunk3)))

end Sts2Model.Content
