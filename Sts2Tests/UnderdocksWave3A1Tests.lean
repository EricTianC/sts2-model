/- Underdocks Wave 3A-1 behavior through headless card play, intent, and enemy turns. -/
import Sts2Model

namespace Sts2Tests.UnderdocksWave3A1Tests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Model.Replay

private def enemy (id : CreatureId) (entry : String) (hp : Nat)
    (move : String := "") (slot : String := "") : Creature :=
  let mid := ModelId.mkMonster entry
  { id, modelId := mid, side := .enemy, currentHp := hp, maxHp := hp
  , monster := some { modelId := mid, currentMoveId := move, slotName := slot } }

private def combat (enemies : List Creature) (asc : Nat := 0)
    (hand : List CardInstance := []) (seed : UInt64 := 0) : CombatState :=
  let model := ModelId.mkCharacter "IRONCLAD"
  runMonsterRoomEntry vanillaEffectEnv
    { ascensionLevel := asc, enemies, monsterAiRng := some (Rng.ofSeed seed)
    , shuffleRng := some (Rng.ofSeed 27)
    , nicheRng := some (Rng.ofSeed 13)
    , allies := [{ id := 101, modelId := model, side := .player, playerId := some 1,
                   currentHp := 200, maxHp := 200 }]
    , players := [{ playerId := 1, creatureId := 101, characterId := model,
                    combatState := some { phase := .play, energy := 3, piles := { hand } } }] }

private def turn (cs : CombatState) : Option CombatState :=
  (execEnemyTurnHeadless vanillaEffectEnv cs).toOption.map Prod.fst

private def hp (cs : CombatState) (value : Nat) : Bool :=
  (cs.findCreature 101).any (·.currentHp == value)

private def power (cs : CombatState) (id : CreatureId) (entry : String) (amount : Int) : Bool :=
  (cs.findCreature id).any fun c => c.getPowerAmount (ModelId.mkPower entry) == amount

private def moveIs (cs : CombatState) (id : CreatureId) (move : String) : Bool :=
  ((cs.findCreature id).bind (·.monster)).any (·.currentMoveId == move)

private def piles (cs : CombatState) : Option PlayerPiles :=
  ((cs.findPlayer 1).bind (·.combatState)).map (·.piles)

private def slugRavenous : Bool := Id.run do
  let some thunderclap := instantiateCard "THUNDERCLAP" 1 10 | return false
  let cs := combat [enemy 200 "CORPSE_SLUG" 29 "GLOMP_MOVE", enemy 201 "CORPSE_SLUG" 4,
    enemy 202 "CORPSE_SLUG" 4] 9 [thunderclap]
  let .ok prepared := prepareEnemyIntents vanillaEffectEnv cs | return false
  let played := execPlayCardHeadless vanillaEffectEnv prepared 1 10 none
  let hit := played.combat
  let some stunned := (hit.findCreature 200).bind (·.monster) | return false
  let some skipped := turn hit | return false
  let some resumed := turn skipped | return false
  return played.accepted && hit.enemies.map (·.id) == [200] && stunned.nextMoveId == "STUNNED" &&
    stunned.stunFollowUp == some "GLOMP_MOVE" && stunned.stunMoveId.isNone &&
    (skipped.findCreature 200).any (fun c => c.monster.any fun m =>
      m.nextMoveId == "GLOMP_MOVE" && m.intendsToAttack && m.stateLog == ["GLOMP_MOVE", "GLOMP_MOVE"]) &&
    power hit 200 "STRENGTH_POWER" 10 && hp skipped 200 && hp resumed 181 &&
    moveIs resumed 200 "GLOMP_MOVE"

private def fossilSuck : Bool := Id.run do
  let cs := combat [enemy 200 "FOSSIL_STALKER" 54] 9
  let some first := turn cs | return false
  let some next := turn first | return false
  let some third := turn next | return false
  let some m := (third.findCreature 200).bind (·.monster) | return false
  return hp first 186 && power first 200 "STRENGTH_POWER" 3 &&
    m.stateLog.head? == some "LATCH_MOVE" &&
    !(m.stateLog.take 3 == ["LATCH_MOVE", "LATCH_MOVE", "LATCH_MOVE"])

