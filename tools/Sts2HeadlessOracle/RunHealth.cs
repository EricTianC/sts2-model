using System.Text.Json.Nodes;

namespace Sts2HeadlessOracle;

internal sealed class WorkerQuarantinedException(long count) : InvalidOperationException(
    $"Restart the worker: {count} unobserved task exception(s) cannot be attributed to a run.") { }

internal sealed class RunHealth
{
    private static long _unobservedTaskExceptions;
    internal static long UnobservedTaskExceptions => Interlocked.Read(ref _unobservedTaskExceptions);

    internal static void OnUnobservedTaskException(object? sender, UnobservedTaskExceptionEventArgs e)
    {
        Interlocked.Increment(ref _unobservedTaskExceptions);
        Console.Error.WriteLine($"[ERROR] Unobserved task exception: {e.Exception}");
        e.SetObserved();
    }

    private readonly long _unobserved = UnobservedTaskExceptions;
    private readonly long _errors = Interlocked.Read(ref FidelityAndSchedulingPatches.GameErrorsLogged);
    private readonly long _network = Interlocked.Read(ref FidelityAndSchedulingPatches.NetworkAttempts);
    private readonly long _offThread = Interlocked.Read(ref FidelityAndSchedulingPatches.OffThreadContinuations);
    private readonly long _dropped = Interlocked.Read(ref GodotApiStubs.DeferredCallsDropped);
    private readonly long[] _native = NullGodot.SnapshotCounters();

    internal RunHealth()
    {
        // Finalizers may publish faults between runs. Use the same atomic read
        // for admission and the baseline so a racing fault cannot disappear.
        if (_unobserved != 0) throw new WorkerQuarantinedException(_unobserved);
    }

    internal JsonObject Capture()
    {
        JsonObject native = NullGodot.Delta(_native);
        long errors = Interlocked.Read(ref FidelityAndSchedulingPatches.GameErrorsLogged) - _errors;
        long network = Interlocked.Read(ref FidelityAndSchedulingPatches.NetworkAttempts) - _network;
        long offThread = Interlocked.Read(ref FidelityAndSchedulingPatches.OffThreadContinuations) - _offThread;
        long dropped = Interlocked.Read(ref GodotApiStubs.DeferredCallsDropped) - _dropped;
        long unobserved = UnobservedTaskExceptions - _unobserved;
        return new JsonObject
        {
            ["native_godot_calls"] = native,
            ["game_errors_logged"] = errors,
            ["unobserved_task_exceptions"] = unobserved,
            ["network_attempts"] = network,
            ["off_thread_continuations"] = offThread,
            ["deferred_calls_dropped"] = dropped,
            ["healthy"] = errors == 0 && unobserved == 0 && network == 0 && offThread == 0 && dropped == 0
                && OnlyStringNameConstructions(native)
        };
    }

    // RelicModel.cs:26–30,504–532: shader parameter names are constructed
    // even without a scene. A StringName(string) makes exactly this pair;
    // neither a standalone conversion nor a subsequent native use is exempt.
    private static bool OnlyStringNameConstructions(JsonObject calls) =>
        calls.Count == 0 || (calls.Count == 2
            && calls["godotsharp_string_new_with_utf16_chars"]?.GetValue<long>() is long count && count > 0
            && calls["godotsharp_string_name_new_from_string"]?.GetValue<long>() == count);
}
