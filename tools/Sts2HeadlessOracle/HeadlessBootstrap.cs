using System.Globalization;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.Loader;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Localization;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Exceptions;
using MegaCrit.Sts2.Core.Multiplayer.Serialization;
using MegaCrit.Sts2.Core.Platform;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.TestSupport;
using Sts2StateRecorder;

namespace Sts2HeadlessOracle;

internal sealed class SingleThreadPumpContext : SynchronizationContext
{
    private readonly Queue<(SendOrPostCallback Callback, object? State)> _queue = new();
    private readonly object _lock = new();
    internal int EngineThreadId { get; private set; } = Environment.CurrentManagedThreadId;

    internal bool OnEngineThread => Environment.CurrentManagedThreadId == EngineThreadId;
    internal int QueueCount { get { lock (_lock) return _queue.Count; } }

    internal void BindToCurrentThread() => EngineThreadId = Environment.CurrentManagedThreadId;

    public override void Post(SendOrPostCallback d, object? state)
    {
        lock (_lock)
            _queue.Enqueue((d, state));
    }

    public override void Send(SendOrPostCallback d, object? state)
    {
        if (OnEngineThread)
        {
            d(state);
            return;
        }
        using var mre = new ManualResetEventSlim(false);
        Exception? captured = null;
        Post(_ =>
        {
            try { d(state); }
            catch (Exception ex) { captured = ex; }
            finally { mre.Set(); }
        }, null);
        mre.Wait();
        if (captured != null) throw new TargetInvocationException(captured);
    }

    internal int Pump(int maxContinuations = 1_000_000)
    {
        int ran = 0;
        while (ran < maxContinuations)
        {
            (SendOrPostCallback Callback, object? State) item;
            lock (_lock)
            {
                if (_queue.Count == 0) break;
                item = _queue.Dequeue();
            }
            item.Callback(item.State);
            ran++;
        }
        return ran;
    }
}

internal static class HeadlessBootstrap
{
    private static bool _resolverInstalled;
    private static bool _initialized;
    private static string? _dataDir;
    private static long[]? _bootNativeCounters;

    internal static readonly SingleThreadPumpContext SyncCtx = new();

    internal static string ResolveDataDir(string? explicitDir = null)
    {
        if (!string.IsNullOrWhiteSpace(explicitDir))
        {
            string full = Path.GetFullPath(explicitDir.Trim());
            if (File.Exists(Path.Combine(full, "sts2.dll")))
                return full;
            throw new DirectoryNotFoundException($"sts2.dll not found in explicit directory: {full}");
        }

        string? env = Environment.GetEnvironmentVariable("STS2_DATA_DIR");
        if (!string.IsNullOrWhiteSpace(env))
        {
            string full = Path.GetFullPath(env.Trim());
            if (File.Exists(Path.Combine(full, "sts2.dll")))
                return full;
        }

        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string[] candidates =
        {
            Path.Combine(home, ".local/share/Steam/steamapps/common/Slay the Spire 2/data_sts2_linuxbsd_x86_64"),
            Path.Combine(home, ".steam/steam/steamapps/common/Slay the Spire 2/data_sts2_linuxbsd_x86_64"),
            Path.Combine(home, "Library/Application Support/Steam/steamapps/common/Slay the Spire 2/SlayTheSpire2.app/Contents/Resources/data_sts2_macos_arm64"),
            Path.Combine(home, "Library/Application Support/Steam/steamapps/common/Slay the Spire 2/SlayTheSpire2.app/Contents/Resources/data_sts2_macos_x86_64"),
            @"C:\Program Files (x86)\Steam\steamapps\common\Slay the Spire 2\data_sts2_windows_x86_64"
        };

        foreach (string c in candidates)
        {
            if (File.Exists(Path.Combine(c, "sts2.dll")))
                return Path.GetFullPath(c);
        }

        throw new DirectoryNotFoundException("Could not locate sts2.dll. Set STS2_DATA_DIR.");
    }

