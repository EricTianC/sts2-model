/-
  Formal proofs for headless multiplayer replay, concurrent ActionQueueSet scheduling,
  keyframe seek equivalence, timeline forking, viewer-perspective invariance,
  and TraceCodec lossless encoding / checksum audit soundness.
  All theorems proved in Lean 4 kernel with zero `sorry`, zero `axiom`, zero `native_decide`.
-/
import Sts2Model.Replay.TraceCodec
import Sts2Model.Content.Registry

namespace Sts2Proofs

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Multiplayer
open Sts2Model.Combat
open Sts2Model.Replay
open Sts2Model.Content

-- ============================================================================
-- 1. ActionQueueSet Scheduling & Concurrency Theorems
-- ============================================================================

theorem actionQueueSet_enqueue_increments_id (qs : ActionQueueSet) (ownerId : PlayerId)
    (actionType : GameActionType) (isPlayerDriven isPlayCard : Bool)
    (payload : ReplayActionPayload) :
    (qs.enqueue ownerId actionType isPlayerDriven isPlayCard payload).1.nextActionId =
      qs.nextActionId + 1 := by
  unfold ActionQueueSet.enqueue
  dsimp only
  split <;> rfl

theorem pickMinIdAction_le_left (a b r : QueuedAction)
    (h : ActionQueueSet.pickMinIdAction (some a) (some b) = some r) :
    r.actionId ≤ a.actionId := by
  simp only [ActionQueueSet.pickMinIdAction] at h
  split at h
  · cases h; omega
  · cases h; exact Nat.le_refl _

theorem pickMinIdAction_le_right (a b r : QueuedAction)
    (h : ActionQueueSet.pickMinIdAction (some a) (some b) = some r) :
    r.actionId ≤ b.actionId := by
  simp only [ActionQueueSet.pickMinIdAction] at h
  split at h
  · cases h; exact Nat.le_refl _
  · cases h; omega

theorem pickMinIdAction_left_some (a : QueuedAction) (b : Option QueuedAction) (r : QueuedAction)
    (h : ActionQueueSet.pickMinIdAction (some a) b = some r) :
    r.actionId ≤ a.actionId := by
  cases b with
  | none =>
      simp only [ActionQueueSet.pickMinIdAction] at h
      cases h
      exact Nat.le_refl _
  | some b' => exact pickMinIdAction_le_left a b' r h

theorem pickBestReady_some_of_eligible (isInCombat : Bool) :
    ∀ (queues : List PlayerActionQueue) (q : PlayerActionQueue) (hd : QueuedAction) (tl : List QueuedAction),
      q ∈ queues → q.actions = hd :: tl →
      ActionQueueSet.isActionEligible isInCombat q.isPaused hd = true →
      ∃ r, ActionQueueSet.pickBestReady isInCombat queues = some r
  | [], _, _, _, hmem, _, _ => nomatch hmem
  | q₀ :: rest, q, hd, tl, hmem, hact, helig => by
      cases List.mem_cons.mp hmem with
      | inl heq =>
          subst heq
          unfold ActionQueueSet.pickBestReady
          rw [hact]
          dsimp only
          rw [helig]
          cases htail : ActionQueueSet.pickBestReady isInCombat rest with
          | none => exact ⟨hd, by simp [ActionQueueSet.pickMinIdAction]⟩
          | some r₀ =>
              by_cases hlt : r₀.actionId < hd.actionId
              · exact ⟨r₀, by simp [ActionQueueSet.pickMinIdAction, hlt]⟩
              · exact ⟨hd, by simp [ActionQueueSet.pickMinIdAction, hlt]⟩
      | inr htail =>
          obtain ⟨r₀, hr₀⟩ := pickBestReady_some_of_eligible isInCombat rest q hd tl htail hact helig
          unfold ActionQueueSet.pickBestReady
          rw [hr₀]
          cases hq₀ : q₀.actions with
          | nil => exact ⟨r₀, rfl⟩
          | cons a₀ as₀ =>
              by_cases hel₀ : ActionQueueSet.isActionEligible isInCombat q₀.isPaused a₀ = true
              · simp only [hel₀, ↓reduceIte, ActionQueueSet.pickMinIdAction]
                split
                · exact ⟨r₀, rfl⟩
                · exact ⟨a₀, rfl⟩
              · have hf : ActionQueueSet.isActionEligible isInCombat q₀.isPaused a₀ = false :=
                  Bool.eq_false_iff.mpr hel₀
                simp [hf]

