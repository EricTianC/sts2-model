using System.Globalization;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Ascension;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Creatures;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.Powers;
using MegaCrit.Sts2.Core.Extensions;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Cards;
using MegaCrit.Sts2.Core.Models.Characters;
using MegaCrit.Sts2.Core.Models.Monsters;
using MegaCrit.Sts2.Core.Models.Powers;
using MegaCrit.Sts2.Core.Models.Relics;
using MegaCrit.Sts2.Core.Odds;
using MegaCrit.Sts2.Core.Random;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Unlocks;
using MegaCrit.Sts2.Core.ValueProps;

namespace Sts2HeadlessOracle;

internal static class MicroProbe
{
    internal static readonly Type[] ProbeModelTypes =
    {
        typeof(ProbeDamageModifier),
        typeof(ProbeCostModifier),
        typeof(ProbePowerBuffCounterPos),
        typeof(ProbePowerBuffCounterNeg),
        typeof(ProbePowerBuffSinglePos),
        typeof(ProbePowerBuffSingleNeg),
        typeof(ProbePowerDebuffCounterPos),
        typeof(ProbePowerDebuffCounterNeg),
        typeof(ProbePowerDebuffSinglePos),
        typeof(ProbePowerDebuffSingleNeg),
    };

    private sealed class ProbeDamageModifier : ModifierModel
    {
        public decimal LateMultiplier { get; set; } = 1m;
        public decimal CapValue { get; set; } = -1m;
        public Creature? CapTarget { get; set; }

        public override decimal ModifyDamageMultiplicativeLate(Creature? target, decimal amount, ValueProp props, Creature? dealer, CardModel? cardSource, CardPlay? cardPlay)
            => LateMultiplier != 1m && props.IsPoweredAttack() ? LateMultiplier : 1m;

        public override decimal ModifyDamageCap(Creature? target, ValueProp props, Creature? dealer, CardModel? cardSource, CardPlay? cardPlay)
            => CapValue >= 0m && target == CapTarget ? CapValue : decimal.MaxValue;
    }

    private sealed class ProbeCostModifier : ModifierModel
    {
        public int HookDelta { get; set; }
        public bool ExcessStars { get; set; }

        public override bool TryModifyEnergyCostInCombat(CardModel card, decimal originalCost, out decimal modifiedCost)
        {
            if (HookDelta == 0)
            {
                modifiedCost = originalCost;
                return false;
            }
            modifiedCost = originalCost + HookDelta;
            return true;
        }

        public override bool ShouldPayExcessEnergyCostWithStars(Player player) => ExcessStars;
    }

    private sealed class ProbePowerBuffCounterPos : PowerModel { public override PowerType Type => PowerType.Buff; public override PowerStackType StackType => PowerStackType.Counter; public override bool AllowNegative => false; }
    private sealed class ProbePowerBuffCounterNeg : PowerModel { public override PowerType Type => PowerType.Buff; public override PowerStackType StackType => PowerStackType.Counter; public override bool AllowNegative => true; }
    private sealed class ProbePowerBuffSinglePos : PowerModel { public override PowerType Type => PowerType.Buff; public override PowerStackType StackType => PowerStackType.Single; public override bool AllowNegative => false; }
    private sealed class ProbePowerBuffSingleNeg : PowerModel { public override PowerType Type => PowerType.Buff; public override PowerStackType StackType => PowerStackType.Single; public override bool AllowNegative => true; }
    private sealed class ProbePowerDebuffCounterPos : PowerModel { public override PowerType Type => PowerType.Debuff; public override PowerStackType StackType => PowerStackType.Counter; public override bool AllowNegative => false; }
    private sealed class ProbePowerDebuffCounterNeg : PowerModel { public override PowerType Type => PowerType.Debuff; public override PowerStackType StackType => PowerStackType.Counter; public override bool AllowNegative => true; }
    private sealed class ProbePowerDebuffSinglePos : PowerModel { public override PowerType Type => PowerType.Debuff; public override PowerStackType StackType => PowerStackType.Single; public override bool AllowNegative => false; }
    private sealed class ProbePowerDebuffSingleNeg : PowerModel { public override PowerType Type => PowerType.Debuff; public override PowerStackType StackType => PowerStackType.Single; public override bool AllowNegative => true; }

