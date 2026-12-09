using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Sts2Oracle;

public static partial class Program
{
    private enum ExpeditionPhase { Map, Room, Combat, Rewards, ActComplete, FinalEvent, Won, Lost, Abandoned }
    private enum ExpeditionRoom { Event, Monster, Boss }
    private readonly record struct ExpeditionCoord(int Column, int Row);
    private sealed record ExpeditionPoint(ExpeditionRoom Room, params ExpeditionCoord[] Children);
    private sealed record ExpeditionMap(ExpeditionCoord Start, ExpeditionCoord Boss, ExpeditionCoord? SecondBoss,
        Dictionary<ExpeditionCoord, ExpeditionPoint> Points);
    private abstract record ExpeditionOffer;
    private sealed record ExpeditionGold(int Amount) : ExpeditionOffer;
    private sealed record ExpeditionCards(params TCard[] Cards) : ExpeditionOffer;
    private sealed record ExpeditionPotion(string Entry) : ExpeditionOffer;
    // One alternative is an ordinary independent reward. Multiple alternatives share one slot.
    private sealed record ExpeditionReward(params ExpeditionOffer[] Alternatives);

    // This reference drives source-level transitions for the explicit fixture below. Room types,
    // enemies, reward contents and maps are inputs, not predictions about world generation.
    private sealed class ExpeditionReferenceRun(ExpeditionMap map, List<TCard> deck, int actCount, int hp = 53)
    {
        private const decimal BaseMonsterOdds = 0.10m;
        private ExpeditionMap _map = map;
        private readonly RngOracle _shuffle = new(0x2222222222222222UL);
        private readonly RngOracle _combatTargets = new(0x8888888888888888UL);
        private int _nextInstanceId = 1000;
        private ExpeditionRoom? _parent;
        private bool _resumeParent;
        private ExpeditionReward?[] _rewards = [];

        public ExpeditionPhase Phase { get; private set; } = ExpeditionPhase.Map;
        public ExpeditionRoom? Room { get; private set; }
        public TSimState? Combat { get; private set; }
        public int Hp { get; private set; } = hp;
        public int MaxHp { get; private set; } = 75;
        public int Gold { get; private set; } = 99;
        public int TotalFloors { get; private set; }
        public int Act { get; private set; }
        public decimal MonsterOdds { get; private set; } = 0.50m;
        public List<ExpeditionCoord> Visited { get; } = [];
        public ExpeditionCoord Coord => Visited.Count == 0 ? _map.Start : Visited[^1];
        public IReadOnlyList<TCard> Deck => deck;
        public List<string?> Potions { get; private set; } = [];
        public int PendingRewards => _rewards.Count(static reward => reward != null);
        public bool NavigationReset => Visited.Count == 0 && Coord == _map.Start && MonsterOdds == BaseMonsterOdds;

        // NMapScreen enables child points; RunManager.EnterMapCoord records one visit.
        // RunState.TotalFloor counts history entries, not a coordinate's row.
        public bool EnterPoint(ExpeditionCoord coord)
        {
            if (Phase != ExpeditionPhase.Map || !_map.Points.TryGetValue(coord, out var point) || Visited.Contains(coord))
                return false;
            if (Visited.Count == 0 ? coord != _map.Start : !_map.Points[Coord].Children.Contains(coord))
                return false;
            Visited.Add(coord);
            TotalFloors++;
            Room = point.Room;
            Phase = ExpeditionPhase.Room;
            return true;
        }

        public bool LeaveEvent()
        {
            if (Phase != ExpeditionPhase.Room || Room != ExpeditionRoom.Event) return false;
            Phase = ExpeditionPhase.Map;
            Room = null;
            return true;
        }

        public bool EnterCombatChild()
        {
            if (Phase != ExpeditionPhase.Room || Room != ExpeditionRoom.Event) return false;
            _parent = Room;
            Room = ExpeditionRoom.Monster;
            return true;
        }

        private bool InCombatRoom => Phase == ExpeditionPhase.Room && Room is ExpeditionRoom.Monster or ExpeditionRoom.Boss;

        // Player.PopulateCombatState clones the permanent cards and shuffles the draw pile;
        // CombatManager does a first-turn setup with fresh energy, orbs and an opening draw.
        public bool StartFight(int enemyHp, string enemyEntry, params ExpeditionReward?[] rewards)
        {
            if (!InCombatRoom || enemyHp <= 0) return false;
            var cards = new List<TCard>(deck.Count);
            foreach (var permanent in deck)
            {
                var copy = permanent.Clone();
                copy.InstId = _nextInstanceId++;
                copy.EnergyCostModifiers = null;
                copy.StarCostModifiers = null;
                cards.Add(copy);
            }
            var player = new TPlayer
            {
                Pid = 1, Cid = PlayerCreatureId, BaseMaxEnergy = 3, TurnNumber = 1, OrbCapacity = 3,
                Draw = RngOracle.UnstableShuffleGeneric(cards, _shuffle), Potions = new(Potions)
            };
            var fighting = new TSimState
            {
                ActIndex = Act, Gold = Gold, TotalFloors = TotalFloors,
                Rng = _combatTargets, NextInstanceId = _nextInstanceId, Players = [player],
                Creatures =
                [
                    new TCreature { Id = PlayerCreatureId, Entry = "DEFECT", Side = 1, Pid = 1, Hp = Hp, MaxHp = MaxHp },
                    new TCreature { Id = EnemyCreatureId, Entry = enemyEntry, Side = 2, Hp = enemyHp, MaxHp = enemyHp }
                ]
            };
            _rewards = rewards;
            Phase = ExpeditionPhase.Combat;
            Combat = fighting;
            OpenWireCombat(fighting);
            ObserveCombatEnd(fighting);
            return true;
        }

