/-
  Downstream replay analysis: estimate missed Vulnerable damage, replay an alternative
  suffix and search a bounded set of plays. The fixture is synthetic, not a recording.
  Reference: reference/sts2/MegaCrit.Sts2.Core.Multiplayer.Replay/CombatReplayEvent.cs
-/
import Sts2Model.Replay.Timeline
import Sts2Model.Content.Registry

namespace Sts2Model.Examples.ReplayAnalyzer

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat Sts2Model.Content
open Sts2Model.Multiplayer Sts2Model.Replay

-- 1. A local estimate, not a replay. Multiplying pre-block damage again cannot
-- model caps, redirected damage, disappearing targets or changed listeners.
structure MissedVulnerableHit where
  stepIdx : Nat
  dealerId : Option CreatureId
  cardModelId : Option ModelId
  actualDamage : Nat
  estimatedDamage : Nat

structure MissedVulnerableReport where
  targetRemainingHp : Nat
  hitsBeforeVulnerable : List MissedVulnerableHit
  totalMissedDamage : Nat
  wouldCloseHpGap : Bool

/-- Scan a completed, chronological timeline for the first application this round.
    The application step itself is excluded, including Bash's own hit. -/
def analyzeMissedVulnerable (st : TimelineState) (round : Nat) (targetId : CreatureId) :
    Option MissedVulnerableReport := do
  let target ← st.combat.bind (·.findCreature targetId)
  let applied ← st.combatHistory.find? fun te =>
    match te.entry with
    | .powerReceived r _ mid tid _ amount =>
        r == round && mid == ModelId.mkPower "VULNERABLE_POWER" && tid == targetId && amount > 0
    | _ => false
  let hits := st.attributions.filterMap fun a => do
    guard (a.round == round && a.targetId == targetId && a.props.isPoweredAttack &&
      !a.targetVulnerable && a.stepIdx < applied.stepIdx)
    let factor := if a.paperPhrog then Dec.ofScaled 175 2 else Dec.ofScaled 15 1
    let actual := a.modifiedDamage.toNat
    let estimated := (Dec.mul a.modifiedDamage factor).toNat
    guard (estimated > actual)
    return (⟨a.stepIdx, a.dealerId, a.cardModelId, actual, estimated⟩ : MissedVulnerableHit)
  let total := hits.foldl (fun acc h => acc + (h.estimatedDamage - h.actualDamage)) 0
  return ⟨target.currentHp, hits, total, target.currentHp > 0 && total ≥ target.currentHp⟩

-- 2. Replay both suffixes. Never interpret a failed or paused step as an outcome.
private def completedCombat (st : TimelineState) : Except String CombatState := do
  if let some err := st.actionError then throw err
  if let some err := st.cardChoiceError then throw err
  unless st.pendingCards.isEmpty && st.pendingTurn.isNone do throw "unfinished choice"
  let some cs := st.combat | throw "no combat to compare"
  return cs

structure CounterfactualDiff where
  origState : TimelineState
  altState : TimelineState
  origEnemyTotalHp : Nat
  altEnemyTotalHp : Nat
  origTeamTotalHp : Nat
  altTeamTotalHp : Nat

def CounterfactualDiff.enemyHpDelta (d : CounterfactualDiff) : Int :=
  (d.altEnemyTotalHp : Int) - d.origEnemyTotalHp

private def totalHp (creatures : List Creature) : Nat :=
  creatures.foldl (fun acc c => acc + c.currentHp) 0

/-- `branchIdx` counts retained events, not the last retained `seqIdx`.
    A zero enemy HP total is not by itself a victory verdict. -/
def branchCounterfactual (env : EffectEnv) (archive : TimelineArchive)
    (branchIdx : Nat) (altEvents : List TimelineEvent) : Except String CounterfactualDiff := do
  let endIdx := archive.events.length
  if branchIdx > endIdx then throw "branch point past end of archive"
  let origState := seek env archive endIdx
  let orig ← completedCombat origState
  let altState := forkTimeline env archive branchIdx altEvents
  let alt ← completedCombat altState
  return ⟨origState, altState, totalHp orig.enemies, totalHp alt.enemies,
          totalHp orig.allies, totalHp alt.allies⟩

-- 3. A bounded search over preselected, fixed-target hand plays, not a strategy
-- for arbitrary multiplayer inputs. Each candidate can be used at most once.
structure CandidatePlay where
  playerId : PlayerId
  cardId : CardInstanceId
  targetId : CreatureId
  deriving BEq

/-- Declined plays are skipped. Missing behavior and interactive choices stop the
    search rather than being counted as non-lethal branches. -/
def findLethalActionOrder (env : EffectEnv) (cs : CombatState)
    (candidates : List CandidatePlay) (maxDepth : Nat := 6) :
    Except String (Option (List CandidatePlay × CombatState)) := do
  let rec search (s : CombatState) (plays : List CandidatePlay) :
      Nat → Except String (Option (List CandidatePlay × CombatState))
    | 0 => pure none
    | fuel + 1 => do
      for candidate in plays, i in [:plays.length] do
        let r := execPlayCardHeadless env s candidate.playerId candidate.cardId
          (some candidate.targetId) (maxDepth - fuel - 1)
        if let some err := r.error then throw err
        if !r.accepted then continue
        if r.pending.isSome then throw "search requires non-interactive plays"
        match r.outcome with
        | .victory => return some ([candidate], r.combat)
        | .defeat => continue
        | .ongoing =>
          if let some (suffix, final) ← search r.combat (plays.eraseIdx i) fuel then
            return some (candidate :: suffix, final)
      return none
  search cs candidates maxDepth

