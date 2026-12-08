import CoreGraphics
import Foundation
import ImageIO
import NovelCore
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import NovelNative

@MainActor
struct V5CreationCapabilitiesAppTests {
    @Test("MultiCharacterDraft 支持 V5 最多 22 位角色、自由坐标定位、上下调序，切回 V4.5 标记超限不丢草稿")
    func multiCharacterDraftV5CapFreeformAndReorder() {
        var v5Draft = MultiCharacterDraft(characters: [], autoPositions: false, model: .v5Full)
        #expect(v5Draft.maxCharacters == 22)
        #expect(v5Draft.usesFreeformCoordinates)

        for idx in 1...25 {
            v5Draft.addCharacter(prompt: "char \(idx)")
        }
        #expect(v5Draft.characters.count == 22)
        #expect(!v5Draft.canAddCharacter)

        let firstID = v5Draft.characters[0].id
        let secondID = v5Draft.characters[1].id
        v5Draft.assignFreeformPosition(id: firstID, x: 0.134, y: 0.876)
        #expect(v5Draft.characters[0].center == PromptCoordinates(x: 0.13, y: 0.88))
        #expect(v5Draft.positionLabel(for: v5Draft.characters[0].center) == "0.13, 0.88")

        // 越界坐标自动安全钳制在画布内
        v5Draft.assignFreeformPosition(id: firstID, x: -0.5, y: 1.4)
        #expect(v5Draft.characters[0].center == PromptCoordinates(x: 0.02, y: 0.98))

        // 上下移动顺序
        #expect(v5Draft.moveCharacter(id: firstID, by: -1) == false)
        #expect(v5Draft.moveCharacter(id: firstID, by: 1) == true)
        #expect(v5Draft.characters[0].id == secondID)
        #expect(v5Draft.characters[1].id == firstID)

        // 切回 V4.5 时保留全部草稿，仅将索引 >= 6 的槽位标示为超出上限
        let v45Draft = MultiCharacterDraft(
            characters: Array(v5Draft.characters.prefix(8)),
            autoPositions: false,
            model: .v45Full
        )
        #expect(v45Draft.maxCharacters == 6)
        #expect(!v45Draft.usesFreeformCoordinates)
        #expect(v45Draft.characters.count == 8)
        #expect(!v45Draft.isOverModelLimit(at: 5))
        #expect(v45Draft.isOverModelLimit(at: 6))
        #expect(v45Draft.isOverModelLimit(at: 7))
    }

    @Test("主提示词行内 | 多角色一键拆分不误伤 ||...|| 随机块")
    func convertInlinePipeCharactersToStructured() {
        let model = TestModelFactory.makeGenerateModel()
        model.selectModel(.v5Full)

        model.positivePrompt = "1girl, ||red|blue|| eyes, sunset"
        #expect(model.inlineCharacterPromptParseResult == nil)
        #expect(!model.convertInlineCharactersToStructured())

        model.positivePrompt = "2girls, cafe | girl, silver hair | boy, coffee cup"
        #expect(model.inlineCharacterPromptParseResult?.characterPrompts.count == 2)
        #expect(model.convertInlineCharactersToStructured())
        #expect(model.positivePrompt == "2girls, cafe")
        #expect(model.params.characterPrompts.map(\.prompt) == ["girl, silver hair", "boy, coffee cup"])
    }

    @Test("透明像素检测器免疫 LSB 隐写（alpha=254）并精确检出透明图；系统分享完整保留 PNG RGBA Alpha")
    func transparencyDetectionAndLosslessAlphaShareExport() async throws {
        // 1. 不透明图（带 alpha=254 模拟 stealth_pngcomp 隐写）不应误判为透明
        let stealthOpaquePNG = try makeRGBAImagePNG(width: 16, height: 16, fillAlpha: 254, transparentCorner: false)
        #expect(!ImageTransparencyDetector.hasMeaningfulTransparency(in: stealthOpaquePNG))

        // 2. 真实含透明区域的 V5 PNG 正确检出透明像素
        let transparentPNG = try makeRGBAImagePNG(width: 16, height: 16, fillAlpha: 255, transparentCorner: true)
        #expect(ImageTransparencyDetector.hasMeaningfulTransparency(in: transparentPNG))

        // 3. 系统分享导出文件保留 .png 后缀、逐字节无损且解码后 Alpha 通道仍为 0
        let shareItem = GeneratedImageShareItem(data: transparentPNG, format: .png)
        let exportedURL = try await GeneratedImageShareItem.writeTemporaryExportFile(for: shareItem)
        defer { try? FileManager.default.removeItem(at: exportedURL) }

        #expect(exportedURL.pathExtension == "png")
        let exportedData = try Data(contentsOf: exportedURL)
        #expect(exportedData == transparentPNG)
        #expect(ImageTransparencyDetector.hasMeaningfulTransparency(in: exportedData, cacheKey: "share-alpha-check"))
    }

    @Test("数据集模式 Background、透明背景与图库快照往返兼容，且三档模型 Token 上限动态切换")
    func datasetModeTransparentSnapshotAndTokenLimits() throws {
        let model = TestModelFactory.makeGenerateModel()

        model.selectModel(.v45Full)
        #expect(model.effectivePromptTokenLimit == 512)

        model.selectModel(.v5Curated)
        #expect(model.effectivePromptTokenLimit == 703)

        model.selectModel(.v5Full)
        #expect(model.effectivePromptTokenLimit == 1_471)

        model.positivePrompt = "mountain sunrise, alpine river"
        let baseTokens = model.estimatedActivePromptTokens
        #expect(baseTokens > 0)

        model.datasetMode = .background
        #expect(model.isFurryMode == false)
        #expect(NovelParameterLabels.fullModelTitle(.v5Full, datasetMode: .background) == "V5 Full · Background")

        model.params.transparentBackground = true
        #expect(model.hasActiveTransparentBackground)
        #expect(model.hasCustomSamplingParameters)
        #expect(model.estimatedActivePromptTokens > baseTokens)

        // 快照保存与同款回填完整保留 datasetMode 与 transparentBackground
        let snapshot = GalleryGenerationSnapshot(params: model.resolvedParamsForGeneration(), actualSeed: 99)
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(GalleryGenerationSnapshot.self, from: encoded)
        #expect(decoded.resolvedDatasetMode == .background)
        #expect(decoded.transparentBackground == true)

        let restored = decoded.toImageGenerationParams(outputFormat: .png)
        #expect(restored.datasetMode == .background)
        #expect(restored.transparentBackground == true)

        // 旧图库快照仅含 furryMode: true 时自动还原为 .furry
        var legacySnapshot = GalleryGenerationSnapshot(
            params: ImageGenerationParams(model: .v45Full, furryMode: true, prompt: "wolf")
        )
        legacySnapshot.datasetMode = nil
        #expect(legacySnapshot.resolvedDatasetMode == .furry)
    }

    // MARK: - Helpers

    private func makeRGBAImagePNG(
        width: Int,
        height: Int,
        fillAlpha: UInt8,
        transparentCorner: Bool
    ) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let isTransparent = transparentCorner && x < width / 2 && y < height / 2
                bytes[offset] = isTransparent ? 0 : 120
                bytes[offset + 1] = isTransparent ? 0 : 180
                bytes[offset + 2] = isTransparent ? 0 : 240
                bytes[offset + 3] = isTransparent ? 0 : fillAlpha
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let context = try #require(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        )
        let cgImage = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
