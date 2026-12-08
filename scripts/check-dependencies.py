#!/usr/bin/env python3
import json
from pathlib import Path
import re
import sys


def extract_github_repos(text: str) -> set[str]:
    matches = re.findall(
        r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?(?:[\s\"')}\],]|$)",
        text,
    )
    return {m.lower() for m in matches}


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    resolved_path = root / "Packages/NovelCore/Package.resolved"
    package_swift_path = root / "Packages/NovelCore/Package.swift"
    project_yml_path = root / "project.yml"

    declared_core_repos = extract_github_repos(
        package_swift_path.read_text(encoding="utf-8")
    )
    declared_app_repos = extract_github_repos(
        project_yml_path.read_text(encoding="utf-8")
    )
    declared_repos = declared_core_repos | declared_app_repos

    if not resolved_path.is_file():
        print(f"ERROR: missing {resolved_path}", file=sys.stderr)
        return 1

    resolved_data = json.loads(resolved_path.read_text(encoding="utf-8"))
    pins = resolved_data.get("pins", [])
    resolved_repos: set[str] = set()
    for pin in pins:
        location = str(pin.get("location", ""))
        resolved_repos |= extract_github_repos(location)

    missing_in_resolved = declared_repos - resolved_repos
    if missing_in_resolved:
        print(
            "ERROR: SwiftPM dependencies missing from Packages/NovelCore/Package.resolved: "
            + ", ".join(sorted(missing_in_resolved)),
            file=sys.stderr,
        )
        return 1

    all_third_party_repos = declared_repos | resolved_repos

    spec_files = [
        spec_file
        for spec_file in [
            root / ".trellis/spec/app/directory-structure.md",
            root / ".trellis/spec/core/directory-structure.md",
        ]
        if spec_file.is_file()
    ]
    if spec_files:
        spec_texts = "\n".join(
            spec_file.read_text(encoding="utf-8").lower() for spec_file in spec_files
        )
        missing_in_specs = {r for r in all_third_party_repos if r not in spec_texts}
        if missing_in_specs:
            print(
                "ERROR: Third-party SwiftPM dependencies not registered in .trellis/spec/*/directory-structure.md: "
                + ", ".join(sorted(missing_in_specs)),
                file=sys.stderr,
            )
            return 1

    ack_candidates = [
        root / "App/Sources/Features/Settings/AcknowledgementItem.swift",
        root / "App/Sources/Features/Settings/AcknowledgementsView.swift",
    ]
    existing_ack_files = [p for p in ack_candidates if p.is_file()]
    if existing_ack_files:
        ack_text = "\n".join(
            p.read_text(encoding="utf-8").lower() for p in existing_ack_files
        )
        missing_in_ack = {r for r in all_third_party_repos if r not in ack_text}
        if missing_in_ack:
            print(
                "ERROR: Third-party SwiftPM dependencies missing from in-app acknowledgements: "
                + ", ".join(sorted(missing_in_ack)),
                file=sys.stderr,
            )
            return 1
        print(
            f"OK: {len(all_third_party_repos)} third-party SwiftPM packages verified in specs and in-app acknowledgements."
        )
    else:
        print(
            f"OK: {len(all_third_party_repos)} third-party SwiftPM packages verified in Package.resolved and specs "
            "(in-app AcknowledgementItem.swift not yet present)."
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
