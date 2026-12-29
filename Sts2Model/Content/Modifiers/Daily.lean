import Std.Time.Date.PlainDate
import Sts2Model.Content.Modifiers.Catalog

namespace Sts2Model.Run

open Sts2Model.Core

/-- Calendar fields of `NDailyRunScreen.GetServerRelativeTime`, not the local time
    zone of the computer running the simulation. -/
structure DailyDate where
  year : Nat
  month : Nat
  day : Nat
  deriving Repr, DecidableEq

/-- `TimeServer.cs:49` uses Unix seconds (UTC). Supply the adjusted server clock
    at setup, including time elapsed since receipt (`NDailyRunScreen.cs:432–435`). -/
def DailyDate.ofServerTime (unixSeconds : Int) : DailyDate :=
  let d := Std.Time.PlainDate.ofEpochDay (.ofInt (unixSeconds / 86400))
  ⟨d.year.toInt.toNat, d.month.toNat, d.day.toNat⟩

private def padded (width value : Nat) : String :=
  let digits := toString value
  String.ofList (List.replicate (width - digits.length) '0') ++ digits

/-- `DailyRunUtility.cs:68–81`. The date portion contains no letters affected by
    `SeedHelper.CanonicalizeSeed`. Reject impossible dates rather than clipping. -/
def DailyDate.seedDate (d : DailyDate) : Except String String := do
  unless 1 ≤ d.year && d.year ≤ 9999 do throw "invalid daily year"
  if hm : d.month ≥ 1 ∧ d.month ≤ 12 then
    if hd : d.day ≥ 1 ∧ d.day ≤ 31 then
      if (Std.Time.PlainDate.ofYearMonthDay? (.ofNat d.year) (.ofNat d.month hm)
          (.ofNat d.day hd)).isSome then
        return s!"{padded 2 d.day}_{padded 2 d.month}_{padded 4 d.year}"
  throw "invalid daily date"

/-- `DailyRunUtility.TryGetDailySeedDate`: a joining client uses the host seed's
    first ten characters, even when its own clock has already crossed midnight. -/
def DailyDate.ofSeed? (seed : String) : Option DailyDate := do
  let date := (seed.take 10).toString
  let [day, month, year] := date.splitOn "_" | none
  let d : DailyDate := ⟨← year.toNat?, ← month.toNat?, ← day.toNat?⟩
  guard (d.seedDate.toOption == some date)
  return d

/-- Lobby-order samples *with replacement*. No filtering by the player's character
    unlocks. The nonempty native roster makes `NextItem` total here. -/
def dailyCharacters (rng : Rng) : Nat → List ModelId
  | 0 => []
  | n + 1 =>
    let draw := rng.nextInt modifierCharacters.length
    have h := rng.nextInt_lt (n := modifierCharacters.length) (by decide)
    modifierCharacters[draw.1] :: dailyCharacters draw.2 n

/-- Daily lobby selection before the singleplayer progress cap at embark. -/
structure DailySetup where
  private mk ::
  seed : String
  config : RunConfig
  characters : List ModelId
  modifiers : List ModifierSelection
  modifierDraws : Nat
  deriving Repr, DecidableEq

/-- `NDailyRunScreen.cs:442–484`: the **date alone** seeds three child streams.
    The host picks modifiers against the lobby characters *before* SetLocalCharacter.
    Each peer uses the roll at its own position; here we return all positions. -/
private def rollDaily (date : DailyDate) (count : Nat) (previous : Option (List ModelId)) :
    Except String DailySetup := do
  unless 1 ≤ count && count ≤ 4 do throw "expected 1–4 daily players"
  let day ← date.seedDate
  let root := Rng.ofSeed (xxh64String day)
  let (characterSeed, root) := root.nextULong
  let (ascensionSeed, root) := root.nextULong
  let (modifierSeed, _) := root.nextULong
  let characters := dailyCharacters (Rng.ofSeed characterSeed) count
  let (ascension, _) := (Rng.ofSeed ascensionSeed).nextInt 11
  let excluded := match previous with
    | some lobby => lobby
    | none => if count == 1 then characters else characters.dropLast ++ [ModelId.mkCharacter "IRONCLAD"]
  let (modifiers, rng) ← pick2Good1Bad (Rng.ofSeed modifierSeed) excluded
  -- CanonicalizeSeed uppercases the trailing p. Only the actual run seed uses count.
  return ⟨s!"{day}_{count}P", ⟨.daily, ascension⟩, characters, modifiers, rng.counter⟩

/-- Fresh lobby with successive joins. The host is rolled twice on opening (first
    PlayerConnected, then SetupLobbyForHostOrSingleplayer). Each joining player is
    initially Ironclad; PlayerChanged does not reroll modifiers. See `StartRunLobby.cs:
    234–242,301–333,934–962` and `NDailyRunScreen.cs:419–422,548–565`. -/
def dailySetup (date : DailyDate) (playerCount : Nat) : Except String DailySetup :=
  rollDaily date playerCount none

/-- One host setup for a specific lobby snapshot, including disconnects, day changes
    or overlapping joins. Pass `Players` in list order, not sorted by NetId/slot. -/
def dailySetupForLobby (date : DailyDate) (previous : List ModelId) : Except String DailySetup := do
  unless previous.all modifierCharacters.contains do throw "unknown daily lobby character"
  rollDaily date previous.length (some previous)

/-- Only the singleplayer/host menu checks DailyRunEpoch. `StartRunLobby.cs:563–577`
    caps solo at the rolled character's MaxAscension when beginning a run. The host
    roll is *not* capped by any player's multiplayer progress on a fresh join. -/
def admitDaily (setup : DailySetup) (hostEpochs : Option (List String)) (soloMaxAscension : Nat) :
    Except String DailySetup := do
  unless hostEpochs.all (·.contains "DAILY_RUN_EPOCH") do throw "daily runs locked"
  if setup.characters.length == 1 then
    return { setup with config := ⟨.daily, min setup.config.ascension soloMaxAscension⟩ }
  return setup

end Sts2Model.Run
