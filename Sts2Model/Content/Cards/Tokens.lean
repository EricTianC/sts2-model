/-
  Unified Tokens card definitions (39 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

/-- IChoosable.OnChosen is distinct from CardModel.OnPlay. The monster adjusts
    Disintegration's base value for each offer before the player chooses. -/
def knowledgeCurseOffers (cycle : Nat) (dread : Bool) :
    Except String (List (String × PowerInstance × Nat)) := do
  let other ← match cycle with
    | 0 => pure ("MIND_ROT", 1)
    | 1 => pure ("SLOTH", 3)
    | 2 => pure ("WASTE_AWAY", 1)
    | _ => throw s!"missing CurseOfKnowledge set at index {cycle}"
  return [("DISINTEGRATION", mkGenPower "DISINTEGRATION_POWER" .debuff .counter .none false,
            (if dread then 8 else 6) + cycle),
          (other.1, mkGenPower (other.1 ++ "_POWER") .debuff .counter .none false, other.2)]

/-- KnowledgeDemonDominion.cs:26–40. The first draw has a fixed, mandatory choice. -/
def knowledgeDemonDominionBehavior : HookBehavior :=
  { beforeHandDraw := fun _ cs player =>
      if player.combatState.any (·.turnNumber ≤ 1) && (cs.findCreature player.creatureId).any (·.isAlive) then
        [.choosePower [("SLOTH", mkGenPower "SLOTH_POWER" .debuff .counter .none false, 3),
                       ("AMNESIA", mkGenPower "AMNESIA_POWER" .debuff .single .none false, 1)]]
      else [] }

def tokensCardsChunk0 : List CardDef := [
  { id := "AMNESIA"
  , className := "Amnesia"
  , baseCost := -1
  , cardType := .status
  , rarity := .status
  , targetType := .none
  , maxUpgradeLevel := 0
  , inheritsEmptyOnPlay := true
  , onPlay := some emptyPlaySpec },
  { id := "DEATH"
  , className := "Death"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 81))
      else (EffectM.applyPower .chosenTarget (mkGenPower "DOOM_POWER" .debuff .counter .none false) (Dec.ofInt 66))) },
  { id := "DISINTEGRATION"
  , className := "Disintegration"
  , baseCost := -1
  , cardType := .status
  , rarity := .status
  , targetType := .none
  , maxUpgradeLevel := 0
  , inheritsEmptyOnPlay := true
  , onPlay := some emptyPlaySpec },
  { id := "FUEL"
  , className := "Fuel"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 2)
      else (EffectM.gainEnergy 1)) },
  { id := "GIANT_ROCK"
  , className := "GiantRock"
  , baseCost := 1
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 24) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 20) 1)) },
  { id := "JOY"
  , className := "Joy"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainEnergy 2
        let _ ← EffectM.draw 1)
      else (do
        EffectM.gainEnergy 1
        let _ ← EffectM.draw 1)) },
  { id := "JUDGEMENT"
  , className := "Judgement"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.killTargetIfHpLe (if up then 40 else 30)) },
  { id := "JUSTICE"
  , className := "Justice"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 30
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 35) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 30) 1)) },
  { id := "LUMINESCE"
  , className := "Luminesce"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust, .retain]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 3)
      else (EffectM.gainEnergy 2)) },
  { id := "MIND_ROT"
  , className := "MindRot"
  , baseCost := -1
  , cardType := .status
  , rarity := .status
  , targetType := .none
  , maxUpgradeLevel := 0
  , inheritsEmptyOnPlay := true
  , onPlay := some emptyPlaySpec },
  { id := "MINION_DIVE_BOMB"
  , className := "MinionDiveBomb"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , tags := [.minion]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 13) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 11) 1)) },
  { id := "MINION_SACRIFICE"
  , className := "MinionSacrifice"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , tags := [.minion]
  , baseBlock := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 10))
      else (EffectM.gainBlock .self (Dec.ofInt 7))) },
  { id := "MINION_STRIKE"
  , className := "MinionStrike"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , tags := [.strike, .minion]
  , baseDamage := Dec.ofInt 6
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 9) 1
        let _ ← EffectM.draw 1)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 6) 1
        let _ ← EffectM.draw 1)) },
  { id := "SHIV"
  , className := "Shiv"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , tags := [.shiv]
  , baseDamage := Dec.ofInt 4
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (effSpec fun up =>
      EffectM.attackWithCardTarget (some (Dec.ofNat (if up then 6 else 4))))
  , hooks := some (fun _ => powerScaledCardTarget "FAN_OF_KNIVES_POWER") },
  { id := "SLOTH"
  , className := "Sloth"
  , baseCost := -1
  , cardType := .status
  , rarity := .status
  , targetType := .none
  , maxUpgradeLevel := 0
  , inheritsEmptyOnPlay := true
  , onPlay := some emptyPlaySpec },
  { id := "SOUL"
  , className := "Soul"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 3)
      else (do
        let _ ← EffectM.draw 2)) },
  { id := "SOVEREIGN_BLADE"
  , className := "SovereignBlade"
  , growthOnDowngrade := .damage
  , baseCost := 2
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.retain]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        EffectM.attackWithCardTarget
        let amt ← EffectM.getActorPowerAmount (ModelId.mkPower "PARRY_POWER")
        if amt > 0 && !(← EffectM.isCombatEndingM) then EffectM.gainBlock .self (Dec.ofInt amt)))
  , hooks := some (fun _ => powerScaledCardTarget "SEEKING_EDGE_POWER") },
  { id := "STRENGTH"
  , className := "Strength"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 5))
      else (EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 4))) },
  { id := "SWEEPING_GAZE"
  , className := "SweepingGaze"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .randomEnemy
  , keywords := [.ethereal, .exhaust]
  , tags := [.ostyAttack]
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (ostyAttackFixedSpec .randomEnemy 10 15) },
  { id := "TEMPERANCE"
  , className := "Temperance"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , baseBlock := Dec.ofInt 20
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 25))
      else (EffectM.gainBlock .self (Dec.ofInt 20))) },
  { id := "THE_CHARIOT"
  , className := "TheChariot"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .allEnemies
  , keywords := [.exhaust]
  , baseDamage := Dec.ofInt 25
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 30) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 25) 1)) },
  { id := "THE_DEVIL"
  , className := "TheDevil"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.exhaustHandThenAutoPlayDrawTop up) },
  { id := "THE_EMPEROR"
  , className := "TheEmperor"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 4)
      else (EffectM.gainEnergy 3)) },
  { id := "THE_EMPRESS"
  , className := "TheEmpress"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 4)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.applyPower .chosenTarget (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .chosenTarget (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "THE_FOOL"
  , className := "TheFool"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.autoPlayRandomFromPile .hand (fun _ => true) (if up then 3 else 2) false) }
]