private def gasBombExplodes : Bool := Id.run do
  let cs := combat [enemy 200 "HAUNTED_SHIP" 67, enemy 201 "GAS_BOMB" 8] 9
  let some after := turn cs | return false
  return power cs 201 "MINION_POWER" 1 &&
    (after.findCreature 201).isNone && after.actingCreatures.isEmpty &&
    hp after 191 && after.isInProgress

private def hauntedShipCycle : Bool := Id.run do
  let cs := combat [enemy 200 "HAUNTED_SHIP" 67] 9
  let pet : Creature := { id := 102, modelId := ModelId.mkMonster "OSTY", side := .player,
                          petOwnerId := some 1, currentHp := 50, maxHp := 50 }
  let some hauntWithPet := turn { cs with allies := cs.allies ++ [pet] } | return false
  let some haunt := turn cs | return false
  let some swipe := turn haunt | return false
  let some stomp := turn swipe | return false
  return power haunt 101 "WEAK_POWER" 3 && power hauntWithPet 102 "WEAK_POWER" 0 &&
    (piles haunt).any (fun p => p.allCards.countP (·.modelId.entry == "DAZED") == 5) &&
    hp swipe 186 && hp stomp 171 && moveIs stomp 200 "STOMP_MOVE"

private def livingFogSmogAndBloat : Bool := Id.run do
  let some defend := instantiateCard "DEFEND_IRONCLAD" 1 10 | return false
  let some other := instantiateCard "DEFEND_IRONCLAD" 1 11 | return false
  let cs := { combat [enemy 200 "LIVING_FOG" 82 "" "livingFog"] 9 with
    encounterSlots := vanillaEncounterSlots "LIVING_FOG_NORMAL" }
  let some gas := turn cs | return false
  let withHand := gas.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        { pcs with piles := { hand := [defend, other] } } }
  let played := execPlayCardHeadless vanillaEffectEnv withHand 1 10 none
  let .ok (transformed, some fresh) :=
    transformCombatCard vanillaBehaviorRegistry played.combat 1 10 "DEFEND_IRONCLAD" .none | return false
  let hasSmog := fun cid => (piles transformed).any fun p =>
    p.allCards.any fun c => c.instanceId == cid && c.affliction.any (·.modelId.entry == "SMOG")
  let .ok (cleared, _) := runSideTurnEndLifecycle transformed (vanillaBehaviorRegistry transformed) .player
    | return false
  let some bloat := turn transformed | return false
  return hp gas 191 && played.accepted && hasSmog 11 && hasSmog fresh &&
    !(execPlayCardHeadless vanillaEffectEnv transformed 1 11 none).accepted &&
    (piles cleared).any (fun p => p.allCards.all (fun c => !c.affliction.any (·.modelId.entry == "SMOG"))) &&
    bloat.enemies.any (fun c =>
      c.modelId.entry == "GAS_BOMB" && c.currentHp == 8 && c.monster.any (·.slotName == "bomb1"))

private def punchConstructCycle : Bool := Id.run do
  let cs := combat [enemy 200 "PUNCH_CONSTRUCT" 60] 9
  let some ready := turn cs | return false
  let some fast := turn ready | return false
  let some strong := turn fast | return false
  return power cs 200 "ARTIFACT_POWER" 1 &&
    (ready.findCreature 200).any (·.block == 10) &&
    power fast 101 "FRAIL_POWER" 1 && hp fast 188 && hp strong 172 &&
    moveIs strong 200 "STRONG_PUNCH_MOVE"

private def sewerClamCycle : Bool := Id.run do
  let cs := combat [enemy 200 "SEWER_CLAM" 58] 9
  let some jet := turn cs | return false
  let some press := turn jet | return false
  let some boosted := turn press | return false
  return power cs 200 "PLATING_POWER" 9 && hp jet 189 &&
    (jet.findCreature 200).any (·.block == 9) &&
    power press 200 "STRENGTH_POWER" 4 && hp boosted 174

