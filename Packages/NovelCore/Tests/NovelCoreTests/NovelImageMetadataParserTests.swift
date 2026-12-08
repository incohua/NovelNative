import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import zlib

@testable import NovelCore

@Suite("NovelImageMetadataParserTests")
struct NovelImageMetadataParserTests {
    @Test("解析 PNG tEXt 元数据并还原 V4.5 多角色坐标、Furry 与质量/负向预设去重")
    func parsesPNGTextChunkWithMultiCharacterAndStripping() throws {
        let heavyPrefix = try #require(UndesiredContentPreset.heavy.promptPrefix(for: .v45Full))
        let commentObject: [String: Any] = [
            "prompt": "fur dataset, 1girl, silver hair, neon street, very aesthetic, masterpiece, no text",
            "uc": "\(heavyPrefix), extra fingers, blurry background",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.5,
            "cfg_rescale": 0.25,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 3_456_789_012,
            "ucPreset": 0,
            "qualityToggle": true,
            "dynamic_thresholding": true,
            "skip_cfg_above_sigma": 19.0,
            "v4_prompt": [
                "use_coords": true,
                "use_order": true,
                "caption": [
                    "base_caption":
                        "fur dataset, 1girl, silver hair, neon street, very aesthetic, masterpiece, no text",
                    "char_captions": [
                        [
                            "char_caption": "girl, blue eyes, smiling",
                            "centers": [["x": 0.3, "y": 0.5]],
                        ],
                        [
                            "char_caption": "boy, dark coat",
                            "centers": [["x": 0.7, "y": 0.5]],
                        ],
                    ],
                ],
            ],
            "v4_negative_prompt": [
                "use_coords": true,
                "caption": [
                    "base_caption": "\(heavyPrefix), extra fingers, blurry background",
                    "char_captions": [
                        [
                            "char_caption": "angry",
                            "centers": [["x": 0.3, "y": 0.5]],
                        ],
                        [
                            "char_caption": "",
                            "centers": [["x": 0.7, "y": 0.5]],
                        ],
                    ],
                ],
            ],
        ]
        let commentJSON = try encodeJSON(commentObject)
        let png = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Software\0NovelAI".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V4.5 4BDE2A90".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Comment\0\(commentJSON)".utf8)),
            ]
        )

        let parsed = try NovelImageMetadataParser.parse(from: png)
        #expect(parsed.source == .pngTextChunk)
        #expect(parsed.model == .v45Full)
        #expect(parsed.furryMode == true)
        #expect(parsed.prompt == "1girl, silver hair, neon street")
        #expect(parsed.negativePrompt == "extra fingers, blurry background")
        #expect(parsed.qualityToggle == true)
        #expect(parsed.ucPreset == .heavy)
        #expect(parsed.resolution == .normalPortrait)
        #expect(parsed.steps == 28)
        #expect(parsed.scale == 5.5)
        #expect(parsed.cfgRescale == 0.25)
        #expect(parsed.sampler == .eulerAncestral)
        #expect(parsed.noiseSchedule == .karras)
        #expect(parsed.seed == 3_456_789_012)
        #expect(parsed.dynamicThresholding == true)
        #expect(parsed.skipCfgAboveSigma == 19.0)
        #expect(parsed.autoCharacterPositions == false)
        #expect(parsed.characterPrompts.count == 2)
        #expect(parsed.characterPrompts[0].prompt == "girl, blue eyes, smiling")
        #expect(parsed.characterPrompts[0].negativePrompt == "angry")
        #expect(parsed.characterPrompts[0].center == PromptCoordinates(x: 0.3, y: 0.5))
        #expect(parsed.characterPrompts[1].prompt == "boy, dark coat")
        #expect(parsed.characterPrompts[1].center == PromptCoordinates(x: 0.7, y: 0.5))

        let params = parsed.toImageGenerationParams(outputFormat: .webp)
        #expect(params.model == .v45Full)
        #expect(params.furryMode == true)
        #expect(params.prompt == "1girl, silver hair, neon street")
        #expect(params.outputFormat == .webp)
        #expect(params.characterPrompts.count == 2)
    }

    @Test("解析 PNG zTXt 压缩文本块中的 V5 参数")
    func parsesPNGCompressedZTXtChunk() throws {
        let commentObject: [String: Any] = [
            "prompt": "1boy, library, warm light, very aesthetic, masterpiece, no text",
            "uc": "lowres",
            "steps": 14,
            "width": 1024,
            "height": 1024,
            "scale": 6.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 123_456,
            "ucPreset": -1,
            "qualityToggle": true,
            "params_version": 4,
        ]
        let commentJSON = try encodeJSON(commentObject)
        let compressed = try zlibCompress(Data(commentJSON.utf8), gzip: false)
        var ztxtPayload = Data("Comment\0".utf8)
        ztxtPayload.append(0)  // compression method: deflate
        ztxtPayload.append(compressed)

        let png = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V5 Medium".utf8)),
                makePNGChunk(type: "zTXt", payload: ztxtPayload),
            ]
        )

        let parsed = try NovelImageMetadataParser.parse(from: png)
        #expect(parsed.source == .pngTextChunk)
        #expect(parsed.model == .v5FullMedium)
        #expect(parsed.prompt == "1boy, library, warm light")
        #expect(parsed.negativePrompt == "lowres")
        #expect(parsed.ucPreset == .none)
        #expect(parsed.resolution == .normalSquare)
        #expect(parsed.steps == 14)
        #expect(parsed.seed == 123_456)
    }

    @Test("解析 EXIF UserComment 与 TIFF Software/ImageDescription 元数据")
    func parsesExifMetadata() throws {
        let commentObject: [String: Any] = [
            "prompt": "landscape, misty mountains",
            "uc": "watermark",
            "steps": 24,
            "width": 1216,
            "height": 832,
            "scale": 4.5,
            "sampler": "k_dpmpp_2m",
            "noise_schedule": "exponential",
            "seed": 777_888,
            "ucPreset": -1,
            "qualityToggle": false,
        ]
        let commentJSON = try encodeJSON(commentObject)

        let image = try makeRGBAImage(width: 4, height: 4, alphaValues: [UInt8](repeating: 255, count: 16))
        let buffer = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(buffer, UTType.tiff.identifier as CFString, 1, nil)
        )
        let properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFSoftware: "NovelAI Diffusion V4.5 Curated",
                kCGImagePropertyTIFFImageDescription: "landscape, misty mountains",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifUserComment: commentJSON
            ],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let parsed = try NovelImageMetadataParser.parse(from: buffer as Data)
        #expect(parsed.source == .exif)
        #expect(parsed.model == .v45Curated)
        #expect(parsed.prompt == "landscape, misty mountains")
        #expect(parsed.negativePrompt == "watermark")
        #expect(parsed.resolution == .normalLandscape)
        #expect(parsed.sampler == .dpmpp2M)
        #expect(parsed.noiseSchedule == .exponential)
        #expect(parsed.seed == 777_888)
    }

    @Test("文本块被剥离时通过 Alpha 通道 stealth_pngcomp 隐写无损还原完整参数")
    func parsesStealthAlphaCompressedMetadata() throws {
        let innerComment: [String: Any] = [
            "prompt": "1girl, starry sky, crescent moon",
            "uc": "bad hands",
            "steps": 28,
            "width": 1024,
            "height": 1536,
            "scale": 5.0,
            "sampler": "k_euler",
            "noise_schedule": "native",
            "seed": 999_001,
            "ucPreset": -1,
            "qualityToggle": false,
            "v4_prompt": [
                "use_coords": false,
                "caption": [
                    "base_caption": "1girl, starry sky, crescent moon",
                    "char_captions": [
                        [
                            "char_caption": "witch hat, glowing lantern",
                            "centers": [["x": 0.5, "y": 0.5]],
                        ]
                    ],
                ],
            ],
        ]
        let outerPayload: [String: Any] = [
            "Software": "NovelAI",
            "Source": "NovelAI Diffusion V5",
            "Description": "1girl, starry sky, crescent moon",
            "Comment": try encodeJSON(innerComment),
        ]
        let outerJSON = try encodeJSON(outerPayload)
        let gzipped = try zlibCompress(Data(outerJSON.utf8), gzip: true)

        var stealthStream = Data("stealth_pngcomp".utf8)
        var bitLen = UInt32(gzipped.count * 8).bigEndian
        stealthStream.append(Data(bytes: &bitLen, count: 4))
        stealthStream.append(gzipped)

        // 构造足够容纳 stealthStream 所有比特的画布，按官方列优先（x 外层、y 内层）、MSB-first 写入 Alpha 最低位
        let width = 64
        let height = 64
        var alpha = [UInt8](repeating: 254, count: width * height)
        var bitIndex = 0
        for byte in stealthStream {
            for shift in stride(from: 7, through: 0, by: -1) {
                let bit = (byte >> shift) & 1
                let x = bitIndex / height
                let y = bitIndex % height
                alpha[y * width + x] = 254 | bit
                bitIndex += 1
            }
        }

        let pngWithoutTextChunks = try makePNG(width: width, height: height, alphaValues: alpha, extraChunks: [])
        let parsed = try NovelImageMetadataParser.parse(from: pngWithoutTextChunks)

        #expect(parsed.source == .stealthAlpha)
        #expect(parsed.software == "NovelAI")
        #expect(parsed.model == .v5Full)
        #expect(parsed.prompt == "1girl, starry sky, crescent moon")
        #expect(parsed.negativePrompt == "bad hands")
        #expect(parsed.resolution == .largePortrait)
        #expect(parsed.sampler == .euler)
        #expect(parsed.noiseSchedule == .native)
        #expect(parsed.seed == 999_001)
        #expect(parsed.autoCharacterPositions == true)
        #expect(parsed.characterPrompts.count == 1)
        #expect(parsed.characterPrompts[0].prompt == "witch hat, glowing lantern")
    }

    @Test("空数据、非法格式与无元数据普通图返回准确错误")
    func rejectsEmptyInvalidAndPlainImages() throws {
        #expect(throws: NovelImageMetadataError.emptyImageData) {
            _ = try NovelImageMetadataParser.parse(from: Data())
        }

        #expect(throws: NovelImageMetadataError.invalidImageFormat) {
            _ = try NovelImageMetadataParser.parse(from: Data("not an image".utf8))
        }

        let plainPNG = try makePNG(width: 8, height: 8, extraChunks: [])
        #expect(throws: NovelImageMetadataError.metadataNotFound) {
            _ = try NovelImageMetadataParser.parse(from: plainPNG)
        }
    }

    @Test("V5 原图缺省 ucPreset 与 qualityToggle 时按实际文本还原，不强加 Heavy 或质量词且正确识别 HumanFocus")
    func v5OmittedQualityAndUCPresetReflectActualPrompts() throws {
        // 无质量词、无预设前缀的 V5 原图
        let bareComment: [String: Any] = [
            "prompt": "1girl, twilight harbor",
            "uc": "watermark",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 112_233,
            "params_version": 4,
        ]
        let barePNG = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V5".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Comment\0\(try encodeJSON(bareComment))".utf8)),
            ]
        )
        let bareParsed = try NovelImageMetadataParser.parse(from: barePNG)
        #expect(bareParsed.model == .v5Full)
        #expect(bareParsed.qualityToggle == false)
        #expect(bareParsed.ucPreset == .none)
        #expect(bareParsed.prompt == "1girl, twilight harbor")
        #expect(bareParsed.negativePrompt == "watermark")

        // 缺省 ucPreset / qualityToggle 但实际包含质量词后缀与 HumanFocus 前缀（Heavy 超集）的 V5 原图
        let humanFocusPrefix = try #require(UndesiredContentPreset.humanFocus.promptPrefix(for: .v5Full))
        let qualityTags = try #require(UndesiredContentPreset.qualityTags(for: .v5Full))
        let fullComment: [String: Any] = [
            "prompt": "1girl, cathedral light, \(qualityTags)",
            "uc": "\(humanFocusPrefix), monochrome",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 445_566,
            "params_version": 4,
        ]
        let fullPNG = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V5".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Comment\0\(try encodeJSON(fullComment))".utf8)),
            ]
        )
        let fullParsed = try NovelImageMetadataParser.parse(from: fullPNG)
        #expect(fullParsed.model == .v5Full)
        #expect(fullParsed.qualityToggle == true)
        #expect(fullParsed.ucPreset == .humanFocus)
        #expect(fullParsed.prompt == "1girl, cathedral light")
        #expect(fullParsed.negativePrompt == "monochrome")
    }

    @Test("按列裁剪 Alpha 隐写解码支持极矮宽图（隐写头横跨多列）")
    func stealthAlphaWorksAcrossMultipleNarrowColumns() throws {
        let innerComment: [String: Any] = [
            "prompt": "1girl, coastal breeze",
            "uc": "blurry",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 665_544,
            "params_version": 4,
        ]
        let outerPayload: [String: Any] = [
            "Software": "NovelAI",
            "Source": "NovelAI Diffusion V5",
            "Comment": try encodeJSON(innerComment),
        ]
        let gzipped = try zlibCompress(Data(try encodeJSON(outerPayload).utf8), gzip: true)

        var stealthStream = Data("stealth_pngcomp".utf8)
        var bitLen = UInt32(gzipped.count * 8).bigEndian
        stealthStream.append(Data(bytes: &bitLen, count: 4))
        stealthStream.append(gzipped)

        // 高度仅 8px，19B 头部需跨 19 列，完整载荷横跨几十列，验证两阶段按列裁剪完全准确
        let height = 8
        let width = max(64, (stealthStream.count * 8 + height - 1) / height + 4)
        var alpha = [UInt8](repeating: 254, count: width * height)
        var bitIndex = 0
        for byte in stealthStream {
            for shift in stride(from: 7, through: 0, by: -1) {
                let bit = (byte >> shift) & 1
                let x = bitIndex / height
                let y = bitIndex % height
                alpha[y * width + x] = 254 | bit
                bitIndex += 1
            }
        }

        let widePNG = try makePNG(width: width, height: height, alphaValues: alpha, extraChunks: [])
        let parsed = try NovelImageMetadataParser.parse(from: widePNG)
        #expect(parsed.source == .stealthAlpha)
        #expect(parsed.model == .v5Full)
        #expect(parsed.prompt == "1girl, coastal breeze")
        #expect(parsed.negativePrompt == "blurry")
        #expect(parsed.qualityToggle == false)
        #expect(parsed.ucPreset == .none)
        #expect(parsed.seed == 665_544)
    }

    @Test("元数据解析兼容 V5 轻量质量词、tag_hint 提示字段与旧版含 nsfw 前缀历史图")
    func parsesV5LightQualityTagHintsAndLegacyNsfwPrefix() throws {
        // V5 官方图：轻量质量词 + tag_hint_qt=3 + tag_hint_uc_preset=4 + 无 nsfw 前缀
        let officialHuman = try #require(UndesiredContentPreset.humanFocus.promptPrefix(for: .v5Full))
        let lightTags = try #require(UndesiredContentPreset.qualityTags(for: .v5Full, preset: .light))
        let v5Comment: [String: Any] = [
            "prompt": "1girl, rainy station, \(lightTags)",
            "uc": "\(officialHuman), low contrast",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 55_667,
            "params_version": 4,
            "tag_hint_qt": 3,
            "tag_hint_uc_preset": 4,
        ]
        let v5PNG = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V5".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Comment\0\(try encodeJSON(v5Comment))".utf8)),
            ]
        )
        let parsedV5 = try NovelImageMetadataParser.parse(from: v5PNG)
        #expect(parsedV5.qualityTagPreset == .light)
        #expect(parsedV5.ucPreset == .humanFocus)
        #expect(parsedV5.prompt == "1girl, rainy station")
        #expect(parsedV5.negativePrompt == "low contrast")
        #expect(parsedV5.toImageGenerationParams().qualityTagPreset == .light)

        // 旧版 App 生成的带 `nsfw, ` 前缀 + V4.5 官方带 `location, ` 质量词的历史图
        let v45Heavy = try #require(UndesiredContentPreset.heavy.promptPrefix(for: .v45Full))
        let v45Quality = try #require(UndesiredContentPreset.qualityTags(for: .v45Full, preset: .standard))
        let legacyComment: [String: Any] = [
            "prompt": "1girl, meadow, \(v45Quality)",
            "uc": "nsfw, \(v45Heavy), bad hands",
            "steps": 28,
            "width": 832,
            "height": 1216,
            "scale": 5.0,
            "sampler": "k_euler_ancestral",
            "noise_schedule": "karras",
            "seed": 77_889,
            "ucPreset": 0,
            "qualityToggle": true,
        ]
        let legacyPNG = try makePNG(
            width: 4,
            height: 4,
            extraChunks: [
                makePNGChunk(type: "tEXt", payload: Data("Source\0NovelAI Diffusion V4.5".utf8)),
                makePNGChunk(type: "tEXt", payload: Data("Comment\0\(try encodeJSON(legacyComment))".utf8)),
            ]
        )
        let parsedLegacy = try NovelImageMetadataParser.parse(from: legacyPNG)
        #expect(parsedLegacy.prompt == "1girl, meadow")
        #expect(parsedLegacy.negativePrompt == "bad hands")
        #expect(parsedLegacy.ucPreset == .heavy)
        #expect(parsedLegacy.qualityTagPreset == .standard)
    }

    // MARK: - Test Fixtures Helpers

    private func encodeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try #require(String(data: data, encoding: .utf8))
    }

    private func makeRGBAImage(width: Int, height: Int, alphaValues: [UInt8]) throws -> CGImage {
        var rgba = [UInt8](repeating: 180, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4 + 3] = alphaValues[i]
        }
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private func makePNG(
        width: Int,
        height: Int,
        alphaValues: [UInt8]? = nil,
        extraChunks: [Data]
    ) throws -> Data {
        let alphas = alphaValues ?? [UInt8](repeating: 255, count: width * height)
        let cgImage = try makeRGBAImage(width: width, height: height, alphaValues: alphas)
        let buffer = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))

        var png = buffer as Data
        guard !extraChunks.isEmpty else { return png }
        let iend = png.suffix(12)
        png.removeLast(12)
        for chunk in extraChunks {
            png.append(chunk)
        }
        png.append(iend)
        return png
    }

    private func makePNGChunk(type: String, payload: Data) -> Data {
        var out = Data()
        var length = UInt32(payload.count).bigEndian
        out.append(Data(bytes: &length, count: 4))
        let typeBytes = Data(type.utf8)
        out.append(typeBytes)
        out.append(payload)
        var crc = pngCRC32(typeBytes + payload).bigEndian
        out.append(Data(bytes: &crc, count: 4))
        return out
    }

    private func pngCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            var c = (crc ^ UInt32(byte)) & 0xFF
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            crc = (crc >> 8) ^ c
        }
        return crc ^ 0xFFFF_FFFF
    }

    private func zlibCompress(_ input: Data, gzip: Bool) throws -> Data {
        var stream = z_stream()
        let windowBits: Int32 = gzip ? (15 + 16) : 15
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            windowBits,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        #expect(initStatus == Z_OK)
        defer { deflateEnd(&stream) }

        var output = [UInt8](repeating: 0, count: max(128, input.count * 2 + 64))
        let produced: Int = input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                guard let inBase = inBuf.bindMemory(to: Bytef.self).baseAddress,
                    let outBase = outBuf.bindMemory(to: Bytef.self).baseAddress
                else {
                    return 0
                }
                stream.next_in = UnsafeMutablePointer(mutating: inBase)
                stream.avail_in = uInt(inBuf.count)
                stream.next_out = outBase
                stream.avail_out = uInt(outBuf.count)
                let res = deflate(&stream, Z_FINISH)
                #expect(res == Z_STREAM_END)
                return outBuf.count - Int(stream.avail_out)
            }
        }
        return Data(output.prefix(produced))
    }
}
