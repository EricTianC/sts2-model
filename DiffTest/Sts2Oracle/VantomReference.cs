using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // Vantom.cs:60–81,101–105,124–205; Creature.cs:371–383; CardPileCmd.cs:1229–1254.
    private static readonly (string Move, int BaseDamage, int DeadlyDamage, int Hits)[] VantomMoves =
    [
        ("INK_BLOT_MOVE", 7, 8, 1),
        ("INKY_LANCE_MOVE", 6, 7, 2),
        ("DISMEMBER_MOVE", 26, 30, 1),
        ("PREPARE_MOVE", 0, 0, 0),
    ];

    private static void RunVantomMove(TSimState st, TCreature enemy)
    {
        int index = enemy.MoveId.Length == 0 ? 0 : Array.FindIndex(VantomMoves, m => m.Move == enemy.MoveId);
        if (index < 0) return;
        if (enemy.StateLog.Count != 0) index = (index + 1) % VantomMoves.Length;
        var (move, damage, deadly, hits) = VantomMoves[index];
        LogMove(enemy, move);
        if (move == "PREPARE_MOVE")
        {
            WireApplyPower(st, enemy.Id, "STRENGTH_POWER", false, true, 2, applier: enemy.Id);
            return;
        }
        ExecuteDamageHits(st, enemy.Id, "AllAllies", null, st.AscensionLevel >= 9 ? deadly : damage, hits,
            ValuePropFlags.Move, null, fromMonster: true);
        if (move == "DISMEMBER_MOVE")
            foreach (var p in st.Players)
                if (st.FindC(p.Cid) is { Hp: > 0 })
                    for (int i = 0; i < 3 && st.IsInProgress && CanRunCombatEffect(st); i++)
                        AddGeneratedCards(st, null, "WOUND", "discard", 1, "bottom", recipient: p);
    }

    private static string EvalVantomCycle(string hpText)
    {
        int hp = int.Parse(hpText, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        int maxHp = 173 + niche.NextInt(1);
        int strength = 0;
        var moves = new List<string>();
        var health = new List<int>();
        var discard = new List<(string Entry, int Owner, bool Unplayable, int? DeckVersion)>();
        var generated = new List<int?>();
        for (int turn = 0; turn < 5; turn++)
        {
            var (move, damage, _, hits) = VantomMoves[turn % VantomMoves.Length];
            for (int i = 0; i < hits && hp > 0; i++) hp = Math.Max(0, hp - damage - strength);
            health.Add(hp);
            if (hp == 0) break;
            if (move == "PREPARE_MOVE") strength += 2;
            if (move == "DISMEMBER_MOVE")
            {
                for (int i = 0; i < 3; i++)
                {
                    discard.Add(("WOUND", 1, true, null));
                    generated.Add(null);
                }
            }
            moves.Add(move);
        }
        bool valid = discard.All(c => c.Entry == "WOUND" && c.Owner == 1 && c.Unplayable && c.DeckVersion is null);
        return $"{maxHp}:8:{niche.Counter}|{string.Join(',', health)}|{string.Join(',', moves)}|" +
            $"{discard.Count}:{generated.Count(c => c is null)}:{(valid ? "true" : "false")}|{strength}|{(hp == 0 ? "defeat" : "ongoing")}";
    }

    // SlipperyPower.cs:19–38 is after block, and one decrement per unblocked receipt.
    private static string EvalVantomSlippery()
    {
        static string TwoHits(int block)
        {
            int hp = 173;
            int slippery = 8;
            for (int hit = 0; hit < 2; hit++)
            {
                int blocked = Math.Min(block, 4);
                block -= blocked;
                int unblocked = 4 - blocked;
                if (slippery > 0) unblocked = Math.Min(1, unblocked);
                hp -= unblocked;
                if (unblocked >= 1 && slippery > 0) slippery--;
            }
            return $"{hp}:{slippery}";
        }
        return $"{TwoHits(8)}|{TwoHits(0)}";
    }

    // FuzzyWurmCrawler.cs:29–33,48–89. Enemy HP uses Niche; Inhale adds 7 Strength before the next attack.
    private static string EvalFuzzyWurm(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        int hp = ascension >= 8 ? 58 + niche.NextInt(2) : 55 + niche.NextInt(3);
        int acid = ascension >= 9 ? 6 : 4;
        int afterFirst = 70 - acid, afterSecond = afterFirst - (acid + 7);
        return $"{hp}:{niche.Counter}|{afterFirst}:0:FIRST_ACID_GOOP>INHALE|{afterFirst}:7:INHALE>ACID_GOOP|" +
            $"{afterSecond}:7:ACID_GOOP>FIRST_ACID_GOOP|{afterSecond - (acid + 7)}:7:FIRST_ACID_GOOP>INHALE";
    }
}