theorem pickBestReady_le_eligible (isInCombat : Bool) :
    ∀ (queues : List PlayerActionQueue) (res : QueuedAction),
      ActionQueueSet.pickBestReady isInCombat queues = some res →
      ∀ q ∈ queues, ∀ hd tl, q.actions = hd :: tl →
        ActionQueueSet.isActionEligible isInCombat q.isPaused hd = true →
        res.actionId ≤ hd.actionId
  | [], _, h, _, hmem, _, _, _, _ => nomatch hmem
  | q₀ :: rest, res, hPick, q, hmem, hd, tl, hact, helig => by
      cases List.mem_cons.mp hmem with
      | inl heq =>
          subst heq
          unfold ActionQueueSet.pickBestReady at hPick
          rw [hact] at hPick
          dsimp only at hPick
          rw [helig] at hPick
          exact pickMinIdAction_left_some hd (ActionQueueSet.pickBestReady isInCombat rest) res hPick
      | inr htail =>
          obtain ⟨r₀, hr₀⟩ := pickBestReady_some_of_eligible isInCombat rest q hd tl htail hact helig
          have hSubLe : r₀.actionId ≤ hd.actionId :=
            pickBestReady_le_eligible isInCombat rest r₀ hr₀ q htail hd tl hact helig
          unfold ActionQueueSet.pickBestReady at hPick
          cases hq₀ : q₀.actions with
          | nil =>
              rw [hq₀] at hPick
              dsimp only at hPick
              rw [hr₀] at hPick
              cases hPick
              exact hSubLe
          | cons a₀ as₀ =>
              rw [hq₀, hr₀] at hPick
              dsimp only at hPick
              by_cases hel₀ : ActionQueueSet.isActionEligible isInCombat q₀.isPaused a₀ = true
              · simp only [hel₀, ↓reduceIte] at hPick
                exact Nat.le_trans (pickMinIdAction_le_right a₀ r₀ res hPick) hSubLe
              · have hf : ActionQueueSet.isActionEligible isInCombat q₀.isPaused a₀ = false :=
                  Bool.eq_false_iff.mpr hel₀
                simp only [hf, Bool.false_eq_true, ↓reduceIte] at hPick
                cases hPick
                exact hSubLe

/-- `ActionQueueSet.getReadyAction` always picks the eligible head with minimum `actionId`
    across all player queues (matching `ActionQueueSet.cs` lines 184-255). -/
