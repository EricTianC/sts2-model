using System.Collections.Immutable;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;
using Microsoft.CodeAnalysis.Text;

namespace Sts2VersionAudit;

internal static class BehaviorInventory
{
    private const string ModelNamespace = "MegaCrit.Sts2.Core.Models";
    private const string AbstractModel = "AbstractModel";
    private const string RelicHelper = "VakuuCardSelector";

    private static readonly Group[] Groups =
    [
        new("Card", "Cards", "CardModel", []),
        new("Relic", "Relics", "RelicModel", []),
        new("Power", "Powers", "PowerModel",
            ["TemporaryDexterityPower", "TemporaryFocusPower", "TemporaryStrengthPower", "TemporaryThornsPower"]),
        new("Potion", "Potions", "PotionModel", []),
        new("Monster", "Monsters", "MonsterModel", ["DecimillipedeSegment"])
    ];

    private static readonly string[] VersionNames =
        ["AssemblyVersion", "AssemblyFileVersion", "AssemblyInformationalVersion"];

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    private sealed record Group(string Kind, string Directory, string RootClass, string[] KnownAbstractClasses);
    private readonly record struct Override(string Kind, string Name, int Line);
    private readonly record struct InterfaceMember(string Interface, string Kind, string Name, int Line);
    private sealed record ClassRow(string? Kind, string? Id, string ClassName, string Source, int Line,
        string BodySha256, string? DirectBase, string[] DirectInterfaces, List<Override> Overrides,
        [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] List<InterfaceMember>? ExplicitInterfaceMembers);
    private sealed record Exclusion(string Kind, string ClassName, string Source, int Line, string Reason);
    private readonly record struct VersionAttribute(string Name, string Value, int Line);
    private sealed record AssemblyInfo(string Source, VersionAttribute[] Attributes, string NonVersionSha256);
    private sealed record Fingerprint(string Algorithm, string Format, int FileCount, string Sha256);

    internal static void Write(string path, string referenceRoot, Func<string, string> slugify)
    {
        var inputs = new SourceInputs(referenceRoot);
        var assemblyInfo = ReadAssemblyInfo(inputs);
        var definitions = new List<ClassRow>();
        var abstractBases = new List<ClassRow> { ReadRootClass(inputs, AbstractModel, null, null) };
        var excluded = new List<Exclusion>();

        foreach (var group in Groups)
        {
            abstractBases.Add(ReadRootClass(inputs, group.RootClass, group.Kind, AbstractModel));
            ReadGroup(inputs, group, slugify, definitions, abstractBases, excluded);
        }
        var fingerprint = inputs.GetFingerprint();
        var files = inputs.AllSources();

        // Validate the inventory before opening the output file. Each row is a compact JSON value.
        using var output = File.Create(path);
        using var json = new Utf8JsonWriter(output);
        output.Write("{\n  \"schemaVersion\": 2,\n  \"assemblyInfo\": "u8);
        WriteValue(json, assemblyInfo);
        output.Write(",\n  \"sourceFingerprint\": "u8);
        WriteValue(json, fingerprint);
        output.Write(",\n  \"definitions\": [\n"u8);
        WriteRows(output, json, definitions);
        output.Write("  ],\n  \"abstractBases\": [\n"u8);
        WriteRows(output, json, abstractBases);
        output.Write("  ],\n  \"excluded\": [\n"u8);
        WriteRows(output, json, excluded);
        output.Write("  ],\n  \"sourceFiles\": {\n"u8);
        int remaining = files.Count;
        foreach (var (source, sha256) in files)
        {
            output.Write("    "u8);
            WriteValue(json, source);
            output.Write(": "u8);
            WriteValue(json, sha256);
            output.Write(--remaining == 0 ? "\n"u8 : ",\n"u8);
        }
        output.Write("  }\n}\n"u8);
    }

