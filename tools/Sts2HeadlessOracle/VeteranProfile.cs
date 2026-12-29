// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet) and updated for STS2 v0.115.0.
using System.Reflection;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;
using MegaCrit.Sts2.Core.Saves.Validation;
using MegaCrit.Sts2.Core.Timeline;
using MegaCrit.Sts2.Core.Timeline.Epochs;
using MegaCrit.Sts2.Core.Unlocks;

namespace Sts2HeadlessOracle;

/// <summary>
/// Pinned "veteran, everything unlocked" ProgressState restored before every episode reset,
/// matching the real client's full-unlock state without cross-run contamination.
/// </summary>
internal static class VeteranProfile
{
    private static string? _snapshotJson;
    internal static long InterceptedProgressWrites;
    internal static long Restores;

    internal static void Install()
    {
        if (_snapshotJson != null) return;

        ProgressState p = Build();
        SerializableProgress ser = p.ToSerializable();
        ser.SchemaVersion = SaveManager.Instance.GetLatestSchemaVersion<SerializableProgress>();
        _snapshotJson = JsonSerializationUtility.ToJson(ser);

        MethodInfo save = AccessTools.Method(typeof(ProgressSaveManager), nameof(ProgressSaveManager.SaveProgress))
            ?? throw new MissingMethodException("ProgressSaveManager.SaveProgress");
        PatchLedger.Prefix("progress-save-intercept", save,
            PatchLedger.M(typeof(VeteranProfile), nameof(SaveProgressPrefix)),
            PatchCategory.Plumbing,
            "Intercept ProgressSaveManager.SaveProgress to avoid serializing progress.save during headless runs.");

        PatchLedger.Note("profile-veteran-recipe",
            "MegaCrit.Sts2.Core.Saves.SaveManager::Progress",
            "game-api",
            PatchCategory.Plumbing,
            "Restore immutable full-unlock veteran ProgressState snapshot on every run reset.");

        Restore();
    }

    public static bool SaveProgressPrefix()
    {
        Interlocked.Increment(ref InterceptedProgressWrites);
        return false;
    }

    private static ProgressState Build()
    {
        ProgressState p = ProgressState.CreateDefault();
        foreach (string id in EpochModel.AllEpochIds)
            p.ObtainEpochOverride(id, EpochState.Revealed);

        List<CharacterModel> characters = ModelDb.AllCharacters.ToList();
        ModelId anyChar = characters[0].Id;

        foreach (ActModel a in ModelDb.Acts)
            p.MarkActAsSeen(a.Id);

        foreach (EncounterModel e in ModelDb.AllEncounters)
        {
            EncounterStats s = p.GetOrCreateEncounterStats(e.Id);
            if (s.FightStats.Count == 0)
                s.FightStats.Add(new FightStats { Character = anyChar, Wins = 1, Losses = 0 });
        }
        foreach (MonsterModel m in ModelDb.Monsters)
        {
            EnemyStats s = p.GetOrCreateEnemyStats(m.Id);
            if (s.FightStats.Count == 0)
                s.FightStats.Add(new FightStats { Character = anyChar, Wins = 1, Losses = 0 });
        }
        foreach (CharacterModel c in characters)
        {
            CharacterStats cs = p.GetOrCreateCharacterStats(c.Id);
            cs.StandardStats.TotalWins = 1;
            cs.StandardStats.TotalLosses = 1;
            cs.MaxAscension = 10;
            cs.PreferredAscension = 10;
        }
        foreach (CardModel c in ModelDb.AllCards) p.MarkCardAsSeen(c.Id);
        foreach (RelicModel r in ModelDb.AllRelics) p.MarkRelicAsSeen(r.Id);
        foreach (PotionModel po in ModelDb.AllPotions) p.MarkPotionAsSeen(po.Id);
        foreach (EventModel ev in ModelDb.AllEvents) p.MarkEventAsSeen(ev.Id);

        p.EnableFtues = false;
        p.WongoPoints = 0;
        p.MaxMultiplayerAscension = 10;
        p.PreferredMultiplayerAscension = 10;
        p.MaxBlitzAscension = AscensionManager.maxAscensionAllowedBlitz;
        return p;
    }

    private static SerializableProgress Snapshot()
    {
        if (_snapshotJson == null) throw new InvalidOperationException("Veteran profile is not installed.");
        var r = JsonSerializationUtility.FromJson<SerializableProgress>(_snapshotJson);
        if (!r.Success || r.SaveData == null)
            throw new InvalidOperationException($"Failed to parse VeteranProfile snapshot: {r.Status} {r.ErrorMessage}");
        return r.SaveData;
    }

    internal static void Restore() => InstallProfile(Snapshot());

