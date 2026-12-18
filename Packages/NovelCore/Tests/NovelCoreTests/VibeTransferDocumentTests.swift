import Foundation
import Testing

@testable import NovelCore

struct VibeTransferDocumentTests {
    private static let minimal1x1PNG: Data = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    @Test("解码官方单文件 encoding 类型 .naiv4vibe 并精准匹配模型键与 Data URL 缩略图")
    func decodesSingleEncodingFileAndPreservesUnknownModels() throws {
        let vectorFull = Data("v45-full-encoded-vector".utf8)
        let vectorV4 = Data("v4-legacy-encoded-vector".utf8)
        let thumbBytes = Self.minimal1x1PNG

        let rawJSON = """
            {
              "identifier": "novelai-vibe-transfer",
              "version": 1,
              "type": "encoding",
              "id": "abcdef0123456789",
              "name": "Sunset Watercolor",
              "thumbnail": "data:image/png;base64,\(thumbBytes.base64EncodedString())",
              "createdAt": 1735000000000,
              "encodings": {
                "v4-5full": {
                  "param_a": {
                    "encoding": "\(vectorFull.base64EncodedString())",
                    "params": { "information_extracted": 0.85 }
                  }
                },
                "v4full": {
                  "param_legacy": {
                    "encoding": "\(vectorV4.base64EncodedString())",
                    "params": { "information_extracted": 1.0 }
                  }
                }
              },
              "importInfo": {
                "model": "nai-diffusion-4-5-full",
                "information_extracted": 0.85,
                "strength": 0.72
              }
            }
            """

        let document = try VibeTransferDocument.decode(from: Data(rawJSON.utf8))
        guard case .single(let file) = document else {
            Issue.record("预期解码为单文件 .naiv4vibe")
            return
        }

        #expect(file.type == .encoding)
        #expect(file.name == "Sunset Watercolor")
        #expect(file.defaultStrength == 0.72)
        #expect(file.defaultInformationExtracted == 0.85)
        #expect(file.decodedImageData() == nil)
        #expect(file.decodedThumbnailData() == thumbBytes)
        #expect(file.supportedModelKeys == ["v4-5full", "v4full"])

        let resolved = file.resolveEncoding(for: .v45Full, preferredInformationExtracted: 0.85)
        #expect(resolved?.data == vectorFull)
        #expect(resolved?.informationExtracted == 0.85)
        #expect(file.resolveEncoding(for: .v45Curated) == nil)
        #expect(file.resolveEncoding(for: .v5Full) == nil)

        // 往返导出不丢失未知/旧版模型键 v4full
        let reencoded = try document.encode()
        let roundTrip = try VibeTransferDocument.decode(from: reencoded)
        #expect(roundTrip == document)
    }

    @Test("image 类型在修改信息提取度时不误命中旧向量，encoding 类型则回退最接近向量")
    func respectsImageReencodeThresholdVsEncodingFallback() throws {
        let vector10 = Data("vec-100".utf8)
        let imageBytes = Self.minimal1x1PNG

        let imageBacked = VibeTransferFile(
            type: .image,
            id: "img-id",
            image: imageBytes.base64EncodedString(),
            encodings: [
                VibeModelKey.v45Full: [
                    "k1": .init(
                        encoding: vector10.base64EncodedString(),
                        params: .init(informationExtracted: 1.0)
                    )
                ]
            ]
        )
        #expect(imageBacked.resolveEncoding(for: .v45Full, preferredInformationExtracted: 1.0)?.data == vector10)
        #expect(imageBacked.resolveEncoding(for: .v45Full, preferredInformationExtracted: 0.5) == nil)

        let encodingOnly = try #require(imageBacked.strippedToEncodingOnly())
        #expect(encodingOnly.type == .encoding)
        #expect(encodingOnly.decodedImageData() == nil)
        let fallback = encodingOnly.resolveEncoding(for: .v45Full, preferredInformationExtracted: 0.5)
        #expect(fallback?.data == vector10)
        #expect(fallback?.informationExtracted == 1.0)
    }