    private static Type SelectProbePowerType(bool isSingle, bool allowNeg, bool isDebuff) => (isDebuff, isSingle, allowNeg) switch
    {
        (false, false, false) => typeof(ProbePowerBuffCounterPos),
        (false, false, true) => typeof(ProbePowerBuffCounterNeg),
        (false, true, false) => typeof(ProbePowerBuffSinglePos),
        (false, true, true) => typeof(ProbePowerBuffSingleNeg),
        (true, false, false) => typeof(ProbePowerDebuffCounterPos),
        (true, false, true) => typeof(ProbePowerDebuffCounterNeg),
        (true, true, false) => typeof(ProbePowerDebuffSinglePos),
        (true, true, true) => typeof(ProbePowerDebuffSingleNeg),
    };

    private static string FormatDecMatchesLean(decimal d)
    {
        // Matches Sts2Model.Core.Dec.format (e.g. "6", "4.5", "0.75", trailing zeros stripped).
        string s = d.ToString(CultureInfo.InvariantCulture);
        if (s.Contains('.'))
        {
            s = s.TrimEnd('0').TrimEnd('.');
        }
        return s == "-0" ? "0" : s;
    }

    private static ulong ParseU64(string s) => ulong.Parse(s, CultureInfo.InvariantCulture);
    private static int ParseI32(string s) => int.Parse(s, CultureInfo.InvariantCulture);

    internal static (string Status, string Output) EvalMicroLine(string input)
    {
        string[] fields = input.Split('\t');
        string family = fields[0];
        return family switch
        {
            "RNG_SEQ" => ("ok", EvalRngSeq(fields)),
            "RNG_SHUFFLE" => ("ok", EvalRngShuffle(fields)),
            "RARITY_ODDS" => ("ok", EvalRarityOdds(fields)),
            "DMG_PIPE" => ("ok", EvalDmgPipe(fields)),
            "BLK_PIPE" => ("ok", EvalBlkPipe(fields)),
            "CREATURE_DMG" => ("ok", EvalCreatureDmg(fields)),
            "POWER_STACK" => ("ok", EvalPowerStack(fields)),
            "CARD_COST" => ("ok", EvalCardCost(fields)),
            "QUEUE_SET" => ("skipped_synthetic_api", "QUEUE_SET TSV encodes non-engine synthetic (tCode,pDriven,isPlay) matrix"),
            _ => ("unsupported", $"unsupported family: {family}")
        };
    }

    private static string EvalRngSeq(string[] fields)
    {
        ulong seed = ParseU64(fields[1]);
        int count = ParseI32(fields[2]);
        var rng = new Rng(seed);
        var parts = new List<string>(count);
        for (int i = 0; i < count; i++)
        {
            ulong u = rng.NextUnsignedLong();
            int i100 = rng.NextInt(100);
            bool b = rng.NextBool();
            double d = rng.NextDouble();
            ulong dBits = BitConverter.DoubleToUInt64Bits(d);
            parts.Add($"{u},{i100},{(b ? 1 : 0)},{dBits}");
        }
        return string.Join(";", parts);
    }

    private static string EvalRngShuffle(string[] fields)
    {
        ulong seed = ParseU64(fields[1]);
        var rng = new Rng(seed);
        var xs = string.IsNullOrWhiteSpace(fields[2])
            ? new List<int>()
            : fields[2].Split(',').Select(x => ParseI32(x.Trim())).ToList();
        xs.UnstableShuffle(rng);
        return string.Join(",", xs);
    }

    private static int _cachedAscension = int.MinValue;

    private static void SetRunManagerAscension(int ascension)
    {
        if (_cachedAscension == ascension && RunManager.Instance.IsInProgress)
            return;
        RunManager.Instance.CleanUp(graceful: false);
        var player = Player.CreateForNewRun<Ironclad>(UnlockState.all, 1uL);
        var rs = RunState.CreateForNewRun(
            new[] { player },
            ActModel.GetDefaultList().Select(a => a.ToMutable()).ToList(),
            Array.Empty<ModifierModel>(),
            GameMode.Standard,
            isCustom: false,
            ascensionLevel: ascension,
            seed: "PROBE");
        RunManager.Instance.SetUpNewSingleplayer(rs, shouldSave: false);
        _cachedAscension = ascension;
    }

