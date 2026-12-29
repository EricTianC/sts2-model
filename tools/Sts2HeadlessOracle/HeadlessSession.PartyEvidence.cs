using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Entities.Creatures;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.Entities.Rngs;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private static JsonObject Coordinate(MapCoord c) => new() { ["col"] = c.col, ["row"] = c.row };

    private static JsonArray PartyMap(ActMap map)
    {
        var points = map.GetAllMapPoints().Append(map.StartingMapPoint).Append(map.BossMapPoint);
        if (map.SecondBossMapPoint is { } second) points = points.Append(second);
        var rows = new JsonArray();
        foreach (MapPoint p in points.DistinctBy(p => p.coord).OrderBy(p => p.coord.row).ThenBy(p => p.coord.col))
        {
            var row = Coordinate(p.coord);
            row["point_type"] = p.PointType.ToString();
            row["children"] = new JsonArray(p.Children.OrderBy(c => c.coord.row).ThenBy(c => c.coord.col)
                .Select(c => Coordinate(c.coord)).ToArray());
            rows.Add(row);
        }
        return rows;
    }

    private static JsonArray PartyCards(IReadOnlyList<CardModel> cards, bool combat = true)
    {
        var rows = new JsonArray();
        foreach (CardModel card in cards)
        {
            var row = new JsonObject { ["entry"] = card.Id.Entry, ["upgraded"] = card.CurrentUpgradeLevel > 0,
                ["upgrade_level"] = card.CurrentUpgradeLevel };
            if (combat) row["combat_card_index"] = NetCombatCard.FromModel(card).CombatCardIndex;
            else row["deck_index"] = rows.Count;
            rows.Add(row);
        }
        return rows;
    }

    private static JsonObject PartyCreature(Creature creature) => new()
    {
        ["combat_id"] = creature.CombatId, ["entry"] = creature.Monster?.Id.Entry,
        ["hp"] = creature.CurrentHp, ["max_hp"] = creature.MaxHp, ["block"] = creature.Block,
        ["slot_name"] = creature.SlotName, ["next_move"] = creature.Monster?.NextMove.Id,
        ["powers"] = PartyPowers(creature)
    };

    private static JsonArray PartyPowers(Creature creature) => new(creature.Powers.Select(p =>
        new JsonObject { ["entry"] = p.Id.Entry, ["amount"] = p.Amount }).ToArray());

    private static JsonObject PartyCounters<T>(Func<T, Rng> get) where T : struct, Enum
    {
        var rng = new JsonObject();
        foreach (var type in Enum.GetValues<T>()) rng[type.ToString()] = get(type).ToSerializable().counter;
        return rng;
    }

    private JsonArray PartyRewards()
    {
        var rows = new JsonArray();
        if (!_runRewards.TryPeek(out var screen)) return rows;
        foreach (var reward in screen.Set.Rewards)
        {
            var row = new JsonObject { ["set_id"] = screen.Set.Id, ["reward_index"] = rows.Count,
                ["kind"] = reward.GetType().Name, ["pending"] = !reward.SuccessfullySelected,
                ["active"] = screen.ActiveIndex == rows.Count, ["entry"] = RewardEntry(reward) };
            if (reward is GoldReward gold) row["amount"] = gold.Amount;
            if (reward is RelicReward { Relic: { } relic }) row["is_wax"] = relic.IsWax;
            if (reward is SpecialCardReward special)
                row["upgrade_level"] = ((CardModel)GetMember(special, "_card")!).CurrentUpgradeLevel;
            if (reward is CardReward cards)
            {
                var options = new JsonArray();
                foreach (var card in cards.Cards)
                    options.Add(new JsonObject { ["index"] = options.Count, ["entry"] = card.Id.Entry,
                        ["upgraded"] = card.CurrentUpgradeLevel > 0, ["upgrade_level"] = card.CurrentUpgradeLevel });
                row["cards"] = options;
            }
            rows.Add(row);
        }
        return rows;
    }

    private JsonObject PartySeatView()
    {
        var run = _runState!;
        var p = _player!;
        int seat = run.GetPlayerSlotIndex(p);
        var manager = RunManager.Instance;
        var ids = manager.PlayerChoiceSynchronizer.ChoiceIds;
        var view = new JsonObject
        {
            ["seat"] = seat, ["net_id"] = p.NetId, ["character"] = p.Character.Id.Entry,
            ["hp"] = p.Creature.CurrentHp, ["max_hp"] = p.Creature.MaxHp, ["block"] = p.Creature.Block,
            ["gold"] = p.Gold, ["deck"] = PartyCards(p.Deck.Cards, false),
            ["relics"] = new JsonArray(p.Relics.Select(r => JsonValue.Create(r.Id.Entry)).ToArray()),
            ["potions"] = new JsonArray(p.PotionSlots.Select(x => JsonValue.Create(x?.Id.Entry)).ToArray()),
            ["rng_seed"] = p.PlayerRng.Seed, ["rng"] = PartyCounters<PlayerRngType>(p.PlayerRng.GetRng),
            ["next_choice_id"] = seat < ids.Count ? ids[seat] : 0u,
            ["map_vote"] = manager.MapSelectionSynchronizer.GetVote(p) is { } vote ? Coordinate(vote.coord) : null,
            ["event"] = null, ["combat"] = null, ["choice"] = _pendingChoice?.ToJson(),
            ["rewards"] = PartyRewards(), ["room_view"] = RunRoomView(),
            ["next_reward_id"] = manager.RewardsSetSynchronizer.GetNextRewardIds().ElementAt(seat),
            ["reward_set_id"] = _runRewards.TryPeek(out var screen) ? screen.Set.Id : null
        };
        if (run.CurrentRoom is EventRoom)
        {
            var sync = manager.EventSynchronizer;
            var ev = sync.GetLocalEvent();
            var options = new JsonArray();
            foreach (var opt in ev.CurrentOptions)
                options.Add(new JsonObject { ["index"] = options.Count, ["text_key"] = opt.TextKey,
                    ["locked"] = opt.IsLocked, ["was_chosen"] = opt.WasChosen, ["is_proceed"] = opt.IsProceed,
                    ["relic"] = opt.Relic?.Id.Entry });
            view["event"] = new JsonObject { ["entry"] = ev.Id.Entry, ["shared"] = sync.IsShared, ["finished"] = ev.IsFinished,
                ["vote"] = sync.GetPlayerVote(p), ["page"] = GetUInt(sync, "_pageIndex"), ["options"] = options };
        }
        if (CombatManager.Instance.IsInProgress && p.PlayerCombatState is { } pcs)
            view["combat"] = new JsonObject
            {
                ["combat_id"] = p.Creature.CombatId, ["phase"] = pcs.Phase.ToString(), ["turn_number"] = pcs.TurnNumber,
                ["ready"] = CombatManager.Instance.IsPlayerReadyToEndTurn(p), ["energy"] = pcs.Energy, ["stars"] = pcs.Stars,
                ["powers"] = PartyPowers(p.Creature), ["pets"] = new JsonArray(p.Creature.Pets.Select(PartyCreature).ToArray()),
                ["orbs"] = new JsonArray(pcs.OrbQueue.Orbs.Select(orb => new JsonObject
                    { ["entry"] = orb.Id.Entry, ["passive"] = orb.PassiveVal, ["evoke"] = orb.EvokeVal }).ToArray()),
                ["arrows"] = new JsonArray(pcs.Arrows.Select(a => JsonValue.Create(a.Status.ToString())).ToArray()),
                ["hand"] = PartyCards(pcs.Hand.Cards), ["draw"] = PartyCards(pcs.DrawPile.Cards),
                ["discard"] = PartyCards(pcs.DiscardPile.Cards), ["exhaust"] = PartyCards(pcs.ExhaustPile.Cards),
                ["play"] = PartyCards(pcs.PlayPile.Cards)
            };
        return view;
    }

    private static JsonObject PartySettings(RunState run) => new()
    {
        ["seed"] = run.Rng.StringSeed, ["game_mode"] = run.GameMode.ToString(), ["ascension"] = run.AscensionLevel,
        ["is_custom"] = run.IsCustomGame, ["modifiers"] = RunModifiers(run)
    };

    private JsonObject PartyResponse(JsonObject[] frames)
    {
        var run = _runState!;
        var manager = RunManager.Instance;
        var combat = CombatManager.Instance;
        var host = _partyHost!;
        var players = new JsonArray();
        var actions = new JsonArray();
        var health = new JsonArray();
        var checksums = new JsonArray();
        bool choosing = frames.Any(f => f["view"]?["choice"] != null);
        for (int i = 0; i < frames.Length; i++)
        {
            var frame = frames[i];
            if (!JsonNode.DeepEquals(frame["settings"], frames[0]["settings"]))
                throw new InvalidOperationException($"Native peers disagree on run settings at seat {i}.");
            if (!JsonNode.DeepEquals(frame["checksum"], frames[0]["checksum"]))
                throw new InvalidOperationException($"Party combat checksum mismatch at seat {i}.");
            if (frame["checksum"] is { } value) checksums.Add(value.GetValue<uint>());
            JsonObject view = frame["view"]!.AsObject();
            if (view["seat"]!.GetValue<int>() != i || view["net_id"]!.GetValue<ulong>() != run.Players[i].NetId ||
                view["character"]!.GetValue<string>() != run.Players[i].Character.Id.Entry)
                throw new InvalidOperationException("Native peers disagree on seat identity.");
            frame.Remove("view");
            players.Add(view);
            var h = frame["health"]!;
            if (!h["healthy"]!.GetValue<bool>()) throw new InvalidOperationException($"Unhealthy party seat {i}: {h}");
            frame.Remove("health");
            health.Add(h);
            var rows = frame["actions"]!.AsArray();
            for (int j = 0; j < rows.Count; j++)
            {
                var row = rows[j]!;
                rows[j] = null;
                actions.Add(row);
            }
        }
        _partyActions = actions;
        string phase = frames.All(f => f["won"]!.GetValue<bool>()) ? "victory" :
            manager.IsGameOver && run.CurrentRoom?.IsVictoryRoom != true ? "defeat" :
            actions.Count == 0 ? "unsupported" : choosing ? "choice" : combat.IsInProgress ? "combat" :
            players.Any(p => p!["reward_set_id"] != null) ? "rewards" :
            players.Any(p => p!["event"]?["finished"]?.GetValue<bool>() == false) ? "event" :
            actions.Any(a => a!["kind"]!.GetValue<string>() == "select_map_node") ? "map" :
            "room";
        var obs = frames[0]["settings"]!.AsObject();
        frames[0].Remove("settings");
        obs["phase"] = phase;
        obs["seed_hash"] = run.Rng.Seed;
        obs["act"] = run.CurrentActIndex;
        obs["acts"] = new JsonArray(run.Acts.Select(a => JsonValue.Create(a.Id.Entry)).ToArray());
        obs["floor"] = run.TotalFloor;
        obs["act_floor"] = run.ActFloor;
        obs["current"] = run.CurrentMapCoord is { } coord ? Coordinate(coord) : null;
        obs["room_id"] = run.CurrentRoom?.ModelId?.Entry;
        obs["dominion"] = run.Dominion?.Id.Entry;
        obs["room"] = run.CurrentRoom?.RoomType.ToString();
        obs["map"] = PartyMap(run.Map);
        obs["rng"] = PartyCounters<RunRngType>(run.Rng.GetRng);
        obs["players"] = players;
        obs["combat"] = null;
        obs["sync"] = new JsonObject
        {
            ["net_type"] = manager.NetService.Type.ToString(), ["lobby_changes"] = _partyLobby!.Changes,
            ["combat_sync_enabled"] = !manager.CombatStateSynchronizer.IsDisabled,
            ["connected_peers"] = host.Service.ConnectedPeers.Count,
            ["mend_target_bridge"] = _lastMendReceipt?.DeepClone(),
            ["net_ids"] = new JsonArray(manager.RunLobby!.PlayerIds.Select(id => JsonValue.Create(id)).ToArray()),
            ["packets_sent"] = host.PacketsSent, ["packets_received"] = host.PacketsReceived,
            ["map_generation"] = manager.MapSelectionSynchronizer.MapGenerationCount,
            ["checksums"] = checksums,
            ["map_rng"] = (GetMember(run.Map, "_rng") as Rng)?.ToSerializable().counter,
            ["map_selection"] = ((Rng)GetMember(manager.MapSelectionSynchronizer, "_multiplayerMapPointSelection")!).ToSerializable().counter,
            ["event_selection"] = ((Rng)GetMember(manager.EventSynchronizer, "_multiplayerOptionSelectionRng")!).ToSerializable().counter,
            ["next_action_id"] = manager.ActionQueueSet.NextActionId, ["next_hook_id"] = manager.ActionQueueSynchronizer.NextHookId,
            ["combat_state"] = manager.ActionQueueSynchronizer.CombatState.ToString(), ["health"] = health
        };
        if (combat.IsInProgress && combat.DebugOnlyGetState() is { } state)
            obs["combat"] = new JsonObject { ["round"] = state.RoundNumber, ["side"] = state.CurrentSide.ToString(),
                ["encounter"] = (run.CurrentRoom as CombatRoom)?.Encounter.Id.Entry,
                ["enemies"] = new JsonArray(state.Enemies.Select(PartyCreature).ToArray()) };
        return new JsonObject { ["ok"] = true, ["observation"] = obs, ["legal_actions"] = new JsonObject { ["actions"] = actions } };
    }
}
