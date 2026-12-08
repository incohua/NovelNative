<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Dark.png">
  <source media="(prefers-color-scheme: light)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png">
  <img src="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png" alt="NovelNative" width="128">
</picture>

# NovelNative

**Native SwiftUI Client for NovelAI Image Generation on iOS 26 & iPadOS 26**

<p>
  <a href="#installation">Install</a> ·
  <a href="#highlights">Highlights</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#building-from-source">Build</a> ·
  <a href="#feedback--security">Security</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

[![Platform](https://img.shields.io/badge/iOS%20%26%20iPadOS-26.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](project.yml)
[![Swift](https://img.shields.io/badge/Swift-6.0%20%2F%206.2-F05138?style=flat-square&logo=swift&logoColor=white)](Packages/NovelCore/Package.swift)
[![CI](https://img.shields.io/github/actions/workflow/status/incohua/novelnative/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/incohua/novelnative/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/incohua/novelnative?style=flat-square&color=30D158)](https://github.com/incohua/novelnative/releases)
[![License](https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0-6E56CF?style=flat-square)](LICENSE)

<sub>Unofficial third-party client with no affiliation or endorsement from NovelAI (Anlatan). Official API usage is subject to the <a href="https://novelai.net/terms">NovelAI Terms of Service</a>.</sub>

</div>

<br>

<div align="center">
<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-light.png" alt="Light Mode" width="250"><br>
      <sub>Light Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-dark.png" alt="Dark Mode" width="250"><br>
      <sub>Dark Mode</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-en.png" alt="English UI" width="250"><br>
      <sub>English UI</sub>
    </td>
  </tr>
</table>
</div>

---

## Highlights

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>NovelAI V4.5 / V5 Generation Engine</h3>
      <ul>
        <li>Full support for <strong>V4.5</strong> (Curated / Full) and <strong>V5</strong> (Full / Full Medium) with Anime / Furry modes</li>
        <li><strong>V5 creation suite</strong>: up to 22 characters with freeform positioning, inline <code>|</code> syntax, transparent background, Background dataset mode, and automatic quoted <code>Text:</code> rendering</li>
        <li>Progressive SSE streaming previews, 4-mode seed controls (<code>Random</code> / <code>Lock</code> / <code>+1</code> / <code>−1</code>), local Anlas estimator, and V5 periodic quota ring</li>
        <li>iOS background <code>URLSession</code> upload continuation and offline orphan recovery</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>References & Full-Screen Editing Canvases</h3>
      <ul>
        <li><strong>V5 Precise Reference</strong>: full character / style / mixed matrix, 97-bucket aspect mapping, and official <code>reference_images.zip</code> import/export</li>
        <li><strong>Multivibe Transfer</strong>: up to 16 Vibe references, per-item region mask editor, and pre-encoded vector caching</li>
        <li>Dark creation canvases: pinch-to-zoom Inpainting with <strong>Focused Inpainting</strong>, plus <code>PencilKit</code> Sketch & Outpainting</li>
        <li><strong>Enhance / V5 Max Enhance</strong>, 4× Upscale, and Director Tools (Line Art, Sketch, Remove BG, Emotion, Declutter, Colorize)</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Prompt Workbench & AI Assistance</h3>
      <ul>
        <li>Seamless Text / Tag Chip dual views with drag reordering, temporary tag disabling, numeric weight stepping, and live token meter</li>
        <li>Built-in offline SQLite FTS5 Danbooru bilingual catalog, optional SHA-256-verified Full Catalog / Chinese Dictionary / Co-occurrence packs, and Danbooru online fallback</li>
        <li><strong>AI Image-to-Prompt (Img2Prompt)</strong>: multimodal vision tagging calibrated against the local Danbooru catalog</li>
        <li>OpenAI-compatible <strong>AI Magic Prompts</strong> (built-in actions, reusable custom presets, ad-hoc instructions) and 5-engine auto-fallback translation (Apple On-Device, Bing, Google, Baidu, LLM)</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>Recipes Hub & Photos-Style Gallery</h3>
      <ul>
        <li>Dedicated <strong>Recipes</strong> tab pairing style prompts, covers, and Vibe references, with lossless <strong>PNG Recipe Share Cards</strong> and <code>.naiv4vibe</code> / <code>.naiv4vibebundle</code> support</li>
        <li>High-throughput <code>UICollectionView</code> + <code>Nuke</code> grid with pinch-to-zoom density and square / aspect-ratio waterfall layouts</li>
        <li>Bilingual & <code>#tag</code> search, swipe-to-select batch actions, lossless Photos export, and one-tap parameter reuse</li>
        <li><code>.navigationTransition(.zoom)</code> paging lightbox with swipe-up metadata inspection</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>Native iPhone & iPadOS 26 Experience</h3>
      <ul>
        <li>Built around Apple HIG and iOS 26 Liquid Glass aesthetics</li>
        <li><strong>Adaptive iPadOS 26 layout</strong> with top tab bar and persistent native <code>.inspector</code> workbench</li>
        <li>Complete <strong>English (en)</strong> and <strong>Simplified Chinese (zh-Hans)</strong> localization enforced by automated checks</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>Multi-Endpoint & Privacy-First Security</h3>
      <ul>
        <li>Supports <strong>official NovelAI</strong>, compatible third-party relays, and <strong>OpenAI Images</strong> (<code>/v1/images/generations</code>)</li>
        <li>Keychain-only credential storage (device-only, non-synchronizable), zero ads, zero telemetry</li>
        <li>Ephemeral no-disk-cache / no-cookie networking, strict HTTPS & redirect origin guards, SSRF and PNG/archive bomb defenses</li>
        <li>One-tap <strong>Export Sanitized Diagnostics</strong> under Settings → About with automatic secret and host redaction</li>
      </ul>
    </td>
  </tr>
</table>

---

## Installation

> [!IMPORTANT]
> Requires **iOS 26.0** or **iPadOS 26.0** and later.

### AltStore / SideStore (Recommended)

Add this source URL in AltStore or SideStore for automatic updates:

```text
https://github.com/incohua/novelnative/releases/latest/download/source.json
```

### Sideload via GitHub Releases

Download the latest `NovelNative-<version>.ipa` and `.sha256` from [Releases](https://github.com/incohua/novelnative/releases), verify integrity, and sign with your preferred tool:

```sh
shasum -a 256 -c NovelNative-*.ipa.sha256
```

---

## Architecture

```mermaid
flowchart LR
    subgraph App["App (iOS 26+ SwiftUI)"]
        UI["Features (Generate / Gallery / Recipe / Img2Prompt / Settings)"]
        Shared["DesignSystem · Services · Components"]
        UI --> Shared
    end

    subgraph Core["Packages/NovelCore (Cross-Platform Swift 6)"]
        API["ImageService (Official / Relay / OpenAI)"]
        Tools["PromptSyntax · ImageMetadata · VibeTransfer · Archive"]
        AI["OpenAILLMClient · Multi-Engine Translation"]
        Data["GRDB FTS5 Catalog · Cooccurrence · Keychain"]
    end

    App --> Core
    API --> Remote["NovelAI / Relay / OpenAI Endpoints"]
    Data --> Local["Keychain · SwiftData · SQLite · Files"]
```

```text
App/
├── Sources/
│   ├── Features/           Generate/{Workbench,Prompt,Reference,Canvas,Metadata} · Gallery · Recipe · Img2Prompt · Settings
│   ├── DesignSystem/       AppSymbols · AppMotion · AppNavigationBarStyle · PanelPresentationMode
│   ├── Services/           Nuke pipeline · Background guard · Media & recipe loaders · On-device translation
│   ├── Components/         Reusable SwiftUI / UIKit views (prompt editor, zoomable lightbox, canvas chrome)
│   └── Diagnostics/        Sanitized diagnostics builder, MetricKit collector & feedback URL builder
├── Resources/              AppIcon.icon · Localizable.xcstrings · Built-in Danbooru FTS5 SQLite catalog
└── Tests/                  App-layer Swift Testing suites
Packages/NovelCore/         UI-free cross-platform Swift 6 core & golden contract tests
maestro/                    Offline mock Maestro E2E UI smoke flows
scripts/                    AltStore source.json generator & dependency consistency checker
docs/                       OpenAPI contract references & roadmap
project.yml                 Single source of truth for XcodeGen (.xcodeproj is not tracked)
```

---

## Building from Source

**Requirements**: macOS 15.6+ · Xcode 26.3 (iOS 26 SDK) · [`mise`](https://mise.jdx.dev) (installs pinned `XcodeGen`)

```sh
git clone https://github.com/incohua/novelnative.git
cd novelnative
make bootstrap   # Install pinned XcodeGen and enable .githooks/
make open        # Generate NovelNative.xcodeproj from project.yml and open Xcode
```

> [!TIP]
> Select your own Apple Developer Team under **Signing & Capabilities** in Xcode when deploying to a physical device. Edit [project.yml](project.yml) and run `make generate` instead of modifying `.xcodeproj`.

<details>
<summary><strong>Show all Makefile commands</strong></summary>

| Command | Purpose | Requires Xcode |
| --- | --- | :---: |
| `make bootstrap` | Install pinned `XcodeGen` via `mise` and enable `.githooks/` | No |
| `make generate` | Regenerate `NovelNative.xcodeproj` from `project.yml` | No |
| `make format` | Format all Swift sources with `.swift-format` | No |
| `make lint` | Run strict Swift formatting checks (`swift format lint --strict`) | No |
| `make core-test` | Run `Packages/NovelCore` cross-platform unit tests | No |
| `make check-deps` | Verify `Package.resolved` and in-app acknowledgements match | No |
| `make check-hygiene` | Verify tracked-file hygiene (no `.xcodeproj` / caches / `.env`) | No |
| `make check-rules` | Enforce static code rules and bilingual string completeness | No |
| `make check` | Minimum pre-commit gate (`lint` + `core-test` + all checks) | No |
| `make build` | Build the iOS app target | Yes |
| `make test` | Run all Core and App unit tests | Yes |
| `make ui-test` | Build and execute offline mock Maestro UI smoke flows | Yes |

</details>

---

## Feedback & Security

- **Bugs & Feature Requests**: Open **Settings → About → Report a Bug / Feature Request** in-app for a pre-filled GitHub form (zero sensitive data), and attach **Export Sanitized Diagnostics** when reporting network or crash issues.
- **Community & Q&A**: [GitHub Discussions](https://github.com/incohua/novelnative/discussions)
- **Contributing**: [CONTRIBUTING.md](CONTRIBUTING.md) · [CHANGELOG.md](CHANGELOG.md) · [docs/roadmap.md](docs/roadmap.md)
- **Security Vulnerabilities**: Do **not** disclose security bugs in public issues. Report privately via [GitHub Security Advisories](https://github.com/incohua/novelnative/security/advisories/new) per [SECURITY.md](SECURITY.md).

---

## License & Acknowledgements

Licensed under the **[PolyForm Noncommercial License 1.0.0](LICENSE)** (source-available, non-commercial use only).

Built with great open-source packages and community datasets:

- **Libraries**: [`kean/Nuke`](https://github.com/kean/Nuke) · [`groue/GRDB.swift`](https://github.com/groue/GRDB.swift) · [`weichsel/ZIPFoundation`](https://github.com/weichsel/ZIPFoundation) · [`MacPaw/OpenAI`](https://github.com/MacPaw/OpenAI) · [`chiahsien/CHTCollectionViewWaterfallLayout`](https://github.com/chiahsien/CHTCollectionViewWaterfallLayout) · [`apple/swift-openapi-runtime`](https://github.com/apple/swift-openapi-runtime) · [`apple/swift-http-types`](https://github.com/apple/swift-http-types)
- **Tag Datasets**: [`Aaalice233/Aaalice_NAI_Launcher`](https://github.com/Aaalice233/Aaalice_NAI_Launcher) · [`ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table`](https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table) · [`newtextdoc1111/danbooru-tag-csv`](https://github.com/newtextdoc1111/danbooru-tag-csv) · [Danbooru](https://danbooru.donmai.us)
