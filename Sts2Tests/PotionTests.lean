/-
  Comprehensive executable tests covering all 27 newly modeled potions (`68/68`),
  resumable potion `awaitChoice`, `AMBERGRIS` + `EXTRA_TURN_POWER`, `ENTROPIC_BREW`
  out-of-combat pool + RNG, and `FAIRY_IN_A_BOTTLE` death prevention.
-/
import Sts2Model.Content.Registry
import Sts2Model.Replay.Timeline
import Sts2Tests.Fixtures.BattleFixture
import Sts2Model.Replay.TraceCodec.Encode
import Sts2Model.Replay.TraceCodec.Decode

namespace Sts2Tests.PotionTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Multiplayer
open Sts2Model.Replay
open Sts2Model.Run

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId)
    (upgraded : Bool := false) : CardInstance :=
  let base := (instantiateCard entry pid id).getD default
  if upgraded then (vanillaUpgradeCard base).toOption.getD base else base

private def mkPot (entry : String) : Option PotionInstance :=
  some { modelId := ModelId.mkPotion entry }

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 6) (stars : Nat := 3)
    (hand : List CardInstance := []) (draw : List CardInstance := [])
    (discard : List CardInstance := []) (exhaust : List CardInstance := [])
    (potions : List (Option PotionInstance) := [none, none, none])
    (relics : List RelicInstance := [])
    (ncgSeed : Option UInt64 := some 3333) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy
  , baseOrbSlots := if charEntry == "DEFECT" then 3 else 0
  , relics := relics
  , potions := potions
  , nonCombatGenerationRng := ncgSeed.map (fun s => Rng.ofSeed s)
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , stars := stars
      , turnNumber := 1
      , phase := .play
      , piles := { hand, draw, discard, exhaust }
      , orbQueue := { capacity := if charEntry == "DEFECT" then 3 else 0 } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (charEntry : String := "IRONCLAD")
    (hp : Nat := 70) (maxHp : Nat := 70) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkCharacter charEntry
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := maxHp
  , block := blk
  , powers := powers }

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkMonster "BIG_DUMMY"
  , side := .enemy
  , currentHp := hp
  , maxHp := max hp 80
  , block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }
  , powers := powers }

open Sts2Tests.BattleFixture (mkState)

private def playerPiles (cs : CombatState) (pid : PlayerId) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

private def findCreature (cs : CombatState) (cid : CreatureId) : Creature :=
  (cs.findCreature cid).getD default

private def checkInventoryComplete : Bool :=
  let knownIds : List String :=
    [ "AMBERGRIS", "ASHWATER", "ATTACK_POTION", "BEETLE_JUICE", "BLESSING_OF_THE_FORGE"
    , "BLOCK_POTION", "BLOOD_POTION", "BONE_BREW", "BOTTLED_POTENTIAL", "BOTTLED_SONG"
    , "CLARITY", "COLORLESS_POTION", "COSMIC_CONCOCTION", "CRYSTALLINE_EUPHORIA", "CUNNING_POTION"
    , "CURE_ALL", "DEPRECATED_POTION", "DEXTERITY_POTION", "DISTILLED_CHAOS", "DROPLET_OF_PRECOGNITION"
    , "DUPLICATOR", "ENERGY_POTION", "ENTROPIC_BREW", "ESSENCE_OF_DARKNESS", "EXPLOSIVE_AMPOULE"
    , "FAIRY_IN_A_BOTTLE", "FIRE_POTION", "FLEX_POTION", "FOCUS_POTION", "FORTIFIER"
    , "FOUL_POTION", "FRUIT_JUICE", "FYSH_OIL", "GAMBLERS_BREW", "GHOST_IN_A_JAR"
    , "GIGANTIFICATION_POTION", "GLOWWATER_POTION", "HEART_OF_IRON", "KINGS_COURAGE", "LIQUID_BRONZE"
    , "LIQUID_MEMORIES", "LUCKY_TONIC", "MAZALETHS_GIFT", "OROBIC_ACID", "POISON_POTION"
    , "POTION_OF_BINDING", "POTION_OF_CAPACITY", "POTION_OF_DOOM", "POTION_SHAPED_ROCK", "POT_OF_GHOULS"
    , "POWDERED_DEMISE", "POWER_POTION", "PRECISION_POTION", "RADIANT_TINCTURE", "REGEN_POTION"
    , "SHACKLING_POTION", "SHIP_IN_A_BOTTLE", "SKILL_POTION", "SNECKO_OIL", "SOLDIERS_STEW"
    , "SPEED_POTION", "STABLE_SERUM", "STAR_POTION", "STRENGTH_POTION", "SWIFT_POTION"
    , "TOUCH_OF_INSANITY", "VULNERABLE_POTION", "WEAK_POTION" ]
  allPotionDefs.length == 68 &&
    knownIds.length == 68 &&
    knownIds.all (fun id => (vanillaEffectEnv.potionEffect (ModelId.mkPotion id)).isSome)

