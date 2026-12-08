#!/usr/bin/env python3
"""根据 Git 变更路径决定 CI 需要执行的 macOS 构建与测试任务。"""

import argparse
import os
from pathlib import Path
import subprocess
import sys


def write_outputs(run_core: bool, run_app: bool, reason: str) -> None:
    core_str = "true" if run_core else "false"
    app_str = "true" if run_app else "false"
    print(f"CI plan: run_core={core_str}, run_app={app_str} ({reason})")
    output_path = os.environ.get("GITHUB_OUTPUT")
    if output_path:
        with open(output_path, "a", encoding="utf-8") as fh:
            fh.write(f"run_core={core_str}\n")
            fh.write(f"run_app={app_str}\n")


def classify_paths(paths: list[str]) -> tuple[bool, bool, str]:
    core_tests_only = False
    core_affecting = False
    app_only = False
    shared_infra = False

    for path in paths:
        if path.startswith("Packages/NovelCore/Tests/"):
            core_tests_only = True
        elif path.startswith("Packages/NovelCore/Sources/") or path in {
            "Packages/NovelCore/Package.swift",
            "Packages/NovelCore/Package.resolved",
        }:
            core_affecting = True
        elif path.startswith(("App/", "Config/", "maestro/")) or path in {
            "project.yml",
            "mise.toml",
        }:
            app_only = True
        elif path in {"Makefile", ".swift-format"} or path.startswith(
            ("scripts/", ".github/workflows/", ".github/scripts/")
        ):
            shared_infra = True

    run_core = bool(core_tests_only or core_affecting or shared_infra)
    run_app = bool(app_only or core_affecting or shared_infra)

    tags: list[str] = []
    if core_tests_only:
        tags.append("core-tests")
    if core_affecting:
        tags.append("core-sources")
    if app_only:
        tags.append("app")
    if shared_infra:
        tags.append("shared-infra")
    reason = ", ".join(tags) if tags else "docs/metadata-only"
    return run_core, run_app, reason


def main() -> int:
    parser = argparse.ArgumentParser(description="Plan CI jobs from changed paths")
    parser.add_argument("--event-name", required=True)
    parser.add_argument("--ref", default="")
    parser.add_argument("--base-sha", default="")
    parser.add_argument("--head-sha", default="HEAD")
    args = parser.parse_args()

    if (
        args.event_name in {"workflow_call", "workflow_dispatch"}
        or args.ref.startswith("refs/tags/")
        or not args.base_sha
        or set(args.base_sha) == {"0"}
    ):
        write_outputs(True, True, f"full-run:{args.event_name}")
        return 0

    diff_spec = (
        f"{args.base_sha}...{args.head_sha}"
        if args.event_name == "pull_request"
        else f"{args.base_sha}..{args.head_sha}"
    )
    root = Path(__file__).resolve().parents[2]
    proc = subprocess.run(
        ["git", "diff", "--name-only", diff_spec],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        write_outputs(True, True, "git-diff-fallback")
        return 0

    changed = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    run_core, run_app, reason = classify_paths(changed)
    write_outputs(run_core, run_app, f"{len(changed)} files: {reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
