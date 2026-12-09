using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private sealed record Sandpit(int Target, int Amount);

    // AfterRemoved: the owner and its target must be alive; kill that player then only their Osty.
    private static void RemovedSandpit(int ownerHealth, Sandpit power, int[] health, IReadOnlyList<(int Id, int Owner, bool Osty)> pets)
    {
        if (ownerHealth == 0 || health[power.Target] == 0) return;
        health[power.Target] = 0;
        foreach (var (id, owner, osty) in pets)
            if (owner == power.Target && osty) health[id] = 0;
    }

    private static string SandpitTargets()
    {
        Sandpit first = new(1, 1), second = new(3, 2);
        // FranticEscape chooses the first instance targeting the acting player.
        var powers = new[] { first, second }.Select(power => power.Target == 3 ? power with { Amount = power.Amount + 1 } : power).ToArray();
        var pets = new[] { (4, 1, true), (5, 1, false), (6, 3, true) };
        int[] health = [0, 70, 0, 70, 7, 7, 7];
        int[] after = (int[])health.Clone();
        int[] ticked = powers.Select(power => power.Amount - 1).ToArray();
        for (int i = 0; i < powers.Length; i++)
            if (ticked[i] == 0) RemovedSandpit(321, powers[i], after, pets);
        RemovedSandpit(0, first, health, pets);
        return $"{powers[0].Amount}:{powers[1].Amount}>{ticked[0]}:{ticked[1]}:{after[1]},{after[3]},{after[4]},{after[5]},{after[6]}:{health[1]}";
    }

    private static string EvalInsatiable(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        int ownerHealth = (ascension >= 8 ? 341 : 321) + niche.NextInt(1);
        var shuffle = new RngOracle(unchecked(43UL + HashNativeStreamName("shuffle"u8)));
        // One parent word for UnstableShuffle; all originals are identical in this vector.
        _ = shuffle.NextUnsignedLong();
        var draw = Enumerable.Repeat('x', 11).ToList();
        var discard = Enumerable.Repeat('x', 7).ToList();
        // TheInsatiable.cs:139–148; CardPileCmd.cs:507–511.
        for (int i = 0; i < 6; i++)
        {
            var pile = i < 3 ? draw : discard;
            pile.Insert(shuffle.NextInt(pile.Count + 1), (char)('1' + i));
        }
        string placements = $"{string.Concat(draw)}:{string.Concat(discard)}";

        int hp = 70;
        int amount = 0;
        string? escaped = null;
        string[] cycle = ["LIQUIFY_GROUND_MOVE", "THRASH_MOVE", "LUNGING_BITE_MOVE", "SALIVATE_MOVE", "THRASH_MOVE_2"];
        var health = new List<int>();
        var counters = new List<int>();
        var moves = new List<string>();
        for (int turn = 0; turn < cycle.Length; turn++)
        {
            if (amount > 0 && --amount == 0)
            {
                int[] victim = [0, hp];
                RemovedSandpit(ownerHealth, new Sandpit(1, 0), victim, []);
                hp = victim[1];
                break;
            }
            switch (cycle[turn])
            {
                case "LIQUIFY_GROUND_MOVE": amount = 4; break;
                case "THRASH_MOVE": hp -= 2 * (ascension >= 9 ? 9 : 8); break;
                case "LUNGING_BITE_MOVE": hp -= ascension >= 9 ? 31 : 28; break;
            }
            health.Add(hp);
            counters.Add(amount);
            moves.Add(cycle[turn]);
            var hand = draw.Take(5).ToArray();
            draw.RemoveRange(0, hand.Length);
            if (escaped is null && hand.Any(card => card != 'x'))
            {
                int energy = 3, cost = 1;
                energy -= cost;
                escaped = $"{amount}>{amount + 1}:{cost + 1}:{energy}";
            }
        }
        int delayed = health[^1] - 2 * (ascension >= 9 ? 9 + 3 : 8 + 2);
        return $"{ownerHealth}:{niche.Counter}|{placements}|6:{shuffle.Counter}|{string.Join(',', health)}|" +
            $"{string.Join(',', counters)}|{string.Join(',', moves)}|{escaped}|{(hp == 0 ? "defeat" : "ongoing")}:{hp}|" +
            $"{(delayed > 0 ? "combat" : "defeat")}:{Math.Max(0, delayed)}|{SandpitTargets()}";
    }
}
