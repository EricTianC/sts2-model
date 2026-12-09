using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private readonly record struct RunRelicCard(int Id, bool Defend = false, bool Unplayable = false,
        string Enchantment = "-");

    private static string EvalRunRelics(string[] fields) => fields[1] switch
    {
        "obtain" => EvalRunRelicPickup(fields[2]),
        "visit" => EvalRunRelicVisit(fields[2]),
        "ancient" => EvalResolvedAncient(),
        "encounter" => EvalSilentEncounterHp("43", fields[2] == "overlap"),
        _ => throw new FormatException("Invalid run relic vector."),
    };

    private static string EvalSilentEncounterHp(string seedStr, bool overlap = false)
    {
        ulong seed = ulong.Parse(seedStr, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(seed + HashNativeStreamName("niche"u8)));
        int Choose(int minimum, int maximum, params int[] currentSide)
        {
            var candidates = Enumerable.Range(minimum, maximum - minimum + 1).ToHashSet();
            candidates.ExceptWith(currentSide);
            return candidates.Count == 0 ? minimum + niche.NextInt(maximum - minimum + 1)
                : candidates.ElementAt(niche.NextInt(candidates.Count));
        }
        if (overlap)
        {
            int first = Choose(42, 42);
            int second = Choose(42, 43, first);
            int third = Choose(42, 42, first, second);
            return $"{first},{second},{third}|{niche.Counter}";
        }
        int calcified = Choose(38, 41);
        int seapunk = Choose(44, 46, calcified);
        int sculptor = Choose(162, 162);
        int laterSeapunk = Choose(44, 46);
        return $"{calcified},{seapunk}|{sculptor}|{laterSeapunk}|{niche.Counter}";
    }

    private static string EvalResolvedAncient()
    {
        // AncientEventModel.BeforeEventStarted; Pael and Nonupeipe GenerateInitialOptions.
        static int Heal(int ascension, int hp) => (int)(hp + (70 - hp) * (ascension >= 2 ? 0.8m : 1m));
        static string Bits(params bool[] flags) => string.Concat(flags.Select(x => x ? '1' : '0'));
        static bool Claw(int eligible) => eligible >= 3;
        static bool Tooth(int deckSize, int eternal) => deckSize - eternal >= 5;
        static bool Legion(bool addsPet, bool hasEgg) => !addsPet && !hasEgg;
        static bool Bracelet(int eligible, params string[] offers) =>
            offers.Distinct().Count() == 3 && (!offers.Contains("BEAUTIFUL_BRACELET") || eligible >= 4);
        string[] offers = ["DIAMOND_DIADEM", "BEAUTIFUL_BRACELET", "BLESSED_ANTLER"];
        return $"{Heal(1, 31)},{Heal(2, 31)},{Heal(2, 70)}|" +
            Bits(Claw(3), Claw(2), Tooth(5, 0), Tooth(5, 1), Legion(false, false), Legion(false, true), Legion(true, false)) + "|" +
            Bits(Bracelet(4, offers), Bracelet(3, offers), Bracelet(5, offers[0], offers[0], offers[2]));
    }

    private static string EvalRunRelicPickup(string mode)
    {
        const string bracelet = "BEAUTIFUL_BRACELET";
        string relic = mode switch
        {
            "claw" => "PAELS_CLAW",
            "bracelet" or "bracelet-empty" or "bracelet-missing" => bracelet,
            "kifuda" or "duplicate" => "KIFUDA",
            "pearl" => "GOLDEN_PEARL",
            "tress" => "SILKEN_TRESS",
            _ => throw new FormatException("Invalid relic pickup fixture."),
        };
        List<RunRelicCard> deck = mode == "bracelet-empty" ? [] :
            [new(1), new(2, true), new(7, true, true), new(3, true), new(4), new(5, true), new(6), new(8, true, Enchantment: "SWIFT:2")];
        if (mode == "claw") deck.Add(new(9, true));
        List<string> owned = ["RING_OF_THE_SNAKE"], shared = [relic, "PAELS_BLOOD"];
        // RelicCmd.Obtain: append and remove from the grab bag before AfterObtained.
        owned.Add(relic);
        shared.RemoveAll(entry => entry == relic);
        int gold = 69;
        const int initialCounter = 7;
        var rng = new RngOracle(1);
        var eligible = deck.Where(c => !c.Unplayable && c.Enchantment == "-").ToList();
        switch (relic)
        {
            case "PAELS_CLAW":
                // PaelsClaw.AfterObtained uses Goopy.CanEnchant, not its displayed card count.
                Enchant(eligible.Where(c => c.Defend), "GOOPY:1!");
                break;
            case bracelet:
                if (mode == "bracelet-missing") return "ERR:missing player non-combat generation RNG";
                Enchant(RngOracle.UnstableShuffleGeneric(eligible, rng).Take(4), "SWIFT:2");
                break;
            case "KIFUDA":
                // CardSelectCmd.FromDeckForEnchantment and Kifuda's 0–3 selection preference.
                int[] ids = mode == "duplicate" ? [6, 6] : [6, 2];
                if (ids.Length > 3 || ids.Distinct().Count() != ids.Length || !ids.All(id => eligible.Any(c => c.Id == id)))
                    return "ERR:invalid deck enchantment selection";
                Enchant(eligible.Where(c => ids.Contains(c.Id)), "ADROIT:3");
                break;
            case "GOLDEN_PEARL": gold += 150; break;
            case "SILKEN_TRESS": gold -= gold; break;
        }
        return $"{string.Join(',', owned)}|{string.Join(',', shared)}|{gold}|{initialCounter + rng.Counter}:{rng.State.Clone().NextULongInner()}|" +
            string.Join(',', deck.Select(c => $"{c.Id}@{c.Enchantment}"));

        void Enchant(IEnumerable<RunRelicCard> selected, string enchantment)
        {
            foreach (var card in selected)
            {
                int index = deck.FindIndex(c => c.Id == card.Id);
                deck[index] = card with { Enchantment = enchantment };
            }
        }
    }

    private static string EvalRunRelicVisit(string mode)
    {
        bool active = mode != "inactive", crucibleMelted = mode == "melted";
        int visits = 0, lamp = 1;
        const int upgradesUsed = 3;
        var result = new List<string>();
        foreach (bool treasure in new[] { true, false, true })
        {
            // SilverCrucible.AfterRoomEntered, LavaLamp.AfterRoomEntered, then ShouldGenerateTreasure.
            if (active)
            {
                lamp = 0;
                if (treasure && !crucibleMelted) visits++;
            }
            bool allow = !active || crucibleMelted || visits > 1;
            result.Add($"{(allow ? 1 : 0)}:{visits}:{upgradesUsed}:{lamp}");
        }
        return string.Join(',', result);
    }
}
