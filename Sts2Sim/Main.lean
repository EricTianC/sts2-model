/-
  Executable Simulator & `.NET 9` Differential Test Runner (`lake exe sts2sim`).
  Default: executable regression suite. `--diff` runs the .NET reference vectors.
  `--inspect` and `--export-sample-trace` use wire schema v1.
  `--observe-combat` replays scoped observations; native save audits do not simulate.
-/
import Sts2Model
import Sts2Sim.ObservedCombat
import Sts2Sim.RunHistoryAudit
import Sts2Sim.ActMapAudit
import Sts2Sim.SilentRL
import Sts2Sim.VantomFixture
import Sts2Sim.PaelFixture
import Sts2Sim.TunnelerFixture
import Sts2Sim.InsatiableFixture
import Sts2Sim.AeonglassFixture
import Sts2Sim.NonupeipeFixture
import Sts2Sim.OvergrowthFixture
import Sts2Sim.SilentVictoryFixture
import Sts2Sim.NativeRewardsFixture
import Sts2Sim.NativeMerchantFixture

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Multiplayer
open Sts2Model.Sim
open Sts2Model.Replay
open Sts2Model.Mechanics
open Sts2Model.Run
open Sts2Model.Catalog
open Sts2Model.Sim.Generated
open Sts2Model.Examples
open Sts2Model.Examples.ReplayAnalyzer

private def parseUInt64! (s : String) : UInt64 :=
  match s.toNat? with
  | some n => UInt64.ofNat n
  | none   => 0

private def parseInt! (s : String) : Int :=
  match s.toInt? with
  | some n => n
  | none   => 0

private def parseNat! (s : String) : Nat :=
  match s.toNat? with
  | some n => n
  | none   => 0

private def parseCsvInts (s : String) : List Int :=
  if s.trimAscii.isEmpty then []
  else (s.splitOn ",").map (fun tok => parseInt! tok.trimAscii.toString)

private def parseCsvStrings (s : String) : List String :=
  if s.trimAscii.isEmpty then []
  else (s.splitOn ",").map (fun tok => tok.trimAscii.toString)

private def evalCombatCostSeed (seedStr : String) : String :=
  toString ((RunRngSet.ofSeed (parseUInt64! seedStr)).combatEnergyCosts.nextULong).1

private def evalNativeRunStreams (seedStr slotStr : String) : String :=
  let seed := parseUInt64! seedStr
  let r := RunRngSet.fromNativeSeed seed
  let p := PlayerRngSet.fromNativeSeed seed (parseNat! slotStr)
  let streams := [r.upfront, r.shuffle, r.unknownMap, r.combatCardGeneration, r.combatPotionGeneration,
    r.combatCardSelection, r.combatEnergyCosts, r.combatTargets, r.monsterAi, r.niche, r.combatOrbs,
    r.treasureRoomRelics, p.rewards, p.shops, p.transformations, p.nonCombatGeneration]
  String.intercalate "," (streams.map (fun rng => toString rng.nextULong.1))

private def evalRngSeq (seedStr countStr : String) : String :=
  let seed := parseUInt64! seedStr
  let count := parseNat! countStr
  let rec go (n : Nat) (rng : Rng) (acc : List String) : List String :=
    match n with
    | 0 => acc
    | k + 1 =>
        let (u, rng1) := rng.nextULong
        let (i100, rng2) := rng1.nextInt 100
        let (b, rng3) := rng2.nextBool
        let (d, rng4) := rng3.nextDouble
        let item := s!"{u},{i100},{if b then 1 else 0},{d.toBits}"
        go k rng4 (acc ++ [item])
  String.intercalate ";" (go count (Rng.ofSeed seed) [])

private def evalRngShuffle (seedStr listStr : String) : String :=
  let seed := parseUInt64! seedStr
  let xs := parseCsvInts listStr
  let (out, _) := Rng.unstableShuffle xs (Rng.ofSeed seed)
  String.intercalate "," (out.map toString)

private def evalRelicBagRemove : String :=
  let relic := ModelId.mkRelic
  let a := relic "A"
  let b := relic "B"
  let bag : RelicGrabBag := {
    common := [a, b, relic "H", a, b], uncommon := [relic "C", a], rare := [a, a],
    shop := [relic "D", a], event := [a, relic "E"], ancient := [relic "F", a], fallback := [a, b] }
  let next := bag.removeRelic a
  let ids := fun xs : List ModelId => String.intercalate "," (xs.map (·.entry))
  let front := (next.pullFromFront .rare).2
  let back := (next.pullFromBack .rare).2
  let deques := [next.common, next.uncommon, next.rare, next.shop, next.event, next.ancient]
  let item := fun (v : Option ModelId) => v.elim "-" (·.entry)
  let event := (next.pullFromFront .event).2
  let ancient := (next.pullFromBack .ancient).2
  let (filtered, picked) := next.pullFromBackMatching .shop (fun id => id == b || id.entry == "C")
  s!"{String.intercalate ";" (deques.map ids)}|{ids next.fallback}|{item front}|{item back}|{item event},{item ancient}|{item picked}:{ids filtered.common}:{ids filtered.shop}"

private def evalDmgPipe (fields : List String) : String :=
  let base := parseInt! (fields[1]?.getD "0")
  let mask := parseNat! (fields[2]?.getD "0")
  let str := parseInt! (fields[3]?.getD "0")
  let vuln := parseNat! (fields[4]?.getD "0") == 1
  let phrog := parseNat! (fields[5]?.getD "0") == 1
  let weak := parseNat! (fields[6]?.getD "0") == 1
  let lateMulS2 := parseInt! (fields[7]?.getD "100")
  let capVal := parseInt! (fields[8]?.getD "-1")
  let props := ValueProp.ofBitmask mask
  let dPows : List PowerInstance :=
    (if str != 0 then [{ instanceId := 10, modelId := ModelId.mkPower "STRENGTH_POWER", ownerId := 100, allowNegative := true, amount := str }] else []) ++
    (if weak then [{ instanceId := 11, modelId := ModelId.mkPower "WEAK_POWER", ownerId := 100, powerType := .debuff, amount := 1 }] else []) ++
    (if lateMulS2 != 100 || capVal ≥ 0 then [{ instanceId := 12, modelId := ⟨"DIFF", "DMG_MOD"⟩, ownerId := 200, amount := 1 }] else [])
  let tPows : List PowerInstance :=
    if vuln then [{ instanceId := 20, modelId := ModelId.mkPower "VULNERABLE_POWER", ownerId := 200, powerType := .debuff, amount := 1 }] else []
  let dealer : Creature := { id := 100, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1, currentHp := 80, maxHp := 80, powers := dPows }
  let target : Creature := { id := 200, modelId := ModelId.mkMonster "JAW", side := .enemy, currentHp := 100, maxHp := 100, powers := tPows }
  let relics : List RelicInstance := if phrog then [{ modelId := ModelId.mkRelic "PAPER_PHROG" }] else []
  let player : Player := { playerId := 1, creatureId := 100, characterId := ModelId.mkCharacter "IRONCLAD", relics := relics }
  let cs : CombatState := { allies := [dealer], enemies := [target], players := [player] }
  let modBehavior : HookBehavior :=
    { HookBehavior.neutral with
      modifyDamageMultiplicativeLate := fun _ _ _ pr _ _ =>
        if lateMulS2 != 100 && pr.isPoweredAttack then Dec.ofScaled lateMulS2 2 else Dec.one
      modifyDamageCap := fun _ t _ _ _ =>
        if capVal ≥ 0 && (t.map (·.id)) == some 200 then Dec.ofInt capVal else Dec.maxDecimal }
  let reg : BehaviorRegistry := fun mid =>
    if mid == ⟨"DIFF", "DMG_MOD"⟩ then modBehavior else builtinBehaviorRegistry cs mid
  let (d, _) := modifyDamage cs reg (some target) (some dealer) (Dec.ofInt base) props none
  s!"{d.truncate}|{Dec.format d}"

private def evalBlkPipe (fields : List String) : String :=
  let base := parseInt! (fields[1]?.getD "0")
  let mask := parseNat! (fields[2]?.getD "0")
  let dex := parseInt! (fields[3]?.getD "0")
  let frail := parseNat! (fields[4]?.getD "0") == 1
  let props := ValueProp.ofBitmask mask
  let pows : List PowerInstance :=
    (if dex != 0 then [{ instanceId := 10, modelId := ModelId.mkPower "DEXTERITY_POWER", ownerId := 100, allowNegative := true, amount := dex }] else []) ++
    (if frail then [{ instanceId := 11, modelId := ModelId.mkPower "FRAIL_POWER", ownerId := 100, powerType := .debuff, amount := 1 }] else [])
  let target : Creature := { id := 100, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1, currentHp := 80, maxHp := 80, powers := pows }
  let cs : CombatState := { allies := [target], players := [{ playerId := 1, creatureId := 100, characterId := ModelId.mkCharacter "IRONCLAD" }] }
  let dummyCard : CardInstance :=
    { instanceId := 1, modelId := ModelId.mkCard "DEFEND_IRONCLAD", ownerId := 1, cardType := .skill, rarity := .basic
    , targetType := .self, energyCost := CardEnergyCost.mkCanonical 1, baseBlock := Dec.ofInt base }
  let cardArg := if props.isCardOrMonsterMove then some dummyCard else none
  let (b, _) := modifyBlock cs (builtinBehaviorRegistry cs) target (Dec.ofInt base) props cardArg
  s!"{b.truncate}|{Dec.format b}"