    private static string EvalRarityOdds(string[] fields)
    {
        ulong seed = ParseU64(fields[1]);
        bool scarcity = ParseI32(fields[2]) == 1;
        int typeCode = ParseI32(fields[3]);
        int numRolls = ParseI32(fields[4]);

        SetRunManagerAscension(scarcity ? (int)AscensionLevel.Scarcity : 0);

        CardRarityOddsType ot = typeCode switch
        {
            0 => CardRarityOddsType.RegularEncounter,
            1 => CardRarityOddsType.EliteEncounter,
            2 => CardRarityOddsType.BossEncounter,
            3 => CardRarityOddsType.Shop,
            4 => CardRarityOddsType.Uniform,
            5 => CardRarityOddsType.Blitz,
            _ => CardRarityOddsType.BlitzNeow
        };

        var rng = new Rng(seed);
        var odds = new CardRarityOdds(-0.05f, rng);
        var chars = new char[numRolls];
        for (int i = 0; i < numRolls; i++)
        {
            CardRarity r = odds.Roll(ot);
            chars[i] = r switch
            {
                CardRarity.Rare => 'R',
                CardRarity.Uncommon => 'U',
                _ => 'C'
            };
        }
        uint bits = BitConverter.SingleToUInt32Bits(odds.CurrentValue);
        return $"{new string(chars)}|{bits}";
    }

    private static (RunState Run, CombatState Combat, Player Player, Creature Dealer, Creature Enemy) MakeBasicCombat(
        CharacterModel? character = null,
        IReadOnlyList<ModifierModel>? modifiers = null,
        int playerHp = 80,
        int enemyHp = 100,
        bool launch = false)
    {
        Player player = character switch
        {
            Necrobinder => Player.CreateForNewRun<Necrobinder>(UnlockState.all, 1uL),
            Regent => Player.CreateForNewRun<Regent>(UnlockState.all, 1uL),
            _ => Player.CreateForNewRun<Ironclad>(UnlockState.all, 1uL)
        };
        var mods = modifiers ?? Array.Empty<ModifierModel>();
        var run = RunState.CreateForNewRun(
            new[] { player },
            ActModel.GetDefaultList().Select(a => a.ToMutable()).ToList(),
            mods,
            GameMode.Standard,
            isCustom: false,
            ascensionLevel: 0,
            seed: "PROBE");

        _cachedAscension = int.MinValue;
        RunManager.Instance.CleanUp(graceful: false);
        RunManager.Instance.SetUpNewSingleplayer(run, shouldSave: false);

        // Strip starting relics so isolated micro-probes test only the exact vector inputs.
        foreach (RelicModel r in player.Relics.ToList())
            player.RemoveRelicInternal(r, silent: true);
        // Hook.AfterSideTurnEnd returns early without the local seat set by RunManager.Launch.
        if (launch) RunManager.Instance.Launch();

        var cs = new CombatState(encounter: null, runState: run, modifiers: mods);
        cs.AddPlayer(player);

        var monster = (MonsterModel)ModelDb.Monster<BigDummy>().ToMutable();
        var enemy = cs.CreateCreature(monster, CombatSide.Enemy, null);
        cs.AddCreature(enemy);

        CombatManager.Instance.SetUpCombat(cs);

        object? turnState = typeof(CombatManager)
            .GetField("_turnState", BindingFlags.Instance | BindingFlags.NonPublic)!
            .GetValue(CombatManager.Instance);
        if (turnState != null)
        {
            turnState.GetType().GetProperty("IsInProgress", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)?
                .SetValue(turnState, true);
            turnState.GetType().GetProperty("IsStarting", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)?
                .SetValue(turnState, false);
        }

        player.Creature.SetMaxHpInternal(Math.Max(playerHp, 100));
        player.Creature.SetCurrentHpInternal(playerHp);
        enemy.SetMaxHpInternal(Math.Max(enemyHp, 100));
        enemy.SetCurrentHpInternal(enemyHp);

        return (run, cs, player, player.Creature, enemy);
    }

