using System.Collections;
using System.Text.Json.Nodes;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2StateRecorder;

// Pinned singleplayer rules at a manual input boundary, not a prediction of queue execution.
internal readonly record struct DesktopCombat(object Run, object Player, object? Manager, object? Room,
    object? Overlays, IDictionary? CardIds, Type? Hook, Type? PotionPopup)
{
    internal static JsonObject Unknown() => new()
    {
        ["domain"] = "combat", ["actions"] = new JsonArray(),
        ["unknown"] = new JsonArray("play_card", "use_potion", "discard_potion", "end_turn")
    };

    internal JsonObject Menu()
    {
        object? playerState = GetMember(Player, "PlayerCombatState");
        object? creature = GetMember(Player, "Creature");
        object? combat = GetMember(creature, "CombatState");
        object? executor = GetMember(Run, "ActionExecutor");
        object? ui = GetMember(Room, "Ui");
        object? hand = GetMember(ui, "Hand");
        if (combat == null || creature == null || GetString(Room, "Mode") != "ActiveCombat" ||
            GetString(GetMember(Run, "ActionQueueSynchronizer"), "CombatState") != "PlayPhase" ||
            GetBool(GetMember(Run, "ActionQueueSet"), "IsEmpty") != true ||
            GetBool(executor, "IsRunning") != false || GetBool(executor, "IsPaused") != false ||
            GetBool(Manager, "IsInProgress") != true || GetBool(Manager, "IsEnding") != false ||
            GetString(combat, "CurrentSide") != "Player" || GetString(playerState, "Phase") != "Play" ||
            GetBool(creature, "IsAlive") != true || GetBool(Manager, "PlayerActionsDisabled") != false ||
            InvokeMethod(Manager, "IsPlayerReadyToEndTurn", Player) is not false ||
            GetInt(Overlays, "ScreenCount") != 0 || GetString(hand, "CurrentMode") != "Play" ||
            GetBool(GetMember(hand, "PeekButton"), "IsPeeking") != false)
            return Unknown();

        var resources = DesktopResources.Read(GetMember(Run, "State"), Player, Manager, CardIds);
        JsonArray actions = new(), unknown = new();
        if (GetBool(hand, "_isDisabled") != false || !Cards(actions, combat, playerState))
        {
            actions.Clear(); // A missing answer for one card invalidates this entire domain.
            unknown.Add("play_card");
        }
        Potions(actions, unknown, combat, creature);
        if (GetBool(GetMember(ui, "EndTurnButton"), "IsEnabled") is not bool enabled ||
            GetInt(playerState, "TurnNumber") is not int turn)
            unknown.Add("end_turn");
        else if (enabled)
            actions.Add(new JsonObject { ["kind"] = "end_turn", ["turn_number"] = turn });
        return new JsonObject
        {
            ["domain"] = "combat", ["actions"] = actions, ["unknown"] = unknown, ["resources"] = resources
        };
    }

    private bool Cards(JsonArray actions, object combat, object? playerState)
    {
        if (GetMember(GetMember(playerState, "Hand"), "Cards") is not IList cards) return false;
        for (int i = 0; i < cards.Count; i++)
        {
            object? card = cards[i];
            // CanPlay queries Keywords and EnergyCost. Do not cause first-time lazy initialization.
            if (card == null || GetMember(card, "_keywords") == null || GetMember(card, "_energyCost") == null ||
                InvokeMethod(card, "CanPlay") is not bool playable) return false;
            if (!playable) continue;
            if (CardIds?[card] is not uint index || GetString(GetMember(card, "Id"), "Entry") is not string entry ||
                GetString(card, "TargetType") is not string target) return false;
            JsonArray targets = new();
            if (target == "AnyEnemy")
            {
                if (!EnemyTargets(combat, card, targets)) return false;
                if (targets.Count == 0) continue;
            }
            else if (target is not ("None" or "Self" or "AllEnemies" or "RandomEnemy" or "AnyPlayer" or "AllAllies" or "Osty") ||
                     InvokeMethod(card, "IsValidTarget", (object?)null) is not true)
                return false;
            actions.Add(new JsonObject
            {
                ["kind"] = "play_card", ["hand_index"] = i, ["combat_card_index"] = index,
                ["entry"] = entry, ["target_type"] = target, ["valid_targets"] = targets
            });
        }
        return true;
    }