    // UnlockState(ProgressState) reads the revealed epochs, encounter keys and
    // aggregate run count. ActModel.GetRandomList additionally reads discovered
    // acts directly from Progress, outside the player's serialized unlock state.
    internal static void RestoreRecorded(JsonObject input, bool continuous)
    {
        if (input.Any(p => p.Key is not ("unlocked_epochs" or "encounters_seen" or "number_of_runs"
                or "wongo_points" or "discovered_acts")) ||
            input["number_of_runs"]?.GetValue<int>() is not int runs || runs < 0 ||
            input["wongo_points"]?.GetValue<int>() is not int points || points < 0 ||
            input["unlocked_epochs"] is not JsonArray epochs || input["encounters_seen"] is not JsonArray encounters)
            throw new ArgumentException("Invalid UI profile.");

        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var node in epochs)
            if (node?.GetValue<string>() is not string id || !UnlockState.IsValidEpoch(id) || !ids.Add(id))
                throw new ArgumentException("Unknown or duplicate UI epoch.");
        var seen = new HashSet<ModelId>();
        foreach (var node in encounters)
        {
            var id = ModelId.Deserialize(node?.GetValue<string>() ?? throw new ArgumentException("Missing encounter ID."));
            if (ModelDb.GetByIdOrNull<AbstractModel>(id) is not EncounterModel || !seen.Add(id))
                throw new ArgumentException($"Unknown or duplicate UI encounter '{id}'.");
        }

        bool subset = !ids.SetEquals(EpochModel.AllEpochIds);
        if (!continuous && (subset || runs == 0 || input.ContainsKey("discovered_acts")))
            throw new ArgumentException("Partial profiles require continuous natural_run.");
        var save = Snapshot();
        if (subset || input.ContainsKey("discovered_acts"))
        {
            if (input["discovered_acts"] is not JsonArray acts)
                throw new ArgumentException("An explicit epoch subset requires discovered_acts.");
            var discovered = new HashSet<ModelId>();
            foreach (var node in acts)
            {
                var id = ModelId.Deserialize(node?.GetValue<string>() ?? throw new ArgumentException("Missing act ID."));
                if (!ModelDb.Acts.Any(a => a.Id == id) || !discovered.Add(id))
                    throw new ArgumentException($"Unknown or duplicate discovered act '{id}'.");
            }
            save.DiscoveredActs = discovered.ToList();
        }
        if (runs == 0 && (ids.Count != 0 || seen.Count != 0 || points != 0 || save.DiscoveredActs.Count != 0))
            throw new ArgumentException("A fresh profile cannot include previous unlocks or discoveries.");

        if (subset)
        {
            save.Epochs.RemoveAll(e => !ids.Contains(e.Id));
            // ProgressState.FixMissingSlots expects the direct expansion of
            // every revealed epoch to exist, not the entire veteran timeline.
            var slots = new HashSet<string>(ids, StringComparer.Ordinal);
            foreach (string id in ids)
                foreach (var child in EpochModel.Get(id).GetTimelineExpansion())
                    if (slots.Add(child.Id))
                        save.Epochs.Add(new SerializableEpoch(child.Id, EpochState.NotObtained));
        }
        save.EncounterStats = seen.Select(id => new EncounterStats { Id = id }).ToList();
        save.WongoPoints = points;
        // The wire carries an aggregate, not per-character win histories. Keep
        // the veteran recipe's counters up to that total; only the total is
        // evidence of the source profile, never a per-character record.
        int remaining = runs;
        foreach (var stats in save.CharStats)
        {
            stats.StandardStats.TotalWins = Math.Min(stats.StandardStats.TotalWins, remaining);
            remaining -= stats.StandardStats.TotalWins;
            stats.StandardStats.TotalLosses = Math.Min(stats.StandardStats.TotalLosses, remaining);
            remaining -= stats.StandardStats.TotalLosses;
        }
        save.CharStats[0].StandardStats.TotalLosses += remaining;
        InstallProfile(save);
        var actual = SaveManager.Instance.GenerateUnlockStateFromProgress().ToSerializable();
        if (!ids.SetEquals(actual.UnlockedEpochs) || !seen.SetEquals(actual.EncountersSeen) ||
            actual.NumberOfRuns != runs || actual.WongoPoints != points ||
            !SaveManager.Instance.Progress.DiscoveredActs.SetEquals(save.DiscoveredActs))
            throw new InvalidOperationException("UI profile did not survive native progress validation.");
    }

    private static void InstallProfile(SerializableProgress save)
    {
        var ctx = new DeserializationContext();
        var p = ProgressState.FromSerializable(save, ctx);
        if (ctx.Errors.Count > 0)
            throw new InvalidOperationException($"VeteranProfile validation error: {ctx.Errors[0]}");
        if (p.EnableFtues)
            throw new InvalidOperationException("VeteranProfile invariant check failed after restore.");
        SaveManager.Instance.Progress = p;
        Restores++;
    }

    internal static UnlockState CreateUnlockState()
    {
        UnlockState fromProgress = SaveManager.Instance.GenerateUnlockStateFromProgress();
        return UnlockState.FromSerializable(fromProgress.ToSerializable());
    }
}