        public bool Play(string entry, int? target)
        {
            if (Phase != ExpeditionPhase.Combat || Combat is not { } fighting ||
                fighting.FindP(1)?.Hand.Find(card => card.Entry == entry) is not { } cardInHand ||
                !TryPlayCombatCard(fighting, 1, cardInHand.InstId, target)) return false;
            ObserveCombatEnd(fighting);
            return true;
        }

        public bool EndTurn()
        {
            if (Phase != ExpeditionPhase.Combat || Combat is not { } fighting) return false;
            RunRound(fighting, RunTier1Monster);
            ObserveCombatEnd(fighting);
            return true;
        }

        private void ObserveCombatEnd(TSimState fighting)
        {
            if (fighting.IsInProgress) return;
            // Read the engine's ended state before dropping it. Pending loss does not
            // run the victory path (CombatManager.ProcessPendingLoss / EndCombatInternal).
            var creature = fighting.FindC(PlayerCreatureId)!;
            Hp = creature.Hp;
            MaxHp = creature.MaxHp;
            _nextInstanceId = fighting.NextInstanceId;
            Potions = fighting.FindP(1)!.Potions;
            Combat = null; // Player.AfterCombatEnd: no fight-local piles, modifiers, powers or block survive.
            if (Hp > 0) Phase = ExpeditionPhase.Rewards;
            else
            {
                Phase = ExpeditionPhase.Lost;
                _rewards = [];
            }
        }

        // CombatRoom.StartPreFinishedCombat goes straight to room-end rewards. The
        // restored stack has already entered its map point; do not replay it or the fight.
        public bool RestoreRewards(bool resumeParent, params ExpeditionReward?[] populated)
        {
            if (!InCombatRoom || (resumeParent && _parent == null)) return false;
            _rewards = populated;
            _resumeParent = resumeParent;
            Phase = ExpeditionPhase.Rewards;
            return true;
        }

        private ExpeditionReward? RewardAt(int slot) =>
            Phase == ExpeditionPhase.Rewards && (uint)slot < (uint)_rewards.Length ? _rewards[slot] : null;

        private ExpeditionOffer? Available(int slot, int option)
        {
            if (RewardAt(slot) is not { } reward || (uint)option >= (uint)reward.Alternatives.Length) return null;
            return reward.Alternatives[option];
        }

        // GoldReward.OnSelect gains gold. CardReward.OnSelect adds the chosen card to Deck.
        // Reward.SelectUnsynchronized notifies the linked parent: the other offers close too.
        public bool ClaimGold(int slot, int option = 0)
        {
            if (Available(slot, option) is not ExpeditionGold gold) return false;
            Gold += gold.Amount;
            _rewards[slot] = null;
            return true;
        }

        public bool ChooseCard(int slot, int index, int option = 0)
        {
            if (Available(slot, option) is not ExpeditionCards cards || (uint)index >= (uint)cards.Cards.Length)
                return false;
            var selected = cards.Cards[index].Clone();
            selected.InstId = _nextInstanceId++;
            deck.Add(selected);
            _rewards[slot] = null;
            return true;
        }

        // PotionReward.OnSelect leaves the reward open on TooFull. Player.AddPotionInternal
        // fills the first null slot; it neither inserts nor overflows the fixed inventory.
        public bool ClaimPotion(int slot, int option = 0)
        {
            if (Available(slot, option) is not ExpeditionPotion potion) return false;
            int index = Potions.IndexOf(null);
            if (index < 0) return false;
            Potions[index] = potion.Entry;
            _rewards[slot] = null;
            return true;
        }

        public bool DiscardPotion(int slot)
        {
            if ((uint)slot >= (uint)Potions.Count || Potions[slot] == null) return false;
            Potions[slot] = null; // Player.RemovePotionInternal: no compaction.
            return true;
        }

        public bool SkipReward(int slot)
        {
            // CardReward.OnSkipped leaves the permanent deck untouched.
            if (RewardAt(slot) == null) return false;
            _rewards[slot] = null;
            return true;
        }

        public bool LeaveRewards()
        {
            if (Phase != ExpeditionPhase.Rewards || PendingRewards != 0) return false;
            // RunManager.ProceedFromTerminalRewardsScreenAsync may resume the parent event.
            // The last boss point is the second boss when present (CombatManager.EndCombatInternal).
            if (_resumeParent)
            {
                Phase = ExpeditionPhase.Room;
                Room = _parent;
            }
            else
            {
                var lastBoss = _map.SecondBoss ?? _map.Boss;
                Phase = Room == ExpeditionRoom.Boss && Coord == lastBoss ? ExpeditionPhase.ActComplete : ExpeditionPhase.Map;
                Room = null;
            }
            _parent = null;
            _resumeParent = false;
            _rewards = [];
            return true;
        }

