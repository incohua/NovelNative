import Foundation
import Synchronization

/// 复刻 Aaalice `FastTagService` 的多层本地词库与中文译文融合边界：
/// - 英文与别名优先查已下载的完整 `tag_catalog.db`（22.1 万主词 + 7.1 万别名），未安装时回退内置精简库；
/// - 中文反查与译文解析按 `override 纠错 > 完整 ffdkj 词典 > 内置中文 > missing 基线` 顺序融合，并维护可热失效的融合译文内存缓存。
public final class CompositeTagCatalogRepository: TagCatalogQuerying, Sendable {
    private enum CachedTranslation: Sendable {
        case found(String)
        case missing
    }

    private struct MergedTranslationCacheState: Sendable {
        var generation: UInt64 = 0
        var entries: [String: CachedTranslation] = [:]
    }

    private let bundledCatalog: any TagCatalogQuerying
    private let fullCatalogProvider: @Sendable () async -> GRDBTagCatalogRepository?
    private let zhDictionaryProvider: @Sendable () async -> GRDBZhDictionaryRepository?
    private let mergedTranslationCache = Mutex(MergedTranslationCacheState())
    internal let mergedTranslationMissCount = Mutex<Int>(0)

    private static let maxMergedTranslationCacheEntries = 8_000

    public init(
        bundledCatalog: any TagCatalogQuerying,
        fullCatalogProvider: @escaping @Sendable () async -> GRDBTagCatalogRepository?,
        zhDictionaryProvider: @escaping @Sendable () async -> GRDBZhDictionaryRepository?
    ) {
        self.bundledCatalog = bundledCatalog
        self.fullCatalogProvider = fullCatalogProvider
        self.zhDictionaryProvider = zhDictionaryProvider
    }

    /// 当离线词库包或社区中文词典发生安装、替换或卸载时立即清空融合译文缓存，并递增代数拦截在途旧结果回填。
    public func invalidateCache() {
        mergedTranslationCache.withLock { state in
            state.generation &+= 1
            state.entries.removeAll(keepingCapacity: true)
        }
    }

    public func searchTags(prefix: String, limit: Int) async throws -> [TagSuggestion] {
        try await searchTags(prefix: prefix, category: nil, limit: limit)
    }

    public func searchTags(
        prefix: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let clampedLimit = max(0, min(limit, 100))
        guard clampedLimit > 0 else { return [] }

        let signpost = PerformanceSignposter.beginTagSearch(limit: clampedLimit)
        var emittedCount = 0
        defer {
            PerformanceSignposter.endTagSearch(signpost, resultCount: emittedCount)
        }

        let parsed = ParsedTagQuery(raw: prefix)
        let effectiveCategory = category ?? parsed.category

        if GRDBTagCatalogRepository.containsHanCharacters(parsed.body) {
            let results = try await searchChineseCombined(
                parsed: parsed,
                category: effectiveCategory,
                limit: clampedLimit
            )
            emittedCount = results.count
            return results
        }

        let fullCatalog = await fullCatalogProvider()
        let primaryCatalog: any TagCatalogQuerying = fullCatalog ?? bundledCatalog
        var results = try await primaryCatalog.searchTags(
            prefix: prefix,
            category: category,
            limit: clampedLimit
        )

        // 为缺失中文释义的候选项叠加多层译文（例如完整 tag_catalog.db 命中后由 ffdkj / 内置库补中文）
        let missingKeys = results.compactMap { item -> String? in
            guard item.localizedTranslation?.isEmpty != false else { return nil }
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(item.insertionTag)
            return key.isEmpty ? nil : key
        }
        if !missingKeys.isEmpty {
            let translations = await lookupTranslations(for: missingKeys)
            for index in results.indices where results[index].localizedTranslation?.isEmpty != false {
                let key = GRDBTagCatalogRepository.normalizeCanonicalTag(results[index].insertionTag)
                if let zh = translations[key] {
                    results[index].localizedTranslation = zh
                }
            }
        }
        emittedCount = results.count
        return results
    }

    public func lookupTranslations(for tags: [String]) async -> [String: String] {
        var uniqueKeys: [String] = []
        var seen: Set<String> = []
        for raw in tags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(raw)
            if !key.isEmpty && seen.insert(key).inserted {
                uniqueKeys.append(key)
            }
        }
        guard !uniqueKeys.isEmpty else { return [:] }

        let signpost = PerformanceSignposter.beginTranslationLookup(tagCount: uniqueKeys.count)
        var result: [String: String] = [:]
        defer {
            PerformanceSignposter.endTranslationLookup(signpost, hitCount: result.count)
        }

        var missing: [String] = []
        let startGeneration: UInt64 = mergedTranslationCache.withLock { state in
            for key in uniqueKeys {
                if let cached = state.entries[key] {
                    if case .found(let value) = cached {
                        result[key] = value
                    }
                } else {
                    missing.append(key)
                }
            }
            return state.generation
        }
        guard !missing.isEmpty else { return result }

        mergedTranslationMissCount.withLock { $0 += 1 }
        let fullCatalog = await fullCatalogProvider()
        let zhDictionary = await zhDictionaryProvider()

        var resolved: [String: String] = [:]

        // 1. 人工纠错覆盖（tag_catalog.db zh_translations mode = 1）
        if let fullCatalog {
            let overrides = await fullCatalog.resolveBundledTranslations(for: missing, mode: .override)
            resolved.merge(overrides) { _, newValue in newValue }
        }

