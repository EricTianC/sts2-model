/-
  Executable unit tests covering all 16 newly completed class relics (`48/48` across
  all 6 playable characters) and `CONDUCTORS_BATON_POWER`.
-/
import Sts2Model
import Sts2Model.Run.Expedition

namespace Sts2Tests.ClassRelicTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Mechanics
open Sts2Model.Content
open Sts2Model.Run

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId) : CardInstance :=
  (instantiateCard entry pid id).getD default

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 6) (turnNumber : Nat := 1)
    (hand : List CardInstance := []) (draw : List CardInstance := [])
    (relics : List RelicInstance := []) : Player :=
  { playerId := pid
  , creatureId := cid
  , characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy
  , baseOrbSlots := if charEntry == "DEFECT" then 3 else 0
  , baseArrowSlots := if charEntry == "FOOL" then 3 else 0
  , relics := relics
  , potions := [none, none, none]
  , combatState := some
      { energy := energy
      , baseMaxEnergy := energy
      , turnNumber := turnNumber
      , phase := .play
      , piles := { hand, draw }
      , orbQueue := { capacity := if charEntry == "DEFECT" then 3 else 0 }
      , arrows := if charEntry == "FOOL" then List.replicate 3 ({} : ArrowSlot) else [] } }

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

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (maxHp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id
  , modelId := ModelId.mkMonster "BIG_DUMMY"
  , side := .enemy
  , currentHp := hp
  , maxHp := maxHp
  , block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }
  , powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (seed : UInt64 := 7777) : CombatState :=
  { combatId := 1
  , roundNumber := 1
  , currentSide := .player
  , isInProgress := true
  , players := players
  , allies := allies
  , enemies := enemies
  , nextInstanceId := 500
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 2))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 3))
  , combatOrbsRng := some (Rng.ofSeed (seed + 4))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 5))
  , combatPotionGenerationRng := some (Rng.ofSeed (seed + 6)) }

private def findCreature (cs : CombatState) (cid : CreatureId) : Creature :=
  (cs.findCreature cid).getD default

private def playerPiles (cs : CombatState) (pid : PlayerId) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

private def strId : ModelId := ModelId.mkPower "STRENGTH_POWER"
private def vulnId : ModelId := ModelId.mkPower "VULNERABLE_POWER"
private def weakId : ModelId := ModelId.mkPower "WEAK_POWER"
private def doomId : ModelId := ModelId.mkPower "DOOM_POWER"

