/- The two Glory death mechanics differ in identity, RNG usage and phase timing. -/
import Sts2Tests.Fixtures.GloryFixture

namespace Sts2Tests.GloryWave3C2RevivalTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Command Sts2Model.Combat Sts2Model.Content
open Sts2Model.Replay Sts2Tests.Fixtures.GloryFixture

private def axebot := enemy 200 "AXEBOT" 80 "" "front"

private def stockCycle : Bool := Id.run do
  let some opening := turn (combat [axebot] 9) | return false
  let some combo := turn opening | return false
  let replaced := hit combo 80
  let [second] := replaced.hittableEnemies | return false
  let some boot := turn replaced | return false
  let some uppercut := turn boot | return false
  let last := hit uppercut 100 second.id
  let [third] := last.hittableEnemies | return false
  let some finalBoot := turn last | return false
  let dead := hit finalBoot 115 third.id
  return hp opening 382 && power opening 101 "FRAIL_POWER" 2 && power opening 101 "WEAK_POWER" 2 &&
    hp combo 360 && second.id != 200 && second.maxHp == 90 && second.monster.any (·.slotName == "front") &&
    power replaced second.id "STOCK_POWER" 1 && moveIs boot second.id "BOOT_UP_MOVE" &&
    (boot.findCreature second.id).any (·.block == 15) && power boot second.id "STRENGTH_POWER" 4 &&
    hp uppercut 338 && third.id != second.id && third.maxHp == 100 && third.monster.any (·.slotName == "front") &&
    power finalBoot third.id "STOCK_POWER" 0 && power finalBoot third.id "STRENGTH_POWER" 8 &&
    last.nicheRng.any (·.counter == 2) && (checkWinCondition dead (vanillaBehaviorRegistry dead)).2 == .victory

private def stockAllocation : Bool := Id.run do
  let cs := combat [axebot] 8 (multiplayer := true)
  let [replacement] := (hit cs 80).hittableEnemies | return false
  let failed := hit { cs with nicheRng := none } 80
  let .error reason := execEnemyTurnHeadless vanillaEffectEnv failed | return false
  return replacement.maxHp == 216 && failed.hittableEnemies.isEmpty && reason.contains "Niche"

private def subjectForms : Bool := Id.run do
  let cs := combat [enemy 200 "TEST_SUBJECT" 100]
  -- A compulsory state installed after BITE cannot advance past RESPAWN
  -- at the round boundary, even with no living primary enemy left.
  let (doomed, _) := applyPower cs (vanillaBehaviorRegistry cs)
    (mkGenPower "DOOM_POWER" .debuff .counter .none false) 200 (Dec.ofNat 100) (some 101)
  let some waiting := turn doomed | return false
  let some recovered := turn waiting | return false
  let some first := turn cs | return false
  let down := hit first 100
  let blocked := applyPower down (vanillaBehaviorRegistry down) (mkWeakPower 2) 200 (Dec.ofNat 2) (some 101)
  let some revived := turn blocked.1 | return false
  let some claw := turn revived | return false
  let some extra := turn claw | return false
  let some finalForm := turn (hit extra 200) | return false
  let protectedHit := hit finalForm 50
  let some lacerate := turn protectedHit | return false
  let some pounce := turn lacerate | return false
  let some growl := turn pounce | return false
  let dead := hit growl 300
  return hp first 380 && intent first "SKULL_BASH_MOVE" && intent down "RESPAWN_MOVE" &&
    hp waiting 380 && (waiting.findCreature 200).any Creature.isDead && intent waiting "RESPAWN_MOVE" &&
    moveIs recovered 200 "RESPAWN_MOVE" && (recovered.findCreature 200).any (·.currentHp == 200) &&
    intent recovered "MULTI_CLAW_MOVE" && hp recovered 380 &&
    blocked.2.isNone && (revived.findCreature 200).any (·.currentHp == 200) &&
    power revived 200 "ENRAGE_POWER" 0 && power revived 200 "PAINFUL_STABS_POWER" 1 &&
    hp claw 350 && hp extra 310 && (piles extra).any (fun p => p.discard.countP (·.modelId.entry == "WOUND") == 7) &&
    (finalForm.findCreature 200).any (fun c => c.currentHp == 300 && c.monster.any (·.shouldDisappearFromDoom)) &&
    power finalForm 200 "ADAPTABLE_POWER" 0 && power finalForm 200 "PAINFUL_STABS_POWER" 0 &&
    (protectedHit.findCreature 200).any (·.currentHp == 299) && hp lacerate 280 && hp pounce 235 &&
    power lacerate 200 "INTANGIBLE_POWER" 0 && power pounce 200 "INTANGIBLE_POWER" 1 &&
    power growl 200 "STRENGTH_POWER" 2 && intent growl "PHASE3_LACERATE_MOVE" &&
    (piles growl).any (fun p => p.discard.countP (·.modelId.entry == "BURN") == 3) &&
    (checkWinCondition dead (vanillaBehaviorRegistry dead)).2 == .victory

private def subjectReplay : Bool := Id.run do
  let cs := combat [enemy 200 "TEST_SUBJECT" 111] 10 (multiplayer := true) (dread := true)
  let some revived := turn (hit cs 111) | return false
  let some first := turn revived | return false
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot first)) | return false
  let .ok restored := decodeCombatSnapshot wire | return false
  let some second := turn restored | return false
  let some finalForm := turn (hit second 551) | return false
  return power cs 200 "ENRAGE_POWER" 4 && hp first 356 && hp second 301 &&
    (second.findCreature 102).any (·.currentHp == 301) &&
    (restored.findCreature 200).any (fun c => c.maxHp == 551 && c.monster.any (!·.shouldDisappearFromDoom)) &&
    (finalForm.findCreature 200).any (·.currentHp == 813) && finalForm.nicheRng == cs.nicheRng

private def crushUnderStock : Bool := [false, true].all fun up => Id.run do
  let some base := instantiateCard "CRUSH_UNDER" 1 10 | return false
  let .ok card := (if up then vanillaUpgradeCard base else .ok base) | return false
  let initial := combat [axebot, enemy 201 "BIG_DUMMY" 30] 9
  let cs := (initial.updateCreature 200 fun c => { c with currentHp := 2 }).updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun s => { s with piles.hand := [card] } }
  let played := execPlayCardHeadless vanillaEffectEnv cs 1 10 none
  let some bot := played.combat.hittableEnemies.find? (·.modelId == axebot.modelId) | return false
  let some survivor := played.combat.findCreature 201 | return false
  return played.accepted && bot.id != 200 && bot.currentHp == bot.maxHp &&
    !bot.hasPower (ModelId.mkPower "CRUSH_UNDER_POWER") && !bot.hasPower (ModelId.mkPower "STRENGTH_POWER") &&
    survivor.currentHp == (if up then 21 else 22) &&
    power played.combat 201 "CRUSH_UNDER_POWER" (if up then 2 else 1) &&
    power played.combat 201 "STRENGTH_POWER" (if up then -2 else -1)

def allGloryRevivalTests : List (String × Bool) :=
  [ ("glory_axebot_stock_boot_and_last_kill", stockCycle)
  , ("glory_stock_multiplayer_and_missing_niche", stockAllocation)
  , ("crush_under_targets_original_survivors_not_stock", crushUnderStock)
  , ("glory_subject_revive_claw_and_nemesis", subjectForms)
  , ("glory_subject_dread_multiplayer_trace", subjectReplay) ]

end Sts2Tests.GloryWave3C2RevivalTests