    private static void ReadGroup(SourceInputs inputs, Group group, Func<string, string> slugify,
        List<ClassRow> definitions, List<ClassRow> abstractBases, List<Exclusion> excluded)
    {
        string modelNamespace = $"{ModelNamespace}.{group.Directory}";
        var classes = new Dictionary<string, ClassRow>(StringComparer.Ordinal);
        var concrete = new List<ClassRow>();
        bool helperSeen = false;

        foreach (string file in Directory.EnumerateFiles(Path.Combine(inputs.ReferenceRoot, modelNamespace), "*.cs",
                     SearchOption.AllDirectories).OrderBy(p => p, StringComparer.Ordinal))
        {
            string source = inputs.SourcePath(file);
            var cls = ReadClass(inputs, file, source, modelNamespace);
            string name = cls.Identifier.ValueText;
            string directBase = ReadSimpleBase(cls, source);
            bool isAbstract = cls.Modifiers.Any(SyntaxKind.AbstractKeyword);

            if (group.Kind == "Relic" && name == RelicHelper)
            {
                if (helperSeen || isAbstract || directBase != "ICardSelector" || cls.BaseList!.Types.Count != 1)
                    throw new InvalidDataException($"Unexpected {RelicHelper} declaration in {source}");
                helperSeen = true;
                excluded.Add(new(group.Kind, name, source, LineOf(cls.Identifier), "Card selector helper, not a relic model"));
                continue;
            }

            if (name == group.RootClass || isAbstract != group.KnownAbstractClasses.Contains(name, StringComparer.Ordinal))
                throw new InvalidDataException($"Unexpected model declaration for {name} in {source}");
            string? id = isAbstract ? null : slugify(name);
            if (!isAbstract && string.IsNullOrWhiteSpace(id))
                throw new InvalidDataException($"Missing {group.Kind} ID for {name} in {source}");

            var row = ReadSurface(cls, source, group.Kind, id, directBase);
            if (!classes.TryAdd(name, row))
                throw new InvalidDataException($"Duplicate {group.Kind} class {name} in {classes[name].Source} and {source}");
            if (!isAbstract)
                concrete.Add(row);
        }

        if (concrete.Count == 0 || (group.Kind == "Relic" && !helperSeen))
            throw new InvalidDataException($"Incomplete {group.Kind} source directory: {modelNamespace}");

        // A definition must reach the expected model root via classes in its own source directory.
        // This checks the syntactic superclass chain without binding the decompiled assembly.
        foreach (var row in classes.Values)
        {
            string directBase = row.DirectBase!;
            for (int hops = 0; directBase != group.RootClass; hops++)
            {
                if (hops >= classes.Count || !classes.TryGetValue(directBase, out var parent))
                    throw new InvalidDataException($"Cannot trace {row.Source} through {directBase} to {group.RootClass}");
                directBase = parent.DirectBase!;
            }
        }

        foreach (string name in group.KnownAbstractClasses)
        {
            if (!classes.TryGetValue(name, out var row))
                throw new InvalidDataException($"Missing abstract model base {name} in {modelNamespace}");
            abstractBases.Add(row);
        }

        concrete.Sort(static (left, right) => StringComparer.Ordinal.Compare(left.Id, right.Id));
        for (int i = 1; i < concrete.Count; i++)
        {
            if (concrete[i - 1].Id == concrete[i].Id)
                throw new InvalidDataException($"Duplicate {group.Kind} ID {concrete[i].Id} in {concrete[i - 1].Source} and {concrete[i].Source}");
        }
        definitions.AddRange(concrete);
    }

    private static ClassRow ReadRootClass(SourceInputs inputs, string name, string? kind, string? directBase)
    {
        string file = Path.Combine(inputs.ReferenceRoot, ModelNamespace, name + ".cs");
        string source = inputs.SourcePath(file);
        var cls = ReadClass(inputs, file, source, ModelNamespace);
        bool expectedBase = directBase is null
            ? cls.BaseList is { Types: [var comparable] } && comparable.Type.ToString() == "IComparable<AbstractModel>"
            : cls.BaseList?.Types.Count == 1 && ReadSimpleBase(cls, source) == directBase;
        if (!cls.Modifiers.Any(SyntaxKind.AbstractKeyword) || !expectedBase)
            throw new InvalidDataException($"Unexpected root model declaration in {source}");
        return ReadSurface(cls, source, kind, null, directBase);
    }

    private static ClassDeclarationSyntax ReadClass(SourceInputs inputs, string file, string source, string modelNamespace)
    {
        var root = inputs.Parse(file, source);
        if (root.Members is not [BaseNamespaceDeclarationSyntax ns] || ns.Name.ToString() != modelNamespace ||
            ns.Members is not [ClassDeclarationSyntax cls] || cls.Identifier.ValueText != Path.GetFileNameWithoutExtension(file) ||
            cls.TypeParameterList is not null || cls.Modifiers.Any(SyntaxKind.PartialKeyword) || cls.Modifiers.Any(SyntaxKind.StaticKeyword))
            throw new InvalidDataException($"Expected one non-generic model class matching its file in {modelNamespace}: {file}");
        return cls;
    }

    private static string ReadSimpleBase(ClassDeclarationSyntax cls, string source)
    {
        if (cls.BaseList?.Types.FirstOrDefault()?.Type is not IdentifierNameSyntax baseType)
            throw new InvalidDataException($"Expected a simple model superclass in {source}");
        return baseType.Identifier.ValueText;
    }

