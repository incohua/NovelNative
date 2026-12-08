import Foundation
import NovelCore
import Testing

struct GalleryImageFileStoreTests {
    @Test("内存图片存储支持读写、统计体积与清空")
    func inMemoryStoreLifecycle() throws {
        let store = InMemoryImageFileStore()
        let first = Data([0x89, 0x50, 0x4E, 0x47])
        let second = Data([0x52, 0x49, 0x46, 0x46, 0x00, 0x01])

        try store.saveImageData(first, fileName: "a.png")
        try store.saveImageData(second, fileName: "b.webp")

        #expect(try store.loadImageData(fileName: "a.png") == first)
        #expect(try store.totalAllocatedBytes() == 10)

        try store.deleteImage(fileName: "a.png")
        #expect(try store.totalAllocatedBytes() == 6)

        try store.removeAllImages()
        #expect(try store.totalAllocatedBytes() == 0)
    }

    @Test("磁盘图片存储在独立临时目录读写与清理正常")
    func applicationSupportStoreInTempDirectory() throws {
        let tempDir = URL.temporaryDirectory.appending(
            path: "NovelNativeTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ApplicationSupportImageFileStore(directoryURL: tempDir)
        let sample = Data(repeating: 0xAB, count: 128)

        let url = try store.saveImageData(sample, fileName: "../nested/sample.png")
        #expect(url.lastPathComponent == "sample.png")
        #expect(store.imageFileURL(fileName: "sample.png") == url)
        #expect(try store.loadImageData(fileName: "sample.png") == sample)
        #expect(try store.totalAllocatedBytes() == 128)

        #expect(throws: Error.self) {
            try store.deleteImage(fileName: ".")
        }
        #expect(throws: Error.self) {
            try store.deleteImage(fileName: "..")
        }
        #expect(throws: Error.self) {
            try store.deleteImage(fileName: "")
        }
        #expect(try store.totalAllocatedBytes() == 128)

        try store.deleteImage(fileName: "sample.png")
        #expect(store.imageFileURL(fileName: "sample.png") == nil)
        #expect(try store.totalAllocatedBytes() == 0)
    }

    @Test("expectedImageFileURL 零磁盘探测推导路径并拦截非法文件名")
    func expectedImageFileURLValidationAndZeroIO() throws {
        let memoryStore = InMemoryImageFileStore()
        #expect(memoryStore.expectedImageFileURL(fileName: "a.png") == nil)

        let tempDir = URL.temporaryDirectory.appending(
            path: "NovelNativeExpectedURLTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let store = ApplicationSupportImageFileStore(directoryURL: tempDir)

        // 文件尚未落盘时，imageFileURL 返回 nil，expectedImageFileURL 仍直接给出预期路径
        let expected = try #require(store.expectedImageFileURL(fileName: "pending.png"))
        #expect(expected == tempDir.appending(path: "pending.png", directoryHint: .notDirectory))
        #expect(store.imageFileURL(fileName: "pending.png") == nil)

        // 路径穿越被消毒为末级文件名
        let sanitized = try #require(store.expectedImageFileURL(fileName: "../../nested/avatar.webp"))
        #expect(sanitized == tempDir.appending(path: "avatar.webp", directoryHint: .notDirectory))

        // 非法或空文件名一律拒绝
        #expect(store.expectedImageFileURL(fileName: "") == nil)
        #expect(store.expectedImageFileURL(fileName: "   ") == nil)
        #expect(store.expectedImageFileURL(fileName: ".") == nil)
        #expect(store.expectedImageFileURL(fileName: "..") == nil)
        #expect(store.expectedImageFileURL(fileName: "folder/") == nil)
        #expect(store.expectedImageFileURL(fileName: "folder\\") == nil)
    }
}
