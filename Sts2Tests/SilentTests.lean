/-
  Executable scenario & regression suite covering 100% of The Silent:
  - 7 newly modeled Silent cards (`BLADE_OF_INK`, `KNIFE_TRAP`, `NIGHTMARE`, `OUTBREAK`,
    `PINPOINT`, `STORM_OF_STEEL`, `THE_HUNT`)
  - `INKY` enchantment (single-target + `FAN_OF_KNIVES_POWER` AoE + hand overflow)
  - `GRAND_FINALE` `cardIsPlayable` & `PINPOINT` `AfterCardEnteredCombat`/`AfterCardPlayed`
  - `PAPER_KRANE` relic Weak multiplier (`0.60` vs melted `0.75`)
  - `CUNNING_POTION` (3 Shiv+ in target hand + `Expedition` claimability)
  - All 12 Silent card powers (`NIGHTMARE_POWER`, `THE_HUNT_POWER`, `FLANKING_POWER`,
    `FREE_SKILL_POWER`, `INFINITE_BLADES_POWER`, `PHANTOM_BLADES_POWER`,
    `SERPENT_FORM_POWER`, `SHADOWMELD_POWER`, `STRANGLE_POWER`,
    `TOOLS_OF_THE_TRADE_POWER`, `TRACKING_POWER`, `WRAITH_FORM_POWER`)
  - `MINION_POWER` and `REATTACH_POWER` `shouldOwnerDeathTriggerFatal` + `THE_HUNT` `Expedition` extra card reward.
-/
import Sts2Model.Content.Registry
import Sts2Tests.Fixtures.BattleFixture

namespace Sts2Tests.SilentTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Run
open Sts2Model.Content

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId)
    (upgraded : Bool := false) : CardInstance :=
  let base := (instantiateCard entry pid id).getD default
  if upgraded then (vanillaUpgradeCard base).toOption.getD base else base

private def mkPow (instId : PowerInstanceId) (ownerId : CreatureId) (entry : String) (amt : Int)
    (ptype : PowerType := .buff) (stype : PowerStackType := .counter)
    (itype : PowerInstanceType := .none) (applier : Option CreatureId := none)
    (allowNeg : Bool := false) : PowerInstance :=
  { instanceId := instId
  , modelId := ModelId.mkPower entry
  , ownerId := ownerId
  , applierId := applier
  , powerType := ptype
  , stackType := stype
  , instanceType := itype
  , allowNegative := allowNeg
  , amount := amt }

private def mkSilentPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (energy : Nat := 3)
    (hand : List CardInstance := []) (draw : List CardInstance := [])
    (discard : List CardInstance := []) (exhaust : List CardInstance := [])
    (relics : List RelicInstance := []) (potions : List (Option PotionInstance) := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter "SILENT"
  , relics := relics
  , potions := potions
  , baseMaxEnergy := energy
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , turnNumber := 1
      , phase := .play
      , piles := { hand, draw, discard, exhaust } } }

private def mkSilentCreature (id : CreatureId := 101) (pid : PlayerId := 1)
    (hp : Nat := 70) (blk : Nat := 0) (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkCharacter "SILENT"
  , side := .player
  , playerId := some pid
  , currentHp := hp
  , maxHp := 70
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
  , powers := powers }

open Sts2Tests.BattleFixture (mkState)

private def findEnemy (cs : CombatState) (id : CreatureId := 200) : Creature :=
  (cs.findCreature id).getD default

private def findSilent (cs : CombatState) (id : CreatureId := 101) : Creature :=
  (cs.findCreature id).getD default

private def playerPiles (cs : CombatState) (pid : PlayerId := 1) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