private def sludgeSpinnerDoesNotRepeat : Bool := Id.run do
  let cs := combat [enemy 200 "SLUDGE_SPINNER" 41] 9
  let some oil := turn cs | return false
  let some last := (List.range 4).foldlM (fun s _ => turn s) oil | return false
  let some m := (last.findCreature 200).bind (·.monster) | return false
  return hp oil 191 && power oil 101 "WEAK_POWER" 1 &&
    (m.stateLog.zip m.stateLog.tail).all (fun (a, b) => a != b) &&
    m.stateLog.contains "RAGE_MOVE" &&
    (last.findCreature 200).any (fun c => c.getPowerAmount (ModelId.mkPower "STRENGTH_POWER") > 0)

private def toadpolesAlternate : Bool := Id.run do
  let cs := combat [enemy 200 "TOADPOLE" 26 "SPIKEN_MOVE", enemy 201 "TOADPOLE" 22 "WHIRL_MOVE"] 9
  let some first := turn cs | return false
  let some second := turn first | return false
  return hp first 192 && power first 200 "THORNS_POWER" 2 &&
    moveIs second 200 "SPIKE_SPIT_MOVE" && power second 200 "THORNS_POWER" 0 &&
    power second 201 "THORNS_POWER" 2 && hp second 180

private def ratsCoordinateBackup : Bool := Id.run do
  let readyRat := fun id move slot =>
    let c := enemy id "TWO_TAILED_RAT" 18 move slot
    { c with monster := c.monster.map fun m => { m with movesPerformed := 2, stateLog := [move] } }
  let cs := { combat [readyRat 200 "SCRATCH_MOVE" "third", readyRat 201 "DISEASE_BITE_MOVE" "fourth"] with
    encounterSlots := vanillaEncounterSlots "TWO_TAILED_RATS_NORMAL" }
  let .ok announced := prepareEnemyIntents vanillaEffectEnv cs | return false
  let some first := (announced.findCreature 200).bind (·.monster) | return false
  let some second := (announced.findCreature 201).bind (·.monster) | return false
  let atLimit := cs.updateCreature 200 fun c =>
    { c with monster := c.monster.map fun m => { m with escalation := 3 } }
  let .ok capped := prepareEnemyIntents vanillaEffectEnv atLimit | return false
  let some after := turn announced | return false
  let some newRat := after.enemies.find? (fun c => c.id != 200 && c.id != 201) | return false
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCreature newRat)) | return false
  let .ok restored := decodeCreature wire | return false
  return first.nextMoveId == "CALL_FOR_BACKUP_MOVE" &&
    second.nextMoveId != "CALL_FOR_BACKUP_MOVE" &&
    ((capped.findCreature 200).bind (·.monster)).any (·.nextMoveId != "CALL_FOR_BACKUP_MOVE") &&
    announced.monsterAiRng.any (·.counter == 2) &&
    (execEnemyTurnHeadless vanillaEffectEnv { cs with monsterAiRng := none }).isOk == false &&
    after.enemies.length == 3 && after.enemies.all (fun c => c.monster.any (·.escalation == 1)) &&
    after.nicheRng.any (·.counter == 1) && after.rng == cs.rng &&
    newRat.monster.any (fun m => m.slotName == "fifth" && m.currentMoveId == "RAND" && m.movesPerformed == 0) &&
    restored.monster == newRat.monster

def allUnderdocksWave3A1Tests : List (String × Bool) :=
  [ ("underdocks_slug_ravenous_aoe_and_stun", slugRavenous)
  , ("underdocks_fossil_suck_and_repeat_limit", fossilSuck)
  , ("underdocks_gas_bomb_death_blow", gasBombExplodes)
  , ("underdocks_haunted_ship_status_and_attacks", hauntedShipCycle)
  , ("underdocks_living_fog_smog_transform_and_bloat", livingFogSmogAndBloat)
  , ("underdocks_punch_construct_artifact_and_cycle", punchConstructCycle)
  , ("underdocks_sewer_clam_plating_and_strength", sewerClamCycle)
  , ("underdocks_sludge_spinner_random_cycle", sludgeSpinnerDoesNotRepeat)
  , ("underdocks_toadpoles_alternate_thorns", toadpolesAlternate)
  , ("underdocks_rats_preroll_summon_and_trace", ratsCoordinateBackup) ]

end Sts2Tests.UnderdocksWave3A1Tests
