import Sts2Model.Core.Ids

namespace Sts2Model.Run

open Sts2Model.Core

/-- An active modifier's identity, including its optional character parameter.
    `ModifierModel.IsEquivalent` and `CharacterCards.IsEquivalent` distinguish
    two configured instances of the same model by this saved property. -/
structure ModifierSelection where
  id : ModelId
  character : Option ModelId := none
  deriving Repr, DecidableEq

/-- Account-gated encounter rewards, indexed by the number of matching map
    histories, not by floor. The actual catalogue belongs to Content. -/
structure TutorialOffer where
  cards : List ModelId
  potion : Option ModelId := none
  relic : Option ModelId := none
  deriving Repr, DecidableEq

structure TutorialTable where
  monsters : List TutorialOffer := []
  elites : List TutorialOffer := []
  bosses : List TutorialOffer := []
  treasure : List ModelId := []
  deriving Repr, DecidableEq

/-- One visible starting option at a time. Drawing random cards independently
    differs from cloning one roll, both in acquired cards and in RNG usage. -/
inductive StartingGrant where
  | draft | sealedDeck | blitz
  | randomCards (draws copies : Nat) (colorless replacesDeck : Bool)
  deriving Repr, DecidableEq

/-- Executable part of a checked custom/daily setup. Content resolves model
    identities once; the engine interprets only effects and their parameters. -/
structure RunRules where
  selections : List ModifierSelection := []
  custom : Bool := false
  firstRun : Bool := false
  startedWithNeow : Bool := true
  startingGrants : List (String × StartingGrant) := []
  removeAfterReplacement : Option ModelId := none
  freeTravel : Bool := false
  deadlyEvents : Bool := false
  bigGameHunter : Bool := false
  cursedRun : Bool := false
  midas : Bool := false
  nightTerrors : Bool := false
  vintage : Bool := false
  terminal : Bool := false
  deriving Repr, DecidableEq

/-- Number of visited points of each kind, accumulated across act changes. -/
structure PointCounts where
  unknown : Nat := 0
  monsters : Nat := 0
  elites : Nat := 0
  bosses : Nat := 0
  treasure : Nat := 0
  deriving Repr, DecidableEq

end Sts2Model.Run
