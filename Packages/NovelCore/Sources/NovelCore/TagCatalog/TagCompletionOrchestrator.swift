import Foundation

/// 统一的本地优先标签联想与共现预测编排器（对齐 Aaalice `CompletionOrchestrator`）：
/// - 本地毫秒级返回（支持单字符触发、分类前缀 `artist:`、词中子串、中文反查、Jaccard 共现预测）；
/// - 在线结果（Danbooru 公开 API / 官方 `/suggest-tags`）去重追加至尾部不打乱本地排序，并自动补齐本地中文释义。
public struct TagCompletionOrchestrator: Sendable {
    public let tagCatalog: any TagCatalogQuerying
    public let cooccurrencePack: any CooccurrenceDataPackManaging
    public let danbooruOnline: (any DanbooruOnlineTagQuerying)?

    public init(
        tagCatalog: any TagCatalogQuerying,
        cooccurrencePack: any CooccurrenceDataPackManaging,
        danbooruOnline: (any DanbooruOnlineTagQuerying)? = nil
    ) {
        self.tagCatalog = tagCatalog
        self.cooccurrencePack = cooccurrencePack
        self.danbooruOnline = danbooruOnline
    }

    /// 本地毫秒级候选查询：
    /// - 末尾词节非空时查询本地 Danbooru 中英 FTS5 词库（单字符及 `artist:` 分类前缀即刻触发）；
    /// - 末尾词节为空且允许预测且已有前序标签时，查询已安装的共现预测图谱（Jaccard 相似度排序）。
    public func localSuggestions(
        fragment: String,
        existingTags: [String],
        allowCooccurrencePrediction: Bool,
        limit: Int = 30
    ) async -> [TagSuggestion] {
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard Self.shouldSearchFragment(trimmed) else { return [] }
            do {
                return try await tagCatalog.searchTags(prefix: trimmed, category: nil, limit: limit)
            } catch {
                Log.storage.error("本地词库联想查询失败: \(String(describing: error))")
                return []
            }
        }

        guard allowCooccurrencePrediction, !existingTags.isEmpty else { return [] }
        guard let repository = await cooccurrencePack.activeRepository() else { return [] }
        do {
            return try await repository.predictRelatedTags(
                for: existingTags,
                catalog: tagCatalog,
                limit: limit
            )
        } catch {
            Log.storage.error("共现预测查询失败: \(String(describing: error))")
            return []
        }
    }

    /// 异步通过 Danbooru 公开 API 获取在线补充候选（英文 2+ 字符搜索，或逗号后共现相关词）。
    public func danbooruRemoteSuggestions(
        fragment: String,
        existingTags: [String],
        allowCooccurrencePrediction: Bool,
        limit: Int = 30
    ) async -> [TagSuggestion] {
        guard let danbooruOnline else { return [] }
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmed.isEmpty {
            let parsed = ParsedTagQuery(raw: trimmed)
            guard parsed.body.count >= 2, !GRDBTagCatalogRepository.containsHanCharacters(parsed.body) else {
                return []
            }
            return await danbooruOnline.searchTags(
                query: trimmed,
                category: parsed.category,
                limit: limit
            )
        }

        guard allowCooccurrencePrediction, let latestSeed = existingTags.last else { return [] }
        let existingSet = Set(existingTags.map(GRDBTagCatalogRepository.normalizeCanonicalTag))
        let related = await danbooruOnline.relatedTags(for: latestSeed, limit: limit)
        return related.filter { item in
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(item.insertionTag)
            return !key.isEmpty && !existingSet.contains(key)
        }
    }

    /// 对齐 Aaalice `_mergeRemoteWithoutReordering`：
    /// 保持已展示的本地结果顺序稳定不跳动，将本地未命中的在线新词去重追加到尾部，并补全本地中文释义。
    public func mergeLocal(
        _ local: [TagSuggestion],
        withRemote remote: [TagSuggestion],
        limit: Int = 30
    ) async -> [TagSuggestion] {
        guard !remote.isEmpty else { return Array(local.prefix(limit)) }

        var seen: Set<String> = []
        var merged: [TagSuggestion] = []
        merged.reserveCapacity(min(local.count + remote.count, limit))

        for item in local {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(item.insertionTag)
            if !key.isEmpty && seen.insert(key).inserted {
                merged.append(item)
            }
        }

        // 即使本地已满 limit，也像 Aaalice 一样预留一部分尾部补充槽位展示仅在线命中的新词
        let baselineGap = max(0, limit - merged.count)
        let supplementSlots = min(max((limit + 1) / 2, 1), 15)
        let allowedRemoteSlots = max(baselineGap, supplementSlots)

        var missingKeys: [String] = []
        var remoteCandidates: [(key: String, item: TagSuggestion)] = []
        for item in remote {
            if remoteCandidates.count >= allowedRemoteSlots { break }
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(item.insertionTag)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            remoteCandidates.append((key, item))
            if item.localizedTranslation?.isEmpty != false {
                missingKeys.append(key)
            }
        }

        let translations =
            missingKeys.isEmpty ? [:] : await tagCatalog.lookupTranslations(for: missingKeys)

        for (key, var item) in remoteCandidates {
            if item.localizedTranslation?.isEmpty != false {
                item.localizedTranslation = translations[key]
            }
            merged.append(item)
        }

        return merged
    }

    /// 对齐 Aaalice：任意有效英文/汉字单字符或分类前缀（如 `artist:`）即可立即触发本地词库检索。
    public static func shouldSearchFragment(_ fragment: String) -> Bool {
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let parsed = ParsedTagQuery(raw: trimmed)
        if parsed.category != nil {
            return true
        }
        return !parsed.body.isEmpty
    }
}
