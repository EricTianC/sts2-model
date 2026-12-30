using System.Collections;
using System.Reflection;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2StateRecorder;

// Only observe the real input path. No polling, no action construction and no selector substitution.
internal static class DesktopDecisions
{
    private const string Core = "MegaCrit.Sts2.Core.";
    private const string Screens = Core + "Nodes.Screens.CardSelection.";

    internal static void Install(Harmony harmony)
    {
        void Patch(string type, string method, string? prefix = null, string? postfix = null, string? finalizer = null) =>
            RecorderMod.TryPatch(harmony, type, method, postfix, prefix, observerType: typeof(DesktopDecisions), finalizer: finalizer);

        foreach (var (type, method) in new[]
        {
            ("Models.CardModel", "EnqueueManualPlay"), ("Models.PotionModel", "EnqueueManualUse"),
            ("Nodes.Potions.NPotionPopup", "OnDiscardButtonPressed"), ("Nodes.Combat.NEndTurnButton", "CallReleaseLogic")
        })
            Patch(Core + type, method, nameof(BeforeInput), finalizer: nameof(LeaveInput));

        foreach (string source in new[] { "FromHand", "FromHandForUpgrade", "FromCombatPile", "FromSimpleGrid",
                     "FromSimpleGridForRewards", "FromChooseACardScreen", "FromDeckGeneric", "FromDeckForUpgrade",
                     "FromDeckForTransformation", "FromDeckForEnchantment" })
            Patch(Core + "Commands.CardSelectCmd", source, nameof(EnterSelection), finalizer: nameof(LeaveSelection));
        Patch(Screens + "NSimpleCardSelectScreen", "Create", postfix: nameof(RememberGridOrder));
        Patch(Screens + "NCardGridSelectionScreen", "CardsSelected", postfix: nameof(ObserveScreen));
        Patch(Screens + "NChooseACardSelectionScreen", "CardsSelected", postfix: nameof(ObserveScreen));
        Patch(Core + "Nodes.Combat.NPlayerHand", "SelectCards", postfix: nameof(ObserveScreen));
    }

    // A third-party override of a query (even a CanPlay hook) is not known to be read-only.
    // Mods cannot unload. Evaluate after mod startup, at the first actual decision.
    private static readonly Lazy<bool> NativeRules = new(() => RecordingVersions.MatchesReference &&
        RecorderOnly(GetStaticMember(Core + "Modding.ModManager", "Mods") as IList));

    internal static bool RecorderOnly(IList? mods)
    {
        bool found = false;
        if (mods == null) return false;
        foreach (object? mod in mods)
        {
            if (GetString(mod, "state") is not string state) return false;
            if (state != "Loaded") continue;
            if (found || GetString(GetMember(mod, "manifest"), "id") != "Sts2StateRecorder") return false;
            found = true;
        }
        return found;
    }

    internal static object? SoloPlayer(object? run) => GetString(GetMember(run, "NetService"), "Type") == "Singleplayer" &&
        GetMember(GetMember(run, "State"), "Players") is IList { Count: 1 } players ? players[0] : null;

    private static IDictionary? CardIds => GetMember(GetStaticMember(Core + "GameActions.Multiplayer.NetCombatCardDb",
        "Instance"), "_cardToId") as IDictionary;

    // These four entry points enqueue synchronously. Sample before BeforeUse / IsQueued,
    // button disable or VFX, then bind only to the actual same-stack ActionEnqueued ID.
    internal sealed record Input(string File, string ActionClass, ulong Owner, JsonObject Menu)
    {
        internal JsonObject? Bind(object? action)
        {
            if (ActionClass != action?.GetType().Name || Owner != GetULong(action, "OwnerId") ||
                GetUInt(action, "Id") is not uint id) return null;
            Menu["action_id"] = id;
            return Menu;
        }
    }
    [ThreadStatic] private static Input? _input;

