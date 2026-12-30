using System.Collections;
using System.Text.Json.Nodes;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2StateRecorder;

internal static class DesktopChoice
{
    internal static JsonObject Menu(string source, string playerId, uint choiceId, object? screen,
        object player, IList? simpleOrder, IDictionary? cardIds)
    {
        object? prefs = GetMember(screen, "_prefs");
        int? min = GetInt(prefs, "MinSelect"), max = GetInt(prefs, "MaxSelect");
        bool? cancel = GetBool(prefs, "Cancelable");
        bool? manual = GetBool(prefs, "RequireManualConfirmation");
        IList? cards;
        object? grid = GetMember(screen, "_grid");
        switch (source)
        {
            case "FromHand":
            case "FromHandForUpgrade":
                cards = VisibleHand(screen, player, source == "FromHandForUpgrade" ? "UpgradeSelect" : "SimpleSelect");
                cancel = false;
                break;
            case "FromCombatPile":
                // The grid already ran the filter and the draw-pile display sort. Do not call either again.
                cards = GetMember(grid, "SortedCards") as IList;
                cancel = false;
                break;
            case "FromSimpleGrid":
            case "FromSimpleGridForRewards":
                cards = simpleOrder;
                cancel = false;
                break;
            case "FromChooseACardScreen":
                cards = GetMember(screen, "_cards") as IList;
                cancel = GetBool(screen, "_canSkip");
                min = cancel.HasValue ? (cancel.Value ? 0 : 1) : null;
                max = cancel.HasValue ? 1 : null;
                break;
            case "FromDeckGeneric":
            case "FromDeckForUpgrade":
            case "FromDeckForEnchantment":
            case "FromDeckForTransformation":
                cards = GetMember(screen, "_cards") as IList;
                break;
            default:
                cards = null;
                break;
        }

        JsonArray? options = Options(source, cards, cardIds);
        bool known = options != null && min >= 0 && max >= min && max > 0 && cancel.HasValue;
        int? effectiveMin = min;
        if (known && source == "FromCombatPile")
        {
            // NCombatPileCardSelectScreen clamps confirmation to the currently displayed rows,
            // which need not be the entire scrollable grid. Do not infer bounds from a viewport.
            if (GetMember(grid, "_cardRows") is not IList rows || DisplayedCount(rows) != options!.Count)
                known = false;
            else
                effectiveMin = Math.Min(min!.Value, options!.Count);
        }
        if (known && (effectiveMin > options!.Count ||
            (source == "FromDeckForUpgrade" && min != max) ||
            (source is "FromSimpleGrid" or "FromSimpleGridForRewards" or "FromCombatPile" &&
             (manual == null || (manual == false && min != max))))) known = false;

        JsonArray unknown = new();
        if (options == null) unknown.Add("options");
        if (!known) unknown.Add("bounds");
        return new JsonObject
        {
            ["domain"] = "choice", ["player_net_id"] = playerId, ["choice_id"] = choiceId, ["unknown"] = unknown,
            ["choice"] = new JsonObject
            {
                ["source"] = source, ["choice_id"] = choiceId, ["options"] = options,
                ["raw_min_select"] = min, ["raw_max_select"] = max,
                ["min_select"] = known ? effectiveMin : null,
                ["max_select"] = known ? Math.Min(max!.Value, options!.Count) : null,
                ["cancelable"] = cancel
            }
        };
    }

    private static int? DisplayedCount(IList rows)
    {
        int count = 0;
        foreach (object? row in rows)
        {
            if (row is not IList holders) return null;
            count += holders.Count;
        }
        return count;
    }

    private static IList? VisibleHand(object? screen, object player, string mode)
    {
        if (GetString(screen, "CurrentMode") != mode || GetBool(GetMember(screen, "PeekButton"), "IsPeeking") != false ||
            GetMember(screen, "_selectedCards") is not IList { Count: 0 } || GetMember(screen, "Holders") is not IList holders ||
            GetMember(GetMember(GetMember(player, "PlayerCombatState"), "Hand"), "Cards") is not IList hand ||
            holders.Count != hand.Count) return null;
        // Match by object, not title or ModelId. Never run the gameplay-supplied selection filter.
        Dictionary<object, bool> visibility = new(holders.Count, ReferenceEqualityComparer.Instance);
        foreach (object? holder in holders)
        {
            if (GetMember(GetMember(holder, "CardNode"), "Model") is not { } card ||
                GetBool(holder, "Visible") is not bool visible || !visibility.TryAdd(card, visible)) return null;
        }
        List<object> options = new(hand.Count);
        foreach (object? card in hand)
        {
            if (card == null || !visibility.TryGetValue(card, out bool visible)) return null;
            if (visible) options.Add(card);
        }
        return options;
    }

    private static JsonArray? Options(string source, IList? cards, IDictionary? cardIds)
    {
        if (cards == null || cards.Count == 0) return null;
        JsonArray options = new();
        foreach (object? item in cards)
        {
            object? card = source == "FromSimpleGridForRewards" ? GetMember(item, "Card") : item;
            if (card == null || GetString(GetMember(card, "Id"), "Entry") is not string entry ||
                GetInt(card, "CurrentUpgradeLevel") is not int level || GetPropertyInfo(card.GetType(), "Pile") is not { } property)
                return null;
            // Null is meaningful on generated offers. It must not also mean a failed read.
            object? pile;
            try { pile = property.GetValue(card); }
            catch (System.Reflection.TargetInvocationException) { return null; }
            string? type = GetString(pile, "Type");
            uint? combatIndex = null;
            int? deckIndex = null;
            if (type == "Deck")
            {
                if (GetMember(pile, "Cards") is not IList deck) return null;
                for (int i = 0; i < deck.Count; i++)
                {
                    if (!ReferenceEquals(deck[i], card)) continue;
                    deckIndex = i;
                    break;
                }
                if (deckIndex == null) return null;
            }
            else if (pile != null)
            {
                if (type == null || GetBool(pile, "IsCombatPile") != true || cardIds?[card] is not uint index) return null;
                combatIndex = index;
            }
            if ((source.StartsWith("FromDeck", StringComparison.Ordinal) && deckIndex == null) ||
                (source is "FromCombatPile" or "FromHand" or "FromHandForUpgrade" && combatIndex == null) ||
                (source is "FromHand" or "FromHandForUpgrade" && type != "Hand")) return null;
            options.Add(new JsonObject
            {
                ["option_index"] = options.Count, ["entry"] = entry, ["upgrade_level"] = level,
                ["combat_card_index"] = combatIndex, ["deck_index"] = deckIndex, ["pile"] = type
            });
        }
        return options;
    }
}
