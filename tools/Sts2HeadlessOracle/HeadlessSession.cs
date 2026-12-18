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
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Characters;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.TestSupport;
using MegaCrit.Sts2.Core.Unlocks;
using Sts2StateRecorder;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed class PendingCardChoice
{
    internal required uint? ChoiceId { get; init; }
    internal required IReadOnlyList<CardModel> Options { get; init; }
    internal required int MinSelect { get; init; }
    internal required int MaxSelect { get; init; }
    internal required bool IsCombatPileChoice { get; init; }
    internal required TaskCompletionSource<IEnumerable<CardModel>> Completion { get; init; }

    internal JsonObject ToJson()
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
            opts.Add(new JsonObject
            {
                ["option_index"] = i,
                ["entry"] = c.Id.Entry,
                ["id"] = c.Id.ToString(),
                ["upgraded"] = c.CurrentUpgradeLevel > 0,
                ["upgrade_level"] = c.CurrentUpgradeLevel,
                ["combat_card_index"] = combatIdx,
                ["pile"] = c.Pile?.Type.ToString()
            });
        }
        return new JsonObject
        {
            ["choice_id"] = ChoiceId,
            ["min_select"] = MinSelect,
            ["max_select"] = MaxSelect,
            ["is_combat_pile_choice"] = IsCombatPileChoice,
            ["options"] = opts
        };
    }
}

internal sealed class HeadlessCardSelector : ICardSelector
{
    private readonly HeadlessSession _session;

    internal HeadlessCardSelector(HeadlessSession session)
    {
        _session = session;
    }

    public Task<IEnumerable<CardModel>> GetSelectedCards(IEnumerable<CardModel> options, int minSelect, int maxSelect)
    {
        List<CardModel> list = options.ToList();
        bool isCombatPile = list.Count > 0 && list.All(c => c.IsMutable && c.Pile != null && c.Pile.IsCombatPile);
        var pending = new PendingCardChoice
        {
            ChoiceId = _session.ConsumeLastReservedChoiceId(),
            Options = list,
            MinSelect = minSelect,
            MaxSelect = maxSelect,
            IsCombatPileChoice = isCombatPile,
            Completion = new TaskCompletionSource<IEnumerable<CardModel>>(TaskCreationOptions.RunContinuationsAsynchronously)
        };
        _session.SetPendingChoice(pending);
        return pending.Completion.Task;
    }

    public CardRewardSelection GetSelectedCardReward(
        IReadOnlyList<CardCreationResult> options,
        IReadOnlyList<CardRewardAlternative> alternatives)
    {
        return new CardRewardSelection
        {
            card = options.Count > 0 ? options[0].Card : null,
            alternative = null
        };
    }
}

