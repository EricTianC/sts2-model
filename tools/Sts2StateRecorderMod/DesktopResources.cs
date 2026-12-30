using System.Collections;
using System.Text.Json.Nodes;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2StateRecorder;

// A pre-input read, not an extra ExtractFullSnapshot: no ToSerializable, cost queries,
// new instance IDs, history drain or reads of the order in the draw pile.
internal static class DesktopResources
{
    internal static JsonObject? Read(object? run, object player, object? manager, IDictionary? cardIds)
    {
        object? owner = GetMember(player, "Creature");
        if (GetInt(run, "CurrentActIndex") is not int act || GetInt(run, "TotalFloor") is not int floor ||
            GetInt(player, "Gold") is not int gold || GetInt(owner, "CurrentHp") is not int hp ||
            GetInt(owner, "MaxHp") is not int maxHp || GetMember(player, "PotionSlots") is not IList slots ||
            GetBool(manager, "IsInProgress") is not bool active || GetBool(manager, "IsEnding") is not bool ending)
            return null;

        JsonArray potions = new();
        foreach (object? potion in slots)
        {
            if (potion == null) potions.Add((JsonNode?)null);
            else if (FormatModelEntry(potion) is string entry && GetBool(potion, "IsQueued") is bool queued)
                potions.Add(new JsonObject { ["entry"] = entry, ["is_queued"] = queued });
            else return null;
        }
        JsonObject? combat = null;
        if (active && !ending)
        {
            combat = Combat(GetMember(owner, "CombatState"), GetMember(player, "PlayerCombatState"), manager, cardIds);
            if (combat == null) return null;
        }
        return new JsonObject
        {
            ["current_act_index"] = act, ["total_floor"] = floor, ["current_hp"] = hp, ["max_hp"] = maxHp,
            ["gold"] = gold, ["potion_slots"] = potions, ["combat"] = combat
        };
    }

    private static JsonObject? Combat(object? battle, object? state, object? manager, IDictionary? cardIds)
    {
        if (GetInt(battle, "RoundNumber") is not int round || GetString(battle, "CurrentSide") is not string side ||
            GetBool(manager, "PlayerActionsDisabled") is not bool disabled || GetString(state, "Phase") is not string phase ||
            GetInt(state, "TurnNumber") is not int turn || GetInt(state, "Energy") is not int energy ||
            GetInt(state, "Stars") is not int stars || GetMember(GetMember(state, "Hand"), "Cards") is not IList cards ||
            GetMember(battle, "Creatures") is not IList creatures) return null;

        // Include unplayable cards and untargetable creatures. A legal menu alone cannot witness either.
        JsonArray hand = new(), actors = new();
        foreach (object? card in cards)
        {
            if (card == null || cardIds?[card] is not uint index || FormatModelEntry(card) is not string entry ||
                GetInt(card, "CurrentUpgradeLevel") is not int upgrade) return null;
            hand.Add(new JsonObject { ["combat_card_index"] = index, ["entry"] = entry, ["current_upgrade_level"] = upgrade });
        }
        foreach (object? creature in creatures)
        {
            if (GetUInt(creature, "CombatId") is not uint id || FormatModelId(creature) is not string model ||
                GetInt(creature, "CurrentHp") is not int hp || GetInt(creature, "MaxHp") is not int maxHp ||
                GetInt(creature, "Block") is not int block || GetMember(creature, "Powers") is not IList powers) return null;
            JsonArray amounts = new();
            foreach (object? power in powers)
            {
                if (FormatModelEntry(power) is not string entry || GetInt(power, "Amount") is not int amount) return null;
                amounts.Add(new JsonObject { ["entry"] = entry, ["amount"] = amount });
            }
            actors.Add(new JsonObject
            {
                ["combat_id"] = id, ["model_id"] = model, ["current_hp"] = hp, ["max_hp"] = maxHp,
                ["block"] = block, ["powers"] = amounts
            });
        }
        return new JsonObject
        {
            ["round_number"] = round, ["current_side"] = side, ["player_actions_disabled"] = disabled,
            ["turn_number"] = turn, ["phase"] = phase, ["energy"] = energy, ["stars"] = stars,
            ["hand"] = hand, ["creatures"] = actors
        };
    }
}
