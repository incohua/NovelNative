import Foundation

/// AI 看图反推标签二次校准引擎：
/// 将多模态 LLM 返回的原始标签串切分清洗，通过本地 `TagCatalog` 单次批量查表完成主词匹配、
/// 社区别名归一化去重与简体中文释义装配，同时无损保留自定义自然语言模板产出的词库外自由短语。
public enum Img2PromptTagCalibrator {
    private struct CleanedRawToken: Sendable {
        let displayRaw: String
        let canonicalKey: String
        let artistPrefixed: Bool
    }

    /// 对多模态 LLM 返回的原始提示词执行本地词库 O(1) 批量校准与中文释义填充。
    public static func calibrate(
        rawPrompt: String,
        using catalog: any TagCatalogQuerying
    ) async -> [Img2PromptTagCandidate] {
        let tokens = extractTokens(from: rawPrompt)
        guard !tokens.isEmpty else { return [] }

        let lookupKeys = tokens.map(\.canonicalKey)
        let matches = await catalog.resolveCanonicalTags(for: lookupKeys)

        struct DraftEntry {
            let displayTag: String
            let canonicalKey: String
            let category: DanbooruTagCategory?
            var matchStatus: Img2PromptTagCandidate.MatchStatus
        }

        var drafts: [DraftEntry] = []
        var indexByDedupKey: [String: Int] = [:]

        for token in tokens {
            if let match = matches[token.canonicalKey] {
                let finalDisplay = token.artistPrefixed ? "artist:\(match.displayTag)" : match.displayTag
                let dedupKey = token.artistPrefixed ? "artist:\(match.canonicalKey)" : match.canonicalKey
                let status: Img2PromptTagCandidate.MatchStatus =
                    if match.matchedAlias != nil {
                        .aliasNormalized(originalTag: token.displayRaw)
                    } else {
                        .exact
                    }

                if let existingIndex = indexByDedupKey[dedupKey] {
                    // 若前面曾以别名入列、后面又出现精确主词，则升级状态为精确命中而不重复追加
                    if case .aliasNormalized = drafts[existingIndex].matchStatus, case .exact = status {
                        drafts[existingIndex].matchStatus = .exact
                    }
                    continue
                }

                indexByDedupKey[dedupKey] = drafts.count
                drafts.append(
                    DraftEntry(
                        displayTag: finalDisplay,
                        canonicalKey: match.canonicalKey,
                        category: match.category,
                        matchStatus: status
                    )
                )
            } else {
                let dedupKey = token.artistPrefixed ? "artist:\(token.canonicalKey)" : token.canonicalKey
                guard indexByDedupKey[dedupKey] == nil else { continue }
                indexByDedupKey[dedupKey] = drafts.count
                drafts.append(
                    DraftEntry(
                        displayTag: token.displayRaw,
                        canonicalKey: token.canonicalKey,
                        category: nil,
                        matchStatus: .unmatched
                    )
                )
            }
        }

        let translationKeys = drafts.map(\.canonicalKey)
        let translations = await catalog.lookupTranslations(for: translationKeys)

        return drafts.map { draft in
            Img2PromptTagCandidate(
                displayTag: draft.displayTag,
                canonicalKey: draft.canonicalKey,
                localizedTranslation: translations[draft.canonicalKey],
                category: draft.category,
                matchStatus: draft.matchStatus
            )
        }
    }

    /// 将用户勾选后的候选词拼接为规范逗号分隔提示词字符串。
    public static func joinSelectedTags(_ candidates: [Img2PromptTagCandidate]) -> String {
        candidates
            .map { $0.displayTag.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private static func extractTokens(from rawPrompt: String) -> [CleanedRawToken] {
        let unifiedNewlines =
            rawPrompt
            .replacing("\r\n", with: "\n")
            .replacing("\r", with: "\n")

        var result: [CleanedRawToken] = []
        for rawLine in unifiedNewlines.split(separator: "\n", omittingEmptySubsequences: true) {
            // 先按行剥离数字/项目符号列表前缀（确保 `3、t-shirt` 不会在 `、` 转逗号时拆出孤立数字 `"3"`）
            let strippedLine = stripLeadingListMarker(from: String(rawLine))
            let normalizedSeparators =
                strippedLine
                .replacing("，", with: ",")
                .replacing("、", with: ",")

            for rawPart in normalizedSeparators.split(separator: ",") {
                let cleaned = cleanSingleRawTag(String(rawPart))
                guard !cleaned.isEmpty else { continue }
                let unwrappedForPrefix = stripOuterEmphasisWrappers(cleaned).lowercased()
                let hasArtistPrefix = unwrappedForPrefix.hasPrefix("artist:")
                let key = GRDBTagCatalogRepository.normalizeCanonicalTag(cleaned)
                guard !key.isEmpty else { continue }
                result.append(
                    CleanedRawToken(
                        displayRaw: cleaned,
                        canonicalKey: key,
                        artistPrefixed: hasArtistPrefix
                    )
                )
            }
        }
        return result
    }

    private static func cleanSingleRawTag(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = stripLeadingListMarker(from: text)
        if text.hasPrefix("#") {
            let dropped = String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dropped.isEmpty {
                text = dropped
            }
        }
        text = stripMatchedOuterQuotes(from: text)
        // 剥离成对引号后再次兼容如 `"1. 1girl"` 这类外包引号的序号列表
        text = stripLeadingListMarker(from: text)
        // 合并内部多余连续空白
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed
    }

    /// 仅剥离开头的列表项符号（`- ` / `* ` / `• ` / `· `）或数字编号（`1. ` / `2) ` / `3、`），
    /// 绝不破坏 `-_-`、`*-*`、`t-shirt`、`girls'` 等合法 Danbooru 符号与颜文字标签。
    private static func stripLeadingListMarker(from input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for prefix in ["- ", "* ", "• ", "· "] where text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
            if changed { continue }

            // 匹配数字序号前缀：如 `1. 1girl`、`2) silver hair`、`3、serafuku`
            var index = text.startIndex
            var digitCount = 0
            while index < text.endIndex, text[index].isASCII, text[index].isNumber {
                index = text.index(after: index)
                digitCount += 1
            }
            if digitCount > 0, digitCount <= 3, index < text.endIndex {
                let delimiter = text[index]
                if delimiter == "." || delimiter == ")" || delimiter == "、" {
                    let afterDelimiter = text.index(after: index)
                    if afterDelimiter < text.endIndex {
                        let requiresWhitespace = delimiter != "、"
                        let hasWhitespace = text[afterDelimiter].isWhitespace
                        if !requiresWhitespace || hasWhitespace {
                            text = String(text[afterDelimiter...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            changed = true
                        }
                    }
                }
            }
        }
        return text
    }

    /// 仅成对剥离外层引号或反引号，避免截断词尾撇号（如 `girls'`、`rockin'`）。
    private static func stripMatchedOuterQuotes(from input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [
            ("\"", "\""),
            ("`", "`"),
            ("“", "”"),
            ("「", "」"),
            ("'", "'"),
        ]
        var changed = true
        while changed && text.count >= 2 {
            changed = false
            for (open, close) in pairs where text.first == open && text.last == close {
                if open == "'" && text.count < 3 {
                    continue
                }
                let inner = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if inner.isEmpty {
                    break
                }
                text = inner
                changed = true
                break
            }
        }
        return text
    }

    private static func stripOuterEmphasisWrappers(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed && text.count >= 2 {
            changed = false
            if (text.first == "{" && text.last == "}") || (text.first == "[" && text.last == "]") {
                text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        return text
    }
}
