/- Glory Wave 3C-2 behavior through headless card play, intent, and enemy turns. -/
import Sts2Model
import Sts2Tests.Fixtures.GloryFixture

namespace Sts2Tests.GloryWave3C2Tests

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Tests.Fixtures.GloryFixture

private def nextMove (cs : CombatState) (id : CreatureId) (move : String) : Bool :=
  ((cs.findCreature id).bind (·.monster)).any (·.nextMoveId == move)

private def nextMoveIn (cs : CombatState) (id : CreatureId) (moves : List String) : Bool :=
  ((cs.findCreature id).bind (·.monster)).any fun m => moves.contains m.nextMoveId

private def hasPower (cs : CombatState) (id : CreatureId) (entry : String) : Bool :=
  (cs.findCreature id).any (·.hasPower (ModelId.mkPower entry))

private def maxHpIs (cs : CombatState) (id : CreatureId) (value : Nat) : Bool :=
  (cs.findCreature id).any (·.maxHp == value)

private def applierIs (cs : CombatState) (id : CreatureId) (entry : String)
    (applier : CreatureId) : Bool :=
  ((cs.findCreature id).bind (·.getPower (ModelId.mkPower entry))).any
    (·.applierId == some applier)

private def secondEnemy (cs : CombatState) : Bool :=
  ((cs.findCreature 200).bind (·.getPower (ModelId.mkPower "MINION_POWER"))).any
    (·.ownerIsSecondaryEnemy)

private def cardAfflicted (cs : CombatState) (pid : PlayerId) (cid : CardInstanceId)
    (entry : String) : Bool :=
  ((cs.findPlayer pid).bind (·.combatState)).any fun pc =>
    (pc.piles.hand ++ pc.piles.draw ++ pc.piles.discard ++ pc.piles.play).any fun c =>
      c.instanceId == cid && c.affliction.any (·.modelId == ModelId.mkAffliction entry)

private def afflictedCount (cs : CombatState) (pid : PlayerId) (entry : String) : Nat :=
  ((cs.findPlayer pid).bind (·.combatState)).elim 0 fun pc =>
    (pc.piles.hand ++ pc.piles.draw ++ pc.piles.discard).countP fun c =>
      c.affliction.any (·.modelId == ModelId.mkAffliction entry)

private def boundCards (cs : CombatState) (pid : PlayerId) : List CardInstanceId :=
  ((cs.findPlayer pid).bind (·.combatState)).elim [] fun pc =>
    pc.piles.hand.filterMap fun c =>
      if c.affliction.any (·.modelId == ModelId.mkAffliction "BOUND") then some c.instanceId
      else none

-- 1. FlailKnight opens on Ram; War Chant cannot repeat; both damage steps exist.
private def flailKnight : Bool := Id.run do
  let some ram := turn (combat [enemy 200 "FLAIL_KNIGHT" 108] 9) | return false
  let some chant := turn (combat [enemy 200 "FLAIL_KNIGHT" 108 "WAR_CHANT"] 9) | return false
  let some flail := turn (combat [enemy 200 "FLAIL_KNIGHT" 108 "FLAIL_MOVE"] 9) | return false
  let some normal := turn (combat [enemy 200 "FLAIL_KNIGHT" 101 "FLAIL_MOVE"] 0) | return false
  return hp ram 383 && nextMoveIn ram 200 ["WAR_CHANT", "FLAIL_MOVE", "RAM_MOVE"] &&
    power chant 200 "STRENGTH_POWER" 3 && nextMoveIn chant 200 ["FLAIL_MOVE", "RAM_MOVE"] &&
    hp flail 380 && hp normal 382