        public bool EnterNextAct(ExpeditionMap next)
        {
            if (Phase != ExpeditionPhase.ActComplete || Act + 1 >= actCount) return false;
            // RunManager.SetActInternal clears this act's visits and resets unknown-point odds.
            Act++;
            _map = next;
            Visited.Clear();
            MonsterOdds = BaseMonsterOdds;
            Phase = ExpeditionPhase.Map;
            return true;
        }

        public bool EnterFinalEvent()
        {
            if (Phase != ExpeditionPhase.ActComplete || Act + 1 != actCount) return false;
            // RunManager.EnterNextAct opens TheArchitect, which separately calls WinRun.
            Room = ExpeditionRoom.Event;
            Phase = ExpeditionPhase.FinalEvent;
            return true;
        }

        public bool ConfirmVictory()
        {
            if (Phase != ExpeditionPhase.FinalEvent) return false;
            Phase = ExpeditionPhase.Won;
            return true;
        }

        public bool Abandon()
        {
            if (Phase is ExpeditionPhase.Won or ExpeditionPhase.Lost or ExpeditionPhase.Abandoned) return false;
            Phase = ExpeditionPhase.Abandoned;
            Combat = null;
            _rewards = [];
            return true;
        }
    }

    private sealed class WireExpeditionRelicObtain
    {
        [JsonPropertyName("player")] public WirePlayer? Player { get; set; }
        [JsonPropertyName("relicEntry")] public string RelicEntry { get; set; } = "";
        [JsonPropertyName("selectedCardIds")] public int[]? SelectedCardIds { get; set; }
        [JsonPropertyName("gold")] public int Gold { get; set; } = 99;
        [JsonPropertyName("nonCombatGenerationRng")] public WireRng? NonCombatGenerationRng { get; set; }
    }

    private sealed class WireExpeditionRunCards
    {
        [JsonPropertyName("stage")] public string Stage { get; set; } = "";
        [JsonPropertyName("player")] public WirePlayer? Player { get; set; }
        [JsonPropertyName("cards")] public List<WireCard>? Cards { get; set; }
        [JsonPropertyName("noHookUpgrades")] public bool NoHookUpgrades { get; set; }
        [JsonPropertyName("isCardReward")] public bool IsCardReward { get; set; } = true;
        [JsonPropertyName("noModifyHooks")] public bool NoModifyHooks { get; set; }
        [JsonPropertyName("inCombatRoom")] public bool InCombatRoom { get; set; } = true;
        [JsonPropertyName("active")] public bool Active { get; set; } = true;
        [JsonPropertyName("rewardsRng")] public WireRng? RewardsRng { get; set; }
    }

    private sealed class WireExpeditionEnterTreasure
    {
        [JsonPropertyName("player")] public WirePlayer? Player { get; set; }
        [JsonPropertyName("active")] public bool Active { get; set; } = true;
    }

    private static int ExpeditionRelicUses(WireRelic relic) => Math.Max(0, relic.Counter ?? 0);

    private static bool CanConsumeExpeditionReward(WireRelic relic) =>
        !relic.IsMelted && (relic.ModelEntry switch
        {
            "SILKEN_TRESS" => ExpeditionRelicUses(relic) < 1,
            "SILVER_CRUCIBLE" => ExpeditionRelicUses(relic) < 3,
            _ => false
        });

    private static bool CanEnchantExpeditionCard(TCard card) =>
        card.Enchantment == CardEnchantmentKind.None && card.CardType is not ("status" or "curse" or "quest");

    private static void AppendExpeditionRng(StringBuilder result, RngOracle? rng)
    {
        if (rng != null)
            result.Append(CultureInfo.InvariantCulture, $"|rng:{rng.Counter}:{rng.State.Clone().NextULongInner()}");
    }

