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

    @Test("多层 SQLite 词库正负样本内存缓存命中与 invalidateCache 热切换一致性")
    func multiLayerSQLitePositiveNegativeCachesAndInvalidation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "CompositeCacheTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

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
                        (2, 'silver_hair', 0, 500000);
                    INSERT INTO aliases(id, tag_id, alias) VALUES
                        (1, 1, 'sole_female');
                    INSERT INTO zh_translations(tag, zh_cn, mode) VALUES
                        ('solo', '单人(纠错)', 1),
                        ('silver_hair', '银发(基线)', 0);
                    """
            )
        }

        let ffdkjURLV1 = tempDir.appending(path: "ffdkj_v1.sqlite")
        let ffdkjQueueV1 = try DatabaseQueue(path: ffdkjURLV1.path)
        try await ffdkjQueueV1.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (name TEXT PRIMARY KEY, category INTEGER, cn_name TEXT, post_count INTEGER);
                    INSERT INTO tags(name, category, cn_name, post_count) VALUES
                        ('silver_hair', 0, '银发(旧包)', 500000);
                    """
            )
        }

        let ffdkjURLV2 = tempDir.appending(path: "ffdkj_v2.sqlite")
        let ffdkjQueueV2 = try DatabaseQueue(path: ffdkjURLV2.path)
        try await ffdkjQueueV2.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (name TEXT PRIMARY KEY, category INTEGER, cn_name TEXT, post_count INTEGER);
                    INSERT INTO tags(name, category, cn_name, post_count) VALUES
                        ('silver_hair', 0, '银发(新包)', 500000),
                        ('unknown_missing_tag', 0, '热更新补齐词', 100);
                    """
            )
        }

        let fullRepo = try GRDBTagCatalogRepository(databaseURL: fullDBURL)
        let zhRepoV1 = try GRDBZhDictionaryRepository(databaseURL: ffdkjURLV1)
        let zhRepoV2 = try GRDBZhDictionaryRepository(databaseURL: ffdkjURLV2)

        // 1. 验证 GRDBTagCatalogRepository.resolveBundledTranslations 正/负样本按 mode 缓存零磁盘穿透
        let overrideFirst = await fullRepo.resolveBundledTranslations(
            for: ["solo", "unknown_missing_tag"],
            mode: .override
        )
        #expect(overrideFirst["solo"] == "单人(纠错)")
        #expect(overrideFirst["unknown_missing_tag"] == nil)
        let overrideReadsAfterFirst = fullRepo.bundledTranslationDBReadCount.withLock { $0 }
        #expect(overrideReadsAfterFirst == 1)

        let overrideSecond = await fullRepo.resolveBundledTranslations(
            for: ["solo", "unknown_missing_tag"],
            mode: .override
        )
        #expect(overrideSecond == overrideFirst)
        #expect(fullRepo.bundledTranslationDBReadCount.withLock { $0 } == overrideReadsAfterFirst)

        let missingOnlyFirst = await fullRepo.resolveBundledTranslations(
            for: ["silver_hair", "unknown_missing_tag"],
            mode: .missing
        )
        #expect(missingOnlyFirst["silver_hair"] == "银发(基线)")
        #expect(missingOnlyFirst["unknown_missing_tag"] == nil)
        let readsAfterMissingOnly = fullRepo.bundledTranslationDBReadCount.withLock { $0 }
        #expect(readsAfterMissingOnly == 2)

        let missingOnlySecond = await fullRepo.resolveBundledTranslations(
            for: ["silver_hair", "unknown_missing_tag"],
            mode: .missing
        )
        #expect(missingOnlySecond == missingOnlyFirst)
        #expect(fullRepo.bundledTranslationDBReadCount.withLock { $0 } == readsAfterMissingOnly)

        // 2. 验证 GRDBTagCatalogRepository.resolveCanonicalTags 正/负样本内存缓存命中
        let canonicalFirst = await fullRepo.resolveCanonicalTags(for: ["sole_female", "totally_missing_alias"])
        #expect(canonicalFirst["sole_female"]?.canonicalKey == "solo")
        #expect(canonicalFirst["totally_missing_alias"] == nil)
        let canonicalReadsAfterFirst = fullRepo.canonicalTagDBReadCount.withLock { $0 }
        #expect(canonicalReadsAfterFirst == 1)

        let canonicalSecond = await fullRepo.resolveCanonicalTags(for: ["sole_female", "totally_missing_alias"])
        #expect(canonicalSecond == canonicalFirst)
        #expect(fullRepo.canonicalTagDBReadCount.withLock { $0 } == canonicalReadsAfterFirst)

        // 3. 验证 GRDBZhDictionaryRepository.lookupTranslations 正/负样本缓存命中
        let zhFirst = await zhRepoV1.lookupTranslations(for: ["silver_hair", "unknown_missing_tag"])
        #expect(zhFirst["silver_hair"] == "银发(旧包)")
        #expect(zhFirst["unknown_missing_tag"] == nil)
        let zhReadsAfterFirst = zhRepoV1.translationDBReadCount.withLock { $0 }
        #expect(zhReadsAfterFirst == 1)

        let zhSecond = await zhRepoV1.lookupTranslations(for: ["silver_hair", "unknown_missing_tag"])
        #expect(zhSecond == zhFirst)
        #expect(zhRepoV1.translationDBReadCount.withLock { $0 } == zhReadsAfterFirst)

        // 4. 验证 CompositeTagCatalogRepository 融合缓存 O(1) 命中与 invalidateCache() 热切换一致性
        final class ZhBox: @unchecked Sendable {
            var current: GRDBZhDictionaryRepository
            init(_ repo: GRDBZhDictionaryRepository) { self.current = repo }
        }
        let zhBox = ZhBox(zhRepoV1)
        let composite = CompositeTagCatalogRepository(
            bundledCatalog: InMemoryTagCatalogRepository(),
            fullCatalogProvider: { fullRepo },
            zhDictionaryProvider: { zhBox.current }
        )

        let mergedFirst = await composite.lookupTranslations(
            for: ["solo", "silver hair", "unknown_missing_tag"]
        )
        #expect(mergedFirst["solo"] == "单人(纠错)")
        #expect(mergedFirst["silver_hair"] == "银发(旧包)")
        #expect(mergedFirst["unknown_missing_tag"] == nil)
        #expect(composite.mergedTranslationMissCount.withLock { $0 } == 1)

        // 二次重复查询直接命中融合缓存（包含正样本与负样本），miss 计数不增
        let mergedSecond = await composite.lookupTranslations(
            for: ["solo", "silver hair", "unknown_missing_tag"]
        )
        #expect(mergedSecond == mergedFirst)
        #expect(composite.mergedTranslationMissCount.withLock { $0 } == 1)

        // 切换数据包并清空融合缓存后立即返回新包译文
        zhBox.current = zhRepoV2
        composite.invalidateCache()

        let mergedAfterSwap = await composite.lookupTranslations(
            for: ["solo", "silver hair", "unknown_missing_tag"]
        )
        #expect(mergedAfterSwap["solo"] == "单人(纠错)")
        #expect(mergedAfterSwap["silver_hair"] == "银发(新包)")
        #expect(mergedAfterSwap["unknown_missing_tag"] == "热更新补齐词")
        #expect(composite.mergedTranslationMissCount.withLock { $0 } == 2)
    }
}