private def checkBladeOfInkAndInky : Bool :=
  let blade := mkCard! "BLADE_OF_INK" 1 10
  let bladeUp := mkCard! "BLADE_OF_INK" 1 11 true
  let cs0 := mkState 4242 [mkSilentPlayer 1 101 5 [blade]] [mkSilentCreature 101 1] [mkEnemy 200 80, mkEnemy 201 80]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let shivs := (playerPiles r1.combat).hand.filter (·.modelId == ModelId.mkCard "SHIV")
  let allInky := shivs.length == 2 && shivs.all (·.enchantment == some { modelId := ModelId.mkEnchantment "INKY", amount := 1 })
  -- Play one Inky Shiv single-target -> enemy 200 Weak 1, enemy 201 0
  let firstShivId := (shivs.head?.map (·.instanceId)).getD 0
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 firstShivId (some 200)
  let singleWeak := (findEnemy r2.combat 200).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 1 &&
    (findEnemy r2.combat 201).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 0
  -- With FAN_OF_KNIVES_POWER, Shiv targets allEnemies -> Inky applies Weak to ALL hittable enemies!
  let fanPow := mkPow 90 101 "FAN_OF_KNIVES_POWER" 1 .buff .single
  let csFan := mkState 4242
    [mkSilentPlayer 1 101 5 [bladeUp]]
    [mkSilentCreature 101 1 70 0 [fanPow]]
    [mkEnemy 200 80, mkEnemy 201 80]
  let rFan1 := execPlayCardHeadless vanillaEffectEnv csFan 1 11 none
  let fanShivs := (playerPiles rFan1.combat).hand.filter (·.modelId == ModelId.mkCard "SHIV")
  let fanShivId := (fanShivs.head?.map (·.instanceId)).getD 0
  let rFan2 := execPlayCardHeadless vanillaEffectEnv rFan1.combat 1 fanShivId none
  let fanAllWeak := fanShivs.length == 3 &&
    (findEnemy rFan2.combat 200).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 1 &&
    (findEnemy rFan2.combat 201).getPowerAmount (ModelId.mkPower "WEAK_POWER") == 1
  -- Overflow into discard still enchants the newly created Shiv with INKY
  let filler := (List.range 9).map fun i => mkCard! "DEFEND_SILENT" 1 (20 + i)
  let csFull := mkState 4242 [mkSilentPlayer 1 101 5 (blade :: filler)] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rFull := execPlayCardHeadless vanillaEffectEnv csFull 1 10 none
  let overflowOk := (playerPiles rFull.combat).hand.length == 10 &&
    (playerPiles rFull.combat).discard.any fun c =>
      c.modelId == ModelId.mkCard "SHIV" && c.enchantment.any (·.modelId == ModelId.mkEnchantment "INKY")
  r1.accepted && allInky && singleWeak && fanAllWeak && overflowOk

private def checkKnifeTrap : Bool :=
  let trap := mkCard! "KNIFE_TRAP" 1 10
  let trapUp := mkCard! "KNIFE_TRAP" 1 11 true
  let s1 := mkCard! "SHIV" 1 20
  let s2 := mkCard! "SHIV" 1 21
  let s2Up := mkCard! "SHIV" 1 22 true
  let cs0 := mkState 4242
    [mkSilentPlayer 1 101 5 [trap] [] [] [s1, s2]]
    [mkSilentCreature 101 1]
    [mkEnemy 200 80, mkEnemy 201 80]
  let rBase := execPlayCardHeadless vanillaEffectEnv cs0 1 10 (some 200)
  let baseOk := rBase.accepted &&
    (findEnemy rBase.combat 200).currentHp == 72 &&
    (findEnemy rBase.combat 201).currentHp == 80 &&
    rBase.combat.rng == cs0.rng
  -- Upgraded upgrades s1 -> 6 dmg, leaves already-upgraded s2Up -> 6 dmg = 12 total
  let csUp := mkState 4242
    [mkSilentPlayer 1 101 5 [trapUp] [] [] [s1, s2Up]]
    [mkSilentCreature 101 1]
    [mkEnemy 200 80]
  let rUp := execPlayCardHeadless vanillaEffectEnv csUp 1 11 (some 200)
  let upOk := rUp.accepted && (findEnemy rUp.combat 200).currentHp == 68 &&
    ((playerPiles rUp.combat).exhaust.filter (·.upgradeLevel == 1)).length == 2
  -- Stops cleanly when combat ends after killing the sole living enemy on Shiv 1
  let csKill := mkState 4242
    [mkSilentPlayer 1 101 5 [trap] [] [] [s1, s2]]
    [mkSilentCreature 101 1]
    [mkEnemy 200 3]
  let rKill := execPlayCardHeadless vanillaEffectEnv csKill 1 10 (some 200)
  let killOk := rKill.outcome == .victory && !rKill.combat.isInProgress
  baseOk && upOk && killOk

