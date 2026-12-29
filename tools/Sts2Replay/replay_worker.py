"""Bounded, line-oriented JSON transport for a persistent sts2sim subprocess."""

from __future__ import annotations

import json
import os
import select
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Any

Record = dict[str, Any]
ROOT = Path(__file__).resolve().parents[2]
DEFAULT_TIMEOUT_SEC = 30.0


def executable_path() -> Path:
    executable = ROOT / ".lake" / "build" / "bin" / "sts2sim"
    if not executable.is_file():
        raise RuntimeError(f"prebuilt Lean replay worker unavailable at {executable}; run `lake build sts2sim` first")
    return executable


@contextmanager
def driver(timeout_sec: float | None = DEFAULT_TIMEOUT_SEC):
    """Persistent prebuilt `sts2sim --worker` process with bounded pipe reads/writes."""
    executable = executable_path()
    try:
        process = subprocess.Popen([str(executable), "--worker"], cwd=ROOT,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, bufsize=0)
    except OSError as exc:
        raise RuntimeError(f"cannot start prebuilt Lean replay worker at {executable}; run `lake build sts2sim` first") from exc
    try:
        yield _requester(process, timeout_sec)
    finally:
        _close(process)


def _terminate(process: subprocess.Popen) -> None:
    try:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=2)
    except (OSError, subprocess.TimeoutExpired):
        pass


def _stderr_text(process: subprocess.Popen, wait: float = 0.2) -> str:
    if process.stderr is None:
        return ""
    fd = process.stderr.fileno()
    chunks: list[bytes] = []
    deadline = time.monotonic() + wait
    try:
        while True:
            remaining = max(0.0, deadline - time.monotonic())
            ready, _, _ = select.select([fd], [], [], remaining)
            if not ready:
                break
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
            if time.monotonic() >= deadline:
                break
    except (BlockingIOError, OSError):
        pass
    return b"".join(chunks).decode("utf-8", errors="replace").strip()


def _requester(process: subprocess.Popen, timeout_sec: float | None):
    for stream in (process.stdin, process.stdout, process.stderr):
        if stream is not None:
            try:
                os.set_blocking(stream.fileno(), False)
            except OSError:
                pass
    stdout_buffer = bytearray()

    def remaining(deadline: float | None, operation: str) -> float | None:
        if deadline is None:
            return None
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while {operation}")
        return left

    def write_line(data: bytes, deadline: float | None) -> None:
        assert process.stdin is not None
        fd = process.stdin.fileno()
        view = memoryview(data)
        while view:
            left = remaining(deadline, "writing request")
            _, writable, _ = select.select([], [fd], [], left)
            if not writable:
                raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while writing request")
            try:
                written = os.write(fd, view)
            except BlockingIOError:
                continue
            except (BrokenPipeError, OSError) as exc:
                raise RuntimeError("Lean replay worker closed unexpectedly") from exc
            if written <= 0:
                raise RuntimeError("Lean replay worker closed unexpectedly")
            view = view[written:]

    def read_line(deadline: float | None) -> bytearray | None:
        assert process.stdout is not None
        fd = process.stdout.fileno()
        offset = 0
        while True:
            newline = stdout_buffer.find(b"\n", offset)
            if newline != -1:
                line = stdout_buffer[:newline]
                del stdout_buffer[:newline + 1]
                return line
            offset = len(stdout_buffer)
            left = remaining(deadline, "reading response")
            readable, _, _ = select.select([fd], [], [], left)
            if not readable:
                raise TimeoutError(f"Lean replay worker timed out after {timeout_sec:.1f}s while reading response")
            try:
                chunk = os.read(fd, 65536)
            except BlockingIOError:
                continue
            except OSError as exc:
                raise RuntimeError("Lean replay worker closed unexpectedly") from exc
            if not chunk:
                return None
            stdout_buffer.extend(chunk)

    def run(request: Record) -> Record:
        payload = (json.dumps(request, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        deadline = None if timeout_sec is None else time.monotonic() + timeout_sec
        try:
            write_line(payload, deadline)
            raw = read_line(deadline)
        except (TimeoutError, RuntimeError):
            _terminate(process)
            raise
        if raw is None:
            stderr = _stderr_text(process)
            _terminate(process)
            raise RuntimeError(f"Lean replay worker unavailable; run `lake build sts2sim` first. {stderr}".strip())
        line = raw.decode("utf-8", errors="replace").strip()
        if not line.startswith("{"):
            raise RuntimeError(f"Lean replay unavailable; build Sts2Sim first. {line}")
        return json.loads(line)

    return run


def _close(process: subprocess.Popen) -> None:
    try:
        if process.stdin is not None:
            process.stdin.close()
    except OSError:
        pass
    try:
        process.wait(timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        _terminate(process)
    for stream in (process.stdout, process.stderr):
        if stream is not None:
            try:
                stream.close()
            except OSError:
                pass
