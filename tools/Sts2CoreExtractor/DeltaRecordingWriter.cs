using System.Buffers;
using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Sts2StateRecorder;

// Streaming sts2.rec.v2 (FRM2) writer. Stateful snapshots form one delta chain;
// audit/lightweight events are independent literal keyframes and never replace
// the stateful base line.
internal sealed class DeltaRecordingWriter
{
    internal static readonly byte[] FileMagic = Encoding.ASCII.GetBytes("STS2REC2\n");
    private const int Block = 64;
    private const ushort Keyframe = 1;
    private const ushort HasFullSnapshot = 2;
    private const ushort IsDelta = 4;
    private const ushort CodecRaw = 0;
    private const ushort CodecDeflate = 1;

    private readonly int[] _offsets = new int[16384];
    private readonly ArrayBufferWriter<byte> _patch = new();
    private ArrayBufferWriter<byte> _lastStateful = new(65536);
    private int _statefulCount;
    private ulong _lastStatefulSeq;
    private bool _headerWritten;

    internal ulong LastStatefulSeq => _lastStatefulSeq;

    internal void Reset()
    {
        _lastStateful.ResetWrittenCount();
        _patch.ResetWrittenCount();
        _statefulCount = 0;
        _lastStatefulSeq = 0;
        _headerWritten = false;
    }

    // Sample both ends of each block. Collisions only affect compression: every copy is verified.
    private static int Bucket(ReadOnlySpan<byte> bytes)
    {
        ulong a = BinaryPrimitives.ReadUInt64LittleEndian(bytes);
        ulong b = BinaryPrimitives.ReadUInt64LittleEndian(bytes[(Block - 8)..]);
        return (int)(unchecked((a ^ b) * 0x9e3779b97f4a7c15UL) >> 50);
    }

    internal void Write(Stream output, ref ArrayBufferWriter<byte> line, ulong seq, int combatIndex,
        string eventKind, bool hasFullSnapshot)
    {
        if (seq == 0)
            throw new ArgumentOutOfRangeException(nameof(seq), "FRM2 sequence numbers are 1-based.");
        if (combatIndex < 0 || combatIndex > ushort.MaxValue)
            throw new ArgumentOutOfRangeException(nameof(combatIndex), "combat_index must fit uint16.");
        ReadOnlySpan<byte> lineBytes = line.WrittenSpan;
        if (lineBytes.Length < 1 || lineBytes[^1] != (byte)'\n')
            throw new ArgumentException("FRM2 JSON events must end with LF.", nameof(line));
        byte[] kindBytes = Encoding.UTF8.GetBytes(eventKind);
        if (kindBytes.Length == 0 || kindBytes.Length > 256)
            throw new ArgumentException("event_kind must be 1..256 UTF-8 bytes.", nameof(eventKind));
        if (!_headerWritten)
        {
            output.Write(FileMagic);
            _headerWritten = true;
        }

        ushort flags;
        ulong baseSeq = 0;
        byte[] payload;
        ushort codec;

        if (hasFullSnapshot)
        {
            _statefulCount++;
            bool literal = _statefulCount % 128 == 0 || eventKind == "combat_setup"
                || _lastStateful.WrittenCount < Block;
            (byte[] literalPayload, ushort literalCodec) = ChooseCodec(lineBytes);
            payload = literalPayload;
            codec = literalCodec;
            flags = Keyframe | HasFullSnapshot;
            if (!literal)
            {
                byte[] patch = MakePatch(_lastStateful.WrittenSpan, lineBytes, seq, _lastStatefulSeq);
                (byte[] patchPayload, ushort patchCodec) = ChooseCodec(patch);
                if (patchPayload.Length < payload.Length)
                {
                    payload = patchPayload;
                    codec = patchCodec;
                    baseSeq = _lastStatefulSeq;
                    flags = HasFullSnapshot | IsDelta;
                }
            }
            _lastStatefulSeq = seq;
            (_lastStateful, line) = (line, _lastStateful);
        }
        else
        {
            (payload, codec) = ChooseCodec(lineBytes);
            flags = Keyframe;
        }

        flags |= (ushort)(codec << 4);
        byte[] frame = EncodeFrame(flags, (ushort)combatIndex, seq, baseSeq, kindBytes, payload);
        output.Write(frame);
        output.Flush();
    }

