using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private sealed record TunnelerState(int Health, int HeroHealth = 70, int Block = 0,
        bool Burrowed = false, string Intent = "BITE_MOVE", string LastMove = "");

    // Tunneler.cs:40–54,69–103,132–146; Creature.StunInternal installs a separate STUNNED move.
    private static TunnelerState TunnelerTurn(TunnelerState state, int ascension) => state.Intent switch
    {
        "BITE_MOVE" => state with { HeroHealth = Math.Max(0, state.HeroHealth - (ascension >= 9 ? 15 : 13)),
            LastMove = state.Intent, Intent = "BURROW_MOVE" },
        "BURROW_MOVE" => state with { Burrowed = true, Block = state.Block + (ascension >= 8 ? 37 : 32),
            LastMove = state.Intent, Intent = "FROM_BELOW_MOVE" },
        "FROM_BELOW_MOVE" => state with { HeroHealth = Math.Max(0, state.HeroHealth - (ascension >= 9 ? 28 : 24)),
            LastMove = state.Intent },
        "STUNNED" => state with { LastMove = state.Intent, Intent = "BITE_MOVE" },
        _ => throw new InvalidOperationException("unknown Tunneler move"),
    };

    // CreatureCmd.Damage and LoseBlock both call AfterBlockBroken; the latter has no HP loss.
    private static TunnelerState TunnelerHit(TunnelerState state, int damage, bool onlyBlock = false)
    {
        int blocked = Math.Min(state.Block, damage);
        int remaining = state.Block - blocked;
        int health = onlyBlock ? state.Health : Math.Max(0, state.Health - (damage - blocked));
        if (remaining != 0 || blocked == 0 || !state.Burrowed)
            return state with { Block = remaining, Health = health };
        return state with { Block = 0, Burrowed = false, Health = health,
            Intent = health == 0 ? state.Intent : "STUNNED" };
    }

    private static TunnelerState TunnelerStrikes(TunnelerState state, int count)
    {
        for (int i = 0; i < count && state.Health > 0; i++)
            state = TunnelerHit(state, 9); // StrikeSilent.cs: OnUpgrade adds 3 to the base 6.
        return state;
    }

    private static string EvalTunneler(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        var start = new TunnelerState((ascension >= 8 ? 92 : 87) + niche.NextInt(1));
        var bite = TunnelerTurn(TunnelerStrikes(start, 3), ascension);
        var armor = TunnelerTurn(TunnelerStrikes(bite, 3), ascension);
        var partial = TunnelerStrikes(armor, 3);
        var below = TunnelerTurn(partial, ascension);
        var unbroken = TunnelerTurn(below, ascension);
        var exact = TunnelerHit(below, below.Block, onlyBlock: true);
        // PowerCmd removes the listener before BurrowedPower calls LoseBlock with a null breaker.
        var removed = TunnelerHit(below with { Burrowed = false }, 999999999, onlyBlock: true);
        var broken = TunnelerStrikes(below, 3);
        var stun = TunnelerTurn(broken, ascension);
        var nextBite = TunnelerTurn(TunnelerStrikes(stun, 1), ascension);
        var final = TunnelerStrikes(nextBite, 3);
        static string Stunned(TunnelerState state) => state.Intent == "STUNNED" ? "true" : "false";
        return $"{start.Health}:{niche.Counter}|{bite.HeroHealth}:{armor.Block}:{(armor.Burrowed ? 1 : 0)}|" +
            $"{partial.Block}:{below.Block}:{below.Health}:{below.HeroHealth}|" +
            $"{unbroken.HeroHealth}:{(unbroken.HeroHealth > 0 ? "ongoing" : "defeat")}|" +
            $"{exact.Block}:{exact.Health}:{Stunned(exact)}|{removed.Block}:{removed.Health}:{Stunned(removed)}|" +
            $"{broken.Block}:{broken.Health}:{broken.Intent}|{stun.HeroHealth}:{stun.LastMove}:{stun.Intent}|" +
            $"{nextBite.HeroHealth}:{nextBite.LastMove}|{(final.Health == 0 ? "rewards" : "combat")}:{final.HeroHealth}:{(final.Health == 0 ? 12 : 0)}";
    }
}
