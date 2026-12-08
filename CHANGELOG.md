# Changelog

All notable changes to **NovelNative** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0-beta.1] - 2026-12-08

First public beta release of **NovelNative**, a native iOS 26+ & iPadOS 26+ SwiftUI client for NovelAI image generation and compatible third-party services.

### Added

- **NovelAI V4.5 & V5 Image Generation**:
  - Full support for NovelAI V4.5 (Curated / Full) and V5 (Full / Full Medium) with streaming SSE progress previews, four-mode seed controls (`Random` / `Lock` / `+1` / `−1`), live Anlas cost estimation, periodic V5 quota ring (`QuotaRingView`), and iOS background `URLSession` generation recovery.
  - Multi-character creation supporting up to 22 characters on V5 with freeform coordinate positioning, inline `|` syntax parsing, transparent background mode, Background dataset mode, and automatic quoted `Text:` rendering.
  - Precise Reference (V5 character / style / mixed matrices, 97-bucket aspect mapping, official `reference_images.zip` import/export) and Multivibe Transfer (up to 16 `.naiv4vibe` / `.naiv4vibebundle` items with per-item region mask editor and pre-encoded vector caching).
  - Full-screen dark creation canvases for Inpainting (pinch-to-zoom, mask brush, Focused Inpainting), PencilKit Sketch & Outpainting, Enhance / V5 Max Enhance, 4× Upscale, and Director Tools.
- **Prompt Workbench, Bilingual Tag Catalog & AI Assistance**:
  - Dual text / tag-chip prompt editor with drag reordering, temporary tag disabling, numeric weight adjustment, token meter, and floating bilingual suggestion strip backed by an offline Danbooru FTS5 SQLite catalog, optional full catalog / Chinese dictionary / co-occurrence data packs, and Danbooru online fallback.
  - Multi-engine prompt translation (Apple native on-device Translation, Bing, Google, Baidu, and OpenAI-compatible LLM) with automatic fallback.
  - OpenAI-compatible AI Prompt magic transformations (built-in scenarios, reusable custom presets, ad-hoc instructions) and AI Image-to-Prompt (`Img2Prompt`) with catalog tag calibration.
- **Native Photos-Style Gallery & Recipes Hub**:
  - `UICollectionView` continuous gallery grid with pinch-to-zoom density switching, square / aspect-ratio waterfall styles, bilingual search, batch tagging, drag-selection, and native zoom-transition paging lightbox with swipe-up metadata inspection.
  - Dedicated **Recipes** tab combining style prompts, cover artwork, and optional Vibe Transfer attachments, with lossless PNG Recipe Share Cards and `.naiv4vibe` / `.naiv4vibebundle` import/export.
  - Adaptive iPadOS 26 regular-width layout with top tab bar and persistent native `.inspector` workbench.
- **Localization, Privacy & Security**:
  - Full Simplified Chinese (`zh-Hans`) and English (`en`) localization verified by automated bundle and static checks.
  - Keychain-only credential storage (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, non-synchronizable), ephemeral no-disk-cache / no-cookie networking, strict HTTPS & redirect origin protection, SSRF & archive/PNG bomb defenses, and sanitized diagnostics export.
  - Automated GitHub Releases unsigned IPA, dSYM archive, SHA-256 checksum, SLSA provenance attestation, and AltStore / SideStore `source.json` generation.

[Unreleased]: https://github.com/incohua/novelnative/compare/v0.1.0-beta.1...HEAD
[0.1.0-beta.1]: https://github.com/incohua/novelnative/releases/tag/v0.1.0-beta.1
