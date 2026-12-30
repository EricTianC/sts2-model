using System.Text.Json;
using System.Text.Json.Nodes;

namespace Sts2HeadlessOracle;

internal static class Program
{
    public static int Main(string[] args)
    {
        // Preserve pristine stdout for structured JSON / JSON-lines protocol output;
        // send sts2.dll diagnostic logging cleanly to stderr.
        TextWriter protocolOut = Console.Out;
        Console.SetOut(Console.Error);

        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            Console.Error.WriteLine($"[FATAL] Unhandled: {e.ExceptionObject}");
        TaskScheduler.UnobservedTaskException += RunHealth.OnUnobservedTaskException;

        string? dataDir = null;
        var rest = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--data-dir" && i + 1 < args.Length)
                dataDir = args[++i];
            else
                rest.Add(args[i]);
        }

        HeadlessBootstrap.InstallAssemblyResolver(dataDir);
        return RunAfterResolver(dataDir, rest, protocolOut);
    }

    // Separate method so JIT does not resolve sts2.dll types until the AssemblyLoadContext resolver is installed.
    private static int RunAfterResolver(string? dataDir, List<string> args, TextWriter protocolOut)
    {
        if (args.Count >= 1 && args[0] == "--info")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            protocolOut.WriteLine(HeadlessBootstrap.CaptureIdentity().ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            protocolOut.Flush();
            return 0;
        }

        if (args.Count >= 1 && args[0] == "--probe-micro")
        {
            string? exportPath = null;
            string? provPath = null;
            var tsvPaths = new List<string>();
            for (int i = 1; i < args.Count; i++)
            {
                if (args[i] == "--export-verified" && i + 1 < args.Count)
                    exportPath = args[++i];
                else if (args[i] == "--provenance" && i + 1 < args.Count)
                    provPath = args[++i];
                else
                    tsvPaths.Add(args[i]);
            }
            HeadlessBootstrap.EnsureInitialized(dataDir, MicroProbe.ProbeModelTypes);
            IEnumerable<string> paths = tsvPaths.Count > 0
                ? tsvPaths
                : new[] { "Sts2Tests/Data/core.tsv", "Sts2Tests/Data/combat.tsv" };
            JsonObject report = MicroProbe.ProbeTsvFiles(paths, exportPath, provPath);
            protocolOut.WriteLine(report.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            protocolOut.Flush();
            if (exportPath != null)
                return 0;
            return report["total_mismatched"]!.GetValue<int>() == 0 ? 0 : 1;
        }

        if (args.Count == 1 && args[0] == "--probe-ungranted-powers")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            protocolOut.WriteLine(MicroProbe.ProbeUngrantedPowers().ToJsonString());
            protocolOut.Flush();
            return 0;
        }

        if (args.Count == 1 && args[0] == "--probe-passives")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            using var session = new HeadlessSession();
            protocolOut.WriteLine(session.ProbePassives());
            protocolOut.Flush();
            return 0;
        }

        if (args.Count == 1 && args[0] == "--probe-run-relics")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            using var session = new HeadlessSession();
            protocolOut.WriteLine(session.ProbeRunRelics());
            protocolOut.Flush();
            return 0;
        }

        if (args.Count == 1 && args[0] == "--self-check-health")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            protocolOut.WriteLine(RunHealthSelfCheck.Run().ToJsonString());
            protocolOut.Flush();
            return 0;
        }

        if (args.Count >= 1 && args[0] == "--worker")
        {
            HeadlessBootstrap.EnsureInitialized(dataDir);
            return RunWorkerLoop(protocolOut);
        }

        Console.Error.WriteLine("Usage: Sts2HeadlessOracle [--data-dir <dir>] (--info | --probe-micro [tsv...] | --probe-run-relics | --probe-ungranted-powers | --probe-passives | --self-check-health | --worker)");
        return 2;
    }

    private static int RunWorkerLoop(TextWriter protocolOut)
    {
        var jsonOpts = new JsonSerializerOptions
        {
            WriteIndented = false,
            Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
        };
        using var session = new HeadlessSession();
        if (session.RunPartyPeer(protocolOut)) return 0;

        string? line;
        while ((line = Console.In.ReadLine()) != null)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            JsonObject response;
            string? reqId = null;
            try
            {
                JsonObject req = JsonNode.Parse(line)?.AsObject()
                    ?? throw new ArgumentException("Request must be a JSON object.");
                reqId = req["id"]?.GetValue<string>();
                string cmd = req["cmd"]?.GetValue<string>()
                    ?? throw new ArgumentException("Request missing 'cmd'.");

                if (session.HasParty && cmd is "reset" or "step" or "observe" or "legal_actions" or "export_trace" or "invoke_probe")
                    throw new InvalidOperationException("Use party_step, party_observe or party_reset in a party worker.");
                switch (cmd)
                {
                    case "describe_capabilities":
                        var capabilities = HeadlessSession.DescribeCapabilities();
                        capabilities["multiplayer_supported"] = true;
                        foreach (string command in new[] { "party_reset", "party_step", "party_observe" })
                            capabilities["commands"]!.AsArray().Add(command);
                        response = new JsonObject { ["ok"] = true, ["capabilities"] = capabilities };
                        break;
                    case "party_reset":
                    case "party_step":
                    case "party_observe":
                        response = session.PartyCommand(cmd, req);
                        break;
                    case "reset":
                        response = session.Reset(req);
                        break;
                    case "observe":
                        response = new JsonObject
                        {
                            ["ok"] = true,
                            ["observation"] = session.Observe()
                        };
                        break;
                    case "legal_actions":
                        response = new JsonObject
                        {
                            ["ok"] = true,
                            ["legal_actions"] = session.LegalActions()
                        };
                        break;
                    case "step":
                        response = session.Step(req);
                        break;
                    case "export_trace":
                        response = session.ExportTrace(req);
                        break;
                    case "invoke_probe":
                    {
                        string input = req["input"]?.GetValue<string>()
                            ?? throw new ArgumentException("invoke_probe requires 'input'.");
                        var (status, actual) = MicroProbe.EvalMicroLine(input);
                        response = new JsonObject
                        {
                            ["ok"] = true,
                            ["status"] = status,
                            ["actual"] = actual
                        };
                        break;
                    }
                    case "close":
                        response = new JsonObject { ["ok"] = true, ["closed"] = true };
                        if (reqId != null) response["id"] = reqId;
                        protocolOut.WriteLine(response.ToJsonString(jsonOpts));
                        protocolOut.Flush();
                        return 0;
                    default:
                        throw new ArgumentException($"Unknown command '{cmd}'.");
                }
            }
            catch (Exception ex)
            {
                response = new JsonObject
                {
                    ["ok"] = false,
                    ["error_type"] = ex.GetType().Name,
                    ["error"] = ex.Message
                };
            }

            if (reqId != null) response["id"] = reqId;
            protocolOut.WriteLine(response.ToJsonString(jsonOpts));
            protocolOut.Flush();
        }

        return 0;
    }
}
