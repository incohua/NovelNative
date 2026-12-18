import NovelCore
import SwiftUI
import UIKit

/// NovelAI 提示词语法高亮词法分析器（单遍线性 UTF-16 扫描，零正则回溯，支持 Light/Dark 动态色与动态字号）。
nonisolated enum NovelAIPromptSyntaxHighlighter {
    nonisolated enum TokenKind: Equatable, Sendable {
        /// `/* ... */` 临时禁用或注释块
        case disabledComment
        /// 正向数值权重定界符（如 `1.2::` 与对应闭合 `::`）
        case positiveWeight
        /// 负向或减弱数值权重定界符（如 `0.8::`、`-0.5::` 与对应闭合 `::`）
        case negativeWeight
        /// `{` / `}` 括号加权定界符
        case braceStrengthen
        /// `[` / `]` 括号减权定界符
        case bracketWeaken
        /// `||` / 随机块内 `|` 动态选择定界符
        case randomChoice
        /// 顶层 `|` V4/V5 行内多角色分隔符
        case characterPipe
        /// `artist:` / `character:` / `Text:` 等语义前缀
        case namespacePrefix
    }

    struct HighlightToken: Equatable, Sendable {
        let kind: TokenKind
        let utf16Range: NSRange
    }

    /// 线性扫描提示词文本，产出不重叠的 UTF-16 高亮区间列表。
    static func tokenize(_ text: String) -> [HighlightToken] {
        let units = Array(text.utf16)
        let count = units.count
        guard count > 0 else { return [] }

        var tokens: [HighlightToken] = []
        tokens.reserveCapacity(min(count / 4, 128))

        var index = 0
        var insideRandomBlock = false
        var weightKindStack: [TokenKind] = []

        while index < count {
            let unit = units[index]

            // 1. 注释 / 临时禁用块 /* ... */
            if unit == 0x2F, index + 1 < count, units[index + 1] == 0x2A {
                let start = index
                index += 2
                while index + 1 < count {
                    if units[index] == 0x2A, units[index + 1] == 0x2F {
                        index += 2
                        break
                    }
                    index += 1
                }
                if index == count - 1 {
                    index = count
                }
                tokens.append(
                    HighlightToken(kind: .disabledComment, utf16Range: NSRange(location: start, length: index - start)))
                continue
            }

            // 2. 随机选择块定界符 || 与其内部 |
            if unit == 0x7C {
                if index + 1 < count, units[index + 1] == 0x7C {
                    insideRandomBlock.toggle()
                    tokens.append(HighlightToken(kind: .randomChoice, utf16Range: NSRange(location: index, length: 2)))
                    index += 2
                    continue
                }
                let pipeKind: TokenKind = insideRandomBlock ? .randomChoice : .characterPipe
                tokens.append(HighlightToken(kind: pipeKind, utf16Range: NSRange(location: index, length: 1)))
                index += 1
                continue
            }

            // 3. 数值权重开定界符（如 `1.2::` / `-0.5::` / `0.85::`）
            if isBoundaryBefore(index: index, in: units),
                let match = matchNumericWeightPrefix(at: index, in: units)
            {
                let kind: TokenKind = match.weight >= 1.0 ? .positiveWeight : .negativeWeight
                weightKindStack.append(kind)
                tokens.append(HighlightToken(kind: kind, utf16Range: NSRange(location: index, length: match.length)))
                index += match.length
                continue
            }

            // 4. 数值权重闭合定界符 `::`
            if unit == 0x3A, index + 1 < count, units[index + 1] == 0x3A {
                let kind = weightKindStack.popLast() ?? .positiveWeight
                tokens.append(HighlightToken(kind: kind, utf16Range: NSRange(location: index, length: 2)))
                index += 2
                continue
            }

            // 5. 花括号加权 `{` / `}`
            if unit == 0x7B || unit == 0x7D {
                tokens.append(HighlightToken(kind: .braceStrengthen, utf16Range: NSRange(location: index, length: 1)))
                index += 1
                continue
            }

            // 6. 方括号减权 `[` / `]`
            if unit == 0x5B || unit == 0x5D {
                tokens.append(HighlightToken(kind: .bracketWeaken, utf16Range: NSRange(location: index, length: 1)))
                index += 1
                continue
            }

            // 7. 语义前缀 `artist:` / `character:` / `Text:` / `location:`
            if isBoundaryBefore(index: index, in: units),
                let prefixLength = matchNamespacePrefixLength(at: index, in: units)
            {
                tokens.append(
                    HighlightToken(kind: .namespacePrefix, utf16Range: NSRange(location: index, length: prefixLength)))
                index += prefixLength
                continue
            }

            index += 1
        }

        return tokens
    }

    /// 增量差异原地刷新 `NSTextStorage` 属性：
    /// 先构造覆盖全文的目标属性段，再逐段与当前已有属性比对，仅对确实发生变化的子区间调用 `setAttributes`，
    /// 保留未编辑上下文段落 100% 的 TextKit 2 布局碎片缓存与选区光标。
    @MainActor
    static func applyHighlighting(
        to textStorage: NSTextStorage,
        baseFont: UIFont,
        baseColor: UIColor,
        accentColor: UIColor
    ) {
        let fullLength = textStorage.length
        guard fullLength > 0 else { return }

        let boldFont = derivedFont(from: baseFont, weight: .semibold)
        let mediumFont = derivedFont(from: baseFont, weight: .medium)
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
        ]

        let tokens = tokenize(textStorage.string)
        var targetSegments: [(range: NSRange, attributes: [NSAttributedString.Key: Any])] = []
        targetSegments.reserveCapacity(tokens.count * 2 + 1)

        var cursor = 0
        for token in tokens {
            let start = token.utf16Range.location
            let length = token.utf16Range.length
            guard length > 0, start >= cursor, start + length <= fullLength else {
                continue
            }
            if start > cursor {
                targetSegments.append((NSRange(location: cursor, length: start - cursor), baseAttributes))
            }
            targetSegments.append(
                (
                    token.utf16Range,
                    attributes(
                        for: token.kind,
                        baseFont: baseFont,
                        boldFont: boldFont,
                        mediumFont: mediumFont,
                        accentColor: accentColor
                    )
                )
            )
            cursor = start + length
        }
        if cursor < fullLength {
            targetSegments.append((NSRange(location: cursor, length: fullLength - cursor), baseAttributes))
        }

        var pendingUpdates: [(range: NSRange, attributes: [NSAttributedString.Key: Any])] = []
        for segment in targetSegments {
            let segmentEnd = segment.range.location + segment.range.length
            var pos = segment.range.location
            while pos < segmentEnd {
                var effectiveRange = NSRange(location: 0, length: 0)
                let remaining = NSRange(location: pos, length: segmentEnd - pos)
                let existing = textStorage.attributes(
                    at: pos,
                    longestEffectiveRange: &effectiveRange,
                    in: remaining
                )
                let runEnd = min(segmentEnd, max(pos + 1, effectiveRange.location + effectiveRange.length))
                let subRange = NSRange(location: pos, length: runEnd - pos)
                if !attributesMatch(existing: existing, target: segment.attributes) {
                    if let last = pendingUpdates.last,
                        last.range.location + last.range.length == subRange.location,
                        attributesMatch(existing: last.attributes, target: segment.attributes)
                    {
                        pendingUpdates[pendingUpdates.count - 1].range.length += subRange.length
                    } else {
                        pendingUpdates.append((subRange, segment.attributes))
                    }
                }
                pos = runEnd
            }
        }

        guard !pendingUpdates.isEmpty else { return }
        textStorage.beginEditing()
        defer { textStorage.endEditing() }
        for update in pendingUpdates {
            textStorage.setAttributes(update.attributes, range: update.range)
        }
    }

    @MainActor
    private static func attributes(
        for kind: TokenKind,
        baseFont: UIFont,
        boldFont: UIFont,
        mediumFont: UIFont,
        accentColor: UIColor
    ) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .disabledComment:
            return [
                .font: baseFont,
                .foregroundColor: UIColor.tertiaryLabel,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: UIColor.tertiaryLabel,
            ]
        case .positiveWeight, .braceStrengthen:
            return [
                .font: boldFont,
                .foregroundColor: accentColor,
            ]
        case .negativeWeight, .bracketWeaken:
            return [
                .font: boldFont,
                .foregroundColor: UIColor.systemOrange,
            ]
        case .randomChoice, .characterPipe:
            return [
                .font: boldFont,
                .foregroundColor: UIColor.systemPurple,
            ]
        case .namespacePrefix:
            return [
                .font: mediumFont,
                .foregroundColor: UIColor.systemTeal,
            ]
        }
    }

    @MainActor
    private static func attributesMatch(
        existing: [NSAttributedString.Key: Any],
        target: [NSAttributedString.Key: Any]
    ) -> Bool {
        if existing[.backgroundColor] != nil || existing[.underlineStyle] != nil || existing[.link] != nil {
            return false
        }
        let targetFont = target[.font] as? UIFont
        let existingFont = existing[.font] as? UIFont
        let originalFont = existing[NSAttributedString.Key("NSOriginalFont")] as? UIFont
        guard existingFont == targetFont || (originalFont != nil && originalFont == targetFont) else {
            return false
        }
        guard (existing[.foregroundColor] as? UIColor) == (target[.foregroundColor] as? UIColor) else {
            return false
        }
        let existingStrike = existing[.strikethroughStyle] as? Int ?? 0
        let targetStrike = target[.strikethroughStyle] as? Int ?? 0
        guard existingStrike == targetStrike else {
            return false
        }
        if targetStrike != 0 {
            guard (existing[.strikethroughColor] as? UIColor) == (target[.strikethroughColor] as? UIColor) else {
                return false
            }
        }
        return true
    }

    // MARK: - Lexer Helpers

    private static func isBoundaryBefore(index: Int, in units: [UInt16]) -> Bool {
        guard index > 0 else { return true }
        let prev = units[index - 1]
        switch prev {
        case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x7B, 0x5B, 0x7C, 0x3A, 0xFF0C:
            return true
        default:
            return false
        }
    }

    private static func matchNumericWeightPrefix(
        at start: Int,
        in units: [UInt16]
    ) -> (weight: Double, length: Int)? {
        let count = units.count
        var cursor = start
        if cursor < count, units[cursor] == 0x2D || units[cursor] == 0x2B {
            cursor += 1
        }
        let digitsStart = cursor
        var sawDigit = false
        var sawDot = false
        while cursor < count {
            let u = units[cursor]
            if u >= 0x30 && u <= 0x39 {
                sawDigit = true
                cursor += 1
            } else if u == 0x2E, !sawDot {
                sawDot = true
                cursor += 1
            } else {
                break
            }
        }
        guard sawDigit, cursor > digitsStart else { return nil }
        guard cursor + 1 < count, units[cursor] == 0x3A, units[cursor + 1] == 0x3A else {
            return nil
        }
        let numberString = String(utf16CodeUnits: Array(units[start..<cursor]), count: cursor - start)
        guard let weight = Double(numberString) else { return nil }
        return (weight: weight, length: (cursor + 2) - start)
    }

    private static let namespacePrefixes: [[UInt16]] = [
        Array("artist:".utf16),
        Array("character:".utf16),
        Array("text:".utf16),
        Array("location:".utf16),
        Array("source#".utf16),
        Array("target#".utf16),
    ]

    private static func matchNamespacePrefixLength(at start: Int, in units: [UInt16]) -> Int? {
        let count = units.count
        for prefix in namespacePrefixes {
            let length = prefix.count
            guard start + length <= count else { continue }
            var matched = true
            for offset in 0..<length {
                let actual = asciiLowercased(units[start + offset])
                if actual != prefix[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                return length
            }
        }
        return nil
    }

    private static func asciiLowercased(_ unit: UInt16) -> UInt16 {
        if unit >= 0x41 && unit <= 0x5A {
            return unit + 32
        }
        return unit
    }

    @MainActor
    private static func derivedFont(from baseFont: UIFont, weight: UIFont.Weight) -> UIFont {
        let traits: [UIFontDescriptor.TraitKey: Any] = [.weight: weight]
        let descriptor = baseFont.fontDescriptor.addingAttributes([.traits: traits])
        return UIFont(descriptor: descriptor, size: baseFont.pointSize)
    }
}

