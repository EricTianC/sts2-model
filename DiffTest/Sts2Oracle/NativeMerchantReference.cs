using System.Globalization;
using System.Text;

namespace Sts2Oracle;

public static partial class Program
{
    private enum NativeShopRarity { Common, Uncommon, Rare, Shop }
    private enum NativeShopCardType { Attack, Skill, Power }

    private readonly record struct NativeShopCard(string Id, NativeShopRarity Rarity, NativeShopCardType Type);
    private readonly record struct NativeShopPotion(string Id, NativeShopRarity Rarity);
    private readonly record struct NativeShopRelic(string Id, bool AllowedInRun = true, bool AllowedInShops = true);

    // Resolved fixture pools in input order, not the complete unlocked pools.
    private static readonly NativeShopCard[] NativeShopColored =
    [
        new("ACROBATICS", NativeShopRarity.Uncommon, NativeShopCardType.Skill),
        new("ADRENALINE", NativeShopRarity.Rare, NativeShopCardType.Skill),
        new("AFTERIMAGE", NativeShopRarity.Rare, NativeShopCardType.Power),
        new("BACKFLIP", NativeShopRarity.Common, NativeShopCardType.Skill),
        new("BACKSTAB", NativeShopRarity.Uncommon, NativeShopCardType.Attack),
        new("DAGGER_SPRAY", NativeShopRarity.Common, NativeShopCardType.Attack),
        new("DAGGER_THROW", NativeShopRarity.Common, NativeShopCardType.Attack),
        new("DEADLY_POISON", NativeShopRarity.Common, NativeShopCardType.Skill),
        new("ENVENOM", NativeShopRarity.Rare, NativeShopCardType.Power),
        new("FLECHETTES", NativeShopRarity.Uncommon, NativeShopCardType.Attack),
        new("SLICE", NativeShopRarity.Common, NativeShopCardType.Attack),
    ];

    private static readonly NativeShopCard[] NativeShopColorless =
    [
        new("DARK_SHACKLES", NativeShopRarity.Uncommon, NativeShopCardType.Skill),
        new("FLASH_OF_STEEL", NativeShopRarity.Uncommon, NativeShopCardType.Attack),
        new("HAND_OF_GREED", NativeShopRarity.Rare, NativeShopCardType.Attack),
        new("MASTER_OF_STRATEGY", NativeShopRarity.Rare, NativeShopCardType.Skill),
    ];

    private static readonly NativeShopPotion[] NativeShopPotions =
    [
        new("BEETLE_JUICE", NativeShopRarity.Rare),
        new("BLOCK_POTION", NativeShopRarity.Common),
        new("ENERGY_POTION", NativeShopRarity.Common),
        new("FRUIT_JUICE", NativeShopRarity.Rare),
        new("GHOST_IN_A_JAR", NativeShopRarity.Rare),
        new("POISON_POTION", NativeShopRarity.Common),
        new("POWDERED_DEMISE", NativeShopRarity.Uncommon),
        new("SPEED_POTION", NativeShopRarity.Common),
        new("VULNERABLE_POTION", NativeShopRarity.Common),
        new("LIQUID_BRONZE", NativeShopRarity.Uncommon),
    ];

    private static string EvalNativeMerchant(string mode, string seedText, string pityBitsText)
    {
        int count = mode switch
        {
            "once" or "empty" => 1,
            "twice" => 2,
            _ => throw new ArgumentException($"Unknown native merchant mode: {mode}", nameof(mode)),
        };
        ulong seed = ulong.Parse(seedText, CultureInfo.InvariantCulture);
        float pity = BitConverter.UInt32BitsToSingle(uint.Parse(pityBitsText, CultureInfo.InvariantCulture));
        var shops = new RngOracle(unchecked(seed + HashNativeStreamName("shops"u8)));
        List<NativeShopRelic>[] bag = mode == "empty"
            ? [[], [], [], []]
            :
            [
                // The run denial is artificial fixture input; the shop denial is Old Coin's native rule.
                [new("ANCHOR", AllowedInRun: false), new("BAG_OF_PREPARATION"), new("HAPPY_FLOWER")],
                [new("ORICHALCUM")],
                [new("MANGO"), new("WHITE_BEAST_STATUE"), new("OLD_COIN", AllowedInShops: false)],
                [new("LAVA_LAMP"), new("WING_CHARM")],
            ];

        var output = new StringBuilder();
        for (int i = 0; i < count; i++)
        {
            if (i != 0) output.Append('~');
            AppendNativeShop(output, shops, bag, pity);
        }
        return output.ToString();
    }

