#!/usr/bin/env python3
"""Generate or update an AltStore / SideStore source.json manifest for NovelNative.

Uses Python standard library only. Computes the exact file size and SHA-256
digest of the provided .ipa file and updates (or creates) the target
source.json with the new version placed first (newest-first) as required by
AltStore and SideStore.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
from typing import Any

DEFAULT_SOURCE_NAME = "NovelNative"
DEFAULT_SOURCE_IDENTIFIER = "io.github.incohua.novelnative.source"
DEFAULT_SOURCE_URL = (
    "https://github.com/incohua/novelnative/releases/latest/download/source.json"
)
DEFAULT_REPO_URL = "https://github.com/incohua/novelnative"
DEFAULT_BUNDLE_ID = "io.github.incohua.novelnative"
DEFAULT_DEVELOPER_NAME = "incohua"
DEFAULT_TINT_COLOR = "#5E5CE6"
DEFAULT_MIN_OS_VERSION = "26.0"

DEFAULT_APP_SUBTITLE = "Native iOS client for NovelAI image generation"
DEFAULT_APP_DESCRIPTION = (
    "Source-available, non-commercial native iOS 26+ SwiftUI client for "
    "NovelAI image generation and compatible third-party services."
)


def compute_file_metrics(ipa_path: Path) -> tuple[int, str]:
    """Return (byte_size, lowercase_sha256_hex) for the given .ipa path."""
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA file not found: {ipa_path}")

    digest = hashlib.sha256()
    total_size = 0
    with ipa_path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
            total_size += len(chunk)

    if total_size == 0:
        raise ValueError(f"IPA file is empty: {ipa_path}")

    return total_size, digest.hexdigest()


def normalize_version(raw_version: str) -> str:
    """Strip an optional leading 'v' prefix and validate non-empty version."""
    normalized = raw_version.strip()
    if normalized.startswith(("v", "V")):
        normalized = normalized[1:]
    if not normalized:
        raise ValueError("Version must not be empty.")
    return normalized


def resolve_release_notes(args: argparse.Namespace) -> str:
    """Resolve release notes from inline string or file path."""
    if args.release_notes_file:
        notes_path = Path(args.release_notes_file)
        if not notes_path.is_file():
            raise FileNotFoundError(f"Release notes file not found: {notes_path}")
        return notes_path.read_text(encoding="utf-8").strip()
    return (args.release_notes or "").strip()


def resolve_release_date(raw_date: str | None) -> str:
    """Return an ISO 8601 UTC date/timestamp string."""
    if raw_date:
        return raw_date.strip()
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def build_default_source(source_url: str) -> dict[str, Any]:
    """Create a fresh top-level AltStore / SideStore source manifest."""
    return {
        "name": DEFAULT_SOURCE_NAME,
        "identifier": DEFAULT_SOURCE_IDENTIFIER,
        "subtitle": DEFAULT_APP_SUBTITLE,
        "description": DEFAULT_APP_DESCRIPTION,
        "sourceURL": source_url,
        "website": DEFAULT_REPO_URL,
        "tintColor": DEFAULT_TINT_COLOR,
        "apps": [],
    }


def build_default_app(bundle_id: str, icon_url: str | None) -> dict[str, Any]:
    """Create a fresh app entry inside source['apps']."""
    app: dict[str, Any] = {
        "name": DEFAULT_SOURCE_NAME,
        "bundleIdentifier": bundle_id,
        "developerName": DEFAULT_DEVELOPER_NAME,
        "subtitle": DEFAULT_APP_SUBTITLE,
        "localizedDescription": DEFAULT_APP_DESCRIPTION,
        "tintColor": DEFAULT_TINT_COLOR,
        "category": "graphics",
        "versions": [],
        "appPermissions": {
            "entitlements": [],
            "privacy": {
                "NSPhotoLibraryAddUsageDescription": "保存生成的图像到系统相册",
            },
        },
    }
    if icon_url:
        app["iconURL"] = icon_url
    return app


def update_source_document(
    existing: dict[str, Any] | None,
    *,
    version: str,
    build_version: str,
    date_str: str,
    download_url: str,
    size: int,
    sha256: str,
    release_notes: str,
    min_os_version: str,
    source_url: str,
    bundle_id: str,
    icon_url: str | None,
    max_versions: int | None,
) -> dict[str, Any]:
    """Update (or construct) the AltStore / SideStore source JSON structure."""
    source = dict(existing) if existing else build_default_source(source_url)
    source.setdefault("name", DEFAULT_SOURCE_NAME)
    source.setdefault("identifier", DEFAULT_SOURCE_IDENTIFIER)
    source["sourceURL"] = source_url
    source.setdefault("subtitle", DEFAULT_APP_SUBTITLE)
    source.setdefault("description", DEFAULT_APP_DESCRIPTION)
    source.setdefault("website", DEFAULT_REPO_URL)
    source.setdefault("tintColor", DEFAULT_TINT_COLOR)

    apps = source.get("apps")
    if not isinstance(apps, list):
        apps = []
        source["apps"] = apps

    target_app: dict[str, Any] | None = None
    for entry in apps:
        if isinstance(entry, dict) and entry.get("bundleIdentifier") == bundle_id:
            target_app = entry
            break

    if target_app is None:
        target_app = build_default_app(bundle_id, icon_url)
        apps.append(target_app)
    elif icon_url:
        target_app["iconURL"] = icon_url

    version_entry: dict[str, Any] = {
        "version": version,
        "buildVersion": build_version,
        "date": date_str,
        "localizedDescription": release_notes or f"NovelNative {version} ({build_version})",
        "downloadURL": download_url,
        "size": size,
        "sha256": sha256,
        "minOSVersion": min_os_version,
    }

    existing_versions = target_app.get("versions")
    if not isinstance(existing_versions, list):
        existing_versions = []

    filtered_versions = [
        item
        for item in existing_versions
        if not (
            isinstance(item, dict)
            and str(item.get("version", "")) == version
            and str(item.get("buildVersion", "")) == build_version
        )
    ]

    updated_versions = [version_entry, *filtered_versions]
    if max_versions is not None and max_versions > 0:
        updated_versions = updated_versions[:max_versions]
    target_app["versions"] = updated_versions

    return source


def write_json_atomically(output_path: Path, payload: dict[str, Any]) -> None:
    """Write formatted UTF-8 JSON atomically to output_path."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    serialized = json.dumps(payload, indent=2, ensure_ascii=False) + "\n"

    fd, tmp_name = tempfile.mkstemp(
        prefix=".source-",
        suffix=".json.tmp",
        dir=str(output_path.parent),
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as tmp_file:
            tmp_file.write(serialized)
        os.replace(tmp_name, output_path)
    except Exception:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)
        raise


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Generate or update AltStore / SideStore source.json for NovelNative."
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Marketing version string (e.g. 0.1.0 or v0.1.0).",
    )
    parser.add_argument(
        "--build-version",
        required=True,
        help="CFBundleVersion build number string (e.g. 1).",
    )
    parser.add_argument(
        "--ipa",
        required=True,
        help="Path to the packaged .ipa file (used for size and sha256).",
    )
    parser.add_argument(
        "--download-url",
        required=True,
        help="Direct HTTPS download URL for the .ipa asset.",
    )
    parser.add_argument(
        "--release-notes",
        default="",
        help="Inline release notes text for versions[].localizedDescription.",
    )
    parser.add_argument(
        "--release-notes-file",
        default=None,
        help="Path to a UTF-8 text/markdown file containing release notes.",
    )
    parser.add_argument(
        "--date",
        default=None,
        help="ISO 8601 release timestamp (default: current UTC time).",
    )
    parser.add_argument(
        "--min-os-version",
        default=DEFAULT_MIN_OS_VERSION,
        help=f"Minimum supported iOS version (default: {DEFAULT_MIN_OS_VERSION}).",
    )
    parser.add_argument(
        "--source-url",
        default=DEFAULT_SOURCE_URL,
        help=f"Canonical URL where source.json is hosted (default: {DEFAULT_SOURCE_URL}).",
    )
    parser.add_argument(
        "--bundle-id",
        default=DEFAULT_BUNDLE_ID,
        help=f"App CFBundleIdentifier (default: {DEFAULT_BUNDLE_ID}).",
    )
    parser.add_argument(
        "--icon-url",
        default=None,
        help="Optional HTTPS URL to the app icon PNG.",
    )
    parser.add_argument(
        "--max-versions",
        type=int,
        default=20,
        help="Maximum number of historical versions to retain (default: 20).",
    )
    parser.add_argument(
        "--output",
        required=True,
        help="Output path for source.json (updated in place if it already exists).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    version = normalize_version(args.version)
    build_version = args.build_version.strip()
    if not build_version:
        raise ValueError("Build version must not be empty.")

    download_url = args.download_url.strip()
    if not download_url.startswith("https://"):
        raise ValueError(f"Download URL must use HTTPS: {download_url}")

    size, sha256 = compute_file_metrics(Path(args.ipa))
    release_notes = resolve_release_notes(args)
    date_str = resolve_release_date(args.date)
    output_path = Path(args.output)

    existing: dict[str, Any] | None = None
    if output_path.is_file():
        existing = json.loads(output_path.read_text(encoding="utf-8"))
        if not isinstance(existing, dict):
            raise ValueError(f"Existing source.json is not a JSON object: {output_path}")

    updated = update_source_document(
        existing,
        version=version,
        build_version=build_version,
        date_str=date_str,
        download_url=download_url,
        size=size,
        sha256=sha256,
        release_notes=release_notes,
        min_os_version=args.min_os_version.strip(),
        source_url=args.source_url.strip(),
        bundle_id=args.bundle_id.strip(),
        icon_url=args.icon_url.strip() if args.icon_url else None,
        max_versions=args.max_versions,
    )

    write_json_atomically(output_path, updated)
    print(
        f"Updated {output_path}: {args.bundle_id} {version} ({build_version}), "
        f"size={size} bytes, sha256={sha256}"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)
