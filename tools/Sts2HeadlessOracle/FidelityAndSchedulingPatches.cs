// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet).
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using HarmonyLib;
using MegaCrit.Sts2.Core.Audio.Debug;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.Actions;
using MegaCrit.Sts2.Core.Entities.Creatures;
using MegaCrit.Sts2.Core.Entities.Merchant;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.GameActions.Multiplayer;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Events;
using MegaCrit.Sts2.Core.Models.Monsters;
using MegaCrit.Sts2.Core.Models.Powers;
using MegaCrit.Sts2.Core.Models.Relics;
using MegaCrit.Sts2.Core.Nodes;
using MegaCrit.Sts2.Core.Nodes.Combat;
using MegaCrit.Sts2.Core.Nodes.CommonUi;
using MegaCrit.Sts2.Core.Nodes.Rooms;
using MegaCrit.Sts2.Core.Nodes.Events.Custom.CrystalSphere;
using MegaCrit.Sts2.Core.Nodes.Vfx;
using MegaCrit.Sts2.Core.Platform.Null;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;

namespace Sts2HeadlessOracle;

internal static class FidelityAndSchedulingPatches
{
    internal static long NetworkAttempts;
    internal static long MetricsUploadChecks;
    internal static long OffThreadContinuations;
    internal static long NaturalLossOnEnded;
    internal static long GameErrorsLogged;

    private static FieldInfo? _nullPlatformLocalPlayerId;
    private static object? _releaseInfo;

    private sealed class UnpauseBox { public TaskCompletionSource? Tcs; }
    private static readonly ConditionalWeakTable<ActionExecutor, UnpauseBox> _unpause = new();

    internal static void InstallEarly(string dataDir)
    {
        PatchLedger.Prefix("console-log-printer",
            AccessTools.Method(typeof(ConsoleLogPrinter), nameof(ConsoleLogPrinter.Print)),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(PrintPrefix)),
            PatchCategory.Plumbing,
            "Redirect ConsoleLogPrinter.Print away from Godot GD.Print to stderr and count errors.");

