import Foundation

/// 按需下载的 SQLite 词库数据包清单（完整基础词库或社区中文词典，对齐 Aaalice 同源锁定发布）。
public struct SQLiteDataPackManifest: Codable, Equatable, Sendable {
    public var dataVersion: String
    public var downloadURL: URL
    public var fileSize: Int64
    public var sha256: String
    public var databaseFileName: String
    public var requiredTables: [String]

    public init(
        dataVersion: String,
        downloadURL: URL,
        fileSize: Int64,
        sha256: String,
        databaseFileName: String,
        requiredTables: [String]
    ) {
        self.dataVersion = dataVersion
        self.downloadURL = downloadURL
        self.fileSize = fileSize
        self.sha256 = sha256
        self.databaseFileName = databaseFileName
        self.requiredTables = requiredTables
    }

    /// Aaalice 同源完整基础词库（221,787 主词 + 71,504 别名 + 517 条纠错/基线简中，Danbooru + e621）。
    // swift-format-ignore: NeverForceUnwrap
    public static let fullTagCatalog = SQLiteDataPackManifest(
        dataVersion: "125148ac88dc",
        downloadURL: URL(
            string:
                "https://github.com/Aaalice233/Aaalice_NAI_Launcher/releases/download/autocomplete-data-tag-catalog-125148ac-v1/tag_catalog.db"
        )!,
        fileSize: 46_792_704,
        sha256: "9b9693af5f6cfafda2ed8d85488b0a6c3741b0c589da935291b20dff439a2288",
        databaseFileName: "tag_catalog.db",
        requiredTables: ["metadata", "tags", "aliases", "tag_search", "zh_translations"]
    )

    /// Aaalice 同源社区完整中文词典（`ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table`）。
    // swift-format-ignore: NeverForceUnwrap
    public static let zhDictionary = SQLiteDataPackManifest(
        dataVersion: "3049e201002a",
        downloadURL: URL(
            string:
                "https://raw.githubusercontent.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table/3049e201002a64702873d7f9f3cc7cb8c45ea325/tag.sqlite"
        )!,
        fileSize: 22_437_888,
        sha256: "cd7aa3fa9a2b6153b04a1bce88f98ab3381c20bdabb6348b5fbf1005dad00870",
        databaseFileName: "ffdkj_zh_tags.sqlite",
        requiredTables: ["tags"]
    )
}
