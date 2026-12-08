using System.Globalization;

namespace Sts2Oracle;

public static partial class Program
{
    // PotionRewardOdds.cs:54–72; the force hook returns before reading a sample.
    private static bool RollPotionRewardFromSample(float sample, bool elite, ref float odds)
    {
        bool dropped = sample < odds + (elite ? 0.25f : 0f) * 0.5f;
        odds = dropped ? odds - 0.1f : odds + 0.1f;
        return dropped;
    }

    private static string FormatPotionRewardOdds(float sample, bool elite)
    {
        float odds = 0.4f;
        bool dropped = RollPotionRewardFromSample(sample, elite, ref odds);
        return $"{(dropped ? 1 : 0)},{BitConverter.SingleToUInt32Bits(odds)}";
    }

    private static string EvalPotionRewardOdds(string samples) =>
        string.Join('|', samples.Split(',').Select(word =>
        {
            float sample = BitConverter.UInt32BitsToSingle(uint.Parse(word, CultureInfo.InvariantCulture));
            return $"{FormatPotionRewardOdds(sample, false)}:{FormatPotionRewardOdds(sample, true)}";
        }));
}
