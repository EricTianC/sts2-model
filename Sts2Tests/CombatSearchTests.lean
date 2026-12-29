import Sts2Model.Run.CombatSearch
import Sts2Tests.Fixtures.BattleFixture
import Sts2Tests.Fixtures.RunFixture

namespace Sts2Tests.CombatSearchTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Run.CombatSearch
open Sts2Tests.RunFixture (env first)

private def card (id : Nat) (entry : String) : Except String CardInstance := do
  let some c := instantiateCard entry 7 id | throw s!"unknown card {entry}"
  return c

private def combat (hp : Nat) (piles : PlayerPiles) (potions : List String := [])
    (heroHp : Nat := 60) (hero : String := "IRONCLAD") : Driver :=
  let p : Player := {
    playerId := 7, creatureId := 101, characterId := ModelId.mkCharacter hero,
    combatState := some { phase := .play, energy := 1, piles },
    potions := potions.map fun id => some { modelId := ModelId.mkPotion id } }
  let ally : Creature := {
    id := p.creatureId, modelId := p.characterId, side := .player,
    playerId := some p.playerId, currentHp := heroHp, maxHp := 60 }
  let dummy := ModelId.mkMonster "BIG_DUMMY"
  let target : Creature := {
    id := 200, modelId := dummy, side := .enemy, currentHp := hp,
    maxHp := 9999, monster := some { modelId := dummy } }
  Driver.init (BattleFixture.mkState 7777 [p] [ally] [target]) {}

private def strike := ExpeditionCombatInput.playCard 21 (some 200)
private def fire := ExpeditionCombatInput.usePotion 0 (some 200)

-- The 6 + 20 line needs both real submissions. Neither stale targeting nor a
-- replay that stops at the nonlethal hit or continues past victory is a proof.
private def exactWitness : Except String Bool := do
  let d := combat 26 { hand := [← card 21 "STRIKE_IRONCLAD"] } ["FIRE_POTION"]
  let .won xs final stats ← search d env ⟨2, 2⟩ | throw "missing two-action lethal"
  let verified ← check d env xs
  let invalid := [[], [strike], [fire], [strike, strike, fire], [.playCard 21, fire],
    [.playCard 21 (some 101), fire], [strike, .usePotion 0], [strike, .usePotion 0 (some 101)],
    [strike, .usePotion 1 (some 200)], xs ++ [.endTurn]]
  let party := (← first 2 (.standard 0)).toDriver
  return xs == [strike, fire] && stats.nodes == 2 && stats.deepest == 2 && final == verified &&
    final.outcome == .victory && !final.combat.isInProgress && invalid.all (fun ys => !(check d env ys).isOk) &&
    !(check final env xs).isOk && !(search final env ⟨2, 2⟩).isOk && !(search party env ⟨1, 1⟩).isOk

-- Ending the turn crosses the actual enemy move and setup. The same position
-- separates no fuel, one submitted edge, a depth cut, and a checked win.
private def turnBudgets : Except String Bool := do
  let d := combat 6 { draw := [← card 21 "STRIKE_IRONCLAD"] }
  let .incomplete .nodeLimit zero ← search d env ⟨0, 2⟩ | throw "accepted zero nodes"
  let .incomplete .depthLimit initial ← search d env ⟨2, 0⟩ | throw "accepted zero depth"
  let .incomplete .nodeLimit cut ← search d env ⟨1, 2⟩ | throw "exceeded shared node budget"
  let .incomplete .depthLimit short ← search d env ⟨20, 1⟩ | throw "exceeded depth budget"
  let .won xs final stats ← search d env ⟨2, 2⟩ | throw "failed to use next turn"
  return zero.nodes == 0 && initial.nodes == 0 && cut.nodes == 1 && cut.deepest == 1 &&
    short.nodes == 1 && short.depthCuts == 1 && xs == [.endTurn, strike] && stats.nodes == 2 &&
    final.combat.roundNumber == d.combat.roundNumber + 1 && !(check d env [.endTurn]).isOk &&
    !(check d env [.endTurnWithChoices [(7, 0, .skipped)], strike]).isOk

-- Burn resolves a defeat during turn end. In contrast, a missing generation
-- stream is an execution error, not a loss or a successful no-op.
private def failedBranches : Except String Bool := do
  let d := combat 6 { hand := [← card 10 "BURN"] } [] 2
  let .incomplete .exhausted loss ← search d env ⟨5, 3⟩ | throw "expected exhausted losing frontier"
  let base := combat 50 {} ["ATTACK_POTION"]
  let missing := { base with combat.combatCardGenerationRng := none }
  let .incomplete .executionError error ← search missing env ⟨8, 1⟩ | throw "missing RNG not reported"
  return loss.defeats == 1 && loss.rejected == 0 && loss.nodes == 1 && !(check d env [.endTurn]).isOk &&
    error.nodes == 3 && error.rejected == 1 && error.firstError.isSome && error.defeats == 0 &&
    !(check missing env [.usePotion 0 (some 101)]).isOk

