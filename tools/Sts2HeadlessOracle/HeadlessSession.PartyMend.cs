using System.Collections;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.RestSite;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer.Messages.Game;
using MegaCrit.Sts2.Core.Runs;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private JsonObject? _mendReceipt;
    private JsonObject? _lastMendReceipt;

    private static IList PendingReplies(PlayerChoiceSynchronizer choices) =>
        (IList)GetMember(choices, "_receivedChoices")!;

    private bool CanStartMend()
    {
        var manager = RunManager.Instance;
        return LocalContext.IsMe(_player) && !HasPendingRunChoice && _suspendedOperations.Count == 0 &&
            !manager.IsChangingRooms && manager.ActionQueueSet.IsEmpty && !manager.ActionExecutor.IsRunning &&
            HeadlessBootstrap.SyncCtx.QueueCount == 0;
    }

    // MendRestSiteOption.OnSelect:81–155 has no headless selector. Only its
    // local branch opens Godot's target manager. ChooseLocalOption still sends
    // the normal rest message as the local owner. Its Before callback scopes
    // the remote targeting branch to the synchronous prefix before the await;
    // no continuation, heal or hook runs with the local identity cleared.
    private void StartMend(RestSitePanel panel, JsonObject req)
    {
        if (!CanStartMend()) throw new InvalidOperationException("Mend needs an idle local selector.");
        var owner = _player!;
        var run = _runState!;
        int seat = run.GetPlayerSlotIndex(owner);
        int targetSeat = req["target_seat"]!.GetValue<int>();
        var target = run.Players[targetSeat];
        var manager = RunManager.Instance;
        var rest = manager.RestSiteSynchronizer;
        var choices = manager.PlayerChoiceSynchronizer;
        uint id = seat < choices.ChoiceIds.Count ? choices.ChoiceIds[seat] : 0;
        // PlayerChoiceSynchronizer.cs:124–141,171–177 appends and resolves
        // by (senderId, choiceId). Another player's Smith can still be open.
        var waiting = PendingReplies(choices);
        int prior = waiting.Count;
        ulong? local = LocalContext.NetId;
        void EnterTargeter(RestSiteOption option, ulong actor)
        {
            if (option is not MendRestSiteOption || actor != owner.NetId || actor == target.NetId)
                throw new InvalidOperationException("Unexpected Mend choice owner or target.");
            LocalContext.NetId = null;
        }
        Task task;
        rest.BeforePlayerOptionChosen += EnterTargeter;
        try { task = panel.Choose(req); }
        finally
        {
            LocalContext.NetId = local;
            rest.BeforePlayerOptionChosen -= EnterTargeter;
        }
        if (task.IsCompleted) task.GetAwaiter().GetResult();
        if (task.IsCompleted || !LocalContext.IsMe(owner) || choices.ChoiceIds[seat] != id + 1 ||
            waiting.Count != prior + 1 || GetMember(waiting[prior], "senderId") is not ulong sender ||
            sender != owner.NetId || GetUInt(waiting[prior], "choiceId") != id)
            throw new InvalidOperationException("Did not append the native Mend target selection for this player.");

        // Send the same wire payload as SyncLocalChoice, then deliver it to
        // the local waiter using the public replay input API. SyncLocalChoice
        // itself would also raise PlayerChoiceReceived, duplicating that event.
        var wire = PlayerChoiceResult.FromPlayerId(target.NetId).ToNetData();
        manager.NetService.SendMessage(new PlayerChoiceMessage { choiceId = id, result = wire });
        choices.ReceiveReplayChoice(owner, id, wire);
        _suspendedOperations.Add(task);
        _mendReceipt = new JsonObject
        {
            ["seat"] = seat, ["target_seat"] = targetSeat, ["choice_id"] = id,
            ["instrumentation"] = "MendRestSiteOption: scoped remote targeter, restored local owner, PlayerChoiceMessage + ReceiveReplayChoice"
        };
    }
}
