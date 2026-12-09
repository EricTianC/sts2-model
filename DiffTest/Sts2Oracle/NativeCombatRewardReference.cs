using System.Globalization;
using System.Text;

namespace Sts2Oracle;

public static partial class Program
{
    private enum NativeRewardRarity { Basic, Common, Uncommon, Rare, Ancient }

    private readonly record struct NativeRewardEntry(string Entry, NativeRewardRarity Rarity,
        NativeRewardEpoch Epoch = NativeRewardEpoch.None, bool MultiplayerOnly = false, bool Upgradable = true)
    {
        public bool IsAvailable(NativeRewardEpoch unlocks) => !MultiplayerOnly && (unlocks & Epoch) == Epoch;
    }

    // Ordered, already eligible fixture pools; these are not the full native pools.
    private static readonly NativeRewardEntry[] NativeRewardCards =
    [
        new("ACCELERANT", NativeRewardRarity.Uncommon),
        new("ADRENALINE", NativeRewardRarity.Rare),
        new("AFTERIMAGE", NativeRewardRarity.Rare),
        new("BACKFLIP", NativeRewardRarity.Common),
        new("BOUNCING_FLASK", NativeRewardRarity.Uncommon),
        new("BUBBLE_BUBBLE", NativeRewardRarity.Uncommon),
        new("CORROSIVE_WAVE", NativeRewardRarity.Rare),
        new("DAGGER_SPRAY", NativeRewardRarity.Common),
        new("DEADLY_POISON", NativeRewardRarity.Common),
        new("ENVENOM", NativeRewardRarity.Rare),
    ];

    private static readonly NativeRewardEntry[] NativeRewardPotions =
    [
        new("BEETLE_JUICE", NativeRewardRarity.Rare),
        new("BLOCK_POTION", NativeRewardRarity.Common),
        new("ENERGY_POTION", NativeRewardRarity.Common),
        new("FRUIT_JUICE", NativeRewardRarity.Rare),
        new("POISON_POTION", NativeRewardRarity.Common),
        new("POWDERED_DEMISE", NativeRewardRarity.Uncommon),
        new("VULNERABLE_POTION", NativeRewardRarity.Common),
    ];

    private static string EvalNativeRewardLine(string[] f) => f[1] switch
    {
        "nativeRewards" => EvalNativeCombatRewards(f),
        "nativePotionEdges" => EvalNativePotionEdges(f[2]),
        "nativeRewardUpgrade" => EvalNativeRewardUpgrade(f[2], f[3]),
        "silentPool" => EvalSilentRewardPool(f[2]),
        "silentNativeRewards" => EvalSilentNativeRewards(f),
        _ => throw new FormatException($"Invalid NATIVE_REWARD subcommand '{f[1]}'."),
    };

    private static string EvalNativeCombatRewards(string[] f)
    {
        ulong seed = ulong.Parse(f[2], CultureInfo.InvariantCulture);
        var cardPool = f.Length > 4 && f[4] == "thin"
            ? NativeRewardCards.Where(c => c.Rarity != NativeRewardRarity.Rare || c.Entry == "ADRENALINE").ToArray()
            : NativeRewardCards;
        return RollNativeCombatRewards(seed, f[3], cardPool, NativeRewardPotions, NativeRewardEpoch.None);
    }

    private static string RollNativeCombatRewards(ulong seed, ReadOnlySpan<char> schedule,
        ReadOnlySpan<NativeRewardEntry> cardPool, ReadOnlySpan<NativeRewardEntry> potionPool,
        NativeRewardEpoch unlocks)
    {
        // PlayerRngSet.CreateRng, Rng(ulong, string), and PlayerOddsSet: both odds use Rewards.
        var rng = new RngOracle(unchecked(seed + HashNativeStreamName("rewards"u8)));
        float potionOdds = 0.4f;
        float cardOdds = -0.05f;
        var result = new StringBuilder();
        foreach (Range range in schedule.Split(','))
        {
            ReadOnlySpan<char> token = schedule[range];
            if (result.Length != 0)
                result.Append('|');

            // RewardsSet.WithRewardsFromRoom skips the final boss before generating default rewards.
            if (token is "z2")
            {
                result.Append("-:-:-");
            }
            else
            {
                var (actIndex, boss, forcePotion) = token switch
                {
                    ['m', >= '0' and <= '2'] => (token[1] - '0', false, false),
                    ['f', >= '0' and <= '2'] => (token[1] - '0', false, true),
                    ['b', '0' or '1'] => (token[1] - '0', true, false),
                    _ => throw new FormatException($"Invalid native reward round '{token}'."),
                };

                // RewardsSet.GenerateRewardsFor rolls for a potion while assembling the list;
                // GenerateWithoutOffering then populates the gold, optional potion, and cards in order.
                bool hasPotion = forcePotion || RollNativeRewardPotion(rng, ref potionOdds);
                // EncounterModel.Min/MaxGoldReward and GoldReward.Populate, including NextInt(100, 101).
                int minGold = boss ? 100 : 10;
                int maxGold = boss ? 100 : 20;
                int gold = minGold + rng.NextInt(maxGold + 1 - minGold);
                string potion = hasPotion ? PopulateNativeRewardPotion(rng, potionPool, unlocks) : "-";
                result.Append(CultureInfo.InvariantCulture, $"{gold}:{potion}:");
                AppendNativeRewardCards(result, rng, cardPool, unlocks, boss, actIndex, ref cardOdds);
            }

            result.Append(CultureInfo.InvariantCulture,
                $":{BitConverter.SingleToUInt32Bits(potionOdds)}:{BitConverter.SingleToUInt32Bits(cardOdds)}:{rng.Counter}");
        }
        return result.ToString();
    }

