import Foundation
import GRDB
import Testing

@testable import NovelCore

struct GRDBCooccurrenceRepositoryTests {
    private func extractFixtureCooccurrenceDB() throws -> URL {
        let gzURL = try #require(
            Bundle.module.url(forResource: "sample_cooccurrence", withExtension: "db.gz")
        )
        let destDir = FileManager.default.temporaryDirectory
            .appending(path: "GRDBCooccurrenceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let dbURL = destDir.appending(path: "cooccurrence.db")
        _ = try GzipFileDecompressor.decompress(sourceURL: gzURL, destinationURL: dbURL)
        return dbURL
    }

    @Test("多标签共现预测按近邻加权聚合、剔除已有标签并附带中文释义")
    func weightedPredictionExcludesExistingAndAttachesTranslations() async throws {
        let dbURL = try extractFixtureCooccurrenceDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let tagsURL = try #require(
            Bundle.module.url(forResource: "sample_tags", withExtension: "sqlite")
        )
        let catalog = try GRDBTagCatalogRepository(databaseURL: tagsURL)
        let cooccurrence = try GRDBCooccurrenceRepository(databaseURL: dbURL)

        let predicted = try await cooccurrence.predictRelatedTags(
            for: ["1girl", "{serafuku}", "sailor collar"],
            catalog: catalog,
            limit: 6
        )

        #expect(!predicted.isEmpty)
        #expect(!predicted.contains { $0.tag == "1girl" || $0.tag == "serafuku" || $0.tag == "sailor collar" })
        #expect(predicted.contains { $0.tag == "pleated skirt" && $0.localizedTranslation == "百褶裙" })
        #expect(predicted.allSatisfy { $0.source == .cooccurrencePrediction })
    }

    @Test("共现预测按 Jaccard 相似度排序，角色专属特征词优先于高频万金油标签")
    func jaccardRankingPrefersSpecificTraitOverGenericHighFrequencyTag() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "JaccardCoocTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(path: "cooc.db")
        let queue = try DatabaseQueue(path: dbURL.path)
        try await queue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE UNIQUE);
                    CREATE TABLE edges (
                        source_tag_id INTEGER NOT NULL,
                        target_tag_id INTEGER NOT NULL,
                        count INTEGER NOT NULL,
                        PRIMARY KEY (source_tag_id, count DESC, target_tag_id)
                    );
                    INSERT INTO tags(id, name) VALUES
                        (1, 'frieren'),
                        (2, 'highres'),
                        (3, 'elf_ears');
                    -- highres 共现次数更高(12000)，但全站 8,000,000 篇 -> Jaccard ≈ 0.0015
                    -- elf_ears 共现次数略低(9000)，但全站 40,000 篇 -> Jaccard ≈ 0.19
                    INSERT INTO edges(source_tag_id, target_tag_id, count) VALUES
                        (1, 2, 12000),
                        (1, 3, 9000);
                    """
            )
        }

        let catalog = InMemoryTagCatalogRepository(
            entries: [
                .init(name: "frieren", category: .character, postCount: 16_000, zhCN: "芙莉莲"),
                .init(name: "highres", category: .meta, postCount: 8_000_000, zhCN: "高分辨率"),
                .init(name: "elf_ears", category: .general, postCount: 40_000, zhCN: "精灵耳"),
            ]
        )
        let repo = try GRDBCooccurrenceRepository(databaseURL: dbURL)

        let predicted = try await repo.predictRelatedTags(for: ["frieren"], catalog: catalog, limit: 5)
        #expect(predicted.first?.tag == "elf ears")
        #expect(predicted.first?.localizedTranslation == "精灵耳")
    }
}
