#!/usr/bin/env python3
"""静态代码规则门禁：拦截违禁 API、生产测试桩默认值与硬编码 SF Symbol。

用法：
  python3 .github/scripts/check-code-rules.py                  # 全仓扫描 App/Sources 与 Packages/NovelCore/Sources
  python3 .github/scripts/check-code-rules.py file1.swift ...  # 仅扫描指定文件（供 pre-commit 增量校验）
"""

from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SOURCE_DIRS = (
    ROOT / "App/Sources",
    ROOT / "Packages/NovelCore/Sources",
)

# 规则 1：违禁 API
FORBIDDEN_API_RULES: tuple[tuple[re.Pattern[str], str, str], ...] = (
    (
        re.compile(r"\bDispatchQueue\."),
        "forbidden-api/dispatch-queue",
        "禁止使用 GCD（DispatchQueue），请改用 async/await、actor 或 Task。",
    ),
    (
        re.compile(r"\bTask\.sleep\s*\(\s*nanoseconds\s*:"),
        "forbidden-api/task-sleep-nanoseconds",
        "禁止使用 Task.sleep(nanoseconds:)，请改用 Task.sleep(for:)。",
    ),
    (
        re.compile(r"\bUIScreen\.main\b"),
        "forbidden-api/uiscreen-main",
        "禁止使用已废弃的 UIScreen.main，请改用 GeometryReader、@Environment(\\.displayScale) 或窗口 Trait。",
    ),
    (
        re.compile(r"(?<![.\w])print\s*\("),
        "forbidden-api/print",
        "禁止使用 print()，请改用 Log.<category>（os.Logger）并遵循零敏感信息日志规范。",
    ),
)

# 规则 2：生产依赖红线（仅限非 #if DEBUG 区域、非 Tests、非显式桩/测试引导文件）
PROD_STUB_DEFAULT_RULES: tuple[tuple[re.Pattern[str], str, str], ...] = (
    (
        re.compile(r"=\s*InMemory[A-Za-z0-9_]*\b"),
        "prod-di/in-memory-default",
        "正式代码严禁将 InMemory* 设为默认参数或默认依赖；测试与预览桩请显式注入或放入 #if DEBUG。",
    ),
    (
        re.compile(r"=\s*OfflineHTTPClient\s*\("),
        "prod-di/offline-http-default",
        "正式代码严禁将 OfflineHTTPClient() 设为默认参数；请强制调用方显式传入 HTTPClient。",
    ),
    (
        re.compile(r":\s*UserDefaults\??\s*=\s*(?:UserDefaults\.standard|\.standard)\b"),
        "prod-di/userdefaults-standard-default",
        "业务 Model/Store 严禁将 UserDefaults.standard 设为默认参数，请显式传入以防单测污染宿主机偏好。",
    ),
    (
        re.compile(r"=\s*UserDefaults\.standard\b"),
        "prod-di/userdefaults-standard-default",
        "业务 Model/Store 严禁将 UserDefaults.standard 设为默认参数，请显式传入以防单测污染宿主机偏好。",
    ),
)

# 允许定义内存实现或默认 UserDefaults 注入的底层适配层文件白名单
PROD_DI_EXEMPT_FILENAMES = {
    "UITestingBootstrap.swift",
    "AppDependencies.swift",  # AppDependencies.live() 使用 UserDefaults.standard 装配生产依赖，preview() 位于 #if DEBUG
}

# 规则 3：App/Sources 硬编码 SF Symbol
HARDCODED_SYMBOL_PATTERN = re.compile(
    r'(?:Image\s*\(\s*systemName\s*:\s*"|(?<![A-Za-z0-9_])systemImage\s*:\s*")'
)


@dataclass(frozen=True)
class Violation:
    path: Path
    line: int
    rule: str
    message: str
    snippet: str


def strip_comments_and_strings(
    line: str, in_block_comment: bool, *, keep_strings: bool
) -> tuple[str, bool]:
    """剥离行内/跨行注释；当 keep_strings=False 时用空白占位替换字符串内容，避免注释和字面量误报。"""
    out: list[str] = []
    i = 0
    n = len(line)
    in_string = False
    while i < n:
        if in_block_comment:
            if line[i : i + 2] == "*/":
                in_block_comment = False
                i += 2
            else:
                i += 1
            continue

        if in_string:
            ch = line[i]
            if ch == "\\" and i + 1 < n:
                if keep_strings:
                    out.append(line[i : i + 2])
                i += 2
                continue
            if ch == '"':
                in_string = False
                out.append('"')
                i += 1
                continue
            if keep_strings:
                out.append(ch)
            i += 1
            continue

        if line[i : i + 2] == "//":
            break
        if line[i : i + 2] == "/*":
            in_block_comment = True
            i += 2
            continue
        if line[i] == '"':
            in_string = True
            out.append('"')
            i += 1
            continue

        out.append(line[i])
        i += 1

    return "".join(out), in_block_comment


def is_in_debug_block(stack: list[tuple[bool, bool]]) -> bool:
    """stack 元素为 (is_debug_condition, in_else_branch)。"""
    return any(is_debug and not in_else for is_debug, in_else in stack)


def is_target_source(path: Path) -> bool:
    try:
        rel = path.resolve().relative_to(ROOT)
    except ValueError:
        return False
    if path.suffix != ".swift":
        return False
    parts = rel.parts
    if len(parts) >= 2 and parts[0] == "App" and parts[1] == "Sources":
        return True
    if (
        len(parts) >= 3
        and parts[0] == "Packages"
        and parts[1] == "NovelCore"
        and parts[2] == "Sources"
    ):
        return True
    return False