    private static void ApplyPowerSync(PowerModel power, Creature target, decimal amount, Creature? applier)
    {
        PowerCmd.Apply(new BlockingPlayerChoiceContext(), power, target, amount, applier, null, silent: true)
            .GetAwaiter().GetResult();
        HeadlessBootstrap.SyncCtx.Pump();
    }

    // Declared in AbstractModelSubtypes, with no grant site in v0.115.0.
    // Install via the native command and exercise the actual hooks. These are not run witnesses.
    internal static JsonObject ProbeUngrantedPowers()
    {
        var health = new RunHealth();
        var probes = new JsonObject();
        static void Complete(Task task)
        {
            HeadlessBootstrap.SyncCtx.Pump();
            if (!task.IsCompleted) throw new InvalidOperationException("Suspended isolated power probe");
            task.GetAwaiter().GetResult();
        }
        static void Check(bool ok, string id)
        {
            if (!ok) throw new InvalidOperationException($"Unexpected isolated power behavior: {id}");
        }
        {
            var (_, cs, player, owner, target) = MakeBasicCombat(launch: true);
            var card = cs.CreateCard<DefendIronclad>(player);
            var play = new CardPlay
            {
                Card = card, Player = player, Target = null, ResultPile = PileType.Discard,
                Resources = new ResourceInfo { EnergySpent = 1, EnergyValue = 1, StarsSpent = 0, StarValue = 0 },
                IsAutoPlay = false, PlayIndex = 0, PlayCount = 1
            };
            ApplyPowerSync(ModelDb.Power<GravityPower>().ToMutable(), owner, 4, owner);
            Complete(Hook.BeforeCardPlayed(cs, play));
            ApplyPowerSync(ModelDb.Power<GravityPower>().ToMutable(), owner, 3, owner);
            int stacked = owner.GetPowerAmount<GravityPower>();
            int hp = target.CurrentHp;
            Complete(Hook.AfterCardPlayed(cs, new BlockingPlayerChoiceContext(), play));
            int loss = hp - target.CurrentHp;
            Complete(Hook.AfterSideTurnEnd(cs, CombatSide.Player, [owner]));
            Check(stacked == 7 && loss == 4 && !owner.HasPower<GravityPower>(),
                $"GravityPower stacked={stacked} loss={loss} remaining={owner.GetPowerAmount<GravityPower>()}");
            probes[ModelDb.Power<GravityPower>().Id.Entry] =
                new JsonObject { ["stack"] = stacked, ["captured_damage"] = loss, ["expired"] = !owner.HasPower<GravityPower>() };
        }
        {
            var (run, cs, _, target, owner) = MakeBasicCombat(launch: true);
            var ally = cs.CreateCreature((MonsterModel)ModelDb.Monster<BigDummy>().ToMutable(), CombatSide.Enemy, null);
            cs.AddCreature(ally);
            decimal Damage(Creature from, ValueProp props) =>
                Hook.ModifyDamage(run, cs, target, from, 10, props, null, null,
                    ModifyDamageHookType.All, CardPreviewMode.None, out _);
            decimal baseline = Damage(ally, ValueProp.Move);
            ApplyPowerSync(ModelDb.Power<LeadershipPower>().ToMutable(), owner, 3, owner);
            decimal other = Damage(ally, ValueProp.Move);
            decimal self = Damage(owner, ValueProp.Move);
            decimal unpowered = Damage(ally, ValueProp.Unpowered);
            Check(baseline == 10 && other == 13 && self == 10 && unpowered == 10, nameof(LeadershipPower));
            probes[ModelDb.Power<LeadershipPower>().Id.Entry] =
                new JsonObject { ["baseline"] = baseline, ["ally"] = other, ["self"] = self, ["unpowered"] = unpowered };
        }
        {
            var (_, cs, _, caster, victim) = MakeBasicCombat(launch: true);
            ApplyPowerSync(ModelDb.Power<MagicBombPower>().ToMutable(), victim, 5, caster);
            ApplyPowerSync(ModelDb.Power<MagicBombPower>().ToMutable(), victim, 7, caster);
            int instances = victim.GetPowerInstances<MagicBombPower>().Count();
            int hp = victim.CurrentHp;
            Complete(Hook.AfterSideTurnEnd(cs, CombatSide.Player, [caster]));
            Check(victim.CurrentHp == hp && instances == 2, nameof(MagicBombPower));
            Complete(Hook.AfterSideTurnEnd(cs, CombatSide.Enemy, [victim]));
            int loss = hp - victim.CurrentHp;
            Check(loss == 12 && !victim.HasPower<MagicBombPower>(), nameof(MagicBombPower));
            probes[ModelDb.Power<MagicBombPower>().Id.Entry] = new JsonObject
                { ["instances"] = instances, ["damage"] = loss, ["expired"] = !victim.HasPower<MagicBombPower>() };
        }
        {
            var (_, cs, player, owner, enemy) = MakeBasicCombat(launch: true);
            ApplyPowerSync(ModelDb.Power<NoEnergyGainPower>().ToMutable(), owner, 1, enemy);
            int energy = player.PlayerCombatState!.Energy;
            Complete(PlayerCmd.GainEnergy(3, player));
            int blocked = player.PlayerCombatState.Energy - energy;
            Complete(Hook.AfterSideTurnEnd(cs, CombatSide.Player, [owner]));
            Complete(PlayerCmd.GainEnergy(3, player));
            int restored = player.PlayerCombatState.Energy - energy;
            Check(blocked == 0 && restored == 3 && !owner.HasPower<NoEnergyGainPower>(), nameof(NoEnergyGainPower));
            probes[ModelDb.Power<NoEnergyGainPower>().Id.Entry] =
                new JsonObject { ["while_active"] = blocked, ["after_expiry"] = restored };
        }
        HeadlessBootstrap.SyncCtx.Pump();
        var receipt = health.Capture();
        Check(receipt["healthy"]!.GetValue<bool>(), receipt.ToJsonString());
        return new JsonObject
        {
            ["schema"] = "sts2.ungranted-powers.v1", ["identity"] = HeadlessBootstrap.CaptureIdentity(),
            ["health"] = receipt, ["probes"] = probes
        };
    }

