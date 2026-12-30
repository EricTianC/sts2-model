using System.Buffers;
using System.Buffers.Binary;
using System.Text;
using System.Text.Json.Nodes;
using Sts2StateRecorder;

namespace Sts2StateRecorderMod.Tests;

internal static partial class Program
{
    private static int _passed;
    private const int StatefulEvents = 200;
    private const int AuditEvents = 400;

    private static void Check(bool condition, string message)
    {
        if (!condition)
            throw new Exception("FAIL: " + message);
        _passed++;
    }

    private static void Equal<T>(T actual, T expected, string message)
    {
        if (!EqualityComparer<T>.Default.Equals(actual, expected))
            throw new Exception($"FAIL: {message}: expected {expected}, got {actual}");
        _passed++;
    }

    private static readonly Lazy<string> StaticBlob = new(() =>
    {
        uint state = 0x9E3779B9u;
        StringBuilder sb = new(65536);
        for (int i = 0; i < 65536; i++)
        {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            int value = 35 + (int)(state % 90);
            if (value >= 92) value++;
            sb.Append((char)value);
        }
        return sb.ToString();
    });

    private static byte[] StatefulLine(int index, ulong seq)
    {
        StringBuilder sb = new(24000);
        sb.Append("{\"schema\":\"sts2_ideal.recorder.v2\",\"session_id\":\"TEST\",\"seq\":")
            .Append(seq).Append(",\"combat_index\":1,\"event_kind\":\"combat_history_entry\",\"payload\":{\"step\":")
            .Append(index).Append("},\"state_snapshot\":{\"is_run_in_progress\":true,\"run_state\":{\"run_state_mode\":\"full\",")
            .Append("\"current_act_index\":0,\"act_floor\":1,\"total_floor\":1,\"players\":[{\"net_id\":\"1\",\"gold\":")
            .Append(99 + index).Append(",\"master_deck\":[],\"relics\":[]}]},\"combat_state\":{\"round_number\":")
            .Append(index / 5 + 1).Append(",\"current_side\":\"Player\",\"creatures\":[");
        for (int k = 0; k < 160; k++)
        {
            if (k > 0) sb.Append(',');
            sb.Append("{\"combat_id\":").Append(k).Append(",\"model_id\":\"MONSTER.TEST\",\"side\":\"Enemy\",\"current_hp\":")
                .Append(50 - (index + k) % 7).Append(",\"max_hp\":50,\"block\":0,\"powers\":[]}");
        }
        sb.Append("],\"piles\":{\"Hand\":[],\"Draw\":[],\"Discard\":[");
        for (int k = 0; k < 64; k++)
        {
            if (k > 0) sb.Append(',');
            sb.Append("{\"model_id\":\"CARD.STRIKE_SILENT\",\"combat_card_index\":").Append(1000 + k)
                .Append(",\"current_upgrade_level\":0}");
        }
        sb.Append("]}},\"blob\":\"").Append(StaticBlob.Value).Append("\"}}\n");
        return Encoding.UTF8.GetBytes(sb.ToString());
    }

    private static byte[] AuditLine(ulong seq)
    {
        return Encoding.UTF8.GetBytes(
            "{\"schema\":\"sts2_ideal.recorder.v2\",\"seq\":" + seq +
            ",\"combat_index\":1,\"event_kind\":\"rng_consumed\"}\n");
    }

    private static int CountDeltaFrames(string path)
    {
        using FileStream stream = File.OpenRead(path);
        byte[] magic = new byte[DeltaRecordingWriter.FileMagic.Length];
        stream.ReadExactly(magic);
        if (!magic.AsSpan().SequenceEqual(DeltaRecordingWriter.FileMagic))
            throw new Exception("invalid fixture magic");
        byte[] header = new byte[34];
        int deltas = 0;
        while (stream.Position < stream.Length)
        {
            stream.ReadExactly(header);
            ushort flags = BinaryPrimitives.ReadUInt16BigEndian(header.AsSpan(4, 2));
            int kindLength = BinaryPrimitives.ReadUInt16BigEndian(header.AsSpan(24, 2));
            int payloadLength = checked((int)BinaryPrimitives.ReadUInt32BigEndian(header.AsSpan(26, 4)));
            if ((flags & 4) != 0) deltas++;
            stream.Seek(kindLength + payloadLength, SeekOrigin.Current);
        }
        return deltas;
    }

    private static void Append(DeltaRecordingWriter writer, Stream output, ref ArrayBufferWriter<byte> line,
        byte[] bytes, ulong seq, int combatIndex, string eventKind, bool hasSnapshot)
    {
        line.ResetWrittenCount();
        line.Write(bytes);
        writer.Write(output, ref line, seq, combatIndex, eventKind, hasSnapshot);
    }

