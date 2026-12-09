import Sts2Sim.NativeRewardsFixture

private def parseUInt64 (s : String) : Except String UInt64 :=
  match s.toNat? with
  | some n => if n < 2 ^ 64 then .ok (UInt64.ofNat n) else .error s!"u64 out of range: {s}"
  | none => .error s!"invalid u64: {s}"

private def parseNat (s : String) : Except String Nat :=
  match s.toNat? with
  | some n => .ok n
  | none => .error s!"invalid nat: {s}"

private def evalLine (line : String) : Except String String := do
  let fields := line.trimAscii.toString.splitOn "\t"
  let "NATIVE_REWARD" :: kind :: rest := fields | throw s!"expected NATIVE_REWARD line: {line}"
  match kind, rest with
  | "nativeRewards", [seed, schedule] =>
      Sts2Sim.NativeRewardsFixture.vector (← parseUInt64 seed) schedule false
  | "nativeRewards", [seed, schedule, flag] =>
      Sts2Sim.NativeRewardsFixture.vector (← parseUInt64 seed) schedule (flag == "thin")
  | "nativePotionEdges", [samples] =>
      Sts2Sim.NativeRewardsFixture.potionEdges samples
  | "nativeRewardUpgrade", [act, bits] =>
      let act ← parseNat act
      let bits ← parseNat bits
      pure (Sts2Sim.NativeRewardsFixture.upgrade act bits.toUInt32)
  | "silentPool", [mask] =>
      Sts2Sim.NativeRewardsFixture.silentPoolVector (← parseNat mask)
  | "silentNativeRewards", [seed, mask, schedule] =>
      Sts2Sim.NativeRewardsFixture.silentVector (← parseUInt64 seed) (← parseNat mask) schedule
  | _, _ => throw s!"invalid NATIVE_REWARD vector: {line}"

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected path to reward vectors")
  for line in ← IO.FS.lines path do
    if line.isEmpty then continue
    match evalLine line with
    | .ok out => IO.println out
    | .error reason => throw (IO.userError reason)
