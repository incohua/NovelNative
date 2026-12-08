import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct ModeAndEffortTests {
    private func makeModel() -> GenerateModel {
        TestModelFactory.makeGenerateModel()
    }

    @Test("切换强度在 V5 Full 与 Medium 之间互转，选 V5 Full 时保留 Medium")
    func effortToggleAndSelectModel() {
        let model = makeModel()
        model.selectModel(.v5Full)
        #expect(model.selectedModel == .v5Full)
        #expect(!model.isMediumEffort)

        model.isMediumEffort = true
        #expect(model.selectedModel == .v5FullMedium)

        model.selectModel(.v5Full)
        #expect(model.selectedModel == .v5FullMedium)
    }

    @Test("切到不支持 Medium 的模型强度回到 High，且 V4.5/V5 均保留 Furry 模式")
    func switchingModelResetsUnsupportedSwitches() {
        let model = makeModel()
        model.selectModel(.v5Full)
        model.isMediumEffort = true
        model.isFurryMode = true

        model.selectModel(.v45Curated)
        #expect(!model.isMediumEffort)
        #expect(model.isFurryMode)

        model.selectModel(.v45Full)
        #expect(model.isFurryMode)
        #expect(model.params.furryMode == true)
    }

    @Test("图库快照记录 Furry 并可回填；旧快照缺该字段或含旧版 V3 模型标识时均安全解码")
    func snapshotFurryRoundTripAndLegacyDecode() throws {
        let params = ImageGenerationParams(model: .v5Full, furryMode: true, prompt: "wolf")
        let snapshot = GalleryGenerationSnapshot(params: params)
        #expect(snapshot.furryMode == true)
        #expect(snapshot.toImageGenerationParams(outputFormat: .png).furryMode)

        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
        )
        object.removeValue(forKey: "furryMode")
        object["model"] = "nai-diffusion-3"
        let legacy = try JSONDecoder().decode(
            GalleryGenerationSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(legacy.furryMode == nil)
        #expect(legacy.model == .custom("nai-diffusion-3"))
        #expect(!legacy.toImageGenerationParams(outputFormat: .png).furryMode)
    }
}
