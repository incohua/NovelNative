# 常用命令入口。App 相关目标需要完整 Xcode；core-* 目标只需 Swift 工具链。

PROJECT  := NovelNative.xcodeproj
SCHEME   := NovelNative
CORE     := Packages/NovelCore
SIM_NAME ?= iPhone 17
SIM_DEST ?= platform=iOS Simulator,name=$(SIM_NAME)
JAVA_HOME_PATH ?= /opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home
SOURCES  := App/Sources App/Tests $(CORE)/Package.swift $(CORE)/Sources $(CORE)/Tests
XCODE_RESOLVED_ARGS := -onlyUsePackageVersionsFromResolvedFile -disableAutomaticPackageResolution
XCODE_CAS_ARGS      ?= COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_CAS_PATH="$(HOME)/Library/Caches/org.swift.novelnative.cas"

.PHONY: help bootstrap hooks generate open build deploy clean test ui-test core-build core-test format lint check-deps check-hygiene check-rules check

help: ## 列出可用命令
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

bootstrap: ## 安装 mise.toml 锁定的工具并配置本地 Git Hooks
	mise install
	git config core.hooksPath .githooks

hooks: ## 配置本地 Git Hooks（指向 .githooks）
	git config core.hooksPath .githooks

generate: ## 由 project.yml 生成 Xcode 工程
	mise exec -- xcodegen generate

open: generate ## 生成并打开 Xcode 工程
	open $(PROJECT)

build: generate ## 编译 App（需要 Xcode）
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination 'generic/platform=iOS Simulator' $(XCODE_RESOLVED_ARGS) $(XCODE_CAS_ARGS) CLANG_COVERAGE_MAPPING=NO ENABLE_CODE_COVERAGE=NO build

deploy: ## 增量构建真机包并通过 devicectl 直装拉起（需本机配置 scripts/install-adhoc.sh）
	@test -x scripts/install-adhoc.sh || { echo "未找到可执行的本机脚本 scripts/install-adhoc.sh" >&2; exit 1; }
	./scripts/install-adhoc.sh $(DEVICE)

clean: ## 清理项目内残留构建产物目录
	rm -rf build

test: generate ## 跑 App 与核心层全部测试（需要 Xcode 和模拟器）
	@DEST="$(SIM_DEST)"; \
	if [ "$(origin SIM_DEST)" = "file" ]; then \
		SIM_UDID=$$(python3 .github/scripts/pick-simulator.py --prefer-name "$(SIM_NAME)" 2>/dev/null || true); \
		if [ -n "$$SIM_UDID" ]; then DEST="platform=iOS Simulator,id=$$SIM_UDID"; fi; \
	fi; \
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination "$$DEST" $(XCODE_RESOLVED_ARGS) $(XCODE_CAS_ARGS) test

ui-test: generate ## 在模拟器上构建并运行 Maestro UI 自动化测试（需要 Xcode、模拟器与 Maestro）
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(SIM_DEST)' $(XCODE_RESOLVED_ARGS) $(XCODE_CAS_ARGS) CLANG_COVERAGE_MAPPING=NO ENABLE_CODE_COVERAGE=NO build
	xcrun simctl boot "$(SIM_NAME)" 2>/dev/null || true
	xcrun simctl bootstatus "$(SIM_NAME)" -b
	APP_DIR=$$(xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(SIM_DEST)' -showBuildSettings | sed -nE 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -1); \
	xcrun simctl install "$(SIM_NAME)" "$$APP_DIR/NovelNative.app"
	JAVA_HOME=$(JAVA_HOME_PATH) PATH="/opt/homebrew/opt/openjdk/bin:/opt/homebrew/bin:$$PATH" MAESTRO_CLI_NO_ANALYTICS=1 MAESTRO_CLI_ANALYSIS_NOTIFICATION_DISABLED=true maestro test maestro/

core-build: ## 编译核心层（只需 Swift 工具链）
	swift build --package-path $(CORE) --only-use-versions-from-resolved-file

core-test: ## 跑核心层测试（只需 Swift 工具链）
	swift test --package-path $(CORE) --only-use-versions-from-resolved-file

format: ## 原地格式化全部 Swift 代码
	swift format format --in-place --recursive --parallel $(SOURCES)

lint: ## 检查格式与规则，有问题即失败
	swift format lint --strict --recursive --parallel $(SOURCES)

check-deps: ## 校验 SwiftPM 依赖登记与开源致谢一致性
	python3 scripts/check-dependencies.py

check-hygiene: ## 校验受控文件卫生（防误交生成工程、缓存或敏感配置）
	python3 .github/scripts/check-repo-hygiene.py

check-rules: ## 校验静态代码规则（违禁 API、生产测试桩默认值与硬编码图标）
	python3 .github/scripts/check-code-rules.py

check: lint core-test check-deps check-hygiene check-rules ## 提交前的最低检查
