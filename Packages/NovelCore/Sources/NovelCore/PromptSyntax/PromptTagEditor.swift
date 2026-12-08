import Foundation

/// 对提示词原文做词条级编辑：只替换目标词条所在区间，其余字符（空白、换行、标点）逐字保留。
public enum PromptTagEditor {
    public static let numericStep = Decimal(string: "0.1") ?? 0
    public static let maxNumericWeight = Decimal(10)
    public static let maxBracketLayers = 20

    private static let bracketBase = 1.05

    /// 增强（`step > 0`）或减弱（`step < 0`）第 `index` 个词条；保留临时禁用包裹，索引越界返回 nil。
    public static func adjusting(
        _ prompt: String,
        tokenAt index: Int,
        step: Int,
        style: PromptWeightStyle
    ) -> String? {
        guard let token = token(in: prompt, at: index), step != 0 else { return nil }
        let inner: String
        switch style {
        case .numeric(let allowsNegative):
            inner = numericReplacement(for: token, step: step, allowsNegative: allowsNegative)
        case .brackets:
            inner = bracketReplacement(for: token, step: step)
        }
        let replacement = wrapDisabledIfNeeded(inner, isDisabled: token.isDisabled)
        return replacing(prompt, range: token.range, with: replacement)
    }

    /// 替换第 `index` 个词条的文本并保留原有权重与临时禁用包装；新文本去空白后为空时等同于删除该词条。索引越界返回 nil。
    public static func replacingText(
        _ source: String,
        tokenAt index: Int,
        with newText: String
    ) -> String? {
        guard let token = token(in: source, at: index) else { return nil }
        let cleaned = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return removing(source, tokenAt: index)
        }
        guard cleaned != token.text else {
            return source
        }
        let inner = wrapped(cleaned, emphasis: token.emphasis)
        let replacement = wrapDisabledIfNeeded(inner, isDisabled: token.isDisabled)
        return replacing(source, range: token.range, with: replacement)
    }

    /// 去掉第 `index` 个词条的权重包装，保留临时禁用状态。
    public static func resettingWeight(_ prompt: String, tokenAt index: Int) -> String? {
        guard let token = token(in: prompt, at: index) else { return nil }
        let replacement = wrapDisabledIfNeeded(token.text, isDisabled: token.isDisabled)
        return replacing(prompt, range: token.range, with: replacement)
    }

    /// 切换第 `index` 个词条的临时禁用状态（`/*...*/` 包裹或解包），保留原有文本与权重。索引越界返回 nil。
    public static func togglingDisabled(_ prompt: String, tokenAt index: Int) -> String? {
        guard let token = token(in: prompt, at: index) else { return nil }
        let chars = Array(prompt)
        let rawSlice = String(chars[token.range])
        let replacement: String
        if token.isDisabled {
            if rawSlice.hasPrefix("/*"), rawSlice.hasSuffix("*/"), rawSlice.count >= 4 {
                replacement = String(rawSlice.dropFirst(2).dropLast(2))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                replacement = wrapped(token.text, emphasis: token.emphasis)
            }
        } else {
            replacement = "/*\(rawSlice)*/"
        }
        return replacing(prompt, range: token.range, with: replacement)
    }

    /// 将第 `fromIndex` 个词条移动到 `toIndex` 位置：保留每个词条在原文中的完整切片（含权重与 `/*...*/` 禁用包裹）；
    /// 若原文包含顶层单竖线 `|` 多角色分隔符，保留各词条间的原始分隔符槽位不破坏多角色结构，否则以 `", "` 连接。索引越界返回 nil。
    public static func moving(_ prompt: String, tokenAt fromIndex: Int, to toIndex: Int) -> String? {
        let tokens = PromptTagParser.parse(prompt)
        guard tokens.indices.contains(fromIndex), tokens.indices.contains(toIndex) else {
            return nil
        }
        guard fromIndex != toIndex else {
            return prompt
        }
        let chars = Array(prompt)
        var slices = tokens.map { String(chars[$0.range]) }
        let moved = slices.remove(at: fromIndex)
        slices.insert(moved, at: toIndex)

        var separators: [String] = []
        separators.reserveCapacity(max(0, tokens.count - 1))
        var hasPipeSeparator = false
        if tokens.count > 1 {
            for index in 0..<(tokens.count - 1) {
                let gap = String(chars[tokens[index].range.upperBound..<tokens[index + 1].range.lowerBound])
                if gap.contains("|") {
                    hasPipeSeparator = true
                }
                separators.append(gap)
            }
        }

        guard hasPipeSeparator else {
            return slices.joined(separator: ", ")
        }

        let leading = String(chars[..<tokens[0].range.lowerBound])
        let trailing = String(chars[tokens[tokens.count - 1].range.upperBound...])
        var rebuilt = leading
        for (index, slice) in slices.enumerated() {
            if index > 0 {
                rebuilt += separators[index - 1]
            }
            rebuilt += slice
        }
        rebuilt += trailing
        return rebuilt
    }

    /// 删除第 `index` 个词条及其相邻的一个逗号。
    public static func removing(_ prompt: String, tokenAt index: Int) -> String? {
        guard let token = token(in: prompt, at: index) else { return nil }
        let chars = Array(prompt)
        var lower = token.range.lowerBound
        var upper = token.range.upperBound

        var following = upper
        while following < chars.count, isInlineSpace(chars[following]) { following += 1 }
        if following < chars.count, isComma(chars[following]) {
            following += 1
            while following < chars.count, isInlineSpace(chars[following]) { following += 1 }
            if following < chars.count, chars[following].isNewline, lower == 0 || chars[lower - 1].isNewline {
                following += 1
            }
            upper = following
        } else {
            var preceding = lower
            while preceding > 0, chars[preceding - 1].isWhitespace { preceding -= 1 }
            if preceding > 0, isComma(chars[preceding - 1]) { preceding -= 1 }
            lower = preceding
        }
        return String(chars[..<lower]) + String(chars[upper...])
    }

    // MARK: - 权重计算

    private static func numericReplacement(for token: PromptTagToken, step: Int, allowsNegative: Bool) -> String {
        let proposed: Decimal
        switch token.emphasis {
        case .none:
            proposed = rounded(1 + numericStep * Decimal(step), scale: 2)
        case .numeric(let weight):
            proposed = rounded(weight + numericStep * Decimal(step), scale: 2)
        case .brackets(let layers):
            // 括号权重不是整数倍的 0.1，按方向走到最近的一位小数：`[a]`（0.95）增强得 1.0，`{{a}}`（1.1025）增强得 1.2。
            let exact = pow(bracketBase, Double(layers)) * 10
            let tenths = step > 0 ? exact.rounded(.down) + 1 : exact.rounded(.up) - 1
            proposed = rounded(Decimal(tenths) / 10, scale: 1)
        }

        let lowerBound: Decimal = allowsNegative ? -maxNumericWeight : numericStep
        let next = min(maxNumericWeight, max(lowerBound, proposed))
        return next == 1 ? token.text : "\(next)::\(token.text)::"
    }

    private static func bracketReplacement(for token: PromptTagToken, step: Int) -> String {
        let current: Int
        switch token.emphasis {
        case .none:
            current = 0
        case .brackets(let layers):
            current = layers
        case .numeric(let weight):
            let value = NSDecimalNumber(decimal: weight).doubleValue
            current = value > 0 ? Int((log(value) / log(bracketBase)).rounded()) : -maxBracketLayers
        }

        let next = min(maxBracketLayers, max(-maxBracketLayers, current + step))
        return wrapped(token.text, emphasis: next == 0 ? .none : .brackets(next))
    }

    private static func wrapped(_ text: String, emphasis: PromptEmphasis) -> String {
        switch emphasis {
        case .none:
            return text
        case .numeric(let weight):
            return "\(weight)::\(text)::"
        case .brackets(let layers):
            guard layers != 0 else { return text }
            let open = layers > 0 ? "{" : "["
            let close = layers > 0 ? "}" : "]"
            let count = abs(layers)
            return String(repeating: open, count: count) + text + String(repeating: close, count: count)
        }
    }

    private static func wrapDisabledIfNeeded(_ content: String, isDisabled: Bool) -> String {
        isDisabled ? "/*\(content)*/" : content
    }

    private static func rounded(_ value: Decimal, scale: Int) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, .plain)
        return output
    }

    // MARK: - 区间替换

    private static func token(in prompt: String, at index: Int) -> PromptTagToken? {
        let tokens = PromptTagParser.parse(prompt)
        return tokens.indices.contains(index) ? tokens[index] : nil
    }

    private static func replacing(_ prompt: String, range: Range<Int>, with replacement: String) -> String {
        let chars = Array(prompt)
        return String(chars[..<range.lowerBound]) + replacement + String(chars[range.upperBound...])
    }

    private static func isComma(_ character: Character) -> Bool {
        character == "," || character == "，"
    }

    private static func isInlineSpace(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }
}