-- 2. MagiKnight cycle, Dampen caster bookkeeping, and removal when the caster dies.
private def magiKnight : Bool := Id.run do
  let start := combat [enemy 200 "MAGI_KNIGHT" 89] 9 0 true
  let some card := (piles start).bind (·.findCard 50) | return false
  let some upgraded := tryUpgradeCard (vanillaBehaviorRegistry start) card | return false
  let prepared := modifyCardInPiles start 1 50 (fun _ => upgraded.addCombatBaseDamage (Dec.ofNat 2))
  let some claw := instantiateCard "CLAW" 1 51 | return false
  let some genetic := instantiateCard "GENETIC_ALGORITHM" 1 52 | return false
  let .ok clawUp := vanillaUpgradeCard claw | return false
  let .ok geneticUp := vanillaUpgradeCard genetic | return false
  let prepared := modifyCardInPiles prepared 1 51 (fun _ => clawUp.addCombatBaseDamage (Dec.ofNat 12))
  let prepared := modifyCardInPiles prepared 1 52 (fun _ => geneticUp.addCombatBaseBlock (Dec.ofNat 4))
  let some shield := turn prepared | return false
  let some dampen := turn shield | return false
  let some ram := turn dampen | return false
  let some prep := turn ram | return false
  let some bomb := turn prep | return false
  let casters := fun (cid : CreatureId) =>
    ((dampen.findCreature cid).bind (·.getPower (ModelId.mkPower "DAMPEN_POWER"))).any
      (·.internalData.getNatListD InternalKey.dampenCasters == [200])
  let dead := hit bomb 500 200
  let some dagger := instantiateCard "DINGY_DAGGER" 1 50 | return false
  let .ok three := vanillaUpgradeCard dagger >>= vanillaUpgradeCard >>= vanillaUpgradeCard | return false
  let some stripped := turn (modifyCardInPiles shield 1 50 fun _ => three) | return false
  let restored := hit stripped 500 200
  return hp shield 393 && (shield.findCreature 200).any (·.block == 9) &&
    power dampen 101 "DAMPEN_POWER" 1 && power dampen 102 "DAMPEN_POWER" 1 &&
    casters 101 && casters 102 &&
    ((piles dampen).bind (·.findCard 50)).any (fun c => c.upgradeLevel == 0 && c.baseDamage == Dec.ofNat 6) &&
    ((piles dead).bind (·.findCard 50)).any (fun c => c.upgradeLevel == 1 && c.baseDamage == Dec.ofNat 9) &&
    ((piles dampen).bind (·.findCard 51)).any (fun c => c.upgradeLevel == 0 && c.baseDamage == Dec.ofNat 15) &&
    ((piles dead).bind (·.findCard 51)).any (fun c => c.upgradeLevel == 1 && c.baseDamage == Dec.ofNat 16) &&
    ((piles dampen).bind (·.findCard 52)).any (fun c => c.upgradeLevel == 0 && c.baseBlock == Dec.ofNat 5) &&
    ((piles dead).bind (·.findCard 52)).any (fun c => c.upgradeLevel == 1 && c.baseBlock == Dec.ofNat 5) &&
    ((piles stripped).bind (·.findCard 50)).any (fun c => c.upgradeLevel == 0 && c.baseDamage == Dec.ofNat 7) &&
    ((piles restored).bind (·.findCard 50)).any (fun c => c.upgradeLevel == 3 && c.baseDamage == Dec.ofNat 22) &&
    hp ram 382 && (prep.findCreature 200).any (·.block == 9) &&
    hp bomb 342 && !hasPower dead 101 "DAMPEN_POWER" && !hasPower dead 102 "DAMPEN_POWER"

