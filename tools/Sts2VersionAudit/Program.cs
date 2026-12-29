using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Sts2VersionAudit;

internal static class Program
{
    private static readonly Regex SlugRegex = new(@"(?<=[A-Za-z0-9])([A-Z])", RegexOptions.Compiled);
    private static readonly Regex CleanSlugRegex = new(@"[^A-Z0-9_]", RegexOptions.Compiled);

    private sealed record OverrideDto(string Kind, string Name, int Line);
    private sealed record InterfaceMemberDto(string Interface, string Kind, string Name, int Line);
    private sealed record ClassRowDto(
        string? Kind,
        string? Id,
        string ClassName,
        string Source,
        int Line,
        string? DirectBase,
        string[] DirectInterfaces,
        List<OverrideDto> Overrides,
        List<InterfaceMemberDto>? ExplicitInterfaceMembers,
        string? BodySha256);
    private sealed record ExclusionDto(string Kind, string ClassName, string Source, int Line, string Reason);
    private sealed record VersionAttrDto(string Name, string Value, int Line);
    private sealed record AssemblyInfoDto(string Source, VersionAttrDto[] Attributes, string? NonVersionSha256);
    private sealed record FingerprintDto(string Algorithm, string Format, int FileCount, string Sha256);
    private sealed record InventoryDto(
        int SchemaVersion,
        AssemblyInfoDto AssemblyInfo,
        FingerprintDto SourceFingerprint,
        List<ClassRowDto> Definitions,
        List<ClassRowDto> AbstractBases,
        List<ExclusionDto> Excluded,
        Dictionary<string, string>? SourceFiles);

    private sealed record Change(string Area, string Key, string ChangeType, string? Source,
        string? OldValue, string? NewValue);

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    private static string Slugify(string raw)
    {
        string step1 = SlugRegex.Replace(raw.Trim(), "_$1").ToUpperInvariant().Replace(' ', '_');
        return CleanSlugRegex.Replace(step1, "");
    }

    public static int Main(string[] args)
    {
        if (args.Length >= 1 && args[0] == "--diff")
        {
            bool json = args.Length == 4 && args[1] == "--json";
            if (args.Length != (json ? 4 : 3))
            {
                Console.Error.WriteLine("Usage: Sts2VersionAudit --diff [--json] <old.json> <new.json>");
                return 1;
            }
            return RunDiff(args[^2], args[^1], json);
        }

        string[] invArgs = args.Length >= 1 && args[0] == "--inventory" ? args[1..] : args;
        if (invArgs.Length > 2 || invArgs.Any(a => a.StartsWith("--", StringComparison.Ordinal)))
        {
            Console.Error.WriteLine("Usage: Sts2VersionAudit [--inventory] [repoRoot] [outPath]");
            Console.Error.WriteLine("       Sts2VersionAudit --diff [--json] <old.json> <new.json>");
            return 1;
        }

        string repoRoot = invArgs.Length >= 1 ? Path.GetFullPath(invArgs[0]) : FindRepoRoot(Directory.GetCurrentDirectory());
        string refRoot = Path.Combine(repoRoot, "reference", "sts2");
        if (!Directory.Exists(refRoot))
        {
            Console.Error.WriteLine($"Reference directory not found: {refRoot}");
            return 1;
        }

        string outPath = invArgs.Length == 2
            ? Path.GetFullPath(invArgs[1])
            : Path.Combine(repoRoot, "docs", "model_behavior_inventory.json");

        BehaviorInventory.Write(outPath, refRoot, Slugify);
        Console.WriteLine($"Model behavior inventory written: {outPath}");
        return 0;
    }

