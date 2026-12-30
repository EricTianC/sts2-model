/-
  Executable unit tests covering all 24 Wave 6C card-play, cost-modification,
  draw-reaction, energy-threshold, and card-location Powers.
-/
import Sts2Model

namespace Sts2Tests.PowerWave6CTests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content

private def mkCard! (entry : String) (pid : PlayerId := 1) (id : CardInstanceId) : CardInstance :=
  (instantiateCard entry pid id).getD default

private def mkPow (iid : PowerInstanceId) (entry : String) (oid : CreatureId) (amt : Int)
    (pType : PowerType := .buff) (sType : PowerStackType := .counter)
    (applier : Option CreatureId := none) : PowerInstance :=
  { instanceId := iid, modelId := ModelId.mkPower entry, ownerId := oid
  , applierId := applier, powerType := pType, stackType := sType, amount := amt }

private def mkPlayer (pid : PlayerId := 1) (cid : CreatureId := 101) (charEntry : String := "IRONCLAD")
    (energy : Nat := 10) (hand : List CardInstance := []) (draw : List CardInstance := [])
    (discard : List CardInstance := []) : Player :=
  { playerId := pid, creatureId := cid, characterId := ModelId.mkCharacter charEntry
  , baseMaxEnergy := energy, baseOrbSlots := if charEntry == "DEFECT" then 3 else 0
  , potions := [none, none, none]
  , combatState := some
      { energy := energy, baseMaxEnergy := energy, turnNumber := 1, phase := .play
      , piles := { hand, draw, discard }
      , orbQueue := { capacity := 3 } } }

private def mkAlly (id : CreatureId := 101) (pid : PlayerId := 1) (charEntry : String := "IRONCLAD")
    (hp : Nat := 70) (maxHp : Nat := 70) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id, modelId := ModelId.mkCharacter charEntry, side := .player, playerId := some pid
  , currentHp := hp, maxHp := maxHp, block := blk, powers := powers }

private def mkEnemy (id : CreatureId := 200) (hp : Nat := 80) (maxHp : Nat := 80) (blk : Nat := 0)
    (powers : List PowerInstance := []) : Creature :=
  { id := id, modelId := ModelId.mkMonster "BIG_DUMMY", side := .enemy
  , currentHp := hp, maxHp := maxHp, block := blk
  , monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" }, powers := powers }

private def mkState (players : List Player) (allies : List Creature) (enemies : List Creature)
    (seed : UInt64 := 6063) : CombatState :=
  { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
  , players := players, allies := allies, enemies := enemies, nextInstanceId := 500
  , rng := Rng.ofSeed seed
  , shuffleRng := some (Rng.ofSeed (seed + 1))
  , combatEnergyCostsRng := some (Rng.ofSeed (seed + 2))
  , combatCardSelectionRng := some (Rng.ofSeed (seed + 3))
  , combatOrbsRng := some (Rng.ofSeed (seed + 4))
  , combatCardGenerationRng := some (Rng.ofSeed (seed + 5))
  , combatPotionGenerationRng := some (Rng.ofSeed (seed + 6)) }

private def findC (cs : CombatState) (cid : CreatureId) : Creature :=
  (cs.findCreature cid).getD default

private def pilesOf (cs : CombatState) (pid : PlayerId) : PlayerPiles :=
  ((cs.findPlayer pid).bind (·.combatState)).elim {} (·.piles)

private def endSide (cs : CombatState) (side : CombatSide) : CombatState :=
  match runSideTurnEndLifecycle cs (vanillaBehaviorRegistry cs) side with
  | .ok (s, _) => s
  | .error _ => default

-- 1. DanseMacabre (cost >= 2 -> block), SpiritOfAsh (ethereal -> block), TheSealedThrone (any play -> stars)
private def testBeforePlayTriggers : Bool :=
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20 -- cost 1
  let bash := mkCard! "BASH" 1 21              -- cost 2
  let etherealStrike := { mkCard! "STRIKE_IRONCLAD" 1 22 with keywords := [.ethereal] }
  let p1 := mkPlayer 1 101 "REGENT" 10 (hand := [strike, bash, etherealStrike])
  let a1 := mkAlly 101 1 "REGENT" 70 70 0 (powers :=
    [ mkPow 10 "DANSE_MACABRE_POWER" 101 5
    , mkPow 11 "SPIRIT_OF_ASH_POWER" 101 4
    , mkPow 12 "THE_SEALED_THRONE_POWER" 101 2 ])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  -- Play 1-cost Strike: only SealedThrone (+2 stars), 0 block
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  -- Play 2-cost Bash: DanseMacabre (+5 blk) + SealedThrone (+2 stars -> 4)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  -- Play 1-cost Ethereal Strike: SpiritOfAsh (+4 blk -> 9) + SealedThrone (+2 stars -> 6)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 (some 200)
  let stars3 := ((r3.combat.findPlayer 1).bind (·.combatState)).map (·.stars)
  (findC r1.combat 101).block == 0 &&
    (findC r2.combat 101).block == 5 &&
    (findC r3.combat 101).block == 9 &&
    stars3 == some 6

-- 2. Encore blocks further plays once Amount cards played and removes self at turn end
private def testEncore : Bool :=
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let s2 := mkCard! "STRIKE_IRONCLAD" 1 21
  let s3 := mkCard! "STRIKE_IRONCLAD" 1 22
  let p1 := mkPlayer 1 101 "IRONCLAD" 10 (hand := [s1, s2, s3])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "ENCORE_POWER" 101 2 .debuff])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  let (can3, _) := canPlay r2.combat (vanillaBehaviorRegistry r2.combat) 1 s3 .none
  let csEnd := endSide r2.combat .player
  (findC r2.combat 200).currentHp == 88 &&
    !can3 &&
    !(findC csEnd 101).hasPower (ModelId.mkPower "ENCORE_POWER")

