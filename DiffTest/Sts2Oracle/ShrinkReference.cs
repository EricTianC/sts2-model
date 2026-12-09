using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // ShrinkerBeetle.cs:28–67. The moves use the existing attack and power commands.
    private static void RunShrinkerBeetleMove(TSimState st, TCreature enemy)
    {
        string move = (enemy.StateLog.Count, enemy.MoveId) switch
        {
            (0, "SHRINKER_MOVE") => "SHRINKER_MOVE",
            (_, "SHRINKER_MOVE" or "STOMP_MOVE") => "CHOMP_MOVE",
            (_, "CHOMP_MOVE") => "STOMP_MOVE",
            _ => throw new WireReplayRejected("missing or invalid monster move state: SHRINKER_BEETLE")
        };
        LogMove(enemy, move);
        var targets = st.Creatures.Where(c => c.Side == 1 && c.Hp > 0).Select(c => c.Id).ToArray();
        (st.MonsterMoveHistory ??= []).Add(new(st.RoundNumber, st.Side, enemy.Id, enemy.Entry, move, targets));
        if (move == "SHRINKER_MOVE")
        {
            foreach (int id in targets) WireApplyPower(st, id, "SHRINK_POWER", true, true, -1, applier: enemy.Id);
        }
        else
        {
            int damage = (move == "CHOMP_MOVE" ? 7 : 13) + (st.AscensionLevel >= 9 ? 1 : 0);
            ExecuteDamageHits(st, enemy.Id, "AllAllies", null, damage, 1, ValuePropFlags.Move, null, fromMonster: true);
        }
    }

    private static string ShrinkState(TSimState st, int id) =>
        st.FindC(id)?.Powers.Find(p => p.Entry == "SHRINK_POWER") is { } p
            ? $"{p.Amt}:{(p.IsSingle ? "S" : "C")}:{p.ApplierId}" : "-";

    private static string EvalShrink(string text)
    {
        int ascension = int.Parse(text, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        int hp = (ascension >= 8 ? 40 : 38) + niche.NextInt(3);
        var p = new TPlayer { Pid = 1, Cid = 1, BaseMaxEnergy = 3, TurnNumber = 1,
            Potions = ["BEETLE_JUICE", "FIRE_POTION"] };
        var hero = new TCreature { Id = p.Cid, Pid = 1, Entry = "SILENT", Side = 1, Hp = 70, MaxHp = 70 };
        var beetle = new TCreature { Id = 2, Entry = "SHRINKER_BEETLE", Side = 2,
            Hp = hp, MaxHp = hp, MoveId = "SHRINKER_MOVE" };
        var st = new TSimState { AscensionLevel = ascension, Players = [p], Creatures = [hero, beetle] };
        RunRound(st, RunShrinkerBeetleMove);
        string indefinite = ShrinkState(st, hero.Id);
        string death = ShrinkDeaths(st, hero, beetle);
        TApplyDamageHit(st, hero.Id, beetle.Id, 6, ValuePropFlags.Move);
        int strike = beetle.Hp;
        string? error = UseWirePotion(st, p, 1, beetle.Id) ?? UseWirePotion(st, p, 0, beetle.Id);
        if (error != null) throw new WireReplayRejected(error);
        int fire = beetle.Hp;
        string finite = ShrinkState(st, beetle.Id);
        var rounds = new List<string>(5);
        for (int i = 0; i < 5; i++)
        {
            RunRound(st, RunShrinkerBeetleMove);
            if (ShrinkState(st, hero.Id) != "-1:S:2") throw new WireReplayRejected("indefinite Shrink ticked down");
            rounds.Add($"{hero.Hp}:{ShrinkState(st, beetle.Id)}");
        }
        return $"{hp}:{niche.Counter}|{indefinite}|{strike},{fire}|{finite}|{string.Join(',', rounds)}|{death}";
    }

    private static string ShrinkDeaths(TSimState live, TCreature hero, TCreature beetle)
    {
        TCreature Dummy(int id) => new() { Id = id, Side = 2, Hp = 80, MaxHp = 80 };
        var st = new TSimState { Players = live.Players, Creatures = [hero.Clone(), beetle.Clone(), Dummy(3), Dummy(4)] };
        void Apply(int target, int delta, int source) => WireApplyPower(st, target, "SHRINK_POWER", true, true, delta, applier: source);
        Apply(1, 4, 3);
        string stacked = ShrinkState(st, 1);
        Apply(4, 4, 1);
        var unrelated = st.FindC(3)!;
        unrelated.Hp = 0;
        FinalizeTimelineDeath(st, unrelated, null);
        string other = ShrinkState(st, 1);
        TApplyDamageHit(st, 1, 2, 99, ValuePropFlags.Unpowered);
        string dead = ShrinkState(st, 1);
        var player = st.FindC(1)!;
        player.Hp = 0;
        FinalizeTimelineDeath(st, player, null);
        string fromPlayer = ShrinkState(st, 4);

        st = new TSimState { Players = live.Players, Creatures = [hero.Clone(), beetle.Clone(), Dummy(3), Dummy(4)] };
        Apply(1, 4, 3);
        EscapeCreature(st, st.FindC(2)!);
        string escaped = ShrinkState(st, 1);
        Apply(1, -3, 3);
        string zeroed = ShrinkState(st, 1);
        Apply(1, 1, 3);
        Apply(1, -2, 2);
        string negative = ShrinkState(st, 1);
        WireApplyPower(st, 3, "ARTIFACT_POWER", false, false, 1);
        Apply(3, -1, 2);
        if (st.FindC(3)!.Powers.Count != 0) throw new WireReplayRejected("Artifact failed to cancel Shrink");
        return $"{stacked},{zeroed},{negative},{other},{dead},{fromPlayer},{escaped},{ShrinkState(st, 3)}";
    }
}
