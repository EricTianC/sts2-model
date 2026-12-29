using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Entities.Merchant;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private sealed class MerchantPanel(AbstractRoom shop, Player owner) : RoomPanel(shop, owner)
    {
        // MerchantInventory.Setup assigns these slots their wire IDs once. The
        // objects stay live: buying can restock, reprice or upgrade other cards.
        private readonly List<MerchantEntry> _slots = RunManager.Instance.MerchantSynchronizer.GetLocalInventory().AllEntries;

        internal override bool CanLeave => true;

        private readonly record struct Offer(int Id, string Category, string? Entry, int Cost, bool Enabled)
        {
            internal JsonObject ToJson() => new()
            {
                ["entry_id"] = Id, ["category"] = Category, ["entry"] = Entry, ["cost"] = Cost
            };
        }

        private Offer ReadOffer(MerchantEntry slot)
        {
            if (!ReferenceEquals(slot.Player, Owner) || slot.Id is not uint id)
                throw new InvalidOperationException("Merchant entry does not belong to the active local inventory.");
            int cost = slot.Cost;
            bool enabled = slot.IsStocked && cost <= Owner.Gold;
            string category;
            string? entry;
            switch (slot)
            {
                case MerchantCardEntry card:
                    category = "Card";
                    entry = card.CreationResult?.Card.Id.Entry;
                    enabled = enabled && Hook.ShouldAddToDeck(Owner.RunState, card.CreationResult!.Card, out _);
                    break;
                case MerchantRelicEntry relic:
                    category = "Relic";
                    entry = relic.Model?.Id.Entry;
                    break;
                case MerchantPotionEntry potion:
                    category = "Potion";
                    entry = potion.Model?.Id.Entry;
                    enabled = enabled && Owner.HasOpenPotionSlots &&
                        Hook.ShouldProcurePotion(Owner.RunState, Owner.Creature.CombatState, potion.Model!, Owner);
                    break;
                case MerchantCardRemovalEntry:
                    category = "CardRemoval";
                    entry = "CARD_REMOVAL";
                    enabled = enabled && Owner.Deck.Cards.Any(c => c.IsRemovable);
                    break;
                default:
                    throw new NotSupportedException($"Unsupported merchant entry: {slot.GetType().Name}.");
            }
            return new Offer(checked((int)id), category, entry, cost, enabled);
        }

        internal override void AddActions(JsonArray actions)
        {
            foreach (MerchantEntry slot in _slots)
            {
                Offer offer = ReadOffer(slot);
                if (!offer.Enabled) continue;
                JsonObject action = offer.ToJson();
                action["kind"] = "buy";
                actions.Add(action);
            }
        }

        internal override void Describe(JsonObject view)
        {
            var entries = new JsonArray();
            foreach (MerchantEntry slot in _slots)
            {
                Offer offer = ReadOffer(slot);
                JsonObject item = offer.ToJson();
                item["stocked"] = slot.IsStocked;
                item["enabled"] = offer.Enabled;
                if (slot is MerchantCardEntry { CreationResult.Card: { } card } cardSlot)
                {
                    item["on_sale"] = cardSlot.IsOnSale;
                    item["upgrade_level"] = card.CurrentUpgradeLevel;
                    item["enchantment"] = card.Enchantment?.Id.Entry;
                }
                entries.Add(item);
            }
            view["gold"] = Owner.Gold;
            view["entries"] = entries;
        }

        internal Task Buy(JsonObject req)
        {
            int id = req["entry_id"]?.GetValue<int>() ?? throw new ArgumentException("buy requires 'entry_id'.");
            MerchantEntry slot = _slots.Find(s => s.Id == id)
                ?? throw new ArgumentException($"Unknown merchant entry {id}.");
            Offer offer = ReadOffer(slot);
            if (!offer.Enabled || (req["entry"] is { } entry && entry.GetValue<string>() != offer.Entry)
                || (req["cost"] is { } cost && cost.GetValue<int>() != offer.Cost)
                || (req["category"] is { } category && category.GetValue<string>() != offer.Category))
                throw new ArgumentException($"Merchant offer {id} is no longer available at those terms.");
            return Purchase(slot);
        }

        private static async Task Purchase(MerchantEntry slot)
        {
            // The synchronizer owns the vote hold, selection and purchase until
            // all nested rewards finish. Canceling deck removal spends nothing.
            bool purchased = await RunManager.Instance.MerchantSynchronizer.PurchaseLocalEntry(slot);
            if (!purchased && slot is not MerchantCardRemovalEntry)
                throw new InvalidOperationException($"Native merchant rejected purchase of entry {slot.Id}.");
        }
    }
}