private def checkGeneratedChoicePotions : Bool :=
  let reg := vanillaBehaviorRegistry default
  -- 1. ATTACK_POTION, SKILL_POTION, POWER_POTION, COLORLESS_POTION (including co-op creator & skip)
  let p1 := mkPlayer 1 101 "SILENT" 6 0 [] [] [] []
    [mkPot "ATTACK_POTION", mkPot "SKILL_POTION", mkPot "POWER_POTION"]
    [{ modelId := ModelId.mkRelic "REPTILE_TRINKET" }]
  let p2 := mkPlayer 2 102 "IRONCLAD" 6 0 [] [] [] []
    [mkPot "COLORLESS_POTION", none, none]
  let cs0 := mkState 7777 [p1, p2] [mkAlly 101 1 "SILENT", mkAlly 102 2 "IRONCLAD"] [mkEnemy 200]
  -- Throw ATTACK_POTION onto ally P2: P2 chooses, P1 is recorded as creator & gets REPTILE_TRINKET_POWER!
  let rAtk := execUsePotionResumable vanillaEffectEnv cs0 1 0 (some 102)
  let atkOk := match rAtk.pending with
    | some p =>
        p.actionOwner == 1 && p.chooser == 2 &&
        match p.action, resumeCardPlay vanillaEffectEnv rAtk.combat p 0 [(2, p.choiceId, .index 1)] rAtk.sync with
        | .chooseOfferedCard offered true true, .ok res =>
            offered.length == 3 &&
            offered.all (fun c => c.cardType == .attack && c.ownerId == 2) &&
            (playerPiles res.combat 2).hand.length == 1 &&
            (playerPiles res.combat 2).hand.all (fun c => effectiveEnergyCost res.combat reg c == 0) &&
            res.history.any (fun
              | .cardGenerated _ _ owner _ creator => owner == 2 && creator == some 1
              | _ => false) &&
            (findCreature res.combat 101).getPowerAmount (ModelId.mkPower "REPTILE_TRINKET_POWER") == 3
        | _, _ => false
    | none => false
  -- Skip SKILL_POTION cleanly
  let rSkill := execUsePotionResumable vanillaEffectEnv cs0 1 1 none
  let skillOk := match rSkill.pending with
    | some p => match p.action, resumeCardPlay vanillaEffectEnv rSkill.combat p 0 [(1, p.choiceId, .skipped)] rSkill.sync with
        | .chooseOfferedCard offered true true, .ok res =>
            offered.all (·.cardType == .skill) && (playerPiles res.combat 1).hand.isEmpty &&
            res.history.any (fun | .potionUsed .. => true | _ => false)
        | _, _ => false
    | none => false
  -- POWER_POTION & COLORLESS_POTION
  let rPow := execUsePotionResumable vanillaEffectEnv cs0 1 2 none
  let powOk := match rPow.pending with
    | some p => match p.action, resumeCardPlay vanillaEffectEnv rPow.combat p 0 [(1, p.choiceId, .index 0)] rPow.sync with
        | .chooseOfferedCard offered true true, .ok res =>
            offered.all (·.cardType == .power) && (playerPiles res.combat 1).hand.length == 1
        | _, _ => false
    | none => false
  let rCol := execUsePotionResumable vanillaEffectEnv cs0 2 0 none
  let colOk := match rCol.pending with
    | some p => match p.action, resumeCardPlay vanillaEffectEnv rCol.combat p 0 [(2, p.choiceId, .index 0)] rCol.sync with
        | .chooseOfferedCard offered true true, .ok res =>
            offered.all (fun c => colorlessPoolCardIds.contains c.modelId.entry) &&
            (playerPiles res.combat 2).hand.length == 1 &&
            (playerPiles res.combat 2).hand.all (fun c => effectiveEnergyCost res.combat reg c == 0)
        | _, _ => false
    | none => false
  let rNoRng := execUsePotionResumable vanillaEffectEnv { cs0 with combatCardGenerationRng := none } 1 0 none
  atkOk && skillOk && powOk && colOk && rNoRng.error.isSome

