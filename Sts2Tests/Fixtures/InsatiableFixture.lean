import Sts2Tests.SilentHarness
import Sts2Model.Replay.TraceCodec

namespace Sts2Tests.Fixtures.InsatiableFixture

open Lean
open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Command Sts2Model.Replay
open Sts2Tests.SilentHarness (makeCard)

private def vanilla := vanillaEffectEnv
private def sandpit := ModelId.mkPower "SANDPIT_POWER"
private def escapeCard := ModelId.mkCard "FRANTIC_ESCAPE"
private def bossId := ModelId.mkMonster "THE_INSATIABLE"

private def apply (run : Expedition) (action : ExpeditionAction) : Except String Expedition := run.step vanilla action
private def endTurn (run : Expedition) : Except String Expedition := apply run (.combatInput .endTurn)
private def combat (run : Expedition) : Except String CombatState := run.combat.elim (.error "expected Insatiable fight") .ok
private def creature (cs : CombatState) (id : CreatureId) : Except String Creature :=
  (cs.findCreature id).elim (.error s!"missing creature {id}") .ok
private def piles (cs : CombatState) : Except String PlayerPiles := do
  let some pcs := (cs.findPlayer 1).bind (·.combatState) | throw "missing test player piles"
  return pcs.piles
private def amount (cs : CombatState) (target : CreatureId := 1) : Int :=
  ((cs.findCreature 2).bind fun c => c.powers.find? (fun p => p.modelId == sandpit && p.targetId == some target)).elim 0 (·.amount)

private def start : MapCoord := ⟨3, 0⟩
private def boss : MapCoord := ⟨3, 1⟩
private def actMap : ActMap :=
  { startPoint := start, bossPoint := boss, points := [⟨start, .ancient, [boss]⟩, ⟨boss, .boss, []⟩] }

private def begin (ascension : Nat) (deck : List CardInstance) (relics : List RelicInstance := []) :
    Except String Expedition := do
  let p : Player :=
    { playerId := 1, creatureId := 1, deck, characterId := ModelId.mkCharacter "SILENT"
      relics := { modelId := ModelId.mkRelic "RING_OF_THE_SNAKE", rarity := .starter } :: relics }
  let nav : RunNavigationState :=
    { runState := { runSeed := 43, rngSet := RunRngSet.fromNativeSeed 43, players := [p],
                    currentActIndex := 1, ascensionLevel := ascension }, actMap, currentCoord := start }
  let before : Expedition := { nav, currentHp := 70, maxHp := 70, actCount := 3 }
  let ancient ← apply before (.enterPoint start .event)
  let arrived ← apply (← apply ancient .leaveRoom) (.enterPoint boss .boss)
  arrived.startInsatiableBoss vanilla [.independent (.gold 100)]

private def digits (freshId : Nat) (cards : List CardInstance) : String :=
  String.intercalate "" (cards.map fun c => if c.modelId == escapeCard then toString (c.instanceId - freshId + 1) else "x")

/-- Play a resolved second-act boss course and return the actual third-act run state. -/
def winToThird (deck : List CardInstance) (relics : List RelicInstance) (nextMap : ActMap) :
    Except String Expedition := do
  let opened ← begin 0 deck relics
  let mut run := opened
  for _ in [:5] do
    if run.phase != .combat then break
    for _ in [:3] do
      if run.phase != .combat then break
      let cs ← combat run
      let hand := (← piles cs).hand
      let poison := hand.find? (·.modelId == ModelId.mkCard "DEADLY_POISON")
      let accel := hand.find? (·.modelId == ModelId.mkCard "ACCELERANT")
      let escape := hand.find? (fun c => c.modelId == escapeCard && c.energyCost.getResolved == 1)
      let keepAlive := if amount cs == 1 then escape else none
      if let some card := keepAlive.orElse (fun _ => accel.orElse (fun _ => poison)) then
        let target := if card.targetType == .anyEnemy then some 2 else none
        run ← apply run (.combatInput (.playCard card.instanceId target))
    if run.phase == .combat then run ← endTurn run
  unless run.phase == .rewards && run.currentHp > 0 && run.nav.runState.players.head?.any (·.deck == deck) do
    throw "fixed Insatiable course did not win with the permanent deck intact"
  let claimed ← apply run (.claimGold 0)
  let left ← apply claimed .leaveRewards
  let third ← apply left (.enterNextAct nextMap)
  unless third.phase == .map && third.nav.runState.currentActIndex == 2 && third.currentHp == run.currentHp &&
      third.nav.runState.gold == opened.nav.runState.gold + 100 && third.nav.runState.rngSet == run.nav.runState.rngSet do
    throw "wrong third-act transition after Insatiable"
  return third

private def victoryCheck : Except String Unit := do
  let accelerants ← (List.range 3).mapM fun i => do
    let card : CardInstance :=
      { instanceId := i + 1, ownerId := 1, modelId := ModelId.mkCard "ACCELERANT"
        cardType := .power, rarity := .uncommon, targetType := .self
        energyCost := CardEnergyCost.mkCanonical 1 }
    vanillaUpgradeCard card
  let poisons ← (List.range 15).mapM fun i => do vanillaUpgradeCard (← makeCard "DEADLY_POISON" (i + 4))
  let _ ← winToThird (accelerants ++ poisons) [] actMap
  pure ()

