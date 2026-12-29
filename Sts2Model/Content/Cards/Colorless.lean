/-
  Unified Colorless card definitions (66 cards, strictly sorted by `id`).
-/
import Sts2Model.Content.Types
import Sts2Model.Content.Cards.Hooks

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Command Sts2Model.Hook Sts2Model.Mechanics

def colorlessCardsChunk0 : List CardDef := [
  { id := "ALCHEMIZE"
  , className := "Alchemize"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (effSpec fun _ => EffectM.generateRandomPotionInCombat) },
  { id := "ANOINTED"
  , className := "Anointed"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (EffectM.moveRandomFromPileToHand .draw (·.rarity == .rare) none)) },
  { id := "AUTOMATION"
  , className := "Automation"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "AUTOMATION_POWER" .buff .counter .instanced false) (Dec.ofInt 1))) },
  { id := "BEACON_OF_HOPE"
  , className := "BeaconOfHope"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "BEACON_OF_HOPE_POWER" .buff .single .none false) (Dec.ofInt 1))) },
  { id := "BEAT_DOWN"
  , className := "BeatDown"
  , baseCost := 3
  , cardType := .skill
  , rarity := .rare
  , targetType := .randomEnemy
  , onPlay := some (effSpec fun up => EffectM.autoPlayRandomAttacksFromDiscard (if up then 4 else 3)) },
  { id := "BELIEVE_IN_YOU"
  , className := "BelieveInYou"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      EffectM.forChosenAlly fun pid cid =>
        EffectM.withCtx (fun ctx => { ctx with actorPid := some pid, actorCid := cid })
          (EffectM.gainEnergy (if up then 3 else 2))) },
  { id := "BOLAS"
  , className := "Bolas"
  , baseCost := 0
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 3
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => EffectM.attack .chosenTarget (Dec.ofInt (if up then 4 else 3)))
  , hooks := some (fun _ => returnCardIfPlayedLastTurn) },
  { id := "CALAMITY"
  , className := "Calamity"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "CALAMITY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "CATASTROPHE"
  , className := "Catastrophe"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up => EffectM.autoPlayRandomFromPile .draw (fun _ => true) (if up then 3 else 2)) },
  { id := "COORDINATE"
  , className := "Coordinate"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "COORDINATE_POWER" .buff .counter .none false) (Dec.ofInt 8))
      else (EffectM.applyPower .chosenTarget (mkGenPower "COORDINATE_POWER" .buff .counter .none false) (Dec.ofInt 5))) },
  { id := "DARK_SHACKLES"
  , className := "DarkShackles"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .chosenTarget (mkGenPower "DARK_SHACKLES_POWER" .debuff .counter .none false) (Dec.ofInt 15))
      else (EffectM.applyPower .chosenTarget (mkGenPower "DARK_SHACKLES_POWER" .debuff .counter .none false) (Dec.ofInt 9))) },
  { id := "DISCOVERY"
  , className := "Discovery"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (effSpec fun _ =>
      EffectM.chooseFromGeneratedPool .character .all 3 false true true) },
  { id := "DRAMATIC_ENTRANCE"
  , className := "DramaticEntrance"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .allEnemies
  , keywords := [.exhaust, .innate]
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .allEnemies (Dec.ofInt 15) 1)
      else (EffectM.attack .allEnemies (Dec.ofInt 11) 1)) },
  { id := "ENTROPY"
  , className := "Entropy"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.addKeyword .innate]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "ENTROPY_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "EQUILIBRIUM"
  , className := "Equilibrium"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 13
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 16)
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 13)
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "ETERNAL_ARMOR"
  , className := "EternalArmor"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 12))
      else (EffectM.applyPower .self (mkGenPower "PLATING_POWER" .buff .counter .none false) (Dec.ofInt 9))) },
  { id := "FASTEN"
  , className := "Fasten"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "FASTEN_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "FASTEN_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "FINESSE"
  , className := "Finesse"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , baseBlock := Dec.ofInt 4
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 7)
        let _ ← EffectM.draw 1)
      else (do
        EffectM.gainBlock .self (Dec.ofInt 4)
        let _ ← EffectM.draw 1)) },
  { id := "FISTICUFFS"
  , className := "Fisticuffs"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 7
  , gainsBlock := true
  , upgradeOps := some [.damage (Dec.ofInt 2)]
  , onPlay := some (attackFollowUpSpec 7 9 fun _ results => do
        if !(← EffectM.isCombatEndingM) then
          let b := results.foldl (fun t r => t + r.totalDamage + r.overkillDamage) 0
          EffectM.gainBlock .self (Dec.ofNat b)) },
  { id := "FLASH_OF_STEEL"
  , className := "FlashOfSteel"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 5
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 8) 1
        let _ ← EffectM.draw 1)
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 5) 1
        let _ ← EffectM.draw 1)) },
  { id := "GANG_UP"
  , className := "GangUp"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , onPlay := some (histSpec (fun _ _ => true) fun up =>
      do
        let hits ← EffectM.getPoweredHitsByTeammates
        let per := if up then 7 else 5
        EffectM.attack .chosenTarget (Dec.ofNat (5 + per * hits))) },
  { id := "GOLD_AXE"
  , className := "GoldAxe"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (historyAttackSpec .finishedPlays 0 1 0 1) },
  { id := "HAND_OF_GREED"
  , className := "HandOfGreed"
  , baseCost := 2
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 20
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      EffectM.fatalAttackForGold (Dec.ofInt (if up then 25 else 20)) (if up then 25 else 20)) },
  { id := "HIDDEN_GEM"
  , className := "HiddenGem"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.randomCardEffect .draw .replayEligible (.addReplay (if up then 3 else 2)) (some .attackSkillOrPower)) },
  { id := "HUDDLE_UP"
  , className := "HuddleUp"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allAllies
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      let n := if up then 3 else 2
      EffectM.forEachTeamPlayer true fun pid cid =>
          EffectM.withCtx (fun c => { c with actorPid := some pid, actorCid := cid }) (do let _ ← EffectM.draw n)) }
]

