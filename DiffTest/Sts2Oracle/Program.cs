using System.Globalization;
using System.Numerics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Sts2Oracle;

// Reference C# oracle ported directly from `reference/sts2/` for bit-exact
// differential verification against the Lean 4 `Sts2Model` / `sts2sim`.

internal sealed class MegaRandomOracle
{
    private const double IncrDouble = 1.1102230246251565E-16;
    private ulong _s0, _s1, _s2, _s3;

    public ulong S0 => _s0;
    public ulong S1 => _s1;
    public ulong S2 => _s2;
    public ulong S3 => _s3;

    public MegaRandomOracle(ulong seed)
    {
        _s0 = Splitmix64(ref seed);
        _s1 = Splitmix64(ref seed);
        _s2 = Splitmix64(ref seed);
        _s3 = Splitmix64(ref seed);
    }

    private MegaRandomOracle(ulong s0, ulong s1, ulong s2, ulong s3)
    {
        _s0 = s0; _s1 = s1; _s2 = s2; _s3 = s3;
    }

    public static MegaRandomOracle FromState(ulong s0, ulong s1, ulong s2, ulong s3) =>
        new(s0, s1, s2, s3);

    public MegaRandomOracle Clone() => new(_s0, _s1, _s2, _s3);

    public static ulong Splitmix64(ref ulong x)
    {
        ulong num = (x += 11400714819323198485uL);
        num = (num ^ (num >> 30)) * 13787848793156543929uL;
        num = (num ^ (num >> 27)) * 10723151780598845931uL;
        return num ^ (num >> 31);
    }

    public ulong NextULongInner()
    {
        ulong s = _s0;
        ulong s2 = _s1;
        ulong s3 = _s2;
        ulong s4 = _s3;
        ulong result = BitOperations.RotateLeft(s2 * 5, 7) * 9;
        ulong num = s2 << 17;
        s3 ^= s;
        s4 ^= s2;
        s2 ^= s3;
        s ^= s4;
        s3 ^= num;
        s4 = BitOperations.RotateLeft(s4, 45);
        _s0 = s;
        _s1 = s2;
        _s2 = s3;
        _s3 = s4;
        return result;
    }

    public double NextDouble() => (double)(NextULongInner() >> 11) * IncrDouble;

    public int Next(int maxValue) => (int)(NextDouble() * (double)maxValue);
}

internal sealed class RngOracle
{
    private readonly MegaRandomOracle _random;
    public int Counter { get; private set; }
    public MegaRandomOracle State => _random;

    public RngOracle(ulong seed) { _random = new MegaRandomOracle(seed); Counter = 0; }
    private RngOracle(MegaRandomOracle state, int counter) { _random = state; Counter = counter; }
    public static RngOracle FromSeed(ulong seed, int counter) => new(new MegaRandomOracle(seed), counter);
    public static RngOracle FromState(int counter, ulong s0, ulong s1, ulong s2, ulong s3) =>
        new(MegaRandomOracle.FromState(s0, s1, s2, s3), counter);
    public RngOracle Clone() => new(_random.Clone(), Counter);
    public ulong NextUnsignedLong() { Counter++; return _random.NextULongInner(); }
    public int NextInt(int maxExclusive)
    {
        if (maxExclusive <= 0) return 0;
        Counter++;
        return Math.Min(_random.Next(maxExclusive), maxExclusive - 1);
    }
    public bool NextBool() => NextInt(2) == 0;
    public double NextDouble() { Counter++; return _random.NextDouble(); }
    public float NextFloat() => (float)NextDouble();

    public static List<T> UnstableShuffleGeneric<T>(List<T> list, RngOracle rng)
    {
        var copy = new List<T>(list);
        var rng2 = new RngOracle(rng.NextUnsignedLong());
        int num = copy.Count;
        while (num > 1)
        {
            num--;
            int num2 = rng2.NextInt(num + 1);
            (copy[num2], copy[num]) = (copy[num], copy[num2]);
        }
        return copy;
    }

    public static List<long> UnstableShuffle(List<long> list, RngOracle rng) =>
        UnstableShuffleGeneric(list, rng);
}

[Flags]
internal enum ValuePropFlags
{
    None = 0,
    Unblockable = 2,
    Unpowered = 4,
    Move = 8,
    SkipHurtAnim = 16,
    FromArrow = 32
}

internal static class ValuePropEx
{
    public static bool IsPoweredAttack(this ValuePropFlags p) =>
        p.HasFlag(ValuePropFlags.Move) && !p.HasFlag(ValuePropFlags.Unpowered);

    public static bool IsPoweredBlock(this ValuePropFlags p) =>
        p.HasFlag(ValuePropFlags.Move) && !p.HasFlag(ValuePropFlags.Unpowered);

    public static bool IsCardOrMonsterMove(this ValuePropFlags p) =>
        p.HasFlag(ValuePropFlags.Move);
}

internal sealed record DamageResultRec(
    int ReceiverId,
    int OriginalTargetId,
    ValuePropFlags Props,
    long IntendedHpLoss,
    int BlockedDamage,
    int UnblockedDamage,
    int OverkillDamage,
    bool WasBlockBroken,
    bool WasFullyBlocked,
    bool WasTargetKilled);

public static partial class Program
{
    private const int StatCap = 999999999;

    private static string FormatDecNormalized(decimal d)
    {
        string s = d.ToString(CultureInfo.InvariantCulture);
        if (s.Contains('.'))
        {
            s = s.TrimEnd('0').TrimEnd('.');
        }
        return s == "-0" ? "0" : s;
    }

    private static string EvalCombatCostSeed(string seedStr)
    {
        ulong seed = ulong.Parse(seedStr, CultureInfo.InvariantCulture);
        // RunRngSet.CreateRng → Rng(seed, name); XXH64 of UTF-8 "combat_energy_costs", seed 0.
        return new RngOracle(unchecked(seed + 0xB2AEE0C22BB1887FUL)).NextUnsignedLong()
            .ToString(CultureInfo.InvariantCulture);
    }

    private static string EvalRngSeq(string seedStr, string countStr)
    {
        ulong seed = ulong.Parse(seedStr, CultureInfo.InvariantCulture);
        int count = int.Parse(countStr, CultureInfo.InvariantCulture);
        var rng = new RngOracle(seed);
        var items = new List<string>(count);
        for (int i = 0; i < count; i++)
        {
            ulong u = rng.NextUnsignedLong();
            int i100 = rng.NextInt(100);
            bool b = rng.NextBool();
            double d = rng.NextDouble();
            ulong bits = BitConverter.DoubleToUInt64Bits(d);
            items.Add($"{u},{i100},{(b ? 1 : 0)},{bits}");
        }
        return string.Join(";", items);
    }

    private static string EvalRngShuffle(string seedStr, string listStr)
    {
        ulong seed = ulong.Parse(seedStr, CultureInfo.InvariantCulture);
        var rng = new RngOracle(seed);
        var xs = string.IsNullOrWhiteSpace(listStr)
            ? new List<long>()
            : listStr.Split(',', StringSplitOptions.RemoveEmptyEntries)
                     .Select(t => long.Parse(t.Trim(), CultureInfo.InvariantCulture))
                     .ToList();
        var shuffled = RngOracle.UnstableShuffle(xs, rng);
        return string.Join(",", shuffled);
    }

    private static string EvalDmgPipe(string[] f)
    {
        decimal baseAmt = decimal.Parse(f[1], CultureInfo.InvariantCulture);
        var props = (ValuePropFlags)int.Parse(f[2], CultureInfo.InvariantCulture);
        int str = int.Parse(f[3], CultureInfo.InvariantCulture);
        bool vuln = f[4] == "1";
        bool phrog = f[5] == "1";
        bool weak = f[6] == "1";
        int lateMulS2 = int.Parse(f[7], CultureInfo.InvariantCulture);
        int capVal = int.Parse(f[8], CultureInfo.InvariantCulture);

        decimal num = baseAmt;
        // Additive
        if (str != 0 && props.IsPoweredAttack())
        {
            num += str;
        }
        // Multiplicative: Dealer powers (Weak) then Target powers (Vulnerable)
        if (weak && props.IsPoweredAttack())
        {
            num *= 0.75m;
        }
        if (vuln && props.IsPoweredAttack())
        {
            num *= phrog ? 1.75m : 1.5m;
        }
        // MultiplicativeLate
        if (lateMulS2 != 100 && props.IsPoweredAttack())
        {
            num *= (decimal)lateMulS2 / 100m;
        }
        // Cap
        decimal minCap = decimal.MaxValue;
        if (capVal >= 0)
        {
            decimal cap = capVal;
            if (cap < minCap)
            {
                if (cap < num) num = cap;
                minCap = cap;
            }
        }
        num = Math.Max(0m, num);
        return $"{(long)decimal.Truncate(num)}|{FormatDecNormalized(num)}";
    }

    private static string EvalBlkPipe(string[] f)
    {
        decimal baseAmt = decimal.Parse(f[1], CultureInfo.InvariantCulture);
        var props = (ValuePropFlags)int.Parse(f[2], CultureInfo.InvariantCulture);
        int dex = int.Parse(f[3], CultureInfo.InvariantCulture);
        bool frail = f[4] == "1";

        decimal num = baseAmt;
        if (dex != 0 && props.IsPoweredBlock())
        {
            num += dex;
        }
        if (frail && props.IsPoweredBlock())
        {
            num *= 0.75m;
        }
        num = Math.Max(0m, num);
        return $"{(long)decimal.Truncate(num)}|{FormatDecNormalized(num)}";
    }

    private static (int hp, int blk, DamageResultRec res) LoseHpInternal(int id, int hp, int blk, decimal amount, ValuePropFlags props)
    {
        bool killed = hp > 0 && amount >= hp;
        decimal clamped = Math.Clamp(amount, 0m, (decimal)StatCap);
        int hpLoss = Math.Max(0, (int)decimal.Truncate(clamped));
        int prevHp = hp;
        int newHp = prevHp - Math.Min(prevHp, hpLoss);
        int unblocked = prevHp - newHp;
        int overkill = killed ? (hpLoss - Math.Min(hpLoss, prevHp)) : 0;
        var res = new DamageResultRec(id, id, props, 0, 0, unblocked, overkill, false, false, killed);
        return (newHp, blk, res);
    }

    private static string EvalCreatureDmg(string[] f)
    {
        int tHp = int.Parse(f[1], CultureInfo.InvariantCulture);
        int tBlk = int.Parse(f[2], CultureInfo.InvariantCulture);
        int ostyHp = int.Parse(f[3], CultureInfo.InvariantCulture);
        var props = (ValuePropFlags)int.Parse(f[4], CultureInfo.InvariantCulture);
        decimal rawDmg = decimal.Parse(f[5], CultureInfo.InvariantCulture);
        bool intang = f[6] == "1";

        // ModifyDamageInternal: Intangible ModifyDamageCap = 1m when target is target(100)
        decimal modifiedAmt = rawDmg;
        if (intang)
        {
            decimal minCap = decimal.MaxValue;
            if (1m < minCap && 1m < modifiedAmt)
            {
                modifiedAmt = 1m;
            }
        }
        modifiedAmt = Math.Max(0m, modifiedAmt);

        // Block absorption (on Target 100)
        decimal blockedDec = 0m;
        bool blkBroken = false;
        bool fullyBlocked = false;
        if (tHp > 0) // target is alive
        {
            bool hadBlock = tBlk > 0;
            blockedDec = props.HasFlag(ValuePropFlags.Unblockable) ? 0m : Math.Min((decimal)tBlk, modifiedAmt);
            int blockedTrunc = Math.Max(0, (int)decimal.Truncate(blockedDec));
            tBlk = tBlk - Math.Min(tBlk, blockedTrunc);
            blkBroken = tBlk == 0 && blockedDec > 0m;
            decimal remAfter = Math.Max(0m, modifiedAmt - blockedDec);
            fullyBlocked = !props.HasFlag(ValuePropFlags.Unblockable) && (blockedDec > 0m || hadBlock) && (long)decimal.Truncate(remAfter) == 0;
        }
        else
        {
            // Target already dead -> CreatureCmd.Damage returns early!
            return $"{tHp},{tBlk},{ostyHp},0,0,0,0,0";
        }

        decimal dmgRemaining = Math.Max(0m, modifiedAmt - blockedDec);
        // BeforeOsty: no modifier here in harness
        decimal unblockedAmt0 = dmgRemaining;

        // Unblocked target redirection (Osty DieForYou: Osty alive & IsPoweredAttack)
        int ubTargetId = (ostyHp > 0 && props.IsPoweredAttack()) ? 101 : 100;

        var results = new List<DamageResultRec>();
        int overkill = 0;
        if (ubTargetId == 100)
        {
            decimal ubAmt = unblockedAmt0;
            if (intang && ubAmt >= 1m) ubAmt = 1m;
            var (newTHp, _, resU) = LoseHpInternal(100, tHp, tBlk, ubAmt, props);
            tHp = newTHp;
            overkill = resU.OverkillDamage;
            results.Add(resU with
            {
                IntendedHpLoss = (long)decimal.Truncate(dmgRemaining),
                OriginalTargetId = 100,
                BlockedDamage = Math.Max(0, (int)decimal.Truncate(blockedDec)),
                WasBlockBroken = blkBroken,
                WasFullyBlocked = fullyBlocked
            });
        }
        else
        {
            // Osty (101) takes unblocked damage without Intangible
            var (newOstyHp, _, resU) = LoseHpInternal(101, ostyHp, 0, unblockedAmt0, props);
            ostyHp = newOstyHp;
            overkill = resU.OverkillDamage;
            results.Add(resU with
            {
                IntendedHpLoss = (long)decimal.Truncate(dmgRemaining),
                OriginalTargetId = 100
            });
            // Overkill spill-over onto originalTarget (100) with AfterOsty
            decimal origAmt = overkill;
            if (intang && origAmt >= 1m) origAmt = 1m;
            if (origAmt > 0m)
            {
                var (newTHp, _, resO) = LoseHpInternal(100, tHp, tBlk, origAmt, props);
                tHp = newTHp;
                results.Add(resO with
                {
                    IntendedHpLoss = overkill,
                    OriginalTargetId = 100,
                    BlockedDamage = Math.Max(0, (int)decimal.Truncate(blockedDec)),
                    WasBlockBroken = blkBroken,
                    WasFullyBlocked = fullyBlocked
                });
            }
            else
            {
                results.Add(new DamageResultRec(
                    100, 100, props, 0,
                    Math.Max(0, (int)decimal.Truncate(blockedDec)),
                    0, 0, blkBroken, fullyBlocked, false));
            }
        }

        int totalUnblk = results.Sum(r => r.UnblockedDamage);
        int totalBlk = results.Sum(r => r.BlockedDamage);
        int totalOver = results.Sum(r => r.OverkillDamage);
        int tKilled = results.Any(r => r.ReceiverId == 100 && r.WasTargetKilled) ? 1 : 0;
        int oKilled = results.Any(r => r.ReceiverId == 101 && r.WasTargetKilled) ? 1 : 0;
        return $"{tHp},{tBlk},{ostyHp},{totalUnblk},{totalBlk},{totalOver},{tKilled},{oKilled}";
    }

    private static int ClampPowerAmount(int a) => Math.Clamp(a, -999999999, 999999999);

    private static bool ShouldRemovePower(int amt, bool allowNeg) => allowNeg ? amt == 0 : amt <= 0;

    private static int GetPowerTypeForAmount(bool isDebuff, decimal amt, bool isSingle, bool allowNeg)
    {
        // 0=Buff, 1=Debuff (PowerModel.GetTypeForAmount)
        if (!isSingle && allowNeg && amt < 0) return 1;
        if (!allowNeg && isDebuff && amt < 0) return 0;
        return isDebuff ? 1 : 0;
    }

    private static string EvalPowerStack(string[] f)
    {
        int existAmt = int.Parse(f[1], CultureInfo.InvariantCulture);
        decimal applyAmt = decimal.Parse(f[2], CultureInfo.InvariantCulture);
        bool isSingle = f[3] == "1";
        bool allowNeg = f[4] == "1";
        int artAmt = int.Parse(f[5], CultureInfo.InvariantCulture);
        bool isDebuff = f[6] == "1";

        if (applyAmt == 0m)
        {
            int curAmt = existAmt;
            int rem0 = existAmt == 0 ? 1 : 0;
            return $"{curAmt},{rem0},{artAmt}";
        }

        decimal amtAfterRecv = applyAmt;
        // Artifact check (ModifyPowerAmountReceived) on visible power
        int typeForAmt = GetPowerTypeForAmount(isDebuff, (int)decimal.Truncate(amtAfterRecv), isSingle, allowNeg);
        if (typeForAmt == 1 && artAmt > 0)
        {
            amtAfterRecv = 0m;
            artAmt = ClampPowerAmount(artAmt - 1);
        }

        if (existAmt != 0)
        {
            int delta = isSingle ? 0 : (int)decimal.Truncate(amtAfterRecv);
            int newAmt = ClampPowerAmount(existAmt + delta);
            bool removed = ShouldRemovePower(newAmt, allowNeg);
            return $"{(removed ? 0 : newAmt)},{(removed ? 1 : 0)},{artAmt}";
        }
        else
        {
            int rawInt = isSingle
                ? ((long)decimal.Truncate(amtAfterRecv) == 0 ? 0 : 1)
                : (int)decimal.Truncate(amtAfterRecv);
            int clamped = ClampPowerAmount(rawInt);
            bool removed = ShouldRemovePower(clamped, allowNeg);
            return $"{(removed ? 0 : clamped)},{(removed ? 1 : 0)},{artAmt}";
        }
    }

    private static string EvalCardCost(string[] f)
    {
        int baseCost = int.Parse(f[1], CultureInfo.InvariantCulture);
        bool costsX = f[2] == "1";
        int energy = int.Parse(f[3], CultureInfo.InvariantCulture);
        int stars = int.Parse(f[4], CultureInfo.InvariantCulture);
        int starCost = int.Parse(f[5], CultureInfo.InvariantCulture);
        int modType = int.Parse(f[6], CultureInfo.InvariantCulture);
        int modAmt = int.Parse(f[7], CultureInfo.InvariantCulture);
        bool excessStars = f[8] == "1";
        int hookDelta = int.Parse(f[9], CultureInfo.InvariantCulture);

        int eff;
        if (costsX)
        {
            eff = energy;
        }
        else if (baseCost < 0)
        {
            eff = baseCost;
        }
        else
        {
            int afterLocal = modType switch
            {
                1 => modAmt,
                2 => baseCost + modAmt,
                _ => baseCost
            };
            // Hook.ModifyEnergyCostInCombat returns originalCost early when < 0m (Hook.cs:1626)
            decimal afterGlobalDec = afterLocal < 0 ? (decimal)afterLocal : (decimal)afterLocal + (decimal)hookDelta;
            int afterGlobal = (int)decimal.Truncate(afterGlobalDec);
            eff = Math.Max(0, afterGlobal);
        }

        int e0 = Math.Max(0, eff);
        int s0 = Math.Max(0, starCost);
        int eReq, sReq;
        if (e0 > energy && excessStars)
        {
            eReq = energy;
            sReq = s0 + (e0 - energy) * 2;
        }
        else
        {
            eReq = e0;
            sReq = s0;
        }
        bool canPay = !(eReq > energy) && !(sReq > stars);
        return $"{eff},{(canPay ? 1 : 0)},{eReq},{sReq}";
    }

    private static string EvalRarityOdds(string[] f)
    {
        ulong seed = ulong.Parse(f[1], CultureInfo.InvariantCulture);
        bool scarcity = f[2] == "1";
        int typeCode = int.Parse(f[3], CultureInfo.InvariantCulture);
        int numRolls = int.Parse(f[4], CultureInfo.InvariantCulture);

        var rng = new RngOracle(seed);
        float currentValue = -0.05f;
        float growth = scarcity ? 0.005f : 0.01f;
        float baseRare = typeCode switch
        {
            0 => scarcity ? 0.0149f : 0.03f,
            1 => scarcity ? 0.05f : 0.1f,
            2 => 1.0f,
            3 => scarcity ? 0.045f : 0.09f,
            4 => 0.33f,
            5 => 0.1f,
            _ => 0.05f
        };
        float baseUnc = typeCode switch
        {
            0 => 0.37f,
            1 => 0.4f,
            2 => 0.0f,
            3 => 0.37f,
            4 => 0.33f,
            5 => 0.5f,
            _ => 0.4f
        };

        var sb = new StringBuilder(numRolls);
        for (int i = 0; i < numRolls; i++)
        {
            float effOffset = typeCode == 2 ? 0.0f : currentValue;
            float num = rng.NextFloat();
            float rareThresh = baseRare + effOffset;
            float uncThresh = baseUnc + rareThresh;
            char rarChar;
            if (num < rareThresh)
            {
                rarChar = 'R';
                currentValue = -0.05f;
            }
            else if (num < uncThresh)
            {
                rarChar = 'U';
                currentValue = Math.Min(currentValue + growth, 0.4f);
            }
            else
            {
                rarChar = 'C';
                currentValue = Math.Min(currentValue + growth, 0.4f);
            }
            sb.Append(rarChar);
        }
        uint finalBits = BitConverter.SingleToUInt32Bits(currentValue);
        return $"{sb}|{finalBits}";
    }