    private static void AppendNativeShop(StringBuilder output, RngOracle shops,
        List<NativeShopRelic>[] bag, float pity)
    {
        // MerchantInventory creates relics and potions before Setup populates cards.
        Span<NativeShopRarity> relicRarities = [RollNativeShopRelicRarity(shops), RollNativeShopRelicRarity(shops), NativeShopRarity.Shop];
        foreach (var deque in bag)
            deque.RemoveAll(static relic => !relic.AllowedInRun);
        var relics = new (string Id, int Price)[relicRarities.Length];
        for (int i = 0; i < relics.Length; i++)
        {
            var (id, basePrice) = PullNativeShopRelic(bag, relicRarities[i]);
            relics[i] = (id, (int)Math.Round(basePrice * NativeShopPriceFactor(shops, 0.85f, 1.15f)));
        }

        Span<int> potionIndices = stackalloc int[3];
        Span<int> potionCandidates = stackalloc int[NativeShopPotions.Length];
        int usedPotions = 0;
        for (int i = 0; i < potionIndices.Length; i++)
        {
            float roll = shops.NextFloat();
            NativeShopRarity rarity = roll <= 0.1f ? NativeShopRarity.Rare
                : roll <= 0.35f ? NativeShopRarity.Uncommon : NativeShopRarity.Common;
            int size = 0;
            for (int j = 0; j < NativeShopPotions.Length; j++)
                if (NativeShopPotions[j].Rarity == rarity && (usedPotions & (1 << j)) == 0)
                    potionCandidates[size++] = j;
            if (size == 0)
                throw new InvalidOperationException($"No native merchant potion candidates for {rarity}.");
            int selected = potionCandidates[shops.NextInt(size)];
            potionIndices[i] = selected;
            usedPotions |= 1 << selected;
        }
        // PotionFactory chooses all three potions before MerchantPotionEntry prices any.
        Span<int> potionPrices = stackalloc int[potionIndices.Length];
        for (int i = 0; i < potionPrices.Length; i++)
        {
            int basePrice = NativeShopPotions[potionIndices[i]].Rarity switch
            {
                NativeShopRarity.Rare => 100,
                NativeShopRarity.Uncommon => 75,
                _ => 50,
            };
            potionPrices[i] = PriceNativeShopCardOrPotion(shops, basePrice);
        }

        ReadOnlySpan<NativeShopCardType> types =
            [NativeShopCardType.Attack, NativeShopCardType.Attack, NativeShopCardType.Skill, NativeShopCardType.Skill, NativeShopCardType.Power];
        var cards = new (string Id, int BasePrice, int Price)[types.Length + 2];
        int usedCards = 0;
        for (int i = 0; i < types.Length; i++)
        {
            float roll = shops.NextFloat();
            float rare = 0.09f + pity;
            NativeShopRarity rarity = roll < rare ? NativeShopRarity.Rare
                : roll < 0.37f + rare ? NativeShopRarity.Uncommon : NativeShopRarity.Common;
            cards[i] = RollNativeShopCard(shops, NativeShopColored, rarity, types[i], ref usedCards);
        }
        usedCards = 0; // The colored and colorless pools are disjoint.
        cards[types.Length] = RollNativeShopCard(shops, NativeShopColorless, NativeShopRarity.Uncommon, null, ref usedCards);
        cards[types.Length + 1] = RollNativeShopCard(shops, NativeShopColorless, NativeShopRarity.Rare, null, ref usedCards);

        int onSale = shops.NextInt(types.Length);
        // SetOnSale recalculates with a fresh draw, then halves the rounded integer cost.
        cards[onSale].Price = PriceNativeShopCardOrPotion(shops, cards[onSale].BasePrice) / 2;
        for (int i = 0; i < cards.Length; i++)
        {
            if (i != 0) output.Append(',');
            output.Append(CultureInfo.InvariantCulture, $"{cards[i].Id}:{cards[i].Price}:{(i == onSale ? '1' : '0')}");
        }
        output.Append('|');
        for (int i = 0; i < relics.Length; i++)
        {
            if (i != 0) output.Append(',');
            output.Append(CultureInfo.InvariantCulture, $"{relics[i].Id}:{relics[i].Price}");
        }
        output.Append('|');
        for (int i = 0; i < potionIndices.Length; i++)
        {
            if (i != 0) output.Append(',');
            output.Append(CultureInfo.InvariantCulture, $"{NativeShopPotions[potionIndices[i]].Id}:{potionPrices[i]}");
        }
        output.Append(CultureInfo.InvariantCulture, $"|{shops.Counter}|");
        for (int i = 0; i < bag.Length; i++)
        {
            if (i != 0) output.Append(';');
            if (bag[i].Count == 0) output.Append('-');
            for (int j = 0; j < bag[i].Count; j++)
            {
                if (j != 0) output.Append(',');
                output.Append(bag[i][j].Id);
            }
        }
    }