private def dampenSnapshot : Bool := Id.run do
  let start := combat [enemy 200 "MAGI_KNIGHT" 89] 9
  let some card := (piles start).bind (·.findCard 50) | return false
  let some upgraded := tryUpgradeCard (vanillaBehaviorRegistry start) card | return false
  let .ok ember := DeckEnchantment.tezcatarasEmber.applyToDeckCard 1 upgraded | return false
  let live := { ember with energyCost := ember.energyCost.setUntilPlayed 2 }
  let some shield := turn (modifyCardInPiles start 1 50 (fun _ => live)) | return false
  let some dampened := turn shield | return false
  let .ok wire := Lean.fromJson? (Lean.toJson (Sts2Model.Replay.encodeCombatSnapshot dampened)) | return false
  let .ok restored := Sts2Model.Replay.decodeCombatSnapshot wire | return false
  let killed := (kill restored (vanillaBehaviorRegistry restored) 200).1
  let intact := fun (cs : CombatState) level =>
    ((piles cs).bind (·.findCard 50)).any fun c =>
      c.upgradeLevel == level && c.enchantment == ember.enchantment && c.hasKeyword .eternal &&
      c.energyCost.baseCost == 0 && c.energyCost.localModifiers == [⟨0, .absolute, .onlyWhenPlayed, false⟩]
  return intact restored 0 && intact killed 1 && !hasPower killed 101 "DAMPEN_POWER"

-- Dampen restores once per removed instance, not once per caster. Dagger's high
-- upgrade cap makes a duplicate restoration observable even after explicit removal.
private def dampenOwnerDeath : Bool := Id.run do
  let duo := [enemy 200 "MAGI_KNIGHT" 89 "DAMPEN_MOVE", enemy 201 "MAGI_KNIGHT" 89 "DAMPEN_MOVE"]
  let start := combat duo (multiplayer := true)
  let some dagger := instantiateCard "DINGY_DAGGER" 1 50 | return false
  let .ok plus := vanillaUpgradeCard dagger | return false
  let some both := turn (modifyCardInPiles start 1 50 fun _ => plus) | return false
  let mid := ModelId.mkPower "DAMPEN_POWER"
  let some dampen := (both.findCreature 101).bind (·.getPower mid) | return false
  let levelIs := fun (cs : CombatState) (level : Nat) =>
    ((piles cs).bind (·.findCard 50)).any (·.upgradeLevel == level)
  let one := hit both 500 200
  let neither := hit one 500 201
  let reg := vanillaBehaviorRegistry both
  let retain : BehaviorRegistry := fun id =>
    if id == mid then { reg id with shouldPowerBeRemovedOnDeath := fun _ _ => false } else reg id
  let removed := removePowerWithHooks both reg 101 dampen.instanceId
  -- CreatureCmd.cs:764–793 restores upgrades before HandlePlayerDeath removes
  -- the cards. Only a suspended owner effect exposes that intermediate level.
  let some survivor := instantiateCard "SURVIVOR" 1 900 | return false
  let checkDeath := fun (cs : CombatState) (rules : BehaviorRegistry) (kept : Bool) (level : Nat) => Id.run do
    let (immediate, true) := kill cs rules 101 | return false
    let ready := finishGeneratedCard vanillaBehaviorRegistry cs survivor (some 1) .hand .bottom
    let paused := execPlayCardHeadless vanillaEffectEnv ready 1 900 none
    let some pick := paused.pending | return false
    let chosen :: _ := pick.candidates | return false
    let (held, true) := kill paused.combat rules 101 | return false
    let .ok done := resumeCardPlay vanillaEffectEnv held pick 0 [(1, pick.choiceId, .cards [chosen])] paused.sync
      | return false
    return paused.accepted && done.pending.isNone && levelIs held level &&
      [immediate, held, done.combat].all (fun s => hp s 0 && hasPower s 101 "DAMPEN_POWER" == kept &&
        hasPower s 102 "DAMPEN_POWER") &&
      [immediate, done.combat].all (fun s => (piles s).any (· == {}) && s.cardOrPotionOwners.isEmpty)
  return levelIs both 0 && power one 101 "DAMPEN_POWER" 1 && levelIs one 0 &&
    !hasPower neither 101 "DAMPEN_POWER" && levelIs neither 1 &&
    checkDeath both reg false 1 && checkDeath both retain true 0 &&
    !hasPower removed 101 "DAMPEN_POWER" && levelIs removed 1 &&
    checkDeath removed (vanillaBehaviorRegistry removed) false 1

