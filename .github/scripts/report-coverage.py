#!/usr/bin/env python3
"""从 Xcode .xcresult 提取 NovelCore 与 NovelNative 覆盖率汇总及核心文件明细。

用法：
  python3 .github/scripts/report-coverage.py build/TestResults.xcresult
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys

# 重点关注的 NovelCore 协议、计费、元数据、参考图与流式核心文件
KEY_CORE_FILES = (
    "ImageGenerationRequest.swift",
    "ImageGenerationParams.swift",
    "AnlasCalculator.swift",
    "NovelImageModel.swift",
    "DirectorReference.swift",
    "PreciseReferenceBucket.swift",
    "PreciseReferenceDocument.swift",
    "EnhanceGeometry.swift",
    "OfficialNovelAIService.swift",
    "SSELineParser.swift",
    "NovelImageMetadataParser.swift",
    "VibeTransferDocument.swift",
    "PromptTagParser.swift",
)


def fmt_pct(ratio: float) -> str:
    return f"{ratio * 100:.2f}%"


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print("用法：python3 .github/scripts/report-coverage.py <xcresult-path>", file=sys.stderr)
        return 2

    xcresult = Path(argv[0])
    if not xcresult.exists():
        print(f"ERROR: 未找到测试结果包：{xcresult}", file=sys.stderr)
        return 1

    # 1. 打印 Apple 官方精简目标摘要表，便于日志直观浏览
    summary_proc = subprocess.run(
        ["xcrun", "xccov", "view", "--report", "--only-targets", str(xcresult)],
        check=True,
        capture_output=True,
        text=True,
    )
    print(summary_proc.stdout.strip())

    # 2. 解析完整 JSON 构造 Markdown 表格并输出关键 NovelCore 文件明细
    json_proc = subprocess.run(
        ["xcrun", "xccov", "view", "--report", "--json", str(xcresult)],
        check=True,
        capture_output=True,
        text=True,
    )
    report = json.loads(json_proc.stdout)
    targets = report.get("targets", [])

    md_lines: list[str] = [
        "## Code Coverage Report",
        "",
        "| Target | Files | Covered / Executable Lines | Line Coverage |",
        "|---|---:|---:|---:|",
    ]
    core_files_by_name: dict[str, dict[str, object]] = {}

    for target in targets:
        name = str(target.get("name", ""))
        files = target.get("files", [])
        covered = int(target.get("coveredLines", 0))
        executable = int(target.get("executableLines", 0))
        cov = float(target.get("lineCoverage", 0.0))
        md_lines.append(
            f"| `{name}` | {len(files)} | {covered:,} / {executable:,} | **{fmt_pct(cov)}** |"
        )
        if name == "NovelCore":
            for file_entry in files:
                file_name = Path(str(file_entry.get("path", file_entry.get("name", "")))).name
                core_files_by_name[file_name] = file_entry

    if core_files_by_name:
        md_lines.extend(
            [
                "",
                "### NovelCore 核心协议与计费文件明细",
                "",
                "| File | Covered / Executable Lines | Line Coverage |",
                "|---|---:|---:|",
            ]
        )
        for file_name in KEY_CORE_FILES:
            entry = core_files_by_name.get(file_name)
            if not entry:
                continue
            covered = int(entry.get("coveredLines", 0))
            executable = int(entry.get("executableLines", 0))
            cov = float(entry.get("lineCoverage", 0.0))
            md_lines.append(
                f"| `{file_name}` | {covered:,} / {executable:,} | {fmt_pct(cov)} |"
            )

    markdown = "\n".join(md_lines) + "\n"
    print("\n" + markdown)

    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary:
        with open(step_summary, "a", encoding="utf-8") as fh:
            fh.write(markdown)

    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
