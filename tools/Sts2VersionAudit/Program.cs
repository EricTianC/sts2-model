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
        List<InterfaceMemberDto>? ExplicitInterfaceMembers);
    private sealed record ExclusionDto(string Kind, string ClassName, string Source, int Line, string Reason);
    private sealed record VersionAttrDto(string Name, string Value, int Line);
    private sealed record AssemblyInfoDto(string Source, VersionAttrDto[] Attributes);
    private sealed record FingerprintDto(string Algorithm, string Format, int FileCount, string Sha256);
    private sealed record InventoryDto(
        int SchemaVersion,
        AssemblyInfoDto AssemblyInfo,
        FingerprintDto SourceFingerprint,
        List<ClassRowDto> Definitions,
        List<ClassRowDto> AbstractBases,
        List<ExclusionDto> Excluded);

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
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
            if (args.Length != 3)
            {
                Console.Error.WriteLine("Usage: Sts2VersionAudit --diff <old.json> <new.json>");
                return 1;
            }
            return RunDiff(args[1], args[2]);
        }

        string[] invArgs = args.Length >= 1 && args[0] == "--inventory" ? args[1..] : args;
        if (invArgs.Length > 2 || invArgs.Any(a => a.StartsWith("--", StringComparison.Ordinal)))
        {
            Console.Error.WriteLine("Usage: Sts2VersionAudit [--inventory] [repoRoot] [outPath]");
            Console.Error.WriteLine("       Sts2VersionAudit --diff <old.json> <new.json>");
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

    private static int RunDiff(string oldPath, string newPath)
    {
        var oldInv = JsonSerializer.Deserialize<InventoryDto>(File.ReadAllText(oldPath), JsonOptions)
            ?? throw new InvalidDataException($"Failed to parse {oldPath}");
        var newInv = JsonSerializer.Deserialize<InventoryDto>(File.ReadAllText(newPath), JsonOptions)
            ?? throw new InvalidDataException($"Failed to parse {newPath}");

        Console.WriteLine($"Old: files={oldInv.SourceFingerprint.FileCount} sha256={oldInv.SourceFingerprint.Sha256}");
        Console.WriteLine($"New: files={newInv.SourceFingerprint.FileCount} sha256={newInv.SourceFingerprint.Sha256}");
        foreach (var attr in newInv.AssemblyInfo.Attributes)
        {
            string? oldVal = oldInv.AssemblyInfo.Attributes.FirstOrDefault(a => a.Name == attr.Name)?.Value;
            if (!string.Equals(oldVal, attr.Value, StringComparison.Ordinal))
                Console.WriteLine($"  Version[{attr.Name}]: {oldVal ?? "<missing>"} -> {attr.Value}");
        }

        int changes = 0;
        changes += DiffRows("Definition", oldInv.Definitions, newInv.Definitions, r => $"{r.Kind}:{r.Id}");
        changes += DiffRows("AbstractBase", oldInv.AbstractBases, newInv.AbstractBases, r => $"{r.Kind ?? "Root"}:{r.ClassName}");
        Console.WriteLine(changes == 0 ? "No model behavior surface changes." : $"Total surface changes: {changes}");
        return 0;
    }

    private static int DiffRows(string label, List<ClassRowDto> oldRows, List<ClassRowDto> newRows, Func<ClassRowDto, string> keyOf)
    {
        var oldMap = oldRows.ToDictionary(keyOf, StringComparer.Ordinal);
        var newMap = newRows.ToDictionary(keyOf, StringComparer.Ordinal);
        int changes = 0;

        foreach (string k in newMap.Keys.Except(oldMap.Keys, StringComparer.Ordinal).OrderBy(x => x, StringComparer.Ordinal))
        {
            Console.WriteLine($"  + {label} added: {k}");
            changes++;
        }
        foreach (string k in oldMap.Keys.Except(newMap.Keys, StringComparer.Ordinal).OrderBy(x => x, StringComparer.Ordinal))
        {
            Console.WriteLine($"  - {label} removed: {k}");
            changes++;
        }
        foreach (string k in oldMap.Keys.Intersect(newMap.Keys, StringComparer.Ordinal).OrderBy(x => x, StringComparer.Ordinal))
        {
            string sigOld = SurfaceSignature(oldMap[k]);
            string sigNew = SurfaceSignature(newMap[k]);
            if (!string.Equals(sigOld, sigNew, StringComparison.Ordinal))
            {
                Console.WriteLine($"  ~ {label} changed: {k}");
                Console.WriteLine($"      old: {sigOld}");
                Console.WriteLine($"      new: {sigNew}");
                changes++;
            }
        }
        return changes;
    }

    private static string SurfaceSignature(ClassRowDto r)
    {
        string ifaces = string.Join(",", r.DirectInterfaces);
        string overrides = string.Join(",", r.Overrides.Select(o => $"{o.Kind}:{o.Name}"));
        string explicitIfaces = r.ExplicitInterfaceMembers is null
            ? ""
            : string.Join(",", r.ExplicitInterfaceMembers.Select(e => $"{e.Interface}.{e.Kind}:{e.Name}"));
        return $"base={r.DirectBase ?? "-"} ifaces=[{ifaces}] overrides=[{overrides}] explicit=[{explicitIfaces}]";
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