    private static string EvalDmgPipe(string[] fields)
    {
        int baseDmg = ParseI32(fields[1]);
        int mask = ParseI32(fields[2]);
        int str = ParseI32(fields[3]);
        bool vuln = ParseI32(fields[4]) == 1;
        bool phrog = ParseI32(fields[5]) == 1;
        bool weak = ParseI32(fields[6]) == 1;
        int lateMulS2 = ParseI32(fields[7]);
        int capVal = ParseI32(fields[8]);

        var mod = (ProbeDamageModifier)ModelDb.Modifier<ProbeDamageModifier>().MutableClone();
        mod.LateMultiplier = lateMulS2 / 100m;
        mod.CapValue = capVal;

        var (run, cs, player, dealer, target) = MakeBasicCombat(modifiers: new ModifierModel[] { mod });
        mod.CapTarget = target;

        if (phrog)
            player.AddRelicInternal((RelicModel)ModelDb.Relic<PaperPhrog>().ToMutable(), -1, silent: true);
        if (str != 0)
            ApplyPowerSync((PowerModel)ModelDb.Power<StrengthPower>().ToMutable(), dealer, str, dealer);
        if (weak)
            ApplyPowerSync((PowerModel)ModelDb.Power<WeakPower>().ToMutable(), dealer, 1m, target);
        if (vuln)
            ApplyPowerSync((PowerModel)ModelDb.Power<VulnerablePower>().ToMutable(), target, 1m, dealer);

        decimal d = Hook.ModifyDamage(
            run, cs, target, dealer, baseDmg, (ValueProp)mask,
            cardSource: null, cardPlay: null,
            ModifyDamageHookType.All, CardPreviewMode.None, out _);
        long trunc = (long)decimal.Truncate(d);
        return $"{trunc}|{FormatDecMatchesLean(d)}";
    }

