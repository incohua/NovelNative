import Foundation

/// 用于 SwiftUI 预览与单元测试的内存共现预测实现。
public struct InMemoryCooccurrenceRepository: CooccurrenceQuerying, Sendable {
    private let edges: [String: [(target: String, count: Int)]]

    public init(edges: [String: [(target: String, count: Int)]] = [:]) {
        self.edges = edges
    }

    public static func previewSample() -> InMemoryCooccurrenceRepository {
        InMemoryCooccurrenceRepository(
            edges: [
                "1girl": [
                    ("solo", 9_000),
                    ("long_hair", 7_500),
                    ("looking_at_viewer", 6_800),
                    ("smile", 6_200),
                ],
                "silver_hair": [
                    ("red_eyes", 4_800),
                    ("long_hair", 4_200),
                    ("white_thighhighs", 1_900),
                ],
                "serafuku": [
                    ("sailor_collar", 5_400),
                    ("pleated_skirt", 4_700),
                    ("neckerchief", 3_900),
                    ("school_uniform", 3_600),
                ],
                "twintails": [
                    ("smile", 2_600),
                    ("blush", 2_100),
                ],
            ]
        )
    }

    public func predictRelatedTags(
        for existingTags: [String],
        catalog: (any TagCatalogQuerying)?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        guard limit > 0 else { return [] }
        let weights = [1.0, 0.75, 0.55, 0.4, 0.3]
        var normalized: [String] = []
        var existingSet: Set<String> = []
        for raw in existingTags {
            let norm = GRDBTagCatalogRepository.normalizeCanonicalTag(raw)
            if !norm.isEmpty && existingSet.insert(norm).inserted {
                normalized.append(norm)
            }
        }
        guard !normalized.isEmpty else { return [] }

        var scores: [String: Double] = [:]
        for (index, seed) in normalized.suffix(weights.count).reversed().enumerated() {
            let weight = weights[index]
            for edge in edges[seed] ?? [] {
                let normTarget = GRDBTagCatalogRepository.normalizeCanonicalTag(edge.target)
                guard !existingSet.contains(normTarget) else { continue }
                scores[normTarget, default: 0] += Double(edge.count) * weight
            }
        }

        let top =
            scores
            .map { (name: $0.key, score: $0.value) }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.name < rhs.name
            }
            .prefix(limit)

        let translations = await catalog?.lookupTranslations(for: top.map(\.name)) ?? [:]
        return top.map { item in
            let display = GRDBTagCatalogRepository.formatDisplayTag(item.name)
            return TagSuggestion(
                tag: display,
                englishTag: display,
                count: Int(item.score.rounded()),
                confidence: nil,
                localizedTranslation: translations[item.name],
                matchedAlias: nil,
                category: nil,
                source: .cooccurrencePrediction
            )
        }
    }
}
