import Foundation
import GRDB
import Testing

@testable import NovelCore

struct Img2PromptTagCalibratorTests {
    @Test("内存词库批量校准：主词匹配、别名归一化去重、保留 artist 前缀与词库外自由短语")
    func calibratesExactAliasesDedupAndFreePhrases() async {
        let catalog = InMemoryTagCatalogRepository.previewSample()
        let raw = """
            1girl, sole female, long_hair, smiling, smile, sailor uniform, \
            artist:wlop, dreamy watercolor lighting, "blue_eyes", - soft pastel glow
            """

        let calibrated = await Img2PromptTagCalibrator.calibrate(rawPrompt: raw, using: catalog)
        #expect(
            calibrated.map(\.displayTag) == [
                "1girl",
                "long hair",
                "smile",
                "serafuku",
                "artist:wlop",
                "dreamy watercolor lighting",
                "blue eyes",
                "soft pastel glow",
            ])

        // 1girl（先精确后别名 sole female 去重）、smile（先别名后精确升级为 exact）、serafuku（别名归一化）
        #expect(calibrated[0].matchStatus == .exact)
        #expect(calibrated[0].localizedTranslation == "单人女性")
        #expect(calibrated[1].matchStatus == .exact)
        #expect(calibrated[1].localizedTranslation == "长发")
        #expect(calibrated[2].matchStatus == .exact)
        #expect(calibrated[2].localizedTranslation == "微笑")
        #expect(calibrated[3].matchStatus == .aliasNormalized(originalTag: "sailor uniform"))
        #expect(calibrated[3].localizedTranslation == "水手服")
        #expect(calibrated[4].matchStatus == .exact)
        #expect(calibrated[4].category == .artist)
        #expect(calibrated[5].matchStatus == .unmatched)
        #expect(!calibrated[5].isCatalogMatched)
        #expect(calibrated[6].matchStatus == .exact)
        #expect(calibrated[7].matchStatus == .unmatched)