    private static string EvalBlkPipe(string[] fields)
    {
        int baseBlk = ParseI32(fields[1]);
        int mask = ParseI32(fields[2]);
        int dex = ParseI32(fields[3]);
        bool frail = ParseI32(fields[4]) == 1;

        var (_, cs, player, target, enemy) = MakeBasicCombat();
        if (dex != 0)
            ApplyPowerSync((PowerModel)ModelDb.Power<DexterityPower>().ToMutable(), target, dex, target);
        if (frail)
            ApplyPowerSync((PowerModel)ModelDb.Power<FrailPower>().ToMutable(), target, 1m, enemy);

        var props = (ValueProp)mask;
        CardModel? cardArg = props.IsCardOrMonsterMove()
            ? cs.CreateCard<DefendIronclad>(player)
            : null;
        decimal b = Hook.ModifyBlock(cs, target, baseBlk, props, cardArg, null, out _);
        long trunc = (long)decimal.Truncate(b);
        return $"{trunc}|{FormatDecMatchesLean(b)}";
    }

    private static string EvalCreatureDmg(string[] fields)
    {
        int tHp = ParseI32(fields[1]);
        int tBlk = ParseI32(fields[2]);
        int ostyHp = ParseI32(fields[3]);
        int mask = ParseI32(fields[4]);
        int rawDmg = ParseI32(fields[5]);
        bool intang = ParseI32(fields[6]) == 1;

        var (_, cs, player, target, dealer) = MakeBasicCombat(
            character: ModelDb.Character<Necrobinder>(),
            playerHp: tHp,
            enemyHp: 50);

        if (tBlk > 0) target.GainBlockInternal(tBlk);
        if (intang)
            ApplyPowerSync((PowerModel)ModelDb.Power<IntangiblePower>().ToMutable(), target, 1m, target);

        Creature? osty = null;
        if (ostyHp > 0)
        {
            OstyCmd.Summon(new BlockingPlayerChoiceContext(), player, ostyHp, null).GetAwaiter().GetResult();
            HeadlessBootstrap.SyncCtx.Pump();
            osty = player.Osty;
            if (osty != null)
            {
                osty.SetMaxHpInternal(Math.Max(ostyHp, 100));
                osty.SetCurrentHpInternal(ostyHp);
            }
        }

        var results = CreatureCmd.Damage(
            new BlockingPlayerChoiceContext(), target, rawDmg, (ValueProp)mask, dealer, null, null)
            .GetAwaiter().GetResult().ToList();
        HeadlessBootstrap.SyncCtx.Pump();

        int finalTHp = target.CurrentHp;
        int finalTBlk = target.Block;
        int finalOstyHp = osty != null ? osty.CurrentHp : 0;
        int totalUnblk = results.Sum(r => r.UnblockedDamage);
        int totalBlk = results.Sum(r => r.BlockedDamage);
        int totalOver = results.Sum(r => r.OverkillDamage);
        int tKilled = results.Any(r => r.Receiver == target && r.WasTargetKilled) ? 1 : 0;
        int oKilled = osty != null && results.Any(r => r.Receiver == osty && r.WasTargetKilled) ? 1 : 0;

        return $"{finalTHp},{finalTBlk},{finalOstyHp},{totalUnblk},{totalBlk},{totalOver},{tKilled},{oKilled}";
    }

    private static string EvalPowerStack(string[] fields)
    {
        int existAmt = ParseI32(fields[1]);
        int applyAmt = ParseI32(fields[2]);
        bool isSingle = ParseI32(fields[3]) == 1;
        bool allowNeg = ParseI32(fields[4]) == 1;
        int artAmt = ParseI32(fields[5]);
        bool isDebuff = ParseI32(fields[6]) == 1;

        var (_, _, _, target, applier) = MakeBasicCombat();
        Type pType = SelectProbePowerType(isSingle, allowNeg, isDebuff);
        ModelId pid = ModelDb.GetId(pType);

        if (existAmt != 0)
        {
            var existing = (PowerModel)ModelDb.GetById<PowerModel>(pid).ToMutable();
            ApplyPowerSync(existing, target, existAmt, applier);
        }
        if (artAmt > 0)
            ApplyPowerSync((PowerModel)ModelDb.Power<ArtifactPower>().ToMutable(), target, artAmt, target);

        var applied = (PowerModel)ModelDb.GetById<PowerModel>(pid).ToMutable();
        ApplyPowerSync(applied, target, applyAmt, applier);

        PowerModel? pAfter = target.Powers.FirstOrDefault(p => p.Id == pid);
        int finalAmt = pAfter?.Amount ?? 0;
        int removed = pAfter == null ? 1 : 0;
        int artRem = target.GetPowerAmount<ArtifactPower>();
        return $"{finalAmt},{removed},{artRem}";
    }