theorem actionQueueSet_getReadyAction_is_min_id (qs : ActionQueueSet) (qs' : ActionQueueSet)
    (res : QueuedAction) (hReady : qs.getReadyAction = (qs', some res)) :
    ∀ q ∈ qs'.queues, ∀ hd tl, q.actions = hd :: tl →
      ActionQueueSet.isActionEligible qs'.isInCombat q.isPaused hd = true →
      res.actionId ≤ hd.actionId := by
  unfold ActionQueueSet.getReadyAction at hReady
  have hfst := congrArg Prod.fst hReady
  have hsnd := congrArg Prod.snd hReady
  dsimp only at hfst hsnd
  subst hfst
  exact pickBestReady_le_eligible qs.isInCombat _ res hsnd

/-- Pausing Player 1's head action for a `PlayerChoice` leaves Player 2's queue
    unblocked and selectable by `getReadyAction`. -/
theorem actionQueueSet_pause_blocks_only_owner
    (p1 p2 : PlayerId) (id1 id2 : Nat) (pl1 pl2 : ReplayActionPayload)
    (hAid : id1 ≠ id2) :
    let a1 : QueuedAction :=
      { actionId := id1, ownerId := p1, actionType := .combatPlayPhaseOnly
      , isPlayerDriven := true, isPlayCard := true, state := .waitingForExecution, payload := pl1 }
    let a2 : QueuedAction :=
      { actionId := id2, ownerId := p2, actionType := .combatPlayPhaseOnly
      , isPlayerDriven := true, isPlayCard := true, state := .waitingForExecution, payload := pl2 }
    let qs : ActionQueueSet :=
      { queues :=
          [ { ownerId := p1, actions := [a1], isCancellingCombatActions := false, isPaused := false }
          , { ownerId := p2, actions := [a2], isCancellingCombatActions := false, isPaused := false } ]
      , nextActionId := max id1 id2 + 1
      , isInCombat := true }
    let (qsPaused, pausedOk) := qs.pauseActionForPlayerChoice id1 {}
    pausedOk = true ∧ (qsPaused.getReadyAction).2 = some a2 := by
  have hne21 : id2 ≠ id1 := hAid.symm
  simp [ActionQueueSet.pauseActionForPlayerChoice, ActionQueueSet.takeWaitingResumption,
        ActionQueueSet.getReadyAction, ActionQueueSet.cleanCanceledHead,
        ActionQueueSet.pickBestReady, ActionQueueSet.isActionEligible,
        ActionQueueSet.pickMinIdAction, hne21]

/-- Early `resumeAction` arriving before `pauseActionForPlayerChoice` is buffered in
    `waitingForResumption` and immediately applied upon pausing, assigning `newId = nxt`. -/
theorem actionQueueSet_early_resume_buffered_and_applied
    (p1 : PlayerId) (aid nxt : Nat) (pl : ReplayActionPayload) :
    let act : QueuedAction :=
      { actionId := aid, ownerId := p1, actionType := .combatPlayPhaseOnly
      , isPlayerDriven := true, isPlayCard := true, state := .executing, payload := pl }
    let qs : ActionQueueSet :=
      { queues := [{ ownerId := p1, actions := [act], isCancellingCombatActions := false }]
      , nextActionId := nxt, isInCombat := true }
    let (qs1, newId) := qs.resumeAction aid
    let (qs2, pausedOk) := qs1.pauseActionForPlayerChoice aid {}
    newId = nxt ∧ pausedOk = true ∧ qs2.waitingForResumption = [] ∧
    (qs2.getReadyAction).2 = some { act with actionId := nxt, state := .readyToResumeExecuting } := by
  simp [ActionQueueSet.resumeAction, ActionQueueSet.pauseActionForPlayerChoice,
        ActionQueueSet.takeWaitingResumption, ActionQueueSet.getReadyAction,
        ActionQueueSet.cleanCanceledHead, ActionQueueSet.pickBestReady,
        ActionQueueSet.isActionEligible, ActionQueueSet.pickMinIdAction]

-- ============================================================================
-- 2. Replay Prefix Equivalence & Keyframe Seek Exactness
-- ============================================================================

theorem replayEvents_nil (env : EffectEnv) (st : TimelineState) :
    replayEvents env st [] = st := rfl

theorem replayEvents_append (env : EffectEnv) (st : TimelineState) (e₁ e₂ : List TimelineEvent) :
    replayEvents env st (e₁ ++ e₂) = replayEvents env (replayEvents env st e₁) e₂ := by
  unfold replayEvents
  simp [List.foldl_append]

theorem list_take_split {α : Type} :
    ∀ (j : Nat) (xs : List α) (k : Nat), j ≤ k →
      xs.take k = xs.take j ++ (xs.drop j).take (k - j)
  | 0, xs, k, _ => by simp
  | j + 1, [], k, _ => by simp
  | j + 1, _ :: _, 0, hjk => by omega
  | j + 1, _ :: tl, k + 1, hjk => by
      simp only [List.take_succ_cons, List.drop_succ_cons, List.cons_append]
      congr 1
      simpa [Nat.succ_sub_succ] using list_take_split j tl k (by omega)

/-- Every keyframe stores the exact state produced by replaying from `initialState`
    through its recorded prefix `events.take kf.eventIndex`, along with its exact
    64-bit FNV-1a checksum. -/
def ValidKeyframes (env : EffectEnv) (archive : TimelineArchive) : Prop :=
  ∀ kf ∈ archive.keyframes,
    kf.eventIndex ≤ archive.events.length ∧
    kf.state = replayEvents env archive.initialState (archive.events.take kf.eventIndex) ∧
    kf.checksum = computeStateChecksum kf.state

theorem buildKeyframesLoop_inv (env : EffectEnv) (init : TimelineState) (stride : Nat) :
    ∀ (rem pref : List TimelineEvent) (accKfs : List Keyframe),
      (∀ kf ∈ accKfs,
        kf.eventIndex ≤ pref.length ∧
        kf.state = replayEvents env init ((pref ++ rem).take kf.eventIndex) ∧
        kf.checksum = computeStateChecksum kf.state) →
      ∀ kf ∈ buildKeyframesLoop env stride pref.length (replayEvents env init pref) rem accKfs,
        kf.eventIndex ≤ (pref ++ rem).length ∧
        kf.state = replayEvents env init ((pref ++ rem).take kf.eventIndex) ∧
        kf.checksum = computeStateChecksum kf.state
  | [], pref, accKfs, hAcc => by
      simpa [buildKeyframesLoop] using hAcc
  | ev :: rest, pref, accKfs, hAcc => by
      have hAssoc : pref ++ ev :: rest = (pref ++ [ev]) ++ rest := by
        simp [List.append_assoc]
      have hNextState :
          replayStep env (replayEvents env init pref) ev =
            replayEvents env init (pref ++ [ev]) := by
        rw [replayEvents_append]
        rfl
      have hPrevInv :
          ∀ kf ∈ accKfs,
            kf.eventIndex ≤ (pref ++ [ev]).length ∧
            kf.state = replayEvents env init (((pref ++ [ev]) ++ rest).take kf.eventIndex) ∧
            kf.checksum = computeStateChecksum kf.state := by
        intro kf hmem
        have h1 := hAcc kf hmem
        refine ⟨by simp; omega, ?_, h1.2.2⟩
        rw [← hAssoc]
        exact h1.2.1
      unfold buildKeyframesLoop
      dsimp only
      split
      · have hNewInv :
            ∀ kf ∈ accKfs ++
                [{ eventIndex := pref.length + 1
                 , state := replayStep env (replayEvents env init pref) ev
                 , checksum := computeStateChecksum (replayStep env (replayEvents env init pref) ev) }],
              kf.eventIndex ≤ (pref ++ [ev]).length ∧
              kf.state = replayEvents env init (((pref ++ [ev]) ++ rest).take kf.eventIndex) ∧
              kf.checksum = computeStateChecksum kf.state := by
          intro kf hmem
          cases List.mem_append.mp hmem with
          | inl hOld => exact hPrevInv kf hOld
          | inr hNew =>
              simp only [List.mem_singleton] at hNew
              subst hNew
              dsimp only
              refine ⟨by simp, ?_, rfl⟩
              have hLen : (pref ++ [ev]).length = pref.length + 1 := by simp
              have hTake : ((pref ++ [ev]) ++ rest).take (pref.length + 1) = pref ++ [ev] := by
                rw [← hLen]
                exact List.take_left
              rw [hTake]
              exact hNextState
        have hSubEq : (pref ++ [ev]).length = pref.length + 1 := by simp
        have hSub :=
          buildKeyframesLoop_inv env init stride rest (pref ++ [ev])
            (accKfs ++ [{ eventIndex := pref.length + 1
                        , state := replayStep env (replayEvents env init pref) ev
                        , checksum := computeStateChecksum (replayStep env (replayEvents env init pref) ev) }])
            hNewInv
        rw [hSubEq, ← hNextState] at hSub
        intro kf hmem
        have hk := hSub kf hmem
        rw [hAssoc]
        exact hk
      · have hSubEq : (pref ++ [ev]).length = pref.length + 1 := by simp
        have hSub :=
          buildKeyframesLoop_inv env init stride rest (pref ++ [ev]) accKfs hPrevInv
        rw [hSubEq, ← hNextState] at hSub
        intro kf hmem
        have hk := hSub kf hmem
        rw [hAssoc]
        exact hk

/-- Any archive created by `buildArchive` unconditionally satisfies `ValidKeyframes`. -/
theorem buildArchive_validKeyframes (env : EffectEnv) (init : TimelineState)
    (evs : List TimelineEvent) (stride : Nat) (viewer : PlayerId) :
    ValidKeyframes env (buildArchive env init evs stride viewer) := by
  unfold ValidKeyframes buildArchive
  dsimp only
  have hBase :
      ∀ kf : Keyframe, kf ∈ [{ eventIndex := 0, state := init, checksum := computeStateChecksum init }] →
        kf.eventIndex ≤ ([] : List TimelineEvent).length ∧
        kf.state = replayEvents env init (([] ++ evs).take kf.eventIndex) ∧
        kf.checksum = computeStateChecksum kf.state := by
    intro kf hmem
    simp only [List.mem_singleton] at hmem
    subst hmem
    simp [replayEvents]
  have hRes := buildKeyframesLoop_inv env init (max 1 stride) evs []
    [{ eventIndex := 0, state := init, checksum := computeStateChecksum init }] hBase
  simpa [replayEvents] using hRes

theorem foldl_selectKeyframeStep_spec (targetIdx : Nat) (P : Keyframe → Prop) :
    ∀ (kfs : List Keyframe) (best : Option Keyframe),
      (∀ kf ∈ kfs, P kf) →
      (∀ b, best = some b → P b ∧ b.eventIndex ≤ targetIdx) →
      ∀ kf, kfs.foldl (selectKeyframeStep targetIdx) best = some kf →
        P kf ∧ kf.eventIndex ≤ targetIdx
  | [], best, _, hBest, kf, hFold => by
      simp only [List.foldl_nil] at hFold
      exact hBest kf hFold
  | x :: xs, best, hAll, hBest, kf, hFold => by
      simp only [List.foldl_cons] at hFold
      refine foldl_selectKeyframeStep_spec targetIdx P xs (selectKeyframeStep targetIdx best x)
        (fun y hy => hAll y (List.mem_cons_of_mem x hy)) ?_ kf hFold
      intro b hb
      unfold selectKeyframeStep at hb
      split at hb
      · rename_i hle
        cases best with
        | none =>
            cases hb
            exact ⟨hAll x (List.mem_cons_self ..), hle⟩
        | some prev =>
            dsimp only at hb
            split at hb
            · cases hb
              exact ⟨hAll x (List.mem_cons_self ..), hle⟩
            · cases hb
              exact hBest b rfl
      · exact hBest b hb

/-- Core correctness guarantee for timeline scrubbing / random access:
    seeking to any step `k` via keyframes yields the exact same state as replaying
    from the very start (`0 .. k`). -/
theorem keyframe_seek_exact_equivalence (env : EffectEnv) (archive : TimelineArchive)
    (hValid : ValidKeyframes env archive) (k : Nat) :
    seek env archive k = replayEvents env archive.initialState (archive.events.take k) := by
  unfold seek findNearestKeyframe
  cases hNearest : archive.keyframes.foldl (selectKeyframeStep k) none with
  | none => rfl
  | some kf =>
      have hSpec := foldl_selectKeyframeStep_spec k (fun y => y ∈ archive.keyframes)
        archive.keyframes none (fun y hy => hy) (fun _ h => nomatch h) kf hNearest
      have hV := hValid kf hSpec.1
      have hKfState : kf.state = replayEvents env archive.initialState (archive.events.take kf.eventIndex) :=
        hV.2.1
      have hKfLeK : kf.eventIndex ≤ k := hSpec.2
      dsimp only
      rw [hKfState, ← replayEvents_append, ← list_take_split kf.eventIndex archive.events k hKfLeK]

/-- Under valid keyframes, forking an archive at `branchIdx` and replaying `altEvents`
    yields the exact same state as replaying `events.take branchIdx ++ altEvents` from `0`. -/
theorem forkTimeline_exact_equivalence (env : EffectEnv) (archive : TimelineArchive)
    (hValid : ValidKeyframes env archive) (branchIdx : Nat) (altEvents : List TimelineEvent) :
    forkTimeline env archive branchIdx altEvents =
      replayEvents env archive.initialState (archive.events.take branchIdx ++ altEvents) := by
  unfold forkTimeline
  rw [keyframe_seek_exact_equivalence env archive hValid branchIdx, replayEvents_append]

/-- Switching the player perspective (`viewerPlayerId`) does not alter any shared state or checksum. -/
theorem viewer_switch_preserves_seek_and_checksum (env : EffectEnv) (archive : TimelineArchive)
    (v : PlayerId) (k : Nat) :
    seek env (switchViewer archive v) k = seek env archive k ∧
    computeStateChecksum (seek env (switchViewer archive v) k) =
      computeStateChecksum (seek env archive k) :=
  ⟨rfl, rfl⟩

-- ============================================================================
-- 3. TraceCodec Lossless Roundtrip & Checksum Audit Soundness
-- ============================================================================

theorem decodeCombatSide_encodeCombatSide (s : CombatSide) :
    decodeCombatSide (encodeCombatSide s) = .ok s := by
  cases s <;> rfl

theorem decodeRelicRarity_encodeRelicRarity (r : RelicRarity) :
    decodeRelicRarity (encodeRelicRarity r) = .ok r := by
  cases r <;> rfl

theorem decodeRoomType_encodeRoomType (r : RoomType) :
    decodeRoomType (encodeRoomType r) = .ok r := by
  cases r <;> rfl

theorem decodeMapPointType_encodeMapPointType (p : MapPointType) :
    decodeMapPointType (encodeMapPointType p) = .ok p := by
  cases p <;> rfl

theorem decodeCombatReplayEventType_encodeCombatReplayEventType (t : CombatReplayEventType) :
    decodeCombatReplayEventType (encodeCombatReplayEventType t) = .ok t := by
  cases t <;> rfl

theorem decodeChoiceResult_encodeChoiceResult (cr : ChoiceResult) :
    decodeChoiceResult (encodeChoiceResult cr) = .ok cr := by
  cases cr <;> rfl

theorem decodeActionPayload_encodeActionPayload (pl : ReplayActionPayload) :
    decodeActionPayload (encodeActionPayload pl) = .ok pl := by
  cases pl <;> simp [encodeActionPayload, decodeActionPayload, encodeModelId, decodeModelId]

theorem decodeCombatReplayEvent_encodeCombatReplayEvent (ce : CombatReplayEvent) :
    decodeCombatReplayEvent (encodeCombatReplayEvent ce) = .ok ce := by
  cases ce with
  | mk et pid pl hid aid cid cr =>
      unfold encodeCombatReplayEvent decodeCombatReplayEvent
      simp only [decodeCombatReplayEventType_encodeCombatReplayEventType]
      cases pl <;> cases cr <;>
        simp [Option.map, decodeActionPayload_encodeActionPayload, decodeChoiceResult_encodeChoiceResult] <;>
        rfl

theorem decodeOutOfCombatSync_encodeOutOfCombatSync (se : OutOfCombatSyncEvent) :
    decodeOutOfCombatSync (encodeOutOfCombatSync se) = .ok se := by
  cases se with
  | mapMove row col pt rt =>
      simp [encodeOutOfCombatSync, decodeOutOfCombatSync,
        decodeMapPointType_encodeMapPointType, decodeRoomType_encodeRoomType]
      rfl
  | merchantBuy cardOpt cost =>
      cases cardOpt <;>
        simp [encodeOutOfCombatSync, decodeOutOfCombatSync, encodeModelId, decodeModelId]
  | rewardPick cardOpt gain =>
      cases cardOpt <;>
        simp [encodeOutOfCombatSync, decodeOutOfCombatSync, encodeModelId, decodeModelId]
  | treasureRelicPick rid rar =>
      cases rid
      simp [encodeOutOfCombatSync, decodeOutOfCombatSync, encodeModelId, decodeModelId,
        decodeRelicRarity_encodeRelicRarity]
      rfl
  | _ => rfl

private theorem list_map_idPair_roundtrip (xs : List (Nat × Int)) :
    xs.map (fun p => (p.1, p.2)) = xs := by
  induction xs with
  | nil => rfl
  | cons hd tl ih => simp [ih]

private theorem list_map_powerDelta_roundtrip (xs : List (CreatureId × ModelId × Int)) :
    xs.map (fun p => (p.1, ({ category := p.2.1.category, entry := p.2.1.entry } : ModelId), p.2.2)) = xs := by
  induction xs with
  | nil => rfl
  | cons hd tl ih =>
      rcases hd with ⟨cid, mid, amt⟩
      cases mid
      simp [ih]

theorem decodeOpaqueDelta_encodeOpaqueDelta (d : OpaqueStateDelta) :
    decodeOpaqueDelta (encodeOpaqueDelta d) = .ok d := by
  cases d with
  | mk lbl hp blk pow eng strs =>
      simp only [encodeOpaqueDelta, decodeOpaqueDelta, List.map_map]
      simp [Function.comp_def, list_map_idPair_roundtrip, list_map_powerDelta_roundtrip]

theorem decodeTimelineEvent_encodeTimelineEvent (ev : TimelineEvent) :
    decodeTimelineEvent (encodeTimelineEvent ev) = .ok ev := by
  cases ev with
  | mk seq act fl rn ap kind =>
      cases kind with
      | combat ce =>
          simp [encodeTimelineEvent, decodeTimelineEvent, decodeCombatReplayEvent_encodeCombatReplayEvent]
          rfl
      | pauseActionForChoice aid opts =>
          cases opts
          rfl
      | endRoundAndRunEnemies =>
          rfl
      | runSync rEv =>
          simp [encodeTimelineEvent, decodeTimelineEvent, decodeOutOfCombatSync_encodeOutOfCombatSync]
          rfl
      | opaqueStep d =>
          simp [encodeTimelineEvent, decodeTimelineEvent, decodeOpaqueDelta_encodeOpaqueDelta]
          rfl

theorem decodeArchiveBundle_rejects_bad_version (env : EffectEnv) (b : WireTraceBundle)
    (hBad : b.schemaVersion ≠ traceSchemaVersion) :
    (decodeArchiveBundle env b).isOk = false := by
  unfold decodeArchiveBundle
  have hNe : (b.schemaVersion != traceSchemaVersion) = true := bne_iff_ne.mpr hBad
  simp [hNe, Except.isOk, Except.toBool]

private theorem filterMap_checksum_eq_nil (env : EffectEnv) (archive : TimelineArchive)
    (entries : List WireChecksumEntry)
    (hMatch : ∀ ent ∈ entries,
      uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex)) = ent.checksum) :
    entries.filterMap (fun ent =>
      let act := uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex))
      if act == ent.checksum then none
      else some ({ eventIndex := ent.eventIndex, expected := ent.checksum, actual := act } : ChecksumMismatch)) = [] := by
  induction entries with
  | nil => rfl
  | cons hd tl ih =>
      have hHd := hMatch hd (List.mem_cons_self ..)
      have hTl : ∀ ent ∈ tl,
          uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex)) = ent.checksum :=
        fun ent hmem => hMatch ent (List.mem_cons_of_mem hd hmem)
      simp only [List.filterMap_cons, hHd, beq_self_eq_true, ↓reduceIte]
      exact ih hTl

