using System.Collections;
using System.Text.Json.Nodes;
using static Sts2StateRecorder.ReflectionAccessor;
using static Sts2StateRecorder.StateSnapshotExtractor;

namespace Sts2StateRecorder;

// Read already-rolled offers and spawns. Never generate, populate or reroll to build a snapshot.
internal static class RunDecisionExtractor
{
    internal static JsonObject? WithInputKind(string eventKind, JsonObject? payload)
    {
        string? kind = eventKind switch
        {
            "map_vote_changed" => "map_vote",
            "event_option_chosen" => "event_choose",
            "event_vote_changed" => "event_vote",
            "merchant_entry_purchased" or "merchant_purchase_failed" => MerchantInputKind(payload),
            "rest_site_option_before" => "rest_choose",
            "reward_selected" => "reward_pick",
            "card_reward_rerolled" => "reward_reroll",
            "rewards_set_skipped" => "reward_skip",
            "treasure_votes_changed" => "treasure_vote",
            _ => null
        };
        if (kind == null) return payload;
        payload ??= new JsonObject();
        if (!payload.ContainsKey("input_kind")) payload["input_kind"] = kind;
        return payload;
    }

    private static string MerchantInputKind(JsonObject? payload)
    {
        string? entryClass = payload?["entry_before"]?["entry_class"]?.GetValue<string>()
            ?? payload?["entry_class"]?.GetValue<string>();
        return entryClass?.Contains("CardRemoval", StringComparison.Ordinal) == true
            ? "merchant_purge" : "merchant_buy";
    }

    internal static JsonObject EventBegan(object? synchronizer)
    {
        object? canonical = GetMember(synchronizer, "_canonicalEvent");
        JsonArray players = new();
        if (GetMember(synchronizer, "Events") is IEnumerable events)
        {
            foreach (object? ev in events)
            {
                if (ev == null) continue;
                JsonArray options = new();
                if (GetMember(ev, "CurrentOptions") is IEnumerable offers)
                {
                    foreach (object? option in offers)
                    {
                        if (option == null) continue;
                        options.Add(new JsonObject
                        {
                            ["index"] = options.Count, ["text_key"] = GetString(option, "TextKey"),
                            ["relic_id"] = FormatModelId(GetMember(option, "Relic")),
                            ["is_locked"] = GetBool(option, "IsLocked"), ["was_chosen"] = GetBool(option, "WasChosen")
                        });
                    }
                }
                players.Add(new JsonObject
                {
                    ["owner_net_id"] = NetIdOf(GetMember(ev, "Owner")), ["event_id"] = FormatModelId(ev),
                    ["is_finished"] = GetBool(ev, "IsFinished"), ["options"] = options
                });
            }
        }
        return new JsonObject
        {
            ["event_id"] = FormatModelId(canonical), ["is_shared"] = GetBool(canonical, "IsShared"),
            ["player_events"] = players
        };
    }

    internal static JsonObject RunInputs(object? run)
    {
        JsonArray players = new();
        if (GetMember(run, "Players") is IEnumerable roster)
        {
            foreach (object player in roster)
            {
                object? unlocks = GetMember(player, "UnlockState");
                JsonArray? epochs = null;
                if (GetMember(unlocks, "_unlockedEpochIds") is IEnumerable<string> ids)
                {
                    epochs = new JsonArray();
                    foreach (string id in ids.Order(StringComparer.Ordinal))
                    {
                        epochs.Add(id);
                    }
                }
                players.Add(new JsonObject
                {
                    ["player_net_id"] = NetIdOf(player),
                    ["unlocked_epoch_ids"] = epochs,
                    ["encounters_seen"] = ModelIds(GetMember(unlocks, "_encountersSeen")),
                    ["number_of_runs"] = GetInt(unlocks, "NumberOfRuns")
                });
            }
        }
        return new JsonObject { ["players"] = players };
    }

    internal static JsonObject Encounter(object? combat)
    {
        object? encounter = GetMember(combat, "Encounter");
        JsonArray? spawns = null;
        // CombatState.Creatures also contains players, pets and later summons. This is creation order.
        if (GetMember(encounter, "_monstersWithSlots") is IEnumerable members)
        {
            spawns = new JsonArray();
            foreach (object pair in members)
            {
                object? monster = GetMember(pair, "Item1");
                object? creature = GetMember(monster, "Creature");
                spawns.Add(new JsonObject
                {
                    ["monster_id"] = FormatModelId(monster),
                    ["combat_id"] = GetUInt(creature, "CombatId"),
                    ["slot_name"] = GetString(pair, "Item2"),
                    ["min_hp"] = GetInt(monster, "MinInitialHp"),
                    ["max_hp"] = GetInt(monster, "MaxInitialHp"),
                    ["rolled_hp"] = GetInt(creature, "MonsterMaxHpBeforeModification"),
                    ["max_hp_after_scaling"] = GetInt(creature, "MaxHp"),
                    ["initial_state_id"] = GetString(GetMember(GetMember(monster, "MoveStateMachine"), "_initialState"), "Id")
                });
            }
        }
        return new JsonObject
        {
            ["encounter_id"] = FormatModelId(encounter),
            ["is_weak"] = GetBool(encounter, "IsWeak"),
            ["tags"] = ConvertArbitraryValueToJson(GetMember(encounter, "Tags")),
            ["encounter_rng"] = ExtractRng(GetMember(encounter, "_rng")),
            ["spawns"] = spawns
        };
    }

