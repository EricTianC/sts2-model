// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet).
using System.Reflection;
using System.Reflection.Emit;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Commands;

namespace Sts2HeadlessOracle;

internal enum PatchCategory
{
    Plumbing,
    Scheduling,
    Instrumentation,
    Fidelity,
    Behaviour
}

internal sealed record PatchEntry(
    string Id,
    string Target,
    string Kind,
    PatchCategory Category,
    string Reason,
    MethodBase? Original = null,
    MethodInfo? Callback = null);

internal static class PatchLedger
{
    private static readonly Harmony _harmony = new("sts2_ideal.headless_oracle");
    private static bool _sealed;
    private static readonly Dictionary<string, PatchEntry> _entries = new(StringComparer.Ordinal);
    private static readonly List<string> _failed = new();

    internal static IReadOnlyCollection<PatchEntry> Entries => _entries.Values;
    internal static IReadOnlyList<string> Failed => _failed;

    internal static MethodInfo M(Type type, string name, Type[]? parameters = null) =>
        (parameters == null
            ? type.GetMethod(name, BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic)
            : type.GetMethod(name, BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic, null, parameters, null))
        ?? throw new MissingMethodException($"{type.FullName}.{name}");

    internal static void Note(string id, string target, string kind, PatchCategory category, string reason)
    {
        RegisterUnique(new PatchEntry(id, target, kind, category, reason));
    }

    internal static void Prefix(string id, MethodBase? target, MethodInfo prefix, PatchCategory category, string reason) =>
        Install(id, target, prefix, "prefix", category, reason);

    internal static void Postfix(string id, MethodBase? target, MethodInfo postfix, PatchCategory category, string reason) =>
        Install(id, target, postfix, "postfix", category, reason);

    internal static void Transpiler(string id, MethodBase? target, MethodInfo transpiler, PatchCategory category, string reason) =>
        Install(id, target, transpiler, "transpiler", category, reason);

    internal static void Finalizer(string id, MethodBase? target, MethodInfo finalizer, PatchCategory category, string reason) =>
        Install(id, target, finalizer, "finalizer", category, reason);

    private static void Install(string id, MethodBase? target, MethodInfo callback, string kind, PatchCategory category, string reason)
    {
        MethodBase t = RequireTarget(id, target);
        RegisterUnique(new PatchEntry(id, FormatTarget(t), kind, category, reason, t, callback));
        var patch = new HarmonyMethod(callback);
        _harmony.Patch(t,
            prefix: kind == "prefix" ? patch : null,
            postfix: kind == "postfix" ? patch : null,
            transpiler: kind == "transpiler" ? patch : null,
            finalizer: kind == "finalizer" ? patch : null);
    }

    internal static void Observe(MethodBase? target, MethodInfo? prefix = null, MethodInfo? postfix = null)
    {
        MethodBase t = RequireTarget("observer", target);
        if (prefix == null && postfix == null)
            throw new ArgumentException($"Missing observer for {FormatTarget(t)}.");
        if (prefix != null) Register(prefix, "prefix");
        if (postfix != null) Register(postfix, "postfix");

        void Register(MethodInfo callback, string kind)
        {
            // Observers may carry state between the two hooks, but may not skip
            // the original, rewrite its arguments, or replace its return value.
            if (callback.ReturnType != typeof(void) || callback.GetParameters().Any(p =>
                    p.ParameterType.IsByRef && p.Name != "__state"))
                throw new InvalidOperationException($"Not an observer: {FormatTarget(callback)}.");

            // CardSelectCmd.cs:96–105 gives LocalSelector 0..1 even for a
            // mandatory offer. Propagating the UI's canSkip is a fidelity fix.
            bool restoresSkip = kind == "prefix" && t.DeclaringType == typeof(CardSelectCmd)
                && t.Name == nameof(CardSelectCmd.FromChooseACardScreen);
            string id = $"observer-{t.Name}-{t.GetParameters().Length}-{callback.Name}";
            Install(id, t, callback, kind, restoresSkip ? PatchCategory.Fidelity : PatchCategory.Instrumentation,
                restoresSkip ? "Restore the native screen's canSkip constraint on the local selector."
                             : "Record native choice and action evidence without changing the result.");
        }
    }

    internal static void RemoveGateTranspiler(MethodBase target, MethodInfo transpiler)
    {
        if (_sealed) throw new InvalidOperationException("PatchLedger is sealed.");
        _harmony.Unpatch(target, transpiler);
    }

    internal static void Seal()
    {
        if (_failed.Count != 0 || _entries.Values.Any(e => e.Category == PatchCategory.Behaviour))
            throw new InvalidOperationException("Headless oracle has failed or Behaviour patches.");

        // Compare the loaded Harmony inventory, not just the labels supplied by
        // callers. Multiple gate specs can share one installed transpiler.
        var expected = _entries.Values.Where(e => e.Original != null)
            .Select(e => (e.Original!, e.Kind, e.Callback!.Module, e.Callback!.MetadataToken)).ToHashSet();
        foreach (MethodBase original in Harmony.GetAllPatchedMethods())
        {
            var patches = Harmony.GetPatchInfo(original)
                ?? throw new InvalidOperationException($"Missing Harmony details for {FormatTarget(original)}.");
            Check(patches.Prefixes, "prefix");
            Check(patches.Postfixes, "postfix");
            Check(patches.Transpilers, "transpiler");
            Check(patches.Finalizers, "finalizer");

            void Check(IEnumerable<Patch> hooks, string kind)
            {
                foreach (Patch hook in hooks)
                {
                    MethodInfo callback = hook.PatchMethod;
                    if (hook.owner != _harmony.Id || !expected.Remove((original, kind, callback.Module, callback.MetadataToken)))
                        throw new InvalidOperationException($"Unregistered {kind} on {FormatTarget(original)}: {FormatTarget(callback)}.");
                }
            }
        }
        if (expected.Count != 0)
            throw new InvalidOperationException($"Missing installed patch on {FormatTarget(expected.First().Item1)}.");
        _sealed = true;
    }