    private static string EvalModSort(string[] f)
    {
        string raw = f.Length > 1 ? f[1] : "";
        var list = new List<string>();
        if (!string.IsNullOrWhiteSpace(raw))
        {
            foreach (string part in raw.Split(','))
            {
                string id = part.Trim();
                if (list.Contains(id)) continue;
                int insertAt = list.Count;
                for (int i = 0; i < list.Count; i++)
                {
                    if (string.Compare(id, list[i], StringComparison.Ordinal) < 0)
                    {
                        insertAt = i;
                        break;
                    }
                }
                list.Insert(insertAt, id);
            }
        }
        return string.Join(",", list);
    }

    // ========================================================================
    // 10. QUEUE_SET (`ActionQueueSet.cs`)
    // ========================================================================
    private enum QActionState { None, WaitingForExecution, Executing, GatheringPlayerChoice, ReadyToResumeExecuting, Finished, Canceled }
    private enum QActionType { None, Combat, CombatPlayPhaseOnly, NonCombat, Any }

    private sealed class QAction
    {
        public int ActionId;
        public int OwnerId;
        public QActionType ActionType;
        public bool IsPlayerDriven;
        public bool IsPlayCard;
        public QActionState State;
    }

    private sealed class PlayerQ
    {
        public int OwnerId;
        public List<QAction> Actions = new();
        public int? CancellingPlayCardActionId;
        public bool IsCancellingPlayerDrivenCombatActions;
        public bool IsCancellingCombatActions = true;
        public bool IsPaused;
    }

    private static bool IsQActionEligible(bool isInCombat, bool qPaused, QAction a)
    {
        if (a.State == QActionState.Canceled) return false;
        if (isInCombat && a.ActionType == QActionType.NonCombat) return false;
        if (!isInCombat && (a.ActionType == QActionType.Combat || a.ActionType == QActionType.CombatPlayPhaseOnly)) return false;
        if (qPaused && a.ActionType == QActionType.CombatPlayPhaseOnly) return false;
        if (a.State == QActionState.GatheringPlayerChoice) return false;
        return a.State == QActionState.WaitingForExecution || a.State == QActionState.ReadyToResumeExecuting;
    }

    private static string EvalQueueSet(string[] f)
    {
        var pids = f[1].Split(',', StringSplitOptions.RemoveEmptyEntries)
                       .Select(s => int.Parse(s.Trim(), CultureInfo.InvariantCulture))
                       .ToList();
        string opsRaw = f.Length > 2 ? f[2] : "";
        var ops = string.IsNullOrWhiteSpace(opsRaw)
            ? Array.Empty<string>()
            : opsRaw.Split(';');

        var queues = pids.Select(pid => new PlayerQ { OwnerId = pid, IsCancellingCombatActions = false }).ToList();
        var waiting = new List<(int oldId, int newId)>();
        int nextActionId = 0;
        bool isInCombat = true;
        int canceledCount = 0;
        var picked = new List<int>();

        foreach (string rawOp in ops)
        {
            string tok = rawOp.Trim();
            if (tok.Length == 0) continue;
            string[] p = tok.Split(',');
            switch (p[0])
            {
                case "ENQ":
                {
                    int pid = int.Parse(p[1], CultureInfo.InvariantCulture);
                    int tc = int.Parse(p[2], CultureInfo.InvariantCulture);
                    bool pDriven = p[3] == "1";
                    bool isPlay = p[4] == "1";
                    var atp = tc switch { 0 => QActionType.None, 1 => QActionType.Combat, 2 => QActionType.CombatPlayPhaseOnly, 3 => QActionType.NonCombat, _ => QActionType.Any };
                    int assignedId = nextActionId++;
                    var q = queues.FirstOrDefault(x => x.OwnerId == pid);
                    if (q != null)
                    {
                        bool cancelForChoice = q.CancellingPlayCardActionId.HasValue && isPlay;
                        bool cancelForEndTurn = q.IsCancellingPlayerDrivenCombatActions && pDriven && atp != QActionType.NonCombat && atp != QActionType.Any;
                        bool cancelForCombatEnd = q.IsCancellingCombatActions && (atp == QActionType.Combat || atp == QActionType.CombatPlayPhaseOnly);
                        if (cancelForChoice || cancelForEndTurn || cancelForCombatEnd)
                        {
                            canceledCount++;
                        }
                        else
                        {
                            q.Actions.Add(new QAction
                            {
                                ActionId = assignedId,
                                OwnerId = pid,
                                ActionType = atp,
                                IsPlayerDriven = pDriven,
                                IsPlayCard = isPlay,
                                State = QActionState.WaitingForExecution
                            });
                        }
                    }
                    break;
                }
                case "PICK":
                {
                    QAction? best = null;
                    foreach (var q in queues)
                    {
                        while (q.Actions.Count > 0 && q.Actions[0].State == QActionState.Canceled)
                            q.Actions.RemoveAt(0);
                        if (q.Actions.Count == 0) continue;
                        var hd = q.Actions[0];
                        if (!IsQActionEligible(isInCombat, q.IsPaused, hd)) continue;
                        if (best == null || hd.ActionId < best.ActionId) best = hd;
                    }
                    picked.Add(best?.ActionId ?? -1);
                    break;
                }
                case "EXEC":
                {
                    int aid = int.Parse(p[1], CultureInfo.InvariantCulture);
                    foreach (var q in queues)
                    {
                        if (q.Actions.Count > 0 && q.Actions[0].ActionId == aid)
                            q.Actions[0].State = QActionState.Executing;
                    }
                    break;
                }
                case "PAUSE":
                {
                    int aid = int.Parse(p[1], CultureInfo.InvariantCulture);
                    bool cpc = p[2] == "1";
                    var targetQ = queues.FirstOrDefault(q => q.Actions.Count > 0 && q.Actions[0].ActionId == aid);
                    if (targetQ != null)
                    {
                        (int oldId, int newId)? early = null;
                        int wIdx = waiting.FindIndex(w => w.oldId == aid);
                        if (wIdx >= 0)
                        {
                            early = waiting[wIdx];
                            waiting.RemoveAt(wIdx);
                        }
                        int? maxId = early?.newId;
                        var head = targetQ.Actions[0];
                        head.State = QActionState.GatheringPlayerChoice;
                        if (cpc)
                        {
                            for (int i = 1; i < targetQ.Actions.Count; i++)
                            {
                                var a = targetQ.Actions[i];
                                if (a.IsPlayCard && a.State == QActionState.WaitingForExecution && (!maxId.HasValue || a.ActionId < maxId.Value))
                                {
                                    targetQ.Actions.RemoveAt(i);
                                    canceledCount++;
                                    i--;
                                }
                            }
                            targetQ.CancellingPlayCardActionId = aid;
                        }
                        if (early.HasValue)
                        {
                            head.ActionId = early.Value.newId;
                            head.State = QActionState.ReadyToResumeExecuting;
                            targetQ.CancellingPlayCardActionId = null;
                        }
                    }
                    break;
                }
                case "RESUME":
                {
                    int oldId = int.Parse(p[1], CultureInfo.InvariantCulture);
                    int newId = nextActionId++;
                    bool found = false;
                    foreach (var q in queues)
                    {
                        bool anyHere = q.Actions.Any(a => a.ActionId == oldId && a.State == QActionState.GatheringPlayerChoice);
                        if (anyHere)
                        {
                            found = true;
                            q.CancellingPlayCardActionId = null;
                            foreach (var a in q.Actions)
                            {
                                if (a.ActionId == oldId && a.State == QActionState.GatheringPlayerChoice)
                                {
                                    a.ActionId = newId;
                                    a.State = QActionState.ReadyToResumeExecuting;
                                }
                            }
                        }
                    }
                    if (!found) waiting.Add((oldId, newId));
                    break;
                }
                case "POP":
                {
                    int aid = int.Parse(p[1], CultureInfo.InvariantCulture);
                    foreach (var q in queues)
                    {
                        if (q.Actions.Count > 0 && q.Actions[0].ActionId == aid)
                        {
                            q.Actions.RemoveAt(0);
                            if (q.CancellingPlayCardActionId == aid) q.CancellingPlayCardActionId = null;
                        }
                    }
                    break;
                }
                case "CANCELPD":
                {
                    foreach (var q in queues)
                    {
                        q.IsCancellingPlayerDrivenCombatActions = true;
                        for (int i = 0; i < q.Actions.Count; i++)
                        {
                            var a = q.Actions[i];
                            if (a.IsPlayerDriven && a.ActionType != QActionType.NonCombat && a.ActionType != QActionType.Any && a.State == QActionState.WaitingForExecution)
                            {
                                q.Actions.RemoveAt(i);
                                canceledCount++;
                                i--;
                            }
                        }
                    }
                    break;
                }
                case "CEND":
                {
                    isInCombat = false;
                    foreach (var q in queues)
                    {
                        for (int i = 0; i < q.Actions.Count; i++)
                        {
                            var a = q.Actions[i];
                            if ((a.ActionType == QActionType.Combat || a.ActionType == QActionType.CombatPlayPhaseOnly) && a.State != QActionState.Executing)
                            {
                                q.Actions.RemoveAt(i);
                                canceledCount++;
                                i--;
                            }
                        }
                        q.CancellingPlayCardActionId = null;
                        q.IsCancellingPlayerDrivenCombatActions = false;
                        q.IsCancellingCombatActions = true;
                    }
                    break;
                }
                case "CSTART":
                {
                    isInCombat = true;
                    foreach (var q in queues) q.IsCancellingCombatActions = false;
                    break;
                }
                case "PPAUSED":
                {
                    bool flg = p[1] == "1";
                    foreach (var q in queues)
                    {
                        q.IsPaused = flg;
                        q.IsCancellingPlayerDrivenCombatActions = false;
                    }
                    break;
                }
            }
        }
        return $"{nextActionId}|{string.Join(",", picked)}|{canceledCount}|{string.Join(",", queues.Select(q => q.Actions.Count))}";
    }

    // ========================================================================
    // 11. TIMELINE_SEEK (Multi-player combat replay, keyframe seek & FNV-1a checksum)
    // ========================================================================
    private const ulong FnvOffsetBasis = 14695981039346656037uL;
    private const ulong FnvPrime = 1099511628211uL;
    private static ulong Fnv1aByte(ulong h, byte b) => (h ^ b) * FnvPrime;
    private static ulong Fnv1aUInt64(ulong h, ulong v)
    {
        for (int i = 0; i < 8; i++) h = Fnv1aByte(h, (byte)((v >> (8 * i)) & 0xFF));
        return h;
    }
    private static ulong Fnv1aNat(ulong h, int n) => Fnv1aUInt64(h, (ulong)n);
    private static ulong Fnv1aInt(ulong h, long x) => Fnv1aNat(Fnv1aByte(h, (byte)(x < 0 ? 1 : 0)), (int)Math.Abs(x));
    private static ulong Fnv1aString(ulong h, string s)
    {
        h = Fnv1aUInt64(h, (ulong)s.Length);
        foreach (char c in s) h = Fnv1aByte(h, (byte)((uint)c % 256u));
        return h;
    }

    private readonly record struct TCardPlay(TCard Card, TCreature? CardOwner, long Id = 0,
        int PlayIndex = 0, int PlayCount = 1)
    {
        public bool IsLastInSeries => PlayIndex == PlayCount - 1;
    }

    private struct TStretchCapture(long playId, int amountAtStart)
    {
        public readonly long PlayId = playId;
        public readonly int AmountAtStart = amountAtStart;
        public bool GaveBlock;
    }

    private readonly record struct TAttackPowerBinding(long CommandId, int? SourceCardId, int Started);

    private sealed class TImpaled(List<int> slots, int hitCounter = 3)
    {
        public List<int> Slots = slots;
        public int HitCounter = hitCounter;
        public TImpaled Clone() => new(new(Slots), HitCounter);
    }

    private sealed class TPower
    {
        public int InstId; public string Entry = ""; public bool IsDebuff; public bool AllowNeg; public bool IsSingle; public int Amt;
        public bool SkipNextDurationTick;
        public int AmountOnTurnStart;
        public int? ApplierId;
        public TImpaled? Impaled;
        public bool YahTriggered;
        public bool SkittishTriggered;
        public bool LullabyTriggered;
        public uint DarkEmbraceEtherealCount;
        public uint? DrawsUntilTrigger;
        public uint? PlaysUntilTrigger;
        public TStretchCapture Stretch;
        public TAttackPowerBinding? AttackBinding;

        public bool MatchesAttackCard(TCard? card) =>
            card == null || AttackBinding is not { } binding || card.InstId == binding.SourceCardId;

        public TPower Clone()
        {
            var copy = (TPower)MemberwiseClone();
            copy.Impaled = Impaled?.Clone();
            return copy;
        }
    }
    private sealed class TOrb
    {
        public int InstId; public string Kind = "lightning"; public decimal BasePassive; public decimal BaseEvoke;
        public TOrb Clone() => new() { InstId = InstId, Kind = Kind, BasePassive = BasePassive, BaseEvoke = BaseEvoke };
    }
    private sealed class TCreature
    {
        public int Id; public string Entry = ""; public int Side; public int? Pid; public int Hp; public int MaxHp; public int Block;
        public int? PetOwnerId;
        public List<TPower> Powers = new();
        public string MoveId = ""; public List<string> StateLog = new();
        public TCreature Clone()
        {
            var copy = (TCreature)MemberwiseClone();
            copy.Powers = Powers.Select(p => p.Clone()).ToList();
            copy.StateLog = new(StateLog);
            return copy;
        }
        public int GetPowerAmt(string entry) => Powers.FirstOrDefault(p => p.Entry == entry)?.Amt ?? 0;
        public bool HasPower(string entry) => Powers.Any(p => p.Entry == entry);
    }
    [Flags]
    private enum CostExpiry { Combat = 0, Turn = 1, Played = 2 }
    private enum CostKind { None, Absolute, Relative }
    private readonly record struct TLocalCost(int Amount, CostKind Kind, CostExpiry Expiry, bool ReduceOnly);
    private readonly record struct TStarCost(int Cost, CostExpiry Expiry);

    private enum CardEnchantmentKind
    {
        None, Glam, Spiral, SlumberingEssence, Adroit, Sharp, Nimble, Instinct, Corrupted, Momentum, Vigorous,
        Swift, Sown, Goopy
    }

    private sealed class TCard
    {
        public int InstId; public string Entry = ""; public string CardType = "attack"; public int Cost; public int UpgradeLevel;
        public int OwnerId = 1;
        public int? DeckVersionId;
        public string TargetType = "anyEnemy";
        public int StarCost;
        public bool StarCostX;
        public bool CostsX, HasStrikeTag, HasShootTag, HasShivTag, HasOstyAttackTag, HasMinionTag;
        public int Melodies;
        public uint? FlorescenceExhausted;
        public int BaseReplayCount, ExtraReplayThisTurn;
        public CardEnchantmentKind Enchantment;
        public int EnchantmentAmount;
        public bool EnchantmentDisabled;
        public int MomentumDamage;
        public decimal BaseDamage, BaseBlock;
        public bool GainsBlock;
        public bool Exhausts, Unplayable;
        public bool ExhaustOnNextPlay;
        public bool Innate; public bool Imbued;
        public bool Ethereal; public bool Retain;
        public bool Sly, SingleTurnSly;
        public bool IsSlyThisTurn => Sly || SingleTurnSly;
        public int? CanonicalCost;
        public int CanonicalEnergyCost => CostsX ? 0 : CanonicalCost ?? Cost;
        public List<TLocalCost>? EnergyCostModifiers;
        public List<TStarCost>? StarCostModifiers;

        public int CurrentCost
        {
            get
            {
                if (CostsX || Cost < 0 || EnergyCostModifiers == null) return Cost;
                int cost = Cost;
                foreach (var modifier in EnergyCostModifiers)
                {
                    int next = modifier.Kind switch
                    {
                        CostKind.Absolute => modifier.Amount,
                        CostKind.Relative => cost + modifier.Amount,
                        _ => cost
                    };
                    cost = modifier.ReduceOnly ? Math.Min(cost, next) : next;
                }
                return Math.Max(0, cost);
            }
        }

        public int CurrentStarCost => StarCostModifiers is { Count: > 0 } costs && (costs[^1].Cost != 0 || StarCost >= 0)
            ? costs[^1].Cost : StarCost;

        public void SetEnergyCost(int cost, CostExpiry expiry, bool reduceOnly = false)
        {
            if (cost != 0 || CanonicalEnergyCost >= 0)
                (EnergyCostModifiers ??= []).Add(new(cost, CostKind.Absolute, expiry, reduceOnly));
        }

        public void AddEnergyCost(int amount, CostExpiry expiry)
        {
            if (amount != 0) (EnergyCostModifiers ??= []).Add(new(amount, CostKind.Relative, expiry, false));
        }

        public void CleanupCosts(CostExpiry eventFlag)
        {
            ExhaustOnNextPlay = false;
            if (eventFlag == CostExpiry.Turn)
            {
                SingleTurnSly = false;
                ExtraReplayThisTurn = 0;
                EnergyCostModifiers?.RemoveAll(static m => (m.Expiry & CostExpiry.Turn) != 0);
                StarCostModifiers?.RemoveAll(static m => (m.Expiry & CostExpiry.Turn) != 0);
            }
            else
            {
                EnergyCostModifiers?.RemoveAll(static m => (m.Expiry & CostExpiry.Played) != 0);
                StarCostModifiers?.RemoveAll(static m => (m.Expiry & CostExpiry.Played) != 0);
            }
        }

        public TCard Clone()
        {
            var copy = (TCard)MemberwiseClone();
            copy.EnergyCostModifiers = EnergyCostModifiers is { Count: > 0 } energy ? new(energy) : null;
            copy.StarCostModifiers = StarCostModifiers is { Count: > 0 } stars ? new(stars) : null;
            return copy;
        }
    }
    private readonly record struct TRelic(string Entry, bool IsMelted = false, int Counter = -1,
        uint JossPaperEtherealCount = 0, uint PocketwatchPlayedLastTurn = 0, int? AttackToDoubleCardId = null,
        int TreasureRoomsEntered = 0);
    private enum TArrowStatus { Retrieved, Away, Destroyed }
    private readonly record struct TArrowSlot(TArrowStatus Status, bool DestroyAfterImpaled = false)
    {
        public char Project()
        {
            char code = Status switch
            {
                TArrowStatus.Retrieved => 'r', TArrowStatus.Away => 'a', TArrowStatus.Destroyed => 'd',
                _ => throw new InvalidOperationException($"Unknown arrow status: {Status}")
            };
            return DestroyAfterImpaled ? char.ToUpperInvariant(code) : code;
        }
    }
    private readonly record struct TTurnStamp(int Round, int Side, (int Id, int Turn)[] PlayerTurns)
    {
        public bool Matches(TSimState state)
        {
            if (Round != state.RoundNumber || Side != state.Side) return false;
            foreach (var (id, turn) in PlayerTurns)
                if (state.FindP(id)?.TurnNumber != turn) return false;
            return true;
        }
    }

    private readonly record struct TDrawStamp(TTurnStamp Turn, bool Opening)
    {
        public bool IsExtraDrawThisTurn(TSimState state) => !Opening && Turn.Matches(state);
    }

    private readonly record struct TPlayHistory(TTurnStamp Turn, long PlayId, int PlayIndex, int PlayCount,
        int CardId, string Kind, int Melodies, bool Ethereal)
    {
        public TPlayHistory(TSimState st, TCardPlay play) : this(st.TurnStamp(), play.Id, play.PlayIndex,
            play.PlayCount, play.Card.InstId, play.Card.CardType, play.Card.Melodies, play.Card.Ethereal) { }
    }

    private static int MelodyFlags(IReadOnlyList<string> tags)
    {
        int result = 0;
        for (int i = 0; i < tags.Count; i++)
            result |= tags[i] switch { "wah" => 1, "cho" => 2, "ki" => 4, _ => 0 };
        return result;
    }

    private sealed class TPlayer
    {
        public int Pid; public int Cid; public int Energy; public int BaseMaxEnergy; public int Stars; public int TurnNumber;
        public int OrbCapacity = 3;
        public int LightningChanneled;
        public int SadnessGenerated;
        public int CardsGenerated;
        public List<TDrawStamp> DrawHistory = new();
        public List<TPlayHistory> StartedPlays = new();
        public List<TPlayHistory> FinishedPlays = new();
        public List<(TTurnStamp Turn, int Amount)> EnergySpent = new(), StarsGained = new();
        public List<(TTurnStamp Turn, int Attacker)> OstyAttacks = new();
        public TTurnStamp? LastExhaust, LastDoomApplication;
        public int UnblockedDamageHits;
        public TTurnStamp? LastUnblockedDamage;
        public int LastNonFullyBlockedTurn, EarlierNonFullyBlockedTurn, LoadedDuringTurn;
        public List<TOrb> Orbs = new();
        public List<TArrowSlot> Arrows = new();
        public List<string?> Potions = new();
        public List<TRelic> Relics = new();
        public List<TCard> Hand = new(); public List<TCard> Draw = new(); public List<TCard> Discard = new(); public List<TCard> Exhaust = new();
        public List<TCard> Play = new();
        public List<TCard>? Deck;
        public List<int> PetIds = new();

        public bool HasRelic(string entry) => Relics.Any(r => !r.IsMelted && r.Entry == entry);

        public IEnumerable<TCard> CombatCards()
        {
            foreach (var card in Hand) yield return card;
            foreach (var card in Draw) yield return card;
            foreach (var card in Discard) yield return card;
            foreach (var card in Exhaust) yield return card;
            foreach (var card in Play) yield return card;
        }

