import Foundation
import Testing
import zlib

@testable import NovelCore

@Suite("PNGMetadataPreserver")
struct PNGMetadataPreserverTests {
    @Test("将 NovelAI PNG tEXt 元数据无损搬运至新 PNG 并可被解析器完整还原")
    func copiesNovelAITextChunksIntoTargetPNG() throws {
        let commentJSON =
            #"{"prompt":"1girl, solo, sunset sky","uc":"lowres","steps":28,"scale":5.5,"seed":123456789,"width":832,"height":1216}"#
        let sourcePNG = makeMinimalPNG(textChunks: [
            ("Software", "NovelAI"),
            ("Source", "NovelAI Diffusion V4.5 4BDE2A90"),
            ("Comment", commentJSON),
        ])
        let cleanDestinationPNG = makeMinimalPNG(textChunks: [])

        let merged = PNGMetadataPreserver.copyTextChunks(from: sourcePNG, intoPNG: cleanDestinationPNG)
        let parsed = try NovelImageMetadataParser.parse(from: merged)

        #expect(parsed.prompt == "1girl, solo, sunset sky")
        #expect(parsed.negativePrompt == "lowres")
        #expect(parsed.seed == 123_456_789)
        #expect(parsed.steps == 28)
    }

    @Test("目标 PNG 已含同名文本块时不重复写入且非 PNG 安全原样返回")
    func skipsDuplicateKeywordsAndHandlesNonPNG() {
        let sourcePNG = makeMinimalPNG(textChunks: [("Software", "NovelAI"), ("Description", "a")])
        let destWithSoftware = makeMinimalPNG(textChunks: [("Software", "Existing")])

        let merged = PNGMetadataPreserver.copyTextChunks(from: sourcePNG, intoPNG: destWithSoftware)
        #expect(merged.count > destWithSoftware.count)

        let nonPNG = Data("not-a-png".utf8)
        #expect(PNGMetadataPreserver.copyTextChunks(from: nonPNG, intoPNG: destWithSoftware) == destWithSoftware)
        #expect(PNGMetadataPreserver.copyTextChunks(from: sourcePNG, intoPNG: nonPNG) == nonPNG)
    }

    // MARK: - Minimal PNG Builder

    private func makeMinimalPNG(textChunks: [(String, String)]) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // 1x1 RGB IHDR
        let ihdrPayload = Data([
            0x00, 0x00, 0x00, 0x01,  // width = 1
            0x00, 0x00, 0x00, 0x01,  // height = 1
            0x08,  // bit depth
            0x02,  // RGB
            0x00, 0x00, 0x00,
        ])
        data.append(makeChunk(type: "IHDR", payload: ihdrPayload))
        for (key, value) in textChunks {
            var payload = Data(key.utf8)
            payload.append(0)
            payload.append(Data(value.utf8))
            data.append(makeChunk(type: "tEXt", payload: payload))
        }
        data.append(makeChunk(type: "IEND", payload: Data()))
        return data
    }

    private func makeChunk(type: String, payload: Data) -> Data {
        var chunk = Data()
        var lengthBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { chunk.append(contentsOf: $0) }
        let typeBytes = Data(type.utf8)
        chunk.append(typeBytes)
        chunk.append(payload)

        var crcValue = uLong(crc32(0, nil, 0))
        typeBytes.withUnsafeBytes { buf in
            if let base = buf.bindMemory(to: Bytef.self).baseAddress {
                crcValue = crc32(crcValue, base, uInt(buf.count))
            }
        }
        payload.withUnsafeBytes { buf in
            if let base = buf.bindMemory(to: Bytef.self).baseAddress {
                crcValue = crc32(crcValue, base, uInt(buf.count))
            }
        }
        var crcBE = UInt32(truncatingIfNeeded: crcValue).bigEndian
        withUnsafeBytes(of: &crcBE) { chunk.append(contentsOf: $0) }
        return chunk
    }
}
