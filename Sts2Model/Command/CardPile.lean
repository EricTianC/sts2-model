import Sts2Model.Model.State
import Sts2Model.Core.NativeSort

namespace Sts2Model.Command

open Sts2Model.Core Sts2Model.Model

/-- A resolved `CardPile.AddInternal` operation. Batches append in order,
    with no intervening callbacks (shuffle, autoplay). -/
inductive PileAddition where
  | bottom (card : CardInstance)
  | top (card : CardInstance)
  | insertAt (index : Nat) (card : CardInstance)
  | batch (cards : List CardInstance)

def PileAddition.hasShoot : PileAddition → Bool
  | .bottom c | .top c | .insertAt _ c => c.tags.contains .shoot
  | .batch cards => cards.any (·.tags.contains .shoot)

/-- Commit an insertion and its owner-local effects together, before publishing history
    or firing callbacks. `CardPile.cs:90–118` counts all slots, including arrows away.
    Removing a source, initial deck cloning and in-place reordering are not insertions. -/
def addToCombatPile (cs : CombatState) (owner : Player) (pcs : PlayerCombatState)
    (dest : PileType) (addition : PileAddition) : PlayerCombatState :=
  let cards := pcs.piles.getPile dest
  let inserted := match addition with
    | .bottom card => cards ++ [card]
    | .top card => card :: cards
    | .insertAt index card => cards.insertIdx index card
    | .batch batch => cards ++ batch
  let gain := pcs.arrows.isEmpty && owner.baseArrowSlots == 0 && cs.isInProgress &&
    dest.isCombatPile && addition.hasShoot
  { pcs with piles := pcs.piles.setPile dest inserted,
             arrows := if gain then pcs.gainArrow.arrows else pcs.arrows }

/-- First entry, not movement. NetCombatCardDb.cs:105–127 assigns a network
    index when the pile changes, not when a candidate or a power is allocated.
    Callers have resolved the recipient and the actual combat destination. -/
def enterCombatPile (cs : CombatState) (owner : PlayerId) (dest : PileType)
    (addition : PileAddition) : CombatState :=
  let enteredCardIds := match addition with
    | .bottom c | .top c | .insertAt _ c => cs.enteredCardIds.push c.instanceId
    | .batch cards => cards.foldl (fun ids c => ids.push c.instanceId) cs.enteredCardIds
  let indexed := { cs with enteredCardIds }
  indexed.updatePlayer owner fun p =>
    { p with combatState := p.combatState.map fun st => addToCombatPile indexed p st dest addition }

/-- `CardPileCmd.Add` redirects a full hand *before* choosing the insertion index. -/
def combatPileDestination (pcs : PlayerCombatState) (pile : PileType) : PileType :=
  if pile == .hand && pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand then .discard else pile

/-- Resolve position once, using the actual destination's size (`CardPileCmd.cs:489–515`). -/
def resolvePileAddition (cs : CombatState) (pcs : PlayerCombatState) (dest : PileType)
    (card : CardInstance) (pos : CardPilePosition) : CombatState × PileAddition :=
  match pos with
  | .top => (cs, .top card)
  | .random =>
      let (index, rng) := (cs.shuffleRng.getD cs.rng).nextInt ((pcs.piles.getPile dest).length + 1)
      let next := if cs.shuffleRng.isSome then { cs with shuffleRng := some rng } else { cs with rng }
      (next, .insertAt index card)
  | _ => (cs, .bottom card)

/-- `CardModel.CompareTo:2520–2570`, including the modeled dynamic variables
    in ordinal key order. The combat instance ID is not a tie-breaker. -/
private def cardLt (a b : CardInstance) : Bool :=
  let optionalId (a b : Option ModelId) : Ordering :=
    match a, b with
    | none, none => .eq
    | none, some _ => .lt
    | some _, none => .gt
    | some x, some y => compare x y
  let ord := (compare a.modelId b.modelId).then
    ((compare a.upgradeLevel b.upgradeLevel).then
      ((optionalId (a.enchantment.map (·.modelId)) (b.enchantment.map (·.modelId))).then
        ((optionalId (a.affliction.map (·.modelId)) (b.affliction.map (·.modelId))).then
          (compare (a.energyCost.getResolved a.isCanonical) (b.energyCost.getResolved b.isCanonical)))))
  if ord != .eq then ord == .lt
  else if a.baseReplayCount != b.baseReplayCount then a.baseReplayCount < b.baseReplayCount
  else if !decide (Dec.eqVal a.baseBlock b.baseBlock) then a.baseBlock < b.baseBlock
  else
    -- Guilty.cs:26–35: BaseValue for "Combats" is 5 minus the number
    -- already seen. It follows "Block" and precedes "Damage" in ordinal order.
    let seenA := a.internalData.getNatD InternalKey.guiltyCombats
    let seenB := b.internalData.getNatD InternalKey.guiltyCombats
    if seenA != seenB then seenA > seenB else a.baseDamage < b.baseDamage