private def checkHandAndPileChoicePotions : Bool :=
  let reg := vanillaBehaviorRegistry default
  -- 1. ASHWATER: 0..N hand exhaust
  let h0 := mkCard! "STRIKE_IRONCLAD" 1 10
  let h1 := mkCard! "DEFEND_IRONCLAD" 1 11
  let h2 := mkCard! "BASH" 1 12
  let csAsh := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 [h0, h1, h2] [] [] [] [mkPot "ASHWATER", mkPot "GAMBLERS_BREW", mkPot "TOUCH_OF_INSANITY"]]
    [mkAlly 101] [mkEnemy 200]
  let rAsh := execUsePotionResumable vanillaEffectEnv csAsh 1 0 none
  let ashOk := match rAsh.pending with
    | some p =>
        !p.automatic &&
        match resumeCardPlay vanillaEffectEnv rAsh.combat p 0 [(1, p.choiceId, .cards [10, 12])] rAsh.sync with
        | .ok res => (playerPiles res.combat 1).hand.map (·.instanceId) == [11] &&
            (playerPiles res.combat 1).exhaust.map (·.instanceId) == [10, 12]
        | .error _ => false
    | none => false

  -- 2. GAMBLERS_BREW: discard chosen hand cards, draw N, THEN auto-play Sly discarded card!
  let slyStrike := { mkCard! "STRIKE_SILENT" 1 20 with singleTurnSly := true }
  let norm := mkCard! "DEFEND_SILENT" 1 21
  let dr0 := mkCard! "NEUTRALIZE" 1 22
  let csGam := mkState 7777 [mkPlayer 1 101 "SILENT" 3 0 [slyStrike, norm] [dr0] [] [] [mkPot "GAMBLERS_BREW"]]
    [mkAlly 101 1 "SILENT"] [mkEnemy 200 50]
  let rGam := execUsePotionResumable vanillaEffectEnv csGam 1 0 none
  let gamOk := match rGam.pending with
    | some p => match resumeCardPlay vanillaEffectEnv rGam.combat p 0 [(1, p.choiceId, .cards [20])] rGam.sync with
        | .ok res =>
            (playerPiles res.combat 1).hand.map (·.instanceId) == [21, 22] &&
            (findCreature res.combat 200).currentHp == 44
        | .error _ => false
    | none => false

  -- 3. DROPLET_OF_PRECOGNITION & LIQUID_MEMORIES
  let d0 := mkCard! "BASH" 1 30
  let d1 := mkCard! "DEFEND_IRONCLAD" 1 31
  let disc0 := mkCard! "DEMON_FORM" 1 32 -- cost 3
  let csPile := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 [] [d0, d1] [disc0] [] [mkPot "DROPLET_OF_PRECOGNITION", mkPot "LIQUID_MEMORIES"]]
    [mkAlly 101] [mkEnemy 200]
  let rDrop := execUsePotionResumable vanillaEffectEnv csPile 1 0 none
  let dropOk := match rDrop.pending with
    | some p => match resumeCardPlay vanillaEffectEnv rDrop.combat p 0 [(1, p.choiceId, .cards [30])] rDrop.sync with
        | .ok res => (playerPiles res.combat 1).hand.map (·.instanceId) == [30] &&
            (playerPiles res.combat 1).draw.map (·.instanceId) == [31]
        | .error _ => false
    | none => false
  let rMemAuto := execUsePotionResumable vanillaEffectEnv csPile 1 1 none
  let rMem := execUsePotionResumable vanillaEffectEnv csPile 1 1 none (deferAutomatic := true)
  let memOk :=
    rMemAuto.pending.isNone &&
    (playerPiles rMemAuto.combat 1).hand.map (fun c => (c.instanceId, effectiveEnergyCost rMemAuto.combat reg c)) == [(32, 0)] &&
    match rMem.pending with
    | some p => match p.action, resumeCardPlay vanillaEffectEnv rMem.combat p 0 [] rMem.sync with
        | .moveFromPile .discard .hand .all false, .ok res =>
            p.automatic && (playerPiles res.combat 1).hand.length == 1 &&
            (playerPiles res.combat 1).hand.all (fun c => c.instanceId == 32 && effectiveEnergyCost res.combat reg c == 0)
        | _, _ => false
    | none => false

  -- 4. TOUCH_OF_INSANITY: filters `.costsEnergyOrStars` (excludes 0-cost, accepts star card) & persists across turns
  let zeroC := mkCard! "NEUTRALIZE" 1 40
  let starC := mkCard! "CONQUEROR" 1 41 -- costs 1 energy & 1 star (baseCost=1, baseStarCost=0) or SEVEN_STARS (2,2)
  let starOnly := { mkCard! "SEVEN_STARS" 1 42 with energyCost := CardEnergyCost.mkCanonical 0 }
  let csTouch := mkState 7777 [mkPlayer 1 101 "REGENT" 6 3 [zeroC, starOnly, starC] [] [] [] [mkPot "TOUCH_OF_INSANITY"]]
    [mkAlly 101 1 "REGENT"] [mkEnemy 200]
  let rTouch := execUsePotionResumable vanillaEffectEnv csTouch 1 0 none
  let touchOk := match rTouch.pending with
    | some p =>
        !p.candidates.contains 40 && p.candidates.contains 42 && p.candidates.contains 41 &&
        match resumeCardPlay vanillaEffectEnv rTouch.combat p 0 [(1, p.choiceId, .cards [42])] rTouch.sync with
        | .ok res =>
            (playerPiles res.combat 1).hand.find? (·.instanceId == 42) |>.any fun c =>
              effectiveEnergyCost res.combat reg c == 0 &&
              (res.combat.findPlayer 1 |>.bind (·.combatState)).any (fun pcs => effectiveStarCost res.combat reg pcs c == 0) &&
              effectiveStarCost res.combat reg { stars := 3 } c.endOfTurnCleanup == 0
        | .error _ => false
    | none => false

  ashOk && gamOk && dropOk && memOk && touchOk