    private static string EvalExpeditionRelicObtain(string rawJson)
    {
        try
        {
            var request = JsonSerializer.Deserialize<WireExpeditionRelicObtain>(rawJson);
            if (request?.Player is not { } player) return "ERR:invalid relic obtain payload";

            var (enchantment, entry, rarity, amount, min, max) = request.RelicEntry switch
            {
                "PAELS_CLAW" => (CardEnchantmentKind.Goopy, "GOOPY", "ancient", 1, 0, 0),
                "TRI_BOOMERANG" => (CardEnchantmentKind.Instinct, "INSTINCT", "ancient", 1, 3, 3),
                "PUNCH_DAGGER" => (CardEnchantmentKind.Momentum, "MOMENTUM", "shop", 5, 1, 1),
                "GNARLED_HAMMER" => (CardEnchantmentKind.Sharp, "SHARP", "shop", 3, 0, 3),
                "KIFUDA" => (CardEnchantmentKind.Adroit, "ADROIT", "shop", 3, 0, 3),
                "BEAUTIFUL_BRACELET" => (CardEnchantmentKind.Swift, "SWIFT", "ancient", 2, 0, 4),
                "WING_CHARM" or "LAVA_LAMP" => (CardEnchantmentKind.None, "-", "shop", 0, 0, 0),
                "GLITTER" or "SILKEN_TRESS" or "SILVER_CRUCIBLE" or "PAELS_BLOOD" or "BLESSED_ANTLER" or "DIAMOND_DIADEM" =>
                    (CardEnchantmentKind.None, "-", "ancient", 0, 0, 0),
                "FRESNEL_LENS" => (CardEnchantmentKind.None, "-", "event", 0, 0, 0),
                "MOLTEN_EGG" or "FROZEN_EGG" or "TOXIC_EGG" => (CardEnchantmentKind.None, "-", "rare", 0, 0, 0),
                _ => throw new WireReplayRejected($"unsupported relic obtain: {request.RelicEntry}")
            };

            // RelicCmd.Obtain appends before invoking AfterObtained.
            player.Relics.Add(new WireRelic { ModelEntry = request.RelicEntry, Rarity = rarity,
                Counter = request.RelicEntry == "LAVA_LAMP" ? 0 : null });
            bool losesGold = request.RelicEntry == "SILKEN_TRESS";
            if (losesGold) request.Gold = 0;
            bool goopy = enchantment == CardEnchantmentKind.Goopy;
            bool randomSwift = enchantment == CardEnchantmentKind.Swift;
            var wireDeck = player.Deck ?? [];
            var deck = new List<TCard>(wireDeck.Count);
            List<TCard>? candidates = null;
            foreach (var wireCard in wireDeck)
            {
                var card = DecodeWireCard(wireCard);
                deck.Add(card);
                if (!card.Unplayable && CanEnchantExpeditionCard(card) && (enchantment switch
                    {
                        CardEnchantmentKind.None => false,
                        CardEnchantmentKind.Adroit or CardEnchantmentKind.Swift => true,
                        CardEnchantmentKind.Goopy => wireCard.Tags.Contains("defend"),
                        _ => card.CardType == "attack"
                    }))
                    (candidates ??= []).Add(card);
            }

            // Pael's Claw and Beautiful Bracelet bypass manual selection;
            // FromDeckForEnchantment takes all candidates when there are no more than MinSelect.
            var selected = request.SelectedCardIds;
            if (goopy || randomSwift || (candidates?.Count ?? 0) <= min)
            {
                if (selected != null) return "ERR:unexpected deck enchantment selection";
            }
            else
            {
                if (selected == null) return "ERR:missing deck enchantment selection";
                if (selected.Length < min || selected.Length > max) return "ERR:invalid deck enchantment selection";
                for (int i = 0; i < selected.Length; i++)
                    if (selected.AsSpan(0, i).Contains(selected[i]))
                        return "ERR:invalid deck enchantment selection";
            }

            var rng = request.NonCombatGenerationRng is { } wireRng ? DecodeWireRng(wireRng) : null;
            if (randomSwift)
                candidates = RngOracle.UnstableShuffleGeneric(candidates ?? [],
                    rng ?? throw new WireReplayRejected("missing player non-combat generation RNG"));

            int applied = 0;
            if (candidates != null)
            {
                foreach (var card in candidates)
                {
                    if (randomSwift && applied == max) break;
                    if (selected != null && !selected.AsSpan().Contains(card.InstId)) continue;
                    card.Enchantment = enchantment;
                    card.EnchantmentAmount = amount;
                    card.Exhausts |= goopy;
                    applied++;
                }
            }
            if (selected != null && applied != selected.Length) return "ERR:invalid deck enchantment selection";

            var result = new StringBuilder();
            for (int i = 0; i < player.Relics.Count; i++)
            {
                if (i > 0) result.Append(',');
                result.Append(player.Relics[i].ModelEntry);
            }
            result.Append('|');
            if (deck.Count == 0) result.Append('-');
            for (int i = 0; i < deck.Count; i++)
            {
                if (i > 0) result.Append(',');
                var card = deck[i];
                var previous = wireDeck[i].Enchantment ?? wireDeck[i].ReplayEnchantment;
                string cardEntry = previous?.ModelEntry ?? (card.Enchantment == CardEnchantmentKind.None ? "-" : entry);
                int cardAmount = previous?.Amount ?? card.EnchantmentAmount;
                result.Append(CultureInfo.InvariantCulture, $"{card.InstId}@{cardEntry}:{cardAmount}:{(card.Exhausts ? 1 : 0)}");
            }
            AppendExpeditionRng(result, rng);
            if (losesGold) result.Append(CultureInfo.InvariantCulture, $"|gold:{request.Gold}");
            return result.ToString();
        }
        catch (WireReplayRejected error) { return $"ERR:{error.Message}"; }
        catch (JsonException) { return "ERR:invalid relic obtain payload"; }
    }

