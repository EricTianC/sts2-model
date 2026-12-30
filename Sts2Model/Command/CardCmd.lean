/-
  Card pile movement, drawing, shuffling, resource spending, CanPlay validation,
  deck-to-combat cloning, and card play resolution.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/CardCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/CardPileCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models/CardModel.cs` (`CanPlay`, `SpendResources`, `OnPlayWrapper`)
-/
import Sts2Model.Core.Rng
import Sts2Model.Model.State
import Sts2Model.Hook.Pipeline
import Sts2Model.Command.HookEffects
import Sts2Model.Command.PowerCmd

namespace Sts2Model.Command

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

/-- Final placement of an existing instance, including a change of owner. -/
private def placeCombatCard (cs : CombatState) (player : Player) (pcs : PlayerCombatState)
    (card : CardInstance) (pile : PileType) (pos : CardPilePosition) : CombatState :=
  let (next, updated) :=
    if !pile.isCombatPile then (cs, pcs)
    else
      let dest := combatPileDestination pcs pile
      let (state, addition) := resolvePileAddition cs pcs dest card pos
      (state, addToCombatPile state player pcs dest addition)
  next.updatePlayer player.playerId fun p => { p with combatState := some updated }

private def insertNewCombatCard (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (pile : PileType) (pos : CardPilePosition)
    (modSubscribers : List (ModId × ModelId)) : Option CombatState := Id.run do
  if cs.isEnding || !cs.isInProgress || isCombatEnding cs reg modSubscribers then return none
  let some player := cs.findPlayer card.ownerId | return none
  let some pcs := player.combatState | return none
  if !(cs.findCreature player.creatureId).any Creature.isAlive then return none
  let dest := combatPileDestination pcs pile
  let (state, addition) := resolvePileAddition cs pcs dest card pos
  return some (enterCombatPile state player.playerId dest addition)

/-- Copy a mutable combat card before the source's post-play cleanup.
    `CardModel.CreateClone` clears `DeckVersion` and `ExhaustOnNextPlay`. -/
def allocCombatCardClone (cs : CombatState) (card : CardInstance)
    (cost : Option Int := none) : CardInstance × CombatState :=
  let (instanceId, state) := cs.allocInstanceId
  let energyCost := cost.elim card.energyCost fun c => card.energyCost.setThisCombat c
  ({ card with instanceId, deckVersionId := none, energyCost, exhaustOnNextPlay := false }, state)

/-- `CardModel.CreateDupe`: clone for `newOwner`, mark as dupe, and strip `Exhaust`. -/
def allocCombatCardDupe (cs : CombatState) (card : CardInstance)
    (newOwner : PlayerId) : CardInstance × CombatState :=
  let (clone, allocated) := allocCombatCardClone cs card
  let dupe := ({ clone with ownerId := newOwner, isDupe := true }).removeKeyword .exhaust
  (dupe, allocated)

private def dispatchCardEnteredCombat (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (card : CardInstance) (subs : List (ModId × ModelId)) (isClone : Bool := false) : CombatState :=
  runSnapshotHooks (snapshotCombatListeners cs subs) cs fun current ref =>
    let current := if isClone then current else swordSageCardEntered current ref card
    let reg := behaviorReg current
    executeHookEffectsWith none current reg
      ((reg ref.modelId).afterCardEnteredCombat (resolveListenerCtx current ref) current card isClone)
      subs

/-- `CardPileCmd.cs:305–310`: a failed Add still leaves its generation history.
    A transform instead enters at the old index *before* recording the event. -/
private def enterGeneratedCard (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (card : CardInstance) (creator : Option PlayerId) (pile : PileType)
    (pos : CardPilePosition) (subs : List (ModId × ModelId)) (isClone : Bool) : CombatState :=
  if !pile.isCombatPile then { cs with deathEffectError := some "cannot generate into a non-combat pile" }
  else
    let recorded := cs.recordHistory (.cardGenerated cs.roundNumber cs.currentSide card.modelId creator)
    match insertNewCombatCard recorded (behaviorReg recorded) card pile pos subs with
    | none => recorded
    | some inserted => dispatchCardEnteredCombat behaviorReg inserted card subs isClone

/-- `Hook.cs:41–65,302–309`: check the combat gate once per notification, including
    after a transform (`CardCmd.cs:547–553`). Recheck membership, not the gate, per listener. -/
private def dispatchCardGenerated (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (card : CardInstance) (creator : Option PlayerId) (subs : List (ModId × ModelId)) : CombatState :=
  notify cs card creator fun state step =>
    -- Each nested batch holds a distinct power's guard until its last card returns.
    -- Count these possible guards only on re-entry, never on an ordinary notification.
    guarded (state.allCreatures.foldl (fun n c => n + c.powers.length) 0) state step
where
  notify (state : CombatState) (generated : CardInstance) (source : Option PlayerId)
      (runStep : CombatState → CardGeneratedPileStep → CombatState) : CombatState :=
    if state.isEnding || !state.isInProgress || state.deathEffectError.isSome ||
        isCombatEnding state (behaviorReg state) subs then state
    else runSnapshotHooks (snapshotCombatListeners state subs) state fun current ref =>
      let reg := behaviorReg current
      let hook := reg ref.modelId
      let effects := hook.afterCardGenerated (resolveListenerCtx current ref) generated (source.bind current.findPlayer)
      let next := executeHookEffectsWith none current reg effects subs
      let steps := hook.afterCardGeneratedPile (resolveListenerCtx next ref) next generated (source.bind next.findPlayer)
      steps.foldl runStep next
  guarded : Nat → CombatState → CardGeneratedPileStep → CombatState
    | 0, state, _ => { state with deathEffectError := some "card generation exceeded available power guards" }
    | remaining + 1, state, .generateGuarded oid iid key recipient entry pile pos count source => Id.run do
        let flagged := state.patchPowerData oid iid [(key, some (.bool true))]
        let some make := (behaviorReg flagged (ModelId.mkCard entry)).instantiateCard
          | return { state with deathEffectError := some s!"unknown generated card: {entry}" }
        -- SoulboundPower.cs:37–42 / Soul.cs:45–52: reserve the entire batch before
        -- its first callback can allocate another instance, then enter in order.
        let first := flagged.nextInstanceId
        let mut added := { flagged with nextInstanceId := first + count }
        if added.isInProgress then
          for i in [:count] do
            let child := make recipient (first + i)
            let entered := enterGeneratedCard behaviorReg added child source pile pos subs false
            added := notify entered child source (guarded remaining)
            if added.deathEffectError.isSome then break
        return added.patchPowerData oid iid [(key, none)]

/-- Finish one already allocated instance. The caller tests `IsInProgress` once
    for the batch, not `IsEnding` (`CardPileCmd.cs:280–312`). -/
def finishGeneratedCard (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (card : CardInstance) (creator : Option PlayerId) (pile : PileType)
    (pos : CardPilePosition) (modSubscribers : List (ModId × ModelId) := [])
    (isClone : Bool := false) : CombatState :=
  let entered := enterGeneratedCard behaviorReg cs card creator pile pos modSubscribers isClone
  dispatchCardGenerated behaviorReg entered card creator modSubscribers

/-- `CardFactory.cs:120–152`: distinct draws use one shuffle; draws with replacement
    use one NextItem each. Materialize the whole batch before the combat progress gate. -/
def generateSampledCards (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (entries : List String) (count : Nat) (pile : PileType) (pos : CardPilePosition)
    (subs : List (ModId × ModelId)) (freeThisTurn := false) (withReplacement := false) : CombatState := Id.run do
  if count == 0 then return cs
  if entries.isEmpty then return { cs with deathEffectError := some "empty combat card generation pool" }
  let some rng := cs.combatCardGenerationRng
    | return { cs with deathEffectError := some "missing combat card generation RNG" }
  let mut picked := []
  let mut nextRng := rng
  if withReplacement then
    let mut draws := Array.mkEmpty count
    for _ in [:count] do
      let (some entry, next) := nextRng.nextItem entries
        | return { cs with deathEffectError := some "invalid combat card generation index" }
      draws := draws.push entry
      nextRng := next
    picked := draws.toList
  else
    (picked, nextRng) := Rng.takeRandom entries count rng
  let mut allocated := { cs with combatCardGenerationRng := some nextRng }
  let mut cards := #[]
  for entry in picked do
    let some card := makeCardFromReg reg entry pid allocated.nextInstanceId
      | return { allocated with deathEffectError := some s!"unknown generated card: {entry}" }
    cards := cards.push (if freeThisTurn then card.setToFreeThisTurn else card)
    allocated := allocated.allocInstanceId.2
  if !allocated.isInProgress then return allocated
  for card in cards do
    allocated := finishGeneratedCard (fun _ => reg) allocated card (some pid) pile pos subs
    if allocated.deathEffectError.isSome then break
  return allocated

/-- Add an existing combat instance to the bottom of the hand or, when full, discard. -/
def moveExistingCardToHand (piles : PlayerPiles) (cid : CardInstanceId) : PlayerPiles × Option CardInstance :=
  moveCard piles cid (if piles.hand.length < PlayerPiles.maxCardsInHand then .hand else .discard)

/-- Remove a card from all combat piles (used for Power cards and dupes after play).
    Ref: `CardPileCmd.RemoveFromCombat`. -/
def removeCardFromCombat (piles : PlayerPiles) (cid : CardInstanceId) : PlayerPiles × Option CardInstance :=
  moveCard piles cid .none

/-- CardPileCmd.cs:1077–1135. A selection suspends this listener, not just
    the caller of Shuffle: later listeners see the selected cards in Hand. -/
def shufflePlayerDrawM {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry)
    (pid : PlayerId) (choose : CombatState → PlayerId → Nat → m CombatState)
    (modSubscribers : List (ModId × ModelId) := []) : m CombatState := do
  let some player := cs.findPlayer pid | return cs
  let some pcs := player.combatState | return cs
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg modSubscribers then return cs
  let mut state := recycleCombatPiles cs pid pcs.piles
  for ref in snapshotCombatListeners state modSubscribers do
    if containsListener state ref then
      let effects := (reg ref.modelId).afterShuffle (resolveListenerCtx state ref) player
      for effect in effects do
        match effect with
        | .run hook => state := executeHookEffectsWith none state reg [hook] modSubscribers
        | .generateInDraw entry position =>
            if state.isInProgress then
              if let some card := makeCardFromReg reg entry pid state.nextInstanceId then
                state := finishGeneratedCard (fun _ => reg) state.allocInstanceId.2 card
                  (some pid) .draw position modSubscribers
        | .chooseDrawToHand targetPid count =>
            if count > 0 then state ← choose state targetPid count
  return state

/-- Unconditionally shuffle discard + draw into draw and dispatch `AfterShuffle`.
    Ref: `CardPileCmd.Shuffle`. -/
def shufflePlayerDraw (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  shufflePlayerDrawM (m := Id) cs reg pid (fun s _ _ =>
    { s with deathEffectError := some "shuffle selection requires a resumable effect" }) modSubscribers

/-- True iff any live combat listener has an interactive draw/shuffle hook (`Hellraiser`, `Stratagem`). -/
def hasInteractiveDrawOrShuffleHook (cs : CombatState) (reg : BehaviorRegistry)
    (modSubscribers : List (ModId × ModelId) := []) : Bool :=
  (snapshotCombatListeners cs modSubscribers).any fun ref =>
    let b := reg ref.modelId
    b.hasInteractiveDrawHook || b.hasInteractiveShuffleHook

/-- Recycle an empty draw pile, then resolve its listeners before the caller
    attempts to draw or reserve the next card. This is not the opening shuffle. -/
def shuffleIfDrawEmpty (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  match (cs.findPlayer pid).bind (·.combatState) with
  | none => cs
  | some pcs =>
      if !pcs.piles.draw.isEmpty || pcs.piles.discard.isEmpty then cs
      else shufflePlayerDraw cs reg pid modSubscribers

private def takeDrawTopToHand (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (player : Player) (pcs : PlayerCombatState) (modSubscribers : List (ModId × ModelId)) :
    CombatState × Option CardInstance :=
  let take := fun (state : CombatState) (owner : Player) (playerState : PlayerCombatState) =>
    match playerState.piles.draw with
    | [] => (state, none)
    | top :: draw =>
        let added := addToCombatPile state owner { playerState with piles.draw := draw } .hand (.bottom top)
        let next := state.updatePlayer pid fun p =>
          { p with combatState := some added }
        (next, some top)
  if !pcs.piles.draw.isEmpty then take cs player pcs
  else if pcs.piles.discard.isEmpty then (cs, none)
  else
    let shuffled := shuffleIfDrawEmpty cs reg pid modSubscribers
    if shuffled.isEnding || isCombatEnding shuffled reg modSubscribers then (shuffled, none)
    else match shuffled.findPlayer pid with
      | some livePlayer =>
          match livePlayer.combatState with
          | some live =>
              if live.piles.hand.length ≥ PlayerPiles.maxCardsInHand then (shuffled, none)
              else take shuffled livePlayer live
          | none => (shuffled, none)
      | none => (shuffled, none)

/-- Upgrade a card using an explicit upgrade lookup, or reject an unmodeled upgrade. -/
def upgradeCardWith (lookup : CardUpgradeLookup) (card : CardInstance) : Except String CardInstance := do
  let error := s!"unmodeled card upgrade: {card.modelId.entry}"
  unless card.modelId.category == "CARD" do throw error
  let some spec := lookup card.modelId.entry | throw error
  if card.upgradeLevel ≥ spec.maxUpgradeLevel then return card
  let some ops := spec.upgradeOps | throw error
  if card.hasStarCostX && ops.any (fun | .stars _ => true | _ => false) then throw error
  return card.applyUpgradeProgram ops

/-- Eligibility for a simulated upgrade picker. An unknown definition is not
    silently excluded: if selected, `upgradeCardWith` reports the unsupported rule. -/
def canOfferCardUpgradeWith (lookup : CardUpgradeLookup) (card : CardInstance) : Bool :=
  (lookup card.modelId.entry).all (card.upgradeLevel < ·.maxUpgradeLevel)

/-- `CardCmd.Downgrade` (CardCmd.cs:231–240) removes one level, not all upgrades. -/
def downgradeCardWith (factory : CardFactory) (lookup : CardUpgradeLookup) (card : CardInstance) :
    Except String CardInstance := do
  if card.upgradeLevel == 0 then return card
  let some base := factory card.modelId.entry card.ownerId card.instanceId
    | throw s!"unknown card for downgrade: {card.modelId.entry}"
  let some { upgradeOps := some ops, growthOnDowngrade := growth, .. } := lookup card.modelId.entry
    | throw s!"unmodeled card downgrade: {card.modelId.entry}"
  return card.rebuildUpgradeLevel base ops growth (card.upgradeLevel - 1)

/-- Upgrade the selected original instances in pile order, without moving them or writing to Deck. -/
def upgradeCombatPileCards (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (piles : List PileType) (select : CardInstance → Bool) :
    Except String CombatState := do
  if cs.isEnding || isCombatEnding cs reg then return cs
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return cs
  let upgraded ← piles.foldlM (fun (state : PlayerPiles) pile => do
    let cards ← (state.getPile pile).mapM fun c =>
      if select c then upgradeCardWith (upgradeSpecFromReg reg) c else pure c
    return state.setPile pile cards) pcs.piles
  return cs.updatePlayer pid fun p => { p with combatState := some { pcs with piles := upgraded } }

/-- `CardCmd.Upgrade` may run on the new instance either side of the transform callbacks. -/
inductive ReplacementUpgrade where
  | none
  | beforeTransform
  | afterTransform
  deriving Repr, DecidableEq

private structure ReplacementSlot where
  pile : PileType
  index : Nat
  card : CardInstance
  deriving Inhabited

/-- CardCmd.cs:394–476,547–554. Each removal changes subsequent indices. Enter
    replacements in pile/index order, then deliver the generated callbacks. -/
private def finishCombatCardTransforms (behaviorReg : CombatState → BehaviorRegistry)
    (allocated : CombatState) (pid : PlayerId) (pairs : List (CardInstanceId × CardInstance))
    (upgrade : ReplacementUpgrade) (isClone : Bool) :
    Except String (CombatState × List CardInstanceId) := do
  let reg := behaviorReg allocated
  if allocated.isEnding || isCombatEnding allocated reg then return (allocated, [])
  let some player := allocated.findPlayer pid | throw s!"missing replacement owner: {pid}"
  let some pcs := player.combatState | throw s!"missing replacement owner's combat piles: {pid}"
  let mut piles := pcs.piles
  let mut slots : Array ReplacementSlot := #[]
  for (cid, card) in pairs do
    let location := ([PileType.hand, .draw, .discard, .exhaust, .play]).findSome? fun pile => do
      let cards := piles.getPile pile
      let idx ← cards.findFinIdx? (·.instanceId == cid)
      some (pile, idx.val, cards[idx.val]'idx.isLt)
    let some (pile, index, old) := location | throw s!"card to transform has no combat pile: {cid}"
    unless old.ownerId == pid && card.ownerId == pid do throw s!"card to transform has a different owner: {cid}"
    let card ← if upgrade == .beforeTransform then upgradeCardWith (upgradeSpecFromReg reg) card else pure card
    slots := slots.push { pile, index, card }
    piles := piles.setPile pile ((piles.getPile pile).eraseIdx index)
  let mut state := allocated.updatePlayer pid fun p => { p with combatState := some { pcs with piles } }
  let ordered := nativeSort (fun (a b : ReplacementSlot) =>
    if a.pile == b.pile then a.index < b.index else a.pile.ctorIdx < b.pile.ctorIdx) slots.toList
  for slot in ordered do
    let inserted := enterCombatPile state pid slot.pile (.insertAt slot.index slot.card)
    let recorded := inserted.recordHistory (.cardGenerated inserted.roundNumber inserted.currentSide slot.card.modelId (some pid))
    state := dispatchCardEnteredCombat behaviorReg recorded slot.card [] isClone
    if let some msg := state.deathEffectError then throw msg
  for slot in ordered do
    state := dispatchCardGenerated behaviorReg state slot.card (some pid) []
    if let some msg := state.deathEffectError then throw msg
  let ids := ordered.map (·.card.instanceId)
  if upgrade == .afterTransform then
    for fresh in ids do
      let some actual := ((state.findPlayer pid).bind (·.combatState)).bind (·.piles.findPileOf fresh)
        | throw s!"replacement card has no combat pile: {fresh}"
      state ← upgradeCombatPileCards state (behaviorReg state) pid [actual] (·.instanceId == fresh)
  return (state, ids)

/-- Reserve all replacement identities in selection order, before the ending gate. -/
def transformCombatCards (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState) (pid : PlayerId)
    (cids : List CardInstanceId) (entry : String) (upgrade : ReplacementUpgrade) :
    Except String (CombatState × List CardInstanceId) := do
  if cids.isEmpty then return (cs, [])
  let allocated := { cs with nextInstanceId := cs.nextInstanceId + cids.length }
  let some make := (behaviorReg allocated (ModelId.mkCard entry)).instantiateCard
    | throw s!"unmodeled replacement card: {entry}"
  let pairs := cids.zipIdx cs.nextInstanceId |>.map fun (cid, fresh) => (cid, make pid fresh)
  finishCombatCardTransforms behaviorReg allocated pid pairs upgrade false

/-- Transform `cid` into a fresh registry instance with the requested upgrade timing. -/
def transformCombatCard (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState) (pid : PlayerId)
    (cid : CardInstanceId) (entry : String) (upgrade : ReplacementUpgrade) :
    Except String (CombatState × Option CardInstanceId) := do
  let (next, ids) ← transformCombatCards behaviorReg cs pid [cid] entry upgrade
  return (next, ids.head?)

/-- Transform `cid` into a fresh clone of `template` (e.g. `Growth.cs`: `CardCmd.Transform(list[0], CreateClone())`). -/
def transformCombatCardToClone (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState) (pid : PlayerId)
    (cid : CardInstanceId) (template : CardInstance) :
    Except String (CombatState × Option CardInstanceId) := do
  let (card, allocated) := allocCombatCardClone cs { template with ownerId := pid }
  let (next, ids) ← finishCombatCardTransforms behaviorReg allocated pid [(cid, card)] .none true
  return (next, ids.head?)

/-- `RunRngSet.CombatCardSelection.NextItem`: an empty set consumes nothing;
    every nonempty set, including a singleton, consumes one sample in pile order. -/
def sampleCombatCard (cs : CombatState) (candidates : List CardInstance) :
    Except String (CombatState × Option CardInstance) := do
  if candidates.isEmpty then return (cs, none)
  let some rng := cs.combatCardSelectionRng | throw "missing combat card selection RNG"
  let (index, next) := rng.nextInt candidates.length
  return ({ cs with combatCardSelectionRng := some next }, candidates[index]?)

/-- `ListExtensions.StableShuffle(rng)`: sort deterministically, then Fisher-Yates shuffle. -/
def stableShuffleCombatCards (cs : CombatState) (candidates : List CardInstance) :
    Except String (CombatState × List CardInstance) := do
  let some rng := cs.combatCardSelectionRng | throw "missing combat card selection RNG"
  let (shuffled, next) := stableShuffleCards candidates rng
  return ({ cs with combatCardSelectionRng := some next }, shuffled)

/-- `IEnumerableExtensions.TakeRandom(count, rng)`: Fisher-Yates shuffle, then take `count`. -/
def takeRandomCombatCards (cs : CombatState) (candidates : List CardInstance) (count : Nat) :
    Except String (CombatState × List CardInstance) := do
  let some rng := cs.combatCardSelectionRng | throw "missing combat card selection RNG"
  let (shuffled, next) := Rng.unstableShuffle candidates rng
  return ({ cs with combatCardSelectionRng := some next }, shuffled.take count)

/-- CardPileCmd.cs:1165–1182. Only reserve the current prefix. The caller
    must await AfterShuffle before requesting another prefix. -/
def reserveDrawPrefix (cs : CombatState) (owner : Player) (pcs : PlayerCombatState)
    (count : Nat) (modify : Option (CardInstance → Except String CardInstance)) :
    Except String (PlayerCombatState × List CardInstance) := do
  let (batch, draw) := pcs.piles.draw.splitAt count
  let cards ← match modify with
    | none => pure batch
    | some f => batch.mapM f
  return (addToCombatPile cs owner { pcs with piles.draw := draw } .play (.batch cards), cards)

/-- Run `Hook.AfterCardDrawnEarly` listeners on a freshly drawn card (`HellraiserPower`).
    Returns `(updatedState, shouldAutoPlay)`. -/
def dispatchAfterCardDrawnEarly (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (fromHandDraw : Bool) (modSubscribers : List (ModId × ModelId) := []) : CombatState × Bool :=
  (snapshotCombatListeners cs modSubscribers).foldl (fun (s, autoPlay) ref =>
    if !containsListener s ref then (s, autoPlay)
    else match (reg ref.modelId).afterCardDrawnEarlyAutoPlay (resolveListenerCtx s ref) s card fromHandDraw with
      | none => (s, autoPlay)
      | some (oid, pid, patches, trigger) =>
          (s.patchPowerData oid pid patches, autoPlay || trigger)) (cs, false)

/-- Ordinary listeners use a fresh snapshot after the Early play completes. -/
def dispatchAfterCardDrawnM {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (fromHandDraw : Bool) (nested : CombatState → PlayerId → Nat → m CombatState)
    (modSubscribers : List (ModId × ModelId) := []) : m CombatState := do
  let mut s := cs
  for ref in snapshotCombatListeners cs modSubscribers do
    if containsListener s ref then
      let hook := reg ref.modelId
      if let some kw := hook.afterCardDrawnRequiresKeyword then
        if !cardHasKeywordInCombat s reg card kw modSubscribers then continue
      s := executeHookEffectsWith none s reg (hook.afterCardDrawn (resolveListenerCtx s ref) s card fromHandDraw) modSubscribers
      for step in hook.afterCardDrawnPile (resolveListenerCtx s ref) s card fromHandDraw do
        match step with
        | .draw pid count => s ← nested s pid count
        | .run eff => s := executeHookEffectsWith none s reg [eff] modSubscribers
        | _ => continue
  return s

private def drawCardsLoop (reg : BehaviorRegistry) (pid : PlayerId)
    (fromHandDraw : Bool) (modSubscribers : List (ModId × ModelId))
    (turn : CombatTurnStamp)
    (onNestedDraw : CombatState → PlayerId → Nat → CombatState) :
    Nat → CombatState → List CardInstance → CombatState × List CardInstance
  | 0, state, drawn => (state, drawn)
  | n + 1, state, drawn =>
      match state.findPlayer pid with
      | none => (state, drawn)
      | some pl =>
          match pl.combatState with
          | none => (state, drawn)
          | some pcs =>
              if pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand then
                (state, drawn)
              else
                let (state', top) := takeDrawTopToHand state reg pid pl pcs modSubscribers
                match top with
                | none => (state', drawn)
                | some topCard =>
                    let recorded := state'.recordHistory (.cardDrawn turn pid topCard.instanceId fromHandDraw topCard.cardType)
                    let (early, auto) := dispatchAfterCardDrawnEarly recorded reg topCard fromHandDraw modSubscribers
                    let notified := if auto then
                        { early with deathEffectError := some "early auto-play requires a resumable effect" }
                      else dispatchAfterCardDrawnM (m := Id) early reg topCard fromHandDraw onNestedDraw modSubscribers
                    if n > 0 && (!notified.isInProgress || notified.isEnding ||
                        isCombatEnding notified reg modSubscribers) then (notified, topCard :: drawn)
                    else
                      drawCardsLoop reg pid fromHandDraw modSubscribers turn onNestedDraw n notified (topCard :: drawn)

/-- Draw up to `count` cards respecting hand limit (`maxCardsInHand = 10`),
    auto-shuffling discard into draw when draw is empty, checking `Hook.ShouldDraw`,
    and supporting bounded nested draws from `afterCardDrawnPile` (`Pagestorm`, `Iteration`).
    Purely structural recursion on `depth` and `count` for Lean kernel reducibility.
    Ref: `CardPileCmd.Draw`. -/
def drawCardsDepth : Nat → CombatState → BehaviorRegistry → PlayerId →
    Nat → Bool → List (ModId × ModelId) → CombatState × List CardInstance
  | 0, cs, _, _, _, _, _ => (cs, [])
  | depth + 1, cs, reg, pid, count, fromHandDraw, modSubscribers =>
      if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg modSubscribers then (cs, [])
      else match cs.findPlayer pid with
      | none => (cs, [])
      | some player =>
          if !(shouldDraw cs reg player fromHandDraw modSubscribers).1 then (cs, [])
          else
            let (next, drawn) := drawCardsLoop reg pid fromHandDraw modSubscribers cs.turnStamp
              (fun acc dPid dCount => (drawCardsDepth depth acc reg dPid dCount false modSubscribers).1)
              count cs []
            (next, drawn.reverse)

/-- Draw up to `count` cards respecting hand limit (`maxCardsInHand = 10`),
    auto-shuffling discard into draw when draw is empty, and checking `Hook.ShouldDraw`.
    Ref: `CardPileCmd.Draw`. -/
def drawCards (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (count : Nat) (fromHandDraw : Bool := false)
    (modSubscribers : List (ModId × ModelId) := []) :
    CombatState × List CardInstance :=
  -- A full hand of Ethereal cards can each request another draw, including
  -- the final attempt rejected by the hand cap (CardPileCmd.cs:1032–1037).
  drawCardsDepth (PlayerPiles.maxCardsInHand + 1) cs reg pid count fromHandDraw modSubscribers

/-- Hook-driven draws use the same shuffle, history and draw callbacks as a direct
    CardPileCmd.Draw (not just a movement from Draw to Hand). -/
def executeHookEffects (cs : CombatState) (reg : BehaviorRegistry) (effects : List HookEffect)
    (modSubscribers : List (ModId × ModelId) := []) (source : Option CardInstance := none) : CombatState :=
  executeHookEffectsWith (some fun s pid n => (drawCards s reg pid n false modSubscribers).1)
    cs reg effects modSubscribers source

/-- Resolve the entire series before its first BeforeCardPlayed. Only modifiers
    that changed the count receive the consumption callback, in listener order. -/
def resolveCardPlayCount (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (play : CardPlay) (subs : List (ModId × ModelId) := []) : CombatState × CardPlay :=
  let targetType := (reg card.modelId).cardTargetType cs card
  let (count, changed) := (snapshotCombatListeners cs subs).foldl (fun (count, changed) ref =>
    let next := (reg ref.modelId).modifyCardPlayCount (resolveListenerCtx cs ref) cs card targetType play count
    (next, if next == count then changed else ref :: changed)) (1 + card.enchantedReplayCount, ([] : List ListenerRef))
  let next := runSnapshotHooks changed.reverse cs fun s ref =>
    executeHookEffects s reg ((reg ref.modelId).afterModifyingCardPlayCount (resolveListenerCtx s ref) card) subs
  (next, { play with playCount := count.toNat })

/-- Execute pile effects within the current listener before advancing to the next. -/
def executeCardPileHookSteps (cs : CombatState) (reg : BehaviorRegistry) (steps : List CardPileHookStep)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  steps.foldl (fun s step => match step with
    | .draw pid count => (drawCards s reg pid count false modSubscribers).1
    | .run effect => executeHookEffects s reg [effect] modSubscribers
    | .generateInHand pid entry =>
        if !s.isInProgress || s.isEnding || isCombatEnding s reg modSubscribers ||
            !((s.findPlayer pid).bind (fun p => s.findCreature p.creatureId)).any Creature.isAlive then s
        else match makeCardFromReg reg entry pid s.nextInstanceId with
        | none => s
        | some c => finishGeneratedCard (fun _ => reg) s.allocInstanceId.2 c none .hand .bottom modSubscribers
    | .generateCards pid entry pile pos count creator =>
        Id.run do
          let mut st := s
          for _ in [:count] do
            if !st.isInProgress || st.isEnding || isCombatEnding st reg modSubscribers then break
            if let some c := makeCardFromReg reg entry pid st.nextInstanceId then
              st := finishGeneratedCard (fun _ => reg) st.allocInstanceId.2 c creator pile pos modSubscribers
          return st
    | .cloneToHand source extraKeywords =>
        if !s.isInProgress then s
        else
          let card := ((s.findPlayer source.ownerId).bind (·.combatState)).bind
            (fun pcs => pcs.piles.findCard source.instanceId) |>.getD source
          let (clone, allocated) := allocCombatCardClone s card
          let clone := extraKeywords.foldl CardInstance.addKeyword clone
          finishGeneratedCard (fun _ => reg) allocated clone (some card.ownerId) .hand .bottom modSubscribers
            (isClone := true)
    | .gainEnergyByPlayCount pid cid amount =>
        match ((s.findPlayer pid).bind (·.combatState)).bind (·.piles.findCard cid) with
        | none => s
        | some card =>
            let (s1, play) := resolveCardPlayCount s reg card { cardId := cid, playerId := pid } modSubscribers
            play.playCount.fold (fun _ _ acc => gainPlayerEnergy acc reg pid (Dec.ofNat amount) modSubscribers) s1
    | .moveZeroCostDrawToHand pid count =>
        if !s.isInProgress || s.isEnding || isCombatEnding s reg modSubscribers then s
        else match s.combatCardSelectionRng, s.findPlayer pid with
        | some rng0, some player =>
            if !(s.findCreature player.creatureId).any Creature.isAlive then s
            else match player.combatState with
            | none => s
            | some pcs =>
                let zeroCost := pcs.piles.draw.filter fun c =>
                  !c.energyCost.costsX && c.energyCost.getWithModifiers c.isCanonical CostModifiers.localOnly == 0
                let (innate, nonInnate) := zeroCost.partition (·.hasKeyword .innate)
                let (shufNonInnate, rng1) := stableShuffleCards nonInnate rng0
                let (shufInnate, rng2) := stableShuffleCards innate rng1
                let chosen := (shufNonInnate ++ shufInnate).take count
                let withRng := { s with combatCardSelectionRng := some rng2 }
                chosen.foldl (fun acc card =>
                  acc.updatePlayer pid fun p =>
                    { p with combatState := p.combatState.map fun st =>
                        moveCombatCard acc p st card.instanceId .hand }) withRng
        | _, _ => s
    | .generateDistinctFromList pid entries count pile pos freeThisTurn withReplacement =>
        generateSampledCards s reg pid entries count pile pos modSubscribers freeThisTurn withReplacement
    | .pullAndUpgradeRandomDiscardAttacks pid count =>
        if !s.isInProgress || s.isEnding || isCombatEnding s reg modSubscribers || count == 0 then s
        else match s.combatCardSelectionRng, s.findPlayer pid with
        | some rng0, some player =>
            if !(s.findCreature player.creatureId).any Creature.isAlive then s
            else match player.combatState with
            | none => s
            | some pcs =>
                let attacks := pcs.piles.discard.filter (·.cardType == .attack)
                let (shuffled, nextRng) := Rng.unstableShuffle attacks rng0
                let chosen := shuffled.take count
                let withRng := { s with combatCardSelectionRng := some nextRng }
                chosen.foldl (fun acc card =>
                  let moved := acc.updatePlayer pid fun p =>
                    { p with combatState := p.combatState.map fun st =>
                        moveCombatCard acc p st card.instanceId .hand }
                  modifyCardInPiles moved pid card.instanceId fun c => (tryUpgradeCard reg c).getD c) withRng
        | _, _ => s
    | .transformRandomHandCards pid fromEntry toEntry count =>
        if !s.isInProgress || s.isEnding || isCombatEnding s reg modSubscribers || count == 0 then s
        else match s.findPlayer pid with
        | some { creatureId, combatState := some pcs, .. } =>
            let matching := pcs.piles.hand.filter (·.modelId == ModelId.mkCard fromEntry)
            if matching.isEmpty || !(s.findCreature creatureId).any Creature.isAlive then s
            else match stableShuffleCombatCards s matching with
            | .error msg => { s with deathEffectError := some msg }
            | .ok (withRng, shuffled) =>
                let ids := (shuffled.take count).map (·.instanceId)
                match transformCombatCards (fun _ => reg) withRng pid ids toEntry .none with
                | .ok (next, _) => next
                | .error msg => { withRng with deathEffectError := some msg }
        | _ => s) cs

/-- CombatManager.cs:1237–1241. The caller checks that no card or potion is still executing. -/
def emptyHandOwner? (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) : Option Player :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg then none
  else (cs.findPlayer pid).filter fun p => p.combatState.any (·.piles.hand.isEmpty)

/-- The `CardCmd.Discard` batch opens once, then moves and notifies for each instance
    in order. A mid-batch win suppresses later moves and new dispatches, not the
    discard entries for the batch that was already issued. -/
def discardCombatCards (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry)
    (cards : List CardInstance) (subs : List (ModId × ModelId) := []) :
    CombatState × List CardInstance × List CardInstance :=
  if cards.isEmpty || !cs.isInProgress || cs.isEnding || isCombatEnding cs (behaviorReg cs) subs then (cs, [], [])
  else
    let (next, sly) := cards.foldl (fun (state, sly) card =>
      let ongoing := state.isInProgress && !state.isEnding && !isCombatEnding state (behaviorReg state) subs
      let player := state.findPlayer card.ownerId
      let alive := (player.bind (state.findCreature ∘ Player.creatureId)).any Creature.isAlive
      let eligible := ((player.bind (·.combatState)).bind fun pcs =>
        pcs.piles.hand.find? (·.instanceId == card.instanceId)).any CardInstance.isSlyThisTurn
      let sly := if eligible then card :: sly else sly
      let moved := if ongoing && alive then discardCard state card.ownerId card.instanceId else state
      let logged := moved.recordHistory (.cardDiscarded moved.turnStamp card.ownerId card.instanceId)
      let next := if !ongoing then logged
        else runSnapshotHooks (snapshotCombatListeners logged subs) logged fun s ref =>
          let reg := behaviorReg s
          executeHookEffects s reg ((reg ref.modelId).afterCardDiscarded (resolveListenerCtx s ref) s card) subs
      (next, sly)) (cs, [])
    (next, cards, sly.reverse)

/-- Move to Exhaust before notifying listeners, for both normal and Ethereal exhaust. -/
def exhaustCard (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (cid : CardInstanceId)
    (causedByEthereal : Bool := false) (modSubscribers : List (ModId × ModelId) := []) :
    CombatState × Option CardInstance := Id.run do
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg modSubscribers then return (cs, none)
  let some player := cs.findPlayer pid | return (cs, none)
  if !(cs.findCreature player.creatureId).any Creature.isAlive then return (cs, none)
  let some pcs := player.combatState | return (cs, none)
  let (piles, card) := removeCardFromCombat pcs.piles cid
  let some exhausted := card | return (cs, none)
  let added := addToCombatPile cs player { pcs with piles } .exhaust (.bottom exhausted)
  let moved := cs.updatePlayer pid fun p => { p with combatState := some added }
  let recorded := moved.recordHistory (.cardExhausted moved.turnStamp player.creatureId cid)
  let next := runSnapshotHooks (snapshotCombatListeners recorded modSubscribers) recorded fun s ref =>
    let hook := reg ref.modelId
    let ctx := resolveListenerCtx s ref
    let next := executeHookEffects s reg (hook.afterCardExhausted ctx s exhausted causedByEthereal) modSubscribers
    executeCardPileHookSteps next reg (hook.afterCardExhaustedPile ctx s exhausted causedByEthereal) modSubscribers
  return (next, some exhausted)

/-- Target validity matching `CardModel.IsValidTarget`. -/
def isValidCardTarget (cs : CombatState) (owner : Player) (card : CardInstance)
    (targetId : Option CreatureId) : Bool :=
  let ownerSide := (cs.findCreature owner.creatureId).map (·.side) |>.getD .player
  match targetId with
  | none => card.targetType != .anyEnemy && card.targetType != .anyAlly
  | some tid =>
      match cs.findCreature tid with
      | none => false
      | some t =>
          if !t.isAlive then false
          else match card.targetType with
            | .anyEnemy => t.side != ownerSide
            | .anyAlly  => t.side == ownerSide
            | _         => false

/-- Evaluate effective energy cost of `card` including local & global combat hooks. -/
def effectiveEnergyCost (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (modSubscribers : List (ModId × ModelId) := []) : Int :=
  card.energyCost.getWithModifiers card.isCanonical CostModifiers.all fun localAmt =>
    (modifyEnergyCostInCombat cs reg card (Dec.ofInt localAmt) modSubscribers).truncate

/-- Evaluate effective star cost of `card`. Ref: `CardModel.GetStarCostWithModifiers`. -/
def effectiveStarCost (cs : CombatState) (reg : BehaviorRegistry) (pcs : PlayerCombatState)
    (card : CardInstance) (modSubscribers : List (ModId × ModelId) := []) : Int :=
  if card.hasStarCostX then (pcs.stars : Int)
  else (modifyStarCost cs reg card (Dec.ofInt card.currentStarCost) modSubscribers).truncate

/-- `GetAmountToSpend`, not the previously captured X used by the card's effect. -/
def energyToSpend (cs : CombatState) (reg : BehaviorRegistry) (pcs : PlayerCombatState)
    (card : CardInstance) (subs : List (ModId × ModelId) := []) : Nat :=
  card.energyCost.getAmountToSpend pcs.energy card.isCanonical fun localAmt =>
    (modifyEnergyCostInCombat cs reg card (Dec.ofInt localAmt) subs).truncate

/-- Amounts fixed before either payment callback. Never kept on a queued action. -/
structure CardPayment where
  energy : Nat
  stars : Nat

/-- `CardModel.CanPlay`, `PlayerCombatState.cs:210–229`. One evaluation per
    decision or execution, including the two-stars-per-missing-energy exchange. -/
def quoteCardPlay (cs : CombatState) (reg : BehaviorRegistry) (player : Player) (pcs : PlayerCombatState)
    (card : CardInstance) (autoPlay : AutoPlayType := .none)
    (subs : List (ModId × ModelId) := []) : CardPayment × UnplayableReason :=
  let energy := energyToSpend cs reg pcs card subs
  let stars := effectiveStarCost cs reg pcs card subs
  let exchange := energy > pcs.energy && shouldPayExcessEnergyCostWithStars cs reg player subs
  let (e, s, reason) := pcs.checkResourcesFor energy stars exchange
  (⟨e, s⟩, { reason with
    hasUnplayableKeyword := card.hasKeyword .unplayable || card.affliction.any (·.preventsPlay)
    noLivingAllies := (reg card.modelId).cardTargetType cs card == .anyAlly &&
      cs.allies.countP (fun c => c.isPlayer && c.isAlive) ≤ 1
    blockedByHook := !(shouldPlay cs reg card autoPlay subs).1
    blockedByCardLogic := !(reg card.modelId).cardIsPlayable cs card })

def canPlay (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (card : CardInstance) (autoPlay : AutoPlayType := .none)
    (modSubscribers : List (ModId × ModelId) := []) : Bool × UnplayableReason :=
  match cs.findPlayer pid with
  | none => (false, UnplayableReason.none)
  | some player =>
    match player.combatState with
    | none => (false, UnplayableReason.none)
    | some pcs =>
      let reason := (quoteCardPlay cs reg player pcs card autoPlay modSubscribers).2
      (reason.isPlayable, reason)

/-- `CardModel.cs:2013–2025`: capture X on the instance still in hand. The
    energy observer sees this payment, but the original stars and LastStarsSpent. -/
def CardPayment.chargeEnergy (pay : CardPayment) (cs : CombatState) (card : CardInstance) :
    CombatState × CardInstance :=
  let pid := card.ownerId
  let (captured, live) := if card.energyCost.costsX && card.energyCost.capturedXValue != pay.energy then
      let live := card.capturePayments pay.energy card.lastStarsSpent
      (modifyCardInPiles cs pid card.instanceId (fun _ => live), live)
    else (cs, card)
  if pay.energy == 0 then (captured, live) else
    let logged := captured.recordHistory (.energySpent cs.turnStamp pid pay.energy)
    (logged.updatePlayer pid fun p => { p with combatState := p.combatState.map (·.loseEnergy pay.energy) }, live)

/-- `CardModel.cs:2027–2035`: use the live balance after energy callbacks but
    the previously quoted price, including when paying zero clears an old X. -/
def CardPayment.chargeStars (pay : CardPayment) (cs : CombatState) (card : CardInstance) : CombatState :=
  let pid := card.ownerId
  let captured := if card.lastStarsSpent != pay.stars then
      modifyCardInPiles cs pid card.instanceId fun c => { c with lastStarsSpent := pay.stars }
    else cs
  if pay.stars == 0 then captured else
    let spent := captured.updatePlayer pid fun p => { p with combatState := p.combatState.map (·.loseStars pay.stars) }
    spent.recordHistory (.starsModified cs.turnStamp pid (-(pay.stars : Int)))

/-- `CardModel.SpendResources` takes a fresh listener snapshot for each hook.
    Energy observers fire even on a zero cost; star observers only on a positive cost. -/
def spendResources (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance) (pay : CardPayment)
    (subs : List (ModId × ModelId) := []) : Except String CombatState := do
  let (charged, captured) := pay.chargeEnergy cs card
  let mut state := charged
  let mut live := captured
  for ref in snapshotCombatListeners state subs do
    unless containsListener state ref do continue
    let effects := (reg ref.modelId).afterEnergySpent (resolveListenerCtx state ref) state live pay.energy
    if effects.isEmpty then continue
    state := executeHookEffects state reg effects subs
    let some held := ((state.findPlayer card.ownerId).bind (·.combatState)).bind
        (·.piles.hand.find? (·.instanceId == card.instanceId)) | throw "paid card left hand during energy payment"
    live := held
  state := pay.chargeStars state live
  if pay.stars > 0 then
    for ref in snapshotCombatListeners state subs do
      unless containsListener state ref do continue
      let some spender := state.findPlayer card.ownerId | throw "missing player during star payment"
      let effects := (reg ref.modelId).afterStarsSpent (resolveListenerCtx state ref) spender pay.stars
      state := executeHookEffects state reg effects subs
  return state

/-- Populate the draw pile with fresh instances linked to the permanent deck,
    as in `Player.PopulateCombatState`. Ordinary combat clones have no such link. -/
def cloneDeckForCombat (player : Player) (baseInstanceId : Nat := 10000) : PlayerPiles × Nat :=
  let cards := player.deck.zipIdx.map fun (card, i) =>
    { card with
      instanceId := baseInstanceId + i, ownerId := player.playerId, deckVersionId := some card.instanceId
      isCanonical := false, isDupe := false
      energyCost := { card.energyCost with capturedXValue := 0, localModifiers := [] }
      temporaryStarCosts := [], exhaustOnNextPlay := false, affliction := none }
  ({ draw := cards }, baseInstanceId + cards.length)

/-- Resolve the destination before `OnPlay`. Only modifiers that changed the
    location receive a callback, in their original iteration order. -/
def resolveCardPlayResultLocation (cs : CombatState) (reg : BehaviorRegistry) (player : Player)
    (card : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId) := []) :
    CombatState × CardPlay :=
  let (cs0, initial) := (reg card.modelId).getCardPlayResultLocation cs { play with resultPile := card.defaultResultPile }
  let (final, modifiers) := (snapshotCombatListeners cs0 subs).foldl (fun (current, changed) ref =>
    let location := (reg ref.modelId).modifyCardPlayResultLocation (resolveListenerCtx cs0 ref) player card current
    if location == (current.resultPile, current.resultPosition) then (current, changed)
    else ({ current with resultPile := location.1, resultPosition := location.2 }, ref :: changed)) (initial, [])
  let next := runSnapshotHooks modifiers.reverse cs0 fun s ref =>
    executeHookEffects s reg ((reg ref.modelId).afterModifyingCardPlayResultLocation (resolveListenerCtx s ref)) subs
  (next, final)

/-- `CardModel.cs:2055–2079`. Manual payment already updated the live hand.
    Free plays instead bring their captured instance from the auto-play command.
    Destination and replay-count hooks see the card and owner *after* the move. -/
def enterCardPlay (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry)
    (card : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId) := []) :
    Except String (CombatState × CardPlay × CardInstance) := do
  let inPlay := cs.updatePlayer play.playerId fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        let moved := moveCombatCard cs p pcs card.instanceId .play .bottom
          (if play.isAutoPlay then fun _ => card else id)
        { moved with playedTagsThisTurn := moved.playedTagsThisTurn ++ card.tags } }
  let some player := inPlay.findPlayer play.playerId | throw "missing player entering Play"
  let some played := player.combatState.bind (·.piles.play.find? (·.instanceId == play.cardId))
    | throw "missing card entering Play"
  let (resolved, play) := resolveCardPlayResultLocation inPlay (behaviorReg inPlay) player played play subs
  let source := resolved.cardAtPlayFinish play played
  let (prepared, play) := resolveCardPlayCount resolved (behaviorReg resolved) source play subs
  return (prepared.beginCardOrPotionEffect play.playerId, play, source)

/-- Share the paid transition through the start of the series, not through any
    of its segments: a replay or choice resume never pays a second time. -/
def beginPaidPlay (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry)
    (card : CardInstance) (targetId : Option CreatureId) (pay : CardPayment)
    (subs : List (ModId × ModelId) := []) : Except String (CombatState × CardPlay × CardInstance) := do
  let spent ← spendResources cs (behaviorReg cs) card pay subs
  enterCardPlay spent behaviorReg card
    { cardId := card.instanceId, playerId := card.ownerId, targetId, energySpent := pay.energy, starsSpent := pay.stars } subs

/-- Final movement shared by ordinary and resumable play. -/
def movePlayedCard (cs : CombatState) (reg : BehaviorRegistry) (play : CardPlay)
    (subs : List (ModId × ModelId) := []) : CombatState × Option CardInstance := Id.run do
  let some player := cs.findPlayer play.playerId | return (cs, none)
  let some pcs := player.combatState | return (cs, none)
  -- CardCmd.Exhaust and CardPileCmd.Add decline a combat pile move as
  -- combat ends. CardModel still clears costs after attempting the move.
  if play.resultPile.isCombatPile && (cs.isEnding || isCombatEnding cs reg subs) then
    let next := cs.updatePlayer play.playerId fun p =>
      { p with combatState := some { pcs with piles.play := pcs.piles.play.map fun c =>
          if c.instanceId == play.cardId then c.afterCardPlayedCleanup else c } }
    return (next, none)
  if let some destPid := play.resultPlayer then
    if destPid != play.playerId && play.resultPile != .none then
      if let some destPlayer := cs.findPlayer destPid then
        if (cs.findCreature destPlayer.creatureId).any Creature.isAlive then
          if let some destPcs := destPlayer.combatState then
            let (removed, rest) := removeCardById play.cardId pcs.piles.play
            if let some card := removed then
              let s1 := cs.updatePlayer play.playerId fun p =>
                { p with combatState := some { pcs with piles := { pcs.piles with play := rest } } }
              let card' := { card.afterCardPlayedCleanup with ownerId := destPid }
              return (placeCombatCard s1 destPlayer destPcs card' play.resultPile play.resultPosition, none)
  if play.resultPile == .exhaust then
    unless pcs.piles.play.any (·.instanceId == play.cardId) do return (cs, none)
    let (next, exhausted) := exhaustCard cs reg play.playerId play.cardId false subs
    let next := if exhausted.isNone then next else next.updatePlayer play.playerId fun p =>
      { p with combatState := p.combatState.map fun st =>
          { st with piles.exhaust := st.piles.exhaust.map fun c =>
              if c.instanceId == play.cardId then c.afterCardPlayedCleanup else c } }
    return (next, exhausted)
  let (removed, rest) := removeCardById play.cardId pcs.piles.play
  let some card := removed | return (cs, none)
  let remaining := { pcs with piles.play := rest }
  return (placeCombatCard cs player remaining card.afterCardPlayedCleanup play.resultPile play.resultPosition, none)

/-- Echo Form needs the owner's earlier first-segment starts, not completions. -/
def cardSeriesNeedsHistory (cs : CombatState) (card : CardInstance) : Bool :=
  !cs.historyComplete &&
    ((cs.findPlayer card.ownerId).bind fun p => cs.findCreature p.creatureId).any
      (fun c => c.hasPower (ModelId.mkPower "ECHO_FORM_POWER"))

/-- Edge check before starting a segment. -/

def mayStartCardSegment (cs : CombatState) (reg : BehaviorRegistry) (actor : CreatureId)
    (subs : List (ModId × ModelId) := []) : Bool :=
  cs.isInProgress && !cs.isEnding && !isCombatEnding cs reg subs &&
    (cs.findCreature actor).any Creature.isAlive

/-- Capture only amounts requested by `BeforeCardPlayed` listeners. The play
    carries this snapshot through any suspended choices. -/
def captureCardPlayObservers (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (play : CardPlay) (subs : List (ModId × ModelId) := []) : CombatState × CardPlay :=
  let play := { play with playId := some cs.history.size }
  let (started, revAmounts) := (snapshotCombatListeners cs subs).foldl (fun (state, amounts) ref =>
    if !containsListener state ref then (state, amounts) else
    let ctx := resolveListenerCtx state ref
    let hook := reg ref.modelId
    let captured := match ref with
      | .power _ id _ => (hook.captureBeforeCardPlayed ctx state card).elim amounts (fun n => (id, n) :: amounts)
      | _ => amounts
    let effects := beforeCardPlayedEffects state reg hook ctx card play subs
    (executeHookEffects state reg effects subs, captured)) (cs, [])
  (started, { play with capturedPowerAmounts := revAmounts.reverse })

/-- Each segment gets its own identity, while captured resources and the
    destination remain those of the entire play series. -/
def startCardSegment (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (play : CardPlay) (subs : List (ModId × ModelId) := []) : CombatState × CardPlay :=
  let (started, play) := captureCardPlayObservers cs reg card play subs
  (started.recordHistory (.cardPlayStarted started.turnStamp { play with kind := card.cardType } card.tags), play)

inductive CardEnchantmentStep where
  | block (owner : CreatureId) (amount : Int)
  | selfDamage (basis : DamageBasis) (results : List DamageResult)
  | draw (owner : PlayerId) (cards : List CardInstance)
  | awaitDraw (owner : PlayerId) (count : Nat)

/-- Resolve the attached enchantment's `OnPlay` after the card body, using
    the same CardPlay so powered Block listeners see the correct segment.
    Swift.cs:15–20 awaits all draw hooks before CardModel.cs:2159 records completion. -/
def runCardEnchantmentOnPlay (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance)
    (play : CardPlay) (subs : List (ModId × ModelId) := []) : CombatState × Option CardEnchantmentStep := Id.run do
  let some enchantment := card.enchantment | return (cs, none)
  if enchantment.modelId == ModelId.mkEnchantment "SWIFT" then
    if enchantment.disabled then return (cs, none)
    if hasInteractiveDrawOrShuffleHook cs reg subs then
      return (cs, some (.awaitDraw card.ownerId enchantment.amount.toNat))
    let (next, drawn) := drawCards cs reg card.ownerId enchantment.amount.toNat false subs
    return (next, if drawn.isEmpty then none else some (.draw card.ownerId drawn))
  if enchantment.modelId == ModelId.mkEnchantment "SOWN" then
    if enchantment.disabled then return (cs, none)
    return (gainPlayerEnergy cs reg card.ownerId (Dec.ofInt enchantment.amount) subs, none)
  if enchantment.modelId == ModelId.mkEnchantment "MOMENTUM" then
    return (executeHookEffects cs reg [.advanceMomentum card.ownerId card.instanceId enchantment.amount] subs, none)
  if let some block := enchantment.onPlayBlock then
    let some owner := cs.findPlayer card.ownerId | return (cs, none)
    let (next, gained) := gainBlock cs reg owner.creatureId block BlockProps.card (some card) subs (some play)
    return (next, if gained > Dec.zero then some (.block owner.creatureId gained.truncate) else none)
  if enchantment.modelId == ModelId.mkEnchantment "INKY" then
    if enchantment.disabled then return (cs, none)
    let some owner := cs.findPlayer card.ownerId | return (cs, none)
    let targets :=
      if (reg card.modelId).cardTargetType cs card == .allEnemies then
        cs.hittableEnemies.map (·.id)
      else play.targetId.toList
    let weakTmpl : PowerInstance :=
      { instanceId := 0, modelId := ModelId.mkPower "WEAK_POWER", ownerId := 0,
        powerType := .debuff, stackType := .counter }
    let next := targets.foldl (fun state tid =>
      let applied := (applyPower state reg { weakTmpl with ownerId := tid } tid
        (Dec.ofInt enchantment.amount) (some owner.creatureId) subs).1
      drainPowerReactions applied reg subs (some fun s p n => (drawCards s reg p n false subs).1)) cs
    return (next, none)
  if enchantment.modelId == ModelId.mkEnchantment "CORRUPTED" then
    let some owner := cs.findPlayer card.ownerId | return (cs, none)
    -- Corrupted.cs:30–33 passes both the card and the current play to CreatureCmd.Damage.
    let hit := damageHitWithBeforeReceived cs reg owner.creatureId (Dec.ofNat 2) DamageProps.cardHpLoss
      (some owner.creatureId) (some card) .all subs (cardPlay := some play)
    let (next, results) := hit.finish reg subs
    return (next, hit.basis.map (.selfDamage · results))
  return (cs, none)

/-- Run an ordinary after-play listener against the current played instance. -/
def runAfterCardPlayedListener (cs : CombatState) (reg : BehaviorRegistry) (ref : ListenerRef)
    (source : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId) := []) :
    Except String CombatState := do
  let hook := reg ref.modelId
  let ctx := resolveListenerCtx cs ref
  let card := cs.cardAtPlayFinish play source
  let ordinary := executeHookEffects cs reg (afterCardPlayedEffects cs reg hook ctx card play subs) subs
  let next := executeCardPileHookSteps ordinary reg (hook.afterCardPlayedPile ctx cs card play) subs
  if !hook.afterCardPlayedUpgrade ctx card || next.isEnding || isCombatEnding next reg subs then
    return next
  let some pcs := (next.findPlayer play.playerId).bind (·.combatState) | return next
  let some i := pcs.piles.play.findFinIdx? (·.instanceId == play.cardId) | return next
  let current := pcs.piles.play[i.val]'i.isLt
  let upgraded ← upgradeCardWith (upgradeSpecFromReg reg) current
  if upgraded.upgradeLevel == current.upgradeLevel then return next
  let piles := { pcs.piles with play := pcs.piles.play.set i.val upgraded }
  return next.updatePlayer play.playerId fun p => { p with combatState := some { pcs with piles } }

def runAfterCardPlayedLateListener (cs : CombatState) (reg : BehaviorRegistry) (ref : ListenerRef)
    (source : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId) := []) : CombatState :=
  let card := cs.cardAtPlayFinish play source
  executeHookEffects cs reg ((reg ref.modelId).afterCardPlayedLate (resolveListenerCtx cs ref) cs card play) subs

/-- Observe a finished play in the state-only transition API. The resumable executor
    also handles listeners that await a nested auto-play before the next observer. -/
def dispatchAfterCardPlayed (cs : CombatState) (reg : BehaviorRegistry) (card : CardInstance) (play : CardPlay)
    (modSubscribers : List (ModId × ModelId) := []) : Except String CombatState := do
  if !cs.isInProgress || !((cs.findPlayer play.playerId).bind (fun p => cs.findCreature p.creatureId)).any Creature.isAlive then
    return cs
  let ordinary ← (snapshotCombatListeners cs modSubscribers).foldlM (fun acc ref =>
    if containsListener acc ref then runAfterCardPlayedListener acc reg ref card play modSubscribers
    else .ok acc) cs
  return runSnapshotHooks (snapshotCombatListeners ordinary modSubscribers) ordinary fun acc ref =>
    runAfterCardPlayedLateListener acc reg ref card play modSubscribers

/-- CardPlayFinishedEntry.cs:45 freezes effective keywords after enchantment resolution.
    Return the same observation for the external event, without changing local keywords. -/
def finishCardSegment (cs : CombatState) (reg : BehaviorRegistry) (play : CardPlay)
    (source : CardInstance) (subs : List (ModId × ModelId) := []) : CombatState × Bool :=
  let card := cs.cardAtPlayFinish play source
  let wasEthereal := cardHasKeywordInCombat cs reg card .ethereal subs
  (cs.recordCardPlayFinished play card wasEthereal, wasEthereal)

private def playSegments (reg : BehaviorRegistry) (actor : CreatureId) (source : CardInstance)
    (effectFn : CombatState → CardPlay → CombatState) (subs : List (ModId × ModelId)) :
    Nat → CombatState → CardPlay → Except String CombatState
  | 0, cs, _ => .ok cs
  | n + 1, cs, play => do
      if !mayStartCardSegment cs reg actor subs then return cs
      let card := cs.cardAtPlayFinish play source
      let (started, startedPlay) := startCardSegment cs reg card play subs
      let after := effectFn started startedPlay
      if (after.findCreature actor).any Creature.isDead then return after
      let played := after.cardAtPlayFinish startedPlay card
      let (state, step) := runCardEnchantmentOnPlay after reg played startedPlay subs
      let enchanted := match step with
        | some (.awaitDraw owner count) => (drawCards state reg owner count false subs).1
        | _ => state
      if let some msg := enchanted.deathEffectError then throw msg
      if (enchanted.findCreature actor).any Creature.isDead then return enchanted
      let (finished, _) := finishCardSegment enchanted reg startedPlay played subs
      let observed ← dispatchAfterCardPlayed finished reg played startedPlay subs
      playSegments reg actor source effectFn subs n observed { play with playIndex := play.playIndex + 1 }

/-- Execute full card play transition (`Hand -> Play -> AfterPlayCleanup -> ResultPile`).
    Ref: `CardModel.OnPlayWrapper`. -/
def playCard (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (cid : CardInstanceId) (targetId : Option CreatureId := none)
    (effectFn : CombatState → CardPlay → CombatState := fun s _ => s)
    (modSubscribers : List (ModId × ModelId) := []) :
    CombatState × Bool :=
  match cs.findPlayer pid with
  | none => (cs, false)
  | some player =>
      match player.combatState with
      | none => (cs, false)
      | some pcs =>
          match pcs.piles.hand.find? (·.instanceId == cid) with
          | none => (cs, false)
          | some card =>
              let (pay, reason) := quoteCardPlay cs reg player pcs card .none modSubscribers
              if !reason.isPlayable || cardSeriesNeedsHistory cs card then (cs, false)
              else match beginPaidPlay cs (fun _ => reg) card targetId pay modSubscribers with
              | .error _ => (cs, false)
              | .ok (active, play, source) =>
                match playSegments reg player.creatureId source effectFn modSubscribers play.playCount active play with
                | .error _ => (cs, false)
                | .ok observed =>
                    let finished := endCardOrPotionEffect observed pid
                    if (finished.findCreature player.creatureId).any Creature.isDead then (finished, true)
                    else ((movePlayedCard finished reg play modSubscribers).1, true)

/-- Generate and insert `count` cards into `pid`'s `pile` with full `afterCardEnteredCombat` / `afterCardGenerated` hooks. -/
def addGeneratedCardsFull (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (pid : PlayerId) (entry : String) (pile : PileType) (pos : CardPilePosition)
    (count : Nat) (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  -- PersonalHivePower.cs:29–37 adds one card at a time; its hooks can allocate other IDs.
  Id.run do
    let mut state := cs
    for _ in [:count] do
      let reg := behaviorReg state
      if !state.isInProgress || state.isEnding || isCombatEnding state reg modSubscribers then break
      if let some card := makeCardFromReg reg entry pid state.nextInstanceId then
        state := finishGeneratedCard behaviorReg state.allocInstanceId.2 card none pile pos modSubscribers
    return state

end Sts2Model.Command