/-- Ashwater.cs:23–32: selecting zero cards is a decision, not an absent answer. -/
private def synchronousPotion : Except String Bool := do
  let hand := [mkCard! "STRIKE_IRONCLAD" 1 10, mkCard! "DEFEND_IRONCLAD" 1 11]
  let player := mkPlayer 1 101 "IRONCLAD" 3 0 hand [] [] [] [mkPot "ASHWATER", mkPot "POWER_POTION"]
  let cs := mkState 7777 [player] [mkAlly 101] [mkEnemy 200]
  let (sync, _) := PlayerChoiceSynchronizer.reserveChoiceId {} 1
  let run := fun answers => execUsePotionHeadless vanillaEffectEnv cs 1 0 none 0 answers sync
  let .error absent := run [] | return false
  let .error wrong := run [(1, 1, .cards [11,11])] | return false
  let empty ← run [(1, 1, .cards [])]
  let answer : ChoiceStream := [(1, 1, .cards [11])]
  let direct ← run answer
  let paused := execUsePotionResumable vanillaEffectEnv cs 1 0 none (sync := sync)
  let some p := paused.pending | return false
  let resumed ← resumeCardPlay vanillaEffectEnv paused.combat p 0 answer paused.sync
  let .error rng := execUsePotionHeadless vanillaEffectEnv { cs with combatCardGenerationRng := none } 1 1 none
    | return false
  return absent == "missing card choice for player 1, choice 1" &&
    wrong == "invalid card choice for player 1, choice 1" && rng == "missing combatCardGenerationRng" &&
    (playerPiles empty.combat 1).hand == hand && empty.sync.recordedChoices == [(1,1,.cards [])] &&
    empty.history.any (fun | .potionUsed .. => true | _ => false) &&
    (empty.combat.findPlayer 1).any (·.potions == [none, mkPot "POWER_POTION"]) &&
    (playerPiles direct.combat 1).exhaust.map (·.instanceId) == [11] &&
    direct.stream.isEmpty && direct.combat == resumed.combat && direct.sync == resumed.sync &&
    direct.history == paused.history ++ resumed.history