private def evalCreatureDmg (fields : List String) : String :=
  let tHp := parseNat! (fields[1]?.getD "50")
  let tBlk := parseNat! (fields[2]?.getD "0")
  let ostyHp := parseNat! (fields[3]?.getD "0")
  let mask := parseNat! (fields[4]?.getD "8")
  let rawDmg := parseInt! (fields[5]?.getD "0")
  let intang := parseNat! (fields[6]?.getD "0") == 1
  let props := ValueProp.ofBitmask mask
  let tPows : List PowerInstance :=
    if intang then [{ instanceId := 30, modelId := ModelId.mkPower "INTANGIBLE_POWER", ownerId := 100, amount := 1 }] else []
  let target : Creature :=
    { id := 100, modelId := ModelId.mkCharacter "NECROBINDER", side := .player, playerId := some 1
    , currentHp := tHp, maxHp := max tHp 100, block := tBlk, powers := tPows }
  let dealer : Creature := { id := 200, modelId := ModelId.mkMonster "M", side := .enemy, currentHp := 50, maxHp := 50 }
  let allies0 :=
    if ostyHp > 0 then
      let osty : Creature :=
        { id := 101, modelId := ostyMonsterModelId, side := .player, petOwnerId := some 1
        , currentHp := ostyHp, maxHp := max ostyHp 100
        , powers := [{ instanceId := 31, modelId := dieForYouPowerModelId, ownerId := 101, powerType := .buff, stackType := .single, amount := 1 }] }
      [target, osty]
    else [target]
  let player : Player :=
    { playerId := 1, creatureId := 100, characterId := ModelId.mkCharacter "NECROBINDER"
    , combatState := some { petIds := if ostyHp > 0 then [101] else [] } }
  let cs : CombatState := { allies := allies0, enemies := [dealer], players := [player] }
  let reg : BehaviorRegistry := fun mid =>
    if mid == dieForYouPowerModelId then dieForYouBehavior cs else builtinBehaviorRegistry cs mid
  let (cs', resList) := damageSingleTarget cs reg 100 (Dec.ofInt rawDmg) props (some 200) none
  let finalTHp := (cs'.findCreature 100).map (·.currentHp) |>.getD 0
  let finalTBlk := (cs'.findCreature 100).map (·.block) |>.getD 0
  let finalOstyHp := if ostyHp > 0 then (cs'.findCreature 101).map (·.currentHp) |>.getD 0 else 0
  let totalUnblk := resList.foldl (fun acc r => acc + r.unblockedDamage) 0
  let totalBlk := resList.foldl (fun acc r => acc + r.blockedDamage) 0
  let totalOver := resList.foldl (fun acc r => acc + r.overkillDamage) 0
  let tKilled := if resList.any (fun r => r.receiverId == 100 && r.wasTargetKilled) then 1 else 0
  let oKilled := if resList.any (fun r => r.receiverId == 101 && r.wasTargetKilled) then 1 else 0
  s!"{finalTHp},{finalTBlk},{finalOstyHp},{totalUnblk},{totalBlk},{totalOver},{tKilled},{oKilled}"

private def evalPowerStack (fields : List String) : String :=
  let existAmt := parseInt! (fields[1]?.getD "0")
  let applyAmt := parseInt! (fields[2]?.getD "0")
  let isSingle := parseNat! (fields[3]?.getD "0") == 1
  let allowNeg := parseNat! (fields[4]?.getD "0") == 1
  let artAmt := parseNat! (fields[5]?.getD "0")
  let isDebuff := parseNat! (fields[6]?.getD "0") == 1
  let pType := if isDebuff then PowerType.debuff else PowerType.buff
  let sType := if isSingle then PowerStackType.single else PowerStackType.counter
  let tmpl : PowerInstance :=
    { instanceId := 0, modelId := ⟨"DIFF", "TEST_POWER"⟩, ownerId := 100
    , powerType := pType, stackType := sType, allowNegative := allowNeg }
  let initPows : List PowerInstance :=
    (if existAmt != 0 then [{ tmpl with instanceId := 10, amount := existAmt }] else []) ++
    (if artAmt > 0 then [{ instanceId := 11, modelId := ModelId.mkPower "ARTIFACT_POWER", ownerId := 100, powerType := .buff, stackType := .counter, amount := artAmt }] else [])
  let target : Creature := { id := 100, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1, currentHp := 80, maxHp := 80, powers := initPows }
  let applier : Creature := { id := 200, modelId := ModelId.mkMonster "M", side := .enemy, currentHp := 50, maxHp := 50 }
  let cs : CombatState := { allies := [target], enemies := [applier], players := [{ playerId := 1, creatureId := 100, characterId := ModelId.mkCharacter "IRONCLAD" }] }
  let (cs', _) := applyPower cs (builtinBehaviorRegistry cs) tmpl 100 (Dec.ofInt applyAmt) (some 200)
  let tAfter := cs'.findCreature 100
  let pAfter := tAfter.bind (·.getPower ⟨"DIFF", "TEST_POWER"⟩)
  let finalAmt := pAfter.map (·.amount) |>.getD 0
  let removed := if pAfter.isNone then 1 else 0
  let artRem := (tAfter.map (·.getPowerAmount (ModelId.mkPower "ARTIFACT_POWER"))).getD 0
  s!"{finalAmt},{removed},{artRem}"

private def evalCardCost (fields : List String) : String :=
  let baseCost := parseInt! (fields[1]?.getD "1")
  let costsX := parseNat! (fields[2]?.getD "0") == 1
  let energy := parseNat! (fields[3]?.getD "3")
  let stars := parseNat! (fields[4]?.getD "0")
  let starCost := parseInt! (fields[5]?.getD "0")
  let modType := parseNat! (fields[6]?.getD "0")
  let modAmt := parseInt! (fields[7]?.getD "0")
  let excessStars := parseNat! (fields[8]?.getD "0") == 1
  let hookDelta := parseInt! (fields[9]?.getD "0")
  let localMods : List LocalCostModifier :=
    if modType == 1 then [{ amount := modAmt, costType := .absolute, expiration := LocalCostModifierExpiration.endOfCombat }]
    else if modType == 2 then [{ amount := modAmt, costType := .relative, expiration := LocalCostModifierExpiration.endOfCombat }]
    else []
  let eCost : CardEnergyCost := { canonical := baseCost, baseCost := baseCost, costsX := costsX, localModifiers := localMods }
  let card : CardInstance :=
    { instanceId := 50, modelId := ModelId.mkCard "STRIKE_IRONCLAD", ownerId := 1
    , cardType := .attack, rarity := .common, targetType := .anyEnemy
    , energyCost := eCost, baseStarCost := starCost }
  let pcs : PlayerCombatState := { energy := energy, baseMaxEnergy := 3, stars := stars }
  let player : Player := { playerId := 1, creatureId := 100, characterId := ModelId.mkCharacter "REGENT", combatState := some pcs }
  let cHero : Creature := { id := 100, modelId := ModelId.mkCharacter "REGENT", side := .player, playerId := some 1, currentHp := 80, maxHp := 80 }
  let cs : CombatState := { allies := [cHero], players := [player], modifiers := [⟨"DIFF", "COST_MOD"⟩] }
  let costBeh : HookBehavior :=
    { HookBehavior.neutral with
      modifyEnergyCostInCombat := fun _ _ c => Dec.add c (Dec.ofInt hookDelta)
      shouldPayExcessEnergyCostWithStars := fun _ _ => excessStars }
  let reg : BehaviorRegistry := fun mid => if mid == ⟨"DIFF", "COST_MOD"⟩ then costBeh else HookBehavior.neutral
  let eff := if costsX then (energy : Int) else effectiveEnergyCost cs reg card
  let (eReq, sReq, _) := pcs.checkResourcesFor eff starCost excessStars
  let (ok, _) := canPlay cs reg 1 card .none
  s!"{eff},{if ok then 1 else 0},{eReq},{sReq}"

private def evalPotionRewardOdds (samples : String) : String :=
  let format (sample : Float32) (room : RoomType) :=
    let (dropped, after) := PotionRewardOdds.rollFromSample {} room sample
    s!"{if dropped then 1 else 0},{after.currentValue.toBits}"
  String.intercalate "|" <| (samples.splitOn ",").map fun word =>
    let sample := Float32.ofBits (parseNat! word).toUInt32
    s!"{format sample .monster}:{format sample .elite}"

private def evalRarityOdds (fields : List String) : String :=
  let seed := parseUInt64! (fields[1]?.getD "1")
  let scarcity := parseNat! (fields[2]?.getD "0") == 1
  let typeCode := parseNat! (fields[3]?.getD "0")
  let numRolls := parseNat! (fields[4]?.getD "10")
  let ot : CardRarityOddsType := match typeCode with
    | 0 => .regularEncounter
    | 1 => .eliteEncounter
    | 2 => .bossEncounter
    | 3 => .shop
    | 4 => .uniform
    | 5 => .blitz
    | _ => .blitzNeow
  let rec go (k : Nat) (o : CardRarityOddsF32) (r : Rng) (acc : List String) : List String × Float32 :=
    match k with
    | 0 => (acc, o.currentValue)
    | m + 1 =>
        let (rar, o', r') := o.roll ot r
        let ch := match rar with
          | .rare     => "R"
          | .uncommon => "U"
          | _         => "C"
        go m o' r' (acc ++ [ch])
  let (seq, finalOff) := go numRolls { currentValue := (-0.05 : Float32), isScarcity := scarcity } (Rng.ofSeed seed) []
  s!"{String.intercalate "" seq}|{finalOff.toBits}"

private def evalModSort (fields : List String) : String :=
  let ids := parseCsvStrings (fields[1]?.getD "")
  let reg := ids.foldl (fun r id => r.subscribeCombatHooks id []) ModHookRegistry.empty
  String.intercalate "," (reg.combatSubscribers.map (·.id))

private def evalQueueSet (fields : List String) : String :=
  let pids := (parseCsvStrings (fields[1]?.getD "1,2")).map parseNat!
  let opsStr := fields[2]?.getD ""
  let ops := if opsStr.trimAscii.isEmpty then [] else opsStr.splitOn ";"
  let initQs := (ActionQueueSet.init pids).combatStarted
  let (finalQs, picked) := ops.foldl (fun (qs, pAcc) rawOp =>
    let tok := rawOp.trimAscii.toString
    if tok.isEmpty then (qs, pAcc)
    else
      let ps := tok.splitOn ","
      match ps[0]? with
      | some "ENQ" =>
          let pid := parseNat! (ps[1]?.getD "1")
          let tCode := parseNat! (ps[2]?.getD "2")
          let pDriven := parseNat! (ps[3]?.getD "1") == 1
          let isPlay := parseNat! (ps[4]?.getD "1") == 1
          let atp : GameActionType := match tCode with
            | 0 => .none
            | 1 => .combat
            | 2 => .combatPlayPhaseOnly
            | 3 => .nonCombat
            | _ => .any
          let pl : ReplayActionPayload := if isPlay then .playCard 1001 none else .endPlayerTurn true
          ((qs.enqueue pid atp pDriven isPlay pl).1, pAcc)
      | some "PICK" =>
          let (qs1, opt) := qs.getReadyAction
          let aid : Int := match opt with | some a => (a.actionId : Int) | none => -1
          (qs1, pAcc ++ [aid])
      | some "EXEC" =>
          let aid := parseNat! (ps[1]?.getD "0")
          (qs.beginExecuting aid, pAcc)
      | some "PAUSE" =>
          let aid := parseNat! (ps[1]?.getD "0")
          let cpc := parseNat! (ps[2]?.getD "0") == 1
          ((qs.pauseActionForPlayerChoice aid { cancelPlayCardActions := cpc }).1, pAcc)
      | some "RESUME" =>
          let oldId := parseNat! (ps[1]?.getD "0")
          ((qs.resumeAction oldId).1, pAcc)
      | some "POP" =>
          let aid := parseNat! (ps[1]?.getD "0")
          (qs.popAction aid, pAcc)
      | some "CANCELPD" =>
          (qs.startCancellingAllPlayerDrivenCombatActions, pAcc)
      | some "CEND" =>
          (qs.combatEnded, pAcc)
      | some "CSTART" =>
          (qs.combatStarted, pAcc)
      | some "PPAUSED" =>
          let flg := parseNat! (ps[1]?.getD "1") == 1
          let qs1 := if flg then qs.pauseAllPlayerQueues else qs.unpauseAllPlayerQueues
          (qs1, pAcc)
      | _ => (qs, pAcc)) (initQs, [])
  let pickedStr := String.intercalate "," (picked.map toString)
  let remStr := String.intercalate "," (finalQs.queues.map fun q => toString q.actions.length)
  s!"{finalQs.nextActionId}|{pickedStr}|{finalQs.canceledCount}|{remStr}"

private def evalTimelineSeek (fields : List String) : String :=
  let seed := parseUInt64! (fields[1]?.getD "1")
  let enemyHp := max 1 (parseNat! (fields[2]?.getD "50"))
  let stride := max 1 (parseNat! (fields[3]?.getD "2"))
  let actsStr := fields[4]?.getD ""
  let acts := if actsStr.trimAscii.isEmpty then [] else actsStr.splitOn ";"
  let mkC (cid : CardInstanceId) (pid : PlayerId) (entry : String) (cost : Int)
      (ct : CardType := .attack) (tt : TargetType := .anyEnemy) (upg : Nat := 0) : CardInstance :=
    { instanceId := cid, modelId := ModelId.mkCard entry, ownerId := pid
    , cardType := ct, rarity := .common, targetType := tt
    , energyCost := CardEnergyCost.mkCanonical cost, upgradeLevel := upg }
  let p1Hand :=
    [ mkC 1001 1 "BASH" 2
    , mkC 1002 1 "STRIKE_IRONCLAD" 1
    , mkC 1003 1 "TWIN_STRIKE" 1 ]
  let p2Hand :=
    [ mkC 2001 2 "DEFEND_IRONCLAD" 1 .skill .self
    , mkC 2002 2 "STRIKE_IRONCLAD" 1 .attack .anyEnemy 1
    , mkC 2003 2 "UPPERCUT" 2 ]
  let cP1 : Creature := { id := 101, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1, currentHp := 80, maxHp := 80 }
  let cP2 : Creature := { id := 102, modelId := ModelId.mkCharacter "SILENT", side := .player, playerId := some 2, currentHp := 70, maxHp := 70 }
  let cEnemy : Creature :=
    { id := 200, modelId := ModelId.mkMonster "COOP_GUARDIAN", side := .enemy
    , currentHp := enemyHp, maxHp := enemyHp
    , monster := some { modelId := ModelId.mkMonster "COOP_GUARDIAN", currentMoveId := "SLAM" } }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , potions := [some { modelId := ModelId.mkPotion "FIRE_POTION" }]
    , combatState := some { energy := 5, baseMaxEnergy := 3, piles := { hand := p1Hand } } }
  let p2 : Player :=
    { playerId := 2, creatureId := 102, characterId := ModelId.mkCharacter "SILENT"
    , combatState := some { energy := 5, baseMaxEnergy := 3, piles := { hand := p2Hand } } }
  let cs : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1, cP2], enemies := [cEnemy], players := [p1, p2]
    , rng := Rng.ofSeed seed, nextInstanceId := 1000 }
  let initSt : TimelineState :=
    { combat := some cs
    , queueSet := (ActionQueueSet.init [1, 2]).combatStarted
    , choiceSync := PlayerChoiceSynchronizer.init [1, 2] }
  let evs : List TimelineEvent := acts.zipIdx.filterMap fun (rawTok, idx) =>
    let tok := rawTok.trimAscii.toString
    match tok with
    | "P1_BASH" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 1, kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.playCard 1001 (some 200)) } }
    | "P1_STRIKE" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 1, kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.playCard 1002 (some 200)) } }
    | "P1_TWIN" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 1, kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.playCard 1003 (some 200)) } }
    | "P1_FPOT" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 1, kind := .combat { eventType := .gameAction, playerId := some 1, payload := some (.usePotion 0 (some 200)) } }
    | "P2_DEF" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 2, kind := .combat { eventType := .gameAction, playerId := some 2, payload := some (.playCard 2001 none) } }
    | "P2_STRIKEP" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 2, kind := .combat { eventType := .gameAction, playerId := some 2, payload := some (.playCard 2002 (some 200)) } }
    | "P2_UPPER" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 2, kind := .combat { eventType := .gameAction, playerId := some 2, payload := some (.playCard 2003 (some 200)) } }
    | "END_ROUND" => some { seqIdx := idx, roundNumber := 1, actorPlayerId := 1, kind := .endRoundAndRunEnemies }
    | _ => none
  let archive := buildArchive vanillaEffectEnv initSt evs stride 1
  let mid := evs.length / 2
  let s0 := seek vanillaEffectEnv archive 0
  let sMid := seek vanillaEffectEnv archive mid
  let sFin := seek vanillaEffectEnv archive evs.length
  let fullMid := replayEvents vanillaEffectEnv initSt (evs.take mid)
  let fullFin := replayEvents vanillaEffectEnv initSt evs
  let m0 := s0 == initSt && computeStateChecksum s0 == computeStateChecksum initSt
  let mm := sMid == fullMid && computeStateChecksum sMid == computeStateChecksum fullMid
  let mf := sFin == fullFin && computeStateChecksum sFin == computeStateChecksum fullFin
  let csum := computeStateChecksum fullFin
  let (eHp, p1Hp, p2Hp, p1E, p2E) := match fullFin.combat with
    | none => (0, 0, 0, 0, 0)
    | some c =>
        ( (c.findCreature 200).map Creature.currentHp |>.getD 0
        , (c.findCreature 101).map Creature.currentHp |>.getD 0
        , (c.findCreature 102).map Creature.currentHp |>.getD 0
        , ((c.findPlayer 1).bind Player.combatState).map PlayerCombatState.energy |>.getD 0
        , ((c.findPlayer 2).bind Player.combatState).map PlayerCombatState.energy |>.getD 0 )
  s!"{eHp},{p1Hp},{p2Hp},{p1E},{p2E}|{csum}|{if m0 then 1 else 0},{if mm then 1 else 0},{if mf then 1 else 0}"