        public TPlayer Clone()
        {
            var copy = (TPlayer)MemberwiseClone();
            copy.Orbs = Orbs.Select(o => o.Clone()).ToList();
            copy.Arrows = new(Arrows);
            copy.Potions = new(Potions);
            copy.Relics = new(Relics);
            copy.DrawHistory = new(DrawHistory);
            copy.StartedPlays = new(StartedPlays);
            copy.FinishedPlays = new(FinishedPlays);
            copy.EnergySpent = new(EnergySpent);
            copy.StarsGained = new(StarsGained);
            copy.OstyAttacks = new(OstyAttacks);
            copy.Hand = Hand.Select(c => c.Clone()).ToList();
            copy.Draw = Draw.Select(c => c.Clone()).ToList();
            copy.Discard = Discard.Select(c => c.Clone()).ToList();
            copy.Exhaust = Exhaust.Select(c => c.Clone()).ToList();
            copy.Play = Play.Select(c => c.Clone()).ToList();
            copy.Deck = Deck?.ConvertAll(static c => c.Clone());
            copy.PetIds = new(PetIds);
            return copy;
        }
    }
    private readonly record struct PoweredHit(TTurnStamp Turn, int Target, int Dealer, int DealerSide);
    private readonly record struct TMonsterPerformedMove(int Round, int Side, int CreatureId, string ModelEntry,
        string MoveId, IReadOnlyList<int> Targets);

    private sealed class TSimState
    {
        public ulong RunSeed = 0; public int ActIndex = 0; public int AscensionLevel = 0; public int Gold = 99; public int TotalFloors = 0;
        public int CombatId = 1; public int RoundNumber = 1; public int Side = 1; public bool IsInProgress = true; public bool IsEnding = false;
        public bool HasCombat = true;
        public bool HistoryComplete = true;
        public int CardPlaysFinished;
        public long NextCardPlayId;
        public long NextAttackPowerBindingId;
        public int AutoPlayDepth;
        public List<PoweredHit>? PoweredHits;
        public List<TMonsterPerformedMove>? MonsterMoveHistory;
        public RngOracle Rng = new(1);
        public RngOracle? ShuffleRng;
        public RngOracle? CombatEnergyCostsRng;
        public RngOracle? CombatCardSelectionRng;
        public int NextInstanceId = 1000;
        public int NextActionId = 0; public int NextHookId = 0; public bool IsInCombat = true; public int CanceledCount = 0; public int NextChecksumId = 0;
        public List<TCreature> Creatures = new();
        public List<TCreature>? EscapedCreatures;
        public List<TPlayer> Players = new();
        public TSimState Clone() => new()
        {
            RunSeed = RunSeed, ActIndex = ActIndex, AscensionLevel = AscensionLevel, Gold = Gold,
            TotalFloors = TotalFloors, CombatId = CombatId, RoundNumber = RoundNumber, Side = Side,
            IsInProgress = IsInProgress, IsEnding = IsEnding, HasCombat = HasCombat, HistoryComplete = HistoryComplete,
            CardPlaysFinished = CardPlaysFinished, NextCardPlayId = NextCardPlayId, NextAttackPowerBindingId = NextAttackPowerBindingId,
            PoweredHits = PoweredHits is { } hits ? new(hits) : null, Rng = Rng.Clone(), ShuffleRng = ShuffleRng?.Clone(),
            CombatEnergyCostsRng = CombatEnergyCostsRng?.Clone(),
            CombatCardSelectionRng = CombatCardSelectionRng?.Clone(),
            MonsterMoveHistory = MonsterMoveHistory is { } moves ? new(moves) : null,
            NextInstanceId = NextInstanceId, NextActionId = NextActionId, NextHookId = NextHookId,
            IsInCombat = IsInCombat, CanceledCount = CanceledCount, NextChecksumId = NextChecksumId,
            EscapedCreatures = EscapedCreatures?.ConvertAll(static c => c.Clone()),
            Creatures = Creatures.Select(c => c.Clone()).ToList(), Players = Players.Select(p => p.Clone()).ToList()
        };
        public TCreature? FindC(int id) => Creatures.FirstOrDefault(c => c.Id == id);
        public TPlayer? FindP(int pid) => Players.FirstOrDefault(p => p.Pid == pid);
        public TCard? FindDeckCard(int id)
        {
            foreach (var player in Players)
            {
                if (player.Deck is not { } deck) continue;
                foreach (var card in deck)
                    if (card.InstId == id) return card;
            }
            return null;
        }

        private TTurnStamp? lastTurnStamp;
        public TTurnStamp TurnStamp()
        {
            if (lastTurnStamp is { } stamp && stamp.PlayerTurns.Length == Players.Count && stamp.Matches(this))
                return stamp;
            var turns = new (int, int)[Players.Count];
            for (int i = 0; i < turns.Length; i++)
                turns[i] = (Players[i].Pid, Players[i].TurnNumber);
            var next = new TTurnStamp(RoundNumber, Side, turns);
            lastTurnStamp = next;
            return next;
        }
    }

    private static ulong ComputeTimelineChecksum(TSimState st)
    {
        ulong h = FnvOffsetBasis;
        h = Fnv1aUInt64(h, st.RunSeed);
        h = Fnv1aNat(h, st.ActIndex);
        h = Fnv1aNat(h, st.Gold);
        h = Fnv1aNat(h, st.TotalFloors);
        h = Fnv1aNat(h, st.NextActionId);
        h = Fnv1aNat(h, st.NextHookId);
        h = Fnv1aByte(h, (byte)(st.IsInCombat ? 1 : 0));
        h = Fnv1aNat(h, st.CanceledCount);
        h = Fnv1aNat(h, st.NextChecksumId);
        if (!st.HasCombat)
            return Fnv1aByte(h, 0);
        h = Fnv1aByte(h, 1);
        h = Fnv1aNat(h, st.CombatId);
        h = Fnv1aNat(h, st.RoundNumber);
        h = Fnv1aNat(h, st.Side);
        h = Fnv1aByte(h, (byte)(st.IsInProgress ? 1 : 0));
        h = Fnv1aByte(h, (byte)(st.IsEnding ? 1 : 0));
        h = Fnv1aNat(h, st.Rng.Counter);
        h = Fnv1aUInt64(h, st.Rng.State.S0);
        h = Fnv1aUInt64(h, st.Rng.State.S1);
        h = Fnv1aUInt64(h, st.Rng.State.S2);
        h = Fnv1aUInt64(h, st.Rng.State.S3);
        h = Fnv1aNat(h, st.NextInstanceId);
        h = Fnv1aNat(h, st.Creatures.Count);
        foreach (var c in st.Creatures)
        {
            h = Fnv1aNat(h, c.Id);
            h = Fnv1aNat(h, c.Hp);
            h = Fnv1aNat(h, c.MaxHp);
            h = Fnv1aNat(h, c.Block);
            h = Fnv1aNat(h, c.Powers.Count);
            foreach (var p in c.Powers)
            {
                h = Fnv1aString(h, p.Entry);
                h = Fnv1aInt(h, p.Amt);
            }
        }
        h = Fnv1aNat(h, st.Players.Count);
        foreach (var p in st.Players)
        {
            h = Fnv1aNat(h, p.Pid);
            h = Fnv1aNat(h, p.Potions.Count);
            h = Fnv1aByte(h, 1);
            h = Fnv1aNat(h, p.Energy);
            h = Fnv1aNat(h, p.Stars);
            h = Fnv1aNat(h, p.Hand.Count);
            h = Fnv1aNat(h, p.Draw.Count);
            h = Fnv1aNat(h, p.Discard.Count);
            h = Fnv1aNat(h, p.Exhaust.Count);
            foreach (var c in p.Hand.Concat(p.Draw).Concat(p.Discard))
            {
                h = Fnv1aNat(h, c.InstId);
                h = Fnv1aString(h, c.Entry);
            }
        }
        return h;
    }

    private readonly record struct DamageReceipt(TCreature Receiver, int HpLost, bool Killed, bool BlockBroken = false,
        ValuePropFlags Props = ValuePropFlags.None, TCard? Source = null, int Blocked = 0, int Overkill = 0,
        bool SkipCallbacks = false)
    {
        public int TotalIncludingOverkill => Blocked + HpLost + Overkill;
    }
    private enum DamageMeasure { None, TotalDamage, IncludingOverkill, Kills, ResultCount }

    private static void RecordPoweredHit(TSimState st, TCreature? dealer, int receiver, ValuePropFlags props)
    {
        if (dealer == null || !st.HistoryComplete || !props.IsPoweredAttack() || !CanRunCombatEffect(st)) return;
        (st.PoweredHits ??= []).Add(new(st.TurnStamp(), receiver, dealer.Id, dealer.Side));
    }

    private static int CountPoweredHits(TSimState st, int target, int caster, int? otherDealerSide = null)
    {
        if (st.PoweredHits is not { } hits) return 0;
        int count = 0;
        foreach (var hit in hits)
            if (hit.Target == target && (otherDealerSide is int side ? hit.Dealer != caster && hit.DealerSide == side : hit.Dealer == caster)
                && hit.Turn.Matches(st))
                count++;
        return count;
    }

    private static decimal ApplyPenNibDamageMultiplier(TSimState st, TCreature dealer, TCard source, decimal damage)
    {
        bool? sourceInPlay = null;
        foreach (var owner in st.Players)
        {
            if (dealer.Id != owner.Cid &&
                (dealer.PetOwnerId != owner.Pid || dealer.Entry != "OSTY" || FindOsty(st, owner.Pid)?.Id != dealer.Id))
                continue;
            foreach (var relic in owner.Relics)
            {
                if (relic.IsMelted || relic.Entry != "PEN_NIB") continue;
                if (relic.AttackToDoubleCardId is int boundCardId)
                {
                    if (source.OwnerId == owner.Pid && source.InstId == boundCardId) damage *= 2m;
                }
                else if (relic.Counter == 9)
                {
                    sourceInPlay ??= IsDamageSourceInPlay(st, source);
                    if (sourceInPlay == false) damage *= 2m;
                }
            }
        }
        return damage;
    }

    private static bool IsDamageSourceInPlay(TSimState st, TCard source)
    {
        if (st.FindP(source.OwnerId) is not { } owner) return false;
        foreach (var card in owner.Play)
            if (card.InstId == source.InstId && card.OwnerId == source.OwnerId) return true;
        return false;
    }

    private static decimal VitruvianMinionFactor(TSimState st, TCard? source)
    {
        if (source is not { HasMinionTag: true } || st.FindP(source.OwnerId) is not { } owner) return 1m;
        decimal factor = 1m;
        foreach (var relic in owner.Relics)
            if (!relic.IsMelted && relic.Entry == "VITRUVIAN_MINION")
                factor *= 2m;
        return factor;
    }

    private static int TApplyDamageHit(TSimState st, int? dealerCid, int targetCid, decimal baseAmt,
        ValuePropFlags props, TCard? source = null, bool dealerAlreadyChecked = false,
        List<DamageReceipt>? receipts = null, DamageMeasure measure = DamageMeasure.None,
        bool deferCallbacks = false, bool capOnly = false)
    {
        var d = dealerCid.HasValue ? st.FindC(dealerCid.Value) : null;
        if (!dealerAlreadyChecked && d != null && d.Hp <= 0) return 0;
        var t = st.FindC(targetCid);
        if (t == null || t.Hp <= 0) return 0;
        decimal num = baseAmt;
        if (!capOnly && props.IsPoweredAttack())
        {
            num = source switch
            {
                { Enchantment: CardEnchantmentKind.Sharp, EnchantmentAmount: var amount } => num + amount,
                { Enchantment: CardEnchantmentKind.Instinct } => num * 2m,
                { Enchantment: CardEnchantmentKind.Corrupted } => num * 1.5m,
                { Enchantment: CardEnchantmentKind.Momentum, MomentumDamage: var damage } => num + damage,
                { Enchantment: CardEnchantmentKind.Vigorous, EnchantmentDisabled: false, EnchantmentAmount: var amount } => num + amount,
                _ => num
            };
            if (d != null) num += d.GetPowerAmt("STRENGTH_POWER");
            if (d != null && source is { HasShivTag: true }) num += d.GetPowerAmt("ACCURACY_POWER");
            var dealer = d?.Pid is int dealerPid ? st.FindP(dealerPid) : null;
            if (source is { HasStrikeTag: true })
                foreach (var relicOwner in st.Players)
                    if (relicOwner.Cid == dealerCid || relicOwner.Pid == source.OwnerId)
                        foreach (var relic in relicOwner.Relics)
                            if (!relic.IsMelted)
                                num += relic.Entry switch { "STRIKE_DUMMY" => 3m, "FAKE_STRIKE_DUMMY" => 1m, _ => 0m };
            bool fromArrow = props.HasFlag(ValuePropFlags.FromArrow);
            if (d != null)
                foreach (var power in d.Powers)
                    switch (power.Entry)
                    {
                        case "VIGOR_POWER" when power.MatchesAttackCard(source):
                            num += power.Amt;
                            break;
                        case "AIM_POWER" when fromArrow && power.MatchesAttackCard(source):
                            num += (source?.Entry == "HEAVY_SHOT" ? 2m : 1m) * power.Amt;
                            break;
                    }
            if (d != null && d.HasPower("WEAK_POWER")) num *= 0.75m;
            if (d != null && d.HasPower("SHRINK_POWER")) num *= 0.7m;
            if (t.HasPower("VULNERABLE_POWER"))
            {
                bool phrog = dealer?.Relics.Any(r => !r.IsMelted && r.Entry == "PAPER_PHROG") == true;
                num *= phrog ? 1.75m : 1.5m;
            }
            if (source?.Entry == "SOVEREIGN_BLADE" && t.HasPower("CONQUEROR_POWER")) num *= 2m;
            if (source != null && d != null)
            {
                if (d.HasPower("DOUBLE_DAMAGE_POWER")) num *= 2m;
                if (d.PetOwnerId is int summonerId && st.FindP(summonerId) is { } summoner &&
                    summoner.PetIds.Contains(d.Id) && st.FindC(summoner.Cid)?.HasPower("DOUBLE_DAMAGE_POWER") == true)
                    num *= 2m;
                num = ApplyPenNibDamageMultiplier(st, d, source, num);
            }
            if (source != null && FindAttackCardOwner(st, d, source) is { } cardOwner)
                foreach (var power in cardOwner.Powers)
                    if (power.Entry == "GIGANTIFICATION_POWER" && power.MatchesAttackCard(source))
                        num *= 3m;
            if (fromArrow)
            {
                if (d != null)
                    foreach (var power in d.Powers)
                        switch (power.Entry)
                        {
                            case "HONING_POWER": num *= 1m + power.Amt / 100m; break;
                            case "QUIETUS_POWER" when power.MatchesAttackCard(source): num *= power.Amt; break;
                        }
                foreach (var power in t.Powers)
                    if (power.Entry == "DISLIKE_YOU_POWER")
                        num *= 1m + power.Amt / 100m;
            }
        }
        if (!capOnly) num *= VitruvianMinionFactor(st, source);
        if (t.HasPower("INTANGIBLE_POWER")) num = Math.Min(num, 1m);
        num = Math.Max(0m, num);
        // The command committed this hit before invoking BeforeDamageReceived.
        if (d != null && props.IsPoweredAttack())
        {
            // A retaliation can trigger another death and mutate this target's powers.
            TPower? firstThorns = null;
            List<TPower>? remaining = null;
            foreach (var power in t.Powers)
                if (power.Entry == "THORNS_POWER" && power.Amt > 0)
                {
                    if (firstThorns == null) firstThorns = power;
                    else (remaining ??= []).Add(power);
                }
            if (firstThorns != null)
                TApplyDamageHit(st, t.Id, d.Id, firstThorns.Amt, ValuePropFlags.Unpowered);
            if (remaining != null)
                foreach (var power in remaining)
                    if (power.Amt > 0)
                        TApplyDamageHit(st, t.Id, d.Id, power.Amt, ValuePropFlags.Unpowered);
        }
        var blockHolder = t.PetOwnerId is int ownerId && st.FindP(ownerId) is { } owner
            ? st.FindC(owner.Cid) ?? t : t;
        decimal blockedDec = props.HasFlag(ValuePropFlags.Unblockable) ? 0m : Math.Min(blockHolder.Block, num);
        blockHolder.Block -= (int)blockedDec;
        bool blockBroken = t.Block == 0 && blockedDec > 0m;
        bool canBeFullyBlocked = !props.HasFlag(ValuePropFlags.Unblockable) && (blockedDec > 0m || t.Block > 0);
        decimal rem = Math.Max(0m, num - blockedDec);
        if (props.IsPoweredAttack() && t.Pid is int pid && st.Creatures.Find(c =>
                c.PetOwnerId == pid && c.Hp > 0 && c.HasPower("DIE_FOR_YOU_POWER")) is { } pet)
        {
            int petBefore = pet.Hp, ownerBefore = t.Hp;
            int spill = LoseTimelineHp(st, pet, rem, source, out bool petDamageRoundsToZero);
            int overflowOverkill = LoseTimelineHp(st, t, spill, source, out _);
            RecordNonFullyBlockedTurn(st, t, canBeFullyBlocked && petDamageRoundsToZero);
            var absorbed = new DamageReceipt(pet, petBefore - pet.Hp, pet.Hp == 0, Props: props, Source: source,
                Overkill: spill);
            var overflow = new DamageReceipt(t, ownerBefore - t.Hp, ownerBefore > 0 && t.Hp == 0, blockBroken, props, source,
                (int)blockedDec, overflowOverkill, SkipCallbacks: spill == 0 && !blockBroken && !t.HasPower("IMPALED_POWER"));
            RecordPoweredHit(st, d, pet.Id, props);
            RecordPoweredHit(st, d, t.Id, props);
            // Both receipts are attack results, even when the owner has no damage callbacks.
            receipts?.Add(absorbed);
            receipts?.Add(overflow);
            if (!deferCallbacks)
            {
                DispatchTimelineDamage(st, d, absorbed);
                DispatchTimelineDamage(st, d, overflow);
                FinalizeTimelineDeath(st, absorbed);
                FinalizeTimelineDeath(st, overflow);
            }
            return measure switch
            {
                DamageMeasure.TotalDamage => (int)blockedDec + absorbed.HpLost + overflow.HpLost,
                DamageMeasure.IncludingOverkill => (int)blockedDec + absorbed.HpLost + overflow.HpLost + spill + overflowOverkill,
                DamageMeasure.Kills => (absorbed.Killed ? 1 : 0) + (overflow.Killed ? 1 : 0),
                DamageMeasure.ResultCount => 2,
                _ => 0
            };
        }
        else
        {
            int before = t.Hp;
            int overkill = LoseTimelineHp(st, t, rem, source, out bool damageRoundsToZero);
            RecordNonFullyBlockedTurn(st, t, canBeFullyBlocked && damageRoundsToZero);
            var receipt = new DamageReceipt(t, before - t.Hp, before > 0 && t.Hp == 0, blockBroken, props, source,
                (int)blockedDec, overkill);
            RecordPoweredHit(st, d, t.Id, props);
            receipts?.Add(receipt);
            if (!deferCallbacks)
            {
                DispatchTimelineDamage(st, d, receipt);
                FinalizeTimelineDeath(st, receipt);
            }
            return measure switch
            {
                DamageMeasure.TotalDamage => (int)blockedDec + receipt.HpLost,
                DamageMeasure.IncludingOverkill => (int)blockedDec + receipt.HpLost + overkill,
                DamageMeasure.Kills => receipt.Killed ? 1 : 0,
                DamageMeasure.ResultCount => 1,
                _ => 0
            };
        }
    }

    private static void DispatchTimelineDamage(TSimState st, TCreature? dealer, DamageReceipt receipt)
    {
        if (receipt.SkipCallbacks) return;
        var receiver = receipt.Receiver;
        if (receipt.BlockBroken) DispatchWireBlockBroken(st, receiver, dealer);
        DispatchOstyHpLost(st, receiver, receipt.HpLost);
        if (dealer != null && receipt.HpLost > 0 && receipt.Props.IsPoweredAttack())
            ApplyAttackPoison(st, dealer, receiver);
        if (dealer is { Entry: "OSTY", PetOwnerId: int pid } && st.FindP(pid) is { } summoner)
            foreach (var power in receiver.Powers)
                if (power.Entry == "SIC_EM_POWER" && power.ApplierId == summoner.Cid)
                    SummonOsty(st, summoner, power.Amt);
        if ((!receipt.Killed || receiver.Hp > 0) && dealer != null && receipt.Props.IsPoweredAttack())
            AfterPoweredHitOnImpaled(st, receiver, dealer.Id, receipt.Source);
        AfterTimelineDamageReceived(st, receiver, receipt.HpLost, receipt.Props);
    }

    private static void ApplyAttackPoison(TSimState st, TCreature dealer, TCreature receiver)
    {
        // Keep listener order even when a self-hit adds Poison or removes Artifact from the dealer.
        TPower? first = null;
        List<TPower>? rest = null;
        foreach (var power in dealer.Powers)
            if (power.Entry is "ENVENOM_POWER" or "CONCOCT_POWER")
            {
                if (first == null) first = power;
                else (rest ??= []).Add(power);
            }
        if (first == null) return;
        WireApplyPower(st, receiver.Id, "POISON_POWER", true, false, first.Amt, applier: dealer.Id);
        if (rest != null)
            foreach (var power in rest)
                WireApplyPower(st, receiver.Id, "POISON_POWER", true, false, power.Amt, applier: dealer.Id);
    }