private def checkDirectAndCharacterPotions : Bool := Id.run do
  let reg := vanillaBehaviorRegistry default
  -- 1. BLESSING_OF_THE_FORGE: upgrades hand cards
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 10
  let s2 := mkCard! "BASH" 1 11
  let d1 := mkCard! "DEFEND_IRONCLAD" 1 12
  let csForge := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 [s1, s2] [d1] [] [] [mkPot "BLESSING_OF_THE_FORGE"]]
    [mkAlly 101] [mkEnemy 200]
  let .ok { combat := afterForge, .. } := execUsePotionHeadless vanillaEffectEnv csForge 1 0 none | return false
  let forgeOk := (playerPiles afterForge 1).hand.all (·.upgradeLevel == 1) &&
    (playerPiles afterForge 1).draw.all (·.upgradeLevel == 0)

  -- 2. BOTTLED_POTENTIAL: hand -> draw -> shuffle -> draw 5
  let hand6 := (List.range 6).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (20 + i)
  let csPot := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 hand6 [] [] [] [mkPot "BOTTLED_POTENTIAL"]]
    [mkAlly 101] [mkEnemy 200]
  let .ok { combat := afterPot, .. } := execUsePotionHeadless vanillaEffectEnv csPot 1 0 none | return false
  let potOk := (playerPiles afterPot 1).hand.length == 5 &&
    (playerPiles afterPot 1).draw.length == 1 &&
    (afterPot.shuffleRng.map (·.counter)).getD 0 > (csPot.shuffleRng.map (·.counter)).getD 0

  -- 3. DISTILLED_CHAOS: auto-plays top 3 cards from draw pile
  let dr3 := [mkCard! "STRIKE_IRONCLAD" 1 30, mkCard! "DEFEND_IRONCLAD" 1 31, mkCard! "STRIKE_IRONCLAD" 1 32]
  let csChaos := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 3 0 [] dr3 [] [] [mkPot "DISTILLED_CHAOS"]]
    [mkAlly 101] [mkEnemy 200 80]
  let .ok { combat := afterChaos, .. } := execUsePotionHeadless vanillaEffectEnv csChaos 1 0 none | return false
  let chaosOk := (findCreature afterChaos 200).currentHp == 68 &&
    (findCreature afterChaos 101).block == 5 &&
    (playerPiles afterChaos 1).discard.length == 3

  -- 4. GLOWWATER_POTION: exhausts hand and draws 10
  let glHand := (List.range 2).map fun i => mkCard! "STRIKE_IRONCLAD" 1 (40 + i)
  let glDraw := (List.range 12).map fun i => mkCard! "DEFEND_IRONCLAD" 1 (50 + i)
  let csGlow := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 glHand glDraw [] [] [mkPot "GLOWWATER_POTION"]]
    [mkAlly 101] [mkEnemy 200]
  let .ok { combat := afterGlow, .. } := execUsePotionHeadless vanillaEffectEnv csGlow 1 0 none | return false
  let glowOk := (playerPiles afterGlow 1).exhaust.length == 2 &&
    (playerPiles afterGlow 1).hand.length == 10 && (playerPiles afterGlow 1).draw.length == 2

  -- 5. FORTIFIER (unpowered block x3 even with Dexterity), POTION_SHAPED_ROCK (15 dmg), FOUL_POTION (all non-pets 12 dmg), DEPRECATED_POTION
  let p1Combat := mkPlayer 1 101 "NECROBINDER" 6 0 [] [] [] []
    [mkPot "FORTIFIER", mkPot "POTION_SHAPED_ROCK", mkPot "FOUL_POTION"]
  let p1Dep := mkPlayer 1 101 "IRONCLAD" 6 0 [] [] [] [] [mkPot "DEPRECATED_POTION"]
  let osty : Creature :=
    { id := 150, modelId := ModelId.mkMonster "OSTY", side := .player, petOwnerId := some 1
    , currentHp := 20, maxHp := 20 }
  let csFoul := mkState 7777 [p1Combat]
    [mkAlly 101 1 "NECROBINDER" 70 70 10 [mkDexterityPower 5 101], osty] [mkEnemy 200 80]
  let .ok fort := execUsePotionHeadless vanillaEffectEnv csFoul 1 0 (some 101) | return false
  let .ok rock := execUsePotionHeadless vanillaEffectEnv fort.combat 1 1 (some 200) | return false
  let .ok { combat := afterFoul, .. } := execUsePotionHeadless vanillaEffectEnv rock.combat 1 2 none | return false
  let .ok dep := execUsePotionHeadless vanillaEffectEnv (mkState 7777 [p1Dep] [mkAlly 101] [mkEnemy 200])
    1 0 (some 200) | return false
  let directOk := (findCreature fort.combat 101).block == 30 &&
    (findCreature rock.combat 200).currentHp == 65 &&
    (findCreature afterFoul 101).block == 18 && (findCreature afterFoul 101).currentHp == 70 &&
    (findCreature afterFoul 150).currentHp == 20 && (findCreature afterFoul 200).currentHp == 53 &&
    (dep.combat.findPlayer 1).any (·.potions == [none])

  -- 6. OROBIC_ACID, BOTTLED_SONG, COSMIC_CONCOCTION, CRYSTALLINE_EUPHORIA, POT_OF_GHOULS, POTION_OF_CAPACITY, ESSENCE_OF_DARKNESS
  let csChars := mkState 7777
    [mkPlayer 1 101 "DEFECT" 6 0 [mkCard! "STRIKE_DEFECT" 1 70, mkCard! "ZAP" 1 71] [] [] []
      [mkPot "OROBIC_ACID", mkPot "BOTTLED_SONG", mkPot "COSMIC_CONCOCTION"]]
    [mkAlly 101 1 "DEFECT"] [mkEnemy 200]
  let .ok { combat := afterOrob, .. } := execUsePotionHeadless vanillaEffectEnv csChars 1 0 none | return false
  let orobCards := (playerPiles afterOrob 1).hand.drop 2
  let orobOk := orobCards.length == 3 &&
    (orobCards.map (·.cardType)) == [.attack, .skill, .power] &&
    orobCards.all (fun c => effectiveEnergyCost afterOrob reg c == 0 && defectPoolCardIds.contains c.modelId.entry)

  let .ok { combat := afterSong, .. } := execUsePotionHeadless vanillaEffectEnv csChars 1 1 none | return false
  let songCards := (playerPiles afterSong 1).hand.drop 2
  let songOk := songCards.length == 3 &&
    ((songCards.zip [CardTag.wah, CardTag.cho, CardTag.ki]).all (fun (c, tag) =>
      c.hasTag tag && effectiveEnergyCost afterSong reg c == 0 && foolPoolCardIds.contains c.modelId.entry))

  let .ok { combat := afterCosm, .. } := execUsePotionHeadless vanillaEffectEnv csChars 1 2 none | return false
  let cosmCards := (playerPiles afterCosm 1).hand.drop 2
  let cosmOk := cosmCards.length == 3 &&
    cosmCards.all (fun c => c.upgradeLevel == 1 && colorlessPoolCardIds.contains c.modelId.entry)

  let csFool := mkState 7777
    [mkPlayer 1 101 "FOOL" 6 0 [mkCard! "JEST" 1 80] [] [] [] [mkPot "CRYSTALLINE_EUPHORIA", mkPot "POT_OF_GHOULS"]]
    [mkAlly 101 1 "FOOL"] [mkEnemy 200]
  let .ok { combat := afterCrys, .. } := execUsePotionHeadless vanillaEffectEnv csFool 1 0 none | return false
  let crysHand := (playerPiles afterCrys 1).hand.drop 1
  let crysOk := (playerPiles afterCrys 1).hand.length == 10 &&
    (crysHand.take 3).all (·.modelId == ModelId.mkCard "JOY") &&
    (crysHand.drop 3).all (·.modelId == ModelId.mkCard "SADNESS")

  let .ok { combat := afterGhouls, .. } := execUsePotionHeadless vanillaEffectEnv csFool 1 1 none | return false
  let ghoulsOk :=
    ((playerPiles afterGhouls 1).hand.drop 1).map (·.modelId) == [ModelId.mkCard "SOUL", ModelId.mkCard "SOUL"]

  let csOrb := mkState 7777
    [mkPlayer 1 101 "DEFECT" 6 0 [] [] [] [] [mkPot "POTION_OF_CAPACITY", mkPot "ESSENCE_OF_DARKNESS"]]
    [mkAlly 101 1 "DEFECT"] [mkEnemy 200]
  let .ok cap := execUsePotionHeadless vanillaEffectEnv csOrb 1 0 none | return false
  let .ok dark := execUsePotionHeadless vanillaEffectEnv cap.combat 1 1 none | return false
  let orbQ := (dark.combat.findPlayer 1 |>.bind (·.combatState)).map (·.orbQueue)
  let orbOk := orbQ.any (fun q => q.capacity == 5 && q.orbs.length == 5 && q.orbs.all (·.kind == .dark))

  return forgeOk && potOk && chaosOk && glowOk && directOk && orobOk && songOk && cosmOk && crysOk && ghoulsOk && orbOk