    private static string EvalCardCost(string[] fields)
    {
        int baseCost = ParseI32(fields[1]);
        bool costsX = ParseI32(fields[2]) == 1;
        int energy = ParseI32(fields[3]);
        int stars = ParseI32(fields[4]);
        int starCost = ParseI32(fields[5]);
        int modType = ParseI32(fields[6]);
        int modAmt = ParseI32(fields[7]);
        bool excessStars = ParseI32(fields[8]) == 1;
        int hookDelta = ParseI32(fields[9]);

        var mod = (ProbeCostModifier)ModelDb.Modifier<ProbeCostModifier>().MutableClone();
        mod.HookDelta = hookDelta;
        mod.ExcessStars = excessStars;

        var (_, cs, player, _, _) = MakeBasicCombat(
            character: ModelDb.Character<Regent>(),
            modifiers: new ModifierModel[] { mod });

        PlayerCombatState pcs = player.PlayerCombatState!;
        pcs.Energy = energy;
        pcs.Stars = stars;

        CardModel card = cs.CreateCard<StrikeIronclad>(player);
        // Set exact canonical/base/X energy cost & star cost matching CARD_COST vector parameters.
        var ec = new CardEnergyCost(card, baseCost, costsX);
        if (modType == 1) ec.SetThisCombat(modAmt);
        else if (modType == 2) ec.AddThisCombat(modAmt);
        typeof(CardModel).GetField("_energyCost", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(card, ec);
        typeof(CardModel).GetProperty("BaseStarCost", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic)!
            .SetValue(card, starCost);
        pcs.Hand.AddInternal(card);

        int eff = costsX ? energy : card.EnergyCost.GetWithModifiers(CostModifiers.All);
        bool ok = pcs.HasEnoughResourcesFor(card, out _);
        // CardModel.cs:1998–2010 returns requested amounts before LoseEnergy/LoseStars
        // clamp balances. For unaffordable vectors this is a counterfactual payment
        // on a disposable combat, not evidence that PlayCardAction would be legal.
        var (eReq, sReq) = card.SpendResources().GetAwaiter().GetResult();
        return $"{eff},{(ok ? 1 : 0)},{eReq},{sReq}";
    }

    internal static JsonObject ProbeTsvFiles(
        IEnumerable<string> paths,
        string? exportVerifiedTsvPath = null,
        string? provenanceJsonPath = null)
    {
        var pathList = paths.ToList();
        var byFamily = new Dictionary<string, (int Match, int Mismatch, int Skipped)>();
        var exportedCounts = new Dictionary<string, int>();
        var exportedLines = exportVerifiedTsvPath != null ? new List<string>() : null;
        var mismatchSamplesPerFamily = new Dictionary<string, int>();
        var mismatches = new JsonArray();
        int totalMatched = 0, totalMismatched = 0, totalSkipped = 0;

        foreach (string path in pathList)
        {
            string[] lines = File.ReadAllLines(path);
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i];
                if (string.IsNullOrWhiteSpace(line)) continue;
                int tab = line.IndexOf('\t');
                if (tab < 0) continue;
                string expected = line[..tab];
                string input = line[(tab + 1)..];
                string fam = input.Split('\t')[0];

                if (fam is not ("RNG_SEQ" or "RNG_SHUFFLE" or "RARITY_ODDS" or "QUEUE_SET"
                    or "DMG_PIPE" or "BLK_PIPE" or "CREATURE_DMG" or "POWER_STACK" or "CARD_COST"))
                    continue;

                string status, actual;
                try
                {
                    (status, actual) = EvalMicroLine(input);
                }
                catch (Exception ex)
                {
                    status = "ok";
                    actual = $"EXCEPTION:{ex.GetType().Name}:{ex.Message}";
                }
                byFamily.TryGetValue(fam, out var cur);
                if (status != "ok")
                {
                    cur.Skipped++;
                    totalSkipped++;
                }
                else
                {
                    if (exportedLines != null)
                    {
                        if (actual.StartsWith("EXCEPTION:", StringComparison.Ordinal))
                            throw new InvalidOperationException($"Cannot export micro vector with native exception at {path}:{i + 1}: {actual}");
                        exportedLines.Add($"{actual}\t{input}");
                        exportedCounts[fam] = exportedCounts.GetValueOrDefault(fam) + 1;
                    }
                    if (actual == expected)
                    {
                        cur.Match++;
                        totalMatched++;
                    }
                    else
                    {
                        cur.Mismatch++;
                        totalMismatched++;
                        mismatchSamplesPerFamily.TryGetValue(fam, out int famSamples);
                        if (famSamples < 10)
                        {
                            mismatchSamplesPerFamily[fam] = famSamples + 1;
                            mismatches.Add(new JsonObject
                            {
                                ["file"] = Path.GetFileName(path),
                                ["line"] = i + 1,
                                ["family"] = fam,
                                ["input"] = input,
                                ["tsv_expected"] = expected,
                                ["native_actual"] = actual
                            });
                        }
                    }
                }
                byFamily[fam] = cur;
            }
        }