/-- If an archive satisfies `ValidKeyframes`, auditing its own serialized keyframe
    checksums via `verifyTraceChecksums` unconditionally succeeds (`allMatched = true`). -/
theorem verifyTraceChecksums_of_validKeyframes (env : EffectEnv) (archive : TimelineArchive)
    (hValid : ValidKeyframes env archive) :
    (verifyTraceChecksums env archive
      (archive.keyframes.map fun kf =>
        { eventIndex := kf.eventIndex, checksum := uInt64ToStr kf.checksum })).allMatched = true := by
  unfold verifyTraceChecksums
  dsimp only
  have hMatch :
      ∀ ent ∈ (archive.keyframes.map fun kf =>
          ({ eventIndex := kf.eventIndex, checksum := uInt64ToStr kf.checksum } : WireChecksumEntry)),
        uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex)) = ent.checksum := by
    intro ent hmem
    rcases List.mem_map.mp hmem with ⟨kf, hkfMem, hkfEq⟩
    subst hkfEq
    have hV := hValid kf hkfMem
    have hSeek := keyframe_seek_exact_equivalence env archive hValid kf.eventIndex
    rw [hSeek, ← hV.2.1, ← hV.2.2]
  rw [filterMap_checksum_eq_nil env archive _ hMatch]
  rfl

