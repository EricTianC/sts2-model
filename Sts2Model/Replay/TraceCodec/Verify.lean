/-
  Keyframe FNV-1a checksum audit and headless timeline step inspection.
-/
import Sts2Model.Replay.TraceCodec.Encode
import Sts2Model.Replay.TraceCodec.Decode

namespace Sts2Model.Replay

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Combat

-- ============================================================================
-- Generic Keyframe Checksum Verification & Headless Step Inspector
-- ============================================================================

structure ChecksumMismatch where
  eventIndex : Nat
  expected   : String
  actual     : String
  deriving Repr, DecidableEq, Inhabited

structure ChecksumAuditReport where
  totalChecked : Nat
  mismatches   : List ChecksumMismatch
  allMatched   : Bool
  deriving Repr, DecidableEq, Inhabited

/-- Compare actual `seek` FNV-1a checksums of `archive` against expected external checksum entries. -/
def verifyTraceChecksums (env : EffectEnv) (archive : TimelineArchive)
    (expected : List WireChecksumEntry) : ChecksumAuditReport :=
  let mm := expected.filterMap fun ent =>
    let act := uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex))
    if act == ent.checksum then none
    else some { eventIndex := ent.eventIndex, expected := ent.checksum, actual := act }
  { totalChecked := expected.length
  , mismatches := mm
  , allMatched := mm.isEmpty }

/-- Render a generic UI-free inspection dump for `archive` at step `stepIdx` (viewer-aware). -/
def inspectArchiveStep (env : EffectEnv) (archive : TimelineArchive) (stepIdx : Nat) : String :=
  let st := seek env archive stepIdx
  let csum := computeStateChecksum st
  let hexCs := String.ofList (Nat.toDigits 16 csum.toNat)
  let runLine :=
    s!"RunState: Act={st.runState.currentActIndex}, Floor={st.runState.totalFloors}, Gold={st.runState.gold}, Seed={uInt64ToStr st.runState.runSeed}"
  let combatLines :=
    match st.combat with
    | none => ["Combat: <inactive>"]
    | some cs =>
        let fmtC (c : Creature) : String :=
          let pStr :=
            if c.powers.isEmpty then "none"
            else String.intercalate ", " (c.powers.map fun p => s!"{p.modelId.entry}={p.amount}")
          s!"  - Creature#{c.id} {c.modelId.entry} [{encodeCombatSide c.side}]: HP={c.currentHp}/{c.maxHp}, Blk={c.block}, Powers=[{pStr}]"
        let fmtP (p : Player) : String :=
          let (e, s, hn, dn, dsn, exn) := match p.combatState with
            | none => (0, 0, 0, 0, 0, 0)
            | some pcs =>
                (pcs.energy, pcs.stars, pcs.piles.hand.length, pcs.piles.draw.length,
                 pcs.piles.discard.length, pcs.piles.exhaust.length)
          s!"  - Player#{p.playerId} ({p.characterId.entry}): Energy={e}, Stars={s}, Hand={hn}, Draw={dn}, Discard={dsn}, Exhaust={exn}"
        [ s!"Combat#{cs.combatId}: Round={cs.roundNumber}, Side={encodeCombatSide cs.currentSide}, InProgress={cs.isInProgress}, Ending={cs.isEnding}"
        , "Allies:" ] ++ cs.allies.map fmtC ++
        ["Enemies:"] ++ cs.enemies.map fmtC ++
        ["Players:"] ++ cs.players.map fmtP
  let stepHist := st.combatHistory.filter fun te => te.stepIdx + 1 == stepIdx
  let histLine :=
    if stepHist.isEmpty then "StepCombatHistory: []"
    else "StepCombatHistory: [" ++ String.intercalate ", " (stepHist.map fun te => te.entry.kindName) ++ "]"
  let stepAttrs :=
    if stepIdx == 0 then []
    else st.attributions.filter fun a => a.stepIdx + 1 == stepIdx
  let attrLine :=
    if stepAttrs.isEmpty then "StepAttributions: 0"
    else
      let details := String.intercalate "; " (stepAttrs.map fun a =>
        s!"{a.cardModelId.map (·.entry) |>.getD "hit"}->#{a.targetId}: mod={a.modifiedDamage.toNat}, unblk={a.unblockedDamage}, blk={a.blockedDamage}")
      s!"StepAttributions ({stepAttrs.length}): {details}"
  String.intercalate "\n"
    ([ s!"=== Timeline Step #{stepIdx} (Viewer=P{archive.viewerPlayerId}) ==="
     , s!"Checksum: 0x{hexCs} ({uInt64ToStr csum})"
     , runLine ] ++ combatLines ++ [histLine, attrLine])

end Sts2Model.Replay