    private static string EvalExpeditionRunCards(string rawJson)
    {
        try
        {
            var request = JsonSerializer.Deserialize<WireExpeditionRunCards>(rawJson);
            if (request?.Player is not { } player || request.Cards is not { } wireCards)
                return "ERR:invalid run card payload";
            if (request.Stage is not ("reward" or "merchant" or "add")) return "ERR:unknown run card stage";

            var cards = wireCards.ConvertAll(static card => DecodeWireCard(card));
            var rng = request.RewardsRng is { } wireRng ? DecodeWireRng(wireRng) : null;
            if (request.Active && (request.Stage == "reward" ? !request.NoModifyHooks : cards.Count > 0))
                ApplyExpeditionRunCardHooks(request, player, cards, rng);

            var result = new StringBuilder();
            if (cards.Count == 0) result.Append('-');
            for (int i = 0; i < cards.Count; i++)
            {
                if (i > 0) result.Append(',');
                var wire = wireCards[i];
                var card = cards[i];
                var previous = wire.Enchantment ?? wire.ReplayEnchantment;
                string entry = previous?.ModelEntry ?? (card.Enchantment switch
                {
                    CardEnchantmentKind.Nimble => "NIMBLE",
                    CardEnchantmentKind.Swift => "SWIFT",
                    CardEnchantmentKind.Glam => "GLAM",
                    _ => "-"
                });
                int amount = previous?.Amount ?? card.EnchantmentAmount;
                result.Append(CultureInfo.InvariantCulture,
                    $"{card.InstId}@{entry}:{amount}:{card.UpgradeLevel}:{card.Cost}:{card.BaseDamage:G29}:{card.BaseBlock:G29}");
            }
            AppendExpeditionRng(result, rng);
            bool hasConsumable = false;
            foreach (var relic in player.Relics)
            {
                if (relic.ModelEntry is not ("SILKEN_TRESS" or "SILVER_CRUCIBLE")) continue;
                result.Append(hasConsumable ? "," : "|consumed:");
                result.Append(CultureInfo.InvariantCulture, $"{relic.ModelEntry}@{ExpeditionRelicUses(relic)}");
                hasConsumable = true;
            }
            return result.ToString();
        }
        catch (WireReplayRejected error) { return $"ERR:{error.Message}"; }
        catch (JsonException) { return "ERR:invalid run card payload"; }
    }

    private static void ApplyExpeditionRunCardHooks(WireExpeditionRunCards request, WirePlayer player,
        List<TCard> cards, RngOracle? rewardsRng)
    {
        bool adding = request.Stage == "add";
        bool reward = request.Stage == "reward";
        bool consumeReward = reward && request.IsCardReward;
        bool skipEggs = reward && request.NoHookUpgrades;
        TSimState? state = null;

        if (adding)
        {
            // Each deck addition runs the inventory hooks for one card.
            foreach (var card in cards)
            {
                if (card.OwnerId != player.PlayerId) continue;
                foreach (var relic in player.Relics)
                    if (!relic.IsMelted) ApplyRelic(relic.ModelEntry, card);
            }
        }
        else
        {
            foreach (var relic in player.Relics)
            {
                if (relic.IsMelted) continue;
                if (reward && relic.ModelEntry == "WING_CHARM")
                {
                    List<TCard>? eligible = null;
                    foreach (var card in cards)
                        if (CanEnchantExpeditionCard(card))
                            (eligible ??= []).Add(card);
                    if (eligible != null)
                    {
                        var rng = rewardsRng ?? throw new WireReplayRejected("missing player rewards RNG");
                        var card = eligible[rng.NextInt(eligible.Count)];
                        card.Enchantment = CardEnchantmentKind.Swift;
                        card.EnchantmentAmount = 1;
                    }
                    continue;
                }
                if (reward && request.InCombatRoom && relic.ModelEntry == "LAVA_LAMP")
                {
                    if (relic.Counter == 0)
                        foreach (var card in cards) Upgrade(card);
                    else if (relic.Counter != 1 && cards.Exists(static card =>
                        !CardUpgradeData.Specs.TryGetValue(card.Entry, out var spec) || card.UpgradeLevel < spec.MaxLevel))
                        throw new WireReplayRejected("missing Lava Lamp damage state");
                    continue;
                }
                if (consumeReward && CanConsumeExpeditionReward(relic))
                {
                    if (relic.ModelEntry == "SILKEN_TRESS")
                        foreach (var card in cards) ApplyGlam(card);
                    else
                        foreach (var card in cards) Upgrade(card);
                    continue;
                }
                foreach (var card in cards) ApplyRelic(relic.ModelEntry, card);
            }

            // AfterModifyingCardRewardOptions runs only after all the modifiers, even for an empty list.
            if (consumeReward)
                foreach (var relic in player.Relics)
                    if (CanConsumeExpeditionReward(relic))
                        relic.Counter = ExpeditionRelicUses(relic) + 1;
        }

        void ApplyRelic(string entry, TCard card)
        {
            if (entry == "FRESNEL_LENS")
            {
                if (card.GainsBlock && CanEnchantExpeditionCard(card))
                {
                    card.Enchantment = CardEnchantmentKind.Nimble;
                    card.EnchantmentAmount = 2;
                }
                return;
            }
            if (reward && entry == "GLITTER")
            {
                ApplyGlam(card);
                return;
            }

            if (skipEggs ||
                (entry, card.CardType) is not (("MOLTEN_EGG", "attack") or ("FROZEN_EGG", "power") or ("TOXIC_EGG", "skill")) ||
                (adding && entry != "FROZEN_EGG" && card.UpgradeLevel >= 1))
                return;
            Upgrade(card);
        }

        static void ApplyGlam(TCard card)
        {
            if (!CanEnchantExpeditionCard(card)) return;
            card.Enchantment = CardEnchantmentKind.Glam;
            card.EnchantmentAmount = 1;
        }

        void Upgrade(TCard card) =>
            UpgradeWireCard(state ??= new TSimState { IsInProgress = false, IsInCombat = false, HasCombat = false }, card);
    }

