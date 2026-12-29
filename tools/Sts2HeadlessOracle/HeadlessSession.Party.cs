using System.Diagnostics;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer.Game;
using MegaCrit.Sts2.Core.Multiplayer.Game.Lobby;
using MegaCrit.Sts2.Core.Multiplayer.Messages.Lobby;
using MegaCrit.Sts2.Core.Multiplayer.Serialization;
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
        public void PlayerConnected(StartRunLobbyPlayer player) => Changes++;
        public void PlayerChanged(StartRunLobbyPlayer player) => Changes++;
        public void AscensionChanged() => Changes++;
        public void SeedChanged() => Changes++;
        public void MaxAscensionChanged() => Changes++;
        public void ModifiersChanged() => throw new NotSupportedException("Party modifiers are not supported.");
        public void GameModeChanged() => throw new InvalidOperationException("Unexpected game mode change.");
        public void RemotePlayerDisconnected(StartRunLobbyPlayer player) => throw new InvalidOperationException($"Lost seat {player.slotId}.");
        public void LocalPlayerDisconnected(NetErrorInfo info) => throw new InvalidOperationException($"Local disconnect: {info}.");

        // StartRunLobby.BeginRunLocally:544–581 supplies the canonical seed and
        // multiplayer acts. NGame.StartNewMultiplayerRun:1172–1183 consumes them.
        public void BeginRun(string seed, List<ActModel> acts, IReadOnlyList<ModifierModel> modifiers)
        {
            var lobby = Lobby!;
            if (lobby.Players.Count is < 2 or > 4 || modifiers.Count != 0 || lobby.IsCustom ||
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

    private void PrepareClientLobby(NetClientGameService client, string character)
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
            var lobby = listener.Lobby = new StartRunLobby(message.gameMode, message.isCustom, client, listener, 4);
            lobby.InitializeFromMessage(message);
            lobby.SetLocalCharacter(ResolveCharacter(character));
            lobby.SetReady(true);
        });
    }

    private sealed record PartyConfig(GameMode Mode, int Ascension, string Seed, CharacterModel[] Roster);

    private static PartyConfig ParseParty(JsonObject req)
    {
        if (req.Any(p => p.Key is not ("cmd" or "id" or "characters" or "seed" or "game_mode" or "ascension")) ||
            req["characters"] is not JsonArray { Count: >= 2 and <= 4 } characters ||
            req["seed"]?.GetValue<string>() is not { } seed || string.IsNullOrWhiteSpace(seed))
            throw new ArgumentException("party_reset requires a seed and two to four characters.");
        GameMode mode = RequestedMode(req);
        if (mode == GameMode.Daily) throw new ArgumentException("Daily derives its roster from the lobby date.");
        int ascension = RequestedAscension(req, mode);
        var roster = characters.Select(c => ResolveCharacter(c?.GetValue<string>() ?? throw new ArgumentException("Missing character."))).ToArray();
        return new PartyConfig(mode, ascension, seed, roster);
    }

    private void StartParty(PartyConfig config)
    {
        var (mode, ascension, seed, roster) = config;
        TeardownCurrentRun();
        _events.Clear();
        PreparePartyEngine();
        var service = new NetHostGameService(PeerVersionInfo.LocalDefault());
        var host = _partyHost = new PartyHost(service);
        if (service.StartTestHost(host, roster.Length - 1).GetAwaiter().GetResult() is { } failure)
            throw new InvalidOperationException($"Failed to start test host: {failure}.");
        var listener = _partyLobby!;
        var lobby = listener.Lobby = new StartRunLobby(mode, false, service, listener, roster.Length);
        lobby.AddLocalHostPlayer(VeteranProfile.CreateUnlockState(), AscensionManager.maxAscensionAllowed,
            AscensionManager.maxAscensionAllowedBlitz);
        lobby.SetLocalCharacter(roster[0]);
        lobby.SyncAscensionChange(ascension);
        lobby.SetSeed(seed);
        // Complete engine startup before starting the host handshake timers. The
        // transport delivers requests in seat order, not process startup order.
        foreach (PartyPeer peer in host.Peers)
            peer.Exchange(new JsonObject { ["character"] = roster[(int)peer.Id - 1].Id.Entry });
        foreach (PartyPeer peer in host.Peers) service.OnPeerConnected(peer.Id);
        lobby.SetReady(true);
    }

    private async Task LaunchParty(RunState run)
    {
        var lobby = _partyLobby!.Lobby!;
        lobby.CleanUp(disconnectSession: false);
        var manager = RunManager.Instance;
        _runState = run;
        _player = run.GetPlayer(lobby.NetService.NetId) ?? throw new InvalidOperationException("Missing local player.");
        manager.SetUpNewMultiplayer(run, lobby, shouldSave: false);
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
                var frame = frames[seat] = peer.Exchange(request);
                JsonArray packets = frame["packets"]!.AsArray();
                host.PacketsReceived += packets.Count;
                Deliver(host.Service, peer.Id, packets);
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
