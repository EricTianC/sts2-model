using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // Projection order. The game shuffles in order of first occurrence instead.
    private enum StartupRarity { Common, Uncommon, Rare, Shop, Event, Ancient, Starter }

    private readonly record struct StartupRelic(string Id, StartupRarity Rarity, int EpochBit = 0);
    private readonly record struct StartupCard(string Id, int EpochBit = 0, bool MultiplayerOnly = false);

    // SharedRelicPool.GenerateAllRelics order, with each relic's Rarity and Relic1–5Epoch membership.
    private static readonly StartupRelic[] StartupSharedRelics =
    [
        new("AKABEKO", StartupRarity.Uncommon),
        new("AMETHYST_AUBERGINE", StartupRarity.Common),
        new("ANCHOR", StartupRarity.Common),
        new("ART_OF_WAR", StartupRarity.Rare),
        new("BAG_OF_MARBLES", StartupRarity.Common),
        new("BAG_OF_PREPARATION", StartupRarity.Common),
        new("BEATING_REMNANT", StartupRarity.Rare, 16),
        new("BELLOWS", StartupRarity.Rare),
        new("BELT_BUCKLE", StartupRarity.Shop),
        new("BLOOD_VIAL", StartupRarity.Common),
        new("BOOK_OF_FIVE_RINGS", StartupRarity.Common, 2),
        new("BOWLER_HAT", StartupRarity.Uncommon),
        new("BREAD", StartupRarity.Shop),
        new("BRONZE_SCALES", StartupRarity.Common),
        new("BURNING_STICKS", StartupRarity.Shop),
        new("CANDELABRA", StartupRarity.Uncommon),
        new("CAPTAINS_WHEEL", StartupRarity.Rare),
        new("CAULDRON", StartupRarity.Shop),
        new("CENTENNIAL_PUZZLE", StartupRarity.Common),
        new("CHANDELIER", StartupRarity.Rare),
        new("CHEMICAL_X", StartupRarity.Shop),
        new("CLOAK_CLASP", StartupRarity.Rare),
        new("DINGY_RUG", StartupRarity.Shop),
        new("DOLLYS_MIRROR", StartupRarity.Shop),
        new("DRAGON_FRUIT", StartupRarity.Shop),
        new("ETERNAL_FEATHER", StartupRarity.Uncommon),
        new("FESTIVE_POPPER", StartupRarity.Common, 4),
        new("FRESNEL_LENS", StartupRarity.Event),
        new("FROZEN_EGG", StartupRarity.Rare),
        new("GAMBLING_CHIP", StartupRarity.Rare),
        new("GAME_PIECE", StartupRarity.Rare),
        new("GHOST_SEED", StartupRarity.Shop),
        new("GIRYA", StartupRarity.Rare),
        new("GNARLED_HAMMER", StartupRarity.Shop),
        new("GORGET", StartupRarity.Common),
        new("GREMLIN_HORN", StartupRarity.Uncommon),
        new("HAPPY_FLOWER", StartupRarity.Common),
        new("HORN_CLEAT", StartupRarity.Uncommon),
        new("ICE_CREAM", StartupRarity.Rare, 2),
        new("INTIMIDATING_HELMET", StartupRarity.Rare, 1),
        new("JOSS_PAPER", StartupRarity.Uncommon, 16),
        new("JUZU_BRACELET", StartupRarity.Common),
        new("KIFUDA", StartupRarity.Shop),
        new("KUNAI", StartupRarity.Rare),
        new("KUSARIGAMA", StartupRarity.Uncommon, 2),
        new("LANTERN", StartupRarity.Common),
        new("LASTING_CANDY", StartupRarity.Uncommon),
        new("LAVA_LAMP", StartupRarity.Shop),
        new("LEES_WAFFLE", StartupRarity.Shop),
        new("LETTER_OPENER", StartupRarity.Uncommon),
        new("LIZARD_TAIL", StartupRarity.Rare),
        new("LOOMING_FRUIT", StartupRarity.Ancient),
        new("LUCKY_FYSH", StartupRarity.Uncommon),
        new("MANGO", StartupRarity.Rare),
        new("MEAL_TICKET", StartupRarity.Common),
        new("MEAT_ON_THE_BONE", StartupRarity.Rare),
        new("MEMBERSHIP_CARD", StartupRarity.Shop),
        new("MERCURY_HOURGLASS", StartupRarity.Uncommon),
        new("MINIATURE_CANNON", StartupRarity.Uncommon, 8),
        new("MINIATURE_TENT", StartupRarity.Shop),
        new("MOLTEN_EGG", StartupRarity.Rare),
        new("MUMMIFIED_HAND", StartupRarity.Rare),
        new("MYSTIC_LIGHTER", StartupRarity.Shop),
        new("NUNCHAKU", StartupRarity.Uncommon),
        new("ODDLY_SMOOTH_STONE", StartupRarity.Common),
        new("OLD_COIN", StartupRarity.Rare),
        new("ORICHALCUM", StartupRarity.Uncommon),
        new("ORNAMENTAL_FAN", StartupRarity.Uncommon),
        new("ORRERY", StartupRarity.Shop),
        new("PANTOGRAPH", StartupRarity.Uncommon),
        new("PARRYING_SHIELD", StartupRarity.Uncommon),
        new("PEAR", StartupRarity.Uncommon),
        new("PEN_NIB", StartupRarity.Uncommon),
        new("PENDULUM", StartupRarity.Common),
        new("PERMAFROST", StartupRarity.Uncommon),
        new("PETRIFIED_TOAD", StartupRarity.Uncommon),
        new("PLANISPHERE", StartupRarity.Uncommon),
        new("POCKETWATCH", StartupRarity.Rare),
        new("POTION_BELT", StartupRarity.Common),
        new("PRAYER_WHEEL", StartupRarity.Rare),
        new("PUNCH_DAGGER", StartupRarity.Shop),
        new("RAINBOW_RING", StartupRarity.Rare),
        new("RAZOR_TOOTH", StartupRarity.Rare),
        new("RED_MASK", StartupRarity.Common),
        new("REGAL_PILLOW", StartupRarity.Common),
        new("REPTILE_TRINKET", StartupRarity.Uncommon, 1),
        new("RINGING_TRIANGLE", StartupRarity.Shop),
        new("RIPPLE_BASIN", StartupRarity.Uncommon, 4),
        new("ROYAL_STAMP", StartupRarity.Shop),
        new("SCREAMING_FLAGON", StartupRarity.Shop),
        new("SHOVEL", StartupRarity.Rare),
        new("SHURIKEN", StartupRarity.Rare),
        new("SLING_OF_COURAGE", StartupRarity.Shop),
        new("SPARKLING_ROUGE", StartupRarity.Uncommon),
        new("STONE_CALENDAR", StartupRarity.Rare),
        new("STONE_CRACKER", StartupRarity.Uncommon),
        new("STRAWBERRY", StartupRarity.Common),
        new("STRIKE_DUMMY", StartupRarity.Common),
        new("STURDY_CLAMP", StartupRarity.Rare),
        new("THE_ABACUS", StartupRarity.Shop),
        new("THE_COURIER", StartupRarity.Rare),
        new("TINY_MAILBOX", StartupRarity.Uncommon, 16),
        new("TOOLBOX", StartupRarity.Shop),
        new("TOXIC_EGG", StartupRarity.Rare),
        new("TUNGSTEN_ROD", StartupRarity.Rare, 8),
        new("TUNING_FORK", StartupRarity.Uncommon),
        new("UNCEASING_TOP", StartupRarity.Rare),
        new("UNSETTLING_LAMP", StartupRarity.Rare, 1),
        new("VAJRA", StartupRarity.Common),
        new("VAMBRACE", StartupRarity.Uncommon),
        new("VENERABLE_TEA_SET", StartupRarity.Common),
        new("VERY_HOT_COCOA", StartupRarity.Ancient),
        new("VEXING_PUZZLEBOX", StartupRarity.Rare, 4),
        new("WAR_PAINT", StartupRarity.Common),
        new("WHETSTONE", StartupRarity.Common),
        new("WHITE_BEAST_STATUE", StartupRarity.Rare),
        new("WHITE_STAR", StartupRarity.Rare, 8),
        new("WING_CHARM", StartupRarity.Shop),
    ];

    // SilentRelicPool.GenerateAllRelics order, with Silent3 and Silent6 epoch bits 32 and 64.
    private static readonly StartupRelic[] StartupSilentRelics =
    [
        new("HELICAL_DART", StartupRarity.Rare, 64),
        new("NINJA_SCROLL", StartupRarity.Shop),
        new("PAPER_KRANE", StartupRarity.Rare, 32),
        new("RING_OF_THE_SNAKE", StartupRarity.Starter),
        new("SNECKO_SKULL", StartupRarity.Common, 64),
        new("TINGSHA", StartupRarity.Uncommon, 32),
        new("TOUGH_BANDAGES", StartupRarity.Rare, 32),
        new("TWISTED_FUNNEL", StartupRarity.Uncommon, 64),
    ];

    // ColorlessCardPool.GenerateAllCards order, including multiplayer-only rows. Every card is
    // Uncommon or Rare; only unlocks (Colorless1–5Epoch) and multiplayer eligibility prune this pool.
    private static readonly StartupCard[] StartupColorlessCards =
    [
        new("ALCHEMIZE", 8),
        new("ANOINTED", 16),
        new("AUTOMATION", 1),
        new("BEACON_OF_HOPE", MultiplayerOnly: true),
        new("BEAT_DOWN", 4),
        new("BELIEVE_IN_YOU", MultiplayerOnly: true),
        new("BOLAS"),
        new("CALAMITY", 16),
        new("CATASTROPHE", 1),
        new("COORDINATE", MultiplayerOnly: true),
        new("DARK_SHACKLES"),
        new("DISCOVERY"),
        new("DRAMATIC_ENTRANCE"),
        new("ENTROPY", 1),
        new("EQUILIBRIUM"),
        new("ETERNAL_ARMOR", 2),
        new("FASTEN"),
        new("FINESSE"),
        new("FISTICUFFS"),
        new("FLASH_OF_STEEL"),
        new("GANG_UP", MultiplayerOnly: true),
        new("GOLD_AXE"),
        new("HAND_OF_GREED"),
        new("HIDDEN_GEM"),
        new("HUDDLE_UP", MultiplayerOnly: true),
        new("IMPATIENCE"),
        new("INTERCEPT", MultiplayerOnly: true),
        new("JACK_OF_ALL_TRADES"),
        new("JACKPOT", 2),
        new("KNOCKDOWN", MultiplayerOnly: true),
        new("LIFT", MultiplayerOnly: true),
        new("MASTER_OF_STRATEGY"),
        new("MAYHEM"),
        new("MIMIC", MultiplayerOnly: true),
        new("MIND_BLAST"),
        new("MY_SHINIES"),
        new("NOSTALGIA", 8),
        new("OMNISLICE"),
        new("PANACHE"),
        new("PANIC_BUTTON"),
        new("PREP_TIME", 2),
        new("PRODUCTION"),
        new("PROLONG"),
        new("PROWESS", 4),
        new("PURITY"),
        new("RALLY", MultiplayerOnly: true),
        new("REND", 4),
        new("RESTLESSNESS"),
        new("ROLLING_BOULDER"),
        new("SALVO"),
        new("SCRAWL", 8),
        new("SECRET_TECHNIQUE"),
        new("SECRET_WEAPON"),
        new("SEEKER_STRIKE"),
        new("SHOCKWAVE"),
        new("SPLASH", 16),
        new("STRATAGEM"),
        new("TAG_TEAM", MultiplayerOnly: true),
        new("THE_BALL", MultiplayerOnly: true),
        new("THE_BOMB"),
        new("THE_GAMBIT"),
        new("THINKING_AHEAD"),
        new("THRUMMING_HATCHET"),
        new("ULTIMATE_DEFEND"),
        new("ULTIMATE_STRIKE"),
        new("VOLLEY"),
    ];

    private static string EvalSilentStartup(string[] f)
    {
        ulong seed = ulong.Parse(f[1], CultureInfo.InvariantCulture);
        int relicMask = int.Parse(f[2], NumberStyles.None, CultureInfo.InvariantCulture);
        int colorlessMask = int.Parse(f[3], NumberStyles.None, CultureInfo.InvariantCulture);
        if (relicMask > 127 || colorlessMask > 31)
            throw new FormatException("Silent startup relic and colorless masks must be between 0 and 127 and 0 and 31, respectively.");

        // RunManager.InitializeNewRun populates the shared bag before the player's bag,
        // both on UpFront and before room generation.
        var upFront = new RngOracle(unchecked(seed + HashNativeStreamName("up_front"u8)));
        var shared = HashStartupBag(upFront, relicMask, personal: false);
        var personal = HashStartupBag(upFront, relicMask, personal: true);
        var colorless = HashStartupIds(StartupColorlessCards
            .Where(card => !card.MultiplayerOnly && (card.EpochBit & colorlessMask) == card.EpochBit)
            .Select(card => card.Id));
        return string.Create(CultureInfo.InvariantCulture,
            $"{shared.Count}:{shared.Hash}|{personal.Count}:{personal.Hash}|{upFront.Counter}|{colorless.Count}:{colorless.Hash}");
    }

    private static (int Count, ulong Hash) HashStartupBag(RngOracle upFront, int mask, bool personal)
    {
        var buckets = new Dictionary<StartupRarity, List<string>>();
        AddPool(StartupSharedRelics);
        if (personal)
            AddPool(StartupSilentRelics);

        // RelicGrabBag.Populate shuffles each existing bucket, even a singleton, in insertion order.
        var shuffled = new List<string>?[(int)StartupRarity.Ancient + 1];
        foreach (var (rarity, ids) in buckets)
            shuffled[(int)rarity] = RngOracle.UnstableShuffleGeneric(ids, upFront);
        return HashStartupIds(shuffled.OfType<List<string>>().SelectMany(ids => ids));

        void AddPool(StartupRelic[] pool)
        {
            foreach (var relic in pool)
            {
                if ((relic.EpochBit & mask) != relic.EpochBit || (personal && relic.Rarity > StartupRarity.Shop))
                    continue;
                if (!buckets.TryGetValue(relic.Rarity, out var ids))
                    buckets.Add(relic.Rarity, ids = []);
                ids.Add(relic.Id);
            }
        }
    }

    private static (int Count, ulong Hash) HashStartupIds(IEnumerable<string> ids)
    {
        ulong hash = FnvOffsetBasis;
        int count = 0;
        foreach (string id in ids)
        {
            if (count++ != 0)
                hash = Fnv1aByte(hash, (byte)',');
            foreach (char c in id) // Model IDs are ASCII.
                hash = Fnv1aByte(hash, (byte)c);
        }
        return (count, hash);
    }
}
