using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Entities.CardRewardAlternatives;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Rewards;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.TestSupport;
using Sts2StateRecorder;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // RewardsSet.Offer awaits the selector as well as the synchronizer. The
    // latter pops on the last claim (or immediately for an empty set), but
    // NRewardsScreen.UpdateScreenState keeps a terminal Proceed button alive.
    private sealed class RewardScreen(RewardsSet set)
    {
        internal readonly RewardsSet Set = set;
        internal readonly TaskCompletionSource Closed = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal bool Terminal => Set.Room is CombatRoom;
        internal int? ActiveIndex;
        internal int? CardIndex;
        internal IDisposable? CardSelector;
    }

    private readonly Stack<RewardScreen> _runRewards = new();
    private RewardScreen? _roomExitRewards;
    private CombatRoom? _wonRoom;
    private Func<RewardsSet, Task>? _previousRewardSelector;
    private bool HasOpenRunRewards => _runRewards.Count != 0;
    private bool HasPendingRunChoice => _pendingChoice != null || HasOpenRunRewards;
    private bool CanInterruptRewards => !HasOpenRunRewards || (_runRewards.Count == 1
        && _runRewards.Peek() is { Terminal: true, ActiveIndex: null });
    private bool WaitingForRunInput => _pendingChoice != null || _synchronousSelection != null
        || (_runRewards.TryPeek(out var screen) && screen.ActiveIndex == null);

    private void SetUpRunSelectors()
    {
        _selectorScope = RunManager.Instance.CardSelectorStack.UseLocalSelector(new HeadlessCardSelector(this));
        if (!_continuous) return;
        _previousRewardSelector = RewardsSet.testSelector;
        RewardsSet.testSelector = OpenRunRewards;
    }

    private Task OpenRunRewards(RewardsSet set)
    {
        if (!ReferenceEquals(set.Player, _player)) throw new InvalidOperationException("Foreign reward set.");
        if (set.Room is not CombatRoom && set.AllRewardsSuccessfullySelected) return Task.CompletedTask;
        var screen = new RewardScreen(set);
        _runRewards.Push(screen);
        return screen.Closed.Task;
    }

    private void ResetRunRewards()
    {
        _wonRoom = null;
        if (_synchronousSelection != null) ResumeSynchronousSelection(null);
        _pendingChoice?.Cancel();
        _pendingChoice = null;
        while (_queuedChoices.TryDequeue(out var choice)) choice.Cancel();
        if (_roomExitRewards != null) DetachRoomRewards().Closed.TrySetCanceled();
        while (_runRewards.TryPop(out var screen)) screen.Closed.TrySetCanceled();
        HeadlessBootstrap.SyncCtx.Pump();
        while (_suspendedOperations.Count > 0)
        {
            Task operation = _suspendedOperations[^1];
            _suspendedOperations.RemoveAt(_suspendedOperations.Count - 1);
            try { RunSync(operation); }
            catch (OperationCanceledException) when (operation.IsCanceled) { }
        }
        if (RewardsSet.testSelector == OpenRunRewards) RewardsSet.testSelector = _previousRewardSelector;
        _previousRewardSelector = null;
        _selectorScope?.Dispose();
        _selectorScope = null;
        _lastReservedChoiceId = null;
        _choiceEvidence = null;
    }

    private void DrainCompletedOperations()
    {
        // An event, a relic pickup in its offer and a child selection can all
        // be suspended at once. Surface child failures even with a parent open.
        for (int i = _suspendedOperations.Count - 1; i >= 0; i--)
        {
            Task operation = _suspendedOperations[i];
            if (!operation.IsCompleted) continue;
            _suspendedOperations.RemoveAt(i);
            RunSync(operation);
        }
    }

    private static string? RewardEntry(Reward reward) => reward switch
    {
        PotionReward p => p.Potion?.Id.Entry,
        RelicReward r => r.Relic?.Id.Entry,
        SpecialCardReward c => ((CardModel)GetMember(c, "_card")!).Id.Entry,
        _ => null
    };

    private JsonArray RunRewardView()
    {
        var view = new JsonArray();
        if (!_runRewards.TryPeek(out var screen)) return view;
        foreach (Reward reward in screen.Set.Rewards)
        {
            JsonObject row = RunDecisionExtractor.Reward(reward);
            row["kind"] = reward.GetType().Name;
            row["reward_index"] = view.Count;
            row["set_id"] = screen.Set.Id;
            row["pending"] = !reward.SuccessfullySelected;
            row["active"] = screen.ActiveIndex == view.Count;
            if (RewardEntry(reward) is { } entry) row["entry"] = entry;
            if (reward is CardReward cards && !reward.SuccessfullySelected)
            {
                var alternatives = new JsonArray();
                int offset = row["cards"]!.AsArray().Count;
                foreach (var alt in CardRewardAlternative.Generate(cards))
                    alternatives.Add(new JsonObject { ["card_index"] = offset++, ["alternative"] = alt.OptionId });
                row["alternatives"] = alternatives;
            }
            view.Add(row);
        }
        return view;
    }

    private void AddRunRewardActions(JsonArray actions)
    {
        RewardScreen screen = _runRewards.Peek();
        RewardsSet set = screen.Set;
        for (int index = 0; index < set.Rewards.Count; index++)
        {
            Reward reward = set.Rewards[index];
            if (reward.SuccessfullySelected || (screen.ActiveIndex.HasValue && screen.ActiveIndex != index)) continue;
            // PotionReward.OnSelect returns false on TooFull. The button then
            // re-enables so the player may free a slot and retry (NRewardButton).
            if (reward is LinkedRewardSet)
                throw new NotSupportedException("Linked reward selections are not supported by the native reward synchronizer.");
            if (reward is CardReward cards)
            {
                int pos = 0;
                foreach (CardModel card in cards.Cards) Add(pos++, card.Id.Entry, null);
                foreach (var alt in CardRewardAlternative.Generate(cards)) Add(pos++, null, alt.OptionId);
            }
            else Add(null, RewardEntry(reward), null);

            void Add(int? cardIndex, string? entry, string? alternative)
            {
                var action = new JsonObject
                {
                    ["kind"] = "claim_reward", ["set_id"] = set.Id, ["reward_index"] = index,
                    ["reward_kind"] = reward.GetType().Name, ["reward_instance_id"] = InstanceIdOf(reward)
                };
                if (cardIndex.HasValue) action["card_index"] = cardIndex.Value;
                if (entry != null) action["entry"] = entry;
                if (alternative != null) action["alternative"] = alternative;
                if (reward is GoldReward gold) action["amount"] = gold.Amount;
                actions.Add(action);
            }
        }
        if (!screen.ActiveIndex.HasValue && (!set.DisallowSkipping || set.AllRewardsSuccessfullySelected))
            actions.Add(new JsonObject { ["kind"] = "proceed_rewards", ["set_id"] = set.Id });
    }

    private RewardScreen DetachRoomRewards()
    {
        RunManager.Instance.RewardsSetSynchronizer.RewardsSkippedDuringRoomExit -= FinishRoomRewards;
        var screen = _roomExitRewards!;
        _roomExitRewards = null;
        return screen;
    }

    private void FinishRoomRewards() => DetachRoomRewards().Closed.SetResult();

    private Task ProceedRewards()
    {
        RewardScreen screen = _runRewards.Pop();
        var sync = RunManager.Instance.RewardsSetSynchronizer;
        bool pending = !sync.IsRewardsSetCompleted(screen.Set);
        // NRewardsScreen.cs:566–634. Opening the map hides the combat offer,
        // but only ExitCurrentRoom calls BeforeLeavingRoom and runs OnSkipped.
        // Keep the native test selector suspended until that callback, including
        // when Proceed itself initiates travel (Blitz or a parent event).
        if (screen.Terminal && pending)
        {
            _roomExitRewards = screen;
            sync.RewardsSkippedDuringRoomExit += FinishRoomRewards;
        }
        else
        {
            if (pending) sync.SkipLocalRewardsSet();
            screen.Closed.SetResult();
        }
        return screen.Terminal && !AtActExit
            ? RunManager.Instance.ProceedFromTerminalRewardsScreenAsync() : Task.CompletedTask;
    }

    private Task ClaimReward(JsonObject req)
    {
        int index = req["reward_index"]?.GetValue<int>() ?? throw new ArgumentException("Missing reward_index.");
        int? cardIndex = req["card_index"]?.GetValue<int>();
        RewardScreen screen = _runRewards.Peek();
        Reward reward = screen.Set.Rewards[index];
        if (_synchronousSelection != null)
            ResumeSynchronousSelection(cardIndex!.Value);
        else
        {
            screen.ActiveIndex = index;
            screen.CardIndex = cardIndex;
            if (reward is CardReward cards && cards.CanReroll && cardIndex >= cards.Cards.Count()
                && CardRewardAlternative.Generate(cards)[cardIndex.Value - cards.Cards.Count()].AfterSelected
                    == PostAlternateCardRewardAction.DoNothing)
                StartSynchronousSelection(() => ActivateReward(screen, cards));
            else
                return ActivateReward(screen, reward);
        }
        return Task.CompletedTask;
    }

    private async Task ActivateReward(RewardScreen screen, Reward reward)
    {
        var sync = RunManager.Instance.RewardsSetSynchronizer;
        JsonObject Evidence() => new()
        {
            ["player_net_id"] = NetIdOf(reward.Player), ["set_id"] = screen.Set.Id,
            ["set_instance_id"] = InstanceIdOf(screen.Set),
            ["reward_states"] = RunDecisionExtractor.RewardStates(sync), ["reward"] = RunDecisionExtractor.Reward(reward)
        };
        JsonObject selected = Evidence();
        selected["reward_index"] = screen.ActiveIndex;
        RecordEvent("reward_selected", selected, includeFullState: true);
        if (reward is CardReward)
        {
            var selectors = RunManager.Instance.CardSelectorStack;
            screen.CardSelector = selectors.PushSelector(reward.Player, selectors.LocalSelector!);
        }
        try
        {
            bool success = await sync.SelectLocalReward(reward);
            JsonObject result = Evidence();
            result["success"] = success;
            RecordEvent("reward_resolved", result, includeFullState: true);
        }
        finally
        {
            screen.CardSelector?.Dispose();
            screen.ActiveIndex = null;
        }
        while (_runRewards.TryPeek(out var top) && !top.Terminal && sync.IsRewardsSetCompleted(top.Set))
            _runRewards.Pop().Closed.SetResult();
    }

    internal CardRewardSelection SelectRunCard(IReadOnlyList<CardCreationResult> options,
        IReadOnlyList<CardRewardAlternative> alternatives)
    {
        if (!_runRewards.TryPeek(out var screen))
        {
            // Draft.OfferRewards uses CardReward.SelectUnsynchronized, without
            // ever entering a RewardsSet. Expose only the actual mandatory pick.
            if (alternatives.Count != 0)
                throw new InvalidOperationException("Unexpected alternatives on a mandatory Draft reward.");
            SetPendingChoice(new PendingCardChoice
            {
                ChoiceId = _lastReservedChoiceId, Source = nameof(CardReward),
                MinSelect = 1, MaxSelect = 1, Cancelable = false,
                Options = options.Select(o => o.Card).ToList()
            });
            int selected = PauseSynchronousSelection();
            RecordRewardOffer(options.Count, 0, selected, mandatory: true);
            return new CardRewardSelection { card = options[selected].Card };
        }
        int index;
        if (screen.CardIndex is int first)
        {
            index = first;
            screen.CardIndex = null;
        }
        else
        {
            var payload = RunDecisionExtractor.Reward(screen.Set.Rewards[screen.ActiveIndex!.Value]);
            payload["player_net_id"] = NetIdOf(screen.Set.Player);
            RecordEvent("card_reward_rerolled", payload, includeFullState: true);
            index = PauseSynchronousSelection();
        }
        RecordRewardOffer(options.Count, alternatives.Count, index);
        var alt = index >= options.Count ? alternatives[index - options.Count] : null;
        // Leave the player-level override before card acquisition/alternative
        // callbacks: nested CardSelectCmd must reserve its own native choice ID.
        if (alt?.AfterSelected != PostAlternateCardRewardAction.DoNothing)
        {
            screen.CardSelector!.Dispose();
            screen.CardSelector = null;
        }
        return new CardRewardSelection { card = alt == null ? options[index].Card : null, alternative = alt };
    }

    private async Task ChooseDraft(int index)
    {
        var stack = RunManager.Instance.CardSelectorStack;
        using var scope = stack.PushSelector(_player!, stack.LocalSelector!);
        await ChooseEventOption(index);
    }

    // CardReward.OnSelect can synchronously call ICardSelector again before
    // control returns to the worker (Driftwood and Draft). Park only that stack.
    // The pump belongs to exactly one thread between handoffs.
    private sealed class SynchronousSelection
    {
        internal TaskCompletionSource Paused = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource<int> Answer = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal required Task<Task> Invocation;
    }

    private SynchronousSelection? _synchronousSelection;

    private void StartSynchronousSelection(Func<Task> invoke)
    {
        var ctx = HeadlessBootstrap.SyncCtx;
        var pending = new SynchronousSelection { Invocation = new Task<Task>(() =>
        {
            ctx.BindToCurrentThread();
            SynchronizationContext.SetSynchronizationContext(ctx);
            return invoke();
        }, TaskCreationOptions.LongRunning) };
        _synchronousSelection = pending;
        pending.Invocation.Start(TaskScheduler.Default);
        AwaitSynchronousSelection(pending, canceling: false);
    }

    private int PauseSynchronousSelection()
    {
        var pending = _synchronousSelection ?? throw new InvalidOperationException("Unscheduled card selection.");
        Task<int> answer = pending.Answer.Task;
        pending.Paused.SetResult();
        try { return answer.GetAwaiter().GetResult(); }
        finally { HeadlessBootstrap.SyncCtx.BindToCurrentThread(); }
    }

    private void ResumeSynchronousSelection(int? answer)
    {
        var pending = _synchronousSelection!;
        var reply = pending.Answer;
        pending.Paused = new(TaskCreationOptions.RunContinuationsAsynchronously);
        pending.Answer = new(TaskCreationOptions.RunContinuationsAsynchronously);
        if (answer.HasValue) reply.SetResult(answer.Value);
        else reply.SetCanceled();
        AwaitSynchronousSelection(pending, canceling: !answer.HasValue);
    }

    private void AwaitSynchronousSelection(SynchronousSelection pending, bool canceling)
    {
        Task.WhenAny(pending.Paused.Task, pending.Invocation).GetAwaiter().GetResult();
        HeadlessBootstrap.SyncCtx.BindToCurrentThread();
        if (pending.Paused.Task.IsCompleted) return;
        _synchronousSelection = null;
        Task result = pending.Invocation.GetAwaiter().GetResult();
        if (canceling) _suspendedOperations.Add(result);
        else RunSync(result);
    }
}
