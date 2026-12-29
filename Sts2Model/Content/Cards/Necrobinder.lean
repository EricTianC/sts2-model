/-
  Unified Necrobinder card definitions (91 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def necrobinderCardsChunk0 : List CardDef := [
  { id := "AFTERLIFE"
  , className := "Afterlife"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.summonOsty (Dec.ofInt 9))
      else (EffectM.summonOsty (Dec.ofInt 6))) },
  { id := "BANSHEES_CRY"
  , className := "BansheesCry"
  , baseCost := 9
  , cardType := .attack
  , rarity := .rare
  , targetType := .allEnemies
  , baseDamage := Dec.ofInt 33
  , upgradeOps := some [.energy (-2)]
  , onPlay := some (constSpec (EffectM.attack .allEnemies (Dec.ofInt 33)))
  , hooks := some (fun _ => bansheesCryBehavior) },
  { id := "BLIGHT_STRIKE"
  , className := "BlightStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (attackFollowUpSpec 9 11 fun _ results => do
        let total := results.foldl (fun s r => s + r.totalDamage) 0
        EffectM.applyPower .chosenTarget (mkDoomPower 0) (Dec.ofNat total)) },
  { id := "BODYGUARD"
  , className := "Bodyguard"
  , baseCost := 1
  , cardType := .skill
  , rarity := .basic
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.summonOsty (Dec.ofInt 7))
      else (EffectM.summonOsty (Dec.ofInt 5))) },
  { id := "BONE_SHARDS"
  , className := "BoneShards"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , tags := [.ostyAttack]
  -- Thrash.cs:66–75 reads fixed OstyDamage even without a living Osty.
  , baseDamage := Dec.ofInt 9
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 3), .block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        let n := Dec.ofNat (if up then 12 else 9)
        if ← EffectM.attackFromOsty .allEnemies n then
          let ctx ← EffectM.getCtx
          if AttackCommand.canExecute (← EffectM.getCombat) (ctx.behaviorReg (← EffectM.getCombat)) (some ctx.actorCid) then
            EffectM.gainBlock .self n
          EffectM.killOwnOsty) },
  { id := "BORROWED_TIME"
  , className := "BorrowedTime"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 6
        EffectM.applyPower .self (mkGenPower "BORROWED_TIME_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainEnergy 4
        EffectM.applyPower .self (mkGenPower "BORROWED_TIME_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "BURY"
  , className := "Bury"
  , baseCost := 4
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 52
  , upgradeOps := some [.damage (Dec.ofInt 11)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 63) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 52) 1)) },
  { id := "CACOPHONY"
  , className := "Cacophony"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , baseDamage := Dec.ofInt 66
  , upgradeOps := some [.damage (Dec.ofInt 33)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "CACOPHONY_POWER" .buff .counter .instanced false) (Dec.ofInt 99))
      else (EffectM.applyPower .self (mkGenPower "CACOPHONY_POWER" .buff .counter .instanced false) (Dec.ofInt 66))) },
  { id := "CALCIFY"
  , className := "Calcify"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "CALCIFY_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "CALCIFY_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "CALL_OF_THE_VOID"
  , className := "CallOfTheVoid"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "CALL_OF_THE_VOID_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "CAPTURE_SPIRIT"
  , className := "CaptureSpirit"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      do
        let dmg := if up then 4 else 3
        EffectM.dealDamage .chosenTarget (Dec.ofNat dmg) 1 DamageProps.cardHpLoss false
        EffectM.addGeneratedCard "SOUL" .draw dmg .random false) },
  { id := "CLEANSE"
  , className := "Cleanse"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      do
        EffectM.summonOsty (Dec.ofNat (if up then 5 else 3))
        EffectM.exhaustFromCombatPile .draw) },
  { id := "COUNTDOWN"
  , className := "Countdown"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "COUNTDOWN_POWER" .buff .counter .none false) (Dec.ofInt 9))
      else (EffectM.applyPower .self (mkGenPower "COUNTDOWN_POWER" .buff .counter .none false) (Dec.ofInt 6))) },
  { id := "DANSE_MACABRE"
  , className := "DanseMacabre"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "DANSE_MACABRE_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "DANSE_MACABRE_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "DEATHBRINGER"
  , className := "Deathbringer"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allEnemies
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .allEnemies (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 26)
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.applyPower .allEnemies (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 21)
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "DEATHS_DOOR"
  , className := "DeathsDoor"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let n := if up then 7 else 6
        let rep := if ← EffectM.hasActorOccurred (.ownPowerApplied (ModelId.mkPower "DOOM_POWER")) then 3 else 1
        for _ in [:rep] do EffectM.gainBlock .self (Dec.ofNat n)) },
  { id := "DEATH_MARCH"
  , className := "DeathMarch"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (historyAttackSpec .extraDrawsThisTurn 4 4 6 6) },
  { id := "DEBILITATE"
  , className := "Debilitate"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 12) 1
        EffectM.applyPower .chosenTarget (mkGenPower "DEBILITATE_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "DEBILITATE_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "DEFEND_NECROBINDER"
  , className := "DefendNecrobinder"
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
  { id := "DEFILE"
  , className := "Defile"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.ethereal]
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 17) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 13) 1)) },
  { id := "DEFY"
  , className := "Defy"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.ethereal]
  , baseBlock := Dec.ofInt 6
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 6)
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 1))) },
  { id := "DELAY"
  , className := "Delay"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 13)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 11)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "DEMESNE"
  , className := "Demesne"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , keywords := [.ethereal]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "DEMESNE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "DEVOUR_LIFE"
  , className := "DevourLife"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "DEVOUR_LIFE_POWER" .buff .counter .none false) (Dec.ofInt 2))
      else (EffectM.applyPower .self (mkGenPower "DEVOUR_LIFE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "DIRGE"
  , className := "Dirge"
  , baseCost := 0
  , costsX := true
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      do
        let x ← EffectM.evalEnergyX
        EffectM.summonOsty (Dec.ofNat (if up then 4 else 3)) x
        EffectM.addGeneratedCard "SOUL" .draw x .random up) }
]

