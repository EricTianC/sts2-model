using System.Diagnostics;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Entities.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer;
using MegaCrit.Sts2.Core.Multiplayer.Transport;
using MegaCrit.Sts2.Core.Platform;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.TestSupport;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // RunManager, CombatManager and LocalContext are process singletons. Each seat
    // therefore owns a real engine. Only the transport is local: neither ENet nor
    // Steam is started, and the public worker accepts decisions, never packets.
    private const string PeerVariable = "STS2_HEADLESS_PARTY_PEER";
    private static readonly TimeSpan PeerTimeout = TimeSpan.FromSeconds(15);

    // PacketWriter reuses its buffer. Capture only the bytes handed to the
    // transport, including the engine's message ID and original sender ID.
    private static JsonArray Packet(byte[] bytes, int length, NetTransferMode mode, int channel) =>
        new((int)mode, channel, Convert.ToBase64String(bytes, 0, length));

    private static void Deliver(INetHandler target, ulong from, JsonArray packets)
    {
        foreach (JsonNode? packet in packets)
            target.OnPacketReceived(from, Convert.FromBase64String(packet![2]!.GetValue<string>()),
                (NetTransferMode)packet[0]!.GetValue<int>(), packet[1]!.GetValue<int>());
    }

    private sealed class PartyPeer(ulong id) : IDisposable
    {
        internal readonly ulong Id = id;
        internal JsonArray Outbox = new();
        private readonly Process _child = Start(id);

        private static Process Start(ulong id)
        {
            string executable = Environment.ProcessPath ?? throw new InvalidOperationException("Missing worker executable.");
            var info = new ProcessStartInfo(executable)
            {
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true
            };
            if (Path.GetFileNameWithoutExtension(executable) == "dotnet")
                info.ArgumentList.Add(typeof(Program).Assembly.Location);
            info.ArgumentList.Add("--data-dir");
            info.ArgumentList.Add(Path.GetDirectoryName(typeof(RunManager).Assembly.Location)!);
            info.ArgumentList.Add("--worker");
            info.Environment[PeerVariable] = id.ToString(System.Globalization.CultureInfo.InvariantCulture);
            return Process.Start(info) ?? throw new InvalidOperationException("Could not start a local party peer.");
        }

        internal JsonObject Exchange(JsonObject request)
        {
            request["packets"] = Outbox;
            Outbox = new JsonArray();
            TimeSpan timeout = request.ContainsKey("character") ? TimeSpan.FromSeconds(30) : PeerTimeout;
            _child.StandardInput.WriteLineAsync(request.ToJsonString()).WaitAsync(timeout).GetAwaiter().GetResult();
            string line = _child.StandardOutput.ReadLineAsync().WaitAsync(timeout).GetAwaiter().GetResult()
                ?? throw new EndOfStreamException($"Party peer {Id} disconnected.");
            JsonObject reply = JsonNode.Parse(line)!.AsObject();
            if (reply["error"] != null) throw new InvalidOperationException($"Party peer {Id}: {reply["error"]}");
            return reply;
        }

        public void Dispose()
        {
            using (_child)
            {
                _child.StandardInput.Close();
                if (!_child.WaitForExit(1500))
                {
                    _child.Kill();
                    _child.WaitForExit(1500);
                }
            }
        }
    }

    private sealed class PartyHost(NetHostGameService service) : AbstractTestNetHost(service)
    {
        internal readonly List<PartyPeer> Peers = new();
        internal readonly NetHostGameService Service = service;
        private bool _closed;
        internal long PacketsReceived;
        internal long PacketsSent;
        internal JsonObject Exchange(PartyPeer peer, JsonObject request)
        {
            var frame = peer.Exchange(request);
            JsonArray packets = frame["packets"]!.AsArray();
            PacketsReceived += packets.Count;
            Deliver(Service, peer.Id, packets);
            return frame;
        }
        public override ulong NetId => 1;
        public override bool IsConnected => Peers.Count != 0;
        public override IEnumerable<ulong> ConnectedPeerIds => Peers.Select(p => p.Id);
        public override string? GetRawLobbyIdentifier() => null;
        public override void SetHostIsClosed(bool isClosed) => _closed = isClosed;
        public override Task<NetErrorInfo?> StartHost(int maxClients)
        {
            if (_closed || IsConnected || maxClients is < 1 or > 3) throw new InvalidOperationException("Invalid local party size.");
            for (int i = 0; i < maxClients; i++) Peers.Add(new PartyPeer((ulong)i + 2));
            return Task.FromResult<NetErrorInfo?>(null);
        }
        public override void SendMessageToClient(ulong peerId, byte[] bytes, int length, NetTransferMode mode, int channel = 0)
        {
            Peers[checked((int)peerId - 2)].Outbox.Add(Packet(bytes, length, mode, channel));
            PacketsSent++;
        }
        public override void SendMessageToAll(byte[] bytes, int length, NetTransferMode mode, int channel = 0)
        {
            foreach (var peer in Peers) SendMessageToClient(peer.Id, bytes, length, mode, channel);
        }
        public override void DisconnectClient(ulong peerId, NetError reason, bool now = false, string? debugReason = null) =>
            throw new InvalidOperationException($"Peer {peerId} disconnected: {reason} {debugReason}");
        public override void StopHost(NetError reason, bool now = false)
        {
            _closed = true;
            foreach (var peer in Peers) peer.Dispose();
            Peers.Clear();
        }
        // Transport is driven by the decision barrier rather than a frame clock.
        public override void Update() => HeadlessBootstrap.SyncCtx.Pump();
    }

    private sealed class PartyClient(NetClientGameService service, ulong id) : NetClient(service)
    {
        internal JsonArray Outbox = new();
        private bool _connected = true;
        public override bool IsConnected => _connected;
        public override ulong NetId => id;
        public override ulong HostNetId => 1;
        public override string? GetRawLobbyIdentifier() => null;
        public override void SendMessageToHost(byte[] bytes, int length, NetTransferMode mode, int channel = 0) =>
            Outbox.Add(Packet(bytes, length, mode, channel));
        public override void DisconnectFromHost(NetError reason, bool now = false)
        {
            _connected = false;
            if (reason != NetError.Quit) throw new InvalidOperationException($"Host disconnected: {reason}.");
        }
        public override void Update() => HeadlessBootstrap.SyncCtx.Pump();
    }

    internal bool RunPartyPeer(TextWriter output)
    {
        if (Environment.GetEnvironmentVariable(PeerVariable) is not { } value) return false;
        if (!ulong.TryParse(value, out ulong id) || id is < 2 or > 4 || !Console.IsInputRedirected || !Console.IsOutputRedirected)
            throw new InvalidOperationException("Invalid local party pipe.");
        try
        {
            PreparePartyEngine();
            var service = new NetClientGameService(PeerVersionInfo.LocalDefault());
            var client = new PartyClient(service, id);
            service.Initialize(client, PlatformType.None);
            while (Console.In.ReadLine() is { } line)
            {
                var req = JsonNode.Parse(line)!.AsObject();
                if (req.TryGetPropertyValue("character", out var character))
                    PrepareClientLobby(service, character?.GetValue<string>());
                // Start the native ten-second handshake timer with the first
                // host packet, not while the other processes are booting.
                var packets = req["packets"]!.AsArray();
                if (!service.IsConnected && packets.Count != 0) service.OnConnectedToHost();
                Deliver(service, client.HostNetId, packets);
                if (req["action"] is JsonObject action) ExecutePartyAction(action);
                var result = PartyPulse(req["inspect"]?.GetValue<bool>() == true);
                result["packets"] = client.Outbox;
                client.Outbox = new JsonArray();
                output.WriteLine(result.ToJsonString());
                output.Flush();
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);
            output.WriteLine(new JsonObject { ["error"] = ex.Message }.ToJsonString());
            output.Flush();
        }
        return true;
    }
}
