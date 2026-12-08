import Foundation

/// V5 引号文本渲染自动预处理工具：
/// 对齐 NovelAI V5 官网前端与 `novelai-bridge-prompt` 边界规则，从基础提示词与角色提示词中收集引号包裹的待渲染文本，
/// 在请求组装层末尾自动拼接官方 `Text:` 块，并保护用户手写 `Text:` 块不被质量词或透明背景标签覆盖。
public enum V5TextRenderingPreprocessor {
    private struct QuotePair {
        let open: Character
        let close: Character
    }

    private static let supportedQuotePairs: [QuotePair] = [
        QuotePair(open: "\"", close: "\""),
        QuotePair(open: "\u{201C}", close: "\u{201D}"),  // “ ... ”
        QuotePair(open: "\u{300C}", close: "\u{300D}"),  // 「 ... 」
        QuotePair(open: "\u{300E}", close: "\u{300F}"),  // 『 ... 』
    ]

    /// 检测文本中是否已包含显式 `Text:` 渲染标记（遵循官方 `TEXT_REGEX` 词法边界，忽略 ASCII 大小写，排除 `Text::` 与转义）。
    public static func hasExplicitTextRenderingMarker(in text: String) -> Bool {
        explicitTextMarkerOffset(in: Array(text)) != nil
    }

