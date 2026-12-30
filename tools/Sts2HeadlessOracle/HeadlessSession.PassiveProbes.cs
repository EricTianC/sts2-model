using System.Text.Json;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Relics;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves.Runs;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // Do not infer a rejection from a trace that simply didn't play the card.
    internal string ProbePassives()
    {
        var health = new RunHealth();
        var cards = new Dictionary<string, object>();
        static void Check(bool condition, string message)
        {
            if (!condition) throw new InvalidDataException(message);
        }

        IReadOnlyList<CardModel> Open(params string[] hand)
        {
            Reset(new JsonObject
            {
                ["mode"] = "constructed_combat", ["character"] = "IRONCLAD", ["ascension"] = 0,
                ["seed"] = "CARDS155", ["encounter"] = "SHRINKER_BEETLE_WEAK", ["keep_starting_relics"] = false,
                ["deck"] = JsonSerializer.SerializeToNode(hand.Concat(Enumerable.Repeat("BLUDGEON", 5))),
                ["draw_order"] = JsonSerializer.SerializeToNode(hand)
            });
            var models = _player!.PlayerCombatState!.Hand.Cards.ToArray();
            Check(models.Select(c => c.Id.Entry).SequenceEqual(hand), "Unexpected opening hand");
            return models;
        }

        void Finish()
        {
            PumpToQuiescence();
            _audit!.ThrowIfFaulted();
            Check(_audit.CaptureHealth()["healthy"]!.GetValue<bool>() && !WaitingForRunInput
                && _suspendedOperations.Count == 0, "Unsettled passive probe");
            TeardownCurrentRun();
        }

        static string Gate(CardModel card, CardModel? expected, bool autoAllowed)
        {
            bool manual = card.CanPlay(out var reason, out var blocker);
            Check(manual == (expected == null) && ReferenceEquals(blocker, expected)
                && reason == (manual ? UnplayableReason.None : UnplayableReason.BlockedByHook),
                $"{card.Id}: wrong manual blocker {blocker?.Id}, {reason}");
            bool automatic = Hook.ShouldPlay(card.CombatState!, card, out blocker, AutoPlayType.Default);
            Check(automatic == autoAllowed && ReferenceEquals(blocker, automatic ? null : expected),
                $"{card.Id}: wrong auto-play blocker {blocker?.Id}");
            return reason.ToString();
        }

        // Normality.cs:33–53 counts starts in the current turn, including autoplay.
        var normal = Open("NORMALITY", "SLICE", "SLICE", "SLICE", "SLICE");
        var decisions = new List<string>();
        for (int played = 0; played <= 3; played++)
        {
            decisions.Add(Gate(normal[^1], played == 3 ? normal[0] : null, played < 3));
            if (played == 3) break;
            var play = LegalActions()["actions"]!.AsArray().First(a => a!["entry"]?.GetValue<string>() == "SLICE")!;
            Step(new JsonObject { ["kind"] = "play_card", ["hand_index"] = play["hand_index"]!.GetValue<int>(),
                                  ["target_id"] = play["valid_targets"]![0]!.DeepClone() });
        }
        Check(_player!.PlayerCombatState!.Hand.Cards.SequenceEqual(new[] { normal[0], normal[^1] }),
            "Normality: expected the same fourth Slice in hand");
        cards.Add("NORMALITY", new { manual = decisions, blocksAutoAfterThird = true });
        Finish();

        var enthralled = Open("ENTHRALLED", "STRIKE_IRONCLAD", "DEFEND_IRONCLAD", "SLICE", "SLICE");
        Gate(enthralled[0], null, true);
        string before = Gate(enthralled[1], enthralled[0], true);
        Step(new JsonObject { ["kind"] = "play_card", ["hand_index"] = 0 });
        Check(_player!.PlayerCombatState!.DiscardPile.Cards.Contains(enthralled[0])
            && _player.PlayerCombatState.Hand.Cards.Contains(enthralled[1]), "Enthralled: wrong pile change");
        cards.Add("ENTHRALLED", new { before, after = Gate(enthralled[1], null, true), allowsAuto = true });
        Finish();

        foreach (var card in Open("WOUND", "INJURY", "GREED", "CURSE_OF_THE_BELL", "SOOT"))
        {
            bool canPlay = card.CanPlay(out var reason, out var blocker);
            Check(!canPlay && reason.HasFlag(UnplayableReason.HasUnplayableKeyword) && blocker == null,
                $"{card.Id}: expected the printed unplayable keyword");
            cards.Add(card.Id.Entry, new { reason = reason.ToString(), eternal = card.Keywords.Contains(CardKeyword.Eternal) });
        }
        Finish();

        // RelicCmd.Obtain removes non-stackables from *both* bags. Inject the same
        // artificial bucket as EventRelicWave4B5Tests.stacking, not a natural reward.
        Reset(new JsonObject { ["mode"] = "natural_run", ["character"] = "IRONCLAD", ["seed"] = "RELIC155" });
        var player = _player!;
        string[] ids = ["CIRCLET", "DEPRECATED_RELIC", "FAKE_MERCHANTS_RUG", "WONGO_CUSTOMER_APPRECIATION_BADGE"];
        var input = new SerializableRelicGrabBag();
        input.RelicIdLists[RelicRarity.Rare] = ids.Select(id => ResolveRelic(id).Id).ToList();
        RelicGrabBag[] bags = [player.RelicGrabBag, _runState!.SharedRelicGrabBag];
        static string[] Entries(RelicGrabBag bag) => bag.ToSerializable().RelicIdLists[RelicRarity.Rare]
            .Select(id => id.Entry).ToArray();
        foreach (var bag in bags)
        {
            bag.LoadFromSerializable(input);
            Check(Entries(bag).SequenceEqual(ids), "Incomplete marker bucket");
        }
        int start = player.Relics.Count;
        foreach (var id in ids.Append(ids[0])) RunSync(RelicCmd.Obtain(ResolveRelic(id).ToMutable(), player));
        var acquired = player.Relics.Skip(start).ToArray();
        Check(acquired.Select(r => r.Id.Entry).SequenceEqual(ids.Append(ids[0]))
            && acquired.Select(r => r.IsStackable).SequenceEqual([true, true, false, false, true])
            && bags.All(b => Entries(b).SequenceEqual(ids.Take(2))), "Wrong marker stacking or bag removal");
        var markers = new { obtained = acquired.Select(r => r.Id.Entry).ToArray(), personal = Entries(bags[0]),
                            shared = Entries(bags[1]) };
        Finish();
        return JsonSerializer.Serialize(new { schema = "sts2.passive-probes.v1", identity = HeadlessBootstrap.CaptureIdentity(),
                                             cards, markers, health = health.Capture() },
                                        new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower });
    }
}
