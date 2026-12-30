import Sts2Model.Run.CombatDecision
import Sts2Tests.Fixtures.BattleFixture
import Sts2Tests.Fixtures.RunFixture

namespace Sts2Tests.CombatDecisionTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Command
open Sts2Tests.RunFixture (env first)

private def cards (entries : List (Nat × String)) : Except String (List CardInstance) :=
  entries.mapM fun (id, entry) => do
    let some c := instantiateCard entry 1 id | throw s!"unknown card {entry}"
    return c

private def potion (entry : String) : Option PotionInstance := some { modelId := ModelId.mkPotion entry }

private def battle (piles : PlayerPiles) (potions : List (Option PotionInstance) := [])
    (hero : String := "IRONCLAD") : Driver :=
  let p : Player := { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter hero,
                      combatState := some { phase := .play, energy := 1, piles }, potions }
  let peer : Player := { playerId := 2, creatureId := 102, characterId := ModelId.mkCharacter "SILENT",
                         combatState := some { phase := .play, energy := 3 } }
  let ally := fun (seat : Player) =>
    { id := seat.creatureId, modelId := seat.characterId, side := .player, playerId := some seat.playerId,
      currentHp := 60, maxHp := 60 : Creature }
  let enemy : Creature := { id := 200, modelId := ModelId.mkMonster "BIG_DUMMY", side := .enemy,
                            currentHp := 80, maxHp := 80, monster := some { modelId := ModelId.mkMonster "BIG_DUMMY" } }
  Driver.init (BattleFixture.mkState 7777 [p, peer] [ally p, ally peer]
    [enemy, { enemy with id := 201, currentHp := 0 }]) {}

private def sixStarters : Except String Bool := do
  for hero in ["IRONCLAD", "SILENT", "DEFECT", "REGENT", "NECROBINDER", "FOOL"] do
    let hand ← cards [(17, "STRIKE_" ++ hero)]
    let d := battle { hand } [] hero
    let view := CombatDecision.project d env 1
    let hit := ExpeditionCombatInput.playCard 17 (some 200)
    unless view.canSubmit hit && !view.canSubmit (.playCard 17 (some 201)) &&
        !view.canSubmit (.playCard 17 (some 102)) && !view.canSubmit (.playCard 17) do return false
    let next ← CombatDecision.submit d env 1 hit
    unless (next.combat.findCreature 200).any (·.currentHp == 74) &&
        ((next.combat.findPlayer 1).bind (·.combatState)).any (fun pcs => pcs.energy == 0 && pcs.piles.hand.isEmpty)
      do return false
  return true

private def handPreflight : Except String Bool := do
  let hand ← cards [(10,"STRIKE_IRONCLAD"), (11,"STRIKE_IRONCLAD"), (12,"DEFEND_IRONCLAD"),
    (13,"WOUND"), (14,"BASH"), (15,"TUTOR")]
  let d := battle { hand }
  let view := CombatDecision.project d env 1
  let defend ← CombatDecision.submit d env 1 (.playCard 12)
  let stale := ExpeditionCombatInput.playCard 11 (some 200)
  -- A recorded queued play still consumes an ID when the card has become unaffordable.
  let cancelled ← defend.step env 1 (.playCard 11 (some 200)) (queued := true)
  let moved ← defend.step env 1 (.playCard 12 none) (queued := true)
  let dead := { d with combat.enemies := d.combat.enemies.map fun (c : Creature) => { c with currentHp := 0 } }
  let target ← dead.step env 1 (.playCard 10 (some 200)) (queued := true)
  return view.actions == [.playCard 10 (some 200), stale, .playCard 12, .playCard 15 (some 102), .endTurn] &&
    !(CombatDecision.project defend env 1).canSubmit stale && !(CombatDecision.submit defend env 1 stale).isOk &&
    [cancelled, moved].all (fun q => q.queues.nextActionId == defend.queues.nextActionId + 1 &&
      q.combat == defend.combat && q.queues.queues.all (·.actions.isEmpty)) &&
    target.queues.nextActionId == d.queues.nextActionId + 1 && target.combat == dead.combat &&
    !(dead.step env 1 (.playCard 10 (some 200))).isOk && !(defend.step env 1 (.playCard 12 none)).isOk

