namespace Sts2Oracle;

public static partial class Program
{
    private sealed record SilentRoomCard(int Id, string Model, int Damage = 0, bool Eternal = false,
        int UpgradeLevel = 0);

    private static string EvalSilentRoomRules()
    {
        // AscensionLevel.Inflation is level 6; standard runs activate all levels up to their own.
        static int RemovalPrice(int ascension, int times)
        {
            bool inflation = ascension >= 6;
            return (inflation ? 100 : 75) + (inflation ? 50 : 25) * times;
        }

        static bool BuyCard(List<SilentRoomCard> deck, (SilentRoomCard Card, int Price)?[] stock,
            int slot, int freshId, ref int gold)
        {
            if (stock[slot] is not { } offer || gold < offer.Price) return false;
            deck.Add(offer.Card with { Id = freshId });
            gold -= offer.Price;
            stock[slot] = null;
            return true;
        }

        static bool RemoveCard(List<SilentRoomCard> deck, int id, int ascension, ref bool used,
            ref int removals, ref int gold)
        {
            if (used) return false;
            int price = RemovalPrice(ascension, removals);
            if (gold < price) return false;
            int index = deck.FindIndex(card => card.Id == id && !card.Eternal);
            if (index < 0) return false;
            deck.RemoveAt(index);
            removals++;
            gold -= price;
            used = true;
            return true;
        }

        // HealRestSiteOption.GetBaseHealAmount and Creature.SetCurrentHpInternal.
        static int Heal(int hp, int maxHp) => (int)Math.Min(hp + maxHp * 0.3m, maxHp);
        static string DeckIds(List<SilentRoomCard> deck) => string.Join(',', deck.Select(card => card.Id));
        static int Rejected(bool succeeded) => succeeded ? 0 : 1;

        const int ascension = 5;
        var deck = new List<SilentRoomCard>
        {
            new(11, "STRIKE_SILENT", Damage: 6),
            new(12, "STRIKE_SILENT", Damage: 6),
            new(13, "ASCENDERS_BANE", Eternal: true),
        };
        (SilentRoomCard Card, int Price)?[] stock =
        {
            (new(90, "BACKFLIP"), 51),
            (new(91, "DAGGER_THROW"), 49),
        };
        int gold = 200;
        int removals = 0;
        bool used = false;
        BuyCard(deck, stock, 1, 1000, ref gold);
        string buy = $"buy={gold}:{DeckIds(deck)}:{string.Join(',', stock.Select(x => x?.Price.ToString() ?? "-"))}";
        int rebuy = Rejected(BuyCard(deck, stock, 1, 1001, ref gold));

        int eternal = Rejected(RemoveCard(deck, 13, ascension, ref used, ref removals, ref gold));
        int firstPrice = RemovalPrice(ascension, removals);
        RemoveCard(deck, 12, ascension, ref used, ref removals, ref gold);
        string remove = $"remove={firstPrice}:{gold}:{DeckIds(deck)}";
        int ampleGold = 200;
        int repeat = Rejected(RemoveCard(deck, 11, ascension, ref used, ref removals, ref ampleGold));
        bool nextUsed = false;
        int nextPrice = RemovalPrice(ascension, removals);
        int nextRemove = Rejected(RemoveCard(deck, 11, ascension, ref nextUsed, ref removals, ref gold));

        // StrikeSilent starts with 6 damage; its one upgrade adds 3 to that instance.
        int smithSlot = deck.FindIndex(card => card.Id == 11 && card.Model == "STRIKE_SILENT" && card.UpgradeLevel < 1);
        var before = deck[smithSlot];
        var after = before with { Damage = before.Damage + 3, UpgradeLevel = before.UpgradeLevel + 1 };
        deck[smithSlot] = after;

        // Silent.StartingGold, then GoldenPearl.AfterObtained and PlayerCmd.GainGold.
        int startingGold = 99;
        startingGold += 150;
        return $"{buy}|rebuy={rebuy}|{remove}|repeatRemove={repeat}|nextRemove={nextPrice}:{gold}:{nextRemove}" +
            $"|eternal={eternal}|inflation={RemovalPrice(6, 0)},{RemovalPrice(6, 1)}|heal={Heal(37, 71)},{Heal(70, 71)}" +
            $"|smith={after.Id}:{before.Damage}>{after.Damage}:{DeckIds(deck)}|pearl={startingGold}";
    }
}