-- 3. Ensemble zeroes OTHER players' hand/play card costs and decrements when they play
private def testEnsemble : Bool :=
  let s1 := mkCard! "BASH" 1 20
  let s2 := mkCard! "BASH" 2 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 5 (hand := [s1])
  let p2 := mkPlayer 2 102 "IRONCLAD" 5 (hand := [s2])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "ENSEMBLE_POWER" 101 2])
  let a2 := mkAlly 102 2 "IRONCLAD" 70 70 0
  let cs0 := mkState [p1, p2] [a1, a2] [mkEnemy 200 100 100]
  let costP1 := effectiveEnergyCost cs0 (vanillaBehaviorRegistry cs0) s1
  let costP2 := effectiveEnergyCost cs0 (vanillaBehaviorRegistry cs0) s2
  let rP2 := execPlayCardHeadless vanillaEffectEnv cs0 2 21 (some 200)
  let eP2 := ((rP2.combat.findPlayer 2).bind (·.combatState)).map (·.energy)
  costP1 == 2 && costP2 == 0 && eP2 == some 5 &&
    (findC rP2.combat 101).getPowerAmount (ModelId.mkPower "ENSEMBLE_POWER") == 1

-- 4. FreeAttack, FreePower, and Veilpiercer zero matching card costs in hand/play and decrement
private def testFreeCardPowers : Bool :=
  let bash := mkCard! "BASH" 1 20
  let inflame := mkCard! "INFLAME" 1 21
  let ethDef := { mkCard! "DEFEND_IRONCLAD" 1 22 with keywords := [.ethereal] }
  let p1 := mkPlayer 1 101 "IRONCLAD" 5 (hand := [bash, inflame, ethDef])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers :=
    [ mkPow 10 "FREE_ATTACK_POWER" 101 1
    , mkPow 11 "FREE_POWER_POWER" 101 1
    , mkPow 12 "VEILPIERCER_POWER" 101 1 ])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 none
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 none
  let eFinal := ((r3.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  let aFinal := findC r3.combat 101
  eFinal == some 5 &&
    !aFinal.hasPower (ModelId.mkPower "FREE_ATTACK_POWER") &&
    !aFinal.hasPower (ModelId.mkPower "FREE_POWER_POWER") &&
    !aFinal.hasPower (ModelId.mkPower "VEILPIERCER_POWER")

private def testHexedFreeCards : Bool := Id.run do
  let p := mkPlayer 1 101 "IRONCLAD" 1 (hand := [mkCard! "SLICE" 1 20, mkCard! "BASH" 1 21])
  let ally := mkAlly (powers := [mkPow 10 "VEILPIERCER_POWER" 101 2, mkPow 11 "SPIRIT_OF_ASH_POWER" 101 4])
  let start := mkState [p] [ally] [mkEnemy 200]
  let hex := mkGenPower "HEX_POWER" .debuff .single .none false
  let active := (applyPower start (vanillaBehaviorRegistry start) hex 101 (Dec.ofNat 2) (some 200)).1
  let slice := execPlayCardHeadless vanillaEffectEnv active 1 20 (some 200)
  let bash := execPlayCardHeadless vanillaEffectEnv slice.combat 1 21 (some 200)
  let free := ModelId.mkPower "VEILPIERCER_POWER"
  return slice.accepted && (findC slice.combat 101).getPowerAmount free == 1 &&
    bash.accepted && !(findC bash.combat 101).hasPower free && (findC bash.combat 101).block == 8 &&
    ((bash.combat.findPlayer 1).bind (·.combatState)).any (·.energy == 1) &&
    (pilesOf bash.combat 1).discard.all (fun c => !c.hasKeyword .ethereal)

private def testStretchWithoutOsty : Bool := Id.run do
  let p := mkPlayer 1 101 "FOOL" 2 (hand := [mkCard! "BONE_SHARDS" 1 20, mkCard! "DEFEND_FOOL" 1 21])
  let ally := mkAlly 101 1 "FOOL" (powers := [mkPow 10 "STRETCH_POWER" 101 7])
  let shards := execPlayCardHeadless vanillaEffectEnv (mkState [p] [ally] [mkEnemy 200]) 1 20 none
  let owner := findC shards.combat 101
  let some power := owner.getPower stretchPowerId | return false
  let defend := execPlayCardHeadless vanillaEffectEnv shards.combat 1 21 none
  return shards.accepted && owner.block == 0 && power.amount == 7 &&
    (StretchPlay.fromData power.internalData).isNone &&
    power.internalData.getInt? InternalKey.stretchStartedAmount == some 7 &&
    defend.accepted && (findC defend.combat 101).block == 12 && !(findC defend.combat 101).hasPower stretchPowerId

-- 5. Feral returns up to Amount 0-cost non-dupe Attacks to top of hand and resets at turn start
private def testFeral : Bool :=
  let a1c := mkCard! "SLICE" 1 20
  let a2c := mkCard! "SLICE" 1 21
  let p1 := mkPlayer 1 101 "DEFECT" 5 (hand := [a1c, a2c])
  let a1 := mkAlly 101 1 "DEFECT" 70 70 0 (powers := [mkPow 10 "FERAL_POWER" 101 1])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  -- 1st 0-cost attack returns to top of hand
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let inHand1 := (pilesOf r1.combat 1).hand.map (·.instanceId)
  -- 2nd 0-cost attack goes to discard
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  let inDisc2 := (pilesOf r2.combat 1).discard.map (·.instanceId)
  -- Turn start resets counter to 0 -> playing 20 returns to hand again!
  let (csReset, _) := runSideTurnStartLifecycle r2.combat (vanillaBehaviorRegistry r2.combat) .player
  let r3 := execPlayCardHeadless vanillaEffectEnv csReset 1 20 (some 200)
  inHand1 == [20, 21] && inDisc2 == [21] && (pilesOf r3.combat 1).hand.map (·.instanceId) == [20]

-- Distilled Chaos spends no energy for either card. Only Slice consumes
-- Feral's first return before the power even exists (FeralPower.cs:31–35).
private def testFeralAfterChaos : Bool := Id.run do
  for (entry, returns) in [("STRIKE_DEFECT", true), ("SLICE", false)] do
    let hand := [mkCard! "FERAL" 1 20, mkCard! "SLICE" 1 21, mkCard! "FERAL" 1 22]
    let p := { mkPlayer 1 101 "DEFECT" 4 hand [mkCard! entry 1 23] with
               potions := [some { modelId := .mkPotion "DISTILLED_CHAOS" }] }
    let cs := mkState [p] [mkAlly 101 1 "DEFECT"] [mkEnemy 200]
    let .ok { combat := auto, .. } := execUsePotionHeadless vanillaEffectEnv cs 1 0 none | return false
    unless ((auto.findPlayer 1).bind (·.combatState)).any (·.energy == 4) &&
        (pilesOf auto 1).discard.map (·.instanceId) == [23] do return false
    let first := execPlayCardHeadless vanillaEffectEnv auto 1 20 none
    let attack := execPlayCardHeadless vanillaEffectEnv first.combat 1 21 (some 200)
    let piles := pilesOf attack.combat 1
    unless first.accepted && attack.accepted && piles.hand.any (·.instanceId == 21) == returns &&
        piles.discard.any (·.instanceId == 21) == !returns do return false
    let restore (s : CombatState) :=
      { s with history := #[], historyComplete := false, historyLoadedDuringTurns := [(1, 1)] }
    let partialHistory := restore auto
    let rejected := execPlayCardHeadless vanillaEffectEnv partialHistory 1 20 none
    let later := partialHistory.updatePlayer 1 fun q =>
      { q with combatState := q.combatState.map fun pcs => { pcs with turnNumber := 2 } }
    let stack := execPlayCardHeadless vanillaEffectEnv (restore attack.combat) 1 22 none
    let some power := (findC stack.combat 101).getPower (ModelId.mkPower "FERAL_POWER") | return false
    unless !rejected.accepted && rejected.combat == partialHistory &&
        rejected.error == some "missing combat history for card: FERAL" &&
        (execPlayCardHeadless vanillaEffectEnv later 1 20 none).accepted &&
        stack.accepted && power.amount == 2 && power.internalData.getNat? InternalKey.feralZeroAttacks == some 1 do
      return false
  return true

/-- Skewer's hit count uses captured X. Feral and Ivory Tile instead read the
    value at AutoPlay, *after* the Earring's payment and any Orbit refund. -/
private def autoPlayEnergyWindow : Bool := Id.run do
  let tile : RelicInstance := { modelId := .mkRelic "IVORY_TILE", rarity := .rare }
  let ear : RelicInstance := { modelId := .mkRelic "WHISPERING_EARRING", rarity := .ancient }
  let card := mkCard! "SKEWER" 1 20
  let base := mkPlayer 1 101 "SILENT" 4 [card]
  let setup := fun (p : Player) (powers : List PowerInstance) =>
    mkState [p] [mkAlly 101 1 "SILENT" (powers := powers)] [mkEnemy 200 100 100]
  let check := fun (r : HeadlessCardResult) (spent remaining hp : Nat) (values : List (Nat × Nat)) =>
    let pays := r.combat.history.foldl (fun total e => match e with
      | .energySpent _ 1 amount => total + amount
      | _ => total) 0
    let plays := r.combat.history.toList.filterMap fun
      | .cardPlayStarted _ play _ => some (play.energySpent, play.resourceEnergyValue)
      | _ => none
    r.accepted && r.error.isNone && r.pending.isNone && pays == spent && plays == values &&
      (r.combat.findCreature 200).any (·.currentHp == hp) &&
      ((r.combat.findPlayer 1).bind (·.combatState)).any fun pcs =>
        pcs.energy == remaining && pcs.piles.discard.map (·.instanceId) == [20]
  let manual := execPlayCardHeadless vanillaEffectEnv (setup { base with relics := [tile] } []) 1 20 (some 200)
  let free := { mkPlayer 1 101 "SILENT" 4 [] [card] with
                relics := [tile], potions := [some { modelId := .mkPotion "DISTILLED_CHAOS" }] }
  let chaos := execUsePotionResumable vanillaEffectEnv (setup free []) 1 0 none
  unless check manual 4 1 68 [(4,4)] && check chaos 0 5 68 [(0,4)] do return false
  let paid := fun (c : CardInstance) (powers : List PowerInstance) =>
    runAutoPhase vanillaEffectEnv (setup { mkPlayer 1 101 "SILENT" 4 [c] with relics := [tile, ear] } powers) 1 false 0 {}
  let .ok ordinary := paid card [] | return false
  let .ok refund := paid card [mkPow 21 "ORBIT_POWER" 101 2] | return false
  let .ok returned := paid card [mkPow 22 "FERAL_POWER" 101 1] | return false
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20
  let .ok fixed := paid { strike with energyCost := strike.energyCost.setThisCombat 3 } [] | return false
  return check ordinary 4 0 68 [(0,0)] && check refund 4 2 68 [(0,2)] &&
    check returned 4 0 68 [(0,0), (0,0)] && check fixed 3 2 94 [(0,3)]

-- 6. Nostalgia sends first Amount Attack/Skill plays to top of draw pile instead of discard
private def testNostalgia : Bool :=
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let d1 := mkCard! "DEFEND_IRONCLAD" 1 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 5 (hand := [s1, d1])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "NOSTALGIA_POWER" 101 1])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 none
  (pilesOf r1.combat 1).draw.map (·.instanceId) == [20] &&
    (pilesOf r2.combat 1).discard.map (·.instanceId) == [21]

-- 7. Gravity & Oblivion capture before play (no self-trigger) and remove at player turn end
private def testGravityAndOblivion : Bool := Id.run do
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let p1 := mkPlayer 1 101 "NECROBINDER" 5 (hand := [s1])
  let a1 := mkAlly 101 1 "NECROBINDER" 70 70 0 (powers := [mkPow 10 "GRAVITY_POWER" 101 4])
  let e1 := mkEnemy 200 80 80 0 (powers := [mkPow 11 "OBLIVION_POWER" 200 5 .debuff .counter (some 101)])
  let e2 := mkEnemy 201 80 80 0
  let cs0 := mkState [p1] [a1] [e1, e2]
  -- Play Strike on e1 (6 dmg): Gravity deals 4 to e1 (70) & e2 (76); Oblivion applies 5 Doom to e1
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let csEnd := endSide r1.combat .player
  -- GravityPower.cs:35–50: stacking during a play only benefits later cards.
  let (started, play) := captureCardPlayObservers cs0 (vanillaBehaviorRegistry cs0) s1
    { cardId := s1.instanceId, playerId := 1, targetId := some 200 }
  let gravity := mkPow 0 "GRAVITY_POWER" 101 0
  let (more, _) := applyPower started (vanillaBehaviorRegistry started) gravity 101 (Dec.ofNat 3) (some 101)
  let .ok after := dispatchAfterCardPlayed more (vanillaBehaviorRegistry more) s1 play | return false
  return (findC after 101).getPowerAmount gravity.modelId == 7 &&
    (findC after 201).currentHp == 76 &&
    (findC r1.combat 200).currentHp == 70 &&
    (findC r1.combat 201).currentHp == 76 &&
    (findC r1.combat 200).getPowerAmount (ModelId.mkPower "DOOM_POWER") == 5 &&
    !(findC csEnd 101).hasPower (ModelId.mkPower "GRAVITY_POWER") &&
    !(findC csEnd 200).hasPower (ModelId.mkPower "OBLIVION_POWER")

-- 8. Storm & Subroutine trigger on Power plays and do NOT trigger on their own application
private def testStormAndSubroutine : Bool :=
  let stormCard := mkCard! "STORM" 1 20
  let subCard := mkCard! "SUBROUTINE" 1 21
  let inflame := mkCard! "INFLAME" 1 22
  let p1 := mkPlayer 1 101 "DEFECT" 10 (hand := [stormCard, subCard, inflame])
  let a1 := mkAlly 101 1 "DEFECT" 70 70 0
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  -- Play Storm (1 cost): Storm itself does NOT channel a Lightning orb!
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 none
  let orbs1 := ((r1.combat.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)
  -- Play Subroutine (1 cost): existing Storm channels 1 Lightning; Subroutine itself does NOT give energy!
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 none
  let orbs2 := ((r2.combat.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)
  let e2 := ((r2.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  -- Play Inflame (1 cost): Storm channels 2nd Lightning AND Subroutine refunds +1 energy!
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 none
  let orbs3 := ((r3.combat.findPlayer 1).bind (·.combatState)).elim [] (·.orbQueue.orbs)
  let e3 := ((r3.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  orbs1.length == 0 && orbs2.length == 1 && e2 == some 8 &&
    orbs3.length == 2 && e3 == some 8

-- 9. Hellraiser auto-plays drawn Strike cards during draw
private def testHellraiser : Bool :=
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20
  let defend := mkCard! "DEFEND_IRONCLAD" 1 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 3 (draw := [strike, defend])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "HELLRAISER_POWER" 101 1 .buff .single])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 50 50]
  match setupPlayerTurnResumable vanillaEffectEnv cs0 1 2 with
  | .error _ => false
  | .ok r =>
      -- Drawn Strike autoplayed (6 dmg -> enemy 44 HP, Strike in discard), Defend stayed in hand
      (findC r.combat 200).currentHp == 44 &&
        (pilesOf r.combat 1).hand.map (·.instanceId) == [21] &&
        (pilesOf r.combat 1).discard.map (·.instanceId) == [20]

-- 10. Iteration draws once on 1st Status card drawn this turn; Pagestorm draws on every Ethereal card drawn
private def testIterationAndPagestorm : Bool :=
  let burn1 := mkCard! "BURN" 1 20
  let burn2 := mkCard! "BURN" 1 21
  let dazed := mkCard! "DAZED" 1 22 -- Ethereal + Status
  let extra1 := mkCard! "STRIKE_IRONCLAD" 1 23
  let extra2 := mkCard! "DEFEND_IRONCLAD" 1 24
  let extra3 := mkCard! "STRIKE_IRONCLAD" 1 25
  let p1 := mkPlayer 1 101 "DEFECT" 3 (draw := [burn1, extra1, burn2, extra2])
  let aIter := mkAlly 101 1 "DEFECT" 70 70 0 (powers := [mkPow 10 "ITERATION_POWER" 101 1])
  let csI0 := mkState [p1] [aIter] [mkEnemy 200]
  -- Draw 1 -> draws burn1 -> Iteration draws extra1 (hand = [burn1, extra1])
  let (csI1, _) := drawCards csI0 (vanillaBehaviorRegistry csI0) 1 1
  -- Draw 1 -> draws burn2 (2nd Status this turn) -> Iteration does NOT trigger (hand = [burn1, extra1, burn2])
  let (csI2, _) := drawCards csI1 (vanillaBehaviorRegistry csI1) 1 1
  let pPage := mkPlayer 1 101 "NECROBINDER" 3 (draw := [dazed, extra3])
  let aPage := mkAlly 101 1 "NECROBINDER" 70 70 0 (powers := [mkPow 11 "PAGESTORM_POWER" 101 1])
  let csP0 := mkState [pPage] [aPage] [mkEnemy 200]
  let (csP1, _) := drawCards csP0 (vanillaBehaviorRegistry csP0) 1 1
  -- Hex grants Ethereal dynamically. The chain reaches the hand cap on both
  -- paths; only the first draw is part of the ordinary turn-start batch.
  let chain := fun (interactive : Bool) => Id.run do
    let cards := (List.range 11).map fun i => mkCard! "DEFEND_SILENT" 1 (30 + i)
    let player := mkPlayer 1 101 "SILENT" 3 (draw := cards)
    let powers := if interactive then mkPow 12 "HELLRAISER_POWER" 101 1 :: aPage.powers else aPage.powers
    let start := mkState [player] [mkAlly 101 1 "SILENT" (powers := powers)] [mkEnemy 200]
    let hex := mkGenPower "HEX_POWER" .debuff .single .none false
    let active := (applyPower start (vanillaBehaviorRegistry start) hex 101 (Dec.ofNat 2) (some 200)).1
    let .ok { combat := after, .. } := runEffectM vanillaEffectEnv active (some 1) 101
      (discard (EffectM.drawFor 1 5 true)) | return false
    let draws := after.history.toList.filterMap fun
      | .cardDrawn _ _ id fromHand _ => some (id, fromHand)
      | _ => none
    return draws == (List.range 10).map (fun i => (30 + i, i == 0)) &&
      (pilesOf after 1).draw.map (·.instanceId) == [40]
  (pilesOf csI1 1).hand.map (·.instanceId) == [20, 23] &&
    (pilesOf csI2 1).hand.map (·.instanceId) == [20, 23, 21] &&
    (pilesOf csP1 1).hand.map (·.instanceId) == [22, 25] && chain false && chain true

-- 11. Juggling clones the 3rd Attack played this turn Amount times to hand and resets at turn end
private def testJuggling : Bool :=
  let s1 := mkCard! "STRIKE_IRONCLAD" 1 20
  let s2 := mkCard! "STRIKE_IRONCLAD" 1 21
  let b3 := mkCard! "BASH" 1 22
  let p1 := mkPlayer 1 101 "IRONCLAD" 10 (hand := [s1, s2, b3])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "JUGGLING_POWER" 101 2])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 (some 200)
  let hand3 := (pilesOf r3.combat 1).hand
  let csEnd := endSide r3.combat .player
  let resetVal := ((findC csEnd 101).getPower (ModelId.mkPower "JUGGLING_POWER")).bind
    (·.internalData.getNat? InternalKey.jugglingAttacks)
  hand3.map (·.modelId.entry) == ["BASH", "BASH"] && resetVal == some 0

-- 12. Motif & SongPath trigger on first play of each melody tag (Wah/Cho/Ki) per turn
private def testMotifAndSongPath : Bool :=
  let wah1 := { mkCard! "STRIKE_IRONCLAD" 1 20 with tags := [.strike, .wah] }
  let wah2 := { mkCard! "STRIKE_IRONCLAD" 1 21 with tags := [.strike, .wah] }
  let cho1 := { mkCard! "DEFEND_IRONCLAD" 1 22 with tags := [.defend, .cho] }
  let cho2 := { mkCard! "DEFEND_IRONCLAD" 1 23 with tags := [.defend, .cho] }
  let d1 := mkCard! "STRIKE_IRONCLAD" 1 30
  let d2 := mkCard! "STRIKE_IRONCLAD" 1 31
  let d3 := mkCard! "STRIKE_IRONCLAD" 1 32
  let p1 := mkPlayer 1 101 "FOOL" 10 (hand := [wah1, wah2, cho1, cho2]) (draw := [d1, d2, d3])
  let a1 := mkAlly 101 1 "FOOL" 70 70 0 (powers :=
    [mkPow 10 "MOTIF_POWER" 101 1, mkPow 11 "SONG_PATH_POWER" 101 6])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  -- 1st Wah draws d1; 2nd Wah draws nothing
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  -- 1st Cho draws d2 AND SongPath grants +6 blk (+5 Defend = 11); 2nd Cho draws nothing (+5 Defend = 16)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 none
  let r4 := execPlayCardHeadless vanillaEffectEnv r3.combat 1 23 none
  (pilesOf r1.combat 1).draw.length == 2 &&
    (pilesOf r2.combat 1).draw.length == 2 &&
    (pilesOf r3.combat 1).draw.length == 1 &&
    (findC r3.combat 101).block == 11 &&
    (pilesOf r4.combat 1).draw.length == 1 &&
    (findC r4.combat 101).block == 16

-- 13. Orbit grants Amount energy per 4 energy spent; PaleBlueDot applies DrawCardsNextTurn once at 5 plays
private def testOrbitAndPaleBlueDot : Bool :=
  let c1 := mkCard! "BASH" 1 20    -- cost 2
  let c2 := mkCard! "BASH" 1 21    -- cost 2 (total 4 -> Orbit +2 energy!)
  let c3 := mkCard! "STRIKE_IRONCLAD" 1 22 -- cost 1
  let c4 := mkCard! "STRIKE_IRONCLAD" 1 23 -- cost 1
  let c5 := mkCard! "STRIKE_IRONCLAD" 1 24 -- cost 1 (5th finished play -> PaleBlueDot!)
  let c6 := mkCard! "STRIKE_IRONCLAD" 1 25 -- cost 1 (total 8 -> Orbit +2 energy again; PaleBlueDot does NOT re-trigger!)
  let p1 := mkPlayer 1 101 "REGENT" 6 (hand := [c1, c2, c3, c4, c5, c6])
  let a1 := mkAlly 101 1 "REGENT" 70 70 0 (powers :=
    [mkPow 10 "ORBIT_POWER" 101 2, mkPow 11 "PALE_BLUE_DOT_POWER" 101 2])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 200 200]
  let r1 := execPlayCardHeadless vanillaEffectEnv cs0 1 20 (some 200)
  let r2 := execPlayCardHeadless vanillaEffectEnv r1.combat 1 21 (some 200)
  let r3 := execPlayCardHeadless vanillaEffectEnv r2.combat 1 22 (some 200)
  let r4 := execPlayCardHeadless vanillaEffectEnv r3.combat 1 23 (some 200)
  let r5 := execPlayCardHeadless vanillaEffectEnv r4.combat 1 24 (some 200)
  let r6 := execPlayCardHeadless vanillaEffectEnv r5.combat 1 25 (some 200)
  -- Energy: 6 - 2(4) - 2+2(4) - 1(3) - 1(2) - 1(1) - 1+2(2) = 2
  let e2 := ((r2.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  let e6 := ((r6.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  let drawId := ModelId.mkPower "DRAW_CARDS_NEXT_TURN_POWER"
  e2 == some 4 && e6 == some 2 &&
    (findC r4.combat 101).getPowerAmount drawId == 0 &&
    (findC r5.combat 101).getPowerAmount drawId == 2 &&
    (findC r6.combat 101).getPowerAmount drawId == 2

-- 14. Rage, Tangled (afflicts existing + newly entered Attacks, +cost, clears on removal), and 24-power registry
private def testRageTangledAndRegistry : Bool :=
  let strike := mkCard! "STRIKE_IRONCLAD" 1 20
  let defend := mkCard! "DEFEND_IRONCLAD" 1 21
  let p1 := mkPlayer 1 101 "IRONCLAD" 10 (hand := [strike, defend])
  let a1 := mkAlly 101 1 "IRONCLAD" 70 70 0 (powers := [mkPow 10 "RAGE_POWER" 101 3])
  let cs0 := mkState [p1] [a1] [mkEnemy 200 100 100]
  -- Apply Tangled(1) -> afflicts existing Strike with ENTANGLED (not Defend), raising cost 1 -> 2
  let tangTmpl : PowerInstance :=
    { instanceId := 0, modelId := ModelId.mkPower "TANGLED_POWER", ownerId := 101, powerType := .debuff }
  let (csT, _) := applyPower cs0 (vanillaBehaviorRegistry cs0) tangTmpl 101 Dec.one (some 200)
  let handT := (pilesOf csT 1).hand
  let strikeT := (handT.find? (·.instanceId == 20)).getD default
  let defendT := (handT.find? (·.instanceId == 21)).getD default
  let costStrikeT := effectiveEnergyCost csT (vanillaBehaviorRegistry csT) strikeT
  -- Play Strike (costs 2 energy due to Tangled; Rage grants +3 block)
  let rPlay := execPlayCardHeadless vanillaEffectEnv csT 1 20 (some 200)
  let eAfter := ((rPlay.combat.findPlayer 1).bind (·.combatState)).map (·.energy)
  -- Newly entered Attack card also gets ENTANGLED
  let newAtk := mkCard! "STRIKE_IRONCLAD" 1 30
  let csGen := finishGeneratedCard vanillaBehaviorRegistry rPlay.combat newAtk (some 1) .hand .bottom
  let genAff := ((pilesOf csGen 1).hand.find? (·.instanceId == 30)).bind (·.affliction)
  -- Player turn end removes Rage & Tangled and clears ENTANGLED from all cards
  let csEnd := endSide csGen .player
  let anyEntangled := (pilesOf csEnd 1).allCards.any fun c =>
    c.affliction.any (·.modelId == ModelId.mkAffliction "ENTANGLED")
  let allResolved := wave6CardFlowPowerEntries.length == 24 &&
    wave6CardFlowPowerEntries.all (fun (id, _) => (lookupPowerBehavior id).isSome)
  strikeT.affliction.any (·.modelId == ModelId.mkAffliction "ENTANGLED") &&
    defendT.affliction.isNone &&
    costStrikeT == 2 &&
    eAfter == some 8 &&
    (findC rPlay.combat 101).block == 3 &&
    genAff.any (·.modelId == ModelId.mkAffliction "ENTANGLED") &&
    !(findC csEnd 101).hasPower (ModelId.mkPower "RAGE_POWER") &&
    !(findC csEnd 101).hasPower (ModelId.mkPower "TANGLED_POWER") &&
    !anyEntangled &&
    allResolved

/-- A mod can observe both payment windows. Its two-star grant must survive,
    but must not increase Stardust's X. The same card is still in hand during
    both callbacks, then in Play for the destination hook. -/
private def paymentWindows : Bool := Id.run do
  let observer : ModelId := ⟨"MODIFIER", "PAYMENT_OBSERVER"⟩
  let cases : List (String × Nat × Nat × Nat × Nat × Nat × Nat) :=
    [("SKEWER",4,5,3,4,3,68), ("STARDUST",3,5,0,0,5,75), ("SKEWER",0,0,0,0,0,100),
     ("STRIKE_IRONCLAD",1,5,1,1,5,94), ("STRIKE_IRONCLAD",1,4,1,1,5,100), ("STARDUST",3,0,0,0,0,100)]
  for (entry, energy, stars, starCost, paid, spent, hp) in cases do
    let some base := instantiateCard entry 1 20 | return false
    let cost := if entry == "STRIKE_IRONCLAD" then base.energyCost.setThisCombat 3 else base.energyCost
    let card := { base with energyCost := cost, baseStarCost := starCost, lastStarsSpent := 7 }
    let p := { mkPlayer 1 101 "REGENT" with combatState := some { energy, stars, piles.hand := [card] } }
    let cs := { mkState [p] [mkAlly 101 1 "REGENT"] [mkEnemy 200 100 100] with modifiers := [observer] }
    let finalStars := stars + 2 - spent
    let behavior : HookBehavior :=
      { shouldPayExcessEnergyCostWithStars := fun _ _ => true
        afterEnergySpent := fun _ state live amount =>
          let logged := state.history.toList.filterMap fun | .energySpent _ 1 n => some n | _ => none
          if amount == paid && logged == (if paid == 0 then [] else [paid]) &&
              live.lastStarsSpent == 7 && (!live.energyCost.costsX || live.energyCost.capturedXValue == paid) &&
              ((state.findPlayer 1).bind (·.combatState)).any (fun st =>
                st.energy == energy - paid && st.stars == stars && st.piles.hand == [live]) then
            [.gainStars 1 2, .addCardKeyword 1 live.instanceId .innate]
          else []
        afterStarsSpent := fun _ owner n =>
          if owner.combatState.any (fun st => st.stars == finalStars &&
              st.piles.hand.any (fun c => c.lastStarsSpent == n && c.hasKeyword .innate)) then
            [.gainBlock owner.creatureId (Dec.ofNat (n+1)) BlockProps.nonCardUnpowered]
          else []
        modifyCardPlayResultLocation := fun _ owner live play =>
          if live.lastStarsSpent == spent && live.hasKeyword .innate &&
              owner.combatState.any (fun st => st.stars == finalStars && st.piles.play == [live]) then
            (.draw, .top)
          else (play.resultPile, play.resultPosition) }
    let env := { vanillaEffectEnv with behaviorReg := fun state mid =>
      if mid == observer then behavior else vanillaBehaviorRegistry state mid }
    let target := if card.targetType == .anyEnemy then some 200 else none
    let r := execPlayCardHeadless env cs 1 20 target
    let (sync, ok) := playCard cs (env.behaviorReg cs) 1 20 target
    if spent > stars then
      unless !ok && sync == cs && !r.accepted && r.error.isNone && r.combat == cs && r.history.isEmpty do return false
      continue
    let receipts := r.history.filterMap fun
      | .energySpent _ _ 1 n => some (Int.ofNat n)
      | .starsModified _ _ 1 n => some n
      | _ => none
    let expected := (if paid == 0 then [] else [Int.ofNat paid]) ++ (if spent == 0 then [] else [-(Int.ofNat spent)])
    unless ok && r.accepted && r.error.isNone && r.pending.isNone && receipts == expected &&
        (r.combat.findCreature 200).any (·.currentHp == hp) do return false
    for state in [sync, r.combat] do
      let some st := (state.findPlayer 1).bind (·.combatState) | return false
      unless st.energy == energy - paid && st.stars == finalStars && st.piles.draw.map (·.instanceId) == [20] &&
          (state.findCreature 101).any (·.block == if spent == 0 then 0 else spent+1) &&
          !(playCard state (env.behaviorReg state) 1 20 target).2 do return false
  return true

def allPowerWave6CTests : List (String × Bool) :=
  [ ("wave6c_danse_macabre_spirit_of_ash_and_sealed_throne", testBeforePlayTriggers)
  , ("wave6c_encore_play_limit_and_turn_end_removal", testEncore)
  , ("wave6c_ensemble_teammate_free_cost_and_decrement", testEnsemble)
  , ("wave6c_free_attack_free_power_and_veilpiercer", testFreeCardPowers)
  , ("wave6c_veilpiercer_and_spirit_of_ash_use_live_hex", testHexedFreeCards)
  , ("wave6c_stretch_keeps_last_capture_without_osty", testStretchWithoutOsty)
  , ("wave6c_feral_zero_cost_attack_return_and_reset", testFeral)
  , ("feral_counts_energy_value_before_application_and_retains_it_on_stack", testFeralAfterChaos)
  , ("autoplay_x_payment_refund_feral_and_ivory_tile", autoPlayEnergyWindow)
  , ("wave6c_nostalgia_first_attack_or_skill_to_draw_top", testNostalgia)
  , ("wave6c_gravity_and_oblivion_capture_and_expiry", testGravityAndOblivion)
  , ("wave6c_storm_and_subroutine_capture_no_self_trigger", testStormAndSubroutine)
  , ("wave6c_hellraiser_autoplays_drawn_strike", testHellraiser)
  , ("wave6c_iteration_first_status_and_pagestorm_ethereal", testIterationAndPagestorm)
  , ("wave6c_juggling_clones_third_attack_and_resets", testJuggling)
  , ("wave6c_motif_and_song_path_first_melody_tags", testMotifAndSongPath)
  , ("wave6c_orbit_energy_threshold_and_pale_blue_dot_five_plays", testOrbitAndPaleBlueDot)
  , ("wave6c_rage_tangled_affliction_and_24_power_registry", testRageTangledAndRegistry)
  , ("card_energy_then_stars_live_hand_and_paid_entry", paymentWindows)
  ]

end Sts2Tests.PowerWave6CTests
