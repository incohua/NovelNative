import Foundation
import GRDB
import Testing

@testable import NovelCore

struct GRDBTagCatalogRepositoryTests {
    private func makeFixtureRepository() throws -> GRDBTagCatalogRepository {
        let url = try #require(
            Bundle.module.url(forResource: "sample_tags", withExtension: "sqlite")
        )
        return try GRDBTagCatalogRepository(databaseURL: url)
    }

    @Test("英文前缀、多词输入与别名归一检索返回带中文释义的标准标签")
    func latinPrefixMultiTokenAndAliasSearch() async throws {
        let repo = try makeFixtureRepository()

        let prefixResults = try await repo.searchTags(prefix: "silv", limit: 10)
        #expect(prefixResults.first?.tag == "silver hair")
        #expect(prefixResults.first?.localizedTranslation == "银发")
        #expect(prefixResults.first?.source == .localCatalog)

        let multiToken = try await repo.searchTags(prefix: "hair long", limit: 10)
        #expect(multiToken.contains { $0.tag == "long hair" && $0.localizedTranslation == "长发" })

        let aliasResults = try await repo.searchTags(prefix: "sole female", limit: 10)
        #expect(aliasResults.first?.tag == "1girl")
        #expect(aliasResults.first?.matchedAlias == "sole female")
        #expect(aliasResults.first?.localizedTranslation == "单人女性")

        let kaomoji = try await repo.searchTags(prefix: "@_@", limit: 5)
        #expect(kaomoji.first?.tag == "@_@")
        #expect(kaomoji.first?.localizedTranslation == "晕头转向")
    }

    @Test("支持词中子串回退匹配（如 tail 命中 twintails / ponytail）与批量热度查询")
    func substringFallbackAndPostCountLookup() async throws {
        let repo = try makeFixtureRepository()

        let substringMatches = try await repo.searchTags(prefix: "tail", limit: 10)
        #expect(substringMatches.contains { $0.tag == "twintails" })
        #expect(substringMatches.contains { $0.tag == "ponytail" })

        let counts = await repo.lookupPostCounts(for: ["1girl", "silver hair", "unknown_tag"])
        #expect((counts["1girl"] ?? 0) > 0)
        #expect((counts["silver_hair"] ?? 0) > 0)
        #expect(counts["unknown_tag"] == nil)
    }

    @Test("简体与繁体中文反查均按精确、前缀、包含与热度排序返回英文标签")
    func simplifiedAndTraditionalChineseReverseLookup() async throws {
        let repo = try makeFixtureRepository()

        let simplified = try await repo.searchTags(prefix: "双马尾", limit: 10)
        #expect(simplified.first?.tag == "twintails")
        #expect(simplified.first?.localizedTranslation == "双马尾")

        let traditional = try await repo.searchTags(prefix: "雙馬尾", limit: 10)
        #expect(traditional.first?.tag == "twintails")

        let hairMatches = try await repo.searchTags(prefix: "马尾", limit: 10)
        #expect(hairMatches.first?.tag == "ponytail")
        #expect(hairMatches.contains { $0.tag == "twintails" })

        let stockingMatches = try await repo.searchTags(prefix: "白丝", limit: 10)
        #expect(stockingMatches.first?.tag == "white thighhighs")
    }

    @Test("批量中文译文查询支持空格、下划线与权重括号归一化并命中缓存")
    func batchTranslationLookupNormalizesSyntax() async throws {
        let repo = try makeFixtureRepository()
        let translations = await repo.lookupTranslations(
            for: ["{silver hair}", "1.2::serafuku::", "white_thighhighs", "unknown_tag_xyz"]
        )

        #expect(translations["silver_hair"] == "银发")
        #expect(translations["serafuku"] == "水手服")
        #expect(translations["white_thighhighs"] == "白丝")
        #expect(translations["unknown_tag_xyz"] == nil)

        let cached = await repo.lookupTranslations(for: ["silver hair"])
        #expect(cached["silver_hair"] == "银发")
    }

    @Test("兼容 Aaalice tag_catalog.db 架构（无 zh_cn 列 + zh_translations 表），且精确词不被高热度复合词挤出")
    func aaaliceSchemaBM25AndArtistPrefix() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "AaaliceCatalogTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(path: "tag_catalog.db")
        let queue = try DatabaseQueue(path: dbURL.path)
        try await queue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE metadata (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
                    CREATE TABLE tags (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                        category INTEGER NOT NULL,
                        post_count INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE aliases (
                        id INTEGER PRIMARY KEY,
                        tag_id INTEGER NOT NULL,
                        alias TEXT NOT NULL COLLATE NOCASE
                    );
                    CREATE VIRTUAL TABLE tag_search USING fts5(
                        term, search_key, tag_id UNINDEXED, kind UNINDEXED,
                        tokenize='unicode61 remove_diacritics 2'
                    );
                    CREATE TABLE zh_translations (
                        tag TEXT PRIMARY KEY NOT NULL,
                        zh_cn TEXT NOT NULL,
                        mode INTEGER NOT NULL DEFAULT 0
                    );
                    """
            )
            // 插入精确短词 art（热度较低）和大量高热度复合词，验证精确词绝不被挤出
            try db.execute(
                sql: "INSERT INTO tags(id, name, category, post_count) VALUES (1, 'art', 0, 500)"
            )
            try db.execute(
                sql: "INSERT INTO tag_search(term, search_key, tag_id, kind) VALUES ('art', 'art', 1, 0)"
            )
            for idx in 2...60 {
                let name = "official_art_variant_\(idx)"
                try db.execute(
                    sql: "INSERT INTO tags(id, name, category, post_count) VALUES (?, ?, 0, ?)",
                    arguments: [idx, name, 500_000 + idx]
                )
                try db.execute(
                    sql: "INSERT INTO tag_search(term, search_key, tag_id, kind) VALUES (?, ?, ?, 0)",
                    arguments: [name, name.replacing("_", with: " "), idx]
                )
            }
            // 插入画师与纠错翻译
            try db.execute(
                sql: "INSERT INTO tags(id, name, category, post_count) VALUES (100, 'wlop', 1, 24000)"
            )
            try db.execute(
                sql: "INSERT INTO tag_search(term, search_key, tag_id, kind) VALUES ('wlop', 'wlop', 100, 0)"
            )
            try db.execute(
                sql: "INSERT INTO zh_translations(tag, zh_cn, mode) VALUES ('art', '艺术', 1), ('wlop', 'WLOP', 0)"
            )
        }

        let repo = try GRDBTagCatalogRepository(databaseURL: dbURL)

        let exactArt = try await repo.searchTags(prefix: "art", limit: 10)
        #expect(exactArt.first?.tag == "art")
        #expect(exactArt.first?.localizedTranslation == "艺术")

        let artistFiltered = try await repo.searchTags(prefix: "artist:wl", limit: 10)
        #expect(artistFiltered.first?.tag == "artist:wlop")
        #expect(artistFiltered.first?.insertionTag == "artist:wlop")
        #expect(artistFiltered.first?.category == .artist)

        // 未输入 artist: 前缀直接搜画师时，insertionTag 自动补齐 artist: 前缀且不重复叠加
        let plainArtistSearch = try await repo.searchTags(prefix: "wlop", limit: 10)
        #expect(plainArtistSearch.first?.tag == "wlop")
        #expect(plainArtistSearch.first?.category == .artist)
        #expect(plainArtistSearch.first?.insertionTag == "artist:wlop")

        // 带 artist: 前缀查询本地译文与热度均能准确命中 SQLite 主词
        let artistTranslations = await repo.lookupTranslations(for: ["artist:wlop"])
        #expect(artistTranslations["wlop"] == "WLOP")
        let artistCounts = await repo.lookupPostCounts(for: ["artist:wlop", "ARTIST: wlop"])
        #expect(artistCounts["wlop"] == 24_000)

        let artistTop = try await repo.searchTags(prefix: "artist:", limit: 5)
        #expect(artistTop.first?.tag == "artist:wlop")
        #expect(artistTop.first?.insertionTag == "artist:wlop")

        let zhMatch = try await repo.searchTags(prefix: "艺术", limit: 5)
        #expect(zhMatch.first?.tag == "art")
    }

    @Test("画师标签自动格式化为 artist:<name>，防止重复前缀并保证归一化查询命中")
    func artistInsertionTagAndCanonicalNormalization() async {
        let plainArtist = TagSuggestion(
            tag: "wlop",
            englishTag: "wlop",
            count: 24_000,
            category: .artist,
            source: .localCatalog
        )
        #expect(plainArtist.insertionTag == "artist:wlop")

        let alreadyPrefixed = TagSuggestion(
            tag: "artist:wlop",
            englishTag: "artist:wlop",
            count: 24_000,
            category: .artist,
            source: .localCatalog
        )
        #expect(alreadyPrefixed.insertionTag == "artist:wlop")

        let uppercaseSpaced = TagSuggestion(
            tag: "ARTIST:  ciloranko",
            englishTag: "ARTIST:  ciloranko",
            count: 18_500,
            category: .artist,
            source: .localCatalog
        )
        #expect(uppercaseSpaced.insertionTag == "artist:ciloranko")

        let doublePrefixed = TagSuggestion(
            tag: "artist:artist: wlop",
            englishTag: nil,
            count: 24_000,
            category: .artist,
            source: .localCatalog
        )
        #expect(doublePrefixed.insertionTag == "artist:wlop")

        let parsed = ParsedTagQuery(raw: "artist:wl")
        let applied = parsed.applyingInsertionPrefix(to: uppercaseSpaced)
        #expect(applied.tag == "artist:ciloranko")
        #expect(applied.insertionTag == "artist:ciloranko")

        let nonArtist = TagSuggestion(
            tag: "silver hair",
            englishTag: "silver hair",
            count: 920_000,
            category: .general,
            source: .localCatalog
        )
        #expect(nonArtist.insertionTag == "silver hair")

        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("artist:wlop") == "wlop")
        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("ARTIST:  wlop") == "wlop")
        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("artist:artist:wlop") == "wlop")
        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("1.2::artist: ciloranko::") == "ciloranko")
        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("character:hatsune miku") == "hatsune_miku")
        #expect(GRDBTagCatalogRepository.normalizeCanonicalTag("copyright:vocaloid") == "vocaloid")

        let memoryCatalog = InMemoryTagCatalogRepository.previewSample()
        let translations = await memoryCatalog.lookupTranslations(for: ["artist:wlop", "artist: ciloranko"])
        #expect(translations["wlop"] == "画师 wlop")
        #expect(translations["ciloranko"] == "画师 ciloranko")
        let counts = await memoryCatalog.lookupPostCounts(for: ["artist:wlop"])
        #expect(counts["wlop"] == 24_000)
    }

    @Test("单字符联想快速路径正确返回主词前缀、别名、精确词优先、分类过滤与缓存一致性")
    func singleCharacterFastPathRankingAliasesCategoryAndCache() async throws {
        let repo = try makeFixtureRepository()

        // 单字母 s：主词按热度降序（solo > smile > short hair ...），别名 sole_female -> 1girl 排在主词前缀之后
        let sResults = try await repo.searchTags(prefix: "s", limit: 20)
        #expect(!sResults.isEmpty)
        let mainMatches = sResults.filter { $0.matchedAlias == nil }
        #expect(mainMatches.first?.tag == "solo")
        for idx in 1..<mainMatches.count {
            #expect(mainMatches[idx - 1].count >= mainMatches[idx].count)
        }
        let aliasMatch = try #require(sResults.first { $0.matchedAlias == "sole female" })
        #expect(aliasMatch.tag == "1girl")
        if let lastMainIdx = sResults.lastIndex(where: { $0.matchedAlias == nil }),
            let firstAliasIdx = sResults.firstIndex(where: { $0.matchedAlias != nil })
        {
            #expect(lastMainIdx < firstAliasIdx)
        }

        // 大写单字母与二次调用命中内存缓存，并正确按 limit 截断
        let sUpperTop3 = try await repo.searchTags(prefix: "S", limit: 3)
        #expect(sUpperTop3 == Array(sResults.prefix(3)))

        // 单数字 1 命中 1girl
        let digitResults = try await repo.searchTags(prefix: "1", limit: 10)
        #expect(digitResults.first?.tag == "1girl")

        // 含分类过滤与精确单字符标签优先级
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "SingleCharCatalogTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appending(path: "single_char.sqlite")
        let queue = try DatabaseQueue(path: dbURL.path)
        try await queue.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                        category INTEGER NOT NULL,
                        post_count INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE aliases (
                        id INTEGER PRIMARY KEY,
                        tag_id INTEGER NOT NULL,
                        alias TEXT NOT NULL COLLATE NOCASE
                    );
                    CREATE TABLE zh_translations (
                        tag TEXT PRIMARY KEY NOT NULL,
                        zh_cn TEXT NOT NULL,
                        mode INTEGER NOT NULL DEFAULT 0
                    );
                    INSERT INTO tags(id, name, category, post_count) VALUES
                        (1, 'w', 0, 50),
                        (2, 'white_hair', 0, 1200000),
                        (3, 'wlop', 1, 24000),
                        (4, 'wings', 0, 500000);
                    INSERT INTO aliases(id, tag_id, alias) VALUES
                        (1, 4, 'w_wings');
                    INSERT INTO zh_translations(tag, zh_cn, mode) VALUES
                        ('wlop', '画师WLOP', 0),
                        ('white_hair', '白发', 0);
                    """
            )
        }

        let customRepo = try GRDBTagCatalogRepository(databaseURL: dbURL)
        // 无分类时精确单字符 w 排第一，随后 white hair > wings
        let allW = try await customRepo.searchTags(prefix: "w", limit: 10)
        #expect(allW.first?.tag == "w")
        #expect(allW.dropFirst().first?.tag == "white hair")
        #expect(allW.dropFirst().first?.localizedTranslation == "白发")

        // 分类过滤 artist:w 仅返回画师 wlop 并自动带 artist: 前缀与译文
        let artistW = try await customRepo.searchTags(prefix: "artist:w", limit: 10)
        #expect(artistW.count == 1)
        #expect(artistW.first?.tag == "artist:wlop")
        #expect(artistW.first?.insertionTag == "artist:wlop")
        #expect(artistW.first?.localizedTranslation == "画师WLOP")
    }
}