    private static void DispatchOstyHpLost(TSimState st, TCreature pet, int hpLost)
    {
        if (hpLost <= 0 || pet is not { Entry: "OSTY", PetOwnerId: int pid } ||
            st.FindP(pid) is not { } player || st.FindC(player.Cid) is not { Hp: > 0 } owner)
            return;
        int stacks = owner.GetPowerAmt("NECRO_MASTERY_POWER");
        if (stacks <= 0) return;
        var receipts = new List<DamageReceipt>();
        foreach (var enemy in st.Creatures)
            if (enemy.Side == 2 && enemy.Hp > 0)
                TApplyDamageHit(st, owner.Id, enemy.Id, (decimal)hpLost * stacks,
                    ValuePropFlags.Unblockable | ValuePropFlags.Unpowered, receipts: receipts, deferCallbacks: true);
        DispatchDamageBatch(st, owner, receipts);
    }

    private static void DispatchDamageBatch(TSimState st, TCreature dealer, List<DamageReceipt> receipts)
    {
        // Complete this batch before the next group selects its targets.
        foreach (var receipt in receipts) DispatchTimelineDamage(st, dealer, receipt);
        foreach (var receipt in receipts) FinalizeTimelineDeath(st, receipt);
    }

    private static void FinalizeTimelineDeath(TSimState st, DamageReceipt receipt)
    {
        if (receipt.Killed && receipt.Receiver.Hp == 0)
            FinalizeTimelineDeath(st, receipt.Receiver, receipt.Source);
    }

    private static void FinalizeTimelineDeath(TSimState st, TCreature creature, TCard? source)
    {
        bool primary = creature.Side == 2 && !creature.HasPower("MINION_POWER");
        ReleaseImpaled(st, creature, source, onDeath: true);
        ReleaseShrinkFromDeadApplier(st, creature);
        if (creature.PetOwnerId != null)
            creature.Powers.RemoveAll(static power => power.Entry is not ("DIE_FOR_YOU_POWER" or "PAINFUL_STABS_POWER"));
        else
            creature.Powers.RemoveAll(static power => power.Entry is
                "VIGOR_POWER" or "AIM_POWER" or "QUIETUS_POWER" or "GIGANTIFICATION_POWER" or "SKITTISH_POWER" or
                "TUNE_POWER" or "FREE_CARD_POWER" or "DARK_EMBRACE_POWER" or "SPEEDSTER_POWER" or "CORROSIVE_WAVE_POWER" or
                "AUTOMATION_POWER" or "CACOPHONY_POWER" or "PANACHE_POWER" or "POISON_POWER" or "ACCELERANT_POWER" or
                "ENVENOM_POWER" or "CONCOCT_POWER" or "NOXIOUS_FUMES_POWER" or "SUCK_POWER" or "SHRINK_POWER");
        if (creature.Powers.Find(static power => power.Entry == "SWORD_SAGE_POWER") is { } swordSage)
            RemoveTimelinePower(st, creature, swordSage);
        if (primary && !st.Creatures.Any(c => c.Side == 2 && c.Hp > 0 && !c.HasPower("MINION_POWER")))
            foreach (var minion in st.Creatures.Where(c => c.Side == 2 && c.Hp > 0).ToArray())
            {
                if (minion.Hp <= 0) continue;
                minion.Hp = 0;
                ReleaseImpaled(st, minion, source, onDeath: true);
                ReleaseShrinkFromDeadApplier(st, minion);
                minion.Powers.RemoveAll(static power => power.Entry is not ("MINION_POWER" or "PAINFUL_STABS_POWER"));
            }
    }

    private static void ReleaseShrinkFromDeadApplier(TSimState st, TCreature creature)
    {
        if (creature.Pid.HasValue) return;
        foreach (var target in st.Creatures)
            target.Powers.RemoveAll(power => power.Entry == "SHRINK_POWER" && power.ApplierId == creature.Id);
    }

    private static void AfterTimelineDamageReceived(TSimState st, TCreature receiver, int hpLost, ValuePropFlags props)
    {
        if (hpLost <= 0) return;
        if (st.HistoryComplete && receiver.Pid is int owner && st.FindP(owner) is { } player)
        {
            player.UnblockedDamageHits++;
            player.LastUnblockedDamage = st.TurnStamp();
        }
        if (receiver.Hp <= 0) return;
        if (receiver.HasPower("SLIPPERY_POWER"))
            WireApplyPower(st, receiver.Id, "SLIPPERY_POWER", false, false, -1);
        if (receiver.Pid is int pid && st.FindP(pid) is { } p)
            for (int i = 0; i < p.Relics.Count; i++)
            {
                var relic = p.Relics[i];
                if (relic.IsMelted) continue;
                if (relic.Entry == "SELF_FORMING_CLAY" && st.IsInProgress)
                    WireApplyPower(st, receiver.Id, "SELF_FORMING_CLAY_POWER", false, false, 3);
                else if (relic.Entry == "LAVA_LAMP" && st.HasCombat && !props.HasFlag(ValuePropFlags.Unblockable))
                    p.Relics[i] = relic with { Counter = 1 };
                else if (relic.Entry == "BEATING_REMNANT" && st.IsInProgress)
                    p.Relics[i] = relic with { Counter = Math.Max(0, relic.Counter) + hpLost };
                else if (relic.Entry == "DEMON_TONGUE" && relic.Counter <= 0 && receiver.Side == st.Side)
                {
                    p.Relics[i] = relic with { Counter = 1 };
                    receiver.Hp = Math.Min(receiver.MaxHp, receiver.Hp + hpLost);
                }
            }
    }

    // Record the actual receiver before dispatch. Zero HP loss is eligible when not fully blocked.
    private static void RecordNonFullyBlockedTurn(TSimState st, TCreature receiver, bool fullyBlocked)
    {
        if (!st.IsInProgress || st.IsEnding || fullyBlocked || receiver.Pid is not int pid ||
            st.FindP(pid) is not { } owner || owner.LastNonFullyBlockedTurn == owner.TurnNumber) return;
        owner.EarlierNonFullyBlockedTurn = owner.LastNonFullyBlockedTurn;
        owner.LastNonFullyBlockedTurn = owner.TurnNumber;
    }

    private static int LoseTimelineHp(TSimState st, TCreature target, decimal amount, TCard? source,
        out bool damageRoundsToZero)
    {
        if (target.HasPower("INTANGIBLE_POWER")) amount = Math.Min(amount, 1m);
        if (target.HasPower("SLIPPERY_POWER")) amount = Math.Min(amount, 1m);
        if (target.Pid is int pid && st.FindP(pid) is { } owner)
            foreach (var relic in owner.Relics)
            {
                if (relic.IsMelted) continue;
                if (relic.Entry == "TUNGSTEN_ROD")
                    amount = Math.Max(0m, amount - 1m);
                else if (relic.Entry == "BEATING_REMNANT" && st.IsInProgress)
                    amount = Math.Min(amount, 20m - Math.Max(0, relic.Counter));
            }
        damageRoundsToZero = decimal.Truncate(amount) == 0m;
        if (source?.Entry != "BRIGHTEST_FLAME" && target.Powers.Find(p => p.Entry == "BUFFER_POWER") is { } buffer)
        {
            if (!damageRoundsToZero && (!st.IsInProgress || CanRunCombatEffect(st)))
                OracleModifyPowerAmount(st, target.Id, buffer.InstId, -1);
            damageRoundsToZero = true;
            return 0;
        }
        int hpLoss = (int)Math.Clamp(amount, 0m, StatCap);
        int lost = Math.Min(target.Hp, hpLoss);
        target.Hp -= lost;
        return hpLoss - lost;
    }

    private static void OracleModifyPowerAmount(TSimState st, int targetCid, int instId, int delta)
    {
        if (st.IsEnding) return;
        var c = st.FindC(targetCid);
        var p = c?.Powers.FirstOrDefault(x => x.InstId == instId);
        if (c == null || p == null) return;
        bool remove = ModifyPowerAmountAndCheckRemoval(p, delta);
        AfterTimelinePowerAmountChanged(st, c, p.Entry, delta);
        if (remove) RemoveTimelinePower(st, c, p);
    }

    private static bool ModifyPowerAmountAndCheckRemoval(TPower power, int delta)
    {
        power.Amt = Math.Clamp(power.Amt + delta, -StatCap, StatCap);
        if (power.Entry == "SHRINK_POWER") power.IsSingle = power.Amt < 0;
        return ShouldRemovePower(power.Amt, power.AllowNeg);
    }

    private static void AdjustBladeReplay(TPlayer player, int delta, bool checkOwner)
    {
        if (delta == 0) return;
        static void Adjust(List<TCard> pile, int ownerId, int amount, bool checkOwner)
        {
            foreach (var card in pile)
                if (card.Entry == "SOVEREIGN_BLADE" && (!checkOwner || card.OwnerId == ownerId))
                    card.BaseReplayCount += amount;
        }
        Adjust(player.Hand, player.Pid, delta, checkOwner);
        Adjust(player.Draw, player.Pid, delta, checkOwner);
        Adjust(player.Discard, player.Pid, delta, checkOwner);
        Adjust(player.Exhaust, player.Pid, delta, checkOwner);
        Adjust(player.Play, player.Pid, delta, checkOwner);
    }

    private static void AfterTimelinePowerAmountChanged(TSimState st, TCreature owner, string entry, int delta)
    {
        if (entry == "SWORD_SAGE_POWER" && owner.Pid is int pid && st.FindP(pid) is { } player)
            AdjustBladeReplay(player, delta, checkOwner: true);
    }

    private static void RemoveTimelinePower(TSimState st, TCreature owner, TPower power)
    {
        owner.Powers.Remove(power);
        if (power.Entry == "SWORD_SAGE_POWER" && owner.Pid is int pid && st.FindP(pid) is { } player)
            AdjustBladeReplay(player, -power.Amt, checkOwner: false);
    }

    private static void OracleTickDownDuration(TSimState st, int targetCid, int instId)
    {
        var c = st.FindC(targetCid);
        var p = c?.Powers.FirstOrDefault(x => x.InstId == instId);
        if (p == null) return;
        if (p.SkipNextDurationTick)
            p.SkipNextDurationTick = false;
        else
            OracleModifyPowerAmount(st, targetCid, instId, -1);
    }

    private static void OracleTriggerOrbPassiveWithFocus(TSimState st, TPlayer pl, TOrb orb)
    {
        // OrbQueue calls OrbModel.TriggerPassive directly, not the guarded OrbCmd.Passive.
        if (!st.IsInProgress || st.IsEnding) return;
        int count = 1;
        if (pl.Orbs.Count != 0 && ReferenceEquals(pl.Orbs[0], orb))
            foreach (var relic in pl.Relics)
                if (!relic.IsMelted && relic.Entry == "GOLD_PLATED_CABLES") count++;
        for (int i = 0; i < count; i++) OracleApplyOrbPassive(st, pl, orb);
    }

    private static void OracleApplyOrbPassive(TSimState st, TPlayer pl, TOrb orb, int? explicitTarget = null)
    {
        var pCreature = st.FindC(pl.Cid);
        decimal effectivePassive = orb.Kind == "plasma" ? orb.BasePassive : ModifyOrbValue(st, pl, orb.Kind, orb.BasePassive);
        switch (orb.Kind)
        {
            case "lightning":
            {
                var target = explicitTarget is int selected ? st.FindC(selected) : RandomLivingEnemy(st);
                if (target is { Hp: > 0 })
                    TApplyDamageHit(st, pl.Cid, target.Id, effectivePassive, UnpoweredDamage);
                break;
            }
            case "frost":
            {
                WireGainBlock(st, pl.Cid, effectivePassive, ValuePropFlags.Unpowered);
                if (pCreature != null && pCreature.HasPower("HIBERNATE_POWER"))
                {
                    foreach (var other in st.Players)
                    {
                        if (other.Pid != pl.Pid)
                            WireGainBlock(st, other.Cid, effectivePassive, ValuePropFlags.Unpowered);
                    }
                }
                break;
            }
            case "dark":
                orb.BaseEvoke += effectivePassive;
                break;
            case "plasma":
                GainEnergy(st, pl, orb.BasePassive);
                break;
            case "glass":
            {
                if (effectivePassive <= 0) break;
                orb.BasePassive = Math.Max(0m, orb.BasePassive - 1m);
                foreach (var en in st.Creatures)
                    if (en.Side == 2 && en.Hp > 0)
                        TApplyDamageHit(st, pl.Cid, en.Id, effectivePassive, ValuePropFlags.Unpowered);
                break;
            }
        }
    }

    private static void RunSideTurnStartLifecycle(TSimState st, int side)
    {
        if (!st.IsInProgress) return;
        var participants = st.Creatures.Where(c => c.Side == side && c.Hp > 0).Select(c => c.Id).ToHashSet();
        bool runPoisonHooks = CanRunCombatEffect(st);
        var effects = new List<Action>();
        foreach (var c in st.Creatures)
        {
            foreach (var pw in c.Powers)
            {
                if (runPoisonHooks && pw.Entry == "POISON_POWER" && participants.Contains(c.Id))
                    effects.Add(() => RunPoisonTurnStart(st, c, pw));
                else if (runPoisonHooks && pw.Entry == "NOXIOUS_FUMES_POWER" && participants.Contains(c.Id))
                    effects.Add(() =>
                    {
                        if (c.Powers.Contains(pw)) ApplyPoisonToHittableEnemies(st, c, pw.Amt);
                    });
                else if (pw.Entry == "BLUR_POWER" && participants.Contains(c.Id))
                {
                    int cid = c.Id, instId = pw.InstId;
                    effects.Add(() => OracleModifyPowerAmount(st, cid, instId, -1));
                }
                else if (pw.Entry == "PLATING_POWER" && participants.Contains(c.Id))
                {
                    bool skipPlayerTurn1 = c.Pid.HasValue && (st.FindP(c.Pid.Value)?.TurnNumber == 1);
                    bool skipEnemyRound1 = c.Side == 2 && st.RoundNumber == 1;
                    if (!skipPlayerTurn1 && !skipEnemyRound1)
                    {
                        int cid = c.Id; int instId = pw.InstId;
                        int decr = c.Side == 2 ? -Math.Max(1, st.Players.Count) : -1;
                        effects.Add(() => OracleModifyPowerAmount(st, cid, instId, decr));
                    }
                }
                else if (pw.Entry == "CLARITY_POWER" && participants.Contains(c.Id))
                {
                    int cid = c.Id, instId = pw.InstId;
                    effects.Add(() => OracleModifyPowerAmount(st, cid, instId, -1));
                }
                else if (pw.Entry == "SHADOW_STEP_POWER" && participants.Contains(c.Id))
                {
                    effects.Add(() =>
                    {
                        if (!c.Powers.Contains(pw)) return;
                        WireApplyPower(st, c.Id, "DOUBLE_DAMAGE_POWER", false, false, pw.Amt, applier: c.Id);
                        c.Powers.Remove(pw);
                    });
                }
                else if (pw.Entry == "FURNACE_POWER" && participants.Contains(c.Id) &&
                         c.Pid is int forgerId && st.FindP(forgerId) is { } forger)
                {
                    effects.Add(() => { if (c.Powers.Contains(pw)) Forge(st, forger, pw.Amt); });
                }
            }
            if (!participants.Contains(c.Id) || c.Pid is not int pid || st.FindP(pid) is not { } owner) continue;
            for (int i = 0; i < owner.Relics.Count; i++)
            {
                var relic = owner.Relics[i];
                if (relic.IsMelted) continue;
                if (relic.Entry == "LETTER_OPENER")
                {
                    if (owner.TurnNumber != 1)
                    {
                        int relicIndex = i;
                        effects.Add(() =>
                        {
                            if (c.Hp > 0)
                                owner.Relics[relicIndex] = owner.Relics[relicIndex] with { Counter = 0 };
                        });
                    }
                    continue;
                }
                if (relic.Entry == "PHYLACTERY_UNBOUND")
                {
                    effects.Add(() => SummonOsty(st, owner, 2m));
                    continue;
                }
                if (relic.Entry == "SAI")
                {
                    effects.Add(() => WireGainBlock(st, owner.Cid, 7m, ValuePropFlags.Unpowered));
                    continue;
                }
                if (owner.TurnNumber > 1) continue;
                switch (relic.Entry)
                {
                    case "FENCING_MANUAL":
                        effects.Add(() => { if (c.Hp > 0) Forge(st, owner, 10m); });
                        break;
                    case "AKABEKO":
                        effects.Add(() => WireApplyPower(st, owner.Cid, "VIGOR_POWER", false, false, 8m, applier: owner.Cid));
                        break;
                    case "LANTERN":
                        effects.Add(() => GainEnergy(st, owner, 1m));
                        break;
                    case "RUNIC_CAPACITOR":
                        effects.Add(() => { if (CanRunCombatEffect(st)) owner.OrbCapacity = Math.Min(10, owner.OrbCapacity + 3); });
                        break;
                    case "INFUSED_CORE":
                        effects.Add(() => { for (int i = 0; i < 3; i++) ChannelOrb(st, owner, "lightning"); });
                        break;
                    case "DIAMOND_DIADEM":
                        effects.Add(() =>
                        {
                            WireGainBlock(st, owner.Cid, 20m, ValuePropFlags.Unpowered);
                            WireApplyPower(st, owner.Cid, "BLUR_POWER", false, false, 1, applier: owner.Cid);
                        });
                        break;
                }
            }
        }
        foreach (var act in effects) act();
        if (side == 1)
        {
            foreach (var p in st.Players)
            {
                foreach (var orb in p.Orbs.Where(o => o.Kind == "plasma").ToList())
                    OracleTriggerOrbPassiveWithFocus(st, p, orb);
            }
        }
        TCheckWin(st);
    }

