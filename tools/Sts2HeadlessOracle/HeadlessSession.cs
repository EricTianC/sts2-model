using System.Buffers;
using System.Collections;
using System.Globalization;
using System.Linq.Expressions;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.CardSelection;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.CardRewardAlternatives;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Creatures;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.Potions;
using MegaCrit.Sts2.Core.Events;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Helpers;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Characters;
using MegaCrit.Sts2.Core.Models.Events;
using MegaCrit.Sts2.Core.Models.Modifiers;
using MadScience = MegaCrit.Sts2.Core.Models.Cards.MadScience;
using Rider = MegaCrit.Sts2.Core.Models.Events.TinkerTime.RiderEffect;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.TestSupport;
using MegaCrit.Sts2.Core.Unlocks;
using Sts2StateRecorder;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal abstract class PendingChoice
{
    internal required uint? ChoiceId { get; init; }
    internal required int MinSelect { get; init; }
    internal required int MaxSelect { get; init; }
    internal required string Source { get; init; }
    internal bool? Cancelable { get; init; }
    internal bool IsCombatPileChoice => Source is nameof(CardSelectCmd.FromCombatPile)
        or nameof(CardSelectCmd.FromHand) or nameof(CardSelectCmd.FromHandForUpgrade);
    internal abstract void Cancel();
    protected abstract JsonArray OptionsJson();

    internal JsonObject ToJson()
    {
        var choice = new JsonObject
        {
            ["choice_id"] = ChoiceId,
            ["min_select"] = MinSelect,
            ["max_select"] = MaxSelect,
            ["is_combat_pile_choice"] = IsCombatPileChoice,
            ["source"] = Source,
            ["options"] = OptionsJson()
        };
        if (Cancelable.HasValue) choice["cancelable"] = Cancelable.Value;
        return choice;
    }
}

internal sealed class PendingCardChoice : PendingChoice
{
    internal required List<CardModel> Options { get; init; }
    internal TaskCompletionSource<IEnumerable<CardModel>>? Completion { get; init; }
    internal override void Cancel() => Completion?.TrySetCanceled();

    protected override JsonArray OptionsJson()
    {
        var opts = new JsonArray();
        for (int i = 0; i < Options.Count; i++)
        {
            CardModel c = Options[i];
            uint? combatIdx = null;
            if (c.IsMutable && c.Pile != null && c.Pile.IsCombatPile)
            {
                try { combatIdx = NetCombatCard.FromModel(c).CombatCardIndex; } catch { }
            }
            var option = new JsonObject
            {
                ["option_index"] = i,
                ["entry"] = c.Id.Entry,
                ["id"] = c.Id.ToString(),
                ["upgraded"] = c.CurrentUpgradeLevel > 0,
                ["upgrade_level"] = c.CurrentUpgradeLevel,
                ["combat_card_index"] = combatIdx,
                ["deck_index"] = c.IsMutable && c.Pile?.Type == PileType.Deck ? NetDeckCard.FromModel(c).DeckIndex : null,
                ["pile"] = c.Pile?.Type.ToString()
            };
            // The draft shows the card face, not just the choice's network identity.
            if (Source is nameof(CardSelectCmd.FromSimpleGridForRewards) or nameof(CardReward)
                or nameof(CardSelectCmd.FromChooseACardScreen))
            {
                option["type"] = c.Type.ToString();
                option["rarity"] = c.Rarity.ToString();
                option["gains_block"] = c.GainsBlock;
                option["energy_cost"] = new JsonObject
                {
                    ["base"] = c.EnergyCost.GetWithModifiers(CostModifiers.None), ["costs_x"] = c.EnergyCost.CostsX
                };
                option["star_cost"] = new JsonObject { ["current"] = c.CurrentStarCost, ["costs_x"] = c.HasStarCostX };
            }
            opts.Add(option);
        }
        return opts;
    }
}

internal sealed class HeadlessCardSelector : ICardSelector
{
    private readonly HeadlessSession _session;
    // The command can suspend at SignalPlayerChoiceBegun. Flow the actual entry
    // through its async continuation, never infer the protocol from c.Pile.
    internal sealed record Entry(string Name, bool Mandatory, bool Cancelable)
    {
        internal uint? ReservedId;
    }
    internal static readonly AsyncLocal<Entry?> CurrentEntry = new();

    internal HeadlessCardSelector(HeadlessSession session)
    {
        _session = session;
    }

    public Task<IEnumerable<CardModel>> GetSelectedCards(IEnumerable<CardModel> options, int minSelect, int maxSelect)
    {
        var entry = CurrentEntry.Value ?? throw new InvalidOperationException("No CardSelectCmd entry for selector");
        if (entry.Mandatory) minSelect = 1;
        List<CardModel> list = options.ToList();
        var pending = new PendingCardChoice
        {
            ChoiceId = _session.ConsumeReservation(entry.ReservedId),
            Cancelable = _session.IsContinuous ? entry.Cancelable : null,
            Options = list,
            MinSelect = minSelect,
            MaxSelect = maxSelect,
            Source = entry.Name,
            Completion = new TaskCompletionSource<IEnumerable<CardModel>>(TaskCreationOptions.RunContinuationsAsynchronously)
        };
        _session.SetPendingChoice(pending);
        return pending.Completion.Task;
    }

    public CardRewardSelection GetSelectedCardReward(
        IReadOnlyList<CardCreationResult> options,
        IReadOnlyList<CardRewardAlternative> alternatives)
    {
        // CardReward.OnSelect synchronizes this index itself, unlike CardSelectCmd.
        if (_session.IsContinuous) return _session.SelectRunCard(options, alternatives);
        _session.RecordRewardOffer(options.Count, alternatives.Count);
        return new CardRewardSelection
        {
            card = options.Count > 0 ? options[0].Card : null,
            alternative = null
        };
    }
}

