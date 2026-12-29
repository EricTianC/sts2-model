using System.Reflection.Emit;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Nodes.Screens.CardSelection;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private sealed class PendingBundleChoice(IReadOnlyList<IReadOnlyList<CardModel>> bundles) : PendingChoice
    {
        internal readonly IReadOnlyList<IReadOnlyList<CardModel>> Bundles = bundles;
        internal readonly TaskCompletionSource<IEnumerable<IReadOnlyList<CardModel>>> Completion =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal override void Cancel() => Completion.TrySetCanceled();

        protected override JsonArray OptionsJson()
        {
            var options = new JsonArray();
            foreach (var bundle in Bundles)
            {
                var cards = new JsonArray();
                foreach (var card in bundle)
                    cards.Add(new JsonObject { ["entry"] = card.Id.Entry, ["upgrade_level"] = card.CurrentUpgradeLevel });
                options.Add(new JsonObject { ["option_index"] = options.Count, ["bundle"] = cards });
            }
            return options;
        }
    }

    // CardSelectCmd.cs:802–841. Keep the native reservation, owner check,
    // index lookup, SyncLocalChoice and WaitForRemoteChoice in the command.
    internal static IEnumerable<CodeInstruction> BundleScreenTranspiler(IEnumerable<CodeInstruction> instructions)
    {
        var show = AccessTools.DeclaredMethod(typeof(NChooseABundleSelectionScreen), nameof(NChooseABundleSelectionScreen.ShowScreen));
        var selected = AccessTools.DeclaredMethod(typeof(NChooseABundleSelectionScreen), nameof(NChooseABundleSelectionScreen.CardsSelected));
        var code = instructions.ToList();
        int i = Enumerable.Range(0, code.Count).Single(i => code[i].Calls(show));
        // ShowScreen → store screen → load screen → CardsSelected. Leave the
        // same task on the stack for the native await, retaining the IL labels.
        if (!code[i + 1].IsStloc() || !code[i + 2].IsLdloc() || !code[i + 3].Calls(selected))
            throw new InvalidOperationException("Unexpected bundle screen use before CardsSelected.");
        code[i].operand = PatchLedger.M(typeof(HeadlessSession), nameof(ShowBundle));
        for (int j = i + 1; j <= i + 3; j++)
        {
            code[j].opcode = OpCodes.Nop;
            code[j].operand = null;
        }
        return code;
    }

    private static Task<IEnumerable<IReadOnlyList<CardModel>>> ShowBundle(
        IReadOnlyList<IReadOnlyList<CardModel>> bundles, bool canSkip)
    {
        var session = _active ?? throw new InvalidOperationException("Bundle selection outside a session.");
        var pending = new PendingBundleChoice(bundles)
        {
            ChoiceId = session.ConsumeReservation(session._lastReservedChoiceId)
                ?? throw new InvalidOperationException("Unreserved bundle selection."),
            Source = nameof(CardSelectCmd.FromChooseABundleScreen),
            MinSelect = canSkip ? 0 : 1, MaxSelect = 1, Cancelable = canSkip
        };
        session.SetPendingChoice(pending);
        return pending.Completion.Task;
    }

    private void AnswerBundle(PendingBundleChoice pending, JsonArray indices)
    {
        if (indices.Count < pending.MinSelect || indices.Count > pending.MaxSelect)
            throw new ArgumentException("Invalid number of selected bundles.");
        int index = indices.Count == 0 ? -1 : indices[0]!.GetValue<int>();
        if (indices.Count != 0 && (index < 0 || index >= pending.Bundles.Count))
            throw new ArgumentOutOfRangeException(nameof(indices));
        if (_recordingEnabled)
            _choiceEvidence = (pending.ChoiceId!.Value, new JsonObject
            {
                ["source"] = pending.Source, ["min"] = pending.MinSelect, ["max"] = pending.MaxSelect,
                ["options"] = pending.Bundles.Count, ["selected"] = indices.DeepClone()
            });
        _pendingChoice = _queuedChoices.TryDequeue(out var next) ? next : null;
        // NChooseABundleSelectionScreen.ConfirmSelection returns the original
        // bundle by reference: the command finds its index and sends it once.
        pending.Completion.SetResult(index < 0 ? [] : [pending.Bundles[index]]);
    }
}
