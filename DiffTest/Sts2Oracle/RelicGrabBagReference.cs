namespace Sts2Oracle;

public static partial class Program
{
    private static string EvalRelicBagRemove()
    {
        var deques = new List<string>[] { new() { "A", "B", "H", "A", "B" }, new() { "C", "A" },
            new() { "A", "A" }, new() { "D", "A" }, new() { "A", "E" }, new() { "F", "A" } };
        var fallback = new List<string> { "A", "B" };
        // RelicGrabBag.Remove iterates the rarity deques, not _mpFallbackDequeue.
        foreach (var deque in deques) deque.RemoveAll(static entry => entry == "A");
        // For a rare request (with refresh disabled), only Rare precedes the fallback.
        var available = deques[2].Count > 0 ? deques[2] : fallback;
        var remaining = string.Join(';', deques.Select(static entries => string.Join(',', entries)));
        // Shop, Common, Uncommon, Rare, then MP fallback. Search from the last eligible entry.
        var eligibleDeque = new[] { deques[3], deques[0], deques[1], deques[2], fallback }
            .First(d => d.Any(static id => id is "B" or "C"));
        int index = eligibleDeque.FindLastIndex(static id => id is "B" or "C");
        string picked = eligibleDeque[index];
        eligibleDeque.RemoveAt(index);
        return $"{remaining}|{string.Join(',', fallback)}|{available[0]}|{available[^1]}|" +
            $"{deques[4][0]},{deques[5][^1]}|{picked}:{string.Join(',', deques[0])}:{string.Join(',', deques[3])}";
    }
}