    private static void BeforeInput(MethodBase __originalMethod, out Input? __state)
    {
        __state = _input;
        _input = null;
        if (RecorderMod.Session?.CurrentFilePath is not string file) return;
        object? run = StateSnapshotExtractor.GetRunManagerInstance();
        object? player = SoloPlayer(run);
        if (player == null || GetULong(player, "NetId") is not ulong owner || GetMember(player, "PlayerCombatState") == null)
            return;
        string actionClass = __originalMethod.Name switch
        {
            "EnqueueManualPlay" => "PlayCardAction",
            "EnqueueManualUse" => "UsePotionAction",
            "OnDiscardButtonPressed" => "DiscardPotionGameAction",
            "CallReleaseLogic" => "EndPlayerTurnAction",
            _ => throw new ArgumentOutOfRangeException(nameof(__originalMethod))
        };
        JsonObject menu;
        try
        {
            menu = NativeRules.Value ? new DesktopCombat(run!, player, StateSnapshotExtractor.GetCombatManagerInstance(),
                GetStaticMember(Core + "Nodes.Rooms.NCombatRoom", "Instance"),
                GetStaticMember(Core + "Nodes.Screens.Overlays.NOverlayStack", "Instance"), CardIds,
                FindType(Core + "Hooks.Hook"), FindType(Core + "Nodes.Potions.NPotionPopup")).Menu()
                : DesktopCombat.Unknown();
        }
        catch (Exception ex) when (ex is TargetInvocationException or ArgumentException or InvalidOperationException)
        {
            Log.Warn($"[Sts2StateRecorder] Desktop combat domain unavailable: {ex.Message}");
            menu = DesktopCombat.Unknown();
        }
        menu["player_net_id"] = NetIdOf(player);
        _input = new(file, actionClass, owner, menu);
    }

    private static void LeaveInput(Input? __state) => _input = __state;

    internal static void OnEnqueued(object? action)
    {
        if (_input is not { } input || input.Bind(action) is not { } menu) return;
        _input = null;
        Write(input.File, menu);
    }

    // SignalPlayerChoiceBegun can suspend between reservation and UI creation. Never use
    // the last global choice ID: auto-resolution and other commands can reserve IDs too.
    private sealed class Selection(string source, string file)
    {
        internal readonly string Source = source;
        internal readonly string File = file;
        internal object? Player;
        internal uint? Id;
        internal object? SimpleScreen;
        internal IList? SimpleOrder;
    }
    private static readonly AsyncLocal<Selection?> Current = new();

    private static void EnterSelection(MethodBase __originalMethod, out Selection? __state)
    {
        __state = Current.Value;
        Current.Value = RecorderMod.Session?.CurrentFilePath is string file ? new(__originalMethod.Name, file) : null;
    }

    private static void LeaveSelection(Selection? __state) => Current.Value = __state;

    internal static void OnReserved(object player, uint id)
    {
        if (Current.Value is not { } selection) return;
        selection.Player = player;
        selection.Id = id;
    }

    private static void RememberGridOrder(object __0, object __result)
    {
        // NSimpleCardSelectScreen sorts a copy by locale. The protocol indexes the original list.
        if (Current.Value is not { } selection) return;
        selection.SimpleScreen = __result;
        selection.SimpleOrder = __0 as IList;
    }

    private static void ObserveScreen(object __instance, Task __result)
    {
        if (__result.IsCompleted || Current.Value is not { Id: uint choiceId, Player: { } player } selection ||
            RecorderMod.Session?.CurrentFilePath != selection.File ||
            !ReferenceEquals(player, SoloPlayer(StateSnapshotExtractor.GetRunManagerInstance())) ||
            NetIdOf(player) is not string netId) return;
        selection.Id = null;
        IList? order = ReferenceEquals(selection.SimpleScreen, __instance) ? selection.SimpleOrder : null;
        selection.SimpleScreen = null;
        selection.SimpleOrder = null;
        bool native = NativeRules.Value;
        IDictionary? ids = native ? CardIds : null;
        JsonObject payload = DesktopChoice.Menu(selection.Source, netId, choiceId,
            native ? __instance : null, player, native ? order : null, ids);
        if (native)
            payload["resources"] = DesktopResources.Read(StateSnapshotExtractor.GetRunState(), player,
                StateSnapshotExtractor.GetCombatManagerInstance(), ids);
        Write(selection.File, payload);
    }

    private static void Write(string file, JsonObject payload)
    {
        if (RecorderMod.Session is { } session && session.CurrentFilePath == file)
            session.RecordEvent("desktop_decision", payload, includeFullState: false, drainHistoryFirst: false);
    }
}
