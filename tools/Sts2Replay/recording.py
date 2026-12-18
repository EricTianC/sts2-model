"""Read recordings (v1 and sts2.rec.v2), restore NDJSON, and repack/seek by index."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import lzma
import os
import re
import struct
import sys
import zlib
from bisect import bisect_left, bisect_right
from collections.abc import Iterator
from itertools import islice
from operator import itemgetter
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import BinaryIO, NamedTuple

DELTA_SUFFIX = ".delta.ndjson.gz"
XZ_SUFFIX = ".full.ndjson.xz"
STS2REC_SUFFIX = ".sts2rec"
ARCHIVE_SUFFIXES = (".ndjson", DELTA_SUFFIX, XZ_SUFFIX, STS2REC_SUFFIX)
V2_MAGIC = b"STS2REC2\n"
FRM2_MAGIC = b"FRM2"
BLK2_MAGIC = b"BLK2"
IDX2_MAGIC = b"IDX2"
FLAG_KEYFRAME = 1
FLAG_HAS_FULL_SNAPSHOT = 2
FLAG_DELTA = 4
CODEC_RAW = 0
CODEC_DEFLATE = 1
CODEC_LZMA = 2
_INDEX_DIR = Path(__file__).resolve().parents[2] / ".agent_works" / "timeline_viewer_cache"


# ---------------------------------------------------------------------------
# v1 formats: .full.ndjson / .delta.ndjson.gz / .full.ndjson.xz
# ---------------------------------------------------------------------------

def _members(stream: BinaryIO, limit: int | None = None) -> Iterator[tuple[int, bytes]]:
    # Bound an index scan to the file size at open, even if the recorder keeps appending.
    def read_chunk() -> bytes:
        if limit is None:
            return stream.read(65536)
        remaining = limit - stream.tell()
        data = stream.read(min(65536, remaining))
        if not data and remaining:
            raise EOFError("recording shortened during indexing")
        return data

    data = read_chunk()
    while data:
        offset = stream.tell() - len(data)
        decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
        frame = bytearray()
        while True:
            frame.extend(decoder.decompress(data))
            if decoder.eof:
                break
            data = read_chunk()
            if not data:
                raise EOFError("incomplete final gzip member")
        yield offset, bytes(frame)
        data = decoder.unused_data or read_chunk()


def _restore(frame: bytes, previous: bytes, seq: int) -> bytes:
    if not frame.endswith(b"\n"):
        raise ValueError(f"missing frame terminator at seq={seq}")
    if frame.startswith(b"{"):
        return frame

    patch = json.loads(frame)
    if not previous or not isinstance(patch, list) or len(patch) < 5 or patch[:2] != ["sts2.delta.v1", seq]:
        raise ValueError(f"invalid delta header at seq={seq}")
    length, digest = patch[2:4]
    if type(length) is not int or length < 1:
        raise ValueError(f"invalid delta length at seq={seq}")
    source = memoryview(previous)
    output = bytearray()
    for op in patch[4:]:
        if isinstance(op, str):
            output.extend(base64.b64decode(op, validate=True))
        elif isinstance(op, list) and len(op) == 2:
            offset, size = op
            if (type(offset) is not int or type(size) is not int or offset < 0 or size <= 0
                    or offset + size > len(source)):
                raise ValueError(f"invalid copy range at seq={seq}")
            output.extend(source[offset:offset + size])
        else:
            raise ValueError(f"invalid delta operation at seq={seq}")
        if len(output) > length:
            raise ValueError(f"delta exceeds declared length at seq={seq}")
    if len(output) != length or hashlib.sha256(output).hexdigest() != digest or not output.endswith(b"\n"):
        raise ValueError(f"reconstruction failed at seq={seq}")
    return bytes(output)


def _event(line: bytes) -> dict:
    event = json.loads(line)
    if not isinstance(event, dict) or type(event.get("seq")) is not int:
        raise ValueError("recording event must have an integer seq")
    return event


def _delta_lines(stream: BinaryIO, start: int = 1, *, indexing: bool = False,
                 limit: int | None = None) -> Iterator[tuple[int | None, bytes, dict | None]]:
    previous = b""
    for seq, (offset, frame) in enumerate(_members(stream, limit), start):
        previous = _restore(frame, previous, seq)
        keyframe = frame.startswith(b"{")
        event = _event(previous) if keyframe or indexing else None
        if event is not None and event["seq"] != seq:
            raise ValueError(f"recording sequence mismatch at seq={seq}")
        yield offset if keyframe else None, previous, event
    if not previous:
        raise ValueError("empty delta recording")


# ---------------------------------------------------------------------------
# sts2.rec.v2 (FRM2 / BLK2 / IDX2)
# ---------------------------------------------------------------------------

def _crc32(*parts: bytes) -> int:
    crc = 0
    for part in parts:
        crc = zlib.crc32(part, crc)
    return crc & 0xFFFFFFFF


def _compress_payload(raw: bytes, codec: int) -> bytes:
    if codec == CODEC_RAW:
        return raw
    if codec == CODEC_DEFLATE:
        compressor = zlib.compressobj(level=1, wbits=-15)
        return compressor.compress(raw) + compressor.flush()
    if codec == CODEC_LZMA:
        return lzma.compress(raw, format=lzma.FORMAT_XZ, preset=6)
    raise ValueError(f"unknown v2 payload codec: {codec}")


def _decompress_payload(payload: bytes, codec: int) -> bytes:
    if codec == CODEC_RAW:
        return payload
    if codec == CODEC_DEFLATE:
        try:
            return zlib.decompress(payload, wbits=-15)
        except zlib.error as exc:
            raise ValueError(f"invalid deflate payload: {exc}") from exc
    if codec == CODEC_LZMA:
        try:
            return lzma.decompress(payload)
        except lzma.LZMAError as exc:
            raise ValueError(f"invalid lzma payload: {exc}") from exc
    raise ValueError(f"unknown v2 payload codec: {codec}")


def _choose_codec(raw: bytes) -> tuple[bytes, int]:
    compressed = _compress_payload(raw, CODEC_DEFLATE)
    if len(compressed) < len(raw):
        return compressed, CODEC_DEFLATE
    return raw, CODEC_RAW


def _read_exact(stream: BinaryIO, count: int, what: str) -> bytes:
    data = stream.read(count)
    if len(data) != count:
        raise EOFError(f"truncated {what}")
    return data


def _parse_frm2_header(header: bytes) -> dict:
    if len(header) != 34 or header[:4] != FRM2_MAGIC:
        raise ValueError("invalid FRM2 frame header")
    flags, combat_index, seq, base_seq, kind_len, payload_len, crc = struct.unpack(
        ">HHQQHII", header[4:34])
    if kind_len == 0 or kind_len > 256:
        raise ValueError("invalid FRM2 event_kind length")
    return {
        "flags": flags, "combat_index": combat_index, "seq": seq, "base_seq": base_seq,
        "kind_len": kind_len, "payload_len": payload_len, "crc": crc,
    }


def _encode_frm2(flags: int, combat_index: int, seq: int, base_seq: int, kind: bytes, payload: bytes) -> bytes:
    if not 1 <= len(kind) <= 256:
        raise ValueError("FRM2 event_kind must be 1..256 UTF-8 bytes")
    header = bytearray(34)
    header[:4] = FRM2_MAGIC
    struct.pack_into(">HHQQHII", header, 4, flags, combat_index, seq, base_seq,
                     len(kind), len(payload), 0)
    crc = _crc32(bytes(header[:30]), kind, payload)
    struct.pack_into(">I", header, 30, crc)
    return bytes(header) + kind + payload


def _make_delta_v2(line: bytes, base: bytes, seq: int, base_seq: int) -> bytes | None:
    block = 64
    base_len = len(base)
    line_len = len(line)
    if base_len < block or line_len < block:
        return None

    # Mirror C# DeltaRecordingWriter.MakePatch: index 64-byte strides of `base`
    # and match runs in `line` with forward C-speed slice extension + backward
    # boundary refinement. Every copy is exact-verified via dict key + SHA-256.
    offsets = {base[i:i + block]: i for i in range(0, base_len - block + 1, block)}
    lmv = memoryview(line)
    bmv = memoryview(base)
    get_offset = offsets.get
    ops: list = []
    literal = 0
    cursor = 0
    limit = line_len - block
    while cursor <= limit:
        offset = get_offset(line[cursor:cursor + block])
        if offset is None:
            cursor += 1
            continue
        max_len = min(line_len - cursor, base_len - offset)
        length = block
        step = block
        while (length + step <= max_len
               and lmv[cursor + length:cursor + length + step] == bmv[offset + length:offset + length + step]):
            length += step
            step <<= 1
        lo, hi = length, min(max_len, length + step)
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if lmv[cursor + lo:cursor + mid] == bmv[offset + lo:offset + mid]:
                lo = mid
            else:
                hi = mid - 1
        length = lo
        while cursor > literal and offset > 0 and line[cursor - 1] == base[offset - 1]:
            cursor -= 1
            offset -= 1
            length += 1
        if cursor > literal:
            ops.append(base64.b64encode(line[literal:cursor]).decode("ascii"))
        ops.append([offset, length])
        cursor += length
        literal = cursor
    if literal < line_len:
        ops.append(base64.b64encode(line[literal:]).decode("ascii"))
    if not ops:
        ops.append(base64.b64encode(line).decode("ascii"))
    return json.dumps(
        ["sts2.delta.v2", seq, base_seq, line_len, hashlib.sha256(line).hexdigest(), *ops],
        separators=(",", ":"), ensure_ascii=True).encode("utf-8")


def _apply_delta_v2(payload: bytes, seq: int, last_stateful: tuple[int, bytes] | None,
                    last_line: tuple[int, bytes] | None) -> bytes:
    patch = json.loads(payload)
    if not isinstance(patch, list) or len(patch) < 6 or patch[0] != "sts2.delta.v2":
        raise ValueError(f"invalid v2 delta header at seq={seq}")
    pseq, base_seq, length, digest = patch[1:5]
    if (type(pseq) is not int or pseq != seq or type(base_seq) is not int or type(length) is not int
            or length < 1 or not isinstance(digest, str)):
        raise ValueError(f"invalid v2 delta metadata at seq={seq}")
    base: bytes | None = None
    if last_stateful is not None and last_stateful[0] == base_seq:
        base = last_stateful[1]
    elif last_line is not None and last_line[0] == base_seq:
        base = last_line[1]
    if base is None:
        raise ValueError(f"missing v2 delta base seq={base_seq} at seq={seq}")
    source = memoryview(base)
    output = bytearray()
    for op in patch[5:]:
        if isinstance(op, str):
            output.extend(base64.b64decode(op, validate=True))
        elif isinstance(op, list) and len(op) == 2:
            offset, size = op
            if (type(offset) is not int or type(size) is not int or offset < 0 or size <= 0
                    or offset + size > len(source)):
                raise ValueError(f"invalid v2 copy range at seq={seq}")
            output.extend(source[offset:offset + size])
        else:
            raise ValueError(f"invalid v2 delta operation at seq={seq}")
        if len(output) > length:
            raise ValueError(f"v2 delta exceeds declared length at seq={seq}")
    if len(output) != length or hashlib.sha256(output).hexdigest() != digest or not output.endswith(b"\n"):
        raise ValueError(f"v2 reconstruction failed at seq={seq}")
    return bytes(output)


def _decode_frm2_payload(header: dict, kind: bytes, payload: bytes,
                         last_stateful: tuple[int, bytes] | None,
                         last_line: tuple[int, bytes] | None) -> bytes:
    flags = header["flags"]
    codec = (flags >> 4) & 3
    raw = _decompress_payload(payload, codec)
    if flags & FLAG_DELTA:
        line = _apply_delta_v2(raw, header["seq"], last_stateful, last_line)
    else:
        if not flags & FLAG_KEYFRAME:
            raise ValueError(f"v2 literal frame without keyframe flag at seq={header['seq']}")
        if header["base_seq"] != 0:
            raise ValueError(f"v2 literal frame has base_seq at seq={header['seq']}")
        line = raw
        if not line.endswith(b"\n"):
            raise ValueError(f"missing frame terminator at seq={header['seq']}")
    return line


def _parse_frm2_buffer(raw: bytes) -> Iterator[tuple[int, bytes, dict]]:
    offset = 0
    last_stateful: tuple[int, bytes] | None = None
    last_line: tuple[int, bytes] | None = None
    last_seq: int | None = None
    while offset < len(raw):
        if len(raw) - offset < 34:
            raise ValueError("truncated inner FRM2 header")
        header_bytes = raw[offset:offset + 34]
        header = _parse_frm2_header(header_bytes)
        kind_start = offset + 34
        kind_end = kind_start + header["kind_len"]
        payload_end = kind_end + header["payload_len"]
        if payload_end > len(raw):
            raise ValueError("truncated inner FRM2 payload")
        kind = raw[kind_start:kind_end]
        payload = raw[kind_end:payload_end]
        expected_crc = _crc32(header_bytes[:30], kind, payload)
        if expected_crc != header["crc"]:
            raise ValueError(f"FRM2 CRC mismatch at seq={header['seq']}")
        if ((header["flags"] >> 4) & 3) != CODEC_RAW:
            raise ValueError("inner BLK2 FRM2 records must be uncompressed (codec=0)")
        line = _decode_frm2_payload(header, kind, payload, last_stateful, last_line)
        seq = header["seq"]
        if last_seq is not None and seq <= last_seq:
            raise ValueError(f"non-increasing inner sequence at seq={seq}")
        if header["flags"] & FLAG_HAS_FULL_SNAPSHOT:
            last_stateful = (seq, line)
        last_line = (seq, line)
        last_seq = seq
        offset = payload_end
        header["kind"] = kind
        yield seq, line, header


def _parse_blk2_header(header: bytes) -> dict:
    if len(header) != 36 or header[:4] != BLK2_MAGIC:
        raise ValueError("invalid BLK2 frame header")
    flags, combat_index, first_seq, last_seq, event_count, payload_len, crc = struct.unpack(
        ">HHQQIII", header[4:36])
    return {
        "flags": flags, "combat_index": combat_index, "first_seq": first_seq,
        "last_seq": last_seq, "event_count": event_count, "payload_len": payload_len, "crc": crc,
    }


def _encode_blk2(combat_index: int, first_seq: int, last_seq: int, event_count: int,
                 inner: bytes) -> bytes:
    payload = lzma.compress(inner, format=lzma.FORMAT_XZ,
                            filters=[{"id": lzma.FILTER_LZMA2, "preset": 1, "dict_size": 8 << 20}])
    header = bytearray(36)
    header[:4] = BLK2_MAGIC
    flags = CODEC_LZMA << 4
    struct.pack_into(">HHQQIII", header, 4, flags, combat_index, first_seq, last_seq,
                     event_count, len(payload), 0)
    crc = _crc32(bytes(header[:32]), payload)
    struct.pack_into(">I", header, 32, crc)
    return bytes(header) + payload


def _read_blk2_frame(stream: BinaryIO, offset: int, end_offset: int) -> tuple[dict, bytes]:
    remaining = end_offset - offset
    if remaining < 36:
        raise EOFError("truncated BLK2 header")
    header_bytes = _read_exact(stream, 36, "BLK2 header")
    header = _parse_blk2_header(header_bytes)
    if 36 + header["payload_len"] > remaining:
        raise EOFError("truncated BLK2 payload")
    payload = _read_exact(stream, header["payload_len"], "BLK2 payload")
    if _crc32(header_bytes[:32], payload) != header["crc"]:
        raise ValueError(f"BLK2 CRC mismatch at first_seq={header['first_seq']}")
    return header, payload


def _decode_blk2_lines(header: dict, payload: bytes) -> Iterator[tuple[int, bytes, dict]]:
    try:
        inner = lzma.decompress(payload)
    except lzma.LZMAError as exc:
        raise ValueError(f"invalid BLK2 LZMA payload: {exc}") from exc
    frames = list(_parse_frm2_buffer(inner))
    if len(frames) != header["event_count"]:
        raise ValueError("BLK2 event_count mismatch")
    if not frames or frames[0][0] != header["first_seq"] or frames[-1][0] != header["last_seq"]:
        raise ValueError("BLK2 sequence bounds mismatch")
    yield from frames


def _v2_footer(stream: BinaryIO, size: int) -> tuple[int, dict | None]:
    """Return (data_end_offset, parsed IDX2 dict or None)."""
    if size < len(V2_MAGIC) + 12:
        return size, None
    stream.seek(size - 12)
    footer = stream.read(12)
    if footer[8:] != IDX2_MAGIC:
        return size, None
    idx_offset = struct.unpack(">Q", footer[:8])[0]
    if idx_offset < len(V2_MAGIC) or idx_offset + 14 > size - 12:
        raise ValueError("invalid IDX2 footer offset")
    stream.seek(idx_offset)
    header = _read_exact(stream, 14, "IDX2 header")
    if header[:4] != IDX2_MAGIC:
        raise ValueError("invalid IDX2 header")
    _flags, payload_len, crc = struct.unpack(">HII", header[4:14])
    if idx_offset + 14 + payload_len != size - 12:
        raise ValueError("invalid IDX2 payload length")
    payload = _read_exact(stream, payload_len, "IDX2 payload")
    if _crc32(header[:10], payload) != crc:
        raise ValueError("IDX2 CRC mismatch")
    data = json.loads(payload)
    if not isinstance(data, dict):
        raise ValueError("invalid IDX2 JSON")
    return idx_offset, data


def _write_idx2(stream: BinaryIO, data: dict) -> None:
    payload = json.dumps(data, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    offset = stream.tell()
    header = bytearray(14)
    header[:4] = IDX2_MAGIC
    struct.pack_into(">HII", header, 4, 0, len(payload), 0)
    struct.pack_into(">I", header, 10, _crc32(bytes(header[:10]), payload))
    stream.write(bytes(header))
    stream.write(payload)
    stream.write(struct.pack(">Q", offset))
    stream.write(IDX2_MAGIC)


def _v2_stream_lines(stream: BinaryIO, end_offset: int, start_offset: int = len(V2_MAGIC)
                     ) -> Iterator[tuple[int, bytes, dict]]:
    stream.seek(start_offset)
    last_stateful: tuple[int, bytes] | None = None
    last_line: tuple[int, bytes] | None = None
    last_seq: int | None = None
    while stream.tell() < end_offset:
        offset = stream.tell()
        remaining = end_offset - offset
        if remaining < 4:
            raise EOFError("truncated v2 frame header")
        magic = _read_exact(stream, 4, "v2 frame magic")
        if magic == FRM2_MAGIC:
            if remaining < 34:
                raise EOFError("truncated FRM2 header")
            header_bytes = magic + _read_exact(stream, 30, "FRM2 header")
            header = _parse_frm2_header(header_bytes)
            if end_offset - stream.tell() < header["kind_len"]:
                raise EOFError("truncated FRM2 event_kind")
            kind = _read_exact(stream, header["kind_len"], "FRM2 event_kind")
            if end_offset - stream.tell() < header["payload_len"]:
                raise EOFError("truncated FRM2 payload")
            payload = _read_exact(stream, header["payload_len"], "FRM2 payload")
            if _crc32(header_bytes[:30], kind, payload) != header["crc"]:
                raise ValueError(f"FRM2 CRC mismatch at seq={header['seq']}")
            line = _decode_frm2_payload(header, kind, payload, last_stateful, last_line)
            seq = header["seq"]
            if last_seq is not None and seq <= last_seq:
                raise ValueError(f"non-increasing v2 sequence at seq={seq}")
            if header["flags"] & FLAG_HAS_FULL_SNAPSHOT:
                last_stateful = (seq, line)
            last_line = (seq, line)
            last_seq = seq
            header["kind"] = kind
            yield seq, line, header
        elif magic == BLK2_MAGIC:
            if remaining < 36:
                raise EOFError("truncated BLK2 header")
            stream.seek(offset)
            header, payload = _read_blk2_frame(stream, offset, end_offset)
            for seq, line, inner_header in _decode_blk2_lines(header, payload):
                if last_seq is not None and seq <= last_seq:
                    raise ValueError(f"non-increasing v2 sequence at seq={seq}")
                last_stateful = None
                last_line = None
                last_seq = seq
                yield seq, line, inner_header
        elif magic == IDX2_MAGIC:
            raise ValueError("unexpected IDX2 frame inside body")
        else:
            raise ValueError(f"unexpected v2 frame magic {magic!r}")


def recording_lines(path: Path) -> Iterator[bytes]:
    if path.name.endswith(XZ_SUFFIX):
        with lzma.open(path, "rb") as stream:
            yield from stream
        return
    if path.name.endswith(STS2REC_SUFFIX):
        with path.open("rb") as stream:
            if _read_exact(stream, len(V2_MAGIC), "recording magic") != V2_MAGIC:
                raise ValueError("invalid sts2.rec.v2 magic")
            size = os.fstat(stream.fileno()).st_size
            data_end, _ = _v2_footer(stream, size)
            for _, line, _ in _v2_stream_lines(stream, data_end):
                yield line
        return
    with path.open("rb") as stream:
        if not path.name.endswith(DELTA_SUFFIX):
            yield from stream
            return
        for _, line, _ in _delta_lines(stream):
            yield line


class _Index(NamedTuple):
    keys: list[list[int]]  # [actual seq, byte offset] for each independent frame
    combats: dict[str, list[int]]  # JSON keys are strings; bounds are inclusive
    last: int
    header: dict = {}
    blocks: list[list[int]] = []  # [offset, first_seq, last_seq, event_count, combat_index]
    format: str = "v1"


def _header_from_event(event: dict) -> dict:
    snapshot = event.get("state_snapshot") or {}
    run = snapshot.get("run_state") or {}
    players = []
    for player in run.get("players") or []:
        cid = player.get("character_id")
        if isinstance(cid, str):
            players.append(cid.removeprefix("CHARACTER."))
    return {
        "version_metadata": event.get("version_metadata"),
        "players": players,
        "ascension_level": run.get("ascension_level"),
        "game_mode": run.get("game_mode"),
        "is_custom_game": run.get("is_custom_game"),
        "combats_meta": [],
    }


def _empty_header() -> dict:
    return {"version_metadata": None, "players": [], "ascension_level": None,
            "game_mode": None, "is_custom_game": None, "combats_meta": []}


def _headers(stream: BinaryIO, delta: bool, size: int) -> Iterator[tuple[int | None, dict]]:
    if delta:
        for offset, _, event in _delta_lines(stream, indexing=True, limit=size):
            assert event is not None
            yield offset, event
        return
    offset = 0
    while offset < size:
        line = stream.readline(size - offset)
        if not line:
            raise EOFError("recording shortened during indexing")
        yield offset, _event(line)
        offset += len(line)


_SEQ_RE = re.compile(rb'"seq":(\d+)')
_COMBAT_RE = re.compile(rb'"combat_index":(null|\d+)')
_KIND_RE = re.compile(rb'"event_kind":"([^"]+)"')
_ENCOUNTER_RE = re.compile(rb'"encounter_id":"([^"]+)"')


def _fast_plain_event(line: bytes) -> dict:
    cut = line.find(b'"state_snapshot"')
    head = line if cut < 0 else line[:cut]
    seq_match = _SEQ_RE.search(head)
    combat_match = _COMBAT_RE.search(head)
    kind_match = _KIND_RE.search(head)
    if seq_match is None or combat_match is None or kind_match is None:
        return _event(line)
    event = {
        "seq": int(seq_match.group(1)),
        "combat_index": None if combat_match.group(1) == b"null" else int(combat_match.group(1)),
        "event_kind": kind_match.group(1).decode("utf-8"),
    }
    if event["event_kind"] == "combat_setup":
        enc = _ENCOUNTER_RE.search(line)
        if enc:
            event["payload"] = {"encounter_id": enc.group(1).decode("utf-8")}
    return event


def _line_meta(line: bytes) -> tuple[int, int, str, bool]:
    """Extract envelope metadata without parsing a multi-hundred-KB snapshot."""
    head = line[:4096]
    seq_match = _SEQ_RE.search(head)
    combat_match = _COMBAT_RE.search(head)
    kind_match = _KIND_RE.search(head)
    if seq_match is None or combat_match is None or kind_match is None:
        event = _event(line)
        seq = event["seq"]
        combat = event.get("combat_index")
        kind = event["event_kind"]
    else:
        seq = int(seq_match.group(1))
        combat = 0 if combat_match.group(1) == b"null" else int(combat_match.group(1))
        kind = kind_match.group(1).decode("utf-8")
    has_snapshot = b'"state_snapshot":' in line
    return seq, int(combat), kind, has_snapshot


def _update_index_event(index_state: dict, event: dict, offset: int | None, *, key: bool) -> None:
    seq = event["seq"]
    if seq <= index_state["last"]:
        raise ValueError(f"non-increasing recording sequence at seq={seq}")
    index_state["last"] = seq
    if key and offset is not None:
        index_state["keys"].append([seq, offset])
    combat = event.get("combat_index")
    kind = event.get("event_kind")
    if kind == "combat_setup" and type(combat) is int:
        index_state["active"] = combat
        index_state["combats"][str(combat)] = [seq, seq]
        snapshot = event.get("state_snapshot") or {}
        cs = snapshot.get("combat_state") or {}
        payload = event.get("payload") or {}
        active_meta = {
            "combat_index": combat,
            "encounter_id": payload.get("encounter_id", cs.get("encounter_id")),
            "start_seq": seq, "end_seq": seq, "event_count": 1,
        }
        index_state["combats_meta"].append(active_meta)
        index_state["active_meta"] = active_meta
    active = index_state["active"]
    active_meta = index_state["active_meta"]
    if active is not None and active == combat:
        index_state["combats"][str(active)][1] = seq
        if active_meta is not None:
            active_meta["end_seq"] = seq
            if seq != active_meta["start_seq"]:
                active_meta["event_count"] += 1
            if kind == "combat_ended":
                index_state["active"] = None
                index_state["active_meta"] = None


def _scan(stream: BinaryIO, delta: bool, size: int) -> _Index:
    keys = []
    combats = {}
    last = -1
    header: dict | None = None
    active_meta: dict | None = None
    state = {"keys": keys, "combats": combats, "last": last, "header": None,
             "combats_meta": [], "active": None, "active_meta": active_meta}
    if not delta:
        offset = 0
        first = True
        while offset < size:
            line = stream.readline(size - offset)
            if not line:
                raise EOFError("recording shortened during indexing")
            event = _event(line) if first else _fast_plain_event(line)
            if first:
                header = _header_from_event(event)
                state["header"] = header
                first = False
            _update_index_event(state, event, offset, key=True)
            offset += len(line)
    else:
        for offset, event in _headers(stream, delta, size):
            if header is None:
                header = _header_from_event(event)
                state["header"] = header
            _update_index_event(state, event, offset, key=offset is not None)
    header = header or _empty_header()
    if header.get("combats_meta") is None:
        header["combats_meta"] = []
    header["combats_meta"] = state["combats_meta"]
    return _Index(state["keys"], state["combats"], state["last"], header, [], "v1")


def _scan_xz(path: Path) -> _Index:
    keys: list[list[int]] = []
    combats: dict[str, list[int]] = {}
    header: dict | None = None
    state = {"keys": keys, "combats": combats, "last": -1, "header": None,
             "combats_meta": [], "active": None, "active_meta": None}
    for line in recording_lines(path):
        event = _event(line)
        if header is None:
            header = _header_from_event(event)
            state["header"] = header
        _update_index_event(state, event, -1, key=True)
    if state["last"] < 0:
        raise ValueError("empty archive")
    header = header or _empty_header()
    header["combats_meta"] = state["combats_meta"]
    return _Index(keys, combats, state["last"], header, [], "v1")


def _decode_literal_event(stream: BinaryIO, offset: int, header: dict) -> dict:
    stream.seek(offset)
    header_bytes = _read_exact(stream, 34, "FRM2 header")
    parsed = _parse_frm2_header(header_bytes)
    kind = _read_exact(stream, parsed["kind_len"], "FRM2 event_kind")
    payload = _read_exact(stream, parsed["payload_len"], "FRM2 payload")
    if _crc32(header_bytes[:30], kind, payload) != parsed["crc"]:
        raise ValueError(f"FRM2 CRC mismatch at seq={parsed['seq']}")
    if parsed["flags"] & FLAG_DELTA:
        raise ValueError(f"unexpected delta frame at combat_setup/first event seq={parsed['seq']}")
    line = _decompress_payload(payload, (parsed["flags"] >> 4) & 3)
    if not line.endswith(b"\n"):
        raise ValueError(f"missing terminator at seq={parsed['seq']}")
    return _event(line)


def _index_v2_scan(path: Path, stream: BinaryIO, size: int, data_end: int) -> _Index:
    stream.seek(0)
    if _read_exact(stream, len(V2_MAGIC), "recording magic") != V2_MAGIC:
        raise ValueError("invalid sts2.rec.v2 magic")
    keys: list[list[int]] = []
    blocks: list[list[int]] = []
    combats: dict[str, list[int]] = {}
    header: dict | None = None
    state = {"keys": keys, "combats": combats, "last": -1, "header": None,
             "combats_meta": [], "active": None, "active_meta": None}

    def consume_event(event: dict, offset: int | None, key: bool) -> None:
        nonlocal header
        if header is None:
            header = _header_from_event(event)
            state["header"] = header
        _update_index_event(state, event, offset, key=key)

    offset = len(V2_MAGIC)
    stream.seek(offset)
    while offset < data_end:
        remaining = data_end - offset
        if remaining < 4:
            raise EOFError("truncated v2 frame header")
        magic = _read_exact(stream, 4, "v2 frame magic")
        if magic == FRM2_MAGIC:
            if remaining < 34:
                raise EOFError("truncated FRM2 header")
            header_bytes = magic + _read_exact(stream, 30, "FRM2 header")
            frame = _parse_frm2_header(header_bytes)
            kind_bytes = _read_exact(stream, frame["kind_len"], "FRM2 event_kind")
            if 34 + frame["kind_len"] + frame["payload_len"] > remaining:
                raise EOFError("truncated FRM2 frame")
            kind = kind_bytes.decode("utf-8")
            if frame["flags"] & FLAG_HAS_FULL_SNAPSHOT and frame["flags"] & FLAG_KEYFRAME:
                keys.append([frame["seq"], offset])
            if header is None or kind == "combat_setup":
                event = _decode_literal_event(stream, offset, frame)
                event.setdefault("combat_index", frame["combat_index"])
                event["event_kind"] = kind
                event["seq"] = frame["seq"]
                if event.get("combat_index") is None:
                    event["combat_index"] = frame["combat_index"]
                consume_event(event, offset, key=False)
            else:
                if frame["seq"] <= state["last"]:
                    raise ValueError(f"non-increasing v2 sequence at seq={frame['seq']}")
                state["last"] = frame["seq"]
                combat = frame["combat_index"]
                if state["active"] is not None and state["active"] == combat:
                    state["combats"][str(combat)][1] = frame["seq"]
                    meta = state["active_meta"]
                    if meta is not None:
                        meta["end_seq"] = frame["seq"]
                        if frame["seq"] != meta["start_seq"]:
                            meta["event_count"] += 1
                        if kind == "combat_ended":
                            state["active"] = None
                            state["active_meta"] = None
            stream.seek(offset + 34 + frame["kind_len"] + frame["payload_len"])
            offset = stream.tell()
        elif magic == BLK2_MAGIC:
            stream.seek(offset)
            frame_header, payload = _read_blk2_frame(stream, offset, data_end)
            blocks.append([offset, frame_header["first_seq"], frame_header["last_seq"],
                           frame_header["event_count"], frame_header["combat_index"]])
            for seq, line, inner_header in _decode_blk2_lines(frame_header, payload):
                inner_kind = inner_header.get("kind", b"")
                if header is None or inner_kind == b"combat_setup":
                    event = _event(line)
                    event.setdefault("combat_index", inner_header["combat_index"])
                    event["event_kind"] = inner_kind.decode("utf-8", "ignore")
                    consume_event(event, None, key=False)
                else:
                    if seq <= state["last"]:
                        raise ValueError(f"non-increasing v2 sequence at seq={seq}")
                    state["last"] = seq
                    combat = inner_header["combat_index"]
                    kind = inner_kind.decode("utf-8", "ignore")
                    if state["active"] is not None and state["active"] == combat:
                        state["combats"][str(combat)][1] = seq
                        meta = state["active_meta"]
                        if meta is not None:
                            meta["end_seq"] = seq
                            if seq != meta["start_seq"]:
                                meta["event_count"] += 1
                            if kind == "combat_ended":
                                state["active"] = None
                                state["active_meta"] = None
            offset += 36 + frame_header["payload_len"]
        elif magic == IDX2_MAGIC:
            break
        else:
            raise ValueError(f"unexpected v2 frame magic {magic!r}")
    header = header or _empty_header()
    header["combats_meta"] = state["combats_meta"]
    return _Index(keys, combats, state["last"], header, blocks, "v2")


def _index_v2(path: Path, stream: BinaryIO, size: int) -> _Index:
    if _read_exact(stream, len(V2_MAGIC), "recording magic") != V2_MAGIC:
        raise ValueError("invalid sts2.rec.v2 magic")
    data_end, idx = _v2_footer(stream, size)
    if idx is not None:
        header = idx.get("header") or _empty_header()
        if header.get("combats_meta") is None:
            header["combats_meta"] = idx.get("combats_meta") or []
        return _Index(idx.get("keys") or [], idx.get("combats") or {}, int(idx.get("last", -1)),
                      header, idx.get("blocks") or [], idx.get("format", "v2"))
    return _index_v2_scan(path, stream, size, data_end)


def _index(path: Path, stream: BinaryIO) -> _Index:
    stat = os.fstat(stream.fileno())
    delta = path.name.endswith(DELTA_SUFFIX)
    xz = path.name.endswith(XZ_SUFFIX)
    v2 = path.name.endswith(STS2REC_SUFFIX)
    source = os.fsencode(path.resolve())
    cache = _INDEX_DIR / (hashlib.sha256(source).hexdigest() + ".idx")
    identity = (4, delta, xz, v2, stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns)
    digest = hashlib.sha256(source + repr(identity).encode("ascii"))
    try:
        with cache.open("rb") as f:
            checksum = f.read(digest.digest_size)
            payload = f.read()
    except FileNotFoundError:
        pass
    else:
        check = digest.copy()
        check.update(payload)
        if check.digest() == checksum:
            return _Index(**json.loads(payload))

    index = _scan_xz(path) if xz else (_index_v2(path, stream, stat.st_size)
                                      if v2 else _scan(stream, delta, stat.st_size))
    payload = json.dumps(index._asdict(), separators=(",", ":")).encode("ascii")
    digest.update(payload)
    cache.parent.mkdir(parents=True, exist_ok=True)
    temp = NamedTemporaryFile(dir=cache.parent, delete=False)
    try:
        with temp:
            temp.write(digest.digest())
            temp.write(payload)
        os.replace(temp.name, cache)
    finally:
        Path(temp.name).unlink(missing_ok=True)
    return index


def recording_index(path: Path) -> _Index:
    """Return the cached index and lightweight header metadata for a recording."""
    with path.open("rb") as stream:
        return _index(path, stream)


def combat_bounds(path: Path, combat_index: int) -> tuple[int, int]:
    """Return combat_setup through combat_ended, or the last available combat event."""
    with path.open("rb") as stream:
        bounds = _index(path, stream).combats.get(str(combat_index))
    if bounds is None:
        raise ValueError(f"combat_setup not found for combat_index={combat_index}")
    return bounds[0], bounds[1]


def _v2_range(path: Path, stream: BinaryIO, index: _Index, start: int, end: int
              ) -> Iterator[bytes]:
    size = os.fstat(stream.fileno()).st_size
    data_end, _ = _v2_footer(stream, size)
    if index.blocks:
        for block_offset, first_seq, last_seq, _count, _combat in index.blocks:
            if last_seq < start:
                continue
            if first_seq > end:
                return
            stream.seek(block_offset)
            block_header, payload = _read_blk2_frame(stream, block_offset, data_end)
            for seq, line, _ in _decode_blk2_lines(block_header, payload):
                if seq > end:
                    return
                if seq >= start:
                    yield line
                if seq >= end:
                    return
        raise EOFError("recording shortened during seek")
    keys = index.keys
    if keys:
        pos = bisect_right(keys, start, key=itemgetter(0)) - 1
        offset = keys[pos][1] if pos >= 0 else len(V2_MAGIC)
    else:
        offset = len(V2_MAGIC)
    for seq, line, _ in _v2_stream_lines(stream, data_end, offset):
        if seq < start:
            continue
        if seq > end:
            return
        yield line
        if seq >= end:
            return
    raise EOFError("recording shortened during seek")


def recording_range(path: Path, start: int, stop: int | None = None) -> Iterator[bytes]:
    """Read original NDJSON bytes in the inclusive sequence interval [start, stop]."""
    if start < 0 or (stop is not None and stop < start):
        raise ValueError("invalid recording sequence range")
    with path.open("rb") as stream:
        index = _index(path, stream)
        end = index.last if stop is None else min(stop, index.last)
        if start > end:
            return
        if path.name.endswith(STS2REC_SUFFIX):
            yield from _v2_range(path, stream, index, start, end)
            return
        keys = index.keys
        if path.name.endswith(XZ_SUFFIX):
            for line in recording_lines(path):
                seq = _event(line)["seq"]
                if seq >= start:
                    yield line
                if seq >= end:
                    return
            raise EOFError("archive shortened during seek")

        if not path.name.endswith(DELTA_SUFFIX):
            first = bisect_left(keys, start, key=itemgetter(0))
            past = bisect_right(keys, end, key=itemgetter(0))
            for i in range(first, past):
                seq, offset = keys[i]
                if i == first:
                    stream.seek(offset)
                line = stream.readline()
                if not line or (i == first and _event(line)["seq"] != seq):
                    raise ValueError(f"invalid plain recording offset at seq={seq}")
                yield line
            return

        pos = max(0, bisect_right(keys, start, key=itemgetter(0)) - 1)
        seq, offset = keys[pos]
        stream.seek(offset)
        for _, line, _ in _delta_lines(stream, seq):
            if seq >= start:
                yield line
            if seq >= end:
                return
            seq += 1
        raise EOFError("recording shortened during seek")


# ---------------------------------------------------------------------------
# v2 encoder / repack / migration helpers and compact snapshot merge
# ---------------------------------------------------------------------------

class V2Encoder:
    """Python encoder mirroring DeltaRecordingWriter's dual-baseline FRM2 state."""

    def __init__(self, compare_compressed: bool = True) -> None:
        self._stateful_count = 0
        self._last_stateful: bytes | None = None
        self._last_stateful_seq = 0
        self._compare_compressed = compare_compressed

    def descriptor(self, seq: int, combat_index: int, event_kind: str, line: bytes,
                   has_snapshot: bool) -> tuple[int, int, bytes]:
        if seq < 1:
            raise ValueError("v2 seq must be 1-based")
        if not 0 <= combat_index <= 0xFFFF:
            raise ValueError("combat_index must fit uint16")
        kind_bytes = event_kind.encode("utf-8")
        if not 1 <= len(kind_bytes) <= 256:
            raise ValueError("event_kind must be 1..256 UTF-8 bytes")
        if not line.endswith(b"\n"):
            raise ValueError("v2 JSON events must end with LF")
        if has_snapshot:
            self._stateful_count += 1
            literal = (self._stateful_count % 128 == 0 or event_kind == "combat_setup"
                       or self._last_stateful is None or len(self._last_stateful) < 64)
            flags = FLAG_KEYFRAME | FLAG_HAS_FULL_SNAPSHOT
            base_seq = 0
            raw_payload = line
            if not literal:
                assert self._last_stateful is not None
                delta = _make_delta_v2(line, self._last_stateful, seq, self._last_stateful_seq)
                if delta is not None:
                    if self._compare_compressed:
                        literal_payload, _ = _choose_codec(line)
                        delta_payload, _ = _choose_codec(delta)
                        use_delta = len(delta_payload) < len(literal_payload)
                    else:
                        use_delta = len(delta) < len(line)
                    if use_delta:
                        flags = FLAG_HAS_FULL_SNAPSHOT | FLAG_DELTA
                        base_seq = self._last_stateful_seq
                        raw_payload = delta
            self._last_stateful = line
            self._last_stateful_seq = seq
            return flags, base_seq, raw_payload
        return FLAG_KEYFRAME, 0, line


