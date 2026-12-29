import Sts2Model.Content.Modifiers.Daily

namespace Sts2Tests.DailyTests

open Sts2Model.Core Sts2Model.Run

private def choice (entry : String) : ModifierSelection := ⟨.mkModifier entry, none⟩
private def cards (entry : String) : ModifierSelection :=
  ⟨.mkModifier "CHARACTER_CARDS", some (.mkCharacter entry)⟩

-- v0.115.0 sts2.dll: DailyRunUtility, StringHelper, Rng, ModelDb and
-- ModifierModel.Pick2Good1Bad called in NDailyRunScreen.SetupLobbyParams order.
private def leapDaySolo : Bool := Id.run do
  let date := DailyDate.ofServerTime 1709251199
  let .ok rolled := dailySetup date 1 | return false
  let .ok capped := admitDaily rolled (some ["DAILY_RUN_EPOCH"]) 3 | return false
  return rolled.seed == "29_02_2024_1P" && rolled.config == ⟨.daily, 10⟩ &&
    rolled.characters == [.mkCharacter "SILENT"] && rolled.modifierDraws == 4 &&
    rolled.modifiers == [cards "DEFECT", choice "SEALED_DECK", choice "CURSED_RUN"] &&
    capped.config == ⟨.daily, 3⟩ && capped.modifiers == rolled.modifiers &&
    !(admitDaily rolled (some []) 10).isOk &&
    DailyDate.ofServerTime 1709251200 == ⟨2024, 3, 1⟩ && DailyDate.ofSeed? rolled.seed == some date &&
    !(dailySetup ⟨2025, 2, 29⟩ 1).isOk && !(dailySetup date 5).isOk

private def hostAndJoiningPlayers : Bool := Id.run do
  let .ok first := dailySetup ⟨2026, 1, 1⟩ 1 | return false
  let day : DailyDate := ⟨2026, 1, 2⟩
  let .ok solo := dailySetup day 1 | return false
  let .ok party := dailySetup day 4 | return false
  let .ok refreshed := dailySetupForLobby day party.characters | return false
  let others := [choice "INSANITY", choice "DEADLY_EVENTS"]
  return first.modifiers == [choice "INSANITY", choice "FLIGHT", choice "DEADLY_EVENTS"] &&
    first.modifierDraws == 3 && solo.modifiers == cards "IRONCLAD" :: others &&
    party.seed == "02_01_2026_4P" && party.config == ⟨.daily, 1⟩ &&
    party.characters == ["DEFECT", "NECROBINDER", "NECROBINDER", "FOOL"].map ModelId.mkCharacter &&
    party.modifiers == cards "SILENT" :: others && party.modifierDraws == 4 &&
    (admitDaily party none 0).toOption == some party &&
    refreshed.modifiers == cards "IRONCLAD" :: others && refreshed.characters == party.characters

private def customAdmission : Bool := Id.run do
  let host : CustomSeat := {
    character := .mkCharacter "IRONCLAD"
    revealedEpochs := some ["CUSTOM_AND_SEEDS_EPOCH", "BLITZ_EPOCH", "DREAD_EPOCH"] }
  let guest : CustomSeat := {
    character := .mkCharacter "SILENT"
    maxStandardAscension := 3
    maxBlitzAscension := 2
    revealedEpochs := some ["SILENT1_EPOCH", "DREAD_EPOCH", "BLITZ_EPOCH"] }
  let party := [host, guest]
  let boxes := [cards "FOOL", choice "DRAFT", cards "IRONCLAD"]
  let ordered := [choice "DRAFT", cards "IRONCLAD", cards "FOOL"]
  let replaced := choice "INSANITY" :: ordered.tail
  return (validateCustomSetup ⟨.dread, 10⟩ party boxes).toOption == some ordered &&
    (toggleCustomModifier boxes (choice "INSANITY")).toOption == some replaced &&
    !(validateCustomModifiers (choice "INSANITY" :: boxes)).isOk &&
    !(validateCustomModifiers (cards "FOOL" :: boxes)).isOk &&
    !(validateCustomModifiers [choice "CHARACTER_CARDS"]).isOk &&
    !(validateCustomModifiers [choice "DEPRECATED_MODIFIER"]).isOk &&
    !(validateCustomSetup ⟨.daily, 1⟩ party []).isOk &&
    !(validateCustomSetup (.standard 1) [host] []).isOk &&
    (validateCustomSetup (.standard 3) party []).isOk &&
    !(validateCustomSetup (.standard 4) party []).isOk &&
    (validateCustomSetup ⟨.blitz, 2⟩ party []).isOk &&
    !(validateCustomSetup ⟨.blitz, 3⟩ party []).isOk &&
    !(validateCustomSetup ⟨.blitz, 0⟩ [host, { guest with revealedEpochs := some ["SILENT1_EPOCH"] }] []).isOk &&
    !(validateCustomSetup (.standard 0) [guest] []).isOk &&
    !(validateCustomSetup (.standard 0) [{ host with character := .mkCharacter "REGENT" }] []).isOk

-- Same chaotic stream, different solo/MP consumption. UI reads back in menu order,
-- e.g. native seed 10 draws CHARACTER_CARDS:NECROBINDER *before* DRAFT.
private def customRandomization : Bool := Id.run do
  let host : CustomSeat := {
    character := .mkCharacter "IRONCLAD"
    revealedEpochs := some ["CUSTOM_AND_SEEDS_EPOCH", "SILENT1_EPOCH", "REGENT1_EPOCH"] }
  let party := [host, { character := .mkCharacter "SILENT" }]
  let .ok (solo, a, r) := randomizeCustom [host] (Rng.ofSeed 8) | return false
  let .ok (duo, b, s) := randomizeCustom party (Rng.ofSeed 8) | return false
  let .ok (_, c, t) := randomizeCustom party (Rng.ofSeed 10) | return false
  return solo == [.mkCharacter "REGENT"] && duo == party.map (·.character) &&
    a == [choice "INSANITY", choice "ALL_STAR", choice "TERMINAL"] && r.counter == 4 &&
    b == [choice "INSANITY", choice "VINTAGE", choice "MURDEROUS"] && s.counter == 3 &&
    c == [choice "DRAFT", cards "NECROBINDER", choice "DEADLY_EVENTS"] && t.counter == 4

def allDailyTests : List (String × Bool) :=
  [("daily_server_leap_day_solo_cap", leapDaySolo),
   ("daily_lobby_join_and_reroll", hostAndJoiningPlayers),
   ("custom_tickbox_order_and_lobby_admission", customAdmission),
   ("custom_randomize_solo_and_party", customRandomization)]

end Sts2Tests.DailyTests