internal sealed partial class HeadlessSession : IDisposable
{
    private static readonly JsonWriterOptions NdjsonOptions = new()
    {
        Indented = false,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private static readonly ConditionalWeakTable<object, object> BoundObjects = new();
    private static bool _globalHooksInstalled;
    private static HeadlessSession? _active;

    private readonly List<RecordedEvent> _events = new();
    private RunAudit? _audit;
    private string _sessionId = "headless_uninitialized";
    private string _stateOrigin = "none";
    private RunState? _runState;
    private Player? _player;
    private IDisposable? _selectorScope;
    private PendingChoice? _pendingChoice;
    private readonly Queue<PendingChoice> _queuedChoices = new();
    private readonly List<Task> _suspendedOperations = new();
    private bool _continuous;
    internal bool IsContinuous => _continuous;
    private uint? _lastReservedChoiceId;
    private (uint Id, JsonObject Audit)? _choiceEvidence;
    private List<(string Entry, bool? Upgraded, Rider Rider)>? _pendingDrawOrder;

    private ulong _seq;
    private int _combatIndex;
    private int _combatStepIdx;
    private int _lastHistoryCount;
    private uint? _activeActionId;
    private string? _activeActionClass;
    private bool _inCombat;
    private bool _uiCalibration;
    private bool _explicitDiscovery;
    private bool _recordingEnabled;

    private sealed record RecordedEvent(ulong Seq, int CombatIndex, string EventKind, bool HasFullSnapshot, string JsonLine);

    // TaskHelper reports fire-and-forget failures even when the native caller
    // drains and swallows them (EventSynchronizer.AwaitPendingOptionTasks).
    // Keep the first fault with its run, never throw into a native callback.
    private sealed class RunAudit : IDisposable
    {
        private Exception? _fault;
        private int _completedRewards;
        internal readonly string Mode;
        private readonly RunHealth _health = new();
        internal JsonObject? Construction;
        internal JsonArray? AutomaticChoices;
        // Native grid, pile and hand methods reserve even when selecting
        // zero/all candidates. Only the completed task can prove that path.
        internal readonly Dictionary<uint, Task> AutoCandidates = new();

        internal void RecordAutomatic(Player player, uint id)
        {
            (AutomaticChoices ??= new JsonArray()).Add(new JsonObject
            {
                ["player_net_id"] = player.NetId.ToString(CultureInfo.InvariantCulture),
                ["choice_id"] = id
            });
        }

        internal RunAudit(string mode)
        {
            Mode = mode;
            TaskHelper.UnobservedFault += OnFault;
        }

        public void Dispose() => TaskHelper.UnobservedFault -= OnFault;

        internal JsonObject CaptureHealth() => _health.Capture();

        internal void ResumeRewardIds()
        {
            _completedRewards = RunManager.Instance.RewardsSetSynchronizer.GetNextRewardIds().Single();
            AutoCandidates.Clear();
            AutomaticChoices = null;
        }

        internal void OnFault(Exception error)
        {
            if (error is not OperationCanceledException)
                Interlocked.CompareExchange(ref _fault, error, null);
        }

        internal void ThrowIfFaulted()
        {
            if (Volatile.Read(ref _fault) is { } fault)
                throw new InvalidOperationException($"Native run failed ({fault.GetType().Name}): {fault.Message}", fault);
        }

        // BeginRewardsSet assigns consecutive IDs per player, including nested
        // offers. Both taking and explicitly skipping a set complete its ID.
        internal bool RewardsComplete(Player player)
        {
            var sync = RunManager.Instance.RewardsSetSynchronizer;
            int next = sync.GetNextRewardIds().Single();
            while (_completedRewards < next && sync.IsRewardsSetCompleted(player, _completedRewards))
                _completedRewards++;
            return _completedRewards == next;
        }

        internal JsonObject TakeBoundary(Player player, bool setup)
        {
            JsonObject audit = setup && Construction != null ? Construction : new JsonObject();
            audit["version"] = 2;
            foreach (var (id, task) in AutoCandidates)
                if (task.IsCompletedSuccessfully) RecordAutomatic(player, id);
            AutoCandidates.Clear();
            audit["automatic_choices"] = AutomaticChoices ?? new JsonArray();
            AutomaticChoices = null;
            if (setup)
            {
                Construction = null;
                audit["mode"] = Mode;
                audit["rewards_complete"] = RewardsComplete(player);
            }
            else
            {
                var counters = _health.Capture();
                audit["health"] = counters;
                audit["healthy"] = counters["healthy"]!.GetValue<bool>() && Volatile.Read(ref _fault) == null
                    && !CombatManager.Instance.IsInProgress && RewardsComplete(player);
            }
            return audit;
        }
    }

    internal static readonly string[] SupportedCharacters =
        { "IRONCLAD", "SILENT", "DEFECT", "NECROBINDER", "REGENT", "FOOL" };

    internal HeadlessSession()
    {
        _active = this;
    }

    internal static JsonObject DescribeCapabilities()
    {
        JsonObject caps = HeadlessBootstrap.CaptureIdentity();
        caps["protocol"] = "sts2.headless-oracle.worker.v1";
        caps["modes"] = new JsonArray("natural_run", "constructed_combat");
        caps["characters"] = new JsonArray(SupportedCharacters.Select(c => JsonValue.Create(c)).ToArray());
        caps["commands"] = new JsonArray(
            "describe_capabilities", "reset", "observe", "legal_actions", "step",
            "export_trace", "invoke_probe", "close");
        caps["step_actions"] = new JsonArray(
            "play_card", "use_potion", "discard_potion", "end_turn",
            "answer_choice", "choose_event_option", "select_map_node", "proceed_rewards");
        caps["continuous_supported"] = true;
        caps["continuous_game_modes"] = new JsonArray("Standard", "Blitz", "Dread", "Daily");
        caps["custom_supported"] = true;
        caps["continuous_step_actions"] = new JsonArray(
            "claim_reward", "buy", "rest", "open_chest", "take_treasure", "leave_room",
            "advance_act", "confirm_victory", "reload_room", "play_cards", "sphere_tool", "sphere_click");
        caps["constructed_options"] = new JsonArray(
            "max_hp", "hp", "gold", "deck", "keep_starting_relics", "relics", "sea_glass_character", "potions", "encounter", "draw_order");
        caps["multiplayer_supported"] = false;
        caps["dread_supported"] = true;
        return caps;
    }

    internal uint? ConsumeReservation(uint? id)
    {
        if (id.HasValue) _audit?.AutoCandidates.Remove(id.Value);
        if (id == _lastReservedChoiceId) _lastReservedChoiceId = null;
        return id;
    }

    internal void SetPendingChoice(PendingChoice pending)
    {
        if (_continuous && !pending.ChoiceId.HasValue)
            throw new InvalidOperationException("Native card selection has no choice reservation.");
        if (_pendingChoice == null)
            _pendingChoice = pending;
        else if (_continuous)
            _queuedChoices.Enqueue(pending);
        else
            throw new InvalidOperationException("Concurrent card choices are not supported by the solo worker.");
    }

    internal static void EnsureGlobalHooksInstalled()
    {
        if (_globalHooksInstalled) return;
        _globalHooksInstalled = true;

        static MethodInfo Observer(string name) => PatchLedger.M(typeof(ObserverPatches), name);
        ObserveRunTravel();
        Signals.Install();
        PatchLedger.Observe(AccessTools.Method(typeof(EventSynchronizer), nameof(EventSynchronizer.BeginEvent)),
            postfix: Observer(nameof(ObserverPatches.Postfix_EventBegan)));
        PatchLedger.Observe(AccessTools.Method(typeof(EventSynchronizer), "GetChosenOption"),
            postfix: Observer(nameof(ObserverPatches.Postfix_EventChoice)));
        PatchLedger.Observe(AccessTools.DeclaredMethod(typeof(RunManager), "InitializeNewRun"),
            postfix: Observer(nameof(ObserverPatches.Postfix_NewRun)));
        PatchLedger.Observe(AccessTools.Method(typeof(RewardsSetSynchronizer), nameof(RewardsSetSynchronizer.BeginRewardsSet)),
            prefix: Observer(nameof(ObserverPatches.Prefix_RewardSet)));
        PatchLedger.Observe(AccessTools.Method(typeof(RewardsSetSynchronizer), "SkipRewardsSet"),
            prefix: Observer(nameof(ObserverPatches.Prefix_SkipRewardsSet)));
        PatchLedger.Observe(typeof(PlayerChoiceSynchronizer).GetMethod("ReserveChoiceId", BindingFlags.Public | BindingFlags.Instance),
            postfix: Observer(nameof(ObserverPatches.Postfix_ReserveChoiceId)));
        PatchLedger.Observe(AccessTools.Method(typeof(CardSelectCmd), nameof(CardSelectCmd.FromChooseACardScreen)),
            Observer(nameof(ObserverPatches.Prefix_ChooseCard)), Observer(nameof(ObserverPatches.Postfix_ObserveSelection)));
        // Only patch the overloads that actually call GetSelectedCards.
        foreach (string name in new[] { nameof(CardSelectCmd.FromSimpleGridForRewards), nameof(CardSelectCmd.FromSimpleGrid),
            nameof(CardSelectCmd.FromCombatPile), nameof(CardSelectCmd.FromHand), nameof(CardSelectCmd.FromHandForUpgrade),
            nameof(CardSelectCmd.FromDeckGeneric), nameof(CardSelectCmd.FromDeckForUpgrade),
            nameof(CardSelectCmd.FromDeckForTransformation), nameof(CardSelectCmd.FromDeckForEnchantment) })
        {
            var entry = typeof(CardSelectCmd).GetMethods(BindingFlags.Static | BindingFlags.Public)
                .Single(method => method.Name == name && name switch
                {
                    nameof(CardSelectCmd.FromCombatPile) => method.GetParameters().Length == 5,
                    nameof(CardSelectCmd.FromDeckForEnchantment) => method.GetParameters()[0].ParameterType == typeof(IReadOnlyList<CardModel>),
                    _ => true
                });
            PatchLedger.Observe(entry, Observer(nameof(ObserverPatches.Prefix_Selection)),
                Observer(nameof(ObserverPatches.Postfix_ObserveSelection)));
        }
        PatchLedger.Observe(typeof(ActionQueueSet).GetMethod("PauseActionForPlayerChoice", BindingFlags.Public | BindingFlags.Instance),
            prefix: Observer(nameof(ObserverPatches.Prefix_PauseAction)));

        object runMgr = RunManager.Instance;
        object combatMgr = CombatManager.Instance;

        SubscribeEvent(runMgr, "RunStarted", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.BindPerRunSynchronizers();
            object? rs = args.Length > 0 ? args[0] : s._runState;
            JsonObject? audit = s._uiCalibration ? new JsonObject
            {
                ["ui_unlock_state"] = true,
                ["wongo_points"] = s._player!.UnlockState.WongoPoints
            } : null;
            if (audit != null && s._explicitDiscovery)
                audit["discovered_acts"] = new JsonArray(SaveManager.Instance.Progress.DiscoveredActs
                    .Order().Select(id => JsonValue.Create(id.ToString())).ToArray());
            s.RecordEvent("run_started", RunDecisionExtractor.RunInputs(rs), includeFullState: true,
                drainHistoryFirst: false, audit: audit);
        });

        SubscribeEvent(runMgr, "ActEntered", _ =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.BindPerRunSynchronizers();
            s.RecordEvent("act_entered", null, includeFullState: true);
        });

