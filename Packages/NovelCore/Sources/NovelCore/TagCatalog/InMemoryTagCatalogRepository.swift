import Foundation

/// 用于 SwiftUI 预览与单元测试的内存 Danbooru 中英词库实现。
public struct InMemoryTagCatalogRepository: TagCatalogQuerying, Sendable {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var category: DanbooruTagCategory
        public var postCount: Int
        public var zhCN: String?
        public var aliases: [String]

        public init(
            name: String,
            category: DanbooruTagCategory = .general,
            postCount: Int,
            zhCN: String? = nil,
            aliases: [String] = []
        ) {
            self.name = name
            self.category = category
            self.postCount = postCount
            self.zhCN = zhCN
            self.aliases = aliases
        }
    }

    private let entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    public static func previewSample() -> InMemoryTagCatalogRepository {
        InMemoryTagCatalogRepository(
            entries: [
                Entry(name: "1girl", postCount: 8_340_170, zhCN: "单人女性", aliases: ["sole_female", "1girls"]),
                Entry(name: "solo", postCount: 7_004_983, zhCN: "单人", aliases: ["alone", "single"]),
                Entry(name: "long_hair", postCount: 6_154_167, zhCN: "长发", aliases: ["longhair"]),
                Entry(name: "short_hair", postCount: 3_105_999, zhCN: "短发", aliases: ["shorthair"]),
                Entry(name: "silver_hair", postCount: 920_000, zhCN: "银发"),
                Entry(name: "white_hair", postCount: 1_200_000, zhCN: "白发"),
                Entry(name: "blue_eyes", postCount: 2_100_000, zhCN: "蓝瞳"),
                Entry(name: "red_eyes", postCount: 1_650_000, zhCN: "红瞳"),
                Entry(name: "twintails", postCount: 1_450_000, zhCN: "双马尾", aliases: ["twin_tails", "pigtails"]),
                Entry(name: "ponytail", postCount: 1_180_000, zhCN: "马尾"),
                Entry(name: "serafuku", postCount: 760_000, zhCN: "水手服", aliases: ["sailor_uniform"]),
                Entry(name: "sailor_collar", postCount: 890_000, zhCN: "水手领"),
                Entry(name: "pleated_skirt", postCount: 1_250_000, zhCN: "百褶裙"),
                Entry(name: "neckerchief", postCount: 520_000, zhCN: "领巾"),
                Entry(name: "school_uniform", postCount: 1_980_000, zhCN: "校服"),
                Entry(name: "white_thighhighs", postCount: 480_000, zhCN: "白丝", aliases: ["white_stockings"]),
                Entry(name: "black_thighhighs", postCount: 780_000, zhCN: "黑丝"),
                Entry(name: "smile", postCount: 4_133_912, zhCN: "微笑", aliases: ["smiling"]),
                Entry(name: "blush", postCount: 4_067_622, zhCN: "脸红", aliases: ["blushing"]),
                Entry(name: "looking_at_viewer", postCount: 4_868_146, zhCN: "看向观众"),
                Entry(name: "masterpiece", category: .meta, postCount: 1_950_000, zhCN: "杰作"),
                Entry(name: "best_quality", category: .meta, postCount: 1_800_000, zhCN: "最高画质"),
                Entry(name: "highres", category: .meta, postCount: 8_066_570, zhCN: "高分辨率", aliases: ["hires"]),
                Entry(name: "lowres", category: .meta, postCount: 2_200_000, zhCN: "低分辨率"),
                Entry(name: "bad_anatomy", category: .meta, postCount: 320_000, zhCN: "解剖结构错误"),
                Entry(name: "painterly", postCount: 280_000, zhCN: "厚涂风"),
                Entry(name: "film_grain", postCount: 185_000, zhCN: "胶片颗粒"),
                Entry(name: "ciloranko", category: .artist, postCount: 18_500, zhCN: "画师 ciloranko"),
                Entry(name: "rella", category: .artist, postCount: 21_000, zhCN: "画师 rella"),
                Entry(name: "wlop", category: .artist, postCount: 24_000, zhCN: "画师 wlop"),
                Entry(name: "hatsune_miku", category: .character, postCount: 162_000, zhCN: "初音未来", aliases: ["miku"]),
                Entry(name: "vocaloid", category: .copyright, postCount: 245_000, zhCN: "博歌乐"),
            ]
        )
    }

    public func searchTags(prefix: String, limit: Int) async throws -> [TagSuggestion] {
        try await searchTags(prefix: prefix, category: nil, limit: limit)
    }

    public func searchTags(
        prefix: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        guard limit > 0 else { return [] }
        let parsed = ParsedTagQuery(raw: prefix)
        let effectiveCategory = category ?? parsed.category
        let body = parsed.body

        let pool =
            if let effectiveCategory {
                entries.filter { $0.category == effectiveCategory }
            } else {
                entries
            }

        if body.isEmpty {
            guard effectiveCategory != nil else { return [] }
            return
                pool
                .sorted { lhs, rhs in
                    if lhs.postCount != rhs.postCount { return lhs.postCount > rhs.postCount }
                    return lhs.name < rhs.name
                }
                .prefix(limit)
                .map { parsed.applyingInsertionPrefix(to: makeSuggestion(from: $0, matchedAlias: nil)) }
        }

        if GRDBTagCatalogRepository.containsHanCharacters(body) {
            let simplified = GRDBTagCatalogRepository.toSimplifiedChinese(body)
            let matches: [(Entry, Int)] = pool.compactMap { entry in
                guard let zh = entry.zhCN, !zh.isEmpty else { return nil }
                if zh == simplified {
                    return (entry, 0)
                }
                if zh.hasPrefix(simplified) {
                    return (entry, 1)
                }
                if zh.localizedStandardContains(simplified) {
                    return (entry, 2)
                }
                return nil
            }
            return
                matches
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                    if lhs.0.postCount != rhs.0.postCount { return lhs.0.postCount > rhs.0.postCount }
                    return lhs.0.name < rhs.0.name
                }
                .prefix(limit)
                .map { parsed.applyingInsertionPrefix(to: makeSuggestion(from: $0.0, matchedAlias: nil)) }
        }

        let normalizedQuery = body.replacing("_", with: " ").lowercased()
        let matches: [(Entry, Int, String?)] = pool.compactMap { entry in
            let canonicalSpaced = GRDBTagCatalogRepository.formatDisplayTag(entry.name).lowercased()
            if canonicalSpaced == normalizedQuery {
                return (entry, 0, nil)
            }
            if canonicalSpaced.hasPrefix(normalizedQuery) {
                return (entry, 1, nil)
            }
            if canonicalSpaced.localizedStandardContains(normalizedQuery) {
                return (entry, 2, nil)
            }
            for alias in entry.aliases {
                let aliasSpaced = alias.replacing("_", with: " ").lowercased()
                if aliasSpaced == normalizedQuery || aliasSpaced.hasPrefix(normalizedQuery) {
                    return (entry, 3, aliasSpaced)
                }
            }
            return nil
        }

        return
            matches
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.postCount != rhs.0.postCount { return lhs.0.postCount > rhs.0.postCount }
                return lhs.0.name < rhs.0.name
            }
            .prefix(limit)
            .map { parsed.applyingInsertionPrefix(to: makeSuggestion(from: $0.0, matchedAlias: $0.2)) }
    }

    public func lookupPostCounts(for tags: [String]) async -> [String: Int] {
        var table: [String: Int] = [:]
        for entry in entries {
            table[GRDBTagCatalogRepository.normalizeCanonicalTag(entry.name)] = entry.postCount
        }
        var result: [String: Int] = [:]
        for rawTag in tags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(rawTag)
            if let count = table[key] {
                result[key] = count
            }
        }
        return result
    }

    public func lookupTranslations(for tags: [String]) async -> [String: String] {
        var table: [String: String] = [:]
        for entry in entries {
            if let zh = entry.zhCN, !zh.isEmpty {
                table[GRDBTagCatalogRepository.normalizeCanonicalTag(entry.name)] = zh
            }
        }

        var result: [String: String] = [:]
        for rawTag in tags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(rawTag)
            if let zh = table[key] {
                result[key] = zh
            }
        }
        return result
    }

    public func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch] {
        var exactTable: [String: CanonicalTagMatch] = [:]
        var aliasTable: [String: CanonicalTagMatch] = [:]

        for entry in entries.sorted(by: { $0.postCount > $1.postCount }) {
            let canonicalKey = GRDBTagCatalogRepository.normalizeCanonicalTag(entry.name)
            guard !canonicalKey.isEmpty else { continue }
            let display = GRDBTagCatalogRepository.formatDisplayTag(entry.name)
            if exactTable[canonicalKey] == nil {
                exactTable[canonicalKey] = CanonicalTagMatch(
                    canonicalKey: canonicalKey,
                    displayTag: display,
                    category: entry.category,
                    postCount: entry.postCount,
                    matchedAlias: nil
                )
            }
            for alias in entry.aliases {
                let aliasKey = GRDBTagCatalogRepository.normalizeCanonicalTag(alias)
                guard !aliasKey.isEmpty, aliasTable[aliasKey] == nil else { continue }
                aliasTable[aliasKey] = CanonicalTagMatch(
                    canonicalKey: canonicalKey,
                    displayTag: display,
                    category: entry.category,
                    postCount: entry.postCount,
                    matchedAlias: GRDBTagCatalogRepository.formatDisplayTag(alias)
                )
            }
        }

        var result: [String: CanonicalTagMatch] = [:]
        for rawTag in tags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(rawTag)
            guard !key.isEmpty, result[key] == nil else { continue }
            if let exact = exactTable[key] {
                result[key] = exact
            } else if let alias = aliasTable[key] {
                result[key] = alias
            }
        }
        return result
    }

    private func makeSuggestion(from entry: Entry, matchedAlias: String?) -> TagSuggestion {
        let formatted = GRDBTagCatalogRepository.formatDisplayTag(entry.name)
        return TagSuggestion(
            tag: formatted,
            englishTag: formatted,
            count: entry.postCount,
            confidence: nil,
            localizedTranslation: entry.zhCN,
            matchedAlias: matchedAlias,
            category: entry.category,
            source: .localCatalog
        )
    }
}
