using System.Text.Json;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.CardRewardAlternatives;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.RestSite;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.CardPools;
using MegaCrit.Sts2.Core.Models.Relics;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    internal string ProbeRunRelics() => new RunRelicProbes(this).Collect();

    // Native effect witnesses, not worker actions or whole-run replays. Both arms start
    // with the same veteran natural run; debug room entry supplies the trigger, not a win.
    private sealed class RunRelicProbes(HeadlessSession session)
    {
        private readonly List<object> _rows = [];
        private readonly HashSet<string> _entries = new(StringComparer.Ordinal);
        private RunState Run => session._runState!;
        private Player Player => session._player!;

        internal string Collect()
        {
            DeckAndGold();
            RestAndTravel();
            RoomRewards();
            CardRewards();
            Victory();
            Shops();
            return JsonSerializer.Serialize(new
            {
                schema = "sts2.run-relic-probes.v1", identity = HeadlessBootstrap.CaptureIdentity(), probes = _rows
            }, new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower });
        }

        private static void Require(bool valid, string reason)
        {
            if (!valid) throw new InvalidOperationException(reason);
        }

        private T Complete<T>(Task<T> task)
        {
            session.RunSync(task);
            Require(task.IsCompletedSuccessfully, "Unexpected suspended native operation.");
            return task.Result;
        }

        private void Pair<T>(string entry, string hook, Func<T> measure, Func<T, T, bool> valid, string seed = "RELIC155")
        {
            Require(_entries.Add(entry), $"Duplicate run relic probe: {entry}");
            var pairHealth = new RunHealth();
            T Arm(bool obtain)
            {
                session.Reset(new JsonObject
                {
                    ["mode"] = "natural_run", ["character"] = "IRONCLAD", ["ascension"] = 0, ["seed"] = seed
                });
                Require(Run.Rng.StringSeed == seed && Run.CurrentActIndex == 0 && Run.GameMode == GameMode.Standard
                    && !Run.IsCustomGame && Run.AscensionLevel == 0 && Run.Players.Single() == Player
                    && Player.Character.Id.Entry == "IRONCLAD" && Player.Relics is [BurningBlood]
                    && Player.Creature is { CurrentHp: 80, MaxHp: 80 } && Player.Gold == 99 && !Player.Potions.Any()
                    && Player.Deck.Cards.Select(c => c.Id).SequenceEqual(Player.Character.StartingDeck.Select(c => c.Id))
                    && Player.Deck.Cards.All(c => !c.IsUpgraded) && !session.WaitingForRunInput,
                    $"{entry}: unexpected natural run baseline");
                if (obtain)
                {
                    var relic = Complete(RelicCmd.Obtain(ResolveRelic(entry).ToMutable(), Player));
                    Require(relic.Owner == Player && relic.Id.Entry == entry && Player.Relics.Count == 2
                        && Player.Relics.Single(r => r.Id.Entry == entry) == relic && Run.IterateHookListeners(null).Contains(relic),
                        $"{entry}: expected one owned, listening relic");
                }
                var observation = measure();
                session.PumpToQuiescence();
                session._audit!.ThrowIfFaulted();
                var health = session._audit.CaptureHealth();
                Require(health["healthy"]!.GetValue<bool>() && !session.WaitingForRunInput
                    && session._suspendedOperations.Count == 0 && Player.Creature.IsAlive
                    && (obtain || Player.Relics is [BurningBlood]), $"{entry}: invalid arm (obtain={obtain}): {health}");
                return observation;
            }

            T control = Arm(false);
            T treatment = Arm(true);
            bool matches = valid(control, treatment);
            session.TeardownCurrentRun();
            var health = pairHealth.Capture();
            var row = new { entry, hook, seed, control, treatment, health };
            if (!health["healthy"]!.GetValue<bool>() || !matches)
                throw new InvalidOperationException($"Invalid native run relic delta: {JsonSerializer.Serialize(row)}");
            _rows.Add(row);
        }

        private sealed record Card(string Entry, string Type, int Level, string? Enchantment, int? Amount);
        private static Card Face(CardModel c) => new(c.Id.Entry, c.Type.ToString(), c.CurrentUpgradeLevel,
            c.Enchantment?.Id.Entry, c.Enchantment?.Amount);

        private void Add(string entry)
        {
            var card = Run.CreateCard(ResolveCard(entry), Player);
            var result = Complete(CardPileCmd.Add(card, PileType.Deck));
            Require(result.success && result.cardAdded.Owner == Player && result.cardAdded.Pile == Player.Deck,
                $"Failed to add {entry} to deck");
        }

        private void DeckAndGold()
        {
            const string added = "AfterCardChangedPiles";
            Pair("BING_BONG", added, () =>
            {
                Add("ANGER");
                var cards = Player.Deck.Cards.Skip(10).ToArray();
                Require(cards.Distinct(ReferenceEqualityComparer.Instance).Count() == cards.Length, "Aliased deck cards");
                return new { added = cards.Select(Face).ToArray() };
            }, (a, b) => a.added is [{ Entry: "ANGER" }] && b.added.SequenceEqual([a.added[0], a.added[0]]));
            Pair("BOOK_OF_FIVE_RINGS", added, () =>
            {
                Player.Creature.SetCurrentHpInternal(40);
                var hp = new List<int>();
                for (int i = 0; i < 5; i++) { Add("ANGER"); hp.Add(Player.Creature.CurrentHp); }
                return new { hp, deck = Player.Deck.Cards.Count };
            }, (a, b) => a.deck == 15 && b.deck == 15 && a.hp is [40, 40, 40, 40, 40] && b.hp is [40, 40, 40, 40, 60]);
            Pair("DARKSTONE_PERIAPT", added, () =>
            {
                Add("DOUBT");
                return new { curse = Player.Deck.Cards.Last().Id.Entry, Player.Creature.MaxHp };
            }, (a, b) => a.curse == "DOUBT" && b.curse == a.curse && a.MaxHp == 80 && b.MaxHp == 86);
            Pair("LUCKY_FYSH", added, () => { Add("ANGER"); return new { Player.Gold }; },
                (a, b) => a.Gold == 99 && b.Gold == 114);

            foreach (var (entry, index) in new[] { ("MOLTEN_EGG", 0), ("TOXIC_EGG", 1), ("FROZEN_EGG", 2), ("FRESNEL_LENS", 1) })
            {
                Pair(entry, "TryModifyCardBeingAddedToDeck", () =>
                {
                    Add("ANGER"); Add("SHRUG_IT_OFF"); Add("INFLAME");
                    return new { added = Player.Deck.Cards.Skip(10).Select(Face).ToArray() };
                }, (a, b) => a.added is [{ Type: "Attack" }, { Type: "Skill" }, { Type: "Power" }]
                    && a.added.All(c => c is { Level: 0, Enchantment: null })
                    && b.added.SequenceEqual(a.added.Select((c, i) => i != index ? c : entry == "FRESNEL_LENS"
                        ? c with { Enchantment = "NIMBLE", Amount = 2 } : c with { Level = 1 })));
            }

            foreach (var (entry, gold, maxHp) in new[] { ("BOWLER_HAT", 149, 80), ("ECTOPLASM", 99, 80), ("DRAGON_FRUIT", 139, 81) })
            {
                Pair(entry, entry == "DRAGON_FRUIT" ? "AfterGoldGained" : "ModifyGoldGained", () =>
                {
                    session.RunSync(PlayerCmd.GainGold(40, Player));
                    return new { Player.Gold, Player.Creature.MaxHp };
                }, (a, b) => a is { Gold: 139, MaxHp: 80 } && b.Gold == gold && b.MaxHp == maxHp);
            }
        }

        private void Enter(RoomType room, MapPointType type)
        {
            var point = Run.Map.GetAllMapPoints().Where(p => p.PointType == type).MinBy(p => p.coord.row)
                ?? throw new InvalidOperationException($"No {type} point on generated map");
            session.RunSync(RunManager.Instance.EnterMapCoordDebug(point.coord, room, type, showTransition: false));
            session.PumpToQuiescence();
            Require(Run.CurrentMapPoint == point && Run.CurrentRoom?.RoomType == room, $"Failed to enter {room} at {type}");
        }

        private void RestAndTravel()
        {
            foreach (var (entry, extra) in new[] { ("GIRYA", "LIFT"), ("MEAT_CLEAVER", "COOK"), ("SHOVEL", "DIG") })
                Pair(entry, "TryModifyRestSiteOptions", () => new
                {
                    enabled = RestSiteOption.Generate(Player).Where(o => o.IsEnabled).Select(o => o.OptionId).ToArray()
                }, (a, b) => a.enabled is ["HEAL", "SMITH"] && b.enabled.SequenceEqual(a.enabled.Append(extra)));
            Pair("MINIATURE_TENT", "ShouldDisableRemainingRestSiteOptions",
                () => new { disable = Hook.ShouldDisableRemainingRestSiteOptions(Run, Player) }, (a, b) => a.disable && !b.disable);
            foreach (var (entry, hp, maxHp) in new[] { ("REGAL_PILLOW", 79, 80), ("STONE_HUMIDIFIER", 69, 85) })
                Pair(entry, entry == "REGAL_PILLOW" ? "ModifyRestSiteHealAmount" : "AfterRestSiteHeal", () =>
                {
                    Player.Creature.SetCurrentHpInternal(40);
                    Enter(RoomType.RestSite, MapPointType.RestSite);
                    session.RunSync(HealRestSiteOption.ExecuteRestSiteHeal(Player, false));
                    return new { Player.Creature.CurrentHp, Player.Creature.MaxHp };
                }, (a, b) => a is { CurrentHp: 64, MaxHp: 80 } && b.CurrentHp == hp && b.MaxHp == maxHp);
            foreach (var entry in new[] { "DREAM_CATCHER", "TINY_MAILBOX" })
                Pair(entry, "TryModifyRestSiteHealRewards", () =>
                {
                    var rewards = new List<Reward>();
                    Hook.ModifyRestSiteHealRewards(Run, Player, rewards, false);
                    return Contents(Complete(RewardsCmd.GenerateCustom(Player, rewards)));
                }, (a, b) => a.Count == 0 && (entry == "DREAM_CATCHER"
                    ? b.Count == 1 && b.Offers is [{ Odds: "RegularEncounter" }]
                    : b.Count == 2 && b.Potions.Length == 2));

            foreach (var (entry, room, point, hp) in new[]
            {
                ("ETERNAL_FEATHER", RoomType.RestSite, MapPointType.RestSite, 46),
                ("MEAL_TICKET", RoomType.Shop, MapPointType.Shop, 55),
                ("PLANISPHERE", RoomType.Shop, MapPointType.Unknown, 45)
            })
                Pair(entry, "AfterRoomEntered", () =>
                {
                    Player.Creature.SetCurrentHpInternal(40);
                    Enter(room, point);
                    return new { point = Run.CurrentMapPoint!.PointType.ToString(), room = Run.CurrentRoom!.RoomType.ToString(),
                        deck = Player.Deck.Cards.Count, Player.Creature.CurrentHp };
                }, (a, b) => a.deck == 10 && b.deck == 10 && a.CurrentHp == 40 && b.CurrentHp == hp);
            foreach (var (entry, energy) in new[] { ("FAKE_VENERABLE_TEA_SET", 4), ("VENERABLE_TEA_SET", 5) })
                Pair(entry, "AfterEnergyReset", () =>
                {
                    bool Armed() => Player.Relics.Any(r => r is FakeVenerableTeaSet { GainEnergyInNextCombat: true }
                        or VenerableTeaSet { GainEnergyInNextCombat: true });
                    Enter(RoomType.RestSite, MapPointType.RestSite);
                    bool afterRest = Armed();
                    Enter(RoomType.Monster, MapPointType.Monster);
                    return new { afterRest, Player.PlayerCombatState!.Energy, afterReset = Armed() };
                }, (a, b) => a is { afterRest: false, Energy: 3, afterReset: false } && b.afterRest && b.Energy == energy && !b.afterReset);
            Pair("WINGED_BOOTS", "ShouldAllowFreeTravel", () => new { freeTravel = Hook.ShouldAllowFreeTravel(Run) },
                (a, b) => !a.freeTravel && b.freeTravel);
            Pair("JUZU_BRACELET", "ModifyUnknownMapPointRoomTypes", () =>
            {
                var types = new HashSet<RoomType> { RoomType.Monster, RoomType.Elite, RoomType.Shop, RoomType.Treasure, RoomType.Event };
                return new { rooms = Hook.ModifyUnknownMapPointRoomTypes(Run, types).Select(t => t.ToString()).Order(StringComparer.Ordinal).ToArray() };
            }, (a, b) => a.rooms is ["Elite", "Event", "Monster", "Shop", "Treasure"] && b.rooms is ["Event", "Shop", "Treasure"]);
        }

        private CombatRoom Room(RoomType type) => new(Run.Act.PullNextEncounter(type).ToMutable(), Run);
        private sealed record Offer(string Odds, bool Reroll, Card[] Cards);
        private sealed record Rewards(int Count, int[] Gold, string[] Relics, string[] Potions, Offer[] Offers);

        private Rewards Contents(RewardsSet set)
        {
            var rewards = set.Rewards;
            Require(rewards.All(r => r.Player == Player && r.IsPopulated), "Invalid reward owner or content");
            var result = new Rewards(rewards.Count, rewards.OfType<GoldReward>().Select(r => r.Amount).ToArray(),
                rewards.OfType<RelicReward>().Select(r => r.Relic!.Id.Entry).ToArray(),
                rewards.OfType<PotionReward>().Select(r => r.Potion!.Id.Entry).ToArray(),
                rewards.OfType<CardReward>().Select(r => new Offer(r.Options.RarityOdds.ToString(), r.CanReroll, r.Cards.Select(Face).ToArray())).ToArray());
            Require(result.Count == result.Gold.Length + result.Relics.Length + result.Potions.Length + result.Offers.Length
                && result.Offers.All(o => o.Cards.Length == 3), "Unexpected generated reward shape");
            return result;
        }

        private void RoomRewards()
        {
            foreach (var (entry, room) in new[]
            {
                ("AMETHYST_AUBERGINE", RoomType.Monster), ("BLACK_STAR", RoomType.Elite), ("LAVA_ROCK", RoomType.Boss),
                ("PRAYER_WHEEL", RoomType.Monster), ("WHITE_STAR", RoomType.Elite), ("DRIFTWOOD", RoomType.Monster),
                ("WHITE_BEAST_STATUE", RoomType.Monster)
            })
            {
                string hook = entry switch
                {
                    "DRIFTWOOD" => "TryModifyRewardsLate", "WHITE_BEAST_STATUE" => "ShouldForcePotionReward", _ => "TryModifyRewards"
                };
                Pair(entry, hook, () => Contents(Complete(RewardsCmd.GenerateForRoomEnd(Player, Room(room)))), (a, b) =>
                {
                    if (a.Gold is not [> 0] || a.Offers is not [{ Reroll: false }] || a.Potions.Length > 1
                        || a.Relics.Length != (room == RoomType.Elite ? 1 : 0)
                        || a.Offers[0].Odds != CardCreationOptions.ForRoom(Player, room).RarityOdds.ToString()) return false;
                    if (entry == "WHITE_BEAST_STATUE") return a.Potions.Length == 0 && b.Potions.Length == 1 && b.Count == a.Count + 1;
                    if (a.Offers[0].Odds != b.Offers[0].Odds || !a.Offers[0].Cards.SequenceEqual(b.Offers[0].Cards)
                        || !a.Potions.SequenceEqual(b.Potions)) return false;
                    return entry switch
                    {
                        "AMETHYST_AUBERGINE" => b.Gold.SequenceEqual(a.Gold.Append(15)),
                        "BLACK_STAR" => b.Relics.Length == 2 && a.Relics[0] == b.Relics[0] && b.Relics[0] != b.Relics[1],
                        "LAVA_ROCK" => b.Relics.Length == 2 && b.Relics[0] != b.Relics[1],
                        "PRAYER_WHEEL" => b.Offers is [_, { Odds: "RegularEncounter" }],
                        "WHITE_STAR" => b.Offers is [_, { Odds: "BossEncounter" }],
                        "DRIFTWOOD" => b.Offers is [{ Reroll: true }],
                        _ => false
                    };
                });
            }
        }

        private void CardRewards()
        {
            Pair("DINGY_RUG", "ModifyCardRewardCreationOptions", () =>
            {
                var options = new CardReward(CardCreationOptions.ForRoom(Player, RoomType.Monster), 3, Player).Options;
                var pools = Hook.ModifyCardRewardCreationOptions(Run, Player, options).CardPools;
                return new { pools = pools.Select(p => p.GetType().Name).ToArray() };
            }, (a, b) => a.pools is [nameof(IroncladCardPool)] && b.pools is [nameof(IroncladCardPool), nameof(ColorlessCardPool)]);
            foreach (var entry in new[] { "GLITTER", "WING_CHARM", "LAVA_LAMP", "SILVER_CRUCIBLE", "LASTING_CANDY" })
                Pair(entry, entry == "LASTING_CANDY" ? "TryModifyCardRewardOptions" : "TryModifyCardRewardOptionsLate", () =>
                {
                    if (entry == "LAVA_LAMP") Enter(RoomType.Monster, MapPointType.Monster);
                    if (entry == "LASTING_CANDY")
                    {
                        var first = Room(RoomType.Monster);
                        var rewards = Complete(RewardsCmd.GenerateForRoomEnd(Player, first));
                        Require(Contents(rewards).Offers.Length == 1, "Expected first combat card offer");
                        session.RunSync(Hook.BeforeCombatRewardOffered(rewards, Run, first));
                    }
                    var room = Run.CurrentRoom as CombatRoom ?? Room(RoomType.Monster);
                    var offer = Complete(RewardsCmd.GenerateForRoomEnd(Player, room)).Rewards.OfType<CardReward>().Single();
                    return new { cards = offer.Cards.Select(Face).ToArray() };
                }, (a, b) =>
                {
                    if (a.cards.Length != 3 || !a.cards.All(c => c is { Level: 0, Enchantment: null })) return false;
                    return entry switch
                    {
                        "GLITTER" => b.cards.SequenceEqual(a.cards.Select(c => c with { Enchantment = "GLAM", Amount = 1 })),
                        "WING_CHARM" => b.cards.Count(c => c.Enchantment != null) == 1 && b.cards.SequenceEqual(a.cards.Select((c, i) =>
                            b.cards[i].Enchantment == null ? c : c with { Enchantment = "SWIFT", Amount = 1 })),
                        "LASTING_CANDY" => b.cards is [_, _, _, { Type: "Power" }] && b.cards.Take(3).SequenceEqual(a.cards)
                            && !a.cards.Any(c => c.Entry == b.cards[3].Entry),
                        _ => b.cards.SequenceEqual(a.cards.Select(c => c with { Level = 1 }))
                    };
                });
            Pair("PAELS_WING", "TryModifyCardRewardAlternatives", () =>
            {
                var alternatives = new List<string[]>();
                int before = Player.Relics.Count;
                for (int i = 0; i < 2; i++)
                {
                    var offer = Complete(RewardsCmd.GenerateForRoomEnd(Player, Room(RoomType.Monster))).Rewards.OfType<CardReward>().Single();
                    var choices = CardRewardAlternative.Generate(offer);
                    alternatives.Add(choices.Select(c => c.OptionId).ToArray());
                    if (choices.SingleOrDefault(c => c.OptionId == "SACRIFICE") is { } sacrifice) session.RunSync(sacrifice.OnSelect());
                    if (i == 0) Require(Player.Relics.Count == before, "Unexpected first sacrifice reward");
                }
                return new { alternatives, gained = Player.Relics.Skip(before).Select(r => r.Id.Entry).ToArray() };
            }, (a, b) => a.alternatives.All(o => o is ["Skip"]) && b.alternatives.All(o => o is ["Skip", "SACRIFICE"])
                && a.gained.Length == 0 && b.gained.Length == 1);
        }

        private void Victory()
        {
            Pair("WAR_HAMMER", "AfterCombatVictory", () =>
            {
                session.RunSync(Hook.AfterCombatVictory(Run, null, Room(RoomType.Elite)));
                return new { deck = Player.Deck.Cards.Select(Face).ToArray() };
            }, (a, b) => a.deck.Length == 10 && a.deck.All(c => c.Level == 0) && b.deck.Count(c => c.Level == 1) == 4
                && b.deck.All(c => c.Level is 0 or 1) && b.deck.Select(c => c with { Level = 0 }).SequenceEqual(a.deck));
            Pair("SWORD_OF_STONE", "AfterCombatVictory", () =>
            {
                var inventory = new List<string[]>();
                for (int i = 0; i < 5; i++)
                {
                    session.RunSync(Hook.AfterCombatVictory(Run, null, Room(RoomType.Elite)));
                    inventory.Add(Player.Relics.Select(r => r.Id.Entry).ToArray());
                }
                return new { inventory };
            }, (a, b) => a.inventory.All(s => s is ["BURNING_BLOOD"]) && b.inventory.Take(4).All(s => s is ["BURNING_BLOOD", "SWORD_OF_STONE"])
                && b.inventory[4] is ["BURNING_BLOOD", "SWORD_OF_JADE"]);
        }

        private void Shops()
        {
            foreach (var (entry, price, refill) in new[] { ("MEMBERSHIP_CARD", 37, false), ("THE_COURIER", 60, true) })
                Pair(entry, "ModifyMerchantPrice", () =>
                {
                    Enter(RoomType.Shop, MapPointType.Shop);
                    var stock = RunManager.Instance.MerchantSynchronizer.GetInventoryFor(Player);
                    return new { removalPrice = stock.CardRemovalEntry!.Cost,
                        refill = Hook.ShouldRefillMerchantEntry(Run, stock.CardEntries.First(), Player) };
                }, (a, b) => a is { removalPrice: 75, refill: false } && b.removalPrice == price && b.refill == refill);
            Pair("LORDS_PARASOL", "AfterRoomEntered", () =>
            {
                int before = Player.Relics.Count;
                Enter(RoomType.Shop, MapPointType.Shop);
                var stock = RunManager.Instance.MerchantSynchronizer.GetInventoryFor(Player);
                if (Player.Relics.OfType<LordsParasol>().SingleOrDefault() is { } parasol)
                {
                    var purchase = parasol.LastPurchaseEverythingTask ?? throw new InvalidOperationException("Purchase not started");
                    Require(session._pendingChoice is PendingCardChoice { Source: nameof(CardSelectCmd.FromDeckGeneric), MaxSelect: 1 },
                        "Expected final merchant card removal");
                    session.StepAnswerChoice(new JsonObject { ["option_indices"] = new JsonArray(0) });
                    session.RunSync(purchase);
                }
                return new
                {
                    stocked = stock.AllEntries.Count(e => e.IsStocked), removal = stock.CardRemovalEntry!.Used, Player.Gold,
                    deck = Player.Deck.Cards.Select(c => c.Id.Entry).ToArray(),
                    cardsForSale = stock.CardEntries.Where(e => e.IsStocked).Select(e => e.CreationResult!.Card.Id.Entry).ToArray(),
                    relicsForSale = stock.RelicEntries.Where(e => e.IsStocked).Select(e => e.Model!.Id.Entry).ToArray(),
                    potionsForSale = stock.PotionEntries.Where(e => e.IsStocked).Select(e => e.Model!.Id.Entry).ToArray(),
                    acquiredRelics = Player.Relics.Skip(before).Select(r => r.Id.Entry).ToArray(),
                    potions = Player.Potions.Select(p => p.Id.Entry).ToArray()
                };
            }, (a, b) => a is { stocked: 14, removal: false, Gold: 99, deck.Length: 10, acquiredRelics.Length: 0, potions.Length: 0 }
                && b is { stocked: 0, removal: true, Gold: 99 } && b.deck.SequenceEqual(a.deck.Skip(1).Concat(a.cardsForSale))
                && b.acquiredRelics.SequenceEqual(a.relicsForSale) && b.potions.SequenceEqual(a.potionsForSale));
        }
    }
}