def stableShuffleCards (cards : List CardInstance) (rng : Rng) : List CardInstance × Rng :=
  Rng.unstableShuffle (nativeSort cardLt cards) rng

theorem stableShuffleCards_perm (cards : List CardInstance) (rng : Rng) :
    (stableShuffleCards cards rng).1.Perm cards :=
  (Rng.unstableShuffle_perm _ rng).trans (nativeSort_perm cardLt cards)

@[simp] theorem stableShuffleCards_length (cards : List CardInstance) (rng : Rng) :
    (stableShuffleCards cards rng).1.length = cards.length :=
  (stableShuffleCards_perm cards rng).length_eq

/-- Recycle the discard pile. With a run shuffle stream, apply the modeled fields of
    `CardModel.CompareTo` before shuffling (`CardPileCmd.Shuffle` → `StableShuffle`).
    The v1 replay path retains its original unsorted contract. -/
def shuffleDiscardIntoDraw (piles : PlayerPiles) (rng : Rng) (stable : Bool := false) : PlayerPiles × Rng :=
  let (shuffled, rng') := if stable then stableShuffleCards (piles.discard ++ piles.draw) rng
    else Rng.unstableShuffle (piles.draw ++ piles.discard) rng
  ({ piles with draw := shuffled, discard := [] }, rng')

/-- `PerfectFit.ModifyShuffleOrder` (`PerfectFit.cs:10–17`): on non-initial shuffles,
    each `PERFECT_FIT`-enchanted card present in the shuffled draw pile moves to index 0. -/
def applyPerfectFitShuffleOrder (cards : List CardInstance) : List CardInstance :=
  let isPerfectFit (c : CardInstance) : Bool :=
    c.enchantment.any (·.modelId == ModelId.mkEnchantment "PERFECT_FIT")
  let perfect := cards.filter isPerfectFit
  let rest := cards.filter (fun c => !isPerfectFit c)
  perfect.reverse ++ rest

/-- Resolve the actual shuffle once for both basic and interactive draws. The
    caller dispatches AfterShuffle when it has a hook interpreter. -/
def recycleCombatPiles (cs : CombatState) (pid : PlayerId) (piles : PlayerPiles) : CombatState :=
  let (raw, next) := shuffleDiscardIntoDraw piles (cs.shuffleRng.getD cs.rng) cs.shuffleRng.isSome
  let cards := applyPerfectFitShuffleOrder raw.draw
  let moved := cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun st =>
        addToCombatPile cs p { st with piles.draw := [], piles.discard := [] } .draw (.batch cards) }
  if cs.shuffleRng.isSome then { moved with shuffleRng := some next } else { moved with rng := next }

/-- `CardPileCmd.DrawInternal:1056–1064`. Moving a card and recording the draw
    are one step. A shuffle selection may have filled the hand or taken the last card. -/
def takeDrawTop (cs : CombatState) (pid : PlayerId) (turn : CombatTurnStamp)
    (fromHandDraw : Bool) (piles : PlayerPiles) : CombatState × Option CardInstance :=
  match piles.draw with
  | [] => (cs, none)
  | card :: rest =>
    if piles.hand.length ≥ PlayerPiles.maxCardsInHand then (cs, none) else
      let moved := cs.updatePlayer pid fun player =>
        { player with combatState := player.combatState.map fun pcs =>
            addToCombatPile cs player { pcs with piles.draw := rest } .hand (.bottom card) }
      (moved.recordHistory (.cardDrawn turn pid card.instanceId fromHandDraw card.cardType), some card)

/-- At most one recycle per attempt. The continuation reads the post-hook piles,
    never the draw order from before `AfterShuffle` (`CardPileCmd.cs:1047–1055`). -/
def drawOneM {m : Type → Type} [Monad m] (cs : CombatState) (pid : PlayerId)
    (turn : CombatTurnStamp) (fromHandDraw : Bool) (shuffle : PlayerPiles → m CombatState) :
    m (CombatState × Option CardInstance) := do
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, none)
  if !pcs.piles.draw.isEmpty || pcs.piles.discard.isEmpty then
    return takeDrawTop cs pid turn fromHandDraw pcs.piles
  if pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand then return (cs, none)
  let live ← shuffle pcs.piles
  if live.isEnding || live.deathEffectError.isSome then return (live, none)
  let some updated := (live.findPlayer pid).bind (·.combatState) | return (live, none)
  return takeDrawTop live pid turn fromHandDraw updated.piles

end Sts2Model.Command
