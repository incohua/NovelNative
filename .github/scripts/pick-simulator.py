#!/usr/bin/env python3
"""为当前激活 Xcode 选择最匹配的可用 iOS 26+ 模拟器 UDID。"""

import argparse
import json
import re
import subprocess
import sys


def parse_version(text: str) -> tuple[int, int, int]:
    parts = [int(p) for p in re.findall(r"\d+", text)[:3]]
    while len(parts) < 3:
        parts.append(0)
    return (parts[0], parts[1], parts[2])


def detect_sdk_version() -> tuple[int, int, int]:
    proc = subprocess.run(
        ["xcodebuild", "-version", "-sdk", "iphonesimulator", "SDKVersion"],
        capture_output=True,
        text=True,
        check=True,
    )
    return parse_version(proc.stdout.strip())


def main() -> int:
    parser = argparse.ArgumentParser(description="Pick best compatible iOS Simulator UDID")
    parser.add_argument("--prefer-name", default="iPhone 17")
    args = parser.parse_args()

    sdk_ver = detect_sdk_version()
    sim_proc = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "-j"],
        capture_output=True,
        text=True,
        check=True,
    )
    devices_by_runtime = json.loads(sim_proc.stdout).get("devices", {})

    candidates: list[tuple] = []
    for runtime, devices in devices_by_runtime.items():
        match = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?", runtime)
        if not match:
            continue
        runtime_ver = (
            int(match.group(1)),
            int(match.group(2)),
            int(match.group(3) or 0),
        )
        if runtime_ver[0] < 26:
            continue

        is_compatible = runtime_ver <= sdk_ver
        compat_rank = 0 if is_compatible else 1
        ver_rank = (
            (-runtime_ver[0], -runtime_ver[1], -runtime_ver[2])
            if is_compatible
            else (runtime_ver[0], runtime_ver[1], runtime_ver[2])
        )

        for dev in devices:
            if not dev.get("isAvailable"):
                continue
            name = str(dev.get("name", ""))
            udid = str(dev.get("udid", ""))
            if not udid:
                continue
            if name == args.prefer_name:
                name_rank = 0
            elif "iPhone" in name:
                name_rank = 1
            else:
                name_rank = 2
            state_rank = 0 if dev.get("state") == "Booted" else 1
            candidates.append((compat_rank, ver_rank, name_rank, state_rank, name, udid))

    if not candidates:
        print(
            f"ERROR: No available iOS 26+ simulator found (SDK {sdk_ver[0]}.{sdk_ver[1]}).",
            file=sys.stderr,
        )
        return 1

    candidates.sort()
    print(candidates[0][5])
    return 0


if __name__ == "__main__":
    sys.exit(main())
