using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private static readonly HashSet<string> NonupeipePool = new(StringComparer.Ordinal)
    {
        "BLESSED_ANTLER", "BRILLIANT_SCARF", "DELICATE_FROND", "DIAMOND_DIADEM", "FUR_COAT",
        "GLITTER", "JEWELRY_BOX", "LOOMING_FRUIT", "SIGNET_RING"
    };

    // Nonupeipe.cs:36–49,144–154: choose three from one pool, never repeat an object.
    private static bool NonupeipeOffers(string[] offers, int eligibleSwiftCards) =>
        offers.Length == 3 && offers.Distinct(StringComparer.Ordinal).Count() == 3 &&
        offers.All(relic => NonupeipePool.Contains(relic) || (relic == "BEAUTIFUL_BRACELET" && eligibleSwiftCards >= 4));

    private static string EvalNonupeipe(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        int hp = 31 + (int)((70 - 31) * (ascension >= 2 ? 0.8m : 1m));
        string[] offers = ["DIAMOND_DIADEM", "BEAUTIFUL_BRACELET", "BLESSED_ANTLER"];
        string[] more = ["BRILLIANT_SCARF", "GLITTER", "DIAMOND_DIADEM"];
        string[] repeated = [offers[0], offers[0], offers[2]];
        (int Id, bool Enchanted)[] deck = [(1, false), (2, false), (3, false), (4, false), (5, true), (6, true)];
        var eligible = deck.Where(card => !card.Enchanted).Select(card => card.Id).ToList();
        int count = eligible.Count;
        static string Bits(params bool[] flags) => string.Concat(flags.Select(b => b ? '1' : '0'));
        string validity = Bits(NonupeipeOffers(offers, count), NonupeipeOffers(offers.Reverse().ToArray(), count),
            NonupeipeOffers(repeated, count), NonupeipeOffers(offers, 4), NonupeipeOffers(offers, 3), NonupeipeOffers(more, count));
        static bool Enter(int act, bool visited, bool modified, string[] choices, int count) =>
            act == 3 && !visited && !modified && NonupeipeOffers(choices, count);
        static bool Leave(bool chosen) => chosen;
        static bool Choose(bool chosen, int index, string[] choices, bool hasNonCombatStream = true) =>
            !chosen && index >= 0 && index < choices.Length && (choices[index] switch
            {
                "DIAMOND_DIADEM" or "BLESSED_ANTLER" or "GLITTER" => true,
                "BEAUTIFUL_BRACELET" => hasNonCombatStream,
                _ => false
            });
        string rejected = Bits(!Enter(2, false, false, offers, count), !Enter(3, false, false, repeated, count),
            !Leave(false), !Choose(false, 3, offers), !Choose(false, 0, more), !Choose(true, 1, offers),
            !Enter(3, false, true, offers, count), !Enter(3, true, false, offers, count), !Choose(false, 1, offers, false));
        var braceletStream = new RngOracle(9);
        // BeautifulBracelet.cs:31–37: TakeRandom shuffles using a child seed, and preserves deck positions.
        var swift = RngOracle.UnstableShuffleGeneric(eligible, braceletStream).Take(4).Order();
        // DiamondDiadem.cs:24–30, BlessedAntler.cs:36–55, Aeonglass.cs:48,126–131.
        int block = 20, blur = 1, afterEbb = hp - Math.Max(0, (ascension >= 9 ? 26 : 22) - block);
        int dazed = 3, energy = 3 + 1;
        var shuffle = new RngOracle(unchecked(43UL + HashNativeStreamName("shuffle"u8)));
        _ = shuffle.NextUnsignedLong();
        for (int i = 0; i < dazed; i++) _ = shuffle.NextInt(6 + i + 1);
        // Glitter.cs:18–35: an eligible new reward card receives Glam amount one.
        return $"{hp}:{hp - 31}:1|{validity}|{rejected}|{string.Join(',', swift)}:{braceletStream.Counter}|" +
            $"{block}:{blur}:{afterEbb}|{energy}:{dazed}:{shuffle.Counter}|GLAM:1";
    }
}