theorem pendingCardChoice_automatic_never_accepts_answer (p : PendingCardChoice)
    (cs : CombatState) (pid : PlayerId) (id : Nat) (answer : ChoiceResult) (h : p.automatic = true) :
    p.accepts cs pid id answer = false := by
  simp [PendingCardChoice.accepts, h]

theorem pendingCardChoice_rejects_above_maximum (p : PendingCardChoice)
    (cs : CombatState) (pid : PlayerId) (id : Nat) (cards : List CardInstanceId) (h : p.maximum < cards.length) :
    p.accepts cs pid id (.cards cards) = false := by
  unfold PendingCardChoice.accepts
  cases p.action <;> simp [Nat.not_le.mpr h]

theorem pendingCardChoice_chooseOffered_never_automatic (p : PendingCardChoice)
    (offered : List CardInstance) (canSkip free : Bool)
    (h : p.action = .chooseOfferedCard offered canSkip free) :
    p.automatic = false := by
  simp [PendingCardChoice.automatic, h]

theorem pendingCardChoice_chooseOffered_rejects_skip_when_mandatory (p : PendingCardChoice)
    (cs : CombatState) (pid : PlayerId) (id : Nat) (offered : List CardInstance) (free : Bool)
    (h : p.action = .chooseOfferedCard offered false free) :
    p.accepts cs pid id .skipped = false := by
  simp [PendingCardChoice.accepts, h]