    private static ClassRow ReadSurface(ClassDeclarationSyntax cls, string source, string? kind, string? id, string? directBase)
    {
        var baseTypes = cls.BaseList?.Types ?? default;
        int firstInterface = directBase is null ? 0 : 1;
        int interfaceCount = baseTypes.Count - firstInterface;
        var directInterfaces = interfaceCount == 0 ? Array.Empty<string>() : new string[interfaceCount];
        for (int i = 0; i < directInterfaces.Length; i++)
            directInterfaces[i] = baseTypes[firstInterface + i].Type.ToString();

        var overrides = new List<Override>();
        List<InterfaceMember>? explicitInterfaceMembers = null;
        foreach (var member in cls.Members)
        {
            if (member is TypeDeclarationSyntax nested)
                CheckNestedType(nested, source);

            (string? memberKind, SyntaxToken identifier, bool isOverride, ExplicitInterfaceSpecifierSyntax? implementation) =
                member switch
                {
                    MethodDeclarationSyntax method => ("method", method.Identifier,
                        method.Modifiers.Any(SyntaxKind.OverrideKeyword), method.ExplicitInterfaceSpecifier),
                    PropertyDeclarationSyntax property => ("property", property.Identifier,
                        property.Modifiers.Any(SyntaxKind.OverrideKeyword), property.ExplicitInterfaceSpecifier),
                    IndexerDeclarationSyntax indexer => ("property", indexer.ThisKeyword,
                        indexer.Modifiers.Any(SyntaxKind.OverrideKeyword), indexer.ExplicitInterfaceSpecifier),
                    EventDeclarationSyntax evt => ("event", evt.Identifier, false, evt.ExplicitInterfaceSpecifier),
                    _ => default
                };
            if (memberKind is null || (!isOverride && implementation is null))
                continue;
            string name = identifier.ValueText;
            int line = LineOf(identifier);
            if (isOverride)
                overrides.Add(new(memberKind, name, line));
            if (implementation is not null)
                (explicitInterfaceMembers ??= []).Add(new(implementation.Name.ToString(), memberKind, name, line));
        }
        return new(kind, id, cls.Identifier.ValueText, source, LineOf(cls.Identifier),
            SyntaxDigest(cls), directBase, directInterfaces, overrides, explicitInterfaceMembers);
    }

    // Include initializers, private helpers and nested types, not just virtual members.
    // Roslyn token kind and byte length delimit text independently of trivia.
    private static string SyntaxDigest(SyntaxNode node, HashSet<SyntaxToken>? omit = null)
    {
        using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        Span<byte> prefix = stackalloc byte[8];
        byte[] buffer = new byte[256];
        foreach (var token in node.DescendantTokens())
        {
            if (omit?.Contains(token) == true)
                continue;
            string text = token.Text;
            int capacity = Encoding.UTF8.GetMaxByteCount(text.Length);
            if (buffer.Length < capacity)
                buffer = new byte[capacity];
            int length = Encoding.UTF8.GetBytes(text, buffer);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(prefix, token.RawKind);
            System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(prefix[4..], length);
            digest.AppendData(prefix);
            digest.AppendData(buffer.AsSpan(0, length));
        }
        return Convert.ToHexStringLower(digest.GetHashAndReset());
    }

    private static void CheckNestedType(TypeDeclarationSyntax nested, string source)
    {
        // Nested helper types are not model definitions and their overrides do not belong to the enclosing class.
        if ((nested is ClassDeclarationSyntax or RecordDeclarationSyntax) && nested.BaseList is not null)
            throw new InvalidDataException($"Cannot classify nested type {nested.Identifier.ValueText} with a base list in {source}");
        foreach (var member in nested.Members)
        {
            if (member is TypeDeclarationSyntax furtherNested)
                CheckNestedType(furtherNested, source);
        }
    }

