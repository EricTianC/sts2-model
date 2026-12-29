using System.Globalization;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.RestSite;
using MegaCrit.Sts2.Core.Models.Events;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // Only presentation state lives here. EnterInternal has already generated the
    // inventory, camp options or shared relics, including all room-entry hooks.
    private abstract class RoomPanel(AbstractRoom room, Player owner)
    {
        internal AbstractRoom Room { get; } = room;
        internal Player Owner { get; } = owner;
        internal bool Left { get; set; }
        internal abstract bool CanLeave { get; }
        internal abstract void AddActions(JsonArray actions);
        internal abstract void Describe(JsonObject view);
    }

    private RoomPanel? _roomPanel;

    private void ResetRunRooms() => _roomPanel = null;

    private void RefreshRunRooms()
    {
        AbstractRoom? room = _runState?.CurrentRoom;
        if (ReferenceEquals(_roomPanel?.Room, room)) return;
        _roomPanel = null;
        // BeforeRoomEntered may suspend before the room synchronizer is ready.
        if (_player == null || HasPendingRunChoice) return;
        _roomPanel = room switch
        {
            MerchantRoom shop => new MerchantPanel(shop, _player),
            // FakeMerchant.BeforeEventStarted registers an ordinary inventory.
            // Its custom Proceed button does not submit an event option.
            EventRoom { LocalMutableEvent: FakeMerchant { StartedFight: false } } market =>
                new MerchantPanel(market, _player),
            RestSiteRoom camp => new RestSitePanel(camp, _player),
            TreasureRoom chest => new TreasurePanel(chest, _player),
            _ => null
        };
    }

    private JsonObject? RunRoomView()
    {
        if (_roomPanel is not { } panel) return null;
        var view = new JsonObject
        {
            ["kind"] = panel.Room.RoomType.ToString(),
            ["player_net_id"] = panel.Owner.NetId.ToString(CultureInfo.InvariantCulture),
            ["left"] = panel.Left,
            ["can_leave"] = !panel.Left && !HasPendingRunChoice && panel.CanLeave
        };
        panel.Describe(view);
        return view;
    }

    private bool AddRunRoomActions(JsonArray actions)
    {
        if (_roomPanel is not { Left: false } panel) return false;
        panel.AddActions(actions);
        if (panel.CanLeave) actions.Add(new JsonObject { ["kind"] = "leave_room" });
        return true;
    }

    private bool TryStepRunRoom(string kind, JsonObject req)
    {
        if (_roomPanel is not { Left: false } panel || HasPendingRunChoice) return false;
        switch (kind)
        {
            case "buy" when panel is MerchantPanel shop:
                RunSync(shop.Buy(req));
                break;
            case "rest" when panel is RestSitePanel camp:
                RunSync(camp.Choose(req));
                break;
            case "open_chest" when panel is TreasurePanel chest:
                RunSync(chest.Open());
                break;
            case "take_treasure" when panel is TreasurePanel treasure:
                RunSync(treasure.Pick(req));
                break;
            case "leave_room" when panel.CanLeave:
                // Proceed opens the map. Only the subsequent map vote actually
                // exits the room, including native history and synchronizer cleanup.
                if (panel is TreasurePanel)
                    RunSync(RunManager.Instance.ProceedFromTerminalRewardsScreenAsync());
                else
                    RunManager.Instance.Proceed();
                panel.Left = true;
                break;
            default:
                return false;
        }
        PumpToQuiescence();
        return true;
    }

    private sealed class RestSitePanel(RestSiteRoom camp, Player owner) : RoomPanel(camp, owner)
    {
        // Miniature Tent removes just the selected option. Keep the offered
        // indices, but send the current (possibly shifted) index to the game.
        private readonly RestSiteOption[] _offered = [.. camp.Options];
        private IReadOnlyList<RestSiteOption> Options => ((RestSiteRoom)Room).Options;
        private bool _succeeded;

        // NRestSiteRoom.AfterSelectingOptionAsync enables Proceed on success,
        // even if more choices remain. A canceled smith is not a success.
        internal override bool CanLeave => _succeeded || Options.Count == 0;

        internal override void AddActions(JsonArray actions)
        {
            foreach (RestSiteOption option in Options)
            {
                if (!option.IsEnabled) continue;
                actions.Add(new JsonObject
                {
                    ["kind"] = "rest", ["option"] = option.OptionId,
                    ["index"] = Array.IndexOf(_offered, option)
                });
            }
        }

        internal override void Describe(JsonObject view)
        {
            var options = new JsonArray();
            foreach (RestSiteOption option in Options)
            {
                var item = new JsonObject
                {
                    ["index"] = Array.IndexOf(_offered, option),
                    ["option"] = option.OptionId, ["enabled"] = option.IsEnabled
                };
                if (option is HealRestSiteOption) item["heal_amount"] = HealRestSiteOption.GetHealAmount(Owner);
                options.Add(item);
            }
            view["options"] = options;
        }

        internal Task Choose(JsonObject req)
        {
            string id = req["option"]?.GetValue<string>() ?? throw new ArgumentException("rest requires 'option'.");
            int? offered = req["index"]?.GetValue<int>();
            var options = Options;
            for (int i = 0; i < options.Count; ++i)
            {
                RestSiteOption option = options[i];
                if (option.OptionId != id || !option.IsEnabled ||
                    (offered.HasValue && offered.Value != Array.IndexOf(_offered, option))) continue;
                return Select(i);
            }
            throw new ArgumentException($"Rest site option '{id}' is unavailable.");
        }

        private async Task Select(int currentIndex)
        {
            if (await RunManager.Instance.RestSiteSynchronizer.ChooseLocalOption(currentIndex)) _succeeded = true;
        }
    }
}
