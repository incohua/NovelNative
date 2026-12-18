import CoreGraphics
import Foundation
import ImageIO
import zlib

/// NovelAI 原图多通道元数据解析器：按顺序依次尝试 PNG 文本块、WebP/TIFF EXIF 以及 Alpha 通道隐写（`stealth_pngcomp` / `stealth_pnginfo`）。
public enum NovelImageMetadataParser {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let stealthCompressedMagic = Data("stealth_pngcomp".utf8)
    private static let stealthRawMagic = Data("stealth_pnginfo".utf8)
    private static let maxStealthPayloadBytes = 2_097_152
    private static let maxDecompressedBytes = 4_194_304
    private static let maxTotalPNGTextBytes = 8_388_608
    private static let maxPNGTextChunkCount = 64
    private static let maxStealthPixelCount = 25_000_000
    private static let maxImportedCharacterCount = NovelImageModel.v5Full.maxCharacterCount
    private static let allowedPNGTextKeys: Set<String> = [
        "Comment",
        "Title",
        "Description",
        "Software",
        "Source",
    ]

    private struct RawMetadataFields {
        var source: NovelImageMetadataSource
        var title: String?
        var description: String?
        var software: String?
        var sourceTag: String?
        var commentText: String?
        var commentObject: [String: Any]?
        var imageWidth: Int?
        var imageHeight: Int?
    }

    private struct PNGTextExtraction {
        var textFields: [String: String] = [:]
        var width: Int?
        var height: Int?
        var hasAlphaColorType = false
    }