    private static string EvalExpeditionEnterTreasure(string rawJson)
    {
        try
        {
            var request = JsonSerializer.Deserialize<WireExpeditionEnterTreasure>(rawJson);
            if (request?.Player is not { } player) return "ERR:invalid treasure payload";

            // AfterRoomEntered advances Crucibles before gating both relic and gold generation.
            bool allow = true;
            if (request.Active)
            {
                foreach (var relic in player.Relics)
                {
                    if (!relic.IsMelted && relic.ModelEntry == "LAVA_LAMP") relic.Counter = 0;
                    if (relic.IsMelted || relic.ModelEntry != "SILVER_CRUCIBLE") continue;
                    relic.TreasureRoomsEntered++;
                    allow &= relic.TreasureRoomsEntered > 1;
                }
            }

            var result = new StringBuilder(allow ? "allow:1|treasure:" : "allow:0|treasure:");
            bool hasCrucible = false;
            foreach (var relic in player.Relics)
            {
                if (relic.ModelEntry != "SILVER_CRUCIBLE") continue;
                if (hasCrucible) result.Append(',');
                result.Append(CultureInfo.InvariantCulture, $"{relic.TreasureRoomsEntered}");
                hasCrucible = true;
            }
            if (!hasCrucible) result.Append('-');
            if (player.Relics.Find(static relic => relic.ModelEntry == "LAVA_LAMP") is { } lamp)
                result.Append(CultureInfo.InvariantCulture, $"|lava:{lamp.Counter ?? -1}");
            return result.ToString();
        }
        catch (JsonException) { return "ERR:invalid treasure payload"; }
    }

    private static string EvalExpeditionPotionReward(bool startsFull)
    {
        var start = new ExpeditionCoord(3, 0);
        var room = new ExpeditionCoord(3, 1);
        var boss = new ExpeditionCoord(3, 2);
        var map = new ExpeditionMap(start, boss, null, new()
        {
            [start] = new(ExpeditionRoom.Event, room), [room] = new(ExpeditionRoom.Monster, boss),
            [boss] = new(ExpeditionRoom.Boss)
        });
        ExpeditionReferenceRun Run()
        {
            var branch = new ExpeditionReferenceRun(map,
                [new TCard { InstId = 1, Entry = "STRIKE_DEFECT", CardType = "attack", Cost = 1 }], 3);
            branch.Potions.AddRange(startsFull ? ["ENERGY_POTION", "STRENGTH_POTION", "BLOCK_POTION"] :
                [null, "STRENGTH_POTION", null]);
            if (!branch.EnterPoint(start) || !branch.LeaveEvent() || !branch.EnterPoint(room) ||
                !branch.StartFight(6, "CULTIST", new ExpeditionReward(new ExpeditionGold(14)),
                    new ExpeditionReward(new ExpeditionPotion("FIRE_POTION"))) ||
                !branch.Play("STRIKE_DEFECT", EnemyCreatureId) || branch.Phase != ExpeditionPhase.Rewards)
                throw new InvalidOperationException("EXPEDITION: potion fixture did not reach rewards");
            return branch;
        }
        static string Slots(ExpeditionReferenceRun run) => string.Join(',', run.Potions.Select(p => p ?? "-"));
        var run = Run();
        string original = Slots(run);
        var probe = startsFull ? run : Run();
        bool initial = probe.ClaimPotion(1);
        bool fullKeepsPending = !startsFull || (!initial && run.PendingRewards == 2 && Slots(run) == original);
        bool noGold = !run.ClaimGold(1), noCard = !run.ChooseCard(1, 0), noAlternative = !run.ClaimPotion(1, 1);
        bool noLeaving = !run.LeaveRewards();
        var skip = Run();
        if (!skip.SkipReward(1) || Slots(skip) != original)
            throw new InvalidOperationException("EXPEDITION: skip changed potion slots");
        if (startsFull && !run.DiscardPotion(1))
            throw new InvalidOperationException("EXPEDITION: could not free full slot");
        string freed = Slots(run);
        bool noEmptyDiscard = !run.DiscardPotion(startsFull ? 1 : 0);
        if (!run.ClaimPotion(1))
            throw new InvalidOperationException("EXPEDITION: pending potion did not fit");
        bool[] flags = [initial == !startsFull, fullKeepsPending, noGold, noCard, noAlternative,
            !run.ClaimPotion(1), !skip.ClaimPotion(1), noEmptyDiscard, noLeaving];
        return $"{original}|{freed}|{Slots(run)}|{string.Concat(flags.Select(b => b ? '1' : '0'))}";
    }