def colorlessCardsChunk1 : List CardDef := [
  { id := "IMPATIENCE"
  , className := "Impatience"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.drawIfNoAttacks 3)
      else (EffectM.drawIfNoAttacks 2)) },
  { id := "INTERCEPT"
  , className := "Intercept"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , baseBlock := Dec.ofInt 9
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 13)
        EffectM.applyPower .chosenTarget (mkGenPower "COVERED_POWER" .buff .single .instanced false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 9)
        EffectM.applyPower .chosenTarget (mkGenPower "COVERED_POWER" .buff .single .instanced false) (Dec.ofInt 1))) },
  { id := "JACKPOT"
  , className := "Jackpot"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 25
  , upgradeOps := some [.damage (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up => do
      EffectM.attackWithSourceDamage
      EffectM.generatePoolCards .character .zeroCanonicalEnergy 3 false up .none) },
  { id := "JACK_OF_ALL_TRADES"
  , className := "JackOfAllTrades"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.generatePoolCards .colorless (.excludeEntry "JACK_OF_ALL_TRADES")
        (if up then 2 else 1) true false .none) },
  { id := "KNOCKDOWN"
  , className := "Knockdown"
  , baseCost := 3
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.applyPower .chosenTarget (mkGenPower "KNOCKDOWN_POWER" .debuff .counter .instanced false) (Dec.ofInt 3))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .chosenTarget (mkGenPower "KNOCKDOWN_POWER" .debuff .counter .instanced false) (Dec.ofInt 2))) },
  { id := "LIFT"
  , className := "Lift"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .anyAlly
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .chosenTarget (Dec.ofInt 16))
      else (EffectM.gainBlock .chosenTarget (Dec.ofInt 11))) },
  { id := "MASTER_OF_STRATEGY"
  , className := "MasterOfStrategy"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        let _ ← EffectM.draw 4)
      else (do
        let _ ← EffectM.draw 3)) },
  { id := "MAYHEM"
  , className := "Mayhem"
  , baseCost := 2
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "MAYHEM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "MIMIC"
  , className := "Mimic"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .anyAlly
  , keywords := [.exhaust]
  , gainsBlock := true
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        let blk ← EffectM.getChosenBlock
        EffectM.gainBlock .self blk)) },
  { id := "MIND_BLAST"
  , className := "MindBlast"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , keywords := [.innate]
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (do
        let cnt ← EffectM.getPileCount .draw
        EffectM.attack .chosenTarget (Dec.ofNat cnt) 1)) },
  { id := "MY_SHINIES"
  , className := "MyShinies"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 2
  , upgradeOps := some [.damage (Dec.ofInt 1)]
  , onPlay := some (effSpec fun up => EffectM.attackHitsPerGold (Dec.ofInt (if up then 3 else 2)) 25 1) },
  { id := "NOSTALGIA"
  , className := "Nostalgia"
  , baseCost := 1
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "NOSTALGIA_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "OMNISLICE"
  , className := "Omnislice"
  , baseCost := 0
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 8
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up =>
      EffectM.attackWithReceiptSplash (Dec.ofNat (if up then 11 else 8))) },
  { id := "PANACHE"
  , className := "Panache"
  , baseCost := 0
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PANACHE_POWER" .buff .counter .instanced false) (Dec.ofInt 14))
      else (EffectM.applyPower .self (mkGenPower "PANACHE_POWER" .buff .counter .instanced false) (Dec.ofInt 10))) },
  { id := "PANIC_BUTTON"
  , className := "PanicButton"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , baseBlock := Dec.ofInt 30
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 10)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 40)
        EffectM.applyPower .self (mkGenPower "NO_BLOCK_POWER" .debuff .counter .none false) (Dec.ofInt 2))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 30)
        EffectM.applyPower .self (mkGenPower "NO_BLOCK_POWER" .debuff .counter .none false) (Dec.ofInt 2))) },
  { id := "PREP_TIME"
  , className := "PrepTime"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "PREP_TIME_POWER" .buff .counter .none false) (Dec.ofInt 6))
      else (EffectM.applyPower .self (mkGenPower "PREP_TIME_POWER" .buff .counter .none false) (Dec.ofInt 4))) },
  { id := "PRODUCTION"
  , className := "Production"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainEnergy 3)
      else (EffectM.gainEnergy 2)) },
  { id := "PROLONG"
  , className := "Prolong"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (EffectM.blockNextTurn .currentBlock)) },
  { id := "PROWESS"
  , className := "Prowess"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 2)
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 2))
      else (do
        EffectM.applyPower .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (Dec.ofInt 1)
        EffectM.applyPower .self (mkGenPower "DEXTERITY_POWER" .buff .counter .none true) (Dec.ofInt 1))) },
  { id := "PURITY"
  , className := "Purity"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.retain, .exhaust]
  , onPlay := some (effSpec fun up =>
      EffectM.exhaustUpToFromHand (if up then 5 else 3)) },
  { id := "RALLY"
  , className := "Rally"
  , baseCost := 2
  , cardType := .skill
  , rarity := .rare
  , targetType := .allAllies
  , baseBlock := Dec.ofInt 12
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 5)]
  , onPlay := some (effSpec fun up =>
      let n := if up then 17 else 12
      EffectM.forEachTeamPlayer true fun _pid cid =>
        EffectM.withCtx (fun c => { c with chosenTarget := some cid }) (EffectM.gainBlock .chosenTarget (Dec.ofNat n))) },
  { id := "REND"
  , className := "Rend"
  , baseCost := 1
  , cardType := .attack
  , rarity := .rare
  , targetType := .anyEnemy
  , onPlay := some (effSpec fun up =>
      do
        let c ← EffectM.getChosenNonTemporaryDebuffs
        let (b, per) := if up then (12, 8) else (10, 5)
        EffectM.attack .chosenTarget (Dec.ofNat (b + per * c))) },
  { id := "RESTLESSNESS"
  , className := "Restlessness"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.retain]
  , onPlay := some (effSpec fun up =>
      let n := if up then 3 else 2
      EffectM.drawAndGainEnergyIfHandEmpty n n) },
  { id := "ROLLING_BOULDER"
  , className := "RollingBoulder"
  , baseCost := 3
  , cardType := .power
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.applyPower .self (mkGenPower "ROLLING_BOULDER_POWER" .buff .counter .instanced false) (Dec.ofInt 10))
      else (EffectM.applyPower .self (mkGenPower "ROLLING_BOULDER_POWER" .buff .counter .instanced false) (Dec.ofInt 5))) },
  { id := "SALVO"
  , className := "Salvo"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 14) 1
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 10) 1
        EffectM.applyPower .self (mkGenPower "RETAIN_HAND_POWER" .buff .counter .none false) (Dec.ofInt 1))) }
]

