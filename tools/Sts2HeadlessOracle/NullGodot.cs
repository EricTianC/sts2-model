// Adapted from YuuLuo/spirenet (MIT License, see LICENSE.upstream-spirenet).
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;
using HarmonyLib;

namespace Sts2HeadlessOracle;

/// <summary>
/// Replaces GodotSharp's unmanaged engine callback table (Godot.NativeInterop.NativeFuncs.UnmanagedCallbacks)
/// with counting no-op x64 thunks, so the real GodotSharp.dll from the game install loads headlessly
/// without maintaining hand-written Godot stub classes.
/// </summary>
internal static unsafe class NullGodot
{
    private static long* _counters;
    private static string[] _names = Array.Empty<string>();
    private static bool _installed;

    internal static int EntryCount => _names.Length;

    internal static void Install()
    {
        if (_installed) return;
        if (RuntimeInformation.ProcessArchitecture != Architecture.X64)
            throw new PlatformNotSupportedException("NullGodot thunks require x64.");

        bool sysV = OperatingSystem.IsLinux();
        if (!sysV && !OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("NullGodot thunks support Linux x64 (System V) and Windows x64.");

        Type nativeFuncs = typeof(Godot.GodotObject).Assembly.GetType("Godot.NativeInterop.NativeFuncs", throwOnError: true)!;
        Type table = nativeFuncs.GetNestedType("UnmanagedCallbacks", BindingFlags.NonPublic | BindingFlags.Public)
            ?? throw new MissingMemberException("NativeFuncs.UnmanagedCallbacks");
        FieldInfo[] fields = table.GetFields(BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
        int tableSize = Marshal.SizeOf(table);
        if (tableSize != fields.Length * IntPtr.Size)
            throw new InvalidOperationException($"Unexpected UnmanagedCallbacks layout: {fields.Length} fields, {tableSize} bytes.");

        Array.Sort(fields, (a, b) => Marshal.OffsetOf(table, a.Name).ToInt64().CompareTo(Marshal.OffsetOf(table, b.Name).ToInt64()));

        int n = fields.Length;
        _names = new string[n];
        _counters = (long*)NativeMemory.AllocZeroed((nuint)n, sizeof(long));

        if (sysV)
        {
            InstallSysV(nativeFuncs, fields, tableSize);
            return;
        }

        const int thunkSlot = 96;
        byte* code = (byte*)VirtualAlloc(IntPtr.Zero, (nuint)(n * thunkSlot), 0x3000, 0x04);
        if (code == null) throw new OutOfMemoryException("VirtualAlloc for NullGodot thunks failed.");
        nint* ptrs = (nint*)NativeMemory.AllocZeroed((nuint)n, (nuint)IntPtr.Size);

        for (int i = 0; i < n; i++)
        {
            _names[i] = fields[i].Name;
            int hidden = HiddenReturnSizeWin64(fields[i].FieldType);
            byte* p = code + i * thunkSlot;
            ptrs[i] = (nint)p;
            // mov rax, &counter[i] ; lock inc qword ptr [rax]
            *p++ = 0x48; *p++ = 0xB8; *(long**)p = _counters + i; p += 8;
            *p++ = 0xF0; *p++ = 0x48; *p++ = 0xFF; *p++ = 0x00;
            // xor eax, eax ; xorps xmm0, xmm0
            *p++ = 0x31; *p++ = 0xC0;
            *p++ = 0x0F; *p++ = 0x57; *p++ = 0xC0;
            if (hidden > 0)
            {
                int off = 0;
                for (; off + 8 <= hidden; off += 8)
                {
                    *p++ = 0x48; *p++ = 0x89; *p++ = 0x41; *p++ = (byte)off;
                }
                for (; off < hidden; off++)
                {
                    *p++ = 0xC6; *p++ = 0x41; *p++ = (byte)off; *p++ = 0x00;
                }
                *p++ = 0x48; *p++ = 0x89; *p++ = 0xC8;
            }
            *p++ = 0xC3;
            if (p - (code + i * thunkSlot) > thunkSlot)
                throw new InvalidOperationException($"NullGodot thunk overflow for {fields[i].Name}");
        }

        if (!VirtualProtect((IntPtr)code, (nuint)(n * thunkSlot), 0x20, out _))
            throw new InvalidOperationException("VirtualProtect for NullGodot thunks failed.");

        InvokeInitialize(nativeFuncs, ptrs, tableSize, n);
    }

    private static void InvokeInitialize(Type nativeFuncs, nint* ptrs, int tableSize, int n)
    {
        MethodInfo init = nativeFuncs.GetMethod("Initialize", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic)
            ?? throw new MissingMethodException("NativeFuncs.Initialize");
        init.Invoke(null, new object[] { (nint)ptrs, tableSize });
        _installed = true;
        PatchLedger.Note(
            "null-godot-table",
            "Godot.NativeInterop.NativeFuncs::Initialize",
            "native-thunk-table",
            PatchCategory.Plumbing,
            $"Initialized {n} counting no-op native thunks in real GodotSharp.dll.");
    }

    private static int HiddenReturnSizeWin64(Type functionPointerType)
    {
        Type ret = functionPointerType.GetFunctionPointerReturnType();
        if (ret == typeof(void) || ret.IsPointer || ret.IsFunctionPointer || ret.IsPrimitive || ret.IsEnum || ret == typeof(IntPtr) || ret == typeof(UIntPtr))
            return 0;
        int size = Marshal.SizeOf(ret);
        return size is 1 or 2 or 4 or 8 ? 0 : size;
    }

    private const int PROT_READ = 0x1, PROT_WRITE = 0x2, PROT_EXEC = 0x4, MAP_PRIVATE = 0x02, MAP_ANONYMOUS = 0x20;

    private static void InstallSysV(Type nativeFuncs, FieldInfo[] fields, int tableSize)
    {
        int n = fields.Length;
        var hiddenSize = new Dictionary<Type, int>();
        foreach (FieldInfo f in fields)
        {
            Type? ret = StructReturnType(f.FieldType);
            if (ret != null && !hiddenSize.ContainsKey(ret))
                hiddenSize[ret] = ProbeMemoryClass(ret) ? Marshal.SizeOf(ret) : 0;
        }

        const int thunkSlot = 128;
        nuint codeSize = (nuint)(n * thunkSlot);
        byte* code = MapReadWrite(codeSize);
        nint* ptrs = (nint*)NativeMemory.AllocZeroed((nuint)n, (nuint)IntPtr.Size);

        for (int i = 0; i < n; i++)
        {
            _names[i] = fields[i].Name;
            Type? ret = StructReturnType(fields[i].FieldType);
            int hidden = ret == null ? 0 : hiddenSize[ret];
            if (hidden >= 128)
                throw new InvalidOperationException($"NullGodot SysV thunk: MEMORY return of {hidden}B for {fields[i].Name} exceeds disp8.");

            byte* p = code + i * thunkSlot;
            ptrs[i] = (nint)p;
            // mov rax, &counter[i] ; lock inc qword ptr [rax]
            *p++ = 0x48; *p++ = 0xB8; *(long**)p = _counters + i; p += 8;
            *p++ = 0xF0; *p++ = 0x48; *p++ = 0xFF; *p++ = 0x00;
            // xor eax, eax ; xor edx, edx ; xorps xmm0, xmm0 ; xorps xmm1, xmm1
            *p++ = 0x31; *p++ = 0xC0;
            *p++ = 0x31; *p++ = 0xD2;
            *p++ = 0x0F; *p++ = 0x57; *p++ = 0xC0;
            *p++ = 0x0F; *p++ = 0x57; *p++ = 0xC9;
            if (hidden > 0)
            {
                int off = 0;
                for (; off + 8 <= hidden; off += 8)
                {
                    *p++ = 0x48; *p++ = 0x89; *p++ = 0x47; *p++ = (byte)off;
                }
                for (; off < hidden; off++)
                {
                    *p++ = 0xC6; *p++ = 0x47; *p++ = (byte)off; *p++ = 0x00;
                }
                *p++ = 0x48; *p++ = 0x89; *p++ = 0xF8;
            }
            *p++ = 0xC3;
            if (p - (code + i * thunkSlot) > thunkSlot)
                throw new InvalidOperationException($"NullGodot thunk overflow for {fields[i].Name}");
        }

        ProtectReadExec(code, codeSize);
        InvokeInitialize(nativeFuncs, ptrs, tableSize, n);
    }

    private static Type? StructReturnType(Type functionPointerType)
    {
        if (!functionPointerType.IsFunctionPointer)
            throw new InvalidOperationException("UnmanagedCallbacks field is not a function pointer: " + functionPointerType);
        Type ret = functionPointerType.GetFunctionPointerReturnType();
        if (ret == typeof(void) || ret.IsPointer || ret.IsFunctionPointer || ret.IsPrimitive || ret.IsEnum || ret == typeof(IntPtr) || ret == typeof(UIntPtr))
            return null;
        if (!ret.IsValueType)
            throw new InvalidOperationException("UnmanagedCallbacks entry returns non-value type: " + ret);
        return ret;
    }

    private delegate void ProbeCall(nint fn, nint arg, nint dst);

    private static readonly ulong[][] ProbeSentinels =
    {
        new ulong[] { 0x93D1E8476AF2B05CUL, 0x2C8B7F15D9E3460AUL, 0xE64A0D9C37B18F25UL, 0x3B },
        new ulong[] { 0x0E9C35D8F1A7426BUL, 0xB3276E0F4C9AD851UL, 0x48D5B1C27E06F39AUL, 0xC6 },
    };

    private static byte Marker(ulong seed, int off) => (byte)((int)seed + 29 * off + 1);

    private static bool ProbeMemoryClass(Type t)
    {
        int size = Marshal.SizeOf(t);
        if (size >= 128)
            throw new InvalidOperationException($"NullGodot probe: {t.FullName} size {size} exceeds disp8.");

        var dm = new DynamicMethod(
            "NullGodotProbe_" + t.Name,
            typeof(void),
            new[] { typeof(nint), typeof(nint), typeof(nint) },
            typeof(NullGodot).Module,
            skipVisibility: true);
        ILGenerator il = dm.GetILGenerator();
        il.Emit(OpCodes.Ldarg_2);
        il.Emit(OpCodes.Ldarg_1);
        il.Emit(OpCodes.Ldarg_0);
        il.EmitCalli(OpCodes.Calli, CallingConvention.Cdecl, t, new[] { typeof(nint) });
        il.Emit(OpCodes.Stobj, t);
        il.Emit(OpCodes.Ret);
        var call = (ProbeCall)dm.CreateDelegate(typeof(ProbeCall));

        bool? memory = null;
        foreach (ulong[] s in ProbeSentinels)
        {
            nuint len = 4096;
            byte* thunk = MapReadWrite(len);
            byte* p = thunk;
            *p++ = 0x48; *p++ = 0x89; *p++ = 0xF8;
            for (int k = 0; k < size; k++)
            {
                *p++ = 0xC6; *p++ = 0x47; *p++ = (byte)k; *p++ = Marker(s[3], k);
            }
            *p++ = 0x48; *p++ = 0xBA; *(ulong*)p = s[0]; p += 8;
            *p++ = 0x49; *p++ = 0xBB; *(ulong*)p = s[1]; p += 8;
            *p++ = 0x66; *p++ = 0x49; *p++ = 0x0F; *p++ = 0x6E; *p++ = 0xC3;
            *p++ = 0x49; *p++ = 0xBB; *(ulong*)p = s[2]; p += 8;
            *p++ = 0x66; *p++ = 0x49; *p++ = 0x0F; *p++ = 0x6E; *p++ = 0xCB;
            *p++ = 0xC3;
            ProtectReadExec(thunk, len);

            byte[] scratch = new byte[128];
            byte[] result = new byte[size];
            Array.Fill(scratch, (byte)0xA5);
            Array.Fill(result, (byte)0x5A);
            fixed (byte* scr = scratch)
            fixed (byte* dst = result)
            {
                call((nint)thunk, (nint)scr, (nint)dst);
                bool mem = ClassifyProbeResult(t, result, scratch, (ulong)scr, s);
                if (memory != null && memory.Value != mem)
                    throw new InvalidOperationException($"NullGodot probe: inconsistent classification for {t.FullName}.");
                memory = mem;
            }
            if (munmap((IntPtr)thunk, len) != 0)
                throw new InvalidOperationException("munmap failed, errno " + Marshal.GetLastPInvokeError());
        }
        return memory!.Value;
    }

    private static bool ClassifyProbeResult(Type t, byte[] result, byte[] scratch, ulong scratchAddress, ulong[] s)
    {
        int size = result.Length;
        bool resultIsMarker = true, scratchIsMarker = true, scratchUntouched = true;
        for (int k = 0; k < size; k++)
        {
            resultIsMarker &= result[k] == Marker(s[3], k);
            scratchIsMarker &= scratch[k] == Marker(s[3], k);
        }
        for (int k = 0; k < scratch.Length; k++)
            scratchUntouched &= scratch[k] == 0xA5;

        int nextInt = 0, nextSse = 0;
        bool decodes = true;
        ulong[] intRegs = { scratchAddress, s[0] };
        ulong[] sseRegs = { s[1], s[2] };
        for (int off = 0; off < size; off += 8)
        {
            int len = Math.Min(8, size - off);
            bool isInt = nextInt < 2 && PrefixEquals(result, off, len, intRegs[nextInt]);
            bool isSse = nextSse < 2 && PrefixEquals(result, off, len, sseRegs[nextSse]);
            if (isInt == isSse)
            {
                decodes = false;
                break;
            }
            if (isInt) nextInt++; else nextSse++;
        }
        bool registers = decodes && scratchIsMarker;
        bool memoryClass = resultIsMarker && scratchUntouched;
        if (registers == memoryClass)
            throw new InvalidOperationException($"NullGodot probe: ambiguous ABI classification for {t.FullName} ({size}B).");
        return memoryClass;
    }

    private static bool PrefixEquals(byte[] buf, int off, int len, ulong value)
    {
        for (int i = 0; i < len; i++)
            if (buf[off + i] != (byte)(value >> (8 * i))) return false;
        return true;
    }

    private static byte* MapReadWrite(nuint len)
    {
        IntPtr m = mmap(IntPtr.Zero, len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (m == new IntPtr(-1))
            throw new OutOfMemoryException("mmap failed, errno " + Marshal.GetLastPInvokeError());
        return (byte*)m;
    }

    private static void ProtectReadExec(byte* code, nuint len)
    {
        if (mprotect((IntPtr)code, len, PROT_READ | PROT_EXEC) != 0)
            throw new InvalidOperationException("mprotect failed, errno " + Marshal.GetLastPInvokeError());
    }

    internal static long[] SnapshotCounters()
    {
        long[] r = new long[_names.Length];
        for (int i = 0; i < r.Length; i++) r[i] = Volatile.Read(ref _counters[i]);
        return r;
    }

    internal static JsonObject Delta(long[]? since)
    {
        var d = new JsonObject();
        for (int i = 0; i < _names.Length; i++)
        {
            long v = Volatile.Read(ref _counters[i]) - (since == null ? 0 : since[i]);
            if (v != 0) d[_names[i]] = v;
        }
        return d;
    }

    [DllImport("libc.so.6", SetLastError = true)]
    private static extern IntPtr mmap(IntPtr addr, nuint length, int prot, int flags, int fd, nint offset);

    [DllImport("libc.so.6", SetLastError = true)]
    private static extern int mprotect(IntPtr addr, nuint len, int prot);

    [DllImport("libc.so.6", SetLastError = true)]
    private static extern int munmap(IntPtr addr, nuint length);

    [DllImport("kernel32", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr lpAddress, nuint dwSize, uint flAllocationType, uint flProtect);

    [DllImport("kernel32", SetLastError = true)]
    private static extern bool VirtualProtect(IntPtr lpAddress, nuint dwSize, uint flNewProtect, out uint lpflOldProtect);
}

internal static class GodotApiStubs
{
    internal static long DeferredCalls;
    internal static long DeferredCallsDropped;

    internal static void Install()
    {
        PatchLedger.Prefix("godot-os-cmdline-args",
            AccessTools.Method(typeof(Godot.OS), nameof(Godot.OS.GetCmdlineArgs)),
            PatchLedger.M(typeof(GodotApiStubs), nameof(EmptyStringArray)),
            PatchCategory.Plumbing,
            "Godot.OS.GetCmdlineArgs returns empty array headlessly.");

        PatchLedger.Prefix("godot-os-has-feature",
            AccessTools.Method(typeof(Godot.OS), nameof(Godot.OS.HasFeature)),
            PatchLedger.M(typeof(GodotApiStubs), nameof(False)),
            PatchCategory.Plumbing,
            "Godot.OS.HasFeature returns false headlessly.");

        PatchLedger.Prefix("godot-time-ticks-msec",
            AccessTools.Method(typeof(Godot.Time), nameof(Godot.Time.GetTicksMsec)),
            PatchLedger.M(typeof(GodotApiStubs), nameof(TicksMsec)),
            PatchCategory.Plumbing,
            "Godot.Time.GetTicksMsec returns deterministic virtual clock 0 headlessly.");

        MethodInfo? load = typeof(Godot.ResourceLoader)
            .GetMethods(BindingFlags.Static | BindingFlags.Public)
            .FirstOrDefault(m =>
                m.Name == "Load" && !m.IsGenericMethodDefinition && m.ReturnType == typeof(Godot.Resource)
                && m.GetParameters() is { Length: 3 } ps
                && ps[0].ParameterType == typeof(string)
                && ps[1].ParameterType == typeof(string)
                && ps[2].ParameterType == typeof(Godot.ResourceLoader.CacheMode));
        PatchLedger.Prefix("godot-resource-loader-load", load,
            PatchLedger.M(typeof(GodotApiStubs), nameof(NullResource)),
            PatchCategory.Plumbing,
            "Godot.ResourceLoader.Load returns null headlessly.");

        PatchLedger.Prefix("godot-resource-loader-exists",
            AccessTools.Method(typeof(Godot.ResourceLoader), nameof(Godot.ResourceLoader.Exists), new[] { typeof(string), typeof(string) }),
            PatchLedger.M(typeof(GodotApiStubs), nameof(False)),
            PatchCategory.Plumbing,
            "Godot.ResourceLoader.Exists returns false headlessly.");

        PatchLedger.Prefix("godot-file-access-file-exists",
            AccessTools.Method(typeof(Godot.FileAccess), nameof(Godot.FileAccess.FileExists), new[] { typeof(string) }),
            PatchLedger.M(typeof(GodotApiStubs), nameof(False)),
            PatchCategory.Plumbing,
            "Godot.FileAccess.FileExists returns false headlessly.");

        PatchLedger.Prefix("godot-project-settings-globalize-path",
            AccessTools.Method(typeof(Godot.ProjectSettings), nameof(Godot.ProjectSettings.GlobalizePath), new[] { typeof(string) }),
            PatchLedger.M(typeof(GodotApiStubs), nameof(PassThroughString)),
            PatchCategory.Plumbing,
            "Godot.ProjectSettings.GlobalizePath returns path as-is headlessly (v0.115.0 ModHelper.RecordLogPath).");

        PatchLedger.Prefix("godot-project-settings-get-setting",
            AccessTools.Method(typeof(Godot.ProjectSettings), nameof(Godot.ProjectSettings.GetSetting), new[] { typeof(string), typeof(Godot.Variant) }),
            PatchLedger.M(typeof(GodotApiStubs), nameof(DefaultVariant)),
            PatchCategory.Plumbing,
            "Godot.ProjectSettings.GetSetting returns default value headlessly.");

        PatchLedger.Prefix("godot-callable-call-deferred",
            AccessTools.Method(typeof(Godot.Callable), nameof(Godot.Callable.CallDeferred)),
            PatchLedger.M(typeof(GodotApiStubs), nameof(CallDeferredPrefix)),
            PatchCategory.Scheduling,
            "Godot.Callable.CallDeferred posts parameterless Action or Func<T> delegates to single-threaded FIFO pump.");
    }

    public static bool EmptyStringArray(ref string[] __result) { __result = Array.Empty<string>(); return false; }
    public static bool False(ref bool __result) { __result = false; return false; }
    public static bool TicksMsec(ref ulong __result) { __result = 0UL; return false; }
    public static bool NullResource(ref Godot.Resource? __result) { __result = null; return false; }
    public static bool PassThroughString(string path, ref string __result) { __result = path; return false; }
    public static bool DefaultVariant(Godot.Variant defaultValue, ref Godot.Variant __result) { __result = defaultValue; return false; }

    public static bool CallDeferredPrefix(ref Godot.Callable __instance)
    {
        if (__instance.Delegate is Action action)
        {
            Interlocked.Increment(ref DeferredCalls);
            HeadlessBootstrap.SyncCtx.Post(static a => ((Action)a!)(), action);
        }
        else if (__instance.Delegate is Delegate func && func.Method.GetParameters().Length == 0)
        {
            Interlocked.Increment(ref DeferredCalls);
            HeadlessBootstrap.SyncCtx.Post(static d => ((Delegate)d!).DynamicInvoke(), func);
        }
        else
        {
            Interlocked.Increment(ref DeferredCallsDropped);
        }
        return false;
    }
}