    internal static byte[] EncodeFrame(ushort flags, ushort combatIndex, ulong seq, ulong baseSeq,
        byte[] kindBytes, byte[] payload)
    {
        byte[] frame = new byte[34 + kindBytes.Length + payload.Length];
        Span<byte> header = frame.AsSpan(0, 34);
        header[0] = (byte)'F';
        header[1] = (byte)'R';
        header[2] = (byte)'M';
        header[3] = (byte)'2';
        BinaryPrimitives.WriteUInt16BigEndian(header[4..6], flags);
        BinaryPrimitives.WriteUInt16BigEndian(header[6..8], combatIndex);
        BinaryPrimitives.WriteUInt64BigEndian(header[8..16], seq);
        BinaryPrimitives.WriteUInt64BigEndian(header[16..24], baseSeq);
        BinaryPrimitives.WriteUInt16BigEndian(header[24..26], (ushort)kindBytes.Length);
        BinaryPrimitives.WriteUInt32BigEndian(header[26..30], (uint)payload.Length);
        kindBytes.CopyTo(frame, 34);
        payload.CopyTo(frame, 34 + kindBytes.Length);
        uint crc = Crc32.Compute(header[..30], frame.AsSpan(34, kindBytes.Length),
            frame.AsSpan(34 + kindBytes.Length, payload.Length));
        BinaryPrimitives.WriteUInt32BigEndian(header[30..34], crc);
        return frame;
    }

    private static (byte[] payload, ushort codec) ChooseCodec(ReadOnlySpan<byte> raw)
    {
        byte[] compressed;
        using (MemoryStream stream = new())
        {
            using (DeflateStream deflate = new(stream, CompressionLevel.Fastest, leaveOpen: true))
            {
                deflate.Write(raw);
            }
            compressed = stream.ToArray();
        }
        if (compressed.Length < raw.Length)
            return (compressed, CodecDeflate);
        return (raw.ToArray(), CodecRaw);
    }

    private byte[] MakePatch(ReadOnlySpan<byte> previous, ReadOnlySpan<byte> line, ulong seq, ulong baseSeq)
    {
        Array.Clear(_offsets);
        for (int i = 0; i <= previous.Length - Block; i += Block)
        {
            _offsets[Bucket(previous[i..])] = i;
        }

        _patch.ResetWrittenCount();
        using (Utf8JsonWriter json = new(_patch))
        {
            json.WriteStartArray();
            json.WriteStringValue("sts2.delta.v2");
            json.WriteNumberValue(seq);
            json.WriteNumberValue(baseSeq);
            json.WriteNumberValue(line.Length);
            Span<byte> digest = stackalloc byte[SHA256.HashSizeInBytes];
            SHA256.HashData(line, digest);
            json.WriteStringValue(Convert.ToHexStringLower(digest));
            int literal = 0;
            for (int cursor = 0; cursor <= line.Length - Block;)
            {
                int offset = _offsets[Bucket(line[cursor..])];
                int length = line[cursor..].CommonPrefixLength(previous[offset..]);
                if (length < Block)
                {
                    cursor++;
                    continue;
                }
                // Extend back to the actual change, rather than spelling out a partial block.
                while (cursor > literal && offset > 0 && line[cursor - 1] == previous[offset - 1])
                {
                    cursor--;
                    offset--;
                    length++;
                }
                if (cursor > literal)
                    json.WriteBase64StringValue(line[literal..cursor]);
                json.WriteStartArray();
                json.WriteNumberValue(offset);
                json.WriteNumberValue(length);
                json.WriteEndArray();
                cursor += length;
                literal = cursor;
            }
            if (literal < line.Length)
                json.WriteBase64StringValue(line[literal..]);
            json.WriteEndArray();
            json.Flush();
        }
        return _patch.WrittenSpan.ToArray();
    }
}

internal static class Crc32
{
    private static readonly uint[] Table = CreateTable();

    private static uint[] CreateTable()
    {
        uint[] table = new uint[256];
        for (uint i = 0; i < 256; i++)
        {
            uint value = i;
            for (int bit = 0; bit < 8; bit++)
                value = (value & 1) != 0 ? 0xEDB88320u ^ (value >> 1) : value >> 1;
            table[i] = value;
        }
        return table;
    }

    internal static uint Compute(ReadOnlySpan<byte> first, ReadOnlySpan<byte> second, ReadOnlySpan<byte> third)
    {
        uint crc = 0xFFFFFFFFu;
        Update(ref crc, first);
        Update(ref crc, second);
        Update(ref crc, third);
        return crc ^ 0xFFFFFFFFu;

        static void Update(ref uint crc, ReadOnlySpan<byte> part)
        {
            foreach (byte value in part)
                crc = Table[(crc ^ value) & 0xFF] ^ (crc >> 8);
        }
    }
}