    private static void RunSideTurnEndLifecycle(TSimState st, int side)
    {
        if (!st.IsInProgress) return;
        var participants = st.Creatures.Where(c => c.Side == side && c.Hp > 0 && (side != 1 || c.Pid.HasValue)).ToArray();
        if (side == 1)
            foreach (var owner in participants)
                if (owner.Pid is int pid && st.FindP(pid) is { } player)
                    CaptureWireTurnEndRelics(player, owner);
        foreach (var creature in participants)
        {
            int plating = creature.GetPowerAmt("PLATING_POWER");
            if (plating > 0)
                WireGainBlock(st, creature.Id, plating, ValuePropFlags.Unpowered);
        }
        if (side == 2 && !st.IsEnding)
            foreach (var enemy in participants)
            {
                int doom = enemy.GetPowerAmt("DOOM_POWER");
                if (doom <= 0 || enemy.Hp > doom) continue;
                enemy.Hp = 0;
                FinalizeTimelineDeath(st, enemy, null);
                enemy.Powers.RemoveAll(static power => power.Entry != "PAINFUL_STABS_POWER");
            }
        if (side == 1)
        {
            foreach (var owner in participants)
                if (owner.Pid is int pid && st.FindP(pid) is { } player)
                    RunWireTurnEndRelics(st, player, owner, after: false);
            TCheckWin(st);
            if (!st.IsInProgress) return;
            foreach (var p in st.Players)
            {
                foreach (var orb in p.Orbs.Where(o => o.Kind != "plasma").ToList())
                    OracleTriggerOrbPassiveWithFocus(st, p, orb);
                ResolveWireEndInHand(st, p);
            }
        }
        TCheckWin(st);
        if (!st.IsInProgress) return;
        if (side == 1)
        {
            // Complete BeforeFlush for all players before flushing any hand.
            foreach (var player in st.Players)
            {
                if (st.FindC(player.Cid) is not { Hp: > 0 }) continue;
                foreach (var card in player.Hand)
                    if (card.OwnerId == player.Pid && card.Enchantment == CardEnchantmentKind.SlumberingEssence)
                        card.AddEnergyCost(-1, CostExpiry.Played);
            }
        }
        foreach (var player in st.Players)
        {
            if (side == 1) FlushWireHand(st, player);
            foreach (var card in player.Hand) card.CleanupCosts(CostExpiry.Turn);
            foreach (var card in player.Draw) card.CleanupCosts(CostExpiry.Turn);
            foreach (var card in player.Discard) card.CleanupCosts(CostExpiry.Turn);
            foreach (var card in player.Exhaust) card.CleanupCosts(CostExpiry.Turn);
            foreach (var card in player.Play) card.CleanupCosts(CostExpiry.Turn);
        }
        var afterParticipants = st.Creatures.Where(c => c.Side == side && c.Hp > 0).Select(c => c.Id).ToHashSet();
        var afterEffects = new List<Action>();
        foreach (var c in st.Creatures)
        {
            foreach (var pw in c.Powers)
            {
                if ((pw.Entry == "VULNERABLE_POWER" || pw.Entry == "WEAK_POWER" || pw.Entry == "FRAIL_POWER") && side == 2)
                {
                    int cid = c.Id; int instId = pw.InstId;
                    afterEffects.Add(() => OracleTickDownDuration(st, cid, instId));
                }
                else if (pw.Entry == "PANACHE_POWER" && afterParticipants.Contains(c.Id))
                    afterEffects.Add(() =>
                    {
                        if (pw.PlaysUntilTrigger.HasValue && c.Powers.Contains(pw))
                            pw.PlaysUntilTrigger = PanachePlayCount;
                    });
                else if (pw.Entry == "INTANGIBLE_POWER" && side == 2)
                {
                    int cid = c.Id; int instId = pw.InstId;
                    afterEffects.Add(() => OracleModifyPowerAmount(st, cid, instId, -1));
                }
                else if ((pw.Entry is "CONQUEROR_POWER" or "DOUBLE_DAMAGE_POWER" ||
                          pw.Entry == "SHRINK_POWER" && pw.Amt > 0) && afterParticipants.Contains(c.Id))
                {
                    int cid = c.Id; int instId = pw.InstId;
                    afterEffects.Add(() => OracleModifyPowerAmount(st, cid, instId, -1));
                }
                else if (pw.Entry == "RITUAL_POWER" && afterParticipants.Contains(c.Id))
                {
                    int cid = c.Id; int instId = pw.InstId; int amt = pw.Amt;
                    if (pw.SkipNextDurationTick)
                        afterEffects.Add(() =>
                        {
                            var cr = st.FindC(cid);
                            var rp = cr?.Powers.FirstOrDefault(x => x.InstId == instId);
                            if (rp != null) rp.SkipNextDurationTick = false;
                        });
                    else if (amt > 0)
                        afterEffects.Add(() => WireApplyPower(st, cid, "STRENGTH_POWER", false, true, amt));
                }
                else if (pw.Entry == "DARK_EMBRACE_POWER" && side == 1 && afterParticipants.Contains(c.Id) &&
                    c.Pid is int embracePid && st.FindP(embracePid) is { } embraceOwner && embraceOwner.Cid == c.Id)
                    afterEffects.Add(() =>
                    {
                        if (pw.DarkEmbraceEtherealCount == 0 || st.FindC(c.Id) is not { Hp: > 0 } liveOwner ||
                            !liveOwner.Powers.Contains(pw)) return;
                        WireDrawCards(st, embraceOwner, (decimal)pw.Amt * pw.DarkEmbraceEtherealCount);
                        pw.DarkEmbraceEtherealCount = 0;
                    });
                else if ((pw.Entry is "NO_ENERGY_GAIN_POWER" or "NO_DRAW_POWER" or "REBOUND_POWER" or "SIC_EM_POWER" or
                    "CORROSIVE_WAVE_POWER" or "DUPLICATION_POWER" or "BURST_POWER" or "ONE_TWO_PUNCH_POWER" or
                    "KI_VERSE_POWER")
                    && afterParticipants.Contains(c.Id))
                    afterEffects.Add(() => c.Powers.Remove(pw));
                else if (pw.Entry == "CONCOCT_POWER" && c.Side != side)
                    afterEffects.Add(() => c.Powers.Remove(pw));
                else if (pw.Entry == "SKITTISH_POWER" && side != c.Side && pw.SkittishTriggered)
                    afterEffects.Add(() => pw.SkittishTriggered = false);
                else if ((pw.Entry == "DISLIKE_YOU_POWER" && side == 1) ||
                    (pw.Entry == "QUIETUS_POWER" && participants.Contains(c)))
                    afterEffects.Add(() => c.Powers.Remove(pw));
                else if (Tier2OracleData.TemporaryPowerLinks.TryGetValue(pw.Entry, out var link) &&
                    (link.Stat == "THORNS_POWER" ? c.Side != side : afterParticipants.Contains(c.Id)))
                {
                    afterEffects.Add(() =>
                    {
                        if (!c.Powers.Remove(pw)) return;
                        bool thorns = link.Stat == "THORNS_POWER";
                        if (!thorns || c.HasPower(link.Stat))
                            WireApplyPower(st, c.Id, link.Stat, false, !thorns, -link.Sign * pw.Amt);
                    });
                }
                else if (pw.Entry == "RETAIN_HAND_POWER" && side == 1 && c.Pid.HasValue)
                {
                    int cid = c.Id, instId = pw.InstId;
                    afterEffects.Add(() => OracleModifyPowerAmount(st, cid, instId, -1));
                }
                else if (pw.Entry == "TUNE_POWER" && side == 1 &&
                    c.Pid is int tunePid && st.FindP(tunePid) is { } tuneOwner)
                    afterEffects.Add(() =>
                    {
                        if (PlayedKiThisTurn(st, tuneOwner))
                            WireApplyPower(st, c.Id, "FREE_CARD_POWER", false, false, pw.Amt, applier: c.Id);
                    });
            }
            if (side == 1 && c.Pid is int pid && afterParticipants.Contains(c.Id) &&
                st.FindP(pid) is { } owner && owner.Cid == c.Id)
                afterEffects.Add(() => RunWireTurnEndRelics(st, owner, c, after: true));
        }
        foreach (var act in afterEffects) act();
        TCheckWin(st);
    }

    private static bool HasLivingPrimaryEnemy(TSimState st) =>
        st.Creatures.Exists(static c => c.Side == 2 && c.Hp > 0 &&
            !c.Powers.Exists(static p => p.Entry == "MINION_POWER"));

    private static void TCheckWin(TSimState st)
    {
        if (!st.IsInProgress) return;
        if (st.Players.All(p => (st.FindC(p.Cid)?.Hp ?? 0) <= 0))
        {
            st.IsInProgress = false; st.IsEnding = true; return;
        }
        if (!HasLivingPrimaryEnemy(st))
        {
            st.IsInProgress = false; st.IsEnding = true;
            foreach (var player in st.Players)
                if (st.FindC(player.Cid) is { Hp: 0 } dead) Heal(st, dead.Id, 1m);
            foreach (var player in st.Players)
            {
                ResetWireTurnRelics(player);
                ResetWireCombatRelics(player, afterCombat: true);
            }
            foreach (var player in st.Players)
                if (st.FindC(player.Cid) is { Hp: > 0 } owner && owner.Hp <= owner.MaxHp / 2 &&
                    player.HasRelic("MEAT_ON_THE_BONE")) Heal(st, owner.Id, 12m);
            foreach (var player in st.Players)
                if (st.FindC(player.Cid) is { Hp: > 0 } owner)
                    foreach (var relic in player.Relics)
                        if (!relic.IsMelted)
                        {
                            if (relic.Entry == "BURNING_BLOOD") Heal(st, owner.Id, 6m);
                            else if (relic.Entry == "BLACK_BLOOD") Heal(st, owner.Id, 12m);
                        }
        }
    }

    private static void TStep(TSimState st, string tok)
    {
        void PlayCard(int pid, int cid, int? tid)
        {
            st.NextActionId++;
            TryPlayCombatCard(st, pid, cid, tid);
        }

        void UseFirePot()
        {
            st.NextActionId++;
            if (UseWirePotion(st, st.FindP(1), 0, EnemyCreatureId) is string error)
                throw new InvalidOperationException(error);
        }

        switch (tok)
        {
            case "P1_BASH": PlayCard(1, 1001, 200); break;
            case "P1_STRIKE": PlayCard(1, 1002, 200); break;
            case "P1_TWIN": PlayCard(1, 1003, 200); break;
            case "P1_FPOT": UseFirePot(); break;
            case "P2_DEF": PlayCard(2, 2001, null); break;
            case "P2_STRIKEP": PlayCard(2, 2002, 200); break;
            case "P2_UPPER": PlayCard(2, 2003, 200); break;
            case "END_ROUND": RunRound(st, RunTier1Monster); break;
        }
        st.NextChecksumId++;
    }

    private static string EvalTimelineSeek(string[] f)
    {
        ulong seed = ulong.Parse(f[1], CultureInfo.InvariantCulture);
        int enemyHp = Math.Max(1, int.Parse(f[2], CultureInfo.InvariantCulture));
        int stride = Math.Max(1, int.Parse(f[3], CultureInfo.InvariantCulture));
        var acts = string.IsNullOrWhiteSpace(f.Length > 4 ? f[4] : "")
            ? new List<string>()
            : f[4].Split(';').Select(s => s.Trim()).Where(s => s.Length > 0).ToList();

        var init = new TSimState { Rng = new RngOracle(seed) };
        init.Creatures.Add(new TCreature { Id = 101, Entry = "IRONCLAD", Side = 1, Pid = 1, Hp = 80, MaxHp = 80 });
        init.Creatures.Add(new TCreature { Id = 102, Entry = "SILENT", Side = 1, Pid = 2, Hp = 70, MaxHp = 70 });
        init.Creatures.Add(new TCreature { Id = 200, Entry = "COOP_GUARDIAN", Side = 2, Hp = enemyHp, MaxHp = enemyHp, MoveId = "SLAM" });
        init.Players.Add(new TPlayer
        {
            Pid = 1, Cid = 101, Energy = 5, BaseMaxEnergy = 3, TurnNumber = 1, Potions = new List<string?> { "FIRE_POTION" },
            Hand = new()
            {
                new TCard { InstId = 1001, Entry = "BASH", Cost = 2 },
                new TCard { InstId = 1002, Entry = "STRIKE_IRONCLAD", Cost = 1 },
                new TCard { InstId = 1003, Entry = "TWIN_STRIKE", Cost = 1 }
            }
        });
        init.Players.Add(new TPlayer
        {
            Pid = 2, Cid = 102, Energy = 5, BaseMaxEnergy = 3, TurnNumber = 1, Potions = new List<string?>(),
            Hand = new()
            {
                new TCard { InstId = 2001, Entry = "DEFEND_IRONCLAD", Cost = 1, OwnerId = 2 },
                new TCard { InstId = 2002, Entry = "STRIKE_IRONCLAD", Cost = 1, UpgradeLevel = 1, OwnerId = 2 },
                new TCard { InstId = 2003, Entry = "UPPERCUT", Cost = 2, OwnerId = 2 }
            }
        });

        var kfs = new List<(int idx, TSimState state, ulong cs)> { (0, init.Clone(), ComputeTimelineChecksum(init)) };
        var cur = init.Clone();
        for (int i = 0; i < acts.Count; i++)
        {
            TStep(cur, acts[i]);
            int stepIdx = i + 1;
            if (stepIdx % stride == 0) kfs.Add((stepIdx, cur.Clone(), ComputeTimelineChecksum(cur)));
        }

        TSimState Seek(int target)
        {
            var kf = kfs.Last(k => k.idx <= target);
            var s = kf.state.Clone();
            for (int i = kf.idx; i < Math.Min(target, acts.Count); i++) TStep(s, acts[i]);
            return s;
        }

        int mid = acts.Count / 2;
        var fullMid = init.Clone();
        for (int i = 0; i < mid; i++) TStep(fullMid, acts[i]);
        ulong fullCsum = ComputeTimelineChecksum(cur);
        bool m0 = ComputeTimelineChecksum(Seek(0)) == ComputeTimelineChecksum(init);
        bool mm = ComputeTimelineChecksum(Seek(mid)) == ComputeTimelineChecksum(fullMid);
        bool mf = ComputeTimelineChecksum(Seek(acts.Count)) == fullCsum;

        int eHp = cur.FindC(200)!.Hp;
        int p1Hp = cur.FindC(101)!.Hp;
        int p2Hp = cur.FindC(102)!.Hp;
        int p1E = cur.FindP(1)!.Energy;
        int p2E = cur.FindP(2)!.Energy;
        return $"{eHp},{p1Hp},{p2Hp},{p1E},{p2E}|{fullCsum}|{(m0 ? 1 : 0)},{(mm ? 1 : 0)},{(mf ? 1 : 0)}";
    }

    // ========================================================================
    // 12. TRACE_JSON (Versioned External Trace Wire Protocol Interop)
    // ========================================================================
    private sealed class WireModelId
    {
        [JsonPropertyName("category")] public string Category { get; set; } = "";
        [JsonPropertyName("entry")] public string Entry { get; set; } = "";
    }