    internal static void InstallAssemblyResolver(string? explicitDataDir = null)
    {
        if (_resolverInstalled) return;
        _dataDir = ResolveDataDir(explicitDataDir);
        _resolverInstalled = true;

        AssemblyLoadContext.Default.Resolving += (ctx, name) =>
        {
            if (_dataDir != null)
            {
                string candidate = Path.Combine(_dataDir, name.Name + ".dll");
                if (File.Exists(candidate))
                    return ctx.LoadFromAssemblyPath(candidate);
            }
            return null;
        };
    }

    internal static void EnsureInitialized(string? explicitDataDir = null, Type[]? extraModels = null)
    {
        InstallAssemblyResolver(explicitDataDir);
        if (_initialized)
        {
            if (extraModels != null) InjectModels(extraModels);
            return;
        }
        _initialized = true;

        SyncCtx.BindToCurrentThread();
        SynchronizationContext.SetSynchronizationContext(SyncCtx);

        // 1. Neutralize native GodotSharp table and static API leaves before touching sts2.dll types.
        NullGodot.Install();
        GodotApiStubs.Install();
        FidelityAndSchedulingPatches.InstallEarly(_dataDir!);

        // 2. Activate official TestMode (rule-diverging TestMode gates are restored below via Fidelity transpilers).
        TestMode.IsOn = true;
        PatchLedger.Note("test-mode", "MegaCrit.Sts2.Core.TestSupport.TestMode::IsOn", "game-api",
            PatchCategory.Plumbing, "Enable official TestMode to skip UI/VFX scene nodes; rule-affecting TestMode branches restored by Fidelity transpilers.");

        // 3. Install bounded in-memory ISaveStore (replaces unbounded MockGodotFileIo).
        SaveManager.MockInstanceForTesting(new SaveManager(new HostSaveStore(), forceSynchronous: true));
        PatchLedger.Note("save-store-in-memory", "MegaCrit.Sts2.Core.Saves.SaveManager::MockInstanceForTesting", "game-api",
            PatchCategory.Plumbing, "Bounded in-memory HostSaveStore replacing unbounded MockGodotFileIo.");

        ModManager.Initialize(new ModManagerFileIo(), null, null).GetAwaiter().GetResult();
        SyncCtx.Pump();
        AssemblyInfo.Init();

        try { _ = PlatformUtil.PrimaryPlatform; } catch { }
        try { SaveManager.Instance.InitProfileId(0); } catch { }
        try { SaveManager.Instance.InitPrefsDataForTest(); } catch { }

        // 4. Install minimal LocManager & all Fidelity / Scheduling / NetworkGuard / UI-leaf patches.
        InitMinimalLocManager();
        FidelityAndSchedulingPatches.InstallAll();

        // 5. Inject vanilla models (+ optional MicroProbe synthetic models).
        foreach (Type t in AbstractModelSubtypes.All)
        {
            try { ModelDb.Inject(t); }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[WARN] ModelDb.Inject({t.Name}): {ex.GetType().Name}: {ex.Message}");
            }
        }
        if (extraModels != null) InjectModels(extraModels);

        SaveManager.Instance.InitProgressData();
        ModelIdSerializationCache.Init();

        // 6. Build and verify pinned veteran full-unlock profile.
        VeteranProfile.Install();

        // 7. Enforce zero Behaviour patches invariant.
        int behaviourCount = PatchLedger.Entries.Count(e => e.Category == PatchCategory.Behaviour);
        if (behaviourCount != 0)
            throw new InvalidOperationException($"HeadlessOracle invariant violated: {behaviourCount} Behaviour patches registered.");