    private static NativeShopRarity RollNativeShopRelicRarity(RngOracle shops)
    {
        float roll = shops.NextFloat();
        return roll < 0.5f ? NativeShopRarity.Common
            : roll < 0.83f ? NativeShopRarity.Uncommon : NativeShopRarity.Rare;
    }

    private static (string Id, int BasePrice) PullNativeShopRelic(List<NativeShopRelic>[] bag, NativeShopRarity rarity)
    {
        // RelicGrabBag searches Shop -> Common -> Uncommon -> Rare, starting at the requested bucket.
        while (true)
        {
            var deque = bag[(int)rarity];
            for (int i = deque.Count - 1; i >= 0; i--)
            {
                var relic = deque[i];
                if (!relic.AllowedInShops) continue;
                deque.RemoveAt(i);
                int basePrice = rarity switch
                {
                    NativeShopRarity.Common => 175,
                    NativeShopRarity.Uncommon => 225,
                    NativeShopRarity.Rare => 275,
                    _ => 200,
                };
                return (relic.Id, basePrice);
            }
            if (rarity == NativeShopRarity.Rare) return ("CIRCLET", 1);
            rarity = rarity == NativeShopRarity.Shop ? NativeShopRarity.Common : rarity + 1;
        }
    }

    private static (string Id, int BasePrice, int Price) RollNativeShopCard(RngOracle shops,
        NativeShopCard[] pool, NativeShopRarity rarity, NativeShopCardType? type, ref int usedCards)
    {
        Span<int> candidates = stackalloc int[pool.Length];
        int size = 0;
        int attempts = type.HasValue ? 3 : 1;
        for (int attempt = 0; attempt < attempts; attempt++)
        {
            for (int i = 0; i < pool.Length; i++)
                if (pool[i].Rarity == rarity && (!type.HasValue || pool[i].Type == type.Value) && (usedCards & (1 << i)) == 0)
                    candidates[size++] = i;
            if (size != 0) break;
            rarity = rarity == NativeShopRarity.Rare ? NativeShopRarity.Common : rarity + 1;
        }
        if (size == 0)
            throw new InvalidOperationException("No native merchant card candidates for a slot.");
        int selected = candidates[shops.NextInt(size)];
        usedCards |= 1 << selected;
        _ = shops.NextFloat(); // The upgrade check draws even though merchant upgrade odds are negative.
        int basePrice = rarity switch
        {
            NativeShopRarity.Rare => 150,
            NativeShopRarity.Uncommon => 75,
            _ => 50,
        };
        if (!type.HasValue) basePrice = (int)MathF.Round(basePrice * 1.15f);
        return (pool[selected].Id, basePrice, PriceNativeShopCardOrPotion(shops, basePrice));
    }

    private static float NativeShopPriceFactor(RngOracle shops, float min, float max) =>
        (float)(shops.NextDouble() * (double)(max - min) + (double)min);

    private static int PriceNativeShopCardOrPotion(RngOracle shops, int basePrice) =>
        (int)MathF.Round(basePrice * NativeShopPriceFactor(shops, 0.95f, 1.05f));
}