private def evalTraceJson (fields : List String) : String :=
  let rawJson := fields[1]?.getD ""
  match parseTraceJson rawJson >>= fun b => (decodeArchiveBundle vanillaEffectEnv b).map (fun a => (b, a)) with
  | .error e => s!"ERR:{e}"
  | .ok (bundle, arch) =>
      let n := arch.events.length
      let mid := n / 2
      let s0 := seek vanillaEffectEnv arch 0
      let sMid := seek vanillaEffectEnv arch mid
      let sFin := seek vanillaEffectEnv arch n
      if let some error := sFin.actionError then s!"ERR:{error}" else
      let c0 := computeStateChecksum s0
      let cMid := computeStateChecksum sMid
      let cFin := computeStateChecksum sFin
      let rtOk :=
        let rtJson := serializeTraceJson (encodeArchiveBundle arch bundle.keyframeStride) false
        match parseTraceJson rtJson >>= fun b2 => (decodeArchiveBundle vanillaEffectEnv b2).map (fun a2 => (b2, a2)) with
        | .error _ => false
        | .ok (b2, a2) =>
            let audit := verifyTraceChecksums vanillaEffectEnv a2 b2.expectedChecksums
            audit.allMatched &&
            computeStateChecksum (seek vanillaEffectEnv a2 0) == c0 &&
            computeStateChecksum (seek vanillaEffectEnv a2 mid) == cMid &&
            computeStateChecksum (seek vanillaEffectEnv a2 n) == cFin
      let (eHp, p1Hp, p2Hp, p1E, p2E) := match sFin.combat with
        | none => (0, 0, 0, 0, 0)
        | some c =>
            ( (c.findCreature 200).map Creature.currentHp |>.getD 0
            , (c.findCreature 101).map Creature.currentHp |>.getD 0
            , (c.findCreature 102).map Creature.currentHp |>.getD 0
            , ((c.findPlayer 1).bind Player.combatState).map PlayerCombatState.energy |>.getD 0
            , ((c.findPlayer 2).bind Player.combatState).map PlayerCombatState.energy |>.getD 0 )
      s!"{eHp},{p1Hp},{p2Hp},{p1E},{p2E}|{c0},{cMid},{cFin}|{if rtOk then 1 else 0}"

private def evalArrowTrace (fields : List String) : String := Id.run do
  let parsed := parseTraceJson (fields[1]?.getD "") >>= decodeArchiveBundle vanillaEffectEnv
  match parsed with
  | .error e => return s!"ERR:{e}"
  | .ok archive =>
      let final := seek vanillaEffectEnv archive archive.events.length
      if let some e := final.actionError then return s!"ERR:{e}"
      let some cs := final.combat | return "ERR:missing combat"
      let ids := fun xs : List CardInstance =>
        if xs.isEmpty then "-" else String.intercalate "," (xs.map (toString ∘ CardInstance.instanceId))
      let players := cs.players.map fun p =>
        let pcs := p.combatState.getD {}
        let block := (cs.findCreature p.creatureId).elim 0 Creature.block
        let arrows := if pcs.arrows.isEmpty then "-" else String.ofList (pcs.arrows.map fun arrow =>
          let c := match arrow.status with | .retrieved => 'r' | .away => 'a' | .destroyed => 'd'
          if arrow.destroyAfterImpaled then c.toUpper else c)
        s!"{p.playerId}:{pcs.energy}:{block}:{arrows}:{ids pcs.piles.hand}:{ids pcs.piles.discard}"
      let enemies := cs.enemies.map fun enemy =>
        let attached := enemy.powers.filterMap fun power => do
          let a ← power.impaled
          let applier ← power.applierId
          let slots := String.intercalate "+" (a.slots.map toString)
          some s!"{applier}@{a.hitCounter}@{slots}"
        let powers := if attached.isEmpty then "-" else String.intercalate "," attached
        s!"{enemy.id}:{enemy.currentHp}:{enemy.block}:{powers}"
      let escaped := if cs.escapedCreatures.isEmpty then "" else
        "|escaped:" ++ String.intercalate ";" (cs.escapedCreatures.map fun c => s!"{c.id}:{c.currentHp}")
      let selection := cs.combatCardSelectionRng.elim "" (fun rng => s!"|selection:{rng.counter}")
      let goopy := ModelId.mkEnchantment "GOOPY"
      let amounts := fun cards : List CardInstance => cards.filterMap fun c => do
        let e ← c.enchantment
        if e.modelId == goopy then some s!"{c.instanceId}@{e.amount}" else none
      let combatGoopy := cs.players.flatMap fun p => p.combatState.elim [] (fun pcs => amounts pcs.piles.allCards)
      let deckGoopy := cs.players.flatMap fun p => amounts p.deck
      let fmt := fun xs : List String => if xs.isEmpty then "-" else String.intercalate "," xs
      let enchantments := if combatGoopy.isEmpty && deckGoopy.isEmpty then ""
        else s!"|goopy:{fmt combatGoopy}/{fmt deckGoopy}"
      return s!"{if cs.isInProgress then 1 else 0}|{String.intercalate ";" players}|{String.intercalate ";" enemies}{escaped}{selection}{enchantments}"

private def evalAttackTrace (fields : List String) : String := Id.run do
  match parseTraceJson (fields[1]?.getD "") >>= decodeArchiveBundle vanillaEffectEnv with
  | .error e => return s!"ERR:{e}"
  | .ok archive =>
      let final := seek vanillaEffectEnv archive archive.events.length
      if let some e := final.actionError then return s!"ERR:{e}"
      let some cs := final.combat | return "ERR:missing combat"
      let players := cs.players.map fun p =>
        let hp := (cs.findCreature p.creatureId).elim 0 (·.currentHp)
        let wounds := p.combatState.elim 0 fun pcs =>
          pcs.piles.countMatching (·.modelId == ModelId.mkCard "WOUND")
        s!"{p.playerId}:{hp}:{wounds}"
      let enemies := cs.enemies.map fun c =>
        let amount := fun id => c.getPowerAmount (ModelId.mkPower id)
        s!"{c.id}:{c.currentHp}:{amount "STRENGTH_POWER"}:{amount "SUCK_POWER"}:{amount "PAINFUL_STABS_POWER"}"
      let pets := cs.allies.filterMap fun c =>
        if c.isPet then some s!"{c.id}:{c.currentHp}" else none
      let joinedPets := if pets.isEmpty then "-" else String.intercalate ";" pets
      let damageRelics := cs.players.flatMap fun p => p.relics.filterMap fun r =>
        let entry := r.modelId.entry
        if entry == "DEMON_TONGUE" || entry == "BEATING_REMNANT" then
          some s!"{p.playerId}:{entry}:{r.counter}"
        else none
      let counters := if damageRelics.isEmpty then "" else "|" ++ String.intercalate ";" damageRelics
      let chip := cs.players.filterMap fun p =>
        if p.relics.any (·.modelId == ModelId.mkRelic "EMOTION_CHIP") then
          some s!"{p.playerId}:chipBlock:{(cs.findCreature p.creatureId).elim 0 (·.block)}"
        else none
      let chipEvidence := if chip.isEmpty then "" else "|" ++ String.intercalate ";" chip
      return s!"{if cs.isInProgress then 1 else 0}|{String.intercalate ";" players}|{String.intercalate ";" enemies}|{joinedPets}{counters}{chipEvidence}"

private def diffPowerTemplate (entry : String) (ownerId : CreatureId := 0) : PowerInstance :=
  match entry with
  | "VULNERABLE_POWER" | "WEAK_POWER" | "FRAIL_POWER" | "POISON_POWER" | "DOOM_POWER" =>
      { instanceId := 0, modelId := ModelId.mkPower entry, ownerId := ownerId
      , powerType := .debuff, stackType := .counter, allowNegative := false, amount := 1 }
  | "SIC_EM_POWER" =>
      { instanceId := 0, modelId := sicEmPowerModelId, ownerId := ownerId
      , powerType := .debuff, stackType := .counter, instanceType := .instancedPerApplier, amount := 1 }
  | "STRENGTH_POWER" | "DEXTERITY_POWER" | "FOCUS_POWER" =>
      { instanceId := 0, modelId := ModelId.mkPower entry, ownerId := ownerId
      , powerType := .buff, stackType := .counter, allowNegative := true, amount := 1 }
  | "BARRICADE_POWER" | "CORRUPTION_POWER" =>
      { instanceId := 0, modelId := ModelId.mkPower entry, ownerId := ownerId
      , powerType := .buff, stackType := .single, allowNegative := false, amount := 1 }
  | "NO_ENERGY_GAIN_POWER" | "NO_DRAW_POWER" | "CONFUSED_POWER" =>
      { instanceId := 0, modelId := ModelId.mkPower entry, ownerId := ownerId
      , powerType := .debuff, stackType := .single, amount := 1 }
  | _ =>
      { instanceId := 0, modelId := ModelId.mkPower entry, ownerId := ownerId
      , powerType := if (temporaryPowerLink entry).any (fun link => link.2 < 0) then .debuff else .buff
      , stackType := .counter, allowNegative := false, amount := 1 }

private def parseDiffPowerList (s : String) (ownerId : CreatureId) (startInst : Nat) : List PowerInstance :=
  if s.trimAscii.isEmpty then []
  else
    let toks := (s.splitOn ",").map (fun x => x.trimAscii.toString) |>.filter (!·.isEmpty)
    toks.zipIdx.map fun (tok, i) =>
      let ps := tok.splitOn ":"
      let entry := ps[0]?.getD "STRENGTH_POWER"
      let amt := parseInt! (ps[1]?.getD "1")
      { diffPowerTemplate entry ownerId with
        instanceId := startInst + i, amount := amt, applierId := ps[2]?.bind String.toNat? }

private def formatDiffPowerList (pows : List PowerInstance) : String :=
  if pows.isEmpty then "-"
  else String.intercalate ";" (pows.map fun p =>
    s!"{p.modelId.entry}:{p.amount}:{if p.skipNextDurationTick then 1 else 0}")

private def orbKindTag : OrbKind → String
  | .lightning => "lightning"
  | .frost     => "frost"
  | .dark      => "dark"
  | .plasma    => "plasma"
  | .glass     => "glass"
  | .custom s  => s

private def parseDiffOrbs (s : String) (startInst : Nat) : List OrbInstance :=
  if s.trimAscii.isEmpty then []
  else
    let toks := (s.splitOn ",").map (fun x => x.trimAscii.toString) |>.filter (!·.isEmpty)
    toks.zipIdx.map fun (tok, i) =>
      let ps := tok.splitOn ":"
      let kdStr := ps[0]?.getD "lightning"
      let kd : OrbKind := match kdStr with
        | "frost"  => .frost
        | "dark"   => .dark
        | "plasma" => .plasma
        | "glass"  => .glass
        | _        => .lightning
      let baseO := OrbInstance.mkDefault (startInst + i) kd
      let pVal := match ps[1]? with | some v => Dec.ofInt (parseInt! v) | none => baseO.basePassive
      let eVal := match ps[2]? with | some v => Dec.ofInt (parseInt! v) | none => baseO.baseEvoke
      { baseO with basePassive := pVal, baseEvoke := eVal }