private def testBrimstone : Bool :=
  let p1 := mkPlayer 1 101 "IRONCLAD" (relics := [{ modelId := ModelId.mkRelic "BRIMSTONE" }])
  let e1 := mkEnemy 200 50 50
  let eDead := mkEnemy 201 0 50
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD"] [e1, eDead]
  let (cs1, _) := runSideTurnStartLifecycle cs0 (vanillaBehaviorRegistry cs0) .player
  let (csEnemy, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .enemy
  let playerStr := (findCreature cs1 101).powers.find? (·.modelId == strId)
  let enemyStr := (findCreature cs1 200).powers.find? (·.modelId == strId)
  let deadStr := (findCreature cs1 201).getPowerAmount strId
  playerStr.map (fun p => (p.amount, p.applierId)) == some (2, some 101) &&
    enemyStr.map (fun p => (p.amount, p.applierId)) == some (1, none) &&
    deadStr == 0 &&
    (findCreature csEnemy 101).getPowerAmount strId == 2

private def testPaperPhrog : Bool :=
  let p1 := mkPlayer 1 101 "IRONCLAD" (relics := [{ modelId := ModelId.mkRelic "PAPER_PHROG" }])
  let vulnPow : PowerInstance :=
    { instanceId := 30, modelId := vulnId, ownerId := 200, powerType := .debuff, amount := 2 }
  let selfVulnPow : PowerInstance :=
    { instanceId := 31, modelId := vulnId, ownerId := 101, powerType := .debuff, amount := 2 }
  let cs := mkState [p1] [mkAlly 101 1 "IRONCLAD" (powers := [selfVulnPow])]
    [mkEnemy 200 50 50 (powers := [vulnPow])]
  let reg := vanillaBehaviorRegistry cs
  let (csPow, rPow) := damageSingleTarget cs reg 200 (Dec.ofNat 10) DamageProps.card (some 101) none
  let (_, rUnpow) := damageSingleTarget cs reg 200 (Dec.ofNat 10) DamageProps.nonCardUnpowered (some 101) none
  let (_, rSelf) := damageSingleTarget csPow reg 101 (Dec.ofNat 10) DamageProps.card (some 101) none
  rPow.map (·.unblockedDamage) == [17] &&
    rUnpow.map (·.unblockedDamage) == [10] &&
    rSelf.map (·.unblockedDamage) == [15]

private def testPaperKrane : Bool :=
  let pKrane := mkPlayer 1 101 "SILENT" (relics := [{ modelId := ModelId.mkRelic "PAPER_KRANE" }])
  let pPlain := mkPlayer 1 101 "SILENT"
  let weakPow : PowerInstance :=
    { instanceId := 32, modelId := weakId, ownerId := 200, powerType := .debuff, amount := 2 }
  let csKrane := mkState [pKrane] [mkAlly 101 1 "SILENT" 70 70] [mkEnemy 200 50 50 (powers := [weakPow])]
  let csPlain := mkState [pPlain] [mkAlly 101 1 "SILENT" 70 70] [mkEnemy 200 50 50 (powers := [weakPow])]
  let (_, rKrane) := damageSingleTarget csKrane (vanillaBehaviorRegistry csKrane) 101 (Dec.ofNat 10)
    DamageProps.monsterMove (some 200) none
  let (_, rPlain) := damageSingleTarget csPlain (vanillaBehaviorRegistry csPlain) 101 (Dec.ofNat 10)
    DamageProps.monsterMove (some 200) none
  let (_, rUnpow) := damageSingleTarget csKrane (vanillaBehaviorRegistry csKrane) 101 (Dec.ofNat 10)
    DamageProps.nonCardUnpowered (some 200) none
  rKrane.map (·.unblockedDamage) == [6] &&
    rPlain.map (·.unblockedDamage) == [7] &&
    rUnpow.map (·.unblockedDamage) == [10]

private def testRedSkull : Bool :=
  let relics := [{ modelId := ModelId.mkRelic "RED_SKULL" }, { modelId := ModelId.mkRelic "BURNING_BLOOD" }]
  let pAbove := mkPlayer 1 101 "IRONCLAD" (relics := relics)
  let rs : RunState := { players := [pAbove] }
  let csAbove0 := mkState [pAbove] [mkAlly 101 1 "IRONCLAD" 41 80] [mkEnemy 200 5 5]
  let openedAbove := match beginCombat csAbove0 rs vanillaBehaviorRegistry with
    | .ok (s, _) => s | .error _ => default
  let (damaged, _) := damageSingleTarget openedAbove (vanillaBehaviorRegistry openedAbove) 101
    (Dec.ofNat 1) DamageProps.monsterMove (some 200) none
  let healed := healWithHooks damaged (vanillaBehaviorRegistry damaged) 101 (Dec.ofNat 1)
  let pHalf := mkPlayer 1 101 "IRONCLAD" (relics := relics)
  let csHalf0 := mkState [pHalf] [mkAlly 101 1 "IRONCLAD" 40 80] [mkEnemy 200 5 5]
  let openedHalf := match beginCombat csHalf0 { players := [pHalf] } vanillaBehaviorRegistry with
    | .ok (s, _) => s | .error _ => default
  let (killed, _) := damageSingleTarget openedHalf (vanillaBehaviorRegistry openedHalf) 200
    (Dec.ofNat 5) DamageProps.card (some 101) none
  let (ended, outcome) := checkWinCondition killed (vanillaBehaviorRegistry killed)
  let endRelic := (ended.findPlayer 1).bind (·.relics.find? (·.modelId == ModelId.mkRelic "RED_SKULL"))
  (findCreature openedAbove 101).getPowerAmount strId == 0 &&
    (findCreature damaged 101).getPowerAmount strId == 3 &&
    (findCreature healed 101).getPowerAmount strId == 0 &&
    (findCreature openedHalf 101).getPowerAmount strId == 3 &&
    outcome == .victory && !ended.isInProgress &&
    (findCreature ended 101).getPowerAmount strId == 3 &&
    (findCreature ended 101).currentHp == 46 &&
    endRelic.any (fun r => !r.internalData.getBoolD InternalKey.redSkullStrengthApplied false)

private def testRuinedHelmet : Bool :=
  let relics := [{ modelId := ModelId.mkRelic "RUINED_HELMET" }]
  let p1 := mkPlayer 1 101 "IRONCLAD" (relics := relics)
  let cs0 := mkState [p1] [mkAlly 101 1 "IRONCLAD" 70 80] [mkEnemy 200 5 5]
  let tmpl : PowerInstance :=
    { instanceId := 0, modelId := strId, ownerId := 101, powerType := .buff, allowNegative := true }
  -- Negative Strength before first positive Strength must NOT consume Ruined Helmet.
  let (csNeg, _) := applyPower cs0 (vanillaBehaviorRegistry cs0) tmpl 101 (Dec.ofInt (-1)) (some 101)
  let (csFirst, _) := applyPower csNeg (vanillaBehaviorRegistry csNeg) tmpl 101 (Dec.ofInt 3) (some 101)
  let (csSecond, _) := applyPower csFirst (vanillaBehaviorRegistry csFirst) tmpl 101 (Dec.ofInt 2) (some 101)
  -- Combo with Red Skull at <=50% HP on combat entry: +3 Strength becomes +6 Strength.
  let comboRelics := [{ modelId := ModelId.mkRelic "RED_SKULL" }, { modelId := ModelId.mkRelic "RUINED_HELMET" }]
  let pCombo := mkPlayer 1 101 "IRONCLAD" (relics := comboRelics)
  let csCombo0 := mkState [pCombo] [mkAlly 101 1 "IRONCLAD" 40 80] [mkEnemy 200 5 5]
  let opened := match beginCombat csCombo0 { players := [pCombo] } vanillaBehaviorRegistry with
    | .ok (s, _) => s | .error _ => default
  let (killed, _) := damageSingleTarget opened (vanillaBehaviorRegistry opened) 200
    (Dec.ofNat 5) DamageProps.card (some 101) none
  let (ended, outcome) := checkWinCondition killed (vanillaBehaviorRegistry killed)
  let endHelmet := (ended.findPlayer 1).bind (·.relics.find? (·.modelId == ModelId.mkRelic "RUINED_HELMET"))
  (findCreature csNeg 101).getPowerAmount strId == -1 &&
    (findCreature csFirst 101).getPowerAmount strId == 5 &&
    (findCreature csSecond 101).getPowerAmount strId == 7 &&
    (findCreature opened 101).getPowerAmount strId == 6 &&
    outcome == .victory &&
    endHelmet.any (fun r => !r.internalData.getBoolD InternalKey.ruinedHelmetUsed false)

private def testPowerCell : Bool :=
  let cStrike := mkCard! "STRIKE_DEFECT" 1 10
  let cTempest := mkCard! "TEMPEST" 1 11
  let cClaw := mkCard! "CLAW" 1 12
  let cBoot1 := mkCard! "BOOT_SEQUENCE" 1 13
  let cBoot2 := mkCard! "BOOT_SEQUENCE" 1 14
  let p1 := mkPlayer 1 101 "DEFECT" 3 1 [] [cStrike, cTempest, cClaw, cBoot1, cBoot2]
    [{ modelId := ModelId.mkRelic "POWER_CELL" }]
  let cs0 := mkState [p1] [mkAlly 101 1 "DEFECT" 75 75] [mkEnemy 200]
  let cs1 := prepareSideTurn cs0 (vanillaBehaviorRegistry cs0) .player
  let piles1 := playerPiles cs1 1
  -- Turn 2 should be a no-op even with another 0-cost card in draw pile.
  let cClaw2 := mkCard! "CLAW" 1 15
  let p2 := mkPlayer 1 101 "DEFECT" 3 2 [] [cClaw2] [{ modelId := ModelId.mkRelic "POWER_CELL" }]
  let cs2 := prepareSideTurn (mkState [p2] [mkAlly 101 1 "DEFECT" 75 75] [mkEnemy 200])
    (vanillaBehaviorRegistry cs0) .player
  -- Full hand (10 cards) overflows into discard.
  let fullHand := (List.range 10).map (fun i => mkCard! "STRIKE_DEFECT" 1 (100 + i))
  let pFull := mkPlayer 1 101 "DEFECT" 3 1 fullHand [cClaw] [{ modelId := ModelId.mkRelic "POWER_CELL" }]
  let csFull := prepareSideTurn (mkState [pFull] [mkAlly 101 1 "DEFECT" 75 75] [mkEnemy 200])
    (vanillaBehaviorRegistry cs0) .player
  piles1.hand.length == 2 &&
    piles1.hand.head?.map (·.instanceId) == some 12 &&
    (piles1.hand.getLast?.map (·.instanceId) == some 13 || piles1.hand.getLast?.map (·.instanceId) == some 14) &&
    piles1.draw.length == 3 &&
    cs1.combatCardSelectionRng.map (·.counter) == some 2 &&
    (playerPiles cs2 1).hand.isEmpty && (playerPiles cs2 1).draw.length == 1 &&
    (playerPiles csFull 1).hand.length == 10 &&
    (playerPiles csFull 1).discard.map (·.instanceId) == [12]

private def testSymbioticVirus : Bool :=
  let p1 := mkPlayer 1 101 "DEFECT" (relics := [{ modelId := ModelId.mkRelic "SYMBIOTIC_VIRUS" }])
  let cs1 := mkState [p1] [mkAlly 101 1 "DEFECT" 75 75] [mkEnemy 200]
  let (after1, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player
  let orbs1 := ((after1.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs.map (·.kind))
  let cs2 := after1.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let (after2, _) := runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player
  let orbs2 := ((after2.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs.map (·.kind))
  orbs1 == [.dark] && orbs2 == [.dark]

private def testBigHat : Bool :=
  let p1 := mkPlayer 1 101 "NECROBINDER" (relics := [{ modelId := ModelId.mkRelic "BIG_HAT" }])
  let cs1 := mkState [p1] [mkAlly 101 1 "NECROBINDER" 66 66] [mkEnemy 200]
  let (after1, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player
  let hand1 := (playerPiles after1 1).hand
  let cs2 := after1.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let (after2, _) := runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player
  hand1.length == 2 &&
    hand1.all (·.hasKeyword .ethereal) &&
    hand1.head?.map (·.modelId) != hand1.tail?.bind (·.head?.map (·.modelId)) &&
    after1.combatCardGenerationRng.map (·.counter) == some 1 &&
    (playerPiles after2 1).hand.length == 2

private def testBookRepairKnife : Bool :=
  let p1 := mkPlayer 1 101 "NECROBINDER" (relics := [{ modelId := ModelId.mkRelic "BOOK_REPAIR_KNIFE" }])
  let dPow (oid : CreatureId) (amt : Int) : PowerInstance :=
    { instanceId := 40 + oid, modelId := doomId, ownerId := oid, powerType := .debuff, amount := amt }
  -- A. 2 normal doomed enemies -> +6 HP.
  let csA := mkState [p1] [mkAlly 101 1 "NECROBINDER" 40 70]
    [mkEnemy 200 10 10 (powers := [dPow 200 10]), mkEnemy 201 10 10 (powers := [dPow 201 15])]
  let afterA := triggerSideDoomKill csA (vanillaBehaviorRegistry csA) .enemy
  -- B. 1 normal + 1 minion -> only +3 HP.
  let minionPow : PowerInstance := { instanceId := 49, modelId := ModelId.mkPower "MINION_POWER", ownerId := 201, stackType := .single }
  let csB := mkState [p1] [mkAlly 101 1 "NECROBINDER" 40 70]
    [mkEnemy 200 10 10 (powers := [dPow 200 10]), mkEnemy 201 10 10 (powers := [dPow 201 10, minionPow])]
  let afterB := triggerSideDoomKill csB (vanillaBehaviorRegistry csB) .enemy
  -- C. 2 Reattach enemies: only 1 doomed -> 0 heal; both doomed simultaneously -> +6 heal.
  let rPow (oid : CreatureId) : PowerInstance :=
    { instanceId := 60 + oid, modelId := ModelId.mkPower "REATTACH_POWER", ownerId := oid, stackType := .single }
  let csC1 := mkState [p1] [mkAlly 101 1 "NECROBINDER" 40 70]
    [mkEnemy 200 10 10 (powers := [dPow 200 10, rPow 200]), mkEnemy 201 10 10 (powers := [rPow 201])]
  let afterC1 := triggerSideDoomKill csC1 (vanillaBehaviorRegistry csC1) .enemy
  let csC2 := mkState [p1] [mkAlly 101 1 "NECROBINDER" 40 70]
    [mkEnemy 200 10 10 (powers := [dPow 200 10, rPow 200]), mkEnemy 201 10 10 (powers := [dPow 201 10, rPow 201])]
  let afterC2 := triggerSideDoomKill csC2 (vanillaBehaviorRegistry csC2) .enemy
  -- D. END_OF_DAYS card kill -> +3 HP.
  let cEnd := mkCard! "END_OF_DAYS" 1 10
  let pD := mkPlayer 1 101 "NECROBINDER" 3 1 [cEnd] [] [{ modelId := ModelId.mkRelic "BOOK_REPAIR_KNIFE" }]
  let csD := mkState [pD] [mkAlly 101 1 "NECROBINDER" 40 70] [mkEnemy 200 20 20]
  let resD := execPlayCardHeadless vanillaEffectEnv csD 1 10 none
  afterA.enemies.isEmpty && (findCreature afterA 101).currentHp == 46 &&
    afterB.enemies.isEmpty && (findCreature afterB 101).currentHp == 43 &&
    (findCreature afterC1 101).currentHp == 40 &&
    (findCreature afterC2 101).currentHp == 46 &&
    resD.accepted && resD.error.isNone && (findCreature resD.combat 101).currentHp == 43

private def testBookmark : Bool :=
  let cRetain := { mkCard! "STRIKE_IRONCLAD" 1 10 with keywords := [.retain] }
  let cZero := { mkCard! "STRIKE_IRONCLAD" 1 11 with keywords := [.retain], energyCost := (CardEnergyCost.mkCanonical 1).setThisTurn 0 }
  let cFlush := mkCard! "DEFEND_IRONCLAD" 1 12
  let p1 := mkPlayer 1 101 "NECROBINDER" (hand := [cRetain, cZero, cFlush])
    (relics := [{ modelId := ModelId.mkRelic "BOOKMARK" }])
  let cs0 := mkState [p1] [mkAlly 101 1 "NECROBINDER"] [mkEnemy 200]
  match endPlayerTurnPhaseTwo cs0 (vanillaBehaviorRegistry cs0) with
  | .error _ => false
  | .ok (cs1, _) =>
      let piles := playerPiles cs1 1
      let kept10 := piles.hand.find? (·.instanceId == 10)
      let kept11 := piles.hand.find? (·.instanceId == 11)
      piles.hand.length == 2 &&
        piles.discard.map (·.instanceId) == [12] &&
        kept10.map (fun c => c.energyCost.getWithModifiers false CostModifiers.localOnly) == some 0 &&
        kept11.map (fun c => c.energyCost.getWithModifiers false CostModifiers.localOnly) == some 1

private def testUndyingSigil : Bool :=
  let p1 := mkPlayer 1 101 "NECROBINDER" (relics := [{ modelId := ModelId.mkRelic "UNDYING_SIGIL" }])
  let d10 : PowerInstance := { instanceId := 30, modelId := doomId, ownerId := 200, powerType := .debuff, amount := 10 }
  let d9 : PowerInstance := { instanceId := 31, modelId := doomId, ownerId := 201, powerType := .debuff, amount := 9 }
  let cs := mkState [p1] [mkAlly 101 1 "NECROBINDER" 70 70]
    [mkEnemy 200 10 10 (powers := [d10]), mkEnemy 201 10 10 (powers := [d9])]
  let reg := vanillaBehaviorRegistry cs
  let (_, rHalved) := damageSingleTarget cs reg 101 (Dec.ofNat 10) DamageProps.monsterMove (some 200) none
  let (_, rFull) := damageSingleTarget cs reg 101 (Dec.ofNat 10) DamageProps.monsterMove (some 201) none
  let (_, rUnpow) := damageSingleTarget cs reg 101 (Dec.ofNat 10) DamageProps.nonCardUnpowered (some 200) none
  rHalved.map (·.unblockedDamage) == [5] &&
    rFull.map (·.unblockedDamage) == [10] &&
    rUnpow.map (·.unblockedDamage) == [10]

private def testFencingManual : Bool :=
  let p1 := mkPlayer 1 101 "REGENT" (relics := [{ modelId := ModelId.mkRelic "FENCING_MANUAL" }])
  let cs1 := mkState [p1] [mkAlly 101 1 "REGENT" 75 75] [mkEnemy 200]
  let (after1, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player
  let blades1 := getSovereignBlades ((after1.findPlayer 1).bind (·.combatState) |>.getD default) false
  let cs2 := after1.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let (after2, _) := runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player
  let blades2 := getSovereignBlades ((after2.findPlayer 1).bind (·.combatState) |>.getD default) false
  blades1.map (·.baseDamage) == [Dec.ofInt 20] &&
    blades2.map (·.baseDamage) == [Dec.ofInt 20]

private def testOrangeDough : Bool :=
  let p1 := mkPlayer 1 101 "REGENT" (relics := [{ modelId := ModelId.mkRelic "ORANGE_DOUGH" }])
  let cs1 := mkState [p1] [mkAlly 101 1 "REGENT" 75 75] [mkEnemy 200]
  let (after1, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player
  let hand1 := (playerPiles after1 1).hand
  let reg := vanillaBehaviorRegistry after1
  let cs2 := after1.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let (after2, _) := runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player
  hand1.length == 2 &&
    hand1.all (fun c => (reg c.modelId).isColorlessCard) &&
    hand1.head?.map (·.modelId) != hand1.tail?.bind (·.head?.map (·.modelId)) &&
    (playerPiles after2 1).hand.length == 2

private def testConductorsBaton : Bool :=
  let cWah := mkCard! "WAH_BLAST" 1 10
  let cCho := mkCard! "CHO_BARBS" 1 11
  let cKi1 := mkCard! "KI_HOP" 1 12
  let cKi2 := mkCard! "KI_HOP" 1 13
  let p1 := mkPlayer 1 101 "FOOL" 6 1 [cWah, cCho, cKi1, cKi2] [] [{ modelId := ModelId.mkRelic "CONDUCTORS_BATON" }]
  let cs0 := { mkState [p1] [mkAlly 101 1 "FOOL" 70 70] [mkEnemy 200 100 100] with historyComplete := true }
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 10 none
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 11 none
  let noEarly := (findCreature r2.combat 101).getPowerAmount (ModelId.mkPower "CONDUCTORS_BATON_POWER") == 0
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 12 (some 200)
  let r4 := execPlayCardHeadless vanillaEffectEnv r3.combat 1 13 (some 200)
  let hasPower := (findCreature r4.combat 101).getPowerAmount (ModelId.mkPower "CONDUCTORS_BATON_POWER") == 1
  let (_, hitPow) := damageSingleTarget r4.combat (vanillaBehaviorRegistry r4.combat) 101
    (Dec.ofNat 20) DamageProps.monsterMove (some 200) none
  let (_, hitUnpow) := damageSingleTarget r4.combat (vanillaBehaviorRegistry r4.combat) 101
    (Dec.ofNat 20) DamageProps.nonCardUnpowered (some 200) none
  let nextTurnPrep := prepareSideTurn r4.combat (vanillaBehaviorRegistry r4.combat) .player
  let (nextTurnStart, _) := runSideTurnStartLifecycle nextTurnPrep (vanillaBehaviorRegistry nextTurnPrep) .player
  let batonRelic := (nextTurnStart.findPlayer 1).bind (·.relics.find? (·.modelId == ModelId.mkRelic "CONDUCTORS_BATON"))
  let okPlay := fun (r : HeadlessCardResult) => r.accepted && r.error.isNone
  okPlay r1 && okPlay r2 && okPlay r3 && okPlay r4 && noEarly && hasPower &&
    hitPow.map (fun r => (r.blockedDamage, r.unblockedDamage)) == [(8, 7)] &&
    hitUnpow.map (fun r => (r.blockedDamage, r.unblockedDamage)) == [(8, 12)] &&
    (findCreature nextTurnStart 101).getPowerAmount (ModelId.mkPower "CONDUCTORS_BATON_POWER") == 0 &&
    batonRelic.any (fun r =>
      (r.internalData.getNatListD InternalKey.conductorsBatonPaidCompletions []).isEmpty)

private def testExerciseMat : Bool :=
  let p1 := mkPlayer 1 101 "FOOL" (relics := [{ modelId := ModelId.mkRelic "EXERCISE_MAT" }])
  let cs1 := mkState [p1] [mkAlly 101 1 "FOOL" 70 70] [mkEnemy 200]
  let (after1, _) := runSideTurnStartLifecycle cs1 (vanillaBehaviorRegistry cs1) .player
  let cs2 := after1.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := 2 } }
  let (after2, _) := runSideTurnStartLifecycle cs2 (vanillaBehaviorRegistry cs2) .player
  (findCreature after1 101).getPowerAmount stretchPowerId == 6 &&
    (findCreature after2 101).getPowerAmount stretchPowerId == 6

private def testOcarina : Bool :=
  let p1 := { mkPlayer 1 101 "FOOL" (relics := [{ modelId := ModelId.mkRelic "OCARINA" }]) with
    potions := [some { modelId := ModelId.mkPotion "BOTTLED_SONG" }, none, none] }
  -- The union and the Ki-only pool both select Ki Whip; Wah and Cho independently select Wah Cho.
  let cs0 := mkState [p1] [mkAlly 101 1 "FOOL" 70 70] [mkEnemy 200] (seed := 393)
  let r1 := setupPlayerTurn cs0 (vanillaBehaviorRegistry cs0) 1 0
  let p2 := mkPlayer 1 101 "FOOL" (turnNumber := 2) (relics := [{ modelId := ModelId.mkRelic "OCARINA" }])
  let cs2 := mkState [p2] [mkAlly 101 1 "FOOL" 70 70] [mkEnemy 200]
  let r2 := setupPlayerTurn cs2 (vanillaBehaviorRegistry cs2) 1 0
  match r1, r2 with
  | .ok s1, .ok s2 => Id.run do
      let hand1 := (playerPiles s1 1).hand
      let .ok { combat := afterSong, .. } := execUsePotionHeadless vanillaEffectEnv s1 1 0 none | return false
      let reg := vanillaBehaviorRegistry afterSong
      return hand1.length == 1 && hand1.all (·.hasTag .ki) &&
        s1.combatCardGenerationRng.map (·.counter) == some 1 &&
        afterSong.combatCardGenerationRng.map (·.counter) == some 4 &&
        (playerPiles afterSong 1).hand.map (fun c => (c.modelId.entry, effectiveEnergyCost afterSong reg c)) ==
          [("KI_WHIP", 1), ("WAH_CHO", 0), ("WAH_CHO", 0), ("KI_WHIP", 0)] &&
        (playerPiles s2 1).hand.isEmpty && s2.combatCardGenerationRng == cs2.combatCardGenerationRng
  | _, _ => false

def allClassRelicTests : List (String × Bool) :=
  [ ("class_relic_brimstone", testBrimstone)
  , ("class_relic_paper_phrog", testPaperPhrog)
  , ("class_relic_paper_krane", testPaperKrane)
  , ("class_relic_red_skull", testRedSkull)
  , ("class_relic_ruined_helmet", testRuinedHelmet)
  , ("class_relic_power_cell", testPowerCell)
  , ("class_relic_symbiotic_virus", testSymbioticVirus)
  , ("class_relic_big_hat", testBigHat)
  , ("class_relic_book_repair_knife", testBookRepairKnife)
  , ("class_relic_bookmark", testBookmark)
  , ("class_relic_undying_sigil", testUndyingSigil)
  , ("class_relic_fencing_manual", testFencingManual)
  , ("class_relic_orange_dough", testOrangeDough)
  , ("class_relic_conductors_baton", testConductorsBaton)
  , ("class_relic_exercise_mat", testExerciseMat)
  , ("class_relic_ocarina", testOcarina)
  ]

end Sts2Tests.ClassRelicTests