def tokensCardsChunk1 : List CardDef := [
  { id := "THE_HANGED_MAN"
  , className := "TheHangedMan"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.dealDamage .self (Dec.ofInt 3) 1 DamageProps.cardHpLoss false
        EffectM.applyPower .self (mkGenPower "EXTRA_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.dealDamage .self (Dec.ofInt 6) 1 DamageProps.cardHpLoss false
        EffectM.applyPower .self (mkGenPower "EXTRA_TURN_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "THE_HERMIT"
  , className := "TheHermit"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => do
      EffectM.discardOrExhaustCurseFromHand
      let _ ← EffectM.draw (if up then 4 else 3)) },
  { id := "THE_HIEROPHANT"
  , className := "TheHierophant"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.generatePoolCards .colorless .all (if up then 4 else 3) true false .none) },
  { id := "THE_HIGH_PRIESTESS"
  , className := "TheHighPriestess"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust, .retain]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 5)
      else (do
        let _ ← EffectM.draw 4)) },
  { id := "THE_LOVERS"
  , className := "TheLovers"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => do
      let count ← EffectM.getHandSpace
      EffectM.generatePoolCards .otherCharacters .all count false up .none) },
  { id := "THE_MAGICIAN"
  , className := "TheMagician"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => do
      EffectM.addOrbSlots (if up then 4 else 3)
      EffectM.channelRandomOrbs (if up then 4 else 3)) },
  { id := "THE_MOON"
  , className := "TheMoon"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      do
        let n ← EffectM.getHandSpace
        EffectM.createShivs n up) },
  { id := "THE_SHOT"
  , className := "TheShot"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , tags := [.shoot]
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (simpleShot 20 25) },
  { id := "THE_STAR"
  , className := "TheStar"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 4)
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 4))
      else (do
        EffectM.applyPower .self (mkGenPower "ENERGY_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .self (mkGenPower "DRAW_CARDS_NEXT_TURN_POWER" .buff .counter .none false) (Dec.ofInt 3))) },
  { id := "THE_SUN"
  , className := "TheSun"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 3
        EffectM.gainEnergy 3
        EffectM.addGeneratedCard "SOOT" .draw 2 .random false)
      else (do
        let _ ← EffectM.draw 2
        EffectM.gainEnergy 2
        EffectM.addGeneratedCard "SOOT" .draw 2 .random false)) },
  { id := "THE_TOWER"
  , className := "TheTower"
  , baseCost := 0
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.attackScaledByTotalFloors (if up then 2 else 1)) },
  { id := "THE_WORLD"
  , className := "TheWorld"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.moveRandomFromPileToHand .discard (fun _ => true) (some (if up then 7 else 5))) },
  { id := "WASTE_AWAY"
  , className := "WasteAway"
  , baseCost := -1
  , cardType := .status
  , rarity := .status
  , targetType := .none
  , maxUpgradeLevel := 0
  , inheritsEmptyOnPlay := true
  , onPlay := some emptyPlaySpec },
  { id := "WHEEL_OF_FORTUNE"
  , className := "WheelOfFortune"
  , baseCost := 0
  , cardType := .skill
  , rarity := .token
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up => EffectM.discardAllHandAndDraw (if up then 9 else 7)) }
]

def tokensCards : List CardDef :=
  tokensCardsChunk0 ++ (tokensCardsChunk1)

theorem knowledgeCards_inheritOnPlay :
    ["AMNESIA", "DISINTEGRATION", "MIND_ROT", "SLOTH", "WASTE_AWAY"].all (fun entry =>
      tokensCards.any fun card => card.id == entry && card.cardType == .status &&
        card.maxUpgradeLevel == 0 && card.inheritsEmptyOnPlay && card.onPlay.isSome) = true := by decide

end Sts2Model.Content
