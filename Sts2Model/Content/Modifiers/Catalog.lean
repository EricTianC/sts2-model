import Sts2Model.Core.Enums
import Sts2Model.Core.Rng
import Sts2Model.Model.Modifier

namespace Sts2Model.Run

open Sts2Model.Core

/-- `ModelDb.cs:146–154,391–422`. These are draw orders, not alphabetical orders. -/
def modifierCharacters : List ModelId :=
  ["IRONCLAD", "SILENT", "REGENT", "NECROBINDER", "DEFECT", "FOOL"].map ModelId.mkCharacter

def goodModifiers : List ModelId :=
  ["DRAFT", "SEALED_DECK", "HOARDER", "SPECIALIZED", "INSANITY", "ALL_STAR",
   "FLIGHT", "VINTAGE", "CHARACTER_CARDS"].map ModelId.mkModifier

def badModifiers : List ModelId :=
  ["DEADLY_EVENTS", "CURSED_RUN", "BIG_GAME_HUNTER", "MIDAS", "MURDEROUS",
   "NIGHT_TERRORS", "TERMINAL"].map ModelId.mkModifier

/-- The only mutual-exclusion group, also the three `ClearsPlayerDeck` overrides. -/
def deckReplacementModifiers : List ModelId :=
  ["SEALED_DECK", "DRAFT", "INSANITY"].map ModelId.mkModifier

/-- The legacy save sentinel (`SaveUtil.cs:77`) is registered, but never selectable. -/
def registeredModifiers : List ModelId :=
  goodModifiers ++ badModifiers ++ [ModelId.mkModifier "DEPRECATED_MODIFIER"]

private def characterCards := ModelId.mkModifier "CHARACTER_CARDS"

/-- `NCustomRunModifiersList.cs:165–185`: manual ticks may include the player's own
    pool, locked characters' pools, and multiple distinct CharacterCards variants. -/
def customModifierOptions : List ModifierSelection :=
  (goodModifiers ++ badModifiers).flatMap fun id =>
    if id == characterCards then modifierCharacters.map fun c => ⟨id, some c⟩
    else [⟨id, none⟩]

theorem registeredModifiers_nodup : registeredModifiers.Nodup := by decide
theorem customModifierOptions_nodup : customModifierOptions.Nodup := by decide

/-- Check a proposed final set of tickboxes, returning `GetModifiersTickedOn` order,
    not the caller's click order. Validate the whole identity including saved parameters. -/
def validateCustomModifiers (xs : List ModifierSelection) : Except String (List ModifierSelection) :=
  if !xs.all customModifierOptions.contains then
    .error "unknown or misconfigured custom modifier"
  else if ¬xs.Nodup then
    .error "duplicate custom modifier"
  else if (xs.filter fun x => deckReplacementModifiers.contains x.id).length > 1 then
    .error "mutually exclusive deck replacements"
  else
    .ok (customModifierOptions.filter xs.contains)

/-- `NCustomRunModifiersList.cs:187–224`: unlike submitting a contradictory final
    selection, ticking a replacement automatically unticks the previous replacement. -/
def toggleCustomModifier (xs : List ModifierSelection) (box : ModifierSelection) :
    Except String (List ModifierSelection) := do
  let active ← validateCustomModifiers xs
  if active.contains box then return active.erase box
  let keep := if deckReplacementModifiers.contains box.id then
      active.filter fun x => !deckReplacementModifiers.contains x.id
    else active
  validateCustomModifiers (box :: keep)

/-- Inputs from the host or one client, in lobby order. `none` means all epochs as in
    `Player.unlockedEpochIds`. Standard max is the chosen character's stat in solo,
    and the account's multiplayer max in a party (`StartRunLobby.cs:345–366,596–669`). -/
structure CustomSeat where
  character : ModelId
  revealedEpochs : Option (List String) := none
  maxStandardAscension : Nat := 10
  maxBlitzAscension : Nat := 5
  deriving Repr, DecidableEq

private def CustomSeat.hasEpoch (s : CustomSeat) (epoch : String) : Bool :=
  s.revealedEpochs.all (·.contains epoch)