private def formatDiffResult : Except String String → String
  | .ok result => result
  | .error err => s!"ERR:{err}"

private def evalTurnLifecycle (fields : List String) : String := formatDiffResult do
  let monsterMode := parseNat! (fields[1]?.getD "0")
  let p1Hp := parseNat! (fields[2]?.getD "80")
  let p1Blk := parseNat! (fields[3]?.getD "0")
  let p1Pows := parseDiffPowerList (fields[4]?.getD "") 101 10
  let p1Orbs := parseDiffOrbs (fields[5]?.getD "") 1
  let e1Hp := parseNat! (fields[6]?.getD "40")
  let e1Blk := parseNat! (fields[7]?.getD "0")
  let e1Pows := parseDiffPowerList (fields[8]?.getD "") 200 50
  let actsStr := fields[9]?.getD ""
  let acts := if actsStr.trimAscii.isEmpty then [] else (actsStr.splitOn ";").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let (mEntry, initMove) := match monsterMode with
    | 1 => ("LC_ATK_VULN", "HIT")
    | 2 => ("LC_RITUAL", "BUFF")
    | 3 => ("LC_DEBUFF", "HEX")
    | _ => ("LC_PASS", "NOP")
  let bp : MonsterBlueprint :=
    match monsterMode with
    | 1 =>
        { modelId := ModelId.mkMonster "LC_ATK_VULN"
        , stateMachine := { initialStateId := "HIT", currentStateId := "HIT", nodes := fun sid => if sid == "HIT" then some { id := "HIT", kind := .move "HIT" true false } else none }
        , moveEffects := fun _ => [.dealDamage .allAllies (Dec.ofInt 5) 1 DamageProps.monsterMove, .applyPower .allAllies (mkVulnerablePower 1) (Dec.ofInt 1)] }
    | 2 =>
        { modelId := ModelId.mkMonster "LC_RITUAL"
        , stateMachine :=
            { initialStateId := "BUFF", currentStateId := "BUFF"
            , nodes := fun sid =>
                if sid == "BUFF" then some { id := "BUFF", kind := .move "HIT" true true }
                else if sid == "HIT" then some { id := "HIT", kind := .move "HIT" true false }
                else none }
        , moveEffects := fun mid =>
            if mid == "BUFF" then [.applyPower .self (mkRitualPower 1) (Dec.ofInt 2)]
            else [.dealDamage .allAllies (Dec.ofInt 4) 1 DamageProps.monsterMove] }
    | 3 =>
        { modelId := ModelId.mkMonster "LC_DEBUFF"
        , stateMachine := { initialStateId := "HEX", currentStateId := "HEX", nodes := fun sid => if sid == "HEX" then some { id := "HEX", kind := .move "HEX" true false } else none }
        , moveEffects := fun _ => [.applyPower .allAllies (mkWeakPower 1) (Dec.ofInt 1), .applyPower .allAllies (mkFrailPower 1) (Dec.ofInt 1)] }
    | _ =>
        { modelId := ModelId.mkMonster "LC_PASS"
        , stateMachine := { initialStateId := "NOP", currentStateId := "NOP", nodes := fun sid => if sid == "NOP" then some { id := "NOP", kind := .move "NOP" true false } else none }
        , moveEffects := fun _ => [] }
  let lcEnv : EffectEnv := { vanillaEffectEnv with monsterBlueprint := fun mid => if mid.entry == mEntry then some bp else none }
  let strike := fun (cid : CardInstanceId) =>
    { instanceId := cid, modelId := ModelId.mkCard "STRIKE_IRONCLAD", ownerId := 1
    , cardType := .attack, rarity := .basic, targetType := .anyEnemy
    , energyCost := CardEnergyCost.mkCanonical 1 : CardInstance }
  let drawCards := (List.range 15).map fun i => strike (1001 + i)
  let hand := (List.range (parseNat! (fields[13]?.getD "0"))).map fun i => strike (1101 + i)
  let cP1 : Creature := { id := 101, modelId := ModelId.mkCharacter "DEFECT", side := .player, playerId := some 1, currentHp := p1Hp, maxHp := max 80 p1Hp, block := p1Blk, powers := p1Pows }
  let cE1 : Creature := { id := 200, modelId := ModelId.mkMonster mEntry, side := .enemy, currentHp := e1Hp, maxHp := max 80 e1Hp, block := e1Blk, powers := e1Pows, monster := some { modelId := ModelId.mkMonster mEntry, currentMoveId := initMove } }
  let otherEnemy := (fields[14]?.bind String.toNat?).map fun hp =>
    { cE1 with id := 201, currentHp := hp, maxHp := hp, block := 0, powers := [] }
  let openingRelics := (fields[10]?.getD "").splitOn "," |>.filterMap fun tag =>
    if tag.isEmpty then none
    else
      let melted := tag.startsWith "melted:"
      let entry := if melted then (tag.drop 7).toString else tag
      some ({ modelId := ModelId.mkRelic entry, isMelted := melted } : RelicInstance)
  let cap := max (parseNat! (fields[11]?.getD "3")) p1Orbs.length
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT", baseOrbSlots := cap
    , relics := openingRelics
    , combatState := some { energy := 3, baseMaxEnergy := 3, orbQueue := { capacity := cap, orbs := p1Orbs }, piles := { draw := drawCards, hand } } }
  let cs0 : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1], enemies := cE1 :: otherEnemy.toList, players := [p1], rng := Rng.ofSeed 12345, nextInstanceId := 2000 }
  let csFinal ← acts.foldlM (fun (s : CombatState) tok => do
    if !s.isInProgress then return s
    else if tok == "P_STRIKE" || tok == "E_STRIKE" || tok == "E_HP_LOSS" then
      let (dealer, target) := if tok == "P_STRIKE" then ((101 : CreatureId), (200 : CreatureId)) else (200, 101)
      let props := if tok == "P_STRIKE" then DamageProps.card
                   else if tok == "E_HP_LOSS" then DamageProps.nonCardHpLoss else DamageProps.monsterMove
      let (s1, _) := damageSingleTarget s (lcEnv.behaviorReg s) target (Dec.ofNat 6) props (some dealer) none
      return (checkWinCondition (checkAllPlayersDead s1) (lcEnv.behaviorReg s1) []).1
    else if tok == "P_UNPOW" then
      let (s1, _, _, _) := execEffectProgram lcEnv s (some 1) 101 (some 200) none 0 [] [.dealDamage .chosenTarget (Dec.ofNat 6) 1 DamageProps.nonCardUnpowered]
      return (checkWinCondition (checkAllPlayersDead s1) (lcEnv.behaviorReg s1) []).1
    else if tok.startsWith "P_VULN:" then
      let amt := parseInt! ((tok.splitOn ":")[1]?.getD "1")
      let (s1, _) := applyPower s (lcEnv.behaviorReg s) (mkVulnerablePower 1) 200 (Dec.ofInt amt) (some 101)
      return s1
    else if tok == "END_ROUND" then
      (execEnemyTurnHeadless lcEnv s).map Prod.fst
    else if tok == "OPEN" then
      (beginCombat s {} lcEnv.behaviorReg).map Prod.fst
    else if tok == "P_START" || tok == "E_START" then
      return (runSideTurnStartLifecycle s (lcEnv.behaviorReg s) (if tok == "P_START" then .player else .enemy)).1
    else if tok == "P_EVOKE" then
      let next := evokeNextOrb s (lcEnv.behaviorReg s) 1
      return (checkWinCondition (checkAllPlayersDead next) (lcEnv.behaviorReg next) []).1
    else return s) cs0
  let cp1 := csFinal.findCreature 101
  let ce1 := csFinal.findCreature 200
  let pp1 := csFinal.findPlayer 1 |>.bind (·.combatState)
  let p1Eng := pp1.map (·.energy) |>.getD 0
  let orbsStr := match (pp1.map (·.orbQueue.orbs)).getD [] with
    | [] => "-"
    | os => String.intercalate ";" (os.map fun (o : OrbInstance) => s!"{orbKindTag o.kind}:{o.basePassive.truncate}:{o.baseEvoke.truncate}")
  return s!"{cp1.map (·.currentHp) |>.getD 0},{cp1.map (·.block) |>.getD 0},{p1Eng},{formatDiffPowerList (cp1.map (·.powers) |>.getD [])}|{ce1.map (·.currentHp) |>.getD 0},{ce1.map (·.block) |>.getD 0},{if csFinal.isInProgress then 1 else 0},{formatDiffPowerList (ce1.map (·.powers) |>.getD [])}|{orbsStr}"
    ++ (if fields[11]?.isSome then s!"|{pp1.map (·.orbQueue.capacity) |>.getD 0}" else "")
    ++ (if fields[12]?.getD "" == "osty" then
        match findOsty csFinal 1 with
        | some osty => s!"|{osty.currentHp}:{osty.maxHp}"
        | none => "|-"
      else "")
    ++ (if fields[15]?.getD "" == "phase" then
      let secondHp := (csFinal.findCreature 201).elim "-" (fun e => toString e.currentHp)
      s!"|{pp1.elim 0 (·.stars)},{csFinal.rng.counter},{secondHp}"
      else "")
    ++ (((csFinal.findPlayer 1).bind fun p => p.relics.find? (·.modelId == ModelId.mkRelic "LAVA_LAMP")).elim
      "" (fun r => s!"|lava:{r.counter}"))

private def evalTier2Effects (fields : List String) : String := formatDiffResult do
  let kind := fields[1]?.getD "CARD"
  let entry := fields[2]?.getD ""
  let param := parseNat! (fields[3]?.getD "0")
  let asc := parseNat! (fields[4]?.getD "0")
  let pStr := parseInt! (fields[5]?.getD "0")
  let eHp := max 1 (parseNat! (fields[6]?.getD "80"))
  let eBlk := parseNat! (fields[7]?.getD "0")
  let pPowsRaw := parseDiffPowerList (fields[8]?.getD "") 101 10
  let ePows := parseDiffPowerList (fields[9]?.getD "") 200 50
  let pPows := if pStr != 0 then { mkStrengthPower pStr 101 with instanceId := 9 } :: pPowsRaw else pPowsRaw
  let mkSimple (cid : Nat) (e : String) : CardInstance :=
    { instanceId := cid, modelId := ModelId.mkCard e, ownerId := 1
    , cardType := .attack, rarity := .basic, targetType := .anyEnemy
    , energyCost := CardEnergyCost.mkCanonical 1 }
  let initHand := (List.range 5).map fun i => mkSimple (1001 + i) "STRIKE_IRONCLAD"
  let initDraw := (List.range 10).map fun i => mkSimple (1011 + i) "DEFEND_IRONCLAD"
  let initDisc := (List.range 2).map fun i => mkSimple (1021 + i) "BASH"
  let cP1 : Creature := { id := 101, modelId := ModelId.mkCharacter "DEFECT", side := .player, playerId := some 1, currentHp := 70, maxHp := 80, powers := pPows }
  let cE1 : Creature :=
    { id := 200, modelId := ModelId.mkMonster (if kind == "MONSTER" then entry else "BIG_DUMMY"), side := .enemy
    , currentHp := eHp, maxHp := max 120 eHp, block := eBlk, powers := ePows
    , monster := if kind == "MONSTER" then some { modelId := ModelId.mkMonster entry } else none }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "DEFECT", baseOrbSlots := 3
    , combatState := some
        { energy := 5, baseMaxEnergy := 3, stars := 2, turnNumber := 1
        , orbQueue := { capacity := 3 }
        , piles := { hand := initHand, draw := initDraw, discard := initDisc } } }
  let cs0 : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , ascensionLevel := asc, allies := [cP1], enemies := [cE1], players := [p1]
    , rng := Rng.ofSeed 424242, nextInstanceId := 2000 }
  let csFinal :=
    if kind == "CARD" then
      let dummy : CardInstance :=
        { instanceId := 999, modelId := ModelId.mkCard entry, ownerId := 1
        , cardType := .attack, rarity := .common, targetType := .anyEnemy
        , energyCost := CardEnergyCost.mkCanonical 1, upgradeLevel := if param > 0 then 1 else 0 }
      match lookupGeneratedCard entry (dummy.upgradeLevel > 0) with
      | none => cs0
      | some prog =>
          if let some cid := (fields[10]?.getD "-").toNat? then
            let free := { dummy with energyCost := CardEnergyCost.mkCanonical 0 }
            let ready := cs0.updatePlayer 1 fun p =>
              let pcs := p.combatState.map fun pcs => { pcs with piles.hand := free :: pcs.piles.hand }
              { p with combatState := pcs }
            let r := execPlayCardHeadless vanillaEffectEnv ready 1 free.instanceId (some 200)
            match r.pending with
            | none => r.combat
            | some p =>
              match resumeCardPlay vanillaEffectEnv r.combat p 0 [(1, p.choiceId, .cards [cid])] r.sync with
              | .error _ => r.combat
              | .ok result => result.combat.updatePlayer 1 fun p =>
                  let pcs := p.combatState.map fun pcs =>
                    { pcs with piles.discard := pcs.piles.discard.filter (·.instanceId != free.instanceId) }
                  { p with combatState := pcs }
          else
            let play : CardPlay := { cardId := dummy.instanceId, playerId := 1, targetId := some 200 }
            let (cs1, _, _, _) := execEffectProgram vanillaEffectEnv cs0 (some 1) 101 (some 200) (some dummy) 0 [] prog
              (cardPlay := some play)
            (checkWinCondition (checkAllPlayersDead cs1) (vanillaEffectEnv.behaviorReg cs1) []).1
    else if kind == "POTION" then
      if let some prog := vanillaEffectEnv.potionEffect (ModelId.mkPotion entry) then
        let target := match prog.targetType with
          | .anyEnemy => some 200
          | .anyPlayer | .self => some 101
          | _ => none
        let (cs1, _, _, _) := execEffectProgram vanillaEffectEnv cs0 (some 1) 101 target none 0 [] prog.ops
          (if prog.powerFromTarget then target else none)
        (checkWinCondition (checkAllPlayersDead cs1) (vanillaEffectEnv.behaviorReg cs1) []).1
      else cs0
    else cs0
  let csFinal ← if kind != "MONSTER" then pure csFinal else
    let rounds := max 1 (min 5 param)
    (List.range rounds).foldlM (fun s _ => (execEnemyTurnHeadless vanillaEffectEnv s).map Prod.fst) csFinal
  let cp1 := csFinal.findCreature 101
  let ce1 := csFinal.findCreature 200
  let pp1 := csFinal.findPlayer 1 |>.bind (·.combatState)
  let hand := pp1.map (·.piles.hand) |>.getD []
  let draw := pp1.map (·.piles.draw) |>.getD []
  let disc := pp1.map (·.piles.discard) |>.getD []
  let exh := pp1.map (·.piles.exhaust) |>.getD []
  let orbCnt := (pp1.map (·.orbQueue.orbs.length)).getD 0
  let eMove := (ce1.bind (·.monster)).map (·.currentMoveId) |>.getD ""
  let handStr := if hand.isEmpty then "-" else String.intercalate "," (hand.map (·.modelId.entry))
  let found := match kind with
    | "CARD" => allGeneratedCards.any (·.id == entry)
    | "POTION" => allGeneratedPotions.any (·.id == entry)
    | "MONSTER" => allGeneratedMonsters.any (·.id == entry)
    | _ => false
  return s!"{cp1.map (·.currentHp) |>.getD 0},{cp1.map (·.block) |>.getD 0},{pp1.map (·.energy) |>.getD 0},{pp1.map (·.stars) |>.getD 0},{hand.length},{draw.length},{disc.length},{exh.length},{orbCnt},{csFinal.allies.length}|{ce1.map (·.currentHp) |>.getD 0},{ce1.map (·.block) |>.getD 0},{eMove},{if csFinal.isInProgress then 1 else 0}|{formatDiffPowerList (cp1.map (·.powers) |>.getD [])}|{formatDiffPowerList (ce1.map (·.powers) |>.getD [])}|{handStr}|found={if found then 1 else 0}"

