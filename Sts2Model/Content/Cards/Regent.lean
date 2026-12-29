/-
  Unified Regent card definitions (91 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def regentCardsChunk0 : List CardDef := [
  { id := "ALIGNMENT"
  , className := "Alignment"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 3)
      else (EffectM.gainEnergy 2)) },
  { id := "ARSENAL"
  , className := "Arsenal"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "ARSENAL_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ASTRAL_PULSE"
  , className := "AstralPulse"
  , baseCost := 0
  , baseStarCost := 3
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 8) 2)
      else (EffectM.attack .allEnemies (Dec.ofInt 6) 2)) },
  { id := "BEAT_INTO_SHAPE"
  , className := "BeatIntoShape"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (attackFollowUpSpec 5 7 (fun up results => do
        let ctx ← EffectM.getCtx
        if let (some _, some target) := (ctx.actorPid, ctx.chosenTarget) then
          let allHits := countPoweredHits (← EffectM.getCombat) target (· == ctx.actorCid)
          let prior := (Int.ofNat allHits) - Int.ofNat results.length
          let n := Dec.ofNat (if up then 7 else 5)
          EffectM.forge (n.add (n.mul (Dec.ofInt prior)))) (fun _ _ => true)) },
  { id := "BEGONE"
  , className := "Begone"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.transformChosen .hand "MINION_STRIKE" 1 1 (if up then .beforeTransform else .none)) },
  { id := "BIG_BANG"
  , className := "BigBang"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (do
        let _ ← EffectM.draw 1
        EffectM.gainStars 1
        EffectM.gainEnergy 1
        EffectM.forge (Dec.ofInt 5))) },
  { id := "BLACK_HOLE"
  , className := "BlackHole"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "BLACK_HOLE_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "BLACK_HOLE_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "BOMBARDMENT"
  , className := "Bombardment"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 18
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (simpleAttack .chosenTarget 18 24)
  , hooks := some (fun _ => bombardmentBehavior) },
  { id := "BULWARK"
  , className := "Bulwark"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 12
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 15)
        EffectM.forge (Dec.ofInt 13))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 12)
        EffectM.forge (Dec.ofInt 10))) },
  { id := "BUNDLE_OF_JOY"
  , className := "BundleOfJoy"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.generatePoolCards .colorless .all (if up then 4 else 3) true false .none) },
  { id := "CELESTIAL_MIGHT"
  , className := "CelestialMight"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 6) 4)
      else (EffectM.attack .chosenTarget (Dec.ofInt 6) 3)) },
  { id := "CHARGE"
  , className := "Charge"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.transformChosen .draw "MINION_DIVE_BOMB" 2 2 (if up then .afterTransform else .none)) },
  { id := "CHILD_OF_THE_STARS"
  , className := "ChildOfTheStars"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "CHILD_OF_THE_STARS_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "CHILD_OF_THE_STARS_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "CLOAK_OF_STARS"
  , className := "CloakOfStars"
  , baseCost := 0
  , baseStarCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 10))
      else (EffectM.gainBlock .self (Dec.ofInt 7))) },
  { id := "COLLISION_COURSE"
  , className := "CollisionCourse"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.addGeneratedCard "DEBRIS" .hand 1 .bottom false)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.addGeneratedCard "DEBRIS" .hand 1 .bottom false)) },
  { id := "COMET"
  , className := "Comet"
  , baseCost := 0
  , baseStarCost := 5
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 33
  , upgradeOps := some [.damage (Dec.ofInt 11)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 44) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 33) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "CONQUEROR"
  , className := "Conqueror"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.forge (Dec.ofInt 5)
        EffectM.applyPower .chosenTarget (mkGenPower "CONQUEROR_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.forge (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "CONQUEROR_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "CONSTELLATION"
  , className := "Constellation"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.forChosenAlly fun allyPid allyCid => do
        EffectM.withCtx (fun ctx => { ctx with actorPid := some allyPid, actorCid := allyCid }) do
          let _ ← EffectM.draw 1
          EffectM.gainEnergy 1
        EffectM.gainBlock (.creature allyCid) (Dec.ofInt (if up then 12 else 9))) },
  { id := "CONVERGENCE"
  , className := "Convergence"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "STAR_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "STAR_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "COSMIC_INDIFFERENCE"
  , className := "CosmicIndifference"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 9 else 6))
        EffectM.moveFromCombatPile .discard .draw .all true) },
  { id := "CRASH_LANDING"
  , className := "CrashLanding"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 21
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .allEnemies (Dec.ofNat (if up then 26 else 21))
        let n ← EffectM.getHandSpace
        EffectM.addGeneratedCard "DEBRIS" .hand n) },
  { id := "CRESCENT_SPEAR"
  , className := "CrescentSpear"
  , baseCost := 1
  , baseStarCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        let n ← EffectM.getCountStarCostCards
        let mul := if up then 3 else 2
        EffectM.attack .chosenTarget (Dec.ofNat (8 + mul * n))) },
  { id := "CRUSH_UNDER"
  , className := "CrushUnder"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      -- CrushUnder.cs:37–52: Stock can replace an enemy during the attack.
      let targets ← EffectM.resolveTargets .allEnemies
      EffectM.attack .allEnemies (Dec.ofInt (if up then 9 else 8))
      let power := mkGenPower "CRUSH_UNDER_POWER" .debuff .counter .none false
      for id in targets do
        EffectM.applyPower (.creature id) power (Dec.ofInt (if up then 2 else 1))) },
  { id := "DECISIONS_DECISIONS"
  , className := "DecisionsDecisions"
  , baseCost := 0
  , baseStarCost := 6
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => do
      let _ ← EffectM.draw (if up then 5 else 3)
      EffectM.choosePlayableSkillAndAutoPlay 3) },
  { id := "DEFEND_REGENT"
  , className := "DefendRegent"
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
      else (EffectM.gainBlock .self (Dec.ofInt 5))) }
]

