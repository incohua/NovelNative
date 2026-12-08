<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Dark.png">
  <source media="(prefers-color-scheme: light)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png">
  <img src="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png" alt="NovelNative App Icon" width="120">
</picture>

# NovelNative

**Native SwiftUI iOS 26+ Client for NovelAI Image Generation**

[简体中文](README.md) · English

[![iOS 26+](https://img.shields.io/badge/iOS-26.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](project.yml)
[![Swift 6](https://img.shields.io/badge/Swift-6.0%20%2F%206.2-F05138?style=flat-square&logo=swift&logoColor=white)](Packages/NovelCore/Package.swift)
[![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/License-PolyForm--Noncommercial--1.0.0-6E56CF?style=flat-square)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/incohua/novelnative/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/incohua/novelnative/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/incohua/novelnative?style=flat-square)](https://github.com/incohua/novelnative/releases)

> Unofficial third-party client with no affiliation or endorsement from NovelAI (Anlatan). Usage of official services is subject to the [NovelAI Terms of Service](https://novelai.net/terms).

</div>

---

## Screenshots

| Light Mode (Simplified Chinese) | Dark Mode (Simplified Chinese) | English UI |
| :---: | :---: | :---: |
| <img src="docs/assets/screenshot-generate-light.png" alt="Light Mode" width="240"> | <img src="docs/assets/screenshot-generate-dark.png" alt="Dark Mode" width="240"> | <img src="docs/assets/screenshot-generate-en.png" alt="English Mode" width="240"> |

---

## Features

- **Modern NovelAI Models & Full Workflow**
  - Native support for **NovelAI Diffusion V4.5 / V5** (`Full` / `Curated`, V5 `Medium` effort, and `Anime` / `Furry` modes).
  - Text-to-image, Img2Img, `PencilKit`-powered Inpainting, multi-character prompts with spatial coordinates, Vibe Transfer, and Director Reference.
  - Progressive SSE streaming preview, local Anlas cost estimation, Director Tools (Line Art, Sketch, Remove Background, Emotion, Declutter, Colorize, 4x Upscale), and background `URLSession` generation recovery.
- **Multi-Endpoint Support**
  - Works with the **official NovelAI API**, NovelAI-compatible third-party relays, and **OpenAI Images (`/v1/images/generations`)** compatible endpoints.
  - Seamless profile switching, zero-cost connection probing, and configurable per-client request timeouts.
- **Bilingual Prompt Engineering & AI Tools**
  - Switch effortlessly between **Text View** and interactive **Tag Chip View** with quick weight adjustments, plus a dedicated **Recipes** tab to save reusable style presets with paired Vibe references.
  - Built-in offline SQLite FTS5 Danbooru tag catalog with optional SHA-256-verified downloadable **Full Catalog / Chinese Dictionary / Co-occurrence** packs and optional online Danbooru suggestions.
  - OpenAI-compatible **AI Magic Prompt** actions (Generate, Refine & Polish, Simplify) and multi-engine Chinese-to-English tag translation (Apple On-Device Translation, Bing, Google, Baidu, and LLM).
- **Native Photos-Style Gallery**
  - High-performance `UICollectionView` + `Nuke` async thumbnail pipeline with pinch-to-zoom grid density, Day/Month/All timeline grouping, floating date pill, and bilingual/#tag search.
  - Swipe-to-select batch actions, batch tagging/favoriting/sharing, lossless Photos export, one-tap parameter reuse, and `.navigationTransition(.zoom)` lightbox viewer.
- **Privacy-First Architecture & Bilingual UI**
  - API tokens are stored exclusively in the iOS **Keychain** with zero ads, zero telemetry, and secret-free logging; includes a one-tap **Export Sanitized Diagnostics** sheet under **Settings → About**.
  - Full **English (`en`)** and **Simplified Chinese (`zh-Hans`)** localization across iPhone and iPad.

---

## Installation

### Option 1: AltStore / SideStore Source (Recommended)

1. Add this source URL in AltStore or SideStore:

   ```text
   https://github.com/incohua/novelnative/releases/latest/download/source.json
   ```

2. Install or update **NovelNative** (requires **iOS / iPadOS 26.0+**).

### Option 2: Sideload via GitHub Releases

1. Download the latest `NovelNative-<version>.ipa` and matching `.sha256` file from [GitHub Releases](https://github.com/incohua/novelnative/releases).
2. Verify checksum integrity before signing and installing:

   ```sh
   shasum -a 256 -c NovelNative-*.ipa.sha256
   ```

### Option 3: Build from Source

**Requirements**: macOS 15.6+, Xcode 26.3 (iOS 26.0+ SDK), `mise` (for pinned `XcodeGen`).

```sh
git clone https://github.com/incohua/novelnative.git
cd novelnative
make bootstrap   # Install XcodeGen via mise and enable .githooks/
make open        # Generate NovelNative.xcodeproj from project.yml and open Xcode
```

> Select your own Apple Developer Team under **Signing & Capabilities** in Xcode before deploying to a physical device. Do not commit `.xcodeproj`; edit [project.yml](project.yml) and run `make generate` instead.

---

## Bug Reports, Diagnostics & Security

- **Report Issues & Feature Requests**: Open **Settings → About → Report a Bug / Feature Request** in-app to launch a pre-filled GitHub form containing only non-sensitive environment metadata (app version, iOS version, device model, install channel, and coarse endpoint type).
- **Export Sanitized Diagnostics**: Open **Settings → About → Export Sanitized Diagnostics** to assemble a local plain-text report combining recent app logs and `MetricKit` crash/hang summaries with API tokens, keys, auth headers, and custom server URLs automatically redacted.
- **Community & Q&A**: Join [GitHub Discussions](https://github.com/incohua/novelnative/discussions).
- **Security Vulnerabilities**: Do **not** open public issues for security bugs. Follow [SECURITY.md](SECURITY.md) to report privately via GitHub Security Advisories.

---

## Developer Commands

| Command | Purpose | Requires Xcode |
| --- | --- | --- |
| `make bootstrap` | Install pinned `XcodeGen` and configure `.githooks/` | No |
| `make hooks` | Enable local `.githooks/` pre-commit & commit-msg checks | No |
| `make generate` | Generate `NovelNative.xcodeproj` from `project.yml` | No |
| `make format` | Format all Swift sources with `.swift-format` | No |
| `make lint` | Run strict Swift formatting & lint checks | No |
| `make core-test` | Run `Packages/NovelCore` unit tests | No |
| `make check-deps` | Verify SwiftPM specs & in-app acknowledgements match | No |
| `make check` | Minimum pre-commit check (`lint` + `core-test` + `check-deps`) | No |
| `make build` | Build the iOS app target | Yes |
| `make test` | Run all App and Core unit tests | Yes |
| `make ui-test` | Build and run Maestro UI tests on simulator | Yes |

---

## Project Layout

```text
App/                  SwiftUI app (iOS 26+), feature models, design tokens, services, shared UI components & l10n
Packages/NovelCore/   Cross-platform SwiftPM core: networking, OpenAPI contracts, storage, tags & translation
docs/                 Roadmap, API contract docs & showcase assets
scripts/              AltStore source.json generator & dependency consistency checker
.githooks/            Local pre-commit and commit-msg quality gates
project.yml           Single source of truth for XcodeGen
```

- Contributing guide: [CONTRIBUTING.md](CONTRIBUTING.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)
- Security policy: [SECURITY.md](SECURITY.md)
- Roadmap: [docs/roadmap.md](docs/roadmap.md)

---

## License & Acknowledgements

- Licensed under the **PolyForm Noncommercial License 1.0.0** (see [LICENSE](LICENSE)).
- Built with great open-source packages and community datasets:
  - **Libraries**: [`kean/Nuke`](https://github.com/kean/Nuke) · [`groue/GRDB.swift`](https://github.com/groue/GRDB.swift) · [`weichsel/ZIPFoundation`](https://github.com/weichsel/ZIPFoundation) · [`MacPaw/OpenAI`](https://github.com/MacPaw/OpenAI) · [`apple/swift-openapi-runtime`](https://github.com/apple/swift-openapi-runtime) · [`apple/swift-http-types`](https://github.com/apple/swift-http-types)
  - **Tag Data Sources**: [`Aaalice233/Aaalice_NAI_Launcher`](https://github.com/Aaalice233/Aaalice_NAI_Launcher) · [`ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table`](https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table) · [`newtextdoc1111/danbooru-tag-csv`](https://github.com/newtextdoc1111/danbooru-tag-csv) · [Danbooru](https://danbooru.donmai.us)
