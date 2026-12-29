import Sts2Model.Content.Encounters.ModeMaps
import Sts2Model.Content.Cards.Special
import Sts2Model.Content.Relics.Run

namespace Sts2Tests.ModeMapTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def seed := xxh64String "05MF1ERX5VEU"

private def generate (profile : RunConfig) (index seats : Nat) (hunter neow : Bool)
    (quest := false) (compass := false) : Except String (ActMap × Nat × Option Nat) := do
  let some spec := [(⟨15,.gaussian 7,false⟩ : StandardMapSpec),⟨14,.gaussian 6,true⟩,⟨13,.uniform,true⟩][index]?
    | throw "missing map spec"
  let deck ← if quest then do
      let some card := specialCards.find? (·.id == "SPOILS_MAP") | throw "missing map quest"
      pure [card.instantiate 1 1]
    else pure []
  let relics : List RelicInstance := if compass then [{ modelId := .mkRelic "GOLDEN_COMPASS" }] else []
  let players : List Player := (List.range seats).map fun i =>
    { playerId := i+1, creatureId := i, characterId := .mkCharacter "SILENT"
      deck := if i == 0 then deck else [], relics := if i+1 == seats then relics else [] }
  let state : RunState :=
    { runSeed := seed, rngSet := .fromNativeSeed seed, players
      currentActIndex := index, gameMode := profile.mode, ascensionLevel := profile.ascension }
  let (nav,rng,spoils) ← modeActMap state (index == 2 && profile.has .doubleBoss) spec hunter neow
    (fun m => { runState := state, actMap := m, currentCoord := m.startPoint,
                eventOnlyAct := if compass then some index else none }) vanillaRunRelicRegistry
  unless nav.runState.rngSet == state.rngSet do throw "map consumed run streams"
  return (nav.actMap, rng.counter, spoils.map (·.counter))

private def blitz (level index seats : Nat) : Except String Bool := do
  let (m, draws, quest) ← generate ⟨.blitz,level⟩ index seats false false
  return draws == 0 && quest.isNone && m.mapLength == 7 && m.bossPoint == ⟨3,7⟩ &&
    m.secondBossPoint.isNone && m.points.map (·.pointType) ==
      [.ancient,.monster,.monster,.shop,.elite,.treasure,.restSite,.boss] &&
    (List.range 7).all fun row => m.hasEdge ⟨3,row⟩ ⟨3,row+1⟩

private def tutorial : Except String Bool := do
  let (m, draws, _) ← generate (.standard 0) 0 1 false false
  let some start := m.getPoint m.startPoint | throw "missing opening combat"
  return draws == 121 && start.pointType == .monster && start.children.length ≥ 2 &&
    start.children.all fun c => c.row == 1 && (m.getPoint c).any (·.pointType == .monster)

/-- Lean regression checkpoints for the independent second pass. A0's five
    elites become twelve, A1's eight become twenty. In four-seat Glory only
    six of the original eight survive, so the modifier asks for fifteen. -/
private def hunter (profile : RunConfig) (index seats draws elites early rests unknowns : Nat) :
    Except String Bool := do
  let (m, consumed, quest) ← generate profile index seats true true
  let count := fun k => m.points.countP fun p => p.pointType == k && StandardMap.modifiable m p
  return consumed == draws && quest.isNone && count .elite == elites && count .restSite == rests &&
    count .unknown == unknowns && count .shop == 3 &&
    (m.points.countP fun p => p.pointType == .elite && p.coord.row < 6) == early &&
    (m.getPoint m.startPoint).any (·.pointType == .ancient) &&
    (m.getPoint m.bossPoint).any (·.children == m.secondBossPoint.toList) &&
    m.secondBossPoint.isSome == (index == 2 && profile.has .doubleBoss) &&
    m.points.any fun p => p.pointType == .elite &&
      p.children.any fun c => (m.getPoint c).any (·.pointType == .elite)

/-- The modifier sees the hourglass, not the original act. A later path relic
    instead prevents the second hourglass draw; late quest binding sees its treasure. -/
private def spoils (compass : Bool) : Except String Bool := do
  let (m, draws, quest) ← generate ⟨.daily,10⟩ 1 2 true false true compass
  let some treasure := m.firstTreasureCoord? | throw "missing quest treasure"
  let count := m.points.countP (·.pointType == .elite)
  return draws == 101 && (m.getPoint m.startPoint).any (·.pointType == .ancient) &&
    m.questsAt treasure == [.mkCard "SPOILS_MAP"] &&
    if compass then quest == some 78 && treasure == ⟨3,7⟩ && m.mapLength == 16 && count == 2
    else quest == some 82 && treasure == ⟨3,7⟩ && m.mapLength == 14 && count == 19

def allModeMapTests : List (String × Bool) :=
  [ ("blitz_first_act_no_neow_epoch", blitz 0 0 1)
  , ("blitz_last_act_party_unshortened", blitz 5 2 4)
  , ("tutorial_enters_monster_before_row_one", tutorial)
  , ("hunter_standard_half_even_reseed", hunter (.standard 0) 0 1 115 12 5 7 12)
  , ("hunter_daily_swarming_early_elites", hunter ⟨.daily,1⟩ 0 1 117 20 9 7 12)
  , ("hunter_party_actual_counts_double_boss", hunter ⟨.daily,10⟩ 2 4 92 15 9 6 10)
  , ("hunter_after_quest_before_markers", spoils false)
  , ("hunter_leaves_golden_path_intact", spoils true) ]
    |>.map fun (name, result) => (name, result.toOption == some true)

end Sts2Tests.ModeMapTests