def regentCardsChunk1 : List CardDef := [
  { id := "DEVASTATE"
  , className := "Devastate"
  , baseCost := 1
  , baseStarCost := 4
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 35
  , upgradeOps := some [.damage (Dec.ofInt 10)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 45) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 35) 1)) },
  { id := "DYING_STAR"
  , className := "DyingStar"
  , baseCost := 1
  , baseStarCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , keywords := [.ethereal]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .allEnemies (Dec.ofInt 11) 1
        EffectM.applyPower .allEnemies (mkGenPower "DYING_STAR_POWER" .debuff .counter .none false) (Dec.ofInt 11))
      else (do
        EffectM.attack .allEnemies (Dec.ofInt 9) 1
        EffectM.applyPower .allEnemies (mkGenPower "DYING_STAR_POWER" .debuff .counter .none false) (Dec.ofInt 9))) },
  { id := "FALLING_STAR"
  , className := "FallingStar"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 12) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "FOREGONE_CONCLUSION"
  , className := "ForegoneConclusion"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "FOREGONE_CONCLUSION_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "FOREGONE_CONCLUSION_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "FURNACE"
  , className := "Furnace"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "FURNACE_POWER" .buff .counter .none false) (Dec.ofInt 7))
      else (EffectM.applyPower .self (mkGenPower "FURNACE_POWER" .buff .counter .none false) (Dec.ofInt 5))) },
  { id := "GAMMA_BLAST"
  , className := "GammaBlast"
  , baseCost := 0
  , baseStarCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 18) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "GATHER_LIGHT"
  , className := "GatherLight"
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
        EffectM.gainStars 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.gainStars 1)) },
  { id := "GENESIS"
  , className := "Genesis"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "GENESIS_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "GENESIS_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "GLIMMER"
  , className := "Glimmer"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        let _ ← EffectM.draw (if up then 4 else 3)
        EffectM.moveFromCombatPile .hand .draw .all true) },
  { id := "GLITTERSTREAM"
  , className := "Glitterstream"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      let (now, later) := if up then (13, 7) else (11, 5)
      EffectM.blockNextTurn (.separateGain (Dec.ofInt now) (Dec.ofInt later))) },
  { id := "GLOW"
  , className := "Glow"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainStars 2
        let _ ← EffectM.draw 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainStars 1
        let _ ← EffectM.draw 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "GUARDS"
  , className := "Guards"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.transformChosen .hand "MINION_SACRIFICE" 0 999999999 (if up then .beforeTransform else .none)) },
  { id := "GUIDING_STAR"
  , className := "GuidingStar"
  , baseCost := 1
  , baseStarCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 12) 1
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "HAMMER_TIME"
  , className := "HammerTime"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "HAMMER_TIME_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "HEAVENLY_DRILL"
  , className := "HeavenlyDrill"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (energyXAttack .chosenTarget 8 10 (some 4)) },
  { id := "HEGEMONY"
  , className := "Hegemony"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 15
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 18) 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 15) 1
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "HEIRLOOM_HAMMER"
  , className := "HeirloomHammer"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 25 else 20))
      EffectM.cloneFromHand .colorless 1) },
  { id := "HIDDEN_CACHE"
  , className := "HiddenCache"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainStars 1
        EffectM.applyPower .self (mkGenPower "STAR_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.gainStars 1
        EffectM.applyPower .self (mkGenPower "STAR_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "I_AM_INVINCIBLE"
  , className := "IAmInvincible"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , baseBlock := Dec.ofInt 10
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (simpleBlock 10 13)
  , hooks := some (fun _ => iAmInvincibleBehavior) },
  { id := "KINGLY_KICK"
  , className := "KinglyKick"
  , baseCost := 4
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 27
  , upgradeOps := some [.damage (Dec.ofInt 8)]
  , onPlay := some (simpleAttack .chosenTarget 27 35)
  , hooks := some (fun _ => kinglyKickBehavior) },
  { id := "KINGLY_PUNCH"
  , className := "KinglyPunch"
  , growthOnDowngrade := .damage
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (constSpec EffectM.attackWithSourceDamage)
  , hooks := some (fun _ => kinglyPunchBehavior) },
  { id := "KNOCKOUT_BLOW"
  , className := "KnockoutBlow"
  , baseCost := 3
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 30
  , upgradeOps := some [.damage (Dec.ofInt 8)]
  , onPlay := some (attackFollowUpSpec 30 38 fun _ results => do
        if results.any (·.wasTargetKilled) then EffectM.gainStars 5) },
  { id := "KNOW_THY_PLACE"
  , className := "KnowThyPlace"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "LARGESSE"
  , className := "Largesse"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      EffectM.generateForChosenAlly .colorless .all 1 true up .none) },
  { id := "LUNAR_BLAST"
  , className := "LunarBlast"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget (.ownFinishedThisTurn (some .skill)) 4 5) }
]

