import Foundation
import Synchronization

/// 把提示词原文切成词条，只读取不改写；所有修改都由 `PromptTagEditor` 按区间替换原文。
public enum PromptTagParser {
    private struct ParseCacheEntry: Sendable {
        let prompt: String
        let tokens: [PromptTagToken]
    }

    private static let maxParseCacheEntries = 4
    private static let parseCache = Mutex<[ParseCacheEntry]>([])

    public static func parse(_ prompt: String) -> [PromptTagToken] {
        guard !prompt.isEmpty else { return [] }
        if let cached = cachedTokens(for: prompt) {
            return cached
        }
        let tokens = parseUncached(prompt)
        storeCachedTokens(tokens, for: prompt)
        return tokens
    }

    internal static func parseUncached(_ prompt: String) -> [PromptTagToken] {
        let chars = Array(prompt)
        var tokens: [PromptTagToken] = []
        var index = 0
        var inRandomizer = false
        while index < chars.count {
            if isSeparator(chars[index]) {
                index += 1
                continue
            }
            if !inRandomizer, isCharacterSeparator(chars, at: index) {
                index += 1
                continue
            }
            let token =
                parseDisabledBlock(chars, from: index)
                ?? parseNumericBlock(chars, from: index)
                ?? parsePlain(chars, from: index, inRandomizer: &inRandomizer)
            tokens.append(token)
            index = max(token.range.upperBound, index + 1)
        }
        return tokens
    }

