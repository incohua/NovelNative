import Foundation
import GRDB
import Synchronization

/// 基于 `GRDB.swift` 只读 SQLite（FTS5 + 简中索引）的本地 Danbooru 词库检索实现。
/// 同时兼容精简内置库（`tags.zh_cn`）与 Aaalice 同源完整库（`tag_catalog.db` + `zh_translations`）。
public final class GRDBTagCatalogRepository: TagCatalogQuerying, Sendable {
    /// Aaalice `tag_catalog.db` 中 `zh_translations.mode` 的优先级语义。
    public enum BundledTranslationMode: Int, Hashable, Sendable {
        case missing = 0
        case override = 1
    }

    private struct SingleCharCacheKey: Hashable, Sendable {
        let character: String
        let categoryRawValue: Int?
    }

    private struct BundledTranslationCacheKey: Hashable, Sendable {
        let mode: BundledTranslationMode
        let tag: String
    }

    private enum CachedTranslation: Sendable {
        case found(String)
        case missing
    }

    private enum CachedCanonicalMatch: Sendable {
        case found(CanonicalTagMatch)
        case missing
    }

    private let dbQueue: DatabaseQueue
    private let hasInlineZhColumn: Bool
    private let hasZhTranslationsTable: Bool
    private let hasAliasesTable: Bool
    private let translationCache = Mutex<[String: CachedTranslation]>([:])
    private let bundledTranslationCache = Mutex<[BundledTranslationCacheKey: CachedTranslation]>([:])
    private let canonicalTagCache = Mutex<[String: CachedCanonicalMatch]>([:])
    private let postCountCache = Mutex<[String: Int]>([:])
    private let singleCharCache = Mutex<[SingleCharCacheKey: [TagSuggestion]]>([:])
    internal let bundledTranslationDBReadCount = Mutex<Int>(0)
    internal let canonicalTagDBReadCount = Mutex<Int>(0)

    private static let sqlBatchChunkSize = 400
    private static let singleCharCacheFetchLimit = 60
    private static let maxTranslationCacheEntries = 8_000
    private static let maxCanonicalCacheEntries = 8_000

    public init(databaseURL: URL) throws {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: databaseURL.path, configuration: config)
        let capabilities: (hasInlineZh: Bool, hasZhTable: Bool, hasAliases: Bool) = try queue.read { db in
            let columns = try db.columns(in: "tags")
            let hasInlineZh = columns.contains { $0.name.lowercased() == "zh_cn" }
            let hasZhTable = try db.tableExists("zh_translations")
            let hasAliases = try db.tableExists("aliases")
            return (hasInlineZh, hasZhTable, hasAliases)
        }
        self.dbQueue = queue
        self.hasInlineZhColumn = capabilities.hasInlineZh
        self.hasZhTranslationsTable = capabilities.hasZhTable
        self.hasAliasesTable = capabilities.hasAliases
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
        let body = parsed.body

        let rawSuggestions: [TagSuggestion]
        if body.isEmpty {
            guard let effectiveCategory else { return [] }
            rawSuggestions = try await topTags(in: effectiveCategory, limit: clampedLimit)
        } else if Self.containsHanCharacters(body) {
            rawSuggestions = try await searchChinese(query: body, category: effectiveCategory, limit: clampedLimit)
        } else {
            rawSuggestions = try await searchLatin(query: body, category: effectiveCategory, limit: clampedLimit)
        }

