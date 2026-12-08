#!/usr/bin/env python3
"""校验仓库受控文件卫生，与 .githooks/pre-commit 保持同构拦截。"""

from pathlib import Path
import re
import subprocess
import sys

FORBIDDEN_PATTERNS = [
    (
        re.compile(r"(^|/)[^/]+\.(xcodeproj|xcworkspace)(/|$)"),
        "Xcode 生成工程或工作区目录（应由 make generate 生成）",
    ),
    (
        re.compile(r"(^|/)(DerivedData|\.cache)(/|$)"),
        "本地构建或调试缓存目录",
    ),
    (
        re.compile(r"\.local\.xcconfig$"),
        "本地私有签名配置文件",
    ),
]


def is_forbidden(path: str) -> str | None:
    for pattern, reason in FORBIDDEN_PATTERNS:
        if pattern.search(path):
            return reason
    if re.search(r"(^|/)\.mobilebuildmcp(/|$)", path):
        return "MobileBuildMCP 本地调试缓存文件"
    base_name = path.rsplit("/", 1)[-1]
    if base_name == ".env" or (
        base_name.startswith(".env.") and base_name != ".env.example"
    ):
        return "环境变量敏感文件"
    return None


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=root,
        check=True,
        capture_output=True,
    )
    tracked = [
        entry.decode("utf-8", errors="surrogateescape")
        for entry in result.stdout.split(b"\x00")
        if entry
    ]

    violations: list[tuple[str, str]] = []
    for path in tracked:
        reason = is_forbidden(path)
        if reason is not None:
            violations.append((path, reason))

    if violations:
        print("ERROR: 检测到禁止入库的受控文件：", file=sys.stderr)
        for path, reason in violations:
            print(f"  - {path}（{reason}）", file=sys.stderr)
        return 1

    print(
        f"OK: repository tracked-file hygiene verified ({len(tracked)} tracked files)."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