    @Test("解码官方合集 .naiv4vibebundle 并支持多条打包导出往返")
    func decodesAndEncodesBundle() throws {
        let first = try #require(
            VibeTransferFile.makePreencoded(
                encodedData: Data("vibe-1".utf8),
                model: .v45Full,
                informationExtracted: 1.0,
                strength: 0.6,
                thumbnailData: Self.minimal1x1PNG,
                name: "Vibe One"
            )
        )
        let second = try #require(
            VibeTransferFile.makePreencoded(
                encodedData: Data("vibe-2".utf8),
                model: .v45Curated,
                informationExtracted: 0.7,
                strength: 0.5,
                name: "Vibe Two"
            )
        )

        let exportDoc = try VibeTransferDocument.makeExportDocument(from: [first, second])
        #expect(exportDoc.fileExtension == "naiv4vibebundle")
        let encoded = try exportDoc.encode()
        let decoded = try VibeTransferDocument.decode(from: encoded)
        #expect(decoded.files.count == 2)
        #expect(decoded.files[0].name == "Vibe One")
        #expect(decoded.files[1].resolveEncoding(for: .v45Curated)?.data == Data("vibe-2".utf8))
    }

    @Test("拦截空数据、超限体积、非法标识、错误版本与损坏 Base64")
    func rejectsMalformedVibeDocuments() {
        #expect(throws: VibeTransferError.emptyData) {
            _ = try VibeTransferDocument.decode(from: Data())
        }
        #expect(throws: VibeTransferError.payloadTooLarge) {
            _ = try VibeTransferDocument.decode(from: Data(repeating: 0x20, count: 128), maxBytes: 64)
        }
        #expect(throws: VibeTransferError.unsupportedIdentifier("unknown-id")) {
            let json = #"{"identifier":"unknown-id","version":1}"#
            _ = try VibeTransferDocument.decode(from: Data(json.utf8))
        }
        #expect(throws: VibeTransferError.unsupportedVersion(2)) {
            let json = #"{"identifier":"novelai-vibe-transfer","version":2,"type":"encoding","encodings":{}}"#
            _ = try VibeTransferDocument.decode(from: Data(json.utf8))
        }
        #expect(throws: VibeTransferError.invalidBase64Encoding) {
            let json = """
                {
                  "identifier": "novelai-vibe-transfer",
                  "version": 1,
                  "type": "encoding",
                  "encodings": {
                    "v4-5full": {
                      "k": { "encoding": "!!!not-base64!!!" }
                    }
                  }
                }
                """
            _ = try VibeTransferDocument.decode(from: Data(json.utf8))
        }
        #expect(throws: VibeTransferError.emptyBundle) {
            let json = #"{"identifier":"novelai-vibe-transfer-bundle","version":1,"vibes":[]}"#
            _ = try VibeTransferDocument.decode(from: Data(json.utf8))
        }
    }

    @Test("PNG 配方分享卡压缩 iTXt 嵌入、幂等覆盖与无损提取往返")
    func embedsAndExtractsRecipePNGCardIdempotently() throws {
        let vibe = try #require(
            VibeTransferFile.makePreencoded(
                encodedData: Data("recipe-vibe-vector".utf8),
                model: .v45Full,
                informationExtracted: 0.9,
                strength: 0.65,
                thumbnailData: Self.minimal1x1PNG,
                name: "油画笔触"
            )
        )
        let payload = RecipeCardPayload(
            name: "赛博霓虹厚涂",
            positivePrompt: "artist:wlop, painterly, dramatic lighting",
            negativePrompt: "blurry, flat color",
            coverImageBase64: Self.minimal1x1PNG.base64EncodedString(),
            vibes: [
                RecipeCardVibeEntry(strength: 0.65, informationExtracted: 0.9, vibeFile: vibe)
            ],
            createdAt: 1_735_000_000_000
        )

        let embeddedPNG = try RecipePNGCardCodec.embed(payload, intoPNG: Self.minimal1x1PNG)
        let extracted = try RecipePNGCardCodec.extract(fromPNG: embeddedPNG)
        #expect(extracted == payload)
        #expect(extracted.decodedCoverImageData() == Self.minimal1x1PNG)

        // 幂等替换：再次写入新版载荷，只保留最新一份且可无损提取
        var updatedPayload = payload
        updatedPayload.name = "赛博霓虹厚涂 v2"
        let reembeddedPNG = try RecipePNGCardCodec.embed(updatedPayload, intoPNG: embeddedPNG)
        let extractedUpdated = try RecipePNGCardCodec.extract(fromPNG: reembeddedPNG)
        #expect(extractedUpdated.name == "赛博霓虹厚涂 v2")

        // 普通无配方块 PNG 报错 .recipeChunkNotFound，非 PNG 报错 .invalidPNGData
        #expect(throws: VibeTransferError.recipeChunkNotFound) {
            _ = try RecipePNGCardCodec.extract(fromPNG: Self.minimal1x1PNG)
        }
        #expect(throws: VibeTransferError.invalidPNGData) {
            _ = try RecipePNGCardCodec.extract(fromPNG: Data("not-a-png".utf8))
        }

        // 压缩 iTXt 载荷解压超限时应精准抛出 .payloadTooLarge 而非 .invalidJSON
        #expect(throws: VibeTransferError.payloadTooLarge) {
            _ = try RecipePNGCardCodec.extract(fromPNG: embeddedPNG, maxBytes: 16)
        }
    }
}
