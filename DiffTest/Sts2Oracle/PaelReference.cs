using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    private sealed record PaelCard(int Id, bool Defend, bool Unplayable = false, bool Enchanted = false,
        bool Eternal = false, bool ByrdonisEgg = false);

    // Pael.cs:25–78,172–191; AncientEventModel.cs:299–357; Player.cs:243–249.
    private static bool ValidPaelOffers(IReadOnlyList<PaelCard> deck, string[] offers)
    {
        bool first = offers[0] is "PAELS_FLESH" or "PAELS_HORN" or "PAELS_TEARS";
        bool middle = offers[1] switch
        {
            "PAELS_CLAW" => deck.Count(PaelClawEligible) >= 3,
            "PAELS_TOOTH" => deck.Count(card => !card.Eternal) >= 5,
            "PAELS_GROWTH" or "PAELS_WING" => true,
            _ => false,
        };
        bool third = offers[2] is "PAELS_EYE" or "PAELS_BLOOD" ||
            (offers[2] == "PAELS_LEGION" && !deck.Any(card => card.ByrdonisEgg));
        return first && middle && third;
    }

    private static bool PaelClawEligible(PaelCard card) => card.Defend && !card.Unplayable && !card.Enchanted;

    private static string EvalPaelVisit(string ascensionText)
    {
        int ascension = int.Parse(ascensionText, CultureInfo.InvariantCulture);
        const int hp = 31;
        const int maxHp = 70;
        // AncientEventModel.cs:165–185; Creature.HealInternal and SetCurrentHpInternal.
        int after = (int)Math.Min(maxHp, hp + (maxHp - hp) * (ascension >= 2 ? 0.8m : 1m));
        var deck = Enumerable.Range(1, 6).Select(id => new PaelCard(id, true, id == 6, id == 5))
            .Concat(Enumerable.Range(7, 12).Select(id => new PaelCard(id, false))).ToArray();
        string[] offers = ["PAELS_FLESH", "PAELS_CLAW", "PAELS_BLOOD"];
        string[] tooth = [offers[0], "PAELS_TOOTH", offers[2]];
        string[] legion = [offers[0], offers[1], "PAELS_LEGION"];
        static string Bits(params bool[] flags) => string.Concat(flags.Select(value => value ? '1' : '0'));
        string valid = Bits(ValidPaelOffers(deck, offers), ValidPaelOffers(deck[..3], offers),
            ValidPaelOffers(deck[..2], offers), ValidPaelOffers(deck, [offers[1], offers[0], offers[2]]),
            ValidPaelOffers(deck, tooth), ValidPaelOffers(deck[..4], tooth), ValidPaelOffers(deck, legion),
            ValidPaelOffers([.. deck, new PaelCard(99, false, ByrdonisEgg: true)], legion));

        static bool Enter(int act, bool visited) => act == 2 && !visited;
        static bool Leave(bool finished) => finished;
        static bool CanPickupOutsideEvent(bool inAncient) => !inAncient;
        string? Choose(bool finished, int slot) => !finished && slot >= 0 && slot < offers.Length &&
            (offers[slot] is "PAELS_CLAW" or "PAELS_BLOOD") ? offers[slot] : null;
        string rejects = Bits(!Enter(1, false), !Leave(false), Choose(false, 0) == null, Choose(false, 3) == null,
            Choose(true, 2) == null, !CanPickupOutsideEvent(true), !Enter(2, true));
        string claw = Choose(false, 1)!;
        string blood = Choose(false, 2)!;
        // PaelsClaw.cs:32–41 and Goopy.cs:25–40 attach amount one, then update the linked card.
        string enchanted = string.Join(',', deck.Where(PaelClawEligible).Select(card => card.Id));
        int goopyAmount = 1;
        goopyAmount++;
        // RingOfTheSnake.cs:14–24 and PaelsBlood.cs:14–21 combine in the hand-draw hook.
        static int Draw(int turn, string relic) => 5 + (turn == 1 ? 2 : 0) + (relic == "PAELS_BLOOD" ? 1 : 0);
        return $"{after}:{after - hp}:1|{valid}|{rejects}|{enchanted}:{goopyAmount}|" +
            $"RING_OF_THE_SNAKE,{claw};RING_OF_THE_SNAKE,{blood}|{Draw(1, claw)},{Draw(1, blood)},{Draw(2, blood)}";
    }
}