        var famObj = new JsonObject();
        foreach (var kv in byFamily.OrderBy(k => k.Key, StringComparer.Ordinal))
        {
            famObj[kv.Key] = new JsonObject
            {
                ["matched"] = kv.Value.Match,
                ["mismatched"] = kv.Value.Mismatch,
                ["skipped"] = kv.Value.Skipped
            };
        }

        JsonObject identity = HeadlessBootstrap.CaptureIdentity();
        JsonObject report = new()
        {
            ["schema"] = "sts2.micro-probe-audit.v1",
            ["card_cost_source"] = "HasEnoughResourcesFor + SpendResources (requested amounts, not balance deltas)",
            ["synthetic_skips"] = "QUEUE_SET is a Lean API matrix, not an engine observation",
            ["identity"] = identity,
            ["total_matched"] = totalMatched,
            ["total_mismatched"] = totalMismatched,
            ["total_skipped"] = totalSkipped,
            ["by_family"] = famObj,
            ["sample_mismatches"] = mismatches
        };

        if (exportVerifiedTsvPath != null && exportedLines != null)
        {
            string fullOut = Path.GetFullPath(exportVerifiedTsvPath);
            string? outDir = Path.GetDirectoryName(fullOut);
            if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);
            string content = string.Join("\n", exportedLines) + "\n";
            byte[] utf8Bytes = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(content);
            File.WriteAllBytes(fullOut, utf8Bytes);
            string outputSha256 = Convert.ToHexString(SHA256.HashData(utf8Bytes)).ToLowerInvariant();

            string provPath = provenanceJsonPath ?? Path.ChangeExtension(fullOut, ".provenance.json");
            var expFamObj = new JsonObject();
            foreach (var kv in exportedCounts.OrderBy(k => k.Key, StringComparer.Ordinal))
                expFamObj[kv.Key] = kv.Value;

            JsonObject provIdentity = (JsonObject)identity.DeepClone();
            if (provIdentity["runtime"] is JsonObject rt && rt["dll_path"] != null)
                rt["dll_path"] = Path.GetFileName(rt["dll_path"]!.GetValue<string>());

            var prov = new JsonObject
            {
                ["schema"] = "sts2.micro-corpus-provenance.v1",
                ["corpus_file"] = Path.GetFileName(fullOut),
                ["output_sha256"] = outputSha256,
                ["total_vectors"] = exportedLines.Count,
                ["changed_from_input_count"] = totalMismatched,
                ["source_inputs"] = new JsonArray(pathList.Select(p => JsonValue.Create(p)).ToArray()),
                ["by_family"] = expFamObj,
                ["oracle_identity"] = provIdentity
            };
            File.WriteAllText(
                provPath,
                prov.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n",
                new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));

            report["exported_tsv"] = fullOut;
            report["exported_provenance"] = Path.GetFullPath(provPath);
            report["exported_vectors"] = exportedLines.Count;
            report["exported_sha256"] = outputSha256;
        }

        return report;
    }
}
