import Foundation

/// 解析用户输入词节中的分类前缀（如 `artist:wlop`、`character:frieren`、`meta:`）。
public struct ParsedTagQuery: Equatable, Sendable {
    public let category: DanbooruTagCategory?
    public let body: String
    /// 插入提示词时需要保留的前缀（例如 NovelAI V4+ 画师语法 `artist:`）。
    public let preservedInsertionPrefix: String?

    public init(raw: String) {
        let trimmed =
            raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "{}[]"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let lowered = trimmed.lowercased()
        let prefixMappings: [(prefix: String, category: DanbooruTagCategory, preserve: String?)] = [
            ("artist:", .artist, "artist:"),
            ("character:", .character, nil),
            ("char:", .character, nil),
            ("copyright:", .copyright, nil),
            ("series:", .copyright, nil),
            ("meta:", .meta, nil),
            ("general:", .general, nil),
        ]

        for mapping in prefixMappings where lowered.hasPrefix(mapping.prefix) {
            let startIndex = trimmed.index(trimmed.startIndex, offsetBy: mapping.prefix.count)
            let remainder = String(trimmed[startIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
            self.category = mapping.category
            self.body = remainder
            self.preservedInsertionPrefix = mapping.preserve
            return
        }

        self.category = nil
        self.body = trimmed
        self.preservedInsertionPrefix = nil
    }

    /// 按需给候选标签重新拼上需要保留的语法前缀（如 `artist:`），避免重复前缀与冒号后多余空白。
    public func applyingInsertionPrefix(to suggestion: TagSuggestion) -> TagSuggestion {
        guard let prefix = preservedInsertionPrefix else { return suggestion }
        let normalizedPrefix = prefix.lowercased()

        func applying(to raw: String) -> String {
            var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while body.lowercased().hasPrefix(normalizedPrefix) {
                body = String(body.dropFirst(normalizedPrefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !body.isEmpty else { return raw }
            return "\(prefix)\(body)"
        }

        var updated = suggestion
        updated.tag = applying(to: suggestion.tag)
        updated.englishTag = applying(to: suggestion.englishTag ?? suggestion.tag)
        return updated
    }
}