    private static InventoryDto ReadInventory(string path)
    {
        var inv = JsonSerializer.Deserialize<InventoryDto>(File.ReadAllBytes(path), JsonOptions)
            ?? throw new InvalidDataException($"Failed to parse {path}");
        static bool IsDigest(string? value) => value is { Length: 64 } && value.All(char.IsAsciiHexDigitLower);
        if (inv.SchemaVersion is not (1 or 2) || !IsDigest(inv.SourceFingerprint.Sha256)
            || inv.Definitions.Count == 0 || inv.AbstractBases.Count == 0)
            throw new InvalidDataException($"Unsupported or incomplete inventory: {path}");
        if (inv.SchemaVersion == 2)
        {
            var files = inv.SourceFiles;
            if (files is null || files.Count <= inv.SourceFingerprint.FileCount
                || files.Any(p => !p.Key.StartsWith("reference/sts2/", StringComparison.Ordinal) || !IsDigest(p.Value))
                || !files.ContainsKey(inv.AssemblyInfo.Source) || !IsDigest(inv.AssemblyInfo.NonVersionSha256)
                || inv.Definitions.Concat(inv.AbstractBases).Any(r => !files.ContainsKey(r.Source) || !IsDigest(r.BodySha256))
                || inv.Excluded.Any(r => !files.ContainsKey(r.Source)))
                throw new InvalidDataException($"Incomplete source hashes: {path}");
        }
        return inv;
    }

    // The full-tree hash can be joined directly to scripts/decompile_reference.py's manifest.
    private static object Identity(InventoryDto inv)
    {
        using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        if (inv.SourceFiles is not null)
            foreach (var (path, hash) in inv.SourceFiles.OrderBy(p => p.Key, StringComparer.Ordinal))
                digest.AppendData(Encoding.UTF8.GetBytes($"{path["reference/sts2/".Length..]}\0{hash}\n"));
        return new {
            inv.SchemaVersion, inv.SourceFingerprint,
            versions = inv.AssemblyInfo.Attributes.ToDictionary(a => a.Name, a => a.Value, StringComparer.Ordinal),
            sourceFiles = inv.SourceFiles?.Count,
            sourceSha256 = inv.SourceFiles is null ? null : Convert.ToHexStringLower(digest.GetHashAndReset())
        };
    }

