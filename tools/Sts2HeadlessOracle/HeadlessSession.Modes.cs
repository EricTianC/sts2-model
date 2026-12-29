using System.Globalization;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Daily;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Helpers;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Characters;
using MegaCrit.Sts2.Core.Models.Modifiers;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Timeline.Epochs;
using MegaCrit.Sts2.Core.Unlocks;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private sealed record RunLaunch(GameMode Mode, bool Custom, CharacterModel Character, string Seed,
        int Ascension, IReadOnlyList<ModifierModel> Modifiers, DateTimeOffset? DailyTime = null);

    private static GameMode RequestedMode(JsonObject req) => req["game_mode"]?.GetValue<string>() switch
    {
        null or "Standard" => GameMode.Standard,
        "Dread" => GameMode.Dread,
        "Blitz" => GameMode.Blitz,
        "Daily" => GameMode.Daily,
        _ => throw new ArgumentException("Expected game_mode Standard, Dread, Blitz or Daily.")
    };

    private static int RequestedAscension(JsonObject req, GameMode mode)
    {
        int ascension = req["ascension"]?.GetValue<int>() ?? (mode == GameMode.Dread ? 10 : 0);
        if (ascension != AscensionManager.ClampToMode(mode, ascension) || mode == GameMode.Dread && ascension != 10)
            throw new ArgumentException("Standard requires ascension 0–10; Blitz 0–5; Dread 10.");
        return ascension;
    }

    private static RunLaunch ResolveLaunch(JsonObject req, UnlockState unlocks, bool continuous)
    {
        if (!continuous && (req.Any(p => p.Key is "daily_date" or "modifiers" or "is_custom")
            || req["game_mode"]?.GetValue<string>() is not (null or "Standard")))
            throw new ArgumentException("Game mode selection requires continuous natural_run.");
        GameMode mode = RequestedMode(req);
        bool custom = ValidateMode(req, mode, unlocks);
        if (mode == GameMode.Daily)
        {
            if (custom || req.ContainsKey("character") || req.ContainsKey("seed") || req.ContainsKey("ascension"))
                throw new ArgumentException("Daily derives character, seed, ascension and modifiers from daily_date.");
            return DailyLaunch(DailyDate(req));
        }
        if (req.ContainsKey("daily_date")) throw new ArgumentException("daily_date is for Daily only.");
        CharacterModel character = ResolveCharacter((req["character"]?.GetValue<string>() ?? "IRONCLAD").Trim());
        string seed = req["seed"]?.GetValue<string>() ?? "HEADLESS_001";
        int ascension = RequestedAscension(req, mode);
        if (continuous)
        {
            if (!unlocks.Characters.Contains(character)) throw new ArgumentException($"Character {character.Id} is locked.");
            if (string.IsNullOrWhiteSpace(seed)) throw new ArgumentException("Empty seed.");
            if (mode == GameMode.Standard && ascension > 0 && !HasAscensionEpoch(character, unlocks))
                throw new ArgumentException($"Ascension is locked for {character.Id}.");
        }
        // A supplied ordinary run seed is the recorded native string seed, not
        // text from the custom lobby's seed input (StartRunLobby.cs:870).
        return new RunLaunch(mode, custom, character, custom ? SeedHelper.CanonicalizeSeed(seed) : seed,
            ascension, custom ? CustomModifiers(req) : []);
    }

    // NSingleplayerSubmenu / NMultiplayerHostSubmenu.RefreshButtons and
    // NCustomRunScreen.UpdateGameModeDropdownOptionsAndVisibility.
    private static bool ValidateMode(JsonObject req, GameMode mode, UnlockState unlocks)
    {
        bool custom = req["is_custom"]?.GetValue<bool>() ?? false;
        if ((custom && !unlocks.IsEpochRevealed<CustomAndSeedsEpoch>()) ||
            (mode == GameMode.Blitz && !unlocks.IsEpochRevealed<BlitzEpoch>()) ||
            (mode == GameMode.Dread && !unlocks.IsEpochRevealed<DreadEpoch>()) ||
            (mode == GameMode.Daily && !unlocks.IsEpochRevealed<DailyRunEpoch>()))
            throw new ArgumentException("The requested game mode is locked for this profile.");
        if ((custom || mode != GameMode.Standard) && !unlocks.IsEpochRevealed<NeowEpoch>())
            throw new ArgumentException("Advanced modes require the Neow timeline unlock.");
        if (!custom && req.ContainsKey("modifiers"))
            throw new ArgumentException("Only a custom game accepts modifiers.");
        return custom;
    }

    // StartRunLobby.IsAscensionEpochRevealed. Dread is fixed at 10; Blitz has
    // one shared maximum, not a character-specific epoch.
    private static bool HasAscensionEpoch(CharacterModel character, UnlockState unlocks) => character switch
    {
        Ironclad => unlocks.IsEpochRevealed<Ironclad4Epoch>(),
        Silent => unlocks.IsEpochRevealed<Silent4Epoch>(),
        Regent => unlocks.IsEpochRevealed<Regent4Epoch>(),
        Necrobinder => unlocks.IsEpochRevealed<Necrobinder4Epoch>(),
        Defect => unlocks.IsEpochRevealed<Defect4Epoch>(),
        Fool => unlocks.IsEpochRevealed<Fool4Epoch>(),
        _ => throw new ArgumentException($"Unknown character {character.Id}.")
    };

    private static DateTimeOffset DailyDate(JsonObject req)
    {
        if (!DateTimeOffset.TryParseExact(req["daily_date"]?.GetValue<string>(), "yyyy-MM-dd", CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var day))
            throw new ArgumentException("Daily requires daily_date in YYYY-MM-DD format.");
        return day;
    }

    private static (CharacterModel Character, int Level, ulong ModifierSeed) DailyRoll(DateTimeOffset day, int slot)
    {
        var root = new Rng(StringHelper.GetDeterministicHashCode(DailyRunUtility.GetDailySeedDate(day)));
        var characters = new Rng(root.NextUnsignedLong());
        var levels = new Rng(root.NextUnsignedLong());
        var pool = ModelDb.AllCharacters;
        for (int i = 0; i < slot; i++) characters.NextItem(pool);
        return (characters.NextItem(pool)!, levels.NextInt(0, 11), root.NextUnsignedLong());
    }

    private static RunLaunch DailyLaunch(DateTimeOffset day)
    {
        // NDailyRunScreen.SetupLobbyParams: independent streams from the date,
        // not from the player-count-dependent run seed. PlayerConnected rolls
        // with the initial Ironclad; SetupLobbyForHostOrSingleplayer rolls again
        // with the chosen character, updating non-equivalent modifiers only.
        var (character, level, modifierSeed) = DailyRoll(day, 0);
        var original = ModelDb.Character<Ironclad>();
        var modifiers = ModifierModel.Pick2Good1Bad(new Rng(modifierSeed), [original]);
        if (character != original)
        {
            var rolled = ModifierModel.Pick2Good1Bad(new Rng(modifierSeed), [character]);
            if (rolled.Any(m => !modifiers.Any(m.IsEquivalent))) modifiers = rolled;
        }
        // StartRunLobby.BeginRunLocally: late solo cap even on Daily.
        int max = SaveManager.Instance.Progress.GetOrCreateCharacterStats(character.Id).MaxAscension;
        return new RunLaunch(GameMode.Daily, false, character, DailyRunUtility.GetDailySeed(day, 1),
            Math.Min(level, max), modifiers.ToList(), day);
    }

    // NCustomRunModifiersList.GetAllModifiers / GetModifiersTickedOn: checkbox
    // order is significant. CHARACTER_CARDS has one checkbox per character.
    private static IReadOnlyList<ModifierModel> CustomModifiers(JsonObject req)
    {
        if (req["modifiers"] == null) return [];
        var requested = new HashSet<(string Id, string? Character)>();
        foreach (var node in req["modifiers"]!.AsArray())
        {
            if (node is not JsonObject row || row["id"]?.GetValue<string>() is not string id ||
                row.Count != (row.ContainsKey("character") ? 2 : 1) || row.ContainsKey("character") && row["character"] == null ||
                !requested.Add((id, row["character"]?.GetValue<string>())))
                throw new ArgumentException("Malformed or duplicate custom modifier.");
        }
        foreach (var group in ModelDb.MutuallyExclusiveModifiers)
            if (group.Count(m => requested.Contains((m.Id.Entry, null))) > 1)
                throw new ArgumentException("Mutually exclusive custom modifiers.");
        var selected = new List<ModifierModel>(requested.Count);
        foreach (var canonical in ModelDb.GoodModifiers.Concat(ModelDb.BadModifiers))
        {
            if (canonical is CharacterCards)
            {
                foreach (var character in ModelDb.AllCharacters)
                    if (requested.Remove((canonical.Id.Entry, character.Id.Entry)))
                    {
                        var modifier = (CharacterCards)canonical.ToMutable();
                        modifier.CharacterModel = character.Id;
                        selected.Add(modifier);
                    }
            }
            else if (requested.Remove((canonical.Id.Entry, null)))
            {
                selected.Add(canonical.ToMutable());
            }
        }
        if (requested.Count != 0) throw new ArgumentException($"Unknown modifier or invalid character: {requested.First()}.");
        return selected;
    }

    private static JsonArray RunModifiers(RunState run)
    {
        var result = new JsonArray();
        foreach (var modifier in run.Modifiers)
        {
            var row = new JsonObject { ["id"] = modifier.Id.Entry };
            if (modifier is CharacterCards cards) row["character"] = cards.CharacterModel.Entry;
            result.Add(row);
        }
        return result;
    }
}
