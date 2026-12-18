import Foundation
import Synchronization

/// 将生成原图保存在 `Application Support` 子目录下的生产存储实现。
public struct ApplicationSupportImageFileStore: GalleryImageFileStore {
    private static let preparedDirectoryPaths = Mutex<Set<String>>([])

    public let directoryURL: URL

    public init(
        directoryURL: URL = URL.applicationSupportDirectory.appending(
            path: "NovelNative/Gallery",
            directoryHint: .isDirectory
        )
    ) {
        self.directoryURL = directoryURL
    }

    @discardableResult
    public func saveImageData(_ data: Data, fileName: String) throws -> URL {
        let safeName = (try? validatedFileName(fileName)) ?? UUID().uuidString
        try ensureDirectoryExistsOnce()
        let targetURL = directoryURL.appending(path: safeName, directoryHint: .notDirectory)
        let writeOptions: Data.WritingOptions =
            FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false))
            ? [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            : [.completeFileProtectionUntilFirstUserAuthentication]
        do {
            try data.write(to: targetURL, options: writeOptions)
        } catch {
            // 若目录被外部删除，失效目录缓存后重建并重试一次
            invalidatePreparedDirectoryCache()
            try ensureDirectoryExistsOnce()
            try data.write(to: targetURL, options: writeOptions)
        }
        return targetURL
    }

    public func loadImageData(fileName: String) throws -> Data {
        let safeName = try validatedFileName(fileName)
        let targetURL = directoryURL.appending(path: safeName, directoryHint: .notDirectory)
        return try Data(contentsOf: targetURL)
    }

    public func deleteImage(fileName: String) throws {
        let safeName = try validatedFileName(fileName)
        let targetURL = directoryURL.appending(path: safeName, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false)) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: targetURL)
        } catch  where Self.isFileNotFoundError(error) {
            return
        }
    }

    public func imageFileURL(fileName: String) -> URL? {
        guard let targetURL = expectedImageFileURL(fileName: fileName) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false)) else {
            return nil
        }
        return targetURL
    }

    public func expectedImageFileURL(fileName: String) -> URL? {
        guard let safeName = try? validatedFileName(fileName) else {
            return nil
        }
        return directoryURL.appending(path: safeName, directoryHint: .notDirectory)
    }

    public func totalAllocatedBytes() throws -> Int64 {
        guard FileManager.default.fileExists(atPath: directoryURL.path(percentEncoded: false)) else {
            return 0
        }
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch  where Self.isFileNotFoundError(error) {
            return 0
        }
        var total: Int64 = 0
        for url in urls {
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values.isRegularFile == true, let size = values.fileSize {
                    total += Int64(size)
                }
            } catch  where Self.isFileNotFoundError(error) {
                continue
            }
        }
        return total
    }

    /// 同步拍摄当前图库目录内已存在的文件名快照，供并发清空时精确按快照删除而不误伤清空后新入库的作品。
    public func snapshotImageFileNames() -> [String] {
        guard FileManager.default.fileExists(atPath: directoryURL.path(percentEncoded: false)) else {
            return []
        }
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            return urls.map(\.lastPathComponent)
        } catch {
            return []
        }
    }

    public func removeAllImages() throws {
        guard FileManager.default.fileExists(atPath: directoryURL.path(percentEncoded: false)) else {
            return
        }
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch  where Self.isFileNotFoundError(error) {
            return
        }
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
            } catch  where Self.isFileNotFoundError(error) {
                continue
            }
        }
    }

    private static func isFileNotFoundError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        return false
    }

    private func ensureDirectoryExistsOnce() throws {
        let dirPath = directoryURL.path(percentEncoded: false)
        let alreadyPrepared = Self.preparedDirectoryPaths.withLock { $0.contains(dirPath) }
        if alreadyPrepared {
            return
        }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dirPath
            )
        #endif
        var mutableDirectory = directoryURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDirectory.setResourceValues(values)
        Self.preparedDirectoryPaths.withLock { _ = $0.insert(dirPath) }
    }

    private func invalidatePreparedDirectoryCache() {
        let dirPath = directoryURL.path(percentEncoded: false)
        Self.preparedDirectoryPaths.withLock { _ = $0.remove(dirPath) }
    }

    private func validatedFileName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/"), !trimmed.hasSuffix("\\") else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard
            let lastSegment =
                trimmed
                .split(whereSeparator: { $0 == "/" || $0 == "\\" })
                .last
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        let component = String(lastSegment)
        guard !component.isEmpty,
            component != ".",
            component != ".."
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        return component
    }
}