    private static int RunDiff(string oldPath, string newPath, bool json)
    {
        var oldInv = ReadInventory(oldPath);
        var newInv = ReadInventory(newPath);
        var changes = new List<Change>();
        var widen = new SortedSet<string>(StringComparer.Ordinal);
        bool legacy = oldInv.SchemaVersion == 1 || newInv.SchemaVersion == 1;

        void Compare(string area, string key, string? source, string? before, string? after)
        {
            if (before == after)
                return;
            string op = before is null ? "added" : after is null ? "removed" : "changed";
            changes.Add(new(area, key, op, source, before, after));
            // New/removed models may affect generated pools even if never played.
            if (area != "Version" && (area is not ("Definition" or "Body" or "ModelSource") || op != "changed"))
                widen.Add(area);
        }

        void DiffMap<T>(string area, IEnumerable<T> left, IEnumerable<T> right, Func<T, string> key,
            Func<T, string> source, Func<T, string> value)
        {
            var a = left.ToDictionary(key, StringComparer.Ordinal);
            var b = right.ToDictionary(key, StringComparer.Ordinal);
            foreach (var k in a.Keys.Union(b.Keys, StringComparer.Ordinal).Order(StringComparer.Ordinal))
                Compare(area, k, b.ContainsKey(k) ? source(b[k]) : source(a[k]),
                    a.TryGetValue(k, out var x) ? value(x) : null, b.TryGetValue(k, out var y) ? value(y) : null);
        }

        DiffMap("Version", oldInv.AssemblyInfo.Attributes, newInv.AssemblyInfo.Attributes,
            a => a.Name, _ => newInv.AssemblyInfo.Source, a => a.Value);
        int versions = changes.Count;
        DiffMap("Definition", oldInv.Definitions, newInv.Definitions,
            r => $"{r.Kind}:{r.Id}", r => r.Source, SurfaceSignature);
        DiffMap("AbstractBase", oldInv.AbstractBases, newInv.AbstractBases,
            r => $"{r.Kind ?? "Root"}:{r.ClassName}", r => r.Source, SurfaceSignature);
        DiffMap("Excluded", oldInv.Excluded, newInv.Excluded,
            r => $"{r.Kind}:{r.ClassName}", r => r.Source, r => $"{r.Source} {r.Reason}");

        if (legacy)
        {
            // v1 has only an aggregate over model inputs. Never attribute that delta
            // to the visible signature changes: other bodies might have changed too.
            if (oldInv.SourceFingerprint != newInv.SourceFingerprint)
                Compare("Unlocalized", "sourceFingerprint", null, oldInv.SourceFingerprint.Sha256, newInv.SourceFingerprint.Sha256);
            if (oldInv.SchemaVersion != newInv.SchemaVersion || changes.Count > 0)
                widen.Add("LegacyInventory");
        }
        else
        {
            var a = oldInv.SourceFiles!;
            var b = newInv.SourceFiles!;
            var oldClasses = oldInv.Definitions.Concat(oldInv.AbstractBases).ToDictionary(r => r.Source);
            var newClasses = newInv.Definitions.Concat(newInv.AbstractBases).ToDictionary(r => r.Source);
            foreach (string source in a.Keys.Union(b.Keys, StringComparer.Ordinal).Order(StringComparer.Ordinal))
            {
                string? before = a.GetValueOrDefault(source), after = b.GetValueOrDefault(source);
                if (oldClasses.TryGetValue(source, out var x) && newClasses.TryGetValue(source, out var y))
                {
                    // File hash also covers using aliases, directives and other non-class code.
                    string key = $"{y.Kind ?? "Root"}:{y.Id ?? y.ClassName}";
                    if (x.BodySha256 != y.BodySha256)
                        Compare(y.Id is null ? "AbstractBody" : "Body", key, source, x.BodySha256, y.BodySha256);
                    else if (before != after)
                        Compare(y.Id is null ? "AbstractSource" : "ModelSource", key, source, before, after);
                }
                else if ((oldClasses.ContainsKey(source) && after is null) || (newClasses.ContainsKey(source) && before is null))
                    continue; // addition/removal already reported by the class map
                else if (source == oldInv.AssemblyInfo.Source && source == newInv.AssemblyInfo.Source
                         && oldInv.AssemblyInfo.NonVersionSha256 == newInv.AssemblyInfo.NonVersionSha256 && versions > 0)
                    continue;
                else
                    Compare("Unmapped", source, source, before, after);
            }
            if (oldInv.SourceFingerprint != newInv.SourceFingerprint && changes.Count == versions)
                widen.Add("UnlocalizedFingerprint");
        }
        if (versions > 0 && changes.Count == versions)
            widen.Add("VersionOnly");
        if (json)
        {
            Console.WriteLine(JsonSerializer.Serialize(new {
                schema = "sts2.version-diff.v1", old = Identity(oldInv), @new = Identity(newInv), legacy, changes, widen
            }, JsonOptions));
            return 0;
        }
        Console.WriteLine($"Old: files={oldInv.SourceFingerprint.FileCount} sha256={oldInv.SourceFingerprint.Sha256}");
        Console.WriteLine($"New: files={newInv.SourceFingerprint.FileCount} sha256={newInv.SourceFingerprint.Sha256}");
        foreach (var c in changes)
        {
            Console.WriteLine($"  {c.Area} {c.ChangeType}: {c.Key}");
            Console.WriteLine($"      old: {c.OldValue ?? "<missing>"}");
            Console.WriteLine($"      new: {c.NewValue ?? "<missing>"}");
        }
        if (legacy)
            Console.WriteLine("Legacy inventory: no per-file body or engine comparison.");
        if (widen.Count > 0)
            Console.WriteLine("Require broad revalidation: " + string.Join(", ", widen));
        Console.WriteLine(changes.Count == 0 ? "No model behavior surface changes." : $"Total changes: {changes.Count}");
        return 0;
    }

    private static string SurfaceSignature(ClassRowDto r)
    {
        string ifaces = string.Join(",", r.DirectInterfaces);
        string overrides = string.Join(",", r.Overrides.Select(o => $"{o.Kind}:{o.Name}"));
        string explicitIfaces = r.ExplicitInterfaceMembers is null
            ? ""
            : string.Join(",", r.ExplicitInterfaceMembers.Select(e => $"{e.Interface}.{e.Kind}:{e.Name}"));
        return $"class={r.ClassName} file={r.Source} base={r.DirectBase ?? "-"} ifaces=[{ifaces}] overrides=[{overrides}] explicit=[{explicitIfaces}]";
    }

    private static string FindRepoRoot(string start)
    {
        string? cur = start;
        while (cur != null)
        {
            if (File.Exists(Path.Combine(cur, "lakefile.toml")))
                return cur;
            cur = Directory.GetParent(cur)?.FullName;
        }
        return start;
    }
}
