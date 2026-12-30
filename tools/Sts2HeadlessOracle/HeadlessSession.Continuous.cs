using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Combat.History.Entries;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Events;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private string? _captureId;

    private JsonObject DecisionResponse(JsonObject response, JsonObject request, bool reset = false)
    {
        if (_continuous)
        {
            RefreshRunRooms();
            DrainPendingCombatHistoryEntries();
        }
        JsonObject obs = Observe();
        JsonObject legal = LegalActions();
        if (_continuous)
        {
            if (legal["actions"]!.AsArray().Any(a => a!["kind"]!.GetValue<string>() == "select_map_node")
                || (obs["room_view"] is JsonObject panel && panel["kind"]?.GetValue<string>() == "RestSite"
                    && panel["left"]?.GetValue<bool>() == false && !HasPendingRunChoice && _runRewards.Count == 0))
                obs["run_progress"]!["map"] = PartyMap(_runState!.Map);
            // Reuse the exact objects returned to the client. The snapshot lives
            // once in the recorder envelope, not again in its decision payload.
            JsonObject input = request.DeepClone().AsObject();
            input.Remove("cmd");
            input.Remove("id");
            JsonNode snapshot = obs["state_snapshot"]!;
            obs.Remove("state_snapshot");
            obs["recorded_events"] = _events.Count + 1;
            var payload = new JsonObject { ["action"] = reset ? null : input, ["observation"] = obs, ["legal_actions"] = legal };
            if (reset) payload["config"] = input;
            RecordEventCore("run_decision", payload, true, obs["oracle_audit"]!.DeepClone().AsObject(), snapshot);
            snapshot.Parent!.AsObject().Remove("state_snapshot");
            obs["state_snapshot"] = snapshot;
            payload.Remove("observation");
            payload.Remove("legal_actions");
        }
        response["observation"] = obs;
        response["legal_actions"] = legal;
        return response;
    }

    private JsonObject CaptureRunAudit()
    {
        RunAudit audit = _audit!;
        audit.ThrowIfFaulted();
        JsonObject health = audit.CaptureHealth();
        var result = new JsonObject
        {
            ["version"] = 2,
            ["mode"] = audit.Mode,
            ["health"] = health,
            ["healthy"] = health["healthy"]!.GetValue<bool>(),
            ["rewards_complete"] = audit.RewardsComplete(_player!),
            ["reward_depth"] = _runRewards.Count,
            ["pending_choice_id"] = _pendingChoice?.ChoiceId,
            ["pending_operations"] = _suspendedOperations.Count
        };
        if (_roomExitRewards != null) result["room_exit_reward_id"] = _roomExitRewards.Set.Id;
        return result;
    }

    private void ObserveRun(JsonObject obs, AbstractRoom? room)
    {
        EventModel? ev = (room as EventRoom)?.LocalMutableEvent;
        var ancient = new JsonArray();
        if (ev is AncientEventModel && GetMember(ev, "_generatedOptions") is IEnumerable<EventOption> generated)
            foreach (EventOption option in generated)
                if (option.Relic != null) ancient.Add(option.Relic.Id.Entry);

        obs["continuous"] = true;
        obs["capture_id"] = _captureId;
        obs["event_id"] = ev?.Id.Entry;
        obs["event_options"] = ev == null ? new JsonArray() : EventOptions(ev);
        obs["ancient_offers"] = ancient;
        obs["encounter"] = (room as CombatRoom)?.Encounter.Id.Entry;
        obs["run_progress"] = RunProgress();
        obs["room_view"] = RunRoomView();
        if (_crystalSphere is { Waiting: true } sphere) obs["crystal_sphere"] = sphere.View();
        obs["rewards"] = RunRewardView();
        obs["reward_set_id"] = _runRewards.TryPeek(out var screen) ? screen.Set.Id : null;
        obs["oracle_audit"] = CaptureRunAudit();
    }

    private static JsonArray EventOptions(EventModel ev)
    {
        var options = new JsonArray();
        foreach (EventOption opt in ev.CurrentOptions)
            options.Add(new JsonObject
            {
                ["index"] = options.Count, ["text_key"] = opt.TextKey, ["relic_id"] = FormatModelId(opt.Relic),
                ["is_locked"] = opt.IsLocked, ["was_chosen"] = opt.WasChosen, ["is_proceed"] = opt.IsProceed
            });
        return options;
    }

    private static bool CanManagePotion(PotionModel potion) => !potion.IsQueued && !potion.Owner.Creature.IsDead
        && potion.Owner.CanUseOrRemovePotions && !RunManager.Instance.IsPotionUseLocked;

    private void AddContinuousActions(JsonArray actions)
    {
        if (HasOpenRunRewards)
            AddRunRewardActions(actions);
        else if (_crystalSphere is { Waiting: true } sphere)
            sphere.AddActions(actions);
        else if (AddRunTravelActions(actions))
            return;
        else if (!AddRunRoomActions(actions))
        {
            if (_runState!.CurrentRoom is EventRoom { LocalMutableEvent: { IsFinished: false } ev })
            {
                // EventOption.Chosen permits another click only on cancelable
                // confirmation pages. Never compress indices around locked rows.
                for (int i = 0; i < ev.CurrentOptions.Count; i++)
                {
                    EventOption opt = ev.CurrentOptions[i];
                    if (opt.IsLocked || (opt.WasChosen && GetBool(opt, "DisableOnChosen") == true)) continue;
                    actions.Add(new JsonObject
                    {
                        ["kind"] = "choose_event_option", ["index"] = i, ["text_key"] = opt.TextKey,
                        ["event_id"] = ev.Id.Entry, ["entry"] = opt.Relic?.Id.Entry, ["is_proceed"] = opt.IsProceed
                    });
                }
            }
            else AddRunMapActions(actions);
        }

        if (_synchronousSelection != null) return;
        for (int slot = 0; slot < _player!.PotionSlots.Count; slot++)
            if (_player.PotionSlots[slot] is { } potion && CanManagePotion(potion))
                actions.Add(new JsonObject { ["kind"] = "discard_potion", ["slot"] = slot, ["entry"] = potion.Id.Entry });
    }

    // Match the current offer, including every supplied identity/price/index.
    // Only the action's actual arguments may supplement the advertised row.
    // In particular a valid combat ID in a different row is not a valid target.
    private void ValidateRunAction(string kind, JsonObject req)
    {
        if (kind == "reload_room")
        {
            if (req.Any(p => p.Key is not ("cmd" or "id" or "kind")))
                throw new ArgumentException("reload_room takes no arguments.");
            return;
        }
        MatchRunAction(kind, req, LegalActions()["actions"]!.AsArray());
    }

    private static void MatchRunAction(string kind, JsonObject req, JsonArray legal)
    {
        foreach (JsonNode? node in legal)
        {
            JsonObject row = node!.AsObject();
            if (row["kind"]!.GetValue<string>() != kind) continue;
            if (kind == "claim_reward" && (row["card_index"] != null) != (req["card_index"] != null)) continue;
            if (row["valid_targets"] is JsonArray targets && (targets.Count == 0
                    ? req["target_id"] != null
                    : !targets.Any(t => JsonNode.DeepEquals(t, req["target_id"])))) continue;
            bool matches = true;
            foreach (var (key, value) in req)
            {
                if (key is "id" or "cmd" or "kind") continue;
                if (key == "target_id" && row.ContainsKey("valid_targets")) continue;
                if (kind == "answer_choice" && key is "skip" or "option_indices" or "combat_card_indices" or "choice_id") continue;
                if (kind == "claim_reward" && key == "card_index" && value == null) continue;
                if (!row.TryGetPropertyValue(key, out JsonNode? offered) || !JsonNode.DeepEquals(offered, value))
                {
                    matches = false;
                    break;
                }
            }
            if (matches) return;
        }
        throw new ArgumentException($"No current legal action matches '{kind}' and the supplied arguments.");
    }

    private PlayCardAction[]? _admittedPlays;
    private GameAction? _cancelledPlay;

    // PlayCardAction.ExecuteAction cancels on a failed recheck. GameAction.Execute
    // subsequently emits its diagnostic *after* AfterFinished. NonInteractiveMode
    // additionally throws, unlike the UI. Preserve the diagnostic in the trace,
    // only for a witnessed cancellation of an admitted play with no task fault.
    internal static void ObserveQueuedCancellation(GameAction __instance, ref Task __result)
    {
        if (__instance is PlayCardAction play && _active is { _admittedPlays: { } plays } session
            && Array.IndexOf(plays, play) >= 0)
            __result = session.CompleteQueuedPlay(play, __result);
    }

    private async Task CompleteQueuedPlay(PlayCardAction play, Task execution)
    {
        try
        {
            await execution;
        }
        catch (InvalidOperationException e) when (ReferenceEquals(_cancelledPlay, play) &&
            play.State == MegaCrit.Sts2.Core.Entities.Actions.GameActionState.Finished &&
            play.Exception == null && e.InnerException == null &&
            e.Message == $"GameAction {play} finished execution, but was in state Canceled! The task probably kept executing in a paused state without properly resuming.")
        {
            RecordIfEnabled("queued_play_diagnostic", new JsonObject
            {
                ["action_id"] = play.Id, ["message"] = e.Message
            }, includeFullState: false);
        }
    }

    private void StepPlayCards(JsonObject req)
    {
        int after = 0;
        if (req.TryGetPropertyValue("end_turn_after", out var ordinal)
            && (ordinal is not JsonValue number || !number.TryGetValue(out after) || after < 1))
            throw new ArgumentException("end_turn_after requires a positive combat history ordinal.");
        if (req.Any(p => p.Key is not ("cmd" or "id" or "kind" or "plays" or "end_turn_after"))
            || req["plays"] is not JsonArray plays || plays.Count < (after > 0 ? 1 : 2))
            throw new ArgumentException("play_cards requires two or more actions beginning with a card.");

        // Admit the entire queue against one offer before touching the executor.
        JsonArray legal = LegalActions()["actions"]!.AsArray();
        if (after > 0) MatchRunAction("end_turn", new JsonObject(), legal);
        if (plays.Count > legal.Count) throw new ArgumentException("Too many queued cards for this offer.");
        var cards = new HashSet<uint>();
        var actions = new PlayCardAction[plays.Count];
        for (int i = 0; i < plays.Count; i++)
        {
            if (plays[i] is not JsonObject play || play["kind"]?.GetValue<string>() != "play_card"
                || play["entry"] == null || play["hand_index"] is not JsonValue hand || !hand.TryGetValue<int>(out _)
                || play["combat_card_index"] is not JsonValue card || !card.TryGetValue<uint>(out uint id)
                || (play.TryGetPropertyValue("target_id", out JsonNode? target) && target == null)
                || play.Any(p => p.Key is not ("kind" or "entry" or "hand_index" or "combat_card_index" or "target_id")))
                throw new ArgumentException($"Expected canonical play_card at plays[{i}].");
            MatchRunAction("play_card", play, legal);
            if (!cards.Add(id)) throw new ArgumentException($"Duplicate queued combat_card_index {id}.");
            actions[i] = PreparePlayCard(play);
        }

        // ActionExecutor executes immediately in TestMode. Hold only dispatch;
        // PlayCardAction.ExecuteAction still rechecks the hand, CanPlay and target.
        RunManager manager = RunManager.Instance;
        ActionExecutor executor = manager.ActionExecutor;
        if (executor.IsPaused) throw new InvalidOperationException("Action executor is already paused.");
        // UI input can land *during* a lethal play. Dispatch on the observed
        // history ordinal, not on an HP prediction or a known outcome. The
        // native queue decides whether this click executes or is cancelled.
        var history = CombatManager.Instance.History;
        int entries = 0;
        EndPlayerTurnAction? end = null;
        CardModel? generated = null;
        IReadOnlyList<CardPile>? piles = null;
        void EnqueueEnd()
        {
            end = new EndPlayerTurnAction(_player!, _player!.PlayerCombatState!.TurnNumber);
            manager.ActionQueueSynchronizer.RequestEnqueue(end);
        }
        void OnAdded(CardModel card)
        {
            if (card == generated && end == null && executor.CurrentlyRunningAction == actions[^1])
                EnqueueEnd();
        }
        void OnHistory()
        {
            if (executor.CurrentlyRunningAction != actions[^1] || ++entries != after) return;
            // CardPileCmd.cs:307–310,505–511 records generation *before*
            // AddInternal. A UI click during the tween sees the inserted card
            // and the consumed shuffle draw, not an ownerless intermediate.
            if (history.Entries.Last() is CardGeneratedEntry entry)
            {
                generated = entry.Card;
                piles = generated.Owner.PlayerCombatState!.AllPiles;
                foreach (var pile in piles) pile.CardAdded += OnAdded;
            }
            else EnqueueEnd();
        }
        _admittedPlays = actions;
        if (after > 0) history.Changed += OnHistory;
        try
        {
            executor.Pause();
            try
            {
                foreach (PlayCardAction action in actions)
                {
                    action.BeforeCancelled += play => _cancelledPlay = play;
                    manager.ActionQueueSynchronizer.RequestEnqueue(action);
                }
            }
            finally
            {
                executor.Unpause();
            }
            PumpToQuiescence();
            if (after > 0 && end == null)
                throw new InvalidOperationException($"Last play did not reach history ordinal {after}.");
        }
        finally
        {
            if (after > 0) history.Changed -= OnHistory;
            if (piles != null)
                foreach (var pile in piles) pile.CardAdded -= OnAdded;
            _admittedPlays = null;
            _cancelledPlay = null;
        }
    }
}