        Type nullPlatform = typeof(NullPlatformUtilStrategy);
        _nullPlatformLocalPlayerId = nullPlatform.GetField("<LocalPlayerId>k__BackingField", BindingFlags.Instance | BindingFlags.NonPublic)
            ?? throw new MissingFieldException("NullPlatformUtilStrategy.LocalPlayerId backing field");
        PatchLedger.Prefix("null-platform-ctor",
            nullPlatform.GetConstructor(Type.EmptyTypes),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(NullPlatformCtorPrefix)),
            PatchCategory.Plumbing,
            "Skip NullPlatformUtilStrategy Godot file probe and preserve default LocalPlayerId = 1.");

        InstallReleaseInfo(dataDir);
    }

    private static void InstallReleaseInfo(string dataDir)
    {
        Type manager = typeof(MegaCrit.Sts2.Core.Debug.ReleaseInfoManager);
        MethodInfo load = manager.GetMethod("LoadConfig", BindingFlags.Instance | BindingFlags.NonPublic, null, Type.EmptyTypes, null)
            ?? throw new MissingMethodException("ReleaseInfoManager.LoadConfig");
        string releasePath = Path.Combine(dataDir, "..", "release_info.json");
        if (File.Exists(releasePath))
        {
            string json = File.ReadAllText(releasePath);
            _releaseInfo = System.Text.Json.JsonSerializer.Deserialize(json, load.ReturnType);
        }
        PatchLedger.Prefix("release-info-file",
            load,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ReleaseInfoPrefix)).MakeGenericMethod(load.ReturnType),
            PatchCategory.Plumbing,
            "Load release_info.json via System.IO instead of Godot OS.GetExecutablePath / FileAccess.");
    }

    public static bool ReleaseInfoPrefix<T>(ref T __result)
    {
        __result = _releaseInfo != null ? (T)_releaseInfo : default!;
        return false;
    }

    internal static void InstallAll()
    {
        InstallNetworkGuard();
        ModePatches.Install();
        InstallUiLeaves();
        InstallFidelityGates();
        InstallScheduling();
        InstallLivelockGuard();
    }

    private static void InstallNetworkGuard()
    {
        Assembly game = typeof(RunManager).Assembly;
        Type metrics = game.GetType("MegaCrit.Sts2.Core.Runs.Metrics.MetricUtilities", throwOnError: true)!;

        PatchLedger.Prefix("metrics-upload-disabled",
            AccessTools.Method(metrics, "ShouldUploadMetrics", new[] { typeof(bool) }),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ShouldUploadPrefix)),
            PatchCategory.Plumbing,
            "Disable telemetry upload in headless oracle (equivalent to PrefsSave.UploadData = false).");

        PatchLedger.Prefix("metrics-put-request-blocked",
            AccessTools.Method(metrics, "PutRequest", new[] { typeof(string), typeof(string), typeof(string) }),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(PutRequestPrefix)),
            PatchCategory.Plumbing,
            "Fail-closed guard blocking MetricUtilities.PutRequest outbound HTTP.");

        Type timeServer = game.GetType("MegaCrit.Sts2.Core.Daily.TimeServer", throwOnError: true)!;
        MethodInfo reqTime = AccessTools.Method(timeServer, "RequestTime", new[] { typeof(string) })
            ?? throw new MissingMethodException("TimeServer.RequestTime(string)");
        Type resultType = reqTime.ReturnType.GetGenericArguments()[0];
        PatchLedger.Prefix("time-server-request-blocked",
            reqTime,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(TimeRequestPrefix)).MakeGenericMethod(resultType),
            PatchCategory.Plumbing,
            "Fail-closed guard blocking TimeServer.RequestTime outbound HTTP.");
    }

    private static void InstallUiLeaves()
    {
        PatchLedger.Prefix("crystal-sphere-screen",
            AccessTools.DeclaredMethod(typeof(NCrystalSphereScreen), nameof(NCrystalSphereScreen.ShowScreen)),
            PatchLedger.M(typeof(HeadlessSession), nameof(HeadlessSession.ShowCrystalSphere)),
            PatchCategory.Plumbing,
            "Replace only the Godot overlay; keep the native minigame, completion task and one-off rewards.");

        foreach (MethodInfo m in typeof(Cmd).GetMethods(BindingFlags.Public | BindingFlags.Static)
                     .Where(x => x.Name == "Wait"))
        {
            string sig = string.Join("_", m.GetParameters().Select(p => p.ParameterType.Name));
            PatchLedger.Prefix($"cmd-wait-{sig}", m,
                PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(CompletedTaskPrefix)),
                PatchCategory.Plumbing,
                "Skip pure UI animation wait in Cmd.Wait.");
        }

        MethodInfo? talkPlay = typeof(CombatManager).Assembly
            .GetType("MegaCrit.Sts2.Core.Commands.TalkCmd")?
            .GetMethods(BindingFlags.Public | BindingFlags.Static)
            .FirstOrDefault(m => m.Name == "Play");
        PatchLedger.Prefix("talk-cmd-play", talkPlay,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(TalkCmdPlayPrefix)),
            PatchCategory.Plumbing,
            "Skip speech bubble VFX without Godot scene tree.");

        foreach (Type t in new[] { typeof(Crusher), typeof(Rocket) })
        {
            PatchLedger.Prefix($"kaiser-{t.Name.ToLowerInvariant()}-before-death",
                AccessTools.DeclaredMethod(t, "BeforeDeath", new[] { typeof(Creature) }),
                PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(CompletedTaskPrefix)),
                PatchCategory.Plumbing,
                $"{t.Name}.BeforeDeath dereferences null NAudioManager.Instance headlessly (audio/animation only).");
        }

        // Scene-only LocalContext gates: no changes to local identity in the
        // selection stack, model commands, reward generation or RNG.
        foreach (var (type, method, async) in new[]
        {
            (typeof(WaterfallOfObviousSecrets), "EnterWaterfall", false),
            (typeof(Trial), "Accept", false),
            (typeof(Trial), "AddVfxAnchoredToPortrait", false),
            (typeof(DenseVegetation), "Rest", true),
        })
        {
            MethodInfo target = AccessTools.DeclaredMethod(type, method);
            PatchLedger.Transpiler($"event-scene-{type.Name}-{method}",
                async ? AccessTools.AsyncMoveNext(target) : target,
                PatchLedger.M(typeof(FidelityAndSchedulingPatches), method == "Accept"
                    ? nameof(TrialPortraitTranspiler) : nameof(EventSceneTranspiler)),
                PatchCategory.Plumbing,
                "Omit only local scene presentation (portrait, sound and rumble); keep the complete event callback.");
        }

        PatchLedger.Transpiler("trial-confirm-dialog",
            AccessTools.DeclaredMethod(typeof(Trial), "DoubleDown"),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(TrialDialogTranspiler)),
            PatchCategory.Plumbing,
            "Dismiss the absent abandon popup; the event choice does not itself confirm abandonment.");

        // NGame.cs:1305–1308 is only screen trauma. Keep all gameplay before
        // and after each call, including Nab's curse and Combine's removal.
        foreach (var (type, method) in new[]
        {
            (typeof(PunchOff), "Nab"),
            (typeof(Amalgamator), "CombineStrikes"),
            (typeof(Amalgamator), "CombineDefends"),
        })
            PatchLedger.Transpiler($"event-shake-{type.Name}-{method}",
                AccessTools.AsyncMoveNext(AccessTools.DeclaredMethod(type, method)),
                PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(RemoveScreenShake)),
                PatchCategory.Plumbing, "Discard scene-only NGame.ScreenShakeTrauma calls.");

        PatchLedger.Transpiler("jungle-maze-debug-audio",
            AccessTools.AsyncMoveNext(AccessTools.DeclaredMethod(typeof(JungleMazeAdventure), "SafetyInNumbers")),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(RemoveOneShotAudio)),
            PatchCategory.Plumbing,
            "Remove only the discarded NDebugAudioManager.Play invocation; leave the native wait, gold and event resolution intact.");

        PatchLedger.Transpiler("soul-nexus-after-death",
            AccessTools.DeclaredMethod(typeof(SoulNexus), "AfterDeath", new[] { typeof(Creature) }),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(SoulNexusScene)),
            PatchCategory.Plumbing,
            "Skip only SoulNexus.AfterDeath's visual node lookup when there is no scene.");
    }

    private static void InstallFidelityGates()
    {
        var bundle = AccessTools.DeclaredMethod(typeof(CardSelectCmd), nameof(CardSelectCmd.FromChooseABundleScreen));
        GatePatch.ForceGetter("fidelity-bundle-selection", bundle,
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore the native local choice and remote wait instead of taking the first bundle.", async: true);
        PatchLedger.Transpiler("bundle-selection-screen", AccessTools.AsyncMoveNext(bundle),
            PatchLedger.M(typeof(HeadlessSession), nameof(HeadlessSession.BundleScreenTranspiler)),
            PatchCategory.Plumbing,
            "Replace only the Godot bundle screen and its CardsSelected task with the headless offer.");

        GatePatch.ForceGetter("fidelity-merchant-potion-price",
            AccessTools.Method(typeof(MerchantPotionEntry), nameof(MerchantPotionEntry.CalcCost)),
            GatePatch.TestModeIsOff, true, 1, PatchCategory.Fidelity,
            "Restore PlayerRng.Shops.NextFloat(0.95, 1.05) roll in MerchantPotionEntry.CalcCost skipped under TestMode.");

        GatePatch.ForceGetter("fidelity-calling-bell-rewards",
            AccessTools.Method(typeof(CallingBell), "GenerateRewards"),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore real relic grab-bag rewards in CallingBell.GenerateRewards skipped under TestMode.");

        GatePatch.ForceGetter("fidelity-cauldron-rewards",
            AccessTools.Method(typeof(Cauldron), "GenerateRewards"),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore real 5-potion RNG rewards in Cauldron.GenerateRewards skipped under TestMode.");

        GatePatch.ForceGetter("fidelity-merchant-room-exit",
            AccessTools.Method(typeof(MerchantRoom), nameof(MerchantRoom.Exit)),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore MerchantSynchronizer.OnMerchantExited bookkeeping & inventory cleanup in MerchantRoom.Exit.");

        GatePatch.ForceGetter("fidelity-map-history-player-stats",
            AccessTools.Method(typeof(RunManager), "UpdatePlayerStatsInMapPointHistory"),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore Gold/HP/MaxHp map-point history updates in RunManager.UpdatePlayerStatsInMapPointHistory.");

        GatePatch.ForceGetter("fidelity-act-selection-discovery-gate",
            AccessTools.Method(typeof(ActModel), nameof(ActModel.GetRandomList)),
            GatePatch.TestModeIsOff, true, 1, PatchCategory.Fidelity,
            "Restore real discovery branch in ActModel.GetRandomList (no-op under VeteranProfile).");

        GatePatch.ForceGetter("fidelity-tutorial-room-type-gate",
            AccessTools.Method(typeof(RunManager), "TryGetRoomTypeForTutorial"),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Restore real tutorial check in RunManager.TryGetRoomTypeForTutorial (no-op under VeteranProfile).");

        // RollingBoulderPower: sequential per-target DoDamage matching real VFX HitCreature order.
        MethodInfo boulder = AccessTools.Method(typeof(RollingBoulderPower), nameof(RollingBoulderPower.AfterPlayerTurnStart))
            ?? throw new MissingMethodException("RollingBoulderPower.AfterPlayerTurnStart");
        PatchLedger.Transpiler("fidelity-rolling-boulder-per-target",
            AccessTools.AsyncMoveNext(boulder),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(BoulderTranspiler)),
            PatchCategory.Fidelity,
            "Replace batched TestMode DoDamage in RollingBoulderPower with sequential per-target DoDamage matching real VFX.");

        // ActionExecutor.cs:140–151 calls AfterActionFinished unconditionally in
        // NonInteractiveMode. The UI receives GameAction.AfterFinished only on
        // completion (GameAction.cs:141–148), never when Execute yields a choice.
        PatchLedger.Prefix("fidelity-executor-choice-suspension",
            AccessTools.DeclaredMethod(typeof(ActionExecutor), "AfterActionFinished", new[] { typeof(GameAction) }),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(AfterActionFinishedPrefix)),
            PatchCategory.Fidelity,
            "Retain the running action while gathering a choice, as in the interactive executor.");

        PatchLedger.Postfix("fidelity-queued-play-cancellation",
            AccessTools.DeclaredMethod(typeof(GameAction), nameof(GameAction.Execute)),
            PatchLedger.M(typeof(HeadlessSession), nameof(HeadlessSession.ObserveQueuedCancellation)),
            PatchCategory.Fidelity,
            "GameAction.cs:141–158: record the post-completion diagnostic for a natively canceled queued play, as the interactive executor does.");

        // CreatureCmd.Kill: ensure RunManager.OnEnded(false) runs on natural player loss while skipping UI.
        MethodInfo kill = AccessTools.Method(typeof(CreatureCmd), nameof(CreatureCmd.Kill),
            new[] { typeof(IReadOnlyCollection<Creature>), typeof(CardModel), typeof(bool) })
            ?? throw new MissingMethodException("CreatureCmd.Kill");
        PatchLedger.Transpiler("fidelity-natural-death-on-ended",
            AccessTools.AsyncMoveNext(kill),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(NaturalDeathTranspiler)),
            PatchCategory.Fidelity,
            "Ensure natural loss runs RunManager.OnEnded(isVictory: false) while keeping game-over UI skipped.");
    }

    private static void InstallScheduling()
    {
        // 1. SaveManager.SaveRun: yield one pump turn so awaiters never re-enter ActionQueueSet.CombatEnded synchronously.
        MethodInfo saveRun = AccessTools.Method(typeof(SaveManager), nameof(SaveManager.SaveRun), new[] { typeof(AbstractRoom), typeof(bool) })
            ?? throw new MissingMethodException("SaveManager.SaveRun(AbstractRoom, bool)");
        PatchLedger.Postfix("run-save-completes-after-pump-turn",
            saveRun,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(RunSavePostfix)),
            PatchCategory.Scheduling,
            "Yield one pump turn after SaveManager.SaveRun so CombatManager.EndCombatInternal resumes from pump queue.");

        // 2. ActionQueueSynchronizer.GetHookActionForId: ExecuteSynchronously on engine thread to avoid threadpool List race.
        MethodInfo getHook = AccessTools.Method(typeof(ActionQueueSynchronizer), "GetHookActionForId")
            ?? throw new MissingMethodException("ActionQueueSynchronizer.GetHookActionForId");
        PatchLedger.Transpiler("hook-action-started-inline-continuation",
            getHook,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ReplaceContinueWithTranspiler)),
            PatchCategory.Scheduling,
            "Run HookActionStarted ContinueWith inline (ExecuteSynchronously) on engine thread instead of thread pool.");

        // 3. ActionExecutor.WaitForUnpause: replace 50ms Task.Delay polling with instant TCS wakeup on Unpause().
        MethodInfo waitUnpause = AccessTools.Method(typeof(ActionExecutor), "WaitForUnpause")
            ?? throw new MissingMethodException("ActionExecutor.WaitForUnpause");
        PatchLedger.Transpiler("fidelity-executor-unpause-signal",
            AccessTools.AsyncMoveNext(waitUnpause),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(UnpauseTranspiler)),
            PatchCategory.Scheduling,
            "Replace Task.Delay(50) poll in ActionExecutor.WaitForUnpause with instant TCS wakeup on Unpause.");

        PatchLedger.Postfix("fidelity-executor-unpause-wake",
            AccessTools.Method(typeof(ActionExecutor), nameof(ActionExecutor.Unpause)),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(UnpausePostfix)),
            PatchCategory.Scheduling,
            "Complete pending WaitForUnpause signal when ActionExecutor.Unpause is called.");

        // 4. Amalgamator CombineStrikes / CombineDefends: replace Task.Delay(300) screen-shake wait.
        MethodInfo delayTranspiler = PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ReplaceDelayIntTranspiler));
        foreach (string name in new[] { "CombineStrikes", "CombineDefends" })
        {
            MethodInfo m = AccessTools.Method(typeof(Amalgamator), name)
                ?? throw new MissingMethodException($"Amalgamator.{name}");
            PatchLedger.Transpiler($"virtual-clock-amalgamator-{name.ToLowerInvariant()}",
                AccessTools.AsyncMoveNext(m),
                delayTranspiler,
                PatchCategory.Scheduling,
                $"Replace wall-clock Task.Delay(300) in Amalgamator.{name} with immediate completed task.");
        }
    }

    // ---- Livelock guard ----
    internal const int MaxTurnsWithoutDecision = 4000;
    private static int _turnsSinceDecision;
    private static bool _livelockArmed;

    internal static void ResetLivelockCounter(bool armed = true)
    {
        _turnsSinceDecision = 0;
        _livelockArmed = armed;
    }

    private static void InstallLivelockGuard()
    {
        PatchLedger.Prefix("livelock-guard-turn-loop",
            AccessTools.DeclaredMethod(typeof(CombatManager), "StartTurn"),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(StartTurnGuardPrefix)),
            PatchCategory.Instrumentation,
            $"Abort infinite turn loops exceeding {MaxTurnsWithoutDecision} side-turns without a player decision.");
    }

    public static void StartTurnGuardPrefix()
    {
        if (!_livelockArmed) return;
        if (++_turnsSinceDecision > MaxTurnsWithoutDecision)
            throw new InvalidOperationException($"Engine livelock: exceeded {MaxTurnsWithoutDecision} turns without a player decision.");
    }

    // ---- Patch callbacks ----

    public static bool PrintPrefix(LogLevel logLevel, string text)
    {
        if (logLevel == LogLevel.Error)
        {
            Interlocked.Increment(ref GameErrorsLogged);
            Console.Error.WriteLine("[game/ERROR] " + text);
        }
        return false;
    }

    public static bool NullPlatformCtorPrefix(object __instance)
    {
        _nullPlatformLocalPlayerId!.SetValue(__instance, 1UL);
        return false;
    }

    public static bool ShouldUploadPrefix(ref bool __result)
    {
        Interlocked.Increment(ref MetricsUploadChecks);
        __result = false;
        return false;
    }

    public static bool PutRequestPrefix(ref Task __result)
    {
        Interlocked.Increment(ref NetworkAttempts);
        __result = Task.CompletedTask;
        return false;
    }

    public static bool TimeRequestPrefix<T>(ref Task<T> __result)
    {
        Interlocked.Increment(ref NetworkAttempts);
        __result = Task.FromResult(default(T)!);
        return false;
    }

    public static bool CompletedTaskPrefix(ref Task __result)
    {
        __result = Task.CompletedTask;
        return false;
    }

    public static bool TalkCmdPlayPrefix(ref NSpeechBubbleVfx? __result)
    {
        __result = null;
        return false;
    }

    // SoulNexus.cs:49–53. Keep the death unsubscription and propagate any
    // actual fault; the original already handles a missing creature node.
    public static IEnumerable<CodeInstruction> SoulNexusScene(IEnumerable<CodeInstruction> instructions) =>
        ReplaceCalls(instructions,
            AccessTools.DeclaredMethod(typeof(NCombatRoom), nameof(NCombatRoom.GetCreatureNode), [typeof(Creature)]),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(SceneCreature)), 1, "soul-nexus-after-death");

    public static NCreature? SceneCreature(NCombatRoom? room, Creature? creature) => room?.GetCreatureNode(creature);

    // WaterfallOfObviousSecrets.cs:50, DenseVegetation.cs:91 and Trial.cs:136.
    public static IEnumerable<CodeInstruction> EventSceneTranspiler(IEnumerable<CodeInstruction> instructions) =>
        WithoutScene(instructions, 1);

    // Trial.cs:128–132: the popup is the only effect. Create returns null in
    // TestMode; OnNoButtonPressed just frees it. Keep Chosen and its history.
    public static IEnumerable<CodeInstruction> TrialDialogTranspiler(IEnumerable<CodeInstruction> instructions) =>
        ReplaceCalls(instructions, AccessTools.DeclaredMethod(typeof(NModalContainer), nameof(NModalContainer.Add),
            [typeof(Godot.Node), typeof(bool)]), PatchLedger.M(typeof(FidelityAndSchedulingPatches),
            nameof(DismissAbsentPopup)), 1, "trial-confirm-dialog");

    public static void DismissAbsentPopup(NModalContainer? container, Godot.Node? modal, bool showBackstop)
    {
        if (container is not null || modal is not null || !showBackstop)
            throw new InvalidOperationException("Expected the headless Trial confirmation without a scene.");
    }

    // Trial.cs:66,106 removes the previous portrait and assigns the next one.
    public static IEnumerable<CodeInstruction> TrialPortraitTranspiler(IEnumerable<CodeInstruction> instructions) =>
        WithoutScene(instructions, 2);

    private static IEnumerable<CodeInstruction> WithoutScene(IEnumerable<CodeInstruction> instructions, int calls) =>
        ReplaceCalls(instructions, AccessTools.Method(typeof(LocalContext), nameof(LocalContext.IsMe), [typeof(Player)]),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(HasEventScene)), calls, "event-scene");

    public static bool HasEventScene(Player? _) => false;

    // PunchOff.cs:109, Amalgamator.cs:46,49,60,63. Pop the strength and
    // receiver in place of the callvirt (the headless NGame.Instance is null).
    public static IEnumerable<CodeInstruction> RemoveScreenShake(IEnumerable<CodeInstruction> instructions,
        MethodBase __originalMethod)
    {
        var shake = AccessTools.DeclaredMethod(typeof(NGame), nameof(NGame.ScreenShakeTrauma));
        int count = 0;
        foreach (var instruction in instructions)
        {
            if (!instruction.Calls(shake))
            {
                yield return instruction;
                continue;
            }
            count++;
            instruction.opcode = OpCodes.Pop;
            instruction.operand = null;
            yield return instruction;
            yield return new CodeInstruction(OpCodes.Pop);
        }
        int expected = __originalMethod.DeclaringType!.DeclaringType == typeof(PunchOff) ? 1 : 2;
        if (count != expected)
            throw new InvalidOperationException($"{__originalMethod}: expected {expected} shake calls, found {count}.");
    }
    // JungleMazeAdventure.cs:94 calls a scene singleton without a null check.
    // Do not skip the option, intercept GainGold or catch its exceptions.
    public static IEnumerable<CodeInstruction> RemoveOneShotAudio(IEnumerable<CodeInstruction> instructions)
    {
        MethodInfo play = AccessTools.Method(typeof(NDebugAudioManager), nameof(NDebugAudioManager.Play),
            [typeof(string), typeof(float), typeof(PitchVariance)]);
        var code = instructions.ToList();
        int i = Enumerable.Range(0, code.Count).Single(i => code[i].Calls(play));
        if (code[i + 1].opcode != OpCodes.Pop)
            throw new InvalidOperationException("Unexpected use of debug audio handle.");
        // Discard the receiver and three arguments instead of calling Play and
        // discarding its result. Keep labels and exception boundaries in place.
        code[i].opcode = OpCodes.Pop;
        code[i].operand = null;
        code.InsertRange(i + 1, [new CodeInstruction(OpCodes.Pop), new CodeInstruction(OpCodes.Pop)]);
        return code;
    }

    public static IEnumerable<CodeInstruction> BoulderTranspiler(IEnumerable<CodeInstruction> instructions)
    {
        MethodInfo doDamage = AccessTools.Method(typeof(RollingBoulderPower), "DoDamage")
            ?? throw new MissingMethodException("RollingBoulderPower.DoDamage");
        return ReplaceCalls(instructions, doDamage,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(BoulderPerTarget)),
            1, "fidelity-rolling-boulder-per-target");
    }

    public static async Task<IEnumerable<DamageResult>> BoulderPerTarget(
        RollingBoulderPower power,
        PlayerChoiceContext choiceContext,
        IEnumerable<Creature> targets)
    {
        var results = new List<DamageResult>();
        MethodInfo doDamage = AccessTools.Method(typeof(RollingBoulderPower), "DoDamage")!;
        foreach (Creature c in targets.ToList())
        {
            if (c.CombatState == null || !c.CombatState.Enemies.Contains(c))
                continue;
            var task = (Task<IEnumerable<DamageResult>>)doDamage.Invoke(power, new object[] { choiceContext, new[] { c } })!;
            results.AddRange(await task);
        }
        return results;
    }

    public static IEnumerable<CodeInstruction> NaturalDeathTranspiler(IEnumerable<CodeInstruction> instructions) =>
        ReplaceCalls(instructions, GatePatch.TestModeIsOff,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(NaturalLossGate)),
            1, "fidelity-natural-death-on-ended");

    public static bool NaturalLossGate()
    {
        RunManager rm = RunManager.Instance;
        if (!rm.HasRunEnded)
        {
            NaturalLossOnEnded++;
            rm.OnEnded(isVictory: false);
        }
        return false;
    }

    private static bool AfterActionFinishedPrefix(ActionExecutor __instance, GameAction __0) =>
        __0.State != GameActionState.GatheringPlayerChoice || __instance.CurrentlyRunningAction != __0;

    public static void RunSavePostfix(ref Task __result)
    {
        if (!HeadlessBootstrap.SyncCtx.OnEngineThread) return;
        __result = AfterPumpTurn(__result);
    }

    private static async Task AfterPumpTurn(Task save)
    {
        await save;
        await Task.Yield();
    }

    public static Task ContinueInline(Task antecedent, Action<Task> continuation)
    {
        return antecedent.ContinueWith(t =>
        {
            if (!HeadlessBootstrap.SyncCtx.OnEngineThread)
                Interlocked.Increment(ref OffThreadContinuations);
            continuation(t);
        }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
    }

    public static IEnumerable<CodeInstruction> ReplaceContinueWithTranspiler(IEnumerable<CodeInstruction> instructions) =>
        ReplaceCalls(instructions,
            AccessTools.Method(typeof(Task), nameof(Task.ContinueWith), new[] { typeof(Action<Task>) })!,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ContinueInline)),
            1, "hook-action-started-inline-continuation");

    public static Task ImmediateDelay(int _) => Task.CompletedTask;

    public static IEnumerable<CodeInstruction> ReplaceDelayIntTranspiler(IEnumerable<CodeInstruction> instructions) =>
        ReplaceCalls(instructions,
            AccessTools.Method(typeof(Task), nameof(Task.Delay), new[] { typeof(int) })!,
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(ImmediateDelay)),
            1, "virtual-clock-amalgamator");

    public static IEnumerable<CodeInstruction> UnpauseTranspiler(IEnumerable<CodeInstruction> instructions, MethodBase original)
    {
        var code = new List<CodeInstruction>(instructions);
        MethodInfo taskDelay = AccessTools.Method(typeof(Task), nameof(Task.Delay), new[] { typeof(int) })!;
        FieldInfo self = AccessTools.Field(original.DeclaringType, "<>4__this")
            ?? throw new MissingFieldException("ActionExecutor.WaitForUnpause <>4__this");
        MethodInfo helper = PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(UnpauseSignal));

        int hits = 0;
        for (int i = 0; i < code.Count; i++)
        {
            CodeInstruction ci = code[i];
            if ((ci.opcode == OpCodes.Call || ci.opcode == OpCodes.Callvirt) && ci.operand is MethodInfo m && m == taskDelay)
            {
                // Stack before Task.Delay(int): [50]. Replace with UnpauseSignal(int, ActionExecutor).
                code.Insert(i, new CodeInstruction(OpCodes.Ldarg_0));
                code.Insert(i + 1, new CodeInstruction(OpCodes.Ldfld, self));
                ci.opcode = OpCodes.Call;
                ci.operand = helper;
                hits++;
                i += 2;
            }
        }
        if (hits != 1)
            throw new InvalidOperationException($"fidelity-executor-unpause-signal: expected 1 Task.Delay(int), found {hits}.");
        return code;
    }

    public static Task UnpauseSignal(int _, ActionExecutor executor)
    {
        UnpauseBox box = _unpause.GetOrCreateValue(executor);
        box.Tcs ??= new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        return box.Tcs.Task;
    }

    public static void UnpausePostfix(ActionExecutor __instance)
    {
        if (_unpause.TryGetValue(__instance, out UnpauseBox? box) && box.Tcs != null)
        {
            TaskCompletionSource tcs = box.Tcs;
            box.Tcs = null;
            tcs.TrySetResult();
        }
    }

    private static IEnumerable<CodeInstruction> ReplaceCalls(
        IEnumerable<CodeInstruction> instructions,
        MethodInfo from,
        MethodInfo to,
        int expectedHits,
        string patchId)
    {
        var list = new List<CodeInstruction>(instructions);
        int hits = 0;
        foreach (CodeInstruction ci in list)
        {
            if ((ci.opcode == OpCodes.Call || ci.opcode == OpCodes.Callvirt) && ci.operand is MethodInfo m && m == from)
            {
                ci.opcode = OpCodes.Call;
                ci.operand = to;
                hits++;
            }
        }
        if (hits != expectedHits)
            throw new InvalidOperationException($"Patch '{patchId}': expected {expectedHits} call(s) to {from.DeclaringType?.Name}.{from.Name}, found {hits}.");
        return list;
    }
}