        let matchedOnly = calibrated.filter(\.isCatalogMatched)
        #expect(
            Img2PromptTagCalibrator.joinSelectedTags(matchedOnly)
                == "1girl, long hair, smile, serafuku, artist:wlop, blue eyes"
        )
    }

    @Test("GRDBTagCatalogRepository 真 SQLite 批量精确主词与别名表归一化")
    func grdbRealSQLiteBatchCanonicalization() async throws {
        let url = try #require(
            Bundle.module.url(forResource: "sample_tags", withExtension: "sqlite")
        )
        let repo = try GRDBTagCatalogRepository(databaseURL: url)

        let matches = await repo.resolveCanonicalTags(
            for: ["silver hair", "sole_female", "unknown_custom_phrase"]
        )
        #expect(matches["silver_hair"]?.displayTag == "silver hair")
        #expect(matches["silver_hair"]?.matchedAlias == nil)
        #expect(matches["sole_female"]?.canonicalKey == "1girl")
        #expect(matches["sole_female"]?.displayTag == "1girl")
        #expect(matches["sole_female"]?.matchedAlias == "sole female")
        #expect(matches["unknown_custom_phrase"] == nil)

        let calibrated = await Img2PromptTagCalibrator.calibrate(
            rawPrompt: "sole_female, silver_hair, neon reflections",
            using: repo
        )
        #expect(calibrated.map(\.displayTag) == ["1girl", "silver hair", "neon reflections"])
        #expect(calibrated[0].matchStatus == .aliasNormalized(originalTag: "sole_female"))
        #expect(calibrated[0].localizedTranslation == "单人女性")
        #expect(calibrated[1].matchStatus == .exact)
        #expect(calibrated[1].localizedTranslation == "银发")
        #expect(calibrated[2].matchStatus == .unmatched)
    }

    @Test("无 aliases 表的精简 SQLite Schema 安全跳过别名查询且不报错")
    func grdbSchemaWithoutAliasesTableIsSafe() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("img2prompt-no-aliases-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try DatabaseQueue(path: tempURL.path)
        try await writer.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL UNIQUE,
                        category INTEGER NOT NULL,
                        post_count INTEGER NOT NULL,
                        zh_cn TEXT
                    );
                    INSERT INTO tags (id, name, category, post_count, zh_cn)
                    VALUES (1, 'starry_sky', 0, 500000, '星空');
                    """
            )
        }

        let repo = try GRDBTagCatalogRepository(databaseURL: tempURL)
        let calibrated = await Img2PromptTagCalibrator.calibrate(
            rawPrompt: "starry sky, unmapped_alias",
            using: repo
        )
        #expect(calibrated.count == 2)
        #expect(calibrated[0].displayTag == "starry sky")
        #expect(calibrated[0].matchStatus == .exact)
        #expect(calibrated[0].localizedTranslation == "星空")
        #expect(calibrated[1].matchStatus == .unmatched)
    }

    @Test("CompositeTagCatalogRepository 完整库优先且未命中项回退内置精简库")
    func compositeCatalogPrefersFullAndFallsBackToBundled() async throws {
        let bundled = InMemoryTagCatalogRepository(
            entries: [
                .init(name: "bundled_only_tag", postCount: 1_000, zhCN: "内置专属词")
            ]
        )
        let url = try #require(
            Bundle.module.url(forResource: "sample_tags", withExtension: "sqlite")
        )
        let fullRepo = try GRDBTagCatalogRepository(databaseURL: url)
        let composite = CompositeTagCatalogRepository(
            bundledCatalog: bundled,
            fullCatalogProvider: { fullRepo },
            zhDictionaryProvider: { nil }
        )

        let calibrated = await Img2PromptTagCalibrator.calibrate(
            rawPrompt: "sole female, bundled only tag",
            using: composite
        )
        #expect(calibrated.map(\.displayTag) == ["1girl", "bundled only tag"])
        #expect(calibrated[0].localizedTranslation == "单人女性")
        #expect(calibrated[1].matchStatus == .exact)
        #expect(calibrated[1].localizedTranslation == "内置专属词")
    }

    @Test("精准剥离数字序号与成对引号，保护颜文字/连字符/撇号标签，且保留权重内 artist 前缀与词库外去重隔离")
    func preservesEmoticonsHyphensApostrophesAndStripsNumberedLists() async {
        let catalog = InMemoryTagCatalogRepository(
            entries: [
                .init(name: "1girl", postCount: 100_000, zhCN: "单人女性"),
                .init(name: "silver_hair", postCount: 50_000, zhCN: "银发"),
                .init(name: "t-shirt", postCount: 40_000, zhCN: "T恤"),
                .init(name: "wlop", category: .artist, postCount: 30_000, zhCN: "WLOP"),
                .init(name: "-_-", postCount: 20_000, zhCN: "无语表情"),
            ]
        )
        let raw = """
            1. 1girl
            2) silver hair
            3、t-shirt
            4. {artist:wlop}
            - -_-
            * *-*
            "x-ray", 'girls'', artist:new_painter, new_painter
            """

        let calibrated = await Img2PromptTagCalibrator.calibrate(rawPrompt: raw, using: catalog)
        #expect(
            calibrated.map(\.displayTag) == [
                "1girl",
                "silver hair",
                "t-shirt",
                "artist:wlop",
                "-_-",
                "*-*",
                "x-ray",
                "girls'",
                "artist:new_painter",
                "new_painter",
            ]
        )
        #expect(calibrated[0].matchStatus == .exact)
        #expect(calibrated[2].matchStatus == .exact)
        #expect(calibrated[3].matchStatus == .exact)
        #expect(calibrated[3].category == .artist)
        #expect(calibrated[4].matchStatus == .exact)
        #expect(calibrated[4].localizedTranslation == "无语表情")
        #expect(calibrated[5].matchStatus == .unmatched)
        #expect(calibrated[7].matchStatus == .unmatched)
        #expect(calibrated[8].matchStatus == .unmatched)
        #expect(calibrated[9].matchStatus == .unmatched)
    }

    @Test("GRDB 批量规范化跨 400 词 SQL 分批边界，且同别名按 post_count 降序命中最高热度主词")
    func grdbChunkedBatchOver400AndAliasTieBreakingByPostCount() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("img2prompt-chunked-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try DatabaseQueue(path: tempURL.path)
        try await writer.write { db in
            try db.execute(
                sql: """
                    CREATE TABLE tags (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL UNIQUE,
                        category INTEGER NOT NULL,
                        post_count INTEGER NOT NULL,
                        zh_cn TEXT
                    );
                    CREATE TABLE aliases (
                        id INTEGER PRIMARY KEY,
                        tag_id INTEGER NOT NULL,
                        alias TEXT NOT NULL
                    );
                    """
            )
            for idx in 1...420 {
                try db.execute(
                    sql: "INSERT INTO tags (id, name, category, post_count, zh_cn) VALUES (?, ?, 0, ?, ?)",
                    arguments: [idx, "batch_tag_\(idx)", 1_000 + idx, "词\(idx)"]
                )
            }
            // 同一个别名对应低热度与高热度两条主词，必须稳定命中高热度主词
            try db.execute(
                sql: """
                    INSERT INTO tags (id, name, category, post_count, zh_cn)
                    VALUES (501, 'rare_target', 0, 50, '低热词'),
                           (502, 'popular_target', 0, 999999, '高热词');
                    INSERT INTO aliases (id, tag_id, alias)
                    VALUES (1, 501, 'shared_alias'),
                           (2, 502, 'shared_alias');
                    """
            )
        }

        let repo = try GRDBTagCatalogRepository(databaseURL: tempURL)
        var queryKeys = (1...420).map { "batch tag \($0)" }
        queryKeys.append("shared alias")

        let matches = await repo.resolveCanonicalTags(for: queryKeys)
        #expect(matches.count == 421)
        #expect(matches["batch_tag_1"]?.displayTag == "batch tag 1")
        #expect(matches["batch_tag_420"]?.displayTag == "batch tag 420")
        #expect(matches["shared_alias"]?.canonicalKey == "popular_target")
        #expect(matches["shared_alias"]?.matchedAlias == "shared alias")
    }
}