private def checkAmbergrisExtraTurnAndEntropicBrew : Bool := Id.run do
  let regAt := vanillaBehaviorRegistry
  -- 1. AMBERGRIS: heals 50% maxHp, applies EXTRA_TURN_POWER (1), keeps player turn on endPlayerTurnPhaseTwo, decrements power!
  let csAmb := mkState 7777 [mkPlayer 1 101 "SILENT" 6 0 [] [] [] [] [mkPot "AMBERGRIS"]]
    [mkAlly 101 1 "SILENT" 20 80] [mkEnemy 200]
  let .ok { combat := afterAmb, .. } := execUsePotionHeadless vanillaEffectEnv csAmb 1 0 (some 101) | return false
  let afterTurn1 := endPlayerTurnPhaseTwo afterAmb (regAt afterAmb)
  let extraOk := match afterTurn1 with
    | .ok (csNext, .ongoing) =>
        let afterTurn2 := endPlayerTurnPhaseTwo csNext (regAt csNext)
        (findCreature afterAmb 101).currentHp == 60 &&
        (findCreature afterAmb 101).getPowerAmount (ModelId.mkPower "EXTRA_TURN_POWER") == 1 &&
        csNext.currentSide == .player && csNext.roundNumber == 1 &&
        (csNext.findPlayer 1 |>.bind (·.combatState)).any (·.turnNumber == 2) &&
        !(findCreature csNext 101).hasPower (ModelId.mkPower "EXTRA_TURN_POWER") &&
        match afterTurn2 with
        | .ok (csEnemy, .ongoing) => csEnemy.currentSide == .enemy
        | _ => false
    | _ => false

  -- 2. ENTROPIC_BREW: fills open slots using nonCombatGenerationRng + vanillaOutOfCombatPotionPool; Sozu stops early; missing RNG fails; WirePlayer roundtrips RNG
  let csEnt := mkState 7777 [mkPlayer 1 101 "SILENT" 6 0 [] [] [] [] [mkPot "ENTROPIC_BREW", none, none]]
    [mkAlly 101 1 "SILENT"] [mkEnemy 200]
  let rEnt := execUsePotionResumable vanillaEffectEnv csEnt 1 0 none
  let filledOk := rEnt.accepted && rEnt.error.isNone &&
    (rEnt.combat.findPlayer 1).any fun p =>
      p.potions.all Option.isSome &&
      p.potions.all (fun opt => opt.any fun q => (vanillaEffectEnv.potionEffect q.modelId).isSome) &&
      p.nonCombatGenerationRng.any (fun r => r.counter > 0)
  let rMissingNcg := execUsePotionResumable vanillaEffectEnv
    (csEnt.updatePlayer 1 fun p => { p with nonCombatGenerationRng := none }) 1 0 none
  let sozuEnv : EffectEnv :=
    { vanillaEffectEnv with behaviorReg := fun cs mid =>
        if mid == ModelId.mkRelic "SOZU" then
          { vanillaBehaviorRegistry cs mid with shouldProcurePotion := fun ctx _ _ p => ctx.playerId != some p.playerId }
        else vanillaBehaviorRegistry cs mid }
  let csSozu := csEnt.updatePlayer 1 fun p => { p with relics := [{ modelId := ModelId.mkRelic "SOZU" }] }
  let rSozu := execUsePotionResumable sozuEnv csSozu 1 0 none
  let sozuOk := rSozu.accepted && rSozu.error.isNone &&
    (rSozu.combat.findPlayer 1).any fun p =>
      p.potions == [none, none, none] && p.nonCombatGenerationRng.any (·.counter > 0)
  let pWire := encodePlayer (mkPlayer 1 101 "SILENT" 6 0 [] [] [] [] [none] [] (some 4242))
  let wireOk := match decodePlayer pWire with
    | .ok decP => decP.nonCombatGenerationRng.any (·.state == (Rng.ofSeed 4242).state)
    | .error _ => false
  -- Out-of-combat pool contains FRUIT_JUICE/REGEN_POTION while combat pool excludes them
  let oocPool := vanillaOutOfCombatPotionPool (mkPlayer 1 101 "IRONCLAD")
  let poolOk := oocPool.any (·.1 == "FRUIT_JUICE") && oocPool.any (·.1 == "REGEN_POTION")

  return extraOk && filledOk && rMissingNcg.error.isSome && sozuOk && wireOk && poolOk