def encode_v2_stream_frame(seq: int, combat_index: int, event_kind: str, line: bytes,
                           has_snapshot: bool, encoder: V2Encoder) -> bytes:
    flags, base_seq, raw_payload = encoder.descriptor(seq, combat_index, event_kind, line, has_snapshot)
    payload, codec = _choose_codec(raw_payload)
    return _encode_frm2(flags | (codec << 4), combat_index, seq, base_seq,
                        event_kind.encode("utf-8"), payload)


def encode_v2_inner_frame(seq: int, combat_index: int, event_kind: str, line: bytes,
                          has_snapshot: bool, encoder: V2Encoder) -> bytes:
    flags, base_seq, raw_payload = encoder.descriptor(seq, combat_index, event_kind, line, has_snapshot)
    return _encode_frm2(flags, combat_index, seq, base_seq,
                        event_kind.encode("utf-8"), raw_payload)


def write_v2_stream(lines: Iterator[bytes], output: BinaryIO,
                    digests: list[bytes] | None = None) -> int:
    encoder = V2Encoder()
    count = 0
    output.write(V2_MAGIC)
    last_seq = 0
    for line in lines:
        seq, combat, kind, has_snapshot = _line_meta(line)
        if seq <= last_seq:
            raise ValueError(f"non-increasing source sequence at seq={seq}")
        if digests is not None:
            digests.append(hashlib.sha256(line).digest())
        output.write(encode_v2_stream_frame(seq, combat, kind, line, has_snapshot, encoder))
        last_seq = seq
        count += 1
    return count