def regentCardsChunk2 : List CardDef := [
  { id := "MAKE_IT_SO"
  , className := "MakeItSo"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => EffectM.attack .chosenTarget (Dec.ofInt (if up then 9 else 6)))
  , hooks := some (fun _ => makeItSoBehavior) },
  { id := "MANIFEST_AUTHORITY"
  , className := "ManifestAuthority"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => do
      EffectM.gainBlockWithSource
      EffectM.generatePoolCards .colorless .all 1 true up .none) },
  { id := "METEOR_SHOWER"
  , className := "MeteorShower"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .attack
  , rarity := .ancient
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 7)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .allEnemies (Dec.ofInt 21) 1
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.attack .allEnemies (Dec.ofInt 14) 1
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "MONARCHS_GAZE"
  , className := "MonarchsGaze"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "MONARCHS_GAZE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "MONOLOGUE"
  , className := "Monologue"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.applyPowerAndPatch .self (mkGenPower "MONOLOGUE_POWER" .buff .none .instanced false)
      (Dec.ofInt 1) fun _ => [(InternalKey.monologueStrengthPerCard, some (.int 1))])) },
  { id := "NEUTRON_AEGIS"
  , className := "NeutronAegis"
  , baseCost := 1
  , baseStarCost := 5
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 11))
      else (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 8))) },
  { id := "ORBIT"
  , className := "Orbit"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "ORBIT_POWER" .buff .counter .instanced false) (Dec.ofInt 1))) },
  { id := "PALE_BLUE_DOT"
  , className := "PaleBlueDot"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PALE_BLUE_DOT_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "PALE_BLUE_DOT_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "PARRY"
  , className := "Parry"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PARRY_POWER" .buff .counter .none false) (Dec.ofInt 14))
      else (EffectM.applyPower .self (mkGenPower "PARRY_POWER" .buff .counter .none false) (Dec.ofInt 10))) },
  { id := "PARTICLE_WALL"
  , className := "ParticleWall"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (simpleBlock 9 12)
  , hooks := some (fun _ => returnFromDefaultDiscard .hand .bottom) },
  { id := "PATTER"
  , className := "Patter"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 8
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 10)
        EffectM.applyPower .self (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.applyPower .self (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "PHOTON_CUT"
  , className := "PhotonCut"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 13 else 10))
        let _ ← EffectM.draw (if up then 2 else 1)
        EffectM.moveFromCombatPile .hand .draw .all true) },
  { id := "PILLAR_OF_CREATION"
  , className := "PillarOfCreation"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 2
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PILLAR_OF_CREATION_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (EffectM.applyPower .self (mkGenPower "PILLAR_OF_CREATION_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "PLOT"
  , className := "Plot"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , onPlay := some (effSpec fun up =>
      let n := if up then 3 else 2
      EffectM.forEachTeamPlayer true fun pid cid =>
          EffectM.withCtx (fun c => { c with actorPid := some pid, actorCid := cid, chosenTarget := some cid }) (EffectM.applyPower .chosenTarget (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofNat n))) },
  { id := "PROPHESIZE"
  , className := "Prophesize"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 9)
      else (do
        let _ ← EffectM.draw 6)) },
  { id := "QUASAR"
  , className := "Quasar"
  , baseCost := 0
  , baseStarCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.chooseFromGeneratedPool .colorless .all 3 up true false) },
  { id := "RADIATE"
  , className := "Radiate"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (repeatFromHistorySpec .allEnemies .starsGainedThisTurn 3 4) },
  { id := "REFINE_BLADE"
  , className := "RefineBlade"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.forge (Dec.ofInt 12)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.forge (Dec.ofInt 8)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "REFLECT"
  , className := "Reflect"
  , baseCost := 1
  , baseStarCost := 3
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 15
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 20)
        EffectM.applyPower .self (mkGenPower "REFLECT_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 15)
        EffectM.applyPower .self (mkGenPower "REFLECT_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "RESONANCE"
  , className := "Resonance"
  , baseCost := 1
  , baseStarCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allEnemies
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2)
        EffectM.applyPower .allEnemies (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-1)))
      else (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .allEnemies (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-1)))) },
  { id := "ROYALTIES"
  , className := "Royalties"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ROYALTIES_POWER" .buff .counter .none false) (Dec.ofInt 40))
      else (EffectM.applyPower .self (mkGenPower "ROYALTIES_POWER" .buff .counter .none false) (Dec.ofInt 30))) },
  { id := "ROYAL_GAMBLE"
  , className := "RoyalGamble"
  , baseCost := 0
  , baseStarCost := 5
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.gainStars 9)) },
  { id := "SEEKING_EDGE"
  , className := "SeekingEdge"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "SEEKING_EDGE_POWER" .buff .single .none false) (Dec.ofInt 1)
        EffectM.forge (Dec.ofInt 11))
      else (do
        EffectM.applyPower .self (mkGenPower "SEEKING_EDGE_POWER" .buff .single .none false) (Dec.ofInt 1)
        EffectM.forge (Dec.ofInt 7))) },
  { id := "SEVEN_STARS"
  , className := "SevenStars"
  , baseCost := 2
  , baseStarCost := 7
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.attack .allEnemies (Dec.ofInt 7) 7)) },
  { id := "SHINING_STRIKE"
  , className := "ShiningStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 11 else 8))
        EffectM.gainStars 2)
  , hooks := some (fun _ => returnFromDefaultDiscard .draw .top) }
]

