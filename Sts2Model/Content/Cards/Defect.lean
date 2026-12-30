/-
  Unified Defect card definitions (91 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

/-- Only the first application reads earlier plays this turn. Stacking
    modifies the existing instance (PowerCmd.cs:116–121; FeralPower.cs:31–35). -/
private def feralNeedsHistory (cs : CombatState) (pid : PlayerId) : Bool :=
  !(cs.findPlayer pid).any fun p =>
    (cs.findCreature p.creatureId).any (·.hasPower (ModelId.mkPower "FERAL_POWER")) ||
    p.combatState.any fun pcs =>
      cs.historyLoadedDuringTurns.any fun (id, turn) => id == pid && turn < pcs.turnNumber

def defectCardsChunk0 : List CardDef := [
  { id := "ADAPTIVE_STRIKE"
  , className := "AdaptiveStrike"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 18
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 23 else 18))
        EffectM.cloneSourceToDiscard (some 0)) },
  { id := "ALL_FOR_ONE"
  , className := "AllForOne"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (histSpec (fun cs pid => ((cs.findPlayer pid).bind (·.combatState)).any fun pcs => pcs.piles.discard.any Mechanics.melodyCostNeedsHistory) fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 14 else 10))
        EffectM.returnCardsToHand .zeroEnergyFromDiscard) },
  { id := "BALL_LIGHTNING"
  , className := "BallLightning"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.channelOrb .lightning)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 7) 1
        EffectM.channelOrb .lightning)) },
  { id := "BARRAGE"
  , className := "Barrage"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        let n ← EffectM.getOrbCount false
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 7 else 5)) n) },
  { id := "BEAM_CELL"
  , className := "BeamCell"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 4) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 3) 1
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "BIASED_COGNITION"
  , className := "BiasedCognition"
  , baseCost := 1
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 6)
        EffectM.applyPower .self (mkGenPower "BIASED_COGNITION_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.applyPower .self (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 5)
        EffectM.applyPower .self (mkGenPower "BIASED_COGNITION_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "BOOST_AWAY"
  , className := "BoostAway"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.addGeneratedCard "DAZED" .discard 1 .bottom false)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 6)
        EffectM.addGeneratedCard "DAZED" .discard 1 .bottom false)) },
  { id := "BOOT_SEQUENCE"
  , className := "BootSequence"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.innate, .exhaust]
  , baseBlock := Dec.ofInt 10
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 13))
      else (EffectM.gainBlock .self (Dec.ofInt 10))) },
  { id := "BUFFER"
  , className := "Buffer"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "BUFFER_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "BUFFER_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "BULK_UP"
  , className := "BulkUp"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.removeOrbSlots 1
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 3)
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 3))
      else (do
        EffectM.removeOrbSlots 1
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2)
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 2))) },
  { id := "CAPACITOR"
  , className := "Capacitor"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.addOrbSlots 3)
      else (EffectM.addOrbSlots 2)) },
  { id := "CHAOS"
  , className := "Chaos"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up => EffectM.channelRandomOrbs (if up then 2 else 1)) },
  { id := "CHARGE_BATTERY"
  , className := "ChargeBattery"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 10)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "CHILL"
  , className := "Chill"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        let n ← EffectM.getHittableEnemyCount
        EffectM.channelOrb .frost n)) },
  { id := "CLAW"
  , className := "Claw"
  , growthOnDowngrade := .damage
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      EffectM.attackWithSourceDamage
      EffectM.addCombatDamageToMatching (·.modelId == ModelId.mkCard "CLAW") (Dec.ofInt (if up then 3 else 2))) },
  { id := "COLD_SNAP"
  , className := "ColdSnap"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.channelOrb .frost)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 1
        EffectM.channelOrb .frost)) },
  { id := "COMPACT"
  , className := "Compact"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      EffectM.gainBlock .self (Dec.ofInt (if up then 7 else 6))
      EffectM.transformAllInHand (·.cardType == .status) "FUEL"
        (if up then .beforeTransform else .none) (batch := true)) },
  { id := "COMPILE_DRIVER"
  , className := "CompileDriver"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 10 else 7))
        let d ← EffectM.getOrbCount true
        let _ ← EffectM.draw d) },
  { id := "CONSUMING_SHADOW"
  , className := "ConsumingShadow"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.channelOrb .dark
        EffectM.channelOrb .dark
        EffectM.channelOrb .dark
        EffectM.applyPower .self (mkGenPower "CONSUMING_SHADOW_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.channelOrb .dark
        EffectM.channelOrb .dark
        EffectM.applyPower .self (mkGenPower "CONSUMING_SHADOW_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "COOLANT"
  , className := "Coolant"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "COOLANT_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "COOLANT_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "COOLHEADED"
  , className := "Coolheaded"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.channelOrb .frost
        let _ ← EffectM.draw 2)
      else (do
        EffectM.channelOrb .frost
        let _ ← EffectM.draw 1)) },
  { id := "CREATIVE_AI"
  , className := "CreativeAi"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "CREATIVE_AI_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "DARKNESS"
  , className := "Darkness"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        EffectM.channelOrb .dark
        EffectM.activateOrbKindPassives .dark (if up then 2 else 1) false) },
  { id := "DEFEND_DEFECT"
  , className := "DefendDefect"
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
  { id := "DEFRAGMENT"
  , className := "Defragment"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "FOCUS_POWER" .buff .counter .none true) (Dec.ofInt 1))) }
]

