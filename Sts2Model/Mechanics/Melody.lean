import Sts2Model.Model.State

namespace Sts2Model.Mechanics

open Sts2Model.Core Sts2Model.Model

/-- Result of walking this turn's `CardPlayStarted` and `MelodiesLost` entries for a player.
    Ref: `reference/sts2/MegaCrit.Sts2.Core.Commands/MelodyCmd.cs` (`MelodyWalk`, `Walk`). -/
structure MelodyWalk where
  held        : List CardTag := []
  resets      : Nat := 0
  reachedPlay : Bool := false
  deriving Repr, DecidableEq, Inhabited

private def isMelodyCardTag : CardTag → Bool
  | .wah | .cho | .ki => true
  | _ => false

private def addMelodyTags (held : List CardTag) (tags : List CardTag) : List CardTag :=
  tags.foldl (fun acc t => if isMelodyCardTag t && !acc.contains t then acc ++ [t] else acc) held

/-- `MelodyCmd.Walk(player, stopAt)`: walks this turn's `CardPlayStarted` and `MelodiesLost`
    history entries in order, stopping immediately before `stopAt` when matched by `playId`. -/
def walkMelodies (cs : CombatState) (pid : PlayerId) (stopAt : Option CardPlay := none) : MelodyWalk :=
  let rec go (i : Nat) (held : List CardTag) (resets : Nat) : MelodyWalk :=
    if h : i < cs.history.size then
      match cs.history[i] with
      | .melodiesLost turn owner =>
          if owner == pid && cs.matchesTurnStamp turn then
            go (i + 1) [] (resets + 1)
          else go (i + 1) held resets
      | .cardPlayStarted turn play tags =>
          if play.playerId == pid && cs.matchesTurnStamp turn then
            if stopAt.any (fun target => target.playId.isSome && play.playId == target.playId) then
              { held, resets, reachedPlay := true }
            else
              go (i + 1) (addMelodyTags held tags) resets
          else go (i + 1) held resets
      | _ => go (i + 1) held resets
    else
      { held, resets, reachedPlay := false }
  go 0 [] 0

/-- `MelodyCmd.HasMelody` / `HasWahMelody` / `HasChoMelody` / `HasKiMelody`. -/
def playedAnyTagThisTurn (cs : CombatState) (pid : PlayerId) (wanted : List CardTag) : Bool :=
  let held := (walkMelodies cs pid none).held
  wanted.any held.contains

def playedTagThisTurn (cs : CombatState) (pid : PlayerId) (tag : CardTag) : Bool :=
  playedAnyTagThisTurn cs pid [tag]

/-- `MelodyCmd.MelodyCount`: number of distinct melody tags currently held since the latest reset. -/
def melodiesThisTurn (cs : CombatState) (pid : PlayerId) : Nat :=
  let held := (walkMelodies cs pid none).held
  (if held.contains .wah then 1 else 0) +
  (if held.contains .cho then 1 else 0) +
  (if held.contains .ki then 1 else 0)

/-- `MelodyCmd.MelodyCardsPlayedThisTurn` counts each finished play once. -/
def melodyCardsPlayedThisTurn (cs : CombatState) (pid : PlayerId) : Nat :=
  cs.history.countP fun
    | .cardPlayFinished turn play tags _ _ =>
        play.playerId == pid && (tags.contains .wah || tags.contains .cho || tags.contains .ki) && cs.matchesTurnStamp turn
    | _ => false

/-- `MelodyCmd.IsFirstPlayOfMelody(cardPlay, cardTag)`. -/
def isFirstMelodyPlayThisTurn (cs : CombatState) (play : CardPlay) (tag : CardTag) : Bool :=
  let w := walkMelodies cs play.playerId (some play)
  let cardTags : List CardTag :=
    match cs.history.find? (fun
      | .cardPlayStarted turn p _ =>
          p.playerId == play.playerId && play.playId.isSome && p.playId == play.playId && cs.matchesTurnStamp turn
      | _ => false) with
    | some (.cardPlayStarted _ _ tags) => tags
    | _ => []
  w.reachedPlay && cardTags.contains tag && !w.held.contains tag

/-- `MelodyCmd.AllMelodiesCompletion(player)`: reset index if all 3 melodies are currently held. -/
def allMelodiesCompletionPlayer (cs : CombatState) (pid : PlayerId) : Option Nat :=
  let w := walkMelodies cs pid none
  if w.held.length == 3 then some w.resets else none

/-- `MelodyCmd.AllMelodiesCompletion(cardPlay)`: reset index if `play` completes or is in all 3 melodies. -/
def allMelodiesCompletionPlay (cs : CombatState) (play : CardPlay) (cardTags : List CardTag) : Option Nat :=
  let w := walkMelodies cs play.playerId (some play)
  let combined := if w.reachedPlay then addMelodyTags w.held cardTags else w.held
  if combined.length == 3 then some w.resets else none

/-- `MelodyCmd.LoseAll(player)`: records a `MelodiesLost` reset marker in combat history. -/
def loseAllMelodies (cs : CombatState) (pid : PlayerId) : CombatState :=
  cs.recordHistory (.melodiesLost cs.turnStamp pid)

def lullabyPowerId : ModelId := ModelId.mkPower "LULLABY_POWER"

def violentChordPowerId : ModelId := ModelId.mkPower "VIOLENT_CHORD_POWER"

def tunePowerId : ModelId := ModelId.mkPower "TUNE_POWER"

/-- In v0.115.0 Tune triggers in `AfterCardPlayed` on `Ki`, not at turn end. -/
def tuneTurnNeedsHistory (_cs : CombatState) : Bool := false

/-- Apply and observe use the same three distinct held tags. -/
def completedMelody (cs : CombatState) (pid : PlayerId) : Bool :=
  (allMelodiesCompletionPlayer cs pid).isSome

def melodyListenerNeedsHistory (cs : CombatState) (card : CardInstance) : Bool :=
  card.modelId == ModelId.mkCard "LULLABY" ||
    ((cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId)).any fun c =>
      c.powers.any fun power =>
        power.modelId == lullabyPowerId ||
        (power.modelId == violentChordPowerId && card.tags.contains .wah) ||
        (power.modelId == tunePowerId && card.tags.contains .ki)

inductive MelodyDiscount where
  | distinct
  | wahOrKi

def melodyDiscount (mid : ModelId) : Option MelodyDiscount :=
  if mid == ModelId.mkCard "CODA" then some .distinct
  else if mid == ModelId.mkCard "CHO_LIMBS" then some .wahOrKi
  else none

def MelodyDiscount.amount (discount : MelodyDiscount) (cs : CombatState) (pid : PlayerId) : Nat :=
  match discount with
  | .distinct => 2 * melodiesThisTurn cs pid
  | .wahOrKi => if playedAnyTagThisTurn cs pid [.wah, .ki] then 2 else 0

/-- The native discounts do not read history if the cost reaching normal hooks is nonpositive. -/
def melodyCostNeedsHistory (card : CardInstance) : Bool :=
  (melodyDiscount card.modelId).isSome && !card.isCanonical && !card.energyCost.costsX &&
    card.energyCost.getWithModifiers false CostModifiers.localOnly > 0

end Sts2Model.Mechanics
