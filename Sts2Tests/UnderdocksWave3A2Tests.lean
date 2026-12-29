/- Underdocks Wave 3A-2 behavior through headless card play, intent, and enemy turns. -/
import Sts2Model

namespace Sts2Tests.UnderdocksWave3A2Tests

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
    , nicheRng := some (Rng.ofSeed 13), shuffleRng := some (Rng.ofSeed 27)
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

private def hit (cs : CombatState) (amount : Nat) (target : CreatureId := 200) : CombatState :=
  (damage cs (vanillaBehaviorRegistry cs) [target] (Dec.ofNat amount) DamageProps.nonCardUnpowered (some 101)).1

private def mercTheft : Bool := Id.run do
  let cs := (combat [enemy 200 "GREMLIN_MERC" 53] 8).updatePlayer 1 fun p => { p with gold := 37 }
  let some first := turn cs | return false
  let some second := turn first | return false
  let some third := turn second | return false
  let dead := hit third 60
  let [sneaky, fat] := dead.enemies.filter Creature.isAlive | return false
  let (rollFat, r) := (Rng.ofSeed 13).nextInt 5
  let (rollSneaky, r') := r.nextInt 5
  let recovered := hit dead 30 fat.id
  let .ok wire := Lean.fromJson? (Lean.toJson (encodeCombatSnapshot recovered)) | return false
  let .ok restored := decodeCombatSnapshot wire | return false
  return hp first 184 && hp second 170 && hp third 161 &&
    (first.findPlayer 1).any (·.gold == 17) && (second.findPlayer 1).any (·.gold == 0) &&
    power second 101 "WEAK_POWER" 2 && power third 200 "STRENGTH_POWER" 2 &&
    sneaky.modelId.entry == "SNEAKY_GREMLIN" && sneaky.maxHp == 11 + rollSneaky &&
    fat.modelId.entry == "FAT_GREMLIN" && fat.maxHp == 14 + rollFat &&
    fat.id == 201 && sneaky.id == 202 &&
    dead.nicheRng == some r' && dead.rng == third.rng && power dead fat.id "HEIST_POWER" 37 &&
    restored.roomDropsFor 1 == [.gold 37 true] && restored.roomDropsFor 2 == []

private def sharedTheft : Bool := Id.run do
  let base := combat []
  let [p] := base.players | return false
  let [c] := base.allies | return false
  let cs := runMonsterRoomEntry vanillaEffectEnv
    { base with
      enemies := [enemy 200 "GREMLIN_MERC" 104]
      players := [{ p with gold := 7 }, { p with playerId := 2, creatureId := 102, gold := 50 }]
      allies := [c, { c with id := 102, playerId := some 2 }] }
  let some first := turn cs | return false
  let dead := hit first 110
  let some fat := dead.enemies.find? (·.modelId.entry == "FAT_GREMLIN") | return false
  let recovered := hit dead 50 fat.id
  return (first.findPlayer 1).any (·.gold == 0) && (first.findPlayer 2).any (·.gold == 30) &&
    fat.maxHp ≥ 28 && fat.maxHp ≤ 37 && recovered.roomDropsFor 1 == [.gold 7 true] &&
    recovered.roomDropsFor 2 == [.gold 20 true]

private def blitzAndEscape : Bool := Id.run do
  let cs := (combat [enemy 200 "GREMLIN_MERC" 47]).updatePlayer 1 fun p => { p with gold := 50 }
  let some strike := instantiateCard "STRIKE_IRONCLAD" 1 10 | return false
  let low := combat [enemy 200 "GREMLIN_MERC" 5] 0 [strike]
  let rejected := execPlayCardHeadless vanillaEffectEnv { low with nicheRng := none } 1 10 (some 200)
  let some first := turn { cs with gameMode := .blitz } | return false
  let spawned := hit first 50
  let some wake := turn spawned | return false
  let some flee := turn wake | return false
  let some repeatAttack := turn flee | return false
  return (first.findPlayer 1).any (·.gold == 50) && hp wake 186 && hp flee 177 && hp repeatAttack 168 &&
    flee.escapedCreatures.map (·.modelId.entry) == ["FAT_GREMLIN"] && flee.roomDrops.isEmpty &&
    !rejected.accepted && rejected.error == some "missing Niche stream for monster spawn"

private def matriarch : Bool := Id.run do
  let cs := combat [enemy 200 "LAGAVULIN_MATRIARCH" 233] 9
  let some asleep := turn cs | return false
  let blocked := hit asleep 1
  let awake := hit blocked 20
  let some stunned := turn awake | return false
  let some slash := turn stunned | return false
  let some double := turn slash | return false
  let some guardMove := turn double | return false
  let some siphon := turn guardMove | return false
  return power blocked 200 "ASLEEP_POWER" 2 && power awake 200 "ASLEEP_POWER" 0 &&
    power awake 200 "PLATING_POWER" 0 && hp stunned 200 && hp slash 179 && hp double 159 &&
    hp guardMove 145 && (guardMove.findCreature 200).any (·.block == 14) &&
    power siphon 101 "STRENGTH_POWER" (-2) && power siphon 101 "DEXTERITY_POWER" (-2) &&
    power siphon 200 "STRENGTH_POWER" 2

private def naturalWake : Bool := Id.run do
  let cs := combat [enemy 200 "LAGAVULIN_MATRIARCH" 244]
  let some awake := turn { cs with gameMode := .dread } >>= turn >>= turn | return false
  let some slash := turn awake | return false
  let some guardMove := turn slash >>= turn | return false
  let some siphon := turn guardMove | return false
  return hp awake 200 && power awake 200 "ASLEEP_POWER" 0 && power awake 200 "PLATING_POWER" 0 &&
    hp slash 181 && hp guardMove 149 && (guardMove.findCreature 200).any (·.block == 14) &&
    power siphon 101 "DEXTERITY_POWER" (-3)

private def gardeners : Bool := Id.run do
  let team := ["first", "second", "third", "fourth"].zipIdx.map fun (slot, i) =>
    enemy (200 + i) "PHANTASMAL_GARDENER" 32 "" slot
  let some strike := instantiateCard "STRIKE_IRONCLAD" 1 10 | return false
  let cs := combat team 9 [strike]
  let played := execPlayCardHeadless vanillaEffectEnv cs 1 10 (some 200)
  let some first := turn played.combat | return false
  let some second := turn first | return false
  return played.accepted && (played.combat.findCreature 200).any (·.block == 7) &&
    hp first 185 && moveIs first 200 "FLAIL_MOVE" && moveIs first 201 "BITE_MOVE" &&
    moveIs first 202 "LASH_MOVE" && power first 203 "STRENGTH_POWER" 3 &&
    power second 200 "STRENGTH_POWER" 3 && hp second 167 &&
    (turn (combat [enemy 200 "PHANTASMAL_GARDENER" 30])).isNone

private def shell : Bool := Id.run do
  let cs := combat [enemy 200 "SKULKING_COLONY" 80] 9
  let capped := hit (hit (hit cs 14) 14) 2
  let reset := prepareSideTurn capped (vanillaBehaviorRegistry capped) .enemy
  let fresh := hit reset 24
  let some zoom := turn cs >>= turn | return false
  let some inertia := turn zoom | return false
  let some stabs := turn inertia | return false
  return (capped.findCreature 200).any (·.currentHp == 60) && (fresh.findCreature 200).any (·.currentHp == 40) &&
    moveIs zoom 200 "ZOOM_MOVE_2" && hp zoom 168 && power inertia 200 "STRENGTH_POWER" 4 && hp stabs 133

private def fysh : Bool := Id.run do
  let cs := combat [enemy 200 "SOUL_FYSH" 221] 9
  let some first := turn { cs with gameMode := .dread } | return false
  let some ordinary := turn cs | return false
  let some gaze := turn ordinary >>= turn | return false
  let some fade := turn gaze | return false
  let some scream := turn fade | return false
  let count := fun s => (piles s).map fun ps => ps.allCards.countP (·.modelId.entry == "BECKON")
  return (turn { cs with shuffleRng := none }).isNone && count first == some 3 && count ordinary == some 2 &&
    first.shuffleRng.any (·.counter == 2) && ordinary.shuffleRng == first.shuffleRng && count gaze == some 3 &&
    power fade 200 "INTANGIBLE_POWER" 1 && power scream 101 "VULNERABLE_POWER" 3 &&
    moveIs scream 200 "SCREAM_MOVE"

private def eel : Bool := Id.run do
  let cs := combat [enemy 200 "TERROR_EEL" 150] 9
  let some thrash := turn cs >>= turn | return false
  let above := hit thrash 74
  let stunned := hit above 1
  let some skipped := turn stunned | return false
  let some terror := turn skipped | return false
  let some crash := turn terror | return false
  return hp thrash 170 && power thrash 200 "VIGOR_POWER" 6 && power above 200 "SHRIEK_POWER" 75 &&
    power stunned 200 "SHRIEK_POWER" 0 && hp skipped 170 && power terror 101 "VULNERABLE_POWER" 99 &&
    moveIs crash 200 "CRASH_MOVE" && hp crash 134 && power crash 200 "VIGOR_POWER" 0

private def giant : Bool := Id.run do
  let cs := combat [enemy 200 "WATERFALL_GIANT" 250] 9
  let some pressure := turn { cs with gameMode := .dread } | return false
  let some siphon := turn (hit pressure 50) >>= turn >>= turn | return false
  let some gun := turn siphon | return false
  let some secondGun := turn gun >>= turn >>= turn >>= turn >>= turn | return false
  let dead := hit gun 300
  let some primed := turn dead | return false
  let some exploded := turn primed | return false
  return (siphon.findCreature 200).any (·.currentHp == 215) && hp gun 150 &&
    hp secondGun 81 && power secondGun 200 "STEAM_ERUPTION_POWER" 56 &&
    power gun 200 "STEAM_ERUPTION_POWER" 36 && (dead.findCreature 200).any (·.currentHp == 999999999) &&
    moveIs primed 200 "ABOUT_TO_BLOW_MOVE" && power primed 200 "STEAM_ERUPTION_POWER" 0 &&
    hp exploded 114 && !exploded.isInProgress

def allUnderdocksWave3A2Tests : List (String × Bool) :=
  [ ("underdocks_merc_theft_spawn_and_return", mercTheft)
  , ("underdocks_merc_multiplayer_ownership", sharedTheft)
  , ("underdocks_blitz_escape_and_sneaky", blitzAndEscape)
  , ("underdocks_matriarch_hit_wake_and_siphon", matriarch)
  , ("underdocks_matriarch_natural_wake_dread", naturalWake)
  , ("underdocks_gardener_slot_rotation_and_skittish", gardeners)
  , ("underdocks_colony_shell_and_inertia", shell)
  , ("underdocks_fysh_beckon_and_fade", fysh)
  , ("underdocks_eel_shriek_and_vigor", eel)
  , ("underdocks_giant_steam_death_blow", giant) ]

end Sts2Tests.UnderdocksWave3A2Tests
