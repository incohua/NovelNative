import Foundation
import NovelCore

/// 提示词词节提取、语言检测、标签补全替换与权重括号辅助纯函数。
nonisolated enum PromptTagHelper {
    /// 光标感知的标签联想上屏替换结果。
    struct CursorSuggestionReplacement: Equatable, Sendable {
        let text: String
        /// 替换后应放置的新光标位置（Swift `Character` 偏移，落在刚插入标签的 `, ` 之后）。
        let cursorOffset: Int
    }
    /// 提取光标所在逗号词节中「从词节起点到光标处」的活跃输入片段（`cursorOffset == nil` 时退化为末尾词节，去掉花/方括号与首尾空白，兼容中英文逗号）。
    static func activeFragment(in prompt: String, cursorOffset: Int? = nil) -> String {
        let cursorIndex = resolvedCursorIndex(in: prompt, cursorOffset: cursorOffset)
        let clauseStart: String.Index
        if let commaIndex = lastSeparatorIndex(in: prompt[..<cursorIndex]) {
            clauseStart = prompt.index(after: commaIndex)
        } else {
            clauseStart = prompt.startIndex
        }
        let segment = prompt[clauseStart..<cursorIndex]
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "{}[]"))
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 提取当前提示词末尾逗号后的待联想词节（去掉包裹花括号与首尾空白，兼容中英文逗号）。
    static func currentTrailingFragment(in prompt: String) -> String {
        activeFragment(in: prompt, cursorOffset: nil)
    }

    /// 判断当前末尾词节是否达到检索门槛（对齐 Aaalice：任意有效中英文单字符或 `artist:` 分类前缀即触发）。
    static func shouldQueryFragment(_ fragment: String) -> Bool {
        TagCompletionOrchestrator.shouldSearchFragment(fragment)
    }

    /// 极轻量 O(N) 预检：判断光标所在词节之外是否存在非空白内容（不调用 `PromptTagParser`、零数组分配，供防抖前快速空态拦截）。
    static func hasContextOutsideActiveClause(in prompt: String, cursorOffset: Int? = nil) -> Bool {
        let cursorIndex = resolvedCursorIndex(in: prompt, cursorOffset: cursorOffset)
        let sepBefore = lastSeparatorIndex(in: prompt[..<cursorIndex])
        let clauseStart = sepBefore.map { prompt.index(after: $0) } ?? prompt.startIndex
        let sepAfter = firstSeparatorIndex(in: prompt[cursorIndex...])
        let clauseEnd = sepAfter ?? prompt.endIndex

        if let sepBefore, containsMeaningfulTagCharacter(in: prompt[..<sepBefore]) {
            return true
        }
        if let sepAfter, containsMeaningfulTagCharacter(in: prompt[prompt.index(after: sepAfter)...]) {
            return true
        }
        if !containsMeaningfulTagCharacter(in: prompt[clauseStart..<cursorIndex]),
            containsMeaningfulTagCharacter(in: prompt[cursorIndex..<clauseEnd])
        {
            return true
        }
        return false
    }

    /// 提取除光标所在活跃词节外的已完成标签列表（供句中/句尾逗号后空词节的共现下一词预测，自动跳过 `/*...*/` 临时禁用词条）。
    static func completedContextTokens(in prompt: String, cursorOffset: Int? = nil) -> [String] {
        guard let cursorOffset else {
            return completedLeadingTokens(in: prompt)
        }
        let cursorIndex = resolvedCursorIndex(in: prompt, cursorOffset: cursorOffset)
        let sepBefore = lastSeparatorIndex(in: prompt[..<cursorIndex])
        let clauseStart = sepBefore.map { prompt.index(after: $0) } ?? prompt.startIndex
        let sepAfter = firstSeparatorIndex(in: prompt[cursorIndex...])
        let clauseEnd = sepAfter ?? prompt.endIndex

        let leadingSlice = prompt[clauseStart..<cursorIndex]
        let trailingSlice = prompt[cursorIndex..<clauseEnd]
        let isInsertingBeforeExistingClause =
            leadingSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !trailingSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let beforeRaw = sepBefore.map { String(prompt[..<$0]) } ?? ""
        let afterRaw: String
        if isInsertingBeforeExistingClause {
            afterRaw = String(prompt[cursorIndex...])
        } else if let sepAfter {
            afterRaw = String(prompt[prompt.index(after: sepAfter)...])
        } else {
            afterRaw = ""
        }

        var seen: Set<String> = []
        var merged: [String] = []
        for rawPart in [beforeRaw, afterRaw] where !rawPart.isEmpty {
            let stripped = PromptTagParser.strippingDisabledTags(from: rawPart)
            for token in normalizedUniqueTokens(from: stripped) {
                let key = token.lowercased()
                if seen.insert(key).inserted {
                    merged.append(token)
                }
            }
        }
        return merged
    }

    /// 提取当前提示词中已完成的前序标签列表（用于逗号后的共现下一词预测，自动跳过 `/*...*/` 临时禁用词条）。
    static func completedLeadingTokens(in prompt: String) -> [String] {
        guard let commaIndex = lastSeparatorIndex(in: prompt[...]) else {
            return []
        }
        let prefix = PromptTagParser.strippingDisabledTags(from: String(prompt[..<commaIndex]))
        return normalizedUniqueTokens(from: prefix)
    }

    /// 根据输入字符自动判断标签联想语言（含平假名/片假名/CJK 汉字时使用 `.jp`，其余使用 `.en`）。
    static func detectLanguage(for fragment: String) -> TagSuggestionLanguage {
        for scalar in fragment.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) {
                return .jp
            }
        }
        return .en
    }

    /// 光标感知的标签上屏替换：精准替换光标所在的活跃词节（或在已有词条起始前无损插入），保留后续词条与规范逗号空格分隔，
    /// 返回新文本与置于刚插入标签 `, ` 之后的新光标字符偏移。
    static func applySuggestion(
        _ tag: String,
        to prompt: String,
        cursorOffset: Int? = nil
    ) -> CursorSuggestionReplacement {
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedFallbackOffset = cursorOffset.map { max(0, min($0, prompt.count)) } ?? prompt.count
        guard !cleanTag.isEmpty else {
            return CursorSuggestionReplacement(text: prompt, cursorOffset: clampedFallbackOffset)
        }

        let cursorIndex = resolvedCursorIndex(in: prompt, cursorOffset: cursorOffset)
        let sepBefore = lastSeparatorIndex(in: prompt[..<cursorIndex])
        let clauseStart = sepBefore.map { prompt.index(after: $0) } ?? prompt.startIndex
        let sepAfter = firstSeparatorIndex(in: prompt[cursorIndex...])
        let clauseEnd = sepAfter ?? prompt.endIndex

        let leadingSlice = prompt[clauseStart..<cursorIndex]
        let trailingSlice = prompt[cursorIndex..<clauseEnd]
        let isInsertingBeforeExistingClause =
            leadingSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !trailingSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let prefixWithSeparator: String
        if let sepBefore {
            let prefix = prompt[..<sepBefore]
            prefixWithSeparator = prefix.isEmpty ? "" : "\(prefix), "
        } else {
            prefixWithSeparator = ""
        }

        let remainder: String
        if isInsertingBeforeExistingClause {
            let rawTail = String(prompt[cursorIndex...])
            remainder = String(rawTail.drop { $0 == " " || $0 == "\t" })
        } else if let sepAfter {
            let afterSep = prompt[prompt.index(after: sepAfter)...]
            let trimmedLeading = String(afterSep.drop { $0 == " " || $0 == "\t" })
            remainder = trimmedLeading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : trimmedLeading
        } else {
            remainder = ""
        }

        let insertedHead = "\(prefixWithSeparator)\(cleanTag), "
        return CursorSuggestionReplacement(
            text: insertedHead + remainder,
            cursorOffset: insertedHead.count
        )
    }

    /// 将选中的联想标签替换掉提示词末尾正在输入的词节，并追加 `, ` 以便继续输入。
    static func replacingTrailingFragment(in prompt: String, with tag: String) -> String {
        applySuggestion(tag, to: prompt, cursorOffset: nil).text
    }

    private static func isClauseSeparator(_ ch: Character) -> Bool {
        ch == "," || ch == "，" || ch == "、" || ch.isNewline
    }

    private static func resolvedCursorIndex(in prompt: String, cursorOffset: Int?) -> String.Index {
        guard let cursorOffset else { return prompt.endIndex }
        let clamped = max(0, min(cursorOffset, prompt.count))
        return prompt.index(prompt.startIndex, offsetBy: clamped)
    }

    private static func lastSeparatorIndex(in slice: Substring) -> String.Index? {
        slice.lastIndex(where: isClauseSeparator)
    }

    private static func firstSeparatorIndex(in slice: Substring) -> String.Index? {
        slice.firstIndex(where: isClauseSeparator)
    }

    private static func containsMeaningfulTagCharacter(in slice: Substring) -> Bool {
        slice.contains { ch in
            !ch.isWhitespace && !isClauseSeparator(ch)
        }
    }

    /// 按当前光标/选区调整对应词条权重（未传选区时回退末尾词条），返回更新后的原文与新字符选区。
    static func adjustingTokenWeight(
        in prompt: String,
        selection: Range<Int>?,
        strengthen: Bool,
        style: PromptWeightStyle = .numeric(allowsNegative: true)
    ) -> PromptTagEditor.SelectionAdjustment? {
        PromptTagEditor.adjusting(
            prompt,
            selection: selection,
            step: strengthen ? 1 : -1,
            style: style
        )
    }

    /// 为提示词末尾最后一个非空词条按数值权重步进（默认 V4.5+ `1.1::tag::` / `0.9::tag::`，回到 `1.0` 时去掉包装）。
    static func adjustingTrailingTokenWeight(
        in prompt: String,
        strengthen: Bool,
        style: PromptWeightStyle = .numeric(allowsNegative: true)
    ) -> String {
        adjustingTokenWeight(
            in: prompt,
            selection: nil,
            strengthen: strengthen,
            style: style
        )?.text ?? prompt
    }

    /// 按 NovelAI 标签分类顺序批量整理提示词：统一标点、下划线转空格、保留 `::` 权重块与颜文字、去重并按类别排序。
    static func formatPrompt(_ raw: String) -> String {
        let cleaned = normalizedUniqueTokens(from: raw)
        let sorted = cleaned.enumerated()
            .sorted { lhs, rhs in
                let lhsCat = classifyTag(lhs.element)
                let rhsCat = classifyTag(rhs.element)
                if lhsCat != rhsCat {
                    return lhsCat < rhsCat
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        return sorted.joined(separator: ", ")
    }

    /// 识别单条标签所属的 NovelAI 分类（忽略外层 `{}`、`[]` 与 `weight::...::` 包装）。
    static func classifyTag(_ token: String) -> PromptTagCategory {
        let core = unwrappedLowercasedCore(of: token)
        guard !core.isEmpty else { return .other }

        if isQualityTag(core) {
            return .quality
        }
        if isStyleOrArtistTag(core) {
            return .style
        }
        if isSubjectTag(core) {
            return .subject
        }
        if isSceneOrLightingTag(core) {
            return .scene
        }
        if isCharacterOrOutfitTag(core) {
            return .character
        }
        return .other
    }

    /// 将原始提示词拆分为去重且清洗后的标签数组（保留 `::` 数值权重块与颜文字）。
    static func splitTokens(from raw: String) -> [String] {
        normalizedUniqueTokens(from: raw)
    }

    /// 从整段提示词中提取画师与画风相关标签（供图库「存为配方」初始化使用）。
    static func extractStyleTags(from raw: String) -> String {
        let tokens = normalizedUniqueTokens(from: raw)
        let styleOnly = tokens.filter { token in
            let category = classifyTag(token)
            return category == .style || category == .quality
        }
        if styleOnly.isEmpty {
            return tokens.joined(separator: ", ")
        }
        return styleOnly.joined(separator: ", ")
    }

    /// 判断单条标签是否为显式画师标签（如 `artist:wlop`、`by ciloranko`，忽略外层权重与禁用包裹）。
    static func isArtistTag(_ token: String) -> Bool {
        let core = unwrappedLowercasedCore(of: token)
        guard !core.isEmpty else { return false }
        return core.hasPrefix("artist:") || core.hasPrefix("by ")
    }

    /// 从提示词中提取所有显式画师标签（保留原始权重与顺序并去重）。
    static func extractArtistTags(from raw: String) -> [String] {
        let stripped = PromptTagParser.strippingDisabledTags(from: raw)
        return normalizedUniqueTokens(from: stripped).filter { isArtistTag($0) }
    }

    /// 剥离提示词中的所有显式画师标签，保留主体、场景、服饰与质量等描述词（用于参考图复刻画风默认隔离画师词）。
    static func strippingArtistTags(from raw: String) -> String {
        let tokens = PromptTagParser.parse(raw)
        let characters = Array(raw)
        let kept = tokens.compactMap { token -> String? in
            guard token.range.lowerBound >= 0, token.range.upperBound <= characters.count else {
                return nil
            }
            let text = String(characters[token.range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return isArtistTag(text) ? nil : text
        }
        return kept.joined(separator: ", ")
    }

    /// 合并主体提示词与预设画风提示词：自动剥离 `/*...*/` 临时禁用词条，保留有效原文不改写并去重。
    /// 默认按 NovelAI 官方推荐将画风/画师串置于主体描述词之前（`placingAdditionFirst = true`）；负向提示词合并可显式置后。
    static func mergePrompts(
        _ base: String,
        with addition: String,
        placingAdditionFirst: Bool = true
    ) -> String {
        let strippedBase = PromptTagParser.strippingDisabledTags(from: base)
        let trimmedBase = strippedBase.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",，"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedAddition = PromptTagParser.strippingDisabledTags(from: addition)
        let extraTokens = normalizedUniqueTokens(from: strippedAddition)
        guard !extraTokens.isEmpty else {
            return trimmedBase
        }
        guard !trimmedBase.isEmpty else {
            return extraTokens.joined(separator: ", ")
        }
        var seen = Set(normalizedUniqueTokens(from: trimmedBase).map { $0.lowercased() })
        let uniqueExtra = extraTokens.filter { seen.insert($0.lowercased()).inserted }
        guard !uniqueExtra.isEmpty else {
            return trimmedBase
        }
        if placingAdditionFirst {
            return "\(uniqueExtra.joined(separator: ", ")), \(trimmedBase)"
        }
        return "\(trimmedBase), \(uniqueExtra.joined(separator: ", "))"
    }

    private static func normalizedUniqueTokens(from raw: String) -> [String] {
        let normalized = normalizePunctuation(raw)
        let rawTokens = splitRespectingWeightBlocks(normalized)

        var seen: Set<String> = []
        var cleaned: [String] = []
        for token in rawTokens {
            let formatted = cleanSingleToken(token)
            guard !formatted.isEmpty else { continue }
            let key = formatted.lowercased()
            if seen.insert(key).inserted {
                cleaned.append(formatted)
            }
        }
        return cleaned
    }

    private static func unwrappedLowercasedCore(of token: String) -> String {
        var text = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/*"), text.hasSuffix("*/"), text.count >= 4 {
            text = String(text.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let first = text.range(of: "::"),
            let last = text.range(of: "::", options: .backwards),
            first.lowerBound != last.lowerBound
        {
            text = String(text[first.upperBound..<last.lowerBound])
        }
        return
            text
            .trimmingCharacters(in: CharacterSet(charactersIn: "{}[] "))
            .lowercased()
    }

    private static func isSubjectTag(_ core: String) -> Bool {
        let exact: Set<String> = [
            "1girl", "2girls", "3girls", "4girls", "5girls", "6+girls",
            "1boy", "2boys", "3boys", "4boys", "5boys", "6+boys",
            "1other", "2others", "solo", "solo focus", "multiple girls", "multiple boys",
            "couple", "group", "no humans", "chibi", "furry", "anthro", "portrait",
        ]
        if exact.contains(core) {
            return true
        }
        return core.hasPrefix("character:") || core.hasSuffix(" focus")
    }

    private static func isStyleOrArtistTag(_ core: String) -> Bool {
        if core.hasPrefix("artist:") || core.hasPrefix("by ") || core.hasSuffix(" style") || core.hasSuffix(" (style)")
        {
            return true
        }
        let keywords = [
            "watercolor", "oil painting", "impasto", "cel shading", "flat color", "flat colors",
            "sketch", "lineart", "monochrome", "greyscale", "grayscale", "pixel art", "retro artstyle",
            "anime", "manga", "comic", "chibi style", "film grain", "chromatic aberration",
            "halftone", "screentone", "traditional media", "ink", "pastel", "gouache",
            "cyberpunk", "steampunk", "gothic", "minimalist", "art nouveau", "ukiyo-e",
            "painterly", "soft shading", "sharp focus", "photorealistic", "realistic",
        ]
        return keywords.contains { containsWholePhrase($0, in: core) }
    }

    private static func isQualityTag(_ core: String) -> Bool {
        if core.hasPrefix("rating:") || core.hasPrefix("year ") {
            return true
        }
        let exactOrContains = [
            "masterpiece", "best quality", "amazing quality", "great quality", "very aesthetic",
            "aesthetic", "absurdres", "highres", "incredibly absurdres", "detailed",
            "highly detailed", "ultra detailed", "no text", "newest", "recent",
            "worst quality", "bad quality", "lowres", "very displeasing", "displeasing",
            "jpeg artifacts", "watermark", "signature", "artistic error",
        ]
        return exactOrContains.contains { core == $0 || containsWholePhrase($0, in: core) }
    }

    private static func isSceneOrLightingTag(_ core: String) -> Bool {
        let keywords = [
            "background", "lighting", "light", "shadow", "sunlight", "moonlight", "starlight",
            "neon", "bokeh", "depth of field", "lens flare", "glow", "reflection", "rain",
            "snow", "wind", "cloud", "sky", "sunset", "sunrise", "night", "day", "twilight",
            "street", "city", "forest", "ocean", "beach", "sea", "mountain", "room", "classroom",
            "window", "indoors", "outdoors", "scenery", "landscape", "wide shot", "close-up",
            "cowboy shot", "upper body", "full body", "from above", "from below", "from behind",
            "dutch angle", "dynamic angle", "cinematic", "atmosphere", "fog", "mist", "petals",
            "cherry blossoms", "water", "fire", "smoke", "sparkles",
        ]
        return keywords.contains { containsWholePhrase($0, in: core) }
    }

    private static func isCharacterOrOutfitTag(_ core: String) -> Bool {
        let keywords = [
            "hair", "eyes", "eye", "bangs", "ponytail", "twintails", "braid", "bob cut",
            "smile", "smiling", "blush", "tears", "crying", "angry", "expressionless", "open mouth",
            "looking at viewer", "looking back", "looking away", "looking up", "looking down",
            "sitting", "standing", "lying", "running", "walking", "jumping", "holding", "arms", "hand",
            "dress", "uniform", "shirt", "skirt", "coat", "jacket", "hoodie", "sweater", "cloak",
            "kimono", "armor", "hat", "ribbon", "bow", "glasses", "earrings", "necklace", "choker",
            "gloves", "stockings", "thighhighs", "socks", "shoes", "boots", "wings", "tail", "ears",
            "horns", "halo", "weapon", "sword", "umbrella", "clothes", "outfit", "cape",
        ]
        return keywords.contains { containsWholePhrase($0, in: core) }
    }

    /// 按词边界匹配短语，避免子串误判（如 `"pink hair"` / `"winking"` 不应误判为 `"ink"`）。
    private static func containsWholePhrase(_ phrase: String, in text: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
            let range = text.range(of: phrase, range: searchStart..<text.endIndex)
        {
            let beforeOK: Bool
            if range.lowerBound == text.startIndex {
                beforeOK = true
            } else {
                let prev = text[text.index(before: range.lowerBound)]
                beforeOK = !(prev.isLetter || prev.isNumber)
            }

            let afterOK: Bool
            if range.upperBound == text.endIndex {
                afterOK = true
            } else {
                let next = text[range.upperBound]
                afterOK = !(next.isLetter || next.isNumber)
            }

            if beforeOK && afterOK {
                return true
            }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    private static func normalizePunctuation(_ input: String) -> String {
        var result = input
        let replacements: [(String, String)] = [
            ("，", ","),
            ("、", ","),
            ("；", ","),
            (";", ","),
            ("｛", "{"),
            ("｝", "}"),
            ("［", "["),
            ("］", "]"),
            ("：", ":"),
            ("\r\n", "\n"),
            ("\r", "\n"),
        ]
        for (source, target) in replacements {
            result = result.replacing(source, with: target)
        }
        return result
    }

    /// 按统一逗号主边界切分词条，保留 `/*...*/` 临时禁用块、数值权重块（含 `1.5::A 3::` 与多标签块）及括号块。
    private static func splitRespectingWeightBlocks(_ input: String) -> [String] {
        let tokens = PromptTagParser.parse(input)
        guard !tokens.isEmpty else { return [] }
        let chars = Array(input)
        return tokens.map { token in
            String(chars[token.range])
        }
    }

    private static func cleanSingleToken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 保留 `/*...*/` 临时禁用包裹，整理内部词条内容
        if trimmed.hasPrefix("/*"), trimmed.hasSuffix("*/"), trimmed.count >= 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            let cleanedInner = cleanSingleToken(inner)
            guard !cleanedInner.isEmpty else { return "" }
            return "/*\(cleanedInner)*/"
        }

        // 保留 `weight::a, b::` 数值权重块结构，仅整理内部子词节
        if let firstDoubleColon = trimmed.range(of: "::"),
            let lastDoubleColon = trimmed.range(of: "::", options: .backwards),
            firstDoubleColon.lowerBound != lastDoubleColon.lowerBound
        {
            let prefix = String(trimmed[..<firstDoubleColon.lowerBound]).trimmingCharacters(in: .whitespaces)
            let innerRaw = String(trimmed[firstDoubleColon.upperBound..<lastDoubleColon.lowerBound])
            let suffix = String(trimmed[lastDoubleColon.upperBound...]).trimmingCharacters(in: .whitespaces)
            let innerParts =
                innerRaw
                .split(separator: ",")
                .map { cleanPlainSegment(String($0)) }
                .filter { !$0.isEmpty }
            guard !innerParts.isEmpty else { return "" }
            return "\(prefix)::\(innerParts.joined(separator: ", "))::\(suffix)"
        }

        // 清理空权重括号
        let strippedWrappers = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "{}[] "))
        guard !strippedWrappers.isEmpty else { return "" }

        return cleanPlainSegment(trimmed)
    }

    private static func cleanPlainSegment(_ segment: String) -> String {
        let collapsedSpaces =
            segment
            .split(whereSeparator: \.isWhitespace)
            .map { replaceTagUnderscores(in: String($0)) }
            .joined(separator: " ")
        return collapsedSpaces.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将 Danbooru 标签词内的下划线转为空格，同时保留颜文字（如 `^_^`、`@_@`、`o_o`）。
    private static func replaceTagUnderscores(in word: String) -> String {
        guard word.contains("_") else { return word }
        let parts = word.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return word }

        let allAsciiWordParts = parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "{}[]()-'".contains($0)) }
        }
        let hasLongWordPart = parts.contains { part in
            part.filter { $0.isLetter || $0.isNumber }.count > 1
        }
        guard allAsciiWordParts && hasLongWordPart else {
            return word
        }
        return parts.joined(separator: " ")
    }
}
