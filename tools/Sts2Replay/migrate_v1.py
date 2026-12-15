"""One-time lossless conversion from v1 NDJSON recordings to sts2.rec.v2."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

if __package__:
    from . import recording
else:
    import recording


def migrate(source: Path, destination: Path, *, repack: bool = False) -> dict:
    """Write a new .sts2rec and verify every event's original bytes by SHA-256."""
    if destination.exists():
        raise FileExistsError(f"destination already exists: {destination}")
    digests: list[bytes] = []
    created = False
    try:
        created = True
        if repack:
            stats = recording.repack_v2(source, destination, digests)
            events = int(stats["events"])
            blocks = int(stats["blocks"])
        else:
            with destination.open("xb") as out:
                events = recording.write_v2_stream(recording.recording_lines(source), out, digests)
            blocks = 0
        if events != len(digests):
            raise ValueError(f"event count mismatch during migration: {events} != {len(digests)}")
        verified = 0
        for line in recording.recording_lines(destination):
            if verified >= len(digests):
                raise ValueError("destination has more events than the source")
            if hashlib.sha256(line).digest() != digests[verified]:
                raise ValueError(f"byte verification failed at event index {verified + 1}")
            verified += 1
        if verified != len(digests):
            raise ValueError(f"destination has fewer events than the source: {verified} != {len(digests)}")
        return {
            "source": str(source),
            "destination": str(destination),
            "format": "BLK2" if repack else "FRM2",
            "events": events,
            "verified_events": verified,
            "blocks": blocks,
            "source_bytes": source.stat().st_size,
            "output_bytes": destination.stat().st_size,
            "verified_sha256": True,
        }
    except BaseException:
        if created:
            destination.unlink(missing_ok=True)
        raise


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--repack", action="store_true",
                        help="emit a self-contained BLK2 chunked archive with IDX2")
    args = parser.parse_args(argv)
    try:
        result = migrate(args.archive, args.out, repack=args.repack)
    except (OSError, ValueError, EOFError) as exc:
        print(exc, file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