private def generatedCardTags (piles : PlayerPiles) (firstId : Nat) : String :=
  let labels := piles.allCards.filterMap fun c =>
    if c.instanceId < firstId then none else
      let flag := fun (kw : CardKeyword) => if c.hasKeyword kw then "1" else "0"
      let upgrade := if c.upgradeLevel > 0 then s!"+{c.upgradeLevel}" else ""
      some s!"{c.modelId.entry}:{flag .exhaust}{flag .retain}{flag .unplayable}{flag .ethereal}{upgrade}"
  if labels.isEmpty then "-" else String.intercalate "," labels

private def evalTier2Card (fields : List String) : String := Id.run do
  let arg := fun i => fields[i]?.getD "-"
  let num := fun i => parseNat! (arg i)
  let mode := arg 1
  let entry := arg 2
  let ct := match arg 5 with | "attack" => CardType.attack | "power" => .power | _ => .skill
  let (tt, target) := match arg 6 with
    | "A" => (TargetType.anyAlly, 102)
    | "E" | "E2" => (.anyEnemy, 200)
    | "AE" => (.allEnemies, 200)
    | "RE" | "RE2" => (.randomEnemy, 200)
    | _ => (.self, 101)
  let fixture : CardInstance :=
    { instanceId := 999, modelId := ModelId.mkCard entry, ownerId := 1
      cardType := ct, rarity := .uncommon, targetType := if entry == "TUTOR" then .anyAlly else tt
      upgradeLevel := num 3
      hasStarCostX := arg 30 == "X"
      baseStarCost := if arg 30 == "X" then 0 else Int.ofNat (num 30)
      baseDamage := if entry == "SOVEREIGN_BLADE" then Dec.ofInt (parseInt! ((fields[33]?).getD "10")) else Dec.zero
      keywords := (if ["SOVEREIGN_BLADE", "RESTLESSNESS", "SACRIFICE", "PURITY"].contains entry ||
          (["GOLD_AXE", "SCRAWL", "DREDGE", "CALCULATED_GAMBLE"].contains entry && num 3 > 0)
        then [.retain] else []) ++ (if num 7 == 1 then [.exhaust] else [])
      tags := match arg 20 with | "strike" => [.strike] | "shiv" => [.shiv] | "osty" => [.ostyAttack] | _ => []
      energyCost := CardEnergyCost.mkCanonical (Int.ofNat (num 4)) (arg 4 == "X") }
  let some card := (if arg 20 == "factory" then makeGeneratedCard entry 1 999 else some fixture)
    | return s!"MISSING_CARD_FACTORY:{entry}"
  let untilPlayed := parseInt! ((fields[31]?).getD "0")
  let card := if untilPlayed == 0 then card else
    { card with energyCost := card.energyCost.addThisTurnOrUntilPlayed untilPlayed }
  let basic := fun id entry (ct : CardType) (cost : Int) =>
    { instanceId := id, modelId := ModelId.mkCard entry, ownerId := 1
      cardType := ct, rarity := .basic, targetType := if ct == .attack then .anyEnemy else .self
      energyCost := CardEnergyCost.mkCanonical cost : CardInstance }
  let tail := (if entry == "MODDED" then [{ card with instanceId := 998 }] else []) ++
    (match arg 12 with
      | "skill" => [basic 1001 "DEFEND_IRONCLAD" .skill 1]
      | "attack" => [basic 1001 "STRIKE_IRONCLAD" .attack 1]
      | "status" => [(makeGeneratedCard "VOID" 1 1001).get!]
      | "osty" => [{ basic 1001 "POKE" .attack 0 with tags := [.ostyAttack] }]
      | "tactician" => [{ basic 1001 "TACTICIAN" .skill 3 with keywords := [.sly] }]
      | "reflex" => [{ basic 1001 "REFLEX" .skill 3 with keywords := [.sly] }]
      | "sly-x" => [{ basic 1001 "WHIRLWIND" .attack 0 with
          targetType := .allEnemies, energyCost := CardEnergyCost.mkCanonical 0 true, singleTurnSly := true }]
      | "full" => (List.range 9).map (fun i => basic (1001 + i) "DEFEND_IRONCLAD" .skill 1)
      | "mixed" =>
          [ basic 1001 "STRIKE_IRONCLAD" .attack 1
          , { basic 1002 "HAUNT" .power 1 with upgradeLevel := 1 }
          , basic 1003 "DEFEND_IRONCLAD" .skill 1 ]
      | "costs" =>
          [ basic 1001 "BASH" .attack 3, basic 1002 "DEFEND_IRONCLAD" .skill 3
          , { basic 1003 "STRIKE_IRONCLAD" .attack 1 with energyCost := (CardEnergyCost.mkCanonical 1).setThisCombat 0 }
          , { basic 1004 "WHIRLWIND" .attack 0 with energyCost := CardEnergyCost.mkCanonical 0 true }
          , basic 1005 "KINGLY_KICK" .attack 4 ]
      | _ => [])
  let pileCard := fun kind id =>
    match kind with
    | 'V' => (makeGeneratedCard "VOID" 1 id).get!
    | 'Y' => (makeGeneratedCard "SOUL" 1 id).get!
    | 'Q' => { basic id "ALIGNMENT" .skill 0 with baseStarCost := 2 }
    | 'K' => { basic id "STARDUST" .attack 0 with hasStarCostX := true, targetType := .randomEnemy }
    | 'O' => { basic id "POKE" .attack 0 with tags := [.ostyAttack] }
    | 'X' => { basic id "WHIRLWIND" .attack 0 with energyCost := CardEnergyCost.mkCanonical 0 true }
    | 'L' => { basic id "MOMENTUM_STRIKE" .attack 1 with
        tags := [.strike], energyCost := (CardEnergyCost.mkCanonical 1).setThisCombat 0 }
    | 'J' => basic id "KINGLY_KICK" .attack 4
    | 'S' => basic id "DEFEND_IRONCLAD" .skill 1
    | _ => { basic id "STRIKE_IRONCLAD" .attack 1 with tags := if kind == 'H' then [.shoot]
                else if kind == 'T' then [.strike] else [] }
  let drawTags := if arg 26 == "-" then "SSSSSSS" else arg 26
  let draw := drawTags.toList.zipIdx.map fun (kind, i) => pileCard kind (1011 + i)
  let discard := (List.range (num 11)).map (fun i => basic (1021 + i) "BASH" .attack 2)
  let discard := if arg 42 == "-" then discard else
    (arg 42).toList.zipIdx.map fun (kind, i) => pileCard kind (1021 + i)
  let exhaustTags := if arg 41 == "-" then List.replicate (num 27) 'S' else (arg 41).toList
  let exhaust := exhaustTags.zipIdx.map fun (kind, i) => pileCard kind (1041 + i)
  let bladeSeed := arg 34
  let seededBlade := mkSovereignBlade 1040 1 (Dec.ofInt 40)
  let discard := if bladeSeed == "discard" then discard ++ [seededBlade] else discard
  let exhaust := if bladeSeed == "exhaust" then exhaust ++ [seededBlade] else exhaust
  let powers := fun i cid id => if arg i == "-" then [] else parseDiffPowerList (arg i) cid id
  let relics := fun i => (parseCsvStrings (arg i)).filterMap fun spec =>
    let parts := spec.splitOn ":"
    let tag := parts[0]?.getD ""
    let counter := parseInt! (parts[1]?.getD "-1")
    match tag with
    | "chemical" | "melted-chemical" =>
      some { modelId := ModelId.mkRelic "CHEMICAL_X", isMelted := tag == "melted-chemical" : RelicInstance }
    | "dummy" | "melted-dummy" =>
      some { modelId := ModelId.mkRelic "STRIKE_DUMMY", isMelted := tag == "melted-dummy" : RelicInstance }
    | "fake-dummy" | "melted-fake-dummy" =>
      some { modelId := ModelId.mkRelic "FAKE_STRIKE_DUMMY", isMelted := tag == "melted-fake-dummy" }
    | "charon" => some { modelId := ModelId.mkRelic "CHARONS_ASHES" }
    | "fertilizer" | "melted-fertilizer" =>
      some { modelId := ModelId.mkRelic "FERTILIZER", isMelted := tag == "melted-fertilizer" }
    | "regalite" | "melted-regalite" =>
      some { modelId := ModelId.mkRelic "REGALITE", isMelted := tag == "melted-regalite", counter }
    | "mini" | "melted-mini" =>
      some { modelId := ModelId.mkRelic "MINI_REGENT", isMelted := tag == "melted-mini", counter }
    | "dust" | "melted-dust" =>
      some { modelId := ModelId.mkRelic "GALACTIC_DUST", isMelted := tag == "melted-dust", counter }
    | "fiddle" => some { modelId := ModelId.mkRelic "FIDDLE" }
    | "cables" => some { modelId := ModelId.mkRelic "GOLD_PLATED_CABLES" }
    | "drill" | "melted-drill" => some { modelId := ModelId.mkRelic "HAND_DRILL", isMelted := tag == "melted-drill" }
    | "clamp" | "melted-clamp" => some { modelId := ModelId.mkRelic "STURDY_CLAMP", isMelted := tag == "melted-clamp" }
    | "helical" | "melted-helical" =>
      some { modelId := ModelId.mkRelic "HELICAL_DART", isMelted := tag == "melted-helical" }
    | "tingsha" | "melted-tingsha" =>
      some { modelId := ModelId.mkRelic "TINGSHA", isMelted := tag == "melted-tingsha" }
    | "bandages" | "melted-bandages" =>
      some { modelId := ModelId.mkRelic "TOUGH_BANDAGES", isMelted := tag == "melted-bandages" }
    | "metronome" | "melted-metronome" =>
      some { modelId := ModelId.mkRelic "METRONOME", isMelted := tag == "melted-metronome", counter }
    | "thumbscrew" | "melted-thumbscrew" =>
      some { modelId := ModelId.mkRelic "THUMBSCREW", isMelted := tag == "melted-thumbscrew" }
    | "burning" => some { modelId := ModelId.mkRelic "BURNING_BLOOD" }
    | "black" => some { modelId := ModelId.mkRelic "BLACK_BLOOD" }
    | "bone" | "melted-bone" =>
      some { modelId := ModelId.mkRelic "MEAT_ON_THE_BONE", isMelted := tag == "melted-bone" }
    | _ => none
  let arrows := (arg 37).toList.filterMap fun flag =>
    let status : Option ArrowStatus := match flag.toLower with
      | 'r' => some .retrieved | 'a' => some .away | 'd' => some .destroyed | _ => none
    status.map (fun status => { status, destroyAfterImpaled := flag.isUpper : ArrowSlot })
  let allyCard := fun tag id => { pileCard tag id with ownerId := 2 }
  let allyDraw := if arg 44 == "-" then [] else
    (arg 44).toList.zipIdx.map fun (kind, i) => allyCard kind (1140 + i)
  let allyHand := (List.range (num 45)).map fun i => allyCard 'S' (1150 + i)
  let begin (fresh : Bool) (hp allyHp : Nat) : CombatState :=
    let pc : Creature :=
      { id := 101, modelId := ModelId.mkCharacter "DEFECT", side := .player, playerId := some 1
        currentHp := hp, maxHp := 80, block := if fresh then 0 else num 9
        powers := if fresh then [] else powers 15 101 10 }
    let ally : Creature :=
      { id := 102, modelId := ModelId.mkCharacter "SILENT", side := .player, playerId := some 2
        currentHp := allyHp, maxHp := 80, block := if fresh then 0 else num 10
        powers := if fresh then [] else powers 16 102 30 }
    let m := ModelId.mkMonster (if mode == "ROUND" then "LC_PASS" else "BIG_DUMMY")
    let enemyHp := if fresh then 80 else if mode == "NEXT" then 6 else (arg 39).toNat?.getD 80
    let enemy : Creature :=
      { id := 200, modelId := m, side := .enemy, currentHp := enemyHp, maxHp := enemyHp
        block := if fresh then 0 else num 40
        powers := if fresh then [] else powers 17 200 50
        monster := some { modelId := m, currentMoveId := "PASS" } }
    let enemies := if ["AE", "E2", "RE2", "S2"].contains (arg 6) then
        [enemy, { enemy with id := 201, currentHp := 80, maxHp := 80, block := 0, powers := [] }]
      else [enemy]
    let pet := if fresh || !(["grow", "revive"].contains (arg 24)) then [] else
      let dieForYou : PowerInstance :=
        { instanceId := 191, ownerId := 190, modelId := dieForYouPowerModelId
          amount := 1, powerType := .buff, stackType := .single }
      let osty : Creature :=
        { id := 190, side := .player, modelId := ostyMonsterModelId, petOwnerId := some 1, maxHp := 7
          currentHp := if arg 24 == "grow" then 3 else 0
          powers := [dieForYou]
          isHittableFlag := arg 24 == "grow" }
      [osty]
    let player : Player :=
      { playerId := 1, creatureId := 101, characterId := pc.modelId
        relics := relics 18
        combatState := some
          { energy := if fresh then 3 else num 8
            stars := if fresh then 0 else num 29
            arrows := arrows
            petIds := (pet.filter Creature.isAlive).map (·.id)
            orbQueue :=
              { capacity := if fresh then 3 else num 13
                orbs := if fresh || arg 14 == "-" then [] else parseDiffOrbs (arg 14) 1 }
            piles := { hand := card :: tail, draw := draw, discard := discard, exhaust := exhaust } } }
    let other : Player :=
      { playerId := 2, creatureId := 102, characterId := ally.modelId
        relics := relics 19
        combatState := some { energy := 3, piles := if fresh then {} else { hand := allyHand, draw := allyDraw } } }
    { allies := pc :: ally :: pet, enemies, players := [{ player with baseOrbSlots := 3 }, other]
      rng := Rng.ofSeed 424242, nextInstanceId := 2000
      shuffleRng := if arg 22 == "shuffle" then some (Rng.ofSeed 42) else none }
  let pass : MonsterBlueprint :=
    { modelId := ModelId.mkMonster "LC_PASS"
      stateMachine :=
        { initialStateId := "PASS", currentStateId := "PASS"
          nodes := fun _ => some {id := "PASS", kind := .move "PASS" true false} }
      moveEffects := fun _ => [] }
  let env := { vanillaEffectEnv with monsterBlueprint := fun _ => some pass }
  let cs := (arg 28).toList.foldl (fun state tag =>
    if tag == 'L' || tag == 'F' then channelOrb state (env.behaviorReg state) 1 (if tag == 'L' then .lightning else .frost)
    else state) (begin false 70 (if arg 24 == "team-ko" then 0 else 70))
  let cs := (arg 32).toList.foldl (fun state tag =>
    if tag == '-' then state
    else
      let pid := if tag == 'A' then 2 else 1
      let cid := if pid == 1 then 101 else 102
      let model := if tag == 'V' then "VOID" else "SADNESS"
      (execEffectProgram env state (some pid) cid none none 0 []
        [.addGeneratedCard model .discard (.fixed 1) .bottom]).1) cs
  let priorActions := arg 35
  let cs := if priorActions.contains 'A' || priorActions.contains 'F' then cs.updatePlayer 2 fun p =>
    let draws := [{ basic 1111 "DEFEND_IRONCLAD" .skill 1 with ownerId := 2 }]
    let hand := if priorActions.contains 'F' then
      [{ basic 1110 "FLASH_OF_STEEL" .attack 0 with ownerId := 2, rarity := .uncommon }] else []
    { p with combatState := p.combatState.map fun pcs => { pcs with piles := { hand, draw := draws } } }
  else cs
  let cs := priorActions.toList.zipIdx.foldl (fun state (action, idx) =>
    let playOne := fun (priorCard : CardInstance) (victim : Option CreatureId) =>
      let dealt := state.updatePlayer priorCard.ownerId fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with piles.hand := pcs.piles.hand ++ [priorCard] } }
      (execPlayCardHeadless env dealt priorCard.ownerId priorCard.instanceId victim).combat
    let id := 1120 + idx
    let hit := fun n => (damageSingleTarget state (env.behaviorReg state) 101 (Dec.ofNat n)
      DamageProps.nonCardUnpowered (some 200) none).1
    match action with
    | 'd' | 'h' | 'A' =>
        (drawCards state (env.behaviorReg state) (if action == 'A' then 2 else 1) 1 (action == 'h')).1
    | 't' => state.updatePlayer 2 fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with turnNumber := pcs.turnNumber + 1 } }
    | 'F' => (execPlayCardHeadless env state 2 1110 (some 200)).combat
    | 'a' => playOne (basic id "STRIKE_IRONCLAD" .attack 1) (some 200)
    | 'o' => playOne { basic id "POKE" .attack 0 with tags := [.ostyAttack] } (some 200)
    | 'r' => playOne { basic id "RIGHT_HAND_HAND" .attack 0 with tags := [.ostyAttack] } (some 200)
    | 'f' =>
        let fetched := (execPlayCardHeadless env state 1 card.instanceId (some 200)).combat
        fetched.updatePlayer 1 fun p =>
          { p with combatState := p.combatState.map fun pcs =>
              { pcs with piles := (moveCard pcs.piles card.instanceId .hand .top).1 } }
    | 's' => playOne (basic id "DEFEND_IRONCLAD" .skill 1) none
    | 'e' => playOne { basic id "DEFILE" .attack 1 with keywords := [.ethereal] } (some 200)
    | 'c' => playOne { basic id "CHO_READY" .skill 1 with tags := [.cho] } none
    | 'W' => playOne { basic id "WAH_TOUCH" .attack 1 with tags := [.wah] } (some 200)
    | 'x' | 'X' =>
        playOne { basic id "SHIV" .attack 0 with
          ownerId := if action == 'x' then 1 else 2
          keywords := [.exhaust], tags := [.shiv] } (some 200)
    | 'n' | 'N' =>
        playOne { basic id "NO_ESCAPE" .skill 1 with
          ownerId := if action == 'n' then 1 else 2
          targetType := .anyEnemy } (some 200)
    | 'j' | 'J' =>
        playOne { basic id "DARKNESS" .skill 1 with upgradeLevel := if action == 'J' then 1 else 0 } none
    | 'z' => playOne { basic id "ALIGNMENT" .skill 0 with baseStarCost := 2 } none
    | 'g' | 'G' => (gainPlayerStars state (env.behaviorReg state) (if action == 'g' then 1 else 2) 2).1
    | 'b' => hit 4
    | 'u' => hit 2
    | 'U' | 'B' =>
      let (target, props, amount) := if action == 'U' then (200, DamageProps.nonCardUnpowered, 3)
        else (201, DamageProps.card, 1)
      (damageSingleTarget state (env.behaviorReg state) target (Dec.ofNat amount) props (some 102) none).1
    | 'M' => (damageSingleTarget state (env.behaviorReg state) 101 (Dec.ofNat 6)
        DamageProps.monsterMove (some 200) none).1
    | _ => state) cs
  let generated := if mode == "EFFECT" then lookupGeneratedCard entry (num 3 > 0) else none
  if mode == "EFFECT" && generated.isNone then return s!"MISSING_GENERATED_CARD:{entry}"
  let (ok, played) := if let some ops := generated then
    let ready := cs.updatePlayer 1 fun p =>
      let combatState := p.combatState.map fun (pcs : PlayerCombatState) =>
        { pcs with piles := { pcs.piles with hand := tail, play := [card] } }
      { p with combatState }
    let play : CardPlay := { cardId := card.instanceId, playerId := 1, targetId := some target }
    (true, (execEffectProgram env ready (some 1) 101 (some target) (some card) 0 [] ops
      (cardPlay := some play)).1)
  else
    let r := execPlayCardHeadless env cs 1 999 (some target)
    let answer := match arg 25 with
      | "-" | "" => none
      | "empty" => some []
      | csv => (parseCsvStrings csv).mapM String.toNat?
    match r.pending, answer with
    | some p, some ids =>
        match resumeCardPlay env r.combat p 0 [(p.chooser, p.choiceId, .cards ids)] r.sync with
        | .ok result => (result.pending.isNone, result.combat)
        | .error _ => (false, r.combat)
    | _, _ => (r.accepted && r.pending.isNone, r.combat)
  let value := fun (s : CombatState) id => (s.findCreature id).getD default
  let mut result := played
  if ok && mode == "NEXT" then
    let win := execPlayCardHeadless env played 1 1001 (some 200)
    unless win.outcome == .victory do return "NEXT_DID_NOT_WIN"
    result := begin true (value win.combat 101).currentHp (value win.combat 102).currentHp
  else if ok && mode == "ROUND" then
    match execEnemyTurnHeadless env played with
    | .ok (next, _, _, _, _) => result := next
    | .error err => return s!"ERR:{err}"
  let p := (result.findPlayer 1 |>.bind (·.combatState)).getD default
  let me := value result 101
  let ally := value result 102
  let enemy := value result 200
  let joined := fun (xs : List String) => if xs.isEmpty then "-" else String.intercalate "," xs
  let pile := fun (xs : List CardInstance) =>
    joined (xs.map fun c => s!"{c.instanceId}:{c.energyCost.getWithModifiers c.isCanonical}")
  let petProjection := fun pid => (findOsty result pid).elim "-" fun c =>
    let registered := ((result.findPlayer pid).bind (·.combatState)).any (·.petIds.contains c.id)
    s!"{c.id}:{c.currentHp}:{c.maxHp}:{if registered then 1 else 0}"
  let osty := if (arg 24).startsWith "team" then s!"{petProjection 1};{petProjection 2}" else petProjection 1
  let projection :=
    [ if ok then "1" else "0", s!"{me.currentHp},{me.block},{p.energy},{p.orbQueue.capacity}"
    , s!"{ally.currentHp},{ally.block}", s!"{enemy.currentHp},{enemy.block}"
    , formatDiffPowerList me.powers, formatDiffPowerList ally.powers, formatDiffPowerList enemy.powers
    , joined (p.orbQueue.orbs.map (fun o => orbKindTag o.kind))
    , pile p.piles.hand, pile p.piles.draw, pile p.piles.discard, pile p.piles.exhaust, pile p.piles.play ]
  return String.intercalate "|" (projection ++
    (if ["AE", "E2", "RE2", "S2"].contains (arg 6) then [toString (value result 201).currentHp] else []) ++
    (if arg 43 == "enemy2_powers" then [formatDiffPowerList (value result 201).powers] else []) ++
    (if arg 21 == "rng" then [toString result.rng.counter] else []) ++
    (if arg 22 == "shuffle" then [toString ((result.shuffleRng.map (·.counter)).getD 0)] else []) ++
    (if arg 23 == "generated" then [generatedCardTags p.piles 2000] else []) ++
    (if arg 24 == "-" then [] else [osty]) ++
    (if fields[29]?.isSome && arg 29 != "-" then [toString p.stars] else []) ++
    (if bladeSeed == "-" then [] else
      [joined (p.piles.allCards.filterMap fun c =>
        if c.modelId == sovereignBladeModelId then some s!"{c.instanceId}:{c.baseDamage.truncate}" else none)]) ++
    (if arg 36 == "relic_counters" then
      [joined ((result.findPlayer 1).elim [] fun owner =>
        owner.relics.map (fun r => s!"{r.modelId.entry}:{r.counter}"))] else []) ++
    (if arg 37 == "-" then [] else
      [String.ofList (p.arrows.map fun arrow =>
        let flag := match arrow.status with | .retrieved => 'r' | .away => 'a' | .destroyed => 'd'
        if arrow.destroyAfterImpaled then flag.toUpper else flag)]) ++
    (if arg 38 != "retained" then [] else
      [joined (p.piles.hand.filterMap fun c => if c.hasKeyword .retain then some (toString c.instanceId) else none)]) ++
    (if arg 44 == "-" then [] else
      let allyPiles := ((result.findPlayer 2).bind (·.combatState)).elim ({} : PlayerPiles) (·.piles)
      [pile allyPiles.hand, pile allyPiles.draw, pile allyPiles.discard]))