/-- `UnlockState.cs:61–87`, `NCharacterSelectButton.cs:372–385`. -/
private def CustomSeat.canSelect (s : CustomSeat) (id : ModelId) : Bool :=
  id == ModelId.mkCharacter "IRONCLAD" || s.hasEpoch (id.entry ++ "1_EPOCH")

private def validateCustomSeats (seats : List CustomSeat) : Except String Unit := do
  let host :: guests := seats | throw "missing custom host"
  if guests.length > 3 then throw "too many custom players"
  -- Only the local singleplayer/host submenu checks CustomAndSeedsEpoch.
  unless host.hasEpoch "CUSTOM_AND_SEEDS_EPOCH" do throw "custom runs locked"
  for seat in seats do
    unless modifierCharacters.contains seat.character && seat.canSelect seat.character do
      throw s!"unknown or locked custom character: {seat.character}"

/-- `NCustomRunScreen.cs:645–668,867–889`: Standard is always in the dropdown;
    Blitz and Dread require unanimous epoch unlocks. Dread forces A10 even when
    the shared Standard limit is lower. The custom flag is not itself a GameMode. -/
def validateCustomSetup (config : RunConfig) (seats : List CustomSeat) (xs : List ModifierSelection) :
    Except String (List ModifierSelection) := do
  config.validate
  validateCustomSeats seats
  let solo := seats.length == 1
  for seat in seats do
    match config.mode with
    | .daily => throw "Daily is not a custom mode"
    | .standard =>
      if config.ascension > seat.maxStandardAscension ||
          (solo && config.ascension > 0 && !seat.hasEpoch (seat.character.entry ++ "4_EPOCH")) then
        throw "custom Standard ascension locked"
    | .blitz =>
      unless seat.hasEpoch "BLITZ_EPOCH" && config.ascension ≤ seat.maxBlitzAscension do
        throw "custom Blitz mode or ascension locked"
    | .dread =>
      unless seat.hasEpoch "DREAD_EPOCH" do throw "custom Dread mode locked"
  validateCustomModifiers xs

private def drawGood (pool available : List ModelId) (rng : Rng) :
    Except String (ModifierSelection × Rng) := do
  let (some id, rng) := rng.nextItem pool | throw "not enough good modifiers"
  if id != characterCards then return (⟨id, none⟩, rng)
  let (some character, rng) := rng.nextItem available | throw "no character pool available"
  return (⟨id, some character⟩, rng)

/-- `ModifierModel.cs:166–214`. CharacterCards consumes its extra draw immediately
    on selection. Remove the first canonical model and its whole exclusion group
    without shuffling the surviving list. The bad modifier is an independent draw. -/
def pick2Good1Bad (rng : Rng) (excludedCharacters : List ModelId) :
    Except String (List ModifierSelection × Rng) := do
  let available := modifierCharacters.filter fun c => !excludedCharacters.contains c
  let pool := if available.isEmpty then goodModifiers.erase characterCards else goodModifiers
  let (first, rng) ← drawGood pool available rng
  let remaining := if deckReplacementModifiers.contains first.id then
      pool.filter fun id => !deckReplacementModifiers.contains id
    else pool.erase first.id
  let (second, rng) ← drawGood remaining available rng
  let (some bad, rng) := rng.nextItem badModifiers | throw "no bad modifiers"
  return ([first, second, ⟨bad, none⟩], rng)

/-- `NCustomRunScreen.cs:543–568`. The caller supplies the current chaotic stream,
    not the run seed. Only solo rerolls a character, before picking modifiers.
    Host and solo both read back in tickbox order (`SetTickedModifiers`). -/
def randomizeCustom (seats : List CustomSeat) (rng : Rng) :
    Except String (List ModelId × List ModifierSelection × Rng) := do
  validateCustomSeats seats
  let (characters, rng) ← match seats with
    | [solo] => do
      let (some c, rng) := rng.nextItem (modifierCharacters.filter solo.canSelect)
        | throw "no unlocked custom character"
      pure ([c], rng)
    | _ => pure (seats.map (·.character), rng)
  let (picked, rng) ← pick2Good1Bad rng characters
  return (characters, customModifierOptions.filter picked.contains, rng)

end Sts2Model.Run
