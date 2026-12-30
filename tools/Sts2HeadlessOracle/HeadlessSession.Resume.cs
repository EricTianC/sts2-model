using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;
using MegaCrit.Sts2.Core.TestSupport;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // HeadlessBootstrap installs this instance before the worker accepts input.
    // Never enable native saves on a default, disk-backed or cloud manager.
    private static HostSaveStore HostRunStore()
    {
        if (!TestMode.IsOn || GetMember(SaveManager.Instance, "_saveStore") is not HostSaveStore store
            || !SaveManager.Instance.IsProfileInitialized)
            throw new InvalidOperationException("Continuous runs require the isolated host save store.");
        return store;
    }

    private void ResetRunTravel()
    {
        if (_continuous && _runState != null)
        {
            var store = HostRunStore();
            var saves = SaveManager.Instance;
            // A new episode must never be able to continue the previous one.
            saves.DeleteCurrentRun();
            if (_nativeVictory.HasValue && RunManager.Instance.History is { } history)
                store.DeleteFile(Path.Combine(RunHistorySaveManager.GetHistoryPath(saves.CurrentProfileId), $"{history.StartTime}.run"));
        }
        _nativeVictory = null;
        _roomReloads = 0;
    }

    private bool CanReloadRoom => _runState is { CurrentMapCoord: not null, CurrentRoom.IsVictoryRoom: false }
        && !RunManager.Instance.IsChangingRooms && !RunManager.Instance.HasRunEnded && !RunManager.Instance.IsGameOver
        && _pendingChoice == null && CanInterruptRewards;

    private void ReloadRunRoom()
    {
        if (!CanReloadRoom)
            throw new InvalidOperationException("reload_room requires an active map room with no unresolved selection.");

        // RunManager.EnterMapPointInternal saves *before* rolling the room.
        // CombatManager and EventRoom replace that save for pre-finished rooms.
        // Saving the live state here would duplicate hooks, history and draws.
        var result = SaveManager.Instance.LoadRunSave();
        if (result.Status != ReadSaveStatus.Success || result.SaveData is not { } save)
            throw new InvalidOperationException($"Cannot load the native room save: {result.Status} {result.ErrorMessage}");
        RunState run = _runState!;
        if (save.SerializableRng.Seed != run.Rng.StringSeed || save.GameMode != run.GameMode
            || save.CurrentActIndex != run.CurrentActIndex || !save.VisitedMapCoords.SequenceEqual(run.VisitedMapCoords))
            throw new InvalidOperationException("The native save does not match the current run and map location.");

        // Capture the interrupted attempt before CleanUp drops its turn loop.
        // Keep the trace sequence and combat index monotone across native launches.
        RecordEvent("run_cleanup", new JsonObject { ["interrupted"] = true }, includeFullState: true);
        _recordingEnabled = false;
        _signals.Clear();
        CancelCrystalSphere();
        ResetRunRewards();
        ResetRunRooms();
        var manager = RunManager.Instance;
        var net = manager.NetService;
        manager.CleanUp();
        NetLoadingHandle.Release(net);
        HeadlessBootstrap.SyncCtx.Pump();
        _inCombat = false;
        _lastHistoryCount = 0;
        _combatStepIdx = 0;
        SetActiveAction(null);
        _lastReservedChoiceId = null;
        _choiceEvidence = null;
        RunSync(ResumeSavedRun(save));
        PumpToQuiescence();
    }

    // NMainMenu.OnContinueButtonPressedAsync and NGame.LoadRun. Launching a
    // saved run must not finalize starting relics or fire act-entry hooks again.
    private async Task ResumeSavedRun(SerializableRun save)
    {
        var manager = RunManager.Instance;
        RunState restored = RunState.FromSerializable(save);
        _runState = restored;
        _player = restored.Players.Single();
        await manager.SetUpSavedSingleplayer(restored, save);
        _audit!.ResumeRewardIds();
        BindPerRunSynchronizers();
        SetUpRunSelectors();
        _recordingEnabled = true;
        _roomReloads++;
        RecordEvent("run_initialized_from_save", new JsonObject
        {
            ["reloads"] = _roomReloads, ["num_reloads"] = save.NumReloads, ["schema_version"] = save.SchemaVersion,
            ["saved_floor"] = save.FloorReached, ["pre_finished_room"] = save.PreFinishedRoom?.RoomType.ToString()
        }, includeFullState: true, drainHistoryFirst: false);
        manager.Launch();
        await manager.GenerateMap();
        await manager.LoadIntoLatestMapCoord(AbstractRoom.FromSerializable(save.PreFinishedRoom, restored));
    }
}
