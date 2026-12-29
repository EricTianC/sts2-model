import Sts2Model.Content.Encounters.Ancients

namespace Sts2Tests.AncientModeTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

private def owner : Player :=
  { playerId := 1, creatureId := 101, characterId := ironcladCharacterId }

-- The active player occupies the last slot; companions are not part of the
-- owner's unlock state. Event vectors use native xxHash64 + Xoshiro draws.
private def start (act : Nat) (seed : UInt64) (slot : Nat := 0) (p : Player := owner)
    (cfg : RunConfig := ⟨.blitz, 0⟩) (mods : List String := []) : Expedition :=
  let route : ActMap :=
    { startPoint := ⟨3,0⟩, bossPoint := ⟨3,2⟩
      points := [⟨⟨3,0⟩, .ancient, [⟨3,1⟩]⟩, ⟨⟨3,1⟩, .monster, []⟩] }
  let modifiers := mods.map ModelId.mkModifier
  { currentHp := 37, maxHp := 81, actCount := 3, playerSlot := slot
    companions := (List.range slot).map fun i => { owner with playerId := 2+i, creatureId := 102+i }
    nav := { actMap := route, currentCoord := route.startPoint
             playerRngs := [(p.playerId, { rewards := some (Rng.ofSeed 31) })]
             rules := { selections := modifiers.map (⟨·, none⟩), custom := !mods.isEmpty && cfg.mode != .daily }
             runState := { currentActIndex := act, runSeed := seed, players := [p], modifiers
                           gameMode := cfg.mode, ascensionLevel := cfg.ascension
                           rngSet := RunRngSet.fromNativeSeed seed } } }

private def visit (s : Expedition) (id : String) := s.enterNativeAncient { ancient := some id }

private def relics (xs : List String) := xs.map ModelId.mkRelic

private def shown (s : Expedition) (expected : List ModelId) (payload : Option ModelId := none) : Bool :=
  match s.phase with
  | .ancient (.choosing _ offers _ data) => offers == expected && data == payload
  | _ => false

private def refills : Except String Bool := do
  let deck ← (List.range 5).mapM fun i =>
    (instantiateCard "STRIKE_IRONCLAD" 1 (i+1)).elim (.error "missing Strike") .ok
  let short := start 1 2 (p := { owner with deck := deck.take 4 })
  let full := start 1 2 (p := { owner with deck })
  let pael ← visit short "PAEL"
  let tez ← visit (start 1 4 (p := { owner with deck })) "TEZCATARA"
  return shown pael (relics ["PAELS_FLESH", "PAELS_LEGION", "PAELS_HORN"]) &&
    shown (← visit full "PAEL") (relics ["PAELS_FLESH", "PAELS_TOOTH", "PAELS_EYE"]) &&
    shown tez (relics ["NUTRITIOUS_SOUP", "STORYBOOK", "YUMMY_COOKIE"]) &&
    pael.nav.runState.rngSet == short.nav.runState.rngSet && pael.nav.playerRngs == short.nav.playerRngs &&
    !(short.enterPael (relics ["PAELS_FLESH", "PAELS_HORN", "PAELS_LEGION"])).isOk &&
    !(short.enterPael (relics ["PAELS_FLESH", "PAELS_LEGION", "PAELS_FLESH"])).isOk &&
    !(full.enterPael (relics ["PAELS_FLESH", "PAELS_WING", "PAELS_EYE"])).isOk

private def party : Except String Bool := do
  let locked := start 1 0 2 { owner with unlockedEpochIds := some [] }
  let one := start 1 0 3 { owner with unlockedEpochIds := some ["REGENT1_EPOCH"] }
  let sea := ModelId.mkRelic "SEA_GLASS"
  let choices := [sea, ModelId.mkRelic "RADIANT_PEARL", orobasLockedOption]
  let nonu := start 2 0 3
  return shown (← visit (start 2 0 1) "TANX") (relics ["CLAWS", "IRON_CLUB", "TANXS_WHISTLE"]) &&
    shown (← visit (start 2 0 2) "VAKUU") (relics ["FIDDLE", "DISTINGUISHED_CAPE", "CHOICES_PARADOX"]) &&
    shown (← visit nonu "NONUPEIPE") (relics ["BRILLIANT_SCARF", "DELICATE_FROND", "GLITTER"]) &&
    !(nonu.enterNonupeipe (relics ["FUR_COAT", "DELICATE_FROND", "GLITTER"])).isOk &&
    shown (← visit locked "OROBAS") [sea, ModelId.mkRelic "ALCHEMICAL_COFFER", orobasLockedOption]
      (some ironcladCharacterId) &&
    shown (← visit one "OROBAS") choices (some regentCharacterId) &&
    !(one.enterResolvedAncient "OROBAS" choices (some ironcladCharacterId)).isOk &&
    !(one.enterResolvedAncient "OROBAS" [sea, ModelId.mkRelic "DRIFTWOOD", orobasLockedOption]
      (some regentCharacterId)).isOk

private def darv : Except String Bool := do
  let custom := start 1 2 (mods := ["INSANITY"])
  let daily := start 2 2 (cfg := ⟨.daily, 0⟩) (mods := ["SEALED_DECK", "SPECIALIZED", "MURDEROUS"])
  let dread := start 1 2 (cfg := ⟨.dread, 10⟩) (mods := ["DRAFT"])
  let dominion := some (ModelId.mkDominion "VANTOM_DOMINION")
  let v ← visit { dread with nav.runState.dominion := dominion } "DARV"
  let tome ← visit (start 2 2) "DARV"
  return shown (← visit custom "DARV") (relics ["SOZU", "EMPTY_CAGE", "SNECKO_EYE"]) &&
    shown (← visit daily "DARV") (relics ["CALLING_BELL", "RUNIC_PYRAMID", "EMPTY_CAGE"]) &&
    shown v (relics ["ASTROLABE", "ECTOPLASM", "EMPTY_CAGE"]) &&
    v.nav.runState.dominion == dominion && v.currentHp == 72 &&
    shown tome (relics ["RUNIC_PYRAMID", "PANDORAS_BOX", "DUSTY_TOME"]) (some (ModelId.mkCard "CORRUPTION")) &&
    (tome.nav.rngsFor 1).rewards.any (·.counter == 1) &&
    !(daily.enterResolvedAncient "DARV" (relics ["PANDORAS_BOX", "RUNIC_PYRAMID", "EMPTY_CAGE"])).isOk &&
    !(custom.enterResolvedAncient "DARV" (relics ["BLACK_STAR", "RUNIC_PYRAMID", "EMPTY_CAGE"])).isOk

def allAncientModeTests : List (String × Bool) :=
  [ ("blitz_ancient_empty_pool_compaction_and_refill", refills.toOption == some true)
  , ("blitz_ancient_party_slot_unlocks_and_shuffle", party.toOption == some true)
  , ("darv_deck_replacement_before_blitz_filter_and_tome", darv.toOption == some true) ]

end Sts2Tests.AncientModeTests