theorem powerChoice_accepts_exactly_in_range (p : PendingCardChoice) (cs : CombatState)
    (offers : List (CardInstance × PowerInstance × Nat)) (h : p.action = .choosePower offers) (idx : Nat) :
    p.accepts cs p.chooser p.choiceId (.index idx) = true ↔ idx < offers.length := by
  simp [PendingCardChoice.accepts, PendingCardChoice.automatic, h]

theorem powerChoice_rejects_pile_and_skip (p : PendingCardChoice) (cs : CombatState)
    (offers : List (CardInstance × PowerInstance × Nat)) (h : p.action = .choosePower offers)
    (ids : List CardInstanceId) :
    p.accepts cs p.chooser p.choiceId (.cards ids) = false ∧
    p.accepts cs p.chooser p.choiceId .skipped = false := by
  simp [PendingCardChoice.accepts, h]

theorem pendingCardChoice_rejects_wrong_chooser (p : PendingCardChoice)
    (cs : CombatState) (pid : PlayerId) (id : Nat) (answer : ChoiceResult) (h : pid ≠ p.chooser) :
    p.accepts cs pid id answer = false := by
  simp [PendingCardChoice.accepts, h]

theorem resolvePotionTarget_rejects_dead_player (cs : CombatState) (owner id : CreatureId)
    (target : Creature) (hTarget : cs.findCreature id = some target) (hDead : target.isAlive = false) :
    resolvePotionTarget cs owner .anyPlayer (some id) = none := by
  simp [resolvePotionTarget, hTarget, hDead]

theorem unmodeled_potion_rejected_without_consumption (env : EffectEnv) (cs : CombatState)
    (pid : PlayerId) (p : Player) (slot : Nat) (pot : PotionInstance) (target : Option CreatureId)
    (hp : cs.findPlayer pid = some p) (hs : p.potions[slot]? = some (some pot))
    (hu : env.potionEffect pot.modelId = none) :
    (execUsePotionResumable env cs pid slot target).combat = cs ∧
    (execUsePotionHeadless env cs pid slot target).isOk = false := by
  simp [execUsePotionHeadless, execUsePotionResumable, hp, hs, hu, HeadlessCardResult.requireComplete,
    Except.isOk, Except.toBool]

theorem execUsePotionResumable_rejects_automatic (env : EffectEnv) (cs : CombatState)
    (pid : PlayerId) (p : Player) (slot : Nat) (pot : PotionInstance) (prog : PotionProgram)
    (target : Option CreatureId) (hp : cs.findPlayer pid = some p)
    (hs : p.potions[slot]? = some (some pot)) (he : env.potionEffect pot.modelId = some prog)
    (hAuto : prog.usage = PotionUsage.automatic) :
    let res := execUsePotionResumable env cs pid slot target
    res.accepted = false ∧ res.combat = cs := by
  simp [execUsePotionResumable, hp, hs, he, hAuto]