    private static bool RollNativeRewardPotion(RngOracle rng, ref float odds) =>
        RollPotionRewardFromSample(rng.NextFloat(), false, ref odds);

    private static string EvalNativePotionEdges(string samples) =>
        string.Join('|', samples.Split(',').Select(word =>
        {
            float sample = BitConverter.UInt32BitsToSingle(uint.Parse(word, CultureInfo.InvariantCulture));
            string rarity = sample <= 0.1f ? "rare" : sample <= 0.35f ? "uncommon" : "common";
            return $"{rarity}:{FormatPotionRewardOdds(sample, false)}:{FormatPotionRewardOdds(sample, true)}";
        }));

    private static string PopulateNativeRewardPotion(RngOracle rng,
        ReadOnlySpan<NativeRewardEntry> pool, NativeRewardEpoch unlocks)
    {
        // PotionReward.Populate -> PotionFactory.CreateRandomPotions(OutOfCombat) -> Rng.NextItem.
        float sample = rng.NextFloat();
        NativeRewardRarity rarity = sample <= 0.1f ? NativeRewardRarity.Rare
            : sample <= 0.35f ? NativeRewardRarity.Uncommon : NativeRewardRarity.Common;
        Span<int> candidates = stackalloc int[pool.Length];
        int count = CollectNativeRewardCandidates(pool, unlocks, rarity, candidates);
        return pool[candidates[rng.NextInt(count)]].Entry;
    }

    private static void AppendNativeRewardCards(StringBuilder result, RngOracle rng,
        ReadOnlySpan<NativeRewardEntry> pool, NativeRewardEpoch unlocks, bool boss, int actIndex, ref float odds)
    {
        // CardCreationOptions.ForRoom and CardReward.Populate -> CardFactory.CreateForReward.
        Span<int> candidates = stackalloc int[pool.Length];
        const int choiceCount = 3;
        Span<int> excluded = stackalloc int[choiceCount];
        for (int choice = 0; choice < choiceCount; choice++)
        {
            // CardRarityOdds.Roll updates pity on the rolled rarity, before fallback.
            float sample = rng.NextFloat();
            float rareThreshold = boss ? 1f : 0.03f + odds;
            float uncommonThreshold = (boss ? 0f : 0.37f) + rareThreshold;
            NativeRewardRarity rarity = sample < rareThreshold ? NativeRewardRarity.Rare
                : sample < uncommonThreshold ? NativeRewardRarity.Uncommon : NativeRewardRarity.Common;
            odds = rarity == NativeRewardRarity.Rare ? -0.05f : Math.Min(odds + 0.01f, 0.4f);

            // CardFactory.GetNextAllowedRarity and CardRarityExtensions.GetNextHighestRarityWithWrapping.
            int count;
            while ((count = CollectNativeRewardCandidates(pool, unlocks, rarity, candidates, excluded[..choice])) == 0)
            {
                rarity = rarity switch
                {
                    NativeRewardRarity.Common => NativeRewardRarity.Uncommon,
                    NativeRewardRarity.Uncommon => NativeRewardRarity.Rare,
                    _ => NativeRewardRarity.Common,
                };
            }
            int chosen = candidates[rng.NextInt(count)];
            excluded[choice] = chosen;

            // CardFactory consumes the draw even if the selected card has no upgrade.
            decimal upgradeSample = (decimal)rng.NextFloat();
            ref readonly var card = ref pool[chosen];
            bool upgraded = card.Upgradable && NativeRewardUpgrades(upgradeSample, actIndex, rarity == NativeRewardRarity.Rare);
            if (choice != 0)
                result.Append(',');
            result.Append(card.Entry);
            if (upgraded)
                result.Append('+');
        }
    }

    private static int CollectNativeRewardCandidates(ReadOnlySpan<NativeRewardEntry> pool, NativeRewardEpoch unlocks,
        NativeRewardRarity rarity, Span<int> candidates, ReadOnlySpan<int> excluded = default)
    {
        int count = 0;
        for (int i = 0; i < pool.Length; i++)
            if (pool[i].Rarity == rarity && pool[i].IsAvailable(unlocks) && !excluded.Contains(i))
                candidates[count++] = i;
        return count;
    }

    // CardFactory.RollForUpgrade: inclusive comparison after converting the draw to decimal.
    private static bool NativeRewardUpgrades(decimal sample, int actIndex, bool rare) =>
        sample <= (rare ? 0m : actIndex * 0.25m);

    private static string EvalNativeRewardUpgrade(string actText, string sampleBitsText)
    {
        int actIndex = int.Parse(actText, CultureInfo.InvariantCulture);
        uint bits = uint.Parse(sampleBitsText, CultureInfo.InvariantCulture);
        decimal sample = (decimal)BitConverter.UInt32BitsToSingle(bits);
        int normal = NativeRewardUpgrades(sample, actIndex, rare: false) ? 1 : 0;
        int rare = NativeRewardUpgrades(sample, actIndex, rare: true) ? 1 : 0;
        return string.Create(CultureInfo.InvariantCulture, $"{normal},{rare}");
    }
}
