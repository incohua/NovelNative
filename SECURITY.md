# 安全策略 / Security Policy

## 支持的版本 / Supported Versions

| 版本 / Version | 是否接收安全修复 / Supported |
| --- | --- |
| `0.1.x (beta)` / `main` | 是 / Yes |

## 报告安全漏洞 / Reporting a Vulnerability

**请勿在公开 Issue、Discussion 或 Pull Request 中披露疑似安全漏洞。**

请通过 [GitHub Security Advisories](https://github.com/incohua/novelnative/security/advisories/new) 私密提交报告，并在报告中尽量包含：

- 受影响的版本号与构建号（可在应用「设置 → 关于」复制）
- 复现步骤或最小复现条件
- 潜在影响范围（例如凭据泄露、任意文件读写、服务端校验绕过等）
- 如已有修复思路，欢迎一并附上

我们会在确认报告后尽快响应并评估修复与披露节奏。

---

**Please do NOT report security vulnerabilities through public GitHub issues, discussions, or pull requests.**

Instead, please report them privately via [GitHub Security Advisories](https://github.com/incohua/novelnative/security/advisories/new) and include:

- Affected app version and build number (copyable from **Settings → About**)
- Steps to reproduce or minimal proof of concept
- Potential security impact (e.g., credential exposure, file integrity bypass, SSRF/URL validation issue)
- Any suggested fix or mitigation, if available

We will acknowledge receipt as soon as possible and coordinate remediation and disclosure.

## 凭据与隐私边界 / Credential & Privacy Boundaries

- **钥匙串隔离 / Keychain-only storage**：NovelAI Persistent API Token（`pst-...`）及自定义服务端的 API Key 仅存储在 iOS 系统钥匙串（`KeychainCredentialStore`），不写入 `UserDefaults`、SwiftData、SQLite 或明文配置文件。
- **日志脱敏 / Zero-secret logging**：应用日志与诊断导出不会记录 API Token、`Authorization` 请求头、自定义私有地址凭据或提示词原文。
- **公开反馈须知 / Public issue hygiene**：在公开提交 Bug 报告、功能建议、截图或诊断信息时，**切勿粘贴任何 API Token（包括 `pst-...`）、第三方中转私有密钥/地址或隐私提示词原文**。若不慎在公开场合泄露了 Token，请立即前往 NovelAI 官网或对应服务端吊销并重新签发。
- **侧载包校验 / Sideload integrity**：NovelNative 仅通过 GitHub Releases 与 AltStore / SideStore 源分发非商业侧载版本。安装前请核对 Release 页面或 `source.json` 中公布的 `.ipa` SHA-256 校验和。
