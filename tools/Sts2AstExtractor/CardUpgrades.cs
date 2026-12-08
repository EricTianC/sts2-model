using System.Globalization;
using System.Text;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;

namespace Sts2AstExtractor;

internal static partial class Program
{
    private enum UpgradeKind { Energy, Stars, Damage, Block, AddKeyword, RemoveKeyword }
    private readonly record struct UpgradeStep(UpgradeKind Kind, decimal Delta = 0, string Keyword = "");
    private sealed record UpgradeSpec(string Entry, int MaxLevel, List<UpgradeStep>? Ops);

    private static bool GenerateCardUpgradeData(string repoRoot, string refRoot, bool check)
    {
        var specs = ReadCardUpgradeSpecs(refRoot);
        var lean = WriteOrCheckUpgradeData(Path.Combine(repoRoot, "Sts2Model", "Catalog", "CardUpgrades.lean"),
            RenderCardUpgradesLean(specs), check);
        var oracle = WriteOrCheckUpgradeData(Path.Combine(repoRoot, "DiffTest", "Sts2Oracle", "CardUpgradeData.cs"),
            RenderCardUpgradesCs(specs), check);
        if (check && lean && oracle) Console.WriteLine("Card upgrade catalogs match the reference source.");
        return lean && oracle;
    }