    internal static string ComputeHash()
    {
        var sb = new StringBuilder();
        foreach (PatchEntry e in _entries.Values.OrderBy(x => x.Id, StringComparer.Ordinal))
        {
            sb.Append(e.Id).Append('|')
              .Append(e.Target).Append('|')
              .Append(e.Kind).Append('|')
              .Append(e.Category).Append('\n');
        }
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(sb.ToString())));
    }

    internal static JsonObject ToSummaryJson()
    {
        var byCat = new JsonObject();
        foreach (PatchCategory cat in Enum.GetValues<PatchCategory>())
            byCat[cat.ToString()] = _entries.Values.Count(e => e.Category == cat);

        var rows = new JsonArray();
        foreach (PatchEntry e in _entries.Values.OrderBy(x => x.Id, StringComparer.Ordinal))
        {
            rows.Add(new JsonObject
            {
                ["id"] = e.Id,
                ["category"] = e.Category.ToString(),
                ["kind"] = e.Kind,
                ["target"] = e.Target
            });
        }

        return new JsonObject
        {
            ["hash"] = ComputeHash(),
            ["total"] = _entries.Count,
            ["behaviour_count"] = _entries.Values.Count(e => e.Category == PatchCategory.Behaviour),
            ["by_category"] = byCat,
            ["entries"] = rows
        };
    }

    private static MethodBase RequireTarget(string id, MethodBase? target)
    {
        if (target == null)
        {
            _failed.Add($"{id}:missing_target");
            throw new MissingMethodException($"PatchLedger target for '{id}' was not found; sts2.dll may have changed.");
        }
        return target;
    }

    private static void RegisterUnique(PatchEntry entry)
    {
        if (_sealed) throw new InvalidOperationException("PatchLedger is sealed.");
        if (!_entries.TryAdd(entry.Id, entry))
            throw new InvalidOperationException($"Duplicate PatchLedger id '{entry.Id}'.");
    }

    private static string FormatTarget(MethodBase m) =>
        $"{m.DeclaringType?.FullName ?? "(global)"}::{m.Name}";
}

internal static class GatePatch
{
    private sealed record Spec(string Id, MethodInfo Getter, bool Value, int ExpectedHits);
    private static readonly Dictionary<MethodBase, List<Spec>> _specs = new();

    internal static MethodInfo TestModeIsOn =>
        AccessTools.PropertyGetter(typeof(MegaCrit.Sts2.Core.TestSupport.TestMode), "IsOn")
        ?? throw new MissingMethodException("TestMode.get_IsOn");

    internal static MethodInfo TestModeIsOff =>
        AccessTools.PropertyGetter(typeof(MegaCrit.Sts2.Core.TestSupport.TestMode), "IsOff")
        ?? throw new MissingMethodException("TestMode.get_IsOff");

    internal static void ForceGetter(
        string id,
        MethodBase? method,
        MethodInfo getter,
        bool value,
        int expectedHits,
        PatchCategory category,
        string reason,
        bool async = false)
    {
        if (method == null)
            throw new MissingMethodException($"GatePatch target for '{id}' was not found; sts2.dll may have changed.");

        MethodBase target = async
            ? (AccessTools.AsyncMoveNext(method) ?? throw new MissingMethodException($"Async MoveNext of {method.Name} for '{id}' not found."))
            : method;

        MethodInfo transpiler = PatchLedger.M(typeof(GatePatch), nameof(Transpile));
        bool first = !_specs.TryGetValue(target, out List<Spec>? list);
        if (first)
        {
            list = new List<Spec>();
            _specs[target] = list;
        }
        list!.Add(new Spec(id, getter, value, expectedHits));
        if (!first)
            PatchLedger.RemoveGateTranspiler(target, transpiler);

        try
        {
            PatchLedger.Transpiler(
                id,
                target,
                transpiler,
                category,
                $"{reason} [transpiler: {expectedHits}x {getter.DeclaringType?.Name}.{getter.Name} -> {(value ? "true" : "false")}]");
        }
        catch
        {
            list.RemoveAt(list.Count - 1);
            throw;
        }
    }

    public static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions, MethodBase original)
    {
        var code = new List<CodeInstruction>(instructions);
        if (!_specs.TryGetValue(original, out List<Spec>? specs))
            throw new InvalidOperationException($"GatePatch: no spec registered for {original.DeclaringType?.FullName}::{original.Name}");

        foreach (Spec spec in specs)
        {
            int hits = 0;
            foreach (CodeInstruction ci in code)
            {
                if ((ci.opcode == OpCodes.Call || ci.opcode == OpCodes.Callvirt) && ci.operand is MethodInfo m && m == spec.Getter)
                {
                    ci.opcode = spec.Value ? OpCodes.Ldc_I4_1 : OpCodes.Ldc_I4_0;
                    ci.operand = null;
                    hits++;
                }
            }
            if (hits != spec.ExpectedHits)
            {
                throw new InvalidOperationException(
                    $"GatePatch '{spec.Id}': expected {spec.ExpectedHits} call(s) of {spec.Getter.DeclaringType?.Name}.{spec.Getter.Name} " +
                    $"in {original.DeclaringType?.FullName}::{original.Name}, found {hits}.");
            }
        }
        return code;
    }
}