/-- Success preserves the entire receipt and rules out even a remote branch
    left over after the owner completed its own queue. -/
theorem requireComplete_ok_iff (r out : HeadlessCardResult) :
    r.requireComplete = .ok out ↔
      r.accepted = true ∧ r.error = none ∧ r.pending = none ∧ r.branches = [] ∧ r = out := by
  cases he : r.error <;> cases hp : r.pending <;> cases hb : r.branches <;>
    simp [HeadlessCardResult.requireComplete, he, hp, hb]
  split <;> simp [*]

theorem requireComplete_reports_chooser (r : HeadlessCardResult) (p : PendingCardChoice)
    (clean : r.error = none) (waiting : r.pending = some p ∨ r.pending = none ∧ r.branches.head? = some p) :
    r.requireComplete = .error s!"missing card choice for player {p.chooser}, choice {p.choiceId}" := by
  rcases waiting with first | ⟨idle, branch⟩
  · simp [HeadlessCardResult.requireComplete, clean, first]
  · cases hb : r.branches <;> simp [hb] at branch
    subst p
    simp [HeadlessCardResult.requireComplete, clean, idle, hb]

theorem fairyInABottle_shouldDie_false_for_owner (cs : CombatState) (ctx : ListenerCtx) (creature : Creature)
    (hOwner : ctx.ownerId = some creature.id) :
    (vanillaBehaviorRegistry cs (ModelId.mkPotion "FAIRY_IN_A_BOTTLE")).shouldDie ctx creature = false := by
  simp [vanillaBehaviorRegistry, ModelId.mkPotion, ModelCategory.slug, lookupPotionHookBehavior,
    potionHookEntries, fairyInABottleBehavior, hOwner]

theorem teamPlayerRecipient_excludes_caster (caster : PlayerId) (c : Creature)
    (h : c.playerId = some caster) : teamPlayerRecipient false caster c = none := by
  simp [teamPlayerRecipient, h] <;> split <;> rfl

/-- The power batch freezes only living player creatures, not all living allies. -/
theorem livingTeammatePlayers_snapshot (cs : CombatState) (actor : CreatureId) (caster : Creature)
    (found : cs.findCreature actor = some caster) (id : CreatureId) :
    id ∈ (resolveEffectTargets cs actor none .livingTeammatePlayers).1 ↔
      ∃ c ∈ cs.getTeammatesOf caster.side, c.isAlive = true ∧ c.isPlayer = true ∧ c.id = id := by
  simp only [resolveEffectTargets, found, Option.elim_some, List.mem_filterMap]
  constructor
  · rintro ⟨c, member, selected⟩
    split at selected
    · next eligible =>
        have both : c.isAlive = true ∧ c.isPlayer = true := by simpa using eligible
        exact ⟨c, member, both.1, both.2, Option.some.inj selected⟩
    · contradiction
  · rintro ⟨c, member, alive, player, rfl⟩
    exact ⟨c, member, by simp [alive, player]⟩

/-- The wire card preserves the two Replay fields independently of the
    once-per-combat enchantment latch. Turn cleanup drops only the temporary count. -/
theorem replay_card_wire_preserves_glam_latch :
    let card : CardInstance :=
      { instanceId := 17, modelId := ModelId.mkCard "STRIKE_IRONCLAD", ownerId := 1, cardType := .attack
      , rarity := .basic, targetType := .anyEnemy, energyCost := CardEnergyCost.mkCanonical 1
      , baseReplayCount := 2, extraReplayThisTurn := 1
      , enchantment := some { modelId := ModelId.mkEnchantment "GLAM", disabled := true } }
    let decoded := (decodeCard (encodeCard card)).toOption
    decoded.map (·.enchantedReplayCount) = some 3 ∧
    decoded.map (CardInstance.enchantedReplayCount ∘ CardInstance.endOfTurnCleanup) = some 2 ∧
    decoded.map (fun c =>
      CardInstance.enchantedReplayCount { c with enchantment := c.enchantment.map (fun e => { e with disabled := false }) }) =
      some 4 := by
  decide

private def agedCurse (id age : Nat) : CardInstance :=
  { instanceId := id, modelId := ModelId.mkCard "GUILTY", ownerId := 1, cardType := .curse
  , rarity := .curse, targetType := .none, energyCost := CardEnergyCost.mkCanonical (-1)
  , keywords := [.unplayable], internalData := InternalData.empty.setNatNonZero InternalKey.guiltyCombats age }

set_option maxRecDepth 4096 in
/-- All reachable ages before the fifth combat retain the same remaining duration. -/
theorem guilty_wire_preserves_lifetime :
    ∀ i : Fin 5, ((decodeCard (encodeCard (agedCurse 2 i.val))).toOption.map fun c =>
      5 - c.internalData.getNatD InternalKey.guiltyCombats) = some (5 - i.val) := by
  decide

set_option maxRecDepth 4096 in
/-- The dynamic base value, not discard chronology or instance ID, breaks this tie.
    Sorting the two copies must give identical inputs to any child shuffle stream. -/
theorem guilty_shuffle_independent_of_discard_order (rng : Rng) :
    stableShuffleCards [agedCurse 2 0, agedCurse 10 2] rng =
      stableShuffleCards [agedCurse 10 2, agedCurse 2 0] rng := by
  unfold stableShuffleCards
  apply congrArg (fun cards => Rng.unstableShuffle cards rng)
  decide +kernel

