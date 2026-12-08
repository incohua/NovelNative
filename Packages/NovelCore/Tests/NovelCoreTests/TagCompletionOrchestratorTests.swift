import Foundation
import Testing

@testable import NovelCore

struct TagCompletionOrchestratorTests {
    @Test("单字中英文及 artist: 前缀即触发本地检索，逗号后按需触发共现预测")
    func localSearchAndCommaTriggeredPrediction() async {
        let catalog = InMemoryTagCatalogRepository.previewSample()
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        let orchestrator = TagCompletionOrchestrator(tagCatalog: catalog, cooccurrencePack: pack)

        // 对齐 Aaalice：单个英文字符即刻触发本地词库检索
        let singleASCII = await orchestrator.localSuggestions(
            fragment: "s",
            existingTags: [],
            allowCooccurrencePrediction: true
        )
        #expect(!singleASCII.isEmpty)
        #expect(singleASCII.contains { $0.tag == "solo" })

        // artist: 前缀按画师分类过滤并保留插入前缀（不重复拼接）
        let artistMatches = await orchestrator.localSuggestions(
            fragment: "artist:wl",
            existingTags: [],
            allowCooccurrencePrediction: true
        )
        #expect(artistMatches.first?.tag == "artist:wlop")
        #expect(artistMatches.first?.insertionTag == "artist:wlop")
        #expect(artistMatches.first?.category == .artist)

        // 不带 artist: 前缀直接输入画师名，insertionTag 也自动补全为 artist:<name>
        let plainArtistMatches = await orchestrator.localSuggestions(
            fragment: "wlo",
            existingTags: [],
            allowCooccurrencePrediction: true
        )
        #expect(plainArtistMatches.first?.category == .artist)
        #expect(plainArtistMatches.first?.insertionTag == "artist:wlop")

        // 单个汉字立即触发
        let singleHan = await orchestrator.localSuggestions(
            fragment: "银",
            existingTags: [],
            allowCooccurrencePrediction: true
        )
        #expect(singleHan.first?.tag == "silver hair")
        #expect(singleHan.first?.localizedTranslation == "银发")

        // 逗号后末尾片段为空时触发共现预测
        let predicted = await orchestrator.localSuggestions(
            fragment: "",
            existingTags: ["serafuku"],
            allowCooccurrencePrediction: true
        )
        #expect(predicted.first?.tag == "sailor collar")
        #expect(predicted.first?.localizedTranslation == "水手领")
        #expect(predicted.first?.source == .cooccurrencePrediction)

        // 负向模式关闭共现预测时不预测
        let disabledPrediction = await orchestrator.localSuggestions(
            fragment: "",
            existingTags: ["serafuku"],
            allowCooccurrencePrediction: false
        )
        #expect(disabledPrediction.isEmpty)
    }

    @Test("在线结果去重追加至尾部不打乱本地顺序，并自动补全缺失中文释义")
    func mergeLocalWithRemotePreservesOrderAndEnrichesTranslations() async {
        let catalog = InMemoryTagCatalogRepository.previewSample()
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        let orchestrator = TagCompletionOrchestrator(tagCatalog: catalog, cooccurrencePack: pack)

        let local = [
            TagSuggestion(
                tag: "silver hair",
                englishTag: "silver hair",
                count: 920_000,
                localizedTranslation: "银发",
                source: .localCatalog
            )
        ]
        let remote = [
            TagSuggestion(tag: "silver_hair", englishTag: "silver_hair", count: 900_000, source: .remoteDanbooru),
            TagSuggestion(tag: "blue eyes", englishTag: "blue eyes", count: 2_100_000, source: .remoteDanbooru),
            TagSuggestion(tag: "brand new v5 tag", englishTag: "brand new v5 tag", count: 500, source: .remoteOfficial),
        ]

        let merged = await orchestrator.mergeLocal(local, withRemote: remote, limit: 10)
        #expect(merged.count == 3)
        #expect(merged[0].tag == "silver hair")
        #expect(merged[0].localizedTranslation == "银发")
        #expect(merged[1].tag == "blue eyes")
        #expect(merged[1].localizedTranslation == "蓝瞳")
        #expect(merged[2].tag == "brand new v5 tag")
        #expect(merged[2].localizedTranslation == nil)
    }

    @Test("未安装本地共现包时可通过 Danbooru 公开 API 兜底逗号后相关标签并过滤已有词")
    func danbooruOnlineFallbackFiltersExistingTags() async {
        let catalog = InMemoryTagCatalogRepository.previewSample()
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        let stubOnline = StubDanbooruOnlineSource(
            related: [
                TagSuggestion(tag: "serafuku", count: 760_000, source: .cooccurrencePrediction),
                TagSuggestion(tag: "sailor collar", count: 890_000, source: .cooccurrencePrediction),
                TagSuggestion(tag: "pleated skirt", count: 1_250_000, source: .cooccurrencePrediction),
            ]
        )
        let orchestrator = TagCompletionOrchestrator(
            tagCatalog: catalog,
            cooccurrencePack: pack,
            danbooruOnline: stubOnline
        )

        let remote = await orchestrator.danbooruRemoteSuggestions(
            fragment: "",
            existingTags: ["serafuku"],
            allowCooccurrencePrediction: true,
            limit: 10
        )
        #expect(remote.map(\.tag) == ["sailor collar", "pleated skirt"])

        let merged = await orchestrator.mergeLocal([], withRemote: remote, limit: 10)
        #expect(merged.first?.localizedTranslation == "水手领")
    }
}

private struct StubDanbooruOnlineSource: DanbooruOnlineTagQuerying {
    var search: [TagSuggestion] = []
    var related: [TagSuggestion] = []

    func searchTags(query: String, category: DanbooruTagCategory?, limit: Int) async -> [TagSuggestion] {
        Array(search.prefix(limit))
    }

    func relatedTags(for tag: String, limit: Int) async -> [TagSuggestion] {
        Array(related.prefix(limit))
    }
}
