using System.Diagnostics;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Daily;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Multiplayer.Game.Lobby;
using MegaCrit.Sts2.Core.Multiplayer.Messages.Lobby;
using MegaCrit.Sts2.Core.Multiplayer.Serialization;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private PartyHost? _partyHost;
    private PartyLobby? _partyLobby;
    private Task? _partyLaunch;
    private JsonArray? _partyActions;
    internal bool HasParty => _partyHost != null;

    private sealed class PartyLobby : IStartRunLobbyListener
    {
        internal StartRunLobby? Lobby;
        internal RunState? State;
        internal int Changes;
        public void PlayerConnected(StartRunLobbyPlayer player)
        {
            Changes++;
            if (Lobby!.GameMode == GameMode.Daily) SetUpDaily();
        }
        public void PlayerChanged(StartRunLobbyPlayer player) => Changes++;
        public void AscensionChanged() => Changes++;
        public void SeedChanged()
        {
            Changes++;
            if (Lobby!.GameMode == GameMode.Daily && Lobby.NetService.Type == NetGameType.Client) SetUpDaily();
        }
        public void MaxAscensionChanged() => Changes++;
        public void ModifiersChanged() => Changes++;
        public void GameModeChanged() => Changes++;
        public void RemotePlayerDisconnected(StartRunLobbyPlayer player) => throw new InvalidOperationException($"Lost seat {player.slotId}.");
        public void LocalPlayerDisconnected(NetErrorInfo info) => throw new InvalidOperationException($"Local disconnect: {info}.");

        // NDailyRunScreen:442–483,550–583. Joining seats are still Ironclad
        // when the host rolls exclusions. PlayerChanged does not reroll them.
        internal void SetUpDaily()
        {
            var lobby = Lobby!;
            bool host = lobby.NetService.Type == NetGameType.Host;
            var day = !host && DailyRunUtility.TryGetDailySeedDate(lobby.Seed, out var date)
                ? date : lobby.DailyTime!.Value.serverTime;
            var (character, level, modifierSeed) = DailyRoll(day, lobby.LocalPlayer.slotId);
            if (host)
            {
                string seed = DailyRunUtility.GetDailySeed(day, lobby.Players.Count);
                var modifiers = ModifierModel.Pick2Good1Bad(new Rng(modifierSeed), lobby.Players.Select(p => p.character));
                if (lobby.Seed != seed) lobby.SetSeed(seed);
                if (lobby.Ascension != level) lobby.SyncAscensionChange(level);
                if (modifiers.Any(m => !lobby.Modifiers.Any(m.IsEquivalent))) lobby.SetModifiers(modifiers);
            }
            if (lobby.LocalPlayer.character != character) lobby.SetLocalCharacter(character);
        }

        // StartRunLobby.BeginRunLocally:544–581 supplies the canonical seed and
        // multiplayer acts. NGame.StartNewMultiplayerRun:1172–1183 consumes them.
        public void BeginRun(string seed, List<ActModel> acts, IReadOnlyList<ModifierModel> modifiers)
        {
            var lobby = Lobby!;
            if (lobby.Players.Count is < 2 or > 4 ||
                modifiers.Count != lobby.Modifiers.Count || modifiers.Where((m, i) => !m.IsEquivalent(lobby.Modifiers[i])).Any() ||
                lobby.Players.Where((p, i) => !p.isReady || p.slotId != i || p.id != (ulong)i + 1).Any())
                throw new InvalidOperationException("Unexpected native lobby configuration.");
            State = RunState.CreateForNewRun(lobby.GeneratePlayers(seed), acts.Select(a => a.ToMutable()).ToList(),
                modifiers, lobby.GameMode, lobby.IsCustom, lobby.Ascension, seed);
        }
    }

    private void PreparePartyEngine()
    {
        _audit = new RunAudit("party");
        _continuous = true;
        _recordingEnabled = false; // the solo trace assumes one reward and choice stream
        _inCombat = false;
        _partyLaunch = null;
        _partyLobby = new PartyLobby();
        _partyActions = null;
        _mendReceipt = null;
        _lastMendReceipt = null;
        VeteranProfile.Restore();
        FidelityAndSchedulingPatches.ResetLivelockCounter(armed: true);
        MessageTypes.Initialize();
        ActionTypes.Initialize();
        CombatManager.Instance.CombatWon -= PartyCombatWon;
        CombatManager.Instance.CombatWon += PartyCombatWon;
    }

    private void PartyCombatWon(CombatRoom room) => _wonRoom = room;

    private void PrepareClientLobby(NetClientGameService client, string? character)
    {
        var listener = _partyLobby!;
        client.RegisterMessageHandler<InitialGameInfoMessage>((message, _) =>
        {
            if (message.connectionFailureReason != null || message.sessionState != RunSessionState.InLobby)
                throw new InvalidOperationException("The local host did not admit this client.");
            client.SendMessage(new ClientLobbyJoinRequestMessage
            {
                unlockState = VeteranProfile.CreateUnlockState().ToSerializable(),
                maxStandardAscension = AscensionManager.maxAscensionAllowed,
                maxBlitzAscension = AscensionManager.maxAscensionAllowedBlitz
            });
        });
        client.RegisterMessageHandler<ClientLobbyJoinResponseMessage>((message, _) =>
        {
            var lobby = listener.Lobby = message.gameMode == GameMode.Daily
                ? new StartRunLobby(message.gameMode, false, client, listener, message.dailyTime!.Value, -1)
                : new StartRunLobby(message.gameMode, message.isCustom, client, listener, -1);
            lobby.InitializeFromMessage(message);
            if (lobby.GameMode == GameMode.Daily) listener.SetUpDaily();
            else lobby.SetLocalCharacter(ResolveCharacter(character!));
            lobby.SetReady(true);
        });
    }

    private abstract record PartyConfig(int Count);
    private sealed record DailyParty(DateTimeOffset Day, int PlayerCount) : PartyConfig(PlayerCount);
    private sealed record SeededParty(GameMode Mode, int Ascension, string Seed, CharacterModel[] Roster,
        IReadOnlyList<ModifierModel>? Modifiers) : PartyConfig(Roster.Length);

    private static PartyConfig ParseParty(JsonObject req)
    {
        GameMode mode = RequestedMode(req);
        var unlocks = VeteranProfile.CreateUnlockState();
        bool custom = ValidateMode(req, mode, unlocks);
        if (mode == GameMode.Daily)
        {
            if (req.Any(p => p.Key is not ("cmd" or "id" or "game_mode" or "daily_date" or "player_count")) ||
                req["player_count"]?.GetValue<int>() is not int count || count is < 2 or > 4)
                throw new ArgumentException("Daily requires only daily_date and player_count (2–4).");
            return new DailyParty(DailyDate(req), count);
        }
        if (req.Any(p => p.Key is not ("cmd" or "id" or "characters" or "seed" or "game_mode" or "ascension" or "is_custom" or "modifiers")) ||
            req["game_mode"] == null || req["ascension"] == null ||
            req["characters"] is not JsonArray { Count: >= 2 and <= 4 } characters ||
            req["seed"]?.GetValue<string>() is not { } seed || string.IsNullOrWhiteSpace(seed) ||
            (req.ContainsKey("is_custom") && !custom) || (custom && req["modifiers"] is not JsonArray))
            throw new ArgumentException("Expected game_mode, ascension, seed, two to four characters and, for custom games, is_custom:true and a modifiers array.");
        int ascension = RequestedAscension(req, mode);
        var roster = new CharacterModel[characters.Count];
        for (int i = 0; i < roster.Length; i++)
        {
            string id = characters[i]?.GetValue<string>() ?? throw new ArgumentException("Missing character.");
            var character = ResolveCharacter(id);
            if (character.Id.Entry != id || !unlocks.Characters.Contains(character))
                throw new ArgumentException($"Expected an unlocked uppercase character ID, got '{id}'.");
            roster[i] = character;
        }
        return new SeededParty(mode, ascension, seed, roster, custom ? CustomModifiers(req) : null);
    }

    private void StartParty(PartyConfig config)
    {
        TeardownCurrentRun();
        _events.Clear();
        PreparePartyEngine();
        var service = new NetHostGameService(PeerVersionInfo.LocalDefault());
        var host = _partyHost = new PartyHost(service);
        if (service.StartTestHost(host, config.Count - 1).GetAwaiter().GetResult() is { } failure)
            throw new InvalidOperationException($"Failed to start test host: {failure}.");
        var listener = _partyLobby!;
        var seeded = config as SeededParty;
        var lobby = listener.Lobby = config is DailyParty daily
            ? new StartRunLobby(GameMode.Daily, false, service, listener,
                new TimeServerResult { serverTime = daily.Day, localReceivedTime = DateTimeOffset.UtcNow }, config.Count)
            : new StartRunLobby(seeded!.Modifiers == null ? seeded.Mode : GameMode.Standard,
                seeded.Modifiers != null, service, listener, config.Count);
        lobby.AddLocalHostPlayer(VeteranProfile.CreateUnlockState(), AscensionManager.maxAscensionAllowed,
            AscensionManager.maxAscensionAllowedBlitz);
        if (seeded == null) listener.SetUpDaily();
        else lobby.SetLocalCharacter(seeded.Roster[0]);
        // Complete engine startup before the handshake timers. Admit one seat
        // at a time so the previous character change precedes the next join.
        foreach (PartyPeer peer in host.Peers)
            peer.Exchange(new JsonObject { ["character"] = seeded?.Roster[(int)peer.Id - 1].Id.Entry });
        foreach (PartyPeer peer in host.Peers)
        {
            service.OnPeerConnected(peer.Id);
            while (peer.Outbox.Count != 0) host.Exchange(peer, new JsonObject());
            if (!lobby.Players.Any(p => p.id == peer.Id && p.isReady))
                throw new InvalidOperationException($"Seat {peer.Id} failed to join the lobby.");
        }
        if (seeded != null)
        {
            if (lobby.GameMode != seeded.Mode) lobby.SetGameMode(seeded.Mode);
            lobby.SyncAscensionChange(seeded.Ascension);
            lobby.SetSeed(seeded.Seed);
            if (seeded.Modifiers != null) lobby.SetModifiers(seeded.Modifiers);
        }
        lobby.SetReady(true);
    }

    private async Task LaunchParty(RunState run)
    {
        var lobby = _partyLobby!.Lobby!;
        lobby.CleanUp(disconnectSession: false);
        var manager = RunManager.Instance;
        _runState = run;
        _player = run.GetPlayer(lobby.NetService.NetId) ?? throw new InvalidOperationException("Missing local player.");
        manager.SetUpNewMultiplayer(run, lobby, shouldSave: false, dailyTime: lobby.DailyTime?.serverTime);
        SetUpRunSelectors();
        using var loading = new NetLoadingHandle(manager.NetService);
        await manager.FinalizeStartingRelics();
        manager.Launch();
        await manager.EnterAct(0, doTransition: false);
    }

    // A peer cannot synchronously wait on another peer (map entry, remote
    // choices and the two end-turn barriers). Drain runnable callbacks only,
    // then give the other engines a chance to receive and respond.
    private JsonObject PartyPulse(bool inspect)
    {
        if (_partyLobby?.State is { } run && _partyLaunch == null) _partyLaunch = LaunchParty(run);
        var ctx = HeadlessBootstrap.SyncCtx;
        ctx.Pump();
        _audit!.ThrowIfFaulted();
        if (_partyLaunch is { IsCompleted: true }) _partyLaunch.GetAwaiter().GetResult();
        if (_wonRoom is { } won)
        {
            _wonRoom = null;
            _suspendedOperations.Add(won.Encounter.ShouldGiveRewards ? won.OfferRoomEndRewards()
                : RunManager.Instance.ProceedFromTerminalRewardsScreenAsync());
            ctx.Pump();
        }
        DrainCompletedOperations();
        var manager = RunManager.Instance;
        var combat = CombatManager.Instance;
        bool busy = _partyLaunch is not { IsCompletedSuccessfully: true } || ctx.QueueCount != 0 ||
            _suspendedOperations.Count != 0 || manager.IsChangingRooms || manager.ActionExecutor.IsRunning ||
            !manager.ActionQueueSet.IsEmpty || combat.IsStarting || combat.EndingPlayerTurnPhaseOne || combat.EndingPlayerTurnPhaseTwo ||
            (combat.IsInProgress && (combat.IsOverOrEnding || combat.DebugOnlyGetState()?.CurrentSide != CombatSide.Player)) ||
            (GetMember(manager.EventSynchronizer, "_pendingOptionTasks") is List<Task> tasks && tasks.Any(t => !t.IsCompleted));
        var result = new JsonObject { ["busy"] = busy, ["input"] = WaitingForRunInput };
        if (inspect && _runState != null)
        {
            if (_runState.CurrentRoom is TreasureRoom chest && !ReferenceEquals(chest, _roomPanel?.Room))
                _roomPanel = new PartyTreasure(chest, _player!, this);
            else RefreshRunRooms();
            // The official TestMode disables automatic checksum broadcasts. Use
            // the same non-mutating projection at the decision boundary instead.
            if (combat.IsInProgress)
                result["checksum"] = manager.ChecksumTracker.GenerateChecksum(NetFullCombatState.FromRun(_runState, null));
            result["won"] = manager.HasRunEnded && manager.History is { Win: true, WasAbandoned: false };
            if (_mendReceipt != null) result["mend"] = _mendReceipt.DeepClone();
            result["settings"] = PartySettings(_runState);
            result["view"] = PartySeatView();
            result["actions"] = PartyLocalActions();
            result["health"] = _audit.CaptureHealth();
        }
        return result;
    }

    private JsonObject PartyBarrier(JsonObject? action)
    {
        var host = _partyHost!;
        int? actor = action?["seat"]?.GetValue<int>();
        if (actor == 0) ExecutePartyAction(action!);
        bool inspect = false;
        var frames = new JsonObject[host.Peers.Count + 1];
        var timer = Stopwatch.StartNew();
        while (timer.Elapsed < PeerTimeout)
        {
            long sent = host.PacketsSent, received = host.PacketsReceived;
            foreach (PartyPeer peer in host.Peers)
            {
                int seat = (int)peer.Id - 1;
                var request = new JsonObject { ["inspect"] = inspect };
                if (seat == actor) request["action"] = action;
                frames[seat] = host.Exchange(peer, request);
            }
            actor = null;
            frames[0] = PartyPulse(inspect);
            bool quiet = sent == host.PacketsSent && received == host.PacketsReceived && host.Peers.All(p => p.Outbox.Count == 0);
            bool settled = quiet && (frames.All(f => !f["busy"]!.GetValue<bool>()) || frames.Any(f => f["input"]!.GetValue<bool>()));
            if (settled && inspect)
            {
                if (action != null)
                    _lastMendReceipt = action["option"]?.GetValue<string>() == "MEND"
                        ? frames[action["seat"]!.GetValue<int>()]["mend"]!.AsObject() : null;
                return PartyResponse(frames);
            }
            inspect = settled;
            if (quiet && !settled)
            {
                if (_partyLaunch == null) throw new InvalidOperationException("The native party lobby did not start.");
                Thread.Sleep(1);
            }
        }
        throw RunTimeout("Party engines did not reach a synchronized decision.");
    }

    internal JsonObject PartyCommand(string command, JsonObject req)
    {
        if (command != "party_reset" && !HasParty) throw new InvalidOperationException("Call party_reset first.");
        var config = command == "party_reset" ? ParseParty(req) : null;
        if (command == "party_step") ValidatePartyAction(req);
        if (command == "party_observe" && req.Any(p => p.Key is not ("cmd" or "id")))
            throw new ArgumentException("party_observe takes no arguments.");
        try
        {
            if (config != null) StartParty(config);
            return PartyBarrier(command == "party_step" ? req : null);
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            // No more decisions are valid on a partially advanced replica.
            _partyHost?.Service.Disconnect(NetError.Quit, now: true);
            _partyHost = null;
            CombatManager.Instance.CombatWon -= PartyCombatWon;
            TeardownCurrentRun();
            throw;
        }
    }
}
