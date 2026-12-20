import Sts2Tests.SilentHarness

namespace Sts2Tests.Fixtures.VantomFixture

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Command
open Sts2Tests.SilentHarness (makeCard)

private def start : MapCoord := ⟨3, 0⟩
private def boss : MapCoord := ⟨3, 1⟩
private def firstMap : ActMap :=
  { startPoint := start, bossPoint := boss, points := [⟨start, .ancient, [boss]⟩, ⟨boss, .boss, []⟩] }

private def nextMap : ActMap :=
  { startPoint := ⟨3, 0⟩, bossPoint := ⟨4, 2⟩,
    points := [⟨⟨3, 0⟩, .ancient, [⟨3, 1⟩]⟩, ⟨⟨3, 1⟩, .monster, [⟨4, 2⟩]⟩,
      ⟨⟨4, 2⟩, .boss, []⟩] }

private def begin (hp : Nat) (deck : List CardInstance) : Except String Expedition := do
  let p : Player :=
    { playerId := 1, creatureId := 1, deck, characterId := ModelId.mkCharacter "SILENT"
      relics := [{ modelId := ModelId.mkRelic "RING_OF_THE_SNAKE", rarity := .starter }] }
  let nav : RunNavigationState :=
    { runState := { runSeed := 43, rngSet := RunRngSet.fromNativeSeed 43, players := [p] },
      actMap := firstMap, currentCoord := start }
  let initial : Expedition := { nav, currentHp := hp, maxHp := 70, actCount := 3 }
  let atStart ← initial.step vanillaEffectEnv (.enterPoint start .event)
  let ready ← atStart.step vanillaEffectEnv .leaveRoom
  let arrived ← ready.step vanillaEffectEnv (.enterPoint boss .boss)
  arrived.startVantomBoss vanillaEffectEnv [.independent (.gold 100)]

private def state (s : Expedition) : Except String CombatState := do
  let some cs := s.combat | throw "expected active Vantom fight"
  return cs

private def actor (s : Expedition) (id : CreatureId) : Except String Creature := do
  let cs ← state s
  let some c := cs.findCreature id | throw "missing participant"
  return c

private def turn (s : Expedition) : Except String Expedition := s.step vanillaEffectEnv (.combatInput .endTurn)

private def piles (s : Expedition) : Except String PlayerPiles := do
  let cs ← state s
  let some pcs := (cs.findPlayer 1).bind (·.combatState) | throw "missing player piles"
  return pcs.piles

private def stacks (s : Expedition) (entry : String) : Except String Int := do
  let boss ← actor s 2
  return (boss.getPower (ModelId.mkPower entry)).elim 0 (·.amount)

private def csv (parts : List Nat) : String := String.intercalate "," (parts.map toString)

/-- Natural turns, not raw `moveEffects` evaluation: includes damage, piles and run termination. -/
def cycleVector (hp : Nat) : Except String String := do
  let deck ← (List.range 24).mapM fun i => makeCard "DAGGER_SPRAY" (i + 1)
  let opened ← begin hp deck
  let first ← actor opened 2
  let opening ← stacks opened "SLIPPERY_POWER"
  let mut phase := opened
  let mut hps := []
  let mut moves := []
  let mut wounds := []
  let mut generated := 0
  let mut strength := 0
  for _ in [:5] do
    let before ← state phase
    phase ← turn phase
    if phase.phase == .terminal .defeat then
      unless phase.nextInstanceId == before.nextInstanceId do throw "Wound allocated for a dead player"
      hps := hps ++ [phase.currentHp]
      break
    hps := hps ++ [(← actor phase 1).currentHp]
    let enemy ← actor phase 2
    moves := moves ++ [enemy.monster.elim "" (·.currentMoveId)]
    strength ← stacks phase "STRENGTH_POWER"
    if moves.length == 3 then
      let visible ← piles phase
      wounds := visible.discard.filter (·.modelId == ModelId.mkCard "WOUND")
    let cs ← state phase
    generated := (cs.history.toList.filter fun
      | .cardGenerated _ .enemy m none => m == ModelId.mkCard "WOUND"
      | _ => false).length
  let clean := wounds.all fun c => c.deckVersionId.isNone && c.ownerId == 1 && c.hasKeyword .unplayable
  let outcome := if phase.phase == .terminal .defeat then "defeat" else "ongoing"
  return s!"{first.maxHp}:{opening}:{opened.nav.runState.rngSet.niche.counter}|{csv hps}|{String.intercalate "," moves}|{wounds.length}:{generated}:{clean}|{strength}|{outcome}"

