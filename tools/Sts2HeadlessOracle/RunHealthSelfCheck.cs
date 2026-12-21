using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Logging;

namespace Sts2HeadlessOracle;

// Standalone process only: the final case deliberately poisons this worker.
internal static class RunHealthSelfCheck
{
    internal static JsonObject Run()
    {
        var report = new JsonObject();
        var run = new RunHealth();
        using (var name = new Godot.StringName("is_wax"))
        {
            JsonObject pair = run.Capture();
            if (!pair["healthy"]!.GetValue<bool>() ||
                pair["native_godot_calls"]!["godotsharp_string_name_new_from_string"]?.GetValue<long>() != 1)
                throw new InvalidOperationException($"Unexpected StringName construction: {pair}");
            report["string_name"] = pair;

            // A real call through a non-string thunk must override the exemption.
            _ = Godot.GD.Randf();
            JsonObject random = run.Capture();
            if (random["healthy"]!.GetValue<bool>() || random["native_godot_calls"]!.AsObject().Count != 3)
                throw new InvalidOperationException($"Native RNG call not rejected: {random}");
            report["native_rng"] = random;
        }

        CheckFault("game_errors_logged", () => Log.Error("Intentional oracle health self-check"));
        CheckFault("network_attempts", () =>
        {
            // Exercise the installed HTTP guard, never a routable address.
            Type metrics = typeof(Log).Assembly.GetType("MegaCrit.Sts2.Core.Runs.Metrics.MetricUtilities", throwOnError: true)!;
            var put = PatchLedger.M(metrics, "PutRequest", [typeof(string), typeof(string), typeof(string)]);
            ((Task)put.Invoke(null, ["relative-uri", "{}", "health self-check"])!).GetAwaiter().GetResult();
        });
        CheckFault("deferred_calls_dropped", () => default(Godot.Callable).CallDeferred());
        CheckFault("off_thread_continuations", () =>
        {
            var thread = new Thread(() => FidelityAndSchedulingPatches.ContinueInline(
                Task.CompletedTask, t => t.GetAwaiter().GetResult()).GetAwaiter().GetResult());
            thread.Start();
            thread.Join();
        });
        CheckFault("unobserved_task_exceptions", () =>
        {
            AbandonFaultedTask();
            GC.Collect();
            GC.WaitForPendingFinalizers();
        });
        try { _ = new RunHealth(); }
        catch (WorkerQuarantinedException)
        {
            report["worker_quarantined"] = true;
            return report;
        }
        throw new InvalidOperationException("An unobserved task exception was cleared on reset.");

        void CheckFault(string counter, Action cause)
        {
            var next = new RunHealth();
            JsonObject baseline = next.Capture();
            if (!baseline["healthy"]!.GetValue<bool>() || baseline["native_godot_calls"]!.AsObject().Count != 0)
                throw new InvalidOperationException($"Previous fault leaked across reset: {baseline}");
            cause();
            JsonObject fault = next.Capture();
            if (fault["healthy"]!.GetValue<bool>() || fault[counter]!.GetValue<long>() != 1
                || next.Capture()[counter]!.GetValue<long>() != 1)
                throw new InvalidOperationException($"Missing or consumed {counter} fault: {fault}");
            report[counter] = fault;
        }
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static void AbandonFaultedTask() =>
        _ = Task.FromException(new InvalidOperationException("Intentional unobserved health self-check"));
}