def colorlessCardsChunk2 : List CardDef := [
  { id := "SCRAWL"
  , className := "Scrawl"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.addKeyword .retain]
  , onPlay := some (constSpec (do
        let n ← EffectM.getHandSpace
        let _ ← EffectM.draw n)) },
  { id := "SECRET_TECHNIQUE"
  , className := "SecretTechnique"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (findInDrawSpec (.ofType .skill)) },
  { id := "SECRET_WEAPON"
  , className := "SecretWeapon"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (findInDrawSpec (.ofType .attack)) },
  { id := "SEEKER_STRIKE"
  , className := "SeekerStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 9
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => do
      EffectM.attack .chosenTarget (Dec.ofInt (if up then 12 else 9))
      EffectM.chooseFromRandomInDrawToHand 3) },
  { id := "SHOCKWAVE"
  , className := "Shockwave"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .allEnemies
  , keywords := [.exhaust]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 5)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 5))
      else (do
        EffectM.applyPower .allEnemies (mkGenPower "WEAK_POWER" .debuff .counter .none false) (Dec.ofInt 3)
        EffectM.applyPower .allEnemies (mkGenPower "VULNERABLE_POWER" .debuff .counter .none false) (Dec.ofInt 3))) },
  { id := "SPLASH"
  , className := "Splash"
  , baseCost := 1
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.chooseFromGeneratedPool .otherCharacters (.cardType .attack) 3 up true true) },
  { id := "STRATAGEM"
  , className := "Stratagem"
  , baseCost := 1
  , cardType := .power
  , rarity := .uncommon
  , targetType := .self
  , upgradeOps := some [.energy (-1)]
  , onPlay := some (constSpec (EffectM.applyPower .self (mkGenPower "STRATAGEM_POWER" .buff .counter .none false) (Dec.ofInt 1))) },
  { id := "TAG_TEAM"
  , className := "TagTeam"
  , baseCost := 2
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.attack .chosenTarget (Dec.ofInt 15) 1
        EffectM.applyPower .chosenTarget (mkGenPower "TAG_TEAM_POWER" .debuff .counter .instanced false) (Dec.ofInt 1))
      else (do
        EffectM.attack .chosenTarget (Dec.ofInt 11) 1
        EffectM.applyPower .chosenTarget (mkGenPower "TAG_TEAM_POWER" .debuff .counter .instanced false) (Dec.ofInt 1))) },
  { id := "THE_BALL"
  , className := "TheBall"
  , growthOnDowngrade := .damage
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 10
  , onPlay := some (effSpec fun up => do
      EffectM.attackWithSourceDamage
      EffectM.addCombatDamageToSource (Dec.ofNat (if up then 15 else 10)) false)
  , hooks := some (fun _ => theBallBehavior) },
  { id := "THE_BOMB"
  , className := "TheBomb"
  , baseCost := 2
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , onPlay := some (effSpec fun up =>
      EffectM.applyPowerAndPatch .self (mkGenPower "THE_BOMB_POWER" .buff .counter .instanced false)
        (Dec.ofInt 3) fun _ => [(InternalKey.theBombDamage, some (.int (if up then 50 else 40)))]) },
  { id := "THE_GAMBIT"
  , className := "TheGambit"
  , baseCost := 0
  , cardType := .skill
  , rarity := .rare
  , targetType := .self
  , baseBlock := Dec.ofInt 50
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 25)]
  , onPlay := some (effSpec fun up =>
      if up then (do
        EffectM.gainBlock .self (Dec.ofInt 75)
        EffectM.applyPower .self (mkGenPower "THE_GAMBIT_POWER" .debuff .single .none false) (Dec.ofInt 1))
      else (do
        EffectM.gainBlock .self (Dec.ofInt 50)
        EffectM.applyPower .self (mkGenPower "THE_GAMBIT_POWER" .debuff .single .none false) (Dec.ofInt 1))) },
  { id := "THINKING_AHEAD"
  , className := "ThinkingAhead"
  , baseCost := 0
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , keywords := [.exhaust]
  , upgradeOps := some [.removeKeyword .exhaust]
  , onPlay := some (constSpec (do
        let _ ← EffectM.draw 2
        EffectM.moveFromCombatPile .hand .draw .all true)) },
  { id := "THRUMMING_HATCHET"
  , className := "ThrummingHatchet"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , baseDamage := Dec.ofInt 11
  , upgradeOps := some [.damage (Dec.ofInt 3)]
  , onPlay := some (effSpec fun up => EffectM.attack .chosenTarget (Dec.ofInt (if up then 14 else 11)))
  , hooks := some (fun _ => returnCardIfPlayedLastTurn) },
  { id := "ULTIMATE_DEFEND"
  , className := "UltimateDefend"
  , baseCost := 1
  , cardType := .skill
  , rarity := .uncommon
  , targetType := .self
  , tags := [.defend]
  , baseBlock := Dec.ofInt 11
  , gainsBlock := true
  , upgradeOps := some [.block (Dec.ofInt 4)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.gainBlock .self (Dec.ofInt 15))
      else (EffectM.gainBlock .self (Dec.ofInt 11))) },
  { id := "ULTIMATE_STRIKE"
  , className := "UltimateStrike"
  , baseCost := 1
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .anyEnemy
  , tags := [.strike]
  , baseDamage := Dec.ofInt 14
  , upgradeOps := some [.damage (Dec.ofInt 6)]
  , onPlay := some (effSpec fun up =>
      if up then (EffectM.attack .chosenTarget (Dec.ofInt 20) 1)
      else (EffectM.attack .chosenTarget (Dec.ofInt 14) 1)) },
  { id := "VOLLEY"
  , className := "Volley"
  , baseCost := 0
  , costsX := true
  , cardType := .attack
  , rarity := .uncommon
  , targetType := .randomEnemy
  , baseDamage := Dec.ofInt 10
  , upgradeOps := some [.damage (Dec.ofInt 4)]
  , onPlay := some (energyXAttack .randomEnemy 10 14) }
]

def colorlessCards : List CardDef :=
  colorlessCardsChunk0 ++ (colorlessCardsChunk1 ++ (colorlessCardsChunk2))

end Sts2Model.Content
