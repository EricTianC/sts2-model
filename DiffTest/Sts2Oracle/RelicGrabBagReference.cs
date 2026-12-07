namespace Sts2Oracle;

public static partial class Program
{
    private static string EvalRelicBagRemove()
    {
        var deques = new List<string>[] { new() { "A", "B", "A", "B" }, new() { "C", "A" },
            new() { "A", "A" }, new() { "D", "A" } };
        var fallback = new List<string> { "A", "B" };
        // RelicGrabBag.Remove iterates the rarity deques, not _mpFallbackDequeue.
        foreach (var deque in deques) deque.RemoveAll(static entry => entry == "A");
        // For a rare request (with refresh disabled), only Rare precedes the fallback.
        var available = deques[2].Count > 0 ? deques[2] : fallback;
        return $"{string.Join(';', deques.Select(static entries => string.Join(',', entries)))}|" +
            $"{string.Join(',', fallback)}|{available[0]}|{available[^1]}";
    }
}
