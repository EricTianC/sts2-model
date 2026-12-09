using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    [Flags]
    private enum NativeRewardEpoch
    {
        None = 0,
        Silent2 = 1 << 0,
        Silent4 = 1 << 1,
        Silent5 = 1 << 2,
        Silent7 = 1 << 3,
        Potion1 = 1 << 4,
        Potion2 = 1 << 5,
        All = Silent2 | Silent4 | Silent5 | Silent7 | Potion1 | Potion2,
    }

    // SilentCardPool.GenerateAllCards order, with each card model's rarity and multiplayer constraint.
    // All of these models use the default MaxUpgradeLevel of 1.
    private static readonly NativeRewardEntry[] SilentRewardCards =
    [
        new("ABRASIVE", NativeRewardRarity.Rare),
        new("ACCELERANT", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent2),
        new("ACCURACY", NativeRewardRarity.Uncommon),
        new("ACROBATICS", NativeRewardRarity.Uncommon),
        new("ADRENALINE", NativeRewardRarity.Rare),
        new("AFTERIMAGE", NativeRewardRarity.Rare),
        new("ANTICIPATE", NativeRewardRarity.Common),
        new("ASSASSINATE", NativeRewardRarity.Rare),
        new("BACKFLIP", NativeRewardRarity.Common),
        new("BACKSTAB", NativeRewardRarity.Uncommon),
        new("BLADE_OF_INK", NativeRewardRarity.Rare, NativeRewardEpoch.Silent7),
        new("BLADE_DANCE", NativeRewardRarity.Common),
        new("BLADE_SYMPHONY", NativeRewardRarity.Uncommon, MultiplayerOnly: true),
        new("BLUR", NativeRewardRarity.Uncommon),
        new("BOUNCING_FLASK", NativeRewardRarity.Uncommon),
        new("BUBBLE_BUBBLE", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent2),
        new("BULLET_TIME", NativeRewardRarity.Rare),
        new("BURST", NativeRewardRarity.Rare),
        new("CALCULATED_GAMBLE", NativeRewardRarity.Uncommon),
        new("CLOAK_AND_DAGGER", NativeRewardRarity.Common),
        new("CORROSIVE_WAVE", NativeRewardRarity.Rare),
        new("CONCOCT", NativeRewardRarity.Uncommon, MultiplayerOnly: true),
        new("DAGGER_SPRAY", NativeRewardRarity.Common),
        new("DAGGER_THROW", NativeRewardRarity.Common),
        new("DASH", NativeRewardRarity.Uncommon),
        new("DEADLY_POISON", NativeRewardRarity.Common),
        new("DEFEND_SILENT", NativeRewardRarity.Basic),
        new("DEFLECT", NativeRewardRarity.Common),
        new("DODGE_AND_ROLL", NativeRewardRarity.Common),
        new("ECHOING_SLASH", NativeRewardRarity.Uncommon),
        new("ENVENOM", NativeRewardRarity.Rare),
        new("ESCAPE_PLAN", NativeRewardRarity.Uncommon),
        new("EXPERTISE", NativeRewardRarity.Uncommon),
        new("EXPOSE", NativeRewardRarity.Uncommon),
        new("FADE", NativeRewardRarity.Uncommon, MultiplayerOnly: true),
        new("FAN_OF_KNIVES", NativeRewardRarity.Rare),
        new("FINISHER", NativeRewardRarity.Uncommon),
        new("FLANKING", NativeRewardRarity.Rare, MultiplayerOnly: true),
        new("FLECHETTES", NativeRewardRarity.Uncommon),
        new("FLICK_FLACK", NativeRewardRarity.Common),
        new("SIDESTEP", NativeRewardRarity.Uncommon),
        new("FOOTWORK", NativeRewardRarity.Uncommon),
        new("GRAND_FINALE", NativeRewardRarity.Rare),
        new("HAND_TRICK", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent5),
        new("HAZE", NativeRewardRarity.Uncommon),
        new("HIDDEN_DAGGERS", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent7),
        new("INFINITE_BLADES", NativeRewardRarity.Uncommon),
        new("KNIFE_TRAP", NativeRewardRarity.Rare),
        new("LEADING_STRIKE", NativeRewardRarity.Common),
        new("LEG_SWEEP", NativeRewardRarity.Uncommon),
        new("MALAISE", NativeRewardRarity.Rare),
        new("MASTER_PLANNER", NativeRewardRarity.Rare, NativeRewardEpoch.Silent5),
        new("MEMENTO_MORI", NativeRewardRarity.Uncommon),
        new("MIRAGE", NativeRewardRarity.Uncommon),
        new("MURDER", NativeRewardRarity.Rare),
        new("NEUTRALIZE", NativeRewardRarity.Basic),
        new("NIGHTMARE", NativeRewardRarity.Rare),
        new("NOXIOUS_FUMES", NativeRewardRarity.Uncommon),
        new("OUTBREAK", NativeRewardRarity.Rare),
        new("PHANTOM_BLADES", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent7),
        new("PIERCING_WAIL", NativeRewardRarity.Common),
        new("PINPOINT", NativeRewardRarity.Uncommon),
        new("POISONED_STAB", NativeRewardRarity.Common),
        new("POUNCE", NativeRewardRarity.Uncommon),
        new("PRECISE_CUT", NativeRewardRarity.Uncommon),
        new("PREDATOR", NativeRewardRarity.Common),
        new("PREPARED", NativeRewardRarity.Common),
        new("REFLEX", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent5),
        new("RICOCHET", NativeRewardRarity.Common),
        new("SERPENT_FORM", NativeRewardRarity.Rare),
        new("SHADOW_STEP", NativeRewardRarity.Rare),
        new("SHADOWMELD", NativeRewardRarity.Rare),
        new("SKEWER", NativeRewardRarity.Uncommon),
        new("SLICE", NativeRewardRarity.Common),
        new("SNAKEBITE", NativeRewardRarity.Common, NativeRewardEpoch.Silent2),
        new("SNEAKY", NativeRewardRarity.Rare, MultiplayerOnly: true),
        new("SPEEDSTER", NativeRewardRarity.Uncommon),
        new("STORM_OF_STEEL", NativeRewardRarity.Rare),
        new("STRANGLE", NativeRewardRarity.Uncommon),
        new("STRIKE_SILENT", NativeRewardRarity.Basic),
        new("SUCKER_PUNCH", NativeRewardRarity.Common),
        new("SUPPRESS", NativeRewardRarity.Ancient),
        new("SURVIVOR", NativeRewardRarity.Basic),
        new("TACTICIAN", NativeRewardRarity.Uncommon),
        new("THE_HUNT", NativeRewardRarity.Rare),
        new("TOOLS_OF_THE_TRADE", NativeRewardRarity.Rare),
        new("TRACKING", NativeRewardRarity.Rare),
        new("UNTOUCHABLE", NativeRewardRarity.Common),
        new("UP_MY_SLEEVE", NativeRewardRarity.Uncommon),
        new("WELL_LAID_PLANS", NativeRewardRarity.Rare),
        new("WRAITH_FORM", NativeRewardRarity.Ancient),
    ];

    // PotionFactory.GetPotionOptions concatenates Silent4Epoch.Potions and SharedPotionPool.
    private static readonly NativeRewardEntry[] SilentRewardPotions =
    [
        new("POISON_POTION", NativeRewardRarity.Common, NativeRewardEpoch.Silent4),
        new("GHOST_IN_A_JAR", NativeRewardRarity.Rare, NativeRewardEpoch.Silent4),
        new("CUNNING_POTION", NativeRewardRarity.Uncommon, NativeRewardEpoch.Silent4),
        new("ATTACK_POTION", NativeRewardRarity.Common),
        new("BEETLE_JUICE", NativeRewardRarity.Rare, NativeRewardEpoch.Potion1),
        new("BLESSING_OF_THE_FORGE", NativeRewardRarity.Uncommon),
        new("BLOCK_POTION", NativeRewardRarity.Common),
        new("BOTTLED_POTENTIAL", NativeRewardRarity.Rare),
        new("CLARITY", NativeRewardRarity.Uncommon),
        new("COLORLESS_POTION", NativeRewardRarity.Common),
        new("CURE_ALL", NativeRewardRarity.Uncommon),
        new("DEXTERITY_POTION", NativeRewardRarity.Common),
        new("DISTILLED_CHAOS", NativeRewardRarity.Rare),
        new("DROPLET_OF_PRECOGNITION", NativeRewardRarity.Rare, NativeRewardEpoch.Potion1),
        new("DUPLICATOR", NativeRewardRarity.Uncommon),
        new("ENERGY_POTION", NativeRewardRarity.Common),
        new("ENTROPIC_BREW", NativeRewardRarity.Rare),
        new("EXPLOSIVE_AMPOULE", NativeRewardRarity.Common),
        new("FAIRY_IN_A_BOTTLE", NativeRewardRarity.Rare),
        new("FIRE_POTION", NativeRewardRarity.Common),
        new("FLEX_POTION", NativeRewardRarity.Common),
        new("FORTIFIER", NativeRewardRarity.Uncommon),
        new("FRUIT_JUICE", NativeRewardRarity.Rare),
        new("FYSH_OIL", NativeRewardRarity.Uncommon),
        new("GAMBLERS_BREW", NativeRewardRarity.Uncommon),
        new("GIGANTIFICATION_POTION", NativeRewardRarity.Rare),
        new("HEART_OF_IRON", NativeRewardRarity.Uncommon),
        new("LIQUID_BRONZE", NativeRewardRarity.Uncommon),
        new("LIQUID_MEMORIES", NativeRewardRarity.Rare),
        new("LUCKY_TONIC", NativeRewardRarity.Rare),
        new("MAZALETHS_GIFT", NativeRewardRarity.Rare, NativeRewardEpoch.Potion1),
        new("OROBIC_ACID", NativeRewardRarity.Rare),
        new("POTION_OF_BINDING", NativeRewardRarity.Uncommon),
        new("POWDERED_DEMISE", NativeRewardRarity.Uncommon, NativeRewardEpoch.Potion2),
        new("POWER_POTION", NativeRewardRarity.Common),
        new("RADIANT_TINCTURE", NativeRewardRarity.Uncommon),
        new("REGEN_POTION", NativeRewardRarity.Uncommon),
        new("SHACKLING_POTION", NativeRewardRarity.Rare),
        new("SHIP_IN_A_BOTTLE", NativeRewardRarity.Rare, NativeRewardEpoch.Potion2),
        new("SKILL_POTION", NativeRewardRarity.Common),
        new("SNECKO_OIL", NativeRewardRarity.Rare),
        new("SPEED_POTION", NativeRewardRarity.Common),
        new("STABLE_SERUM", NativeRewardRarity.Uncommon),
        new("STRENGTH_POTION", NativeRewardRarity.Common),
        new("SWIFT_POTION", NativeRewardRarity.Common),
        new("TOUCH_OF_INSANITY", NativeRewardRarity.Uncommon, NativeRewardEpoch.Potion2),
        new("VULNERABLE_POTION", NativeRewardRarity.Common),
        new("WEAK_POTION", NativeRewardRarity.Common),
    ];

    private static NativeRewardEpoch ParseSilentRewardMask(string maskText)
    {
        int mask = int.Parse(maskText, NumberStyles.None, CultureInfo.InvariantCulture);
        if (mask > (int)NativeRewardEpoch.All)
            throw new FormatException("Silent reward unlock mask must be between 0 and 63.");
        return (NativeRewardEpoch)mask;
    }

    private static string EvalSilentRewardPool(string maskText)
    {
        NativeRewardEpoch unlocks = ParseSilentRewardMask(maskText);
        var cards = HashSilentRewardPool(SilentRewardCards, unlocks);
        var potions = HashSilentRewardPool(SilentRewardPotions, unlocks);
        return string.Create(CultureInfo.InvariantCulture, $"{cards.Count}:{cards.Hash}|{potions.Count}:{potions.Hash}");
    }

    private static (int Count, ulong Hash) HashSilentRewardPool(
        ReadOnlySpan<NativeRewardEntry> pool, NativeRewardEpoch unlocks)
    {
        const ulong prime = 1099511628211;
        ulong hash = 14695981039346656037;
        int count = 0;
        foreach (ref readonly var entry in pool)
        {
            if (!entry.IsAvailable(unlocks))
                continue;
            if (count++ != 0)
                hash = unchecked((hash ^ (byte)',') * prime);
            foreach (char c in entry.Entry) // Model IDs are ASCII.
                hash = unchecked((hash ^ (byte)c) * prime);
        }
        return (count, hash);
    }

    private static string EvalSilentNativeRewards(string[] f) =>
        RollNativeCombatRewards(ulong.Parse(f[2], CultureInfo.InvariantCulture), f[4],
            SilentRewardCards, SilentRewardPotions, ParseSilentRewardMask(f[3]));
}
