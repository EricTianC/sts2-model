using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private const int PlayerCreatureId = 101;
    private const int EnemyCreatureId = 200;
    private const ValuePropFlags UnpoweredDamage = ValuePropFlags.Unpowered;
    private const int MaxCardsInHand = 10;
    private const uint PanachePlayCount = 5;
    private const int WahMelody = 1, ChoMelody = 2, KiMelody = 4;

    private static void SnapshotTurnStartPowers(TSimState st, int side)
    {
        foreach (var creature in st.Creatures)
            if (creature.Side == side)
                foreach (var power in creature.Powers)
                    power.AmountOnTurnStart = power.Amt;
    }

    private static bool IsTurnAttackCountRelic(string entry) => entry is "SHURIKEN" or "KUNAI" or "ORNAMENTAL_FAN";

    private static void ResetWireTurnRelics(TPlayer player, bool ownerStartsTurn = false, bool ownerParticipates = false)
    {
        for (int i = 0; i < player.Relics.Count; i++)
        {
            var relic = player.Relics[i];
            if (relic.IsMelted) continue;
            if (relic.Counter > 0 && relic.Entry is ("MINI_REGENT" or "REGALITE"))
                player.Relics[i] = relic with { Counter = 0 };
            else if (relic.Counter == 1 && relic.Entry is ("ORICHALCUM" or "FAKE_ORICHALCUM"))
                player.Relics[i] = relic with { Counter = 0 };
            else if (ownerStartsTurn && IsTurnAttackCountRelic(relic.Entry) && relic.Counter != 0)
                player.Relics[i] = relic with { Counter = 0 };
            else if (ownerStartsTurn && relic.Entry == "POCKETWATCH")
                player.Relics[i] = relic with { Counter = 0, PocketwatchPlayedLastTurn = (uint)Math.Max(0, relic.Counter) };
            else if (ownerParticipates && relic.Counter != 0 && relic.Entry is ("DEMON_TONGUE" or "BEATING_REMNANT"))
                player.Relics[i] = relic with { Counter = 0 };
        }
    }

    private static void ResetWireCombatRelics(TPlayer player, bool afterCombat)
    {
        for (int i = 0; i < player.Relics.Count; i++)
        {
            var relic = player.Relics[i];
            if (relic.IsMelted) continue;
            if (relic.Entry is "METRONOME" or "BURNING_STICKS" or "KUSARIGAMA" ||
                (afterCombat ? relic.Entry == "THROWING_AXE" : relic.Entry == "LETTER_OPENER"))
            {
                if (relic.Counter != 0) player.Relics[i] = relic with { Counter = 0 };
            }
            else if (afterCombat && relic.Entry is ("SHURIKEN" or "KUNAI") && relic.Counter != 0)
                player.Relics[i] = relic with { Counter = 0 };
            else if (afterCombat && relic.Entry == "JOSS_PAPER" && relic.JossPaperEtherealCount != 0)
                player.Relics[i] = relic with { JossPaperEtherealCount = 0 };
            else if (afterCombat && relic.Entry == "POCKETWATCH")
                player.Relics[i] = relic with { Counter = 0, PocketwatchPlayedLastTurn = 0 };
        }
    }

    private static void CaptureWireTurnEndRelics(TPlayer player, TCreature owner)
    {
        if (owner.Block != 0) return;
        for (int i = 0; i < player.Relics.Count; i++)
        {
            var relic = player.Relics[i];
            if (!relic.IsMelted && relic.Entry is ("ORICHALCUM" or "FAKE_ORICHALCUM"))
                player.Relics[i] = relic with { Counter = 1 };
        }
    }

    private static void RunWireTurnEndRelics(TSimState st, TPlayer player, TCreature owner, bool after)
    {
        if (owner.Hp <= 0) return;
        for (int i = 0, count = player.Relics.Count; i < count; i++)
        {
            var relic = player.Relics[i];
            if (relic.IsMelted) continue;
            switch (relic.Entry)
            {
                case "ORICHALCUM" or "FAKE_ORICHALCUM" when !after && relic.Counter == 1:
                    player.Relics[i] = relic with { Counter = 0 };
                    WireGainBlock(st, owner.Id, relic.Entry == "ORICHALCUM" ? 6m : 3m, ValuePropFlags.Unpowered);
                    break;
                case "CLOAK_CLASP" when !after && player.Hand.Count > 0:
                    WireGainBlock(st, owner.Id, player.Hand.Count, ValuePropFlags.Unpowered);
                    break;
                case "RIPPLE_BASIN" when !after && !FinishedAttackThisTurn(st, player):
                    WireGainBlock(st, owner.Id, 4m, ValuePropFlags.Unpowered);
                    break;
                case "SCREAMING_FLAGON" when !after && player.Hand.Count == 0:
                    ExecuteDamageHits(st, owner.Id, "AllEnemies", null, 20m, 1, UnpoweredDamage, null);
                    break;
                case "KUSARIGAMA" when after && relic.Counter != 0:
                    player.Relics[i] = relic with { Counter = 0 };
                    break;
                case "LUNAR_PASTRY" when after:
                    GainStars(st, player, 1);
                    break;
                case "PARRYING_SHIELD" when after && owner.Block >= 10:
                    if (RandomLivingEnemy(st) is { } shieldTarget)
                        TApplyDamageHit(st, owner.Id, shieldTarget.Id, 6m, UnpoweredDamage);
                    break;
                case "JOSS_PAPER" when after:
                    CountWireJossExhausts(st, player, i, relic with { JossPaperEtherealCount = 0 },
                        relic.JossPaperEtherealCount);
                    break;
                case "OBSIDIAN_VICE" when !after && player.Hand.Count > 0:
                    if (RandomLivingEnemy(st) is { } viceTarget)
                        TApplyDamageHit(st, owner.Id, viceTarget.Id, player.Hand.Count, UnpoweredDamage);
                    break;
            }
        }
    }

    private static void DispatchWireBlockBroken(TSimState st, TCreature target, TCreature? dealer)
    {
        if (target.Pid.HasValue || (dealer?.Pid ?? dealer?.PetOwnerId) is not int pid ||
            st.FindP(pid) is not { } owner || !owner.HasRelic("HAND_DRILL")) return;
        WireApplyPower(st, target.Id, "VULNERABLE_POWER", true, false, 2m, applier: owner.Cid);
    }

    private static void LoseWireBlock(TSimState st, TCreature target, int amount, TCreature? dealer)
    {
        if (amount <= 0 || target.Hp <= 0 || target.Block == 0 || !CanRunCombatEffect(st)) return;
        target.Block = Math.Max(0, target.Block - amount);
        if (target.Block == 0) DispatchWireBlockBroken(st, target, dealer);
    }

    private static void PrepareWireSideTurn(TSimState st, int side)
    {
        SnapshotTurnStartPowers(st, side);
        foreach (var creature in st.Creatures)
            if (creature.Side == side)
                foreach (var power in creature.Powers)
                    if (power.Entry == "YAH_POWER") power.YahTriggered = false;
                    else if (power.Entry == "LULLABY_POWER") power.LullabyTriggered = false;
        foreach (var player in st.Players)
            if (st.FindC(player.Cid) is { } owner && owner.Side == side)
                ResetWireTurnRelics(player, ownerStartsTurn: owner.Hp > 0, ownerParticipates: true);
        if (side == 1)
            foreach (var p in st.Players)
            {
                if (p.TurnNumber > 1 || st.FindC(p.Cid) is not { Hp: > 0 }) continue;
                foreach (var relic in p.Relics)
                {
                    if (relic.IsMelted) continue;
                    var (entry, amount) = relic.Entry switch
                    {
                        "BAG_OF_MARBLES" => ("VULNERABLE_POWER", 1),
                        "RED_MASK" => ("WEAK_POWER", 1),
                        "TWISTED_FUNNEL" => ("POISON_POWER", 4),
                        _ => ("", 0)
                    };
                    if (amount == 0) continue;
                    foreach (var enemy in st.Creatures)
                        if (enemy.Side == 2 && enemy.Hp > 0)
                            WireApplyPower(st, enemy.Id, entry, true, false, amount, applier: p.Cid);
                }
            }
        foreach (var creature in st.Creatures)
        {
            if (creature.Side != side || creature.HasPower("BARRICADE_POWER") || creature.HasPower("BLUR_POWER"))
                continue;
            var owner = creature.Pid is int pid ? st.FindP(pid) : null;
            if (side == 1 && owner?.TurnNumber == 1) continue;
            if (owner?.HasRelic("STURDY_CLAMP") == true)
                LoseWireBlock(st, creature, creature.Block - 10, null);
            else creature.Block = 0;
        }
        foreach (var creature in st.Creatures)
            if (creature.Side == side)
                for (int i = 0; i < creature.Powers.Count;)
                {
                    var power = creature.Powers[i];
                    if (power.Entry is "BLOCK_NEXT_TURN_POWER" or "SELF_FORMING_CLAY_POWER")
                    {
                        WireGainBlock(st, creature.Id, power.Amt, ValuePropFlags.Unpowered);
                        creature.Powers.RemoveAt(i);
                    }
                    else i++;
                }
        if (side == 1)
            foreach (var p in st.Players)
            {
                if (p.TurnNumber == 2 && p.HasRelic("HORN_CLEAT"))
                    WireGainBlock(st, p.Cid, 14m, ValuePropFlags.Unpowered);
                if (p.TurnNumber == 3 && p.HasRelic("CAPTAINS_WHEEL"))
                    WireGainBlock(st, p.Cid, 18m, ValuePropFlags.Unpowered);
            }
    }

    private static bool IsSneckoEye(string entry) => entry is "SNECKO_EYE" or "FAKE_SNECKO_EYE";

    private static void RunWireAfterCombatRoomEntered(TSimState st)
    {
        foreach (var p in st.Players)
            for (int i = 0; i < p.Relics.Count; i++)
            {
                var relic = p.Relics[i];
                if (!relic.IsMelted && relic.Counter != 0 && relic.Entry is ("PERMAFROST" or "THROWING_AXE" or "LAVA_LAMP"))
                    p.Relics[i] = relic with { Counter = 0 };
            }
    }

    private static void RunWireCombatOpeningHooks(TSimState st)
    {
        RunWireAfterCombatRoomEntered(st);
        foreach (var p in st.Players) ResetWireCombatRelics(p, afterCombat: false);
        foreach (var p in st.Players)
            foreach (var relic in p.Relics)
            {
                if (relic.IsMelted) continue;
                if (IsSneckoEye(relic.Entry))
                {
                    WireApplyPower(st, p.Cid, "CONFUSED_POWER", true, false, 1m, isSingle: true, applier: p.Cid);
                    continue;
                }
                var (power, amount, allowNegative) = relic.Entry switch
                {
                    "VAJRA" => ("STRENGTH_POWER", 1, true),
                    "ODDLY_SMOOTH_STONE" => ("DEXTERITY_POWER", 1, true),
                    "BRONZE_SCALES" => ("THORNS_POWER", 3, false),
                    "DATA_DISK" => ("FOCUS_POWER", 1, true),
                    "RINGING_TRIANGLE" => ("RETAIN_HAND_POWER", 1, false),
                    _ => ("", 0, false)
                };
                if (amount > 0) WireApplyPower(st, p.Cid, power, false, allowNegative, amount, applier: p.Cid);
            }
        foreach (var p in st.Players)
            foreach (var relic in p.Relics)
            {
                if (relic.IsMelted) continue;
                switch (relic.Entry)
                {
                    case "ANCHOR": WireGainBlock(st, p.Cid, 10m, ValuePropFlags.Unpowered); break;
                    case "FAKE_ANCHOR": WireGainBlock(st, p.Cid, 4m, ValuePropFlags.Unpowered); break;
                    case "BOUND_PHYLACTERY": SummonOsty(st, p, 1m); break;
                    case "PHYLACTERY_UNBOUND": SummonOsty(st, p, 5m); break;
                }
            }
    }

    private static void OpenWireCombat(TSimState st)
    {
        RunWireCombatOpeningHooks(st);
        PrepareWireSideTurn(st, 1);
        foreach (var p in st.Players) SetupWirePlayerTurn(st, p);
        RunSideTurnStartLifecycle(st, 1);
    }

    // CombatManager.SetupPlayerTurn + ModifyHandDraw/ShouldPlayerResetEnergy.
    private static void SetupWirePlayerTurn(TSimState st, TPlayer player)
    {
        if (!st.IsInProgress || st.FindC(player.Cid) is not { Hp: > 0 } owner) return;
        int demesne = owner.GetPowerAmt("DEMESNE_POWER");
        int maxEnergy = player.BaseMaxEnergy + demesne + owner.GetPowerAmt("PYRE_POWER") +
            (player.HasRelic("BLESSED_ANTLER") ? 1 : 0);
        if (player.TurnNumber != 1 && player.HasRelic("ICE_CREAM")) player.Energy += maxEnergy;
        else player.Energy = maxEnergy;
        foreach (var power in owner.Powers.ToArray())
        {
            switch (power.Entry)
            {
                case "SPINNER_POWER":
                    for (int i = 0; i < power.Amt; i++) ChannelOrb(st, player, "glass");
                    break;
                case "ENERGY_NEXT_TURN_POWER":
                    GainEnergy(st, player, power.Amt);
                    owner.Powers.Remove(power);
                    break;
                case "STAR_NEXT_TURN_POWER":
                    GainStars(st, player, power.Amt);
                    owner.Powers.Remove(power);
                    break;
                case "RADIANCE_POWER":
                    GainEnergy(st, player, 1);
                    OracleModifyPowerAmount(st, owner.Id, power.InstId, -1);
                    break;
                case "LIGHTNING_ROD_POWER":
                    ChannelOrb(st, player, "lightning");
                    OracleModifyPowerAmount(st, owner.Id, power.InstId, -1);
                    break;
            }
        }
        if (player.TurnNumber != 1 && player.HasRelic("BOUND_PHYLACTERY"))
            SummonOsty(st, player, 1m);
        RunWireBeforeHandDraw(st, player, owner);
        decimal handDraw = 5m + owner.GetPowerAmt("MACHINE_LEARNING_POWER") + demesne;
        if (owner.HasPower("CLARITY_POWER")) handDraw++;
        for (int i = 0; i < owner.Powers.Count;)
        {
            var power = owner.Powers[i];
            if (power.Entry == "DRAW_CARDS_NEXT_TURN_POWER" && power.AmountOnTurnStart != 0)
            {
                handDraw += power.Amt;
                owner.Powers.RemoveAt(i);
            }
            else i++;
        }
        foreach (var relic in player.Relics)
        {
            if (relic.IsMelted) continue;
            handDraw += relic.Entry switch
            {
                "RING_OF_THE_SNAKE" or "BAG_OF_PREPARATION" when player.TurnNumber <= 1 => 2m,
                "RING_OF_THE_DRAKE" when player.TurnNumber <= 3 => 2m,
                "POCKETWATCH" when player.TurnNumber > 1 && relic.PocketwatchPlayedLastTurn <= 3 => 3m,
                "PAELS_BLOOD" => 1m,
                "FIDDLE" => 2m,
                "SNECKO_EYE" => 2m,
                _ => 0m
            };
        }

        if (player.TurnNumber == 1)
        {
            var pile = player.Draw;
            var toBottom = pile.FindAll(card => card.Imbued);
            foreach (var card in toBottom)
            {
                pile.Remove(card);
                pile.Add(card);
            }
            var innate = pile.FindAll(card => card.Innate && !card.Imbued);
            foreach (var card in innate)
            {
                pile.Remove(card);
                pile.Insert(0, card);
            }
            handDraw = Math.Min(Math.Max(handDraw, innate.Count), MaxCardsInHand);
        }
        WireDrawCards(st, player, handDraw, fromHandDraw: true);
        for (int i = 0; i < owner.Powers.Count;)
        {
            var power = owner.Powers[i];
            if (power.Entry == "HIBERNATE_POWER")
            {
                OracleModifyPowerAmount(st, owner.Id, power.InstId, -1);
                if (power.Amt <= 0) continue;
            }
            else if (power.Entry == "LOOP_POWER")
            {
                for (int repeat = 0; repeat < power.Amt && player.Orbs.Count != 0 && CanRunCombatEffect(st); repeat++)
                    OracleApplyOrbPassive(st, player, player.Orbs[0]);
            }
            else if (power.Entry == "SUMMON_NEXT_TURN_POWER" && power.AmountOnTurnStart != 0)
            {
                SummonOsty(st, player, power.Amt);
                owner.Powers.RemoveAt(i);
                continue;
            }
            i++;
        }
        if (player.TurnNumber > 1 && player.Orbs.Count > 0 && player.HasRelic("EMOTION_CHIP") && CanRunCombatEffect(st))
        {
            int previous = player.TurnNumber - 1;
            if (player.LastNonFullyBlockedTurn == previous || player.EarlierNonFullyBlockedTurn == previous)
            {
                foreach (var orb in player.Orbs)
                    if (CanRunCombatEffect(st)) OracleTriggerOrbPassiveWithFocus(st, player, orb);
            }
            else if (!st.HistoryComplete && previous <= player.LoadedDuringTurn)
                throw new WireReplayRejected($"missing previous player turn damage history for Emotion Chip (player {player.Pid})");
        }
        if (player.TurnNumber <= 1 && owner.Hp > 0 && CanRunCombatEffect(st))
            foreach (var relic in player.Relics)
                if (!relic.IsMelted)
                {
                    if (relic.Entry == "BLOOD_VIAL") Heal(st, owner.Id, 2m);
                    else if (relic.Entry == "FAKE_BLOOD_VIAL") Heal(st, owner.Id, 1m);
                    else if (relic.Entry == "BATH_TOWEL") Heal(st, owner.Id, 8m);
                }
    }

    private static void RunWireBeforeHandDraw(TSimState st, TPlayer player, TCreature owner)
    {
        if (!CanRunCombatEffect(st)) return;
        for (int i = 0; i < owner.GetPowerAmt("SENTRY_MODE_POWER") && st.IsInProgress; i++)
            AddGeneratedCards(st, player, "SWEEPING_GAZE", "hand", 1, "bottom");
        if (player.TurnNumber > 1) return;
        foreach (var relic in player.Relics)
        {
            if (relic.IsMelted) continue;
            switch (relic.Entry)
            {
                case "NINJA_SCROLL" when CanRunCombatEffect(st):
                    AddGeneratedCards(st, player, "SHIV", "hand", 3, "bottom");
                    break;
                case "FUNERARY_MASK" when player.TurnNumber == 1:
                    for (int i = 0; i < 3; i++)
                        AddGeneratedCards(st, player, "SOUL", "draw", 1, "random");
                    break;
                case "BLESSED_ANTLER" when player.TurnNumber == 1:
                    AddGeneratedCards(st, player, "DAZED", "draw", 3, "random");
                    break;
                case "RADIANT_PEARL" when player.TurnNumber == 1:
                    AddGeneratedCards(st, player, "LUMINESCE", "hand", 1, "bottom");
                    break;
                case "BIZARRE_LAMP" when st.IsInProgress:
                    var joy = MakeGeneratedCard("JOY", Tier2OracleData.GeneratedCardDefaults["JOY"],
                        player.Pid, st.NextInstanceId++);
                    var sadness = MakeGeneratedCard("SADNESS", Tier2OracleData.GeneratedCardDefaults["SADNESS"],
                        player.Pid, st.NextInstanceId++);
                    InsertGeneratedCard(st, player, player, joy, "hand", "bottom");
                    InsertGeneratedCard(st, player, player, sadness, "hand", "bottom");
                    break;
            }
        }
    }

    private static string EvalHandDraw(string[] fields)
    {
        static List<TRelic> Relics(string tags) => tags == "-" ? [] : tags.Split(',').Select(tag => tag switch
        {
            "ring" => new TRelic("RING_OF_THE_SNAKE"),
            "bag" => new TRelic("BAG_OF_PREPARATION"),
            "melted-bag" => new TRelic("BAG_OF_PREPARATION", true),
            "drake" => new TRelic("RING_OF_THE_DRAKE"),
            "blood" => new TRelic("PAELS_BLOOD"),
            "fiddle" => new TRelic("FIDDLE"),
            "ice" => new TRelic("ICE_CREAM"),
            "pyramid" => new TRelic("RUNIC_PYRAMID"),
            "watch" => new TRelic("POCKETWATCH"),
            "manual" or "melted-manual" => new TRelic("FENCING_MANUAL", tag == "melted-manual"),
            "vial" or "melted-vial" => new TRelic("BLOOD_VIAL", tag == "melted-vial"),
            "fake-vial" => new TRelic("FAKE_BLOOD_VIAL"),
            "ninja" or "melted-ninja" => new TRelic("NINJA_SCROLL", tag == "melted-ninja"),
            "mask" => new TRelic("FUNERARY_MASK"),
            "antler" or "melted-antler" => new TRelic("BLESSED_ANTLER", tag == "melted-antler"),
            "pearl" => new TRelic("RADIANT_PEARL"),
            "lamp" => new TRelic("BIZARRE_LAMP"),
            "towel" or "melted-towel" => new TRelic("BATH_TOWEL", tag == "melted-towel"),
            "snecko" => new TRelic("SNECKO_EYE"),
            "fake-snecko" => new TRelic("FAKE_SNECKO_EYE"),
            _ => throw new ArgumentException($"Unknown hand draw fixture relic: {tag}")
        }).ToList();
        static string Ids(List<TCard> cards) => cards.Count == 0 ? "-" : string.Join(',', cards.Select(c => c.InstId));
        static List<TPower> Powers(string[] f, int field) =>
            f.Length > field && int.TryParse(f[field], NumberStyles.None, CultureInfo.InvariantCulture, out int amount) && amount > 0
                ? [new TPower { Entry = "MACHINE_LEARNING_POWER", Amt = amount }]
                : [];
        var hand = int.TryParse(fields[4], NumberStyles.None, CultureInfo.InvariantCulture, out int handCount)
            ? new string('N', handCount)
            : fields[4];
        static TCard FixtureCard(char tag, int id)
        {
            if (tag is 'Q' or 'M')
                return new TCard { InstId = id, Entry = tag == 'Q' ? "DOUBT" : "SHAME",
                    CardType = "curse", Cost = -1, Unplayable = true };
            string? entry = tag switch
            {
                'U' => "BURN", 'V' => "VOID", 'D' => "DECAY",
                'F' => "INFECTION", 'T' => "TOXIC", 'C' => "BECKON", 'L' => "BAD_LUCK",
                'G' => "SWEEPING_GAZE",
                'J' => "DAZED",
                _ => null
            };
            if (entry != null) return MakeGeneratedCard(entry, Tier2OracleData.GeneratedCardDefaults[entry], 1, id);
            return new TCard { InstId = id, Ethereal = tag == 'E', Retain = tag == 'R',
                Innate = tag is 'I' or 'X', Imbued = tag is 'B' or 'X' };
        }

        var p = new TPlayer
        {
            Pid = 1, Cid = PlayerCreatureId, BaseMaxEnergy = 3, Energy = 2,
            TurnNumber = int.Parse(fields[1], CultureInfo.InvariantCulture), Relics = Relics(fields[2]),
            Hand = hand.Select((tag, idx) => FixtureCard(tag, idx + 101)).ToList(),
            Draw = fields[5] == "-" ? [] : fields[5].Select((tag, idx) => FixtureCard(tag, idx + 1)).ToList()
        };
        var other = new TPlayer { Pid = 2, Cid = 102, TurnNumber = 1, Relics = Relics(fields[3]) };
        var st = new TSimState
        {
            Players = [p, other],
            Side = fields.Length > 7 && fields[7] == "E" ? 2 : 1,
            ShuffleRng = DiffField(fields, 14) == "shuffle" ? new RngOracle(42) : null,
            CombatEnergyCostsRng = p.Relics.Exists(static relic => IsSneckoEye(relic.Entry)) ||
                other.Relics.Exists(static relic => IsSneckoEye(relic.Entry)) ? new RngOracle(43) : null,
            Creatures =
            [
                new TCreature { Id = p.Cid, Pid = p.Pid, MaxHp = 70, Side = 1, Powers = Powers(fields, 8),
                    Hp = DiffField(fields, 12, "-") == "-" ? 70 : DiffNat(fields, 12),
                    Block = fields.Length > 10 && fields[10] != "-" ? DiffNat(fields, 10) : 0 },
                new TCreature { Id = 102, Pid = 2, Hp = 70, MaxHp = 70, Side = 1, Powers = Powers(fields, 9) },
                new TCreature { Id = EnemyCreatureId, Side = 2, Hp = 80, MaxHp = 80 }
            ]
        };
        string powerFixture = DiffField(fields, 11, "-");
        if (powerFixture is not ("-" or "none")) st.Creatures[0].Powers.AddRange(ParseDiffPowers(powerFixture, 300));
        if (fields[6] is "OPEN" or "TURN")
        {
            if (fields[6] == "OPEN") RunWireCombatOpeningHooks(st);
            SnapshotTurnStartPowers(st, 1);
            SetupWirePlayerTurn(st, p);
        }
        else if (fields[6] == "START") OpenWireCombat(st);
        else if (fields[6] == "FLUSH") RunSideTurnEndLifecycle(st, 1);
        else WireDrawCards(st, p, int.Parse(fields[6], CultureInfo.InvariantCulture));
        var owner = st.Creatures[0];
        return $"{p.Energy}|{Ids(p.Hand)}|{Ids(p.Draw)}|{Ids(p.Discard)}|{Ids(p.Exhaust)}" +
            (fields.Length > 10 && fields[10] != "-" ? $"|{owner.Hp},{owner.Block}" : "") +
            (powerFixture != "-" ? $"|{FormatDiffPowers(owner.Powers)}" : "") +
            (DiffField(fields, 13) == "generated" ? $"|{GenerateProjection(p, 1000)}" : "") +
            (st.ShuffleRng is { } shuffle ? $"|{shuffle.Counter}" : "");
    }

    private static int HandEndDamage(string entry) => entry switch
    {
        "BURN" or "DECAY" => 2, "INFECTION" => 3, "TOXIC" => 5,
        "BECKON" => 6, "BAD_LUCK" => 13, _ => 0
    };

    private static string? HandEndDebuff(string entry) => entry switch
    {
        "DOUBT" => "WEAK_POWER", "SHAME" => "FRAIL_POWER", _ => null
    };

    private static bool HasHandEndEffect(TCard card) => HandEndDamage(card.Entry) != 0 || HandEndDebuff(card.Entry) != null;

    private static void CountWireJossExhausts(TSimState st, TPlayer player, int index, TRelic relic, long added)
    {
        const int threshold = 5;
        long count = Math.Max(0, relic.Counter) + added;
        player.Relics[index] = relic with { Counter = (int)(count % threshold) };
        if (count >= threshold) WireDrawCards(st, player, count / threshold);
    }

    private static bool ExhaustWireCard(TSimState st, TPlayer player, List<TCard>? origin, TCard card,
        bool causedByEthereal = false)
    {
        if (!CanRunCombatEffect(st)) return false;
        var cardPlayer = card.OwnerId == player.Pid ? player : st.FindP(card.OwnerId);
        if (cardPlayer == null || st.FindC(cardPlayer.Cid) is not { Hp: > 0 } owner ||
            !(origin?.Remove(card) ?? (player.Hand.Remove(card) || player.Draw.Remove(card) ||
                player.Discard.Remove(card) || player.Play.Remove(card)))) return false;
        cardPlayer.Exhaust.Add(card);
        cardPlayer.LastExhaust = st.TurnStamp();
        int relicCount = cardPlayer.Relics.Count;
        // Dark Embrace can cause a reshuffle that adds powers to this owner.
        int powerCount = owner.Powers.Count;
        for (int i = 0; i < powerCount; i++)
        {
            var power = owner.Powers[i];
            switch (power.Entry)
            {
                case "FEEL_NO_PAIN_POWER":
                    WireGainBlock(st, owner.Id, power.Amt, ValuePropFlags.Unpowered);
                    break;
                case "DARK_EMBRACE_POWER":
                    if (causedByEthereal) power.DarkEmbraceEtherealCount++;
                    else WireDrawCards(st, cardPlayer, power.Amt);
                    break;
            }
        }
        // Relic slots stay in acquisition order; callbacks can update their values.
        for (int i = 0; i < relicCount; i++)
        {
            var relic = cardPlayer.Relics[i];
            if (relic.IsMelted) continue;
            switch (relic.Entry)
            {
                case "CHARONS_ASHES":
                    foreach (var enemy in st.Creatures)
                        if (enemy.Side == 2 && enemy.Hp > 0)
                            TApplyDamageHit(st, owner.Id, enemy.Id, 3m, UnpoweredDamage);
                    break;
                case "BURNING_STICKS" when relic.Counter <= 0 && card.CardType == "skill":
                    cardPlayer.Relics[i] = relic with { Counter = 1 };
                    CloneCardToPile(st, cardPlayer, card, "hand");
                    break;
                case "JOSS_PAPER":
                    if (causedByEthereal)
                        cardPlayer.Relics[i] = relic with { JossPaperEtherealCount = relic.JossPaperEtherealCount + 1 };
                    else
                        CountWireJossExhausts(st, cardPlayer, i, relic, 1);
                    break;
                case "FORGOTTEN_SOUL":
                    if (RandomLivingEnemy(st) is { } target)
                        TApplyDamageHit(st, owner.Id, target.Id, 1m, UnpoweredDamage);
                    break;
            }
        }
        return true;
    }

    // DoTurnEnd exhausts unrelated Ethereal cards, then resolves cards with hand effects.
    private static void ResolveWireEndInHand(TSimState st, TPlayer player)
    {
        if (!CanRunCombatEffect(st) || st.FindC(player.Cid) is not { Hp: > 0 }) return;
        foreach (var card in player.Hand.Where(card => card.Ethereal && !HasHandEndEffect(card)).ToList())
            ExhaustWireCard(st, player, player.Hand, card, causedByEthereal: true);
        for (int i = 0; i < player.Hand.Count;)
        {
            var card = player.Hand[i];
            if (!HasHandEndEffect(card)) { i++; continue; }
            if (!CanRunCombatEffect(st) || st.FindC(player.Cid)?.Hp <= 0) break;
            player.Hand.RemoveAt(i);
            player.Play.Add(card);
            if (HandEndDebuff(card.Entry) is string entry)
            {
                var owner = st.FindC(player.Cid)!;
                bool alreadyHas = owner.HasPower(entry);
                WireApplyPower(st, owner.Id, entry, true, false, 1);
                if (!alreadyHas && owner.Powers.Find(pw => pw.Entry == entry) is { } applied)
                    applied.SkipNextDurationTick = true;
            }
            else
            {
                var props = ValuePropFlags.Move | ValuePropFlags.Unpowered;
                if (card.Entry is "BECKON" or "BAD_LUCK") props |= ValuePropFlags.Unblockable;
                TApplyDamageHit(st, player.Cid, player.Cid, HandEndDamage(card.Entry), props, card);
            }
            if (!CanRunCombatEffect(st) || st.FindC(player.Cid)?.Hp <= 0) break;
            if (card.Ethereal) ExhaustWireCard(st, player, player.Play, card, causedByEthereal: true);
            else
            {
                player.Play.Remove(card);
                player.Discard.Add(card);
            }
        }
    }

    private static void FlushWireHand(TSimState st, TPlayer player)
    {
        if (st.FindC(player.Cid) is not { Hp: > 0 } owner) return;
        if (!player.HasRelic("RUNIC_PYRAMID") && !owner.HasPower("RETAIN_HAND_POWER") &&
            !owner.HasPower("WELL_LAID_PLANS_POWER"))
        {
            player.Discard.AddRange(player.Hand.Where(card => !card.Retain));
            player.Hand.RemoveAll(card => !card.Retain);
        }
        if (player.Hand.Count == 0) return;
        foreach (var relic in player.Relics)
        {
            if (relic.IsMelted || relic.Entry != "BOOKMARK") continue;
            var candidates = player.Hand.FindAll(static card => !card.CostsX && card.CurrentCost > 0);
            SampleCombatCard(st, candidates)?.AddEnergyCost(-1, CostExpiry.Played);
        }
    }

    // TIMELINE_SEEK, TRACE_JSON, and both effect fixtures share combat phases.
    // The caller owns replay bookkeeping, including the checksum step ID.
    private static void RunRound(TSimState st, Action<TSimState, TCreature> runMonster)
    {
        if (!st.IsInProgress) return;
        RunSideTurnEndLifecycle(st, 1);
        if (!st.IsInProgress) return;
        st.Side = 2;
        PrepareWireSideTurn(st, 2);
        RunSideTurnStartLifecycle(st, 2);
        if (!st.IsInProgress) return;
        foreach (var enemy in st.Creatures.Where(c => c.Side == 2 && c.Hp > 0).ToArray())
        {
            if (enemy.Hp <= 0 || !st.Creatures.Contains(enemy)) continue;
            runMonster(st, enemy);
            TCheckWin(st);
            if (!st.IsInProgress) return;
        }
        RunSideTurnEndLifecycle(st, 2);
        if (!st.IsInProgress) return;
        foreach (var p in st.Players) p.TurnNumber++;
        st.RoundNumber++;
        st.Side = 1;
        PrepareWireSideTurn(st, 1);
        foreach (var p in st.Players) SetupWirePlayerTurn(st, p);
        RunSideTurnStartLifecycle(st, 1);
    }

    private static void LogMove(TCreature enemy, string move)
    {
        enemy.MoveId = move;
        enemy.StateLog.Add(move);
    }

    private static void RunTier1Monster(TSimState st, TCreature enemy) => TryRunTier1Monster(st, enemy);

    private static bool TryRunTier1Monster(TSimState st, TCreature enemy)
    {
        bool first = enemy.StateLog.Count == 0;
        string Initially(string move) => enemy.MoveId.Length == 0 ? move : enemy.MoveId;
        switch (enemy.Entry)
        {
            case "COOP_GUARDIAN":
                LogMove(enemy, first ? Initially("SLAM") : enemy.MoveId == "SLAM" ? "FORTIFY" : "SLAM");
                if (enemy.MoveId == "SLAM")
                    DamageAllies(st, enemy.Id, 7);
                else
                {
                    WireGainBlock(st, enemy.Id, 8, ValuePropFlags.Move);
                    WireApplyPower(st, enemy.Id, "STRENGTH_POWER", false, true, 1);
                }
                return true;
            case "CULTIST":
                LogMove(enemy, first ? Initially("INCANT") : "DARK_STRIKE");
                if (enemy.MoveId == "INCANT")
                    WireApplyPower(st, enemy.Id, "STRENGTH_POWER", false, true, 3);
                else if (LivingPlayerOrAlly(st) is { } ally)
                    TApplyDamageHit(st, enemy.Id, ally.Id, 6, ValuePropFlags.Move);
                return true;
            case "NIBBIT":
                RunNibbitMove(st, enemy);
                return true;
            case "FAT_GREMLIN":
            {
                string move = first ? Initially("SPAWNED_MOVE") : "FLEE_MOVE";
                if (move is not ("SPAWNED_MOVE" or "FLEE_MOVE")) return true;
                var targets = st.Creatures.Where(static c => c.Pid.HasValue).Select(static c => c.Id).ToArray();
                LogMove(enemy, move);
                if (move == "FLEE_MOVE") EscapeCreature(st, enemy);
                (st.MonsterMoveHistory ??= []).Add(new(st.RoundNumber, st.Side, enemy.Id, enemy.Entry, move, targets));
                return true;
            }
            default:
                return false;
        }
    }

    private static TCreature? FirstLivingPlayer(TSimState st) => st.Creatures.Find(c => c.Side == 1 && c.Pid.HasValue && c.Hp > 0);
    private static TCreature? LivingPlayerOrAlly(TSimState st) =>
        FirstLivingPlayer(st) ?? st.Creatures.Find(c => c.Side == 1 && c.Hp > 0);

    private static void DamageAllies(TSimState st, int actor, decimal amount)
    {
        foreach (var c in st.Creatures)
            if (c.Side == 1 && c.Hp > 0) TApplyDamageHit(st, actor, c.Id, amount, ValuePropFlags.Move);
    }

    private static void RunLifecycleMonster(TSimState st, TCreature enemy)
    {
        switch (enemy.Entry)
        {
            case "LC_ATK_VULN":
                LogMove(enemy, "HIT");
                DamageAllies(st, enemy.Id, 5);
                foreach (var c in st.Creatures)
                    if (c.Side == 1 && c.Hp > 0)
                        WireApplyPower(st, c.Id, "VULNERABLE_POWER", true, false, 1);
                break;
            case "LC_RITUAL":
                if (enemy.StateLog.Count == 0)
                {
                    LogMove(enemy, "BUFF");
                    WireApplyPower(st, enemy.Id, "RITUAL_POWER", false, false, 2);
                }
                else
                {
                    LogMove(enemy, "HIT");
                    DamageAllies(st, enemy.Id, 4);
                }
                break;
            case "LC_DEBUFF":
                LogMove(enemy, "HEX");
                ApplyToAllies(st, "WEAK_POWER");
                ApplyToAllies(st, "FRAIL_POWER");
                break;
            case "LC_PASS":
                LogMove(enemy, "NOP");
                break;
        }
    }

    private static void ApplyToAllies(TSimState st, string entry)
    {
        foreach (var c in st.Creatures)
            if (c.Side == 1 && c.Hp > 0) WireApplyPower(st, c.Id, entry, true, false, 1);
    }

    private static string DiffField(string[] f, int i, string fallback = "") => i < f.Length ? f[i] : fallback;
    private static int DiffInt(string s) => int.TryParse(s, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out int value) ? value : 0;
    private static int DiffNat(string[] f, int i, int fallback = 0) => i >= f.Length ? fallback :
        int.TryParse(f[i], NumberStyles.None, CultureInfo.InvariantCulture, out int value) ? value : 0;

    private static List<TPower> ParseDiffPowers(string field, int firstId)
    {
        var powers = new List<TPower>();
        foreach (string token in field.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            string[] parts = token.Split(':');
            string entry = parts[0];
            powers.Add(new TPower
            {
                InstId = firstId + powers.Count, Entry = entry,
                Amt = parts.Length > 1 ? DiffInt(parts[1]) : 1,
                IsDebuff = entry is "VULNERABLE_POWER" or "WEAK_POWER" or "FRAIL_POWER" or "POISON_POWER" or
                    "DOOM_POWER" or "NO_ENERGY_GAIN_POWER" or "NO_DRAW_POWER" or "SIC_EM_POWER" or "CONFUSED_POWER" ||
                    (Tier2OracleData.TemporaryPowerLinks.TryGetValue(entry, out var link) && link.Sign < 0),
                AllowNeg = entry is "STRENGTH_POWER" or "DEXTERITY_POWER" or "FOCUS_POWER",
                ApplierId = parts.Length > 2 ? DiffInt(parts[2]) : null,
                IsSingle = entry is "BARRICADE_POWER" or "NO_ENERGY_GAIN_POWER" or "NO_DRAW_POWER" or "CORRUPTION_POWER" or "CONFUSED_POWER"
            });
        }
        return powers;
    }

    private static string FormatDiffPowers(List<TPower> powers) => powers.Count == 0 ? "-" :
        string.Join(';', powers.Select(p => $"{p.Entry}:{p.Amt}:{(p.SkipNextDurationTick ? 1 : 0)}"));

    private static TOrb DefaultOrb(int id, string kind)
    {
        var (tag, passive, evoke) = kind switch
        {
            "frost" => ("frost", 2, 5), "dark" => ("dark", 6, 6), "plasma" => ("plasma", 1, 2),
            "glass" => ("glass", 4, 8), _ => ("lightning", 3, 8)
        };
        return new TOrb { InstId = id, Kind = tag, BasePassive = passive, BaseEvoke = evoke };
    }

    private static TSimState DiffCombat(ulong seed, int asc, TPlayer player, TCreature ally, TCreature enemy) => new()
    {
        Rng = new RngOracle(seed), NextInstanceId = 2000, AscensionLevel = asc,
        Players = [player], Creatures = [ally, enemy]
    };

    private static List<TCard> StarterCards(int first, int count, string entry) =>
        Enumerable.Range(first, count).Select(id => new TCard { InstId = id, Entry = entry, Cost = 1 }).ToList();

    private static string EvalTurnLifecycle(string[] f)
    {
        var (entry, move) = DiffNat(f, 1) switch
        {
            1 => ("LC_ATK_VULN", "HIT"), 2 => ("LC_RITUAL", "BUFF"),
            3 => ("LC_DEBUFF", "HEX"), _ => ("LC_PASS", "NOP")
        };
        int pHp = DiffNat(f, 2, 80), eHp = DiffNat(f, 6, 40);
        var ally = new TCreature
        {
            Id = PlayerCreatureId, Side = 1, Pid = 1, Entry = "DEFECT", Hp = pHp, MaxHp = Math.Max(80, pHp),
            Block = DiffNat(f, 3), Powers = ParseDiffPowers(DiffField(f, 4), 10)
        };
        var enemy = new TCreature
        {
            Id = EnemyCreatureId, Side = 2, Entry = entry, MoveId = move, Hp = eHp, MaxHp = Math.Max(80, eHp),
            Block = DiffNat(f, 7), Powers = ParseDiffPowers(DiffField(f, 8), 50)
        };
        var p = new TPlayer
        {
            Pid = 1, Cid = ally.Id, Energy = 3, BaseMaxEnergy = 3, TurnNumber = 1,
            Relics = DiffField(f, 10).Split(',', StringSplitOptions.RemoveEmptyEntries)
                .Select(tag => tag.StartsWith("melted:", StringComparison.Ordinal)
                    ? new TRelic(tag[7..], true) : new TRelic(tag)).ToList(),
            Hand = StarterCards(1101, DiffNat(f, 13), "STRIKE_IRONCLAD"),
            Draw = StarterCards(1001, 15, "STRIKE_IRONCLAD")
        };
        foreach (string token in DiffField(f, 5).Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            string[] parts = token.Split(':');
            var orb = DefaultOrb(1 + p.Orbs.Count, parts[0]);
            if (parts.Length > 1) orb.BasePassive = DiffInt(parts[1]);
            if (parts.Length > 2) orb.BaseEvoke = DiffInt(parts[2]);
            p.Orbs.Add(orb);
        }
        p.OrbCapacity = Math.Max(DiffNat(f, 11, 3), p.Orbs.Count);
        var st = DiffCombat(12345, 0, p, ally, enemy);
        TCreature? secondEnemy = null;
        if (DiffField(f, 14, "-") != "-")
        {
            int secondHp = DiffNat(f, 14);
            secondEnemy = new TCreature
                { Id = 201, Side = 2, Entry = entry, MoveId = move, Hp = secondHp, MaxHp = secondHp };
            st.Creatures.Add(secondEnemy);
        }
        foreach (string token in DiffField(f, 9).Split(';', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            if (!st.IsInProgress) break;
            switch (token)
            {
                case "P_STRIKE": case "P_UNPOW":
                    TApplyDamageHit(st, ally.Id, enemy.Id, 6, token == "P_STRIKE" ? ValuePropFlags.Move : UnpoweredDamage);
                    TCheckWin(st);
                    break;
                case "E_STRIKE": case "E_HP_LOSS":
                    TApplyDamageHit(st, enemy.Id, ally.Id, 6, token == "E_STRIKE" ? ValuePropFlags.Move :
                        ValuePropFlags.Unblockable | ValuePropFlags.Unpowered);
                    TCheckWin(st);
                    break;
                case "END_ROUND":
                    RunRound(st, RunLifecycleMonster);
                    break;
                case "OPEN":
                    OpenWireCombat(st);
                    break;
                case "P_START": case "E_START":
                    RunSideTurnStartLifecycle(st, token == "P_START" ? 1 : 2);
                    break;
                case "P_EVOKE":
                    EvokeOrb(st, p);
                    TCheckWin(st);
                    break;
                default:
                    if (token.StartsWith("P_VULN:", StringComparison.Ordinal))
                        WireApplyPower(st, enemy.Id, "VULNERABLE_POWER", true, false, DiffInt(token.Split(':')[1]));
                    break;
            }
        }
        string orbs = p.Orbs.Count == 0 ? "-" : string.Join(';', p.Orbs.Select(o => $"{o.Kind}:{(int)o.BasePassive}:{(int)o.BaseEvoke}"));
        var osty = DiffField(f, 12) == "osty" ? st.Creatures.Find(c => c.Entry == "OSTY" && c.PetOwnerId == p.Pid) : null;
        return $"{ally.Hp},{ally.Block},{p.Energy},{FormatDiffPowers(ally.Powers)}|{enemy.Hp},{enemy.Block},{(st.IsInProgress ? 1 : 0)},{FormatDiffPowers(enemy.Powers)}|{orbs}" +
            (f.Length > 11 ? $"|{p.OrbCapacity}" : "") +
            (DiffField(f, 12) == "osty" ? osty == null ? "|-" : $"|{osty.Hp}:{osty.MaxHp}" : "") +
            (DiffField(f, 15) == "phase" ? $"|{p.Stars},{st.Rng.Counter},{secondEnemy?.Hp.ToString() ?? "-"}" : "") +
            (p.Relics.Find(static relic => relic.Entry == "LAVA_LAMP") is { Entry: "LAVA_LAMP" } lamp ? $"|lava:{lamp.Counter}" : "");
    }

    private static string EvalTier2Effects(string[] f)
    {
        string kind = DiffField(f, 1, "CARD"), entry = DiffField(f, 2);
        int param = DiffNat(f, 3), asc = DiffNat(f, 4), strength = DiffInt(DiffField(f, 5));
        int eHp = Math.Max(1, DiffNat(f, 6, 80));
        var ally = new TCreature
        {
            Id = PlayerCreatureId, Side = 1, Pid = 1, Entry = "DEFECT", Hp = 70, MaxHp = 80,
            Powers = ParseDiffPowers(DiffField(f, 8), 10)
        };
        if (strength != 0)
            ally.Powers.Insert(0, new TPower { InstId = 9, Entry = "STRENGTH_POWER", AllowNeg = true, Amt = strength });
        var enemy = new TCreature
        {
            Id = EnemyCreatureId, Side = 2, Entry = kind == "MONSTER" ? entry : "BIG_DUMMY",
            Hp = eHp, MaxHp = Math.Max(120, eHp), Block = DiffNat(f, 7), Powers = ParseDiffPowers(DiffField(f, 9), 50)
        };
        var p = new TPlayer
        {
            Pid = 1, Cid = ally.Id, Energy = 5, BaseMaxEnergy = 3, Stars = 2, TurnNumber = 1,
            Hand = StarterCards(1001, 5, "STRIKE_IRONCLAD"), Draw = StarterCards(1011, 10, "DEFEND_IRONCLAD"),
            Discard = StarterCards(1021, 2, "BASH")
        };
        var st = DiffCombat(424242, asc, p, ally, enemy);
        bool found = false;
        switch (kind)
        {
            case "CARD":
                found = Tier2OracleData.Cards.TryGetValue(entry, out var program);
                if (program != null)
                {
                    var card = new TCard { InstId = 999, Entry = entry, Cost = 1, UpgradeLevel = param > 0 ? 1 : 0 };
                    int[]? answer = int.TryParse(DiffField(f, 10), out int selected) ? [selected] : null;
                    if (!ExecGeneratedOps(st, "CARD", entry, param > 0 ? program.UpgradedOps : program.BaseOps,
                        p.Cid, enemy.Id, p, new TCardPlay(card, ally), answer))
                        throw new InvalidOperationException($"Missing TIER2_EFFECTS choice for {entry}");
                    TCheckWin(st);
                }
                break;
            case "POTION":
                var potion = LookupWirePotion(entry, out found);
                if (potion != null)
                {
                    int? target = potion.TargetType switch
                    {
                        "anyEnemy" => enemy.Id,
                        "anyPlayer" or "self" => p.Cid,
                        _ => null
                    };
                    ExecGeneratedOps(st, "POTION", entry, potion.Ops, p.Cid, target, p, null);
                    TCheckWin(st);
                }
                break;
            case "MONSTER":
                found = Tier2OracleData.Monsters.ContainsKey(entry);
                for (int i = 0; i < Math.Clamp(param, 1, 5) && st.IsInProgress; i++) RunRound(st, RunFullMonster);
                break;
        }
        string hand = p.Hand.Count == 0 ? "-" : string.Join(',', p.Hand.Select(c => c.Entry));
        int allies = st.Creatures.Count(c => c.Side == 1);
        return $"{ally.Hp},{ally.Block},{p.Energy},{p.Stars},{p.Hand.Count},{p.Draw.Count},{p.Discard.Count},{p.Exhaust.Count},{p.Orbs.Count},{allies}|" +
            $"{enemy.Hp},{enemy.Block},{enemy.MoveId},{(st.IsInProgress ? 1 : 0)}|{FormatDiffPowers(ally.Powers)}|{FormatDiffPowers(enemy.Powers)}|{hand}|found={(found ? 1 : 0)}";
    }

    private enum HandwrittenCard
    {
        NoOnPlay, AdaptiveStrike, Anger, Anguish, Barrage, BladeDance, Chill, Cleanse, CloakAndDagger,
        CompileDriver, CrashLanding, DeathMarch, Dirge, DodgeAndRoll, Dualcast, DualWield, Eradicate,
        FanOfKnives, Glimmer, Glitterstream, GoldAxe, Graveblast, Headbutt, HeavenlyDrill, Hologram, LeadingStrike,
        LockedIn, Malaise, MultiCast, Murder, ParticleWall, PhotonCut, Prolong, Quadcast, Scrawl, SecretTechnique,
        SecretWeapon, ShiningStrike, Shiv, Skewer, SovereignBlade, Stardust, Supermassive, Tempest, TheMoon,
        ThinkingAhead, Undeath, UpMySleeve, Volley, Voltaic, Whirlwind, Wish,
        HuddleUp, SelfDeprecate, EnergySurge, Rally, Plot, GlimpseBeyond, FiendFire, FlakCannon, Flechettes,
        Finisher, LunarBlast, PullFromBelow, RhythmStrike, TearAsunder, HelixDrill, Radiate,
        Poke, SweepingGaze, HighFive, BoneShards, Protector, Unleash, Squeeze, Rattle, Fetch, Snap,
        Flatten, RightHandHand, SicEm, LegionOfBone, Fisticuffs, SecondWind,
        CrescentSpear, PerfectedStrike, PreciseCut, Mirage, HarmonicShield, Ftl, AllForOne, SummonForth, NoEscape,
        EscapePlan, Pillage, CosmicIndifference, EvilEye, ForgottenRitual, DeathsDoor, Darkness, TeslaCoil, Expose,
        BlightStrike, Sunder, KnockoutBlow, Timber, BouncingFlask, MoltenFist, PactsEnd, SoulStorm, Spite,
        Restlessness, Sacrifice, Shatter, Dredge, NeowsFury, Purity, Tutor,
        BulletTime, Enlightenment, ExpectAFight, KinglyKick, BeatIntoShape, Dominate, GangUp, Rend,
        CaptureSpirit, Reave, Severance, CalculatedGamble, HandTrick, MementoMori, Prepared, HiddenDaggers,
        QuickShot, FoolishShot, RainShot, RapidShot, RepeatShot, HeavyShot, EpicRetrieval, WhistlingArrows,
        Recall, Uproot, Wrest, HobblingShot, TrickShot, DivineShot, SkyShot, BlossomShot,
        Florescence, TheShot, MelodicShot, Coda, ChoLimbs, KiRest, WahBlast, SteadyCadence, Omnislice, EchoingSlash,
        ChoKi, Cascade, Havoc, TheDevil, Transfigure, HiddenGem, TrueGrit, Cinder, Yoga, BladeSymphony,
        Apotheosis, Armaments, Charge, Seance, Begone, Guards
    }

    private static HandwrittenCard? LookupHandwrittenCard(string entry) => entry switch
    {
        "ADAPTIVE_STRIKE" => HandwrittenCard.AdaptiveStrike,
        "ALL_FOR_ONE" => HandwrittenCard.AllForOne,
        "ANGER" => HandwrittenCard.Anger,
        "ANGUISH" => HandwrittenCard.Anguish,
        "APOTHEOSIS" => HandwrittenCard.Apotheosis,
        "ARMAMENTS" => HandwrittenCard.Armaments,
        "BARRAGE" => HandwrittenCard.Barrage,
        "BECKON" or "DEBRIS" or "TOXIC" => HandwrittenCard.NoOnPlay,
        "BEAT_INTO_SHAPE" => HandwrittenCard.BeatIntoShape,
        "BEGONE" => HandwrittenCard.Begone,
        "BLADE_DANCE" => HandwrittenCard.BladeDance,
        "BLADE_SYMPHONY" => HandwrittenCard.BladeSymphony,
        "BLIGHT_STRIKE" => HandwrittenCard.BlightStrike,
        "BLOSSOM_SHOT" => HandwrittenCard.BlossomShot,
        "BOUNCING_FLASK" => HandwrittenCard.BouncingFlask,
        "BULLET_TIME" => HandwrittenCard.BulletTime,
        "CASCADE" => HandwrittenCard.Cascade,
        "CHARGE" => HandwrittenCard.Charge,
        "CHILL" => HandwrittenCard.Chill,
        "CHO_KI" => HandwrittenCard.ChoKi,
        "CHO_LIMBS" => HandwrittenCard.ChoLimbs,
        "CINDER" => HandwrittenCard.Cinder,
        "CLEANSE" => HandwrittenCard.Cleanse,
        "CLOAK_AND_DAGGER" => HandwrittenCard.CloakAndDagger,
        "CODA" => HandwrittenCard.Coda,
        "GUARDS" => HandwrittenCard.Guards,
        "SEANCE" => HandwrittenCard.Seance,
        "COMPILE_DRIVER" => HandwrittenCard.CompileDriver,
        "COSMIC_INDIFFERENCE" => HandwrittenCard.CosmicIndifference,
        "CRASH_LANDING" => HandwrittenCard.CrashLanding,
        "HAVOC" => HandwrittenCard.Havoc,
        "CRESCENT_SPEAR" => HandwrittenCard.CrescentSpear,
        "DARKNESS" => HandwrittenCard.Darkness,
        "DEATH_MARCH" => HandwrittenCard.DeathMarch,
        "DEATHS_DOOR" => HandwrittenCard.DeathsDoor,
        "DIRGE" => HandwrittenCard.Dirge,
        "DIVINE_SHOT" => HandwrittenCard.DivineShot,
        "DREDGE" => HandwrittenCard.Dredge,
        "DODGE_AND_ROLL" => HandwrittenCard.DodgeAndRoll,
        "DOMINATE" => HandwrittenCard.Dominate,
        "DUALCAST" => HandwrittenCard.Dualcast,
        "ECHOING_SLASH" => HandwrittenCard.EchoingSlash,
        "EPIC_RETRIEVAL" => HandwrittenCard.EpicRetrieval,
        "DUAL_WIELD" => HandwrittenCard.DualWield,
        "ENLIGHTENMENT" => HandwrittenCard.Enlightenment,
        "ERADICATE" => HandwrittenCard.Eradicate,
        "ESCAPE_PLAN" => HandwrittenCard.EscapePlan,
        "EVIL_EYE" => HandwrittenCard.EvilEye,
        "EXPECT_A_FIGHT" => HandwrittenCard.ExpectAFight,
        "EXPOSE" => HandwrittenCard.Expose,
        "FAN_OF_KNIVES" => HandwrittenCard.FanOfKnives,
        "FIEND_FIRE" => HandwrittenCard.FiendFire,
        "FINISHER" => HandwrittenCard.Finisher,
        "FISTICUFFS" => HandwrittenCard.Fisticuffs,
        "FLAK_CANNON" => HandwrittenCard.FlakCannon,
        "FLECHETTES" => HandwrittenCard.Flechettes,
        "FLORESCENCE" => HandwrittenCard.Florescence,
        "FORGOTTEN_RITUAL" => HandwrittenCard.ForgottenRitual,
        "FOOLISH_SHOT" => HandwrittenCard.FoolishShot,
        "FTL" => HandwrittenCard.Ftl,
        "GANG_UP" => HandwrittenCard.GangUp,
        "GLIMMER" => HandwrittenCard.Glimmer,
        "GLITTERSTREAM" => HandwrittenCard.Glitterstream,
        "GOLD_AXE" => HandwrittenCard.GoldAxe,
        "GRAVEBLAST" => HandwrittenCard.Graveblast,
        "HARMONIC_SHIELD" => HandwrittenCard.HarmonicShield,
        "HEADBUTT" => HandwrittenCard.Headbutt,
        "HEAVENLY_DRILL" => HandwrittenCard.HeavenlyDrill,
        "HELIX_DRILL" => HandwrittenCard.HelixDrill,
        "HEAVY_SHOT" => HandwrittenCard.HeavyShot,
        "HIDDEN_GEM" => HandwrittenCard.HiddenGem,
        "HOBBLING_SHOT" => HandwrittenCard.HobblingShot,
        "HOLOGRAM" => HandwrittenCard.Hologram,
        "KI_REST" => HandwrittenCard.KiRest,
        "KINGLY_KICK" => HandwrittenCard.KinglyKick,
        "KNOCKOUT_BLOW" => HandwrittenCard.KnockoutBlow,
        "LEADING_STRIKE" => HandwrittenCard.LeadingStrike,
        "LEGION_OF_BONE" => HandwrittenCard.LegionOfBone,
        "LOCKED_IN" => HandwrittenCard.LockedIn,
        "LUNAR_BLAST" => HandwrittenCard.LunarBlast,
        "MALAISE" => HandwrittenCard.Malaise,
        "MELODIC_SHOT" => HandwrittenCard.MelodicShot,
        "MIRAGE" => HandwrittenCard.Mirage,
        "MOLTEN_FIST" => HandwrittenCard.MoltenFist,
        "MULTI_CAST" => HandwrittenCard.MultiCast,
        "MURDER" => HandwrittenCard.Murder,
        "NEOWS_FURY" => HandwrittenCard.NeowsFury,
        "NO_ESCAPE" => HandwrittenCard.NoEscape,
        "OMNISLICE" => HandwrittenCard.Omnislice,
        "PARTICLE_WALL" => HandwrittenCard.ParticleWall,
        "PACTS_END" => HandwrittenCard.PactsEnd,
        "PERFECTED_STRIKE" => HandwrittenCard.PerfectedStrike,
        "PILLAGE" => HandwrittenCard.Pillage,
        "PHOTON_CUT" => HandwrittenCard.PhotonCut,
        "PRECISE_CUT" => HandwrittenCard.PreciseCut,
        "PROLONG" => HandwrittenCard.Prolong,
        "PULL_FROM_BELOW" => HandwrittenCard.PullFromBelow,
        "PURITY" => HandwrittenCard.Purity,
        "QUADCAST" => HandwrittenCard.Quadcast,
        "QUICK_SHOT" => HandwrittenCard.QuickShot,
        "RADIATE" => HandwrittenCard.Radiate,
        "RAIN_SHOT" => HandwrittenCard.RainShot,
        "RAPID_SHOT" => HandwrittenCard.RapidShot,
        "RECALL" => HandwrittenCard.Recall,
        "REPEAT_SHOT" => HandwrittenCard.RepeatShot,
        "RESTLESSNESS" => HandwrittenCard.Restlessness,
        "RHYTHM_STRIKE" => HandwrittenCard.RhythmStrike,
        "SACRIFICE" => HandwrittenCard.Sacrifice,
        "SCRAWL" => HandwrittenCard.Scrawl,
        "SECOND_WIND" => HandwrittenCard.SecondWind,
        "SECRET_TECHNIQUE" => HandwrittenCard.SecretTechnique,
        "SECRET_WEAPON" => HandwrittenCard.SecretWeapon,
        "SHATTER" => HandwrittenCard.Shatter,
        "SHINING_STRIKE" => HandwrittenCard.ShiningStrike,
        "SHIV" => HandwrittenCard.Shiv,
        "SKEWER" => HandwrittenCard.Skewer,
        "SKY_SHOT" => HandwrittenCard.SkyShot,
        "SOUL_STORM" => HandwrittenCard.SoulStorm,
        "SPITE" => HandwrittenCard.Spite,
        "SOVEREIGN_BLADE" => HandwrittenCard.SovereignBlade,
        "STARDUST" => HandwrittenCard.Stardust,
        "STEADY_CADENCE" => HandwrittenCard.SteadyCadence,
        "SUMMON_FORTH" => HandwrittenCard.SummonForth,
        "SUNDER" => HandwrittenCard.Sunder,
        "TEAR_ASUNDER" => HandwrittenCard.TearAsunder,
        "SUPERMASSIVE" => HandwrittenCard.Supermassive,
        "TEMPEST" => HandwrittenCard.Tempest,
        "TESLA_COIL" => HandwrittenCard.TeslaCoil,
        "THE_DEVIL" => HandwrittenCard.TheDevil,
        "THE_MOON" => HandwrittenCard.TheMoon,
        "THE_SHOT" => HandwrittenCard.TheShot,
        "THINKING_AHEAD" => HandwrittenCard.ThinkingAhead,
        "TIMBER" => HandwrittenCard.Timber,
        "TRANSFIGURE" => HandwrittenCard.Transfigure,
        "TRICK_SHOT" => HandwrittenCard.TrickShot,
        "TRUE_GRIT" => HandwrittenCard.TrueGrit,
        "TUTOR" => HandwrittenCard.Tutor,
        "UNDEATH" => HandwrittenCard.Undeath,
        "UP_MY_SLEEVE" => HandwrittenCard.UpMySleeve,
        "UPROOT" => HandwrittenCard.Uproot,
        "VOLLEY" => HandwrittenCard.Volley,
        "VOLTAIC" => HandwrittenCard.Voltaic,
        "WAH_BLAST" => HandwrittenCard.WahBlast,
        "WHIRLWIND" => HandwrittenCard.Whirlwind,
        "WHISTLING_ARROWS" => HandwrittenCard.WhistlingArrows,
        "WREST" => HandwrittenCard.Wrest,
        "YOGA" => HandwrittenCard.Yoga,
        "POKE" => HandwrittenCard.Poke,
        "SWEEPING_GAZE" => HandwrittenCard.SweepingGaze,
        "HIGH_FIVE" => HandwrittenCard.HighFive,
        "BONE_SHARDS" => HandwrittenCard.BoneShards,
        "PROTECTOR" => HandwrittenCard.Protector,
        "UNLEASH" => HandwrittenCard.Unleash,
        "SQUEEZE" => HandwrittenCard.Squeeze,
        "RATTLE" => HandwrittenCard.Rattle,
        "REND" => HandwrittenCard.Rend,
        "CAPTURE_SPIRIT" => HandwrittenCard.CaptureSpirit,
        "REAVE" => HandwrittenCard.Reave,
        "SEVERANCE" => HandwrittenCard.Severance,
        "CALCULATED_GAMBLE" => HandwrittenCard.CalculatedGamble,
        "HAND_TRICK" => HandwrittenCard.HandTrick,
        "MEMENTO_MORI" => HandwrittenCard.MementoMori,
        "PREPARED" => HandwrittenCard.Prepared,
        "HIDDEN_DAGGERS" => HandwrittenCard.HiddenDaggers,
        "FETCH" => HandwrittenCard.Fetch,
        "SNAP" => HandwrittenCard.Snap,
        "FLATTEN" => HandwrittenCard.Flatten,
        "RIGHT_HAND_HAND" => HandwrittenCard.RightHandHand,
        "SIC_EM" => HandwrittenCard.SicEm,
        "HUDDLE_UP" => HandwrittenCard.HuddleUp,
        "SELF_DEPRECATE" => HandwrittenCard.SelfDeprecate,
        "ENERGY_SURGE" => HandwrittenCard.EnergySurge,
        "RALLY" => HandwrittenCard.Rally,
        "PLOT" => HandwrittenCard.Plot,
        "GLIMPSE_BEYOND" => HandwrittenCard.GlimpseBeyond,
        "WISH" => HandwrittenCard.Wish,
        _ => null
    };

    // Returns null for non-selection cards, and false when a manual answer is still needed.
    private static bool? ExecPileChoiceCard(TSimState st, TPlayer p, TCardPlay play, HandwrittenCard script,
        int? target, int[]? answer)
    {
        var card = play.Card;
        bool upgraded = card.UpgradeLevel > 0;
        if (script is HandwrittenCard.Charge or HandwrittenCard.Seance or HandwrittenCard.Begone or HandwrittenCard.Guards)
        {
            if (!CanRunCombatEffect(st) || st.FindC(p.Cid)?.Hp <= 0) return true;
            var pile = script is HandwrittenCard.Charge or HandwrittenCard.Seance ? p.Draw : p.Hand;
            var (entry, min, max, stage) = script switch
            {
                HandwrittenCard.Charge => ("MINION_DIVE_BOMB", 2, 2, upgraded ? ReplacementUpgrade.After : ReplacementUpgrade.None),
                HandwrittenCard.Seance => ("SOUL", 1, 1, ReplacementUpgrade.None),
                HandwrittenCard.Begone => ("MINION_STRIKE", 1, 1, upgraded ? ReplacementUpgrade.Before : ReplacementUpgrade.None),
                _ => ("MINION_SACRIFICE", 0, 999999999, upgraded ? ReplacementUpgrade.Before : ReplacementUpgrade.None)
            };
            if (!SelectWireCards(pile, min, max, answer, out var originals)) return false;
            foreach (var original in originals) TransformWireCard(st, p, original, entry, stage);
            return true;
        }
        if (script is HandwrittenCard.Dredge or HandwrittenCard.NeowsFury or HandwrittenCard.Purity)
        {
            if (script == HandwrittenCard.NeowsFury)
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", target, upgraded ? 14m : 10m, 1, ValuePropFlags.Move, card);
            if (!CanRunCombatEffect(st) || st.FindC(p.Cid)?.Hp <= 0) return true;
            bool exhaust = script == HandwrittenCard.Purity;
            int capacity = MaxCardsInHand - p.Hand.Count;
            int max = script switch
            {
                HandwrittenCard.Dredge => Math.Min(3, capacity),
                HandwrittenCard.NeowsFury => Math.Min(upgraded ? 3 : 2, capacity),
                _ => upgraded ? 5 : 3
            };
            if (max <= 0) return true;
            var pile = exhaust ? p.Hand : p.Discard;
            if (!SelectWireCards(pile, script == HandwrittenCard.Dredge ? max : 0, max, answer, out var cards))
                return false;
            foreach (var chosen in cards)
                if (exhaust) ExhaustWireCard(st, p, pile, chosen);
                else if (pile.Remove(chosen)) (p.Hand.Count < MaxCardsInHand ? p.Hand : p.Discard).Add(chosen);
            return true;
        }
        if (script is HandwrittenCard.Prepared or HandwrittenCard.HiddenDaggers)
        {
            int count = script == HandwrittenCard.Prepared && !upgraded ? 1 : 2;
            if (script == HandwrittenCard.Prepared) WireDrawCards(st, p, count);
            if (CanRunCombatEffect(st) && st.FindC(p.Cid)?.Hp > 0)
            {
                if (!SelectWireCards(p.Hand, count, count, answer, out var discarded)) return false;
                DiscardWireCards(st, p, discarded);
            }
            if (script == HandwrittenCard.HiddenDaggers) CreateShivBatch(st, p, 2, upgraded);
            return true;
        }

        List<TCard> origin;
        switch (script)
        {
            case HandwrittenCard.Graveblast: case HandwrittenCard.Headbutt:
                decimal amount = script == HandwrittenCard.Graveblast ? (upgraded ? 6m : 4m) : (upgraded ? 12m : 9m);
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", target, amount, 1, ValuePropFlags.Move, card);
                origin = p.Discard;
                break;
            case HandwrittenCard.Recall:
                if (DislodgeOwnArrows(st, p, card, target) == null) return true;
                origin = p.Discard;
                break;
            case HandwrittenCard.Hologram:
                WireGainBlock(st, p.Cid, upgraded ? 5m : 3m, ValuePropFlags.Move, play);
                origin = p.Discard;
                break;
            case HandwrittenCard.CosmicIndifference:
                WireGainBlock(st, p.Cid, upgraded ? 9m : 6m, ValuePropFlags.Move, play);
                origin = p.Discard;
                break;
            case HandwrittenCard.Cleanse:
                SummonOsty(st, p, upgraded ? 5m : 3m);
                origin = p.Draw;
                break;
            case HandwrittenCard.LockedIn: case HandwrittenCard.SecretTechnique:
            case HandwrittenCard.SecretWeapon: case HandwrittenCard.Wish:
                origin = p.Draw;
                break;
            case HandwrittenCard.PhotonCut:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", target, upgraded ? 13m : 10m, 1, ValuePropFlags.Move, card);
                WireDrawCards(st, p, upgraded ? 2 : 1);
                origin = p.Hand;
                break;
            case HandwrittenCard.Glimmer: case HandwrittenCard.ThinkingAhead:
                WireDrawCards(st, p, script == HandwrittenCard.ThinkingAhead ? 2 : upgraded ? 4 : 3);
                origin = p.Hand;
                break;
            case HandwrittenCard.HandTrick:
                WireGainBlock(st, p.Cid, upgraded ? 10m : 7m, ValuePropFlags.Move, play);
                origin = p.Hand;
                break;
            case HandwrittenCard.TrueGrit when upgraded:
                WireGainBlock(st, p.Cid, 9m, ValuePropFlags.Move, play);
                origin = p.Hand;
                break;
            case HandwrittenCard.Armaments when !upgraded:
                WireGainBlock(st, p.Cid, 5m, ValuePropFlags.Move, play);
                origin = p.Hand;
                break;
            case HandwrittenCard.DualWield: case HandwrittenCard.Transfigure:
                origin = p.Hand;
                break;
            case HandwrittenCard.Snap:
                ExecOstyAttack(st, p, play, script, target, upgraded);
                origin = p.Hand;
                break;
            case HandwrittenCard.Tutor:
                if (target is not int ally || st.FindC(ally) is not { Hp: > 0, Pid: int chooser } ||
                    st.FindP(chooser) is not { } recipient) return true;
                p = recipient;
                origin = p.Draw;
                break;
            default:
                return null;
        }

        if (!CanRunCombatEffect(st) || st.FindC(p.Cid)?.Hp <= 0) return true;
        int matches = 0;
        int? picked = answer is [int id] ? id : null;
        TCard? selected = null;
        foreach (var candidate in origin)
        {
            if (script == HandwrittenCard.LockedIn && !candidate.HasShootTag) continue;
            if (script == HandwrittenCard.SecretTechnique && candidate.CardType != "skill") continue;
            if (script == HandwrittenCard.SecretWeapon && candidate.CardType != "attack") continue;
            if (script == HandwrittenCard.DualWield && candidate.CardType is not ("attack" or "power")) continue;
            if (script == HandwrittenCard.Snap && candidate.Retain) continue;
            if (script == HandwrittenCard.HandTrick && (candidate.CardType != "skill" || candidate.IsSlyThisTurn)) continue;
            if (script == HandwrittenCard.Armaments && CardUpgradeData.Specs.TryGetValue(candidate.Entry, out var spec) &&
                candidate.UpgradeLevel >= spec.MaxLevel) continue;
            if (++matches == 1 || candidate.InstId == picked) selected = candidate;
        }
        if (matches > 1 && (picked == null || selected?.InstId != picked)) return false;
        if (selected == null) return true;
        if (script is HandwrittenCard.Cleanse or HandwrittenCard.TrueGrit) ExhaustWireCard(st, p, origin, selected);
        else if (script == HandwrittenCard.Snap) selected.Retain = true;
        else if (script == HandwrittenCard.HandTrick) selected.SingleTurnSly = true;
        else if (script == HandwrittenCard.Armaments) UpgradeWireCard(st, selected);
        else if (script == HandwrittenCard.Transfigure)
        {
            if (!selected.CostsX && selected.Cost >= 0) selected.AddEnergyCost(1, CostExpiry.Combat);
            selected.BaseReplayCount++;
        }
        else if (script == HandwrittenCard.DualWield)
        {
            int count = upgraded ? 2 : 1;
            for (int i = 0; i < count; i++) CloneCardToPile(st, p, selected, "hand");
        }
        else
        {
            origin.Remove(selected);
            if (script is HandwrittenCard.Headbutt or HandwrittenCard.CosmicIndifference or HandwrittenCard.Glimmer or
                HandwrittenCard.PhotonCut or HandwrittenCard.Recall or HandwrittenCard.ThinkingAhead) p.Draw.Insert(0, selected);
            else (p.Hand.Count < MaxCardsInHand ? p.Hand : p.Discard).Add(selected);
        }
        return true;
    }

    private static bool SelectWireCards(List<TCard> pile, int min, int max, int[]? answer, out TCard[] cards)
    {
        cards = [];
        if (pile.Count == 0) return true;
        if (min == max && pile.Count <= min)
        {
            cards = pile.ToArray();
            return true;
        }
        if (answer == null || answer.Length < min || answer.Length > max) return false;
        if (answer.Length == 0) return true;
        var selected = new TCard[answer.Length];
        for (int i = 0; i < answer.Length; i++)
        {
            int id = answer[i];
            if (Array.IndexOf(answer, id, 0, i) >= 0 || pile.Find(c => c.InstId == id) is not { } card)
                return false;
            selected[i] = card;
        }
        cards = selected;
        return true;
    }

    private static void CreateShivBatch(TSimState st, TPlayer p, int count, bool upgraded)
    {
        if (!CanRunCombatEffect(st) || count <= 0) return;
        int first = st.NextInstanceId;
        AddGeneratedCards(st, p, "SHIV", "hand", count, "bottom");
        if (!upgraded || !CanRunCombatEffect(st)) return;
        foreach (var pile in new[] { p.Hand, p.Draw, p.Discard, p.Exhaust, p.Play })
            foreach (var shiv in pile)
                if (shiv.InstId >= first && shiv.InstId < first + count && shiv.Entry == "SHIV" && shiv.UpgradeLevel == 0)
                {
                    shiv.UpgradeLevel = 1;
                    shiv.BaseDamage += 2m;
                }
    }

    private static void CreateWireShivs(TSimState st, TPlayer owner, int count)
    {
        for (int i = 0; i < count && CanRunCombatEffect(st); i++)
            AddGeneratedCards(st, owner, "SHIV", "hand", 1, "bottom");
    }

    private static void ExecWireTeamCard(TSimState st, TPlayer caster, TCardPlay play, HandwrittenCard script, bool upgraded)
    {
        if (script == HandwrittenCard.SelfDeprecate)
            AddGeneratedCards(st, caster, "SADNESS", "hand", 1, "bottom");
        if (st.FindC(caster.Cid) is not { } owner) return;
        for (int i = 0; i < st.Creatures.Count; i++)
        {
            var ally = st.Creatures[i];
            if (ally.Side != owner.Side || ally.Hp <= 0 || ally.Pid is not int pid ||
                st.FindP(pid) is not { } player) continue;
            switch (script)
            {
                case HandwrittenCard.HuddleUp:
                    WireDrawCards(st, player, upgraded ? 3 : 2);
                    break;
                case HandwrittenCard.SelfDeprecate when pid != caster.Pid:
                    AddGeneratedCards(st, caster, "JOY", "hand", upgraded ? 3 : 2, "bottom", recipient: player);
                    break;
                case HandwrittenCard.EnergySurge:
                    GainEnergy(st, player, upgraded ? 3m : 2m);
                    break;
                case HandwrittenCard.Rally:
                    WireGainBlock(st, ally.Id, upgraded ? 17m : 12m, ValuePropFlags.Move, play);
                    break;
                case HandwrittenCard.Plot:
                    WireApplyPower(st, ally.Id, "DRAW_CARDS_NEXT_TURN_POWER", false, false, upgraded ? 3m : 2m);
                    break;
                case HandwrittenCard.GlimpseBeyond:
                    AddGeneratedCards(st, caster, "SOUL", "draw", upgraded ? 4 : 3, "random", recipient: player);
                    break;
                case HandwrittenCard.BladeSymphony:
                    CreateWireShivs(st, player, 2);
                    break;
            }
        }
    }

    private static int CountFinishedThisTurn(TSimState st, TPlayer player, string? kind = null)
    {
        int count = 0;
        foreach (var play in player.FinishedPlays)
            if ((kind == null || play.Kind == kind) && play.Turn.Matches(st)) count++;
        return count;
    }

    private static bool FinishedAttackThisTurn(TSimState st, TPlayer player)
    {
        for (int i = player.FinishedPlays.Count - 1; i >= 0; i--)
        {
            var play = player.FinishedPlays[i];
            if (play.Kind == "attack" && play.Turn.Matches(st)) return true;
        }
        return false;
    }

    private static bool PlayedKiThisTurn(TSimState st, TPlayer player)
    {
        for (int i = player.FinishedPlays.Count - 1; i >= 0; i--)
        {
            var play = player.FinishedPlays[i];
            if ((play.Melodies & KiMelody) != 0 && play.Turn.Matches(st)) return true;
        }
        return false;
    }

    private static int CurrentMelodyMask(TSimState st, TPlayer player)
    {
        int mask = 0;
        for (int i = player.FinishedPlays.Count - 1; i >= 0 && mask != (WahMelody | ChoMelody | KiMelody); i--)
        {
            var played = player.FinishedPlays[i];
            if (played.Melodies != 0 && played.Turn.Matches(st)) mask |= played.Melodies;
        }
        return mask;
    }

    private static int CountMelodies(int mask) => System.Numerics.BitOperations.PopCount((uint)mask);

    private static int CountMelodiesThisTurn(TSimState st, TPlayer player) =>
        CountMelodies(CurrentMelodyMask(st, player));

    private static bool HasCompletedMelody(TSimState st, TPlayer player) =>
        CurrentMelodyMask(st, player) == (WahMelody | ChoMelody | KiMelody);

    private static bool IsFirstStartedMelody(TSimState st, TPlayer player, int tag, long playId)
    {
        foreach (var play in player.StartedPlays)
            if ((play.Melodies & tag) != 0 && play.Turn.Matches(st)) return play.PlayId == playId;
        return false;
    }

    // LostLutePower counts started plays, not completed plays or first-play identity.
    private static int CountFirstStartedMelodies(TSimState st, TPlayer player, int tags)
    {
        int seenOnce = 0, seenAgain = 0;
        foreach (var play in player.StartedPlays)
        {
            int matching = play.Melodies & tags;
            if (matching == 0 || !play.Turn.Matches(st)) continue;
            seenAgain |= seenOnce & matching;
            seenOnce |= matching;
        }
        return CountMelodies(seenOnce & ~seenAgain);
    }

    private static int CountCombatCards(TPlayer player, Func<TCard, bool> filter) =>
        player.Hand.Count(filter) + player.Draw.Count(filter) + player.Discard.Count(filter) +
        player.Exhaust.Count(filter) + player.Play.Count(filter);

    private static void ExecHistoricalAttack(TSimState st, TPlayer player, TCard card, HandwrittenCard script,
        int currentPayment, int? chosen, bool upgraded)
    {
        int count = 0;
        decimal damage;
        switch (script)
        {
            case HandwrittenCard.Finisher:
            case HandwrittenCard.LunarBlast:
                bool finisher = script == HandwrittenCard.Finisher;
                count = CountFinishedThisTurn(st, player, finisher ? "attack" : "skill");
                damage = finisher ? (upgraded ? 8m : 6m) : (upgraded ? 5m : 4m);
                break;
            case HandwrittenCard.PullFromBelow:
                foreach (var played in player.FinishedPlays)
                    if (played.Ethereal) count++;
                damage = upgraded ? 7m : 5m;
                break;
            case HandwrittenCard.RhythmStrike:
                count = 1 + CountMelodiesThisTurn(st, player);
                damage = upgraded ? 5m : 4m;
                break;
            case HandwrittenCard.TearAsunder:
                count = 1 + player.UnblockedDamageHits;
                damage = upgraded ? 7m : 5m;
                break;
            case HandwrittenCard.Spite:
                count = player.LastUnblockedDamage is { } lastHit && lastHit.Matches(st) ? (upgraded ? 3 : 2) : 1;
                damage = 5m;
                break;
            case HandwrittenCard.HelixDrill:
                foreach (var (turn, energy) in player.EnergySpent)
                    if (turn.Matches(st)) count += energy;
                count -= currentPayment;
                damage = upgraded ? 5m : 3m;
                break;
            case HandwrittenCard.Radiate:
                foreach (var (turn, stars) in player.StarsGained)
                    if (turn.Matches(st)) count += stars;
                damage = upgraded ? 4m : 3m;
                break;
            default:
                throw new InvalidOperationException($"Unsupported history attack: {script}");
        }
        ExecuteDamageHits(st, player.Cid, script == HandwrittenCard.Radiate ? "AllEnemies" : "ChosenTarget",
            chosen, damage, count, ValuePropFlags.Move, card);
    }

    private static bool IsHistoricalAttack(HandwrittenCard? card) => card is HandwrittenCard.Finisher or
        HandwrittenCard.LunarBlast or HandwrittenCard.PullFromBelow or HandwrittenCard.RhythmStrike or
        HandwrittenCard.TearAsunder or HandwrittenCard.Spite or HandwrittenCard.HelixDrill or HandwrittenCard.Radiate;

    private static TCreature? FindOsty(TSimState st, int pid)
    {
        foreach (var candidate in st.Creatures)
            if (candidate.Entry == "OSTY" && candidate.PetOwnerId == pid)
                return candidate;
        return null;
    }

    private static TCreature? FindLivingOsty(TSimState st, int pid) =>
        FindOsty(st, pid) is { Hp: > 0 } osty ? osty : null;

    private static int CountOtherOstyCards(List<TCard> pile, TCard source)
    {
        int count = 0;
        foreach (var candidate in pile)
            if (candidate.HasOstyAttackTag && !ReferenceEquals(source, candidate)) count++;
        return count;
    }

    private static void KillOsty(TSimState st, TCreature osty)
    {
        int lost = osty.Hp;
        osty.Hp = 0;
        DispatchOstyHpLost(st, osty, lost);
        FinalizeTimelineDeath(st, osty, null);
    }

    private static void ExecOstyAttack(TSimState st, TPlayer owner, TCardPlay play, HandwrittenCard kind,
        int? chosen, bool upgraded)
    {
        var card = play.Card;
        if (FindLivingOsty(st, owner.Pid) is not { } osty) return;
        decimal damage = kind switch
        {
            HandwrittenCard.Poke => upgraded ? 9m : 6m,
            HandwrittenCard.SweepingGaze => upgraded ? 15m : 10m,
            HandwrittenCard.HighFive => upgraded ? 13m : 11m,
            HandwrittenCard.BoneShards => upgraded ? 12m : 9m,
            HandwrittenCard.Protector => (upgraded ? 15m : 10m) + osty.MaxHp,
            HandwrittenCard.Unleash => (upgraded ? 9m : 6m) + osty.Hp,
            HandwrittenCard.Rattle => upgraded ? 9m : 7m,
            HandwrittenCard.Fetch => upgraded ? 6m : 3m,
            HandwrittenCard.Snap => upgraded ? 10m : 7m,
            HandwrittenCard.Flatten => upgraded ? 16m : 12m,
            HandwrittenCard.RightHandHand => upgraded ? 6m : 4m,
            HandwrittenCard.SicEm => upgraded ? 6m : 5m,
            HandwrittenCard.Squeeze => (upgraded ? 30m : 25m) + (upgraded ? 6m : 5m) *
                (CountOtherOstyCards(owner.Hand, card) + CountOtherOstyCards(owner.Draw, card) +
                 CountOtherOstyCards(owner.Discard, card) + CountOtherOstyCards(owner.Exhaust, card) +
                 CountOtherOstyCards(owner.Play, card)),
            _ => throw new InvalidOperationException($"Unsupported Osty attack: {kind}")
        };
        int hits = 1;
        if (kind == HandwrittenCard.Rattle)
            foreach (var (turn, attacker) in owner.OstyAttacks)
                if (attacker == osty.Id && turn.Matches(st)) hits++;
        string target = kind switch
        {
            HandwrittenCard.HighFive or HandwrittenCard.BoneShards => "AllEnemies",
            HandwrittenCard.SweepingGaze => "RandomEnemy",
            _ => "ChosenTarget"
        };
        ExecuteDamageHits(st, osty.Id, target, chosen, damage, hits, ValuePropFlags.Move, card);
        if (kind == HandwrittenCard.HighFive)
        {
            // High Five applies Vulnerable from the card owner after Osty's attack.
            foreach (var enemy in st.Creatures)
                if (enemy.Side == 2 && enemy.Hp > 0)
                    WireApplyPower(st, enemy.Id, "VULNERABLE_POWER", true, false, upgraded ? 3 : 2);
        }
        else if (kind == HandwrittenCard.BoneShards)
        {
            if (CanRunCombatEffect(st))
                WireGainBlock(st, owner.Cid, upgraded ? 12m : 9m, ValuePropFlags.Move, play);
            if (FindLivingOsty(st, owner.Pid) is { } surviving) KillOsty(st, surviving);
        }
        else if (kind == HandwrittenCard.Fetch)
        {
            foreach (var finished in owner.FinishedPlays)
                if (finished.CardId == card.InstId && finished.Turn.Matches(st)) return;
            WireDrawCards(st, owner, 1);
        }
    }

    private static TCard? SampleCombatCard(TSimState st, List<TCard> candidates)
    {
        if (candidates.Count == 0) return null;
        var rng = st.CombatCardSelectionRng ?? throw new WireReplayRejected("missing combat card selection RNG");
        return candidates[rng.NextInt(candidates.Count)];
    }

    private static void ExecHandwrittenCard(TSimState st, TPlayer p, TCardPlay play, HandwrittenCard script,
        int spent, int capturedEnergy, int capturedStars, int? chosen)
    {
        if (script == HandwrittenCard.NoOnPlay) return;
        var card = play.Card;
        bool upgraded = card.UpgradeLevel > 0;
        if (script == HandwrittenCard.HiddenGem)
        {
            var eligible = p.Draw.FindAll(static c => !c.Unplayable && c.CardType is not ("curse" or "quest") &&
                EnchantedReplayCount(c) < 1);
            var preferred = eligible.FindAll(static c => c.CardType is "attack" or "skill" or "power");
            if (SampleCombatCard(st, preferred.Count == 0 ? eligible : preferred) is { } chosenCard)
                chosenCard.BaseReplayCount += upgraded ? 3 : 2;
            return;
        }
        if (script is HandwrittenCard.TrueGrit or HandwrittenCard.Cinder)
        {
            if (script == HandwrittenCard.Cinder)
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 24m : 18m, 1, ValuePropFlags.Move, card);
            else
                WireGainBlock(st, p.Cid, 7m, ValuePropFlags.Move, play);
            if (SampleCombatCard(st, p.Hand) is { } chosenCard)
                ExhaustWireCard(st, p, p.Hand, chosenCard);
            return;
        }
        if (IsHistoricalAttack(script))
        {
            ExecHistoricalAttack(st, p, card, script, spent, chosen, upgraded);
            return;
        }
        if (script == HandwrittenCard.SicEm)
        {
            ExecOstyAttack(st, p, play, script, chosen, upgraded);
            if (chosen is int victim && st.FindC(victim) is { Hp: > 0 })
                WireApplyPower(st, victim, "SIC_EM_POWER", true, false, upgraded ? 4m : 3m, applier: p.Cid);
            return;
        }
        if (script is HandwrittenCard.Poke or HandwrittenCard.SweepingGaze or HandwrittenCard.HighFive or
            HandwrittenCard.BoneShards or HandwrittenCard.Protector or HandwrittenCard.Unleash or
            HandwrittenCard.Squeeze or HandwrittenCard.Rattle or HandwrittenCard.Fetch or HandwrittenCard.Flatten or
            HandwrittenCard.RightHandHand)
        {
            ExecOstyAttack(st, p, play, script, chosen, upgraded);
            return;
        }
        if (script == HandwrittenCard.LegionOfBone)
        {
            var recipients = st.Creatures.Where(c => c.Hp > 0 && c.Pid.HasValue).Select(c => c.Pid!.Value).ToArray();
            foreach (int pid in recipients)
                if (st.FindP(pid) is { } recipient) SummonOsty(st, recipient, upgraded ? 8m : 6m);
            return;
        }
        if (script == HandwrittenCard.Yoga)
        {
            if (st.FindC(p.Cid) is not { } caster) return;
            var targets = st.Creatures.Where(c => c.Side == caster.Side && c.Hp > 0 && c.Pid.HasValue)
                .Select(c => c.Id).ToArray();
            foreach (int teammateId in targets)
                WireApplyPower(st, teammateId, "STRETCH_POWER", false, false, upgraded ? 8m : 6m, applier: p.Cid);
            return;
        }
        if (script is HandwrittenCard.HuddleUp or HandwrittenCard.SelfDeprecate or HandwrittenCard.EnergySurge or
            HandwrittenCard.Rally or HandwrittenCard.Plot or HandwrittenCard.GlimpseBeyond or HandwrittenCard.BladeSymphony)
        {
            ExecWireTeamCard(st, p, play, script, upgraded);
            return;
        }
        void CreateShivs(int count) => CreateWireShivs(st, p, count);
        switch (script)
        {
            case HandwrittenCard.Armaments:
                WireGainBlock(st, p.Cid, 5m, ValuePropFlags.Move, play);
                UpgradeWirePile(st, p.Hand, card);
                return;
            case HandwrittenCard.Apotheosis:
                UpgradeWirePile(st, p.Hand, card);
                UpgradeWirePile(st, p.Draw, card);
                UpgradeWirePile(st, p.Discard, card);
                UpgradeWirePile(st, p.Exhaust, card);
                UpgradeWirePile(st, p.Play, card);
                return;
            case HandwrittenCard.QuickShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 13m : 10m, 1);
                return;
            case HandwrittenCard.FoolishShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 20m : 15m, 1);
                return;
            case HandwrittenCard.Florescence:
                ResolveFlorescence(st, p, upgraded);
                return;
            case HandwrittenCard.TheShot:
                ShootArrowAtTarget(st, p, chosen, card, (upgraded ? 13m : 10m) * card.FlorescenceExhausted!.Value, 1);
                return;
            case HandwrittenCard.MelodicShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 13m : 12m, 1 + CountMelodiesThisTurn(st, p));
                return;
            case HandwrittenCard.RainShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 15m : 12m, 1, ArrowShotEffect.Splash);
                return;
            case HandwrittenCard.Omnislice:
                if (chosen is int sliceTarget && st.FindC(p.Cid) is { Hp: > 0 } slicer)
                {
                    var capture = BeginAttackPowers(st, slicer, ValuePropFlags.Move, card);
                    int targetSide = OpposingSide(slicer);
                    var groups = CaptureAttackReceipts(st, slicer, targetSide, ValuePropFlags.Move, card);
                    ApplyHitWithSplash(st, slicer, sliceTarget, card, upgraded ? 11m : 8m, ValuePropFlags.Move, groups);
                    FinishAttack(st, slicer, capture, targetSide, ValuePropFlags.Move, card, groups);
                }
                return;
            case HandwrittenCard.EchoingSlash:
                if (st.FindC(p.Cid) is { Hp: > 0 } slasher)
                    ApplyEchoingSlash(st, slasher, card, upgraded ? 13m : 10m);
                return;
            case HandwrittenCard.BlossomShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 14m : 11m, 1, ArrowShotEffect.Stretch);
                return;
            case HandwrittenCard.RapidShot:
                ShootArrowAtTarget(st, p, chosen, card, 3m, upgraded ? 4 : 3);
                return;
            case HandwrittenCard.RepeatShot:
                int shotCount = ResolveWireXValue(st, card, capturedEnergy);
                if (shotCount > 0) ShootArrowAtTarget(st, p, chosen, card, upgraded ? 20m : 15m, shotCount);
                return;
            case HandwrittenCard.HeavyShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 25m : 20m, 1);
                return;
            case HandwrittenCard.HobblingShot:
                if (chosen is int hobbled && ShootArrowAtTarget(st, p, hobbled, card, upgraded ? 14m : 13m, 1) &&
                    st.FindC(hobbled) is { Hp: > 0 })
                {
                    decimal layers = upgraded ? 2m : 1m;
                    WireApplyPower(st, hobbled, "WEAK_POWER", true, false, layers, applier: p.Cid);
                    WireApplyPower(st, hobbled, "VULNERABLE_POWER", true, false, layers, applier: p.Cid);
                }
                return;
            case HandwrittenCard.TrickShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 15m : 12m, 1);
                return;
            case HandwrittenCard.DivineShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 50m : 40m, 1);
                return;
            case HandwrittenCard.SkyShot:
                ShootArrowAtTarget(st, p, chosen, card, upgraded ? 40m : 30m, 1);
                return;
            case HandwrittenCard.EpicRetrieval:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 20m : 15m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.WhistlingArrows:
                WireGainBlock(st, p.Cid, upgraded ? 4m : 3m, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.Uproot:
                if (DislodgeOwnArrows(st, p, card, chosen) is { } uprooted)
                    WireApplyPower(st, uprooted.Id, "VULNERABLE_POWER", true, false, upgraded ? 4m : 3m, applier: p.Cid);
                return;
            case HandwrittenCard.Wrest:
                if (DislodgeOwnArrows(st, p, card, chosen) != null)
                    WireDrawCards(st, p, upgraded ? 3 : 2);
                return;
            case HandwrittenCard.CalculatedGamble:
                if (CanRunCombatEffect(st))
                    DiscardWireCards(st, p, p.Hand.ToArray(), redraw: true);
                return;
            case HandwrittenCard.MementoMori:
                TCreature? weakest = null;
                foreach (var enemy in st.Creatures)
                    if (IsLivingAttackTarget(enemy, 2, false) && (weakest == null || enemy.Hp < weakest.Hp))
                        weakest = enemy;
                if (weakest != null)
                    ExecuteDamageHits(st, p.Cid, "ChosenTarget", weakest.Id, upgraded ? 23m : 19m, 1,
                        ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.BulletTime:
                foreach (var held in p.Hand)
                {
                    if (held.CostsX) continue;
                    held.SetEnergyCost(0, CostExpiry.Turn | CostExpiry.Played);
                    (held.StarCostModifiers ??= []).Add(new(0, CostExpiry.Turn | CostExpiry.Played));
                }
                WireApplyPower(st, p.Cid, "NO_DRAW_POWER", true, false, 1m, isSingle: true, applier: p.Cid);
                return;
            case HandwrittenCard.Enlightenment:
                foreach (var held in p.Hand)
                    held.SetEnergyCost(1, upgraded ? CostExpiry.Combat : CostExpiry.Turn | CostExpiry.Played, reduceOnly: true);
                return;
            case HandwrittenCard.ExpectAFight:
                WireGainBlock(st, p.Cid, upgraded ? 20m : 15m, ValuePropFlags.Move, play);
                foreach (var held in p.Hand)
                    if (held.CardType == "attack" && !held.CostsX) held.AddEnergyCost(-1, CostExpiry.Played);
                return;
            case HandwrittenCard.KinglyKick:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 35m : 27m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.CrescentSpear:
                int stars = CountCombatCards(p, static c => c.StarCost > 0 || c.StarCostX);
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, 8m + (upgraded ? 3m : 2m) * stars,
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.PerfectedStrike:
                int strikes = CountCombatCards(p, static c => c.HasStrikeTag);
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, 6m + (upgraded ? 3m : 2m) * strikes,
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.PreciseCut:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, (upgraded ? 16m : 13m) - 2m * p.Hand.Count,
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Mirage:
                int poison = 0;
                foreach (var enemy in st.Creatures)
                    if (enemy.Side == 2 && enemy.Hp > 0) poison += enemy.GetPowerAmt("POISON_POWER");
                WireGainBlock(st, p.Cid, poison, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.Coda:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 55m : 40m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.ChoLimbs:
                WireGainBlock(st, p.Cid, upgraded ? 7m : 5m, ValuePropFlags.Move, play);
                WireGainBlock(st, p.Cid, upgraded ? 7m : 5m, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.ChoKi:
                int stretch = st.FindC(p.Cid)?.GetPowerAmt("STRETCH_POWER") ?? 0;
                WireGainBlock(st, p.Cid, upgraded ? 11m : 8m, ValuePropFlags.Move, play);
                if (stretch > 0)
                    WireApplyPower(st, p.Cid, "STRETCH_POWER", false, false, stretch, applier: p.Cid);
                return;
            case HandwrittenCard.Cascade:
                AutoPlayDrawTop(st, p, (long)ResolveWireXValue(st, card, capturedEnergy) + (upgraded ? 1 : 0), false);
                return;
            case HandwrittenCard.Havoc:
                AutoPlayDrawTop(st, p, 1, true);
                return;
            case HandwrittenCard.TheDevil:
                var devilHand = p.Hand.ToArray();
                foreach (var held in devilHand)
                    ExhaustWireCard(st, p, p.Hand, held);
                AutoPlayDrawTop(st, p, devilHand.Length, forceExhaust: false, upgrade: upgraded);
                return;
            case HandwrittenCard.KiRest:
                WireApplyPower(st, p.Cid, "ENERGY_NEXT_TURN_POWER", false, false, upgraded ? 6m : 5m, applier: p.Cid);
                if ((CurrentMelodyMask(st, p) & (WahMelody | ChoMelody)) != 0)
                    WireApplyPower(st, p.Cid, "RETAIN_HAND_POWER", false, false, 1m, applier: p.Cid);
                return;
            case HandwrittenCard.WahBlast:
                int wahHits = (CurrentMelodyMask(st, p) & (ChoMelody | KiMelody)) != 0 ? 2 : 1;
                ExecuteDamageHits(st, p.Cid, "AllEnemies", chosen, upgraded ? 18m : 14m, wahHits, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.SteadyCadence:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 13m : 10m, 1, ValuePropFlags.Move, card);
                WireDrawCards(st, p, CountMelodiesThisTurn(st, p));
                return;
            case HandwrittenCard.HarmonicShield:
                WireGainBlock(st, p.Cid, (upgraded ? 7m : 5m) * CountMelodiesThisTurn(st, p), ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.Ftl:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 6m : 5m, 1, ValuePropFlags.Move, card);
                if (CountFinishedThisTurn(st, p) < (upgraded ? 4 : 3))
                    WireDrawCards(st, p, 1);
                return;
            case HandwrittenCard.AllForOne:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 14m : 10m, 1, ValuePropFlags.Move, card);
                ReturnCardsToHand(st, p, bladesOnly: false);
                return;
            case HandwrittenCard.SummonForth:
                ReturnCardsToHand(st, p, bladesOnly: true);
                Forge(st, p, upgraded ? 11m : 8m);
                return;
            case HandwrittenCard.NoEscape:
                if (chosen is int victim && st.FindC(victim) is { } doomed)
                    WireApplyPower(st, victim, "DOOM_POWER", true, false,
                        (upgraded ? 15m : 10m) + 5m * Math.Floor(doomed.GetPowerAmt("DOOM_POWER") / 10m), applier: p.Cid);
                return;
            case HandwrittenCard.EscapePlan:
                if (WireDrawOne(st, p)?.CardType == "skill")
                    WireGainBlock(st, p.Cid, upgraded ? 5m : 3m, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.Pillage:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 9m : 6m, 1, ValuePropFlags.Move, card);
                while (WireDrawOne(st, p)?.CardType == "attack" && p.Hand.Count < MaxCardsInHand) { }
                return;
            case HandwrittenCard.EvilEye:
            case HandwrittenCard.DeathsDoor:
                bool evilEye = script == HandwrittenCard.EvilEye;
                var stamp = evilEye ? p.LastExhaust : p.LastDoomApplication;
                int gains = stamp?.Matches(st) == true ? evilEye ? 2 : 3 : 1;
                decimal block = evilEye ? upgraded ? 11m : 8m : upgraded ? 7m : 6m;
                for (int i = 0; i < gains; i++)
                    WireGainBlock(st, p.Cid, block, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.ForgottenRitual:
                if (p.LastExhaust?.Matches(st) == true) GainEnergy(st, p, upgraded ? 4 : 3);
                return;
            case HandwrittenCard.Expose:
                if (chosen is int exposedId && st.FindC(exposedId) is { } exposed)
                {
                    LoseWireBlock(st, exposed, exposed.Block, st.FindC(p.Cid));
                    exposed.Powers.RemoveAll(power => power.Entry == "ARTIFACT_POWER");
                    WireApplyPower(st, exposedId, "VULNERABLE_POWER", true, false, upgraded ? 3m : 2m, applier: p.Cid);
                }
                return;
            case HandwrittenCard.Darkness:
                ChannelOrb(st, p, "dark");
                foreach (var orb in p.Orbs)
                    if (orb.Kind == "dark")
                        for (int i = 0; i < (upgraded ? 2 : 1) && CanRunCombatEffect(st); i++)
                            OracleApplyOrbPassive(st, p, orb);
                return;
            case HandwrittenCard.TeslaCoil:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 4m : 3m, 1, ValuePropFlags.Move, card);
                if (chosen is not int coilTarget || !CanRunCombatEffect(st)) return;
                foreach (var orb in p.Orbs.Where(orb => orb.Kind == "lightning").ToArray())
                    for (int i = 0; i < (upgraded ? 2 : 1) && CanRunCombatEffect(st); i++)
                        OracleApplyOrbPassive(st, p, orb, coilTarget);
                return;
            case HandwrittenCard.CaptureSpirit:
                if (chosen is int spiritTarget)
                    TApplyDamageHit(st, p.Cid, spiritTarget, upgraded ? 4m : 3m,
                        ValuePropFlags.Move | ValuePropFlags.Unpowered | ValuePropFlags.Unblockable, card);
                AddGeneratedCards(st, p, "SOUL", "draw", upgraded ? 4 : 3, "random");
                return;
            case HandwrittenCard.Reave:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 13m : 10m, 1, ValuePropFlags.Move, card);
                AddGeneratedCards(st, p, "SOUL", "draw", 1, "random", upgraded);
                return;
            case HandwrittenCard.Severance:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 18m : 13m, 1, ValuePropFlags.Move, card);
                int firstSoul = st.NextInstanceId;
                st.NextInstanceId += 3;
                var soulDefaults = Tier2OracleData.GeneratedCardDefaults["SOUL"];
                for (int i = 0; i < 3 && st.IsInProgress; i++)
                    InsertGeneratedCard(st, p, p, MakeGeneratedCard("SOUL", soulDefaults, p.Pid, firstSoul + i),
                        i == 0 ? "draw" : i == 1 ? "discard" : "hand", i == 0 ? "random" : "bottom");
                return;
            case HandwrittenCard.BladeDance:
                CreateShivs(upgraded ? 4 : 3);
                return;
            case HandwrittenCard.CloakAndDagger:
                WireGainBlock(st, p.Cid, 6m, ValuePropFlags.Move, play);
                CreateShivs(upgraded ? 2 : 1);
                return;
            case HandwrittenCard.FanOfKnives:
                WireApplyPower(st, p.Cid, "FAN_OF_KNIVES_POWER", false, false, 1, true);
                CreateShivs(upgraded ? 5 : 4);
                return;
            case HandwrittenCard.LeadingStrike:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 6m : 3m, 1, ValuePropFlags.Move, card);
                CreateShivs(2);
                return;
            case HandwrittenCard.Shiv:
                ExecuteDamageHits(st, p.Cid, st.FindC(p.Cid)!.HasPower("FAN_OF_KNIVES_POWER") ? "AllEnemies" : "ChosenTarget",
                    chosen, upgraded ? 6m : 4m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.TheMoon:
                CreateShivBatch(st, p, MaxCardsInHand - p.Hand.Count, upgraded);
                return;
            case HandwrittenCard.UpMySleeve:
                CreateShivs(upgraded ? 4 : 3);
                card.AddEnergyCost(-1, CostExpiry.Combat);
                return;
            case HandwrittenCard.Scrawl:
                WireDrawCards(st, p, Math.Max(0, MaxCardsInHand - p.Hand.Count));
                return;
            case HandwrittenCard.CrashLanding:
                ExecuteDamageHits(st, p.Cid, "AllEnemies", null, upgraded ? 26m : 21m, 1, ValuePropFlags.Move, card);
                AddGeneratedCards(st, p, "DEBRIS", "hand", Math.Max(0, MaxCardsInHand - p.Hand.Count), "bottom");
                return;
            case HandwrittenCard.Stardust:
                ExecuteDamageHits(st, p.Cid, "RandomEnemy", null, upgraded ? 7m : 5m,
                    ResolveWireXValue(st, card, capturedStars), ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Flechettes:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 7m : 5m,
                    p.Hand.Count(c => c.CardType == "skill"), ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Fisticuffs:
                int dealt = ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 9m : 7m,
                    1, ValuePropFlags.Move, card, measure: DamageMeasure.IncludingOverkill);
                if (CanRunCombatEffect(st))
                    WireGainBlock(st, p.Cid, dealt, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.BlightStrike:
                int total = ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 10m : 8m,
                    1, ValuePropFlags.Move, card, measure: DamageMeasure.TotalDamage);
                if (chosen is int blighted)
                    WireApplyPower(st, blighted, "DOOM_POWER", true, false, total, applier: p.Cid);
                return;
            case HandwrittenCard.BeatIntoShape:
                if (chosen is not int forgedTarget) return;
                int step = upgraded ? 7 : 5;
                int results = ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, step, 1,
                    ValuePropFlags.Move, card, measure: DamageMeasure.ResultCount);
                Forge(st, p, step * (1 + CountPoweredHits(st, forgedTarget, p.Cid) - results));
                return;
            case HandwrittenCard.GangUp:
                if (chosen is not int gangTarget || st.FindC(p.Cid) is not { } caster) return;
                int teammateHits = CountPoweredHits(st, gangTarget, caster.Id, caster.Side);
                ExecuteDamageHits(st, caster.Id, "ChosenTarget", chosen, 5m + (upgraded ? 7m : 5m) * teammateHits,
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Rend:
                if (chosen is not int tornTarget || st.FindC(tornTarget) is not { } torn) return;
                int debuffs = 0;
                foreach (var power in torn.Powers)
                    if ((power.AllowNeg && !power.IsSingle && power.Amt < 0 || power.IsDebuff &&
                        (power.AllowNeg || power.Amt >= 0)) && !Tier2OracleData.TemporaryPowerLinks.ContainsKey(power.Entry))
                        debuffs++;
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, (upgraded ? 12m : 10m) + (upgraded ? 8m : 5m) * debuffs,
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Dominate:
                if (chosen is not int dominatedId || st.FindC(dominatedId) is not { } dominated) return;
                WireApplyPower(st, dominatedId, "VULNERABLE_POWER", true, false, upgraded ? 2m : 1m, applier: p.Cid);
                WireApplyPower(st, p.Cid, "STRENGTH_POWER", false, true, dominated.GetPowerAmt("VULNERABLE_POWER"), applier: p.Cid);
                return;
            case HandwrittenCard.Sunder:
            case HandwrittenCard.KnockoutBlow:
            case HandwrittenCard.Timber:
                decimal firstHit = script switch
                {
                    HandwrittenCard.Sunder => upgraded ? 34m : 26m,
                    HandwrittenCard.KnockoutBlow => upgraded ? 38m : 30m,
                    _ => upgraded ? 25m : 20m
                };
                if (ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, firstHit, 1, ValuePropFlags.Move,
                        card, measure: DamageMeasure.Kills) == 0) return;
                if (script == HandwrittenCard.Sunder) GainEnergy(st, p, 3);
                else if (script == HandwrittenCard.KnockoutBlow) GainStars(st, p, 5);
                else ExecuteDamageHits(st, p.Cid, "AllEnemies", null, upgraded ? 35m : 30m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.BouncingFlask:
                for (int i = 0; i < (upgraded ? 4 : 3); i++)
                {
                    if (RandomLivingEnemy(st) is not { } rolled) break;
                    WireApplyPower(st, rolled.Id, "POISON_POWER", true, false, 3m, applier: p.Cid);
                }
                return;
            case HandwrittenCard.MoltenFist:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 14m : 10m, 1, ValuePropFlags.Move, card);
                if (chosen is int moltenTarget && st.FindC(moltenTarget) is { Hp: > 0 } moltenEnemy)
                {
                    int currentVulnerable = moltenEnemy.GetPowerAmt("VULNERABLE_POWER");
                    if (currentVulnerable > 0)
                        WireApplyPower(st, moltenTarget, "VULNERABLE_POWER", true, false, currentVulnerable, applier: p.Cid);
                }
                return;
            case HandwrittenCard.PactsEnd:
                if (p.Exhaust.Count >= 3)
                    ExecuteDamageHits(st, p.Cid, "AllEnemies", null, upgraded ? 24m : 18m, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.SoulStorm:
                int souls = p.Exhaust.Count(c => c.Entry == "SOUL");
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, 9m + souls * (upgraded ? 6m : 4m),
                    1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Restlessness:
                if (p.Hand.Exists(inHand => !ReferenceEquals(inHand, card))) return;
                int rest = upgraded ? 3 : 2;
                for (int i = 0; i < rest; i++) WireDrawCards(st, p, 1);
                GainEnergy(st, p, rest);
                return;
            case HandwrittenCard.Sacrifice:
                if (FindLivingOsty(st, p.Pid) is not { } sacrifice) return;
                int sacrificeBlock = sacrifice.MaxHp * 3;
                KillOsty(st, sacrifice);
                if (CanRunCombatEffect(st)) WireGainBlock(st, p.Cid, sacrificeBlock, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.Shatter:
                ExecuteDamageHits(st, p.Cid, "AllEnemies", null, upgraded ? 11m : 7m, 1, ValuePropFlags.Move, card);
                int orbCount = p.Orbs.Count;
                for (int i = 0; i < orbCount; i++) EvokeFrontRepeated(st, p, 2);
                return;
            case HandwrittenCard.SecondWind:
                foreach (var candidate in p.Hand.Where(c => c.CardType != "attack").ToArray())
                {
                    ExhaustWireCard(st, p, p.Hand, candidate);
                    if (CanRunCombatEffect(st))
                        WireGainBlock(st, p.Cid, upgraded ? 7m : 5m, ValuePropFlags.Move, play);
                }
                return;
            case HandwrittenCard.FiendFire:
            case HandwrittenCard.FlakCannon:
                bool flak = script == HandwrittenCard.FlakCannon;
                var snapshot = flak
                    ? new[] { p.Hand, p.Draw, p.Discard, p.Play }.SelectMany(pile => pile)
                        .Where(c => c.CardType == "status").ToArray()
                    : p.Hand.ToArray();
                foreach (var candidate in snapshot)
                    ExhaustWireCard(st, p, flak ? null : p.Hand, candidate);
                if (CanRunCombatEffect(st))
                    ExecuteDamageHits(st, p.Cid, flak ? "RandomEnemy" : "ChosenTarget", chosen,
                        flak ? (upgraded ? 11m : 8m) : (upgraded ? 10m : 7m),
                        snapshot.Length, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.SovereignBlade:
                var bladeOwner = st.FindC(p.Cid)!;
                ExecuteDamageHits(st, p.Cid, bladeOwner.HasPower("SEEKING_EDGE_POWER") ? "AllEnemies" : "ChosenTarget",
                    chosen, card.BaseDamage, 1, ValuePropFlags.Move, card);
                int parry = bladeOwner.GetPowerAmt("PARRY_POWER");
                if (parry > 0 && CanRunCombatEffect(st))
                    WireGainBlock(st, p.Cid, parry, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.AdaptiveStrike:
            case HandwrittenCard.Anger:
                bool adaptive = script == HandwrittenCard.AdaptiveStrike;
                decimal baseHit = adaptive ? (upgraded ? 23m : 18m) : (upgraded ? 8m : 6m);
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, baseHit, 1, ValuePropFlags.Move, card);
                CloneCardToPile(st, p, card, "discard", adaptive ? 0 : null);
                return;
            case HandwrittenCard.Undeath:
                WireGainBlock(st, p.Cid, upgraded ? 9m : 7m, ValuePropFlags.Move, play);
                CloneCardToPile(st, p, card, "discard");
                return;
            case HandwrittenCard.Anguish:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen,
                    (upgraded ? 7m : 6m) * (1 + p.SadnessGenerated), 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.DeathMarch:
                int extraDraws = 0;
                foreach (var drawn in p.DrawHistory)
                    if (drawn.IsExtraDrawThisTurn(st)) extraDraws++;
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen,
                    upgraded ? 9m + 6m * extraDraws : 8m + 4m * extraDraws, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Murder:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, 1m + p.DrawHistory.Count, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.GoldAxe:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, st.CardPlaysFinished, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Supermassive:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen,
                    5m + (upgraded ? 4m : 3m) * p.CardsGenerated, 1, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.ParticleWall:
                WireGainBlock(st, p.Cid, upgraded ? 12m : 9m, ValuePropFlags.Move, play);
                return;
            case HandwrittenCard.ShiningStrike:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 11m : 8m, 1, ValuePropFlags.Move, card);
                GainStars(st, p, 2);
                return;
            case HandwrittenCard.Barrage:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 7m : 5m, p.Orbs.Count, ValuePropFlags.Move, card);
                return;
            case HandwrittenCard.Chill:
                int enemies = st.Creatures.Count(c => c.Side == 2 && c.Hp > 0);
                for (int i = 0; i < enemies; i++) ChannelOrb(st, p, "frost");
                return;
            case HandwrittenCard.CompileDriver:
                ExecuteDamageHits(st, p.Cid, "ChosenTarget", chosen, upgraded ? 10m : 7m, 1, ValuePropFlags.Move, card);
                WireDrawCards(st, p, p.Orbs.Select(orb => orb.Kind).Distinct(StringComparer.Ordinal).Count());
                return;
            case HandwrittenCard.Voltaic:
                int priorChannels = p.LightningChanneled;
                for (int i = 0; i < priorChannels; i++) ChannelOrb(st, p, "lightning");
                return;
            case HandwrittenCard.DodgeAndRoll:
            case HandwrittenCard.Glitterstream:
            case HandwrittenCard.Prolong:
                if (!CanRunCombatEffect(st) || st.FindC(p.Cid) is not { Hp: > 0 } blockOwner) return;
                decimal delayed;
                if (script == HandwrittenCard.DodgeAndRoll)
                    delayed = WireGainBlock(st, p.Cid, upgraded ? 6m : 4m, ValuePropFlags.Move, play);
                else if (script == HandwrittenCard.Glitterstream)
                {
                    delayed = ModifyWireBlock(st, blockOwner, upgraded ? 7m : 5m, ValuePropFlags.Move, play);
                    WireGainBlock(st, p.Cid, upgraded ? 13m : 11m, ValuePropFlags.Move, play);
                }
                else delayed = blockOwner.Block;
                WireApplyPower(st, p.Cid, "BLOCK_NEXT_TURN_POWER", false, false, delayed);
                return;
        }
        if (script is HandwrittenCard.Dualcast or HandwrittenCard.Quadcast)
        {
            EvokeFrontRepeated(st, p, script == HandwrittenCard.Dualcast ? 2 : 4);
            return;
        }
        int x = ResolveWireXValue(st, card, capturedEnergy);
        if (script == HandwrittenCard.Dirge)
        {
            for (int i = 0; i < x; i++) SummonOsty(st, p, upgraded ? 4m : 3m);
            AddGeneratedCards(st, p, "SOUL", "draw", x, "random", upgraded);
            return;
        }
        if (script == HandwrittenCard.MultiCast)
        {
            EvokeFrontRepeated(st, p, x + (upgraded ? 1 : 0));
            return;
        }
        if (script == HandwrittenCard.Tempest)
        {
            int count = x + (upgraded ? 1 : 0);
            for (int i = 0; i < count; i++) ChannelOrb(st, p, "lightning");
            return;
        }
        if (script == HandwrittenCard.Malaise)
        {
            if (chosen is int id)
            {
                int amount = x + (upgraded ? 1 : 0);
                WireApplyPower(st, id, "STRENGTH_POWER", false, true, -amount);
                WireApplyPower(st, id, "WEAK_POWER", true, false, amount);
            }
            return;
        }
        var (target, damage) = script switch
        {
            HandwrittenCard.Eradicate => ("ChosenTarget", upgraded ? 14m : 11m),
            HandwrittenCard.HeavenlyDrill => ("ChosenTarget", upgraded ? 10m : 8m),
            HandwrittenCard.Skewer => ("ChosenTarget", upgraded ? 11m : 8m),
            HandwrittenCard.Volley => ("RandomEnemy", upgraded ? 14m : 10m),
            HandwrittenCard.Whirlwind => ("AllEnemies", upgraded ? 8m : 5m),
            _ => throw new InvalidOperationException($"No attack for {script}")
        };
        int hits = script == HandwrittenCard.HeavenlyDrill && x >= 4 ? 2 * x : x;
        ExecuteDamageHits(st, p.Cid, target, chosen, damage, hits, ValuePropFlags.Move, card);
    }

    private static int ResolveWireXValue(TSimState st, TCard card, int spent)
    {
        if (st.IsInProgress && !st.IsEnding && st.FindP(card.OwnerId) is { } owner)
            foreach (var relic in owner.Relics)
                if (!relic.IsMelted && relic.Entry == "CHEMICAL_X") spent += 2;
        return spent;
    }

    private static void RunWireAfterStarsSpent(TSimState st, TPlayer spender, int spent)
    {
        if (spent <= 0 || st.FindC(spender.Cid) is not { } owner) return;
        int block = owner.GetPowerAmt("CHILD_OF_THE_STARS_POWER");
        if (block > 0) WireGainBlock(st, owner.Id, (decimal)block * spent, ValuePropFlags.Unpowered);
        for (int i = 0; i < spender.Relics.Count; i++)
        {
            var relic = spender.Relics[i];
            if (relic.IsMelted) continue;
            if (relic.Entry == "MINI_REGENT" && relic.Counter <= 0)
            {
                spender.Relics[i] = relic with { Counter = 1 };
                WireApplyPower(st, owner.Id, "STRENGTH_POWER", false, true, 1m);
            }
            else if (relic.Entry == "GALACTIC_DUST")
            {
                int total = Math.Max(0, relic.Counter) + spent;
                spender.Relics[i] = relic with { Counter = total };
                if (total >= 10)
                {
                    int amount = (int)MathF.Floor((float)total / 10f) * 10;
                    WireGainBlock(st, owner.Id, amount, ValuePropFlags.Unpowered);
                    spender.Relics[i] = relic with { Counter = total % 10 };
                }
            }
        }
    }

    private enum ArrowShotEffect { None, Splash, Stretch }

    private static bool ShootArrowAtTarget(TSimState st, TPlayer player, int? chosen, TCard source, decimal damage, int hits,
        ArrowShotEffect effect = ArrowShotEffect.None)
    {
        if (chosen is not int id || st.FindC(id) is not { Hp: > 0 } target ||
            st.FindC(player.Cid) is not { Hp: > 0 } shooter || !CanRunCombatEffect(st)) return false;
        int slot = player.Arrows.FindLastIndex(static arrow => arrow.Status == TArrowStatus.Retrieved);
        if (slot >= 0) player.Arrows[slot] = player.Arrows[slot] with { Status = TArrowStatus.Away };
        AfterArrowShot(st, player, shooter, slot);
        if (slot < 0) return false;
        if (effect == ArrowShotEffect.Splash)
        {
            // Rain Shot groups direct damage under a powered context without FromArrow.
            var capture = BeginAttackPowers(st, shooter, ValuePropFlags.Move, source);
            int targetSide = OpposingSide(shooter);
            var groups = CaptureAttackReceipts(st, shooter, targetSide, ValuePropFlags.Move, source);
            try
            {
                if (target.Hp > 0)
                {
                    ApplyHitWithSplash(st, shooter, id, source, damage,
                        ValuePropFlags.Move | ValuePropFlags.FromArrow, groups);
                    AttachShotArrow(st, player, shooter, target, slot, source);
                }
            }
            finally
            {
                FinishAttack(st, shooter, capture, targetSide, ValuePropFlags.Move, source, groups);
            }
            return true;
        }
        if (target.Hp <= 0) return true;

        var measure = effect == ArrowShotEffect.Stretch ? DamageMeasure.IncludingOverkill : DamageMeasure.None;
        int dealt = ExecuteDamageHits(st, shooter.Id, "ChosenTarget", id, damage, hits,
            ValuePropFlags.Move | ValuePropFlags.FromArrow, source, measure: measure);
        if (effect == ArrowShotEffect.Stretch)
            WireApplyPower(st, shooter.Id, "STRETCH_POWER", false, false, dealt, applier: shooter.Id);
        AttachShotArrow(st, player, shooter, target, slot, source);
        return true;
    }

    private static void AttachShotArrow(TSimState st, TPlayer player, TCreature shooter, TCreature target, int slot,
        TCard source)
    {
        var power = FindImpaled(target, shooter.Id);
        if (power == null)
        {
            power = new TPower { Entry = "IMPALED_POWER", Impaled = new TImpaled([]) };
            // The native command still uses its temporary model when the enemy has left combat.
            if (target.Hp > 0 && CanRunCombatEffect(st))
            {
                power.InstId = st.NextInstanceId++;
                power.ApplierId = shooter.Id;
                power.Amt = 1;
                target.Powers.Add(power);
            }
        }
        var slots = power.Impaled!.Slots;
        slots.Add(slot);
        AfterArrowImpaled(st, shooter, slots);

        var arrow = player.Arrows[slot];
        if (arrow.DestroyAfterImpaled)
        {
            if (arrow.Status == TArrowStatus.Destroyed) return;
            if (target.Hp > 0)
            {
                slots.Remove(slot);
                RemoveEmptyImpaled(target, power);
            }
            player.Arrows[slot] = arrow with { Status = TArrowStatus.Destroyed };
        }
        else if (target.Hp == 0 && slots.Contains(slot))
        {
            DislodgeArrow(st, player, power, source);
        }
    }

    private static void ApplyHitWithSplash(TSimState st, TCreature attacker, int target, TCard source, decimal damage,
        ValuePropFlags primaryProps, List<List<DamageReceipt>>? groups)
    {
        var hit = AddAttackHitGroup(groups) ?? new List<DamageReceipt>();
        TApplyDamageHit(st, attacker.Id, target, damage, primaryProps, source, receipts: hit);
        if (primaryProps.HasFlag(ValuePropFlags.FromArrow))
            attacker.Powers.RemoveAll(static power => power.Entry is "AIM_POWER" or "QUIETUS_POWER");
        if (hit.Count == 0 || attacker.Hp <= 0) return;

        var primary = hit[0];
        List<int>? teammates = null;
        foreach (var creature in st.Creatures)
            if (creature.Id != target && IsLivingAttackTarget(creature, primary.Receiver.Side, false))
                (teammates ??= []).Add(creature.Id);
        if (teammates != null)
        {
            var splash = AddAttackHitGroup(groups);
            if (splash == null)
            {
                hit.Clear();
                splash = hit;
            }
            ExecuteDamageBatch(st, attacker, teammates, primary.TotalIncludingOverkill, ValuePropFlags.Move, source,
                splash, capOnly: true);
        }
    }

    private static void ApplyEchoingSlash(TSimState st, TCreature attacker, TCard source, decimal damage)
    {
        const ValuePropFlags props = ValuePropFlags.Move;
        var capture = BeginAttackPowers(st, attacker, props, source);
        int targetSide = OpposingSide(attacker);
        var groups = CaptureAttackReceipts(st, attacker, targetSide, props, source);
        var targets = new List<int>();
        List<DamageReceipt>? scratch = null;
        int pending = 1;
        while (pending > 0)
        {
            pending--;
            SnapshotAttackTargets(st, targets, targetSide, false);
            var group = AddAttackHitGroup(groups) ?? (scratch ??= []);
            pending += ExecuteDamageBatch(st, attacker, targets, damage, props, source, group, DamageMeasure.Kills);
            scratch?.Clear();
        }
        FinishAttack(st, attacker, capture, targetSide, props, source, groups);
    }

    private static void AfterArrowShot(TSimState st, TPlayer player, TCreature shooter, int slot)
    {
        // Only the shooter's powers and its own Whistling Arrows subscribe to this shot.
        // Snapshot the matching listeners in native power-then-pile order before moving any card.
        List<TPower>? powers = null;
        foreach (var power in shooter.Powers)
            if (power.Entry is "COVERING_FIRE_POWER" or "QUIETUS_POWER") (powers ??= []).Add(power);
        List<TCard>? whistling = null;
        if (slot >= 0)
            foreach (var card in player.Discard)
                if (card.Entry == "WHISTLING_ARROWS" && card.OwnerId == player.Pid) (whistling ??= []).Add(card);
        if (powers != null)
            foreach (var power in powers)
            {
                if (power.Entry == "COVERING_FIRE_POWER")
                {
                    foreach (var ally in st.Creatures)
                        if (ally.Side == shooter.Side && ally.Id != shooter.Id && ally.Hp > 0 && ally.Pid.HasValue)
                            WireGainBlock(st, ally.Id, power.Amt, ValuePropFlags.Unpowered);
                }
                else if (slot >= 0)
                    player.Arrows[slot] = player.Arrows[slot] with { DestroyAfterImpaled = true };
            }
        if (whistling != null)
            foreach (var card in whistling)
                if (player.Discard.Remove(card))
                    (player.Hand.Count < MaxCardsInHand ? player.Hand : player.Discard).Add(card);
    }

    private static void AfterArrowImpaled(TSimState st, TCreature shooter, List<int> slots)
    {
        if (!CanRunCombatEffect(st)) return;
        List<TPower>? powers = null;
        foreach (var power in shooter.Powers)
            if (power.Entry == "EXPLOSIVE_ARROWS_POWER") (powers ??= []).Add(power);
        if (powers != null)
            foreach (var power in powers)
            {
                if (slots.Count == 0) break;
                // The explosion has a dealer, but no card source. Its deaths can release more attachments.
                ExecuteDamageHits(st, shooter.Id, "AllEnemies", null, power.Amt, 1, ValuePropFlags.Unpowered, null);
            }
    }

    private static TPower? FindImpaled(TCreature target, int applierId)
    {
        foreach (var power in target.Powers)
            if (power.Impaled != null && power.ApplierId == applierId) return power;
        return null;
    }

    private static void RemoveEmptyImpaled(TCreature target, TPower power)
    {
        if (power.Impaled!.Slots.Count == 0) target.Powers.Remove(power);
    }

    private static TCreature? DislodgeOwnArrows(TSimState st, TPlayer player, TCard source, int? chosen)
    {
        if (chosen is not int id || st.FindC(id) is not { } target ||
            FindImpaled(target, player.Cid) is not { Impaled.Slots.Count: > 0 } power) return null;

        DislodgeAllArrows(st, player, power, source);
        RemoveEmptyImpaled(target, power);
        return target;
    }

    private static void AfterPoweredHitOnImpaled(TSimState st, TCreature target, int dealer, TCard? source)
    {
        if (FindImpaled(target, dealer) is not { Impaled: { } state } power || --state.HitCounter > 0) return;
        state.HitCounter = 3;
        if (st.FindC(dealer)?.Pid is int pid && st.FindP(pid) is { } owner)
            DislodgeArrow(st, owner, power, source);
        RemoveEmptyImpaled(target, power);
    }

    private static void EscapeCreature(TSimState st, TCreature creature)
    {
        if (!st.HasCombat || creature.Hp <= 0 || !st.Creatures.Contains(creature)) return;
        // The creature and its powers remain in combat until the last dislodge hook completes.
        ReleaseImpaled(st, creature, null, onDeath: false);
        creature.Powers.Clear();
        creature.MoveId = "";
        creature.StateLog.Clear();
        st.Creatures.Remove(creature);
        (st.EscapedCreatures ??= []).Add(creature);
    }

    private static void ReleaseImpaled(TSimState st, TCreature target, TCard? source, bool onDeath)
    {
        List<TPower>? powers = null;
        foreach (var power in target.Powers)
            if (power.Impaled != null) (powers ??= []).Add(power);
        if (powers == null) return;
        foreach (var power in powers)
        {
            if (power.ApplierId is int applier)
            {
                if (onDeath)
                {
                    if (st.FindC(applier) is { Hp: > 0, Pid: int pid } && st.FindP(pid) is { } owner)
                        DislodgeAllArrows(st, owner, power, source);
                }
                else
                {
                    // Arrow slots belong to the player even if their creature is dead.
                    foreach (var owner in st.Players)
                        if (owner.Cid == applier)
                        {
                            DislodgeAllArrows(st, owner, power, source);
                            break;
                        }
                }
            }
            if (onDeath) target.Powers.Remove(power);
        }
    }

    private static void DislodgeAllArrows(TSimState st, TPlayer owner, TPower power, TCard? source)
    {
        var slots = power.Impaled!.Slots;
        while (slots.Count != 0) DislodgeArrow(st, owner, power, source);
    }

    private static void DislodgeArrow(TSimState st, TPlayer owner, TPower power, TCard? source)
    {
        var slots = power.Impaled!.Slots;
        int slot = slots[0];
        slots.RemoveAt(0);
        var arrow = owner.Arrows[slot];
        if (arrow.DestroyAfterImpaled)
        {
            owner.Arrows[slot] = arrow with { Status = TArrowStatus.Destroyed };
            return;
        }
        AfterArrowDislodged(st, owner, power, source);
        owner.Arrows[slot] = new TArrowSlot(TArrowStatus.Retrieved);
    }

    private static void AfterArrowDislodged(TSimState st, TPlayer owner, TPower power, TCard? source)
    {
        if (!CanRunCombatEffect(st) || st.FindC(owner.Cid) is not { Hp: > 0 } shooter) return;
        // Other players' copies cannot react. Native listener order is powers, relics, then cards.
        bool epic = source is { Entry: "EPIC_RETRIEVAL" } && source.OwnerId == owner.Pid &&
            power.ApplierId == owner.Cid && (owner.Hand.Contains(source) || owner.Draw.Contains(source) ||
                owner.Discard.Contains(source) || owner.Exhaust.Contains(source) || owner.Play.Contains(source));
        foreach (var yah in shooter.Powers)
            if (yah.Entry == "YAH_POWER" && !yah.YahTriggered)
            {
                yah.YahTriggered = true;
                GainEnergy(st, owner, yah.Amt);
            }
        foreach (var relic in owner.Relics)
            if (!relic.IsMelted && relic.Entry == "TWINE")
                WireGainBlock(st, owner.Cid, 4m, ValuePropFlags.Unpowered);
        if (epic) GainEnergy(st, owner, source!.UpgradeLevel > 0 ? 4m : 3m);
    }

    private readonly record struct AttackPowerCapture(long CommandId, TCreature? CardOwner);

    // Attack hooks stop on the killing command, before TCheckWin commits the result.
    private static bool CanRunAttackHooks(TSimState st) =>
        CanRunCombatEffect(st) && st.Creatures.Exists(static creature => creature.Pid.HasValue && creature.Hp > 0);

    private static TCreature? FindAttackCardOwner(TSimState st, TCreature? dealer, TCard card) =>
        dealer?.Pid == card.OwnerId ? dealer : st.FindP(card.OwnerId) is { } owner ? st.FindC(owner.Cid) : null;

    private static AttackPowerCapture BeginAttackPowers(TSimState st, TCreature attacker, ValuePropFlags props, TCard? source)
    {
        if (!props.IsPoweredAttack()) return default;
        bool arrow = props.HasFlag(ValuePropFlags.FromArrow);
        long commandId = 0;
        foreach (var power in attacker.Powers)
            if (power.Entry == "VIGOR_POWER" || (arrow && power.Entry is ("AIM_POWER" or "QUIETUS_POWER")))
                BindAttackPower(st, power, source, ref commandId);

        // An Osty attack binds its player's Gigantification, but only Osty's own Vigor.
        TCreature? cardOwner = source is { CardType: "attack" } ? FindAttackCardOwner(st, attacker, source) : null;
        if (cardOwner != null)
            foreach (var power in cardOwner.Powers)
                if (power.Entry == "GIGANTIFICATION_POWER")
                    BindAttackPower(st, power, source, ref commandId);
        return new(commandId, cardOwner);
    }

    private static void BindAttackPower(TSimState st, TPower power, TCard? source, ref long commandId)
    {
        if (power.AttackBinding.HasValue) return;
        if (commandId == 0) commandId = ++st.NextAttackPowerBindingId;
        power.AttackBinding = new(commandId, source?.InstId, power.Amt);
    }

    private static void FinishAttackPowers(TCreature attacker, AttackPowerCapture capture)
    {
        if (capture.CommandId == 0) return;
        if (attacker.Hp > 0) FinishAttackPowersOn(attacker, capture.CommandId);
        if (capture.CardOwner is { Hp: > 0 } cardOwner && cardOwner != attacker)
            FinishAttackPowersOn(cardOwner, capture.CommandId);
    }

    private static int OpposingSide(TCreature attacker) => attacker.Side == 2 ? 1 : 2;

    private static bool IsOpposingPoweredAttack(TCreature attacker, int? targetSide, ValuePropFlags props) =>
        targetSide is int side && side != attacker.Side && props.IsPoweredAttack();

    private static List<List<DamageReceipt>>? CaptureAttackReceipts(TSimState st, TCreature attacker, int? targetSide,
        ValuePropFlags props, TCard? source)
    {
        if (IsOpposingPoweredAttack(attacker, targetSide, props) &&
            attacker.Powers.Exists(static power => power.Entry is "SUCK_POWER" or "PAINFUL_STABS_POWER"))
            return [];
        if (source != null && props.HasFlag(ValuePropFlags.Move) &&
            st.Creatures.Exists(static creature => creature.HasPower("SKITTISH_POWER")))
            return [];
        return null;
    }

    private static List<DamageReceipt>? AddAttackHitGroup(List<List<DamageReceipt>>? groups)
    {
        if (groups == null) return null;
        var group = new List<DamageReceipt>();
        groups.Add(group);
        return group;
    }

    private static void FinishAttack(TSimState st, TCreature attacker, AttackPowerCapture capture, int? targetSide,
        ValuePropFlags props, TCard? source, List<List<DamageReceipt>>? groups, TPlayer? summoner = null)
    {
        if (!CanRunAttackHooks(st)) return;
        FinishAttackPowers(attacker, capture);
        if (groups is { Count: > 0 })
            DispatchAttackReceiptPowers(st, attacker, groups, IsOpposingPoweredAttack(attacker, targetSide, props),
                source != null && props.HasFlag(ValuePropFlags.Move));
        if (summoner == null || st.FindC(summoner.Cid) is not { Hp: > 0 } ownerBody) return;
        foreach (var relic in summoner.Relics)
            if (relic is { Entry: "BONE_FLUTE", IsMelted: false })
                WireGainBlock(st, ownerBody.Id, 2m, ValuePropFlags.Unpowered);
        DiscountFlatten(summoner.Hand);
        DiscountFlatten(summoner.Draw);
        DiscountFlatten(summoner.Discard);
        DiscountFlatten(summoner.Exhaust);
        DiscountFlatten(summoner.Play);
    }

    private static void DispatchAttackReceiptPowers(TSimState st, TCreature attacker, List<List<DamageReceipt>> groups,
        bool opposingPoweredAttack, bool canTriggerSkittish)
    {
        // Native snapshots allied creatures before enemies, then each creature's powers in list order.
        // Pets summoned during replay can be stored after the enemies.
        List<(TCreature Owner, TPower Power)>? listeners = null;
        for (int side = 1; side <= 2; side++)
            foreach (var owner in st.Creatures)
            {
                if ((owner.Side == 2) != (side == 2)) continue;
                bool attackerPowers = opposingPoweredAttack && owner == attacker;
                bool skittish = canTriggerSkittish && owner.Hp > 0;
                if (!attackerPowers && !skittish) continue;
                foreach (var power in owner.Powers)
                    if ((attackerPowers && power.Entry is ("SUCK_POWER" or "PAINFUL_STABS_POWER")) ||
                        (skittish && power.Entry == "SKITTISH_POWER" && !power.SkittishTriggered))
                        (listeners ??= []).Add((owner, power));
            }

        if (listeners == null) return;
        foreach (var (owner, power) in listeners)
            switch (power.Entry)
            {
                case "SUCK_POWER":
                    ApplySuckAfterAttack(st, owner, power.Amt, groups);
                    break;
                case "PAINFUL_STABS_POWER":
                    ApplyPainfulStabsAfterAttack(st, power.Amt, groups);
                    break;
                case "SKITTISH_POWER":
                    ApplySkittishAfterAttack(st, owner, power, groups);
                    break;
            }
    }

    private static void ApplySuckAfterAttack(TSimState st, TCreature attacker, int amount, List<List<DamageReceipt>> groups)
    {
        int damagingGroups = 0;
        foreach (var group in groups)
        {
            // Remove every owner-body receipt in the same group, even if it came from another target.
            // Later listeners see the mutated groups; damage callbacks have already completed.
            for (int i = 0; i < group.Count; i++)
                if (group[i].Receiver.PetOwnerId is int pid && st.FindP(pid) is { } owner)
                    for (int j = group.Count - 1; j >= 0; j--)
                        if (group[j].Receiver.Id == owner.Cid)
                        {
                            group.RemoveAt(j);
                            if (j < i) i--;
                        }
            if (group.Exists(static receipt => receipt.HpLost > 0)) damagingGroups++;
        }
        if (damagingGroups > 0)
            WireApplyPower(st, attacker.Id, "STRENGTH_POWER", false, true, (decimal)amount * damagingGroups,
                applier: attacker.Id);
    }

    private static void ApplyPainfulStabsAfterAttack(TSimState st, int amount, List<List<DamageReceipt>> groups)
    {
        List<(TCreature Receiver, int Hits)>? recipients = null;
        foreach (var group in groups)
            foreach (var receipt in group)
            {
                if (!receipt.Receiver.Pid.HasValue) continue;
                recipients ??= [];
                int index = 0;
                while (index < recipients.Count && recipients[index].Receiver != receipt.Receiver) index++;
                int hit = receipt.HpLost > 0 ? 1 : 0;
                if (index == recipients.Count)
                    recipients.Add((receipt.Receiver, hit));
                else if (hit != 0)
                    recipients[index] = (receipt.Receiver, recipients[index].Hits + 1);
            }

        if (recipients == null) return;
        foreach (var (receiver, hits) in recipients)
            if (hits > 0 && receiver is { Hp: > 0, Pid: int pid } && st.FindP(pid) is { } player)
            {
                int count = amount * hits;
                for (int i = 0; i < count; i++)
                    AddGeneratedCards(st, null, "WOUND", "discard", 1, "bottom", recipient: player);
            }
    }

    private static void ApplySkittishAfterAttack(TSimState st, TCreature owner, TPower power, List<List<DamageReceipt>> groups)
    {
        foreach (var group in groups)
            foreach (var receipt in group)
            {
                if (receipt.Receiver != owner) continue;
                // A later unblocked hit must not override an earlier fully blocked result.
                if (receipt.HpLost != 0)
                {
                    power.SkittishTriggered = true;
                    WireGainBlock(st, owner.Id, power.Amt, ValuePropFlags.Unpowered);
                }
                return;
            }
    }

    private static void FinishAttackPowersOn(TCreature owner, long commandId)
    {
        for (int i = 0; i < owner.Powers.Count;)
        {
            var power = owner.Powers[i];
            if (power.AttackBinding is { } binding && binding.CommandId == commandId)
            {
                // Unlike Gigantification, surviving Vigor/Aim stacks stay bound to their original command.
                bool gigantification = power.Entry == "GIGANTIFICATION_POWER";
                if (gigantification) power.AttackBinding = null;
                if (power.Entry == "QUIETUS_POWER" ||
                    ModifyPowerAmountAndCheckRemoval(power, gigantification ? -1 : -binding.Started))
                {
                    owner.Powers.RemoveAt(i);
                    continue;
                }
            }
            i++;
        }
    }

    private static int ExecuteDamageHits(TSimState st, int actor, string target, int? chosen,
        decimal damage, int hits, ValuePropFlags props, TCard? source, bool fromMonster = false,
        DamageMeasure measure = DamageMeasure.None)
    {
        if (!CanRunAttackHooks(st) || st.FindC(actor) is not { Hp: > 0 } attacker) return 0;
        var capture = BeginAttackPowers(st, attacker, props, source);
        if (hits > 1 && source is { CardType: "attack" } && st.FindP(source.OwnerId) is { } owner &&
            st.FindC(owner.Cid) is { Hp: > 0 })
            foreach (var relic in owner.Relics)
                if (!relic.IsMelted && relic.Entry == "THUMBSCREW") hits++;

        int opposingSide = OpposingSide(attacker);
        var defender = target switch
        {
            "Self" => attacker,
            "ChosenTarget" when chosen is int id => st.FindC(id),
            "FirstLivingPlayer" => FirstLivingPlayer(st),
            _ => null
        };
        // The generated AllAllies label is from the player's perspective (opponents of a monster).
        int? targetSide = target is "RandomEnemy" or "AllEnemies" or "AllAllies" ? opposingSide : defender?.Side;
        int result = 0;
        var groups = CaptureAttackReceipts(st, attacker, targetSide, props, source);
        switch (target)
        {
            case "RandomEnemy":
                for (int i = 0; i < hits && attacker.Hp > 0; i++)
                {
                    if (RandomLivingEnemy(st, opposingSide, fromMonster) is not { } victim) break;
                    result += TApplyDamageHit(st, actor, victim.Id, damage, props, source,
                        receipts: AddAttackHitGroup(groups), measure: measure);
                }
                break;
            case "AllEnemies": case "AllAllies":
                // Monster commands select player creatures, not their pets.
                var ids = new List<int>();
                List<DamageReceipt>? scratch = null;
                for (int i = 0; i < hits && attacker.Hp > 0; i++)
                {
                    SnapshotAttackTargets(st, ids, opposingSide, fromMonster);
                    if (ids.Count == 0) break;
                    var batch = AddAttackHitGroup(groups) ?? (scratch ??= []);
                    result += ExecuteDamageBatch(st, attacker, ids, damage, props, source, batch, measure);
                    scratch?.Clear();
                }
                break;
            case "Self": case "ChosenTarget": case "FirstLivingPlayer":
                if (defender != null)
                    for (int i = 0; i < hits && attacker.Hp > 0 && defender.Hp > 0; i++)
                        result += TApplyDamageHit(st, actor, defender.Id, damage, props, source,
                            receipts: AddAttackHitGroup(groups), measure: measure);
                break;
            default:
                throw new InvalidOperationException($"Unknown attack target: {target}");
        }
        var summoner = attacker is { Entry: "OSTY", PetOwnerId: int pid } ? st.FindP(pid) : null;
        summoner?.OstyAttacks.Add((st.TurnStamp(), actor));
        if (capture.CommandId != 0 || groups != null || summoner != null)
            FinishAttack(st, attacker, capture, targetSide, props, source, groups, summoner);
        return result;
    }

    private static void SnapshotAttackTargets(TSimState st, List<int> ids, int opposingSide, bool playersOnly)
    {
        ids.Clear();
        foreach (var creature in st.Creatures)
            if (IsLivingAttackTarget(creature, opposingSide, playersOnly))
                ids.Add(creature.Id);
    }

    private static void ApplyPoisonToHittableEnemies(TSimState st, TCreature owner, int amount, List<int>? targets = null)
    {
        targets ??= [];
        SnapshotAttackTargets(st, targets, 2, false);
        foreach (int id in targets)
            WireApplyPower(st, id, "POISON_POWER", true, false, amount, applier: owner.Id);
    }

    private static void RunPoisonTurnStart(TSimState st, TCreature owner, TPower poison)
    {
        if (!owner.Powers.Contains(poison)) return;
        long triggers = 1;
        foreach (var opponent in st.Creatures)
            if (opponent.Side != owner.Side && opponent.Hp > 0)
                triggers += opponent.GetPowerAmt("ACCELERANT_POWER");
        int iterations = (int)Math.Min(poison.Amt, triggers);
        for (int i = 0; i < iterations && owner.Hp > 0; i++)
        {
            TApplyDamageHit(st, null, owner.Id, poison.Amt, ValuePropFlags.Unpowered | ValuePropFlags.Unblockable);
            if (owner.Hp > 0 && CanRunCombatEffect(st))
                OracleModifyPowerAmount(st, owner.Id, poison.InstId, -1);
        }
    }

    private static int ExecuteDamageBatch(TSimState st, TCreature attacker, List<int> targets, decimal damage,
        ValuePropFlags props, TCard? source, List<DamageReceipt> receipts, DamageMeasure measure = DamageMeasure.None,
        bool capOnly = false)
    {
        if (attacker.Hp <= 0) return 0;
        int result = 0;
        foreach (int id in targets)
            result += TApplyDamageHit(st, attacker.Id, id, damage, props, source, dealerAlreadyChecked: true,
                receipts: receipts, measure: measure, deferCallbacks: true, capOnly: capOnly);
        DispatchDamageBatch(st, attacker, receipts);
        return result;
    }

    private static void DiscountFlatten(List<TCard> pile)
    {
        foreach (var card in pile)
            if (card.Entry == "FLATTEN") card.SetEnergyCost(0, CostExpiry.Turn);
    }

    // The caller owns replay bookkeeping; this is the shared card execution path.
    private static bool TryPlayCombatCard(TSimState st, int pid, int cid, int? target) =>
        TryPlayCombatCard(st, pid, cid, target, out _);

    private enum CardResult { Discard, Hand, DrawTop, Exhaust, Remove }

    private static CardResult ResolveCardPlayResult(TSimState st, TPlayer player, TCard card)
    {
        var result = card.CardType == "power" ? CardResult.Remove :
            card.Exhausts || card.ExhaustOnNextPlay ? CardResult.Exhaust : card.Entry switch
        {
            "PARTICLE_WALL" => CardResult.Hand,
            "SHINING_STRIKE" => CardResult.DrawTop,
            "TRICK_SHOT" when player.Arrows.Exists(static arrow => arrow.Status == TArrowStatus.Retrieved) => CardResult.Hand,
            _ => CardResult.Discard
        };
        if (st.FindC(player.Cid) is not { } owner) return result;
        bool reboundChanged = false;
        foreach (var power in owner.Powers)
        {
            if (power.Entry == "REBOUND_POWER" && result == CardResult.Discard)
            {
                result = CardResult.DrawTop;
                reboundChanged = true;
            }
            else if (power.Entry == "CORRUPTION_POWER" && card.CardType == "skill")
                result = CardResult.Exhaust;
        }
        if (reboundChanged) WireApplyPower(st, owner.Id, "REBOUND_POWER", false, false, -1);
        return result;
    }

    private static bool FinishWireDeadOwnerEffect(TSimState st, TPlayer player, bool outermost = true)
    {
        if (st.FindC(player.Cid) is not { Hp: <= 0 }) return false;
        if (outermost && st.IsInProgress && st.Players.Any(other => st.FindC(other.Cid) is { Hp: > 0 }))
        {
            player.Energy = player.Stars = 0;
            player.Hand.Clear();
            player.Draw.Clear();
            player.Discard.Clear();
            player.Exhaust.Clear();
            player.Play.Clear();
        }
        return true;
    }

    private static bool HasMelodyCostReduction(TCard card) => card.Entry is "CODA" or "CHO_LIMBS";

    private static bool NeedsMelodyCostHistory(TCard card) =>
        HasMelodyCostReduction(card) && !card.CostsX && card.CurrentCost > 0;

    private static int EffectiveCardEnergyCost(TSimState st, TPlayer player, TCreature? owner, TCard card,
        List<TCard> pile, ref int? melodyMask)
    {
        int cost = card.CurrentCost;
        if (card.CostsX || cost <= 0) return cost;
        if (card.CardType == "skill" && owner?.HasPower("CORRUPTION_POWER") == true) return 0;
        if (HasMelodyCostReduction(card))
        {
            int mask = melodyMask ??= CurrentMelodyMask(st, player);
            int reduction = card.Entry == "CODA" ? 2 * CountMelodies(mask) : (mask & (WahMelody | KiMelody)) != 0 ? 2 : 0;
            cost = Math.Max(0, cost - reduction);
        }
        if (cost > 0 && (pile == player.Hand || pile == player.Play))
        {
            var cardOwner = card.OwnerId == player.Pid ? owner :
                st.FindP(card.OwnerId) is { } other ? st.FindC(other.Cid) : null;
            if (cardOwner?.HasPower("FREE_CARD_POWER") == true && CanRunCombatEffect(st)) return 0;
        }
        return cost;
    }

    private static void ReturnCardsToHand(TSimState st, TPlayer player, bool bladesOnly)
    {
        if (!CanRunCombatEffect(st) || st.FindC(player.Cid) is not { Hp: > 0 } owner) return;
        List<(List<TCard> Pile, TCard Card)>? selected = null;
        int? melodyMask = null;
        void Capture(List<TCard> pile)
        {
            foreach (var card in pile)
                if (bladesOnly ? card.Entry == "SOVEREIGN_BLADE"
                    : (card.CardType is "attack" or "skill" or "power") &&
                        !card.CostsX && EffectiveCardEnergyCost(st, player, owner, card, pile, ref melodyMask) == 0)
                    (selected ??= []).Add((pile, card));
        }
        if (bladesOnly) Capture(player.Draw);
        Capture(player.Discard);
        if (bladesOnly)
        {
            Capture(player.Exhaust);
            Capture(player.Play);
        }
        if (selected == null) return;
        foreach (var (pile, card) in selected)
        {
            pile.Remove(card);
            (player.Hand.Count < 10 ? player.Hand : player.Discard).Add(card);
        }
    }

    private static void ResolveFlorescence(TSimState st, TPlayer player, bool upgraded)
    {
        List<TCard>? selected = null;
        void Capture(List<TCard> pile)
        {
            foreach (var card in pile)
                if (card.HasShootTag) (selected ??= []).Add(card);
        }

        Capture(player.Hand);
        Capture(player.Draw);
        Capture(player.Discard);
        Capture(player.Play);
        if (selected != null)
            foreach (var card in selected)
                ExhaustWireCard(st, player, null, card);

        if (!st.IsInProgress) return;
        var shot = MakeGeneratedCard("THE_SHOT", Tier2OracleData.GeneratedCardDefaults["THE_SHOT"],
            player.Pid, st.NextInstanceId++);
        shot.UpgradeLevel = upgraded ? 1 : 0;
        shot.FlorescenceExhausted = (uint)(selected?.Count ?? 0);
        InsertGeneratedCard(st, player, player, shot, "hand", "bottom");
    }

    private static int EnchantedReplayCount(TCard card) =>
        card.BaseReplayCount + card.ExtraReplayThisTurn +
        (card.Enchantment == CardEnchantmentKind.Spiral ||
            (card.Enchantment == CardEnchantmentKind.Glam && !card.EnchantmentDisabled) ? 1 : 0);

    private static int CountWireCardPlays(TSimState st, TCard card, TPlayer? cardPlayer, TCreature? cardOwner, int? target)
    {
        int count = 1 + EnchantedReplayCount(card);
        if (!CanRunCombatEffect(st)) return count;
        bool canTriggerTagTeam = card.CardType == "attack" && card.TargetType is ("anyEnemy" or "allEnemies");
        int? startedThisTurn = null;
        List<TPower>? powerModifiers = null;
        List<int>? axeModifiers = null;
        VisitModifiers(consume: false);
        if (powerModifiers != null || axeModifiers != null) VisitModifiers(consume: true);
        return count;

        void VisitModifiers(bool consume)
        {
            // In each phase a creature's powers precede its relics. The second pass takes the
            // current listener order and acts only on the exact models that changed the count.
            foreach (var listener in st.Creatures)
            {
                bool owned = listener == cardOwner;
                if ((!owned && (listener.Side != 2 || !canTriggerTagTeam)) ||
                    (listener.Pid.HasValue && listener.Hp <= 0)) continue;
                for (int i = 0; i < listener.Powers.Count;)
                {
                    var power = listener.Powers[i];
                    if (!consume)
                    {
                        int added = power.Entry switch
                        {
                            "DUPLICATION_POWER" when owned => 1,
                            "BURST_POWER" when owned && card.CardType == "skill" => 1,
                            "ONE_TWO_PUNCH_POWER" when owned && card.CardType == "attack" => 1,
                            "KI_VERSE_POWER" when owned && card.Melodies != 0 => 1,
                            "SIGNAL_BOOST_POWER" when owned && card.CardType == "power" => 1,
                            "ECHO_FORM_POWER" when owned && cardPlayer != null &&
                                (startedThisTurn ??= CountStartedSeriesThisTurn(st, cardPlayer)) < power.Amt => 1,
                            "TAG_TEAM_POWER" when listener.Side == 2 && card.CardType == "attack" &&
                                (power.ApplierId == null || power.ApplierId != cardOwner?.Id) &&
                                (card.TargetType == "allEnemies" || (card.TargetType == "anyEnemy" && target == listener.Id))
                                => power.Amt,
                            _ => 0
                        };
                        if (added != 0)
                        {
                            count += added;
                            (powerModifiers ??= []).Add(power);
                        }
                    }
                    else if (powerModifiers?.Contains(power) == true)
                    {
                        if (power.Entry == "TAG_TEAM_POWER" ||
                            (power.Entry != "ECHO_FORM_POWER" && ModifyPowerAmountAndCheckRemoval(power, -1)))
                            listener.Powers.RemoveAt(i);
                    }
                    if (i < listener.Powers.Count && listener.Powers[i] == power) i++;
                }
                if (!owned || cardPlayer == null) continue;
                for (int i = 0; i < cardPlayer.Relics.Count; i++)
                {
                    var relic = cardPlayer.Relics[i];
                    if (relic.IsMelted || relic.Entry != "THROWING_AXE") continue;
                    if (!consume && relic.Counter is (-1 or 0))
                    {
                        count++;
                        (axeModifiers ??= []).Add(i);
                    }
                    else if (consume && axeModifiers?.Contains(i) == true)
                        cardPlayer.Relics[i] = relic with { Counter = 1 };
                }
            }
        }
    }

    private static int CountStartedSeriesThisTurn(TSimState st, TPlayer player)
    {
        int count = 0;
        foreach (var play in player.StartedPlays)
            if (play.PlayIndex == 0 && play.Turn.Matches(st)) count++;
        return count;
    }

    private static bool TryPlayCombatCard(TSimState st, int pid, int cid, int? target, out string? error,
        int[]? pileChoice = null, bool autoPlay = false, bool? forceExhaust = null)
    {
        error = null;
        if (st.FindP(pid) is not { } p) return false;
        var origin = p.Hand;
        var card = origin.Find(c => c.InstId == cid);
        var owner = st.FindC(p.Cid);
        if (autoPlay)
        {
            if (!CanRunCombatEffect(st) || owner is not { Hp: > 0 }) return false;
            if (card == null)
            {
                origin = p.Discard;
                card = origin.Find(c => c.InstId == cid);
            }
            if (card == null)
            {
                origin = p.Draw;
                card = origin.Find(c => c.InstId == cid);
            }
            if (card == null)
            {
                origin = p.Exhaust;
                card = origin.Find(c => c.InstId == cid);
            }
            if (card == null)
            {
                origin = p.Play;
                card = origin.Find(c => c.InstId == cid);
            }
            if (card == null) return false;
            if (forceExhaust.HasValue) card.ExhaustOnNextPlay = forceExhaust.Value;
            bool requiresTarget = card.TargetType is "anyEnemy" or "anyAlly";
            if (!card.Unplayable && requiresTarget)
            {
                if (card.TargetType == "anyEnemy") target = RandomLivingEnemy(st)?.Id;
                else
                {
                    var allies = st.Creatures.Where(c => c.Side == owner.Side && c.Pid.HasValue &&
                        c.Hp > 0 && c.Id != owner.Id).ToArray();
                    if (allies.Length != 0) target = allies[st.Rng.NextInt(allies.Length)].Id;
                }
            }
            if (card.Unplayable || (requiresTarget && target == null))
            {
                origin.Remove(card);
                p.Play.Add(card);
                if (card.Exhausts || card.ExhaustOnNextPlay) ExhaustWireCard(st, p, p.Play, card);
                else
                {
                    p.Play.Remove(card);
                    p.Discard.Add(card);
                }
                return false;
            }
        }
        if (card == null) return false;
        var cardPlayer = card.OwnerId == pid ? p : st.FindP(card.OwnerId);
        var cardOwner = cardPlayer == p ? owner : cardPlayer == null ? null : st.FindC(cardPlayer.Cid);
        if (!st.HistoryComplete && (NeedsMelodyCostHistory(card) || NeedsMelodyListenerHistory(card, cardOwner) ||
            cardOwner?.HasPower("ECHO_FORM_POWER") == true))
        {
            error = $"missing combat history for card: {card.Entry}";
            return false;
        }
        int? melodyMask = null;
        int cost = autoPlay ? 0 : card.CostsX ? p.Energy :
            Math.Max(0, EffectiveCardEnergyCost(st, p, owner, card, origin, ref melodyMask));
        int capturedEnergy = card.CostsX ? p.Energy : cost;
        int capturedStars = card.StarCostX ? p.Stars : Math.Max(0, card.CurrentStarCost);
        int starsSpent = autoPlay ? 0 : capturedStars;
        if (!autoPlay && (card.Unplayable || p.Energy < cost || p.Stars < starsSpent)) return false;
        Tier2OracleData.Cards.TryGetValue(card.Entry, out var program);
        var handwritten = LookupHandwrittenCard(card.Entry);
        if (handwritten == HandwrittenCard.Tutor &&
            (target is not int ally || st.FindC(ally) is not { Side: 1, Hp: > 0, Pid: not null } ||
             st.Creatures.Count(c => c.Side == 1 && c.Pid.HasValue && c.Hp > 0) < 2))
            return false;
        bool handwrittenCostsX = handwritten is HandwrittenCard.Dirge or HandwrittenCard.Eradicate or HandwrittenCard.HeavenlyDrill
            or HandwrittenCard.Malaise or HandwrittenCard.MultiCast or HandwrittenCard.Skewer or HandwrittenCard.Tempest
            or HandwrittenCard.Volley or HandwrittenCard.Whirlwind or HandwrittenCard.RepeatShot or HandwrittenCard.Cascade;
        if (handwritten != null && program != null)
            throw new InvalidOperationException($"Duplicate card behavior: {card.Entry}");
        if (program == null && (handwritten == null || card.CostsX != handwrittenCostsX))
        {
            error = $"unmodeled card: {card.Entry}";
            return false;
        }

        if (!st.HistoryComplete && (IsHistoricalAttack(handwritten) ||
            (handwritten is (HandwrittenCard.Rattle or HandwrittenCard.Fetch) && FindLivingOsty(st, p.Pid) != null) ||
            (handwritten == HandwrittenCard.AllForOne && p.Discard.Exists(NeedsMelodyCostHistory)) ||
            handwritten is (HandwrittenCard.Voltaic or HandwrittenCard.Anguish or HandwrittenCard.DeathMarch or
                HandwrittenCard.Murder or HandwrittenCard.GoldAxe or HandwrittenCard.Supermassive or
                HandwrittenCard.Ftl or HandwrittenCard.HarmonicShield or HandwrittenCard.EvilEye or
                HandwrittenCard.ForgottenRitual or HandwrittenCard.DeathsDoor or HandwrittenCard.BeatIntoShape or
                HandwrittenCard.GangUp or HandwrittenCard.MelodicShot or HandwrittenCard.KiRest or
                HandwrittenCard.WahBlast or HandwrittenCard.SteadyCadence)))
        {
            error = $"missing combat history for card: {card.Entry}";
            return false;
        }
        if (handwritten == HandwrittenCard.TheShot && card.FlorescenceExhausted == null)
        {
            error = $"missing Florescence count for card: {card.Entry}";
            return false;
        }

        if (st.HistoryComplete && cost > 0) p.EnergySpent.Add((st.TurnStamp(), cost));
        p.Energy -= cost;
        p.Stars -= starsSpent;
        RunWireAfterStarsSpent(st, p, starsSpent);
        origin.Remove(card);
        p.Play.Add(card);
        int energyValue = !autoPlay ? cost : card.CostsX ? capturedEnergy :
            Math.Max(0, EffectiveCardEnergyCost(st, p, owner, card, p.Play, ref melodyMask));
        var result = ResolveCardPlayResult(st, p, card);
        int playCount = CountWireCardPlays(st, card, cardPlayer, cardOwner, target);
        var playOwner = cardPlayer ?? p;
        bool ownerDied = FinishWireDeadOwnerEffect(st, playOwner, !autoPlay);
        for (int playIndex = 0; playIndex < playCount && !ownerDied && CanRunCombatEffect(st); playIndex++)
        {
            TPower? afterimage = null;
            int capturedBlock = 0;
            var play = new TCardPlay(card, cardOwner, ++st.NextCardPlayId, playIndex, playCount);
            TCreature? stretchOwner = null;
            bool captureStretch = (card.GainsBlock || card.Enchantment == CardEnchantmentKind.Adroit) && cardOwner is { Hp: > 0 };
            // BeforeCardPlayed runs in listener order, after the card has entered Play.
            foreach (var listener in st.Creatures)
            {
                if (listener != owner && listener != cardOwner) continue;
                for (int i = 0; i < listener.Powers.Count;)
                {
                    var power = listener.Powers[i];
                    switch (power.Entry)
                    {
                        case "AFTERIMAGE_POWER" when listener == owner && afterimage == null:
                            afterimage = power;
                            capturedBlock = power.Amt;
                            break;
                        case "STRETCH_POWER" when listener == cardOwner && captureStretch && power.Stretch.PlayId == 0:
                            power.Stretch = new(play.Id, power.Amt);
                            stretchOwner = listener;
                            break;
                        case "FREE_CARD_POWER" when listener == cardOwner && listener.Hp > 0 && CanRunCombatEffect(st):
                            OracleModifyPowerAmount(st, listener.Id, power.InstId, -1);
                            if (i == listener.Powers.Count || listener.Powers[i] != power) continue;
                            break;
                    }
                    i++;
                }
                if (listener == cardOwner && listener.Hp > 0 && cardPlayer != null && CanRunCombatEffect(st))
                    RunWireBeforePlayRelics(st, card, cardPlayer, listener, energyValue);
            }
            cardPlayer?.StartedPlays.Add(new(st, play));
            try
            {
                // Between segments, listeners or nested plays may change the card (e.g. Razor Tooth).
                if (program != null)
                {
                    var ops = card.UpgradeLevel > 0 ? program.UpgradedOps : program.BaseOps;
                    if (!ExecGeneratedOps(st, "CARD", card.Entry, ops, p.Cid, target, p, play, pileChoice))
                    {
                        error = $"missing or invalid hand choice: {card.Entry}";
                        return false;
                    }
                }
                else
                {
                    var script = handwritten!.Value;
                    switch (ExecPileChoiceCard(st, p, play, script, target, pileChoice))
                    {
                        case false:
                            error = $"missing or invalid combat-pile choice: {card.Entry}";
                            return false;
                        case null:
                            ExecHandwrittenCard(st, p, play, script, cost, capturedEnergy, capturedStars, target);
                            break;
                    }
                }
                if ((ownerDied = FinishWireDeadOwnerEffect(st, playOwner, !autoPlay))) break;
                if (card.Enchantment == CardEnchantmentKind.Adroit && cardOwner != null)
                    WireGainBlock(st, cardOwner.Id, card.EnchantmentAmount, ValuePropFlags.Move, play);
                else if (card.Enchantment == CardEnchantmentKind.Momentum)
                    card.MomentumDamage += card.EnchantmentAmount;
                else if (card.Enchantment == CardEnchantmentKind.Corrupted && cardOwner != null)
                {
                    TApplyDamageHit(st, cardOwner.Id, cardOwner.Id, 2m,
                        ValuePropFlags.Move | ValuePropFlags.Unpowered | ValuePropFlags.Unblockable, card);
                    if ((ownerDied = FinishWireDeadOwnerEffect(st, playOwner, !autoPlay))) break;
                }
                else if (!card.EnchantmentDisabled && cardPlayer != null)
                {
                    if (card.Enchantment == CardEnchantmentKind.Swift)
                    {
                        WireDrawCards(st, cardPlayer, card.EnchantmentAmount);
                        if ((ownerDied = FinishWireDeadOwnerEffect(st, playOwner, !autoPlay))) break;
                    }
                    else if (card.Enchantment == CardEnchantmentKind.Sown)
                        GainEnergy(st, cardPlayer, card.EnchantmentAmount);
                }
                if (st.IsInProgress)
                {
                    st.CardPlaysFinished++;
                    // An observed completion is evidence even when the replay omitted the history prefix.
                    cardPlayer?.FinishedPlays.Add(new(st, play));
                    RunWireAfterCardPlayed(st, p, cardPlayer, play, energyValue, starsSpent, afterimage, capturedBlock);
                    RunWireAfterCardPlayedLate(st, playOwner, energyValue);
                    ownerDied = FinishWireDeadOwnerEffect(st, playOwner, !autoPlay);
                }
            }
            finally
            {
                // Rejected or interrupted plays may not reach the ordinary after-play hook.
                if (stretchOwner != null)
                    foreach (var power in stretchOwner.Powers)
                        if (power.Stretch.PlayId == play.Id)
                            power.Stretch = default;
            }
        }
        if (!ownerDied)
        {
            if (result != CardResult.Remove && !CanRunCombatEffect(st))
                card.CleanupCosts(CostExpiry.Played);
            else if (result == CardResult.Exhaust)
            {
                if (ExhaustWireCard(st, p, p.Play, card)) card.CleanupCosts(CostExpiry.Played);
            }
            else if (p.Play.Remove(card))
            {
                card.CleanupCosts(CostExpiry.Played);
                switch (result)
                {
                    case CardResult.Hand when p.Hand.Count < MaxCardsInHand: p.Hand.Add(card); break;
                    case CardResult.DrawTop: p.Draw.Insert(0, card); break;
                    case CardResult.Hand: case CardResult.Discard: p.Discard.Add(card); break;
                }
            }
        }
        if (!autoPlay) TCheckWin(st);
        return true;
    }

    private static string EvalTier2Card(string[] f)
    {
        const int cardId = 999, twinId = 998, fillerId = 1001, chosenAllyId = 102;
        string mode = f[1], entry = f[2], filler = f[12];
        (string targetType, int target) = f[6] switch
        {
            "S" or "S2" => ("self", PlayerCreatureId), "A" => ("anyAlly", chosenAllyId),
            "E" or "E2" => ("anyEnemy", EnemyCreatureId), "AE" => ("allEnemies", EnemyCreatureId),
            "RE" or "RE2" => ("randomEnemy", EnemyCreatureId),
            _ => throw new InvalidOperationException($"Unknown TIER2_CARD target {f[6]}")
        };
        var template = new TCard
        {
            InstId = cardId, Entry = entry, UpgradeLevel = DiffNat(f, 3), Cost = f[4] == "X" ? 0 : DiffNat(f, 4),
            CostsX = f[4] == "X", CardType = f[5], TargetType = targetType, Exhausts = f[7] == "1",
            HasStrikeTag = f.Length > 20 && f[20] == "strike",
            HasShivTag = f.Length > 20 && f[20] == "shiv",
            HasOstyAttackTag = f.Length > 20 && f[20] == "osty",
            StarCost = DiffField(f, 30) == "X" ? 0 : DiffNat(f, 30), StarCostX = DiffField(f, 30) == "X"
        };
        if (entry == "SOVEREIGN_BLADE")
        {
            template.BaseDamage = DiffInt(DiffField(f, 33, "10"));
            template.Retain = true;
        }
        else if (entry is "RESTLESSNESS" or "SACRIFICE" or "PURITY" ||
            ((entry is "GOLD_AXE" or "SCRAWL" or "DREDGE" or "CALCULATED_GAMBLE") && template.UpgradeLevel > 0))
            template.Retain = true;
        if (f.Length > 20 && f[20] == "factory")
            template = MakeGeneratedCard(entry, Tier2OracleData.GeneratedCardDefaults[entry], 1, cardId);
        template.AddEnergyCost(DiffInt(DiffField(f, 31, "0")), CostExpiry.Turn | CostExpiry.Played);
        // Fixed opening layout, not a claim about the native shuffle order.
        // Like Player.PopulateCombatState, only fight-local copies enter the piles.
        var deckHand = new List<TCard> { template };
        if (entry == "MODDED")
        {
            var twin = template.Clone();
            twin.InstId = twinId;
            deckHand.Add(twin);
        }
        if (filler == "full")
        {
            var fillers = StarterCards(fillerId, 9, "DEFEND_IRONCLAD");
            foreach (var c in fillers) c.CardType = "skill";
            deckHand.AddRange(fillers);
        }
        else if (filler == "mixed")
        {
            deckHand.Add(new TCard { InstId = fillerId, Entry = "STRIKE_IRONCLAD", Cost = 1 });
            deckHand.Add(new TCard { InstId = fillerId + 1, Entry = "HAUNT", CardType = "power", Cost = 1, UpgradeLevel = 1 });
            deckHand.Add(new TCard { InstId = fillerId + 2, Entry = "DEFEND_IRONCLAD", CardType = "skill", Cost = 1 });
        }
        else if (filler == "costs")
            deckHand.AddRange([
                new() { InstId = 1001, Entry = "BASH", Cost = 3 },
                new() { InstId = 1002, Entry = "DEFEND_IRONCLAD", CardType = "skill", Cost = 3 },
                new() { InstId = 1003, Entry = "STRIKE_IRONCLAD", Cost = 1,
                    EnergyCostModifiers = [new(0, CostKind.Absolute, CostExpiry.Combat, false)] },
                new() { InstId = 1004, Entry = "WHIRLWIND", Cost = 0, CostsX = true },
                new() { InstId = 1005, Entry = "KINGLY_KICK", Cost = 4 }
            ]);
        else if (filler == "status")
            deckHand.Add(MakeGeneratedCard("VOID", Tier2OracleData.GeneratedCardDefaults["VOID"], 1, fillerId));
        else if (filler == "osty")
            deckHand.Add(new TCard { InstId = fillerId, Entry = "POKE", Cost = 0, HasOstyAttackTag = true });
        else if (filler is "tactician" or "reflex")
            deckHand.Add(new TCard { InstId = fillerId, Entry = filler == "tactician" ? "TACTICIAN" : "REFLEX",
                CardType = "skill", TargetType = "self", Cost = 3, Sly = true });
        else if (filler == "sly-x")
            deckHand.Add(new TCard { InstId = fillerId, Entry = "WHIRLWIND", TargetType = "allEnemies",
                Cost = 0, CostsX = true, SingleTurnSly = true });
        else if (filler != "-")
            deckHand.Add(new TCard
            {
                InstId = fillerId, Entry = filler == "attack" ? "STRIKE_IRONCLAD" : "DEFEND_IRONCLAD",
                CardType = filler, Cost = 1
            });
        static TCard PileCard(char kind, int id) => kind switch
        {
            'V' => MakeGeneratedCard("VOID", Tier2OracleData.GeneratedCardDefaults["VOID"], 1, id),
            'Y' => MakeGeneratedCard("SOUL", Tier2OracleData.GeneratedCardDefaults["SOUL"], 1, id),
            'Q' => new TCard { InstId = id, Entry = "ALIGNMENT", Cost = 0, CardType = "skill", StarCost = 2 },
            'K' => new TCard { InstId = id, Entry = "STARDUST", Cost = 0, StarCostX = true },
            'O' => new TCard { InstId = id, Entry = "POKE", Cost = 0, HasOstyAttackTag = true },
            'X' => new TCard { InstId = id, Entry = "WHIRLWIND", Cost = 0, CostsX = true },
            'L' => new TCard { InstId = id, Entry = "MOMENTUM_STRIKE", Cost = 1, HasStrikeTag = true,
                EnergyCostModifiers = [new(0, CostKind.Absolute, CostExpiry.Combat, false)] },
            'J' => new TCard { InstId = id, Entry = "KINGLY_KICK", Cost = 4 },
            'S' => new TCard { InstId = id, Entry = "DEFEND_IRONCLAD", Cost = 1, CardType = "skill" },
            _ => new TCard { InstId = id, Entry = "STRIKE_IRONCLAD", Cost = 1,
                HasShootTag = kind == 'H', HasStrikeTag = kind == 'T' }
        };
        string drawPattern = DiffField(f, 26, "-");
        if (drawPattern == "-") drawPattern = "SSSSSSS";
        var deckDraw = drawPattern.Select((kind, i) => PileCard(kind, 1011 + i)).ToList();
        var deckDiscard = StarterCards(1021, DiffNat(f, 11), "BASH");
        foreach (var c in deckDiscard) c.Cost = 2;
        if (DiffField(f, 42, "-") != "-")
            deckDiscard = f[42].Select((kind, i) => PileCard(kind, 1021 + i)).ToList();
        string exhaustPattern = DiffField(f, 41, "-");
        if (exhaustPattern == "-") exhaustPattern = new string('S', DiffNat(f, 27));
        var deckExhaust = exhaustPattern.Select((kind, i) => PileCard(kind, 1041 + i)).ToList();
        string bladeSeed = DiffField(f, 34, "-");
        if (bladeSeed is "discard" or "exhaust")
            (bladeSeed == "discard" ? deckDiscard : deckExhaust).Add(
                new TCard { InstId = 1040, Entry = "SOVEREIGN_BLADE", Cost = 2, BaseDamage = 40m, Retain = true });

        List<TPower> Powers(int column, int firstId) => ParseDiffPowers(f[column] == "-" ? "" : f[column], firstId);
        List<TRelic> Relics(int column)
        {
            if (f.Length <= column || f[column] == "-") return [];
            return f[column].Split(',').Select(spec =>
            {
                var parts = spec.Split(':', 2);
                string tag = parts[0];
                int counter = parts.Length == 2 ? DiffInt(parts[1]) : -1;
                return tag switch
                {
                    "chemical" => new TRelic("CHEMICAL_X"),
                    "melted-chemical" => new TRelic("CHEMICAL_X", true),
                    "dummy" => new TRelic("STRIKE_DUMMY"),
                    "melted-dummy" => new TRelic("STRIKE_DUMMY", true),
                    "fake-dummy" or "melted-fake-dummy" => new TRelic("FAKE_STRIKE_DUMMY", tag == "melted-fake-dummy"),
                    "charon" => new TRelic("CHARONS_ASHES"),
                    "fertilizer" => new TRelic("FERTILIZER"),
                    "melted-fertilizer" => new TRelic("FERTILIZER", true),
                    "regalite" or "melted-regalite" => new TRelic("REGALITE", tag == "melted-regalite", counter),
                    "mini" or "melted-mini" => new TRelic("MINI_REGENT", tag == "melted-mini", counter),
                    "dust" or "melted-dust" => new TRelic("GALACTIC_DUST", tag == "melted-dust", counter),
                    "fiddle" => new TRelic("FIDDLE"),
                    "cables" => new TRelic("GOLD_PLATED_CABLES"),
                    "drill" or "melted-drill" => new TRelic("HAND_DRILL", tag == "melted-drill"),
                    "clamp" or "melted-clamp" => new TRelic("STURDY_CLAMP", tag == "melted-clamp"),
                    "helical" or "melted-helical" => new TRelic("HELICAL_DART", tag == "melted-helical"),
                    "tingsha" or "melted-tingsha" => new TRelic("TINGSHA", tag == "melted-tingsha"),
                    "bandages" or "melted-bandages" => new TRelic("TOUGH_BANDAGES", tag == "melted-bandages"),
                    "metronome" or "melted-metronome" => new TRelic("METRONOME", tag == "melted-metronome", counter),
                    "thumbscrew" or "melted-thumbscrew" => new TRelic("THUMBSCREW", tag == "melted-thumbscrew"),
                    "burning" => new TRelic("BURNING_BLOOD"),
                    "black" => new TRelic("BLACK_BLOOD"),
                    "bone" or "melted-bone" => new TRelic("MEAT_ON_THE_BONE", tag == "melted-bone"),
                    _ => throw new InvalidOperationException($"Unknown card fixture relic: {tag}")
                };
            }).ToList();
        }
        string arrowFixture = DiffField(f, 37, "-");
        var arrows = new List<TArrowSlot>();
        foreach (char flag in arrowFixture)
        {
            if (flag == '-') continue;
            var status = char.ToLowerInvariant(flag) switch
            {
                'r' => TArrowStatus.Retrieved, 'a' => TArrowStatus.Away, 'd' => TArrowStatus.Destroyed,
                _ => throw new InvalidOperationException($"Unknown arrow fixture: {flag}")
            };
            arrows.Add(new(status, char.IsUpper(flag)));
        }
        string allyDrawFixture = DiffField(f, 44, "-");
        TCard AllyCard(char kind, int id)
        {
            var c = PileCard(kind, id);
            c.OwnerId = 2;
            return c;
        }
        TSimState BeginCombat(bool fresh, int playerHp, int allyHp)
        {
            var me = new TCreature
            {
                Id = PlayerCreatureId, Side = 1, Pid = 1, Entry = "DEFECT", Hp = playerHp, MaxHp = 80,
                Block = fresh ? 0 : DiffNat(f, 9), Powers = fresh ? [] : Powers(15, 10)
            };
            var ally = new TCreature
            {
                Id = chosenAllyId, Side = 1, Pid = 2, Entry = "SILENT", Hp = allyHp, MaxHp = 80,
                Block = fresh ? 0 : DiffNat(f, 10), Powers = fresh ? [] : Powers(16, 30)
            };
            int enemyHp = fresh ? 80 : mode == "NEXT" ? 6 : DiffNat(f, 39, 80);
            var enemy = new TCreature
            {
                Id = EnemyCreatureId, Side = 2, Entry = mode == "ROUND" ? "LC_PASS" : "BIG_DUMMY",
                Hp = enemyHp, MaxHp = enemyHp, Block = fresh ? 0 : DiffNat(f, 40), Powers = fresh ? [] : Powers(17, 50)
            };
            var p = new TPlayer
            {
                Pid = 1, Cid = me.Id, Energy = fresh ? 3 : DiffNat(f, 8), BaseMaxEnergy = 3, TurnNumber = 1,
                Stars = fresh ? 0 : DiffNat(f, 29),
                OrbCapacity = fresh ? 3 : DiffNat(f, 13),
                Relics = Relics(18),
                Hand = deckHand.Select(c => c.Clone()).ToList(),
                Draw = deckDraw.Select(c => c.Clone()).ToList(),
                Discard = deckDiscard.Select(c => c.Clone()).ToList(),
                Exhaust = deckExhaust.Select(c => c.Clone()).ToList()
            };
            p.Arrows = new(arrows);
            if (!fresh)
                foreach (var kind in f[14].Split(','))
                    if (kind != "-") p.Orbs.Add(DefaultOrb(1 + p.Orbs.Count, kind));
            var creatures = new List<TCreature> { me, ally, enemy };
            if (f[6] is "AE" or "E2" or "RE2" or "S2")
                creatures.Add(new TCreature { Id = 201, Side = 2, Entry = enemy.Entry, Hp = 80, MaxHp = 80 });
            if (!fresh && DiffField(f, 24) is ("grow" or "revive"))
            {
                var osty = new TCreature
                {
                    Id = 190, Side = 1, Entry = "OSTY", PetOwnerId = 1, MaxHp = 7,
                    Hp = f[24] == "grow" ? 3 : 0,
                    Powers = [new TPower { InstId = 191, Entry = "DIE_FOR_YOU_POWER", Amt = 1, IsSingle = true }]
                };
                creatures.Add(osty);
                if (osty.Hp > 0) p.PetIds.Add(osty.Id);
            }
            return new TSimState
            {
                Rng = new RngOracle(424242), NextInstanceId = 2000,
                ShuffleRng = f.Length > 22 && f[22] == "shuffle" ? new RngOracle(42) : null,
                Players = [p, new TPlayer { Pid = 2, Cid = chosenAllyId, Energy = 3, BaseMaxEnergy = 3,
                    TurnNumber = 1, OrbCapacity = 0, Relics = Relics(19),
                    Hand = fresh ? [] : Enumerable.Range(0, DiffNat(f, 45)).Select(i => AllyCard('S', 1150 + i)).ToList(),
                    Draw = fresh || allyDrawFixture == "-" ? [] :
                        allyDrawFixture.Select((kind, i) => AllyCard(kind, 1140 + i)).ToList() }],
                Creatures = creatures
            };
        }

        var st = BeginCombat(false, 70, DiffField(f, 24) == "team-ko" ? 0 : 70);
        var player = st.Players[0];
        foreach (char kind in DiffField(f, 28, "-"))
            if (kind is 'L' or 'F') ChannelOrb(st, player, kind == 'L' ? "lightning" : "frost");
        foreach (char prior in DiffField(f, 32, "-"))
        {
            if (prior == '-') continue;
            var creator = st.Players[prior == 'A' ? 1 : 0];
            string model = prior == 'V' ? "VOID" : "SADNESS";
            AddGeneratedCards(st, creator, model, "discard", 1, "bottom");
        }
        string priorActions = DiffField(f, 35, "-");
        var other = st.Players[1];
        if (priorActions.Contains('A') || priorActions.Contains('F'))
            other.Draw.Add(new TCard { InstId = 1111, Entry = "DEFEND_IRONCLAD", CardType = "skill", Cost = 1, OwnerId = 2 });
        if (priorActions.Contains('F'))
            other.Hand.Add(new TCard { InstId = 1110, Entry = "FLASH_OF_STEEL", CardType = "attack", Cost = 0, OwnerId = 2 });
        for (int i = 0; i < priorActions.Length; i++)
        {
            char action = priorActions[i];
            switch (action)
            {
                case 'd': WireDrawCards(st, player, 1); break;
                case 'h': WireDrawCards(st, player, 1, fromHandDraw: true); break;
                case 'A': WireDrawCards(st, other, 1); break;
                case 't': other.TurnNumber++; break;
                case 'F':
                    if (!TryPlayCombatCard(st, other.Pid, 1110, EnemyCreatureId))
                        throw new InvalidOperationException("History fixture could not play Flash of Steel");
                    break;
                case 'g': case 'G': GainStars(st, action == 'g' ? player : other, 2); break;
                case 'b': case 'u':
                    TApplyDamageHit(st, EnemyCreatureId, PlayerCreatureId, action == 'b' ? 4 : 2, UnpoweredDamage);
                    break;
                case 'U': TApplyDamageHit(st, other.Cid, EnemyCreatureId, 3m, UnpoweredDamage); break;
                case 'B': TApplyDamageHit(st, other.Cid, 201, 1m, ValuePropFlags.Move); break;
                case 'M':
                    TApplyDamageHit(st, EnemyCreatureId, PlayerCreatureId, 6m, ValuePropFlags.Move);
                    break;
                case 'f':
                    if (!TryPlayCombatCard(st, player.Pid, cardId, EnemyCreatureId) ||
                        player.Discard.Find(c => c.InstId == cardId) is not { } fetched)
                        throw new InvalidOperationException("History fixture could not replay Fetch");
                    player.Discard.Remove(fetched);
                    player.Hand.Insert(0, fetched);
                    break;
                case 'a': case 's': case 'e': case 'c': case 'z': case 'o': case 'r': case 'W':
                case 'x': case 'X': case 'n': case 'N': case 'j': case 'J':
                    string prelude = action switch
                    {
                        'a' => "STRIKE_IRONCLAD", 's' => "DEFEND_IRONCLAD", 'e' => "DEFILE",
                        'c' => "CHO_READY", 'o' => "POKE", 'r' => "RIGHT_HAND_HAND", 'W' => "WAH_TOUCH",
                        'x' or 'X' => "SHIV", 'n' or 'N' => "NO_ESCAPE",
                        'j' or 'J' => "DARKNESS", _ => "ALIGNMENT"
                    };
                    bool shiv = action is 'x' or 'X';
                    bool attack = shiv || action is 'a' or 'e' or 'o' or 'r' or 'W';
                    var caster = action is 'X' or 'N' ? other : player;
                    var priorCard = new TCard
                    {
                        InstId = 1120 + i, OwnerId = caster.Pid, Entry = prelude,
                        Cost = shiv || action is 'z' or 'o' or 'r' ? 0 : 1,
                        UpgradeLevel = action == 'J' ? 1 : 0,
                        CardType = attack ? "attack" : "skill", Ethereal = action == 'e',
                        Exhausts = shiv, HasShivTag = shiv, HasOstyAttackTag = action is 'o' or 'r',
                        Melodies = action == 'c' ? 2 : action == 'W' ? 1 : 0, StarCost = action == 'z' ? 2 : 0
                    };
                    caster.Hand.Add(priorCard);
                    if (!TryPlayCombatCard(st, caster.Pid, priorCard.InstId,
                            attack || action is 'n' or 'N' ? EnemyCreatureId : null))
                        throw new InvalidOperationException($"History fixture could not play {prelude}");
                    break;
            }
        }
        bool ok;
        if (mode == "EFFECT")
        {
            if (!Tier2OracleData.Cards.TryGetValue(entry, out var program))
                return $"MISSING_GENERATED_CARD:{entry}";
            var card = player.Hand[0];
            player.Hand.RemoveAt(0);
            player.Play.Add(card);
            ExecGeneratedOps(st, "CARD", entry, card.UpgradeLevel > 0 ? program.UpgradedOps : program.BaseOps,
                player.Cid, target, player, new TCardPlay(card, st.FindC(player.Cid)));
            ok = true;
        }
        else
        {
            int[]? answer = DiffField(f, 25) switch
            {
                "-" or "" => null,
                "empty" => [],
                var text => text.Split(',').Select(DiffInt).ToArray()
            };
            ok = TryPlayCombatCard(st, 1, cardId, target, out _, answer);
            if (ok && mode == "ROUND") RunRound(st, RunLifecycleMonster);
            if (ok && mode == "NEXT")
            {
                if (!TryPlayCombatCard(st, 1, fillerId, EnemyCreatureId) || st.IsInProgress)
                    throw new InvalidOperationException("TIER2_CARD NEXT did not win the first encounter");
                st = BeginCombat(true, st.Creatures[0].Hp, st.Creatures[1].Hp);
                player = st.Players[0];
            }
        }

        static string Pile(List<TCard> pile) => pile.Count == 0 ? "-" :
            string.Join(',', pile.Select(c => $"{c.InstId}:{c.CurrentCost}"));
        var pc = st.Creatures[0];
        var ac = st.Creatures[1];
        var ec = st.Creatures[2];
        string orbs = player.Orbs.Count == 0 ? "-" : string.Join(',', player.Orbs.Select(o => o.Kind));
        string PetProjection(TPlayer owner) =>
            st.Creatures.Find(c => c.Entry == "OSTY" && c.PetOwnerId == owner.Pid) is { } pet
                ? $"{pet.Id}:{pet.Hp}:{pet.MaxHp}:{(owner.PetIds.Contains(pet.Id) ? 1 : 0)}" : "-";
        string ostyResult = DiffField(f, 24).StartsWith("team", StringComparison.Ordinal)
            ? $"{PetProjection(player)};{PetProjection(other)}" : PetProjection(player);
        return $"{(ok ? 1 : 0)}|{pc.Hp},{pc.Block},{player.Energy},{player.OrbCapacity}|{ac.Hp},{ac.Block}|{ec.Hp},{ec.Block}|" +
            $"{FormatDiffPowers(pc.Powers)}|{FormatDiffPowers(ac.Powers)}|{FormatDiffPowers(ec.Powers)}|{orbs}|" +
            $"{Pile(player.Hand)}|{Pile(player.Draw)}|{Pile(player.Discard)}|{Pile(player.Exhaust)}|{Pile(player.Play)}" +
            (f[6] is "AE" or "E2" or "RE2" or "S2" ? $"|{st.Creatures[3].Hp}" : "") +
            (DiffField(f, 43) == "enemy2_powers" ? $"|{FormatDiffPowers(st.Creatures[3].Powers)}" : "") +
            (f.Length > 21 && f[21] == "rng" ? $"|{st.Rng.Counter}" : "") +
            (f.Length > 22 && f[22] == "shuffle" ? $"|{st.ShuffleRng?.Counter ?? 0}" : "") +
            (f.Length > 23 && f[23] == "generated" ? $"|{GenerateProjection(player)}" : "") +
            (DiffField(f, 24, "-") != "-" ? $"|{ostyResult}" : "") +
            (DiffField(f, 29, "-") != "-" ? $"|{player.Stars}" : "") +
            (bladeSeed != "-" ? $"|{BladeDamageProjection(player)}" : "") +
            (DiffField(f, 36) == "relic_counters" ? $"|{string.Join(',', player.Relics.Select(r => $"{r.Entry}:{r.Counter}"))}" : "") +
            (arrowFixture == "-" ? "" : $"|{string.Concat(player.Arrows.Select(a => a.Project()))}") +
            (DiffField(f, 38) != "retained" ? "" :
                $"|{string.Join(',', player.Hand.Where(c => c.Retain).Select(c => c.InstId.ToString(CultureInfo.InvariantCulture)).DefaultIfEmpty("-"))}") +
            (allyDrawFixture == "-" ? "" : $"|{Pile(st.Players[1].Hand)}|{Pile(st.Players[1].Draw)}|{Pile(st.Players[1].Discard)}");
    }

    private static string BladeDamageProjection(TPlayer player)
    {
        string result = string.Join(',', player.Hand.Concat(player.Draw).Concat(player.Discard)
            .Concat(player.Exhaust).Concat(player.Play).Where(card => card.Entry == "SOVEREIGN_BLADE")
            .Select(card => $"{card.InstId}:{decimal.Truncate(card.BaseDamage)}"));
        return result.Length == 0 ? "-" : result;
    }

    private static string GenerateProjection(TPlayer player, int firstId = 2000)
    {
        static int Flag(bool b) => b ? 1 : 0;
        var tags = string.Join(',', player.Hand.Concat(player.Draw).Concat(player.Discard).Concat(player.Exhaust)
            .Concat(player.Play).Where(c => c.InstId >= firstId)
            .Select(c => $"{c.Entry}:{Flag(c.Exhausts)}{Flag(c.Retain)}{Flag(c.Unplayable)}{Flag(c.Ethereal)}" +
                (c.UpgradeLevel > 0 ? $"+{c.UpgradeLevel}" : "")));
        return tags.Length == 0 ? "-" : tags;
    }

    private static readonly T2Potion SneckoOilProgram = new("anyPlayer",
        [new("draw", "Self", 7m), new("randomizeHandEnergyCosts", "Self", 0m)]);
    private static readonly T2Potion SoldiersStewProgram = new("anyPlayer",
        [new("addStrikeReplay", "ChosenTarget", 1m)]);

    private static T2Potion? LookupWirePotion(string entry, out bool generated)
    {
        generated = Tier2OracleData.Potions.TryGetValue(entry, out var potion);
        return entry switch
        {
            "SNECKO_OIL" => SneckoOilProgram,
            "SOLDIERS_STEW" => SoldiersStewProgram,
            _ => potion
        };
    }

    private static string? UseWirePotion(TSimState st, TPlayer? p, int slot, int? target)
    {
        if (!st.IsInProgress || p == null || slot < 0 || slot >= p.Potions.Count ||
            p.Potions[slot] is not string entry)
            return null;
        var potion = LookupWirePotion(entry, out _);
        if (potion == null) return $"unmodeled potion: {entry}";
        bool single = potion.TargetType is "self" or "anyEnemy" or "anyPlayer" or "anyAlly" or "targetedNoCreature";
        if (target == null && single && potion.TargetType != "targetedNoCreature") target = p.Cid;
        TPlayer? recipient = p;
        if (target is int id)
        {
            if (st.FindC(id) is not { Hp: > 0 } creature) return null;
            switch (potion.TargetType)
            {
                case "anyPlayer":
                    recipient = st.Players.Find(player => player.Cid == id);
                    if (recipient == null) return null;
                    break;
                case "self" when id == p.Cid: break;
                case "anyEnemy" when st.FindC(p.Cid) is { } owner && owner.Side != creature.Side: break;
                case "anyAlly" when id != p.Cid && st.FindC(p.Cid) is { } ally && ally.Side == creature.Side:
                    recipient = st.Players.Find(player => player.Cid == id);
                    break;
                default: return null;
            }
        }

        p.Potions[slot] = null;
        ExecGeneratedOps(st, "POTION", entry, potion.Ops, p.Cid, target, recipient, null);
        if (!FinishWireDeadOwnerEffect(st, p) && p.HasRelic("REPTILE_TRINKET"))
            WireApplyPower(st, p.Cid, "REPTILE_TRINKET_POWER", false, false, 3);
        TCheckWin(st);
        return null;
    }

    private static void RunFullMonster(TSimState st, TCreature enemy)
    {
        if (enemy.Entry == "VANTOM")
        {
            RunVantomMove(st, enemy);
            return;
        }
        if (TryRunTier1Monster(st, enemy) || !Tier2OracleData.Monsters.TryGetValue(enemy.Entry, out var monster)) return;
        string id = enemy.MoveId.Length == 0 ? monster.InitialStateId : enemy.MoveId;
        var node = Array.Find(monster.Nodes, n => n.Id == id);
        var rng = st.Rng;
        if (node != null && (node.IsRandomBranch || enemy.StateLog.Count != 0))
        {
            // A failed traversal does not advance the combat RNG.
            for (int fuel = 16; fuel > 0 && node != null; fuel--)
            {
                id = node.FollowUpId;
                if (node.IsRandomBranch)
                {
                    int weight = node.RandomTargets.Sum(t => t.Weight);
                    if (weight > 0)
                    {
                        if (rng == st.Rng) rng = rng.Clone();
                        int roll = rng.NextInt(weight);
                        foreach (var t in node.RandomTargets)
                        {
                            if (roll < t.Weight) { id = t.TargetId; break; }
                            roll -= t.Weight;
                        }
                    }
                }
                if (id.Length == 0) id = monster.InitialStateId;
                node = Array.Find(monster.Nodes, n => n.Id == id);
                if (node is { IsRandomBranch: false }) break;
            }
        }
        if (node is not { IsRandomBranch: false }) return;
        st.Rng = rng;
        LogMove(enemy, node.Id);
        var move = Array.Find(monster.Moves, m => m.MoveId == node.Id);
        if (move != null) ExecGeneratedOps(st, "MONSTER", monster.Id, move.Ops, enemy.Id, FirstLivingPlayer(st)?.Id, null, null);
    }

    private static int[] ResolveGeneratedTargets(TSimState st, string target, int actor, int? chosen) => target switch
    {
        "Self" => [actor],
        "OwnOsty" => st.FindC(actor)?.Pid is int pid &&
            st.Creatures.Find(c => c.Entry == "OSTY" && c.PetOwnerId == pid) is { } osty ? [osty.Id] : [],
        "ChosenTarget" => chosen is int id ? [id] : [],
        "AllEnemies" => st.Creatures.Where(c => c.Side == 2 && c.Hp > 0).Select(c => c.Id).ToArray(),
        "RandomEnemy" => RandomEnemy(st),
        "AllAllies" => st.Creatures.Where(c => c.Side == 1 && c.Hp > 0).Select(c => c.Id).ToArray(),
        "FirstLivingPlayer" => LivingPlayerOrAlly(st) is { } c ? [c.Id] : [],
        _ => throw new InvalidOperationException($"Unknown Tier-2 target: {target}")
    };

    private static int[] RandomEnemy(TSimState st)
    {
        return RandomLivingEnemy(st) is { } enemy ? [enemy.Id] : [];
    }

    private static bool IsLivingAttackTarget(TCreature c, int opposingSide, bool playersOnly) =>
        c.Hp > 0 && (playersOnly ? c.Pid.HasValue : c.Side == opposingSide);

    private static TCreature? RandomLivingEnemy(TSimState st, int opposingSide = 2, bool playersOnly = false)
    {
        int count = 0;
        foreach (var enemy in st.Creatures)
            if (IsLivingAttackTarget(enemy, opposingSide, playersOnly)) count++;
        if (count == 0) return null;
        int pick = st.Rng.NextInt(count);
        foreach (var enemy in st.Creatures)
            if (IsLivingAttackTarget(enemy, opposingSide, playersOnly) && pick-- == 0) return enemy;
        return null;
    }

    private static void AddStrikeReplay(List<TCard> pile, int amount)
    {
        foreach (var card in pile)
            if (card.HasStrikeTag) card.BaseReplayCount += amount;
    }

    private static bool ExecGeneratedOps(TSimState st, string kind, string entry, T2Op[] ops, int actor,
        int? target, TPlayer? player, TCardPlay? play, int[]? handChoice = null)
    {
        var source = play?.Card;
        foreach (var op in ops)
        {
            decimal AscAmount() => st.AscensionLevel >= op.AscThreshold ? op.AscValue : op.Amount;
            int[] Targets() => ResolveGeneratedTargets(st, op.Target, actor, target);
            decimal RuntimeValue()
            {
                decimal multiplierInput = op.StrArg switch
                {
                    "actorBlock" => st.FindC(actor)?.Block ?? 0,
                    "chosenBlock" => target is int id ? st.FindC(id)?.Block ?? 0 : 0,
                    "discardCount" => player?.Discard.Count ?? 0,
                    "drawCount" => player?.Draw.Count ?? 0,
                    "exhaustCount" => player?.Exhaust.Count ?? 0,
                    "chosenVulnerable" => target is int victim ? st.FindC(victim)?.GetPowerAmt("VULNERABLE_POWER") ?? 0 : 0,
                    "chosenDoom" => target is int victim ? st.FindC(victim)?.GetPowerAmt("DOOM_POWER") ?? 0 : 0,
                    _ => throw new InvalidOperationException($"Unknown Tier-2 value source: {op.StrArg}")
                };
                return op.Amount + multiplierInput * op.Multiplier;
            }
            var damageProps = (op.Move ? ValuePropFlags.Move : ValuePropFlags.None) |
                (op.Unpowered ? ValuePropFlags.Unpowered : ValuePropFlags.None) |
                (op.Unblockable ? ValuePropFlags.Unblockable : ValuePropFlags.None);
            switch (op.Kind)
            {
                case "dealDamage": case "dealDamageAsc": case nameof(IrKind.DealDamageValue): case nameof(IrKind.DealDamageIfPower):
                    decimal damage = op.Kind switch
                    {
                        "dealDamageAsc" => AscAmount(), nameof(IrKind.DealDamageValue) => RuntimeValue(), _ => op.Amount
                    };
                    int hits = op.Param1;
                    if (op.Kind == nameof(IrKind.DealDamageIfPower))
                    {
                        int? tested = op.Target == "Self" ? actor : target;
                        if (tested is not int id || st.FindC(id)?.HasPower(op.StrArg) != true) hits = op.Param2;
                    }
                    if (op.AttackCommand)
                        ExecuteDamageHits(st, actor, op.Target, target, damage, hits, damageProps, source,
                            fromMonster: kind == "MONSTER");
                    else
                    {
                        // Direct damage does not have AttackCommand's combat-start guard or hit-count hook.
                        var ids = Targets();
                        for (int hit = 0; hit < hits && st.FindC(actor) is { Hp: > 0 }; hit++)
                            for (int i = 0; i < ids.Length; i++)
                                TApplyDamageHit(st, actor, ids[i], damage, damageProps, source, dealerAlreadyChecked: i != 0);
                    }
                    break;
                case "gainBlock": case "gainBlockAsc": case nameof(IrKind.GainBlockValue):
                    var blockProps = op.Kind == nameof(IrKind.GainBlockValue)
                        ? damageProps
                        : op.Unpowered ? ValuePropFlags.Unpowered : ValuePropFlags.Move;
                    decimal block = op.Kind switch
                    {
                        "gainBlockAsc" => AscAmount(), nameof(IrKind.GainBlockValue) => RuntimeValue(), _ => op.Amount
                    };
                    foreach (int id in Targets()) WireGainBlock(st, id, block, blockProps, play);
                    break;
                case "applyPower": case "applyPowerAsc":
                    foreach (int id in Targets()) WireApplyPower(st, id, op.StrArg, op.IsDebuff, op.AllowNeg,
                        op.Kind == "applyPower" ? op.Amount : AscAmount(), op.IsSingle, applier: actor);
                    break;
                case nameof(IrKind.ApplyPowerIfPresent):
                    foreach (int id in Targets())
                        if (st.FindC(id)?.HasPower(op.StrArg) == true)
                            WireApplyPower(st, id, op.StrArg, op.IsDebuff, op.AllowNeg, op.Amount, op.IsSingle, applier: actor);
                    break;
                case "draw":
                    if (player != null) WireDrawCards(st, player, (int)op.Amount);
                    break;
                case "randomizeHandEnergyCosts":
                    if (player != null && st.CombatEnergyCostsRng is { } costsRng)
                        foreach (var card in player.Hand)
                            if (!card.CostsX && card.Cost >= 0)
                                card.SetEnergyCost(costsRng.NextInt(4), CostExpiry.Turn | CostExpiry.Played);
                    break;
                case "addStrikeReplay":
                    if (player != null)
                    {
                        int amount = (int)op.Amount;
                        AddStrikeReplay(player.Hand, amount);
                        AddStrikeReplay(player.Draw, amount);
                        AddStrikeReplay(player.Discard, amount);
                        AddStrikeReplay(player.Exhaust, amount);
                        AddStrikeReplay(player.Play, amount);
                    }
                    break;
                case nameof(IrKind.DrawIfNoAttacks):
                    if (player != null && !player.Hand.Exists(c => c.CardType == "attack"))
                        WireDrawCards(st, player, (int)op.Amount);
                    break;
                case "discardAllHand":
                    if (player != null && CanRunCombatEffect(st))
                        DiscardWireCards(st, player, player.Hand.Where(c => c.InstId != source?.InstId).ToArray());
                    break;
                case "discardFromHand": case "exhaustFromHand":
                    if (player != null && CanRunCombatEffect(st) && st.FindC(actor)?.Hp > 0)
                    {
                        bool exhaust = op.Kind == "exhaustFromHand";
                        int count = (int)op.Amount;
                        if (!SelectWireCards(player.Hand, count, count, handChoice, out var selected)) return false;
                        if (player.Hand.Count > count) handChoice = null;
                        if (exhaust)
                            foreach (var candidate in selected) ExhaustWireCard(st, player, player.Hand, candidate);
                        else DiscardWireCards(st, player, selected);
                    }
                    break;
                case "exhaustSelf":
                    if (player != null && source != null) ExhaustWireCard(st, player, player.Play, source);
                    break;
                case "addGeneratedCard":
                    AddGeneratedCards(st, player, op);
                    break;
                case "gainEnergy":
                    if (player != null) GainEnergy(st, player, op.Amount);
                    break;
                case nameof(IrKind.GainCurrentEnergy):
                    if (player != null) GainEnergy(st, player, player.Energy);
                    break;
                case "gainStars":
                    if (player != null) GainStars(st, player, (int)op.Amount);
                    break;
                case "heal":
                    foreach (int id in Targets()) Heal(st, id, op.Amount);
                    break;
                case "healMaxHpPercent":
                    foreach (int id in Targets())
                        if (st.FindC(id) is { } recipient) Heal(st, id, recipient.MaxHp * op.Amount / 100m);
                    break;
                case "gainMaxHp":
                    foreach (int id in Targets())
                        if (st.FindC(id) is { } recipient)
                        {
                            int prior = recipient.MaxHp;
                            recipient.MaxHp = (int)Math.Min(StatCap, prior + op.Amount);
                            Heal(st, id, recipient.MaxHp - prior);
                        }
                    break;
                case "loseMaxHp":
                    foreach (int id in Targets())
                        if (st.FindC(id) is { } recipient)
                        {
                            decimal upper = recipient.MaxHp - op.Amount;
                            if (upper < recipient.Hp)
                            {
                                var props = ValuePropFlags.Unpowered | ValuePropFlags.Unblockable;
                                if (source != null) props |= ValuePropFlags.Move;
                                TApplyDamageHit(st, source == null ? null : actor, id, recipient.Hp - upper, props, source);
                            }
                            recipient.MaxHp = (int)Math.Max(1m, upper);
                            recipient.Hp = Math.Min(recipient.Hp, recipient.MaxHp);
                        }
                    break;
                case "channelOrb":
                    if (player != null) ChannelOrb(st, player, op.StrArg);
                    break;
                case "evokeOrb":
                    if (player != null)
                        for (int i = 0; i < (int)op.Amount; i++) EvokeOrb(st, player);
                    break;
                case nameof(IrKind.AddOrbSlots):
                    if (player != null && CanRunCombatEffect(st))
                        player.OrbCapacity += Math.Min(10 - player.OrbCapacity, (int)op.Amount);
                    break;
                case nameof(IrKind.RemoveOrbSlots):
                    if (player != null && CanRunCombatEffect(st))
                    {
                        player.OrbCapacity = Math.Max(0, player.OrbCapacity - (int)op.Amount);
                        int excess = player.Orbs.Count - player.OrbCapacity;
                        if (excess > 0) player.Orbs.RemoveRange(player.OrbCapacity, excess);
                    }
                    break;
                case nameof(IrKind.GainArrowSlot):
                    if (player != null) player.Arrows.Add(new(TArrowStatus.Retrieved));
                    break;
                case nameof(IrKind.AddPlayedCardCombatCost):
                    if (player != null && source != null && player.Play.Find(c => c.InstId == source.InstId) is { } played)
                        played.AddEnergyCost((int)op.Amount, CostExpiry.Combat);
                    break;
                case nameof(IrKind.SetPlayedCardCombatCost):
                    if (player != null && source != null && player.Play.Find(c => c.InstId == source.InstId) is { } setCostCard)
                        setCostCard.SetEnergyCost((int)op.Amount, CostExpiry.Combat);
                    break;
                case "forge":
                    if (player != null) Forge(st, player, op.Amount);
                    break;
                case "summonOsty":
                    if (player != null) SummonOsty(st, player, op.Amount);
                    break;
                default:
                    throw new InvalidOperationException($"Unsupported Tier-2 operation {op.Kind} for {kind} {entry}");
            }
        }
        return true;
    }

    private static void DiscardWireCards(TSimState st, TPlayer player, TCard[] cards, bool redraw = false)
    {
        if (cards.Length == 0) return;
        List<int>? sly = null;
        foreach (var card in cards)
        {
            if (!CanRunCombatEffect(st)) break;
            if (st.FindC(player.Cid) is not { Hp: > 0 } owner || !player.Hand.Remove(card)) continue;
            if (card.IsSlyThisTurn) (sly ??= []).Add(card.InstId);
            player.Discard.Add(card);
            if (owner.Side != st.Side) continue;
            foreach (var relic in player.Relics)
            {
                if (relic.IsMelted) continue;
                if (relic.Entry == "TINGSHA" && RandomLivingEnemy(st) is { } target)
                    TApplyDamageHit(st, owner.Id, target.Id, 3m, ValuePropFlags.Unpowered);
                else if (relic.Entry == "TOUGH_BANDAGES")
                    WireGainBlock(st, owner.Id, 3m, ValuePropFlags.Unpowered);
            }
        }
        if (redraw) WireDrawCards(st, player, cards.Length);
        if (sly != null) AutoPlayBatch(st, player, sly, null);
    }

    private static void UpgradeWirePile(TSimState st, List<TCard> cards, TCard source)
    {
        foreach (var card in cards)
            if (card != source)
                UpgradeWireCard(st, card);
    }

    // CardCmd.Upgrade applies OnUpgrade without combat hooks and immediately finalizes its preview state.
    private static void UpgradeWireCard(TSimState st, TCard card)
    {
        // The last enemy can die before the end-of-combat state is committed.
        if (st.IsEnding || (st.IsInProgress && !HasLivingPrimaryEnemy(st))) return;
        if (!CardUpgradeData.Specs.TryGetValue(card.Entry, out var spec))
            throw UnmodeledUpgrade();
        if (card.UpgradeLevel >= spec.MaxLevel) return;
        if (spec.Ops is not { } ops)
            throw UnmodeledUpgrade();

        card.UpgradeLevel++;
        foreach (var op in ops)
        {
            switch (op.Kind)
            {
                case CardUpgradeKind.Energy:
                    if (card.CostsX || op.Delta == 0) break;
                    int newCost = Math.Max(card.Cost + (int)op.Delta, 0);
                    if (newCost < card.Cost && card.EnergyCostModifiers is { } modifiers)
                        for (int i = 0; i < modifiers.Count; i++)
                        {
                            var modifier = modifiers[i];
                            if (modifier.Kind == CostKind.Absolute && modifier.Amount > newCost)
                                modifiers[i] = modifier with { Amount = newCost };
                        }
                    card.CanonicalCost ??= card.Cost;
                    card.Cost = newCost;
                    break;
                case CardUpgradeKind.Stars:
                    if (card.StarCostX)
                        throw UnmodeledUpgrade();
                    card.StarCost += (int)op.Delta;
                    if (op.Delta < 0 && card.StarCostModifiers is { } starCosts)
                    {
                        int kept = 0;
                        for (int i = 0; i < starCosts.Count; i++)
                        {
                            var cost = starCosts[i];
                            if (cost.Cost > card.StarCost) continue;
                            if (kept != i) starCosts[kept] = cost;
                            kept++;
                        }
                        starCosts.RemoveRange(kept, starCosts.Count - kept);
                    }
                    break;
                case CardUpgradeKind.Damage:
                    card.BaseDamage += op.Delta;
                    break;
                case CardUpgradeKind.Block:
                    card.BaseBlock += op.Delta;
                    break;
                case CardUpgradeKind.AddKeyword:
                case CardUpgradeKind.RemoveKeyword:
                    bool add = op.Kind == CardUpgradeKind.AddKeyword;
                    switch (op.Keyword)
                    {
                        case "exhaust": card.Exhausts = add; break;
                        case "ethereal": card.Ethereal = add; break;
                        case "innate": card.Innate = add; break;
                        case "retain": card.Retain = add; break;
                        case "sly": card.Sly = add; break;
                        case "unplayable": card.Unplayable = add; break;
                        default: throw UnmodeledUpgrade();
                    }
                    break;
                default:
                    throw UnmodeledUpgrade();
            }
        }

        WireReplayRejected UnmodeledUpgrade() => new($"unmodeled card upgrade: {card.Entry}");
    }

    private static void AutoPlayDrawTop(TSimState st, TPlayer player, long count, bool forceExhaust, bool upgrade = false)
    {
        if (count <= 0 || !CanRunCombatEffect(st)) return;
        int available = (int)Math.Min(count, (long)player.Draw.Count + player.Discard.Count);
        if (available == 0) return;
        var ids = new List<int>(available);
        // Reserve every card in Play first. The first nested play can draw or reserve from Draw.
        ReserveTop();
        if (ids.Count < count)
        {
            ShuffleWireIfDrawEmpty(st, player);
            if (CanRunCombatEffect(st)) ReserveTop();
        }
        AutoPlayBatch(st, player, ids, forceExhaust);

        void ReserveTop()
        {
            int take = (int)Math.Min(count - ids.Count, player.Draw.Count);
            for (int i = 0; i < take; i++)
            {
                var card = player.Draw[i];
                if (upgrade) UpgradeWireCard(st, card);
                ids.Add(card.InstId);
                player.Play.Add(card);
            }
            player.Draw.RemoveRange(0, take);
        }
    }

    private static void AutoPlayBatch(TSimState st, TPlayer player, IReadOnlyList<int> ids, bool? forceExhaust)
    {
        if (!CanRunCombatEffect(st)) return;
        if (st.AutoPlayDepth >= 128) throw new WireReplayRejected("card effect exceeded the execution limit");
        st.AutoPlayDepth++;
        try
        {
            foreach (int id in ids)
            {
                if (!CanRunCombatEffect(st) || st.FindC(player.Cid) is not { Hp: > 0 }) break;
                if (!TryPlayCombatCard(st, player.Pid, id, null, out string? error, autoPlay: true, forceExhaust: forceExhaust) &&
                    error != null)
                    throw new WireReplayRejected(error);
            }
        }
        finally { st.AutoPlayDepth--; }
    }

    private static TCard MakeGeneratedCard(string entry, T2CardDefaults data, int owner, int id) => new()
    {
        InstId = id, OwnerId = owner, Entry = entry, CardType = data.CardType, Cost = data.Cost, CostsX = data.CostsX,
        TargetType = data.TargetType,
        StarCost = data.BaseStarCost, StarCostX = data.HasStarCostX,
        BaseDamage = data.BaseDamage, HasStrikeTag = data.Tags.Contains("strike"), HasShootTag = data.Tags.Contains("shoot"),
        HasMinionTag = data.Tags.Contains("minion"),
        BaseBlock = data.BaseBlock,
        GainsBlock = data.GainsBlock,
        HasShivTag = data.Tags.Contains("shiv"),
        Melodies = MelodyFlags(data.Tags),
        HasOstyAttackTag = data.Tags.Contains("ostyAttack"),
        Exhausts = data.Keywords.Contains("exhaust"), Innate = data.Keywords.Contains("innate"),
        Ethereal = data.Keywords.Contains("ethereal"), Retain = data.Keywords.Contains("retain"),
        Sly = data.Keywords.Contains("sly"),
        Unplayable = data.Keywords.Contains("unplayable")
    };

    private static void AddGeneratedCards(TSimState st, TPlayer? creator, T2Op op) =>
        AddGeneratedCards(st, creator, op.StrArg, op.Target, (int)op.Amount, op.StrArg3);

    private static void AddGeneratedCards(TSimState st, TPlayer? creator, string entry, string destination,
        int count, string position, bool upgraded = false, TPlayer? recipient = null)
    {
        if (!st.IsInProgress || !Tier2OracleData.GeneratedCardDefaults.TryGetValue(entry, out var data)) return;
        int id = st.NextInstanceId;
        var singleOwner = recipient ?? creator;
        st.NextInstanceId += count * (singleOwner == null ? st.Players.Count : 1);
        for (int i = 0; i < count; i++)
        {
            if (singleOwner != null) Insert(singleOwner);
            else foreach (var player in st.Players) Insert(player);
        }

        void Insert(TPlayer player)
        {
            var card = MakeGeneratedCard(entry, data, player.Pid, id++);
            if (upgraded) card.UpgradeLevel = 1;
            InsertGeneratedCard(st, player, creator, card, destination, position);
        }
    }

    private static void CloneCardToPile(TSimState st, TPlayer owner, TCard source, string pile, int? cost = null)
    {
        if (!st.IsInProgress) return;
        var clone = source.Clone();
        clone.InstId = st.NextInstanceId++;
        clone.DeckVersionId = null;
        clone.ExhaustOnNextPlay = false;
        if (cost is int absolute) clone.SetEnergyCost(absolute, CostExpiry.Combat);
        InsertGeneratedCard(st, owner, owner, clone, pile, "bottom", isClone: true);
    }

    private enum ReplacementUpgrade { None, Before, After }

    private static void TransformWireCard(TSimState st, TPlayer player, TCard original, string entry, ReplacementUpgrade upgrade)
    {
        if (!Tier2OracleData.GeneratedCardDefaults.TryGetValue(entry, out var data))
            throw new WireReplayRejected($"unmodeled replacement card: {entry}");
        var replacement = MakeGeneratedCard(entry, data, player.Pid, st.NextInstanceId++);
        if (st.IsEnding || (st.IsInProgress && !HasLivingPrimaryEnemy(st))) return;
        if (original.OwnerId != player.Pid)
            throw new WireReplayRejected($"card to transform has a different owner: {original.InstId}");
        var pile = FindCombatPile(player, original);
        if (pile == null) throw new WireReplayRejected($"card to transform has no combat pile: {original.InstId}");
        foreach (var creature in st.Creatures)
            foreach (var power in creature.Powers)
            {
                bool triggers = power.Entry switch
                {
                    "HEX_POWER" or "RINGING_POWER" => creature.Id == player.Cid,
                    "TANGLED_POWER" => creature.Id == player.Cid && replacement.CardType == "attack",
                    "SMOGGY_POWER" => creature.Id == player.Cid && replacement.CardType == "skill",
                    "VITAL_SPARK_POWER" => replacement.CardType == "skill",
                    "SOULBOUND_POWER" => entry == "SOUL" && (power.ApplierId == null || power.ApplierId == player.Cid),
                    _ => false
                };
                if (triggers) throw new WireReplayRejected($"unmodeled combat replacement hook: {power.Entry}");
            }
        if (upgrade == ReplacementUpgrade.Before) UpgradeWireCard(st, replacement);
        pile[pile.IndexOf(original)] = replacement;
        RecordWireCardGeneration(player, replacement);
        if (st.FindC(player.Cid) is { } owner) RunWireCardEnteredCombat(st, player, owner, replacement, false);
        RunWireCardGenerated(st, player, replacement);
        if (upgrade == ReplacementUpgrade.After) UpgradeWireCard(st, replacement);
    }

    private static List<TCard>? FindCombatPile(TPlayer player, TCard card)
    {
        if (player.Hand.Contains(card)) return player.Hand;
        if (player.Draw.Contains(card)) return player.Draw;
        if (player.Discard.Contains(card)) return player.Discard;
        if (player.Exhaust.Contains(card)) return player.Exhaust;
        return player.Play.Contains(card) ? player.Play : null;
    }

    private static void RecordWireCardGeneration(TPlayer? creator, TCard card)
    {
        if (creator == null) return;
        creator.CardsGenerated++;
        if (card.Entry == "SADNESS") creator.SadnessGenerated++;
    }

    private static void InsertGeneratedCard(TSimState st, TPlayer player, TPlayer? creator, TCard card,
        string destination, string position, bool isClone = false)
    {
        RecordWireCardGeneration(creator, card);
        if (!CanRunCombatEffect(st)) return;
        if (st.FindC(player.Cid) is { Hp: > 0 } recipient)
        {
            var pile = destination switch
            {
                "hand" => player.Hand.Count < MaxCardsInHand ? player.Hand : player.Discard,
                "draw" => player.Draw, "discard" => player.Discard, "exhaust" => player.Exhaust, "play" => player.Play,
                _ => throw new InvalidOperationException($"Unknown generated-card pile: {destination}")
            };
            switch (position)
            {
                case "top": pile.Insert(0, card); break;
                case "random": pile.Insert((st.ShuffleRng ?? st.Rng).NextInt(pile.Count + 1), card); break;
                default: pile.Add(card); break;
            }
            RunWireCardEnteredCombat(st, player, recipient, card, isClone);
        }
        RunWireCardGenerated(st, creator, card);
    }

    private static void RunWireCardEnteredCombat(TSimState st, TPlayer player, TCreature recipient, TCard card, bool isClone)
    {
        if (!isClone && card.Entry == "SOVEREIGN_BLADE")
            card.BaseReplayCount += recipient.GetPowerAmt("SWORD_SAGE_POWER");
        if (card.Entry == "FLATTEN" && FindOsty(st, player.Pid) is { } osty)
            foreach (var (turn, attacker) in player.OstyAttacks)
                if (attacker == osty.Id && turn.Matches(st))
                {
                    card.SetEnergyCost(0, CostExpiry.Turn);
                    break;
                }
    }

    private static void RunWireCardGenerated(TSimState st, TPlayer? creator, TCard card)
    {
        bool isSadness = card.Entry == "SADNESS";
        if (creator == null || st.FindC(creator.Cid) is not { } owner) return;
        int powerCount = owner.Powers.Count;
        for (int i = 0; i < powerCount; i++)
        {
            var power = owner.Powers[i];
            switch (power.Entry)
            {
                case "ARSENAL_POWER":
                    WireApplyPower(st, owner.Id, "STRENGTH_POWER", false, true, power.Amt);
                    break;
                case "PILLAR_OF_CREATION_POWER":
                case "ALL_IS_WELL_POWER" when isSadness:
                    WireGainBlock(st, owner.Id, power.Amt, ValuePropFlags.Unpowered);
                    break;
                case "SMOKESTACK_POWER" when card.CardType == "status":
                    foreach (int id in ResolveGeneratedTargets(st, "AllEnemies", owner.Id, null))
                        TApplyDamageHit(st, owner.Id, id, power.Amt, ValuePropFlags.Unpowered);
                    break;
            }
        }
        for (int i = 0; i < creator.Relics.Count; i++)
        {
            var relic = creator.Relics[i];
            if (relic.IsMelted) continue;
            if (isSadness && relic.Entry == "FERTILIZER")
                WireApplyPower(st, owner.Id, "STRENGTH_POWER", false, true, 1m);
            else if (relic.Entry == "REGALITE" && relic.Counter <= 0)
            {
                creator.Relics[i] = relic with { Counter = 1 };
                WireGainBlock(st, owner.Id, 4m, ValuePropFlags.Unpowered);
            }
        }
    }

    private static void GainEnergy(TSimState st, TPlayer p, decimal amount)
    {
        if (amount <= 0 || st.IsEnding || (st.IsInProgress && !CanRunCombatEffect(st)) ||
            st.FindC(p.Cid)?.HasPower("NO_ENERGY_GAIN_POWER") == true) return;
        p.Energy = ClampIntDelta(p.Energy, (int)decimal.Truncate(amount), StatCap);
    }

    private static bool NeedsMelodyListenerHistory(TCard card, TCreature? owner)
    {
        if (card.Entry == "LULLABY") return true;
        if (owner == null) return false;
        foreach (var power in owner.Powers)
            if (power.Entry switch
            {
                "LOST_LUTE_POWER" => card.Melodies != 0,
                "VIOLENT_CHORD_POWER" => (card.Melodies & WahMelody) != 0,
                "LULLABY_POWER" => !power.LullabyTriggered,
                _ => false
            }) return true;
        return false;
    }

    private static void TickWirePanache(TSimState st, TCreature owner, TPower power)
    {
        if (power.PlaysUntilTrigger is not uint remaining)
        {
            power.PlaysUntilTrigger = PanachePlayCount;
            return;
        }
        power.PlaysUntilTrigger = remaining > 0 ? remaining - 1u : 0u;
        if (power.PlaysUntilTrigger != 0) return;

        var targets = new List<int>();
        SnapshotAttackTargets(st, targets, 2, false);
        if (targets.Count != 0)
            ExecuteDamageBatch(st, owner, targets, power.Amt, UnpoweredDamage, null,
                new List<DamageReceipt>(targets.Count));
        power.PlaysUntilTrigger = PanachePlayCount;
    }

    private static void RunWireBeforePlayRelics(TSimState st, TCard card, TPlayer player, TCreature owner, int energyValue)
    {
        for (int i = 0; i < player.Relics.Count; i++)
        {
            var relic = player.Relics[i];
            if (relic.IsMelted) continue;
            switch (relic.Entry)
            {
                case "INTIMIDATING_HELMET" when energyValue >= 2:
                    WireGainBlock(st, owner.Id, 4m, ValuePropFlags.Unpowered);
                    break;
                case "PEN_NIB" when card.CardType == "attack":
                    int counter = (int)((Math.Max(0, relic.Counter) + 1L) % 10);
                    player.Relics[i] = relic with
                    {
                        Counter = counter,
                        AttackToDoubleCardId = counter == 0 ? card.InstId : relic.AttackToDoubleCardId
                    };
                    break;
            }
        }
    }

    private static void RunWireAfterPlayRelic(TSimState st, TCreature owner, TPlayer player, TCard card, int index,
        int energyValue)
    {
        var relic = player.Relics[index];
        if (relic.IsMelted) return;
        switch (relic.Entry)
        {
            case "POCKETWATCH":
                if (st.IsInProgress)
                    player.Relics[index] = relic with { Counter = Math.Max(0, relic.Counter) + 1 };
                return;
            case "HELICAL_DART":
                if (card.HasShivTag)
                    WireApplyPower(st, owner.Id, "HELICAL_DART_POWER", false, false, 1m, applier: owner.Id);
                return;
            case "IVORY_TILE":
                if (energyValue >= 3)
                    GainEnergy(st, player, 1m);
                return;
            case "PEN_NIB":
                if (relic.AttackToDoubleCardId == card.InstId)
                    player.Relics[index] = relic with { AttackToDoubleCardId = null };
                return;
            case "RAZOR_TOOTH":
                if (card.CardType is "attack" or "skill")
                    UpgradeWireCard(st, card);
                return;
            case "PERMAFROST":
                if (card.CardType == "power" && st.IsInProgress && relic.Counter <= 0)
                {
                    player.Relics[index] = relic with { Counter = 1 };
                    WireGainBlock(st, owner.Id, 7m, ValuePropFlags.Unpowered);
                }
                return;
            case "TUNING_FORK":
                if (card.CardType == "skill")
                {
                    const int threshold = 10;
                    long skills = Math.Max(0, relic.Counter) + 1L;
                    player.Relics[index] = relic with { Counter = (int)Math.Min(int.MaxValue, skills) };
                    if (skills >= threshold)
                    {
                        WireGainBlock(st, owner.Id, 7m, ValuePropFlags.Unpowered);
                        player.Relics[index] = relic with { Counter = (int)(skills - threshold) };
                    }
                }
                return;
        }

        bool nunchaku = relic.Entry == "NUNCHAKU";
        string cardType = relic.Entry == "LETTER_OPENER" ? "skill" : "attack";
        if (card.CardType != cardType || (!nunchaku && !st.IsInProgress)) return;
        int count = Math.Max(0, relic.Counter) + 1;
        player.Relics[index] = relic with { Counter = count };
        if (!st.IsInProgress || count % (nunchaku ? 10 : 3) != 0) return;
        switch (relic.Entry)
        {
            case "SHURIKEN":
                WireApplyPower(st, owner.Id, "STRENGTH_POWER", false, true, 1m, applier: owner.Id);
                break;
            case "KUNAI":
                WireApplyPower(st, owner.Id, "DEXTERITY_POWER", false, true, 1m, applier: owner.Id);
                break;
            case "ORNAMENTAL_FAN":
                WireGainBlock(st, owner.Id, 4m, ValuePropFlags.Unpowered);
                break;
            case "KUSARIGAMA":
                if (RandomLivingEnemy(st) is { } target)
                    TApplyDamageHit(st, owner.Id, target.Id, 6m, UnpoweredDamage);
                break;
            case "LETTER_OPENER":
                var targets = new List<int>();
                SnapshotAttackTargets(st, targets, 2, false);
                if (targets.Count != 0)
                    ExecuteDamageBatch(st, owner, targets, 5m, UnpoweredDamage, null,
                        new List<DamageReceipt>(targets.Count));
                break;
            case "NUNCHAKU":
                GainEnergy(st, player, 1m);
                break;
        }
    }

    private static void RunWireAfterCardPlayed(TSimState st, TPlayer player, TPlayer? cardPlayer, TCardPlay play,
        int energyValue, int starsSpent, TPower? afterimage, int capturedBlock)
    {
        if (!st.IsInProgress || st.FindC(player.Cid) is not { Hp: > 0 }) return;
        var card = play.Card;
        // Each creature contributes its powers, then relics, then the card's enchantment.
        // Nested plays take a fresh snapshot.
        List<(TCreature Owner, TPower? Power, int? RelicIndex)>? listeners = null;
        foreach (var owner in st.Creatures)
        {
            foreach (var power in owner.Powers)
                (listeners ??= []).Add((owner, power, null));
            if (owner != play.CardOwner || owner.Hp <= 0 || cardPlayer == null) continue;
            for (int i = 0; i < cardPlayer.Relics.Count; i++)
            {
                var relic = cardPlayer.Relics[i];
                if (!relic.IsMelted && (relic.Entry is "POCKETWATCH" or "HELICAL_DART" or "NUNCHAKU" or "PEN_NIB"
                    or "KUSARIGAMA" or "LETTER_OPENER" or "PERMAFROST" or "TUNING_FORK" or "RAZOR_TOOTH" or "IVORY_TILE" ||
                    IsTurnAttackCountRelic(relic.Entry)))
                    (listeners ??= []).Add((owner, null, i));
            }
            if (card.Enchantment == CardEnchantmentKind.Goopy ||
                (!card.EnchantmentDisabled && card.Enchantment is (CardEnchantmentKind.Glam or CardEnchantmentKind.Vigorous
                    or CardEnchantmentKind.Swift or CardEnchantmentKind.Sown)))
                (listeners ??= []).Add((owner, null, null));
        }
        if (listeners != null)
            foreach (var (owner, power, relicIndex) in listeners)
            {
                if (power == null)
                {
                    if (relicIndex is int index)
                    {
                        if (cardPlayer != null && owner.Hp > 0)
                            RunWireAfterPlayRelic(st, owner, cardPlayer, card, index, energyValue);
                    }
                    else if (card.Enchantment != CardEnchantmentKind.Goopy)
                        card.EnchantmentDisabled = true;
                    else if (owner.Hp > 0)
                    {
                        card.EnchantmentAmount++;
                        if (card.DeckVersionId is int id) st.FindDeckCard(id)!.EnchantmentAmount++;
                    }
                    continue;
                }
                if (!owner.Powers.Contains(power)) continue;
                bool owned = owner.Id == player.Cid;
                bool ownsCard = owner == play.CardOwner;
                switch (power.Entry)
                {
                    case "BLACK_HOLE_POWER" when ownsCard && cardPlayer != null && starsSpent > 0 && play.IsLastInSeries:
                        TriggerBlackHole(st, cardPlayer);
                        break;
                    case "AFTERIMAGE_POWER" when owned && power == afterimage && capturedBlock > 0:
                        WireGainBlock(st, owner.Id, capturedBlock, ValuePropFlags.Unpowered);
                        break;
                    case "STRETCH_POWER" when power.Stretch.PlayId == play.Id:
                        var stretch = power.Stretch;
                        power.Stretch = default;
                        if (stretch.GaveBlock && CanRunCombatEffect(st))
                            OracleModifyPowerAmount(st, owner.Id, power.InstId, -stretch.AmountAtStart);
                        break;
                    case "PANACHE_POWER" when ownsCard:
                        TickWirePanache(st, owner, power);
                        break;
                    case "LOST_LUTE_POWER" when ownsCard && cardPlayer != null && card.Melodies != 0:
                        if (!st.HistoryComplete)
                            throw new WireReplayRejected($"missing combat history for card: {card.Entry}");
                        AutoPlayDrawTop(st, cardPlayer, (long)CountFirstStartedMelodies(st, cardPlayer, card.Melodies) * power.Amt, false);
                        break;
                    case "VIOLENT_CHORD_POWER" when ownsCard && cardPlayer != null && (card.Melodies & WahMelody) != 0:
                        if (!st.HistoryComplete)
                            throw new WireReplayRejected($"missing combat history for card: {card.Entry}");
                        if (IsFirstStartedMelody(st, cardPlayer, WahMelody, play.Id) &&
                            power.Amt > 0 && CanRunCombatEffect(st) && owner.Hp > 0)
                        {
                            var targets = new List<int>();
                            SnapshotAttackTargets(st, targets, 2, false);
                            ExecuteDamageBatch(st, owner, targets, power.Amt, UnpoweredDamage, null,
                                new List<DamageReceipt>(targets.Count));
                        }
                        break;
                    case "LULLABY_POWER" when ownsCard && cardPlayer != null && st.IsInProgress && !power.LullabyTriggered:
                        if (!st.HistoryComplete)
                            throw new WireReplayRejected($"missing combat history for card: {card.Entry}");
                        if (HasCompletedMelody(st, cardPlayer))
                        {
                            power.LullabyTriggered = true;
                            WireGainBlock(st, owner.Id, power.Amt, ValuePropFlags.Unpowered);
                        }
                        break;
                    case "ENRAGE_POWER" when card.CardType == "skill":
                        WireApplyPower(st, owner.Id, "STRENGTH_POWER", false, true, power.Amt);
                        break;
                    case "MASTER_PLANNER_POWER" when owned && card.CardType == "skill":
                        card.Sly = true;
                        break;
                    case "SNEAKY_POWER" when !owned && card.CardType == "attack":
                        WireGainBlock(st, owner.Id, power.Amt, ValuePropFlags.Unpowered);
                        break;
                    case "HAUNT_POWER" when owned && card.Entry == "SOUL":
                        if (RandomLivingEnemy(st) is { } victim)
                            TApplyDamageHit(st, null, victim.Id, power.Amt, UnpoweredDamage | ValuePropFlags.Unblockable);
                        break;
                    case "DEVOUR_LIFE_POWER" when owned && card.Entry == "SOUL":
                        SummonOsty(st, player, power.Amt);
                        break;
                }
            }
    }

    private static void RunWireAfterCardPlayedLate(TSimState st, TPlayer player, int energyValue)
    {
        if (energyValue >= 2 && CanRunCombatEffect(st) && st.FindC(player.Cid) is { Hp: > 0 })
            for (int i = 0, remaining = player.Discard.Count; i < remaining;)
            {
                var returning = player.Discard[i];
                if (returning.Entry != "RIGHT_HAND_HAND") { i++; continue; }
                player.Discard.RemoveAt(i);
                remaining--;
                (player.Hand.Count < MaxCardsInHand ? player.Hand : player.Discard).Add(returning);
            }
    }

    private static void GainStars(TSimState st, TPlayer player, int amount)
    {
        if (!CanRunCombatEffect(st)) return;
        player.Stars = checked(player.Stars + amount);
        if (st.HistoryComplete && amount > 0) player.StarsGained.Add((st.TurnStamp(), amount));
        if (amount > 0) TriggerBlackHole(st, player);
    }

    private static void TriggerBlackHole(TSimState st, TPlayer player)
    {
        var owner = st.FindC(player.Cid);
        if (owner is not { Hp: > 0 }) return;
        int amount = owner.GetPowerAmt("BLACK_HOLE_POWER");
        if (amount <= 0) return;
        foreach (var enemy in st.Creatures)
            if (enemy.Side == 2 && enemy.Hp > 0)
                TApplyDamageHit(st, owner.Id, enemy.Id, amount, UnpoweredDamage);
    }

    private static void Heal(TSimState st, int id, decimal amount)
    {
        if (st.FindC(id) is { } c) c.Hp = (int)Math.Clamp(c.Hp + amount, 0, c.MaxHp);
    }

    private static bool CanRunCombatEffect(TSimState st) =>
        st.IsInProgress && !st.IsEnding && HasLivingPrimaryEnemy(st);

    private static decimal ModifyOrbValue(TSimState st, TPlayer p, string kind, decimal value)
    {
        if (st.FindC(p.Cid) is { } owner && owner.HasPower("FOCUS_POWER"))
            value = Math.Max(0m, value + owner.GetPowerAmt("FOCUS_POWER"));
        if (kind == "lightning")
            foreach (var relic in p.Relics)
                if (!relic.IsMelted && relic.Entry == "INFUSED_CORE") value += 1m;
        return value;
    }

    private static void EvokeFrontRepeated(TSimState st, TPlayer p, int count)
    {
        for (int i = 0; i < count; i++) EvokeOrb(st, p, dequeue: i == count - 1);
    }

    private static void ChannelOrb(TSimState st, TPlayer p, string kind)
    {
        if (!CanRunCombatEffect(st)) return;
        // OrbCmd.Channel gives characters without native slots one slot, not Defect.
        if (p.OrbCapacity == 0 && st.FindC(p.Cid)?.Entry != "DEFECT") p.OrbCapacity = 1;
        if (p.Orbs.Count >= p.OrbCapacity) EvokeOrb(st, p);
        if (p.Orbs.Count < p.OrbCapacity)
        {
            p.Orbs.Add(DefaultOrb(st.NextInstanceId++, kind));
            if (kind == "lightning") p.LightningChanneled++;
            for (int i = 0; i < p.Relics.Count; i++)
            {
                var relic = p.Relics[i];
                if (relic.IsMelted || relic.Entry != "METRONOME") continue;
                int counter = Math.Max(0, relic.Counter) + 1;
                p.Relics[i] = relic with { Counter = counter };
                if (counter != 7) continue;
                for (int j = 0; j < st.Creatures.Count; j++)
                {
                    var enemy = st.Creatures[j];
                    if (enemy.Side == 2 && enemy.Hp > 0)
                        TApplyDamageHit(st, p.Cid, enemy.Id, 30, UnpoweredDamage);
                }
            }
        }
    }

    private static void EvokeOrb(TSimState st, TPlayer p, bool dequeue = true)
    {
        if (p.Orbs.Count == 0 || !CanRunCombatEffect(st)) return;
        var orb = p.Orbs[0];
        if (dequeue) p.Orbs.RemoveAt(0);
        switch (orb.Kind)
        {
            case "lightning":
                if (RandomLivingEnemy(st) is { } victim)
                {
                    TApplyDamageHit(st, p.Cid, victim.Id, ModifyOrbValue(st, p, orb.Kind, orb.BaseEvoke), UnpoweredDamage);
                    if (victim.Hp > 0 && st.FindC(p.Cid)?.GetPowerAmt("THUNDER_POWER") is int thunder && thunder > 0)
                        TApplyDamageHit(st, p.Cid, victim.Id, thunder, UnpoweredDamage);
                }
                break;
            case "dark":
                TCreature? target = null;
                foreach (var enemy in st.Creatures)
                {
                    if (enemy.Side != 2 || enemy.Hp <= 0) continue;
                    if (target == null || enemy.Hp < target.Hp) target = enemy;
                }
                if (target != null) TApplyDamageHit(st, p.Cid, target.Id, orb.BaseEvoke, UnpoweredDamage);
                break;
            case "frost":
                decimal block = ModifyOrbValue(st, p, orb.Kind, orb.BaseEvoke);
                WireGainBlock(st, p.Cid, block, ValuePropFlags.Unpowered);
                if (st.FindC(p.Cid)?.HasPower("HIBERNATE_POWER") == true)
                    foreach (var other in st.Players)
                        if (other.Pid != p.Pid) WireGainBlock(st, other.Cid, block, ValuePropFlags.Unpowered);
                break;
            case "plasma": GainEnergy(st, p, orb.BaseEvoke); break;
            case "glass":
                decimal damage = ModifyOrbValue(st, p, orb.Kind, orb.BasePassive) * 2;
                if (damage <= 0) break;
                foreach (var enemy in st.Creatures)
                    if (enemy.Side == 2 && enemy.Hp > 0) TApplyDamageHit(st, p.Cid, enemy.Id, damage, UnpoweredDamage);
                break;
        }
    }

    private static void Forge(TSimState st, TPlayer p, decimal amount)
    {
        if (!CanRunCombatEffect(st)) return;
        ForgeOne(st, p, amount);
        if (st.FindC(p.Cid)?.HasPower("HAMMER_TIME_POWER") != true) return;
        // The source of the mirrored calls is Hammer Time, so they do not rebroadcast.
        foreach (var ally in st.Players)
            if (ally.Pid != p.Pid && st.FindC(ally.Cid) is { Hp: > 0 } && CanRunCombatEffect(st))
                ForgeOne(st, ally, amount);
    }

    private static void ForgeOne(TSimState st, TPlayer p, decimal amount)
    {
        static bool IsBlade(TCard c) => c.Entry == "SOVEREIGN_BLADE";
        if (!p.Hand.Exists(IsBlade) && !p.Draw.Exists(IsBlade) && !p.Discard.Exists(IsBlade) && !p.Play.Exists(IsBlade))
        {
            var blade = new TCard { InstId = st.NextInstanceId++, Entry = "SOVEREIGN_BLADE", Cost = 2, BaseDamage = 10m,
                Retain = true, OwnerId = p.Pid };
            InsertGeneratedCard(st, p, p, blade, "hand", "bottom");
        }
        void Upgrade(List<TCard> pile)
        {
            foreach (var card in pile)
                if (IsBlade(card)) card.BaseDamage += amount;
        }
        Upgrade(p.Hand);
        Upgrade(p.Draw);
        Upgrade(p.Discard);
        Upgrade(p.Play);
        Upgrade(p.Exhaust);
    }

    private static void SummonOsty(TSimState st, TPlayer p, decimal amount)
    {
        if (amount <= 0) return;
        int hp = (int)Math.Min(amount, StatCap);
        var osty = st.Creatures.Find(c => c.Entry == "OSTY" && c.PetOwnerId == p.Pid);
        if (osty is { Hp: > 0 })
        {
            int grown = Math.Min(hp, StatCap - osty.MaxHp);
            osty.MaxHp += grown;
            osty.Hp += grown;
            return;
        }
        if (osty == null)
        {
            osty = new TCreature { Id = st.NextInstanceId++, Entry = "OSTY", Side = 1, PetOwnerId = p.Pid, MaxHp = hp, Hp = hp };
            st.Creatures.Add(osty);
            WireApplyPower(st, osty.Id, "DIE_FOR_YOU_POWER", false, false, 1, isSingle: true);
        }
        else osty.Hp = osty.MaxHp = hp;
        if (!p.PetIds.Contains(osty.Id)) p.PetIds.Add(osty.Id);
    }
}
