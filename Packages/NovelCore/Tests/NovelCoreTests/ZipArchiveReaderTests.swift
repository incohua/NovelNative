import Foundation
import Testing
import ZIPFoundation

@testable import NovelCore

struct ZipArchiveReaderTests {
    @Test("通过 ZIPFoundation 同时支持 Stored 与 Deflate 条目解压并校验 CRC32")
    func extractsStoredAndDeflateEntries() throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        let repeatedText = Data(String(repeating: "NovelAI-Zip-Deflate-Test-", count: 20).utf8)

        let zipData = try TestZipBuilder.build(entries: [
            (name: "output/", data: Data(), method: 0),
            (name: "output/image_0.png", data: pngBytes, method: 0),
            (name: "output/image_1.txt", data: repeatedText, method: 8),
        ])

        let entries = try ZipArchiveReader.extractEntries(from: zipData)
        #expect(entries.count == 2)
        #expect(entries[0] == ZipArchiveEntry(filename: "output/image_0.png", data: pngBytes))
        #expect(entries[1] == ZipArchiveEntry(filename: "output/image_1.txt", data: repeatedText))
    }

    @Test("非 ZIP 数据或损坏头部抛出 invalidArchive")
    func rejectsNonZipData() {
        #expect(throws: ZipArchiveError.invalidArchive) {
            try ZipArchiveReader.extractEntries(from: Data("not a zip".utf8))
        }
    }

    @Test("拒绝路径穿越条目")
    func rejectsUnsafeTraversalPath() throws {
        let zipData = try TestZipBuilder.build(entries: [
            (name: "../evil.png", data: Data([1, 2, 3]), method: 0)
        ])

        #expect(throws: ZipArchiveError.unsafeEntryPath) {
            try ZipArchiveReader.extractEntries(from: zipData)
        }
    }
}

enum TestZipBuilder {
    static func build(entries: [(name: String, data: Data, method: UInt16)]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for item in entries {
            if item.name.hasSuffix("/") {
                try archive.addEntry(
                    with: item.name,
                    type: .directory,
                    uncompressedSize: Int64(0),
                    provider: { _, _ in Data() }
                )
            } else {
                let method: CompressionMethod = item.method == 8 ? .deflate : .none
                let payload = item.data
                try archive.addEntry(
                    with: item.name,
                    type: .file,
                    uncompressedSize: Int64(payload.count),
                    compressionMethod: method,
                    provider: { position, size in
                        let start = Int(position)
                        let end = min(payload.count, start + size)
                        return payload.subdata(in: start..<end)
                    }
                )
            }
        }
        return try #require(archive.data)
    }
}