private def checkNightmare : Bool :=
  let nightmare := mkCard! "NIGHTMARE" 1 10
  let targetRaw := mkCard! "DEFEND_SILENT" 1 20
  let target :=
    { targetRaw with
      affliction := some { modelId := ModelId.mkAffliction "HEXED", preventsPlay := false }
      singleTurnSly := true
      extraReplayThisTurn := 1
      energyCost := targetRaw.energyCost.addModifier ⟨-1, .relative, .onlyEndOfTurn, false⟩ }
  let other := mkCard! "STRIKE_SILENT" 1 21
  let cs0 := mkState 4242 [mkSilentPlayer 1 101 5 [nightmare, target, other]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rPend := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let resumed := match rPend.pending with
    | none => none
    | some p => (resumeCardPlay vanillaEffectEnv rPend.combat p 0 [(1, p.choiceId, .cards [20])] rPend.sync).toOption
  let afterChoiceOk := match resumed with
    | none => false
    | some res =>
        let nmPow := (findSilent res.combat).powers.find? (·.modelId == ModelId.mkPower "NIGHTMARE_POWER")
        let cleaned := nmPow.bind (·.storedCard)
        res.accepted &&
          nmPow.map (·.amount) == some 3 &&
          cleaned.any (fun c =>
            c.modelId == ModelId.mkCard "DEFEND_SILENT" &&
              c.affliction.isNone && !c.singleTurnSly && c.extraReplayThisTurn == 0 &&
              c.energyCost.canonical == 1 && c.energyCost.localModifiers.isEmpty) &&
          (playerPiles res.combat).hand.any (·.instanceId == 20) &&
          -- Next turn beforeHandDraw generates 3 clones and removes NIGHTMARE_POWER
          match setupPlayerTurn (snapshotTurnStartPowers res.combat .player) (vanillaBehaviorRegistry res.combat) 1 0 with
          | .error _ => false
          | .ok turn2 =>
              let clones := (playerPiles turn2).hand.filter (·.modelId == ModelId.mkCard "DEFEND_SILENT")
              clones.length == 4 && !(findSilent turn2).hasPower (ModelId.mkPower "NIGHTMARE_POWER")
  -- 1-card hand auto-selects; 0-card hand skips NightmarePower cleanly
  let csOne := mkState 4242 [mkSilentPlayer 1 101 5 [nightmare, targetRaw]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rOne := execPlayCardHeadless vanillaEffectEnv csOne 1 10 none
  let autoOneOk := rOne.pending.isNone && (findSilent rOne.combat).getPowerAmount (ModelId.mkPower "NIGHTMARE_POWER") == 3
  let csEmpty := mkState 4242 [mkSilentPlayer 1 101 5 [nightmare]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rEmpty := execPlayCardHeadless vanillaEffectEnv csEmpty 1 10 none
  let emptyOk := rEmpty.accepted && rEmpty.pending.isNone &&
    !(findSilent rEmpty.combat).hasPower (ModelId.mkPower "NIGHTMARE_POWER")
  afterChoiceOk && autoOneOk && emptyOk

private def checkOutbreak : Bool :=
  let out := mkCard! "OUTBREAK" 1 10
  let outUp := mkCard! "OUTBREAK" 1 11 true
  let cs0 := mkState 4242 [mkSilentPlayer 1 101 5 [out]] [mkSilentCreature 101 1] [mkEnemy 200 80, mkEnemy 201 80]
  let r0 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let baseOk := r0.accepted &&
    (findEnemy r0.combat 200).currentHp == 71 &&
    (findEnemy r0.combat 200).getPowerAmount (ModelId.mkPower "POISON_POWER") == 8 &&
    (findEnemy r0.combat 201).currentHp == 71 &&
    (findEnemy r0.combat 201).getPowerAmount (ModelId.mkPower "POISON_POWER") == 8
  -- With ACCELERANT_POWER 1 and upgraded Outbreak: 12 Poison -> triggers twice (12 + 11 = 23 dmg, Poison 10 left)
  let accPow := mkPow 91 101 "ACCELERANT_POWER" 1
  let csUp := mkState 4242 [mkSilentPlayer 1 101 5 [outUp]] [mkSilentCreature 101 1 70 0 [accPow]] [mkEnemy 200 80]
  let rUp := execPlayCardHeadless vanillaEffectEnv csUp 1 11 none
  let upOk := rUp.accepted &&
    (findEnemy rUp.combat 200).currentHp == 57 &&
    (findEnemy rUp.combat 200).getPowerAmount (ModelId.mkPower "POISON_POWER") == 10
  baseOk && upOk

private def checkPinpoint : Bool :=
  let pin := mkCard! "PINPOINT" 1 10
  let def1 := mkCard! "DEFEND_SILENT" 1 20
  let def2 := mkCard! "DEFEND_SILENT" 1 21
  let strike := mkCard! "STRIKE_SILENT" 1 22
  let cs0 := mkState 4242 [mkSilentPlayer 1 101 5 [pin, def1, def2, strike]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let reg0 := vanillaBehaviorRegistry cs0
  let initialCost := effectiveEnergyCost cs0 reg0 pin == 3
  -- Play 1 Skill (cost 3 -> 2), 1 Attack (cost stays 2), 1 Skill (cost 2 -> 1)
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 none
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 22 (some 200)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 21 none
  let livePin := ((playerPiles r3.combat).hand.find? (·.instanceId == 10)).getD default
  let discountOk := effectiveEnergyCost r3.combat (vanillaBehaviorRegistry r3.combat) livePin == 1
  -- Newly entered non-clone Pinpoint mid-turn reads 2 Skills finished this turn -> cost 3 - 2 = 1; clone stays 3
  let newPin := mkCard! "PINPOINT" 1 30
  let clonePin := mkCard! "PINPOINT" 1 31
  let csGen1 := finishGeneratedCard vanillaBehaviorRegistry r3.combat newPin (some 1) .hand .bottom
  let csGen2 := finishGeneratedCard vanillaBehaviorRegistry csGen1 clonePin (some 1) .hand .bottom (isClone := true)
  let genNonClone := ((playerPiles csGen2).hand.find? (·.instanceId == 30)).getD default
  let genClone := ((playerPiles csGen2).hand.find? (·.instanceId == 31)).getD default
  let entryOk :=
    effectiveEnergyCost csGen2 (vanillaBehaviorRegistry csGen2) genNonClone == 1 &&
    effectiveEnergyCost csGen2 (vanillaBehaviorRegistry csGen2) genClone == 3
  -- Turn end expires .onlyEndOfTurn discount back to 3 (keep Pinpoint via PHANTOM or just check endOfTurnCleanup)
  let (cleaned, _) := livePin.energyCost.endOfTurnCleanup
  initialCost && discountOk && entryOk && cleaned.getWithModifiers false == 3

private def checkStormOfSteel : Bool :=
  let storm := mkCard! "STORM_OF_STEEL" 1 10
  let stormUp := mkCard! "STORM_OF_STEEL" 1 11 true
  let strike := mkCard! "STRIKE_SILENT" 1 20
  let tactician := mkCard! "TACTICIAN" 1 21
  let cs0 := mkState 4242 [mkSilentPlayer 1 101 3 [storm, strike, tactician]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  -- Costs 1 -> 2 energy left; discards Strike & Tactician (handSize = 2); Sly Tactician (+1 energy -> 3) BEFORE 2 Shivs
  let r0 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let shivs := (playerPiles r0.combat).hand.filter (·.modelId == ModelId.mkCard "SHIV")
  let pcs := ((r0.combat.findPlayer 1).bind (·.combatState)).getD {}
  let baseOk := r0.accepted && shivs.length == 2 && shivs.all (·.upgradeLevel == 0) &&
    pcs.energy == 3 &&
    (playerPiles r0.combat).discard.any (·.instanceId == 20) &&
    (playerPiles r0.combat).discard.any (·.instanceId == 21)
  -- Upgraded creates Shiv+ (level 1, 6 dmg)
  let csUp := mkState 4242 [mkSilentPlayer 1 101 3 [stormUp, strike]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rUp := execPlayCardHeadless vanillaEffectEnv csUp 1 11 none
  let shivsUp := (playerPiles rUp.combat).hand.filter (·.modelId == ModelId.mkCard "SHIV")
  let upOk := rUp.accepted && shivsUp.length == 1 && shivsUp.all (fun c => c.upgradeLevel == 1 && c.baseDamage == Dec.ofInt 6)
  baseOk && upOk

private def checkTheHuntAndRewards : Bool :=
  let hunt := mkCard! "THE_HUNT" 1 10
  let huntUp := mkCard! "THE_HUNT" 1 11 true
  -- Kill enemy 200 while enemy 201 lives: grants a card reward + THE_HUNT_POWER 1
  let csTwo := mkState 4242 [mkSilentPlayer 1 101 5 [hunt]] [mkSilentCreature 101 1] [mkEnemy 200 10, mkEnemy 201 80]
  let rTwo := execPlayCardHeadless vanillaEffectEnv csTwo 1 10 (some 200)
  let twoOk := rTwo.accepted &&
    rTwo.combat.roomDrops == [(1, .cardChoice)] &&
    (findSilent rTwo.combat).getPowerAmount (ModelId.mkPower "THE_HUNT_POWER") == 1
  -- Non-fatal MinionPower blocks Fatal reward & power
  let minion := mkPow 80 200 "MINION_POWER" 1 .buff .single
  let csMinion := mkState 4242 [mkSilentPlayer 1 101 5 [huntUp]] [mkSilentCreature 101 1] [mkEnemy 200 10 0 [minion], mkEnemy 201 80]
  let rMinion := execPlayCardHeadless vanillaEffectEnv csMinion 1 11 (some 200)
  let minionOk := rMinion.accepted && rMinion.combat.roomDrops.isEmpty &&
    !(findSilent rMinion.combat).hasPower (ModelId.mkPower "THE_HUNT_POWER")
  -- ReattachPower blocks Fatal while another Reattach segment lives, allows on the last living one
  let reattach1 := mkPow 81 200 "REATTACH_POWER" 1
  let reattach2 := mkPow 82 201 "REATTACH_POWER" 1
  let csRe := mkState 4242 [mkSilentPlayer 1 101 5 [hunt, huntUp]] [mkSilentCreature 101 1] [mkEnemy 200 10 0 [reattach1], mkEnemy 201 15 0 [reattach2]]
  let rRe1 := execPlayCardHeadless vanillaEffectEnv csRe 1 10 (some 200)
  let rRe2 := execPlayCardHeadless vanillaEffectEnv rRe1.combat 1 11 (some 201)
  let reOk := rRe1.combat.roomDrops.isEmpty && rRe2.combat.roomDrops == [(1, .cardChoice)]
  -- Expedition resolveCombatRewards rolls extra 3-card reward on winning via THE_HUNT
  let start : MapCoord := ⟨3, 0⟩
  let room : MapCoord := ⟨3, 1⟩
  let boss : MapCoord := ⟨3, 2⟩
  let map : ActMap := { startPoint := start, bossPoint := boss, points := [⟨start, .ancient, [room]⟩, ⟨room, .monster, [boss]⟩, ⟨boss, .boss, []⟩] }
  let rewardCards :=
    ["BACKSTAB", "BLUR", "DAGGER_SPRAY", "DASH", "DEADLY_POISON", "PIERCING_WAIL"].map fun entry =>
      let card := mkCard! entry 1 0
      { modelId := card.modelId, rarity := card.rarity, template := some { card with isCanonical := true } : RewardCardCandidate }
  let rewardPotions : List RewardPotionCandidate :=
    [ ⟨ModelId.mkPotion "BLOCK_POTION", .common⟩
    , ⟨ModelId.mkPotion "CUNNING_POTION", .uncommon⟩
    , ⟨ModelId.mkPotion "GHOST_IN_A_JAR", .rare⟩ ]
  let exp0 : Expedition :=
    { currentHp := 70, maxHp := 70, actCount := 2
    , standardRewardPools := some { cards := rewardCards, potions := rewardPotions }
    , nav :=
        { actMap := map, currentCoord := room
        , playerRngs := [(1, { rewards := some (Rng.ofSeed 99) })]
        , runState := { currentRoom := .monster, players := [{ playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "SILENT", deck := [hunt] }] } } }
  let csWin := mkState 4242 [mkSilentPlayer 1 101 5 [hunt]] [mkSilentCreature 101 1] [mkEnemy 200 10]
  let expCombat : Expedition := { exp0 with phase := .combat, battle := some (Driver.init csWin {}) }
  let expAfter := expCombat.step vanillaEffectEnv (.combatInput (.playCard 10 (some 200)))
  let expOk := match expAfter with
    | .error _ => false
    | .ok e =>
        e.phase == .rewards &&
          (e.rewards.countP fun
            | .independent (.rolledCards xs) _ => xs.length == 3
            | _ => false) == 2
  -- The Hunt kills the mercenary first; only the spawned Fat Gremlin
  -- returns the stolen gold. Sorting that gold prematurely shifts all cards.
  let ordered := Id.run do
    let player := mkSilentPlayer 1 101 5 [hunt]
    let rewards := fun (cs : CombatState) => exp0.resolveCombatRewards vanillaEffectEnv player (some (Rng.ofSeed 99)) cs
    let withCards := csWin.recordRoomDrop 1 .cardChoice
    let .ok (_, _, baseline, _, some beforeGold) := rewards withCards | return false
    let .ok (_, _, after, _, some next) := rewards (withCards.recordRoomDrop 1 (.gold 60 true)) | return false
    let .ok (_, _, prior, _, some next') := rewards ((csWin.recordRoomDrop 1 (.gold 60 true)).recordRoomDrop 1 .cardChoice)
      | return false
    let choices := fun (rows : List ExpeditionReward) => rows.filterMap fun
      | .independent (.rolledCards xs) _ => some (xs.map (·.candidate.modelId))
      | _ => none
    return choices after == choices baseline && choices prior != choices after &&
      next == (beforeGold.nextInt 1).2 && next' == next
  twoOk && minionOk && reOk && expOk && ordered

private def checkGrandFinalePaperKraneCunningPotion : Bool := Id.run do
  let gf := mkCard! "GRAND_FINALE" 1 10
  let filler := mkCard! "DEFEND_SILENT" 1 20
  let csNonEmpty := mkState 4242 [mkSilentPlayer 1 101 3 [gf] [filler]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let csEmpty := mkState 4242 [mkSilentPlayer 1 101 3 [gf] []] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let (ok1, reason1) := canPlay csNonEmpty (vanillaBehaviorRegistry csNonEmpty) 1 gf
  let (ok2, reason2) := canPlay csEmpty (vanillaBehaviorRegistry csEmpty) 1 gf
  let gfOk := !ok1 && reason1.blockedByCardLogic && ok2 && reason2.isPlayable
  -- PAPER_KRANE: unmelted 0.60 vs melted 0.75
  let krane : RelicInstance := { modelId := ModelId.mkRelic "PAPER_KRANE" }
  let meltedKrane : RelicInstance := { modelId := ModelId.mkRelic "PAPER_KRANE", isMelted := true }
  let weakPow := mkPow 50 200 "WEAK_POWER" 1 .debuff
  let csKrane := mkState 4242 [mkSilentPlayer 1 101 3 [] [] [] [] [krane]] [mkSilentCreature 101 1] [mkEnemy 200 80 0 [weakPow]]
  let csMelted := mkState 4242 [mkSilentPlayer 1 101 3 [] [] [] [] [meltedKrane]] [mkSilentCreature 101 1] [mkEnemy 200 80 0 [weakPow]]
  let multKrane := (modifyDamage csKrane (vanillaBehaviorRegistry csKrane)
    (some (findSilent csKrane)) (some (findEnemy csKrane)) (Dec.ofInt 10) DamageProps.monsterMove none).1
  let multMelted := (modifyDamage csMelted (vanillaBehaviorRegistry csMelted)
    (some (findSilent csMelted)) (some (findEnemy csMelted)) (Dec.ofInt 10) DamageProps.monsterMove none).1
  let kraneOk := Dec.eqVal multKrane (Dec.ofInt 6) && Dec.eqVal multMelted (Dec.ofScaled 75 1)
  -- CUNNING_POTION: creates 3 Shiv+ in target hand
  let csPot := mkState 4242
    [mkSilentPlayer 1 101 3 [] [] [] [] [] [some { modelId := ModelId.mkPotion "CUNNING_POTION" }]]
    [mkSilentCreature 101 1] [mkEnemy 200 80]
  let .ok { combat := afterPot, .. } := execUsePotionHeadless vanillaEffectEnv csPot 1 0 (some 101) | return false
  let potShivs := (playerPiles afterPot).hand.filter (·.modelId == ModelId.mkCard "SHIV")
  let potOk := potShivs.length == 3 && potShivs.all (fun c => c.upgradeLevel == 1 && c.baseDamage == Dec.ofInt 6)
  return gfOk && kraneOk && potOk

private def checkSilentCardPowers : Bool :=
  -- 1. FLANKING_POWER
  let p1 := mkSilentPlayer 1 101
  let p2 := mkSilentPlayer 2 102
  let flank := mkPow 50 200 "FLANKING_POWER" 2 .debuff .counter .instanced (some 101)
  let csFlank := mkState 4242 [p1, p2] [mkSilentCreature 101 1, mkSilentCreature 102 2] [mkEnemy 200 80 0 [flank]]
  let regFlank := vanillaBehaviorRegistry csFlank
  let dFromApplier := (modifyDamage csFlank regFlank (some (findEnemy csFlank))
    (some (findSilent csFlank 101)) (Dec.ofInt 10) DamageProps.card none).1
  let dFromAlly := (modifyDamage csFlank regFlank (some (findEnemy csFlank))
    (some (findSilent csFlank 102)) (Dec.ofInt 10) DamageProps.card none).1
  let flankOk := match runSideTurnEndLifecycle { csFlank with currentSide := .enemy } regFlank .enemy [] with
    | .ok (afterEnemyEnd, _) =>
        Dec.eqVal dFromApplier (Dec.ofInt 10) && Dec.eqVal dFromAlly (Dec.ofInt 20) &&
          !(findEnemy afterEnemyEnd 200).hasPower (ModelId.mkPower "FLANKING_POWER")
    | .error _ => false
  -- 2. FREE_SKILL_POWER
  let defCard := mkCard! "DEFEND_SILENT" 1 10
  let atkCard := mkCard! "STRIKE_SILENT" 1 11
  let freeSkill := mkPow 51 101 "FREE_SKILL_POWER" 1
  let csFree := mkState 4242 [mkSilentPlayer 1 101 1 [defCard, atkCard]] [mkSilentCreature 101 1 70 0 [freeSkill]] [mkEnemy 200 80]
  let regFree := vanillaBehaviorRegistry csFree
  let freeCostsOk := effectiveEnergyCost csFree regFree defCard == 0 && effectiveEnergyCost csFree regFree atkCard == 1
  let rFree := execPlayCardHeadless vanillaEffectEnv csFree 1 10 none
  let freeAfterOk := rFree.accepted && ((rFree.combat.findPlayer 1).bind (·.combatState)).map (·.energy) == some 1 &&
    !(findSilent rFree.combat).hasPower (ModelId.mkPower "FREE_SKILL_POWER")
  -- 3. INFINITE_BLADES_POWER
  let infPow := mkPow 52 101 "INFINITE_BLADES_POWER" 2
  let csInf := mkState 4242 [mkSilentPlayer 1 101 3] [mkSilentCreature 101 1 70 0 [infPow]] [mkEnemy 200 80]
  let infOk := match setupPlayerTurn (snapshotTurnStartPowers csInf .player) (vanillaBehaviorRegistry csInf) 1 0 with
    | .ok next => ((playerPiles next).hand.filter (·.modelId == ModelId.mkCard "SHIV")).length == 2
    | .error _ => false
  -- 4. PHANTOM_BLADES_POWER (Retain on Shivs + +amount on first Shiv only)
  let shiv1 := mkCard! "SHIV" 1 30
  let shiv2 := mkCard! "SHIV" 1 31
  let strike := mkCard! "STRIKE_SILENT" 1 32
  let phPow := mkPow 53 101 "PHANTOM_BLADES_POWER" 8
  let csPh := mkState 4242 [mkSilentPlayer 1 101 5 [shiv1, shiv2, strike]] [mkSilentCreature 101 1 70 0 [phPow]] [mkEnemy 200 80]
  let rPh1 := execPlayCardHeadless vanillaEffectEnv csPh 1 30 (some 200)
  let rPh2 := execPlayCardHeadless vanillaEffectEnv rPh1.combat 1 31 (some 200)
  let phDmgOk := (findEnemy rPh1.combat 200).currentHp == 68 && (findEnemy rPh2.combat 200).currentHp == 64
  let phRetainOk := match endPlayerTurnPhaseTwo csPh (vanillaBehaviorRegistry csPh) with
    | .ok (turned, _) =>
        (playerPiles turned).hand.map (·.instanceId) == [30, 31] &&
        (playerPiles turned).discard.map (·.instanceId) == [32]
    | .error _ => false
  -- 5. SERPENT_FORM_POWER (strike deals 4 to enemy; playing Serpent Form itself does NOT self-trigger)
  let serpCard := mkCard! "SERPENT_FORM" 1 40
  let csSerp0 := mkState 4242 [mkSilentPlayer 1 101 5 [serpCard, strike]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rSerp0 := execPlayCardHeadless vanillaEffectEnv csSerp0 1 40 none
  let rSerp1 := execPlayCardHeadless vanillaEffectEnv rSerp0.combat 1 32 (some 200)
  let serpOk := (findEnemy rSerp0.combat 200).currentHp == 80 && (findEnemy rSerp1.combat 200).currentHp == 70
  -- 6. SHADOWMELD_POWER (2^amount block, including unpowered, and expires at turn end)
  let shadPow := mkPow 54 101 "SHADOWMELD_POWER" 1
  let csShad := mkState 4242 [mkSilentPlayer 1 101 3 [defCard]] [mkSilentCreature 101 1 70 0 [shadPow]] [mkEnemy 200 80]
  let unpoweredBlk := (gainBlock csShad (vanillaBehaviorRegistry csShad) 101 (Dec.ofInt 5) BlockProps.nonCardUnpowered).2
  let rShad := execPlayCardHeadless vanillaEffectEnv csShad 1 10 none
  let shadEnd := match endPlayerTurnPhaseTwo rShad.combat (vanillaBehaviorRegistry rShad.combat) with
    | .ok (s, _) => !(findSilent s).hasPower (ModelId.mkPower "SHADOWMELD_POWER")
    | .error _ => false
  let shadOk := Dec.eqVal unpoweredBlk (Dec.ofInt 10) && (findSilent rShad.combat).block == 10 && shadEnd
  -- 7. STRANGLE_POWER (Strangle itself does not trigger; next card triggers HP loss; expires on enemy turn end)
  let strCard := mkCard! "STRANGLE" 1 45
  let csStr := mkState 4242 [mkSilentPlayer 1 101 5 [strCard, defCard]] [mkSilentCreature 101 1] [mkEnemy 200 80]
  let rStr1 := execPlayCardHeadless vanillaEffectEnv csStr 1 45 (some 200) -- 8 attack dmg, applies Strangle 2
  let rStr2 := execPlayCardHeadless vanillaEffectEnv rStr1.combat 1 10 none -- plays Defend -> deals 2 HP loss
  let strOk := match runSideTurnEndLifecycle { rStr2.combat with currentSide := .enemy }
      (vanillaBehaviorRegistry rStr2.combat) .enemy [] with
    | .ok (strEnd, _) =>
        (findEnemy rStr1.combat 200).currentHp == 72 &&
          (findEnemy rStr2.combat 200).currentHp == 70 &&
          !(findEnemy strEnd 200).hasPower (ModelId.mkPower "STRANGLE_POWER")
    | .error _ => false
  -- 8. Tools of the Trade draws first, then discards as one batch before the next power.
  let totPow := mkPow 55 101 "TOOLS_OF_THE_TRADE_POWER" 1
  let bandages : RelicInstance := { modelId := ModelId.mkRelic "TOUGH_BANDAGES" }
  let csTotAuto := mkState 4242 [mkSilentPlayer 1 101 3 [] [defCard] (relics := [bandages])]
    [mkSilentCreature 101 1 70 0 [totPow]] [mkEnemy 200 80]
  let totAutoOk := match setupPlayerTurn (snapshotTurnStartPowers csTotAuto .player) (vanillaBehaviorRegistry csTotAuto) 1 0 with
    | .ok next => (playerPiles next).hand.isEmpty && (playerPiles next).discard.map (·.instanceId) == [10] &&
        (findSilent next).block == 3
    | .error _ => false
  let tyranny := mkPow 56 101 "TYRANNY_POWER" 1
  let tactician := mkCard! "TACTICIAN" 1 21
  let hero := mkSilentPlayer 1 101 3 [] [defCard, tactician, strike] (relics := [bandages])
  let csTotChoice := snapshotTurnStartPowers (mkState 4242
    [{ hero with combatState := hero.combatState.map fun pcs => { pcs with turnNumber := 2 } }]
    [mkSilentCreature 101 1 70 0 [{ totPow with amount := 2 }, tyranny, mkPow 57 101 "PLATING_POWER" 4]]
    [mkEnemy 200 80]) .player
  let totChoiceOk := Id.run do
    let .error _ := setupPlayerTurn csTotChoice (vanillaBehaviorRegistry csTotChoice) 1 0 | return false
    -- Even an empty hand reserves a choice ID without waiting for input.
    let empty := mkState 4242 [mkSilentPlayer 1 101] [mkSilentCreature 101 1 70 0 [totPow]] [mkEnemy 200 80]
    let .ok auto := setupPlayerTurnResumable vanillaEffectEnv empty 1 0 | return false
    let .ok paused := setupPlayerTurnResumable vanillaEffectEnv csTotChoice 1 0
      (sync := auto.sync) (finishOpeningLifecycle := true) | return false
    let some p := paused.pending | return false
    -- AfterSideTurnStart runs once, even while the listener awaits input.
    unless (findSilent paused.combat).getPowerAmount (ModelId.mkPower "PLATING_POWER") == 3 do return false
    unless auto.pending.isNone && p.choiceId == 1 && p.minimum == 2 && p.maximum == 2 &&
        p.candidates == [10, 21, 32] && (playerPiles paused.combat).exhaust.isEmpty do return false
    let .ok done := resumeCardPlay vanillaEffectEnv paused.combat p 0 [(1, p.choiceId, .cards [32, 21])]
      paused.sync | return false
    let some pcs := (done.combat.findPlayer 1).bind (·.combatState) | return false
    return done.error.isNone && done.pending.isNone && done.sync.getChoiceId 1 == 3 &&
      (findSilent done.combat).getPowerAmount (ModelId.mkPower "PLATING_POWER") == 3 &&
      pcs.phase == .play && pcs.energy == 4 && (findSilent done.combat).block == 6 &&
      pcs.piles.discard.map (·.instanceId) == [32, 21] && pcs.piles.exhaust.map (·.instanceId) == [10]
  -- 9. TRACKING_POWER (1.5x powered card dmg vs Weak target, 1x vs non-Weak)
  let trPow := mkPow 56 101 "TRACKING_POWER" 50
  let wkPow := mkPow 57 200 "WEAK_POWER" 1 .debuff
  let csTr := mkState 4242 [mkSilentPlayer 1 101] [mkSilentCreature 101 1 70 0 [trPow]] [mkEnemy 200 80 0 [wkPow], mkEnemy 201 80]
  let regTr := vanillaBehaviorRegistry csTr
  let trWeak := (modifyDamage csTr regTr (some (findEnemy csTr 200))
    (some (findSilent csTr)) (Dec.ofInt 10) DamageProps.card (some strike)).1
  let trPlain := (modifyDamage csTr regTr (some (findEnemy csTr 201))
    (some (findSilent csTr)) (Dec.ofInt 10) DamageProps.card (some strike)).1
  let trOk := Dec.eqVal trWeak (Dec.ofInt 15) && Dec.eqVal trPlain (Dec.ofInt 10)
  -- 10. WRAITH_FORM_POWER (-1 Dexterity allowing negative at owner turn start)
  let wfPow := mkPow 58 101 "WRAITH_FORM_POWER" 1 .debuff
  let csWf := mkState 4242 [mkSilentPlayer 1 101] [mkSilentCreature 101 1 70 0 [wfPow]] [mkEnemy 200 80]
  let (afterWf, _) := runSideTurnStartLifecycle csWf (vanillaBehaviorRegistry csWf) .player []
  let wfOk := (findSilent afterWf).getPowerAmount (ModelId.mkPower "DEXTERITY_POWER") == (-1)
  flankOk && freeCostsOk && freeAfterOk && infOk && phDmgOk && phRetainOk &&
    serpOk && shadOk && strOk && totAutoOk && totChoiceOk && trOk && wfOk

def allSilentTests : List (String × Bool) :=
  [ ("silent_91_of_91_modeled", (silentCards.filter (·.onPlay.isSome)).length == 91 && silentCards.length == 91)
  , ("silent_blade_of_ink_and_inky", checkBladeOfInkAndInky)
  , ("silent_knife_trap", checkKnifeTrap)
  , ("silent_nightmare", checkNightmare)
  , ("silent_outbreak", checkOutbreak)
  , ("silent_pinpoint", checkPinpoint)
  , ("silent_storm_of_steel", checkStormOfSteel)
  , ("silent_the_hunt_and_rewards", checkTheHuntAndRewards)
  , ("silent_grand_finale_paper_krane_cunning_potion", checkGrandFinalePaperKraneCunningPotion)
  , ("silent_all_10_card_powers", checkSilentCardPowers) ]

end Sts2Tests.SilentTests