        // 2. 完整社区 ffdkj 中文词典
        var remaining = missing.filter { resolved[$0] == nil }
        if !remaining.isEmpty, let zhDictionary {
            let dict = await zhDictionary.lookupTranslations(for: remaining)
            resolved.merge(dict) { existing, _ in existing }
            remaining = missing.filter { resolved[$0] == nil }
        }

        // 3. 内置精简库 6.9 万条简中释义
        if !remaining.isEmpty {
            let bundled = await bundledCatalog.lookupTranslations(for: remaining)
            resolved.merge(bundled) { existing, _ in existing }
            remaining = missing.filter { resolved[$0] == nil }
        }

        // 4. 完整词库基线兜底（tag_catalog.db zh_translations mode = 0）
        if !remaining.isEmpty, let fullCatalog {
            let fallbacks = await fullCatalog.resolveBundledTranslations(for: remaining, mode: .missing)
            resolved.merge(fallbacks) { existing, _ in existing }
        }

        mergedTranslationCache.withLock { state in
            guard state.generation == startGeneration else { return }
            if state.entries.count + missing.count > Self.maxMergedTranslationCacheEntries {
                let dropCount = state.entries.count / 2
                var removed = 0
                for key in Array(state.entries.keys) where removed < dropCount {
                    state.entries.removeValue(forKey: key)
                    removed += 1
                }
            }
            for key in missing {
                if let value = resolved[key] {
                    state.entries[key] = .found(value)
                } else {
                    state.entries[key] = .missing
                }
            }
        }

        for (key, value) in resolved {
            result[key] = value
        }
        return result
    }

    public func lookupPostCounts(for tags: [String]) async -> [String: Int] {
        let fullCatalog = await fullCatalogProvider()
        if let fullCatalog {
            let fullCounts = await fullCatalog.lookupPostCounts(for: tags)
            let missing = tags.filter {
                let key = GRDBTagCatalogRepository.normalizeCanonicalTag($0)
                return !key.isEmpty && fullCounts[key] == nil
            }
            guard !missing.isEmpty else { return fullCounts }
            let bundledCounts = await bundledCatalog.lookupPostCounts(for: missing)
            return bundledCounts.merging(fullCounts) { _, fullValue in fullValue }
        }
        return await bundledCatalog.lookupPostCounts(for: tags)
    }

    public func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch] {
        let fullCatalog = await fullCatalogProvider()
        if let fullCatalog {
            let fullMatches = await fullCatalog.resolveCanonicalTags(for: tags)
            let missing = tags.filter {
                let key = GRDBTagCatalogRepository.normalizeCanonicalTag($0)
                return !key.isEmpty && fullMatches[key] == nil
            }
            guard !missing.isEmpty else { return fullMatches }
            let bundledMatches = await bundledCatalog.resolveCanonicalTags(for: missing)
            return bundledMatches.merging(fullMatches) { _, fullValue in fullValue }
        }
        return await bundledCatalog.resolveCanonicalTags(for: tags)
    }

    private func searchChineseCombined(
        parsed: ParsedTagQuery,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let simplified = GRDBTagCatalogRepository.toSimplifiedChinese(parsed.body)
        let fullCatalog = await fullCatalogProvider()
        let zhDictionary = await zhDictionaryProvider()

        async let ffdkjTask: [TagSuggestion] = {
            guard let zhDictionary else { return [] }
            return (try? await zhDictionary.searchChinese(query: parsed.body, category: category, limit: limit)) ?? []
        }()
        async let bundledTask: [TagSuggestion] = {
            (try? await bundledCatalog.searchTags(prefix: parsed.body, category: category, limit: limit)) ?? []
        }()
        async let fullZhTask: [TagSuggestion] = {
            guard let fullCatalog else { return [] }
            return (try? await fullCatalog.searchTags(prefix: parsed.body, category: category, limit: limit)) ?? []
        }()

        let allCandidates = await ffdkjTask + bundledTask + fullZhTask
        guard !allCandidates.isEmpty else { return [] }

        var mergedByKey: [String: TagSuggestion] = [:]
        for item in allCandidates {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(item.insertionTag)
            guard !key.isEmpty else { continue }
            if let existing = mergedByKey[key] {
                var combined = existing
                if item.count > existing.count {
                    combined.count = item.count
                }
                if combined.localizedTranslation?.isEmpty != false, let zh = item.localizedTranslation {
                    combined.localizedTranslation = zh
                }
                if combined.category == nil {
                    combined.category = item.category
                }
                mergedByKey[key] = combined
            } else {
                mergedByKey[key] = item
            }
        }

        let sorted = mergedByKey.values
            .sorted { lhs, rhs in
                let lhsRank = Self.chineseMatchRank(translation: lhs.localizedTranslation, simplified: simplified)
                let rhsRank = Self.chineseMatchRank(translation: rhs.localizedTranslation, simplified: simplified)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag < rhs.tag
            }
            .prefix(limit)

        return sorted.map { parsed.applyingInsertionPrefix(to: $0) }
    }

    private static func chineseMatchRank(translation: String?, simplified: String) -> Int {
        guard let zh = translation, !zh.isEmpty else { return 3 }
        if zh == simplified { return 0 }
        if zh.hasPrefix(simplified) { return 1 }
        return 2
    }
}
