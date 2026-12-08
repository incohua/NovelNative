import Foundation
import GRDB
import Testing

@testable import NovelCore

struct CompositeTagCatalogRepositoryTests {
    @Test("多层词库融合遵循 override 纠错 > ffdkj 中文词典 > 内置词库 > missing 基线的译文优先级")
    func translationPrecedenceAndChineseFusion() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "CompositeCatalogTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. 构造模拟 Aaalice 完整 tag_catalog.db
        let fullDBURL = tempDir.appending(path: "tag_catalog.db")
        let fullQueue = try DatabaseQueue(path: fullDBURL.path)
        try await fullQueue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE metadata (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
                    CREATE TABLE tags (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                        category INTEGER NOT NULL,
                        post_count INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE aliases (id INTEGER PRIMARY KEY, tag_id INTEGER NOT NULL, alias TEXT NOT NULL);
                    CREATE VIRTUAL TABLE tag_search USING fts5(
                        term, search_key, tag_id UNINDEXED, kind UNINDEXED,
                        tokenize='unicode61 remove_diacritics 2'
                    );
                    CREATE TABLE zh_translations (
                        tag TEXT PRIMARY KEY NOT NULL,
                        zh_cn TEXT NOT NULL,
                        mode INTEGER NOT NULL DEFAULT 0
                    );
                    INSERT INTO tags(id, name, category, post_count) VALUES
                        (1, 'solo', 0, 7000000),
                        (2, 'niche_artist_xyz', 1, 95),
                        (3, 'quality_tag', 5, 50000);
                    INSERT INTO tag_search(term, search_key, tag_id, kind) VALUES
                        ('solo', 'solo', 1, 0),
                        ('niche_artist_xyz', 'niche artist xyz', 2, 0),
                        ('quality_tag', 'quality tag', 3, 0);
                    INSERT INTO zh_translations(tag, zh_cn, mode) VALUES
                        ('solo', '单人(纠错)', 1),
                        ('quality_tag', '画质兜底', 0);
                    """
            )
        }

        // 2. 构造模拟 ffdkj tag.sqlite
        let ffdkjURL = tempDir.appending(path: "ffdkj.sqlite")
        let ffdkjQueue = try DatabaseQueue(path: ffdkjURL.path)
        try await ffdkjQueue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (
                        name TEXT PRIMARY KEY,
                        category INTEGER,
                        cn_name TEXT,
                        post_count INTEGER
                    );
                    INSERT INTO tags(name, category, cn_name, post_count) VALUES
                        ('solo', 0, '单人(ffdkj)', 7000000),
                        ('niche_artist_xyz', 1, '小众画师', 95);
                    """
            )
        }

        let fullRepo = try GRDBTagCatalogRepository(databaseURL: fullDBURL)
        let zhRepo = try GRDBZhDictionaryRepository(databaseURL: ffdkjURL)
        let bundled = InMemoryTagCatalogRepository(
            entries: [
                .init(name: "solo", postCount: 7_000_000, zhCN: "单人(内置)"),
                .init(name: "bundled_only_tag", postCount: 10_000, zhCN: "内置词"),
            ]
        )

        let composite = CompositeTagCatalogRepository(
            bundledCatalog: bundled,
            fullCatalogProvider: { fullRepo },
            zhDictionaryProvider: { zhRepo }
        )

        // 验证译文四级优先级
        let map = await composite.lookupTranslations(
            for: ["solo", "niche_artist_xyz", "bundled_only_tag", "quality_tag"]
        )
        #expect(map["solo"] == "单人(纠错)")
        #expect(map["niche_artist_xyz"] == "小众画师")
        #expect(map["bundled_only_tag"] == "内置词")
        #expect(map["quality_tag"] == "画质兜底")

        // 验证完整词库英文命中 + ffdkj 中文自动补齐 + 画师自动补全 artist: 前缀
        let artistResults = try await composite.searchTags(prefix: "niche_artist", limit: 5)
        #expect(artistResults.first?.tag == "niche artist xyz")
        #expect(artistResults.first?.insertionTag == "artist:niche artist xyz")
        #expect(artistResults.first?.localizedTranslation == "小众画师")

        // 验证带 artist: 前缀反查多层词库译文与热度无缝命中
        let prefixedMap = await composite.lookupTranslations(for: ["artist:niche artist xyz"])
        #expect(prefixedMap["niche_artist_xyz"] == "小众画师")
        let prefixedCounts = await composite.lookupPostCounts(for: ["artist:niche artist xyz"])
        #expect(prefixedCounts["niche_artist_xyz"] == 95)

        // 验证 ffdkj 中文反查直接生效，画师插入文本同样带 artist: 前缀
        let chineseResults = try await composite.searchTags(prefix: "小众画师", limit: 5)
        #expect(chineseResults.first?.tag == "niche artist xyz")
        #expect(chineseResults.first?.insertionTag == "artist:niche artist xyz")
    }
}