private def checkFairyInABottle : Bool :=
  let regAt := vanillaBehaviorRegistry
  -- 1. Cannot be manually used (Usage.Automatic)
  let p1Fairy := mkPlayer 1 101 "IRONCLAD" 6 0 [] [] [] []
    [mkPot "FAIRY_IN_A_BOTTLE", mkPot "FAIRY_IN_A_BOTTLE", none]
    [{ modelId := ModelId.mkRelic "REPTILE_TRINKET" }]
  let p2Ally := mkPlayer 2 102 "SILENT" 6 0 [] [] [] [] [none, none, none]
  let cs0 := mkState 7777 [p1Fairy, p2Ally] [mkAlly 101 1 "IRONCLAD" 10 70, mkAlly 102 2 "SILENT" 10 60] [mkEnemy 200]
  let rManual := execUsePotionResumable vanillaEffectEnv cs0 1 0 (some 101)
  let manual := execUsePotionHeadless vanillaEffectEnv cs0 1 0 (some 101)

  -- 2. Lethal hit triggers slot 0 first -> heals floor(70 * 0.30) = 21, consumes slot 0, keeps slot 1, triggers REPTILE_TRINKET
  let (csAfterHit1, _) := damageSingleTarget cs0 (regAt cs0) 101 (Dec.ofInt 25) DamageProps.monsterMove (some 200) none
  let save1Ok := csAfterHit1.isInProgress &&
    (findCreature csAfterHit1 101).currentHp == 21 &&
    (findCreature csAfterHit1 101).getPowerAmount (ModelId.mkPower "REPTILE_TRINKET_POWER") == 3 &&
    (csAfterHit1.findPlayer 1).any (·.potions == [none, mkPot "FAIRY_IN_A_BOTTLE", none])

  -- 3. Second lethal hit consumes slot 1; third lethal hit kills!
  let (csAfterHit2, _) := damageSingleTarget csAfterHit1 (regAt csAfterHit1) 101 (Dec.ofInt 50) DamageProps.monsterMove (some 200) none
  let save2Ok := csAfterHit2.isInProgress &&
    (findCreature csAfterHit2 101).currentHp == 21 &&
    (csAfterHit2.findPlayer 1).any (·.potions == [none, none, none])
  let (csAfterHit3, _) := damageSingleTarget csAfterHit2 (regAt csAfterHit2) 101 (Dec.ofInt 50) DamageProps.monsterMove (some 200) none
  let die3Ok := (findCreature csAfterHit3 101).isDead

  -- 4. Minimum 1 HP heal when maxHp = 1
  let csTiny := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 [] [] [] [] [mkPot "FAIRY_IN_A_BOTTLE"]]
    [mkAlly 101 1 "IRONCLAD" 1 1] [mkEnemy 200]
  let (csTinySaved, _) := damageSingleTarget csTiny (regAt csTiny) 101 (Dec.ofInt 5) DamageProps.monsterMove (some 200) none
  let minHealOk := (findCreature csTinySaved 101).currentHp == 1 &&
    (csTinySaved.findPlayer 1).any (·.potions == [none])

  -- 5. Fairy does NOT save a different player, and `kill force=true` bypasses Fairy
  let (csAllyDied, _) := damageSingleTarget cs0 (regAt cs0) 102 (Dec.ofInt 25) DamageProps.monsterMove (some 200) none
  let allyIsolationOk := (findCreature csAllyDied 102).isDead &&
    (csAllyDied.findPlayer 1).any (·.potions == [mkPot "FAIRY_IN_A_BOTTLE", mkPot "FAIRY_IN_A_BOTTLE", none])
  let (csForceKilled, killed) := Sts2Model.Command.kill cs0 (regAt cs0) 101 (force := true)
  let forceOk := killed && (findCreature csForceKilled 101).isDead

  !rManual.accepted && !manual.isOk && save1Ok && save2Ok && die3Ok && minHealOk && allyIsolationOk && forceOk

