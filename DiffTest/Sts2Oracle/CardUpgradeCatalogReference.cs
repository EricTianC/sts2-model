using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private static string EvalCardUpgradeSpec(string entry)
    {
        if (!CardUpgradeData.Specs.TryGetValue(entry, out var spec))
            return "missing";
        string ops = spec.Ops == null ? "unsupported" : string.Join(',', spec.Ops.Select(Show));
        return $"{spec.MaxLevel.ToString(CultureInfo.InvariantCulture)}|{ops}";

        static string Show(CardUpgradeOp op) => op.Kind switch
        {
            CardUpgradeKind.AddKeyword => $"add:{op.Keyword}",
            CardUpgradeKind.RemoveKeyword => $"remove:{op.Keyword}",
            _ => $"{op.Kind.ToString().ToLowerInvariant()}:{op.Delta.ToString("0.############################", CultureInfo.InvariantCulture)}"
        };
    }
}
