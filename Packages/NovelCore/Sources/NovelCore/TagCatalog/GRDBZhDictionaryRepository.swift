import Foundation
import GRDB
import Synchronization

/// 基于 `GRDB.swift` 只读 SQLite 的社区中文词典实现（兼容 Aaalice 使用的 `ffdkj` `tag.sqlite` 结构）。
public final class GRDBZhDictionaryRepository: Sendable {
    private enum CachedTranslation: Sendable {
        case found(String)
        case missing
    }

    private let dbQueue: DatabaseQueue
    private let translationCache = Mutex<[String: CachedTranslation]>([:])
    internal let translationDBReadCount = Mutex<Int>(0)
    private static let sqlBatchChunkSize = 400
    private static let maxTranslationCacheEntries = 8_000

    public init(databaseURL: URL) throws {
        var config = Configuration()
        config.readonly = true
        self.dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: config)
    }

    /// 按 Aaalice `ZhDictionaryService._search` 逻辑执行繁转简中文反查。
    public func searchChinese(
        query: String,
        category: DanbooruTagCategory? = nil,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedLimit = max(0, min(limit, 100))
        guard !trimmed.isEmpty, clampedLimit > 0 else { return [] }

        let simplified = GRDBTagCatalogRepository.toSimplifiedChinese(trimmed)
        let escaped = GRDBTagCatalogRepository.escapeLikePattern(simplified)
        let categoryCode = category?.danbooruAPICode
        let categoryClause = categoryCode == nil ? "" : "AND category = ?"

        return try await dbQueue.read { db in
            let sql = """
                SELECT name, category, cn_name, post_count,
                       CASE
                         WHEN cn_name = ? THEN 0
                         WHEN cn_name LIKE ? ESCAPE '\\' THEN 1
                         ELSE 2
                       END AS match_rank
                FROM tags
                WHERE cn_name IS NOT NULL
                  AND TRIM(cn_name) <> ''
                  AND (cn_name = ? OR cn_name LIKE ? ESCAPE '\\' OR cn_name LIKE ? ESCAPE '\\')
                  \(categoryClause)
                ORDER BY match_rank ASC, post_count DESC, name ASC
                LIMIT ?
                """
            var args: [any DatabaseValueConvertible] = [
                simplified,
                "\(escaped)%",
                simplified,
                "\(escaped)%",
                "%\(escaped)%",
            ]
            if let categoryCode {
                args.append(categoryCode)
            }
            args.append(clampedLimit)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.map { row in
                let rawName: String = row["name"]
                let formatted = GRDBTagCatalogRepository.formatDisplayTag(rawName)
                let rawCategory: Int = row["category"] ?? 0
                let postCount: Int = row["post_count"] ?? 0
                let cnName: String? = row["cn_name"]
                return TagSuggestion(
                    tag: formatted,
                    englishTag: formatted,
                    count: postCount,
                    confidence: nil,
                    localizedTranslation: cnName?.trimmingCharacters(in: .whitespacesAndNewlines),
                    matchedAlias: nil,
                    category: DanbooruTagCategory(rawCategoryCode: rawCategory),
                    source: .localCatalog
                )
            }
        }
    }

    /// 批量查中文释义（400 条分片 + 内存缓存）。
    public func lookupTranslations(for tags: [String]) async -> [String: String] {
        var normalizedKeys: [String] = []
        var seen: Set<String> = []
        for raw in tags {
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(raw)
            if !key.isEmpty && seen.insert(key).inserted {
                normalizedKeys.append(key)
            }
        }
        guard !normalizedKeys.isEmpty else { return [:] }

        var result: [String: String] = [:]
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
        let missingKeys = missing

        let fetched: [String: String]
        do {
            translationDBReadCount.withLock { $0 += 1 }
            fetched = try await dbQueue.read { db in
                var map: [String: String] = [:]
                var index = 0
                while index < missingKeys.count {
                    let end = min(index + Self.sqlBatchChunkSize, missingKeys.count)
                    let chunk = Array(missingKeys[index..<end])
                    index = end
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let sql = """
                        SELECT name, cn_name
                        FROM tags
                        WHERE name IN (\(placeholders))
                          AND cn_name IS NOT NULL
                          AND TRIM(cn_name) <> ''
                        """
                    let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
                    for row in rows {
                        let name: String = row["name"]
                        let zh: String = row["cn_name"]
                        let trimmed = zh.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            map[GRDBTagCatalogRepository.normalizeCanonicalTag(name)] = trimmed
                        }
                    }
                }
                return map
            }
        } catch {
            Log.storage.error("查询 ffdkj 中文词典译文失败: \(String(describing: error))")
            return result
        }

        translationCache.withLock { cache in
            if cache.count + missingKeys.count > Self.maxTranslationCacheEntries {
                // 半数淘汰替代全量清空，避免高频编辑期触发缓存惊群
                let dropCount = cache.count / 2
                var removed = 0
                for key in Array(cache.keys) where removed < dropCount {
                    cache.removeValue(forKey: key)
                    removed += 1
                }
            }
            for key in missingKeys {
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
}
