import Foundation

/// 内置按需下载 Core ML 超分与去噪模型清单（所有校验和与字节数均对应 `upscaler-models-v1` 预转换产物）。
public enum LocalUpscalerModelCatalog {
    public static let releaseBaseURLString =
        "https://github.com/incohua/NovelNative/releases/download/upscaler-models-v1"

    // swift-format-ignore: NeverForceUnwrap
    public static let allSpecs: [LocalUpscalerModelSpec] = [
        LocalUpscalerModelSpec(
            id: .hfa2kSpan2x,
            archiveFileName: "2x-HFA2k-SPAN_256.mlpackage.zip",
            packageDirectoryName: "2x-HFA2k-SPAN_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/2x-HFA2k-SPAN_256.mlpackage.zip")!,
            nativeScale: 2,
            tileSize: 256,
            contextPad: 16,
            computeUnits: .all,
            archiveSizeBytes: 774_216,
            sha256: "732dc5b25c665e599cd751bf990dc9c15567929989e48708bf0ccb319451f054",
            author: "Philip Hofmann (Phhofm)",
            licenseName: "CC-BY-4.0",
            sourceURL: URL(string: "https://github.com/Phhofm/models/releases/tag/2xHFA2kSPAN")!
        ),
        LocalUpscalerModelSpec(
            id: .nomosUniSpan4x,
            archiveFileName: "4x-NomosUni-SPAN_256.mlpackage.zip",
            packageDirectoryName: "4x-NomosUni-SPAN_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/4x-NomosUni-SPAN_256.mlpackage.zip")!,
            nativeScale: 4,
            tileSize: 256,
            contextPad: 16,
            computeUnits: .all,
            archiveSizeBytes: 809_867,
            sha256: "d4be92a5e739f0c6f9431a72b6b78c5976eca2abb40d41e752267261f2a603a9",
            author: "Philip Hofmann (Phhofm)",
            licenseName: "CC-BY-4.0",
            sourceURL: URL(string: "https://github.com/Phhofm/models/releases/tag/4xNomosUni_span_multijpg")!
        ),
        LocalUpscalerModelSpec(
            id: .animeSharpV4Fast2x,
            archiveFileName: "2x-AnimeSharpV4-Fast_256.mlpackage.zip",
            packageDirectoryName: "2x-AnimeSharpV4-Fast_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/2x-AnimeSharpV4-Fast_256.mlpackage.zip")!,
            nativeScale: 2,
            tileSize: 256,
            contextPad: 24,
            computeUnits: .all,
            archiveSizeBytes: 28_815_026,
            sha256: "58e71fcda108abd8c5a97871e0b5d0c779aeb96f5ae1740711100ad17ec2dcfe",
            author: "Kim2091",
            licenseName: "CC-BY-NC-SA-4.0",
            sourceURL: URL(string: "https://github.com/Kim2091/Kim2091-Models/releases/tag/2x-AnimeSharpV4")!
        ),
        LocalUpscalerModelSpec(
            id: .ultraSharpV2Lite4x,
            archiveFileName: "4x-UltraSharpV2-Lite_256.mlpackage.zip",
            packageDirectoryName: "4x-UltraSharpV2-Lite_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/4x-UltraSharpV2-Lite_256.mlpackage.zip")!,
            nativeScale: 4,
            tileSize: 256,
            contextPad: 24,
            computeUnits: .cpuAndGPU,
            archiveSizeBytes: 13_772_651,
            sha256: "d3df5b15f3df210ed3eb59d09796a267a43666691a9c73e79c8a871f1d4c2b4f",
            author: "Kim2091",
            licenseName: "CC-BY-NC-SA-4.0",
            sourceURL: URL(string: "https://huggingface.co/Kim2091/UltraSharpV2")!
        ),
        LocalUpscalerModelSpec(
            id: .nomosWebPhotoRealPLKSR4x,
            archiveFileName: "4x-NomosWebPhoto-RealPLKSR_256.mlpackage.zip",
            packageDirectoryName: "4x-NomosWebPhoto-RealPLKSR_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/4x-NomosWebPhoto-RealPLKSR_256.mlpackage.zip")!,
            nativeScale: 4,
            tileSize: 256,
            contextPad: 24,
            computeUnits: .cpuAndGPU,
            archiveSizeBytes: 13_743_587,
            sha256: "f4dbed3ada46b7d4436233deaf5f67c9843e4524a7fc0113954690ed50910443",
            author: "Philip Hofmann (Phhofm)",
            licenseName: "CC-BY-4.0",
            sourceURL: URL(string: "https://github.com/Phhofm/models/releases/tag/4xNomosWebPhoto_RealPLKSR")!
        ),
        LocalUpscalerModelSpec(
            id: .fbcnnDenoise1x,
            archiveFileName: "1x-FBCNN_int8_256.mlpackage.zip",
            packageDirectoryName: "1x-FBCNN_int8_256.mlpackage",
            downloadURL: URL(string: "\(releaseBaseURLString)/1x-FBCNN_int8_256.mlpackage.zip")!,
            nativeScale: 1,
            tileSize: 256,
            contextPad: 16,
            computeUnits: .all,
            archiveSizeBytes: 45_600_557,
            sha256: "f13d3d739a0e5bdd03b68d86437399b4ef6678edf83e4a416ecc5f7a9ccc4b4e",
            author: "Jiaxi Jiang et al.",
            licenseName: "Apache-2.0",
            sourceURL: URL(string: "https://github.com/jiaxi-jiang/FBCNN")!
        ),
    ]

    public static let upscalerSpecs: [LocalUpscalerModelSpec] = allSpecs.filter { !$0.id.isDenoiser }

    public static let denoiserSpec: LocalUpscalerModelSpec = spec(for: .fbcnnDenoise1x)

    private static let specByID: [LocalUpscalerModelID: LocalUpscalerModelSpec] = Dictionary(
        uniqueKeysWithValues: allSpecs.map { ($0.id, $0) }
    )

    public static func spec(for id: LocalUpscalerModelID) -> LocalUpscalerModelSpec {
        // swift-format-ignore: NeverForceUnwrap
        specByID[id]!
    }

    /// 按当前配置返回执行该次放大所需的全部模型规格（若开启降噪，前置去噪模型排在首位）。
    public static func requiredSpecs(
        preset: LocalUpscalePreset,
        scale: LocalUpscaleScale,
        denoiseLevel: LocalUpscaleDenoiseLevel
    ) -> [LocalUpscalerModelSpec] {
        var result: [LocalUpscalerModelSpec] = []
        if denoiseLevel != .off {
            result.append(denoiserSpec)
        }
        result.append(spec(for: preset.resolvedModelID(for: scale)))
        return result
    }
}