    /// 若文本包含顶层显式 `Text:` 渲染块（且不处于 `||...||` 随机块内），将其拆分为「前缀正文」与「原始 `Text:` 尾块」，
    /// 便于在质量词/透明背景插入时始终保持 `Text:` 位于提示词最末尾。
    public static func splitExplicitTextRendering(in text: String) -> (body: String, explicitTextBlock: String?) {
        let chars = Array(text)
        guard let markerIndex = topLevelExplicitTextMarkerOffset(in: chars) else {
            return (text, nil)
        }
        let rawBody = String(chars[..<markerIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedBody = trimTrailingSeparators(rawBody)
        let block = String(chars[markerIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanedBody, block.isEmpty ? nil : block)
    }

    /// 提取文本中所有成对引号（`"..."` / `“...”` / `「...」` / `『...』`）包裹的非空待渲染文字片段，
    /// 自动跳过 `/*...*/` 禁用注释块与反斜杠转义引号，未闭合的孤立引号忽略。
    public static func extractQuotedSegments(from text: String) -> [String] {
        let stripped = PromptTagParser.strippingDisabledTags(from: text)
        let chars = Array(stripped)
        var segments: [String] = []
        var index = 0

        while index < chars.count {
            let current = chars[index]
            if current == "\\" {
                index += 2
                continue
            }
            guard let pair = supportedQuotePairs.first(where: { $0.open == current }) else {
                index += 1
                continue
            }
            if isLikelyInchMark(chars, at: index) {
                index += 1
                continue
            }
            var cursor = index + 1
            var buffer: [Character] = []
            var closed = false
            while cursor < chars.count {
                let ch = chars[cursor]
                if ch == "\\", cursor + 1 < chars.count {
                    buffer.append(chars[cursor + 1])
                    cursor += 2
                    continue
                }
                if ch == pair.close {
                    closed = true
                    break
                }
                buffer.append(ch)
                cursor += 1
            }

            if closed {
                let trimmed = String(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    segments.append(trimmed)
                }
                index = cursor + 1
            } else {
                // 未闭合的孤立引号（如 5" tall）不吞掉后续正文，跳过该引号继续扫描
                index += 1
            }
        }
        return segments
    }

    /// 按 V5 官方规则将从基础提示词与角色提示词收集到的引号文本作为 `Text:` 块附加到已组装提示词的最末尾。
    ///
    /// - Note: 若基础提示词或任意角色提示词已含显式 `Text:` 标记，或未提取到任何引号文本，则原样返回 `assembledBasePrompt`。
    public static func appendAutoTextBlockIfNeeded(
        to assembledBasePrompt: String,
        rawBasePrompt: String,
        characterPrompts: [String]
    ) -> String {
        let cleanedBase = PromptTagParser.strippingDisabledTags(from: rawBasePrompt)
        let cleanedCharacters = characterPrompts.map { PromptTagParser.strippingDisabledTags(from: $0) }

        if hasExplicitTextRenderingMarker(in: cleanedBase)
            || cleanedCharacters.contains(where: { hasExplicitTextRenderingMarker(in: $0) })
        {
            return assembledBasePrompt
        }

        var collected: [String] = []
        collected.append(contentsOf: extractQuotedSegments(from: cleanedBase))
        for characterPrompt in cleanedCharacters {
            collected.append(contentsOf: extractQuotedSegments(from: characterPrompt))
        }
        guard !collected.isEmpty else {
            return assembledBasePrompt
        }

        let joinedText = collected.joined(separator: "\n\n")
        return appendingTextBlock("Text: \(joinedText)", to: assembledBasePrompt)
    }

    /// 将 `Text: ...` 块以符合官方标点习惯的方式拼接到正文最末尾。
    public static func appendingTextBlock(_ textBlock: String, to body: String) -> String {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBlock = textBlock.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBlock.isEmpty else { return trimmedBody }
        guard !trimmedBody.isEmpty else { return trimmedBlock }

        if let last = trimmedBody.last, isTerminalPunctuation(last) {
            return "\(trimmedBody) \(trimmedBlock)"
        }
        return "\(trimmedBody), \(trimmedBlock)"
    }

    /// 识别 `transparent background` 独立词条是否已存在于正提示词中（忽略大小写）。
    public static func containsTransparentBackgroundTag(in text: String) -> Bool {
        let tokens = PromptTagParser.parse(text)
        return tokens.contains { token in
            !token.isDisabled
                && token.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .localizedCaseInsensitiveCompare("transparent background") == .orderedSame
        }
    }

    // MARK: - 词法边界扫描

    private static func explicitTextMarkerOffset(in chars: [Character]) -> Int? {
        var index = 0
        var previous: Character?
        while index < chars.count {
            if chars[index] == "\\" {
                previous = index + 1 < chars.count ? chars[index + 1] : chars[index]
                index += 2
                continue
            }
            if let closedQuoteEnd = closingQuoteIndexIfOpening(chars, at: index) {
                previous = chars[closedQuoteEnd]
                index = closedQuoteEnd + 1
                continue
            }
            if isTextMarker(chars, at: index, previous: previous) {
                return index
            }
            previous = chars[index]
            index += 1
        }
        return nil
    }

    private static func topLevelExplicitTextMarkerOffset(in chars: [Character]) -> Int? {
        var index = 0
        var previous: Character?
        var inRandomizer = false
        while index < chars.count {
            if chars[index] == "\\" {
                previous = index + 1 < chars.count ? chars[index + 1] : chars[index]
                index += 2
                continue
            }
            if index + 1 < chars.count, chars[index] == "|", chars[index + 1] == "|" {
                inRandomizer.toggle()
                previous = "|"
                index += 2
                continue
            }
            if !inRandomizer, let closedQuoteEnd = closingQuoteIndexIfOpening(chars, at: index) {
                previous = chars[closedQuoteEnd]
                index = closedQuoteEnd + 1
                continue
            }
            if !inRandomizer, isTextMarker(chars, at: index, previous: previous) {
                return index
            }
            previous = chars[index]
            index += 1
        }
        return nil
    }

    /// 判断 `index` 处的 ASCII `"` 是否为紧跟数字后的英寸符号（如 `5" tall`），避免吞噬后续真正引号文本。
    private static func isLikelyInchMark(_ chars: [Character], at index: Int) -> Bool {
        guard chars[index] == "\"", index > 0 else { return false }
        return chars[index - 1].isNumber
    }

    /// 若 `index` 为合法成对引号起始位，返回对应闭合引号索引，跳过引号内部避免误将引号中的 `Text:` 撕裂为顶层块。
    private static func closingQuoteIndexIfOpening(_ chars: [Character], at index: Int) -> Int? {
        let current = chars[index]
        guard let pair = supportedQuotePairs.first(where: { $0.open == current }) else {
            return nil
        }
        if isLikelyInchMark(chars, at: index) {
            return nil
        }
        var cursor = index + 1
        while cursor < chars.count {
            let ch = chars[cursor]
            if ch == "\\" {
                cursor += 2
                continue
            }
            if ch == pair.close {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    /// 遵循官方 `TEXT_REGEX` / `novelai-bridge-prompt` 边界规则：
    /// 忽略 ASCII 大小写匹配 `text:`，排除 `text::`，前驱为空或分隔/标点字符。
    private static func isTextMarker(_ chars: [Character], at index: Int, previous: Character?) -> Bool {
        guard index + 5 <= chars.count else { return false }
        let slice = String(chars[index..<(index + 5)])
        guard slice.lowercased() == "text:" else { return false }
        if index + 5 < chars.count, chars[index + 5] == ":" {
            return false
        }
        guard let previous else { return true }
        return previous.isWhitespace
            || previous == ","
            || previous == "."
            || previous == ":"
            || previous == "["
            || previous == "]"
            || previous == "{"
            || previous == "}"
            || previous == "、"
            || previous == "。"
            || previous == "|"
    }

    private static func isTerminalPunctuation(_ character: Character) -> Bool {
        character == "," || character == "." || character == ":" || character == "、" || character == "。"
    }

    private static func trimTrailingSeparators(_ text: String) -> String {
        var result = text
        while let last = result.last, last == "," || last == "，" || last.isWhitespace {
            result.removeLast()
        }
        return result
    }
}

/// NovelAI V4+ 行内 `|` 多角色语法解析器：
/// 识别顶层单个 `|` 分隔符（严格排除 `||...||` 随机块与 `\*` 转义与 `/*...*/` 禁用注释），
/// 供编辑器一键将行内多角色语法转换为结构化多角色卡片。
public enum InlineCharacterPromptParser {
    public struct ParsedInlinePrompt: Equatable, Sendable {
        public var basePrompt: String
        public var characterPrompts: [String]

        public init(basePrompt: String, characterPrompts: [String]) {
            self.basePrompt = basePrompt
            self.characterPrompts = characterPrompts
        }
    }

    /// 解析包含顶层单竖线 `|` 的行内多角色提示词；未包含有效角色分段时返回 `nil`。
    public static func parse(_ prompt: String) -> ParsedInlinePrompt? {
        let chars = Array(prompt)
        var segmentBounds: [Range<Int>] = []
        var segmentStart = 0
        var index = 0
        var inRandomizer = false

        while index < chars.count {
            let current = chars[index]
            if current == "\\" {
                index += 2
                continue
            }
            if current == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                if let closeIndex = findCommentClose(chars, from: index + 2) {
                    index = closeIndex + 2
                    continue
                }
            }
            if current == "|", index + 1 < chars.count, chars[index + 1] == "|" {
                inRandomizer.toggle()
                index += 2
                continue
            }
            if current == "|", !inRandomizer {
                segmentBounds.append(segmentStart..<index)
                segmentStart = index + 1
                index += 1
                continue
            }
            index += 1
        }

        guard !segmentBounds.isEmpty else { return nil }
        segmentBounds.append(segmentStart..<chars.count)

        let segments = segmentBounds.map { range in
            String(chars[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = segments[0]
        let characters = segments.dropFirst().filter { !$0.isEmpty }
        guard !characters.isEmpty else { return nil }
        return ParsedInlinePrompt(basePrompt: base, characterPrompts: characters)
    }

    private static func findCommentClose(_ chars: [Character], from start: Int) -> Int? {
        var cursor = start
        while cursor + 1 < chars.count {
            if chars[cursor] == "*", chars[cursor + 1] == "/" {
                return cursor
            }
            cursor += 1
        }
        return nil
    }
}

/// 轻量确定性提示词上下文 Token 估算器（无需本地重型 Tokenizer 权重，O(n) 扫描适合实时输入计量）。
///
/// 按模型对应官方有效上下文上限（V4.5: ~512 / V5 Curated: ~703 / V5 Full: ~1471）估算实际送往服务端的有效提示词长度。
public enum PromptTokenEstimator {
    /// 估算单段文本的大致 Token 数（贴合 T5/UMT5 + CLIP 混合分词特征）。
    public static func estimateTokens(for text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        var score = 0.0
        var asciiWordLength = 0

        func flushASCIIWord() {
            guard asciiWordLength > 0 else { return }
            score += Double((asciiWordLength + 3) / 4)
            asciiWordLength = 0
        }

        for scalar in trimmed.unicodeScalars {
            if scalar.properties.isWhitespace {
                flushASCIIWord()
                continue
            }
            if scalar.isASCII {
                if (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 65 && scalar.value <= 90)
                    || (scalar.value >= 97 && scalar.value <= 122)
                    || scalar.value == 95
                {
                    asciiWordLength += 1
                } else {
                    flushASCIIWord()
                    score += 1.0
                }
            } else if isCJKScalar(scalar) {
                flushASCIIWord()
                score += 1.5
            } else {
                flushASCIIWord()
                score += 1.0
            }
        }
        flushASCIIWord()

        // 计入起止控制符余量
        return max(1, Int(score.rounded(.up)) + 2)
    }

    /// 估算指定参数实际发送时的有效正向基础提示词 Token 数（包含数据集前缀、透明背景标签、质量词与 V5 自动 `Text:`）。
    public static func estimateEffectivePositiveTokens(for params: ImageGenerationParams) -> Int {
        let effectiveModel = ImageGenerationRequest.resolveEffectiveModel(for: params)
        let enabledCharacters = Array(
            params.characterPrompts
                .filter(\.isEnabled)
                .prefix(effectiveModel.maxCharacterCount)
        )
        let effectivePrompt = ImageGenerationRequest.composeEffectivePositivePrompt(
            for: params,
            effectiveModel: effectiveModel,
            enabledCharacters: enabledCharacters
        )
        return estimateTokens(for: effectivePrompt)
    }

    /// 估算指定参数实际发送时的有效负向基础提示词 Token 数（包含当前模型对应的负面预设前缀）。
    public static func estimateEffectiveNegativeTokens(for params: ImageGenerationParams) -> Int {
        let effectiveModel = ImageGenerationRequest.resolveEffectiveModel(for: params)
        let effectiveNegative = ImageGenerationRequest.composeEffectiveNegativePrompt(
            for: params,
            effectiveModel: effectiveModel
        )
        return estimateTokens(for: effectiveNegative)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF,  // 平假名、片假名
            0x3400...0x4DBF,  // CJK 扩展 A
            0x4E00...0x9FFF,  // CJK 统一表意文字
            0xAC00...0xD7AF,  // 韩文音节
            0xF900...0xFAFF,  // CJK 兼容象形文字
            0xFF00...0xFFEF:  // 全角字符与标点
            return true
        default:
            return false
        }
    }
}
