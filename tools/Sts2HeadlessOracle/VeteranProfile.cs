// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet) and updated for STS2 v0.115.0.
using System.Reflection;
using HarmonyLib;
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
        return p;
    }

    internal static void Restore(int wongoPoints = 0)
    {
        if (_snapshotJson == null) return;
        ReadSaveResult<SerializableProgress> r = JsonSerializationUtility.FromJson<SerializableProgress>(_snapshotJson);
        if (!r.Success || r.SaveData == null)
            throw new InvalidOperationException($"Failed to parse VeteranProfile snapshot: {r.Status} {r.ErrorMessage}");
        var ctx = new DeserializationContext();
        ProgressState p = ProgressState.FromSerializable(r.SaveData, ctx);
        if (ctx.Errors.Count > 0)
            throw new InvalidOperationException($"VeteranProfile validation error: {ctx.Errors[0]}");
        p.WongoPoints = wongoPoints;
        SaveManager.Instance.Progress = p;
        Restores++;

        if (p.GetTotalNumberOfRuns() <= 0 || p.EnableFtues)
            throw new InvalidOperationException("VeteranProfile invariant check failed after restore.");
    }

    internal static UnlockState CreateUnlockState()
    {
        UnlockState fromProgress = SaveManager.Instance.GenerateUnlockStateFromProgress();
        return UnlockState.FromSerializable(fromProgress.ToSerializable());
    }
}