private def play (s : Expedition) (c : CardInstance) : Except String Expedition :=
  s.step vanillaEffectEnv (.combatInput (.playCard c.instanceId
    (if c.targetType == .anyEnemy then some 2 else none)))

def slipperyVector : Except String String := do
  let spray ← makeCard "DAGGER_SPRAY" 1
  let opened ← begin 70 [spray]
  let some inHand := (← piles opened).hand.head? | throw "no opening Dagger Spray"
  let cs ← state opened
  let blocked ← play { opened with battle := opened.battle.map fun (d : Sts2Model.Combat.Driver) => { d with combat := (cs.updateCreature 2 fun c => { c with block := 8 }) } } inHand
  let struck ← play opened inHand
  return s!"{(← actor blocked 2).currentHp}:{← stacks blocked "SLIPPERY_POWER"}|{(← actor struck 2).currentHp}:{← stacks struck "SLIPPERY_POWER"}"

/-- A fixed resolved deck, not a claim that a seeded original run rolls this deck. -/
def victoryCheck : Except String Unit := do
  let entries := List.replicate 6 "DAGGER_SPRAY" ++ List.replicate 14 "DEADLY_POISON"
  let deck ← entries.zipIdx.mapM fun (entry, i) => do
    let base ← makeCard entry (i + 1)
    vanillaUpgradeCard base
  let opened ← begin 70 deck
  let mut run := opened
  for _ in [:9] do
    if run.phase != .combat then break
    for _ in [:3] do
      if run.phase != .combat then break
      let hand := (← piles run).hand
      let spray := hand.find? (·.modelId == ModelId.mkCard "DAGGER_SPRAY")
      let poison := hand.find? (·.modelId == ModelId.mkCard "DEADLY_POISON")
      let card := if (← stacks run "SLIPPERY_POWER") > 0 then spray.orElse (fun _ => poison)
                  else poison.orElse (fun _ => spray)
      if let some c := card then run ← play run c
    if run.phase == .combat then run ← turn run
  unless run.phase == .rewards && run.currentHp > 0 do throw "fixed Vantom course did not reach rewards"
  let gold := run.nav.runState.gold
  let claimed ← run.step vanillaEffectEnv (.claimGold 0)
  let between ← claimed.step vanillaEffectEnv .leaveRewards
  unless between.phase == .nextAct && (between.step vanillaEffectEnv .enterFinalEvent).isOk == false do
    throw "A0 Vantom battle victory was incorrectly promoted to run victory"
  let next ← between.step vanillaEffectEnv (.enterNextAct nextMap)
  unless next.phase == .map && next.nav.runState.currentActIndex == 1 && next.nav.visited.isEmpty &&
      next.nav.runState.gold == gold + 100 && next.currentHp == between.currentHp &&
      next.nav.runState.rngSet == between.nav.runState.rngSet &&
      next.nav.runState.players.head?.any (fun p => p.deck == deck && p.combatState.isNone) do
    throw "wrong post-Vantom run state"
  let pael ← next.enterPael (["PAELS_FLESH", "PAELS_WING", "PAELS_BLOOD"].map ModelId.mkRelic)
  let obtained ← pael.step vanillaEffectEnv (.chooseAncientRelic 2)
  let left ← obtained.step vanillaEffectEnv .leaveRoom
  unless left.phase == .map && left.currentHp == 70 && left.nav.visited == [nextMap.startPoint] &&
      left.nav.runState.players.head?.any (fun p => p.deck == deck &&
        p.relics.any (·.modelId == ModelId.mkRelic "PAELS_BLOOD")) do
    throw "wrong second-act Pael state after Vantom"
  let arrived ← left.step vanillaEffectEnv (.enterPoint ⟨3, 1⟩ .monster)
  let nextFight ← arrived.startTunnelerWeak vanillaEffectEnv []
  let hand := (← piles nextFight).hand
  let (_, expectedNiche) := left.nav.runState.rngSet.niche.nextInt 1
  unless (← actor nextFight 2).maxHp == 87 && hand.length == 8 &&
      hand.all (fun c => c.deckVersionId.any (fun id =>
        deck.any (fun original => original.instanceId == id && c.instanceId != original.instanceId))) &&
      nextFight.nav.runState.rngSet.niche == expectedNiche do
    throw "wrong Tunneler entry after Vantom and Pael"

end Sts2Tests.Fixtures.VantomFixture