    private static void WriteBaseline(string path)
    {
        using FileStream output = File.Create(path);
        DeltaRecordingWriter writer = new();
        ArrayBufferWriter<byte> line = new(65536);
        for (int i = 0; i < StatefulEvents; i++)
        {
            ulong seq = (ulong)i + 1;
            Append(writer, output, ref line, StatefulLine(i, seq), seq, 1, "combat_history_entry", true);
        }
    }

    private static void WriteAudit(string path, List<byte[]>? expected)
    {
        using FileStream output = File.Create(path);
        DeltaRecordingWriter writer = new();
        ArrayBufferWriter<byte> line = new(65536);
        ulong seq = 0;
        for (int i = 0; i < StatefulEvents; i++)
        {
            seq++;
            byte[] stateful = StatefulLine(i, seq);
            expected?.Add(stateful);
            Append(writer, output, ref line, stateful, seq, 1, "combat_history_entry", true);
            for (int r = 0; r < AuditEvents / StatefulEvents; r++)
            {
                seq++;
                byte[] audit = AuditLine(seq);
                expected?.Add(audit);
                Append(writer, output, ref line, audit, seq, 1, "rng_consumed", false);
            }
        }
        Equal(writer.LastStatefulSeq, (ulong)(StatefulEvents - 1) * 3 + 1, "audit events must not replace stateful base seq");
    }

    private static void EmitFixture(string directory)
    {
        Directory.CreateDirectory(directory);
        WriteBaseline(Path.Combine(directory, "baseline.sts2rec"));
        List<byte[]> expected = new();
        WriteAudit(Path.Combine(directory, "fixture.sts2rec"), expected);
        using FileStream ndjson = File.Create(Path.Combine(directory, "fixture.ndjson"));
        foreach (byte[] line in expected)
            ndjson.Write(line);
    }