private def evalHandDraw (fields : List String) : String := formatDiffResult do
  let relics (field : Nat) : List RelicInstance :=
    (parseCsvStrings (fields[field]?.getD "-")).filterMap fun tag =>
      match tag with
      | "ring" => some { modelId := ModelId.mkRelic "RING_OF_THE_SNAKE", rarity := .starter }
      | "bag" | "melted-bag" =>
          some { modelId := ModelId.mkRelic "BAG_OF_PREPARATION", isMelted := tag == "melted-bag" }
      | "drake" => some { modelId := ModelId.mkRelic "RING_OF_THE_DRAKE", rarity := .starter }
      | "blood" => some { modelId := ModelId.mkRelic "PAELS_BLOOD", rarity := .ancient }
      | "fiddle" => some { modelId := ModelId.mkRelic "FIDDLE", rarity := .ancient }
      | "ice" => some { modelId := ModelId.mkRelic "ICE_CREAM", rarity := .rare }
      | "pyramid" => some { modelId := ModelId.mkRelic "RUNIC_PYRAMID", rarity := .ancient }
      | "watch" => some { modelId := ModelId.mkRelic "POCKETWATCH", rarity := .rare }
      | "manual" | "melted-manual" =>
          some { modelId := ModelId.mkRelic "FENCING_MANUAL", isMelted := tag == "melted-manual" }
      | "snecko" => some { modelId := ModelId.mkRelic "SNECKO_EYE", rarity := .ancient }
      | "fake-snecko" => some { modelId := ModelId.mkRelic "FAKE_SNECKO_EYE", rarity := .event }
      | "vial" | "melted-vial" => some { modelId := ModelId.mkRelic "BLOOD_VIAL", isMelted := tag == "melted-vial" }
      | "fake-vial" => some { modelId := ModelId.mkRelic "FAKE_BLOOD_VIAL" }
      | "ninja" | "melted-ninja" =>
          some { modelId := ModelId.mkRelic "NINJA_SCROLL", isMelted := tag == "melted-ninja" }
      | "mask" => some { modelId := ModelId.mkRelic "FUNERARY_MASK" }
      | "antler" | "melted-antler" =>
          some { modelId := ModelId.mkRelic "BLESSED_ANTLER", isMelted := tag == "melted-antler" }
      | "pearl" => some { modelId := ModelId.mkRelic "RADIANT_PEARL" }
      | "lamp" => some { modelId := ModelId.mkRelic "BIZARRE_LAMP" }
      | "towel" | "melted-towel" =>
          some { modelId := ModelId.mkRelic "BATH_TOWEL", isMelted := tag == "melted-towel" }
      | _ => none
  let card (id : Nat) (tag : Char) : CardInstance :=
    let entry := match tag with
      | 'U' => some "BURN"
      | 'V' => some "VOID"
      | 'D' => some "DECAY"
      | 'F' => some "INFECTION"
      | 'T' => some "TOXIC"
      | 'C' => some "BECKON"
      | 'L' => some "BAD_LUCK"
      | 'G' => some "SWEEPING_GAZE"
      | 'J' => some "DAZED"
      | _ => none
    if tag == 'Q' || tag == 'M' then
      { instanceId := id, modelId := ModelId.mkCard (if tag == 'Q' then "DOUBT" else "SHAME")
        ownerId := 1, cardType := .curse, rarity := .curse, targetType := .none
        energyCost := CardEnergyCost.mkCanonical (-1), keywords := [.unplayable] }
    else if let some entry := entry then (makeGeneratedCard entry 1 id).get! else
      { instanceId := id, modelId := ModelId.mkCard "HAND_DRAW_FIXTURE", ownerId := 1
      , cardType := .skill, rarity := .basic, targetType := .self, energyCost := CardEnergyCost.mkCanonical 1
      , keywords := match tag with
          | 'I' | 'X' => [.innate]
          | 'E' => [.ethereal]
          | 'R' => [.retain]
          | _ => []
      , enchantment := if tag == 'B' || tag == 'X' then some { modelId := ModelId.mkEnchantment "IMBUED" } else none }
  let handPattern := fields[4]?.getD "0"
  let handTags := match handPattern.toNat? with
    | some n => List.replicate n 'N'
    | none => handPattern.toList
  let hand := handTags.zipIdx.map fun (tag, idx) => card (idx + 101) tag
  let pattern := fields[5]?.getD "-"
  let draw := if pattern == "-" then [] else pattern.toList.zipIdx.map fun (tag, idx) => card (idx + 1) tag
  let player (pid cid turnNumber : Nat) (rels : List RelicInstance) (piles : PlayerPiles) : Player :=
    { playerId := pid, creatureId := cid, relics := rels, characterId := ModelId.mkCharacter "SILENT"
    , combatState := some { turnNumber, piles, energy := 2 } }
  let powerFixture := fields[11]?.getD "-"
  let creature (pid cid field : Nat) : Creature :=
    let amount := parseNat! (fields[field]?.getD "0")
    let machine : List PowerInstance := if amount == 0 then [] else
      [{ instanceId := cid, ownerId := cid, modelId := ModelId.mkPower "MACHINE_LEARNING_POWER"
       , powerType := .buff, stackType := .counter, amount }]
    let powers := if pid == 1 && powerFixture != "-" && powerFixture != "none"
      then machine ++ parseDiffPowerList powerFixture cid 300 else machine
    { id := cid, playerId := some pid, modelId := ModelId.mkCharacter "SILENT"
    , side := .player, maxHp := 70, powers
    , currentHp := if pid == 1 then (fields[12]?.bind String.toNat?).getD 70 else 70
    , block := if pid == 1 then parseNat! (fields[10]?.getD "0") else 0 }
  let ownRelics := relics 2
  let allyRelics := relics 3
  let hasSnecko := (ownRelics ++ allyRelics).any (fun r =>
    r.modelId.entry == "SNECKO_EYE" || r.modelId.entry == "FAKE_SNECKO_EYE")
  let cs : CombatState :=
    { players := [player 1 101 (parseNat! (fields[1]?.getD "1")) ownRelics { hand, draw }, player 2 102 1 allyRelics {}]
    , allies := [creature 1 101 8, creature 2 102 9]
    , enemies := [{ id := 200, modelId := ModelId.mkMonster "BIG_DUMMY"
                  , side := .enemy, currentHp := 80, maxHp := 80 }]
    , shuffleRng := if fields[14]?.getD "-" == "shuffle" then some (Rng.ofSeed 42) else none
    , combatEnergyCostsRng := if hasSnecko then some (Rng.ofSeed 43) else none
    , currentSide := if fields[7]?.getD "P" == "E" then .enemy else .player }
  let mode := fields[6]?.getD "TURN"
  let reg := builtinBehaviorRegistry cs
  let next ← match mode with
    | "START" => (beginCombat cs { players := cs.players } builtinBehaviorRegistry).map Prod.fst
    | "OPEN" =>
        let opened := runCombatOpeningHooks cs { players := cs.players } builtinBehaviorRegistry
        setupPlayerTurn (snapshotTurnStartPowers opened .player) (builtinBehaviorRegistry opened) 1
    | "TURN" => setupPlayerTurn (snapshotTurnStartPowers cs .player) reg 1
    | "FLUSH" => (runSideTurnEndLifecycle cs reg .player).map Prod.fst
    | _ => pure (drawCards cs reg 1 (parseNat! mode)).1
  let pcs := ((next.findPlayer 1).bind (·.combatState)).getD {}
  let ids (cards : List CardInstance) := if cards.isEmpty then "-"
    else String.intercalate "," (cards.map fun c => toString c.instanceId)
  let owner := (next.findCreature 101).getD default
  return s!"{pcs.energy}|{ids pcs.piles.hand}|{ids pcs.piles.draw}|{ids pcs.piles.discard}|{ids pcs.piles.exhaust}" ++
    (if fields[10]?.getD "-" == "-" then "" else s!"|{owner.currentHp},{owner.block}")
    ++ (if powerFixture == "-" then "" else s!"|{formatDiffPowerList owner.powers}")
    ++ (if fields[13]?.getD "-" == "generated" then s!"|{generatedCardTags pcs.piles 1000}" else "")
    ++ (next.shuffleRng.elim "" fun shuffle => s!"|{shuffle.counter}")

