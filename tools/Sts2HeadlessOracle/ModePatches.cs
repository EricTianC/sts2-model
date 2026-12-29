using HarmonyLib;
using MegaCrit.Sts2.Core.Daily;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves.Runs;

namespace Sts2HeadlessOracle;

internal static class ModePatches
{
    internal static void Install()
    {
        // Keep DailyTime on the actual run (including saves and history). OnEnded
        // computes the native score before this outbound-only call.
        PatchLedger.Prefix("daily-score-upload-disabled",
            AccessTools.DeclaredMethod(typeof(DailyRunUtility), nameof(DailyRunUtility.UploadScore),
                [typeof(DateTimeOffset), typeof(int), typeof(List<SerializablePlayer>)]),
            PatchLedger.M(typeof(FidelityAndSchedulingPatches), nameof(FidelityAndSchedulingPatches.CompletedTaskPrefix)),
            PatchCategory.Plumbing, "Disable Daily leaderboard lookup and score upload in the offline oracle.");

        // GetRandomList and TryGetRoomTypeForTutorial have separate gates. This
        // one restores the Standard-only discovery order in GenerateRooms.
        GatePatch.ForceGetter("fidelity-room-discovery-order",
            AccessTools.DeclaredMethod(typeof(RunManager), nameof(RunManager.ShouldApplyTutorialModifications)),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Apply the native encounter discovery order to non-custom Standard profiles.");
        GatePatch.ForceGetter("fidelity-merchant-room-before-exit",
            AccessTools.DeclaredMethod(typeof(MerchantRoom), nameof(MerchantRoom.BeforeExit)),
            GatePatch.TestModeIsOn, false, 1, PatchCategory.Fidelity,
            "Notify the merchant synchronizer and await pending purchases before room exit.", async: true);
    }
}
