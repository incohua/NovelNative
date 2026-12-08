<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Dark.png">
  <source media="(prefers-color-scheme: light)" srcset="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png">
  <img src="App/Resources/Assets.xcassets/AppIconPreview.imageset/AppIconPreview-Light.png" alt="NovelNative" width="128">
</picture>

# NovelNative

**面向 iOS 26 & iPadOS 26 的 NovelAI 图像生成原生 SwiftUI 客户端**

<p>
  <a href="#安装">安装</a> ·
  <a href="#核心能力">核心能力</a> ·
  <a href="#技术架构">技术架构</a> ·
  <a href="#从源码构建">源码构建</a> ·
  <a href="#反馈与安全">反馈与安全</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

[![Platform](https://img.shields.io/badge/iOS%20%26%20iPadOS-26.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](project.yml)
[![Swift](https://img.shields.io/badge/Swift-6.0%20%2F%206.2-F05138?style=flat-square&logo=swift&logoColor=white)](Packages/NovelCore/Package.swift)
[![CI](https://img.shields.io/github/actions/workflow/status/incohua/novelnative/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/incohua/novelnative/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/incohua/novelnative?style=flat-square&color=30D158)](https://github.com/incohua/novelnative/releases)
[![License](https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0-6E56CF?style=flat-square)](LICENSE)

<sub>非官方开源客户端，与 NovelAI（Anlatan）无隶属关系；使用官方服务请遵守 <a href="https://novelai.net/terms">NovelAI 服务条款</a>。</sub>

</div>

<br>

<div align="center">
<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-light.png" alt="Light Mode" width="250"><br>
      <sub>亮色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-dark.png" alt="Dark Mode" width="250"><br>
      <sub>深色模式</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/screenshot-generate-en.png" alt="English UI" width="250"><br>
      <sub>English UI</sub>
    </td>
  </tr>
</table>
</div>

---

## 核心能力

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>NovelAI V4.5 / V5 完整生图</h3>
      <ul>
        <li>原生支持 <strong>V4.5</strong>（Curated / Full）与 <strong>V5</strong>（Full / Full Medium）及 Anime / Furry 模式</li>
        <li><strong>V5 进阶创作</strong>：最多 22 位角色自由坐标定位、行内 <code>|</code> 语法、透明背景、Background 模式与引号自动 <code>Text:</code> 渲染</li>
        <li>SSE 流式渐进预览、四态种子控制（随机 / 锁定 / +1 / −1）、本地 Anlas 估算与 V5 周期配额环</li>
        <li>iOS 后台 <code>URLSession</code> 续传与孤立响应离线恢复</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>参考图与全屏二次创作画布</h3>
      <ul>
        <li><strong>V5 精准参考</strong>：角色 / 风格 / 混合完整矩阵、97 档比例桶映射与官方 <code>reference_images.zip</code> 导入导出</li>
        <li><strong>Multivibe Transfer</strong>：最多 16 项参考图、单张区域遮罩编辑器与预编码向量缓存</li>
        <li>全屏暗色画布：双指缩放局部重绘与 <strong>Focused Inpainting</strong>、<code>PencilKit</code> 涂鸦与扩图</li>
        <li><strong>Enhance / V5 Max Enhance</strong>、4× 超分放大与 Director Tools（线稿 / 草图 / 去背景 / 表情 / 去杂物 / 上色）</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>提示词工作台与 AI 辅助</h3>
      <ul>
        <li>文本视图与标签胶囊视图无缝切换，支持拖拽排序、临时禁用、数值权重步进与 Token 计量</li>
        <li>内置离线 SQLite FTS5 Danbooru 中英词库，支持 SHA-256 校验按需下载完整词库 / 中文词典 / 共现预测包及 Danbooru 在线补全</li>
        <li><strong>AI 看图反推（Img2Prompt）</strong>：多模态视觉反推与本地词库别名归一化校准</li>
        <li>OpenAI 兼容 <strong>AI 魔法指令</strong>（内置场景 / 自定义预设 / 临时指令）与 5 引擎自动降级翻译（Apple 端侧 / Bing / Google / 百度 / LLM）</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>配方中心与照片风格图库</h3>
      <ul>
        <li>独立<strong>配方</strong> Tab：组合画风提示词、独立封面与多张 Vibe 参考图，支持无损 <strong>PNG 配方分享卡</strong>与 <code>.naiv4vibe</code> / <code>.naiv4vibebundle</code> 互通</li>
        <li>高性能 <code>UICollectionView</code> + <code>Nuke</code> 缩略图管线：双指切换网格密度、方格与原比例瀑布流切换</li>
        <li>中英双语与 <code>#标签</code> 检索、横滑连选批处理、无损导出系统相册与一键「同款生成」</li>
        <li><code>.navigationTransition(.zoom)</code> 跟手缩放灯箱，支持上滑查看完整生成元数据</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>iPhone & iPadOS 26 原生设计</h3>
      <ul>
        <li>完整遵循 Apple HIG 与 iOS 26 Liquid Glass 交互规范</li>
        <li><strong>iPadOS 26 自适应布局</strong>：顶部标签栏与右侧常驻原生 <code>.inspector</code> 工作台</li>
        <li>完整<strong>简体中文</strong>与<strong>英文（en）</strong>双语本地化，自动校验零漏翻</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>多端点协议与隐私优先</h3>
      <ul>
        <li>支持 <strong>NovelAI 官方接口</strong>、第三方兼容中转与 <strong>OpenAI Images</strong>（<code>/v1/images/generations</code>）</li>
        <li>API Token 仅存于系统 <strong>Keychain</strong>（不同步、不进备份），零广告、零埋点</li>
        <li>无磁盘 <code>URLCache</code> / Cookie 残留，强制 HTTPS、重定向同源校验与 SSRF / 归档炸弹防护</li>
        <li>内置「设置 → 关于 → 导出脱敏诊断报告」，自动清洗密钥、私有地址与查询词</li>
      </ul>
    </td>
  </tr>
</table>

---

## 安装

> [!IMPORTANT]
> 需要 **iOS 26.0** 或 **iPadOS 26.0** 及以上系统。

### AltStore / SideStore（推荐）

在 AltStore 或 SideStore 中添加以下软件源即可自动获取签名包与后续更新：

```text
https://github.com/incohua/novelnative/releases/latest/download/source.json
```

### GitHub Releases 侧载安装

前往 [Releases](https://github.com/incohua/novelnative/releases) 下载最新 `NovelNative-<version>.ipa` 与 `.sha256` 文件，校验完整性后签名安装：

```sh
shasum -a 256 -c NovelNative-*.ipa.sha256
```

---

## 技术架构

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
│   ├── Services/           Nuke 图像管线 · 后台保活 · 媒体与配方导入器 · 端侧翻译
│   ├── Components/         共享 SwiftUI / UIKit 交互组件（双视图编辑器、缩放灯箱、全屏画布外壳）
│   └── Diagnostics/        脱敏诊断报告、MetricKit 采集与预填反馈链接
├── Resources/              AppIcon.icon · Localizable.xcstrings · 内置 Danbooru FTS5 词库
└── Tests/                  App 层 Swift Testing 单元测试
Packages/NovelCore/         不依赖 UIKit/SwiftUI 的跨平台 Swift 6 核心逻辑与契约测试
maestro/                    离线 Mock 模式 Maestro 端到端 UI 冒烟流
scripts/                    AltStore source.json 生成器与依赖一致性校验
docs/                       OpenAPI 接口契约与路线图
project.yml                 XcodeGen 工程配置唯一来源（.xcodeproj 不入库）
```

---

## 从源码构建

**环境要求**：macOS 15.6+ · Xcode 26.3（iOS 26 SDK）· [`mise`](https://mise.jdx.dev)（锁定安装 `XcodeGen`）

```sh
git clone https://github.com/incohua/novelnative.git
cd novelnative
make bootstrap   # 安装锁定版本 XcodeGen 并启用 .githooks/ 门禁
make open        # 由 project.yml 生成 NovelNative.xcodeproj 并在 Xcode 打开
```

> [!TIP]
> 运行至真机时，请在 Xcode 的 **Signing & Capabilities** 中选择个人 Apple Developer Team。修改工程配置请编辑 [project.yml](project.yml) 并运行 `make generate`。

<details>
<summary><strong>展开全部 Makefile 开发与校验命令</strong></summary>

| 命令 | 说明 | 需要 Xcode |
| --- | --- | :---: |
| `make bootstrap` | 通过 `mise` 安装 XcodeGen 并配置 `.githooks/` | 否 |
| `make generate` | 根据 `project.yml` 重新生成 `NovelNative.xcodeproj` | 否 |
| `make format` | 使用 `.swift-format` 原地格式化全部 Swift 源码 | 否 |
| `make lint` | 严格校验代码格式（`swift format lint --strict`） | 否 |
| `make core-test` | 运行 `Packages/NovelCore` 跨平台单元测试 | 否 |
| `make check-deps` | 校验 `Package.resolved` 与应用内开源致谢一致 | 否 |
| `make check-hygiene` | 校验受控文件卫生（拦截 `.xcodeproj` / 缓存 / `.env`） | 否 |
| `make check-rules` | 静态规则与中英双语词表完整性门禁 | 否 |
| `make check` | 提交前最低组合门禁（`lint` + `core-test` + 全部校验） | 否 |
| `make build` | 编译 iOS App 目标 | 是 |
| `make test` | 运行 Core 与 App 全部单元测试 | 是 |
| `make ui-test` | 在模拟器构建并执行 Maestro 离线 UI 冒烟流 | 是 |

</details>

---

## 反馈与安全

- **问题报告与建议**：优先通过应用内 **设置 → 关于 → 报告问题 / 功能建议** 提交（自动预填非敏感环境信息）；如遇网络或崩溃问题，可附带 **导出脱敏诊断报告**。
- **社区交流**：[GitHub Discussions](https://github.com/incohua/novelnative/discussions)
- **参与贡献**：[CONTRIBUTING.md](CONTRIBUTING.md) · [CHANGELOG.md](CHANGELOG.md) · [docs/roadmap.md](docs/roadmap.md)
- **安全漏洞披露**：请勿在公开 Issue 披露安全漏洞，遵循 [SECURITY.md](SECURITY.md) 通过 [GitHub Security Advisories](https://github.com/incohua/novelnative/security/advisories/new) 私密报告。

---

## 许可协议与致谢

本项目采用 **[PolyForm Noncommercial License 1.0.0](LICENSE)**（非商业源码开放许可），仅供个人学习、研究、爱好及非商业用途。

感谢以下开源项目与社区数据贡献：

- **开源组件**：[`kean/Nuke`](https://github.com/kean/Nuke) · [`groue/GRDB.swift`](https://github.com/groue/GRDB.swift) · [`weichsel/ZIPFoundation`](https://github.com/weichsel/ZIPFoundation) · [`MacPaw/OpenAI`](https://github.com/MacPaw/OpenAI) · [`chiahsien/CHTCollectionViewWaterfallLayout`](https://github.com/chiahsien/CHTCollectionViewWaterfallLayout) · [`apple/swift-openapi-runtime`](https://github.com/apple/swift-openapi-runtime) · [`apple/swift-http-types`](https://github.com/apple/swift-http-types)
- **词库与生态**：[`Aaalice233/Aaalice_NAI_Launcher`](https://github.com/Aaalice233/Aaalice_NAI_Launcher) · [`ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table`](https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table) · [`newtextdoc1111/danbooru-tag-csv`](https://github.com/newtextdoc1111/danbooru-tag-csv) · [Danbooru](https://danbooru.donmai.us)