    /// 从原图原始字节中解析 NovelAI 生成参数；若所有通道均无有效元数据则抛出 `.metadataNotFound`。
    public static func parse(from data: Data) throws(NovelImageMetadataError) -> NovelImageMetadata {
        guard !data.isEmpty else {
            throw .emptyImageData
        }

        var detectedWidth: Int?
        var detectedHeight: Int?
        var hasRecognizedImage = false
        var pngHasAlpha = false

        // 通道 1：PNG 文本块（零像素解码，毫秒级）
        if isPNG(data) {
            hasRecognizedImage = true
            let pngResult = extractPNGTextChunks(from: data)
            detectedWidth = pngResult.width
            detectedHeight = pngResult.height
            pngHasAlpha = pngResult.hasAlphaColorType

            if let comment = pngResult.textFields["Comment"], !comment.isEmpty {
                let raw = RawMetadataFields(
                    source: .pngTextChunk,
                    title: pngResult.textFields["Title"],
                    description: pngResult.textFields["Description"],
                    software: pngResult.textFields["Software"],
                    sourceTag: pngResult.textFields["Source"],
                    commentText: comment,
                    commentObject: nil,
                    imageWidth: detectedWidth,
                    imageHeight: detectedHeight
                )
                return try buildMetadata(from: raw)
            }
        }

        // 通道 2：WebP / TIFF / JPEG EXIF（通过系统 ImageIO 原生解析）
        let imageSource = CGImageSourceCreateWithData(data as CFData, nil)
        var imageHasAlpha = pngHasAlpha
        if let imageSource,
            let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
        {
            hasRecognizedImage = true
            if let pw = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, pw > 0 {
                detectedWidth = detectedWidth ?? pw
            }
            if let ph = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, ph > 0 {
                detectedHeight = detectedHeight ?? ph
            }
            if let alphaFlag = (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue {
                imageHasAlpha = imageHasAlpha || alphaFlag
            }

            if let exifRaw = extractExifFields(
                from: properties,
                width: detectedWidth,
                height: detectedHeight
            ) {
                return try buildMetadata(from: exifRaw)
            }
        }

        guard hasRecognizedImage else {
            throw .invalidImageFormat
        }

        // 通道 3：Alpha 通道隐写（stealth_pngcomp / stealth_pnginfo，兼容被社交平台剥离文本块的 PNG 与无损 WebP）
        if imageHasAlpha,
            let imageSource,
            let stealthRaw = try extractStealthAlphaFields(
                from: imageSource,
                width: detectedWidth,
                height: detectedHeight
            )
        {
            return try buildMetadata(from: stealthRaw)
        }

        throw .metadataNotFound
    }

    // MARK: - PNG 文本块扫描

    private static func isPNG(_ data: Data) -> Bool {
        guard data.count >= pngSignature.count else { return false }
        return data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    private typealias ByteSlice = Slice<UnsafeBufferPointer<UInt8>>

    private static func extractPNGTextChunks(from data: Data) -> PNGTextExtraction {
        var result = PNGTextExtraction()
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var offset = pngSignature.count
            var processedTextChunks = 0
            var remainingTextBudget = maxTotalPNGTextBytes

            while offset + 12 <= bytes.count {
                let chunkLength = Int(readBigEndianUInt32(bytes, at: offset))
                let typeStart = offset + 4
                let dataStart = offset + 8
                guard chunkLength >= 0, dataStart <= bytes.count, chunkLength <= bytes.count - dataStart - 4 else {
                    break
                }
                let typeBytes = bytes[typeStart..<(typeStart + 4)]
                let chunkType = String(decoding: typeBytes, as: UTF8.self)
                let payloadRange = dataStart..<(dataStart + chunkLength)

                switch chunkType {
                case "IHDR":
                    if chunkLength >= 10 {
                        result.width = Int(readBigEndianUInt32(bytes, at: dataStart))
                        result.height = Int(readBigEndianUInt32(bytes, at: dataStart + 4))
                        let colorType = bytes[dataStart + 9]
                        result.hasAlphaColorType = colorType == 4 || colorType == 6
                    }
                case "tEXt":
                    if processedTextChunks < maxPNGTextChunkCount, remainingTextBudget > 0 {
                        processedTextChunks += 1
                        let limit = min(maxDecompressedBytes, remainingTextBudget)
                        if let (key, value, byteCost) = decodePNGtEXt(bytes[payloadRange], maxBytes: limit) {
                            result.textFields[key] = value
                            remainingTextBudget -= byteCost
                        }
                    }
                case "zTXt":
                    if processedTextChunks < maxPNGTextChunkCount, remainingTextBudget > 0 {
                        processedTextChunks += 1
                        let limit = min(maxDecompressedBytes, remainingTextBudget)
                        if let (key, value, byteCost) = decodePNGzTXt(bytes[payloadRange], maxBytes: limit) {
                            result.textFields[key] = value
                            remainingTextBudget -= byteCost
                        }
                    }
                case "iTXt":
                    if processedTextChunks < maxPNGTextChunkCount, remainingTextBudget > 0 {
                        processedTextChunks += 1
                        let limit = min(maxDecompressedBytes, remainingTextBudget)
                        if let (key, value, byteCost) = decodePNGiTXt(bytes[payloadRange], maxBytes: limit) {
                            result.textFields[key] = value
                            remainingTextBudget -= byteCost
                        }
                    }
                case "IEND":
                    return
                default:
                    break
                }

                offset = dataStart + chunkLength + 4
            }
        }

        return result
    }

    private static func decodePNGtEXt(_ slice: ByteSlice, maxBytes: Int) -> (String, String, Int)? {
        guard let nulIndex = slice.firstIndex(of: 0) else { return nil }
        let keyBytes = slice[slice.startIndex..<nulIndex]
        guard let key = decodeLatin1OrUTF8(keyBytes), allowedPNGTextKeys.contains(key) else {
            return nil
        }
        let valueStart = slice.index(after: nulIndex)
        let valueBytes = slice[valueStart..<slice.endIndex]
        guard valueBytes.count <= maxBytes else { return nil }
        let value = decodeUTF8OrLatin1(valueBytes)
        return (key, value, valueBytes.count)
    }

    private static func decodePNGzTXt(_ slice: ByteSlice, maxBytes: Int) -> (String, String, Int)? {
        guard let nulIndex = slice.firstIndex(of: 0) else { return nil }
        let keyBytes = slice[slice.startIndex..<nulIndex]
        guard let key = decodeLatin1OrUTF8(keyBytes), allowedPNGTextKeys.contains(key) else {
            return nil
        }
        let methodIndex = slice.index(after: nulIndex)
        guard methodIndex < slice.endIndex, slice[methodIndex] == 0 else { return nil }
        let compressedStart = slice.index(after: methodIndex)
        guard compressedStart < slice.endIndex else { return nil }
        guard let inflated = inflateZlibOrGzip(Data(slice[compressedStart..<slice.endIndex]), maxOutputBytes: maxBytes)
        else {
            return nil
        }
        let value = decodeUTF8OrLatin1(inflated)
        return (key, value, inflated.count)
    }

    private static func decodePNGiTXt(_ slice: ByteSlice, maxBytes: Int) -> (String, String, Int)? {
        guard let keyNul = slice.firstIndex(of: 0) else { return nil }
        let keyBytes = slice[slice.startIndex..<keyNul]
        guard let key = decodeLatin1OrUTF8(keyBytes), allowedPNGTextKeys.contains(key) else {
            return nil
        }

        let compFlagIndex = slice.index(after: keyNul)
        guard compFlagIndex < slice.endIndex else { return nil }
        let compFlag = slice[compFlagIndex]

        let compMethodIndex = slice.index(after: compFlagIndex)
        guard compMethodIndex < slice.endIndex else { return nil }

        let langStart = slice.index(after: compMethodIndex)
        guard langStart < slice.endIndex,
            let langNul = slice[langStart..<slice.endIndex].firstIndex(of: 0)
        else {
            return nil
        }

        let transStart = slice.index(after: langNul)
        guard transStart < slice.endIndex,
            let transNul = slice[transStart..<slice.endIndex].firstIndex(of: 0)
        else {
            return nil
        }

        let textStart = slice.index(after: transNul)
        let textBytes = slice[textStart..<slice.endIndex]
        if compFlag == 1 {
            guard let inflated = inflateZlibOrGzip(Data(textBytes), maxOutputBytes: maxBytes) else { return nil }
            return (key, decodeUTF8OrLatin1(inflated), inflated.count)
        }
        guard textBytes.count <= maxBytes else { return nil }
        return (key, decodeUTF8OrLatin1(textBytes), textBytes.count)
    }

    // MARK: - WebP / TIFF / JPEG EXIF

    private static func extractExifFields(
        from properties: [CFString: Any],
        width: Int?,
        height: Int?
    ) -> RawMetadataFields? {
        let exifDict = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiffDict = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        var commentText: String?
        if let rawUserComment = exifDict?[kCGImagePropertyExifUserComment] {
            if let str = rawUserComment as? String {
                commentText = stripExifEncodingPrefix(str)
            } else if let rawData = rawUserComment as? Data {
                commentText = decodeExifUserCommentData(rawData)
            }
        }

        let description = tiffDict?[kCGImagePropertyTIFFImageDescription] as? String
        // 对齐官方 NovelAI/novelai-image-metadata：WebP EXIF 将 Model Source 写入 TIFF.Software
        let softwareOrSource = tiffDict?[kCGImagePropertyTIFFSoftware] as? String
        let title = tiffDict?[kCGImagePropertyTIFFDocumentName] as? String

        guard let commentText, !commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        // 仅当 UserComment 确实为 JSON 对象时按 NovelAI EXIF 采纳，避免误判普通相机 EXIF 备注
        guard commentText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") else {
            return nil
        }

        return RawMetadataFields(
            source: .exif,
            title: title,
            description: description,
            software: softwareOrSource,
            sourceTag: softwareOrSource,
            commentText: commentText,
            commentObject: nil,
            imageWidth: width,
            imageHeight: height
        )
    }