def necrobinderCardsChunk1 : List CardDef := [
  { id := "DRAIN_POWER"
  , className := "DrainPower"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 12 else 10))
      EffectM.upgradeRandomInPile .discard (if up then 3 else 2)) },
  { id := "DREDGE"
  , className := "Dredge"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.returnChosenDiscardToHand 3 false)) },
  { id := "EIDOLON"
  , className := "Eidolon"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.autoPlayFromPile .exhaust (fun c => c.hasKeyword .ethereal && !c.hasKeyword .unplayable))) },
  { id := "END_OF_DAYS"
  , className := "EndOfDays"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .allEnemies
  , onPlay := some (effSpec fun up => do
      EffectM.applyPower .allEnemies (mkGenPower "DOOM_POWER" .debuff .counter .none false)
        (Dec.ofInt (if up then 37 else 29))
      EffectM.triggerHittableEnemyDoomKill) },
  { id := "ENFEEBLING_TOUCH"
  , className := "EnfeeblingTouch"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.ethereal]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "ENFEEBLING_TOUCH_POWER" .debuff .counter .none false) (Dec.ofInt 11))
      else (EffectM.applyPower .chosenTarget (mkGenPower "ENFEEBLING_TOUCH_POWER" .debuff .counter .none false) (Dec.ofInt 8))) },
  { id := "ERADICATE"
  , className := "Eradicate"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.retain]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (energyXAttack .chosenTarget 11 14) },
  { id := "FEAR"
  , className := "Fear"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.ethereal]
  , onPlay := some (effSpec fun up =>
      EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false)
        (Dec.ofInt (if up then 3 else 2))) },
  { id := "FETCH"
  , className := "Fetch"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (histSpec (fun cs pid => (findOsty cs pid).any Creature.isAlive) fun up =>
      do
        if ← EffectM.attackFromOsty .chosenTarget (Dec.ofNat (if up then 6 else 3)) then
          let ctx ← EffectM.getCtx
          let cs ← EffectM.getCombat
          let finished := match ctx.actorPid, ctx.cardSource with
            | some pid, some card => cs.cardFinishedThisTurn pid card.instanceId
            | _, _ => false
          if !finished then let _ ← EffectM.draw 1) },
  { id := "FLATTEN"
  , className := "Flatten"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (ostyAttackFixedSpec .chosenTarget 12 16)
  , hooks := some (fun _ => flattenBehavior) },
  { id := "FORBIDDEN_GRIMOIRE"
  , className := "ForbiddenGrimoire"
  , baseCost := 2
  , cardType := .power
  , rarity := .ancient
  , targetType := .self
  , keywords := [.eternal]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "FORBIDDEN_GRIMOIRE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "FRIENDSHIP"
  , className := "Friendship"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-1))
        EffectM.applyPower .self (mkGenPower "FRIENDSHIP_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-2))
        EffectM.applyPower .self (mkGenPower "FRIENDSHIP_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "GLIMPSE_BEYOND"
  , className := "GlimpseBeyond"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .allAllies
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      let n := if up then 4 else 3
      EffectM.forEachTeamPlayer true fun pid cid =>
        EffectM.withCtx (fun c => { c with actorCid := cid }) (EffectM.addGeneratedCardFor pid "SOUL" .draw n .random false)) },
  { id := "GRAVEBLAST"
  , className := "Graveblast"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 2), .removeKeyword .exhaust]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 6 else 4))
        EffectM.moveFromCombatPile .discard .hand) },
  { id := "GRAVE_WARDEN"
  , className := "GraveWarden"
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
        EffectM.addGeneratedCard "SOUL" .draw 1 .random false)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 8)
        EffectM.addGeneratedCard "SOUL" .draw 1 .random false)) },
  { id := "HANG"
  , className := "Hang"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 13 else 10))
      EffectM.applyDoublingPower .chosenTarget (mkGenPower "HANG_POWER" .debuff .counter .none false) 2 999999999) },
  { id := "HAUNT"
  , className := "Haunt"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "HAUNT_POWER" .buff .counter .none false) (Dec.ofInt 9))
      else (EffectM.applyPower .self (mkGenPower "HAUNT_POWER" .buff .counter .none false) (Dec.ofInt 7))) },
  { id := "HIGH_FIVE"
  , className := "HighFive"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        let dmg := if up then 13 else 11
        let v := if up then 3 else 2
        if ← EffectM.attackFromOsty .allEnemies (Dec.ofNat dmg) then
          EffectM.applyPower .allEnemies (mkVulnerablePower 0) (Dec.ofNat v)) },
  { id := "INVOKE"
  , className := "Invoke"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "SUMMON_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.applyPower .self (mkGenPower "SUMMON_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 2))) },
  { id := "LEGION_OF_BONE"
  , className := "LegionOfBone"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , onPlay := some (effSpec fun up =>
      EffectM.summonOsty (Dec.ofNat (if up then 8 else 6)) 1 true) },
  { id := "LETHALITY"
  , className := "Lethality"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.ethereal]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "LETHALITY_POWER" .buff .counter .none false) (Dec.ofInt 75))
      else (EffectM.applyPower .self (mkGenPower "LETHALITY_POWER" .buff .counter .none false) (Dec.ofInt 50))) },
  { id := "MELANCHOLY"
  , className := "Melancholy"
  , baseCost := 3
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 13
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up => EffectM.gainBlock .self (Dec.ofInt (if up then 17 else 13)))
  , hooks := some (fun _ => melancholyBehavior) },
  { id := "MISERY"
  , className := "Misery"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 2), .addKeyword .retain]
  , onPlay := some (effSpec fun up => EffectM.attackAndSpreadDebuffs (Dec.ofInt (if up then 9 else 7))) },
  { id := "NECRO_MASTERY"
  , className := "NecroMastery"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.summonOsty (Dec.ofInt 8)
        EffectM.applyPower .self (mkGenPower "NECRO_MASTERY_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.summonOsty (Dec.ofInt 5)
        EffectM.applyPower .self (mkGenPower "NECRO_MASTERY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "NEGATIVE_PULSE"
  , className := "NegativePulse"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .allEnemies
  , baseBlock := Dec.ofInt 5
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 6)
        EffectM.applyPower .allEnemies (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 11))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 5)
        EffectM.applyPower .allEnemies (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 7))) },
  { id := "NEUROSURGE"
  , className := "Neurosurge"
  , baseCost := 0
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 4
        let _ ← EffectM.draw 2
        EffectM.applyPower .self (mkGenPower "NEUROSURGE_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.gainEnergy 3
        let _ ← EffectM.draw 2
        EffectM.applyPower .self (mkGenPower "NEUROSURGE_POWER" .debuff .counter .none false) (Dec.ofInt 3))) }
]