def repack_v2(src: Path, dst: Path, digests: list[bytes] | None = None) -> dict:
    """Repack any readable recording into a BLK2-bounded *.sts2rec with IDX2."""
    encoder = V2Encoder(compare_compressed=False)
    blocks: list[list[int]] = []
    combats: dict[str, list[int]] = {}
    combats_meta: list[dict] = []
    header: dict | None = None
    state = {"keys": [], "combats": combats, "last": -1, "header": None,
             "combats_meta": combats_meta, "active": None, "active_meta": None}
    current_frames: list[bytes] = []
    current_stateful_count = 0
    current_meta: dict = {}

    with dst.open("xb") as out:
        out.write(V2_MAGIC)

        def flush_block() -> None:
            nonlocal encoder, current_frames, current_stateful_count, current_meta
            if not current_frames:
                return
            inner = b"".join(current_frames)
            offset = out.tell()
            header_bytes = _encode_blk2(
                current_meta["combat_index"], current_meta["first_seq"],
                current_meta["last_seq"], current_meta["event_count"], inner)
            out.write(header_bytes)
            blocks.append([offset, current_meta["first_seq"], current_meta["last_seq"],
                           current_meta["event_count"], current_meta["combat_index"]])
            current_frames = []
            current_stateful_count = 0
            encoder = V2Encoder(compare_compressed=False)
            current_meta = {}

        last_seq = 0
        event_total = 0
        for line in recording_lines(src):
            seq, combat, kind, has_snapshot = _line_meta(line)
            if seq <= last_seq:
                raise ValueError(f"non-increasing source sequence at seq={seq}")
            if digests is not None:
                digests.append(hashlib.sha256(line).digest())
            if current_frames and (kind == "combat_setup" or (has_snapshot and current_stateful_count >= 128)):
                flush_block()
            flags, _base_seq, _raw = encoder.descriptor(seq, combat, kind, line, has_snapshot)
            if has_snapshot:
                current_stateful_count += 1
            inner_frame = _encode_frm2(flags, combat, seq, _base_seq, kind.encode("utf-8"), _raw)
            if not current_frames:
                current_meta = {"combat_index": combat, "first_seq": seq, "last_seq": seq, "event_count": 1}
            else:
                current_meta["last_seq"] = seq
                current_meta["event_count"] += 1
            current_frames.append(inner_frame)
            last_seq = seq
            event_total += 1
            if header is None:
                event = _event(line)
                header = _header_from_event(event)
                state["header"] = header
            if kind == "combat_setup" or (state["active"] is not None and state["active"] == combat):
                event = _event(line) if kind == "combat_setup" else None
                if event is not None:
                    _update_index_event(state, event, None, key=False)
                else:
                    state["last"] = seq
                    if state["active"] is not None and state["active"] == combat:
                        state["combats"][str(combat)][1] = seq
                        meta = state["active_meta"]
                        if meta is not None:
                            meta["end_seq"] = seq
                            if seq != meta["start_seq"]:
                                meta["event_count"] += 1
                            if kind == "combat_ended":
                                state["active"] = None
                                state["active_meta"] = None
            else:
                state["last"] = seq
        flush_block()
        header = header or _empty_header()
        header["combats_meta"] = combats_meta
        index_data = {
            "format": "v2-blk2", "header": header, "combats": combats,
            "last": last_seq, "keys": [], "blocks": blocks,
        }
        _write_idx2(out, index_data)
    return {"events": event_total, "blocks": len(blocks), "header": header}