    private static func cachedTokens(for prompt: String) -> [PromptTagToken]? {
        parseCache.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.prompt == prompt }) else {
                return nil
            }
            let hit = entries[index]
            if index != entries.count - 1 {
                entries.remove(at: index)
                entries.append(hit)
            }
            return hit.tokens
        }
    }

    private static func storeCachedTokens(_ tokens: [PromptTagToken], for prompt: String) {
        parseCache.withLock { entries in
            if let existingIndex = entries.firstIndex(where: { $0.prompt == prompt }) {
                entries.remove(at: existingIndex)
            }
            entries.append(ParseCacheEntry(prompt: prompt, tokens: tokens))
            if entries.count > maxParseCacheEntries {
                entries.removeFirst(entries.count - maxParseCacheEntries)
            }
        }
    }

    /// 剥离提示词中所有被 `/*...*/` 临时禁用的词条及多余逗号；不含禁用词条时原样返回。
    public static func strippingDisabledTags(from prompt: String) -> String {
        let tokens = parse(prompt)
        let disabledIndices = tokens.indices.filter { tokens[$0].isDisabled }
        guard !disabledIndices.isEmpty else {
            return prompt
        }
        var result = prompt
        for index in disabledIndices.reversed() {
            if let updated = PromptTagEditor.removing(result, tokenAt: index) {
                result = updated
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSeparator(_ character: Character) -> Bool {
        character == "," || character == "，" || character == "、" || character.isWhitespace
    }

    /// 判断指定位置是否为主边界分隔符（逗号、全角逗号、顿号、换行或顶层单竖线 `|`；普通词内空格不算主边界）。
    static func isMajorBoundary(_ chars: [Character], at index: Int, inRandomizer: Bool = false) -> Bool {
        let character = chars[index]
        if character == "," || character == "，" || character == "、" || character.isNewline {
            return true
        }
        return !inRandomizer && isCharacterSeparator(chars, at: index)
    }

    private static func isInlineSpace(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func isCharacterSeparator(_ chars: [Character], at index: Int) -> Bool {
        guard chars[index] == "|" else { return false }
        let prevIsBar = index > 0 && chars[index - 1] == "|"
        let nextIsBar = index + 1 < chars.count && chars[index + 1] == "|"
        let prevIsEscape = index > 0 && chars[index - 1] == "\\"
        return !prevIsBar && !nextIsBar && !prevIsEscape
    }

    // MARK: - 临时禁用注释块

    /// 识别 `/*...*/` 临时禁用词条：剥离外层注释后复用数值权重块与括号权重解析。
    private static func parseDisabledBlock(_ chars: [Character], from start: Int) -> PromptTagToken? {
        guard start + 3 < chars.count, chars[start] == "/", chars[start + 1] == "*" else {
            return nil
        }
        var closeIndex: Int?
        var cursor = start + 2
        while cursor + 1 < chars.count {
            if chars[cursor] == "*", chars[cursor + 1] == "/" {
                closeIndex = cursor
                break
            }
            cursor += 1
        }
        guard let closeIndex else { return nil }

        let rawInner = Array(chars[(start + 2)..<closeIndex])
        let trimmedInner = trimmedWhitespace(rawInner)
        guard !trimmedInner.isEmpty else { return nil }

        let rangeEnd = closeIndex + 2
        if let numeric = parseNumericBlock(trimmedInner, from: 0), numeric.range.upperBound == trimmedInner.count {
            return PromptTagToken(
                range: start..<rangeEnd,
                text: numeric.text,
                emphasis: numeric.emphasis,
                isDisabled: true
            )
        }

        let (core, emphasis) = peelBrackets(trimmedInner)
        guard !core.isEmpty else { return nil }
        return PromptTagToken(
            range: start..<rangeEnd,
            text: core,
            emphasis: emphasis,
            isDisabled: true
        )
    }

    private static func trimmedWhitespace(_ chars: [Character]) -> [Character] {
        var lower = 0
        var upper = chars.count
        while lower < upper, chars[lower].isWhitespace { lower += 1 }
        while upper > lower, chars[upper - 1].isWhitespace { upper -= 1 }
        return Array(chars[lower..<upper])
    }

    // MARK: - 数值权重块

    private static func parseNumericBlock(_ chars: [Character], from start: Int) -> PromptTagToken? {
        guard let (weight, contentStart) = numericOpener(chars, at: start) else { return nil }

        if let marker = nextDoubleColon(chars, from: contentStart) {
            if let opener = numericOpenerStart(chars, before: marker, floor: contentStart) {
                return numericToken(
                    chars, start: start, contentStart: contentStart, contentEnd: opener, rangeEnd: opener,
                    weight: weight)
            }
            return numericToken(
                chars, start: start, contentStart: contentStart, contentEnd: marker, rangeEnd: marker + 2,
                weight: weight)
        }
        return numericToken(
            chars, start: start, contentStart: contentStart, contentEnd: chars.count, rangeEnd: chars.count,
            weight: weight)
    }

    /// 识别 `[-]数字[.数字]::` 开头，返回权重与正文起点。
    private static func numericOpener(_ chars: [Character], at start: Int) -> (Decimal, Int)? {
        var cursor = start
        if cursor < chars.count, chars[cursor] == "-" { cursor += 1 }
        let digitsStart = cursor
        while cursor < chars.count, chars[cursor].isASCII, chars[cursor].isNumber { cursor += 1 }
        guard cursor > digitsStart else { return nil }
        if cursor + 1 < chars.count, chars[cursor] == ".", chars[cursor + 1].isASCII, chars[cursor + 1].isNumber {
            cursor += 1
            while cursor < chars.count, chars[cursor].isASCII, chars[cursor].isNumber { cursor += 1 }
        }
        guard cursor + 1 < chars.count, chars[cursor] == ":", chars[cursor + 1] == ":" else { return nil }
        guard let weight = Decimal(string: String(chars[start..<cursor]), locale: Locale(identifier: "en_US_POSIX"))
        else {
            return nil
        }
        return (weight, cursor + 2)
    }

    private static func nextDoubleColon(_ chars: [Character], from start: Int) -> Int? {
        var cursor = start
        while cursor + 1 < chars.count {
            if chars[cursor] == ":", chars[cursor + 1] == ":" { return cursor }
            cursor += 1
        }
        return nil
    }

    /// `marker` 前紧贴着一个数字（`…, 0.5::`）时，仅当数字前（跳过行内空白）紧邻逗号/换行/顶层竖线等主边界，
    /// 且 `marker` 之后存在非空后续正文时，才认定为下一个数值权重块的开头；
    /// 词内空格后跟数字（如 `1.5::A 3::`、`0.8::year 2024::`）或末尾收尾数字（如 `1.5::a, 3::`）一律视为当前块闭合。
    private static func numericOpenerStart(_ chars: [Character], before marker: Int, floor: Int) -> Int? {
        var cursor = marker
        while cursor > floor, isNumberCharacter(chars[cursor - 1]) { cursor -= 1 }
        guard cursor < marker else { return nil }
        guard hasMajorBoundary(chars, before: cursor, floor: floor) else { return nil }
        guard numericOpener(chars, at: cursor) != nil else { return nil }
        guard hasFollowingTokenContent(chars, after: marker + 2) else { return nil }
        return cursor
    }

    private static func hasMajorBoundary(_ chars: [Character], before cursor: Int, floor: Int) -> Bool {
        var prev = cursor
        while prev > floor, isInlineSpace(chars[prev - 1]) {
            prev -= 1
        }
        guard prev > floor else { return false }
        return isMajorBoundary(chars, at: prev - 1)
    }

    private static func hasFollowingTokenContent(_ chars: [Character], after index: Int) -> Bool {
        var cursor = index
        while cursor < chars.count, isInlineSpace(chars[cursor]) {
            cursor += 1
        }
        guard cursor < chars.count else { return false }
        if isMajorBoundary(chars, at: cursor) {
            return false
        }
        if cursor + 1 < chars.count, chars[cursor] == ":", chars[cursor + 1] == ":" {
            return false
        }
        return true
    }

    private static func isNumberCharacter(_ character: Character) -> Bool {
        character == "-" || character == "." || (character.isASCII && character.isNumber)
    }

    private static func numericToken(
        _ chars: [Character],
        start: Int,
        contentStart: Int,
        contentEnd: Int,
        rangeEnd: Int,
        weight: Decimal
    ) -> PromptTagToken {
        let trimmedContentEnd = trimmedEnd(chars, from: contentStart, to: contentEnd)
        let trimmedRangeEnd = rangeEnd == contentEnd ? trimmedContentEnd : rangeEnd
        let text = String(chars[contentStart..<trimmedContentEnd]).trimmingCharacters(in: .whitespaces)
        return PromptTagToken(
            range: start..<max(trimmedRangeEnd, start + 1),
            text: text,
            emphasis: .numeric(weight)
        )
    }

    /// 去掉区间末尾的空白与分隔符。
    private static func trimmedEnd(_ chars: [Character], from lower: Int, to upper: Int) -> Int {
        var end = upper
        while end > lower, isSeparator(chars[end - 1]) { end -= 1 }
        return end
    }

    // MARK: - 普通词条与括号权重

    private static func parsePlain(
        _ chars: [Character],
        from start: Int,
        inRandomizer: inout Bool
    ) -> PromptTagToken {
        var nextRandomizer = inRandomizer
        let rawEnd: Int
        if let end = scanPlainEnd(chars, from: start, respectingBrackets: true, inRandomizer: &nextRandomizer) {
            rawEnd = end
            inRandomizer = nextRandomizer
        } else {
            nextRandomizer = inRandomizer
            rawEnd =
                scanPlainEnd(chars, from: start, respectingBrackets: false, inRandomizer: &nextRandomizer)
                ?? chars.count
            inRandomizer = nextRandomizer
        }
        var end = rawEnd
        while end > start + 1, chars[end - 1].isWhitespace { end -= 1 }
        let (core, emphasis) = peelBrackets(Array(chars[start..<end]))
        return PromptTagToken(range: start..<end, text: core, emphasis: emphasis)
    }

    /// 返回词条结束位置；括号一直没闭合时返回 nil，由调用方改用忽略括号的扫描。
    private static func scanPlainEnd(
        _ chars: [Character],
        from start: Int,
        respectingBrackets: Bool,
        inRandomizer: inout Bool
    ) -> Int? {
        var depth = 0
        var cursor = start
        while cursor < chars.count {
            let character = chars[cursor]
            if character == "\\" {
                cursor += 2
                continue
            }
            if character == "|", cursor + 1 < chars.count, chars[cursor + 1] == "|" {
                inRandomizer.toggle()
                cursor += 2
                continue
            }
            if respectingBrackets {
                if character == "{" || character == "[" {
                    depth += 1
                } else if character == "}" || character == "]" {
                    depth = max(0, depth - 1)
                }
            }
            if depth == 0 {
                if isMajorBoundary(chars, at: cursor, inRandomizer: inRandomizer) {
                    return cursor
                }
            }
            cursor += 1
        }
        return respectingBrackets && depth > 0 ? nil : chars.count
    }

    /// 逐层剥掉成对的最外层 `{}`（+1）与 `[]`（-1）。
    private static func peelBrackets(_ chars: [Character]) -> (String, PromptEmphasis) {
        var core = chars
        var layers = 0
        while core.count >= 2, let delta = outerPairDelta(core) {
            layers += delta
            core = Array(core[1..<(core.count - 1)])
        }
        let text = String(core).trimmingCharacters(in: .whitespaces)
        return (text, layers == 0 ? .none : .brackets(layers))
    }

    private static func outerPairDelta(_ chars: [Character]) -> Int? {
        let delta: Int
        switch (chars[0], chars[chars.count - 1]) {
        case ("{", "}"): delta = 1
        case ("[", "]"): delta = -1
        default: return nil
        }
        var depth = 0
        for (offset, character) in chars.enumerated() {
            if character == "{" || character == "[" {
                depth += 1
            } else if character == "}" || character == "]" {
                depth -= 1
            }
            if depth <= 0, offset < chars.count - 1 { return nil }
        }
        return depth == 0 ? delta : nil
    }
}