private def readiness : Except String Bool := do
  let d := (← first 2 (.standard 10)).toDriver
  let ready ← CombatDecision.submit d env 2 .endTurn
  let [other, mine] := CombatDecision.all ready env | throw "missing party seats"
  let undo ← CombatDecision.submit ready env 2 .undoEndTurn
  let forced ← d.step env 2 (.endPlayerTurn false)
  let barrier ← forced.step env 1 (.endPlayerTurn true)
  let after ← CombatDecision.submit forced env 1 .endTurn
  return mine.player == 2 && mine.actions == [.undoEndTurn] && other.canSubmit .endTurn &&
    !(CombatDecision.project undo env 2).canSubmit .undoEndTurn &&
    (CombatDecision.project forced env 2).actions.isEmpty && !(CombatDecision.submit forced env 2 .undoEndTurn).isOk &&
    barrier.awaitingFlush && (CombatDecision.all barrier env).all (fun q => q.actions.isEmpty && q.choices.isEmpty) &&
    after.combat.roundNumber == d.combat.roundNumber + 1 && !after.awaitingFlush

/-- At the replay boundary an automatic hook may still be queued while a
    different seat has a real post-play selection. Only one answer is logged. -/
private def replaySelectors : Except String Bool := do
  let b ← first 2 (.standard 10)
  let mut cs := b.combat
  for p in cs.players do
    let base := 1000 * p.playerId
    let some survivor := instantiateCard "SURVIVOR" p.playerId base | throw "missing Survivor"
    let some wound := instantiateCard "WOUND" p.playerId (base+1) | throw "missing Wound"
    let some block := instantiateCard "BULWARK" p.playerId (base+2) | throw "missing Bulwark"
    let hand := if p.playerId == 1 then [survivor,wound] else [survivor,wound,block]
    cs := cs.updatePlayer p.playerId fun x => { x with combatState := x.combatState.map fun pcs =>
      { pcs with piles.hand := hand } }
    cs := (applyPower cs (env.behaviorReg cs) (mkGenPower "SIMPLETON_POWER" .buff .counter .none false)
      p.creatureId (Dec.ofNat 1) none).1
  let ready ← (Driver.init cs b.sync).step env 1 (.endPlayerTurn true)
  let paused ← ready.step env 2 (.endPlayerTurn true)
  let [internal, external] := CombatDecision.all paused env | throw "missing seats"
  let [q] := external.choices | throw "missing postplay choice"
  let done ← CombatDecision.submit paused env 2 (.answerCardChoice 2 q.choiceId (.cards [2001]))
  return paused.pending.any (·.2.automatic) && internal.actions.isEmpty && internal.choices.isEmpty &&
    external.actions.isEmpty && !q.indexed && q.candidates == [2001,2002] &&
    done.sync.recordedChoices == [(2,q.choiceId,.cards [2001])] && done.pending.isEmpty &&
    done.combat.roundNumber == cs.roundNumber + 1

private def potionOffer : Except String Bool := do
  let d := battle {} [potion "ATTACK_POTION", none, potion "FAIRY_IN_A_BOTTLE", potion "FIRE_POTION"]
  let view := CombatDecision.project d env 1
  let discarded ← CombatDecision.submit d env 1 (.discardPotion 2)
  let openOffer ← CombatDecision.submit discarded env 1 (.usePotion 0 (some 102))
  let [owner, chooser] := CombatDecision.all openOffer env | throw "missing seats"
  let [q] := chooser.choices | throw "missing ally offer"
  let some selected := q.cards[1]? | throw "missing offered attack"
  let answer := fun r => ExpeditionCombatInput.answerCardChoice 2 q.choiceId r
  let used ← CombatDecision.submit openOffer env 2 (answer (.index 1))
  let skipped ← CombatDecision.submit openOffer env 2 (answer .skipped)
  return view.canSubmit (.usePotion 0) && view.canSubmit (.usePotion 0 (some 101)) &&
    !view.canSubmit (.usePotion 0 (some 200)) && !view.canSubmit (.discardPotion 1) &&
    !view.canSubmit (.usePotion 2) && view.canSubmit (.usePotion 3 (some 200)) && !view.canSubmit (.usePotion 3) &&
    !view.canSubmit (.usePotion 3 (some 201)) && !(CombatDecision.project discarded env 1).canSubmit (.discardPotion 2) &&
    owner.canSubmit .endTurn && owner.choices.isEmpty && chooser.actions.isEmpty &&
    q.owner == 2 && q.chooser == 2 && q.indexed && q.canSkip && q.minimum == 0 && q.maximum == 1 &&
    openOffer.queues.nextHookId == 1 && used.queues.nextActionId == discarded.queues.nextActionId + 3 &&
    !owner.canSubmit (answer (.index 0)) && !chooser.canSubmit (answer (.index q.cards.length)) &&
    !chooser.canSubmit (answer (.cards [])) && !chooser.canSubmit (.answerCardChoice 1 q.choiceId (.index 0)) &&
    used.sync.recordedChoices == [(2,q.choiceId,.index 1)] && skipped.sync.recordedChoices == [(2,q.choiceId,.skipped)] &&
    ((used.combat.findPlayer 2).bind (·.combatState)).any (fun pcs => pcs.piles.hand.map (·.instanceId) == [selected.instanceId]) &&
    !(CombatDecision.project used env 2).canSubmit (answer (.index 1))

