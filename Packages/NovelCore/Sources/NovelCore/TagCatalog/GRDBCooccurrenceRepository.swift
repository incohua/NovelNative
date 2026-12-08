import Foundation
import GRDB

/// 基于 `GRDB.swift` 只读 SQLite 的 Danbooru 共现图谱预测实现（兼容 `cooccurrence-v2.db` 架构）。
/// 对齐 Aaalice `CooccurrenceCompletionSource`：结合主词库 `post_count` 计算 Jaccard 相似度，
/// 避免高频万金油标签（如 `long hair`、`highres`）淹没角色或画风专属特征词。
public final class GRDBCooccurrenceRepository: CooccurrenceQuerying, Sendable {
    private static let recencyWeights: [Double] = [1.0, 0.75, 0.55, 0.4, 0.3]
    private static let minimumEdgeCount = 25
    private static let perSeedFetchLimit = 60

    private let dbQueue: DatabaseQueue

    public init(databaseURL: URL) throws {
        var config = Configuration()
        config.readonly = true
        self.dbQueue = try DatabaseQueue(path: databaseURL.path, configuration: config)
    }

    public func predictRelatedTags(
        for existingTags: [String],
        catalog: (any TagCatalogQuerying)?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let clampedLimit = max(0, min(limit, 50))
        guard clampedLimit > 0 else { return [] }

        var normalizedAll: [String] = []
        var existingSet: Set<String> = []
        for raw in existingTags {
            let norm = GRDBTagCatalogRepository.normalizeCanonicalTag(raw)
            if !norm.isEmpty && existingSet.insert(norm).inserted {
                normalizedAll.append(norm)
            }
        }
        guard !normalizedAll.isEmpty else { return [] }

        let recentSeeds = Array(normalizedAll.suffix(Self.recencyWeights.count).reversed())
        let excludedTags = existingSet

        let rawEdges: [(seed: String, weight: Double, target: String, count: Int)] = try await dbQueue.read { db in
            var collected: [(seed: String, weight: Double, target: String, count: Int)] = []
            let sql = """
                SELECT target.name AS related_tag, edge.count AS count
                FROM tags source
                JOIN edges edge ON edge.source_tag_id = source.id
                JOIN tags target ON target.id = edge.target_tag_id
                WHERE source.name = ? COLLATE NOCASE AND edge.count >= ?
                ORDER BY edge.count DESC, edge.target_tag_id ASC
                LIMIT ?
                """

            for (index, seed) in recentSeeds.enumerated() {
                let weight = Self.recencyWeights[index]
                let rows = try Row.fetchAll(
                    db,
                    sql: sql,
                    arguments: [seed, Self.minimumEdgeCount, Self.perSeedFetchLimit]
                )
                for row in rows {
                    let targetName: String = row["related_tag"]
                    let normTarget = GRDBTagCatalogRepository.normalizeCanonicalTag(targetName)
                    guard !normTarget.isEmpty, !excludedTags.contains(normTarget) else { continue }
                    let count: Int = row["count"]
                    collected.append((seed: seed, weight: weight, target: normTarget, count: count))
                }
            }
            return collected
        }

        guard !rawEdges.isEmpty else { return [] }

        var lookupNames = recentSeeds
        lookupNames.append(contentsOf: rawEdges.map(\.target))
        let postCounts = catalog == nil ? [:] : await catalog?.lookupPostCounts(for: lookupNames) ?? [:]

        var aggregated: [String: (jaccardScore: Double, weightedCount: Double, maxEdgeCount: Int)] = [:]
        for edge in rawEdges {
            let jaccard = Self.jaccardSimilarity(
                intersection: edge.count,
                sourcePostCount: postCounts[edge.seed],
                targetPostCount: postCounts[edge.target]
            )
            var current = aggregated[edge.target] ?? (0, 0, 0)
            if let jaccard {
                current.jaccardScore += jaccard * edge.weight
            }
            current.weightedCount += Double(edge.count) * edge.weight
            current.maxEdgeCount = max(current.maxEdgeCount, edge.count)
            aggregated[edge.target] = current
        }

        let ranked =
            aggregated
            .map { (name: $0.key, stats: $0.value) }
            .sorted { lhs, rhs in
                let lhsHasJaccard = lhs.stats.jaccardScore > 0
                let rhsHasJaccard = rhs.stats.jaccardScore > 0
                if lhsHasJaccard != rhsHasJaccard {
                    return lhsHasJaccard
                }
                if lhsHasJaccard && lhs.stats.jaccardScore != rhs.stats.jaccardScore {
                    return lhs.stats.jaccardScore > rhs.stats.jaccardScore
                }
                if lhs.stats.weightedCount != rhs.stats.weightedCount {
                    return lhs.stats.weightedCount > rhs.stats.weightedCount
                }
                return lhs.name < rhs.name
            }
            .prefix(clampedLimit)
            .map { $0 }

        guard !ranked.isEmpty else { return [] }

        let translations: [String: String]
        if let catalog {
            translations = await catalog.lookupTranslations(for: ranked.map(\.name))
        } else {
            translations = [:]
        }

        return ranked.map { item in
            let display = GRDBTagCatalogRepository.formatDisplayTag(item.name)
            return TagSuggestion(
                tag: display,
                englishTag: display,
                count: item.stats.maxEdgeCount,
                confidence: item.stats.jaccardScore > 0 ? min(item.stats.jaccardScore, 1.0) : nil,
                localizedTranslation: translations[item.name],
                matchedAlias: nil,
                category: nil,
                source: .cooccurrencePrediction
            )
        }
    }

    static func jaccardSimilarity(
        intersection: Int,
        sourcePostCount: Int?,
        targetPostCount: Int?
    ) -> Double? {
        guard intersection > 0,
            let sourcePostCount, sourcePostCount > 0,
            let targetPostCount, targetPostCount > 0
        else {
            return nil
        }
        let union = sourcePostCount + targetPostCount - intersection
        guard union > 0 else { return nil }
        return min(max(Double(intersection) / Double(union), 0.0), 1.0)
    }
}
