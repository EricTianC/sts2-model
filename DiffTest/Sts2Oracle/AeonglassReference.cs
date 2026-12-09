using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // Aeonglass.cs:42–98,111–184; WitheringPresencePower.cs:46–58; Wither.cs:54–100.
    private static string EvalAeonglass(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        bool deadly = ascension >= 9;
        var niche = new RngOracle(unchecked(43UL + HashNativeStreamName("niche"u8)));
        int bossHp = (ascension >= 8 ? 535 : 512) + niche.NextInt(1);
        int left = 6;
        int before = left;
        for (int i = 0; i < 5; i++) left--;
        int five = left;
        var cards = new List<int>();
        if (--left == 0)
        {
            cards.Add(3);
            left = 6;
        }
        int blocked = 200 - Math.Max(0, cards[0] - 2);
        int playerHp = 200 - cards[0];
        int strength = 0, intensity = 0;
        int shuffle = 1; // The initial deck shuffle consumes a seed from the parent stream.
        var health = new List<int>();
        var blocks = new List<int>();
        var strengths = new List<int>();
        string third = "";
        for (int turn = 0; turn < 6; turn++)
        {
            int block = 0;
            switch (turn % 3)
            {
                case 0:
                    playerHp -= (deadly ? 26 : 22) + strength;
                    block = 33;
                    break;
                case 1:
                    playerHp -= 2 * ((deadly ? 12 : 11) + strength);
                    break;
                case 2:
                    for (int i = 0; i < cards.Count; i++) cards[i] += 3;
                    for (int i = 0; i < (deadly ? 2 : 1); i++)
                    {
                        cards.Add(3 + (intensity + 1) * 3);
                        shuffle++; // one random-position sample per insertion
                    }
                    strength += (deadly ? 4 : 3) + intensity++;
                    if (turn == 2) third = string.Join(',', cards);
                    break;
            }
            health.Add(playerHp);
            blocks.Add(block);
            strengths.Add(strength);
        }
        int fragileHp = Math.Max(0, 30 - (deadly ? 26 : 22) - 2 * (deadly ? 12 : 11));
        return $"{bossHp}:3:{niche.Counter}|{before},{five},{left}|3:{blocked}|{string.Join(',', health)}|" +
            $"{string.Join(',', blocks)}|{string.Join(',', strengths)}|{third}|{string.Join(',', cards)}|" +
            $"{intensity}:{shuffle}|{fragileHp}:{(fragileHp == 0 ? "defeat" : "ongoing")}";
    }
}