private def indexed : Except String Bool := do
  let d := combat 20 {} ["ATTACK_POTION", "FIRE_POTION"]
  let use := ExpeditionCombatInput.usePotion 0 (some 101)
  let paused ← CombatDecision.submit d env 7 use
  let [q] := (CombatDecision.project paused env 7).choices | throw "no generated offer"
  let answer := fun result => ExpeditionCombatInput.answerCardChoice 7 q.choiceId result
  let finish := ExpeditionCombatInput.usePotion 1 (some 200)
  let .incomplete .depthLimit one ← search paused env ⟨20, 1⟩ | throw "unresolved offer won"
  let .won (a :: rest) final _ ← search paused env ⟨12, 2⟩ | throw "no indexed win"
  let verified ← check d env (use :: a :: rest)
  let skipped ← check paused env [answer .skipped, finish]
  let mandatory := combat 20 { hand := [← card 9 "ABUNDANCE"] } ["FIRE_POTION"] 60 "DEFECT"
  let powers ← CombatDecision.submit mandatory env 7 (.playCard 9)
  let [power] := (CombatDecision.project powers env 7).choices | throw "no power offer"
  let .incomplete .depthLimit only ← search powers env ⟨20, 1⟩ | throw "unresolved power won"
  return one.nodes == 4 && one.rejected == 0 && a == answer (.index 0) && final == verified &&
    skipped.sync.recordedChoices == [(7, q.choiceId, .skipped)] && only.nodes == power.cards.length &&
    only.rejected == 0 && !(check powers env [.answerCardChoice 7 power.choiceId .skipped, fire]).isOk &&
    !(check paused env [answer (.index q.cards.length), finish]).isOk &&
    !(check paused env [answer (.cards []), finish]).isOk &&
    !(check paused env [.answerCardChoice 1 q.choiceId (.index 0), finish]).isOk &&
    !(check paused env [.answerCardChoice 7 (q.choiceId + 1) (.index 0), finish]).isOk

-- Gambler's Brew preserves discard order. Only picking at least two cards
-- reveals the Strike. A full ten-card hand must not materialize 9,864,101 lines.
private def ordered : Except String Bool := do
  let wounds ← [10, 11, 12].mapM (card · "WOUND")
  let draw ← [card 20 "WOUND", card 21 "STRIKE_IRONCLAD", card 22 "WOUND"].mapM id
  let brew := fun hand => combat 6 { hand, draw } ["GAMBLERS_BREW"]
  let pause := fun d => CombatDecision.submit d env 7 (.usePotion 0 (some 101))
  let paused ← pause (brew wounds)
  let [q] := (CombatDecision.project paused env 7).choices | throw "no discard request"
  let answer := fun ids => ExpeditionCombatInput.answerCardChoice 7 q.choiceId (.cards ids)
  let .incomplete .depthLimit all ← search paused env ⟨20, 1⟩ | throw "discard alone won"
  let .won xs final _ ← search paused env ⟨20, 2⟩ | throw "no two-card redraw"
  let reversed ← check paused env [answer [11, 10], strike]
  let discards := fun (d : Driver) => ((d.combat.findPlayer 7).bind (·.combatState)).map fun pcs =>
    pcs.piles.discard.map (·.instanceId)
  let large ← pause (brew (← (List.range 10).mapM (card · "WOUND")))
  let .incomplete .nodeLimit small ← search large env ⟨2, 1⟩ | throw "unbounded discard enumeration"
  return all.nodes == 16 && all.rejected == 0 && xs == [answer [10, 11], strike] &&
    discards final != discards reversed && !(check paused env [answer [11, 11], strike]).isOk &&
    !(check paused env [answer [10, 21], strike]).isOk && small.nodes == 2 && small.depthCuts == 2