    private static AssemblyInfo ReadAssemblyInfo(SourceInputs inputs)
    {
        string file = Path.Combine(inputs.ReferenceRoot, "Properties", "AssemblyInfo.cs");
        string source = inputs.SourcePath(file);
        var root = inputs.Parse(file, source);
        var attributes = new VersionAttribute[VersionNames.Length];
        var versions = new HashSet<SyntaxToken>();
        foreach (var list in root.AttributeLists)
        {
            if (list.Target?.Identifier.ValueText != "assembly")
                continue;
            foreach (var attribute in list.Attributes)
            {
                var name = attribute.Name.GetLastToken();
                string attributeName = name.ValueText;
                if (attributeName.EndsWith("Attribute", StringComparison.Ordinal))
                    attributeName = attributeName[..^"Attribute".Length];
                int index = Array.IndexOf(VersionNames, attributeName);
                if (index < 0)
                    continue;
                if (attributes[index].Line != 0 ||
                    attribute.ArgumentList is not { Arguments: [var arg] } || arg.NameEquals is not null || arg.NameColon is not null ||
                    arg.Expression is not LiteralExpressionSyntax literal || !literal.IsKind(SyntaxKind.StringLiteralExpression) ||
                    string.IsNullOrWhiteSpace(literal.Token.ValueText))
                    throw new InvalidDataException($"Expected one literal {attributeName} in {file}");
                attributes[index] = new(attributeName, literal.Token.ValueText, LineOf(name));
                versions.Add(literal.Token);
            }
        }
        for (int i = 0; i < VersionNames.Length; i++)
        {
            if (attributes[i].Line == 0)
                throw new InvalidDataException($"Missing {VersionNames[i]} in {file}");
        }
        return new(source, attributes, SyntaxDigest(root, versions));
    }

    private sealed class SourceInputs(string referenceRoot)
    {
        private readonly Dictionary<string, ImmutableArray<byte>> checksums = new(StringComparer.Ordinal);

        internal string ReferenceRoot { get; } = referenceRoot;

        internal string SourcePath(string file) =>
            "reference/sts2/" + Path.GetRelativePath(ReferenceRoot, file).Replace(Path.DirectorySeparatorChar, '/');

        internal CompilationUnitSyntax Parse(string file, string source)
        {
            using var stream = File.OpenRead(file);
            var text = SourceText.From(stream, checksumAlgorithm: SourceHashAlgorithm.Sha256, throwIfBinaryDetected: true);
            var tree = CSharpSyntaxTree.ParseText(text, path: file);
            var root = tree.GetCompilationUnitRoot();
            if (root.ContainsDiagnostics && tree.GetDiagnostics().FirstOrDefault(d => d.Severity == DiagnosticSeverity.Error) is { } error)
                throw new InvalidDataException($"Could not parse source inventory input: {error}");
            if (root.ContainsDirectives && root.DescendantTrivia(descendIntoTrivia: true).Any(t => t.IsKind(SyntaxKind.IfDirectiveTrivia)))
                throw new InvalidDataException($"Cannot inventory conditional declarations in {file}");
            checksums.Add(source, text.GetChecksum());
            return root;
        }

        // Keep the v1 model-input fingerprint stable. Hash every other C# file too:
        // a patch to e.g. a command or hook cannot be localized to a model.
        internal SortedDictionary<string, string> AllSources()
        {
            var result = new SortedDictionary<string, string>(StringComparer.Ordinal);
            foreach (string path in Directory.EnumerateFiles(ReferenceRoot, "*.cs", SearchOption.AllDirectories))
            {
                string source = SourcePath(path);
                if (checksums.TryGetValue(source, out var hash))
                    result.Add(source, Convert.ToHexStringLower(hash.AsSpan()));
                else
                {
                    using var stream = File.OpenRead(path);
                    result.Add(source, Convert.ToHexStringLower(SHA256.HashData(stream)));
                }
            }
            return result;
        }

        internal Fingerprint GetFingerprint()
        {
            // Roslyn's stream-backed SourceText checksum covers the original bytes, including BOM and line endings.
            using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            byte[] pathBytes = new byte[Encoding.UTF8.GetMaxByteCount(checksums.Keys.Max(p => p.Length)) + 1];
            foreach (var (path, checksum) in checksums.OrderBy(entry => entry.Key, StringComparer.Ordinal))
            {
                int length = Encoding.UTF8.GetBytes(path, pathBytes);
                pathBytes[length] = 0;
                digest.AppendData(pathBytes.AsSpan(0, length + 1));
                digest.AppendData(checksum.AsSpan());
            }
            return new("SHA-256", "Ordinal repo-relative UTF-8 path, NUL, 32-byte SHA-256 of raw file; repeated",
                checksums.Count, Convert.ToHexStringLower(digest.GetHashAndReset()));
        }
    }

    private static int LineOf(SyntaxToken token) => token.GetLocation().GetLineSpan().StartLinePosition.Line + 1;

    private static void WriteRows<T>(Stream output, Utf8JsonWriter json, List<T> rows)
    {
        for (int i = 0; i < rows.Count; i++)
        {
            output.Write("    "u8);
            WriteValue(json, rows[i]);
            output.Write(i + 1 == rows.Count ? "\n"u8 : ",\n"u8);
        }
    }

    private static void WriteValue<T>(Utf8JsonWriter json, T value)
    {
        json.Reset();
        JsonSerializer.Serialize(json, value, JsonOptions);
        json.Flush();
    }
}