private def projectDiffRunRng (rng : Option Rng) : String :=
  rng.elim "" (fun r => s!"|rng:{r.counter}:{r.nextULong.1}")

private def evalExpeditionPickup (input : String) : String :=
  let outcome : Except String String := do
    let json ← Lean.Json.parse input
    let wire : WirePlayer ← getFieldReq json "player"
    let player ← decodePlayer wire
    let entry ← getFieldReq json "relicEntry"
    let selected ← getFieldOpt json "selectedCardIds"
    let rng : Option WireRng ← getFieldOpt json "nonCombatGenerationRng"
    let gold ← getFieldD json "gold" 99
    let (result, rng, remainingGold) ←
      expeditionPickupProjection player (ModelId.mkRelic entry) selected (← rng.mapM decodeRng) gold
    let goldEvidence := if entry == "SILKEN_TRESS" then s!"|gold:{remainingGold}" else ""
    return result ++ projectDiffRunRng rng ++ goldEvidence
  match outcome with
  | .ok s => s
  | .error e => s!"ERR:{e}"

private def evalExpeditionCardModifiers (input : String) : String :=
  let outcome : Except String String := do
    let payload : Except String (String × WirePlayer × List WireCard × Bool × Bool × Bool × Bool × Bool × Option WireRng) := do
      let json ← Lean.Json.parse input
      return (← getFieldReq json "stage", ← getFieldReq json "player", ← getFieldReq json "cards",
        ← getFieldD json "active" true, ← getFieldD json "noHookUpgrades" false,
        ← getFieldD json "isCardReward" true, ← getFieldD json "noModifyHooks" false,
        ← getFieldD json "inCombatRoom" true, ← getFieldOpt json "rewardsRng")
    let (stage, wire, cards, active, noHookUpgrades, isCardReward, noModifyHooks, inCombatRoom, rng) ←
      payload.mapError (fun _ => "invalid run card payload")
    let owner ← decodePlayer wire
    let cards ← cards.mapM decodeCard
    let stage : RunCardStage ← match stage with
      | "reward" => pure (.reward noHookUpgrades isCardReward noModifyHooks inCombatRoom)
      | "merchant" => pure .merchant
      | "add" => pure RunCardStage.addToDeck
      | _ => throw "unknown run card stage"
    let result ← modifyRunCards { owner with isActiveForHooks := active } stage cards (← rng.mapM decodeRng)
    let project := fun (c : CardInstance) =>
      let name := c.enchantment.elim "-" (·.modelId.entry)
      let amount := c.enchantment.elim 0 (·.amount)
      s!"{c.instanceId}@{name}:{amount}:{c.upgradeLevel}:{c.energyCost.baseCost}:{c.baseDamage.truncate}:{c.baseBlock.truncate}"
    let evidence := if result.cards.isEmpty then "-" else String.intercalate "," (result.cards.map project)
    let counters := result.relics.filterMap fun r =>
      if r.modelId.entry == "SILKEN_TRESS" || r.modelId.entry == "SILVER_CRUCIBLE" then
        some s!"{r.modelId.entry}@{r.counter.toNat}"
      else none
    let consumed := if counters.isEmpty then "" else "|consumed:" ++ String.intercalate "," counters
    return evidence ++ projectDiffRunRng result.rewardsRng ++ consumed
  match outcome with
  | .ok s => s
  | .error e => s!"ERR:{e}"

