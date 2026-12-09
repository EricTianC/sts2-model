import Sts2Model.Model.State

namespace Sts2Model.Mechanics

open Sts2Model.Core Sts2Model.Model

/-- `MelodyCmd.PlayedThisTurn`: only completed plays by this player in the current turn. -/
def playedAnyTagThisTurn (cs : CombatState) (pid : PlayerId) (wanted : List CardTag) : Bool :=
  cs.history.any fun
    | .cardPlayFinished turn play tags _ _ =>
        play.playerId == pid && wanted.any tags.contains && cs.matchesTurnStamp turn
    | _ => false

def playedTagThisTurn (cs : CombatState) (pid : PlayerId) (tag : CardTag) : Bool :=
  playedAnyTagThisTurn cs pid [tag]

/-- `MelodyCmd.MelodiesThisTurn` counts distinct tags, not cards. -/
def melodiesThisTurn (cs : CombatState) (pid : PlayerId) : Nat :=
  (if playedTagThisTurn cs pid .wah then 1 else 0) +
  (if playedTagThisTurn cs pid .cho then 1 else 0) +
  (if playedTagThisTurn cs pid .ki then 1 else 0)

/-- `MelodyCmd.MelodyCardsPlayedThisTurn` counts each finished play once. -/
def melodyCardsPlayedThisTurn (cs : CombatState) (pid : PlayerId) : Nat :=
  cs.history.countP fun
    | .cardPlayFinished turn play tags _ _ =>
        play.playerId == pid && (tags.contains .wah || tags.contains .cho || tags.contains .ki) && cs.matchesTurnStamp turn
    | _ => false

/-- `MelodyCmd.IsFirstPlayThisTurn` checks identity in the started, not finished, history. -/
def isFirstMelodyPlayThisTurn (cs : CombatState) (play : CardPlay) (tag : CardTag) : Bool :=
  match cs.history.find? (fun e =>
    match e with
    | .cardPlayStarted turn p tags => p.playerId == play.playerId && tags.contains tag && cs.matchesTurnStamp turn
    | _ => false) with
  | some (.cardPlayStarted _ p _) => play.playId.isSome && p.playId == play.playId
  | _ => false

def lullabyPowerId : ModelId := ModelId.mkPower "LULLABY_POWER"

def violentChordPowerId : ModelId := ModelId.mkPower "VIOLENT_CHORD_POWER"

def tunePowerId : ModelId := ModelId.mkPower "TUNE_POWER"

def freeCardPowerId : ModelId := ModelId.mkPower "FREE_CARD_POWER"

/-- Strict trace admission: Tune reads the owner's current turn's completed history. -/
def tuneTurnNeedsHistory (cs : CombatState) : Bool :=
  cs.isInProgress && !cs.isEnding && cs.currentSide == .player && !cs.historyComplete &&
    cs.players.any fun p => (cs.findCreature p.creatureId).any (·.hasPower tunePowerId)

/-- Apply and observe use the same three distinct completed tags. -/
def completedMelody (cs : CombatState) (pid : PlayerId) : Bool :=
  melodiesThisTurn cs pid == 3

def melodyListenerNeedsHistory (cs : CombatState) (card : CardInstance) : Bool :=
  card.modelId == ModelId.mkCard "LULLABY" ||
    ((cs.findPlayer card.ownerId).bind (fun p => cs.findCreature p.creatureId)).any fun c =>
      c.powers.any fun power =>
        (power.modelId == lullabyPowerId && !power.internalData.getBoolD InternalKey.lullabyTriggered false) ||
        (power.modelId == violentChordPowerId && card.tags.contains .wah)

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