        let results = rawSuggestions.map { parsed.applyingInsertionPrefix(to: $0) }
        emittedCount = results.count
        return results
    }

    public func lookupTranslations(for tags: [String]) async -> [String: String] {
        let normalizedKeys = Self.uniqueCanonicalKeys(from: tags)
        guard !normalizedKeys.isEmpty else { return [:] }

        let signpost = PerformanceSignposter.beginTranslationLookup(tagCount: normalizedKeys.count)
        var result: [String: String] = [:]
        defer {
            PerformanceSignposter.endTranslationLookup(signpost, hitCount: result.count)
        }

        var missing: [String] = []
        translationCache.withLock { cache in
            for key in normalizedKeys {
                if let cached = cache[key] {
                    if case .found(let value) = cached {
                        result[key] = value
                    }
                } else {
                    missing.append(key)
                }
            }
        }
        guard !missing.isEmpty else { return result }

        guard let fetched = await fetchTranslationsFromDatabase(for: missing) else {
            return result
        }
        translationCache.withLock { cache in
            if cache.count + missing.count > Self.maxTranslationCacheEntries {
                // 淘汰半数旧条目而非全量清空，避免高频编辑期触发缓存惊群
                let dropCount = cache.count / 2
                var removed = 0
                for key in Array(cache.keys) where removed < dropCount {
                    cache.removeValue(forKey: key)
                    removed += 1
                }
            }
            for key in missing {
                if let value = fetched[key] {
                    cache[key] = .found(value)
                    result[key] = value
                } else {
                    cache[key] = .missing
                }
            }
        }
        return result
    }

    /// 供 `CompositeTagCatalogRepository` 按 Aaalice 优先级读取 `zh_translations` 的纠错覆盖（`override`）或基线兜底（`missing`）。
    /// 若数据包不含 `zh_translations` 表但带有内联 `tags.zh_cn` 列，则在 `.missing` 基线阶段自动回退读取内联译文。
    public func resolveBundledTranslations(
        for tags: [String],
        mode: BundledTranslationMode
    ) async -> [String: String] {
        if !hasZhTranslationsTable {
            guard mode == .missing, hasInlineZhColumn else { return [:] }
            return await lookupTranslations(for: tags)
        }
        let normalizedKeys = Self.uniqueCanonicalKeys(from: tags)
        guard !normalizedKeys.isEmpty else { return [:] }

        var result: [String: String] = [:]
        var missing: [String] = []
        bundledTranslationCache.withLock { cache in
            for key in normalizedKeys {
                let cacheKey = BundledTranslationCacheKey(mode: mode, tag: key)
                if let cached = cache[cacheKey] {
                    if case .found(let value) = cached {
                        result[key] = value
                    }
                } else {
                    missing.append(key)
                }
            }
        }
        guard !missing.isEmpty else { return result }
        let missingKeys = missing

        let fetched: [String: String]
        do {
            bundledTranslationDBReadCount.withLock { $0 += 1 }
            fetched = try await dbQueue.read { db in
                var map: [String: String] = [:]
                for chunk in Self.chunked(missingKeys, size: Self.sqlBatchChunkSize) {
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let sql = """
                        SELECT tag, zh_cn
                        FROM zh_translations
                        WHERE mode = ? AND tag IN (\(placeholders))
                          AND zh_cn IS NOT NULL AND TRIM(zh_cn) <> ''
                        """
                    var args: [any DatabaseValueConvertible] = [mode.rawValue]
                    args.append(contentsOf: chunk)
                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                    for row in rows {
                        let tag: String = row["tag"]
                        let zh: String = row["zh_cn"]
                        let trimmed = zh.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            map[Self.normalizeCanonicalTag(tag)] = trimmed
                        }
                    }
                }
                return map
            }
        } catch {
            Log.storage.error("查询内置译文表失败: \(String(describing: error))")
            return result
        }

        bundledTranslationCache.withLock { cache in
            if cache.count + missingKeys.count > Self.maxTranslationCacheEntries {
                let dropCount = cache.count / 2
                var removed = 0
                for key in Array(cache.keys) where removed < dropCount {
                    cache.removeValue(forKey: key)
                    removed += 1
                }
            }
            for key in missingKeys {
                let cacheKey = BundledTranslationCacheKey(mode: mode, tag: key)
                if let value = fetched[key] {
                    cache[cacheKey] = .found(value)
                    result[key] = value
                } else {
                    cache[cacheKey] = .missing
                }
            }
        }
        return result
    }

    public func lookupPostCounts(for tags: [String]) async -> [String: Int] {
        let normalizedKeys = Self.uniqueCanonicalKeys(from: tags)
        guard !normalizedKeys.isEmpty else { return [:] }

        var result: [String: Int] = [:]
        var missing: [String] = []
        postCountCache.withLock { cache in
            for key in normalizedKeys {
                if let cached = cache[key] {
                    result[key] = cached
                } else {
                    missing.append(key)
                }
            }
        }
        guard !missing.isEmpty else { return result }
        let missingKeys = missing

        let fetched: [String: Int]
        do {
            fetched = try await dbQueue.read { db in
                var map: [String: Int] = [:]
                for chunk in Self.chunked(missingKeys, size: Self.sqlBatchChunkSize) {
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let sql = """
                        SELECT name, post_count
                        FROM tags
                        WHERE name IN (\(placeholders))
                        """
                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
                    for row in rows {
                        let name: String = row["name"]
                        let postCount: Int = row["post_count"]
                        map[Self.normalizeCanonicalTag(name)] = postCount
                    }
                }
                return map
            }
        } catch {
            Log.storage.error("批量查询标签热度失败: \(String(describing: error))")
            return result
        }

        postCountCache.withLock { cache in
            if cache.count > 12_000 {
                cache.removeAll(keepingCapacity: true)
            }
            for (key, value) in fetched {
                cache[key] = value
                result[key] = value
            }
        }
        return result
    }

    public func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch] {
        let normalizedKeys = Self.uniqueCanonicalKeys(from: tags)
        guard !normalizedKeys.isEmpty else { return [:] }

        var result: [String: CanonicalTagMatch] = [:]
        var missing: [String] = []
        canonicalTagCache.withLock { cache in
            for key in normalizedKeys {
                if let cached = cache[key] {
                    if case .found(let match) = cached {
                        result[key] = match
                    }
                } else {
                    missing.append(key)
                }
            }
        }
        guard !missing.isEmpty else { return result }
        let missingKeys = missing
        let shouldQueryAliases = hasAliasesTable

        let fetched: [String: CanonicalTagMatch]
        do {
            canonicalTagDBReadCount.withLock { $0 += 1 }
            fetched = try await dbQueue.read { db in
                var resolved: [String: CanonicalTagMatch] = [:]

                // 1. 批量精确主词查询（命中 tags.name 主键/唯一索引）
                for chunk in Self.chunked(missingKeys, size: Self.sqlBatchChunkSize) {
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let sql = """
                        SELECT name, category, post_count
                        FROM tags
                        WHERE name IN (\(placeholders))
                        """
                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
                    for row in rows {
                        let rawName: String = row["name"]
                        let key = Self.normalizeCanonicalTag(rawName)
                        let categoryCode: Int = row["category"]
                        let postCount: Int = row["post_count"]
                        resolved[key] = CanonicalTagMatch(
                            canonicalKey: key,
                            displayTag: Self.formatDisplayTag(rawName),
                            category: DanbooruTagCategory(rawCategoryCode: categoryCode),
                            postCount: postCount,
                            matchedAlias: nil
                        )
                    }
                }

                // 2. 对未命中的键批量查社区别名表（如 smiling -> smile、sailor_uniform -> serafuku）
                if shouldQueryAliases {
                    let unresolved = missingKeys.filter { resolved[$0] == nil }
                    for chunk in Self.chunked(unresolved, size: Self.sqlBatchChunkSize) {
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                        let sql = """
                            SELECT a.alias AS alias_name, t.name AS tag_name, t.category, t.post_count
                            FROM aliases a
                            JOIN tags t ON t.id = a.tag_id
                            WHERE a.alias IN (\(placeholders))
                            ORDER BY t.post_count DESC, t.name ASC
                            """
                        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
                        for row in rows {
                            let rawAlias: String = row["alias_name"]
                            let aliasKey = Self.normalizeCanonicalTag(rawAlias)
                            guard resolved[aliasKey] == nil else { continue }
                            let rawName: String = row["tag_name"]
                            let canonicalKey = Self.normalizeCanonicalTag(rawName)
                            let categoryCode: Int = row["category"]
                            let postCount: Int = row["post_count"]
                            resolved[aliasKey] = CanonicalTagMatch(
                                canonicalKey: canonicalKey,
                                displayTag: Self.formatDisplayTag(rawName),
                                category: DanbooruTagCategory(rawCategoryCode: categoryCode),
                                postCount: postCount,
                                matchedAlias: Self.formatDisplayTag(rawAlias)
                            )
                        }
                    }
                }

                return resolved
            }
        } catch {
            Log.storage.error("批量规范化查询 Danbooru 标签失败: \(String(describing: error))")
            return result
        }

        canonicalTagCache.withLock { cache in
            if cache.count + missingKeys.count > Self.maxCanonicalCacheEntries {
                let dropCount = cache.count / 2
                var removed = 0
                for key in Array(cache.keys) where removed < dropCount {
                    cache.removeValue(forKey: key)
                    removed += 1
                }
            }
            for key in missingKeys {
                if let match = fetched[key] {
                    cache[key] = .found(match)
                    result[key] = match
                } else {
                    cache[key] = .missing
                }
            }
        }
        return result
    }

    private func fetchTranslationsFromDatabase(for keys: [String]) async -> [String: String]? {
        if hasInlineZhColumn {
            do {
                return try await dbQueue.read { db in
                    var map: [String: String] = [:]
                    for chunk in Self.chunked(keys, size: Self.sqlBatchChunkSize) {
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                        let sql = """
                            SELECT name, zh_cn
                            FROM tags
                            WHERE name IN (\(placeholders))
                              AND zh_cn IS NOT NULL
                              AND TRIM(zh_cn) <> ''
                            """
                        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
                        for row in rows {
                            let name: String = row["name"]
                            let zh: String = row["zh_cn"]
                            map[Self.normalizeCanonicalTag(name)] = zh.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    return map
                }
            } catch {
                Log.storage.error("批量查询标签译文失败: \(String(describing: error))")
                return nil
            }
        }

        if hasZhTranslationsTable {
            let overrides = await resolveBundledTranslations(for: keys, mode: .override)
            let remaining = keys.filter { overrides[$0] == nil }
            guard !remaining.isEmpty else { return overrides }
            let fallbacks = await resolveBundledTranslations(for: remaining, mode: .missing)
            return fallbacks.merging(overrides) { _, overrideValue in overrideValue }
        }

        return [:]
    }

    private func topTags(in category: DanbooruTagCategory, limit: Int) async throws -> [TagSuggestion] {
        let codes = category.catalogCategoryCodes
        guard !codes.isEmpty else { return [] }
        let zhSelect = hasInlineZhColumn ? "t.zh_cn" : "NULL AS zh_cn"
        let placeholders = Array(repeating: "?", count: codes.count).joined(separator: ", ")

        return try await dbQueue.read { db in
            let sql = """
                SELECT t.name, t.category, t.post_count, \(zhSelect)
                FROM tags t
                WHERE t.category IN (\(placeholders))
                ORDER BY t.post_count DESC, t.name ASC
                LIMIT ?
                """
            var args: [any DatabaseValueConvertible] = codes
            args.append(limit)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.map { row in
                let rawName: String = row["name"]
                let formatted = Self.formatDisplayTag(rawName)
                let categoryCode: Int = row["category"]
                let postCount: Int = row["post_count"]
                let zhCN: String? = row["zh_cn"]
                return TagSuggestion(
                    tag: formatted,
                    englishTag: formatted,
                    count: postCount,
                    confidence: nil,
                    localizedTranslation: zhCN,
                    matchedAlias: nil,
                    category: DanbooruTagCategory(rawCategoryCode: categoryCode),
                    source: .localCatalog
                )
            }
        }
    }

    private func searchChinese(
        query: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let simplified = Self.toSimplifiedChinese(query)
        let categoryCodes = category?.catalogCategoryCodes ?? []

        if hasInlineZhColumn {
            return try await searchInlineChinese(
                simplified: simplified,
                categoryCodes: categoryCodes,
                limit: limit
            )
        }
        if hasZhTranslationsTable {
            return try await searchBundledTranslationTable(
                simplified: simplified,
                categoryCodes: categoryCodes,
                limit: limit
            )
        }
        return []
    }

    private func searchInlineChinese(
        simplified: String,
        categoryCodes: [Int],
        limit: Int
    ) async throws -> [TagSuggestion] {
        let upperBound = "\(simplified)\u{FFFF}"
        let categoryClause = Self.categorySQLClause(column: "category", codes: categoryCodes)

        return try await dbQueue.read { db in
            // 第一步：利用 idx_tags_zh_cn B-tree 索引做 O(log N) 精确 + 前缀范围扫描
            let prefixSQL = """
                SELECT name, category, post_count, zh_cn,
                       CASE WHEN zh_cn = ? THEN 0 ELSE 1 END AS match_rank
                FROM tags
                WHERE zh_cn >= ? AND zh_cn < ? \(categoryClause)
                ORDER BY match_rank ASC, post_count DESC, name ASC
                LIMIT ?
                """
            var prefixArgs: [any DatabaseValueConvertible] = [simplified, simplified, upperBound]
            prefixArgs.append(contentsOf: categoryCodes)
            prefixArgs.append(limit)
            let prefixRows = try Row.fetchAll(db, sql: prefixSQL, arguments: StatementArguments(prefixArgs))

            var combinedRows = prefixRows
            let remaining = limit - prefixRows.count
            if remaining > 0 {
                let containsSQL = """
                    SELECT name, category, post_count, zh_cn
                    FROM tags
                    WHERE zh_cn IS NOT NULL AND instr(zh_cn, ?) > 1 \(categoryClause)
                    ORDER BY post_count DESC, name ASC
                    LIMIT ?
                    """
                var containsArgs: [any DatabaseValueConvertible] = [simplified]
                containsArgs.append(contentsOf: categoryCodes)
                containsArgs.append(remaining)
                let containsRows = try Row.fetchAll(db, sql: containsSQL, arguments: StatementArguments(containsArgs))
                combinedRows.append(contentsOf: containsRows)
            }

            return combinedRows.map { row in
                let rawName: String = row["name"]
                let formatted = Self.formatDisplayTag(rawName)
                let categoryCode: Int = row["category"]
                let postCount: Int = row["post_count"]
                let zhCN: String? = row["zh_cn"]
                return TagSuggestion(
                    tag: formatted,
                    englishTag: formatted,
                    count: postCount,
                    confidence: nil,
                    localizedTranslation: zhCN,
                    matchedAlias: nil,
                    category: DanbooruTagCategory(rawCategoryCode: categoryCode),
                    source: .localCatalog
                )
            }
        }
    }

    private func searchBundledTranslationTable(
        simplified: String,
        categoryCodes: [Int],
        limit: Int
    ) async throws -> [TagSuggestion] {
        let escaped = Self.escapeLikePattern(simplified)
        let categoryClause = Self.categorySQLClause(column: "t.category", codes: categoryCodes)

        return try await dbQueue.read { db in
            let sql = """
                SELECT z.tag AS name,
                       COALESCE(t.category, 0) AS category,
                       COALESCE(t.post_count, 0) AS post_count,
                       z.zh_cn AS zh_cn,
                       CASE
                         WHEN z.zh_cn = ? THEN 0
                         WHEN z.zh_cn LIKE ? ESCAPE '\\' THEN 1
                         ELSE 2
                       END AS match_rank
                FROM zh_translations z
                LEFT JOIN tags t ON t.name = z.tag
                WHERE (z.zh_cn = ? OR z.zh_cn LIKE ? ESCAPE '\\' OR z.zh_cn LIKE ? ESCAPE '\\')
                  \(categoryClause)
                ORDER BY match_rank ASC, post_count DESC, z.tag ASC
                LIMIT ?
                """
            var args: [any DatabaseValueConvertible] = [
                simplified,
                "\(escaped)%",
                simplified,
                "\(escaped)%",
                "%\(escaped)%",
            ]
            args.append(contentsOf: categoryCodes)
            args.append(limit)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.map { row in
                let rawName: String = row["name"]
                let formatted = Self.formatDisplayTag(rawName)
                let categoryCode: Int = row["category"]
                let postCount: Int = row["post_count"]
                let zhCN: String? = row["zh_cn"]
                return TagSuggestion(
                    tag: formatted,
                    englishTag: formatted,
                    count: postCount,
                    confidence: nil,
                    localizedTranslation: zhCN,
                    matchedAlias: nil,
                    category: DanbooruTagCategory(rawCategoryCode: categoryCode),
                    source: .localCatalog
                )
            }
        }
    }

    private func searchLatin(
        query: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let cleaned =
            query
            .trimmingCharacters(in: CharacterSet(charactersIn: "{}[] "))
            .replacing("_", with: " ")
            .lowercased()
        guard !cleaned.isEmpty else { return [] }

        let canonicalQuery = Self.normalizeCanonicalTag(cleaned)
        if Self.isSingleASCIIAlphanumeric(cleaned: cleaned, canonicalQuery: canonicalQuery) {
            return try await searchSingleCharacterLatin(
                character: canonicalQuery,
                category: category,
                limit: limit
            )
        }

        let ftsExpression = Self.buildFTSPrefixQuery(from: cleaned)
        let fetchLimit = min(max(limit * 6, 120), 600)
        let categoryCodes = category?.catalogCategoryCodes ?? []
        let categoryClause = Self.categorySQLClause(column: "t.category", codes: categoryCodes)
        let zhSelect = hasInlineZhColumn ? "t.zh_cn" : "NULL AS zh_cn"

        let rawRows: [LatinCandidateRow] = try await dbQueue.read { db in
            var collected: [LatinCandidateRow] = []

            // 1. 精确主词直查（O(log N) 唯一索引），保证高热度复合词绝不挤掉精确命中
            if !canonicalQuery.isEmpty {
                let exactSQL = """
                    SELECT t.name AS term, 0 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                    FROM tags t
                    WHERE t.name = ? \(categoryClause)
                    LIMIT 1
                    """
                var exactArgs: [any DatabaseValueConvertible] = [canonicalQuery]
                exactArgs.append(contentsOf: categoryCodes)
                let exactRows = try Row.fetchAll(db, sql: exactSQL, arguments: StatementArguments(exactArgs))
                collected.append(contentsOf: exactRows.map(LatinCandidateRow.init(row:)))
            }

            if let ftsExpression {
                // 2. 对齐 Aaalice：按 bm25 相关度 + 热度排序，避免长尾复合词把精确/前缀词挤出候选池
                let sql = """
                    SELECT f.term, f.kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                    FROM tag_search f
                    JOIN tags t ON t.id = f.tag_id
                    WHERE tag_search MATCH ? \(categoryClause)
                    ORDER BY bm25(tag_search), t.post_count DESC, t.name ASC
                    LIMIT ?
                    """
                var args: [any DatabaseValueConvertible] = [ftsExpression]
                args.append(contentsOf: categoryCodes)
                args.append(fetchLimit)
                let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
                collected.append(contentsOf: rows.map(LatinCandidateRow.init(row:)))

                // 3. 长度 >= 3 且词首/别名命中不足时，补充词中子串匹配（如 tail -> twintails / ponytail）
                let uniqueIDCount = Set(collected.map(\.tagID)).count
                if canonicalQuery.count >= 3 && uniqueIDCount < limit {
                    let escaped = Self.escapeLikePattern(canonicalQuery)
                    let subLimit = max((limit - uniqueIDCount) * 3, 24)
                    let substringSQL = """
                        SELECT t.name AS term, 0 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                        FROM tags t
                        WHERE t.name LIKE ? ESCAPE '\\' \(categoryClause)
                        ORDER BY t.post_count DESC, t.name ASC
                        LIMIT ?
                        """
                    var subArgs: [any DatabaseValueConvertible] = ["%\(escaped)%"]
                    subArgs.append(contentsOf: categoryCodes)
                    subArgs.append(subLimit)
                    let subRows = try Row.fetchAll(db, sql: substringSQL, arguments: StatementArguments(subArgs))
                    collected.append(contentsOf: subRows.map(LatinCandidateRow.init(row:)))
                }
                return collected
            }

            // 颜文字或纯符号标签（如 @_@）回退前缀 LIKE 查询
            let escaped = Self.escapeLikePattern(canonicalQuery)
            let sql = """
                SELECT t.name AS term, 0 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                FROM tags t
                WHERE t.name LIKE ? ESCAPE '\\' \(categoryClause)
                ORDER BY t.post_count DESC, t.name ASC
                LIMIT ?
                """
            var args: [any DatabaseValueConvertible] = ["\(escaped)%"]
            args.append(contentsOf: categoryCodes)
            args.append(limit)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            collected.append(contentsOf: rows.map(LatinCandidateRow.init(row:)))
            return collected
        }

        return await finalizeLatinSuggestions(rawRows: rawRows, normalizedQuery: cleaned, limit: limit)
    }

    private func searchSingleCharacterLatin(
        character: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let cacheKey = SingleCharCacheKey(character: character, categoryRawValue: category?.rawValue)
        if limit <= Self.singleCharCacheFetchLimit,
            let cached = singleCharCache.withLock({ $0[cacheKey] })
        {
            return Array(cached.prefix(limit))
        }

        let targetLimit = max(limit, Self.singleCharCacheFetchLimit)
        let categoryCodes = category?.catalogCategoryCodes ?? []
        let categoryClause = Self.categorySQLClause(column: "t.category", codes: categoryCodes)
        let zhSelect = hasInlineZhColumn ? "t.zh_cn" : "NULL AS zh_cn"
        let prefixPattern = "\(Self.escapeLikePattern(character))%"
        let shouldQueryAliases = hasAliasesTable

        let rawRows: [LatinCandidateRow] = try await dbQueue.read { db in
            var collected: [LatinCandidateRow] = []

            let exactSQL = """
                SELECT t.name AS term, 0 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                FROM tags t
                WHERE t.name = ? \(categoryClause)
                LIMIT 1
                """
            var exactArgs: [any DatabaseValueConvertible] = [character]
            exactArgs.append(contentsOf: categoryCodes)
            let exactRows = try Row.fetchAll(db, sql: exactSQL, arguments: StatementArguments(exactArgs))
            collected.append(contentsOf: exactRows.map(LatinCandidateRow.init(row:)))

            let prefixSQL = """
                SELECT t.name AS term, 0 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                FROM tags t
                WHERE t.name LIKE ? ESCAPE '\\' \(categoryClause)
                ORDER BY t.post_count DESC, t.name ASC
                LIMIT ?
                """
            var prefixArgs: [any DatabaseValueConvertible] = [prefixPattern]
            prefixArgs.append(contentsOf: categoryCodes)
            prefixArgs.append(targetLimit)
            let prefixRows = try Row.fetchAll(db, sql: prefixSQL, arguments: StatementArguments(prefixArgs))
            collected.append(contentsOf: prefixRows.map(LatinCandidateRow.init(row:)))

            if shouldQueryAliases {
                let aliasSQL = """
                    SELECT a.alias AS term, 1 AS kind, t.id, t.name, t.category, t.post_count, \(zhSelect)
                    FROM aliases a
                    JOIN tags t ON t.id = a.tag_id
                    WHERE a.alias LIKE ? ESCAPE '\\' \(categoryClause)
                    ORDER BY t.post_count DESC, a.alias ASC
                    LIMIT ?
                    """
                var aliasArgs: [any DatabaseValueConvertible] = [prefixPattern]
                aliasArgs.append(contentsOf: categoryCodes)
                aliasArgs.append(targetLimit)
                let aliasRows = try Row.fetchAll(db, sql: aliasSQL, arguments: StatementArguments(aliasArgs))
                collected.append(contentsOf: aliasRows.map(LatinCandidateRow.init(row:)))
            }

            return collected
        }

        let suggestions = await finalizeLatinSuggestions(
            rawRows: rawRows,
            normalizedQuery: character,
            limit: targetLimit
        )
        singleCharCache.withLock { cache in
            if cache.count > 128 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[cacheKey] = Array(suggestions.prefix(Self.singleCharCacheFetchLimit))
        }
        return Array(suggestions.prefix(limit))
    }

    private func finalizeLatinSuggestions(
        rawRows: [LatinCandidateRow],
        normalizedQuery: String,
        limit: Int
    ) async -> [TagSuggestion] {
        // 按 tag_id 去重，优先保留主词命中与更高匹配等级
        var bestByTagID: [Int64: (LatinCandidateRow, Int)] = [:]
        for row in rawRows {
            let rank = Self.matchRank(candidate: row, normalizedQuery: normalizedQuery)
            if let existing = bestByTagID[row.tagID] {
                if rank < existing.1 || (rank == existing.1 && row.kind < existing.0.kind) {
                    bestByTagID[row.tagID] = (row, rank)
                }
            } else {
                bestByTagID[row.tagID] = (row, rank)
            }
        }

        let sorted = bestByTagID.values
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.postCount != rhs.0.postCount { return lhs.0.postCount > rhs.0.postCount }
                return lhs.0.name < rhs.0.name
            }
            .prefix(limit)

        var suggestions: [TagSuggestion] = sorted.map { candidate, _ in
            let formatted = Self.formatDisplayTag(candidate.name)
            let aliasText = candidate.kind == 1 ? Self.formatDisplayTag(candidate.term) : nil
            return TagSuggestion(
                tag: formatted,
                englishTag: formatted,
                count: candidate.postCount,
                confidence: nil,
                localizedTranslation: candidate.zhCN,
                matchedAlias: aliasText,
                category: DanbooruTagCategory(rawCategoryCode: candidate.category),
                source: .localCatalog
            )
        }

        // Aaalice 完整库模式下补全 zh_translations 基线释义
        if !hasInlineZhColumn && hasZhTranslationsTable && !suggestions.isEmpty {
            let translations = await lookupTranslations(for: suggestions.map(\.insertionTag))
            for index in suggestions.indices where suggestions[index].localizedTranslation == nil {
                let key = Self.normalizeCanonicalTag(suggestions[index].insertionTag)
                suggestions[index].localizedTranslation = translations[key]
            }
        }

        return suggestions
    }

    private static func isSingleASCIIAlphanumeric(cleaned: String, canonicalQuery: String) -> Bool {
        guard cleaned.count == 1, canonicalQuery.count == 1, let scalar = canonicalQuery.unicodeScalars.first else {
            return false
        }
        let value = scalar.value
        let isDigit = (0x30...0x39).contains(value)
        let isLowercaseLetter = (0x61...0x7A).contains(value)
        return isDigit || isLowercaseLetter
    }

    private static func matchRank(candidate: LatinCandidateRow, normalizedQuery: String) -> Int {
        let canonicalSpaced = formatDisplayTag(candidate.name).lowercased()
        let termSpaced = candidate.term.replacing("_", with: " ").lowercased()
        if candidate.kind == 0 {
            if canonicalSpaced == normalizedQuery { return 0 }
            if canonicalSpaced.hasPrefix(normalizedQuery) { return 1 }
            // 词边界前缀匹配（如 "hair long" 命中 "long hair"）优先于纯词中子串
            let words = canonicalSpaced.split(separator: " ")
            if words.contains(where: { $0.hasPrefix(normalizedQuery) }) { return 2 }
            if canonicalSpaced.localizedStandardContains(normalizedQuery) { return 5 }
            return 2
        } else {
            if termSpaced == normalizedQuery { return 3 }
            if termSpaced.hasPrefix(normalizedQuery) { return 4 }
            return 6
        }
    }

    private static func categorySQLClause(column: String, codes: [Int]) -> String {
        guard !codes.isEmpty else { return "" }
        let placeholders = Array(repeating: "?", count: codes.count).joined(separator: ", ")
        return "AND \(column) IN (\(placeholders))"
    }

    private static func uniqueCanonicalKeys(from tags: [String]) -> [String] {
        var normalizedKeys: [String] = []
        var seen: Set<String> = []
        for raw in tags {
            let key = normalizeCanonicalTag(raw)
            if !key.isEmpty && seen.insert(key).inserted {
                normalizedKeys.append(key)
            }
        }
        return normalizedKeys
    }

    private static func chunked<T>(_ items: [T], size: Int) -> [[T]] {
        guard !items.isEmpty, size > 0 else { return [] }
        var result: [[T]] = []
        var index = 0
        while index < items.count {
            let end = min(index + size, items.count)
            result.append(Array(items[index..<end]))
            index = end
        }
        return result
    }

    static func buildFTSPrefixQuery(from cleaned: String) -> String? {
        let tokens =
            cleaned
            .split(whereSeparator: { ch in
                ch.isWhitespace || "\"'*^():{}[]".contains(ch)
            })
            .map(String.init)
            .filter { token in
                token.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    static func containsHanCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
        }
    }

    static func toSimplifiedChinese(_ text: String) -> String {
        text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
    }

    static func escapeLikePattern(_ text: String) -> String {
        text
            .replacing("\\", with: "\\\\")
            .replacing("%", with: "\\%")
            .replacing("_", with: "\\_")
    }

    /// 将用户提示词中的单条标签（含外层权重括号、`weight::...::` 或 `artist:`/`character:`/`copyright:` 前缀）归一化为数据库主词格式（下划线小写）。
    public static func normalizeCanonicalTag(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.range(of: "::"),
            let last = text.range(of: "::", options: .backwards),
            first.lowerBound != last.lowerBound
        {
            text = String(text[first.upperBound..<last.lowerBound])
        }
        let wrapperChars = CharacterSet(charactersIn: "{}[] ")
        var stripped =
            text
            .trimmingCharacters(in: wrapperChars)
            .lowercased()
        let removablePrefixes = ["artist:", "character:", "char:", "copyright:", "series:"]
        var didStripPrefix = true
        while didStripPrefix {
            didStripPrefix = false
            for prefix in removablePrefixes where stripped.hasPrefix(prefix) {
                stripped = String(stripped.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: wrapperChars)
                didStripPrefix = true
                break
            }
        }
        guard !stripped.isEmpty else { return "" }
        return
            stripped
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "_")
    }

    /// 将 Danbooru 数据库下划线标签格式化为 NovelAI 推荐的空格形式，保留 `@_@`、`o_o` 等颜文字。
    public static func formatDisplayTag(_ raw: String) -> String {
        guard raw.contains("_") else { return raw }
        let parts = raw.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return raw }
        let allAsciiWordParts = parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "()-'".contains($0)) }
        }
        let hasLongWordPart = parts.contains { part in
            part.filter { $0.isLetter || $0.isNumber }.count > 1
        }
        guard allAsciiWordParts && hasLongWordPart else {
            return raw
        }
        return parts.joined(separator: " ")
    }
}

private struct LatinCandidateRow {
    var term: String
    var kind: Int
    var tagID: Int64
    var name: String
    var category: Int
    var postCount: Int
    var zhCN: String?

    init(row: Row) {
        self.term = row["term"]
        self.kind = row["kind"]
        self.tagID = row["id"]
        self.name = row["name"]
        self.category = row["category"]
        self.postCount = row["post_count"]
        self.zhCN = row["zh_cn"]
    }
}