    private static bool WriteOrCheckUpgradeData(string path, string text, bool check)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(text.ReplaceLineEndings("\n"));
        if (!check)
        {
            File.WriteAllBytes(path, bytes);
            return true;
        }
        if (File.Exists(path) && File.ReadAllBytes(path).AsSpan().SequenceEqual(bytes))
            return true;
        Console.Error.WriteLine($"Stale card upgrade catalog: {path} (regenerate with --card-upgrades)");
        return false;
    }

    private static List<UpgradeSpec> ReadCardUpgradeSpecs(string refRoot)
    {
        const string models = "MegaCrit.Sts2.Core.Models";
        const string cards = models + ".Cards";
        const string vars = "MegaCrit.Sts2.Core.Localization.DynamicVars";
        var cardModel = ReadClass(Path.Combine(refRoot, models, "CardModel.cs"), models);
        var varSet = ReadClass(Path.Combine(refRoot, vars, "DynamicVarSet.cs"), vars);
        // The typed getters can use keys other than their names (e.g. Weak -> WeakPower).
        var varMembers = new Dictionary<string, (string Key, string Type)>(StringComparer.Ordinal);
        foreach (var prop in varSet.Members.OfType<PropertyDeclarationSyntax>())
        {
            if (ReadUpgradeGetter(prop) is CastExpressionSyntax cast && SyntaxFactory.AreEquivalent(cast.Type, prop.Type) &&
                ReadUpgradeIndex(cast.Expression, ["_vars"]) is LiteralExpressionSyntax key &&
                key.IsKind(SyntaxKind.StringLiteralExpression))
                varMembers.Add(prop.Identifier.ValueText, (key.Token.ValueText, prop.Type.ToString()));
        }

        var specs = new List<UpgradeSpec>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (string path in Directory.EnumerateFiles(Path.Combine(refRoot, cards), "*.cs", SearchOption.AllDirectories))
        {
            var cls = ReadClass(path, cards);
            if (cls.Modifiers.Any(SyntaxKind.AbstractKeyword)) continue;
            string entry = Slugify(cls.Identifier.ValueText);
            if (!seen.Add(entry)) throw new InvalidDataException($"Duplicate card upgrade entry: {entry}");
            bool direct = cls.BaseList?.Types.FirstOrDefault()?.Type is IdentifierNameSyntax { Identifier.ValueText: "CardModel" };
            var max = UpgradeProperty(cls, "MaxUpgradeLevel") ?? (direct ? UpgradeProperty(cardModel, "MaxUpgradeLevel") : null);
            // No entry if the limit itself cannot be proven. A known limit survives unsupported commands.
            if (max is not { Type: PredefinedTypeSyntax type } || !type.Keyword.IsKind(SyntaxKind.IntKeyword) ||
                ReadUpgradeGetter(max) is not { } maxExpr || !TryReadUpgradeInt(maxExpr, out int level) || level < 0)
                continue;
            specs.Add(new(entry, level, direct ? ReadUpgradeOps(cls, cardModel, varMembers) : null));
        }
        specs.Sort((a, b) => StringComparer.Ordinal.Compare(a.Entry, b.Entry));
        return specs;

        static ClassDeclarationSyntax ReadClass(string path, string ns) =>
            CSharpSyntaxTree.ParseText(File.ReadAllText(path)).GetCompilationUnitRoot().DescendantNodes()
                .OfType<ClassDeclarationSyntax>().Single(c => c.Identifier.ValueText == Path.GetFileNameWithoutExtension(path) &&
                    c.Parent is BaseNamespaceDeclarationSyntax enclosing && enclosing.Name.ToString() == ns);
    }

    private static PropertyDeclarationSyntax? UpgradeProperty(ClassDeclarationSyntax cls, string name) =>
        cls.Members.OfType<PropertyDeclarationSyntax>().SingleOrDefault(p => p.Identifier.ValueText == name);

    private static ExpressionSyntax? ReadUpgradeGetter(PropertyDeclarationSyntax prop) => prop.ContainsDiagnostics ? null :
        prop.ExpressionBody?.Expression ?? (prop.AccessorList?.Accessors is [var getter] && getter.IsKind(SyntaxKind.GetAccessorDeclaration)
            ? getter.ExpressionBody?.Expression ?? (getter.Body?.Statements is [ReturnStatementSyntax ret] ? ret.Expression : null)
            : null);

    private static List<UpgradeStep>? ReadUpgradeOps(ClassDeclarationSyntax cls, ClassDeclarationSyntax cardModel,
        Dictionary<string, (string Key, string Type)> varMembers)
    {
        var methods = cls.Members.OfType<MethodDeclarationSyntax>().Where(m => m.Identifier.ValueText == "OnUpgrade").ToArray();
        var method = methods.Length == 0
            ? cardModel.Members.OfType<MethodDeclarationSyntax>().Single(m => m.Identifier.ValueText == "OnUpgrade")
            : methods.Length == 1 ? methods[0] : null;
        if (method is not { ContainsDiagnostics: false, ParameterList.Parameters.Count: 0, TypeParameterList: null,
                ReturnType: PredefinedTypeSyntax ret } || !ret.Keyword.IsKind(SyntaxKind.VoidKeyword) ||
            !method.Modifiers.Any(SyntaxKind.ProtectedKeyword) ||
            !method.Modifiers.Any(methods.Length == 0 ? SyntaxKind.VirtualKeyword : SyntaxKind.OverrideKeyword))
            return null;

        var strings = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var field in cls.Members.OfType<FieldDeclarationSyntax>().Where(f => f.Modifiers.Any(SyntaxKind.ConstKeyword)))
            foreach (var v in field.Declaration.Variables)
                if (v.Initializer?.Value is LiteralExpressionSyntax lit && lit.IsKind(SyntaxKind.StringLiteralExpression))
                    strings.Add(v.Identifier.ValueText, lit.Token.ValueText);

        var ops = new List<UpgradeStep>();
        Dictionary<string, string>? canonicalVars = null;
        if (method.Body is { } body)
        {
            foreach (var statement in body.Statements)
                if (statement is not ExpressionStatementSyntax expr || !AppendOp(expr.Expression)) return null;
        }
        else if (method.ExpressionBody is not { } expression || !AppendOp(expression.Expression))
            return null;
        return ops;

        bool AppendOp(ExpressionSyntax expression)
        {
            if (StripParens(expression) is not InvocationExpressionSyntax call ||
                call.ArgumentList.Arguments is not [var arg] || arg.NameColon != null || arg.RefKindKeyword.RawKind != 0)
                return false;
            var callee = call.Expression;
            if (IsCardMember(callee, "AddKeyword") || IsCardMember(callee, "RemoveKeyword"))
            {
                string member = IsCardMember(callee, "AddKeyword") ? "AddKeyword" : "RemoveKeyword";
                string keyword = ReadEnumMember(StripParens(arg.Expression), "CardKeyword");
                if (Shadows(member) || keyword is not ("Exhaust" or "Ethereal" or "Innate" or "Unplayable" or "Retain" or "Sly"))
                    return false;
                ops.Add(new(member == "AddKeyword" ? UpgradeKind.AddKeyword : UpgradeKind.RemoveKeyword,
                    Keyword: LowerInitial(keyword)));
                return true;
            }
            if (IsMember(callee, "UpgradeBy", out var cost) && IsCardMember(cost, "EnergyCost"))
            {
                if (Shadows("EnergyCost") || !TryReadUpgradeInt(arg.Expression, out int delta)) return false;
                ops.Add(new(UpgradeKind.Energy, delta));
                return true;
            }
            if (IsCardMember(callee, "UpgradeStarCostBy"))
            {
                if (Shadows("UpgradeStarCostBy") || !TryReadUpgradeInt(arg.Expression, out int delta)) return false;
                ops.Add(new(UpgradeKind.Stars, delta));
                return true;
            }
            if (!IsMember(callee, "UpgradeValueBy", out var receiver) || Shadows("DynamicVars") ||
                !TryReadUpgradeNumber(arg.Expression, integerOnly: false, out decimal value))
                return false;

            string key;
            string? expectedType = null;
            if (StripParens(receiver) is MemberAccessExpressionSyntax { Name: IdentifierNameSyntax name } access &&
                IsCardMember(access.Expression, "DynamicVars") && varMembers.TryGetValue(name.Identifier.ValueText, out var memberVar))
                (key, expectedType) = memberVar;
            else if ((ReadUpgradeIndex(receiver, ["DynamicVars"]) ?? ReadUpgradeIndex(receiver, ["this", "DynamicVars"])) is not { } index ||
                !TryEvalString(index, strings, out key))
                return false;

            canonicalVars ??= ReadCanonicalUpgradeVars(UpgradeProperty(cls, "CanonicalVars") ?? UpgradeProperty(cardModel, "CanonicalVars"), strings);
            if (canonicalVars == null || !canonicalVars.TryGetValue(key, out string? type) ||
                (expectedType != null && type != expectedType) || type.StartsWith("Calculated", StringComparison.Ordinal))
                return false;
            // Only the primary flat values are instance fields. Changes to other variables (including
            // calculated components and custom keys) are represented by level-specific play programs.
            switch (key)
            {
                case "Damage" when type == "DamageVar": ops.Add(new(UpgradeKind.Damage, value)); break;
                case "Block" when type == "BlockVar": ops.Add(new(UpgradeKind.Block, value)); break;
                case "Damage" or "Block": return false;
            }
            return true;
        }

        bool Shadows(string member) => cls.Members.Any(m => m switch
        {
            PropertyDeclarationSyntax p => p.Identifier.ValueText == member,
            MethodDeclarationSyntax mth => mth.Identifier.ValueText == member,
            FieldDeclarationSyntax field => field.Declaration.Variables.Any(v => v.Identifier.ValueText == member),
            _ => false
        });
    }

    private static bool IsCardMember(ExpressionSyntax expr, string member) => IsPath(expr, [member]) || IsPath(expr, ["this", member]);

    private static ExpressionSyntax? ReadUpgradeIndex(ExpressionSyntax expr, ReadOnlySpan<string> path) =>
        StripParens(expr) is ElementAccessExpressionSyntax { ArgumentList.Arguments: [var arg] } access &&
        arg.NameColon == null && arg.RefKindKeyword.RawKind == 0 && IsPath(access.Expression, path) ? arg.Expression : null;

    private static bool TryReadUpgradeInt(ExpressionSyntax expression, out int value)
    {
        if (TryReadUpgradeNumber(expression, integerOnly: true, out decimal number) && number is >= int.MinValue and <= int.MaxValue)
        {
            value = (int)number;
            return true;
        }
        value = 0;
        return false;
    }

    private static bool TryReadUpgradeNumber(ExpressionSyntax expression, bool integerOnly, out decimal value)
    {
        expression = StripParens(expression);
        if (expression is LiteralExpressionSyntax lit && lit.IsKind(SyntaxKind.NumericLiteralExpression) &&
            (lit.Token.Value is int || (!integerOnly && lit.Token.Value is long or decimal)))
            return TryEvalDecimalLiteral(lit, out value);
        if (expression is PrefixUnaryExpressionSyntax pre && (pre.IsKind(SyntaxKind.UnaryMinusExpression) || pre.IsKind(SyntaxKind.UnaryPlusExpression)) &&
            TryReadUpgradeNumber(pre.Operand, integerOnly, out value))
        {
            if (pre.IsKind(SyntaxKind.UnaryMinusExpression)) value = -value;
            return true;
        }
        value = 0;
        return false;
    }

    private static Dictionary<string, string>? ReadCanonicalUpgradeVars(PropertyDeclarationSyntax? prop, Dictionary<string, string> strings)
    {
        var vars = new Dictionary<string, string>(StringComparer.Ordinal);
        var getter = prop == null ? null : ReadUpgradeGetter(prop);
        IEnumerable<ExpressionSyntax> elements;
        if (getter is InvocationExpressionSyntax
            {
                Expression: MemberAccessExpressionSyntax { Expression: IdentifierNameSyntax { Identifier.ValueText: "Array" }, Name: GenericNameSyntax empty },
                ArgumentList.Arguments.Count: 0
            } && IsGenericOf(empty, "Empty", "DynamicVar"))
            return vars;
        if (getter is not ObjectCreationExpressionSyntax { Type: GenericNameSyntax collection, Initializer: null,
                ArgumentList.Arguments: [ArgumentSyntax { NameColon: null } arg] })
            return null;
        if (IsGenericOf(collection, "_003C_003Ez__ReadOnlySingleElementList", "DynamicVar"))
            elements = [arg.Expression];
        else if (IsGenericOf(collection, "_003C_003Ez__ReadOnlyArray", "DynamicVar") &&
                 arg.Expression is ArrayCreationExpressionSyntax { Type.ElementType: IdentifierNameSyntax { Identifier.ValueText: "DynamicVar" }, Initializer: { } array })
            elements = array.Expressions;
        else return null;

        foreach (var element in elements)
        {
            ExpressionSyntax expr = StripParens(element);
            while (expr is InvocationExpressionSyntax { Expression: MemberAccessExpressionSyntax { Name: IdentifierNameSyntax method } member } &&
                   method.Identifier.ValueText is "WithMultiplier" or "FromOsty")
                expr = StripParens(member.Expression);
            if (expr is not ObjectCreationExpressionSyntax { Initializer: null, ArgumentList.Arguments: { } args } obj || HasNamedArguments(args))
                return null;

            string type = obj.Type.ToString();
            // These constructor families in Core.Localization.DynamicVars determine the registry key.
            string? key = obj.Type switch
            {
                IdentifierNameSyntax { Identifier.ValueText: "DamageVar" or "BlockVar" or "OstyDamageVar" } when args.Count == 2 => type[..^3],
                IdentifierNameSyntax { Identifier.ValueText: "DamageVar" or "BlockVar" or "OstyDamageVar" } when args.Count == 3 => ExplicitKey(),
                IdentifierNameSyntax { Identifier.ValueText: "CalculatedDamageVar" or "CalculatedBlockVar" or
                    "CalculationBaseVar" or "CalculationExtraVar" or "ExtraDamageVar" } when args.Count == 1 => type[..^3],
                IdentifierNameSyntax { Identifier.ValueText: "CardsVar" or "EnergyVar" or "ForgeVar" or "GoldVar" or "HealVar" or
                    "HitCountVar" or "HpLossVar" or "MaxHpVar" or "RepeatVar" or "StarsVar" or "SummonVar" or "IfUpgradedVar" } =>
                    args.Count == 1 ? type[..^3] : args.Count == 2 ? ExplicitKey() : null,
                IdentifierNameSyntax { Identifier.ValueText: "DynamicVar" or "IntVar" } when args.Count == 2 => ExplicitKey(),
                IdentifierNameSyntax { Identifier.ValueText: "CalculatedVar" or "CalculatedHitCountVar" } when args.Count == 1 => ExplicitKey(),
                GenericNameSyntax { Identifier.ValueText: "PowerVar", TypeArgumentList.Arguments: [IdentifierNameSyntax power] } =>
                    args.Count == 1 ? power.Identifier.ValueText : args.Count == 2 ? ExplicitKey() : null,
                _ => null
            };
            if (key == null || !vars.TryAdd(key, type)) return null;

            string? ExplicitKey() => TryEvalString(args[0].Expression, strings, out string name) ? name : null;
        }
        return vars;
    }

    private static bool IsGenericOf(GenericNameSyntax name, string type, string elementType) =>
        name is { TypeArgumentList.Arguments: [IdentifierNameSyntax arg] } &&
        name.Identifier.ValueText == type && arg.Identifier.ValueText == elementType;

    private static string LowerInitial(string name) => char.ToLowerInvariant(name[0]) + name[1..];

    private static string RenderCardUpgradesLean(List<UpgradeSpec> specs)
    {
        var sb = new StringBuilder();
        sb.AppendLine("/- AUTO-GENERATED by `tools/Sts2AstExtractor` from the card upgrade definitions in `reference/sts2`.");
        sb.AppendLine("   An inner `none` is an unsupported upgrade; `some []` has no modeled instance changes. -/");
        sb.AppendLine("import Sts2Model.Catalog.CardUpgradeTypes");
        sb.AppendLine();
        sb.AppendLine("namespace Sts2Model.Catalog");
        sb.AppendLine("open Sts2Model.Core");
        sb.AppendLine();
        var chunks = Chunk(specs, ChunkSize);
        for (int i = 0; i < chunks.Count; i++)
        {
            sb.AppendLine($"private def upgradeChunk{i} (entry : String) : Option (Nat × Option (List UpgradeInstruction)) :=");
            sb.AppendLine("  match entry with");
            foreach (var spec in chunks[i])
            {
                string ops = spec.Ops == null ? "none" : $"some [{string.Join(", ", spec.Ops.Select(LeanUpgradeStep))}]";
                sb.AppendLine($"  | {LeanStr(spec.Entry)} => some ({spec.MaxLevel.ToString(CultureInfo.InvariantCulture)}, {ops})");
            }
            sb.AppendLine("  | _ => none");
            sb.AppendLine();
        }
        sb.AppendLine("/-- Known upgrade cap, plus modeled instance writes when the source program is supported. -/");
        sb.AppendLine("def cardUpgradeSpec (entry : String) : Option (Nat × Option (List UpgradeInstruction)) :=");
        Dispatch(0, chunks.Count, "  ");
        sb.AppendLine();
        sb.AppendLine("end Sts2Model.Catalog");
        return sb.ToString();

        void Dispatch(int lo, int hi, string indent)
        {
            // Each small string match is independently elaborated. Select it in logarithmic comparisons.
            if (hi - lo == 1)
            {
                sb.AppendLine($"{indent}upgradeChunk{lo} entry");
                return;
            }
            int mid = lo + (hi - lo) / 2;
            sb.AppendLine($"{indent}if String.compare entry {LeanStr(chunks[mid][0].Entry)} == .lt then");
            Dispatch(lo, mid, indent + "  ");
            sb.AppendLine($"{indent}else");
            Dispatch(mid, hi, indent + "  ");
        }
    }

    private static string LeanUpgradeStep(UpgradeStep op) => op.Kind switch
    {
        UpgradeKind.Energy or UpgradeKind.Stars => $".{LowerInitial(op.Kind.ToString())} {LeanInt((int)op.Delta)}",
        UpgradeKind.Damage or UpgradeKind.Block => $".{LowerInitial(op.Kind.ToString())} {LeanUpgradeDec(op.Delta)}",
        UpgradeKind.AddKeyword or UpgradeKind.RemoveKeyword => $".{LowerInitial(op.Kind.ToString())} .{op.Keyword}",
        _ => throw new ArgumentOutOfRangeException(nameof(op))
    };

    private static string LeanUpgradeDec(decimal value)
    {
        // Decimal can have a mantissa wider than the old generated combat data formatter's Int64.
        string raw = Math.Abs(value).ToString("0.############################", CultureInfo.InvariantCulture);
        int dot = raw.IndexOf('.');
        string digits = dot < 0 ? raw : raw.Replace(".", "", StringComparison.Ordinal).TrimStart('0');
        string signed = value < 0 ? $"(-{digits})" : digits;
        return dot < 0 ? $"(Dec.ofInt {signed})" : $"(Dec.ofScaled {signed} {raw.Length - dot - 1})";
    }

    private static string RenderCardUpgradesCs(List<UpgradeSpec> specs)
    {
        var sb = new StringBuilder();
        sb.AppendLine("// AUTO-GENERATED by tools/Sts2AstExtractor from the card upgrade definitions in reference/sts2.");
        sb.AppendLine("#nullable enable");
        sb.AppendLine("using System;");
        sb.AppendLine("using System.Collections.Generic;");
        sb.AppendLine();
        sb.AppendLine("namespace Sts2Oracle;");
        sb.AppendLine();
        sb.AppendLine("internal enum CardUpgradeKind { Energy, Stars, Damage, Block, AddKeyword, RemoveKeyword }");
        sb.AppendLine("internal readonly record struct CardUpgradeOp(CardUpgradeKind Kind, decimal Delta = 0, string Keyword = \"\");");
        sb.AppendLine();
        sb.AppendLine("internal static class CardUpgradeData");
        sb.AppendLine("{");
        sb.AppendLine("    internal static readonly Dictionary<string, (int MaxLevel, CardUpgradeOp[]? Ops)> Specs = new(StringComparer.Ordinal)");
        sb.AppendLine("    {");
        foreach (var spec in specs)
        {
            string ops = spec.Ops == null ? "null" : $"[{string.Join(", ", spec.Ops.Select(CsUpgradeStep))}]";
            sb.AppendLine($"        [{CsStr(spec.Entry)}] = ({spec.MaxLevel.ToString(CultureInfo.InvariantCulture)}, {ops}),");
        }
        sb.AppendLine("    };");
        sb.AppendLine("}");
        return sb.ToString();

        static string CsUpgradeStep(UpgradeStep op) =>
            $"new(CardUpgradeKind.{op.Kind}, {(op.Keyword.Length == 0 ? CsDecimal(op.Delta) : $"Keyword: {CsStr(op.Keyword)}")})";
    }
}
