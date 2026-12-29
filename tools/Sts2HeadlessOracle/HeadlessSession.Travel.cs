using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Events;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Events;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private bool? _nativeVictory;
    private int _roomReloads;

    private static GameMode RunGameMode(JsonObject req)
    {
        HostRunStore();
        GameMode mode = req["game_mode"]?.GetValue<string>() switch
        {
            null or "Standard" => GameMode.Standard,
            "Dread" => GameMode.Dread,
            _ => throw new ArgumentException("Expected game_mode Standard or Dread.")
        };
        // NDreadScreen.StartNewSingleplayerRun always starts at A10, not Standard A10.
        if (req["ascension"]?.GetValue<int>() is int level &&
            (level != AscensionManager.ClampToMode(mode, level) || mode == GameMode.Dread && level != 10))
            throw new ArgumentException("Standard requires ascension 0–10; Dread requires 10.");
        return mode;
    }

    private static void ObserveRunTravel() =>
        PatchLedger.Observe(typeof(RunManager).GetMethod(nameof(RunManager.OnEnded)),
            postfix: PatchLedger.M(typeof(HeadlessSession), nameof(RecordRunEnded)));

    // RunManager.WinRun calls OnEnded(true) *before* killing the player. Neither
    // zero HP nor WinTime can distinguish a completed run from an interrupted one.
    private static void RecordRunEnded(bool isVictory)
    {
        if (_active is not { _continuous: true, _recordingEnabled: true } session) return;
        session._nativeVictory = isVictory;
        session.RecordEvent("run_ended", new JsonObject { ["is_victory"] = isVictory }, includeFullState: true);
    }

    // NRewardsScreen.OnProceedButtonPressed: the first of two bosses still
    // opens the map. Only the last boss uses the act-change vote.
    private bool AtActExit => _runState is { CurrentRoom: CombatRoom { RoomType: RoomType.Boss, IsPreFinished: true } } run
        && run.CurrentMapPoint == (run.Map.SecondBossMapPoint ?? run.Map.BossMapPoint);

    private bool AddRunTravelActions(JsonArray actions)
    {
        var manager = RunManager.Instance;
        if (manager.HasRunEnded || manager.IsGameOver || manager.IsChangingRooms) return true;
        if (_runState!.CurrentRoom is EventRoom { IsVictoryRoom: true } room)
        {
            if (room.LocalMutableEvent is TheArchitect { IsFinished: false, CurrentOptions: [{ IsLocked: false }] })
                actions.Add(new JsonObject { ["kind"] = "confirm_victory" });
            return true;
        }
        if (!AtActExit) return false;
        if (Hook.ShouldProceedToNextMapPoint(_runState))
            actions.Add(new JsonObject { ["kind"] = "advance_act" });
        return true;
    }

    // NMapScreen.cs:945–974. The next act starts on a MapRoom with no
    // coordinate. Its ancient is a real map vote, not a direct room entry.
    private void AddRunMapActions(JsonArray actions)
    {
        RunState run = _runState!;
        if (!Hook.ShouldProceedToNextMapPoint(run)) return;
        var map = run.Map;
        var point = run.CurrentMapPoint;
        if (point == null)
            Add(map.StartingMapPoint);
        else if (point == map.BossMapPoint && map.SecondBossMapPoint is { } second)
            Add(second);
        else if (point.coord.row == map.GetRowCount() - 1)
            Add(map.BossMapPoint);
        else
            foreach (var next in MapTravel.GetTravelablePointsFrom(run, point).OrderBy(p => p.coord.row).ThenBy(p => p.coord.col))
                Add(next);

        void Add(MapPoint target) => actions.Add(new JsonObject
        {
            ["kind"] = "select_map_node", ["col"] = target.coord.col, ["row"] = target.coord.row,
            ["point_type"] = target.PointType.ToString()
        });
    }

    private bool TryStepRunTravel(string kind, JsonObject req)
    {
        if (!_continuous) return false;
        switch (kind)
        {
            case "advance_act":
                RunManager.Instance.ActChangeSynchronizer.SetLocalPlayerReady();
                PumpToQuiescence();
                break;
            case "confirm_victory":
                RunSync(ConfirmArchitect());
                PumpToQuiescence();
                break;
            case "reload_room":
                foreach (var (key, _) in req)
                    if (key is not ("id" or "cmd" or "kind"))
                        throw new ArgumentException("reload_room takes no arguments; only the current native autosave can be loaded.");
                ReloadRunRoom();
                break;
            default:
                return false;
        }
        return true;
    }

    // TheArchitect.cs:333–367: each dialogue page has exactly one button.
    // Execute even the cosmetic pages through the native option synchronizer;
    // the final option, not the host, invokes WinRun and ends the event.
    private static async Task ConfirmArchitect()
    {
        var manager = RunManager.Instance;
        var events = manager.EventSynchronizer;
        while (!manager.HasRunEnded)
        {
            if (events.GetLocalEvent() is not TheArchitect { IsFinished: false, CurrentOptions: [EventOption option] }
                || option.IsLocked || option.WasChosen)
                throw new InvalidOperationException("Expected an enabled Architect dialogue option.");
            events.ChooseLocalOption(0);
            await events.AwaitPendingOptionTasks();
        }
    }

    private JsonObject RunProgress()
    {
        var manager = RunManager.Instance;
        RunState run = _runState!;
        var room = run.CurrentRoom;
        bool saved = SaveManager.Instance.HasRunSave;
        JsonObject? proof = null;
        string? terminal = null;
        if (manager.HasRunEnded)
        {
            if (_nativeVictory is not bool won || manager.History is not { } history || history.Win != won
                || history.Seed != run.Rng.StringSeed || history.WasAbandoned || !manager.IsGameOver)
                throw new InvalidOperationException("Incomplete native run termination evidence.");
            terminal = won ? "victory" : "defeat";
            JsonObject health = _audit!.CaptureHealth();
            bool stopped = !CombatManager.Instance.IsInProgress && !_inCombat;
            proof = new JsonObject
            {
                ["win"] = history.Win, ["was_abandoned"] = history.WasAbandoned,
                ["killed_by_encounter"] = history.KilledByEncounter == ModelId.none ? null : history.KilledByEncounter.Entry,
                ["killed_by_event"] = history.KilledByEvent == ModelId.none ? null : history.KilledByEvent.Entry,
                ["save_deleted"] = !saved, ["combat_stopped"] = stopped,
                ["health"] = health,
                ["healthy"] = health["healthy"]!.GetValue<bool>() && !saved && stopped && !HasPendingRunChoice
                    && _audit.RewardsComplete(_player!)
            };
        }
        return new JsonObject
        {
            ["game_mode"] = run.GameMode.ToString(), ["ascension"] = run.AscensionLevel,
            ["act"] = run.CurrentActIndex, ["act_id"] = run.Act.Id.Entry,
            ["floor"] = run.TotalFloor, ["act_floor"] = run.ActFloor,
            ["current"] = run.CurrentMapCoord is { } coord ? new JsonObject { ["col"] = coord.col, ["row"] = coord.row } : null,
            ["dominion"] = run.Dominion?.Id.Entry, ["room_id"] = room?.ModelId?.Entry,
            ["hp"] = _player!.Creature.CurrentHp,
            ["has_run_ended"] = manager.HasRunEnded, ["is_game_over"] = manager.IsGameOver,
            ["is_victory_room"] = room?.IsVictoryRoom == true,
            ["has_run_save"] = saved, ["can_reload_room"] = saved && CanReloadRoom, ["reloads"] = _roomReloads,
            ["terminal"] = terminal, ["proof"] = proof
        };
    }
}