def export_ndjson(path: Path, out: Path, recover: bool = False) -> int:
    count = 0
    with out.open("xb") as dest:
        try:
            try:
                for line in recording_lines(path):
                    dest.write(line)
                    count += 1
            except EOFError as exc:
                if not recover or count == 0:
                    raise
                print(f"Warning: {exc}; recovered only the verified prefix", file=sys.stderr)
        except BaseException:
            dest.close()
            out.unlink(missing_ok=True)
            raise
    return count


def merge_compact_snapshot(snapshot: dict, base_run_state: dict | None) -> dict:
    """Merge a combat_dynamic RunState view onto the latest full RunState snapshot."""
    run = snapshot.get("run_state")
    if not isinstance(run, dict):
        raise ValueError("missing run_state")
    mode = run.get("run_state_mode")
    if mode in (None, "full"):
        return snapshot
    if mode != "combat_dynamic":
        raise ValueError(f"unknown run_state_mode: {mode}")
    if not isinstance(base_run_state, dict):
        raise ValueError("compact run_state requires a full snapshot base")
    merged = dict(base_run_state)
    merged.update({key: value for key, value in run.items() if key not in ("players", "run_state_mode")})
    merged["run_state_mode"] = "full"
    base_players = base_run_state.get("players") or []
    dynamic_players = run.get("players")
    if not isinstance(dynamic_players, list):
        raise ValueError("missing compact player list")
    if len(dynamic_players) != len(base_players):
        raise ValueError("compact player count mismatch")
    merged_players = []
    for index, dyn in enumerate(dynamic_players):
        if not isinstance(dyn, dict):
            raise ValueError("invalid compact player")
        base = None
        slot = dyn.get("slot_index")
        if isinstance(slot, int) and 0 <= slot < len(base_players):
            base = base_players[slot]
        if base is None:
            for candidate in base_players:
                if isinstance(candidate, dict) and candidate.get("net_id") == dyn.get("net_id"):
                    base = candidate
                    break
        if base is None:
            raise ValueError("compact player missing from full snapshot")
        player = dict(base)
        player.update(dyn)
        merged_players.append(player)
    merged["players"] = merged_players
    return {**snapshot, "run_state": merged}