private def linkedTargets (seed : CombatState) : Except String String := do
  let hero ← creature seed 1
  let enemy ← creature seed 2
  let other := { hero with id := 3, playerId := some 3 }
  let pet : Creature :=
    { id := 4, modelId := ModelId.mkMonster "OSTY", side := .player
      currentHp := 7, maxHp := 7, petOwnerId := some 1 }
  let unrelated := { pet with id := 5, modelId := ModelId.mkMonster "BYRDONIS" }
  let otherPet := { pet with id := 6, petOwnerId := some 3 }
  let pit : PowerInstance :=
    { ownerId := 2, instanceId := 91, modelId := sandpit
      targetId := some 1, amount := 1, instanceType := .instanced }
  let second := { pit with instanceId := 92, targetId := some 3, amount := 2 }
  let another : Player :=
    { playerId := 3, creatureId := 3, characterId := ModelId.mkCharacter "NECROBINDER" }
  let s :=
    { seed with allies := [hero, other, pet, unrelated, otherPet]
                enemies := [{ enemy with powers := [pit, second] }]
                players := seed.players ++ [another] }
  let escaped := (← runEffectM vanilla s (some 3) 3 (EffectM.modifyPowerTargetingActor sandpit Dec.one)).combat
  let reg := vanilla.behaviorReg escaped
  let (ticked, _) := runSideTurnStartLifecycle { escaped with currentSide := .enemy } reg .enemy
  let health ← ([1, 3, 4, 5, 6] : List CreatureId).mapM fun id => do return (← creature ticked id).currentHp
  let deadOwner := { s with enemies := [{ enemy with currentHp := 0, powers := [pit, second] }] }
  let ignored := removePowerCommand deadOwner (vanilla.behaviorReg deadOwner) 2 (·.instanceId == pit.instanceId)
  let ignoredHp := (← creature ignored 1).currentHp
  return s!"{amount escaped}:{amount escaped 3}>{amount ticked}:{amount ticked 3}:{String.intercalate "," (health.map toString)}:{ignoredHp}"

def cycleVector (ascension : Nat) : Except String String := do
  if ascension == 0 then victoryCheck
  let deck ← (List.range 18).mapM (fun i => makeCard "STRIKE_SILENT" (i + 1))
  let startRun ← begin ascension deck
  let cs ← combat startRun
  let enemy ← creature cs 2
  let some blueprint := vanilla.monsterBlueprint bossId | throw "missing Insatiable blueprint"
  let (turnEnd, _) ← runSideTurnEndLifecycle cs (vanilla.behaviorReg cs) .player
  let some move := blueprint.moveEffects "LIQUIFY_GROUND_MOVE" | throw "missing Liquify Ground"
  let result ← runEffectM vanilla turnEnd none 2 move.effect (some 1)
  let placed := result.combat
  let beforeDraw ← piles placed
  let found := (beforeDraw.draw ++ beforeDraw.discard).filter (·.modelId == escapeCard)
  unless found.length == 6 && found.all (fun c => c.ownerId == 1 && c.deckVersionId.isNone &&
      c.cardType == .status && c.targetType == .self && c.energyCost.getResolved == 1) do
    throw "wrong generated Frantic Escape instances"
  let timer ← creature placed 2
  let some applied := timer.powers.find? (·.modelId == sandpit) | throw "missing Sandpit instance"
  let wire : WirePower ← fromJson? (toJson (encodePower applied))
  unless (← decodePower 2 wire).targetId == some 1 &&
      (decodePower 2 { wire with targetId := none }).isOk == false &&
      (execEnemyTurnHeadless vanilla { cs with shuffleRng := none }).isOk == false do
    throw "Sandpit snapshot accepted missing state"
  let mut run := startRun
  let mut hp := []
  let mut counts := []
  let mut moves := []
  let mut rescue := none
  for _ in [:5] do
    run ← endTurn run
    if run.phase == .terminal .defeat then break
    let state ← combat run
    hp := hp ++ [(← creature state 1).currentHp]
    counts := counts ++ [amount state]
    moves := moves ++ [(← creature state 2).monster.elim "" (·.currentMoveId)]
    if rescue.isNone then
      if let some card := (← piles state).hand.find? (·.modelId == escapeCard) then
        let ready ← apply run (.combatInput (.playCard card.instanceId))
        let after ← combat ready
        let some played := (← piles after).discard.find? (·.instanceId == card.instanceId) |
          throw "played Escape was not discarded"
        let some p := after.findPlayer 1 | throw "missing Escape owner"
        let some pcs := p.combatState | throw "missing Escape owner combat state"
        rescue := some (s!"{amount state}>{amount after}:{played.energyCost.getResolved}:{pcs.energy}", ready,
          moves.length)
  unless run.phase == .terminal .defeat && run.currentHp == 0 do throw "untreated Sandpit did not end the fight"
  let some (escaped, ready, elapsed) := rescue | throw "expected to draw Frantic Escape before defeat"
  let delayed ← (List.range (5 - elapsed)).foldlM (fun s _ =>
    if s.phase == .combat then endTurn s else pure s) ready
  let delayedHp ← match delayed.combat with
    | some state => (creature state 1).map (·.currentHp)
    | none => pure delayed.currentHp
  let phase := if delayed.phase == .combat then "combat" else if delayed.phase == .terminal .defeat then "defeat" else "other"
  let csv := fun (xs : List Nat) => String.intercalate "," (xs.map toString)
  let additions := result.history.filter fun | .cardGenerated .. => true | _ => false
  let initialId := applied.instanceId + 1
  return s!"{enemy.maxHp}:{startRun.nav.runState.rngSet.niche.counter}|{digits initialId beforeDraw.draw}:{digits initialId beforeDraw.discard}|{additions.length}:{placed.shuffleRng.elim 0 (·.counter)}|{csv hp}|{String.intercalate "," (counts.map toString)}|{String.intercalate "," moves}|{escaped}|defeat:{run.currentHp}|{phase}:{delayedHp}|{← linkedTargets cs}"

end Sts2Tests.Fixtures.InsatiableFixture