        SubscribeEvent(runMgr, "RoomEntered", _ =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.BindPerRunSynchronizers();
            s.RecordEvent("room_entered", null, includeFullState: true);
        });

        SubscribeEvent(runMgr, "RoomExited", _ =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.RecordEvent("room_exited", null, includeFullState: true);
        });

        SubscribeEvent(combatMgr, "CombatSetUp", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.BindPerRunSynchronizers();
            s.OnCombatStarted();
            s.ApplyPendingDrawOrder();
            s.RecordEvent("combat_setup", RunDecisionExtractor.Encounter(args.Length > 0 ? args[0] : null),
                includeFullState: true, drainHistoryFirst: false, audit: s._audit!.TakeBoundary(s._player!, setup: true));
        });

        SubscribeEvent(combatMgr, "CombatBegan", _ =>
            _active?.RecordIfEnabled("combat_began", null, includeFullState: true));

        SubscribeEvent(combatMgr, "CombatWon", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.RecordEvent("combat_won", null, includeFullState: true);
            // NCombatUi.OnCombatWon waits for animations. Defer the native
            // offer until CombatEnded has run and the action queue is unpaused.
            if (s._continuous) s._wonRoom = (CombatRoom)args[0]!;
        });

        SubscribeEvent(combatMgr, "CombatEnded", _ =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.RecordEvent("combat_ended", null, includeFullState: true,
                audit: s._audit!.TakeBoundary(s._player!, setup: false));
        });

        SubscribeEvent(combatMgr, "CreaturesChanged", _ =>
            _active?.RecordIfEnabled("combat_creatures_changed", null, includeFullState: true));

        SubscribeEvent(combatMgr, "TurnStarted", _ =>
            _active?.RecordIfEnabled("turn_started", null, includeFullState: true));

        SubscribeEvent(combatMgr, "TurnEnded", _ =>
            _active?.RecordIfEnabled("turn_ended", null, includeFullState: true));

        SubscribeEvent(combatMgr, "AboutToSwitchToEnemyTurn", _ =>
            _active?.RecordIfEnabled("about_to_switch_to_enemy_turn", null, includeFullState: true));

        SubscribeEvent(combatMgr, "PlayerEndedTurn", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            object? p = args.Length > 0 ? args[0] : null;
            bool? canUnend = args.Length > 1 && args[1] is bool b ? b : null;
            s.RecordEvent("player_ended_turn", new JsonObject
            {
                ["player_net_id"] = GetULong(p, "NetId")?.ToString(CultureInfo.InvariantCulture),
                ["character_id"] = FormatModelId(GetMember(p, "Character")),
                ["can_unend"] = canUnend
            }, includeFullState: true);
        });

        SubscribeEvent(combatMgr, "PlayerUnendedTurn", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            object? p = args.Length > 0 ? args[0] : null;
            s.RecordEvent("player_unended_turn", new JsonObject
            {
                ["player_net_id"] = GetULong(p, "NetId")?.ToString(CultureInfo.InvariantCulture),
                ["character_id"] = FormatModelId(GetMember(p, "Character"))
            }, includeFullState: true);
        });

        object? history = GetMember(combatMgr, "History");
        if (history != null && BoundObjects.TryAdd(history, history))
        {
            SubscribeEvent(history, "Changed", _ =>
            {
                HeadlessSession? s = _active;
                if (s != null && s._recordingEnabled)
                    s.DrainPendingCombatHistoryEntries();
            });
        }
    }

    private void BindPerRunSynchronizers()
    {
        object runMgr = RunManager.Instance;

        if (_continuous && RunManager.Instance.EventSynchronizer is { } events && BoundObjects.TryAdd(events, events))
        {
            events.PlayerVoteChanged += player =>
                _active?.RecordIfEnabled("event_vote_changed", new JsonObject { ["player_net_id"] = NetIdOf(player) },
                    includeFullState: true);
        }

        object? map = GetMember(runMgr, "MapSelectionSynchronizer");
        if (map != null && BoundObjects.TryAdd(map, map))
        {
            SubscribeEvent(map, "PlayerVoteChanged", args =>
                _active?.RecordIfEnabled("map_vote_changed", new JsonObject
                {
                    ["player_net_id"] = NetIdOf(args[0]),
                    ["old_vote"] = ConvertArbitraryValueToJson(args[1], 2),
                    ["new_vote"] = ConvertArbitraryValueToJson(args[2], 2)
                }, includeFullState: true));
        }

        object? aqs = GetMember(runMgr, "ActionQueueSet");
        if (aqs != null && BoundObjects.TryAdd(aqs, aqs))
        {
            SubscribeEvent(aqs, "ActionEnqueued", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                object? action = args.Length > 0 ? args[0] : null;
                BindIndividualActionEvents(action);
                s.RecordEvent("action_enqueued", new JsonObject
                {
                    ["action"] = StateSnapshotExtractor.ExtractGameAction(action)
                }, includeFullState: true);
            });

            SubscribeEvent(aqs, "ActionResumed", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                uint? actionId = args.Length > 0 && args[0] is uint u ? u : null;
                s.RecordEvent("action_resumed_in_queue", new JsonObject
                {
                    ["resumed_action_id"] = actionId,
                    ["new_action_id"] = GetUInt(aqs, "NextActionId")
                }, includeFullState: true);
            });
        }

        object? exec = GetMember(runMgr, "ActionExecutor");
        if (exec != null && BoundObjects.TryAdd(exec, exec))
        {
            SubscribeEvent(exec, "BeforeActionExecuted", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                object? action = args.Length > 0 ? args[0] : null;
                BindIndividualActionEvents(action);
                s.SetActiveAction(action);
                s.RecordEvent("action_before_execute", new JsonObject
                {
                    ["action"] = StateSnapshotExtractor.ExtractGameAction(action)
                }, includeFullState: true);
            });

            SubscribeEvent(exec, "JustBeforeActionFinishedExecuting", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                object? action = args.Length > 0 ? args[0] : null;
                s.RecordEvent("action_just_before_finished", new JsonObject
                {
                    ["action"] = StateSnapshotExtractor.ExtractGameAction(action)
                }, includeFullState: true);
            });

            SubscribeEvent(exec, "AfterActionExecuted", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                object? action = args.Length > 0 ? args[0] : null;
                s.RecordEvent("action_after_execute", new JsonObject
                {
                    ["action"] = StateSnapshotExtractor.ExtractGameAction(action)
                }, includeFullState: true);
                s.SetActiveAction(null);
            });
        }

        object? choiceSync = GetMember(runMgr, "PlayerChoiceSynchronizer");
        if (choiceSync != null && BoundObjects.TryAdd(choiceSync, choiceSync))
        {
            SubscribeEvent(choiceSync, "PlayerChoiceReceived", args =>
            {
                HeadlessSession? s = _active;
                if (s == null || !s._recordingEnabled) return;
                object? p = args.Length > 0 ? args[0] : null;
                uint choiceId = (uint)args[1]!;
                s._audit!.AutoCandidates.Remove(choiceId);
                object? netResult = args.Length > 2 ? args[2] : null;
                s.RecordEvent("player_choice_received",
                    StateSnapshotExtractor.ExtractPlayerChoiceResult(p, choiceId, netResult),
                    includeFullState: true, audit: s.ChoiceAudit(p, choiceId));
            });
        }
    }

    internal void RecordRewardOffer(int cards, int alternatives, int? selected = null, bool mandatory = false)
    {
        uint id = ConsumeReservation(_lastReservedChoiceId) ?? throw new InvalidOperationException("Unreserved CardReward");
        _choiceEvidence = (id, new JsonObject
        {
            ["source"] = nameof(CardReward), ["min"] = mandatory ? 1 : 0, ["max"] = 1, ["options"] = cards + alternatives,
            ["selected"] = selected.HasValue ? new JsonArray(selected.Value) : cards == 0 ? new JsonArray() : new JsonArray(0)
        });
    }

    private JsonObject? ChoiceAudit(object? player, uint choiceId)
    {
        if (!ReferenceEquals(player, _player) || _choiceEvidence is not { } evidence || evidence.Id != choiceId)
            return null;
        _choiceEvidence = null;
        return evidence.Audit;
    }

    private static void BindIndividualActionEvents(object? action)
    {
        if (action == null || !BoundObjects.TryAdd(action, action)) return;

        SubscribeEvent(action, "BeforeReadyToResumeAfterPlayerChoice", args =>
        {
            object? act = args.Length > 0 ? args[0] : action;
            _active?.RecordIfEnabled("action_ready_to_resume_after_choice", new JsonObject
            {
                ["action"] = StateSnapshotExtractor.ExtractGameAction(act)
            }, includeFullState: true);
        });

        SubscribeEvent(action, "BeforeResumedAfterPlayerChoice", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            object? act = args.Length > 0 ? args[0] : action;
            s.SetActiveAction(act);
            s.RecordEvent("action_resumed_after_choice", new JsonObject
            {
                ["action"] = StateSnapshotExtractor.ExtractGameAction(act)
            }, includeFullState: true);
        });

        SubscribeEvent(action, "BeforeCancelled", args =>
        {
            object? act = args.Length > 0 ? args[0] : action;
            _active?.RecordIfEnabled("action_cancelled", new JsonObject
            {
                ["action"] = StateSnapshotExtractor.ExtractGameAction(act)
            }, includeFullState: true);
        });
    }

    private static class ObserverPatches
    {
        internal static void Postfix_EventBegan(EventSynchronizer __instance)
        {
            if (_active is { _continuous: true, _recordingEnabled: true } s)
                s.RecordEvent("event_began", RunDecisionExtractor.EventBegan(__instance), includeFullState: true);
        }

        internal static void Postfix_EventChoice(EventSynchronizer __instance, Player player, EventModel eventModel,
            int optionIndex, EventOption __result)
        {
            if (_active is not { _continuous: true, _recordingEnabled: true } s) return;
            s.RecordEvent("event_option_chosen", new JsonObject
            {
                ["event_id"] = FormatModelId(eventModel),
                ["player_net_id"] = NetIdOf(player),
                ["text_key"] = __result.TextKey,
                ["relic_id"] = FormatModelId(__result.Relic),
                ["chosen_option_index"] = optionIndex,
                ["page_index"] = GetUInt(__instance, "_pageIndex")
            }, includeFullState: true);
        }

        // Same boundaries as RecorderMod.cs:737,902. GenerateRooms consumes
        // UpFront after this callback; BeginRewardsSet increments nextId.
        internal static void Postfix_NewRun()
        {
            if (_active is { _continuous: true, _recordingEnabled: true } s)
                s.RecordEvent("run_initialized_new", null, includeFullState: true, drainHistoryFirst: false);
        }

        internal static void Prefix_RewardSet(RewardsSetSynchronizer __instance, RewardsSet set)
        {
            if (_active is not { _continuous: true, _recordingEnabled: true } s) return;
            var payload = RunDecisionExtractor.RewardSet(set);
            payload["set_id"] = __instance.GetNextRewardIds().Single();
            payload["reward_states"] = RunDecisionExtractor.RewardStates(__instance);
            s.RecordEvent("rewards_set_began", payload, includeFullState: true);
        }

        // Same prefix as the desktop recorder, whether the source is a
        // nonterminal Skip button or BeforeLeavingRoom after a travel vote.
        internal static void Prefix_SkipRewardsSet(object setState)
        {
            if (_active is not { _continuous: true, _recordingEnabled: true } s) return;
            if (GetMember(setState, "set") is not RewardsSet set)
                throw new InvalidOperationException("Missing skipped reward set.");
            s.RecordEvent("rewards_set_skipped", RunDecisionExtractor.RewardSet(set), includeFullState: true);
        }

        [HarmonyPrefix]
        internal static void Prefix_ChooseCard(bool canSkip, out HeadlessCardSelector.Entry? __state) =>
            Enter(nameof(CardSelectCmd.FromChooseACardScreen), !canSkip, canSkip, out __state);

        internal static void Prefix_Selection(MethodBase __originalMethod, object[] __args, out HeadlessCardSelector.Entry? __state) =>
            Enter(__originalMethod.Name, false, __args.OfType<CardSelectorPrefs>().Any(p => p.Cancelable), out __state);

        private static void Enter(string name, bool mandatory, bool cancelable, out HeadlessCardSelector.Entry? previous)
        {
            previous = HeadlessCardSelector.CurrentEntry.Value;
            HeadlessCardSelector.CurrentEntry.Value = new(name, mandatory, cancelable);
        }

        internal static void Postfix_ObserveSelection(Task __result, HeadlessCardSelector.Entry? __state)
        {
            var entry = HeadlessCardSelector.CurrentEntry.Value;
            HeadlessCardSelector.CurrentEntry.Value = __state;
            HeadlessSession? s = _active;
            if (s != null && s._recordingEnabled && entry?.ReservedId is uint id && s._lastReservedChoiceId == id)
                s._audit!.AutoCandidates.Add(id, __result);
        }

        [HarmonyPostfix]
        internal static void Postfix_ReserveChoiceId(Player player, uint __result)
        {
            HeadlessSession? s = _active;
            if (s == null) return;
            // The same synchronizer also reserves IDs for remote players.
            // Their pending drafts must not overwrite a paused local selector.
            if (ReferenceEquals(player, s._player))
            {
                s._lastReservedChoiceId = __result;
                if (HeadlessCardSelector.CurrentEntry.Value is { } entry) entry.ReservedId ??= __result;
            }
            if (s._recordingEnabled)
            {
                s.RecordEvent("player_choice_reserved", new JsonObject
                {
                    ["player_net_id"] = player.NetId.ToString(CultureInfo.InvariantCulture),
                    ["choice_id"] = __result
                }, includeFullState: true);
            }
        }

        [HarmonyPrefix]
        internal static void Prefix_PauseAction(GameAction action, PlayerChoiceOptions options)
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.RecordEvent("action_paused_for_player_choice", new JsonObject
            {
                ["action"] = StateSnapshotExtractor.ExtractGameAction(action),
                ["options"] = options.ToString()
            }, includeFullState: true);
        }
    }

    private void RecordIfEnabled(string eventKind, JsonObject? payload, bool includeFullState)
    {
        if (_recordingEnabled)
            RecordEvent(eventKind, payload, includeFullState);
    }

    private void OnCombatStarted()
    {
        _combatIndex++;
        _combatStepIdx = 0;
        _lastHistoryCount = 0;
        _inCombat = true;
    }

    private void SetActiveAction(object? action)
    {
        if (action == null)
        {
            _activeActionId = null;
            _activeActionClass = null;
        }
        else
        {
            _activeActionId = GetUInt(action, "Id");
            _activeActionClass = action.GetType().Name;
        }
    }

    private void DrainPendingCombatHistoryEntries()
    {
        if (!_recordingEnabled || _combatIndex == 0) return;
        object? history = GetMember(CombatManager.Instance, "History");
        if (GetMember(history, "_entries") is not IList entries) return;
        if (entries.Count < _lastHistoryCount) _lastHistoryCount = 0;

        while (_lastHistoryCount < entries.Count)
        {
            int idx = _lastHistoryCount++;
            _combatStepIdx++;
            object entry = entries[idx]!;
            RecordEventCore("combat_history_entry", new JsonObject
            {
                ["combat_index"] = _combatIndex,
                ["combat_step_idx"] = _combatStepIdx,
                ["active_action_id"] = _activeActionId,
                ["active_action_class"] = _activeActionClass,
                ["history_entry"] = StateSnapshotExtractor.ExtractCombatHistoryEntry(entry, idx)
            }, includeFullState: true);
        }
    }

    private void RecordEvent(string eventKind, JsonObject? payload, bool includeFullState,
        bool drainHistoryFirst = true, JsonObject? audit = null)
    {
        if (!_recordingEnabled) return;
        if (drainHistoryFirst) DrainPendingCombatHistoryEntries();
        RecordEventCore(eventKind, payload, includeFullState, audit);
    }

    private void RecordEventCore(string eventKind, JsonObject? payload, bool includeFullState, JsonObject? audit = null,
        JsonNode? snapshot = null)
    {
        ulong seq = _seq + 1;
        var envelope = new JsonObject
        {
            ["schema"] = "sts2_ideal.recorder.v2",
            ["session_id"] = _sessionId,
            ["seq"] = seq,
            ["timestamp_utc"] = "1970-01-01T00:00:00.0000000+00:00",
            ["combat_index"] = _combatIndex,
            ["combat_step_idx"] = _combatStepIdx,
            ["active_action_id"] = _activeActionId,
            ["active_action_class"] = _activeActionClass,
            ["event_kind"] = eventKind
        };
        if (_seq == 0)
            envelope["version_metadata"] = HeadlessBootstrap.CaptureIdentity();
        if (RunDecisionExtractor.WithInputKind(eventKind, payload) is { } recorded)
            envelope["payload"] = recorded;
        if (audit != null)
            envelope["oracle_audit"] = audit;
        DrainSignals(envelope);
        if (includeFullState)
        {
            bool compactRun = !_uiCalibration && _inCombat && eventKind is not
                ("combat_setup" or "combat_ended" or "room_entered" or "room_exited" or "run_started" or "act_entered"
                 or "run_ended" or "run_cleanup");
            envelope["state_snapshot"] = snapshot ?? StateSnapshotExtractor.ExtractFullSnapshot(
                includeCanonicalSaveJson: false, compactRunState: compactRun);
        }

        string line = envelope.ToJsonString(new JsonSerializerOptions
        {
            WriteIndented = false,
            Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
        });
        _events.Add(new RecordedEvent(seq, _combatIndex, eventKind, includeFullState, line));
        _seq = seq;
        if (eventKind == "combat_ended")
            _inCombat = false;
    }

    internal JsonObject Reset(JsonObject req)
    {
        TeardownCurrentRun();
        _events.Clear();
        string mode = req["mode"]?.GetValue<string>() ?? "natural_run";
        _audit = new RunAudit(mode);
        bool initialized = false;
        try
        {
            JsonObject response = ResetRun(req, mode);
            initialized = true;
            return response;
        }
        finally
        {
            if (!initialized)
            {
                TeardownCurrentRun();
                _events.Clear();
            }
        }
    }

    private JsonObject ResetRun(JsonObject req, string mode)
    {
        _continuous = req["continuous"]?.GetValue<bool>() ?? false;
        if (_continuous) _captureId = Guid.NewGuid().ToString("N");
        if (_continuous)
        {
            if (mode != "natural_run")
                throw new ArgumentException("continuous requires a natural run.");
            foreach (var (key, value) in req)
                if (value == null || key is not ("cmd" or "id" or "mode" or "continuous" or "character" or "seed" or "ascension"
                    or "game_mode" or "ui_unlock_state" or "is_custom" or "modifiers" or "daily_date"))
                    throw new ArgumentException($"Unsupported or null continuous reset field '{key}'.");
            _ = HostRunStore();
        }
        _uiCalibration = req.ContainsKey("ui_unlock_state");
        _explicitDiscovery = req["ui_unlock_state"] is JsonObject profile && profile.ContainsKey("discovered_acts");
        if (_uiCalibration && (mode != "natural_run" || req.ContainsKey("act1") || req["ui_unlock_state"] is not JsonObject))
            throw new ArgumentException("ui_unlock_state requires a natural run without an act override.");
        if (req["ui_unlock_state"] is JsonObject input)
            VeteranProfile.RestoreRecorded(input, _continuous);
        else
            VeteranProfile.Restore();
        FidelityAndSchedulingPatches.ResetLivelockCounter(armed: true);

        UnlockState unlockState = VeteranProfile.CreateUnlockState();
        RunLaunch launch = ResolveLaunch(req, unlockState, _continuous);
        Player player = Player.CreateForNewRun(launch.Character, unlockState, 1uL);
        string seed = launch.Seed;
        string? act1Override = req["act1"]?.GetValue<string>()?.Trim().ToUpperInvariant();

        Rng actRng = new Rng(StringHelper.GetDeterministicHashCode(seed), "act_selection");
        // StartRunLobby.GetUnlockState uses all epochs for Daily act selection,
        // but GeneratePlayers uses the actual per-player unlock save.
        var actUnlocks = launch.Mode == GameMode.Daily ? UnlockState.all : unlockState;
        List<ActModel> acts = ActModel.GetRandomList(actRng, actUnlocks, isMultiplayer: false).ToList();
        if (!string.IsNullOrEmpty(act1Override))
            acts[0] = ResolveAct(act1Override);

        RunState runState = RunState.CreateForNewRun(
            new[] { player },
            acts.Select(a => a.ToMutable()).ToList(),
            launch.Modifiers,
            launch.Mode,
            isCustom: launch.Custom,
            ascensionLevel: launch.Ascension,
            seed: seed);

        ResetInstanceIds();
        _seq = 0;
        _combatIndex = 0;
        _combatStepIdx = 0;
        _lastHistoryCount = 0;
        _activeActionId = null;
        _activeActionClass = null;
        _inCombat = false;
        _pendingChoice = null;
        _lastReservedChoiceId = null;
        _choiceEvidence = null;
        _pendingDrawOrder = null;
        _sessionId = $"headless_{launch.Character.Id.Entry.ToLowerInvariant()}_{seed}";
        _stateOrigin = mode == "constructed_combat" ? "constructed" : "natural";
        _runState = runState;
        _player = player;
        _recordingEnabled = true;

        RunManager.Instance.SetUpNewSingleplayer(runState, shouldSave: _continuous, dailyTime: launch.DailyTime);
        BindPerRunSynchronizers();
        SetUpRunSelectors();

        RunSync(StartRun(runState, player, mode, req));
        PumpToQuiescence();

        return DecisionResponse(new JsonObject { ["ok"] = true, ["mode"] = mode, ["state_origin"] = _stateOrigin }, req, reset: true);
    }

    // One root task owns initialization. A selector may suspend any pickup;
    // only its continuation may start the next pickup or enter the room.
    private async Task StartRun(RunState runState, Player player, string mode, JsonObject req)
    {
        await RunManager.Instance.FinalizeStartingRelics();
        RunManager.Instance.Launch();
        if (mode == "natural_run")
        {
            await RunManager.Instance.EnterAct(0, doTransition: false);
            return;
        }
        if (mode != "constructed_combat")
            throw new ArgumentException($"Unsupported reset mode: '{mode}'. Expected 'natural_run' or 'constructed_combat'.");

        await RunManager.Instance.SetActInternal(0);

        if (req["max_hp"] != null)
            player.Creature.SetMaxHpInternal(req["max_hp"]!.GetValue<int>());
        if (req["hp"] != null)
            player.Creature.SetCurrentHpInternal(req["hp"]!.GetValue<int>());
        if (req["gold"] != null)
            player.Gold = req["gold"]!.GetValue<int>();

        if (req["deck"] is JsonArray deckArr)
        {
            foreach (CardModel existing in player.Deck.Cards.ToList())
                player.Deck.RemoveInternal(existing);
            foreach (JsonNode? item in deckArr)
            {
                var (entry, upgraded, rider) = ReadCardRequest(item);
                CardModel card = runState.CreateCard(ResolveCard(entry), player);
                if (card is MadScience science)
                {
                    // TinkerTime.RiderChosen sets both fields before adding the card to the deck.
                    science.TinkerTimeType = RiderType(rider);
                    science.TinkerTimeRider = rider;
                }
                if (upgraded == true && card.IsUpgradable)
                    CardCmd.Upgrade(card);
                player.Deck.AddInternal(card);
            }
        }

        if (req["keep_starting_relics"]?.GetValue<bool>() == false)
        {
            foreach (RelicModel existing in player.Relics.ToList())
                player.RemoveRelicInternal(existing, silent: true);
        }

        // Freeze the applied baseline before AfterObtained can transform the
        // deck, replace starting relics, change HP or spend gold.
        var startingRelics = new JsonArray();
        foreach (RelicModel relic in player.Relics)
            startingRelics.Add(relic.Id.Entry);
        var obtainedRelics = new JsonArray();
        var procuredPotions = new JsonArray();
        var construction = new JsonObject
        {
            ["deck"] = CaptureCards(player.Deck.Cards, player.Deck.Cards.Count),
            ["hp"] = player.Creature.CurrentHp,
            ["max_hp"] = player.Creature.MaxHp,
            ["gold"] = player.Gold,
            ["starting_relics"] = startingRelics,
            ["relics"] = obtainedRelics,
            ["potions"] = procuredPotions
        };

        if (req["relics"] is JsonArray relicArr)
        {
            int reservedPotionSlots = (req["potions"] as JsonArray)?.Count ?? 0;
            using var rewards = new PickupRewards(reservedPotionSlots);
            foreach (JsonNode? item in relicArr)
            {
                string relicEntry = (item?.GetValue<string>() ?? throw new ArgumentException("Invalid relic entry")).Trim().ToUpperInvariant();
                RelicModel canonical = ResolveRelic(relicEntry);
                RelicModel mutable = (RelicModel)canonical.ToMutable();
                if (mutable is MegaCrit.Sts2.Core.Models.Relics.SeaGlass glass)
                {
                    string offer = req["sea_glass_character"]?.GetValue<string>()?.Trim()
                        ?? throw new ArgumentException("SEA_GLASS requires sea_glass_character (Orobas offer)");
                    glass.CharacterId = ResolveCharacter(offer).Id;
                    construction["sea_glass_character"] = glass.CharacterId.Entry;
                }
                else if (mutable is MegaCrit.Sts2.Core.Models.Relics.DustyTome tome)
                {
                    // Darv.GenerateInitialOptions prepares the offer before pickup.
                    tome.SetupForPlayer(player);
                    if (tome.AncientCard == null)
                        throw new ArgumentException("DUSTY_TOME requires an eligible ancient card.");
                }
                RelicModel obtained = await RelicCmd.Obtain(mutable, player);
                if (player.Creature.IsDead)
                    throw new ArgumentException($"Player died obtaining {relicEntry} before combat.");
                obtainedRelics.Add(obtained.Id.Entry);
            }
        }

        if (req["potions"] is JsonArray potionArr)
        {
            foreach (JsonNode? item in potionArr)
            {
                string potEntry = (item?.GetValue<string>() ?? throw new ArgumentException("Invalid potion entry")).Trim().ToUpperInvariant();
                PotionModel canonical = ResolvePotion(potEntry);
                PotionModel mutable = (PotionModel)canonical.ToMutable();
                PotionProcureResult result = await PotionCmd.TryToProcure(mutable, player);
                if (result.success)
                    procuredPotions.Add(result.potion.Id.Entry);
            }
        }

        if (req["draw_order"] is JsonArray drawOrderArr)
        {
            var desired = new List<(string Entry, bool? Upgraded, Rider Rider)>(drawOrderArr.Count);
            foreach (JsonNode? item in drawOrderArr)
            {
                var request = ReadCardRequest(item);
                _ = ResolveCard(request.Entry);
                desired.Add(request);
            }
            _pendingDrawOrder = desired;
        }
        _audit!.Construction = construction;

        string? encName = req["encounter"]?.GetValue<string>()?.Trim().ToUpperInvariant();
        EncounterModel encounter;
        if (!string.IsNullOrEmpty(encName))
        {
            encounter = (EncounterModel)ResolveEncounter(encName).ToMutable();
        }
        else
        {
            // Default to first monster encounter generated for Act 1.
            encounter = (EncounterModel)runState.Act.AllEncounters.First(e => e.RoomType == RoomType.Monster).ToMutable();
        }

        // Use the earliest matching point (leftmost on ties), independent of
        // quest markers. Debug entry keeps the requested encounter, not a new roll.
        MapPoint point;
        if (encounter.RoomType == RoomType.Boss)
            point = runState.Map.BossMapPoint;
        else
        {
            MapPointType type = encounter.RoomType switch
            {
                RoomType.Monster => MapPointType.Monster,
                RoomType.Elite => MapPointType.Elite,
                _ => throw new ArgumentException($"Not a combat room: {encounter.RoomType}.")
            };
            point = runState.Map.GetAllMapPoints().Where(p => p.PointType == type).MinBy(p => p.coord.row)
                ?? throw new InvalidOperationException($"Generated map has no {type} point.");
        }
        await RunManager.Instance.EnterMapCoordDebug(point.coord, encounter.RoomType, point.PointType, encounter, false);
    }

    // Keep the native test selector installed across choice suspensions but
    // never leak the constructed run's reserved slots into another operation.
    private sealed class PickupRewards : IDisposable
    {
        private readonly Func<RewardsSet, Task>? _previous = RewardsSet.testSelector;

        internal PickupRewards(int reservedPotionSlots)
        {
            RewardsSet.testSelector = set => SelectPickupRewards(set, reservedPotionSlots);
        }

        public void Dispose() => RewardsSet.testSelector = _previous;
    }

    private static async Task SelectPickupRewards(RewardsSet set, int reservedPotionSlots)
    {
        var manager = RunManager.Instance;
        var run = set.Player.RunState;
        // CardReward.OnSelect and PotionReward.OnSkipped write to the current
        // history entry. Only real reward offers need a room before combat.
        if (run.CurrentMapPointHistoryEntry == null)
        {
            MapPoint start = run.Map.StartingMapPoint;
            await manager.EnterMapCoordDebug(start.coord, RoomType.Map, start.PointType, showTransition: false);
        }

        var sync = manager.RewardsSetSynchronizer;
        var selectors = manager.CardSelectorStack;
        foreach (Reward reward in set.Rewards)
        {
            // The set has already been generated. Leave space for explicitly
            // requested potions and let the native skip record the remaining offers.
            if (!set.DisallowSkipping && reward is PotionReward &&
                set.Player.PotionSlots.Count(p => p == null) <= reservedPotionSlots)
                continue;

            // Only CardReward reads GetSelector instead of LocalSelector.
            // A broader scope would bypass choice IDs for nested deck picks.
            using var scope = reward is CardReward && selectors.LocalSelector is { } local &&
                              selectors.GetSelector(set.Player) == null
                ? selectors.PushSelector(set.Player, local)
                : null;
            await sync.SelectLocalReward(reward);
        }
        if (!sync.IsRewardsSetCompleted(set))
        {
            if (set.DisallowSkipping)
                throw new InvalidOperationException($"Mandatory native rewards set {set.Id} did not complete.");
            sync.SkipLocalRewardsSet();
        }
    }

    private static CardType RiderType(Rider rider) => rider switch
    {
        Rider.Sapping or Rider.Violence or Rider.Choking => CardType.Attack,
        Rider.Energized or Rider.Wisdom or Rider.Chaos => CardType.Skill,
        Rider.Expertise or Rider.Curious or Rider.Improvement => CardType.Power,
        _ => throw new ArgumentException("Invalid MAD_SCIENCE tinker_time_rider")
    };

    private static (string Entry, bool? Upgraded, Rider Rider) ReadCardRequest(JsonNode? item)
    {
        var obj = item as JsonObject;
        string entry = ((item as JsonValue ?? obj?["entry"])?.GetValue<string>()
            ?? throw new ArgumentException("Missing card entry")).Trim().ToUpperInvariant();
        Rider rider = Rider.None;
        if (entry == "MAD_SCIENCE")
        {
            string? name = obj?["tinker_time_rider"]?.GetValue<string>();
            if (!Enum.TryParse(name, true, out rider) || rider == Rider.None || !Enum.IsDefined(rider)
                || !string.Equals(rider.ToString(), name, StringComparison.OrdinalIgnoreCase))
                throw new ArgumentException("MAD_SCIENCE requires a valid tinker_time_rider");
        }
        else if (obj?.ContainsKey("tinker_time_rider") == true)
            throw new ArgumentException("tinker_time_rider is only valid on MAD_SCIENCE");
        return (entry, obj?["upgraded"]?.GetValue<bool>(), rider);
    }

    private static JsonArray CaptureCards(IReadOnlyList<CardModel> cards, int count)
    {
        var result = new JsonArray();
        for (int i = 0; i < count; i++)
        {
            CardModel card = cards[i];
            var observed = new JsonObject { ["entry"] = card.Id.Entry, ["upgraded"] = card.CurrentUpgradeLevel > 0 };
            if (card is MadScience science)
            {
                observed["tinker_time_rider"] = science.TinkerTimeRider.ToString().ToUpperInvariant();
                observed["tinker_time_type"] = science.TinkerTimeType.ToString();
            }
            result.Add(observed);
        }
        return result;
    }

    private void ApplyPendingDrawOrder()
    {
        if (_audit!.Construction is not { } construction)
            return;
        if (_pendingDrawOrder is not { Count: > 0 } desired)
        {
            construction["draw_order"] = new JsonArray();
            return;
        }
        _pendingDrawOrder = null;

        CardPile drawPile = _player?.PlayerCombatState?.DrawPile
            ?? throw new InvalidOperationException("No native draw pile for constructed draw_order.");
        var chosen = new List<CardModel>(desired.Count);
        var used = new HashSet<CardModel>();
        foreach (var (entry, upgraded, rider) in desired)
        {
            CardModel? match = drawPile.Cards.FirstOrDefault(c =>
                !used.Contains(c)
                && string.Equals(c.Id.Entry, entry, StringComparison.OrdinalIgnoreCase)
                && (c is not MadScience science || science.TinkerTimeRider == rider)
                && (!upgraded.HasValue || (c.CurrentUpgradeLevel > 0) == upgraded.Value));
            if (match == null)
            {
                throw new ArgumentException(
                    $"draw_order entry '{entry}'{(upgraded.HasValue ? $" (upgraded={upgraded.Value})" : "")} not found in draw pile.");
            }
            used.Add(match);
            chosen.Add(match);
        }
        // Move in reverse so chosen[0] lands at index 0 (top of draw pile), using the native pile primitive.
        for (int i = chosen.Count - 1; i >= 0; i--)
            drawPile.MoveToTopInternal(chosen[i]);
        construction["draw_order"] = CaptureCards(drawPile.Cards, desired.Count);
    }

    internal JsonObject Observe()
    {
        _audit?.ThrowIfFaulted();
        AbstractRoom? room = _runState?.CurrentRoom;
        bool inCombat = CombatManager.Instance.IsInProgress && !CombatManager.Instance.IsEnding;
        JsonObject obs = new()
        {
            ["session_id"] = _sessionId,
            ["state_origin"] = _stateOrigin,
            ["room_type"] = room?.GetType().Name,
            ["room_kind"] = room?.RoomType.ToString(),
            ["in_combat"] = inCombat,
            ["combat_ended"] = _combatIndex > 0 && !_inCombat,
            ["combat_index"] = _combatIndex,
            ["run_ended"] = RunManager.Instance.IsGameOver,
            ["recorded_events"] = _events.Count,
            ["pending_choice"] = _pendingChoice?.ToJson(),
            ["state_snapshot"] = _runState != null
                ? StateSnapshotExtractor.ExtractFullSnapshot(includeCanonicalSaveJson: false, compactRunState: false)
                : null
        };
        if (_continuous && _runState != null) ObserveRun(obs, room);
        return obs;
    }

    internal JsonObject LegalActions()
    {
        _audit?.ThrowIfFaulted();
        var actions = new JsonArray();
        if (_runState == null || _player == null)
            return new JsonObject { ["actions"] = actions };

        if (_pendingChoice != null)
        {
            actions.Add(new JsonObject
            {
                ["kind"] = "answer_choice",
                ["choice"] = _pendingChoice.ToJson()
            });
            return new JsonObject { ["actions"] = actions };
        }

        if (CombatManager.Instance.IsInProgress && !CombatManager.Instance.IsEnding)
        {
            CombatState? cs = CombatManager.Instance.DebugOnlyGetState();
            PlayerCombatState? pcs = _player.PlayerCombatState;
            if (cs != null && pcs != null && cs.CurrentSide == CombatSide.Player && !_player.Creature.IsDead)
            {
                IReadOnlyList<CardModel> hand = pcs.Hand.Cards;
                for (int i = 0; i < hand.Count; i++)
                {
                    CardModel card = hand[i];
                    if (!card.CanPlay(out _, out _)) continue;
                    uint combatCardIdx = NetCombatCard.FromModel(card).CombatCardIndex;
                    bool needsTarget = card.TargetType is TargetType.AnyEnemy or TargetType.AnyAlly;
                    var validTargets = new JsonArray();
                    if (needsTarget)
                    {
                        foreach (Creature c in cs.Creatures)
                        {
                            if (c.CombatId.HasValue && card.IsValidTarget(c)
                                && (!_continuous || (c.IsHittable && Hook.ShouldAllowTargeting(cs, c, out _))))
                                validTargets.Add(c.CombatId.Value);
                        }
                        if (validTargets.Count == 0) continue;
                    }
                    actions.Add(new JsonObject
                    {
                        ["kind"] = "play_card",
                        ["hand_index"] = i,
                        ["combat_card_index"] = combatCardIdx,
                        ["entry"] = card.Id.Entry,
                        ["target_type"] = card.TargetType.ToString(),
                        ["valid_targets"] = validTargets
                    });
                }

                for (int slot = 0; slot < _player.PotionSlots.Count; slot++)
                {
                    PotionModel? pot = _player.PotionSlots[slot];
                    if (pot == null || (_continuous && !CanManagePotion(pot))) continue;
                    if ((pot.Usage is PotionUsage.CombatOnly or PotionUsage.AnyTime)
                        && (!_continuous || pot.PassesCustomUsabilityCheck))
                    {
                        var validTargets = new JsonArray();
                        if (pot.TargetType.IsSingleTarget())
                        {
                            foreach (Creature c in cs.Creatures)
                            {
                                if (c.CombatId.HasValue && pot.IsValidTarget(c)
                                    && (!_continuous || (c.IsHittable && Hook.ShouldAllowTargeting(cs, c, out _))))
                                    validTargets.Add(c.CombatId.Value);
                            }
                            if (validTargets.Count > 0)
                            {
                                actions.Add(new JsonObject
                                {
                                    ["kind"] = "use_potion",
                                    ["slot"] = slot,
                                    ["entry"] = pot.Id.Entry,
                                    ["target_type"] = pot.TargetType.ToString(),
                                    ["valid_targets"] = validTargets
                                });
                            }
                        }
                        else
                        {
                            actions.Add(new JsonObject
                            {
                                ["kind"] = "use_potion",
                                ["slot"] = slot,
                                ["entry"] = pot.Id.Entry,
                                ["target_type"] = pot.TargetType.ToString(),
                                ["valid_targets"] = validTargets
                            });
                        }
                    }
                    actions.Add(new JsonObject
                    {
                        ["kind"] = "discard_potion",
                        ["slot"] = slot,
                        ["entry"] = pot.Id.Entry
                    });
                }

                actions.Add(new JsonObject
                {
                    ["kind"] = "end_turn",
                    ["turn_number"] = pcs.TurnNumber
                });
            }
            return new JsonObject { ["actions"] = actions };
        }

        if (_continuous)
        {
            AddContinuousActions(actions);
            return new JsonObject { ["actions"] = actions };
        }

        AbstractRoom? room = _runState.CurrentRoom;
        if (room is EventRoom)
        {
            EventModel? localEvt = RunManager.Instance.EventSynchronizer.GetLocalEvent();
            if (localEvt != null && !localEvt.IsFinished)
            {
                IReadOnlyList<EventOption> opts = localEvt.CurrentOptions;
                for (int i = 0; i < opts.Count; i++)
                {
                    EventOption opt = opts[i];
                    if (opt.IsLocked) continue;
                    actions.Add(new JsonObject
                    {
                        ["kind"] = "choose_event_option",
                        ["index"] = i,
                        ["text_key"] = opt.TextKey,
                        ["is_proceed"] = opt.IsProceed
                    });
                }
                if (actions.Count > 0)
                    return new JsonObject { ["actions"] = actions };
            }
        }

        // Map navigation options (after Neow/Event finish, Combat finish, or MapRoom)
        MapPoint? currentPoint = _runState.CurrentMapPoint;
        if (currentPoint != null && currentPoint.Children.Count > 0)
        {
            foreach (MapPoint child in currentPoint.Children.OrderBy(p => p.coord.row).ThenBy(p => p.coord.col))
            {
                actions.Add(new JsonObject
                {
                    ["kind"] = "select_map_node",
                    ["col"] = child.coord.col,
                    ["row"] = child.coord.row,
                    ["point_type"] = child.PointType.ToString()
                });
            }
        }

        return new JsonObject { ["actions"] = actions };
    }

    internal JsonObject Step(JsonObject req)
    {
        _audit?.ThrowIfFaulted();
        if (_runState == null || _player == null)
            throw new InvalidOperationException("No active run. Call 'reset' first.");

        string kind = req["kind"]?.GetValue<string>()
            ?? throw new ArgumentException("step request missing 'kind'.");
        if (_pendingChoice != null && kind != "answer_choice")
            throw new InvalidOperationException("A player choice is pending; call 'answer_choice' first.");
        if (_continuous && kind != "play_cards") ValidateRunAction(kind, req);
        int eventsBefore = _events.Count;
        FidelityAndSchedulingPatches.ResetLivelockCounter(armed: true);

        switch (kind)
        {
            case "play_card":
                RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(PreparePlayCard(req));
                PumpToQuiescence();
                break;
            case "play_cards" when _continuous:
                StepPlayCards(req);
                break;
            case "use_potion":
                StepUsePotion(req);
                break;
            case "discard_potion":
                StepDiscardPotion(req);
                break;
            case "end_turn":
                StepEndTurn();
                break;
            case "answer_choice":
                StepAnswerChoice(req);
                break;
            case "choose_event_option":
                StepChooseEventOption(req);
                break;
            case "sphere_tool" or "sphere_click" when _crystalSphere is { Waiting: true } sphere:
                RunSync(sphere.Step(kind, req));
                PumpToQuiescence();
                break;
            case "select_map_node":
                StepSelectMapNode(req);
                break;
            case "claim_reward" when _continuous:
                RunSync(ClaimReward(req));
                PumpToQuiescence();
                break;
            case "proceed_rewards":
                RunSync(_continuous ? ProceedRewards() : RunManager.Instance.ProceedFromTerminalRewardsScreenAsync());
                PumpToQuiescence();
                break;
            default:
                if (_continuous && TryStepRunTravel(kind, req)) break;
                if (!_continuous || RunRoomAction(kind, req) is not { } roomAction)
                    throw new ArgumentException($"Unsupported step kind: '{kind}'.");
                RunSync(roomAction);
                PumpToQuiescence();
                break;
        }

        JsonObject response = DecisionResponse(new JsonObject { ["ok"] = true, ["action"] = kind }, req);
        response["events_emitted"] = _events.Count - eventsBefore;
        return response;
    }

    private PlayCardAction PreparePlayCard(JsonObject req)
    {
        CombatState cs = CombatManager.Instance.DebugOnlyGetState()
            ?? throw new InvalidOperationException("Not in combat.");
        PlayerCombatState pcs = _player!.PlayerCombatState
            ?? throw new InvalidOperationException("PlayerCombatState is null.");

        CardModel? card = null;
        if (req["combat_card_index"] != null)
        {
            uint cci = req["combat_card_index"]!.GetValue<uint>();
            card = pcs.Hand.Cards.FirstOrDefault(c => NetCombatCard.FromModel(c).CombatCardIndex == cci);
            if (card == null)
                throw new ArgumentException($"Card with combat_card_index {cci} is not in hand.");
        }
        else if (req["hand_index"] != null)
        {
            int idx = req["hand_index"]!.GetValue<int>();
            if (idx < 0 || idx >= pcs.Hand.Cards.Count)
                throw new ArgumentOutOfRangeException(nameof(idx), $"hand_index {idx} out of range (hand size {pcs.Hand.Cards.Count}).");
            card = pcs.Hand.Cards[idx];
        }
        else
        {
            throw new ArgumentException("play_card requires 'combat_card_index' or 'hand_index'.");
        }

        Creature? target = null;
        if (req["target_id"] != null)
        {
            uint tid = req["target_id"]!.GetValue<uint>();
            target = cs.GetCreature(tid) ?? throw new ArgumentException($"Unknown target_id {tid}.");
        }
        else if (card.TargetType is TargetType.AnyEnemy or TargetType.AnyAlly)
        {
            throw new ArgumentException($"Card {card.Id.Entry} requires 'target_id' (TargetType={card.TargetType}).");
        }

        return new PlayCardAction(card, target);
    }

    private void StepUsePotion(JsonObject req)
    {
        int slot = req["slot"]?.GetValue<int>() ?? throw new ArgumentException("use_potion requires 'slot'.");
        if (slot < 0 || slot >= _player!.PotionSlots.Count)
            throw new ArgumentOutOfRangeException(nameof(slot));
        PotionModel potion = _player.PotionSlots[slot]
            ?? throw new InvalidOperationException($"Potion slot {slot} is empty.");

        Creature? target = null;
        if (req["target_id"] != null)
        {
            uint tid = req["target_id"]!.GetValue<uint>();
            CombatState? cs = CombatManager.Instance.DebugOnlyGetState();
            target = cs?.GetCreature(tid) ?? throw new ArgumentException($"Unknown target_id {tid}.");
        }

        if (_continuous) potion.EnqueueManualUse(target);
        else RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(
            new UsePotionAction(potion, target, CombatManager.Instance.IsInProgress));
        PumpToQuiescence();
    }

    private void StepDiscardPotion(JsonObject req)
    {
        int slot = req["slot"]?.GetValue<int>() ?? throw new ArgumentException("discard_potion requires 'slot'.");
        if (slot < 0 || slot >= _player!.PotionSlots.Count || _player.PotionSlots[slot] == null)
            throw new InvalidOperationException($"Potion slot {slot} is empty or invalid.");

        var action = new DiscardPotionGameAction(_player, (uint)slot, CombatManager.Instance.IsInProgress);
        RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(action);
        PumpToQuiescence();
    }

    private void StepEndTurn()
    {
        PlayerCombatState pcs = _player!.PlayerCombatState
            ?? throw new InvalidOperationException("Not in combat.");

        int previousTurn = pcs.TurnNumber;
        var action = new EndPlayerTurnAction(_player, previousTurn);
        RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(action);
        PumpToQuiescence(waitForTurnAdvanceFrom: previousTurn);
    }

    private void StepAnswerChoice(JsonObject req)
    {
        PendingChoice choice = _pendingChoice
            ?? throw new InvalidOperationException("No pending player choice.");

        bool skip = req["skip"]?.GetValue<bool>() ?? false;
        if (_continuous)
        {
            if (req["choice_id"] != null && req["choice_id"]!.GetValue<uint>() != choice.ChoiceId)
                throw new ArgumentException("choice_id does not match the pending choice.");
            if ((skip ? 1 : 0) + (req["option_indices"] != null ? 1 : 0) + (req["combat_card_indices"] != null ? 1 : 0) != 1)
                throw new ArgumentException("Supply exactly one selection or skip.");
        }
        if (choice is PendingBundleChoice bundle)
        {
            AnswerBundle(bundle, skip ? [] : req["option_indices"]?.AsArray()
                ?? throw new ArgumentException("Bundle selection requires option_indices."));
            PumpToQuiescence();
            return;
        }

        var pending = (PendingCardChoice)choice;
        List<CardModel> selected = new();
        List<int> positions = new();
        if (!skip)
        {
            if (req["combat_card_indices"] is JsonArray cciArr)
            {
                if (!pending.IsCombatPileChoice)
                    throw new ArgumentException("This choice requires option_indices");
                foreach (JsonNode? n in cciArr)
                {
                    uint cci = n!.GetValue<uint>();
                    CardModel match = pending.Options.FirstOrDefault(c =>
                        c.IsMutable && c.Pile != null && c.Pile.IsCombatPile && NetCombatCard.FromModel(c).CombatCardIndex == cci)
                        ?? throw new ArgumentException($"Choice option with combat_card_index {cci} not found.");
                    selected.Add(match);
                    positions.Add(pending.Options.FindIndex(c => ReferenceEquals(c, match)));
                }
            }
            else if (req["option_indices"] is JsonArray idxArr)
            {
                foreach (JsonNode? n in idxArr)
                {
                    int idx = n!.GetValue<int>();
                    if (idx < 0 || idx >= pending.Options.Count)
                        throw new ArgumentOutOfRangeException(nameof(idx));
                    selected.Add(pending.Options[idx]);
                    positions.Add(idx);
                }
            }
            else
            {
                throw new ArgumentException("answer_choice requires 'combat_card_indices', 'option_indices', or 'skip': true.");
            }
        }

        bool canceled = pending.Cancelable == true && selected.Count == 0;
        if (!canceled && (selected.Count < pending.MinSelect || selected.Count > pending.MaxSelect))
            throw new ArgumentException($"Selected {selected.Count} cards, expected [{pending.MinSelect}, {pending.MaxSelect}].");
        if (selected.Count > 1 && selected.Distinct(ReferenceEqualityComparer.Instance).Count() != selected.Count)
            throw new ArgumentException("The same card cannot be selected twice.");

        // CardReward.OnSelect synchronizes the index itself after the synchronous selector returns.
        if (pending.Source == nameof(CardReward))
        {
            _pendingChoice = null;
            ResumeSynchronousSelection(positions.Single());
            PumpToQuiescence();
            return;
        }

        // Mirror real UI SyncLocalChoice so PlayerChoiceSynchronizer.PlayerChoiceReceived fires natively.
        if (pending.ChoiceId.HasValue && _player != null)
        {
            var evidence = new JsonObject
            {
                ["source"] = pending.Source, ["min"] = pending.MinSelect,
                ["max"] = pending.MaxSelect, ["options"] = pending.Options.Count,
                ["selected"] = new JsonArray(positions.Select(i => JsonValue.Create(i)).ToArray())
            };
            if (canceled)
            {
                evidence["min"] = 0;
                evidence["required_if_selected"] = pending.MinSelect;
                evidence["canceled"] = true;
            }
            _choiceEvidence = (pending.ChoiceId.Value, evidence);
            PlayerChoiceResult syncResult = pending.Source switch
            {
                nameof(CardSelectCmd.FromSimpleGrid) or nameof(CardSelectCmd.FromSimpleGridForRewards)
                    => PlayerChoiceResult.FromIndexes(positions),
                nameof(CardSelectCmd.FromChooseACardScreen)
                    => PlayerChoiceResult.FromIndex(positions.Count == 0 ? -1 : positions.Single()),
                nameof(CardSelectCmd.FromDeckGeneric) or nameof(CardSelectCmd.FromDeckForUpgrade)
                    or nameof(CardSelectCmd.FromDeckForEnchantment) or nameof(CardSelectCmd.FromDeckForTransformation)
                    => PlayerChoiceResult.FromMutableDeckCards(selected),
                _ when pending.IsCombatPileChoice => PlayerChoiceResult.FromMutableCombatCards(selected),
                _ => throw new InvalidOperationException($"Unknown selection source: {pending.Source}")
            };
            RunManager.Instance.PlayerChoiceSynchronizer.SyncLocalChoice(_player, pending.ChoiceId.Value, syncResult);
        }

        _pendingChoice = _queuedChoices.TryDequeue(out var next) ? next : null;
        pending.Completion!.SetResult(selected);
        PumpToQuiescence();
    }

    private void StepChooseEventOption(JsonObject req)
    {
        int index = req["index"]?.GetValue<int>()
            ?? throw new ArgumentException("choose_event_option requires 'index'.");
        if (_continuous && _runState!.CurrentRoom is EventRoom { LocalMutableEvent: Neow neow }
            && neow.CurrentOptions[index].TextKey == ModelDb.GetId<Draft>().Entry)
            StartSynchronousSelection(() => ChooseDraft(index));
        else
            RunSync(ChooseEventOption(index));
        PumpToQuiescence();
    }

    private async Task ChooseEventOption(int index)
    {
        using var rewards = _continuous ? null : new PickupRewards(0);
        var events = RunManager.Instance.EventSynchronizer;
        events.ChooseLocalOption(index);
        await events.AwaitPendingOptionTasks();
    }

    private void StepSelectMapNode(JsonObject req)
    {
        int col = req["col"]?.GetValue<int>() ?? throw new ArgumentException("select_map_node requires 'col'.");
        int row = req["row"]?.GetValue<int>() ?? throw new ArgumentException("select_map_node requires 'row'.");
        var coord = new MapCoord { col = col, row = row };
        // Blitz's Proceed picks the sole next node and votes. In either mode
        // the queued move is the native combat-start barrier.
        if (_runState!.GameMode == GameMode.Blitz)
            RunManager.Instance.Proceed();
        else
            RunManager.Instance.MapSelectionSynchronizer.OnLocalPlayerVotedFor(coord);
        PumpToQuiescence();
    }

    internal JsonObject ExportTrace(JsonObject req)
    {
        _audit?.ThrowIfFaulted();
        string? outPath = req["path"]?.GetValue<string>();
        string format = req["format"]?.GetValue<string>()
            ?? (outPath != null && outPath.EndsWith(".ndjson", StringComparison.OrdinalIgnoreCase) ? "ndjson" : "sts2rec");
        bool inline = req["inline"]?.GetValue<bool>() ?? (outPath == null);

        if (!string.IsNullOrWhiteSpace(outPath))
        {
            string fullPath = Path.GetFullPath(outPath);
            string? dir = Path.GetDirectoryName(fullPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);

            if (format == "sts2rec")
            {
                var writer = new DeltaRecordingWriter();
                var buf = new ArrayBufferWriter<byte>(65536);
                using var fs = new FileStream(fullPath, FileMode.Create, FileAccess.Write, FileShare.Read);
                foreach (RecordedEvent ev in _events)
                {
                    buf.ResetWrittenCount();
                    byte[] utf8 = System.Text.Encoding.UTF8.GetBytes(ev.JsonLine);
                    Span<byte> dst = buf.GetSpan(utf8.Length + 1);
                    utf8.CopyTo(dst);
                    dst[utf8.Length] = (byte)'\n';
                    buf.Advance(utf8.Length + 1);
                    writer.Write(fs, ref buf, ev.Seq, ev.CombatIndex, ev.EventKind, ev.HasFullSnapshot);
                }
            }
            else if (format == "ndjson")
            {
                using var sw = new StreamWriter(fullPath, false, System.Text.Encoding.UTF8);
                foreach (RecordedEvent ev in _events)
                    sw.WriteLine(ev.JsonLine);
            }
            else
            {
                throw new ArgumentException($"Unsupported trace format: '{format}'.");
            }
        }

        var result = new JsonObject
        {
            ["ok"] = true,
            ["session_id"] = _sessionId,
            ["event_count"] = _events.Count,
            ["combat_count"] = _combatIndex,
            ["format"] = format,
            ["path"] = outPath != null ? Path.GetFullPath(outPath) : null
        };
        if (_continuous) result["oracle_audit"] = CaptureRunAudit();
        if (_uiCalibration)
        {
            // PotionModel.DynamicVars is lazy. Inspect independent copies only
            // after export, not the live slots, and never alter a recorded frame.
            var pristine = new JsonObject();
            foreach (var model in ModelDb.AllPotions)
            {
                var vars = StateSnapshotExtractor.ExtractDynamicVarSet(model.ToMutable().DynamicVars);
                if (vars != null) pristine.Add(model.Id.ToString(), vars);
            }
            result["pristine_potion_vars"] = pristine;
        }
        if (inline)
        {
            var arr = new JsonArray();
            foreach (RecordedEvent ev in _events)
                arr.Add(JsonNode.Parse(ev.JsonLine));
            result["events"] = arr;
        }
        return result;
    }

    private void RunSync(Task task)
    {
        HeadlessBootstrap.SyncCtx.Pump();
        int spins = 0;
        while (!task.IsCompleted)
        {
            HeadlessBootstrap.SyncCtx.Pump();
            if (task.IsCompleted) break;
            if (WaitingForRunInput || _crystalSphere is { Waiting: true })
            {
                _suspendedOperations.Add(task);
                return;
            }
            _audit?.ThrowIfFaulted();
            Thread.Sleep(1);
            if (++spins > 10000)
                throw RunTimeout("Timed out awaiting headless engine task.");
        }
        HeadlessBootstrap.SyncCtx.Pump();
        if (task.IsFaulted)
            _audit?.OnFault(task.Exception!.GetBaseException());
        task.GetAwaiter().GetResult();
        _audit?.ThrowIfFaulted();
    }

    private TimeoutException RunTimeout(string message)
    {
        var error = new TimeoutException(message);
        _audit?.OnFault(error);
        return error;
    }

    private void PumpToQuiescence(int? waitForTurnAdvanceFrom = null)
    {
        for (int iter = 0; ; iter++)
        {
            HeadlessBootstrap.SyncCtx.Pump();
            _audit?.ThrowIfFaulted();
            DrainCompletedOperations();
            if (WaitingForRunInput || _crystalSphere is { Waiting: true }) return;
            if (_suspendedOperations.Count > 0)
            {
                Task operation = _suspendedOperations[^1];
                _suspendedOperations.RemoveAt(_suspendedOperations.Count - 1);
                RunSync(operation);
                continue;
            }
            if (!_inCombat && _wonRoom is { } won)
            {
                _wonRoom = null;
                RunSync(won.Encounter.ShouldGiveRewards
                    ? won.OfferRoomEndRewards()
                    : RunManager.Instance.ProceedFromTerminalRewardsScreenAsync());
                continue;
            }

            ActionQueueSet? aqs = RunManager.Instance.ActionQueueSet;
            ActionExecutor? exec = RunManager.Instance.ActionExecutor;
            bool queueBusy = exec?.IsRunning == true || exec?.CurrentlyRunningAction != null
                             || (aqs != null && !aqs.IsEmpty);

            // IsEnding also covers pending loss. Do not export a terminal result
            // until the native turn loop has reached its CheckWinCondition barrier.
            // Extra turns advance TurnNumber but not RoundNumber (CombatManager.SwitchSides).
            var combat = CombatManager.Instance;
            PlayerCombatState? pcs = _player?.PlayerCombatState;
            bool combatTransitioning = _inCombat && (combat.IsOverOrEnding
                || combat.DebugOnlyGetState()?.CurrentSide != CombatSide.Player
                || combat.EndingPlayerTurnPhaseOne || combat.EndingPlayerTurnPhaseTwo
                || pcs == null || pcs.Phase != PlayerTurnPhase.Play
                || (waitForTurnAdvanceFrom.HasValue && pcs.TurnNumber <= waitForTurnAdvanceFrom.Value));

            if (!queueBusy && !combatTransitioning && HeadlessBootstrap.SyncCtx.QueueCount == 0)
                return;
            if (iter == 500)
                throw RunTimeout("Native run did not settle at a player decision or combat end.");

            if (HeadlessBootstrap.SyncCtx.QueueCount == 0)
                Thread.Sleep(1);
        }
    }

    private static CharacterModel ResolveCharacter(string entry)
    {
        CharacterModel? match = ModelDb.AllCharacters.FirstOrDefault(c =>
            string.Equals(c.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown character '{entry}'. Supported: {string.Join(", ", SupportedCharacters)}.");
        return match;
    }

    private static ActModel ResolveAct(string entry)
    {
        ActModel? match = ModelDb.Acts.FirstOrDefault(a =>
            string.Equals(a.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown act '{entry}'.");
        return match;
    }

    private static CardModel ResolveCard(string entry)
    {
        CardModel? match = ModelDb.AllCards.FirstOrDefault(c =>
            string.Equals(c.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown card '{entry}'.");
        return match;
    }

    private static RelicModel ResolveRelic(string entry)
    {
        RelicModel? match = ModelDb.AllRelics.FirstOrDefault(r =>
            string.Equals(r.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown relic '{entry}'.");
        return match;
    }

    private static PotionModel ResolvePotion(string entry)
    {
        PotionModel? match = ModelDb.AllPotions.FirstOrDefault(p =>
            string.Equals(p.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown potion '{entry}'.");
        return match;
    }

    private static EncounterModel ResolveEncounter(string entry)
    {
        EncounterModel? match = ModelDb.AllEncounters.FirstOrDefault(e =>
            string.Equals(e.Id.Entry, entry, StringComparison.OrdinalIgnoreCase));
        if (match == null)
            throw new ArgumentException($"Unknown encounter '{entry}'.");
        return match;
    }

    private void TeardownCurrentRun()
    {
        _recordingEnabled = false;
        _signals.Clear();
        _audit?.Dispose();
        _audit = null;
        _pendingDrawOrder = null;
        // CombatManager.cs:545–557,1250–1277. Rejecting the selector while
        // the turn loop is live is a stuck-combat error, not a cancellation.
        // RunManager must drop that turn before we release its pending input.
        bool liveCombat = CombatManager.Instance.IsInProgress;
        CancelCrystalSphere();
        if (!liveCombat) ResetRunRewards();
        ResetRunRooms();
        ResetRunTravel();
        _continuous = false;
        INetGameService? netSvc = RunManager.Instance.NetService;
        RunManager.Instance.CleanUp(graceful: false);
        if (liveCombat) ResetRunRewards();
        if (netSvc != null)
            NetLoadingHandle.Release(netSvc);
        HeadlessBootstrap.SyncCtx.Pump();
        _runState = null;
        _player = null;
    }

    public void Dispose()
    {
        TeardownCurrentRun();
        if (ReferenceEquals(_active, this))
            _active = null;
    }

    private static bool SubscribeEvent(object target, string eventName, Action<object?[]> callback)
    {
        EventInfo? evt = target.GetType().GetEvent(eventName, BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
        if (evt?.EventHandlerType == null) return false;
        MethodInfo? invoke = evt.EventHandlerType.GetMethod("Invoke");
        if (invoke == null || invoke.ReturnType != typeof(void)) return false;

        ParameterInfo[] pars = invoke.GetParameters();
        var paramExprs = new ParameterExpression[pars.Length];
        var boxed = new Expression[pars.Length];
        for (int i = 0; i < pars.Length; i++)
        {
            paramExprs[i] = Expression.Parameter(pars[i].ParameterType, $"p{i}");
            boxed[i] = Expression.Convert(paramExprs[i], typeof(object));
        }
        Expression call = Expression.Invoke(Expression.Constant(callback), Expression.NewArrayInit(typeof(object), boxed));
        Delegate handler = Expression.Lambda(evt.EventHandlerType, call, paramExprs).Compile();
        evt.AddEventHandler(target, handler);
        return true;
    }
}