private def checkTimelineAndExpeditionResumablePotion : Bool :=
  -- 1. Timeline pause & resume on ATTACK_POTION
  let p1 := mkPlayer 1 101 "IRONCLAD" 6 0 [] [] [] [] [mkPot "ATTACK_POTION"]
  let cs0 := mkState 7777 [p1] [mkAlly 101] [mkEnemy 200]
  let st0 : TimelineState :=
    { combat := some cs0
    , runState := { players := [p1] }
    , queueSet := { queues := [{ ownerId := 1, actions := [], isCancellingCombatActions := false }], isInCombat := true } }
  let evUse : TimelineEvent :=
    { seqIdx := 0, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
    , kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.usePotion 0 none) } }
  let stPaused := replayStep vanillaEffectEnv st0 evUse
  let timelineOk := match stPaused.pendingCards.head?,
      (stPaused.queueSet.queues.find? (·.ownerId == 1)).bind (·.actions.head?) with
    | some p, some action =>
        let evPick : TimelineEvent :=
          { seqIdx := 1, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
          , kind := .combat { eventType := .playerChoice, playerId := some 1, choiceId := some p.choiceId, choiceResult := some (.index 0) } }
        let stAnswered := replayStep vanillaEffectEnv stPaused evPick
        let evResume : TimelineEvent :=
          { seqIdx := 2, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
          , kind := .combat { eventType := .resumeAction, actionId := some action.actionId } }
        let stDone := replayStep vanillaEffectEnv stAnswered evResume
        stDone.actionError.isNone && stDone.cardChoiceError.isNone && stDone.pendingCards.isEmpty &&
          stDone.combat.any fun cs => (playerPiles cs 1).hand.length == 1
    | _, _ => false

  -- 2. Expedition pause & resume on ASHWATER
  let cardA := mkCard! "STRIKE_IRONCLAD" 1 10
  let cardB := mkCard! "DEFEND_IRONCLAD" 1 11
  let expPlayer := { mkPlayer 1 101 "IRONCLAD" 6 0 [cardA, cardB] [] [] [] [mkPot "ASHWATER"] with
    relics := [] }
  let expCs := mkState 7777 [expPlayer] [mkAlly 101] [mkEnemy 200]
  let startCoord : MapCoord := ⟨0, 0⟩
  let simpleMap : ActMap :=
    { startPoint := startCoord, bossPoint := startCoord
      points := [⟨startCoord, .monster, []⟩] }
  let exp0 : Expedition :=
    { nav :=
        { runState := { currentRoom := .monster, players := [expPlayer] }
        , actMap := simpleMap
        , currentCoord := startCoord }
    , maxHp := 70, currentHp := 70
    , actCount := 1
    , phase := .combat
    , battle := some (Driver.init expCs {}) }
  let expOk := match exp0.step vanillaEffectEnv (.combatInput (.usePotion 0 none)) with
    | .ok expPaused =>
        match expPaused.pendingCard with
        | some p =>
            match expPaused.step vanillaEffectEnv (.combatInput (.answerCardChoice 1 p.choiceId (.cards [10]))) with
            | .ok expResumed =>
                expResumed.pendingCard.isNone &&
                expResumed.combat.any fun cs =>
                  (playerPiles cs 1).hand.map (·.instanceId) == [11] &&
                  (playerPiles cs 1).exhaust.map (·.instanceId) == [10]
            | .error _ => false
        | none => false
    | .error _ => false

  timelineOk && expOk

private def forgeDagger : Bool := Id.run do
  let .ok dagger := vanillaUpgradeCard (mkCard! "DINGY_DAGGER" 1 10) | return false
  let buffed := { dagger with energyCost := dagger.energyCost.setThisTurn 1, baseDamage := Dec.ofNat 13 }
  let cs := mkState 7777 [mkPlayer 1 101 "IRONCLAD" 6 0 [buffed] [] [] [] [mkPot "BLESSING_OF_THE_FORGE"]]
    [mkAlly 101] [mkEnemy 200]
  let .ok { combat := after, .. } := execUsePotionHeadless vanillaEffectEnv cs 1 0 none | return false
  let [up] := (playerPiles after 1).hand | return false
  let played := execPlayCardHeadless vanillaEffectEnv after 1 10 (some 200)
  return up.upgradeLevel == 2 && up.energyCost == buffed.energyCost && played.accepted &&
    (played.combat.findCreature 200).any (·.currentHp == 62)

def allPotionTests : List (String × Bool) :=
  [ ("potion_inventory_68_complete", checkInventoryComplete)
  , ("potion_generated_choice_potions", checkGeneratedChoicePotions)
  , ("potion_hand_pile_choice_potions", checkHandAndPileChoicePotions)
  , ("potion_missing_answer_is_not_an_empty_selection", synchronousPotion.toOption == some true)
  , ("potion_direct_and_character_potions", checkDirectAndCharacterPotions)
  , ("forge_dagger_next_level_preserves_live_modifiers", forgeDagger)
  , ("potion_ambergris_extra_turn_and_entropic_brew", checkAmbergrisExtraTurnAndEntropicBrew)
  , ("potion_fairy_in_a_bottle_hooks", checkFairyInABottle)
  , ("potion_timeline_and_expedition_resumable", checkTimelineAndExpeditionResumablePotion) ]

end Sts2Tests.PotionTests