def defectCardsChunk1 : List CardDef := [
  { id := "DOUBLE_ENERGY"
  , className := "DoubleEnergy"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.gainCurrentEnergy)) },
  { id := "DUALCAST"
  , className := "Dualcast"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.evokeOrb 2 .last)) },
  { id := "ECHO_FORM"
  , className := "EchoForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , keywords := [.ethereal]
  , upgradeOps := some [.removeKeyword .ethereal]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "ECHO_FORM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ENERGY_SURGE"
  , className := "EnergySurge"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      let amt := if up then 3 else 2
      EffectM.forEachTeamPlayer true fun pid cid =>
          EffectM.withCtx (fun c => { c with actorPid := some pid, actorCid := cid }) (EffectM.gainEnergy amt)) },
  { id := "FERAL"
  , className := "Feral"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (histSpec feralNeedsHistory fun _ =>
      EffectM.applyPower .self (mkGenPower "FERAL_POWER" .buff .counter .none false) (Dec.ofInt 1)) },
  { id := "FIGHT_THROUGH"
  , className := "FightThrough"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 13
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 17)
        EffectM.addGeneratedCard "WOUND" .discard 1 .bottom false
        EffectM.addGeneratedCard "WOUND" .discard 1 .bottom false)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 13)
        EffectM.addGeneratedCard "WOUND" .discard 1 .bottom false
        EffectM.addGeneratedCard "WOUND" .discard 1 .bottom false)) },
  { id := "FLAK_CANNON"
  , className := "FlakCannon"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .randomEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        let ids ← EffectM.getUnexhaustedCardIds (·.cardType == .status)
        EffectM.exhaustSelectedIds ids
        EffectM.attack .randomEnemy (Dec.ofNat (if up then 11 else 8)) ids.length) },
  { id := "FOCUSED_STRIKE"
  , className := "FocusedStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 11) 1
        EffectM.applyPower .self (mkGenPower "FOCUSED_STRIKE_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.applyPower .self (mkGenPower "FOCUSED_STRIKE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "FTL"
  , className := "Ftl"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 6 else 5))
        if (← EffectM.getHistoryCount (.ownFinishedThisTurn none)) < (if up then 4 else 3) then
          let _ ← EffectM.draw 1) },
  { id := "FUSION"
  , className := "Fusion"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (EffectM.channelOrb .plasma)) },
  { id := "GENETIC_ALGORITHM"
  , className := "GeneticAlgorithm"
  , growthOnDowngrade := .block
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , baseBlock := Dec.ofInt 1
  , gainsBlock := true
  , onPlay := some (effSpec fun up => do
      EffectM.gainBlockWithSource
      EffectM.addCombatBlockToSource (Dec.ofInt (if up then 4 else 3)) true) },
  { id := "GLACIER"
  , className := "Glacier"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 6)
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)) },
  { id := "GLASSWORK"
  , className := "Glasswork"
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
        EffectM.channelOrb .glass)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        EffectM.channelOrb .glass)) },
  { id := "GO_FOR_THE_EYES"
  , className := "GoForTheEyes"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 4 else 3))
      if (← EffectM.targetIntendsToAttack) then
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt (if up then 2 else 1))) },
  { id := "GUNK_UP"
  , className := "GunkUp"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 5) 3
        EffectM.addGeneratedCard "SLIMED" .discard 1 .bottom false)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 4) 3
        EffectM.addGeneratedCard "SLIMED" .discard 1 .bottom false)) },
  { id := "HAILSTORM"
  , className := "Hailstorm"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "HAILSTORM_POWER" .buff .counter .none false) (Dec.ofInt 8))
      else (EffectM.applyPower .self (mkGenPower "HAILSTORM_POWER" .buff .counter .none false) (Dec.ofInt 6))) },
  { id := "HELIX_DRILL"
  , className := "HelixDrill"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget .priorEnergySpentThisTurn 3 5) },
  { id := "HIBERNATE"
  , className := "Hibernate"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "HIBERNATE_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)
      else (do
        EffectM.applyPower .self (mkGenPower "HIBERNATE_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)) },
  { id := "HOLOGRAM"
  , className := "Hologram"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.exhaust]
  , baseBlock := Dec.ofInt 3
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2), .removeKeyword .exhaust]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 5 else 3))
        EffectM.moveFromCombatPile .discard .hand) },
  { id := "HOTFIX"
  , className := "Hotfix"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "HOTFIX_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "HYPERBEAM"
  , className := "Hyperbeam"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 24
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .allEnemies (Dec.ofInt 30) 1
        EffectM.applyPower .self (mkGenPower "HYPERBEAM_FOCUS_DOWN_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .allEnemies (Dec.ofInt 24) 1
        EffectM.applyPower .self (mkGenPower "HYPERBEAM_FOCUS_DOWN_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "ICE_LANCE"
  , className := "IceLance"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 19
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 24) 1
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 19) 1
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost
        EffectM.channelOrb .frost)) },
  { id := "IGNITION"
  , className := "Ignition"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (
      EffectM.forChosenAlly fun pid cid =>
        EffectM.withCtx (fun ctx => { ctx with actorPid := some pid, actorCid := cid })
          (EffectM.channelOrb .plasma))) },
  { id := "IMITATION_LEARNING"
  , className := "ImitationLearning"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyAlly
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.applyTargetedInstancedPower (mkGenPower "IMITATION_LEARNING_POWER" .buff .counter .instanced false)
        InternalKey.imitationTargetPlayer (Dec.ofInt (if up then 3 else 2))) },
  { id := "ITERATION"
  , className := "Iteration"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ITERATION_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "ITERATION_POWER" .buff .counter .none false) (Dec.ofInt 2))) }
]