def necrobinderCardsChunk2 : List CardDef := [
  { id := "NO_ESCAPE"
  , className := "NoEscape"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        let d ← EffectM.getChosenPowerAmount (ModelId.mkPower "DOOM_POWER")
        let b := Dec.ofNat (if up then 15 else 10)
        EffectM.applyPower .chosenTarget (mkDoomPower 0) (b.add (Dec.mul (Dec.ofNat 5) (Dec.ofInt (d / 10))))) },
  { id := "OBLIVION"
  , className := "Oblivion"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "OBLIVION_POWER" .debuff .counter .instancedPerApplier false) (Dec.ofInt 4))
      else (EffectM.applyPower .chosenTarget (mkGenPower "OBLIVION_POWER" .debuff .counter .instancedPerApplier false) (Dec.ofInt 3))) },
  { id := "PAGESTORM"
  , className := "Pagestorm"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "PAGESTORM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "PARSE"
  , className := "Parse"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.ethereal]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4)
      else (do
        let _ ← EffectM.draw 3)) },
  { id := "POKE"
  , className := "Poke"
  , baseCost := 0
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (ostyAttackFixedSpec .chosenTarget 6 9) },
  { id := "PROTECTOR"
  , className := "Protector"
  , baseCost := 1
  , cardType := .attack
  , rarity := .ancient
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (effSpec fun up =>
      do
        let some osty ← EffectM.getOsty | return ()
        let amt := Dec.ofNat ((if up then 15 else 10) + osty.maxHp)
        let _ ← EffectM.attackFromOsty .chosenTarget amt
        pure ()) },
  { id := "PULL_AGGRO"
  , className := "PullAggro"
  , baseCost := 2
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.summonOsty (Dec.ofInt 5)
        EffectM.gainBlock .self (Dec.ofInt 9))
      else (do
        EffectM.summonOsty (Dec.ofInt 4)
        EffectM.gainBlock .self (Dec.ofInt 7))) },
  { id := "PULL_FROM_BELOW"
  , className := "PullFromBelow"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (repeatFromHistorySpec .chosenTarget .ownEtherealFinishes 5 7) },
  { id := "PUTREFY"
  , className := "Putrefy"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))
      else (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 2)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "RATTLE"
  , className := "Rattle"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (histSpec (fun cs pid => (findOsty cs pid).any Creature.isAlive) fun up =>
      do
        let hits := (← EffectM.getHistoryCount .ostyAttacksThisTurn) + 1
        let _ ← EffectM.attackFromOsty .chosenTarget (Dec.ofNat (if up then 9 else 7)) hits
        pure ()) },
  { id := "REANIMATE"
  , className := "Reanimate"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.summonOsty (Dec.ofInt 25))
      else (EffectM.summonOsty (Dec.ofInt 20))) },
  { id := "REAP"
  , className := "Reap"
  , baseCost := 3
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , keywords := [.retain]
  , baseDamage := Dec.ofInt 27
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 33) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 27) 1)) },
  { id := "REAPER_FORM"
  , className := "ReaperForm"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "REAPER_FORM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "REAVE"
  , className := "Reave"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 13 else 10))
        EffectM.addGeneratedCard "SOUL" .draw 1 .random up) },
  { id := "RIGHT_HAND_HAND"
  , className := "RightHandHand"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (ostyAttackFixedSpec .chosenTarget 4 6)
  , hooks := some (fun _ => rightHandHandBehavior) },
  { id := "SACRIFICE"
  , className := "Sacrifice"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.retain]
  , gainsBlock := true
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.sacrificeOstyForBlock 3)) },
  { id := "SCOURGE"
  , className := "Scourge"
  , baseCost := 1
  , cardType := .skill
  , rarity := .common
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 16)
        let _ ← EffectM.draw 2)
      else (do
        EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 13)
        let _ ← EffectM.draw 1)) },
  { id := "SCULPTING_STRIKE"
  , className := "SculptingStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 12 else 9))
      EffectM.addKeywordToHand .ethereal (if up then 2 else 1)) },
  { id := "SEANCE"
  , className := "Seance"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.ethereal]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.transformChosen .draw "SOUL" 1 1 .none)) },
  { id := "SENTRY_MODE"
  , className := "SentryMode"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "SENTRY_MODE_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SEVERANCE"
  , className := "Severance"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 13
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.attack .chosenTarget (Dec.ofNat (if up then 18 else 13))
        EffectM.addGeneratedCardPlacements "SOUL" [(.draw, .random), (.discard, .bottom), (.hand, .bottom)]) },
  { id := "SHARED_FATE"
  , className := "SharedFate"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-2))
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-3)))
      else (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-2))
        EffectM.applyPower .chosenTarget (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt (-2)))) },
  { id := "SHROUD"
  , className := "Shroud"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 3
  , upgradeOps := some [.block (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SHROUD_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (EffectM.applyPower .self (mkGenPower "SHROUD_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "SIC_EM"
  , className := "SicEm"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up =>
      let power : PowerInstance := { instanceId := 0, modelId := sicEmPowerModelId, ownerId := 0, powerType := .debuff, instanceType := .instancedPerApplier }
      do
        let _ ← EffectM.attackFromOsty .chosenTarget (Dec.ofNat (if up then 6 else 5))
        EffectM.applyPower .livingChosenTarget power (Dec.ofNat (if up then 4 else 3))) },
  { id := "SLEIGHT_OF_FLESH"
  , className := "SleightOfFlesh"
  , baseCost := 2
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SLEIGHT_OF_FLESH_POWER" .buff .counter .none false) (Dec.ofInt 13))
      else (EffectM.applyPower .self (mkGenPower "SLEIGHT_OF_FLESH_POWER" .buff .counter .none false) (Dec.ofInt 9))) }
]

def necrobinderCardsChunk3 : List CardDef := [
  { id := "SNAP"
  , className := "Snap"
  , baseCost := 1
  , cardType := .attack
  , rarity := .common
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 7
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      do
        let _ ← EffectM.attackFromOsty .chosenTarget (Dec.ofNat (if up then 10 else 7))
        EffectM.addKeywordToHand .retain) },
  { id := "SOULBOUND"
  , className := "Soulbound"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .anyAlly
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .chosenTarget (mkGenPower "SOULBOUND_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "SOUL_STORM"
  , className := "SoulStorm"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        let cnt ← EffectM.getPileCount .exhaust (some (ModelId.mkCard "SOUL"))
        EffectM.attack .chosenTarget (Dec.ofNat (9 + (if up then 6 else 4) * cnt))) },
  { id := "SOW"
  , className := "Sow"
  , baseCost := 2
  , cardType := .attack
  , rarity := .common
  , targetType := .allEnemies
  , keywords := [.retain]
  , baseDamage := Dec.ofInt 12
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 16) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 12) 1)) },
  { id := "SPIRIT_OF_ASH"
  , className := "SpiritOfAsh"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "SPIRIT_OF_ASH_POWER" .buff .counter .none false) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "SPIRIT_OF_ASH_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "SPUR"
  , className := "Spur"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.retain]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.summonOsty (Dec.ofInt 5)
        EffectM.heal .ownOsty (Dec.ofInt 7))
      else (do
        EffectM.summonOsty (Dec.ofInt 3)
        EffectM.heal .ownOsty (Dec.ofInt 5))) },
  { id := "SQUEEZE"
  , className := "Squeeze"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , onPlay := some (effSpec fun up =>
      do
        let ctx ← EffectM.getCtx
        let cs ← EffectM.getCombat
        let isOther (c : CardInstance) := c.hasTag .ostyAttack && !ctx.cardSource.any (·.instanceId == c.instanceId)
        let n := ((ctx.actorPid.bind cs.findPlayer).bind (·.combatState)).elim 0 (·.piles.countMatching isOther)
        let (b, per) := if up then (30, 6) else (25, 5)
        let _ ← EffectM.attackFromOsty .chosenTarget (Dec.ofNat (b + per * n))
        pure ()) },
  { id := "STRIKE_NECROBINDER"
  , className := "StrikeNecrobinder"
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
  { id := "THE_SCYTHE"
  , className := "TheScythe"
  , growthOnDowngrade := .damage
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 13
  , onPlay := some (effSpec fun up => do
      EffectM.attackWithSourceDamage
      EffectM.addCombatDamageToSource (Dec.ofInt (if up then 7 else 5)) true) },
  { id := "TIMES_UP"
  , className := "TimesUp"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (do
        let amt ← EffectM.getChosenPowerAmount (ModelId.mkPower "DOOM_POWER")
        EffectM.attack .chosenTarget (Dec.add (Dec.ofInt 0) (Dec.mul (Dec.ofInt 1) (Dec.ofInt amt))) 1)) },
  { id := "TRANSFIGURE"
  , className := "Transfigure"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (EffectM.addHandReplay 1 1)) },
  { id := "UNDEATH"
  , className := "Undeath"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      do
        EffectM.gainBlock .self (Dec.ofNat (if up then 9 else 7))
        EffectM.cloneSourceToDiscard none) },
  { id := "UNDERWORLD"
  , className := "Underworld"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "UNDERWORLD_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "UNLEASH"
  , className := "Unleash"
  , baseCost := 1
  , cardType := .attack
  , rarity := .basic
  , targetType := .anyEnemy
  , tags := [.ostyAttack]
  , onPlay := some (effSpec fun up =>
      do
        let some osty ← EffectM.getOsty | return ()
        let amt := Dec.ofNat ((if up then 9 else 6) + osty.currentHp)
        let _ ← EffectM.attackFromOsty .chosenTarget amt
        pure ()) },
  { id := "VEILPIERCER"
  , className := "Veilpiercer"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 13) 1
        EffectM.applyPower .self (mkGenPower "VEILPIERCER_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .self (mkGenPower "VEILPIERCER_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "WISP"
  , className := "Wisp"
  , baseCost := 0
  , cardType := .skill
  , rarity := .common
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.gainEnergy 1)) }
]

def necrobinderCards : List CardDef :=
  necrobinderCardsChunk0 ++ (necrobinderCardsChunk1 ++ (necrobinderCardsChunk2 ++ (necrobinderCardsChunk3)))

end Sts2Model.Content
