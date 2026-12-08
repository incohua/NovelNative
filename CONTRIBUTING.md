# 贡献指南 / Contributing to NovelNative

感谢你关注 **NovelNative**！NovelNative 是面向 iOS 26+ 的原生 SwiftUI 客户端，专注于 NovelAI 图像生成（支持官方服务及兼容其接口或 OpenAI Images 接口的第三方服务；不做故事写作与 TTS）。

本项目采用 **PolyForm Noncommercial License 1.0.0**（非商业源码开放许可），仅供个人学习、研究、爱好及非商业机构使用，详见 [LICENSE](LICENSE)。提交 Pull Request 即表示你同意所提交的贡献在相同许可条款下发布。

## 开发环境

| 工具 | 要求 |
| --- | --- |
| macOS | 15.6 及以上 |
| Xcode | 26.3（Swift 6.2，iOS 26.0+ SDK；仅改 Core 层时只需 Swift 6 工具链） |
| mise | 用于安装 `mise.toml` 锁定的 XcodeGen（`2.49.0`） |

初始化与打开工程：

```sh
make bootstrap   # 通过 mise 安装锁定的 XcodeGen 并配置 .githooks/
make generate    # 由 project.yml 生成 NovelNative.xcodeproj
make open        # 生成并在 Xcode 中打开工程
```

> `project.yml` 是 Xcode 工程配置的唯一来源。生成的 `NovelNative.xcodeproj` 不入库，请勿手工修改或提交 `.xcodeproj`；增删源码文件或调整构建配置后统一运行 `make generate`。

## 常用命令

| 命令 | 说明 | 需要 Xcode |
| --- | --- | --- |
| `make generate` | 根据 `project.yml` 重新生成工程 | 否 |
| `make format` | 使用 `.swift-format` 原地格式化全部 Swift 代码 | 否 |
| `make lint` | 严格检查代码格式与规则（`swift format lint --strict`） | 否 |
| `make core-build` | 编译 `Packages/NovelCore` 核心包 | 否 |
| `make core-test` | 运行 `Packages/NovelCore` 单元测试 | 否 |
| `make check-deps` | 校验 SwiftPM 依赖登记与开源致谢一致性 | 否 |
| `make check-hygiene` | 校验受控文件卫生（防误交生成工程、缓存或敏感配置） | 否 |
| `make hooks` | 启用本地 `.githooks/` 提交校验钩子 | 否 |
| `make check` | 提交前最低检查（`lint` + `core-test` + `check-deps` + `check-hygiene`） | 否 |
| `make build` | 编译 iOS App 目标 | 是 |
| `make test` | 运行 App 与 Core 全部单元测试 | 是 |

## 分层架构与编码约束

开始编码前，请确认改动遵循以下分层边界与工程规范（参考 [docs/api/README.md](docs/api/README.md)）：

- **`Packages/NovelCore/`（Core 层）**：所有不依赖界面的领域逻辑（服务端配置与校验、网络传输与后台恢复、钥匙串凭据、OpenAPI 请求/响应 DTO、ZIP/流式解码、Anlas 估算、词库检索与共现图谱）。
  - 严禁 `import SwiftUI`、`UIKit`、`Photos`；图片数据统一使用 `Data` 传递。
  - `Package.swift` 保持 `swift-tools-version: 6.0`，确保无 Xcode 的 Swift 工具链也能运行 `make core-test`。
  - Core 层不放用户界面文案，只返回语义化错误类型，由 App 层映射为本地化界面提示。
- **`App/`（App 层）**：SwiftUI 界面（iOS 26+）、功能 Model、设计 Token（`App/Sources/DesignSystem/`）、共享系统服务（`App/Sources/Services/`）以及可复用 UI 组件（`App/Sources/Components/`）。
  - 优先使用系统原生高级 API（如 `.navigationTransition(.zoom)`、`NavigationStack` + `.toolbar`、`UIScrollView`、`PencilKit`、`ImageIO`）与成熟开源库，避免手搓底层通用轮子。
  - 界面简洁自解释：不堆砌多余副标题、使用说明或技术实现术语，靠布局与原生控件传达含义。
  - 图标统一使用系统 SF Symbols 并在 `AppSymbols` 登记。
- **通用规则**：
  - 一文件一个顶层类型，文件名与类型名一致。
  - 单元测试统一使用 Swift Testing（`import Testing`、`@Test`、`#expect`、`#require`），不访问真实网络、不触碰钥匙串。
  - NovelAI 接口路径、字段与响应格式一律以官方 OpenAPI（`https://image.novelai.net/docs/doc.json`）为准，不凭记忆编写。
  - 新增第三方依赖、放开 HTTP（ATS）或修改最低系统版本前，请先通过 Issue 或 Discussion 讨论确认。

## 分支与提交流程

- **一任务一分支**：为每个独立需求或修复基于最新 `main` 切出单独分支，禁止在同一分支堆叠无关改动：
  - `feat/<short-name>`：新功能
  - `fix/<short-name>`：问题修复
  - `refactor/<short-name>`：不改行为的重构
  - `docs/<short-name>` / `chore/<short-name>` / `build/<short-name>`：文档、杂项与构建调整
- **提交说明格式**：`<type>(<scope>): <简短中文描述>`（如 `fix(core): 修正自定义服务端路径规范化`）。
- **提交前检查**：
  1. 运行 `make check`（修改了 `App/` 或 `project.yml` 时同时运行 `make build` 与 `make test`；若环境无 Xcode 请在 PR 中注明「未编译验证」）。
  2. 确认未暂存 `.xcodeproj`、`DerivedData`、`*.local.xcconfig`、`.env` 等本地文件。
  3. 确认暂存区与测试样例中不含真实 API Token（`pst-...`）、私钥或个人数据（测试统一使用 `pst-test` 等假值；若本机安装了 `gitleaks`，建议运行 `gitleaks git --staged --redact`）。

## 隐私与安全红线

- API Token 只允许存储在系统钥匙串，严禁写入 `UserDefaults`、数据库或明文文件。
- 日志与诊断信息严禁记录 API Token、`Authorization` 请求头及用户提示词原文。
- 发现安全漏洞请遵循 [SECURITY.md](SECURITY.md) 通过 GitHub Security Advisories 私密报告，勿在公开 Issue 披露。