def defectCardsChunk2 : List CardDef := [
  { id := "LEAP"
  , className := "Leap"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 12))
      else (EffectM.gainBlock .self (Dec.ofInt 9))) },
  { id := "LIGHTNING_ROD"
  , className := "LightningRod"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 4
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        EffectM.applyPower .self (mkGenPower "LIGHTNING_ROD_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 4)
        EffectM.applyPower .self (mkGenPower "LIGHTNING_ROD_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "LOOP"
  , className := "Loop"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "LOOP_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "LOOP_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "MACHINE_LEARNING"
  , className := "MachineLearning"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "MACHINE_LEARNING_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "METEOR_STRIKE"
  , className := "MeteorStrike"
  , baseCost := 5
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 24
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 30) 1
        EffectM.channelOrb .plasma
        EffectM.channelOrb .plasma
        EffectM.channelOrb .plasma)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 24) 1
        EffectM.channelOrb .plasma
        EffectM.channelOrb .plasma
        EffectM.channelOrb .plasma)) },
  { id := "MODDED"
  , className := "Modded"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.addOrbSlots 1
        let _ ← EffectM.draw 2
        EffectM.addPlayedCardCombatCost 1)
      else (do
        EffectM.addOrbSlots 1
        let _ ← EffectM.draw 1
        EffectM.addPlayedCardCombatCost 1)) },
  { id := "MOMENTUM_STRIKE"
  , className := "MomentumStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 15) 1
        EffectM.setPlayedCardCombatCost 0)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 11) 1
        EffectM.setPlayedCardCombatCost 0)) },
  { id := "MULTI_CAST"
  , className := "MultiCast"
  , baseCost := 0
  , costsX := true
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX (if up then 1 else 0)
        EffectM.evokeOrb x .last) },
  { id := "NULL"
  , className := "Null"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.channelOrb .dark)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.channelOrb .dark)) },
  { id := "ONE_FOR_ALL"
  , className := "OneForAll"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .allAllies
  , onPlay := some (effSpec fun up =>
      EffectM.applyPower .livingTeammatePlayers (mkGenPower "ONE_FOR_ALL_POWER" .buff .counter .none false)
        (Dec.ofInt (if up then 4 else 3))) },
  { id := "OVERCLOCK"
  , className := "Overclock"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 3
        EffectM.addGeneratedCard "BURN" .discard 1 .bottom false)
      else (do
        let _ ← EffectM.draw 2
        EffectM.addGeneratedCard "BURN" .discard 1 .bottom false)) },
  { id := "QUADCAST"
  , className := "Quadcast"
  , baseCost := 1
  , cardType := .skill
  , rarity := .ancient
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.evokeOrb 4 .last)) },
  { id := "RAINBOW"
  , className := "Rainbow"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        EffectM.channelOrb .lightning
        EffectM.channelOrb .frost
        EffectM.channelOrb .dark)) },
  { id := "REBOOT"
  , className := "Reboot"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.rebootHand (if up then 6 else 4)) },
  { id := "REFRACT"
  , className := "Refract"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 2
        EffectM.channelOrb .glass
        EffectM.channelOrb .glass)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 2
        EffectM.channelOrb .glass
        EffectM.channelOrb .glass)) },
  { id := "ROCKET_PUNCH"
  , className := "RocketPunch"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 14 else 13))
      -- RocketPunch.cs:29–32 reads Cards after the attack: killing Dampen's
      -- last caster can restore this very instance while it is in Play.
      let ctx ← EffectM.getCtx
      let cs ← EffectM.getCombat
      let upgraded := match ctx.cardPlay, ctx.cardSource with
        | some play, some source => (cs.cardAtPlayFinish play source).upgradeLevel != 0
        | _, _ => up
      let _ ← EffectM.draw (if upgraded then 2 else 1))
  , hooks := some (fun _ => rocketPunchBehavior) },
  { id := "SCAVENGE"
  , className := "Scavenge"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.exhaustFromHand 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.exhaustFromHand 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "SCRAPE"
  , className := "Scrape"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 10 else 7))
      EffectM.drawAndDiscardFiltered (if up then 5 else 4)
        (fun cs reg c => effectiveEnergyCost cs reg c != 0 || c.energyCost.costsX)) },
  { id := "SHADOW_SHIELD"
  , className := "ShadowShield"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 15)
        EffectM.channelOrb .dark)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        EffectM.channelOrb .dark)) },
  { id := "SHATTER"
  , className := "Shatter"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .allEnemies (Dec.ofNat (if up then 11 else 7))
        let n ← EffectM.getOrbCount false
        EffectM.evokeOrb n .twiceEach) },
  { id := "SIGNAL_BOOST"
  , className := "SignalBoost"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SIGNAL_BOOST_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SKIM"
  , className := "Skim"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4)
      else (do
        let _ ← EffectM.draw 3)) },
  { id := "SMOKESTACK"
  , className := "Smokestack"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SMOKESTACK_POWER" .buff .counter .none false) (Dec.ofInt 7))
      else (EffectM.applyPower .self (mkGenPower "SMOKESTACK_POWER" .buff .counter .none false) (Dec.ofInt 5))) },
  { id := "SPINNER"
  , className := "Spinner"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.channelOrb .glass
        EffectM.applyPower .self (mkGenPower "SPINNER_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (EffectM.applyPower .self (mkGenPower "SPINNER_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "STORM"
  , className := "Storm"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "STORM_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "STORM_POWER" .buff .counter .none false) (Dec.ofInt 1))) }
]

def defectCardsChunk3 : List CardDef := [
  { id := "STRIKE_DEFECT"
  , className := "StrikeDefect"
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
  { id := "SUBROUTINE"
  , className := "Subroutine"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SUBROUTINE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SUNDER"
  , className := "Sunder"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 26
  , upgradeOps := some [.damage (Dec.ofInt 8)]
  , onPlay := some (attackFollowUpSpec 26 34 fun _ results => do
        if results.any (·.wasTargetKilled) then EffectM.gainEnergy 3) },
  { id := "SUPERCRITICAL"
  , className := "Supercritical"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 6)
      else (EffectM.gainEnergy 4)) },
  { id := "SWEEPING_BEAM"
  , className := "SweepingBeam"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .allEnemies (Dec.ofInt 9) 1
        let _ ← EffectM.draw 1)
      else (do
        EffectM.attack .allEnemies (Dec.ofInt 6) 1
        let _ ← EffectM.draw 1)) },
  { id := "SYNCHRONIZE"
  , className := "Synchronize"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up => do
      let count ← EffectM.distinctOrbKindCount
      if count > 0 then
        EffectM.applyPower .self (mkGenPower "SYNCHRONIZE_POWER" .buff .counter .none false)
          (Dec.ofNat (count * (if up then 2 else 1)))) },
  { id := "SYNTHESIS"
  , className := "Synthesis"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 20) 1
        EffectM.applyPower .self (mkGenPower "FREE_POWER_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.applyPower .self (mkGenPower "FREE_POWER_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "TEMPEST"
  , className := "Tempest"
  , baseCost := 0
  , costsX := true
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX (if up then 1 else 0)
        EffectM.channelOrb .lightning x) },
  { id := "TESLA_COIL"
  , className := "TeslaCoil"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 4 else 3))
        EffectM.activateOrbKindPassives .lightning (if up then 2 else 1) true) },
  { id := "THUNDER"
  , className := "Thunder"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "THUNDER_POWER" .buff .counter .none false) (Dec.ofInt 11))
      else (EffectM.applyPower .self (mkGenPower "THUNDER_POWER" .buff .counter .none false) (Dec.ofInt 8))) },
  { id := "TRASH_TO_TREASURE"
  , className := "TrashToTreasure"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TRASH_TO_TREASURE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "TURBO"
  , className := "Turbo"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 3
        EffectM.addGeneratedCard "VOID" .discard 1 .bottom false)
      else (do
        EffectM.gainEnergy 2
        EffectM.addGeneratedCard "VOID" .discard 1 .bottom false)) },
  { id := "UPROAR"
  , className := "Uproar"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 8 else 6)) 2
      EffectM.autoPlayRandomFromPile .draw (·.cardType == .attack) 1) },
  { id := "VOLTAIC"
  , className := "Voltaic"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (histSpec (fun _ _ => true) fun _up =>
      do
        let n ← EffectM.getHistoryCount (.orbChannels .lightning)
        EffectM.channelOrb .lightning n) },
  { id := "WHITE_NOISE"
  , className := "WhiteNoise"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (effSpec fun _ =>
      EffectM.generatePoolCards .character (.cardType .power) 1 true false .freeThisTurn) },
  { id := "ZAP"
  , className := "Zap"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.channelOrb .lightning)) }
]

def defectCards : List CardDef :=
  defectCardsChunk0 ++ (defectCardsChunk1 ++ (defectCardsChunk2 ++ (defectCardsChunk3)))

end Sts2Model.Content