-- 3. SpectralKnight Hex lifecycle (afflicts every card, dies with its caster) and attacks.
private def spectralKnight : Bool := Id.run do
  let some hexed := turn (combat [enemy 200 "SPECTRAL_KNIGHT" 97] 9) | return false
  let some strike := (piles hexed).bind (·.hand.head?) | return false
  let dead := hit hexed 500 200
  let some cleared := (piles dead).bind (·.findCard strike.instanceId) | return false
  let some slash := turn (combat [enemy 200 "SPECTRAL_KNIGHT" 97 "SOUL_SLASH"] 9) | return false
  let some flame := turn (combat [enemy 200 "SPECTRAL_KNIGHT" 97 "SOUL_FLAME"] 9) | return false
  return power hexed 101 "HEX_POWER" 2 && applierIs hexed 101 "HEX_POWER" 200 &&
    afflictedCount hexed 1 "HEXED" == 45 &&
    cardHasKeywordInCombat hexed (vanillaBehaviorRegistry hexed) strike .ethereal &&
    !cardHasKeywordInCombat dead (vanillaBehaviorRegistry dead) cleared .ethereal &&
    !hasPower dead 101 "HEX_POWER" &&
    afflictedCount dead 1 "HEXED" == 0 && hp slash 383 && hp flame 388

-- 4. GlobeHead Galvanic: room-entry power, affliction of Power cards, play self-damage, cycle.
private def globeHead : Bool := Id.run do
  let base := combat [enemy 200 "GLOBE_HEAD" 158] 9
  let some inflame := instantiateCard "INFLAME" 1 900 | return false
  let withPower := base.updatePlayer 1 fun p =>
    { p with combatState := p.combatState.map fun pc => { pc with piles.hand := [inflame] } }
  let opened := runCombatOpeningHooks withPower { players := withPower.players }
    vanillaEffectEnv.behaviorReg
  let play := execPlayCardHeadless vanillaEffectEnv opened 1 900 none
  let some slap := turn opened | return false
  let some thunder := turn slap | return false
  let some burst := turn thunder | return false
  return power opened 200 "GALVANIC_POWER" 8 && cardAfflicted opened 1 900 "GALVANIZED" &&
    play.accepted && hp play.combat 392 && power play.combat 101 "STRENGTH_POWER" 2 &&
    hp slap 386 && power slap 101 "FRAIL_POWER" 2 && hp thunder 365 &&
    hp burst 348 && power burst 200 "STRENGTH_POWER" 2

-- 5. OwlMagistrate: exact damage, flight Soar halves a played attack, Verdict clears it.
private def owlMagistrate : Bool := Id.run do
  let some scrutiny := turn (combat [enemy 200 "OWL_MAGISTRATE" 247] 9) | return false
  let some peck := turn scrutiny | return false
  let some flight := turn peck | return false
  let some strike := (piles flight).bind (·.hand.head?) | return false
  let play := execPlayCardHeadless vanillaEffectEnv flight 1 strike.instanceId (some 200)
  let some verdict := turn play.combat | return false
  return hp scrutiny 383 && hp peck 359 && power flight 200 "SOAR_POWER" 1 &&
    play.accepted && (play.combat.findCreature 200).any (·.currentHp == 244) &&
    hp verdict 323 && power verdict 101 "VULNERABLE_POWER" 4 &&
    !hasPower verdict 200 "SOAR_POWER"

-- 6. ScrollOfBiting PaperCuts: each unblocked powered hit lowers the player's max HP.
private def scrollOfBiting : Bool := Id.run do
  let some chomp := turn (combat [enemy 200 "SCROLL_OF_BITING" 39] 9) | return false
  let some teeth := turn chomp | return false
  let some chew := turn teeth | return false
  return power chomp 200 "PAPER_CUTS_POWER" 2 && hp chomp 384 && maxHpIs chomp 101 398 &&
    power teeth 200 "STRENGTH_POWER" 2 && hp chew 368 && maxHpIs chew 101 394

