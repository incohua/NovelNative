import Foundation
import GRDB

/// 1:1 复刻 Aaalice `DanbooruCompletionSource` + `AutocompleteCacheDatabase`：
/// - 免登录请求 `danbooru.donmai.us/tags.json`（2 字前缀 / 3+ 字词中子串 `*token*`）与 `/related_tag.json?order=jaccard`；
/// - 5 分钟内存缓存 + 7 天 SQLite 磁盘缓存（网络异常时降级读 30 天内旧缓存）；
/// - 250ms 最小请求间隔、429/503 重试 1 次、连续失败 3 次熔断 30 秒；
/// - 日志不记录用户查询词原文。
public actor DanbooruOnlineTagSource: DanbooruOnlineTagQuerying {
    private static let baseURLString = "https://danbooru.donmai.us"
    private static let memoryTTL: TimeInterval = 5 * 60
    private static let memoryMaxEntries = 64
    private static let diskFreshTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let diskStaleTTL: TimeInterval = 30 * 24 * 60 * 60
    private static let minimumRequestInterval: Duration = .milliseconds(250)
    private static let circuitBreakerThreshold = 3
    private static let circuitBreakerDuration: TimeInterval = 30

    private let http: any HTTPClient
    private let cacheDatabaseURL: URL?
    private let now: @Sendable () -> Date

    private var cacheQueue: DatabaseQueue?
    private var hasInitializedCache = false
    private var memoryCache: [String: MemoryEntry] = [:]
    private var lastRequestInstant: ContinuousClock.Instant?
    private var consecutiveFailures = 0
    private var breakerOpenUntil: Date?

    public init(
        http: any HTTPClient,
        cacheDatabaseURL: URL? = URL.applicationSupportDirectory.appending(
            path: "NovelNative/Autocomplete/danbooru_cache.sqlite",
            directoryHint: .notDirectory
        ),
        now: @escaping @Sendable () -> Date = { Date.now }
    ) {
        self.http = http
        self.cacheDatabaseURL = cacheDatabaseURL
        self.now = now
    }

    public func searchTags(
        query: String,
        category: DanbooruTagCategory? = nil,
        limit: Int = 30
    ) async -> [TagSuggestion] {
        let parsed = ParsedTagQuery(raw: query)
        let effectiveCategory = category ?? parsed.category
        let normalized = GRDBTagCatalogRepository.normalizeCanonicalTag(parsed.body)
        guard normalized.count >= 2, !GRDBTagCatalogRepository.containsHanCharacters(normalized) else {
            return []
        }

        let clampedLimit = max(1, min(limit, 60))
        let categoryKey = effectiveCategory?.danbooruAPICode.map(String.init) ?? "all"
        let cacheKey = "tags:\(normalized):\(categoryKey):\(clampedLimit)"
        let currentDate = now()

        if let memory = readMemory(key: cacheKey, now: currentDate) {
            return memory.map { parsed.applyingInsertionPrefix(to: $0) }
        }

        let disk = readDisk(key: cacheKey)
        if let disk, currentDate.timeIntervalSince(disk.fetchedAt) < Self.diskFreshTTL {
            writeMemory(key: cacheKey, items: disk.items, now: currentDate)
            return disk.items.map { parsed.applyingInsertionPrefix(to: $0) }
        }

        if isCircuitOpen(at: currentDate) {
            return staleItems(from: disk, now: currentDate).map { parsed.applyingInsertionPrefix(to: $0) }
        }

        let matchPattern = normalized.count < 3 ? "\(normalized)*" : "*\(normalized)*"
        var queryItems = [
            URLQueryItem(name: "search[name_matches]", value: matchPattern),
            URLQueryItem(name: "search[hide_empty]", value: "yes"),
            URLQueryItem(name: "search[is_deprecated]", value: "no"),
            URLQueryItem(name: "search[order]", value: "count"),
            URLQueryItem(name: "limit", value: String(min(clampedLimit * 2, 100))),
        ]
        if let apiCode = effectiveCategory?.danbooruAPICode {
            queryItems.append(URLQueryItem(name: "search[category]", value: String(apiCode)))
        }

        guard let request = makeRequest(path: "/tags.json", queryItems: queryItems) else {
            return []
        }

        do {
            let data = try await sendWithRateLimitAndRetry(request)
            let decoded = Self.decodeTagSearchPayload(data, query: normalized, limit: clampedLimit)
            consecutiveFailures = 0
            breakerOpenUntil = nil
            writeCache(key: cacheKey, items: decoded, now: now())
            return decoded.map { parsed.applyingInsertionPrefix(to: $0) }
        } catch is CancellationError {
            return []
        } catch {
            registerFailure(at: now())
            Log.network.warning("Danbooru 在线标签补全失败，降级使用本地结果")
            return staleItems(from: disk, now: now()).map { parsed.applyingInsertionPrefix(to: $0) }
        }
    }

    public func relatedTags(for tag: String, limit: Int = 20) async -> [TagSuggestion] {
        let normalized = GRDBTagCatalogRepository.normalizeCanonicalTag(tag)
        guard !normalized.isEmpty, !GRDBTagCatalogRepository.containsHanCharacters(normalized) else {
            return []
        }

        let clampedLimit = max(1, min(limit, 50))
        let cacheKey = "related:v1:\(normalized):\(clampedLimit)"
        let currentDate = now()

        if let memory = readMemory(key: cacheKey, now: currentDate) {
            return memory
        }

        let disk = readDisk(key: cacheKey)
        if let disk, currentDate.timeIntervalSince(disk.fetchedAt) < Self.diskFreshTTL {
            writeMemory(key: cacheKey, items: disk.items, now: currentDate)
            return disk.items
        }

        if isCircuitOpen(at: currentDate) {
            return staleItems(from: disk, now: currentDate)
        }

        let queryItems = [
            URLQueryItem(name: "query", value: normalized),
            URLQueryItem(name: "limit", value: String(clampedLimit)),
            URLQueryItem(name: "order", value: "jaccard"),
        ]
        guard let request = makeRequest(path: "/related_tag.json", queryItems: queryItems) else {
            return []
        }

        do {
            let data = try await sendWithRateLimitAndRetry(request)
            let decoded = Self.decodeRelatedTagPayload(data, limit: clampedLimit)
            consecutiveFailures = 0
            breakerOpenUntil = nil
            writeCache(key: cacheKey, items: decoded, now: now())
            return decoded
        } catch is CancellationError {
            return []
        } catch {
            registerFailure(at: now())
            Log.network.warning("Danbooru 相关标签预测失败，降级使用本地结果")
            return staleItems(from: disk, now: now())
        }
    }

    public func clearCache() {
        memoryCache.removeAll()
        guard let queue = openCacheDatabaseIfNeeded() else { return }
        _ = try? queue.write { db in
            try db.execute(sql: "DELETE FROM remote_queries")
        }
    }

    private func makeRequest(path: String, queryItems: [URLQueryItem]) -> URLRequest? {
        guard var components = URLComponents(string: "\(Self.baseURLString)\(path)") else {
            return nil
        }
        components.queryItems = queryItems
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NovelNative-iOS/Autocomplete", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func sendWithRateLimitAndRetry(_ request: URLRequest) async throws -> Data {
        for attempt in 0..<2 {
            try await waitForRateLimit()
            try Task.checkCancellation()
            let (data, response) = try await http.data(for: request)
            if (200..<300).contains(response.statusCode) {
                return data
            }
            let status = response.statusCode
            if (status == 429 || status == 503) && attempt == 0 {
                let retryAfter = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
                let delaySeconds = min(max(retryAfter, 1), 5)
                try await Task.sleep(for: .seconds(delaySeconds))
                continue
            }
            throw URLError(.badServerResponse)
        }
        throw APIError.invalidResponse
    }

    private func waitForRateLimit() async throws {
        let clock = ContinuousClock()
        if let previous = lastRequestInstant {
            let elapsed = previous.duration(to: clock.now)
            if elapsed < Self.minimumRequestInterval {
                try await Task.sleep(for: Self.minimumRequestInterval - elapsed)
            }
        }
        lastRequestInstant = clock.now
    }

    private func isCircuitOpen(at date: Date) -> Bool {
        guard let openUntil = breakerOpenUntil else { return false }
        return date < openUntil
    }

    private func registerFailure(at date: Date) {
        consecutiveFailures += 1
        if consecutiveFailures >= Self.circuitBreakerThreshold {
            breakerOpenUntil = date.addingTimeInterval(Self.circuitBreakerDuration)
            consecutiveFailures = 0
        }
    }

    private func readMemory(key: String, now: Date) -> [TagSuggestion]? {
        evictExpiredMemory(now: now)
        return memoryCache[key]?.items
    }

    private func writeMemory(key: String, items: [TagSuggestion], now: Date) {
        evictExpiredMemory(now: now)
        if memoryCache.count >= Self.memoryMaxEntries,
            let oldestKey = memoryCache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key
        {
            memoryCache.removeValue(forKey: oldestKey)
        }
        memoryCache[key] = MemoryEntry(items: items, storedAt: now)
    }

    private func evictExpiredMemory(now: Date) {
        memoryCache = memoryCache.filter { now.timeIntervalSince($0.value.storedAt) < Self.memoryTTL }
    }

    private func staleItems(from disk: DiskEntry?, now: Date) -> [TagSuggestion] {
        guard let disk, now.timeIntervalSince(disk.fetchedAt) <= Self.diskStaleTTL else {
            return []
        }
        return disk.items
    }

    private func writeCache(key: String, items: [TagSuggestion], now: Date) {
        writeMemory(key: key, items: items, now: now)
        guard let queue = openCacheDatabaseIfNeeded() else { return }
        let encoded = items.map(CachedTagRecord.init(suggestion:))
        guard let data = try? JSONEncoder().encode(encoded),
            let payload = String(data: data, encoding: .utf8)
        else {
            return
        }
        let timestampMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        _ = try? queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO remote_queries(query_key, payload, fetched_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(query_key) DO UPDATE SET
                      payload = excluded.payload,
                      fetched_at = excluded.fetched_at
                    """,
                arguments: [key, payload, timestampMs]
            )
        }
    }

    private func readDisk(key: String) -> DiskEntry? {
        guard let queue = openCacheDatabaseIfNeeded() else { return nil }
        return try? queue.read { db in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT payload, fetched_at FROM remote_queries WHERE query_key = ? LIMIT 1",
                    arguments: [key]
                )
            else {
                return nil
            }
            let payload: String = row["payload"]
            let fetchedAtMs: Int64 = row["fetched_at"]
            guard let data = payload.data(using: .utf8),
                let records = try? JSONDecoder().decode([CachedTagRecord].self, from: data)
            else {
                return nil
            }
            return DiskEntry(
                items: records.map { $0.toSuggestion() },
                fetchedAt: Date(timeIntervalSince1970: TimeInterval(fetchedAtMs) / 1000)
            )
        }
    }

    private func openCacheDatabaseIfNeeded() -> DatabaseQueue? {
        if hasInitializedCache {
            return cacheQueue
        }
        hasInitializedCache = true
        guard let url = cacheDatabaseURL else { return nil }

        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var excludedDir = directory
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? excludedDir.setResourceValues(resourceValues)

            let queue = try DatabaseQueue(path: url.path)
            try queue.write { db in
                try db.execute(
                    sql: """
                        CREATE TABLE IF NOT EXISTS remote_queries (
                            query_key TEXT PRIMARY KEY NOT NULL,
                            payload TEXT NOT NULL,
                            fetched_at INTEGER NOT NULL
                        );
                        CREATE INDEX IF NOT EXISTS idx_remote_queries_fetched_at
                        ON remote_queries(fetched_at);
                        """
                )
                let cutoffMs = Int64(
                    (now().addingTimeInterval(-Self.diskStaleTTL).timeIntervalSince1970 * 1000).rounded()
                )
                try db.execute(sql: "DELETE FROM remote_queries WHERE fetched_at < ?", arguments: [cutoffMs])
            }
            cacheQueue = queue
            return queue
        } catch {
            Log.storage.error("初始化 Danbooru 在线补全缓存库失败: \(String(describing: error))")
            cacheQueue = nil
            return nil
        }
    }

    static func decodeTagSearchPayload(
        _ data: Data,
        query: String,
        limit: Int
    ) -> [TagSuggestion] {
        guard let decoded = try? JSONDecoder().decode([DanbooruTagPayload].self, from: data) else {
            return []
        }

        let normalizedQuery = query.lowercased()
        let ranked: [(TagSuggestion, Int)] = decoded.compactMap { item in
            let rawName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !rawName.isEmpty, item.postCount > 0, item.isDeprecated != true else {
                return nil
            }
            let category = DanbooruTagCategory(rawCategoryCode: item.category)
            guard category != .other else { return nil }
            let display = GRDBTagCatalogRepository.formatDisplayTag(rawName)
            let rank: Int
            if rawName == normalizedQuery {
                rank = 0
            } else if rawName.hasPrefix(normalizedQuery) {
                rank = 1
            } else {
                rank = 2
            }
            let suggestion = TagSuggestion(
                tag: display,
                englishTag: display,
                count: item.postCount,
                confidence: nil,
                localizedTranslation: nil,
                matchedAlias: nil,
                category: category,
                source: .remoteDanbooru
            )
            return (suggestion, rank)
        }

        return
            ranked
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                if lhs.0.count != rhs.0.count { return lhs.0.count > rhs.0.count }
                return lhs.0.tag < rhs.0.tag
            }
            .prefix(limit)
            .map(\.0)
    }

    static func decodeRelatedTagPayload(_ data: Data, limit: Int) -> [TagSuggestion] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        let rawList: [Any]
        if let dict = json as? [String: Any],
            let related = (dict["related_tags"] ?? dict["tags"]) as? [Any]
        {
            rawList = related
        } else if let list = json as? [Any] {
            rawList = list
        } else {
            return []
        }

        var suggestions: [TagSuggestion] = []
        suggestions.reserveCapacity(min(rawList.count, limit))

        for entry in rawList {
            if suggestions.count >= limit { break }
            var rawName: String?
            var categoryCode = 0
            var postCount = 0
            var relatedScore: Double?
            var isDeprecated = false

            if let text = entry as? String {
                rawName = text
            } else if let array = entry as? [Any], let first = array.first as? String {
                rawName = first
            } else if let map = entry as? [String: Any] {
                let tagMap = (map["tag"] as? [String: Any]) ?? map
                rawName = tagMap["name"] as? String
                categoryCode = (tagMap["category"] as? NSNumber)?.intValue ?? 0
                postCount = (tagMap["post_count"] as? NSNumber)?.intValue ?? 0
                isDeprecated = (tagMap["is_deprecated"] as? Bool) == true
                relatedScore =
                    (map["jaccard"] as? NSNumber)?.doubleValue
                    ?? (map["score"] as? NSNumber)?.doubleValue
                    ?? (map["similarity"] as? NSNumber)?.doubleValue
                    ?? (map["frequency"] as? NSNumber)?.doubleValue
            }

            guard let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                !name.isEmpty,
                !isDeprecated
            else {
                continue
            }
            let category = DanbooruTagCategory(rawCategoryCode: categoryCode)
            guard category != .other else { continue }
            let display = GRDBTagCatalogRepository.formatDisplayTag(name)
            suggestions.append(
                TagSuggestion(
                    tag: display,
                    englishTag: display,
                    count: postCount,
                    confidence: relatedScore.map { min(max($0, 0), 1) },
                    localizedTranslation: nil,
                    matchedAlias: nil,
                    category: category,
                    source: .cooccurrencePrediction
                )
            )
        }
        return suggestions
    }
}

private struct MemoryEntry: Sendable {
    var items: [TagSuggestion]
    var storedAt: Date
}

private struct DiskEntry: Sendable {
    var items: [TagSuggestion]
    var fetchedAt: Date
}

private struct DanbooruTagPayload: Decodable {
    var name: String
    var category: Int
    var postCount: Int
    var isDeprecated: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case category
        case postCount = "post_count"
        case isDeprecated = "is_deprecated"
    }
}

private struct CachedTagRecord: Codable {
    var tag: String
    var count: Int
    var confidence: Double?
    var category: Int?
    var source: String

    init(suggestion: TagSuggestion) {
        self.tag = suggestion.insertionTag
        self.count = suggestion.count
        self.confidence = suggestion.confidence
        self.category = suggestion.category?.rawValue
        self.source = suggestion.source.rawValue
    }

    func toSuggestion() -> TagSuggestion {
        TagSuggestion(
            tag: tag,
            englishTag: tag,
            count: count,
            confidence: confidence,
            localizedTranslation: nil,
            matchedAlias: nil,
            category: category.flatMap(DanbooruTagCategory.init(rawValue:)),
            source: TagSuggestionSource(rawValue: source) ?? .remoteDanbooru
        )
    }
}