/// 基于 TextKit 2（`UITextView(usingTextLayoutManager: true)`）的高性能 NovelAI 提示词输入引擎：
/// - 增量原地语法着色（`{}` / `[]` / `weight::` / `/*...*/` / `||...||` / `|` / `artist:` / `Text:`）；
/// - 中文/日文 IME 组合输入严格安全（`markedTextRange != nil` 期间绝不覆写文本或属性）；
/// - 原生 O(1) `selectedRange` 选区同步与定点调权回写、系统原生 `NSUndoManager` 与滚动跟光标；
/// - 支持独立可滚动（主编辑卡片）与 Form 自适应行高限高滚动（配方编辑表单）双模式。
struct PromptTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isFocused: Bool
    let isDisabled: Bool
    let isEmbeddedInForm: Bool
    let embeddedMinHeight: CGFloat
    let embeddedMaxLines: Int
    let contentInsets: UIEdgeInsets
    let selectionTracker: PromptSelectionTracker
    @Binding var pendingProgrammaticSelection: Range<Int>?
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PromptUITextView {
        let textView = PromptUITextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.keyboardDismissMode = isEmbeddedInForm ? .none : .interactive
        textView.alwaysBounceVertical = !isEmbeddedInForm
        textView.isScrollEnabled = !isEmbeddedInForm
        textView.textContainerInset = contentInsets
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.textColor = .label
        textView.placeholderText = placeholder
        textView.accessibilityHint = placeholder

        textView.onDidMoveToWindow = { [weak textView, weak coordinator = context.coordinator] in
            guard let textView, let coordinator else { return }
            coordinator.handleDidMoveToWindow(textView)
        }
        textView.onAppearanceChanged = { [weak textView, weak coordinator = context.coordinator] in
            guard let textView, let coordinator else { return }
            coordinator.refreshHighlightingIfSafe(in: textView)
        }

        context.coordinator.applyInitialState(to: textView)
        return textView
    }

    func updateUIView(_ textView: PromptUITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        // 1. 静态配置与占位文案幂等 diff
        if textView.placeholderText != placeholder {
            textView.placeholderText = placeholder
            textView.accessibilityHint = placeholder
        }
        let targetEditable = !isDisabled
        if textView.isEditable != targetEditable {
            textView.isEditable = targetEditable
        }
        if textView.textContainerInset != contentInsets {
            textView.textContainerInset = contentInsets
        }
        let desiredKeyboardDismiss: UIScrollView.KeyboardDismissMode = isEmbeddedInForm ? .none : .interactive
        if textView.keyboardDismissMode != desiredKeyboardDismiss {
            textView.keyboardDismissMode = desiredKeyboardDismiss
        }
        if !isEmbeddedInForm {
            if !textView.isScrollEnabled {
                textView.isScrollEnabled = true
            }
            if !textView.alwaysBounceVertical {
                textView.alwaysBounceVertical = true
            }
        }

        // 2. IME 组合输入保护：
        // - 若仅是自身输入回传触发的回声重绘（text == lastReportedText），跳过以保护组合输入；
        // - 若外部发生程序化修改（如点击联想词上屏/清空/格式化/AI 改写，text != lastReportedText），
        //   主动 unmarkText() 并同步最新文本，避免外部操作被吞掉或与模型失同步。
        let isIMEComposingEcho = textView.markedTextRange != nil && text == coordinator.lastReportedText
        if !isIMEComposingEcho {
            let textChanged = textView.text != text
            if textChanged {
                if textView.markedTextRange != nil {
                    textView.unmarkText()
                }
                coordinator.isApplyingProgrammaticUpdate = true
                let previousUTF16Range = textView.selectedRange
                textView.text = text
                coordinator.lastReportedText = text
                coordinator.refreshHighlighting(in: textView)

                if let targetOffsets = pendingProgrammaticSelection,
                    let targetRange = Self.utf16Range(fromCharacterOffsets: targetOffsets, in: text)
                {
                    textView.selectedRange = targetRange
                    if textView.isScrollEnabled {
                        textView.scrollRangeToVisible(targetRange)
                    }
                    Task { @MainActor in
                        pendingProgrammaticSelection = nil
                    }
                } else {
                    let clampedLoc = min(previousUTF16Range.location, (text as NSString).length)
                    let clampedLen = min(previousUTF16Range.length, (text as NSString).length - clampedLoc)
                    textView.selectedRange = NSRange(location: clampedLoc, length: clampedLen)
                }
                coordinator.isApplyingProgrammaticUpdate = false
                selectionTracker.utf16Range = textView.selectedRange
                textView.updatePlaceholderVisibility()
                if isEmbeddedInForm {
                    textView.invalidateIntrinsicContentSize()
                }
            } else if let targetOffsets = pendingProgrammaticSelection,
                let targetRange = Self.utf16Range(fromCharacterOffsets: targetOffsets, in: text)
            {
                coordinator.isApplyingProgrammaticUpdate = true
                textView.selectedRange = targetRange
                if textView.isScrollEnabled {
                    textView.scrollRangeToVisible(targetRange)
                }
                coordinator.isApplyingProgrammaticUpdate = false
                selectionTracker.utf16Range = textView.selectedRange
                Task { @MainActor in
                    pendingProgrammaticSelection = nil
                }
            } else {
                coordinator.refreshHighlightingIfNeededForStyleChange(in: textView)
            }
        }

        // 3. 焦点同步（异步退至当前 SwiftUI AttributeGraph 更新外执行，防止 becomeFirstResponder 触发 _UIHostingView 重入死锁）
        coordinator.scheduleFocusSync(for: textView, shouldFocus: isFocused && targetEditable)
    }

    static func dismantleUIView(_ textView: PromptUITextView, coordinator: Coordinator) {
        coordinator.isDismantling = true
        coordinator.cancelPendingTasks()
        textView.pendingFocusOnWindowAttach = false
        textView.onDidMoveToWindow = nil
        textView.onAppearanceChanged = nil
        textView.delegate = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: PromptUITextView,
        context: Context
    ) -> CGSize? {
        guard isEmbeddedInForm else {
            return nil
        }

        let width = proposal.width ?? textView.bounds.width
        let effectiveWidth = width > 0 ? width : 300
        let font = textView.font ?? UIFont.preferredFont(forTextStyle: .body)
        let maxHeight = max(
            embeddedMinHeight,
            ceil(font.lineHeight * CGFloat(max(embeddedMaxLines, 1)) + contentInsets.top + contentInsets.bottom + 8)
        )

        let measured = textView.sizeThatFits(
            CGSize(width: effectiveWidth, height: .greatestFiniteMagnitude)
        ).height
        let shouldScroll = measured > maxHeight + 1
        if textView.isScrollEnabled != shouldScroll {
            textView.isScrollEnabled = shouldScroll
        }
        let clampedHeight = min(max(ceil(measured), embeddedMinHeight), maxHeight)
        return CGSize(width: effectiveWidth, height: clampedHeight)
    }

    // MARK: - UTF-16 ↔ Character Offsets

    /// 将 UIKit UTF-16 `NSRange` 精确映射为 Swift `Character` 偏移区间（兼容 CJK 与多标量 Emoji）。
    nonisolated static func characterOffsets(fromUTF16Range range: NSRange, in text: String) -> Range<Int>? {
        guard range.location != NSNotFound, range.location >= 0, range.length >= 0 else {
            return nil
        }
        let utf16 = text.utf16
        let totalUTF16 = utf16.count
        let clampedStart = min(range.location, totalUTF16)
        let clampedEnd = min(clampedStart + range.length, totalUTF16)

        let startUTF16 = utf16.index(utf16.startIndex, offsetBy: clampedStart)
        let endUTF16 = utf16.index(utf16.startIndex, offsetBy: clampedEnd)

        let lower = String.Index(startUTF16, within: text) ?? text.startIndex
        let upper = String.Index(endUTF16, within: text) ?? text.endIndex
        let safeLower = min(lower, upper)
        let safeUpper = max(lower, upper)

        let lowerOffset = text.distance(from: text.startIndex, to: safeLower)
        let upperOffset = text.distance(from: text.startIndex, to: safeUpper)
        return lowerOffset..<upperOffset
    }

    /// 将 Swift `Character` 偏移区间精确映射为 UIKit UTF-16 `NSRange`。
    nonisolated static func utf16Range(fromCharacterOffsets offsets: Range<Int>, in text: String) -> NSRange? {
        let charCount = text.count
        let clampedLower = min(max(0, offsets.lowerBound), charCount)
        let clampedUpper = min(max(clampedLower, offsets.upperBound), charCount)

        let lowerIndex = text.index(text.startIndex, offsetBy: clampedLower)
        let upperIndex = text.index(text.startIndex, offsetBy: clampedUpper)

        let utf16 = text.utf16
        let startUTF16 = utf16.distance(from: utf16.startIndex, to: lowerIndex)
        let endUTF16 = utf16.distance(from: utf16.startIndex, to: upperIndex)
        return NSRange(location: startUTF16, length: max(0, endUTF16 - startUTF16))
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PromptTextView
        var isApplyingProgrammaticUpdate = false
        var isDismantling = false
        var lastReportedText: String = ""
        private var focusSyncTask: Task<Void, Never>?
        private var lastHighlightedText: String = ""
        private var lastContentSizeCategory: UIContentSizeCategory?
        private var lastInterfaceStyle: UIUserInterfaceStyle?

        init(parent: PromptTextView) {
            self.parent = parent
        }

        func cancelPendingTasks() {
            focusSyncTask?.cancel()
            focusSyncTask = nil
        }

        func scheduleFocusSync(for textView: PromptUITextView, shouldFocus: Bool) {
            focusSyncTask?.cancel()
            if shouldFocus {
                if textView.isFirstResponder {
                    textView.pendingFocusOnWindowAttach = false
                    return
                }
            } else {
                textView.pendingFocusOnWindowAttach = false
                if !textView.isFirstResponder {
                    return
                }
            }

            focusSyncTask = Task { @MainActor [weak self, weak textView] in
                await Task.yield()
                guard !Task.isCancelled, let self, let textView, !self.isDismantling else { return }
                let wantsFocus = self.parent.isFocused && !self.parent.isDisabled
                if wantsFocus {
                    if textView.window != nil {
                        textView.pendingFocusOnWindowAttach = false
                        if !textView.isFirstResponder {
                            textView.becomeFirstResponder()
                        }
                    } else {
                        textView.pendingFocusOnWindowAttach = true
                    }
                } else {
                    textView.pendingFocusOnWindowAttach = false
                    if textView.isFirstResponder {
                        textView.resignFirstResponder()
                    }
                }
                self.focusSyncTask = nil
            }
        }

        func applyInitialState(to textView: PromptUITextView) {
            isApplyingProgrammaticUpdate = true
            textView.text = parent.text
            lastReportedText = parent.text
            refreshHighlighting(in: textView)
            textView.updatePlaceholderVisibility()
            isApplyingProgrammaticUpdate = false
            if parent.isFocused && !parent.isDisabled {
                textView.pendingFocusOnWindowAttach = true
            }
        }

        func handleDidMoveToWindow(_ textView: PromptUITextView) {
            guard !isDismantling, textView.window != nil else { return }
            if textView.pendingFocusOnWindowAttach && parent.isFocused && !parent.isDisabled {
                scheduleFocusSync(for: textView, shouldFocus: true)
            }
            refreshHighlightingIfNeededForStyleChange(in: textView)
        }

        func refreshHighlighting(in textView: UITextView) {
            let font = UIFont.preferredFont(forTextStyle: .body)
            let accent = textView.tintColor ?? .systemBlue
            let savedRange = textView.selectedRange
            NovelAIPromptSyntaxHighlighter.applyHighlighting(
                to: textView.textStorage,
                baseFont: font,
                baseColor: .label,
                accentColor: accent
            )
            textView.typingAttributes = [
                .font: font,
                .foregroundColor: UIColor.label,
            ]
            let length = (textView.text as NSString).length
            let safeLoc = min(savedRange.location, length)
            let safeLen = min(savedRange.length, length - safeLoc)
            if textView.selectedRange.location != safeLoc || textView.selectedRange.length != safeLen {
                textView.selectedRange = NSRange(location: safeLoc, length: safeLen)
            }
            lastHighlightedText = textView.text ?? ""
            lastContentSizeCategory = textView.traitCollection.preferredContentSizeCategory
            lastInterfaceStyle = textView.traitCollection.userInterfaceStyle
        }

        func refreshHighlightingIfSafe(in textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            isApplyingProgrammaticUpdate = true
            refreshHighlighting(in: textView)
            isApplyingProgrammaticUpdate = false
        }

        func refreshHighlightingIfNeededForStyleChange(in textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            let category = textView.traitCollection.preferredContentSizeCategory
            let style = textView.traitCollection.userInterfaceStyle
            let currentText = textView.text ?? ""
            if currentText != lastHighlightedText
                || category != lastContentSizeCategory
                || style != lastInterfaceStyle
            {
                isApplyingProgrammaticUpdate = true
                refreshHighlighting(in: textView)
                isApplyingProgrammaticUpdate = false
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !isDismantling else { return }
            if !parent.isFocused {
                let onFocusChange = parent.onFocusChange
                Task { @MainActor in
                    onFocusChange(true)
                }
            }
            syncSelection(from: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard !isDismantling else { return }
            if parent.isFocused {
                let onFocusChange = parent.onFocusChange
                Task { @MainActor in
                    onFocusChange(false)
                }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isDismantling else { return }
            let currentText = textView.text ?? ""
            if let promptView = textView as? PromptUITextView {
                promptView.updatePlaceholderVisibility()
            }

            // 仅在 IME 组合输入结束（markedTextRange == nil）时执行原地增量差异语法高亮
            if textView.markedTextRange == nil {
                isApplyingProgrammaticUpdate = true
                refreshHighlighting(in: textView)
                isApplyingProgrammaticUpdate = false
            }
            parent.selectionTracker.utf16Range = textView.selectedRange

            lastReportedText = currentText
            if parent.text != currentText {
                parent.text = currentText
            }
            if parent.isEmbeddedInForm {
                textView.invalidateIntrinsicContentSize()
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticUpdate, !isDismantling else { return }
            syncSelection(from: textView, notifyMove: textView.isFirstResponder)
        }

        private func syncSelection(from textView: UITextView, notifyMove: Bool = false) {
            guard textView.markedTextRange == nil else { return }
            let newRange = textView.selectedRange
            let didChange = parent.selectionTracker.utf16Range != newRange
            parent.selectionTracker.utf16Range = newRange
            if notifyMove && didChange {
                parent.selectionTracker.onSelectionMoved?()
            }
        }
    }
}

/// 承载占位提示、窗口挂载回调与动态字号/暗黑模式追踪的 `UITextView` 轻量容器。
final class PromptUITextView: UITextView {
    var pendingFocusOnWindowAttach = false
    var onDidMoveToWindow: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?

    private let placeholderLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textColor = .placeholderText
        label.font = UIFont.preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        label.isUserInteractionEnabled = false
        return label
    }()

    var placeholderText: String = "" {
        didSet {
            placeholderLabel.text = placeholderText
            setNeedsLayout()
        }
    }

    override var textContainerInset: UIEdgeInsets {
        didSet {
            setNeedsLayout()
        }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configurePlaceholder()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePlaceholder()
    }

    private func configurePlaceholder() {
        addSubview(placeholderLabel)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (self: PromptUITextView, _) in
            self.placeholderLabel.font = UIFont.preferredFont(forTextStyle: .body)
            self.setNeedsLayout()
            self.onAppearanceChanged?()
        }
    }

    func updatePlaceholderVisibility() {
        let hasContent = !(text ?? "").isEmpty || markedTextRange != nil
        placeholderLabel.isHidden = hasContent
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onDidMoveToWindow?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = textContainerInset
        let availableWidth = max(0, bounds.width - inset.left - inset.right)
        if availableWidth > 0 {
            let fitting = placeholderLabel.sizeThatFits(
                CGSize(width: availableWidth, height: .greatestFiniteMagnitude)
            )
            placeholderLabel.frame = CGRect(
                x: inset.left,
                y: inset.top,
                width: availableWidth,
                height: fitting.height
            )
        }
    }
}
