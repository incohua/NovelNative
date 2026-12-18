import Foundation

/// 单个按需下载 Core ML 超分 / 去噪模型的完整规格与校验元数据。
public struct LocalUpscalerModelSpec: Hashable, Sendable, Identifiable {
    public let id: LocalUpscalerModelID
    public let archiveFileName: String
    public let packageDirectoryName: String
    public let downloadURL: URL
    public let nativeScale: Int
    public let tileSize: Int
    /// 中心裁切（Crop Core）四边上下文填充像素；大核网络（RealPLKSR / RCAN）采用 24px 以覆盖更大感受野。
    public let contextPad: Int
    public let computeUnits: LocalUpscalerComputeUnits
    public let archiveSizeBytes: Int64
    public let sha256: String
    public let author: String
    public let licenseName: String
    public let sourceURL: URL

    public init(
        id: LocalUpscalerModelID,
        archiveFileName: String,
        packageDirectoryName: String,
        downloadURL: URL,
        nativeScale: Int,
        tileSize: Int,
        contextPad: Int,
        computeUnits: LocalUpscalerComputeUnits,
        archiveSizeBytes: Int64,
        sha256: String,
        author: String,
        licenseName: String,
        sourceURL: URL
    ) {
        self.id = id
        self.archiveFileName = archiveFileName
        self.packageDirectoryName = packageDirectoryName
        self.downloadURL = downloadURL
        self.nativeScale = nativeScale
        self.tileSize = tileSize
        self.contextPad = contextPad
        self.computeUnits = computeUnits
        self.archiveSizeBytes = archiveSizeBytes
        self.sha256 = sha256
        self.author = author
        self.licenseName = licenseName
        self.sourceURL = sourceURL
    }
}