    // RewardsSet.cs:85–100,239–243 and NRewardsScreen.cs:575–589: defaults depend
    // on the act, the exit depends on the boss point, and explicit extras still apply.
    private static string EvalBossRewardBoundary(bool lastAct)
    {
        var start = new ExpeditionCoord(3, 0);
        var first = new ExpeditionCoord(3, 1);
        var second = new ExpeditionCoord(3, 2);
        var map = new ExpeditionMap(start, first, second, new()
        {
            [start] = new(ExpeditionRoom.Event, first),
            [first] = new(ExpeditionRoom.Boss, second),
            [second] = new(ExpeditionRoom.Boss)
        });
        int actCount = lastAct ? 1 : 2;
        var run = new ExpeditionReferenceRun(map,
            [new TCard { InstId = 1, Entry = "STRIKE_DEFECT", CardType = "attack", Cost = 1 }], actCount);
        static void Require(bool accepted)
        {
            if (!accepted) throw new InvalidOperationException("EXPEDITION: boss reward boundary");
        }
        int Settle(ExpeditionCoord location, int extraGold)
        {
            var offers = new List<ExpeditionReward>();
            if (run.Act < actCount - 1)
                offers.Add(new ExpeditionReward(new ExpeditionGold(100)));
            if (extraGold > 0)
                offers.Add(new ExpeditionReward(new ExpeditionGold(extraGold)));
            Require(run.EnterPoint(location) && run.StartFight(6, "CULTIST", offers.ToArray()));
            Require(run.Play("STRIKE_DEFECT", EnemyCreatureId) && run.Phase == ExpeditionPhase.Rewards);
            Require(!run.EnterFinalEvent());
            int count = run.PendingRewards;
            for (int i = 0; i < count; i++) Require(run.ClaimGold(i));
            Require(run.LeaveRewards());
            return count;
        }
        Require(run.EnterPoint(start) && run.LeaveEvent());
        int firstCount = Settle(first, 0);
        int firstGold = run.Gold;
        Require(run.Phase == ExpeditionPhase.Map && !run.EnterNextAct(map) && !run.EnterFinalEvent());
        int secondCount = Settle(second, 30);
        Require(run.Phase == ExpeditionPhase.ActComplete && !run.ConfirmVictory());
        if (lastAct)
            Require(!run.EnterNextAct(map) && run.EnterFinalEvent() && run.ConfirmVictory() &&
                run.Phase == ExpeditionPhase.Won && run.TotalFloors == 3);
        else
            Require(!run.EnterFinalEvent() && run.EnterNextAct(map) && run.Phase == ExpeditionPhase.Map);
        return $"{firstCount}:{firstGold}|{secondCount}:{run.Gold}|{(lastAct ? "victory" : "nextAct")}";
    }