/-- Selection samples do not advance targeting or the independent cost RNG. -/
theorem sample_combat_card_isolates_rngs (state : CombatState) (card : CardInstance) (rng : Rng) :
    let state := { state with combatCardSelectionRng := some rng }
    let result := (Sts2Model.Command.sampleCombatCard state [card]).toOption.map Prod.fst
    result.map (·.rng) = some state.rng ∧
    result.map (·.combatEnergyCostsRng) = some state.combatEnergyCostsRng ∧
    result.bind (fun s => s.combatCardSelectionRng.map (·.counter)) = some (rng.counter + 1) := by
  exact ⟨rfl, rfl, rfl⟩

theorem ownFinishedThisTurn_ignores_other_player (cs : CombatState) (player : PlayerId)
    (play : CardPlay) (card : CardInstance) (wasEthereal : Bool) (kind : Option CardType)
    (h : player ≠ play.playerId) :
    HistoryCount.eval (cs.recordCardPlayFinished play card wasEthereal) (some player) (.ownFinishedThisTurn kind) =
      HistoryCount.eval cs (some player) (.ownFinishedThisTurn kind) := by
  simp [HistoryCount.eval, CombatState.recordCardPlayFinished, CombatState.recordHistory, h,
    CombatState.matchesTurnStamp, CombatState.findPlayer]

/-- The owner's history increments exactly when the completion event says Ethereal. -/
theorem etherealFinishes_agree_with_event (cs : CombatState) (reg : BehaviorRegistry)
    (play : CardPlay) (source : CardInstance) (subs : List (ModId × ModelId)) :
    let (next, wasEthereal) := finishCardSegment cs reg play source subs
    HistoryCount.eval next (some play.playerId) .ownEtherealFinishes =
      HistoryCount.eval cs (some play.playerId) .ownEtherealFinishes + (if wasEthereal then 1 else 0) := by
  cases h : cardHasKeywordInCombat cs reg (cs.cardAtPlayFinish play source) .ethereal subs <;>
    simp [finishCardSegment, HistoryCount.eval, CombatState.recordCardPlayFinished, CombatState.recordHistory, h]

theorem etherealFinishes_ignore_other_player (cs : CombatState) (reg : BehaviorRegistry)
    (play : CardPlay) (source : CardInstance) (subs : List (ModId × ModelId))
    (player : PlayerId) (other : player ≠ play.playerId) :
    HistoryCount.eval (finishCardSegment cs reg play source subs).1 (some player) .ownEtherealFinishes =
      HistoryCount.eval cs (some player) .ownEtherealFinishes := by
  simp [finishCardSegment, HistoryCount.eval, CombatState.recordCardPlayFinished, CombatState.recordHistory, other]

theorem ostyAttackCount_ignores_other_attacker (cs : CombatState) (pid : PlayerId)
    (osty : Creature) (attacker : CreatureId) (turn : CombatTurnStamp)
    (found : findOsty cs pid = some osty) (other : attacker ≠ osty.id) :
    HistoryCount.eval (cs.recordHistory (.creatureAttacked turn attacker)) (some pid) .ostyAttacksThisTurn =
      HistoryCount.eval cs (some pid) .ostyAttacksThisTurn := by
  simp only [findOsty] at found
  simp [HistoryCount.eval, CombatState.recordHistory, findOsty, found, CombatState.matchesTurnStamp,
    CombatState.findPlayer, other]

theorem ownCardExhausted_ignores_other_actor (cs : CombatState) (actor owner : CreatureId)
    (turn : CombatTurnStamp) (cid : CardInstanceId) (other : actor ≠ owner) :
    TurnOccurrence.eval (cs.recordHistory (.cardExhausted turn owner cid)) actor .ownCardExhausted =
      TurnOccurrence.eval cs actor .ownCardExhausted := by
  have noMatch : (actor == owner) = false := beq_eq_false_iff_ne.mpr other
  simp [TurnOccurrence.eval, CombatState.recordHistory, CombatState.matchesTurnStamp, CombatState.findPlayer, noMatch]

theorem ownHpLoss_ignores_other_receiver (cs : CombatState) (actor : CreatureId)
    (turn : CombatTurnStamp) (dealer : Option CreatureId) (result : DamageResult)
    (other : result.receiverId ≠ actor) :
    TurnOccurrence.eval (cs.recordHistory (.damageDealt turn dealer result)) actor .ownHpLoss =
      TurnOccurrence.eval cs actor .ownHpLoss := by
  have noMatch : (result.receiverId == actor) = false := beq_eq_false_iff_ne.mpr other
  simp [TurnOccurrence.eval, CombatState.recordHistory, CombatState.matchesTurnStamp, CombatState.findPlayer, noMatch]

theorem countPoweredHits_ignores_different_receiver (cs : CombatState) (turn : CombatTurnStamp)
    (target dealer : CreatureId) (result : DamageResult) (dealerMatches : CreatureId → Bool)
    (other : result.receiverId ≠ target) :
    countPoweredHits (cs.recordHistory (.damageDealt turn (some dealer) result)) target dealerMatches =
      countPoweredHits cs target dealerMatches := by
  have mismatch : (result.receiverId == target) = false := beq_eq_false_iff_ne.mpr other
  simp [countPoweredHits, CombatState.recordHistory, mismatch] <;> rfl

end Sts2Proofs