        _bootNativeCounters = NullGodot.SnapshotCounters();
    }

    private static void InjectModels(Type[] models)
    {
        foreach (Type t in models)
        {
            try { ModelDb.Inject(t); }
            catch (DuplicateModelException) { }
        }
    }

    private static void InitMinimalLocManager()
    {
        PropertyInfo? instProp = typeof(LocManager).GetProperty("Instance", BindingFlags.Static | BindingFlags.Public);
        object inst = RuntimeHelpers.GetUninitializedObject(typeof(LocManager));
        instProp?.SetValue(null, inst);

        var tables = new Dictionary<string, LocTable>();
        typeof(LocManager).GetField("_tables", BindingFlags.Instance | BindingFlags.NonPublic)?.SetValue(inst, tables);
        typeof(LocManager).GetField("_engTables", BindingFlags.Instance | BindingFlags.NonPublic)?.SetValue(inst, tables);
        try { typeof(LocManager).GetProperty("Language")?.SetValue(inst, "eng"); } catch { }
        try { typeof(LocManager).GetProperty("CultureInfo")?.SetValue(inst, CultureInfo.InvariantCulture); } catch { }

        PatchLedger.Prefix("loc-manager-get-table",
            typeof(LocManager).GetMethod("GetTable", BindingFlags.Instance | BindingFlags.Public, null, new[] { typeof(string) }, null),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.GetTablePrefix)),
            PatchCategory.Plumbing,
            "Provide stub LocTable for headless localization lookups (text never affects gameplay rules).");

        PatchLedger.Prefix("loc-string-get-formatted-text",
            typeof(LocString).GetMethod("GetFormattedText", BindingFlags.Instance | BindingFlags.Public, null, Type.EmptyTypes, null),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.GetFormattedTextPrefix)),
            PatchCategory.Plumbing,
            "Return entry key for LocString.GetFormattedText headlessly.");

        PatchLedger.Prefix("loc-table-get-raw-text",
            typeof(LocTable).GetMethod("GetRawText", BindingFlags.Instance | BindingFlags.Public, null, new[] { typeof(string) }, null),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.GetRawTextPrefix)),
            PatchCategory.Plumbing,
            "Return entry key for LocTable.GetRawText headlessly.");

        PatchLedger.Prefix("loc-table-get-loc-string",
            typeof(LocTable).GetMethod("GetLocString", BindingFlags.Instance | BindingFlags.Public),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.GetLocStringPrefix)),
            PatchCategory.Plumbing,
            "Return synthetic LocString for LocTable.GetLocString headlessly.");

        PatchLedger.Prefix("loc-table-has-entry",
            typeof(LocTable).GetMethod("HasEntry", BindingFlags.Instance | BindingFlags.Public),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.TruePrefix)),
            PatchCategory.Plumbing,
            "LocTable.HasEntry returns true headlessly.");

        PatchLedger.Prefix("loc-table-is-local-key",
            typeof(LocTable).GetMethod("IsLocalKey", BindingFlags.Instance | BindingFlags.Public),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.TruePrefix)),
            PatchCategory.Plumbing,
            "LocTable.IsLocalKey returns true headlessly.");

        PatchLedger.Prefix("loc-string-exists",
            typeof(LocString).GetMethod("Exists", BindingFlags.Static | BindingFlags.Public),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.TruePrefix)),
            PatchCategory.Plumbing,
            "LocString.Exists returns true headlessly.");

        PatchLedger.Prefix("loc-table-get-loc-strings-with-prefix",
            typeof(LocTable).GetMethod("GetLocStringsWithPrefix", BindingFlags.Instance | BindingFlags.Public),
            PatchLedger.M(typeof(LocPatches), nameof(LocPatches.EmptyLocListPrefix)),
            PatchCategory.Plumbing,
            "LocTable.GetLocStringsWithPrefix returns empty list headlessly.");
    }

    internal static JsonObject CaptureIdentity()
    {
        Assembly game = typeof(CombatManager).Assembly;
        string dllPath = game.Location;
        string mvid = game.ManifestModule.ModuleVersionId.ToString("D");
        string sha256;
        using (FileStream fs = File.OpenRead(dllPath))
            sha256 = Convert.ToHexStringLower(SHA256.HashData(fs));

        string? version = null;
        string? commit = null;
        uint? mainHash = null;
        string releasePath = Path.Combine(Path.GetDirectoryName(dllPath)!, "..", "release_info.json");
        if (File.Exists(releasePath))
        {
            using FileStream rs = File.OpenRead(releasePath);
            using JsonDocument doc = JsonDocument.Parse(rs);
            var root = doc.RootElement;
            if (root.TryGetProperty("version", out var v) && v.ValueKind == JsonValueKind.String) version = v.GetString();
            if (root.TryGetProperty("commit", out var c) && c.ValueKind == JsonValueKind.String) commit = c.GetString();
            if (root.TryGetProperty("main_assembly_hash", out var h) && h.TryGetUInt32(out uint val)) mainHash = val;
        }

        var appliedArr = new JsonArray();
        foreach (PatchEntry e in PatchLedger.Entries.OrderBy(x => x.Id, StringComparer.Ordinal))
            appliedArr.Add(e.Id);
        var failedArr = new JsonArray();
        foreach (string f in PatchLedger.Failed) failedArr.Add(f);

        var nativeDeltaObj = new JsonObject();
        foreach (var kv in NullGodot.Delta(_bootNativeCounters))
            nativeDeltaObj[kv.Key] = kv.Value;

        return new JsonObject
        {
            ["oracle_kind"] = "headless_native_sts2_dll",
            ["oracle_version"] = "0.2.0-spirehost",
            ["disk_il_patched"] = false,
            ["real_godot_sharp_loaded"] = true,
            ["null_godot_thunk_count"] = NullGodot.EntryCount,
            ["test_mode_is_on"] = TestMode.IsOn,
            ["network_attempts"] = Interlocked.Read(ref FidelityAndSchedulingPatches.NetworkAttempts),
            ["off_thread_continuations"] = Interlocked.Read(ref FidelityAndSchedulingPatches.OffThreadContinuations),
            ["deferred_calls_dropped"] = GodotApiStubs.DeferredCallsDropped,
            ["post_boot_native_godot_calls"] = nativeDeltaObj,
            ["runtime"] = new JsonObject
            {
                ["game_version"] = version,
                ["game_commit"] = commit,
                ["main_assembly_hash"] = mainHash,
                ["assembly_mvid"] = mvid,
                ["assembly_sha256"] = sha256,
                ["dll_path"] = dllPath
            },
            ["schema_health"] = SchemaHealth.Probe(game),
            ["patch_ledger"] = PatchLedger.ToSummaryJson(),
            ["applied_harmony_patches"] = appliedArr,
            ["failed_harmony_patches"] = failedArr
        };
    }

    private static class LocPatches
    {
        private static readonly Dictionary<string, LocTable> StubTables = new();

        public static bool GetTablePrefix(string name, ref LocTable __result)
        {
            if (!StubTables.TryGetValue(name, out LocTable? table))
            {
                table = (LocTable)RuntimeHelpers.GetUninitializedObject(typeof(LocTable));
                typeof(LocTable).GetField("_name", BindingFlags.Instance | BindingFlags.NonPublic)?.SetValue(table, name);
                StubTables[name] = table;
            }
            __result = table;
            return false;
        }

        public static bool GetFormattedTextPrefix(LocString __instance, ref string __result)
        {
            __result = __instance?.LocEntryKey ?? string.Empty;
            return false;
        }

        public static bool GetRawTextPrefix(string key, ref string __result)
        {
            __result = key;
            return false;
        }

        public static bool GetLocStringPrefix(LocTable __instance, string key, ref LocString __result)
        {
            string? table = typeof(LocTable).GetField("_name", BindingFlags.Instance | BindingFlags.NonPublic)?.GetValue(__instance) as string;
            __result = new LocString(table ?? "_unknown", key);
            return false;
        }

        public static bool TruePrefix(ref bool __result) { __result = true; return false; }
        public static bool EmptyLocListPrefix(ref IReadOnlyList<LocString> __result) { __result = Array.Empty<LocString>(); return false; }
    }
}