    private bool EnemyTargets(object combat, object model, JsonArray targets)
    {
        if (GetMember(combat, "Enemies") is not IList enemies || Hook == null ||
            GetMethodInfo(Hook, "ShouldAllowTargeting", 3) is not { IsStatic: true } allowed) return false;
        foreach (object? enemy in enemies)
        {
            if (enemy == null || InvokeMethod(model, "IsValidTarget", enemy) is not bool valid) return false;
            if (!valid) continue;
            if (GetBool(enemy, "IsHittable") is not bool hittable) return false;
            if (!hittable) continue;
            if (allowed.Invoke(null, [combat, enemy, null]) is not bool targetable) return false;
            if (!targetable) continue;
            if (GetUInt(enemy, "CombatId") is not uint id) return false;
            targets.Add(id);
        }
        return true;
    }

    private void Potions(JsonArray actions, JsonArray unknown, object combat, object creature)
    {
        if (GetBool(Player, "CanUseOrRemovePotions") is not bool canManage ||
            GetBool(Run, "IsPotionUseLocked") is not bool locked || GetMember(Player, "PotionSlots") is not IList slots)
        {
            unknown.Add("use_potion");
            unknown.Add("discard_potion");
            return;
        }
        if (!canManage || locked) return;
        int start = actions.Count;
        bool knownUse = true;
        for (int slot = 0; slot < slots.Count; slot++)
        {
            if (slots[slot] is not { } potion) continue;
            if (GetBool(potion, "IsQueued") is not bool queued ||
                GetString(GetMember(potion, "Id"), "Entry") is not string entry)
            {
                while (actions.Count > start) actions.RemoveAt(actions.Count - 1);
                unknown.Add("use_potion");
                unknown.Add("discard_potion");
                return;
            }
            if (queued) continue;
            knownUse = knownUse && UsePotion(actions, combat, creature, potion, slot, entry);
            actions.Add(new JsonObject { ["kind"] = "discard_potion", ["slot"] = slot, ["entry"] = entry });
        }
        if (!knownUse)
        {
            for (int i = actions.Count - 1; i >= start; i--)
                if (actions[i]!["kind"]!.GetValue<string>() == "use_potion") actions.RemoveAt(i);
            unknown.Add("use_potion");
        }
    }

    private bool UsePotion(JsonArray actions, object combat, object creature, object potion, int slot, string entry)
    {
        // NPotionPopup.RefreshButtons. The stable play-phase and screen checks above establish canUseInCombatNow.
        if (PotionPopup == null || GetMethodInfo(PotionPopup, "CanEnableUseButton", 3) is not { IsStatic: true } check ||
            GetMember(potion, "Usage") is not { } usage || GetBool(potion, "PassesCustomUsabilityCheck") is not bool custom ||
            check.Invoke(null, [usage, true, custom]) is not bool usable) return false;
        if (!usable) return true;
        string? target = GetString(potion, "TargetType");
        JsonArray targets = new();
        switch (target)
        {
            case "AnyEnemy":
                if (!EnemyTargets(combat, potion, targets)) return false;
                if (targets.Count == 0) return true;
                break;
            case "AnyPlayer":
            case "Self":
                // NPotionHolder / EnqueueManualUse: automatic owner, not a cursor target in solo.
                if (InvokeMethod(potion, "IsValidTarget", creature) is not true ||
                    GetUInt(creature, "CombatId") is not uint id) return false;
                targets.Add(id);
                break;
            case "AllEnemies":
                break;
            default:
                return false;
        }
        actions.Add(new JsonObject
        {
            ["kind"] = "use_potion", ["slot"] = slot, ["entry"] = entry,
            ["target_type"] = target, ["valid_targets"] = targets
        });
        return true;
    }
}