-- 7. Queen: Amalgam-loss branch, immediate Enrage override, Dread opener, Chains on play.
private def queen : Bool := Id.run do
  let duo := [enemy 200 "TORCH_HEAD_AMALGAM" 211, enemy 201 "QUEEN" 419]
  let some first := turn (combat duo 9) | return false
  let dead := hit first 500 200
  let some mine := turn dead | return false
  let some mineAlive := turn first | return false
  let some burn := turn mineAlive | return false
  let interrupted := hit burn 500 200
  let some dread := turn (combat duo 9 0 false true) | return false
  let bound := boundCards first 1
  match bound with
  | firstCard :: secondCard :: _ =>
      let playOne := execPlayCardHeadless vanillaEffectEnv first 1 firstCard (some 201)
      let playTwo := execPlayCardHeadless vanillaEffectEnv playOne.combat 1 secondCard (some 201)
      return power first 101 "CHAINS_OF_BINDING_POWER" 3 && hp first 368 &&
        nextMove first 201 "YOU_ARE_MINE_MOVE" && power mine 101 "FRAIL_POWER" 99 &&
        power mine 101 "WEAK_POWER" 99 && power mine 101 "VULNERABLE_POWER" 99 &&
        nextMove mine 201 "OFF_WITH_YOUR_HEAD_MOVE" &&
        nextMove mineAlive 201 "BURN_BRIGHT_FOR_ME_MOVE" &&
        power burn 200 "STRENGTH_POWER" 1 && (burn.findCreature 201).any (·.block == 20) &&
        nextMove burn 201 "BURN_BRIGHT_FOR_ME_MOVE" &&
        nextMove interrupted 201 "ENRAGE_MOVE" && power dread 101 "CHAINS_OF_BINDING_POWER" 3 &&
        power dread 101 "FRAIL_POWER" 99 && hp dread 363 &&
        bound.length == 3 && playOne.accepted && !playTwo.accepted
  | _ => false

-- 8. TorchHeadAmalgam: self Minion, Dread Strong Tackle bonus, full tackle/beam cycle.
private def torchHeadAmalgam : Bool := Id.run do
  -- A lone Minion ends combat. Guardbot keeps combat live without attacking or buffing it.
  let group := fun hp => [enemy 200 "TORCH_HEAD_AMALGAM" hp, enemy 201 "GUARDBOT" 18]
  let start := combat (group 211) 9 0 false true
  let some strong := turn start | return false
  let some tackle := turn strong | return false
  let some beam := turn tackle | return false
  let some weak := turn beam | return false
  let some again := turn weak | return false
  let some normal := turn (combat (group 199) 0) | return false
  return power start 200 "MINION_POWER" 1 && applierIs start 200 "MINION_POWER" 200 &&
    secondEnemy start && hp strong 363 && nextMove strong 200 "TACKLE_2_MOVE" &&
    hp tackle 341 && hp beam 317 && hp weak 301 && hp again 285 && hp normal 374

def allGloryWave3C2Tests : List (String × Bool) :=
  [ ("glory_flail_knight_ram_opener_and_chant", flailKnight)
  , ("glory_magi_knight_dampen_casters", magiKnight)
  , ("glory_dampen_owner_death_and_explicit_removal", dampenOwnerDeath)
  , ("glory_dampen_reload_then_kill_caster", dampenSnapshot)
  , ("glory_spectral_knight_hex_lifecycle", spectralKnight)
  , ("glory_globe_head_galvanic_power_cards", globeHead)
  , ("glory_owl_magistrate_soar_verdict", owlMagistrate)
  , ("glory_scroll_of_biting_paper_cuts", scrollOfBiting)
  , ("glory_queen_amalgam_branch_and_chains", queen)
  , ("glory_torch_head_amalgam_minion_and_dread", torchHeadAmalgam) ]

end Sts2Tests.GloryWave3C2Tests
