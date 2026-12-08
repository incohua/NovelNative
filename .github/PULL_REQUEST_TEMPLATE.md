## 改动说明 / Summary

<!-- 简述本次 PR 解决的问题、改动动机与核心变更 -->

- 关联 Issue（如有）：Closes #

## 变更范围 / Changes

- [ ] `Packages/NovelCore/`（核心逻辑）
- [ ] `App/`（界面 / 功能 Model / 资源）
- [ ] 构建、文档或仓库基建（`project.yml` / `Makefile` / `.github/` / `docs/`）

## 验证方式 / Verification

- [ ] `make check`（`make lint` + `make core-test` + `make check-deps`）已通过
- [ ] 如修改了 `App/` 或 `project.yml`：`make build` 与 `make test` 已通过（若环境无 Xcode，请在此写明「未编译验证」）

## 检查清单 / Checklist

- [ ] **单一分支职责**：本分支只包含当前任务相关改动，未混入无关修改，也未提交 `.xcodeproj`、`DerivedData` 或本地配置文件
- [ ] **隐私与安全**：未在日志、代码或测试样例中记录或硬编码真实 API Token（`pst-...`）、私钥或提示词原文；凭据仅走钥匙串
- [ ] **界面简洁自解释**：遵循 iOS 26 原生控件与布局规范，未堆砌不必要的副标题、说明文案或技术实现术语
- [ ] **文档与致谢同步**：如新增或变更依赖、接口或约定，已同步更新相关文档与开源致谢清单
