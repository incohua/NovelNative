<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Dark.png">
  <source media="(prefers-color-scheme: light)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png">
  <img src="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png" alt="NovelNative App Icon" width="120">
</picture>

# NovelNative

**面向 iOS 26+ 的 NovelAI 图像生成原生 SwiftUI 客户端**

简体中文 · [English](README.en.md)

[![iOS 26+](https://img.shields.io/badge/iOS-26.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](project.yml)
[![Swift 6](https://img.shields.io/badge/Swift-6.0%20%2F%206.2-F05138?style=flat-square&logo=swift&logoColor=white)](Packages/NovelCore/Package.swift)
[![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/License-PolyForm--Noncommercial--1.0.0-6E56CF?style=flat-square)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/incohua/novelnative/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/incohua/novelnative/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/incohua/novelnative?style=flat-square)](https://github.com/incohua/novelnative/releases)

> 非官方客户端，与 NovelAI（Anlatan）无隶属或官方合作关系。使用官方服务请遵守 [NovelAI 服务条款](https://novelai.net/terms)。

</div>

---

## 界面预览

| 亮色模式（简体中文） | 深色模式（简体中文） | English UI |
| :---: | :---: | :---: |
| <img src="docs/assets/screenshot-generate-light.png" alt="Light Mode" width="240"> | <img src="docs/assets/screenshot-generate-dark.png" alt="Dark Mode" width="240"> | <img src="docs/assets/screenshot-generate-en.png" alt="English Mode" width="240"> |

---

## 核心特性

- **现代模型与完整生图链路**
  - 原生支持 **NovelAI Diffusion V4.5 / V5**（`Full` / `Curated`、V5 `Medium` 强度档位与 `Anime` / `Furry` 模式）。
  - 支持文生图、图生图（Img2Img）、基于 `PencilKit` 的局部重绘（Inpaint）、多角色空间坐标定位、Vibe Transfer 与精准参考图（Director Reference）。
  - 支持 SSE 流式渐进预览、本地 Anlas 额度估算、Director Tools（线稿 / 草图 / 去背景 / 表情 / 去杂物 / 上色 / 4x 放大）与后台 `URLSession` 生图续传恢复。
- **多端点协议适配**
  - 支持 **NovelAI 官方接口**、兼容 NovelAI 的第三方中转，以及 **OpenAI Images（`/v1/images/generations`）** 兼容服务端。
  - 原生支持多服务端配置切换、一键无扣费连通性校验与独立超时设置。
- **双语提示词工程与 AI 辅助**
  - 支持**文本视图**与**标签胶囊视图**无缝切换、权重快速步进与整理，并内置独立「配方」Tab 管理可复用画风与 Vibe 参考图。
  - 内置离线 SQLite FTS5 中英 Danbooru 词库，支持按需下载**完整词库 / 中文词典 / 共现预测词包**（SHA-256 校验热挂载）与可选的 **Danbooru 在线补全**。
  - 支持 OpenAI 兼容 **AI 提示词魔法工具**（生成 / 润色 / 精简）与**多引擎中文标签翻译**（Apple 端侧离线翻译 / Bing / Google / 百度 / LLM）。
- **原生照片风格图库**
  - 基于 `UICollectionView` 与 `Nuke` 的高速异步缩略图管线，支持双指捏合切换网格密度、按日/按月时间线分组、悬浮日期胶囊与系统级中英 / `#标签` 搜索。
  - 支持横滑批量连选、批量打标/收藏/分享、无损原图导出至系统相册、完整参数回填「同款生成」及 `.navigationTransition(.zoom)` 跟手大图浏览器。
- **隐私安全与双语本地化**
  - API Token 仅存于系统钥匙串（Keychain），零广告、零埋点分析、日志与反馈严格脱敏；支持「设置 → 关于」一键导出本地脱敏诊断报告。
  - 完整支持**简体中文**与**英文（`en`）**界面本地化，适配 iPhone 与 iPad。

---

## 安装与运行

### 方式一：AltStore / SideStore 源（推荐普通用户）

1. 在 AltStore 或 SideStore 中添加软件源地址：

   ```text
   https://github.com/incohua/novelnative/releases/latest/download/source.json
   ```

2. 安装或更新 **NovelNative**，要求系统版本为 **iOS / iPadOS 26.0+**。

### 方式二：GitHub Releases 侧载安装

1. 前往 [Releases 页面](https://github.com/incohua/novelnative/releases) 下载最新的 `NovelNative-<version>.ipa` 与 `.sha256` 校验文件。
2. 本地校验完整性后，通过 AltStore、SideStore 或常用签名工具安装到设备：

   ```sh
   shasum -a 256 -c NovelNative-*.ipa.sha256
   ```

### 方式三：从源码编译（开发者）

**环境要求**：macOS 15.6+、Xcode 26.3（iOS 26.0+ SDK）、`mise`（用于锁定安装 `XcodeGen`）。

```sh
git clone https://github.com/incohua/novelnative.git
cd novelnative
make bootstrap   # 安装 XcodeGen 并自动启用 .githooks/ 本地检查钩子
make open        # 从 project.yml 生成 NovelNative.xcodeproj 并打开 Xcode
```

> 首次运行到真机时，请在 Xcode 的 **Signing & Capabilities** 中选择你自己的 Apple Developer Team（`.xcodeproj` 不入库，修改配置请编辑 [project.yml](project.yml) 后运行 `make generate`）。

---

## 问题反馈、诊断与安全

- **提交 Bug 或功能建议**：优先在应用内打开 **设置 → 关于 → 报告问题 / 功能建议**，会自动预填版本号、iOS 版本、设备型号与粗粒度服务端类型（绝不包含 Token、私有地址或提示词）。
- **导出脱敏诊断报告**：遇到网络兼容、崩溃或异常问题时，可在 **设置 → 关于 → 导出脱敏诊断报告** 生成本地脱敏报告（自动汇总近期本应用系统日志与 `MetricKit` 崩溃/卡顿摘要，并清洗 Token、API Key、鉴权头与私有中转地址）附入 Issue。
- **使用交流**：前往 [GitHub Discussions](https://github.com/incohua/novelnative/discussions)。
- **安全漏洞**：涉及凭据、钥匙串或安全边界的问题**请勿发公开 Issue**，请参阅 [SECURITY.md](SECURITY.md) 通过 GitHub Security Advisories 私密报告。

---

## 开发命令速查

| 命令 | 作用 | 需要 Xcode |
| --- | --- | --- |
| `make bootstrap` | 通过 `mise` 安装 XcodeGen 并启用 `.githooks/` | 否 |
| `make hooks` | 为当前仓库启用 `.githooks/` 提交门禁 | 否 |
| `make generate` | 根据 `project.yml` 生成 `NovelNative.xcodeproj` | 否 |
| `make format` | 使用 `.swift-format` 原地格式化全部 Swift 源码 | 否 |
| `make lint` | 严格检查代码格式与规则（`swift format lint --strict`） | 否 |
| `make core-test` | 运行 `Packages/NovelCore` 单元测试 | 否 |
| `make check-deps` | 校验 SwiftPM 依赖登记、规范与开源致谢一致性 | 否 |
| `make check` | 提交前最低检查（`lint` + `core-test` + `check-deps`） | 否 |
| `make build` | 编译 iOS App | 是 |
| `make test` | 运行 App 与 Core 全部单元测试 | 是 |
| `make ui-test` | 构建并在模拟器上运行 Maestro UI 自动化测试 | 是 |

---

## 目录结构

```text
App/                  SwiftUI 界面（iOS 26+）、功能 Model、设计 Token、系统服务、共享组件与双语本地化资源
Packages/NovelCore/   跨平台纯逻辑包：服务端配置、网络传输、OpenAPI 契约、图库存储、词库检索与翻译
docs/                 路线图、OpenAPI 接口契约与展示资源
scripts/              AltStore source.json 生成器与依赖一致性校验脚本
.githooks/            pre-commit 与 commit-msg 本地质量门禁
project.yml           XcodeGen 工程配置唯一来源
```

- 贡献指南：[CONTRIBUTING.md](CONTRIBUTING.md)
- 更新日志：[CHANGELOG.md](CHANGELOG.md)
- 安全策略：[SECURITY.md](SECURITY.md)
- 路线图：[docs/roadmap.md](docs/roadmap.md)

---

## 开源许可与致谢

- 本项目源码采用 **PolyForm Noncommercial License 1.0.0**（非商业开源许可），详见 [LICENSE](LICENSE)。
- 感谢以下开源库与社区数据项目：
  - **开源组件**：[`kean/Nuke`](https://github.com/kean/Nuke) · [`groue/GRDB.swift`](https://github.com/groue/GRDB.swift) · [`weichsel/ZIPFoundation`](https://github.com/weichsel/ZIPFoundation) · [`MacPaw/OpenAI`](https://github.com/MacPaw/OpenAI) · [`apple/swift-openapi-runtime`](https://github.com/apple/swift-openapi-runtime) · [`apple/swift-http-types`](https://github.com/apple/swift-http-types)
  - **词库与生态**：[`Aaalice233/Aaalice_NAI_Launcher`](https://github.com/Aaalice233/Aaalice_NAI_Launcher) · [`ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table`](https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table) · [`newtextdoc1111/danbooru-tag-csv`](https://github.com/newtextdoc1111/danbooru-tag-csv) · [Danbooru](https://danbooru.donmai.us)
