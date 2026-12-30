using System.Reflection;
using System.Text.Json.Nodes;
using HarmonyLib;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Creatures;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Hooks;
using MegaCrit.Sts2.Core.Models;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    // A signal belongs to the interval ending at the next recorder event. Never
    // insert a checkpoint, subscribe to a Task continuation, or query a preview.
    private readonly List<(AbstractModel Model, string Kind, Task? Completion)> _signals = new();

    private void DrainSignals(JsonObject envelope)
    {
        if (_signals.Count == 0) return;
        JsonArray? signals = null;
        int pending = 0;
        for (int i = 0; i < _signals.Count; i++)
        {
            var entry = _signals[i];
            if (entry.Completion is { IsCompleted: false })
                _signals[pending++] = entry;
            else if (entry.Completion is not { IsCompletedSuccessfully: false })
                (signals ??= new JsonArray()).Add(new JsonObject
                {
                    ["model"] = entry.Model.Id.ToString(), ["signal"] = entry.Kind
                });
        }
        _signals.RemoveRange(pending, _signals.Count - pending);
        if (signals != null) envelope["model_signals"] = signals;
    }

    private static class Signals
    {
        internal static void Install()
        {
            static void After(MethodInfo target, string observer) =>
                PatchLedger.Observe(target, postfix: PatchLedger.M(typeof(Signals), observer));

            After(AccessTools.DeclaredMethod(typeof(RelicModel), nameof(RelicModel.Flash), [typeof(IEnumerable<Creature>)]), nameof(Flash));
            After(AccessTools.DeclaredMethod(typeof(PowerModel), "Flash"), nameof(Flash));
            After(AccessTools.DeclaredMethod(typeof(RelicCmd), nameof(RelicCmd.Obtain),
                [typeof(RelicModel), typeof(Player), typeof(int)]), nameof(Obtained));
            After(AccessTools.DeclaredMethod(typeof(CardModel), nameof(CardModel.OnTurnEndInHandWrapper)), nameof(TurnEnd));
            After(AccessTools.DeclaredMethod(typeof(Creature), nameof(Creature.ApplyPowerInternal)), nameof(Applied));
            After(AccessTools.DeclaredMethod(typeof(Creature), nameof(Creature.InvokePowerModified)), nameof(Amount));
            After(AccessTools.DeclaredMethod(typeof(PowerCmd), nameof(PowerCmd.Remove), [typeof(PowerModel)]), nameof(Removed));
            foreach (var method in typeof(Hook).GetMethods(BindingFlags.Public | BindingFlags.Static))
                if (method.Name.StartsWith("AfterModifying", StringComparison.Ordinal))
                    After(method, nameof(Modified));
        }

        private static void Record(AbstractModel model, string kind, Task? completion = null)
        {
            if (_active is { _recordingEnabled: true } session)
                session._signals.Add((model, kind, completion));
        }

        // Flash is explicit activation feedback, not proof of a particular delta.
        private static void Flash(AbstractModel __instance) => Record(__instance, "flash");

        // RelicCmd.cs:36–55 awaits AfterObtained. Non-overrides are acquisitions
        // only. A pending choice must finish before the signal can be emitted.
        private static void Obtained(RelicModel relic, Task __result) => Record(relic, "obtained", __result);
        private static void TurnEnd(CardModel __instance, Task __result) => Record(__instance, "hand_end", __result);

        private static void Applied(PowerModel power) => Record(power, "applied");

        // PowerModel.cs:548–577 sets the initial amount BEFORE installing the
        // instance. Only an existing instance can have its stacks changed.
        private static void Amount(Creature __instance, PowerModel power, int change)
        {
            if (!__instance.Powers.Contains(power)) return;
            int after = power.Amount, before = after - change;
            Record(power, Math.Sign(after) == Math.Sign(before) && Math.Abs(after) > Math.Abs(before)
                ? "stacked" : "amount_changed");
        }

        // PowerCmd.Remove, not room cleanup's blanket RemoveInternal.
        private static void Removed(PowerModel? power, Task __result)
        {
            if (power != null) Record(power, "removed", __result);
        }

        // Hook.cs:712–904. Use the command's own modifier list, not all listeners
        // (InvokeExecutionFinished also fires on no-ops). Don't run lazy code twice.
        private static void Modified(MethodBase __originalMethod, IEnumerable<AbstractModel> modifiers, Task __result)
        {
            if (modifiers is not (List<AbstractModel> or AbstractModel[])) return;
            foreach (var model in modifiers)
                if (model is RelicModel or PowerModel or CardModel)
                    Record(model, __originalMethod.Name, __result);
        }
    }
}
