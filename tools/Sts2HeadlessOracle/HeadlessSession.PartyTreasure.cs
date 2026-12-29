using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.TreasureRelicPicking;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // NTreasureRoom.OpenChest:296–317 and NTreasureRoomRelicCollection:471–498.
    // The room synchronizer, not the UI, resolves contested picks. All peers
    // consume the same award list, including fallback moves for non-winners.
    private sealed class PartyTreasure(TreasureRoom chest, Player owner, HeadlessSession session) : RoomPanel(chest, owner)
    {
        private readonly TreasureRoomRelicSynchronizer _sync = RunManager.Instance.TreasureRoomRelicSynchronizer;
        private int? _gold;
        private bool _opened;
        private List<RelicPickingResult>? _awards;
        private bool _finished;
        internal override bool CanLeave => _finished;

        internal async Task Open()
        {
            var room = (TreasureRoom)Room;
            _gold = await room.DoNormalRewards();
            await room.DoExtraRewardsIfNeeded();
            _opened = true;
            _sync.RelicsAwarded += ReceiveAwards;
            if (_sync.CurrentRelics is not { Count: > 0 }) _sync.CompleteWithNoRelics();
        }

        private void ReceiveAwards(List<RelicPickingResult> results, bool finished)
        {
            // TreasureRoomRelicSynchronizer:286–300,397–400. Blitz removes
            // winners and reopens voting against the remaining list once.
            _finished = finished;
            if (finished) _sync.RelicsAwarded -= ReceiveAwards;
            _awards = results;
            foreach (var result in results)
            {
                if (result.type != RelicPickingResultType.Skipped)
                    session._suspendedOperations.Add(RelicCmd.Obtain(result.relic.ToMutable(), result.player!));
                foreach (var player in session._runState!.Players)
                    if (player != result.player) player.RelicGrabBag.MoveToFallback(result.relic);
            }
        }

        internal override void AddActions(JsonArray actions)
        {
            if (!_opened) actions.Add(new JsonObject { ["kind"] = "open_chest" });
            else if (_sync.CurrentRelics is { } relics)
            {
                var vote = _sync.GetPlayerVote(Owner);
                for (int i = 0; i < relics.Count; i++)
                    if (!vote.voteReceived || vote.index != i)
                        actions.Add(new JsonObject { ["kind"] = "take_treasure", ["index"] = i, ["entry"] = relics[i].Id.Entry });
                if (!vote.voteReceived || vote.index != null)
                    actions.Add(new JsonObject { ["kind"] = "take_treasure", ["index"] = null });
            }
        }

        internal override void Describe(JsonObject view)
        {
            view["opened"] = _opened;
            view["gold"] = _gold;
            view["completed"] = CanLeave;
            if (!_opened) return;
            var vote = _sync.GetPlayerVote(Owner);
            view["voted"] = vote.voteReceived;
            view["index"] = vote.index;
            if (_awards != null)
                view["awards"] = new JsonArray(_awards.Select(r => new JsonObject
                {
                    ["entry"] = r.relic.Id.Entry, ["index"] = r.relicIndex, ["net_id"] = r.player?.NetId,
                    ["result"] = r.type.ToString(), ["rounds"] = r.fight?.rounds.Count
                }).ToArray());
        }
    }
}