-- SculptingStrike.cs:32–46: upgraded selects exactly two eligible cards and
-- adds Ethereal by membership. Three candidates give three subsets, not six.
private def unordered : Except String Bool := do
  let sculpt ← vanillaUpgradeCard (← card 9 "SCULPTING_STRIKE")
  let wounds ← [10, 11, 12].mapM (card · "WOUND")
  let d := combat 32 { hand := sculpt :: wounds } ["FIRE_POTION"] 60 "NECROBINDER"
  let paused ← CombatDecision.submit d env 7 (.playCard 9 (some 200))
  let [q] := (CombatDecision.project paused env 7).choices | throw "no keyword selection"
  let answer := fun ids => ExpeditionCombatInput.answerCardChoice 7 q.choiceId (.cards ids)
  let .incomplete .depthLimit all ← search paused env ⟨10, 1⟩ | throw "keyword alone won"
  let .won xs final _ ← search paused env ⟨2, 2⟩ | throw "no keyword selection win"
  let reversed ← check paused env [answer [11, 10], fire]
  let some pcs := (final.combat.findPlayer 7).bind (·.combatState) | throw "missing final piles"
  return all.nodes == 3 && all.rejected == 0 && xs == [answer [10, 11], fire] &&
    reversed.combat == final.combat && pcs.piles.hand.map (·.hasKeyword .ethereal) == [true, true, false] &&
    !(check paused env [answer [11], fire]).isOk && !(check paused env [answer [10, 11, 12], fire]).isOk

-- DFS can win now by drinking Fire. With no incoming hit, spending the
-- last energy and drawing another Strike wins at the same HP for free.
private def conserve : Except String Bool := do
  let d := combat 12 { hand := [← card 21 "STRIKE_IRONCLAD"], draw := [← card 22 "STRIKE_IRONCLAD"] }
    ["FIRE_POTION"]
  let .won quick _ _ ← search d env ⟨2, 3⟩ | throw "missing quick lethal"
  let .won saved _ _ ← plan d env ⟨2, 3⟩ | throw "lost lethal at node limit"
  let .won xs final stats ← plan d env ⟨40, 3⟩ | throw "missing safe line"
  let verified ← check d env xs
  let [player] := final.combat.players | throw "missing player"
  return quick == [strike, fire] && saved == [fire] && final == verified && player.potions.any Option.isSome &&
    xs.contains .endTurn && stats.nodes ≤ 40 && stats.deepest ≤ 3

-- A two-HP Burn is not an enemy attack intent. The end-turn pump must
-- actually be executed to distinguish the defend and attack lines.
private def defendBurn : Except String Bool := do
  let d := combat 6 {
    hand := [← card 10 "BURN", ← card 11 "DEFEND_IRONCLAD"], draw := [← card 21 "STRIKE_IRONCLAD"] }
  let .incomplete .nodeLimit cut ← plan d env ⟨1, 1⟩ | throw "missed untried sibling at depth cut"
  let .incomplete .depthLimit short ← plan d env ⟨20, 1⟩ | throw "exceeded depth budget"
  let .won xs final _ ← plan d env ⟨20, 3⟩ | throw "missing defended line"
  let unguarded ← check d env [.endTurn, strike]
  let hp := fun (d : Driver) => (d.combat.findCreature 101).map (·.currentHp)
  return cut.nodes == 1 && short.depthCuts == 2 && xs == [.playCard 11, .endTurn, strike] &&
    hp unguarded == some 58 && hp final == some 60

-- Six distinct immediate hits crowd out a zero-damage draw. None is
-- lethal and Burn prevents waiting. Only drawing Twin Strike before
-- spending the last energy can win this turn.
private def recoverDraw : Except String Bool := do
  let strikes ← ["IRONCLAD", "SILENT", "DEFECT", "REGENT", "NECROBINDER", "FOOL"].zipIdx.mapM
    fun (hero, i) => card (10 + i) ("STRIKE_" ++ hero)
  let d := combat 10 {
    hand := strikes ++ [← card 20 "MODDED", ← card 21 "BURN"]
    draw := [← card 22 "TWIN_STRIKE"] } [] 1 "DEFECT"
  let .won xs final stats ← plan d env ⟨400, 6⟩ | throw "discarded the only winning draw"
  let verified ← check d env xs
  return xs == [.playCard 20, .playCard 22 (some 200)] && final == verified &&
    stats.nodes ≤ 400 && stats.deepest ≤ 6

def allCombatSearchTests : List (String × Bool) :=
  [ ("combat_search_targeted_potion_exact_witness", exactWitness)
  , ("combat_search_turn_pump_and_two_budgets", turnBudgets)
  , ("combat_search_defeat_vs_missing_rng", failedBranches)
  , ("combat_search_indexed_offer_optional_and_mandatory", indexed)
  , ("combat_search_ordered_redraw_lazy_frontier", ordered)
  , ("combat_search_unordered_keyword_subsets", unordered)
  , ("combat_plan_saves_potion_across_turn", conserve)
  , ("combat_plan_blocks_burn_within_budget", defendBurn)
  , ("combat_plan_recovers_pruned_draw", recoverDraw) ]
  |>.map fun (name, result) => (name, result.toOption == some true)

end Sts2Tests.CombatSearchTests
