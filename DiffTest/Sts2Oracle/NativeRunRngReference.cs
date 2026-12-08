using System.Buffers.Binary;
using System.Globalization;
using System.Numerics;

namespace Sts2Oracle;

public static partial class Program
{
    private static string EvalNativeRunStreams(string seedStr, string slotStr)
    {
        ulong seed = ulong.Parse(seedStr, CultureInfo.InvariantCulture);
        ulong slot = (ulong)(BigInteger.Parse(slotStr, NumberStyles.None, CultureInfo.InvariantCulture) & ulong.MaxValue);
        ulong playerSeed = unchecked(seed + slot);

        static string Word(ulong seed, ReadOnlySpan<byte> name) =>
            new MegaRandomOracle(unchecked(seed + HashNativeStreamName(name))).NextULongInner()
                .ToString(CultureInfo.InvariantCulture);

        // Enum order from RunRngType, then PlayerRngType, with StringHelper.SnakeCase names.
        return string.Join(',',
            Word(seed, "up_front"u8),
            Word(seed, "shuffle"u8),
            Word(seed, "unknown_map_point"u8),
            Word(seed, "combat_card_generation"u8),
            Word(seed, "combat_potion_generation"u8),
            Word(seed, "combat_card_selection"u8),
            Word(seed, "combat_energy_costs"u8),
            Word(seed, "combat_targets"u8),
            Word(seed, "monster_ai"u8),
            Word(seed, "niche"u8),
            Word(seed, "combat_orbs"u8),
            Word(seed, "treasure_room_relics"u8),
            Word(playerSeed, "rewards"u8),
            Word(playerSeed, "shops"u8),
            Word(playerSeed, "transformations"u8),
            Word(playerSeed, "non_combat_generation"u8));
    }

    // Seed-0 XXH64 short-input path: all run and player stream names are under 32 bytes.
    private static ulong HashNativeStreamName(ReadOnlySpan<byte> name)
    {
        const ulong p1 = 11400714785074694791UL;
        const ulong p2 = 14029467366897019727UL;
        const ulong p3 = 1609587929392839161UL;
        const ulong p4 = 9650029242287828579UL;
        const ulong p5 = 2870177450012600261UL;

        unchecked
        {
            ulong hash = p5 + (ulong)name.Length;
            for (; name.Length >= sizeof(ulong); name = name[sizeof(ulong)..])
            {
                ulong word = BinaryPrimitives.ReadUInt64LittleEndian(name);
                hash ^= BitOperations.RotateLeft(word * p2, 31) * p1;
                hash = BitOperations.RotateLeft(hash, 27) * p1 + p4;
            }
            if (name.Length >= sizeof(uint))
            {
                hash ^= BinaryPrimitives.ReadUInt32LittleEndian(name) * p1;
                hash = BitOperations.RotateLeft(hash, 23) * p2 + p3;
                name = name[sizeof(uint)..];
            }
            foreach (byte b in name)
            {
                hash ^= b * p5;
                hash = BitOperations.RotateLeft(hash, 11) * p1;
            }
            hash ^= hash >> 33;
            hash *= p2;
            hash ^= hash >> 29;
            hash *= p3;
            return hash ^ (hash >> 32);
        }
    }
}