    private static void RunTests()
    {
        DesktopDecisionTests();

        // CRC-32 IEEE reference vector.
        Equal(Crc32.Compute(Encoding.ASCII.GetBytes("123456789"), ReadOnlySpan<byte>.Empty, ReadOnlySpan<byte>.Empty),
            0xCBF43926u, "CRC-32 IEEE");

        byte[] kind = Encoding.UTF8.GetBytes("combat_setup");
        byte[] payload = Encoding.UTF8.GetBytes("payload");
        byte[] frame = DeltaRecordingWriter.EncodeFrame(2 | (1 << 4), 7, 42, 0, kind, payload);
        Equal(Encoding.ASCII.GetString(frame, 0, 4), "FRM2", "frame magic");
        Equal(BinaryPrimitives.ReadUInt16BigEndian(frame.AsSpan(4, 2)), (ushort)(2 | (1 << 4)), "frame flags");
        Equal(BinaryPrimitives.ReadUInt16BigEndian(frame.AsSpan(6, 2)), (ushort)7, "frame combat index");
        Equal(BinaryPrimitives.ReadUInt64BigEndian(frame.AsSpan(8, 8)), 42UL, "frame seq");
        Equal(BinaryPrimitives.ReadUInt16BigEndian(frame.AsSpan(24, 2)), (ushort)kind.Length, "kind length");
        Equal(BinaryPrimitives.ReadUInt32BigEndian(frame.AsSpan(26, 4)), (uint)payload.Length, "payload length");
        uint storedCrc = BinaryPrimitives.ReadUInt32BigEndian(frame.AsSpan(30, 4));
        Equal(storedCrc, Crc32.Compute(frame.AsSpan(0, 30), kind, payload), "frame CRC");

        using (MemoryStream invalid = new())
        {
            DeltaRecordingWriter writer = new();
            ArrayBufferWriter<byte> line = new(65536);
            line.Write(Encoding.UTF8.GetBytes("no-newline"));
            bool threw = false;
            try
            {
                writer.Write(invalid, ref line, 1, 0, "x", false);
            }
            catch (ArgumentException)
            {
                threw = true;
            }
            Check(threw, "writer must reject lines without LF");
        }

        string temp = Path.Combine(Path.GetTempPath(), "sts2rec-csharp-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temp);
        try
        {
            string baseline = Path.Combine(temp, "baseline.sts2rec");
            string audit = Path.Combine(temp, "audit.sts2rec");
            WriteBaseline(baseline);
            WriteAudit(audit, null);
            long baselineSize = new FileInfo(baseline).Length;
            long auditSize = new FileInfo(audit).Length;
            Check(auditSize <= baselineSize * 1.5,
                $"RNG audit growth must stay <= 1.5x baseline (baseline={baselineSize}, audit={auditSize})");
            Check(CountDeltaFrames(audit) > 0, "fixture must exercise delta frames");
            byte[] magic = new byte[DeltaRecordingWriter.FileMagic.Length];
            using (FileStream stream = File.OpenRead(audit))
                stream.ReadExactly(magic);
            Check(magic.AsSpan().SequenceEqual(DeltaRecordingWriter.FileMagic), "recording magic");

            JsonObject health = SchemaHealth.Probe(null);
            Equal(health["ok"]?.GetValue<bool>(), false, "missing game contract must be unhealthy");
            Check(health["missing_types"] is JsonArray missing && missing.Count > 0, "missing types reported");
            SchemaHealth.RecordFailedHook("test.missing_hook");
            JsonObject healthAfter = SchemaHealth.Probe(null);
            Check(healthAfter["failed_hooks"] is JsonArray failed && failed.ToJsonString().Contains("test.missing_hook"),
                "failed hooks reported");

            JsonObject metadata = RecordingVersions.ForSession().AsObject();
            Equal(metadata["recorder_version"]?.GetValue<string>(), "2.0.0", "recorder metadata version");
            Check(metadata["schema_health"] is JsonObject, "version metadata has schema_health");

            string? oldOut = Environment.GetEnvironmentVariable("STS2_RECORDER_OUTPUT_DIR");
            try
            {
                string outDir = Path.Combine(temp, "session");
                Environment.SetEnvironmentVariable("STS2_RECORDER_OUTPUT_DIR", outDir);
                using RecorderSession session = new();
                session.StartNewRunFile(null);
                Check(session.CurrentFilePath != null && session.CurrentFilePath.EndsWith(".sts2rec", StringComparison.Ordinal),
                    "v2 session uses .sts2rec");
                session.RecordEvent("run_started", new JsonObject { ["players"] = new JsonArray() },
                    includeFullState: true, drainHistoryFirst: false);
                session.RecordEvent("rng_consumed", new JsonObject { ["scope"] = "run" },
                    includeFullState: false, drainHistoryFirst: false);
                string? recorded = session.CurrentFilePath;
                Check(recorded != null && File.Exists(recorded), "v2 session file created");
                if (recorded != null)
                {
                    byte[] sessionMagic = new byte[DeltaRecordingWriter.FileMagic.Length];
                    using (FileStream stream = File.OpenRead(recorded))
                        stream.ReadExactly(sessionMagic);
                    Check(sessionMagic.AsSpan().SequenceEqual(DeltaRecordingWriter.FileMagic), "session writes STS2REC2");
                }

                // Starting a second run on the same RecorderSession must reset DeltaRecordingWriter state.
                session.StartNewRunFile(null);
                string? secondRecorded = session.CurrentFilePath;
                Check(secondRecorded != null && secondRecorded != recorded && File.Exists(secondRecorded),
                    "second run creates distinct .sts2rec file");
                session.RecordEvent("run_started", new JsonObject { ["players"] = new JsonArray() },
                    includeFullState: true, drainHistoryFirst: false);
                session.Dispose();
                if (secondRecorded != null)
                {
                    byte[] raw2 = File.ReadAllBytes(secondRecorded);
                    Check(raw2.Length >= DeltaRecordingWriter.FileMagic.Length + 34, "second run has magic and frame");
                    Check(raw2.AsSpan(0, DeltaRecordingWriter.FileMagic.Length).SequenceEqual(DeltaRecordingWriter.FileMagic),
                        "second run starts with STS2REC2 magic");
                    int hdr = DeltaRecordingWriter.FileMagic.Length;
                    Equal(Encoding.ASCII.GetString(raw2, hdr, 4), "FRM2", "second run first frame magic");
                    Equal(BinaryPrimitives.ReadUInt64BigEndian(raw2.AsSpan(hdr + 8, 8)), 1UL, "second run seq resets to 1");
                    Equal(BinaryPrimitives.ReadUInt64BigEndian(raw2.AsSpan(hdr + 16, 8)), 0UL, "second run base_seq resets to 0");
                }
            }
            finally
            {
                Environment.SetEnvironmentVariable("STS2_RECORDER_OUTPUT_DIR", oldOut);
            }
        }
        finally
        {
            Directory.Delete(temp, recursive: true);
        }
    }

    private static int Main(string[] args)
    {
        if (args.Length == 2 && args[0] == "--emit")
        {
            EmitFixture(args[1]);
            return 0;
        }
        try
        {
            RunTests();
            Console.WriteLine($"PASS C# tests ({_passed} checks)");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);
            return 1;
        }
    }
}