    private static string EvalExpeditionReference()
    {
        var start = new ExpeditionCoord(3, 0);
        var roomA = new ExpeditionCoord(2, 1);
        var roomB = new ExpeditionCoord(2, 2);
        var boss = new ExpeditionCoord(3, 3);
        var secondBoss = new ExpeditionCoord(3, 4);
        var dangling = new ExpeditionCoord(4, 2);
        var map1 = new ExpeditionMap(start, boss, secondBoss, new()
        {
            [start] = new(ExpeditionRoom.Event, roomA),
            [roomA] = new(ExpeditionRoom.Monster, roomB, dangling),
            [roomB] = new(ExpeditionRoom.Monster, boss),
            [boss] = new(ExpeditionRoom.Boss, secondBoss),
            [secondBoss] = new(ExpeditionRoom.Boss)
        });
        var map2 = new ExpeditionMap(start, boss, null, new()
        {
            [start] = new(ExpeditionRoom.Event, boss), [boss] = new(ExpeditionRoom.Boss)
        });
        var strike = new TCard { InstId = 1, Entry = "STRIKE_DEFECT", CardType = "attack", Cost = 1 };
        var defend = new TCard { InstId = 2, Entry = "DEFEND_DEFECT", CardType = "skill", Cost = 1 };
        var capacitor = new TCard { Entry = "CAPACITOR", CardType = "power", Cost = 1 };

        ExpeditionReferenceRun NewRun(int hp = 53) => new(map1, [strike, defend], actCount: 2, hp: hp);
        static void Require(bool accepted, string action)
        {
            if (!accepted) throw new InvalidOperationException($"EXPEDITION: {action} failed");
        }
        void WinBoss(ExpeditionReferenceRun route, ExpeditionCoord coord)
        {
            Require(route.EnterPoint(coord), "enter boss");
            Require(route.StartFight(6, "CULTIST"), "start boss");
            Require(route.Play(strike.Entry, EnemyCreatureId), "strike boss");
            Require(route.LeaveRewards(), "leave boss rewards");
        }
        static int B(bool value) => value ? 1 : 0;
        static string Fields(params int[] values) => string.Join(',', values.Select(static n => n.ToString(CultureInfo.InvariantCulture)));

        var run = NewRun();
        int initialGold = run.Gold;
        Require(run.EnterPoint(start) && run.LeaveEvent() && run.EnterPoint(roomA), "enter A");
        Require(run.StartFight(6, "CULTIST", new ExpeditionReward(new ExpeditionGold(12)),
            new ExpeditionReward(new ExpeditionCards(strike, capacitor))), "start A");
        Require(run.Play(defend.Entry, PlayerCreatureId), "defend in A");
        int blockA = run.Combat!.FindC(PlayerCreatureId)!.Block;
        Require(run.Play(strike.Entry, EnemyCreatureId) && run.Phase == ExpeditionPhase.Rewards && run.Combat == null, "win A");
        bool leavePendingRejected = !run.LeaveRewards();
        bool outOfRangeRejected = !run.ChooseCard(1, 2);
        Require(run.ClaimGold(0), "claim gold in A");
        bool duplicateGoldRejected = !run.ClaimGold(0);
        Require(run.ChooseCard(1, 1), "take CAPACITOR");
        bool duplicateCardRejected = !run.ChooseCard(1, 0);
        string a = Fields(initialGold, blockA, run.Gold, B(outOfRangeRejected), B(duplicateGoldRejected),
            B(duplicateCardRejected), B(leavePendingRejected));

        Require(run.LeaveRewards(), "leave A rewards");
        bool danglingRejected = !run.EnterPoint(dangling);
        bool absentEdgeRejected = !run.EnterPoint(boss);
        Require(run.EnterPoint(roomB), "enter B");
        Require(run.StartFight(6, "CULTIST", new ExpeditionReward(new ExpeditionCards(strike))), "start B");
        var combatB = run.Combat!;
        var fighterB = combatB.FindC(PlayerCreatureId)!;
        var playerB = combatB.FindP(1)!;
        int hpB = fighterB.Hp, maxHpB = fighterB.MaxHp, blockB = fighterB.Block;
        int beforeOrbs = playerB.OrbCapacity;
        int energyB = playerB.Energy;
        int openingHand = playerB.Hand.Count;
        int deckSize = run.Deck.Count;
        int capCopies = run.Deck.Count(card => card.Entry == capacitor.Entry);
        bool fresh = playerB.Draw.Count == 0 && playerB.Discard.Count == 0 && playerB.Play.Count == 0 &&
            playerB.Exhaust.Count == 0 && playerB.Hand.All(card =>
                card.EnergyCostModifiers is not { Count: > 0 } && card.StarCostModifiers is not { Count: > 0 } &&
                run.Deck.All(permanent => permanent.InstId != card.InstId)) && fighterB.Powers.Count == 0;
        Require(Tier2OracleData.Cards.ContainsKey(capacitor.Entry), "generated CAPACITOR");
        Require(run.Play(capacitor.Entry, PlayerCreatureId), "play CAPACITOR in B");
        int afterOrbs = playerB.OrbCapacity;
        Require(run.Play(strike.Entry, EnemyCreatureId) && run.SkipReward(0), "win B and skip its card reward");
        bool skipRejected = !run.ChooseCard(0, 0);
        string b = Fields(hpB, maxHpB, blockB, energyB, openingHand, beforeOrbs, afterOrbs, deckSize, capCopies,
            B(fresh), B(skipRejected), run.Deck.Count);
        Require(run.LeaveRewards(), "leave B rewards");

        WinBoss(run, boss);
        bool firstBossBlocksAct = run.Phase == ExpeditionPhase.Map && !run.EnterNextAct(map2);
        WinBoss(run, secondBoss);
        int firstActFloors = run.TotalFloors;
        Require(run.EnterNextAct(map2), "enter second act");
        bool actReset = run.NavigationReset && run.TotalFloors == firstActFloors;
        Require(run.EnterPoint(start) && run.LeaveEvent(), "second act entrance");
        WinBoss(run, boss);
        bool earlyVictoryRejected = !run.ConfirmVictory();
        Require(run.EnterFinalEvent(), "enter final event");
        bool finalEvent = run.Phase == ExpeditionPhase.FinalEvent;
        Require(run.ConfirmVictory(), "confirm victory");
        string route = Fields(B(danglingRejected), B(absentEdgeRejected), B(firstBossBlocksAct), firstActFloors,
            B(actReset), B(earlyVictoryRejected), B(finalEvent), run.TotalFloors, B(run.Phase == ExpeditionPhase.Won), B(!run.Abandon()));

        var restored = NewRun();
        Require(restored.EnterPoint(start), "enter event with child");
        bool wrongPhaseRejected = !restored.EnterPoint(roomA);
        Require(restored.EnterCombatChild(), "enter combat child");
        Require(restored.RestoreRewards(true, new ExpeditionReward(new ExpeditionGold(2), new ExpeditionCards(defend))),
            "restore pre-finished combat");
        int restoreFloor = restored.TotalFloors;
        bool restoreNoReplay = restored.Combat == null && !restored.StartFight(6, "CULTIST");
        Require(restored.ClaimGold(0), "claim linked gold");
        bool linkedRejected = !restored.ChooseCard(0, 0, 1);
        Require(restored.LeaveRewards(), "resume parent after child rewards");
        bool resumedParent = restored.Phase == ExpeditionPhase.Room && restored.Room == ExpeditionRoom.Event &&
            restored.Visited.Count == 1 && restored.Visited[0] == start;
        string restore = Fields(B(wrongPhaseRejected), restoreFloor, B(restoreNoReplay), restored.Gold,
            B(linkedRejected), B(resumedParent));

        var lost = NewRun(hp: 1);
        Require(lost.EnterPoint(start) && lost.LeaveEvent() && lost.EnterPoint(roomA), "enter lethal encounter room");
        // COOP_GUARDIAN is the shared deterministic move fixture, not a generated encounter.
        Require(lost.StartFight(80, "COOP_GUARDIAN", new ExpeditionReward(new ExpeditionGold(12))), "start lethal encounter");
        Require(lost.EndTurn(), "end turn against COOP_GUARDIAN");
        string defeat = Fields(lost.Hp, lost.Gold, lost.PendingRewards, B(lost.Phase == ExpeditionPhase.Lost && !lost.ClaimGold(0)));

        return string.Join('|', a, b, route, restore, defeat);
    }
}