    private static func decodeExifUserCommentData(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let asciiPrefix = Data([0x41, 0x53, 0x43, 0x49, 0x49, 0x00, 0x00, 0x00])
        if data.count >= 8 && data.prefix(8) == asciiPrefix {
            let body = data.dropFirst(8).prefix(while: { $0 != 0 })
            return String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1)
        }
        let trimmed = data.prefix(while: { $0 != 0 })
        return String(data: trimmed, encoding: .utf8)
    }

    private static func stripExifEncodingPrefix(_ text: String) -> String {
        if text.hasPrefix("ASCII\0\0\0") {
            return String(text.dropFirst(8)).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    // MARK: - Alpha 通道隐写（stealth_pngcomp / stealth_pnginfo）

    private static func extractStealthAlphaFields(
        from imageSource: CGImageSource,
        width: Int?,
        height: Int?
    ) throws(NovelImageMetadataError) -> RawMetadataFields? {
        guard let width, let height, width > 0, height > 0 else {
            return nil
        }
        let (product, overflow) = width.multipliedReportingOverflow(by: height)
        if overflow || product > maxStealthPixelCount {
            return nil
        }
        let decodeResult:
            Result<(payload: Data, isCompressed: Bool, width: Int, height: Int)?, NovelImageMetadataError> =
                autoreleasepool {
                    let decodeOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                    guard let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, decodeOptions as CFDictionary)
                    else {
                        return .success(nil)
                    }
                    let pixelWidth = cgImage.width
                    let pixelHeight = cgImage.height
                    let (pixelCount, overflow) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
                    guard pixelWidth > 0, pixelHeight > 0, !overflow,
                        pixelCount <= maxStealthPixelCount,
                        pixelCount >= 19 * 8
                    else {
                        return .success(nil)
                    }

                    // 两阶段最小列裁剪：先仅绘制包含 19B 头（magic + length）的最左列，普通图可毫秒级退出并避免整图 RGBA 尖峰
                    let headerBits = 19 * 8
                    let headerColumns = min(pixelWidth, max(1, (headerBits + pixelHeight - 1) / pixelHeight))
                    guard let headerAlpha = renderAlphaStrip(from: cgImage, columns: headerColumns, height: pixelHeight)
                    else {
                        return .success(nil)
                    }

                    var headerReader = ColumnMajorLSBReader(
                        alpha: headerAlpha,
                        width: headerColumns,
                        height: pixelHeight
                    )
                    guard let magicBytes = headerReader.readBytes(count: stealthCompressedMagic.count) else {
                        return .success(nil)
                    }

                    let isCompressed: Bool
                    if magicBytes == stealthCompressedMagic {
                        isCompressed = true
                    } else if magicBytes == stealthRawMagic {
                        isCompressed = false
                    } else {
                        return .success(nil)
                    }

                    guard let lengthBytes = headerReader.readBytes(count: 4) else {
                        return .failure(.malformedMetadata)
                    }
                    let bitLength = readBigEndianUInt32([UInt8](lengthBytes), at: 0)
                    guard bitLength > 0, bitLength % 8 == 0 else {
                        return .failure(.malformedMetadata)
                    }
                    let byteLength = Int(bitLength / 8)
                    let (totalBits, bitsOverflow) = headerBits.addingReportingOverflow(byteLength * 8)
                    guard byteLength <= maxStealthPayloadBytes, !bitsOverflow, totalBits <= pixelCount else {
                        return .failure(.malformedMetadata)
                    }

                    let requiredColumns = min(pixelWidth, max(1, (totalBits + pixelHeight - 1) / pixelHeight))
                    let payloadBytes: Data?
                    if requiredColumns <= headerColumns {
                        payloadBytes = headerReader.readBytes(count: byteLength)
                    } else if let fullAlpha = renderAlphaStrip(
                        from: cgImage,
                        columns: requiredColumns,
                        height: pixelHeight
                    ) {
                        var payloadReader = ColumnMajorLSBReader(
                            alpha: fullAlpha,
                            width: requiredColumns,
                            height: pixelHeight,
                            bitCursor: headerBits
                        )
                        payloadBytes = payloadReader.readBytes(count: byteLength)
                    } else {
                        return .success(nil)
                    }

                    guard let payloadBytes else {
                        return .failure(.malformedMetadata)
                    }
                    return .success((payloadBytes, isCompressed, pixelWidth, pixelHeight))
                }

        let extracted: (payload: Data, isCompressed: Bool, width: Int, height: Int)
        switch decodeResult {
        case .success(let value):
            guard let value else { return nil }
            extracted = value
        case .failure(let error):
            throw error
        }

        let jsonData: Data
        if extracted.isCompressed {
            guard let inflated = inflateZlibOrGzip(extracted.payload) else {
                throw .malformedMetadata
            }
            jsonData = inflated
        } else {
            jsonData = extracted.payload
        }

        guard let outerObject = parseJSONDictionary(from: jsonData) else {
            throw .malformedMetadata
        }

        let commentText = outerObject["Comment"] as? String
        let commentDict = outerObject["Comment"] as? [String: Any]
        guard commentText != nil || commentDict != nil else {
            throw .malformedMetadata
        }

        return RawMetadataFields(
            source: .stealthAlpha,
            title: outerObject["Title"] as? String,
            description: outerObject["Description"] as? String,
            software: outerObject["Software"] as? String,
            sourceTag: outerObject["Source"] as? String,
            commentText: commentText,
            commentObject: commentDict,
            imageWidth: extracted.width,
            imageHeight: extracted.height
        )
    }

    private static func renderAlphaStrip(from cgImage: CGImage, columns: Int, height: Int) -> [UInt8]? {
        guard columns > 0, height > 0 else { return nil }
        let targetImage: CGImage
        if columns < cgImage.width {
            guard let cropped = cgImage.cropping(to: CGRect(x: 0, y: 0, width: columns, height: height)) else {
                return nil
            }
            targetImage = cropped
        } else {
            targetImage = cgImage
        }

        var alphaBuffer = [UInt8](repeating: 0, count: columns * height)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
        guard
            let context = CGContext(
                data: &alphaBuffer,
                width: columns,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: columns,
                space: nil,
                bitmapInfo: bitmapInfo
            )
        else {
            return nil
        }
        context.draw(targetImage, in: CGRect(x: 0, y: 0, width: columns, height: height))
        return alphaBuffer
    }

    private struct ColumnMajorLSBReader {
        let alpha: [UInt8]
        let width: Int
        let height: Int
        var bitCursor = 0

        mutating func readBytes(count: Int) -> Data? {
            let totalPixels = width * height
            guard count >= 0, bitCursor + count * 8 <= totalPixels else {
                return nil
            }
            var out = [UInt8]()
            out.reserveCapacity(count)
            for _ in 0..<count {
                var byte: UInt8 = 0
                for bitOffset in 0..<8 {
                    let linear = bitCursor
                    bitCursor += 1
                    let x = linear / height
                    let y = linear % height
                    let bit = alpha[y * width + x] & 1
                    byte |= bit << (7 - bitOffset)
                }
                out.append(byte)
            }
            return Data(out)
        }
    }

    // MARK: - NovelAI JSON 参数还原与去重

    private static func buildMetadata(from raw: RawMetadataFields) throws(NovelImageMetadataError) -> NovelImageMetadata
    {
        var commentDict: [String: Any]
        if let object = raw.commentObject {
            commentDict = object
        } else if let text = raw.commentText,
            let textData = text.data(using: .utf8),
            let parsed = parseJSONDictionary(from: textData)
        {
            commentDict = parsed
        } else {
            throw .malformedMetadata
        }

        // 兼容双重嵌套的 Comment 字段（见官方 nai_sig.py）
        if let nestedText = commentDict["Comment"] as? String,
            let nestedData = nestedText.data(using: .utf8),
            let nestedDict = parseJSONDictionary(from: nestedData)
        {
            commentDict = nestedDict
        } else if let nestedDict = commentDict["Comment"] as? [String: Any] {
            commentDict = nestedDict
        }

        let model = resolveModel(commentDict: commentDict, sourceTag: raw.sourceTag)
        let explicitQualityToggle = commentDict["qualityToggle"] as? Bool
        let tagHintQT = ((commentDict["tag_hint_qt"] as? NSNumber)?.intValue)
            .flatMap(QualityTagPreset.init(wireTagHint:))
        let tagHintUC = ((commentDict["tag_hint_uc_preset"] as? NSNumber)?.intValue)
            .flatMap(UndesiredContentPreset.init(tagHintUCPreset:))
        let tagHintTransparentBG = (commentDict["tag_hint_transparent_background"] as? Bool) ?? false

        let v4Prompt = commentDict["v4_prompt"] as? [String: Any]
        let v4Negative = commentDict["v4_negative_prompt"] as? [String: Any]
        let v4PosCaption = v4Prompt?["caption"] as? [String: Any]
        let v4NegCaption = v4Negative?["caption"] as? [String: Any]

        let rawPositive =
            (v4PosCaption?["base_caption"] as? String)
            ?? (commentDict["prompt"] as? String)
            ?? raw.description
            ?? ""
        let rawNegative =
            (v4NegCaption?["base_caption"] as? String)
            ?? (commentDict["uc"] as? String)
            ?? (commentDict["negative_prompt"] as? String)
            ?? ""

        let shouldStripQualityTags: Bool = {
            if let tagHintQT {
                return tagHintQT.isEnabled
            }
            return explicitQualityToggle ?? true
        }()

        let (strippedPositive, datasetMode, detectedQualityPreset) = normalizePositivePrompt(
            rawPositive,
            model: model,
            shouldStripQualityTags: shouldStripQualityTags,
            shouldStripTransparentBackground: tagHintTransparentBG
        )
        let resolvedQualityTagPreset: QualityTagPreset = {
            if let tagHintQT {
                return tagHintQT.resolved(for: model)
            }
            if explicitQualityToggle == false {
                return .off
            }
            if let detectedQualityPreset {
                return detectedQualityPreset
            }
            return explicitQualityToggle == true ? .standard : .off
        }()

        let rawUCIndex = (commentDict["ucPreset"] as? NSNumber)?.intValue
        let (strippedNegative, resolvedUCPreset) = normalizeNegativePrompt(
            rawNegative,
            model: model,
            rawUCIndex: rawUCIndex,
            tagHintUC: tagHintUC
        )

        let characterPrompts = extractCharacterPrompts(
            v4PositiveCaption: v4PosCaption,
            v4NegativeCaption: v4NegCaption
        )
        let useCoords = v4Prompt?["use_coords"] as? Bool
        let autoCharacterPositions = !characterPrompts.isEmpty && (useCoords == false)

        let resolvedWidth = (commentDict["width"] as? NSNumber)?.intValue ?? raw.imageWidth
        let resolvedHeight = (commentDict["height"] as? NSNumber)?.intValue ?? raw.imageHeight
        let resolution = resolveResolutionPreset(width: resolvedWidth, height: resolvedHeight)

        let steps = max(1, (commentDict["steps"] as? NSNumber)?.intValue ?? 28)
        let scale = (commentDict["scale"] as? NSNumber)?.doubleValue ?? 5.0
        let cfgRescale = (commentDict["cfg_rescale"] as? NSNumber)?.doubleValue ?? 0.0
        let sampler = (commentDict["sampler"] as? String).flatMap(ImageSampler.init(rawValue:)) ?? .eulerAncestral
        let noiseSchedule =
            (commentDict["noise_schedule"] as? String).flatMap(NoiseSchedule.init(rawValue:)) ?? .karras
        let seed = parseSeed(commentDict["seed"])
        let smea = (commentDict["sm"] as? Bool) ?? false
        let smeaDyn = (commentDict["sm_dyn"] as? Bool) ?? false
        let dynamicThresholding = (commentDict["dynamic_thresholding"] as? Bool) ?? false
        let skipCfgAboveSigma = (commentDict["skip_cfg_above_sigma"] as? NSNumber)?.doubleValue
        let vibeReferences = extractVibeReferences(from: commentDict)
        let normalizeVibeStrength = (commentDict["normalize_reference_strength_multiple"] as? Bool) ?? false

        return NovelImageMetadata(
            source: raw.source,
            software: raw.software,
            sourceModelTag: raw.sourceTag,
            width: resolvedWidth,
            height: resolvedHeight,
            model: model,
            datasetMode: datasetMode,
            transparentBackground: tagHintTransparentBG,
            prompt: strippedPositive,
            negativePrompt: strippedNegative,
            qualityTagPreset: resolvedQualityTagPreset,
            ucPreset: resolvedUCPreset,
            resolution: resolution,
            steps: steps,
            scale: scale,
            cfgRescale: cfgRescale,
            sampler: sampler,
            noiseSchedule: noiseSchedule,
            seed: seed,
            smea: smea,
            smeaDyn: smeaDyn,
            dynamicThresholding: dynamicThresholding,
            skipCfgAboveSigma: skipCfgAboveSigma,
            characterPrompts: characterPrompts,
            autoCharacterPositions: autoCharacterPositions,
            vibeReferences: vibeReferences,
            normalizeVibeStrength: normalizeVibeStrength
        )
    }

    private static func resolveModel(commentDict: [String: Any], sourceTag: String?) -> NovelImageModel {
        if let rawModel = commentDict["model"] as? String, !rawModel.isEmpty {
            return normalizeBaseModel(NovelImageModel(rawIdentifier: rawModel))
        }
        if let sourceTag {
            let lower = sourceTag.lowercased()
            if lower.contains("v5") || lower.contains("diffusion-5") {
                if lower.contains("curated") {
                    return .v5Curated
                }
                if lower.contains("medium") {
                    return .v5FullMedium
                }
                return .v5Full
            }
            if lower.contains("4.5") || lower.contains("4-5") {
                if lower.contains("curated") {
                    return .v45Curated
                }
                return .v45Full
            }
        }
        if let paramsVersion = (commentDict["params_version"] as? NSNumber)?.intValue, paramsVersion >= 4 {
            return .v5Full
        }
        return .v45Full
    }

    private static func normalizeBaseModel(_ model: NovelImageModel) -> NovelImageModel {
        switch model {
        case .v5FullInpainting: return .v5Full
        case .v5FullMediumInpainting: return .v5FullMedium
        case .v45FullInpainting: return .v45Full
        case .v45CuratedInpainting: return .v45Curated
        default: return model
        }
    }

    private static func normalizePositivePrompt(
        _ raw: String,
        model: NovelImageModel,
        shouldStripQualityTags: Bool,
        shouldStripTransparentBackground: Bool
    ) -> (prompt: String, datasetMode: PromptDatasetMode, detectedQualityPreset: QualityTagPreset?) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var datasetMode: PromptDatasetMode = .standard
        var detectedQualityPreset: QualityTagPreset?

        let furryPrefix = "fur dataset,"
        let backgroundPrefix = "background dataset,"
        let lower = text.lowercased()
        if lower.hasPrefix(furryPrefix) {
            datasetMode = .furry
            text = String(text.dropFirst(furryPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if lower.hasPrefix(backgroundPrefix) {
            datasetMode = .background
            text = String(text.dropFirst(backgroundPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 若末尾包含显式 `Text:` 块，先暂存，再从 `Text:` 之前的正文剥离自动质量词与透明背景标签，最后还原 `Text:`。
        let (bodyWithoutText, explicitTextBlock) = V5TextRenderingPreprocessor.splitExplicitTextRendering(in: text)
        var body = bodyWithoutText

        if shouldStripQualityTags {
            for candidate in UndesiredContentPreset.knownQualityTagCandidates(for: model) {
                let suffixWithComma = ", \(candidate.tags)"
                if body.hasSuffix(suffixWithComma) {
                    body = String(body.dropLast(suffixWithComma.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    detectedQualityPreset = candidate.preset
                    break
                } else if body == candidate.tags {
                    body = ""
                    detectedQualityPreset = candidate.preset
                    break
                }
            }
        }

        if shouldStripTransparentBackground {
            let transparentTag = "transparent background"
            let lowerBody = body.lowercased()
            let suffixWithComma = ", \(transparentTag)"
            if lowerBody.hasSuffix(suffixWithComma) {
                body = String(body.dropLast(suffixWithComma.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if lowerBody == transparentTag {
                body = ""
            }
        }

        let restored =
            if let explicitTextBlock {
                V5TextRenderingPreprocessor.appendingTextBlock(explicitTextBlock, to: body)
            } else {
                body
            }

        return (restored, datasetMode, detectedQualityPreset)
    }

    private static func normalizeNegativePrompt(
        _ raw: String,
        model: NovelImageModel,
        rawUCIndex: Int?,
        tagHintUC: UndesiredContentPreset?
    ) -> (negativePrompt: String, preset: UndesiredContentPreset) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let mappedPreset = tagHintUC ?? resolveUCPreset(rawIndex: rawUCIndex, model: model)

        let sortedNonNonePresets = UndesiredContentPreset.allCases
            .filter { $0 != .none }
            .sorted { lhs, rhs in
                (lhs.promptPrefix(for: model)?.count ?? 0) > (rhs.promptPrefix(for: model)?.count ?? 0)
            }

        var candidates: [UndesiredContentPreset] = []
        if mappedPreset != .none {
            candidates.append(mappedPreset)
        }
        for preset in sortedNonNonePresets where preset != mappedPreset {
            candidates.append(preset)
        }

        for candidate in candidates {
            for prefix in candidate.metadataPrefixCandidates(for: model) {
                let prefixWithComma = "\(prefix), "
                if text.hasPrefix(prefixWithComma) {
                    text = String(text.dropFirst(prefixWithComma.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (text, candidate)
                }
                if text.hasPrefix(prefix) {
                    let remainder = String(text.dropFirst(prefix.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: ", \t\n\r"))
                    return (remainder, candidate)
                }
            }
        }

        return (text, mappedPreset)
    }

    private static func resolveUCPreset(rawIndex: Int?, model: NovelImageModel) -> UndesiredContentPreset {
        guard let rawIndex else { return .none }
        if rawIndex < 0 {
            return .none
        }
        if UndesiredContentPreset.none.wirePresetIndex(for: model) == rawIndex {
            return .none
        }
        for preset in UndesiredContentPreset.allCases where preset != .none {
            if preset.wirePresetIndex(for: model) == rawIndex {
                return preset
            }
        }
        switch rawIndex {
        case 0: return .heavy
        case 1: return .light
        case 2: return .furryFocus
        case 3: return .humanFocus
        default: return .none
        }
    }

    private static func extractCharacterPrompts(
        v4PositiveCaption: [String: Any]?,
        v4NegativeCaption: [String: Any]?
    ) -> [CharacterPrompt] {
        let posEntries = (v4PositiveCaption?["char_captions"] as? [[String: Any]]) ?? []
        let negEntries = (v4NegativeCaption?["char_captions"] as? [[String: Any]]) ?? []
        let count = min(max(posEntries.count, negEntries.count), maxImportedCharacterCount)
        guard count > 0 else { return [] }

        var prompts: [CharacterPrompt] = []
        prompts.reserveCapacity(count)

        for idx in 0..<count {
            let posEntry = idx < posEntries.count ? posEntries[idx] : nil
            let negEntry = idx < negEntries.count ? negEntries[idx] : nil
            let posText = (posEntry?["char_caption"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let negText = (negEntry?["char_caption"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !posText.isEmpty || !negText.isEmpty else { continue }

            let centers = (posEntry?["centers"] as? [[String: Any]]) ?? (negEntry?["centers"] as? [[String: Any]]) ?? []
            let center: PromptCoordinates
            if let first = centers.first,
                let x = (first["x"] as? NSNumber)?.doubleValue,
                let y = (first["y"] as? NSNumber)?.doubleValue
            {
                center = PromptCoordinates(x: x, y: y)
            } else {
                center = .center
            }

            prompts.append(
                CharacterPrompt(
                    prompt: posText,
                    negativePrompt: negText,
                    center: center,
                    isEnabled: true
                )
            )
        }
        return prompts
    }

    private static func extractVibeReferences(from commentDict: [String: Any]) -> [VibeReference] {
        guard let encodedStrings = commentDict["reference_image_multiple"] as? [String],
            !encodedStrings.isEmpty
        else {
            return []
        }
        let strengthNumbers = (commentDict["reference_strength_multiple"] as? [NSNumber]) ?? []
        let extractNumbers = (commentDict["reference_information_extracted_multiple"] as? [NSNumber]) ?? []

        var references: [VibeReference] = []
        references.reserveCapacity(min(encodedStrings.count, VibeReference.maxCount))

        for (index, rawEncoded) in encodedStrings.prefix(VibeReference.maxCount).enumerated() {
            let trimmed = rawEncoded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                let decoded = Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters]),
                !decoded.isEmpty
            else {
                continue
            }
            let strength = index < strengthNumbers.count ? strengthNumbers[index].doubleValue : 0.6
            let extracted = index < extractNumbers.count ? extractNumbers[index].doubleValue : 1.0
            references.append(
                VibeReference(
                    encodedData: decoded,
                    strength: strength,
                    informationExtracted: extracted
                )
            )
        }
        return references
    }

    private static func resolveResolutionPreset(width: Int?, height: Int?) -> ResolutionPreset {
        guard let width, let height, width > 0, height > 0 else {
            return .normalPortrait
        }
        for preset in ResolutionPreset.standardPresets {
            let dims = preset.dimensions
            if dims.width == width && dims.height == height {
                return preset
            }
        }
        return .custom(width: width, height: height)
    }

    private static func parseSeed(_ value: Any?) -> UInt32? {
        if let number = value as? NSNumber {
            let raw = number.int64Value
            if raw >= 0 && raw <= Int64(UInt32.max) {
                return UInt32(raw)
            }
        }
        if let text = value as? String, let parsed = UInt32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return parsed
        }
        return nil
    }

    // MARK: - 底层字节与压缩工具

    private static func readBigEndianUInt32(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readBigEndianUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func decodeLatin1OrUTF8<S: Sequence>(_ bytes: S) -> String? where S.Element == UInt8 {
        let data = Data(bytes)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func decodeUTF8OrLatin1<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let data = Data(bytes)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func parseJSONDictionary(from data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
            let dict = object as? [String: Any]
        else {
            return nil
        }
        return dict
    }

    /// 使用系统 `zlib`（`windowBits = 15 + 32`）自动识别并解压 RFC 1950 ZLIB 与 RFC 1952 GZIP 数据。
    private static func inflateZlibOrGzip(
        _ compressed: Data,
        maxOutputBytes: Int = maxDecompressedBytes
    ) -> Data? {
        guard !compressed.isEmpty, maxOutputBytes > 0 else { return nil }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        return compressed.withUnsafeBytes { rawBuffer -> Data? in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return nil
            }
            stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
            stream.avail_in = uInt(rawBuffer.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outBuffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        return nil
                    }
                    output.append(chunk, count: produced)
                }
                if status == Z_STREAM_END {
                    return output
                }
                if status != Z_OK {
                    return nil
                }
                if produced == 0 && stream.avail_in == 0 {
                    return nil
                }
            }
        }
    }
}