def is_app_source(path: Path) -> bool:
    try:
        rel = path.resolve().relative_to(ROOT)
    except ValueError:
        return False
    return len(rel.parts) >= 2 and rel.parts[0] == "App" and rel.parts[1] == "Sources"


def check_file(path: Path) -> list[Violation]:
    violations: list[Violation] = []
    lines = path.read_text(encoding="utf-8").splitlines()
    app_source = is_app_source(path)
    prod_di_exempt = (
        path.name in PROD_DI_EXEMPT_FILENAMES
        or path.name.startswith("InMemory")
    )

    in_block_comment_code = False
    in_block_comment_str = False
    cond_stack: list[tuple[bool, bool]] = []

    for lineno, raw_line in enumerate(lines, start=1):
        stripped = raw_line.strip()

        # 追踪 #if DEBUG / #else / #elseif / #endif 块
        if stripped.startswith("#if "):
            condition = stripped[4:].split("//", 1)[0].strip()
            cond_stack.append((bool(re.search(r"\bDEBUG\b", condition)), False))
        elif stripped.startswith("#elseif "):
            condition = stripped[8:].split("//", 1)[0].strip()
            if cond_stack:
                cond_stack[-1] = (bool(re.search(r"\bDEBUG\b", condition)), False)
        elif stripped.startswith("#else"):
            if cond_stack:
                is_dbg, _ = cond_stack[-1]
                cond_stack[-1] = (is_dbg, True)
        elif stripped.startswith("#endif"):
            if cond_stack:
                cond_stack.pop()

        code_only, in_block_comment_code = strip_comments_and_strings(
            raw_line, in_block_comment_code, keep_strings=False
        )
        code_with_strings, in_block_comment_str = strip_comments_and_strings(
            raw_line, in_block_comment_str, keep_strings=True
        )

        # 规则 1：违禁 API（全生产源码均不允许）
        for pattern, rule_id, message in FORBIDDEN_API_RULES:
            if pattern.search(code_only):
                violations.append(
                    Violation(path, lineno, rule_id, message, stripped)
                )

        # 规则 2：生产依赖红线（排除 #if DEBUG 与白名单实现）
        if not prod_di_exempt and not is_in_debug_block(cond_stack):
            for pattern, rule_id, message in PROD_STUB_DEFAULT_RULES:
                if pattern.search(code_only):
                    violations.append(
                        Violation(path, lineno, rule_id, message, stripped)
                    )

        # 规则 3：App/Sources 硬编码 SF Symbol（仅 AppSymbols.swift 允许定义系统图标名）
        if app_source and path.name != "AppSymbols.swift":
            if HARDCODED_SYMBOL_PATTERN.search(code_with_strings):
                violations.append(
                    Violation(
                        path,
                        lineno,
                        "ui/hardcoded-sf-symbol",
                        "禁止在 App/Sources 中硬编码 SF Symbol 字符串，请统一收敛至 AppSymbols 语义常量表。",
                        stripped,
                    )
                )

    return violations


def collect_files(argv: list[str]) -> list[Path]:
    if argv:
        files: list[Path] = []
        for raw in argv:
            candidate = Path(raw)
            if not candidate.is_absolute():
                candidate = (ROOT / candidate).resolve()
            if candidate.is_file() and is_target_source(candidate):
                files.append(candidate)
        return sorted(set(files))

    files = []
    for base in DEFAULT_SOURCE_DIRS:
        if base.is_dir():
            files.extend(sorted(base.rglob("*.swift")))
    return files


def check_xcstrings() -> list[Violation]:
    """校验 Localizable.xcstrings 中所有可翻译条目均具备非空英文译文，防止后续迭代漏翻。"""
    xcstrings_path = ROOT / "App/Resources/Localizable.xcstrings"
    if not xcstrings_path.is_file():
        return []
    data = json.loads(xcstrings_path.read_text(encoding="utf-8"))
    strings = data.get("strings", {})
    violations: list[Violation] = []
    for key, entry in sorted(strings.items()):
        if entry.get("shouldTranslate") is False:
            continue
        en_value = (
            entry.get("localizations", {})
            .get("en", {})
            .get("stringUnit", {})
            .get("value")
        )
        if not isinstance(en_value, str) or not en_value.strip():
            violations.append(
                Violation(
                    xcstrings_path,
                    1,
                    "l10n/missing-english",
                    f"词条 {key!r} 缺少英文（en）翻译，请在 App/Resources/Localizable.xcstrings 补齐或标记 shouldTranslate: false。",
                    key,
                )
            )
    return violations


def main(argv: list[str]) -> int:
    files = collect_files(argv)
    all_violations: list[Violation] = []
    for file_path in files:
        all_violations.extend(check_file(file_path))

    # 全仓检查或显式传入 xcstrings 时执行双语完整性校验
    if not argv or any(arg.endswith("Localizable.xcstrings") for arg in argv):
        all_violations.extend(check_xcstrings())

    if all_violations:
        print(
            f"ERROR: 静态代码规则检查发现 {len(all_violations)} 处违规：",
            file=sys.stderr,
        )
        for v in all_violations:
            rel = v.path.resolve().relative_to(ROOT)
            print(f"  {rel}:{v.line} [{v.rule}]", file=sys.stderr)
            print(f"    代码：{v.snippet}", file=sys.stderr)
            print(f"    修复：{v.message}", file=sys.stderr)
        return 1

    print(f"OK: static code rules verified ({len(files)} Swift source files).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