-- 4. Two players against one 34 HP target. Use the live card registry, including
-- the upgrade program, instead of reconstructing card data from displayed costs.
private def lateVulnInit : Except String TimelineState := do
  let some bash := instantiateCard "BASH" 1 1001 | throw "missing Bash"
  let some twin := instantiateCard "TWIN_STRIKE" 2 2001 | throw "missing Twin Strike"
  let some strike := instantiateCard "STRIKE_IRONCLAD" 2 2002 | throw "missing Strike"
  let upgraded ← vanillaUpgradeCard strike
  let hero := ModelId.mkCharacter "IRONCLAD"
  let target := ModelId.mkMonster "COOP_GUARDIAN"
  let cs : CombatState :=
    { allies := [{ id := 101, modelId := hero, side := .player, playerId := some 1, currentHp := 80, maxHp := 80 },
                 { id := 102, modelId := hero, side := .player, playerId := some 2, currentHp := 80, maxHp := 80 }]
      enemies := [{ id := 200, modelId := target, side := .enemy, currentHp := 34, maxHp := 34
                    monster := some { modelId := target, currentMoveId := "SLAM" } }]
      players := [{ playerId := 1, creatureId := 101, characterId := hero
                    combatState := some { energy := 3, piles := { hand := [bash] } } },
                  { playerId := 2, creatureId := 102, characterId := hero
                    combatState := some { energy := 3, piles := { hand := [twin, upgraded] } } }]
      nextInstanceId := 2003, rng := Rng.ofSeed 42 }
  return { combat := some cs, queueSet := (ActionQueueSet.init [1, 2]).combatStarted
           choiceSync := PlayerChoiceSynchronizer.init [1, 2] }

private def playEvents (plays : List CandidatePlay) : List TimelineEvent :=
  plays.zipIdx.map fun (p, idx) =>
    { seqIdx := idx, actorPlayerId := p.playerId
      kind := .combat { eventType := .gameAction, playerId := some p.playerId
                        payload := some (.playCard p.cardId (some p.targetId)) } }

/-- Execute the fixture and fail on a broken expectation. These are runtime checks,
    not a kernel proof of the solver or of parity with the game. -/
def runLateVulnerableDemo : Except String String := do
  let env := vanillaEffectEnv
  let initial ← lateVulnInit
  let cs ← completedCombat initial
  let bash : CandidatePlay := ⟨1, 1001, 200⟩
  let original := [⟨2, 2001, 200⟩, ⟨2, 2002, 200⟩, bash]
  let archive := buildArchive env initial (playEvents original) 1 1
  let diff ← branchCounterfactual env archive 0 (playEvents [bash, ⟨2, 2001, 200⟩, ⟨2, 2002, 200⟩])
  let some report := analyzeMissedVulnerable diff.origState 1 200 | throw "missing Vulnerable application"
  unless report.targetRemainingHp == 7 && report.hitsBeforeVulnerable.length == 3 &&
      report.totalMissedDamage == 8 && report.wouldCloseHpGap do throw "unexpected hit estimate"
  let alt ← completedCombat diff.altState
  unless diff.origEnemyTotalHp == 7 && diff.altEnemyTotalHp == 0 && diff.enemyHpDelta == -7 &&
      diff.origTeamTotalHp == diff.altTeamTotalHp && alt.deathSnapshots.any (·.id == 200) do
    throw "unexpected branch result"
  let other := switchViewer archive 2
  unless seek env other original.length == diff.origState do throw "viewer changed shared state"
  unless (← findLethalActionOrder env cs original 2).isNone do throw "unexpected two-card victory"
  let some (winning, _) ← findLethalActionOrder env cs original 3 | throw "no winning order"
  unless winning.head? == some bash && winning.length == 3 do throw "unexpected winning order"
  let hits := report.hitsBeforeVulnerable.map fun hit =>
    s!"step {hit.stepIdx}, {(hit.cardModelId.map (·.entry)).getD "?"}: {hit.actualDamage} -> {hit.estimatedDamage}"
  let order := winning.map fun p => s!"P{p.playerId}:card#{p.cardId}"
  return String.intercalate "\n"
    [ formatTimelineSummary env other
    , "Estimated pre-block hits with earlier Vulnerable:"
    , String.intercalate "\n" hits
    , s!"Estimated extra damage: {report.totalMissedDamage}"
    , s!"Replayed enemy HP: {diff.origEnemyTotalHp} -> {diff.altEnemyTotalHp} (delta {diff.enemyHpDelta})"
    , s!"Winning order: {String.intercalate " -> " order}" ]

#eval show IO Unit from do
  match runLateVulnerableDemo with
  | .ok text => IO.println text
  | .error err => throw (IO.userError err)

end Sts2Model.Examples.ReplayAnalyzer