private def evalExpeditionEnterTreasure (input : String) : String :=
  let outcome : Except String String := do
    let payload : Except String (WirePlayer × Bool) := do
      let json ← Lean.Json.parse input
      return (← getFieldReq json "player", ← getFieldD json "active" true)
    let (wire, active) ← payload.mapError (fun _ => "invalid treasure payload")
    let player ← decodePlayer wire
    let owner := afterRunRoomEntered .treasure { player with isActiveForHooks := active }
    let counts := owner.relics.filterMap fun r =>
      if r.modelId == ModelId.mkRelic "SILVER_CRUCIBLE" then some (toString r.treasureRoomsEntered) else none
    let counter := if counts.isEmpty then "-" else String.intercalate "," counts
    let lava := (owner.relics.find? (·.modelId == ModelId.mkRelic "LAVA_LAMP")).elim
      "" (fun r => s!"|lava:{r.counter}")
    return s!"allow:{if shouldGenerateTreasure owner then 1 else 0}|treasure:{counter}{lava}"
  match outcome with
  | .ok s => s
  | .error e => s!"ERR:{e}"

private def evalDiffLine (line : String) : String :=
  let trimmed := line.trimAscii.toString
  if trimmed.isEmpty then ""
  else
    let fields := trimmed.splitOn "\t"
    match fields[0]? with
    | some "RNG_SEQ"        => evalRngSeq (fields[1]?.getD "0") (fields[2]?.getD "0")
    | some "COMBAT_COST_SEED" => evalCombatCostSeed (fields[1]?.getD "0")
    | some "NATIVE_RUN_STREAMS" => evalNativeRunStreams (fields[1]?.getD "0") (fields[2]?.getD "0")
    | some "RNG_SHUFFLE"    => evalRngShuffle (fields[1]?.getD "0") (fields[2]?.getD "")
    | some "DMG_PIPE"       => evalDmgPipe fields
    | some "RELIC_BAG_REMOVE" => evalRelicBagRemove
    | some "BLK_PIPE"       => evalBlkPipe fields
    | some "CREATURE_DMG"   => evalCreatureDmg fields
    | some "POWER_STACK"    => evalPowerStack fields
    | some "CARD_COST"      => evalCardCost fields
    | some "RARITY_ODDS"    => evalRarityOdds fields
    | some "POTION_REWARD_ODDS" => evalPotionRewardOdds (fields[1]?.getD "")
    | some "MOD_SORT"       => evalModSort fields
    | some "QUEUE_SET"      => evalQueueSet fields
    | some "TIMELINE_SEEK"  => evalTimelineSeek fields
    | some "TRACE_JSON"     => evalTraceJson fields
    | some "ARROW_TRACE"    => evalArrowTrace fields
    | some "ATTACK_TRACE"   => evalAttackTrace fields
    | some "TURN_LIFECYCLE" => evalTurnLifecycle fields
    | some "HAND_DRAW"      => evalHandDraw fields
    | some "TIER2_EFFECTS"  => evalTier2Effects fields
    | some "TIER2_CARD"     => evalTier2Card fields
    | some "EXPEDITION"     =>
      match fields[1]? with
      | some "obtainRelic" => evalExpeditionPickup (fields[2]?.getD "")
      | some "modifyRunCards" => evalExpeditionCardModifiers (fields[2]?.getD "")
      | some "enterTreasure" => evalExpeditionEnterTreasure (fields[2]?.getD "")
      | some "silentRooms" => Sts2Sim.SilentRL.roomRuleVector.toOption.getD "ERR: Silent room fixture"
      | some "encounterHp" => (Sts2Sim.SilentRL.encounterHpVector (parseUInt64! (fields[2]?.getD "0"))).toOption.getD
          "ERR: native enemy fixture"
      | some "vantomCycle" =>
          let hp := parseNat! (fields[2]?.getD "70")
          let result := do
            if hp == 70 then Sts2Sim.VantomFixture.victoryCheck
            Sts2Sim.VantomFixture.cycleVector hp
          match result with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "vantomSlippery" => Sts2Sim.VantomFixture.slipperyVector.toOption.getD "ERR: Slippery fixture"
      | some "fuzzyWurm" =>
          match Sts2Sim.OvergrowthFixture.vector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "nibbits" =>
          match Sts2Sim.OvergrowthFixture.nibbitsVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "shrink" =>
          match Sts2Sim.OvergrowthFixture.shrinkVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "potionReward" =>
          match Sts2Sim.OvergrowthFixture.potionRewardVector (fields[2]? == some "full") with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "pael" =>
          match Sts2Sim.PaelFixture.paelVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "tunneler" =>
          match Sts2Sim.TunnelerFixture.tunnelerVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "insatiable" =>
          match Sts2Sim.InsatiableFixture.cycleVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "aeonglass" =>
          match Sts2Sim.AeonglassFixture.cycleVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "bossRewards" =>
          match Sts2Model.Examples.bossRewardProjection (fields[2]? == some "last") with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "nonupeipe" =>
          match Sts2Sim.NonupeipeFixture.vector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "nativeRewards" =>
          match Sts2Sim.NativeRewardsFixture.vector (parseUInt64! (fields[2]?.getD "0"))
              (fields[3]?.getD "") (fields[4]? == some "thin") with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "nativeRewardUpgrade" =>
          Sts2Sim.NativeRewardsFixture.upgrade (parseNat! (fields[2]?.getD "0"))
            (parseNat! (fields[3]?.getD "0")).toUInt32
      | some "nativePotionEdges" =>
          match Sts2Sim.NativeRewardsFixture.potionEdges (fields[2]?.getD "") with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "silentPool" =>
          match Sts2Sim.NativeRewardsFixture.silentPoolVector (parseNat! (fields[2]?.getD "0")) with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "silentNativeRewards" =>
          match Sts2Sim.NativeRewardsFixture.silentVector (parseUInt64! (fields[2]?.getD "0"))
              (parseNat! (fields[3]?.getD "0")) (fields[4]?.getD "") with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | some "nativeMerchant" =>
          match Sts2Sim.NativeMerchantFixture.vector (fields[2]?.getD "") (parseUInt64! (fields[3]?.getD "0"))
              (parseNat! (fields[4]?.getD "0")).toUInt32 with
          | .ok projection => projection
          | .error reason => s!"ERR: {reason}"
      | _ => expeditionReferenceProjection
    | _                     => s!"UNKNOWN_OP:{fields[0]?.getD ""}"

private structure InspectOpts where
  seekStep : Option Nat := none
  viewerId : Option PlayerId := none
  doVerify : Bool := false
  approximate : Bool := false

private def parseInspectOpts (args : List String) (acc : InspectOpts := {}) : Except String InspectOpts :=
  match args with
  | [] => .ok acc
  | "--verify" :: rest => parseInspectOpts rest { acc with doVerify := true }
  | "--approximate" :: rest => parseInspectOpts rest { acc with approximate := true }
  | "--seek" :: kStr :: rest =>
      match kStr.toNat? with
      | some k => parseInspectOpts rest { acc with seekStep := some k }
      | none   => .error s!"Invalid --seek step: {kStr}"
  | "--viewer" :: vStr :: rest =>
      match vStr.toNat? with
      | some v => parseInspectOpts rest { acc with viewerId := some v }
      | none   => .error s!"Invalid --viewer playerId: {vStr}"
  | flag :: _ => .error s!"Unknown --inspect option: {flag}"

private def runInspectCommand (tracePath : String) (optArgs : List String) : IO UInt32 := do
  match parseInspectOpts optArgs with
  | .error e =>
      IO.eprintln s!"Error: {e}"
      return 2
  | .ok opts =>
      if opts.approximate && opts.doVerify then
        IO.eprintln "Error: --approximate cannot be used with --verify"
        return 2
      let env := if opts.approximate then exploratoryVanillaEffectEnv else vanillaEffectEnv
      let raw ← IO.FS.readFile tracePath
      match parseTraceJson raw with
      | .error e =>
          IO.eprintln s!"Trace JSON parse error: {e}"
          return 1
      | .ok bundle =>
          match decodeArchiveBundle env bundle with
          | .error e =>
              IO.eprintln s!"Trace bundle decode error: {e}"
              return 1
          | .ok baseArch =>
              let arch := match opts.viewerId with
                | some v => switchViewer baseArch v
                | none   => baseArch
              let checkedStep := if opts.doVerify then arch.events.length
                else opts.seekStep.getD arch.events.length
              if let some err := (seek env arch checkedStep).actionError then
                IO.eprintln err
                return 1
              let mut exitCode : UInt32 := 0
              if opts.doVerify then
                let audit := verifyTraceChecksums env arch bundle.expectedChecksums
                IO.println s!"ChecksumsVerified={audit.allMatched} (checked={audit.totalChecked}, mismatches={audit.mismatches.length})"
                if !audit.allMatched then
                  for m in audit.mismatches do
                    IO.eprintln s!"  Checksum mismatch at step #{m.eventIndex}: expected={m.expected}, actual={m.actual}"
                  exitCode := 1
              match opts.seekStep with
              | some k => IO.println (inspectArchiveStep env arch k)
              | none   => IO.println (formatTimelineSummary env arch)
              return exitCode

private def runRegressionSuite : IO UInt32 := do
  let catalogTests : List (String × Bool) :=
    [ ("catalog_cards_717", allCards.length == 717)
    , ("catalog_relics_316", allRelics.length == 316)
    , ("catalog_powers_304", allPowers.length == 304)
    , ("generated_cards_410", allGeneratedCards.length == 410)
    , ("generated_potions_38", allGeneratedPotions.length == 38)
    , ("tier2_monsters_19", allGeneratedMonsters.length == 19) ]
  let suite :=
    allVanillaTests ++ allModTemplateTests ++ catalogTests ++ allTimelineTests ++
      allReplayAnalyzerExampleTests ++ allExpeditionTests
  let mut failed : Nat := 0
  for (name, ok) in suite do
    if ok then
      IO.println s!"[PASS] {name}"
    else
      IO.println s!"[FAIL] {name}"
      failed := failed + 1
  IO.println s!"Summary: {suite.length - failed}/{suite.length} tests passed (failed={failed})"
  return if failed == 0 then 0 else 1

private def auditCardPrograms : IO UInt32 := do
  let mut complete := 0
  let mut missing := 0
  for entry in Sts2Model.Catalog.allCards do
    let card : CardInstance :=
      { instanceId := 0, ownerId := 0, modelId := ModelId.mkCard entry.id
        cardType := entry.cardType, rarity := entry.rarity, targetType := entry.targetType
        keywords := entry.keywords, tags := entry.tags, baseStarCost := entry.baseStarCost
        energyCost := CardEnergyCost.mkCanonical entry.baseCost entry.costsX }
    let base := (vanillaCardEffect card).isSome
    let upgraded := (vanillaCardEffect { card with upgradeLevel := 1 }).isSome
    if base && upgraded then
      complete := complete + 1
    else
      missing := missing + 1
      IO.println s!"{entry.id}\t{if !base && !upgraded then "both" else if !base then "base" else "upgraded"}"
  IO.println s!"OnPlay: {complete}/{complete + missing} with both variants; {missing} missing"
  return 0

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--diff", path] =>
      let content ← IO.FS.readFile path
      let lines := content.splitOn "\n"
      for line in lines do
        let t := line.trimAscii.toString
        if !t.isEmpty then
          IO.println (evalDiffLine t)
      return 0
  | ["--timeline-demo"] =>
      IO.println runLateVulnerableDemo
      return 0
  | ["--export-sample-trace", outPath] =>
      IO.FS.writeFile outPath (serializeTraceJson sampleTraceBundle true)
      IO.println s!"Exported sample trace bundle (schemaVersion={traceSchemaVersion}) to {outPath}"
      return 0
  | ["--observe-combat", path] =>
      Sts2Sim.ObservedCombat.run path
  | ["--silent-rl", course] =>
      Sts2Sim.SilentRL.run course
  | ["--replay-silent-victory"] =>
      match Sts2Sim.SilentVictoryFixture.replay with
      | .ok report => IO.println report; return 0
      | .error reason => IO.eprintln reason; return 1
  | ["--replay-silent-native-shops"] =>
      match Sts2Sim.NativeMerchantFixture.replayStartup with
      | .ok report => IO.println report; return 0
      | .error reason => IO.eprintln reason; return 1
  | ["--audit-card-programs"] => auditCardPrograms
  | ["--audit-run-history", path] =>
      Sts2Sim.RunHistoryAudit.run path
  | ["--audit-act-map", path] =>
      Sts2Sim.ActMapAudit.run path
  | "--inspect" :: tracePath :: rest =>
      runInspectCommand tracePath rest
  | _ =>
      runRegressionSuite
