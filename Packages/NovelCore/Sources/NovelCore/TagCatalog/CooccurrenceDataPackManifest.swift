import Foundation

/// 按需下载的 Danbooru 共现预测数据包清单（包含下载地址、压缩与解压后体积及 SHA-256 校验摘要）。
public struct CooccurrenceDataPackManifest: Codable, Equatable, Sendable {
    public var dataVersion: String
    public var archiveURL: URL
    public var archiveSize: Int64
    public var archiveSHA256: String
    public var databaseFileName: String
    public var databaseSize: Int64
    public var databaseSHA256: String

    public init(
        dataVersion: String,
        archiveURL: URL,
        archiveSize: Int64,
        archiveSHA256: String,
        databaseFileName: String = "cooccurrence-v2.db",
        databaseSize: Int64,
        databaseSHA256: String
    ) {
        self.dataVersion = dataVersion
        self.archiveURL = archiveURL
        self.archiveSize = archiveSize
        self.archiveSHA256 = archiveSHA256
        self.databaseFileName = databaseFileName
        self.databaseSize = databaseSize
        self.databaseSHA256 = databaseSHA256
    }

    /// 默认上游清单：基于 MIT 协议的 `newtextdoc1111/danbooru-tag-csv` 预构建共现数据包。
    // swift-format-ignore: NeverForceUnwrap
    public static let defaultManifest = CooccurrenceDataPackManifest(
        dataVersion: "2dadc5bfcbcc-v2",
        archiveURL: URL(
            string:
                "https://github.com/Aaalice233/Aaalice_NAI_Launcher/releases/download/autocomplete-data-cooccurrence-2dadc5bf-v2/cooccurrence-v2.db.gz"
        )!,
        archiveSize: 31_804_631,
        archiveSHA256: "63c87b92e2ae7ff7206a5ecb0012a616284fec0795a77b9e3098d64cc21ee63a",
        databaseFileName: "cooccurrence-v2.db",
        databaseSize: 82_505_728,
        databaseSHA256: "df5e58d94d00db9e000aa7a9962e0aaf9b1615a78985fdb11a6b1c203d103a50"
    )
}