def combat_setup_snapshot(path: Path, combat_index: int) -> dict:
    start, _end = combat_bounds(path, combat_index)
    line = next(recording_range(path, start, start), None)
    if line is None:
        raise ValueError(f"missing combat_setup at seq={start}")
    event = _event(line)
    if event.get("event_kind") != "combat_setup":
        raise ValueError(f"seq {start} is not combat_setup")
    snapshot = event.get("state_snapshot")
    if not isinstance(snapshot, dict):
        raise ValueError("combat_setup has no snapshot")
    return snapshot


def main() -> None:
    if len(sys.argv) >= 2 and sys.argv[1] == "repack":
        parser = argparse.ArgumentParser(prog="recording.py repack")
        parser.add_argument("archive", type=Path)
        parser.add_argument("out", type=Path)
        args = parser.parse_args(sys.argv[2:])
        result = repack_v2(args.archive, args.out)
        print(f"{args.out}: {result['events']} records, {result['blocks']} blocks")
        return
    if len(sys.argv) >= 2 and sys.argv[1] == "export-ndjson":
        parser = argparse.ArgumentParser(prog="recording.py export-ndjson")
        parser.add_argument("archive", type=Path)
        parser.add_argument("out", type=Path)
        parser.add_argument("--recover", action="store_true")
        args = parser.parse_args(sys.argv[2:])
        count = export_ndjson(args.archive, args.out, args.recover)
        print(f"{args.out}: {count} records")
        return

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--out", type=Path, help="New file; defaults to the adjacent .full.ndjson")
    mode.add_argument("--index", action="store_true", help="构建或复用随机访问索引")
    mode.add_argument("--seek", type=int, metavar="SEQ", help="从指定事件序号输出完整 NDJSON 到标准输出")
    parser.add_argument("--count", type=int, help="配合 --seek 输出的事件数（默认 1）")
    parser.add_argument("--recover", action="store_true", help="Keep complete records before an interrupted final member")
    args = parser.parse_args()
    if args.count is not None and (args.seek is None or args.count < 1):
        parser.error("--count 必须为正整数并配合 --seek 使用")
    if args.recover and (args.index or args.seek is not None):
        parser.error("--recover 仅用于还原完整录制")
    if args.index:
        with args.archive.open("rb") as stream:
            index = _index(args.archive, stream)
        print(f"关键帧 {len(index.keys)}，战斗 {len(index.combats)}，末尾序号 {index.last}")
        return
    if args.seek is not None:
        if args.seek < 0:
            parser.error("--seek 不能为负数")
        lines = recording_range(args.archive, args.seek)
        first = next(lines, None)
        if first is None or _event(first)["seq"] != args.seek:
            parser.error(f"未找到事件 seq={args.seek}")
        sys.stdout.buffer.write(first)
        for line in islice(lines, (args.count or 1) - 1):
            sys.stdout.buffer.write(line)
        return
    if args.archive.name.endswith((".ndjson",)):
        parser.error(f"expected a {DELTA_SUFFIX}, {XZ_SUFFIX} or {STS2REC_SUFFIX} recording")
    out = args.out
    if out is None:
        base = args.archive.name
        for suffix in (".xz", DELTA_SUFFIX, STS2REC_SUFFIX):
            if base.endswith(suffix):
                base = base.removesuffix(suffix)
                break
        out = args.archive.with_name(base + ".full.ndjson")
    count = export_ndjson(args.archive, out, args.recover)
    print(f"{out}: {count} records")


if __name__ == "__main__":
    main()