def regentCardsChunk3 : List CardDef := [
  { id := "SOLAR_STRIKE"
  , className := "SolarStrike"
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
        EffectM.gainStars 2)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.gainStars 1)) },
  { id := "SPECTRUM_SHIFT"
  , className := "SpectrumShift"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SPECTRUM_SHIFT_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SPOILS_OF_BATTLE"
  , className := "SpoilsOfBattle"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.forge (Dec.ofInt 9)
        let _ ← EffectM.draw 2)
      else (do
        EffectM.forge (Dec.ofInt 6)
        let _ ← EffectM.draw 2)) },
  { id := "STARDUST"
  , className := "Stardust"
  , baseCost := 0
  , hasStarCostX := true
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .randomEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalStarX
        EffectM.attack .randomEnemy (Dec.ofNat (if up then 7 else 5)) x) },
  { id := "STRIKE_REGENT"
  , className := "StrikeRegent"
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
  { id := "SUMMON_FORTH"
  , className := "SummonForth"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        EffectM.returnCardsToHand (.modelFromOutsideHand sovereignBladeModelId)
        EffectM.forge (Dec.ofNat (if up then 11 else 8))) },
  { id := "SUPERMASSIVE"
  , className := "Supermassive"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (historyAttackSpec (.generated none) 5 3 5 4) },
  { id := "SWORD_SAGE"
  , className := "SwordSage"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SWORD_SAGE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "TERRAFORMING"
  , className := "Terraforming"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 10))
      else (EffectM.applyPower .self (mkGenPower "VIGOR_POWER" .buff .counter .none false) (Dec.ofInt 7))) },
  { id := "THE_SEALED_THRONE"
  , className := "TheSealedThrone"
  , baseCost := 1
  , baseStarCost := 3
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "THE_SEALED_THRONE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "THE_SMITH"
  , className := "TheSmith"
  , baseCost := 1
  , baseStarCost := 4
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.forge (Dec.ofInt 40))
      else (EffectM.forge (Dec.ofInt 30))) },
  { id := "TUTOR"
  , className := "Tutor"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyAlly
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.takeCardFromAllyDraw)) },
  { id := "TYRANNY"
  , className := "Tyranny"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "TYRANNY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "VENERATE"
  , className := "Venerate"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainStars 3)
      else (EffectM.gainStars 2)) },
  { id := "VOID_FORM"
  , className := "VoidForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , keywords := [.ethereal]
  , upgradeOps := some [.removeKeyword .ethereal]
  , onPlay := some (constSpec (do
      EffectM.applyPower .self (mkGenPower "VOID_FORM_POWER" .buff .counter .none false) (Dec.ofInt 2)
      EffectM.endActorTurn false)) },
  { id := "WROUGHT_IN_WAR"
  , className := "WroughtInWar"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        EffectM.forge (Dec.ofInt 9))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 7) 1
        EffectM.forge (Dec.ofInt 7))) }
]

def regentCards : List CardDef :=
  regentCardsChunk0 ++ (regentCardsChunk1 ++ (regentCardsChunk2 ++ (regentCardsChunk3)))

end Sts2Model.Content
