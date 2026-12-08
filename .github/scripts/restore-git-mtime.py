#!/usr/bin/env python3
"""按 Git 提交历史恢复受控文件的 mtime，保持 CI 增量构建缓存有效。"""

import os
from pathlib import Path
import subprocess
import sys
import time


def main() -> int:
    started = time.monotonic()
    root = Path(__file__).resolve().parents[2]

    ls_proc = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=root,
        check=True,
        capture_output=True,
    )
    remaining: set[str] = set()
    for raw in ls_proc.stdout.split(b"\x00"):
        if not raw:
            continue
        rel = raw.decode("utf-8", errors="surrogateescape")
        full = root / rel
        if full.exists() and not full.is_symlink():
            remaining.add(rel)

    total = len(remaining)
    if total == 0:
        print("No tracked files to restore.")
        return 0

    proc = subprocess.Popen(
        [
            "git",
            "log",
            "-m",
            "--name-only",
            "--no-color",
            "--pretty=format:%x00__COMMIT__:%ct%x00",
            "-z",
        ],
        cwd=root,
        stdout=subprocess.PIPE,
    )
    assert proc.stdout is not None

    buf = b""
    current_ts: int | None = None
    restored = 0

    try:
        while remaining:
            chunk = proc.stdout.read(65536)
            if not chunk:
                break
            buf += chunk
            parts = buf.split(b"\x00")
            buf = parts.pop()
            for raw in parts:
                token = raw.decode("utf-8", errors="surrogateescape").lstrip("\r\n")
                if not token:
                    continue
                if token.startswith("__COMMIT__:"):
                    current_ts = int(token.split(":", 1)[1])
                elif current_ts is not None and token in remaining:
                    full = root / token
                    try:
                        os.utime(full, (current_ts, current_ts))
                        restored += 1
                    except OSError:
                        pass
                    remaining.discard(token)
                    if not remaining:
                        break
    finally:
        proc.stdout.close()
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()

    elapsed = time.monotonic() - started
    print(f"Restored mtime for {restored}/{total} tracked files in {elapsed:.2f}s.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
