using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // Nibbit.cs:28–38,70–118. The encounter resolves the initial branch; all variants share this cycle.
    private static readonly string[] NibbitMoves = ["BUTT_MOVE", "SLICE_MOVE", "HISS_MOVE"];

    private static void RunNibbitMove(TSimState st, TCreature enemy)
    {
        int index = Array.IndexOf(NibbitMoves, enemy.MoveId);
        if (index < 0) throw new WireReplayRejected("missing or invalid monster move state: NIBBIT");
        if (enemy.StateLog.Count != 0) index = (index + 1) % NibbitMoves.Length;
        string move = NibbitMoves[index];
        LogMove(enemy, move);
        var targets = st.Creatures.Where(static c => c.Pid.HasValue).Select(static c => c.Id).ToArray();
        (st.MonsterMoveHistory ??= []).Add(new(st.RoundNumber, st.Side, enemy.Id, enemy.Entry, move, targets));
        bool deadly = st.AscensionLevel >= 9;
        switch (move)
        {
            case "BUTT_MOVE":
                ExecuteDamageHits(st, enemy.Id, "AllAllies", null, deadly ? 13 : 12, 1,
                    ValuePropFlags.Move, null, fromMonster: true);
                break;
            case "SLICE_MOVE":
                ExecuteDamageHits(st, enemy.Id, "AllAllies", null, deadly ? 7 : 6, 1,
                    ValuePropFlags.Move, null, fromMonster: true);
                WireGainBlock(st, enemy.Id, st.AscensionLevel >= 8 ? 6 : 5, ValuePropFlags.Move);
                break;
            case "HISS_MOVE":
                WireApplyPower(st, enemy.Id, "STRENGTH_POWER", false, true, deadly ? 3 : 2, applier: enemy.Id);
                break;
        }
    }

    private static string EvalNibbits(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        string Run(params string[] moves)
        {
            int low = ascension >= 8 ? 44 : 42;
            var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
            // NibbitsWeak and NibbitsNormal don't draw the encounter RNG; enemy HP is Niche.
            var unusedHp = Enumerable.Range(low, 5).ToHashSet();
            var st = new TSimState { AscensionLevel = ascension,
                Players = [new TPlayer { Pid = 1, Cid = PlayerCreatureId, BaseMaxEnergy = 3, TurnNumber = 1 }] };
            var hero = new TCreature { Id = PlayerCreatureId, Pid = 1, Entry = "SILENT", Side = 1, Hp = 100, MaxHp = 100 };
            st.Creatures.Add(hero);
            var foes = new List<TCreature>(moves.Length);
            foreach (string move in moves)
            {
                int hp = unusedHp.ElementAt(niche.NextInt(unusedHp.Count));
                unusedHp.Remove(hp);
                var foe = new TCreature { Id = EnemyCreatureId + foes.Count, Side = 2, Entry = "NIBBIT", Hp = hp,
                    MaxHp = hp, MoveId = move };
                st.Creatures.Add(foe);
                foes.Add(foe);
            }
            string opening = $"{string.Join(',', foes.Select(c => $"{c.Hp}@{c.MoveId}"))}:{niche.Counter}";
            var steps = new List<string>(4) { opening };
            for (int i = 0; i < 3; i++)
            {
                RunRound(st, RunTier1Monster);
                steps.Add($"{hero.Hp}/{string.Join(',', foes.Select(c => $"{c.MoveId}:{c.Block}:{c.GetPowerAmt("STRENGTH_POWER")}"))}");
            }
            return string.Join('|', steps);
        }
        return $"{Run("BUTT_MOVE")};{Run("SLICE_MOVE", "HISS_MOVE")}";
    }
}