internal sealed class HeadlessSession : IDisposable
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
    private string _sessionId = "headless_uninitialized";
    private string _stateOrigin = "none";
    private RunState? _runState;
    private Player? _player;
    private IDisposable? _selectorScope;
    private PendingCardChoice? _pendingChoice;
    private uint? _lastReservedChoiceId;
    private List<(string Entry, bool? Upgraded)>? _pendingDrawOrder;

    private ulong _seq;
    private int _combatIndex;
    private int _combatStepIdx;
    private int _lastHistoryCount;
    private uint? _activeActionId;
    private string? _activeActionClass;
    private bool _inCombat;
    private bool _recordingEnabled;

    private sealed record RecordedEvent(ulong Seq, int CombatIndex, string EventKind, bool HasFullSnapshot, string JsonLine);

    internal static readonly string[] SupportedCharacters =
        { "IRONCLAD", "SILENT", "DEFECT", "NECROBINDER", "REGENT", "FOOL" };

    internal HeadlessSession()
    {
        EnsureGlobalHooksInstalled();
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
        caps["constructed_options"] = new JsonArray(
            "max_hp", "hp", "gold", "deck", "keep_starting_relics", "relics", "potions", "encounter", "draw_order");
        caps["multiplayer_supported"] = false;
        caps["dread_supported"] = false;
        return caps;
    }

    internal uint? ConsumeLastReservedChoiceId()
    {
        uint? id = _lastReservedChoiceId;
        _lastReservedChoiceId = null;
        return id;
    }

    internal void SetPendingChoice(PendingCardChoice pending)
    {
        _pendingChoice = pending;
    }

    private static void EnsureGlobalHooksInstalled()
    {
        if (_globalHooksInstalled) return;
        _globalHooksInstalled = true;

        var harmony = new Harmony("sts2_ideal.headless_oracle.observer");
        MethodInfo? reserve = typeof(PlayerChoiceSynchronizer).GetMethod("ReserveChoiceId", BindingFlags.Public | BindingFlags.Instance);
        if (reserve != null)
            harmony.Patch(reserve, postfix: new HarmonyMethod(typeof(ObserverPatches), nameof(ObserverPatches.Postfix_ReserveChoiceId)));

        MethodInfo? pause = typeof(ActionQueueSet).GetMethod("PauseActionForPlayerChoice", BindingFlags.Public | BindingFlags.Instance);
        if (pause != null)
            harmony.Patch(pause, prefix: new HarmonyMethod(typeof(ObserverPatches), nameof(ObserverPatches.Prefix_PauseAction)));

        object runMgr = RunManager.Instance;
        object combatMgr = CombatManager.Instance;

        SubscribeEvent(runMgr, "RunStarted", args =>
        {
            HeadlessSession? s = _active;
            if (s == null || !s._recordingEnabled) return;
            s.BindPerRunSynchronizers();
            object? rs = args.Length > 0 ? args[0] : s._runState;
            s.RecordEvent("run_started", RunDecisionExtractor.RunInputs(rs), includeFullState: true, drainHistoryFirst: false);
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
                includeFullState: true, drainHistoryFirst: false);
        });

        SubscribeEvent(combatMgr, "CombatBegan", _ =>
            _active?.RecordIfEnabled("combat_began", null, includeFullState: true));

        SubscribeEvent(combatMgr, "CombatWon", _ =>
            _active?.RecordIfEnabled("combat_won", null, includeFullState: true));

        SubscribeEvent(combatMgr, "CombatEnded", _ =>
            _active?.RecordIfEnabled("combat_ended", null, includeFullState: true));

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
                object? netResult = args.Length > 2 ? args[2] : null;
                s.RecordEvent("player_choice_received",
                    StateSnapshotExtractor.ExtractPlayerChoiceResult(p, choiceId, netResult),
                    includeFullState: true);
            });
        }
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
        [HarmonyPostfix]
        internal static void Postfix_ReserveChoiceId(Player player, uint __result)
        {
            HeadlessSession? s = _active;
            if (s == null) return;
            s._lastReservedChoiceId = __result;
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

    private void RecordEvent(string eventKind, JsonObject? payload, bool includeFullState, bool drainHistoryFirst = true)
    {
        if (!_recordingEnabled) return;
        if (drainHistoryFirst) DrainPendingCombatHistoryEntries();
        RecordEventCore(eventKind, payload, includeFullState);
    }

    private void RecordEventCore(string eventKind, JsonObject? payload, bool includeFullState)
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
        if (payload != null)
            envelope["payload"] = payload;
        if (includeFullState)
        {
            bool compactRun = _inCombat && eventKind is not ("combat_setup" or "combat_ended" or "room_entered" or "room_exited" or "run_started" or "act_entered");
            envelope["state_snapshot"] = StateSnapshotExtractor.ExtractFullSnapshot(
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
        VeteranProfile.Restore(0);
        FidelityAndSchedulingPatches.ResetLivelockCounter(armed: true);

        string mode = req["mode"]?.GetValue<string>() ?? "natural_run";
        string charName = (req["character"]?.GetValue<string>() ?? "IRONCLAD").Trim().ToUpperInvariant();
        string seed = req["seed"]?.GetValue<string>() ?? "HEADLESS_001";
        int ascension = req["ascension"]?.GetValue<int>() ?? 0;
        string? act1Override = req["act1"]?.GetValue<string>()?.Trim().ToUpperInvariant();

        UnlockState unlockState = VeteranProfile.CreateUnlockState();
        CharacterModel character = ResolveCharacter(charName);
        Player player = Player.CreateForNewRun(character, unlockState, 1uL);

        Rng actRng = new Rng(StringHelper.GetDeterministicHashCode(seed), "act_selection");
        List<ActModel> acts = ActModel.GetRandomList(actRng, unlockState, isMultiplayer: false).ToList();
        if (!string.IsNullOrEmpty(act1Override))
            acts[0] = ResolveAct(act1Override);

        RunState runState = RunState.CreateForNewRun(
            new[] { player },
            acts.Select(a => a.ToMutable()).ToList(),
            Array.Empty<ModifierModel>(),
            GameMode.Standard,
            isCustom: false,
            ascensionLevel: ascension,
            seed: seed);

        ResetInstanceIds();
        _events.Clear();
        _seq = 0;
        _combatIndex = 0;
        _combatStepIdx = 0;
        _lastHistoryCount = 0;
        _activeActionId = null;
        _activeActionClass = null;
        _inCombat = false;
        _pendingChoice = null;
        _lastReservedChoiceId = null;
        _pendingDrawOrder = null;
        _sessionId = $"headless_{charName.ToLowerInvariant()}_{seed}";
        _stateOrigin = mode == "constructed_combat" ? "constructed" : "natural";
        _runState = runState;
        _player = player;
        _recordingEnabled = true;

        RunManager.Instance.SetUpNewSingleplayer(runState, shouldSave: false);
        BindPerRunSynchronizers();
        _selectorScope = RunManager.Instance.CardSelectorStack.UseLocalSelector(new HeadlessCardSelector(this));

        RunSync(RunManager.Instance.FinalizeStartingRelics());
        RunManager.Instance.Launch();
        PumpToQuiescence();

        if (mode == "natural_run")
        {
            RunSync(RunManager.Instance.EnterAct(0, doTransition: false));
            PumpToQuiescence();
        }
        else if (mode == "constructed_combat")
        {
            SetupConstructedCombat(runState, player, req);
            PumpToQuiescence();
        }
        else
        {
            throw new ArgumentException($"Unsupported reset mode: '{mode}'. Expected 'natural_run' or 'constructed_combat'.");
        }

        return new JsonObject
        {
            ["ok"] = true,
            ["mode"] = mode,
            ["state_origin"] = _stateOrigin,
            ["observation"] = Observe(),
            ["legal_actions"] = LegalActions()
        };
    }

    private void SetupConstructedCombat(RunState runState, Player player, JsonObject req)
    {
        RunSync(RunManager.Instance.SetActInternal(0));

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
                string cardEntry;
                bool upgraded = false;
                if (item is JsonValue v)
                {
                    cardEntry = v.GetValue<string>().Trim().ToUpperInvariant();
                }
                else if (item is JsonObject obj)
                {
                    cardEntry = (obj["entry"]?.GetValue<string>() ?? throw new ArgumentException("deck item missing 'entry'")).Trim().ToUpperInvariant();
                    upgraded = obj["upgraded"]?.GetValue<bool>() ?? false;
                }
                else
                {
                    throw new ArgumentException("Invalid deck item.");
                }
                CardModel canonical = ResolveCard(cardEntry);
                CardModel card = runState.CreateCard(canonical, player);
                if (upgraded && card.IsUpgradable)
                    CardCmd.Upgrade(card);
                player.Deck.AddInternal(card);
            }
        }

        if (req["keep_starting_relics"]?.GetValue<bool>() == false)
        {
            foreach (RelicModel existing in player.Relics.ToList())
                player.RemoveRelicInternal(existing, silent: true);
        }

        if (req["relics"] is JsonArray relicArr)
        {
            foreach (JsonNode? item in relicArr)
            {
                string relicEntry = (item?.GetValue<string>() ?? throw new ArgumentException("Invalid relic entry")).Trim().ToUpperInvariant();
                RelicModel canonical = ResolveRelic(relicEntry);
                RelicModel mutable = (RelicModel)canonical.ToMutable();
                RunSync(RelicCmd.Obtain(mutable, player));
            }
        }

        if (req["potions"] is JsonArray potionArr)
        {
            foreach (JsonNode? item in potionArr)
            {
                string potEntry = (item?.GetValue<string>() ?? throw new ArgumentException("Invalid potion entry")).Trim().ToUpperInvariant();
                PotionModel canonical = ResolvePotion(potEntry);
                PotionModel mutable = (PotionModel)canonical.ToMutable();
                RunSync(PotionCmd.TryToProcure(mutable, player));
            }
        }

        if (req["draw_order"] is JsonArray drawOrderArr)
        {
            var desired = new List<(string Entry, bool? Upgraded)>(drawOrderArr.Count);
            foreach (JsonNode? item in drawOrderArr)
            {
                string cardEntry;
                bool? upgraded = null;
                if (item is JsonValue v)
                {
                    cardEntry = v.GetValue<string>().Trim().ToUpperInvariant();
                }
                else if (item is JsonObject obj)
                {
                    cardEntry = (obj["entry"]?.GetValue<string>() ?? throw new ArgumentException("draw_order item missing 'entry'")).Trim().ToUpperInvariant();
                    upgraded = obj["upgraded"]?.GetValue<bool>();
                }
                else
                {
                    throw new ArgumentException("Invalid draw_order item.");
                }
                _ = ResolveCard(cardEntry);
                desired.Add((cardEntry, upgraded));
            }
            _pendingDrawOrder = desired;
        }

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

        var room = new CombatRoom(encounter, runState);
        RunSync(RunManager.Instance.EnterRoom(room));
    }

    private void ApplyPendingDrawOrder()
    {
        if (_pendingDrawOrder == null || _player?.PlayerCombatState == null)
            return;
        List<(string Entry, bool? Upgraded)> desired = _pendingDrawOrder;
        _pendingDrawOrder = null;

        CardPile drawPile = _player.PlayerCombatState.DrawPile;
        var chosen = new List<CardModel>(desired.Count);
        var used = new HashSet<CardModel>();
        foreach (var (entry, upgraded) in desired)
        {
            CardModel? match = drawPile.Cards.FirstOrDefault(c =>
                !used.Contains(c)
                && string.Equals(c.Id.Entry, entry, StringComparison.OrdinalIgnoreCase)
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
    }

    internal JsonObject Observe()
    {
        AbstractRoom? room = _runState?.CurrentRoom;
        bool inCombat = CombatManager.Instance.IsInProgress && !CombatManager.Instance.IsEnding;
        JsonObject obs = new()
        {
            ["session_id"] = _sessionId,
            ["state_origin"] = _stateOrigin,
            ["room_type"] = room?.GetType().Name,
            ["room_kind"] = room?.RoomType.ToString(),
            ["in_combat"] = inCombat,
            ["combat_index"] = _combatIndex,
            ["run_ended"] = RunManager.Instance.IsGameOver,
            ["recorded_events"] = _events.Count,
            ["pending_choice"] = _pendingChoice?.ToJson(),
            ["state_snapshot"] = _runState != null
                ? StateSnapshotExtractor.ExtractFullSnapshot(includeCanonicalSaveJson: false, compactRunState: false)
                : null
        };
        return obs;
    }

    internal JsonObject LegalActions()
    {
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
                            if (c.CombatId.HasValue && card.IsValidTarget(c))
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
                    if (pot == null) continue;
                    if (pot.Usage is PotionUsage.CombatOnly or PotionUsage.AnyTime)
                    {
                        var validTargets = new JsonArray();
                        if (pot.TargetType.IsSingleTarget())
                        {
                            foreach (Creature c in cs.Creatures)
                            {
                                if (c.CombatId.HasValue && pot.IsValidTarget(c))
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
        if (_runState == null || _player == null)
            throw new InvalidOperationException("No active run. Call 'reset' first.");

        string kind = req["kind"]?.GetValue<string>()
            ?? throw new ArgumentException("step request missing 'kind'.");
        int eventsBefore = _events.Count;
        FidelityAndSchedulingPatches.ResetLivelockCounter(armed: true);

        switch (kind)
        {
            case "play_card":
                StepPlayCard(req);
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
            case "select_map_node":
                StepSelectMapNode(req);
                break;
            case "proceed_rewards":
                RunSync(RunManager.Instance.ProceedFromTerminalRewardsScreenAsync());
                PumpToQuiescence();
                break;
            default:
                throw new ArgumentException($"Unsupported step kind: '{kind}'.");
        }

        return new JsonObject
        {
            ["ok"] = true,
            ["action"] = kind,
            ["events_emitted"] = _events.Count - eventsBefore,
            ["observation"] = Observe(),
            ["legal_actions"] = LegalActions()
        };
    }

    private void StepPlayCard(JsonObject req)
    {
        if (_pendingChoice != null)
            throw new InvalidOperationException("A player choice is pending; call 'answer_choice' first.");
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

        var action = new PlayCardAction(card, target);
        RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(action);
        PumpToQuiescence();
    }

    private void StepUsePotion(JsonObject req)
    {
        if (_pendingChoice != null)
            throw new InvalidOperationException("A player choice is pending; call 'answer_choice' first.");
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

        var action = new UsePotionAction(potion, target, CombatManager.Instance.IsInProgress);
        RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(action);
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
        if (_pendingChoice != null)
            throw new InvalidOperationException("A player choice is pending; call 'answer_choice' first.");
        PlayerCombatState pcs = _player!.PlayerCombatState
            ?? throw new InvalidOperationException("Not in combat.");

        var action = new EndPlayerTurnAction(_player, pcs.TurnNumber);
        int prevRound = CombatManager.Instance.DebugOnlyGetState()?.RoundNumber ?? 0;
        RunManager.Instance.ActionQueueSynchronizer.RequestEnqueue(action);
        PumpToQuiescence(waitForRoundAdvanceFrom: prevRound);
    }

    private void StepAnswerChoice(JsonObject req)
    {
        PendingCardChoice pending = _pendingChoice
            ?? throw new InvalidOperationException("No pending player choice.");
        _pendingChoice = null;

        List<CardModel> selected = new();
        bool skip = req["skip"]?.GetValue<bool>() ?? false;
        if (!skip)
        {
            if (req["combat_card_indices"] is JsonArray cciArr)
            {
                foreach (JsonNode? n in cciArr)
                {
                    uint cci = n!.GetValue<uint>();
                    CardModel match = pending.Options.FirstOrDefault(c =>
                        c.IsMutable && c.Pile != null && c.Pile.IsCombatPile && NetCombatCard.FromModel(c).CombatCardIndex == cci)
                        ?? throw new ArgumentException($"Choice option with combat_card_index {cci} not found.");
                    selected.Add(match);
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
                }
            }
            else
            {
                throw new ArgumentException("answer_choice requires 'combat_card_indices', 'option_indices', or 'skip': true.");
            }
        }

        if (selected.Count < pending.MinSelect || selected.Count > pending.MaxSelect)
            throw new ArgumentException($"Selected {selected.Count} cards, expected [{pending.MinSelect}, {pending.MaxSelect}].");

        // Mirror real UI SyncLocalChoice so PlayerChoiceSynchronizer.PlayerChoiceReceived fires natively.
        if (pending.ChoiceId.HasValue && _player != null)
        {
            PlayerChoiceResult syncResult;
            if (pending.IsCombatPileChoice)
            {
                syncResult = PlayerChoiceResult.FromMutableCombatCards(selected);
            }
            else if (selected.Count == 0)
            {
                syncResult = PlayerChoiceResult.FromIndex(-1);
            }
            else
            {
                int firstIdx = -1;
                for (int i = 0; i < pending.Options.Count; i++)
                {
                    if (ReferenceEquals(pending.Options[i], selected[0]))
                    {
                        firstIdx = i;
                        break;
                    }
                }
                syncResult = PlayerChoiceResult.FromIndex(firstIdx);
            }
            RunManager.Instance.PlayerChoiceSynchronizer.SyncLocalChoice(_player, pending.ChoiceId.Value, syncResult);
        }

        pending.Completion.SetResult(selected);
        PumpToQuiescence();
    }

    private void StepChooseEventOption(JsonObject req)
    {
        int index = req["index"]?.GetValue<int>()
            ?? throw new ArgumentException("choose_event_option requires 'index'.");
        RunManager.Instance.EventSynchronizer.ChooseLocalOption(index);
        RunSync(RunManager.Instance.EventSynchronizer.AwaitPendingOptionTasks());
        PumpToQuiescence();
    }

    private void StepSelectMapNode(JsonObject req)
    {
        int col = req["col"]?.GetValue<int>() ?? throw new ArgumentException("select_map_node requires 'col'.");
        int row = req["row"]?.GetValue<int>() ?? throw new ArgumentException("select_map_node requires 'row'.");
        var coord = new MapCoord { col = col, row = row };
        RunSync(RunManager.Instance.EnterMapCoord(coord));
        PumpToQuiescence();
    }

    internal JsonObject ExportTrace(JsonObject req)
    {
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
            if (_pendingChoice != null) return;
            Thread.Sleep(1);
            if (++spins > 10000)
                throw new TimeoutException("Timed out awaiting headless engine task.");
        }
        HeadlessBootstrap.SyncCtx.Pump();
        task.GetAwaiter().GetResult();
    }

    private void PumpToQuiescence(int? waitForRoundAdvanceFrom = null)
    {
        for (int iter = 0; iter < 500; iter++)
        {
            HeadlessBootstrap.SyncCtx.Pump();
            if (_pendingChoice != null) break;

            ActionQueueSet? aqs = RunManager.Instance.ActionQueueSet;
            ActionExecutor? exec = RunManager.Instance.ActionExecutor;
            bool queueBusy = exec?.CurrentlyRunningAction != null
                             || (aqs != null && !aqs.IsEmpty);

            bool combatTransitioning = false;
            if (CombatManager.Instance.IsInProgress && !CombatManager.Instance.IsEnding)
            {
                CombatState? cs = CombatManager.Instance.DebugOnlyGetState();
                if (cs != null)
                {
                    if (cs.CurrentSide != CombatSide.Player
                        || CombatManager.Instance.EndingPlayerTurnPhaseOne
                        || CombatManager.Instance.EndingPlayerTurnPhaseTwo)
                    {
                        combatTransitioning = true;
                    }
                    else if (waitForRoundAdvanceFrom.HasValue && cs.RoundNumber <= waitForRoundAdvanceFrom.Value)
                    {
                        combatTransitioning = true;
                    }
                }
            }

            if (!queueBusy && !combatTransitioning && HeadlessBootstrap.SyncCtx.QueueCount == 0)
                break;

            if (HeadlessBootstrap.SyncCtx.QueueCount == 0)
                Thread.Sleep(1);
        }
        HeadlessBootstrap.SyncCtx.Pump();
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
        _pendingDrawOrder = null;
        _pendingChoice?.Completion.TrySetCanceled();
        _pendingChoice = null;
        _selectorScope?.Dispose();
        _selectorScope = null;
        INetGameService? netSvc = RunManager.Instance.NetService;
        RunManager.Instance.CleanUp(graceful: false);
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