    internal static JsonObject MerchantEntry(object entry)
    {
        object? card = GetMember(GetMember(entry, "CreationResult"), "Card");
        object? model = card ?? GetMember(entry, "Model");
        return new JsonObject
        {
            ["entry_id"] = GetUInt(entry, "Id"),
            ["entry_class"] = entry.GetType().Name,
            ["is_stocked"] = GetBool(entry, "IsStocked"),
            ["base_cost"] = GetInt(entry, "_cost"),
            ["cost"] = GetInt(entry, "Cost"),
            ["is_on_sale"] = GetBool(entry, "IsOnSale"),
            ["model_id"] = FormatModelId(model),
            ["instance_id"] = InstanceIdOf(model),
            ["upgrade_level"] = GetInt(card, "CurrentUpgradeLevel"),
            ["enchantment_id"] = FormatModelId(GetMember(card, "Enchantment"))
        };
    }

    internal static JsonArray Inventories(object? synchronizer)
    {
        JsonArray result = new();
        if (GetMember(synchronizer, "_inventories") is IEnumerable inventories)
        {
            foreach (object inventory in inventories)
            {
                JsonArray entries = new();
                if (GetMember(inventory, "AllEntries") is IEnumerable stock)
                {
                    foreach (object entry in stock)
                    {
                        entries.Add(MerchantEntry(entry));
                    }
                }
                result.Add(new JsonObject
                {
                    ["player_net_id"] = NetIdOf(GetMember(inventory, "Player")),
                    ["entries"] = entries
                });
            }
        }
        return result;
    }

    internal static JsonArray RestSites(object? synchronizer)
    {
        JsonArray result = new();
        if (GetMember(synchronizer, "_restSites") is IEnumerable sites)
        {
            foreach (object site in sites)
            {
                JsonArray options = new();
                if (GetMember(site, "options") is IEnumerable offered)
                {
                    foreach (object option in offered)
                    {
                        options.Add(new JsonObject
                        {
                            ["index"] = options.Count,
                            ["option_id"] = GetString(option, "OptionId"),
                            ["player_net_id"] = NetIdOf(GetMember(option, "Owner")),
                            ["is_enabled"] = GetBool(option, "IsEnabled")
                        });
                    }
                }
                result.Add(new JsonObject { ["slot_index"] = result.Count, ["options"] = options });
            }
        }
        return result;
    }

    internal static JsonObject Reward(object reward)
    {
        JsonObject obj = new()
        {
            ["reward_instance_id"] = InstanceIdOf(reward),
            ["reward_type"] = GetString(reward, "RewardType"),
            ["successfully_selected"] = GetBool(reward, "SuccessfullySelected")
        };
        switch (reward.GetType().Name)
        {
            case "GoldReward":
                obj["amount"] = GetInt(reward, "Amount");
                break;
            case "PotionReward":
                obj["potion_id"] = FormatModelId(GetMember(reward, "Potion"));
                obj["claimed_potion_id"] = FormatModelId(GetMember(reward, "ClaimedPotion"));
                break;
            case "RelicReward":
                object? relic = GetMember(reward, "Relic");
                obj["relic_id"] = FormatModelId(relic);
                if (relic != null) obj["is_wax"] = GetBool(relic, "IsWax");
                obj["claimed_relic_id"] = FormatModelId(GetMember(reward, "ClaimedRelic"));
                break;
            case "SpecialCardReward":
                if (GetMember(reward, "_card") is object card)
                {
                    obj["card"] = ExtractCardState(card, 0, inCombat: false);
                }
                break;
            case "CardReward":
                bool? rerolled = GetBool(reward, "_hasBeenRerolled");
                object? options = GetMember(reward, rerolled == true ? "RerollOptions" : "Options");
                obj["rerolled"] = rerolled;
                obj["can_reroll"] = GetBool(reward, "CanReroll");
                obj["can_skip"] = GetBool(reward, "CanSkip");
                obj["source"] = GetString(options, "Source");
                obj["rarity_odds"] = GetString(options, "RarityOdds");
                obj["card_pool_ids"] = ModelIds(GetMember(options, "CardPools"));
                if (GetMember(reward, "Cards") is IEnumerable candidates)
                {
                    JsonArray cards = new();
                    foreach (object candidate in candidates)
                    {
                        cards.Add(ExtractCardState(candidate, cards.Count, inCombat: false));
                    }
                    obj["cards"] = cards;
                }
                break;
        }
        return obj;
    }

    internal static JsonObject RewardSet(object? set)
    {
        JsonArray offers = new();
        if (GetMember(set, "Rewards") is IEnumerable rewards)
        {
            foreach (object reward in rewards)
            {
                offers.Add(Reward(reward));
            }
        }
        return new JsonObject
        {
            ["player_net_id"] = NetIdOf(GetMember(set, "Player")),
            ["set_id"] = GetInt(set, "Id"),
            ["set_instance_id"] = InstanceIdOf(set),
            ["disallow_skipping"] = GetBool(set, "DisallowSkipping"),
            ["rewards"] = offers
        };
    }

    internal static JsonArray RewardStates(object? synchronizer)
    {
        JsonArray states = new();
        if (GetMember(synchronizer, "_rewardStates") is IEnumerable players)
        {
            foreach (object state in players)
            {
                JsonArray stack = new();
                if (GetMember(state, "rewardsStack") is IEnumerable pending)
                {
                    foreach (object pendingSet in pending)
                    {
                        stack.Add(RewardSet(GetMember(pendingSet, "set")));
                    }
                }
                states.Add(new JsonObject
                {
                    ["slot_index"] = states.Count,
                    ["nextId"] = GetInt(state, "nextId"),
                    ["rewardsStack"] = stack,
                    ["completedRewards"] = ConvertArbitraryValueToJson(GetMember(state, "completedRewards")),
                    ["bufferedMessages"] = ConvertArbitraryValueToJson(GetMember(state, "bufferedMessages"), 4)
                });
            }
        }
        return states;
    }
}