    private sealed class WirePower
    {
        [JsonPropertyName("instanceId")] public int InstanceId { get; set; }
        [JsonPropertyName("modelEntry")] public string ModelEntry { get; set; } = "";
        [JsonPropertyName("applierId")] public int? ApplierId { get; set; }
        [JsonPropertyName("targetId"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public int? TargetId { get; set; }
        [JsonPropertyName("powerType")] public string PowerType { get; set; } = "buff";
        [JsonPropertyName("stackType")] public string StackType { get; set; } = "counter";
        [JsonPropertyName("allowNegative")] public bool AllowNegative { get; set; }
        [JsonPropertyName("amount")] public int Amount { get; set; }
        [JsonPropertyName("impaled"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public JsonElement Impaled { get; set; }
        [JsonPropertyName("yahTriggered"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool YahTriggered { get; set; }
        [JsonPropertyName("skittishTriggered"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool SkittishTriggered { get; set; }
        [JsonPropertyName("lullabyTriggered"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool LullabyTriggered { get; set; }
        private uint darkEmbraceEtherealCount;
        [JsonPropertyName("darkEmbraceEtherealCount"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public uint DarkEmbraceEtherealCount
        {
            get => ModelEntry == "DARK_EMBRACE_POWER" ? darkEmbraceEtherealCount : 0;
            set => darkEmbraceEtherealCount = value;
        }
        private uint? drawsUntilTrigger;
        [JsonPropertyName("drawsUntilTrigger"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public uint? DrawsUntilTrigger
        {
            get => ModelEntry is "AUTOMATION_POWER" or "CACOPHONY_POWER" ? drawsUntilTrigger : null;
            set => drawsUntilTrigger = value;
        }
        private uint? playsUntilTrigger;
        [JsonPropertyName("playsUntilTrigger"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public uint? PlaysUntilTrigger
        {
            get => ModelEntry == "PANACHE_POWER" ? playsUntilTrigger : null;
            set => playsUntilTrigger = value;
        }
    }

    private sealed class WireLocalCost
    {
        [JsonPropertyName("amount")] public int Amount { get; set; }
        [JsonPropertyName("type")] public string Kind { get; set; } = "none";
        [JsonPropertyName("endOfTurn")] public bool EndOfTurn { get; set; }
        [JsonPropertyName("whenPlayed")] public bool WhenPlayed { get; set; }
        [JsonPropertyName("reduceOnly")] public bool ReduceOnly { get; set; }
    }

    private sealed class WireStarCost
    {
        [JsonPropertyName("cost")] public int Cost { get; set; }
        [JsonPropertyName("endOfTurn")] public bool EndOfTurn { get; set; }
        [JsonPropertyName("whenPlayed")] public bool WhenPlayed { get; set; }
    }

    private sealed class WireEnchantment
    {
        [JsonPropertyName("modelEntry")] public string ModelEntry { get; set; } = "";
        [JsonPropertyName("amount"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public int Amount { get; set; }
        [JsonPropertyName("disabled"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool Disabled { get; set; }
        [JsonPropertyName("momentumDamage"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public int MomentumDamage { get; set; }
    }

    private sealed class WireCard
    {
        [JsonPropertyName("instanceId")] public int InstanceId { get; set; }
        [JsonPropertyName("modelEntry")] public string ModelEntry { get; set; } = "";
        [JsonPropertyName("ownerId")] public int OwnerId { get; set; } = 1;
        [JsonPropertyName("deckVersionId"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public JsonElement DeckVersionId { get; set; }
        [JsonPropertyName("cardType")] public string CardType { get; set; } = "attack";
        [JsonPropertyName("rarity")] public string Rarity { get; set; } = "common";
        [JsonPropertyName("targetType")] public string TargetType { get; set; } = "anyEnemy";
        [JsonPropertyName("baseCost")] public int BaseCost { get; set; } = 1;
        [JsonPropertyName("costsX")] public bool CostsX { get; set; }
        [JsonPropertyName("canonicalCost"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public int? CanonicalCost { get; set; }
        [JsonPropertyName("energyCostModifiers"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public List<WireLocalCost>? EnergyCostModifiers { get; set; }
        [JsonPropertyName("temporaryStarCosts"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public List<WireStarCost>? TemporaryStarCosts { get; set; }
        [JsonPropertyName("starCost")] public int StarCost { get; set; }
        [JsonPropertyName("starCostX")]
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool StarCostX { get; set; }
        [JsonPropertyName("upgradeLevel")] public int UpgradeLevel { get; set; }
        [JsonPropertyName("baseReplayCount"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public int BaseReplayCount { get; set; }
        [JsonPropertyName("extraReplayThisTurn"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public int ExtraReplayThisTurn { get; set; }
        [JsonPropertyName("replayEnchantment"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public WireEnchantment? ReplayEnchantment { get; set; }
        [JsonPropertyName("enchantment"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public WireEnchantment? Enchantment { get; set; }
        [JsonPropertyName("florescenceExhausted"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public uint? FlorescenceExhausted { get; set; }
        [JsonPropertyName("baseDamage")] public int BaseDamage { get; set; }
        [JsonPropertyName("baseBlock")] public int BaseBlock { get; set; }
        [JsonPropertyName("gainsBlock")] public bool GainsBlock { get; set; }
        [JsonPropertyName("singleTurnSly"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool SingleTurnSly { get; set; }
        [JsonPropertyName("keywords")] public List<string> Keywords { get; set; } = [];
        [JsonPropertyName("tags")] public List<string> Tags { get; set; } = [];
    }

    private sealed class WireRelic
    {
        [JsonPropertyName("modelEntry")] public string ModelEntry { get; set; } = "";
        [JsonPropertyName("rarity")] public string Rarity { get; set; } = "common";
        [JsonPropertyName("isMelted")]
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool IsMelted { get; set; }
        [JsonPropertyName("counter")]
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? Counter { get; set; }
        [JsonPropertyName("treasureRoomsEntered"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public int TreasureRoomsEntered { get; set; }
        private uint jossPaperEtherealCount;
        [JsonPropertyName("jossPaperEtherealCount"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public uint JossPaperEtherealCount
        {
            get => ModelEntry == "JOSS_PAPER" ? jossPaperEtherealCount : 0;
            set => jossPaperEtherealCount = value;
        }
        private uint pocketwatchPlayedLastTurn;
        [JsonPropertyName("pocketwatchPlayedLastTurn"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public uint PocketwatchPlayedLastTurn
        {
            get => ModelEntry == "POCKETWATCH" ? pocketwatchPlayedLastTurn : 0;
            set => pocketwatchPlayedLastTurn = value;
        }
        private int? attackToDoubleCardId;
        [JsonPropertyName("attackToDoubleCardId"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public int? AttackToDoubleCardId
        {
            get => ModelEntry == "PEN_NIB" ? attackToDoubleCardId : null;
            set => attackToDoubleCardId = value;
        }
    }

    private sealed class WirePotion
    {
        [JsonPropertyName("modelEntry")] public string? ModelEntry { get; set; }
    }

    private sealed class WireCreature
    {
        [JsonPropertyName("id")] public int Id { get; set; }
        [JsonPropertyName("modelEntry")] public string ModelEntry { get; set; } = "";
        [JsonPropertyName("modelCategory")] public string ModelCategory { get; set; } = "MONSTER";
        [JsonPropertyName("side")] public string Side { get; set; } = "enemy";
        [JsonPropertyName("playerId")] public int? PlayerId { get; set; }
        [JsonPropertyName("petOwnerId")] public int? PetOwnerId { get; set; }
        [JsonPropertyName("currentHp")] public int CurrentHp { get; set; }
        [JsonPropertyName("maxHp")] public int MaxHp { get; set; }
        [JsonPropertyName("block")] public int Block { get; set; }
        [JsonPropertyName("powers")] public List<WirePower> Powers { get; set; } = new();
        [JsonPropertyName("monsterMoveId")] public string? MonsterMoveId { get; set; }
        [JsonPropertyName("monsterStateLog")] public List<string> MonsterStateLog { get; set; } = new();
        [JsonPropertyName("monsterNextMoveId"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? MonsterNextMoveId { get; set; }
        [JsonPropertyName("monsterStunFollowUp"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? MonsterStunFollowUp { get; set; }
        [JsonPropertyName("monsterEscalation"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public int? MonsterEscalation { get; set; }
    }

    private sealed class WireArrowSlot
    {
        [JsonPropertyName("status")] public string Status { get; set; } = "retrieved";
        [JsonPropertyName("destroyAfterImpaled")] public bool DestroyAfterImpaled { get; set; }
    }

    private sealed class WirePlayer
    {
        [JsonPropertyName("playerId")] public int PlayerId { get; set; }
        [JsonPropertyName("creatureId")] public int CreatureId { get; set; }
        [JsonPropertyName("characterEntry")] public string CharacterEntry { get; set; } = "IRONCLAD";
        [JsonPropertyName("energy")] public int Energy { get; set; } = 3;
        [JsonPropertyName("baseMaxEnergy")] public int BaseMaxEnergy { get; set; } = 3;
        [JsonPropertyName("stars")] public int Stars { get; set; }
        [JsonPropertyName("turnNumber")] public int TurnNumber { get; set; } = 1;
        [JsonPropertyName("hand")] public List<WireCard> Hand { get; set; } = new();
        [JsonPropertyName("draw")] public List<WireCard> Draw { get; set; } = new();
        [JsonPropertyName("discard")] public List<WireCard> Discard { get; set; } = new();
        [JsonPropertyName("exhaust")] public List<WireCard> Exhaust { get; set; } = new();
        [JsonPropertyName("deck"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public List<WireCard>? Deck { get; set; }
        [JsonPropertyName("relics")] public List<WireRelic> Relics { get; set; } = new();
        [JsonPropertyName("potions")] public List<WirePotion> Potions { get; set; } = new();
        [JsonPropertyName("arrows")] public List<WireArrowSlot> Arrows { get; set; } = [];
    }

    private sealed class WireRng
    {
        [JsonPropertyName("counter")] public int Counter { get; set; }
        [JsonPropertyName("s0")] public string S0 { get; set; } = "";
        [JsonPropertyName("s1")] public string S1 { get; set; } = "";
        [JsonPropertyName("s2")] public string S2 { get; set; } = "";
        [JsonPropertyName("s3")] public string S3 { get; set; } = "";
        [JsonPropertyName("seed")] public string? Seed { get; set; }
    }

    private sealed class WireCombatSnapshot
    {
        [JsonPropertyName("combatId")] public int CombatId { get; set; } = 1;
        [JsonPropertyName("roundNumber")] public int RoundNumber { get; set; } = 1;
        [JsonPropertyName("currentSide")] public string CurrentSide { get; set; } = "player";
        [JsonPropertyName("historyStartsAtCombatStart"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
        public bool HistoryStartsAtCombatStart { get; set; }
        [JsonPropertyName("isInProgress")] public bool IsInProgress { get; set; } = true;
        [JsonPropertyName("isEnding")] public bool IsEnding { get; set; }
        [JsonPropertyName("nextInstanceId")] public int NextInstanceId { get; set; } = 1000;
        [JsonPropertyName("ascensionLevel")] public int? AscensionLevel { get; set; }
        [JsonPropertyName("rng")] public WireRng Rng { get; set; } = new();
        [JsonPropertyName("combatEnergyCostsRng"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public WireRng? CombatEnergyCostsRng { get; set; }
        [JsonPropertyName("combatCardSelectionRng"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public WireRng? CombatCardSelectionRng { get; set; }
        [JsonPropertyName("allies")] public List<WireCreature> Allies { get; set; } = new();
        [JsonPropertyName("enemies")] public List<WireCreature> Enemies { get; set; } = new();
        private List<WireCreature>? escapedCreatures;
        [JsonPropertyName("escapedCreatures"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public List<WireCreature>? EscapedCreatures
        {
            get => escapedCreatures is { Count: > 0 } ? escapedCreatures : null;
            set => escapedCreatures = value;
        }
        [JsonPropertyName("players")] public List<WirePlayer> Players { get; set; } = new();
    }

    private sealed class WireRunSnapshot
    {
        [JsonPropertyName("runSeed")] public string RunSeed { get; set; } = "0";
        [JsonPropertyName("currentActIndex")] public int CurrentActIndex { get; set; }
        [JsonPropertyName("ascensionLevel")] public int AscensionLevel { get; set; }
        [JsonPropertyName("gold")] public int Gold { get; set; } = 99;
        [JsonPropertyName("totalFloors")] public int TotalFloors { get; set; }
        [JsonPropertyName("currentRoom")] public string CurrentRoom { get; set; } = "unassigned";
    }

    private sealed class WireInitialState
    {
        [JsonPropertyName("run")] public WireRunSnapshot Run { get; set; } = new();
        [JsonPropertyName("combat")] public WireCombatSnapshot? Combat { get; set; }
        [JsonPropertyName("playerIds")] public List<int> PlayerIds { get; set; } = new() { 1 };
        [JsonPropertyName("nextActionId")] public int NextActionId { get; set; }
        [JsonPropertyName("nextHookId")] public int NextHookId { get; set; }
        [JsonPropertyName("nextChecksumId")] public int NextChecksumId { get; set; }
        [JsonPropertyName("isInCombat")] public bool IsInCombat { get; set; } = true;
        [JsonPropertyName("canceledCount")] public int CanceledCount { get; set; }
    }

    private sealed class WireChoiceResult
    {
        [JsonPropertyName("type")] public string Type { get; set; } = "skipped";
        [JsonPropertyName("ids")] public List<int> Ids { get; set; } = new();
        [JsonPropertyName("creatureId")] public int? CreatureId { get; set; }
        [JsonPropertyName("index")] public int? Index { get; set; }
    }

    private sealed class WireActionPayload
    {
        [JsonPropertyName("type")] public string Type { get; set; } = "";
        [JsonPropertyName("cardId")] public int? CardId { get; set; }
        [JsonPropertyName("targetId")] public int? TargetId { get; set; }
        [JsonPropertyName("slotIdx")] public int? SlotIdx { get; set; }
        [JsonPropertyName("canBackOut")] public bool CanBackOut { get; set; } = true;
        [JsonPropertyName("hookId")] public int? HookId { get; set; }
        [JsonPropertyName("row")] public int? Row { get; set; }
        [JsonPropertyName("col")] public int? Col { get; set; }
        [JsonPropertyName("relicId")] public WireModelId? RelicId { get; set; }
    }

    private sealed class WireCombatReplayEvent
    {
        [JsonPropertyName("eventType")] public string EventType { get; set; } = "none";
        [JsonPropertyName("playerId")] public int? PlayerId { get; set; }
        [JsonPropertyName("payload")] public WireActionPayload? Payload { get; set; }
        [JsonPropertyName("hookId")] public int? HookId { get; set; }
        [JsonPropertyName("actionId")] public int? ActionId { get; set; }
        [JsonPropertyName("choiceId")] public int? ChoiceId { get; set; }
        [JsonPropertyName("choiceResult")] public WireChoiceResult? ChoiceResult { get; set; }
    }

    private sealed class WireOutOfCombatSyncEvent
    {
        [JsonPropertyName("type")] public string Type { get; set; } = "";
        [JsonPropertyName("row")] public int Row { get; set; }
        [JsonPropertyName("col")] public int Col { get; set; }
        [JsonPropertyName("pointType")] public string? PointType { get; set; }
        [JsonPropertyName("roomType")] public string? RoomType { get; set; }
        [JsonPropertyName("optionKey")] public string? OptionKey { get; set; }
        [JsonPropertyName("goldDelta")] public int GoldDelta { get; set; }
        [JsonPropertyName("hpDelta")] public int HpDelta { get; set; }
        [JsonPropertyName("cardModel")] public WireModelId? CardModel { get; set; }
        [JsonPropertyName("goldCost")] public int GoldCost { get; set; }
        [JsonPropertyName("healAmt")] public int HealAmt { get; set; }
        [JsonPropertyName("goldGain")] public int GoldGain { get; set; }
        [JsonPropertyName("relicId")] public WireModelId? RelicId { get; set; }
        [JsonPropertyName("rarity")] public string Rarity { get; set; } = "common";
    }

    private sealed class WireIdDelta
    {
        [JsonPropertyName("id")] public int Id { get; set; }
        [JsonPropertyName("delta")] public int Delta { get; set; }
    }

    private sealed class WirePowerDelta
    {
        [JsonPropertyName("creatureId")] public int CreatureId { get; set; }
        [JsonPropertyName("category")] public string Category { get; set; } = "POWER";
        [JsonPropertyName("entry")] public string Entry { get; set; } = "";
        [JsonPropertyName("delta")] public int Delta { get; set; }
    }

    private sealed class WireOpaqueDelta
    {
        [JsonPropertyName("label")] public string Label { get; set; } = "opaque";
        [JsonPropertyName("hpDeltas")] public List<WireIdDelta> HpDeltas { get; set; } = new();
        [JsonPropertyName("blockDeltas")] public List<WireIdDelta> BlockDeltas { get; set; } = new();
        [JsonPropertyName("powerDeltas")] public List<WirePowerDelta> PowerDeltas { get; set; } = new();
        [JsonPropertyName("energyDeltas")] public List<WireIdDelta> EnergyDeltas { get; set; } = new();
        [JsonPropertyName("starsDeltas")] public List<WireIdDelta> StarsDeltas { get; set; } = new();
    }

    private sealed class WireTimelineEvent
    {
        [JsonPropertyName("seqIdx")] public int SeqIdx { get; set; }
        [JsonPropertyName("actIndex")] public int ActIndex { get; set; }
        [JsonPropertyName("floor")] public int Floor { get; set; } = 1;
        [JsonPropertyName("roundNumber")] public int RoundNumber { get; set; } = 1;
        [JsonPropertyName("actorPlayerId")] public int ActorPlayerId { get; set; } = 1;
        [JsonPropertyName("kind")] public string Kind { get; set; } = "";
        [JsonPropertyName("combat")] public WireCombatReplayEvent? Combat { get; set; }
        [JsonPropertyName("pauseActionId")] public int? PauseActionId { get; set; }
        [JsonPropertyName("cancelPlayCardActions")] public bool CancelPlayCardActions { get; set; }
        [JsonPropertyName("runSync")] public WireOutOfCombatSyncEvent? RunSync { get; set; }
        [JsonPropertyName("opaque")] public WireOpaqueDelta? Opaque { get; set; }
    }

    private sealed class WireChecksumEntry
    {
        [JsonPropertyName("eventIndex")] public int EventIndex { get; set; }
        [JsonPropertyName("checksum")] public string Checksum { get; set; } = "";
    }

    private sealed class WireTraceBundle
    {
        [JsonPropertyName("schemaVersion")] public int SchemaVersion { get; set; } = 1;
        [JsonPropertyName("viewerPlayerId")] public int ViewerPlayerId { get; set; } = 1;
        [JsonPropertyName("keyframeStride")] public int KeyframeStride { get; set; } = 2;
        [JsonPropertyName("initialState")] public WireInitialState InitialState { get; set; } = new();
        [JsonPropertyName("events")] public List<WireTimelineEvent> Events { get; set; } = new();
        [JsonPropertyName("expectedChecksums")] public List<WireChecksumEntry> ExpectedChecksums { get; set; } = new();
    }

    private static CostExpiry DecodeCostExpiry(bool endOfTurn, bool whenPlayed) =>
        (endOfTurn ? CostExpiry.Turn : CostExpiry.Combat) | (whenPlayed ? CostExpiry.Played : CostExpiry.Combat);

    private static CostKind DecodeCostKind(string kind) => kind switch
    {
        "none" => CostKind.None,
        "absolute" => CostKind.Absolute,
        "relative" => CostKind.Relative,
        _ => throw new InvalidOperationException($"Unknown local cost type: {kind}")
    };

    private static List<TStarCost>? DecodeStarCosts(List<WireStarCost>? modifiers)
    {
        if (modifiers is not { Count: > 0 }) return null;
        var costs = new List<TStarCost>(modifiers.Count);
        for (int i = modifiers.Count - 1; i >= 0; i--)
        {
            var m = modifiers[i];
            costs.Add(new(m.Cost, DecodeCostExpiry(m.EndOfTurn, m.WhenPlayed)));
        }
        return costs;
    }

    private static CardEnchantmentKind DecodeWireEnchantment(WireCard w)
    {
        if (w.Enchantment != null && w.ReplayEnchantment != null)
            throw new WireReplayRejected("card has both enchantment and replayEnchantment");
        return (w.Enchantment ?? w.ReplayEnchantment) switch
        {
            null => CardEnchantmentKind.None,
            { ModelEntry: "GLAM" } => CardEnchantmentKind.Glam,
            { ModelEntry: "SPIRAL" } => CardEnchantmentKind.Spiral,
            { ModelEntry: "SLUMBERING_ESSENCE" } when w.Enchantment != null => CardEnchantmentKind.SlumberingEssence,
            { ModelEntry: "ADROIT" } when w.Enchantment != null => CardEnchantmentKind.Adroit,
            { ModelEntry: "SHARP" } when w.Enchantment != null => CardEnchantmentKind.Sharp,
            { ModelEntry: "NIMBLE" } when w.Enchantment != null => CardEnchantmentKind.Nimble,
            { ModelEntry: "INSTINCT" } when w.Enchantment != null => CardEnchantmentKind.Instinct,
            { ModelEntry: "CORRUPTED" } when w.Enchantment != null => CardEnchantmentKind.Corrupted,
            { ModelEntry: "MOMENTUM" } when w.Enchantment != null => CardEnchantmentKind.Momentum,
            { ModelEntry: "VIGOROUS" } when w.Enchantment != null => CardEnchantmentKind.Vigorous,
            { ModelEntry: "SWIFT" } when w.Enchantment != null => CardEnchantmentKind.Swift,
            { ModelEntry: "SOWN" } when w.Enchantment != null => CardEnchantmentKind.Sown,
            { ModelEntry: "GOOPY" } when w.Enchantment != null => CardEnchantmentKind.Goopy,
            var enchantment when w.Enchantment != null =>
                throw new WireReplayRejected($"unsupported enchantment: {enchantment.ModelEntry}"),
            var enchantment =>
                throw new WireReplayRejected($"unsupported replay enchantment: {enchantment.ModelEntry}")
        };
    }

    private static int? DecodeWireDeckVersionId(WireCard card, Dictionary<int, TCard>? deckCards)
    {
        bool goopy = card.Enchantment?.ModelEntry == "GOOPY";
        var value = card.DeckVersionId;
        if (value.ValueKind == JsonValueKind.Undefined)
        {
            if (goopy) throw new WireReplayRejected($"missing deckVersionId for Goopy card {card.InstanceId}");
            return null;
        }
        if (value.ValueKind == JsonValueKind.Null) return null;
        if (value.ValueKind != JsonValueKind.Number || !value.TryGetInt32(out int id) ||
            deckCards == null || !deckCards.TryGetValue(id, out var deckCard) ||
            deckCard.Entry != card.ModelEntry || (goopy && deckCard.Enchantment != CardEnchantmentKind.Goopy))
            throw new WireReplayRejected($"invalid deckVersionId for card {card.InstanceId}");
        return id;
    }

    private static TCard DecodeWireCard(WireCard w, Dictionary<int, TCard>? deckCards = null) => new()
    {
        InstId = w.InstanceId,
        Entry = w.ModelEntry,
        CardType = w.CardType,
        TargetType = w.TargetType,
        Cost = w.CostsX ? 0 : w.BaseCost,
        CanonicalCost = w.CanonicalCost,
        EnergyCostModifiers = w.EnergyCostModifiers is { Count: > 0 } energy ? energy.ConvertAll(m =>
            new TLocalCost(m.Amount, DecodeCostKind(m.Kind), DecodeCostExpiry(m.EndOfTurn, m.WhenPlayed), m.ReduceOnly)) : null,
        StarCostModifiers = DecodeStarCosts(w.TemporaryStarCosts),
        CostsX = w.CostsX,
        OwnerId = w.OwnerId,
        UpgradeLevel = w.UpgradeLevel,
        BaseReplayCount = w.BaseReplayCount,
        ExtraReplayThisTurn = w.ExtraReplayThisTurn,
        Enchantment = DecodeWireEnchantment(w),
        DeckVersionId = DecodeWireDeckVersionId(w, deckCards),
        EnchantmentAmount = w.Enchantment?.Amount ?? 0,
        EnchantmentDisabled = (w.Enchantment ?? w.ReplayEnchantment)?.Disabled ?? false,
        MomentumDamage = w.Enchantment?.MomentumDamage ?? 0,
        FlorescenceExhausted = w.FlorescenceExhausted,
        BaseDamage = w.BaseDamage,
        BaseBlock = w.BaseBlock,
        GainsBlock = w.GainsBlock,
        StarCost = w.StarCost,
        StarCostX = w.StarCostX,
        HasStrikeTag = w.Tags.Contains("strike"), HasShootTag = w.Tags.Contains("shoot"),
        HasMinionTag = w.Tags.Contains("minion"),
        HasShivTag = w.Tags.Contains("shiv"),
        HasOstyAttackTag = w.Tags.Contains("ostyAttack"),
        Melodies = MelodyFlags(w.Tags),
        Exhausts = w.Keywords.Contains("exhaust"), Innate = w.Keywords.Contains("innate"),
        Retain = w.Keywords.Contains("retain"), Ethereal = w.Keywords.Contains("ethereal"),
        Sly = w.Keywords.Contains("sly"), SingleTurnSly = w.SingleTurnSly,
        Unplayable = w.Keywords.Contains("unplayable")
    };

    private static TCreature DecodeWireCreature(WireCreature cr)
    {
        foreach (var power in cr.Powers)
        {
            if (power.ModelEntry == "SIC_EM_POWER" && power.ApplierId == null)
                throw new WireReplayRejected($"missing applierId for Sic 'Em power {power.InstanceId}");
            if (power.ModelEntry == "SHRINK_POWER" && (power.ApplierId == null || power.Amount == 0 ||
                !power.AllowNegative || power.PowerType != "debuff" ||
                power.StackType != (power.Amount < 0 ? "single" : "counter")))
                throw new WireReplayRejected($"invalid Shrink state for power {power.InstanceId}");
        }
        return new TCreature
        {
            Id = cr.Id,
            Entry = cr.ModelEntry,
            Side = cr.Side == "enemy" ? 2 : (cr.Side == "none" ? 0 : 1),
            Pid = cr.PlayerId,
            PetOwnerId = cr.PetOwnerId,
            Hp = cr.CurrentHp,
            MaxHp = cr.MaxHp,
            Block = cr.Block,
            MoveId = cr.MonsterMoveId ?? "",
            StateLog = new List<string>(cr.MonsterStateLog),
            Powers = cr.Powers.Select(pw => new TPower
            {
                InstId = pw.InstanceId,
                Entry = pw.ModelEntry,
                ApplierId = pw.ApplierId,
                IsDebuff = pw.PowerType == "debuff",
                AllowNeg = pw.AllowNegative,
                IsSingle = pw.StackType == "single",
                YahTriggered = pw.YahTriggered,
                SkittishTriggered = pw.SkittishTriggered,
                LullabyTriggered = pw.LullabyTriggered,
                DarkEmbraceEtherealCount = pw.DarkEmbraceEtherealCount,
                DrawsUntilTrigger = pw.DrawsUntilTrigger,
                PlaysUntilTrigger = pw.PlaysUntilTrigger,
                Amt = pw.Amount
            }).ToList()
        };
    }

    private static RngOracle DecodeWireRng(WireRng wire)
    {
        if (wire.S0.Length == 0 && wire.S1.Length == 0 && wire.S2.Length == 0 && wire.S3.Length == 0 &&
            wire.Seed is { } seed)
            return RngOracle.FromSeed(ulong.Parse(seed, CultureInfo.InvariantCulture), wire.Counter);
        return RngOracle.FromState(wire.Counter,
            ulong.Parse(wire.S0, CultureInfo.InvariantCulture), ulong.Parse(wire.S1, CultureInfo.InvariantCulture),
            ulong.Parse(wire.S2, CultureInfo.InvariantCulture), ulong.Parse(wire.S3, CultureInfo.InvariantCulture));
    }

    private static TSimState DecodeWireInitialState(WireInitialState w)
    {
        ulong runSeed = ulong.TryParse(w.Run.RunSeed, NumberStyles.Integer, CultureInfo.InvariantCulture, out var rs) ? rs : 0uL;
        var st = new TSimState
        {
            RunSeed = runSeed,
            ActIndex = w.Run.CurrentActIndex,
            AscensionLevel = w.Run.AscensionLevel,
            Gold = w.Run.Gold,
            TotalFloors = w.Run.TotalFloors,
            NextActionId = w.NextActionId,
            NextHookId = w.NextHookId,
            IsInCombat = w.IsInCombat,
            CanceledCount = w.CanceledCount,
            NextChecksumId = w.NextChecksumId,
            HasCombat = w.Combat != null
        };
        if (w.Combat != null)
        {
            var c = w.Combat;
            if (c.HistoryStartsAtCombatStart && (c.RoundNumber != 1 || c.CurrentSide != "player"))
                throw new WireReplayRejected("combat history baseline is not at the start of combat");
            st.HistoryComplete = c.HistoryStartsAtCombatStart;
            st.CombatId = c.CombatId;
            st.RoundNumber = c.RoundNumber;
            st.Side = c.CurrentSide == "enemy" ? 2 : (c.CurrentSide == "none" ? 0 : 1);
            st.IsInProgress = c.IsInProgress;
            st.IsEnding = c.IsEnding;
            st.NextInstanceId = c.NextInstanceId;
            st.AscensionLevel = c.AscensionLevel ?? w.Run.AscensionLevel;
            st.Rng = DecodeWireRng(c.Rng);
            if (c.CombatEnergyCostsRng is { } costsRng)
                st.CombatEnergyCostsRng = DecodeWireRng(costsRng);
            if (c.CombatCardSelectionRng is { } selectionRng)
                st.CombatCardSelectionRng = DecodeWireRng(selectionRng);
            foreach (var cr in c.Allies.Concat(c.Enemies))
                st.Creatures.Add(DecodeWireCreature(cr));
            if (c.EscapedCreatures is { } escaped)
            {
                var ids = new HashSet<int>(st.Creatures.Select(static creature => creature.Id));
                st.EscapedCreatures = new(escaped.Count);
                foreach (var cr in escaped)
                {
                    if (cr.CurrentHp <= 0 || cr.Powers is not { Count: 0 } || !ids.Add(cr.Id))
                        throw new WireReplayRejected($"invalid escaped creature {cr.Id}");
                    st.EscapedCreatures.Add(DecodeWireCreature(cr));
                }
            }
            Dictionary<int, TCard>? deckCards = null;
            foreach (var pl in c.Players)
            {
                if (pl.Deck is not { Count: > 0 } deck) continue;
                deckCards ??= new();
                foreach (var card in deck)
                {
                    if (card.OwnerId != pl.PlayerId ||
                        card.DeckVersionId.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null) ||
                        deckCards.ContainsKey(card.InstanceId))
                        throw new WireReplayRejected($"invalid deck card {card.InstanceId}");
                    deckCards.Add(card.InstanceId, DecodeWireCard(card));
                }
            }
            Converter<WireCard, TCard> decodeCombatCard = card => DecodeWireCard(card, deckCards);
            int RelicCounter(WireRelic r, int playerId)
            {
                int count = r.Counter ?? -1;
                if (count >= 0 || r.IsMelted || r.ModelEntry is not ("DEMON_TONGUE" or "BEATING_REMNANT")) return count;
                if (c.HistoryStartsAtCombatStart) return 0;
                throw new WireReplayRejected($"missing {r.ModelEntry} counter for player {playerId}");
            }
            foreach (var pl in c.Players)
            {
                st.Players.Add(new TPlayer
                {
                    Pid = pl.PlayerId,
                    Cid = pl.CreatureId,
                    Energy = pl.Energy,
                    BaseMaxEnergy = pl.BaseMaxEnergy,
                    Stars = pl.Stars,
                    TurnNumber = pl.TurnNumber,
                    LoadedDuringTurn = c.HistoryStartsAtCombatStart ? 0 : pl.TurnNumber,
                    OrbCapacity = pl.CharacterEntry == "DEFECT" ? 3 : 0,
                    Arrows = pl.Arrows.Select(DecodeWireArrow).ToList(),
                    Relics = pl.Relics.Select(r => new TRelic(r.ModelEntry, r.IsMelted,
                        RelicCounter(r, pl.PlayerId),
                        r.JossPaperEtherealCount, r.PocketwatchPlayedLastTurn, r.AttackToDoubleCardId,
                        r.TreasureRoomsEntered)).ToList(),
                    Potions = pl.Potions.Select(pt => pt.ModelEntry).ToList(),
                    Hand = pl.Hand.ConvertAll(decodeCombatCard),
                    Draw = pl.Draw.ConvertAll(decodeCombatCard),
                    Discard = pl.Discard.ConvertAll(decodeCombatCard),
                    Exhaust = pl.Exhaust.ConvertAll(decodeCombatCard),
                    Deck = pl.Deck is { Count: > 0 } deck ? deck.ConvertAll(card => deckCards![card.InstanceId]) : null
                });
            }
            if (st.CombatEnergyCostsRng == null &&
                (st.Creatures.Exists(static creature => creature.HasPower("CONFUSED_POWER")) ||
                    st.Players.Exists(static player => player.Potions.Contains("SNECKO_OIL"))))
                throw new WireReplayRejected("missing combat energy cost RNG");
            foreach (var ally in c.Allies)
            {
                if (ally.PetOwnerId is int owner)
                {
                    if (ally.Side != "player" || ally.PlayerId != null || st.FindP(owner) is not { } summoner)
                        throw new WireReplayRejected($"invalid petOwnerId for creature {ally.Id}");
                    summoner.PetIds.Add(ally.Id);
                }
                else if (ally.ModelCategory == "MONSTER" && ally.ModelEntry == "OSTY")
                    throw new WireReplayRejected($"missing petOwnerId for Osty {ally.Id}");
            }
            foreach (var enemy in c.Enemies)
                if (enemy.PetOwnerId != null)
                    throw new WireReplayRejected($"invalid petOwnerId for creature {enemy.Id}");
            DecodeWireImpaled(st, c);
        }
        return st;
    }

    private static TArrowSlot DecodeWireArrow(WireArrowSlot wire) => new(wire.Status switch
    {
        "retrieved" => TArrowStatus.Retrieved,
        "away" => TArrowStatus.Away,
        "destroyed" => TArrowStatus.Destroyed,
        _ => throw new WireReplayRejected($"unknown arrow status: {wire.Status}")
    }, wire.DestroyAfterImpaled);

    private static void DecodeWireImpaled(TSimState st, WireCombatSnapshot combat)
    {
        HashSet<(int Applier, int Slot)>? attached = null;
        int at = 0;
        foreach (var creature in combat.Allies.Concat(combat.Enemies))
        {
            var owner = st.Creatures[at++];
            HashSet<int>? appliers = null;
            for (int i = 0; i < creature.Powers.Count; i++)
            {
                var wire = creature.Powers[i];
                if (wire.ModelEntry != "IMPALED_POWER") continue;
                var data = wire.Impaled;
                if (wire.Amount != 1 || wire.ApplierId is not int applier ||
                    st.FindC(applier)?.Pid is not int pid || st.FindP(pid) is not { } player || player.Cid != applier ||
                    !(appliers ??= []).Add(applier) || data.ValueKind != JsonValueKind.Object ||
                    !data.TryGetProperty("hitCounter", out var counter) || counter.ValueKind != JsonValueKind.Number ||
                    !counter.TryGetInt32(out int hits) || hits < 1 || hits > 3 ||
                    !data.TryGetProperty("slots", out var arrowSlots) || arrowSlots.ValueKind != JsonValueKind.Array ||
                    arrowSlots.GetArrayLength() == 0)
                    throw new WireReplayRejected($"invalid Impaled state for power {wire.InstanceId}");
                var slots = new List<int>(arrowSlots.GetArrayLength());
                foreach (var value in arrowSlots.EnumerateArray())
                {
                    if (value.ValueKind != JsonValueKind.Number || !value.TryGetInt32(out int slot) ||
                        (uint)slot >= (uint)player.Arrows.Count || player.Arrows[slot].Status != TArrowStatus.Away ||
                        !(attached ??= []).Add((applier, slot)))
                        throw new WireReplayRejected($"invalid Impaled state for power {wire.InstanceId}");
                    slots.Add(slot);
                }
                owner.Powers[i].Impaled = new TImpaled(slots, hits);
            }
        }
    }

    private static int ClampIntDelta(int cur, int delta, int maxBound)
    {
        long raw = (long)cur + delta;
        return (int)Math.Min((long)maxBound, Math.Max(0L, raw));
    }

    private static void WireApplyPower(TSimState st, int targetCid, string entry, bool isDebuff, bool allowNeg,
        decimal amount, bool isSingle = false, int? applier = null)
    {
        if (st.IsEnding || amount == 0 || (st.IsInProgress && !CanRunCombatEffect(st)) ||
            st.FindC(targetCid) is not { } target) return;
        // A dead creature can still receive powers unless a hittability hook denies it.
        if (target.Hp <= 0 && st.Creatures.Exists(static creature => creature.HasPower("DIE_FOR_YOU_POWER")))
            return;
        Tier2OracleData.NonSingletonPowerTypes.TryGetValue(entry, out var instanceType);
        var existing = instanceType == "instanced" ? null :
            target.Powers.Find(p => p.Entry == entry &&
                (instanceType != "instancedPerApplier" || p.ApplierId == applier));
        // Apply allocates an ID before ModifyPowerAmountReceived, even when Artifact cancels it.
        int id = existing?.InstId ?? st.NextInstanceId++;
        bool debuff = existing?.IsDebuff ?? isDebuff;
        bool negative = existing?.AllowNeg ?? allowNeg;
        bool shrink = entry == "SHRINK_POWER";
        bool single = !shrink && (existing?.IsSingle ?? isSingle);
        if (entry == "POISON_POWER" && applier is int giver &&
            st.FindC(giver)?.Pid is int giverPid && st.FindP(giverPid) is { } player && player.Cid == giver)
            foreach (var relic in player.Relics)
                if (!relic.IsMelted && relic.Entry == "SNECKO_SKULL") amount += 1m;
        int delta = (int)Math.Clamp(amount, int.MinValue, int.MaxValue);
        // Native ModifyAmount records a receipt even if Artifact cancels an existing stack.
        var doomSource = entry == "DOOM_POWER" && applier is int actor && st.FindC(actor)?.Pid is int pid
            ? st.FindP(pid) : null;
        if (doomSource != null && existing != null) doomSource.LastDoomApplication = st.TurnStamp();
        if (GetPowerTypeForAmount(debuff, amount, single, negative) == 1)
        {
            var artifact = target.Powers.Find(p => p.Entry == "ARTIFACT_POWER" && p.Amt > 0);
            if (artifact != null)
            {
                if (--artifact.Amt == 0) target.Powers.Remove(artifact);
                return;
            }
        }
        if (existing == null && entry == "SLIPPERY_POWER" && target.Side == 2 && st.Players.Count > 1)
            delta = (int)Math.Clamp((long)delta * st.Players.Count, int.MinValue, int.MaxValue);
        if (existing == null && entry == "SKITTISH_POWER" && target.Side == 2 && st.Players.Count > 1)
            delta = (int)Math.Clamp(amount * (1m + 0.5m * (st.Players.Count - 1)), int.MinValue, int.MaxValue);
        int next = ClampPowerAmount(single ? existing?.Amt ?? (delta == 0 ? 0 : 1)
            : (int)Math.Clamp((long)(existing?.Amt ?? 0) + delta, int.MinValue, int.MaxValue));
        bool linked = Tier2OracleData.TemporaryPowerLinks.TryGetValue(entry, out var link);
        if (existing != null)
        {
            existing.Amt = next;
            if (shrink) existing.IsSingle = next < 0;
            if (linked && delta != 0 && amount != existing.Amt)
                WireApplyPower(st, targetCid, link.Stat, false, link.Stat != "THORNS_POWER", link.Sign * amount);
            AfterTimelinePowerAmountChanged(st, target, entry, single ? 0 : delta);
            if (ShouldRemovePower(next, negative)) RemoveTimelinePower(st, target, existing);
        }
        else
        {
            if (linked) WireApplyPower(st, targetCid, link.Stat, false, link.Stat != "THORNS_POWER", link.Sign * amount);
            if (doomSource != null) doomSource.LastDoomApplication = st.TurnStamp();
            if (ShouldRemovePower(next, negative)) return;
            bool skip = st.Side == 2 && (target.Side == 1 && debuff || target.Side == 2 && entry == "RITUAL_POWER");
            target.Powers.Add(new TPower
            {
                InstId = id, Entry = entry, IsDebuff = debuff, AllowNeg = negative, IsSingle = shrink ? next < 0 : single,
                Amt = next, SkipNextDurationTick = skip, ApplierId = applier,
                LullabyTriggered = entry == "LULLABY_POWER" && target.Pid is int ownerPid &&
                    st.FindP(ownerPid) is { } owner && HasCompletedMelody(st, owner)
            });
            AfterTimelinePowerAmountChanged(st, target, entry, delta);
        }
    }

    private static decimal ModifyWireBlock(TSimState st, TCreature target, decimal baseAmt, ValuePropFlags props, TCardPlay? cardPlay)
    {
        decimal num = baseAmt;
        if (cardPlay is { Card: var sourceCard })
            num += sourceCard.Enchantment switch
            {
                CardEnchantmentKind.Nimble => sourceCard.EnchantmentAmount,
                CardEnchantmentKind.Goopy => sourceCard.EnchantmentAmount - 1m,
                _ => 0m
            };
        if (props.IsPoweredBlock())
        {
            var cardOwner = cardPlay is { } source ? source.CardOwner : target;
            num += cardOwner?.GetPowerAmt("DEXTERITY_POWER") ?? 0;
            if (cardPlay is { Id: not 0 } play && cardOwner != null)
                foreach (var power in cardOwner.Powers)
                    if (power.Stretch.PlayId == play.Id)
                    {
                        power.Stretch.GaveBlock = true;
                        num += power.Amt;
                    }
            if (target.HasPower("FRAIL_POWER")) num *= 0.75m;
        }
        return Math.Max(0m, num * VitruvianMinionFactor(st, cardPlay?.Card));
    }

    private static decimal WireGainBlock(TSimState st, int targetCid, decimal baseAmt, ValuePropFlags props, TCardPlay? cardPlay = null)
    {
        if (!CanRunCombatEffect(st) || st.FindC(targetCid) is not { Hp: > 0 } t) return 0m;
        decimal amount = ModifyWireBlock(st, t, baseAmt, props, cardPlay);
        int gain = (int)decimal.Truncate(amount);
        t.Block = Math.Min(StatCap, t.Block + gain);
        return amount;
    }

    private static bool CanWireDraw(TSimState st, TPlayer player, bool fromHandDraw) =>
        CanRunCombatEffect(st) && (fromHandDraw || st.FindC(player.Cid) is not { } owner ||
            !(owner.HasPower("NO_DRAW_POWER") || (player.HasRelic("FIDDLE") && owner.Side == st.Side)));

    private static void ShuffleWireIfDrawEmpty(TSimState st, TPlayer player)
    {
        if (player.Draw.Count != 0 || player.Discard.Count == 0 || !CanRunCombatEffect(st)) return;
        player.Draw = RngOracle.UnstableShuffleGeneric(player.Discard, st.ShuffleRng ?? st.Rng);
        player.Discard.Clear();
        // Relic callbacks run in acquisition order and can update other relic slots.
        int relicCount = player.Relics.Count;
        for (int i = 0; i < relicCount; i++)
        {
            var relic = player.Relics[i];
            if (relic.IsMelted) continue;
            switch (relic.Entry)
            {
                case "THE_ABACUS":
                    WireGainBlock(st, player.Cid, 6m, ValuePropFlags.Unpowered);
                    break;
                case "WHITTLING_KNIFE":
                    WireApplyPower(st, player.Cid, "AIM_POWER", false, false, 5m, applier: player.Cid);
                    break;
                case "BIIIG_HUG":
                    AddGeneratedCards(st, player, "SOOT", "draw", 1, "random");
                    break;
            }
        }
    }

    private static TCard? DrawWireCard(TSimState st, TPlayer player, bool fromHandDraw, ref TDrawStamp? stamp)
    {
        if (player.Hand.Count >= MaxCardsInHand || st.FindC(player.Cid) is not { Hp: > 0 } owner) return null;
        ShuffleWireIfDrawEmpty(st, player);
        if (player.Draw.Count == 0 || player.Hand.Count >= MaxCardsInHand || !CanRunCombatEffect(st)) return null;
        var top = player.Draw[0];
        player.Draw.RemoveAt(0);
        player.Hand.Add(top);
        stamp ??= new TDrawStamp(st.TurnStamp(), fromHandDraw);
        player.DrawHistory.Add(stamp.Value);
        RunWireAfterDrawPowers(st, player, top, top.OwnerId == player.Pid ? owner : null, fromHandDraw);
        if (top.Entry == "VOID" && CanRunCombatEffect(st)) player.Energy = Math.Max(0, player.Energy - 1);
        if (top.Entry == "KINGLY_KICK") top.AddEnergyCost(-1, CostExpiry.Combat);
        return top;
    }

    private static void RunWireAfterDrawPowers(TSimState st, TPlayer player, TCard card, TCreature? cardOwner,
        bool fromHandDraw)
    {
        bool triggerSpeedster = !fromHandDraw && cardOwner?.Side == st.Side;
        var costRng = st.CombatEnergyCostsRng;
        bool canRandomize = costRng != null && card.CanonicalEnergyCost >= 0;
        List<(TCreature Owner, TPower Power)>? listeners = null;
        foreach (var owner in st.Creatures)
            foreach (var power in owner.Powers)
                if (power.Entry == "CACOPHONY_POWER" ||
                    (canRandomize && power.Entry == "CONFUSED_POWER" && owner.Pid == card.OwnerId) ||
                    (owner == cardOwner && (power.Entry is "AUTOMATION_POWER" or "CORROSIVE_WAVE_POWER" ||
                        (triggerSpeedster && power.Entry == "SPEEDSTER_POWER"))))
                    (listeners ??= []).Add((owner, power));
        if (listeners == null) return;

        // The listener pass is already live; reselect targets, not listeners, after each reaction.
        List<int>? targets = null;
        foreach (var (owner, power) in listeners)
        {
            if (!owner.Powers.Contains(power)) continue;
            switch (power.Entry)
            {
                case "CONFUSED_POWER":
                    card.SetEnergyCost(costRng!.NextInt(4), CostExpiry.Combat);
                    break;
                case "AUTOMATION_POWER" when TickDrawCounter(power, 10):
                    GainEnergy(st, player, power.Amt);
                    power.DrawsUntilTrigger = null;
                    break;
                case "CACOPHONY_POWER" when TickDrawCounter(power, 33):
                    var enemy = RandomLivingEnemy(st);
                    power.DrawsUntilTrigger = null;
                    if (enemy != null) TApplyDamageHit(st, owner.Id, enemy.Id, power.Amt, UnpoweredDamage);
                    break;
                case "SPEEDSTER_POWER":
                    targets ??= [];
                    SnapshotAttackTargets(st, targets, 2, false);
                    if (targets.Count != 0)
                        ExecuteDamageBatch(st, owner, targets, power.Amt, UnpoweredDamage, null,
                            new List<DamageReceipt>(targets.Count));
                    break;
                case "CORROSIVE_WAVE_POWER":
                    ApplyPoisonToHittableEnemies(st, owner, power.Amt, targets ??= []);
                    break;
            }
        }
    }

    private static bool TickDrawCounter(TPower power, uint initial)
    {
        uint remaining = power.DrawsUntilTrigger ?? initial;
        uint next = remaining > 0 ? remaining - 1u : 0u;
        power.DrawsUntilTrigger = next;
        return next == 0;
    }

    private static TCard? WireDrawOne(TSimState st, TPlayer player)
    {
        if (!CanWireDraw(st, player, false)) return null;
        TDrawStamp? stamp = null;
        return DrawWireCard(st, player, false, ref stamp);
    }

    private static void WireDrawCards(TSimState st, TPlayer player, decimal count, bool fromHandDraw = false)
    {
        if (!CanWireDraw(st, player, fromHandDraw)) return;
        decimal drawsRequested = Math.Ceiling(count);
        TDrawStamp? stamp = null;
        for (int i = 0; i < drawsRequested; i++)
            if ((i > 0 && !CanRunCombatEffect(st)) || DrawWireCard(st, player, fromHandDraw, ref stamp) == null) break;
    }

    private sealed class WireReplayRejected(string message) : InvalidOperationException(message);

    private static void ReplayWireEvent(TSimState st, WireTimelineEvent ev)
    {
        if (ev is { Kind: "opaqueStep", Opaque: { } opaque } &&
            opaque.PowerDeltas.Exists(delta => delta.Entry == "IMPALED_POWER"))
            throw new WireReplayRejected("opaque delta cannot change IMPALED_POWER");

        if (ev.Kind == "combat" && ev.Combat != null)
        {
            var ce = ev.Combat;
            if (ce.EventType == "gameAction" && ce.Payload != null)
            {
                int pid = ce.PlayerId ?? ev.ActorPlayerId;
                var pl = ce.Payload;
                st.NextActionId++;
                if (pl.Type == "playCard" && pl.CardId.HasValue)
                {
                    string? error;
                    try { TryPlayCombatCard(st, pid, pl.CardId.Value, pl.TargetId, out error); }
                    catch (WireReplayRejected nested) { error = nested.Message; }
                    if (error != null) throw new WireReplayRejected($"step {ev.SeqIdx}: {error}");
                }
                else if (pl.Type == "usePotion" && pl.SlotIdx.HasValue)
                {
                    if (UseWirePotion(st, st.FindP(pid), pl.SlotIdx.Value, pl.TargetId) is string error)
                        throw new WireReplayRejected($"step {ev.SeqIdx}: {error}");
                }
                else if (pl.Type == "discardPotion" && pl.SlotIdx.HasValue)
                {
                    int slot = pl.SlotIdx.Value;
                    var p = st.FindP(pid);
                    if (p != null && slot >= 0 && slot < p.Potions.Count) p.Potions[slot] = null;
                }
            }
            else if (ce.EventType == "hookAction")
            {
                int hid = ce.HookId ?? st.NextHookId;
                st.NextHookId = Math.Max(st.NextHookId, hid + 1);
                st.NextActionId++;
            }
        }
        else if (ev.Kind == "endRoundAndRunEnemies" && st.HasCombat)
        {
            if (st.IsInProgress && st.Side == 1 && !st.HistoryComplete)
            {
                if (st.Players.Exists(player => st.FindC(player.Cid)?.HasPower("TUNE_POWER") == true))
                    throw new WireReplayRejected($"step {ev.SeqIdx}: missing combat history for turn-end Tune");
                if (!st.IsEnding && st.Players.Exists(player => player.HasRelic("RIPPLE_BASIN") &&
                    st.FindC(player.Cid) is { Hp: > 0 } && !FinishedAttackThisTurn(st, player)))
                    throw new WireReplayRejected($"step {ev.SeqIdx}: missing combat history for turn-end Ripple Basin");
            }
            try { RunRound(st, RunFullMonster); }
            catch (WireReplayRejected nested) { throw new WireReplayRejected($"step {ev.SeqIdx}: {nested.Message}"); }
        }
        else if (ev.Kind == "opaqueStep" && ev.Opaque != null && st.HasCombat)
        {
            var d = ev.Opaque;
            foreach (var h in d.HpDeltas)
            {
                var c = st.FindC(h.Id);
                if (c != null) c.Hp = ClampIntDelta(c.Hp, h.Delta, c.MaxHp);
            }
            foreach (var b in d.BlockDeltas)
            {
                var c = st.FindC(b.Id);
                if (c != null) c.Block = ClampIntDelta(c.Block, b.Delta, StatCap);
            }
            foreach (var pw in d.PowerDeltas)
            {
                var c = st.FindC(pw.CreatureId);
                if (c == null) continue;
                var ex = c.Powers.FirstOrDefault(x => x.Entry == pw.Entry);
                if (ex != null)
                {
                    ex.Amt = Math.Clamp(ex.Amt + pw.Delta, -StatCap, StatCap);
                    bool rem = ex.AllowNeg ? ex.Amt == 0 : ex.Amt <= 0;
                    if (rem) c.Powers.Remove(ex);
                }
                else if (pw.Delta != 0)
                {
                    int newId = st.NextInstanceId++;
                    bool allowNeg = pw.Delta < 0;
                    int clamped = Math.Clamp(pw.Delta, -StatCap, StatCap);
                    bool rem = allowNeg ? clamped == 0 : clamped <= 0;
                    if (!rem) c.Powers.Add(new TPower { InstId = newId, Entry = pw.Entry, IsDebuff = pw.Delta < 0, AllowNeg = allowNeg, Amt = clamped });
                }
            }
            foreach (var eg in d.EnergyDeltas)
            {
                var p = st.FindP(eg.Id);
                if (p != null) p.Energy = ClampIntDelta(p.Energy, eg.Delta, StatCap);
            }
            foreach (var sr in d.StarsDeltas)
            {
                var p = st.FindP(sr.Id);
                if (p != null) p.Stars = ClampIntDelta(p.Stars, sr.Delta, StatCap);
            }
        }
        else if (ev.Kind == "runSync" && ev.RunSync != null)
        {
            var rs = ev.RunSync;
            switch (rs.Type)
            {
                case "mapMove": st.TotalFloors++; break;
                case "eventChoice": st.Gold = ClampIntDelta(st.Gold, rs.GoldDelta, StatCap); break;
                case "merchantBuy": st.Gold -= Math.Min(st.Gold, rs.GoldCost); break;
                case "rewardPick": st.Gold += rs.GoldGain; break;
                case "actAdvance": st.ActIndex++; break;
            }
        }
        st.NextChecksumId++;
    }

    private static (List<(int idx, TSimState state, ulong cs)> kfs, TSimState finalSt) BuildWireArchive(WireTraceBundle b)
    {
        var init = DecodeWireInitialState(b.InitialState);
        int stride = Math.Max(1, b.KeyframeStride);
        var kfs = new List<(int idx, TSimState state, ulong cs)> { (0, init.Clone(), ComputeTimelineChecksum(init)) };
        var cur = init.Clone();
        for (int i = 0; i < b.Events.Count; i++)
        {
            ReplayWireEvent(cur, b.Events[i]);
            int stepIdx = i + 1;
            if (stepIdx % stride == 0) kfs.Add((stepIdx, cur.Clone(), ComputeTimelineChecksum(cur)));
        }
        return (kfs, cur);
    }

    private static TSimState SeekWire(List<(int idx, TSimState state, ulong cs)> kfs, List<WireTimelineEvent> events, int target)
    {
        var kf = kfs.Last(k => k.idx <= target);
        var s = kf.state.Clone();
        for (int i = kf.idx; i < Math.Min(target, events.Count); i++) ReplayWireEvent(s, events[i]);
        return s;
    }

    private static string EvalTraceJson(string rawJson)
    {
        var b = JsonSerializer.Deserialize<WireTraceBundle>(rawJson);
        if (b == null || b.SchemaVersion != 1) return "ERR:invalid_bundle";
        try { return ProjectTraceJson(b); }
        catch (WireReplayRejected error) { return $"ERR:{error.Message}"; }
    }

    private static string EvalTerminalTrace(string rawJson, Func<TSimState, string> project)
    {
        var bundle = JsonSerializer.Deserialize<WireTraceBundle>(rawJson);
        if (bundle == null || bundle.SchemaVersion != 1) return "ERR:invalid_bundle";
        try
        {
            var (keyframes, _) = BuildWireArchive(bundle);
            return project(SeekWire(keyframes, bundle.Events, bundle.Events.Count));
        }
        catch (WireReplayRejected error) { return $"ERR:{error.Message}"; }
    }

    private static string ProjectArrowTrace(TSimState st)
    {
        var result = new StringBuilder();
        result.Append(st.HasCombat && st.IsInProgress ? "1|" : "0|");
        bool first = true;
        foreach (var player in st.Players)
        {
            if (!first) result.Append(';');
            first = false;
            result.Append(player.Pid).Append(':').Append(player.Energy).Append(':')
                .Append(st.FindC(player.Cid)?.Block ?? 0).Append(':');
            if (player.Arrows.Count == 0) result.Append('-');
            foreach (var slot in player.Arrows) result.Append(slot.Project());
            result.Append(':');
            AppendPile(player.Hand);
            result.Append(':');
            AppendPile(player.Discard);
        }
        result.Append('|');
        first = true;
        foreach (var enemy in st.Creatures)
        {
            if (enemy.Side != 2) continue;
            if (!first) result.Append(';');
            first = false;
            result.Append(enemy.Id).Append(':').Append(enemy.Hp).Append(':').Append(enemy.Block).Append(':');
            bool firstAttachment = true;
            foreach (var power in enemy.Powers)
            {
                if (power.Impaled is not { } attachment) continue;
                if (!firstAttachment) result.Append(',');
                firstAttachment = false;
                result.Append(power.ApplierId).Append('@').Append(attachment.HitCounter).Append('@');
                result.AppendJoin('+', attachment.Slots);
            }
            if (firstAttachment) result.Append('-');
        }
        if (st.EscapedCreatures is { Count: > 0 } escaped)
        {
            result.Append("|escaped:");
            for (int i = 0; i < escaped.Count; i++)
            {
                if (i > 0) result.Append(';');
                result.Append(escaped[i].Id).Append(':').Append(escaped[i].Hp);
            }
        }
        if (st.CombatCardSelectionRng is { } rng)
            result.Append("|selection:").Append(rng.Counter);
        bool combatGoopy = false;
        foreach (var player in st.Players)
            AppendGoopy(player.CombatCards(), "|goopy:", ref combatGoopy);
        bool deckGoopy = false;
        foreach (var player in st.Players)
            if (player.Deck is { } deck)
                AppendGoopy(deck, combatGoopy ? "/" : "|goopy:-/", ref deckGoopy);
        if (combatGoopy && !deckGoopy) result.Append("/-");
        return result.ToString();

        void AppendPile(List<TCard> pile)
        {
            if (pile.Count == 0) result.Append('-');
            for (int i = 0; i < pile.Count; i++)
            {
                if (i > 0) result.Append(',');
                result.Append(pile[i].InstId);
            }
        }

        void AppendGoopy(IEnumerable<TCard> cards, string prefix, ref bool any)
        {
            foreach (var card in cards)
            {
                if (card.Enchantment != CardEnchantmentKind.Goopy) continue;
                result.Append(any ? "," : prefix);
                result.Append(card.InstId).Append('@').Append(card.EnchantmentAmount);
                any = true;
            }
        }
    }

    private static string ProjectAttackTrace(TSimState st)
    {
        if (!st.HasCombat) return "ERR:missing combat";
        var result = new StringBuilder(st.IsInProgress ? "1|" : "0|");
        for (int i = 0; i < st.Players.Count; i++)
        {
            if (i > 0) result.Append(';');
            var player = st.Players[i];
            int wounds = CountWounds(player.Hand) + CountWounds(player.Draw) + CountWounds(player.Discard) +
                CountWounds(player.Exhaust) + CountWounds(player.Play);
            result.Append(player.Pid).Append(':').Append(st.FindC(player.Cid)?.Hp ?? 0).Append(':').Append(wounds);
        }
        result.Append('|');
        bool first = true;
        foreach (var enemy in st.Creatures)
        {
            if (enemy.Side != 2) continue;
            if (!first) result.Append(';');
            first = false;
            result.Append(enemy.Id).Append(':').Append(enemy.Hp).Append(':')
                .Append(enemy.GetPowerAmt("STRENGTH_POWER")).Append(':').Append(enemy.GetPowerAmt("SUCK_POWER"))
                .Append(':').Append(enemy.GetPowerAmt("PAINFUL_STABS_POWER"));
        }
        result.Append('|');
        first = true;
        foreach (var pet in st.Creatures)
        {
            if (!pet.PetOwnerId.HasValue) continue;
            if (!first) result.Append(';');
            first = false;
            result.Append(pet.Id).Append(':').Append(pet.Hp);
        }
        if (first) result.Append('-');
        bool anyDamageRelic = false;
        foreach (var player in st.Players)
            foreach (var relic in player.Relics)
            {
                if (relic.Entry is not ("DEMON_TONGUE" or "BEATING_REMNANT")) continue;
                result.Append(anyDamageRelic ? ';' : '|').Append(player.Pid).Append(':')
                    .Append(relic.Entry).Append(':').Append(relic.Counter);
                anyDamageRelic = true;
            }
        bool anyEmotionChip = false;
        foreach (var player in st.Players)
        {
            if (!player.Relics.Exists(static r => r.Entry == "EMOTION_CHIP")) continue;
            result.Append(anyEmotionChip ? ';' : '|').Append(player.Pid).Append(":chipBlock:")
                .Append(st.FindC(player.Cid)?.Block ?? 0);
            anyEmotionChip = true;
        }
        return result.ToString();

        static int CountWounds(List<TCard> pile)
        {
            int count = 0;
            foreach (var card in pile)
                if (card.Entry == "WOUND") count++;
            return count;
        }
    }

    private static string ProjectTraceJson(WireTraceBundle b)
    {
        var (kfs, cur) = BuildWireArchive(b);
        int n = b.Events.Count;
        int mid = n / 2;
        ulong c0 = ComputeTimelineChecksum(SeekWire(kfs, b.Events, 0));
        ulong cMid = ComputeTimelineChecksum(SeekWire(kfs, b.Events, mid));
        ulong cFin = ComputeTimelineChecksum(SeekWire(kfs, b.Events, n));

        // JSON serializer roundtrip check
        string rtJson = JsonSerializer.Serialize(b);
        var b2 = JsonSerializer.Deserialize<WireTraceBundle>(rtJson);
        bool rtOk = b2 != null && b2.SchemaVersion == 1;
        if (rtOk)
        {
            var (kfs2, _) = BuildWireArchive(b2!);
            rtOk = ComputeTimelineChecksum(SeekWire(kfs2, b2!.Events, 0)) == c0 &&
                   ComputeTimelineChecksum(SeekWire(kfs2, b2!.Events, mid)) == cMid &&
                   ComputeTimelineChecksum(SeekWire(kfs2, b2!.Events, n)) == cFin;
        }
        int eHp = cur.HasCombat ? (cur.FindC(200)?.Hp ?? 0) : 0;
        int p1Hp = cur.HasCombat ? (cur.FindC(101)?.Hp ?? 0) : 0;
        int p2Hp = cur.HasCombat ? (cur.FindC(102)?.Hp ?? 0) : 0;
        int p1E = cur.HasCombat ? (cur.FindP(1)?.Energy ?? 0) : 0;
        int p2E = cur.HasCombat ? (cur.FindP(2)?.Energy ?? 0) : 0;
        return $"{eHp},{p1Hp},{p2Hp},{p1E},{p2E}|{c0},{cMid},{cFin}|{(rtOk ? 1 : 0)}";
    }

    private static WireTraceBundle CreateSampleWireBundle()
    {
        var r = new MegaRandomOracle(42uL);
        var b = new WireTraceBundle
        {
            SchemaVersion = 1,
            ViewerPlayerId = 1,
            KeyframeStride = 2,
            InitialState = new WireInitialState
            {
                Run = new WireRunSnapshot { RunSeed = "42", CurrentActIndex = 0, AscensionLevel = 0, Gold = 99, TotalFloors = 1, CurrentRoom = "monster" },
                PlayerIds = new List<int> { 1, 2 },
                IsInCombat = true,
                Combat = new WireCombatSnapshot
                {
                    CombatId = 1,
                    RoundNumber = 1,
                    CurrentSide = "player",
                    IsInProgress = true,
                    IsEnding = false,
                    NextInstanceId = 1000,
                    Rng = new WireRng { Counter = 0, S0 = r.S0.ToString(CultureInfo.InvariantCulture), S1 = r.S1.ToString(CultureInfo.InvariantCulture), S2 = r.S2.ToString(CultureInfo.InvariantCulture), S3 = r.S3.ToString(CultureInfo.InvariantCulture) },
                    Allies = new List<WireCreature>
                    {
                        new() { Id = 101, ModelEntry = "IRONCLAD", ModelCategory = "CHARACTER", Side = "player", PlayerId = 1, CurrentHp = 80, MaxHp = 80 },
                        new() { Id = 102, ModelEntry = "SILENT", ModelCategory = "CHARACTER", Side = "player", PlayerId = 2, CurrentHp = 70, MaxHp = 70 }
                    },
                    Enemies = new List<WireCreature>
                    {
                        new() { Id = 200, ModelEntry = "COOP_GUARDIAN", ModelCategory = "MONSTER", Side = "enemy", CurrentHp = 34, MaxHp = 34, MonsterMoveId = "SLAM" }
                    },
                    Players = new List<WirePlayer>
                    {
                        new()
                        {
                            PlayerId = 1, CreatureId = 101, CharacterEntry = "IRONCLAD", Energy = 3, BaseMaxEnergy = 3,
                            Potions = new List<WirePotion> { new() { ModelEntry = "FIRE_POTION" } },
                            Hand = new List<WireCard> { new() { InstanceId = 1001, ModelEntry = "BASH", OwnerId = 1, BaseCost = 2 } }
                        },
                        new()
                        {
                            PlayerId = 2, CreatureId = 102, CharacterEntry = "SILENT", Energy = 3, BaseMaxEnergy = 3,
                            Hand = new List<WireCard>
                            {
                                new() { InstanceId = 2001, ModelEntry = "TWIN_STRIKE", OwnerId = 2, BaseCost = 1 },
                                new() { InstanceId = 2002, ModelEntry = "STRIKE_IRONCLAD", OwnerId = 2, BaseCost = 1, UpgradeLevel = 1 }
                            }
                        }
                    }
                }
            },
            Events = new List<WireTimelineEvent>
            {
                new() { SeqIdx = 0, Floor = 1, RoundNumber = 1, ActorPlayerId = 1, Kind = "combat", Combat = new WireCombatReplayEvent { EventType = "gameAction", PlayerId = 1, Payload = new WireActionPayload { Type = "playCard", CardId = 1001, TargetId = 200 } } },
                new() { SeqIdx = 1, Floor = 1, RoundNumber = 1, ActorPlayerId = 2, Kind = "combat", Combat = new WireCombatReplayEvent { EventType = "gameAction", PlayerId = 2, Payload = new WireActionPayload { Type = "playCard", CardId = 2001, TargetId = 200 } } },
                new() { SeqIdx = 2, Floor = 1, RoundNumber = 1, ActorPlayerId = 1, Kind = "opaqueStep", Opaque = new WireOpaqueDelta { Label = "MOD_BONUS", BlockDeltas = new() { new WireIdDelta { Id = 101, Delta = 5 } } } }
            }
        };
        var (kfs, _) = BuildWireArchive(b);
        b.ExpectedChecksums = kfs.Select(k => new WireChecksumEntry { EventIndex = k.idx, Checksum = k.cs.ToString(CultureInfo.InvariantCulture) }).ToList();
        return b;
    }

    private static string EvalLine(string line)
    {
        string[] f = line.Split('\t');
        return f[0] switch
        {
            "RNG_SEQ"       => EvalRngSeq(f[1], f[2]),
            "COMBAT_COST_SEED" => EvalCombatCostSeed(f[1]),
            "NATIVE_RUN_STREAMS" => EvalNativeRunStreams(f[1], f[2]),
            "RNG_SHUFFLE"   => EvalRngShuffle(f[1], f.Length > 2 ? f[2] : ""),
            "DMG_PIPE"      => EvalDmgPipe(f),
            "BLK_PIPE"      => EvalBlkPipe(f),
            "RELIC_BAG_REMOVE" => EvalRelicBagRemove(),
            "SILENT_STARTUP" => EvalSilentStartup(f),
            "CARD_UPGRADE_SPEC" => EvalCardUpgradeSpec(f[1]),
            "NATIVE_REWARD" => EvalNativeRewardLine(f),
            "NATIVE_MERCHANT" => EvalNativeMerchant(f[1], f[2], f[3]),
            "RUN_RELICS"    => EvalRunRelics(f),
            "CREATURE_DMG"  => EvalCreatureDmg(f),
            "POWER_STACK"   => EvalPowerStack(f),
            "CARD_COST"     => EvalCardCost(f),
            "RARITY_ODDS"   => EvalRarityOdds(f),
            "POTION_REWARD_ODDS" => EvalPotionRewardOdds(f[1]),
            "MOD_SORT"      => EvalModSort(f),
            "QUEUE_SET"     => EvalQueueSet(f),
            "TIMELINE_SEEK" => EvalTimelineSeek(f),
            "TRACE_JSON"    => EvalTraceJson(f[1]),
            "ARROW_TRACE"   => EvalTerminalTrace(f[1], ProjectArrowTrace),
            "ATTACK_TRACE"  => EvalTerminalTrace(f[1], ProjectAttackTrace),
            "TURN_LIFECYCLE" => EvalTurnLifecycle(f),
            "HAND_DRAW"     => EvalHandDraw(f),
            "TIER2_EFFECTS"  => EvalTier2Effects(f),
            "TIER2_CARD"     => EvalTier2Card(f),
            "EXPEDITION" when f.Length > 1 && f[1] == "obtainRelic" =>
                EvalExpeditionRelicObtain(f.Length > 2 ? f[2] : ""),
            "EXPEDITION" when f.Length > 1 && f[1] == "modifyRunCards" =>
                EvalExpeditionRunCards(f.Length > 2 ? f[2] : ""),
            "EXPEDITION" when f.Length > 1 && f[1] == "enterTreasure" =>
                EvalExpeditionEnterTreasure(f.Length > 2 ? f[2] : ""),
            "EXPEDITION" when f.Length > 1 && f[1] == "silentRooms" => EvalSilentRoomRules(),
            "EXPEDITION" when f.Length > 2 && f[1] == "encounterHp" => EvalSilentEncounterHp(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "vantomCycle" => EvalVantomCycle(f[2]),
            "EXPEDITION" when f.Length > 1 && f[1] == "vantomSlippery" => EvalVantomSlippery(),
            "EXPEDITION" when f.Length > 2 && f[1] == "fuzzyWurm" => EvalFuzzyWurm(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "nibbits" => EvalNibbits(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "shrink" => EvalShrink(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "potionReward" => EvalExpeditionPotionReward(f[2] == "full"),
            "EXPEDITION" when f.Length > 2 && f[1] == "pael" => EvalPaelVisit(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "tunneler" => EvalTunneler(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "insatiable" => EvalInsatiable(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "aeonglass" => EvalAeonglass(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "bossRewards" => EvalBossRewardBoundary(f[2] == "last"),
            "EXPEDITION" when f.Length > 2 && f[1] == "nonupeipe" => EvalNonupeipe(f[2]),
            "EXPEDITION" when f.Length > 3 && f[1] == "nativeRewards" => EvalNativeCombatRewards(f),
            "EXPEDITION" when f.Length > 3 && f[1] == "nativeRewardUpgrade" => EvalNativeRewardUpgrade(f[2], f[3]),
            "EXPEDITION" when f.Length > 2 && f[1] == "nativePotionEdges" => EvalNativePotionEdges(f[2]),
            "EXPEDITION" when f.Length > 2 && f[1] == "silentPool" => EvalSilentRewardPool(f[2]),
            "EXPEDITION" when f.Length > 4 && f[1] == "silentNativeRewards" => EvalSilentNativeRewards(f),
            "EXPEDITION" when f.Length > 4 && f[1] == "nativeMerchant" => EvalNativeMerchant(f[2], f[3], f[4]),
            "EXPEDITION"     => EvalExpeditionReference(),
            _               => $"UNKNOWN_OP:{f[0]}"
        };
    }

    public static int Main(string[] args)
    {
        if (args.Length == 2 && args[0] == "--export-sample-trace")
        {
            var bundle = CreateSampleWireBundle();
            string json = JsonSerializer.Serialize(bundle, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(args[1], json);
            Console.WriteLine($"Exported C# sample trace bundle to {args[1]}");
            return 0;
        }
        if (args.Length == 2 && args[0] == "--verify-trace")
        {
            var b = JsonSerializer.Deserialize<WireTraceBundle>(File.ReadAllText(args[1]));
            if (b == null || b.SchemaVersion != 1)
            {
                Console.Error.WriteLine("VERIFY_FAILED: unsupported or malformed trace JSON");
                return 1;
            }
            List<(int idx, TSimState state, ulong cs)> kfs;
            try
            {
                (kfs, _) = BuildWireArchive(b);
            }
            catch (InvalidOperationException error)
            {
                Console.Error.WriteLine($"VERIFY_FAILED: {error.Message}");
                return 1;
            }
            var mismatches = new List<string>();
            foreach (var exp in b.ExpectedChecksums)
            {
                var stAt = SeekWire(kfs, b.Events, exp.EventIndex);
                string act = ComputeTimelineChecksum(stAt).ToString(CultureInfo.InvariantCulture);
                if (act != exp.Checksum)
                    mismatches.Add($"step#{exp.EventIndex}: expected={exp.Checksum} actual={act}");
            }
            if (mismatches.Count > 0)
            {
                foreach (var m in mismatches) Console.Error.WriteLine($"MISMATCH {m}");
                return 1;
            }
            Console.WriteLine($"VERIFIED_OK (checked={b.ExpectedChecksums.Count})");
            return 0;
        }
        if (args.Length != 2 || args[0] != "--diff")
        {
            Console.Error.WriteLine("Usage: Sts2Oracle --diff <input.tsv> | --export-sample-trace <out.json> | --verify-trace <in.json>");
            return 2;
        }
        foreach (string raw in File.ReadLines(args[1]))
        {
            string trimmed = raw.Trim();
            if (trimmed.Length == 0) continue;
            Console.WriteLine(EvalLine(trimmed));
        }
        return 0;
    }
}