private def mandatoryOffer : Except String Bool := do
  let d := battle { hand := ← cards [(9,"ABUNDANCE")] } [] "DEFECT"
  let paused ← CombatDecision.submit d env 1 (.playCard 9)
  let [q] := (CombatDecision.project paused env 1).choices | throw "missing power offer"
  return q.indexed && !q.canSkip && q.minimum == 1 && q.maximum == 1 && !q.accepts .skipped &&
    q.accepts (.index 0) && q.cards.all (fun c => c.upgradeLevel == 1 && c.cardType == .power) &&
    !(CombatDecision.submit paused env 1 (.answerCardChoice 1 q.choiceId .skipped)).isOk

private def pileSelectors : Except String Bool := do
  let hand ← cards [(15,"STRIKE_IRONCLAD"), (12,"DEFEND_IRONCLAD"), (14,"BASH")]
  let draw ← cards [(24,"DEMON_FORM"), (21,"DEFEND_IRONCLAD"), (25,"BASH"), (20,"DEFEND_IRONCLAD")]
  let d := battle { hand, draw } [potion "GAMBLERS_BREW", potion "DROPLET_OF_PRECOGNITION"]
  let paused ← CombatDecision.submit d env 1 (.usePotion 0)
  let [q] := (CombatDecision.project paused env 1).choices | throw "missing hand selector"
  let pick := fun ids => ExpeditionCombatInput.answerCardChoice 1 q.choiceId (.cards ids)
  let next ← CombatDecision.submit paused env 1 (pick [14,15])
  let keep ← CombatDecision.submit paused env 1 (pick [])
  let tutor ← CombatDecision.submit d env 1 (.usePotion 1)
  let [grid] := (CombatDecision.project tutor env 1).choices | throw "missing draw selector"
  let selected ← CombatDecision.submit tutor env 1 (.answerCardChoice 1 grid.choiceId (.cards [20]))
  return !q.indexed && q.canSkip && q.candidates == [15,12,14] && !q.accepts .skipped &&
    !q.accepts (.cards [14,14]) && !q.accepts (.cards [25]) && (CombatDecision.project paused env 2).canSubmit .endTurn &&
    next.sync.recordedChoices == [(1,q.choiceId,.cards [14,15])] && keep.sync.recordedChoices == [(1,q.choiceId,.cards [])] &&
    ((keep.combat.findPlayer 1).bind (·.combatState)).any (·.piles.hand == hand) &&
    grid.candidates == [25,21,20,24] && !grid.accepts (.cards [21,20]) && !grid.accepts (.cards []) &&
    ((selected.combat.findPlayer 1).bind (·.combatState)).any (fun pcs =>
      pcs.piles.draw.map (·.instanceId) == [24,21,25] && pcs.piles.hand.any (·.instanceId == 20))

def allCombatDecisionTests : List (String × Bool) :=
  [ ("combat_decision_six_starters", sixStarters)
  , ("combat_decision_duplicate_hand_cost_and_queued_cancellation", handPreflight)
  , ("combat_decision_forced_ready_undo_flush", readiness)
  , ("combat_decision_replay_automatic_and_postplay", replaySelectors)
  , ("combat_decision_potion_slots_and_remote_chooser", potionOffer)
  , ("combat_decision_mandatory_index", mandatoryOffer)
  , ("combat_decision_optional_ordered_hand_and_sorted_draw", pileSelectors) ]
  |>.map fun (name, result) => (name, result.toOption == some true)

end Sts2Tests.CombatDecisionTests
