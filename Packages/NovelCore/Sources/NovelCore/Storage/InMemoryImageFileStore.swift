import Foundation
import Synchronization

/// 内存中的原图文件存储实现，专用于 SwiftUI 预览与单元测试。
public final class InMemoryImageFileStore: GalleryImageFileStore {
    private let files: Mutex<[String: Data]>

    public init(initialFiles: [String: Data] = [:]) {
        self.files = Mutex(initialFiles)
    }

    @discardableResult
    public func saveImageData(_ data: Data, fileName: String) throws -> URL {
        let safeName = URL(filePath: fileName).lastPathComponent
        files.withLock { $0[safeName] = data }
        return URL.temporaryDirectory.appending(path: safeName, directoryHint: .notDirectory)
    }

    public func loadImageData(fileName: String) throws -> Data {
        let safeName = URL(filePath: fileName).lastPathComponent
        guard let data = files.withLock({ $0[safeName] }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return data
    }

    public func deleteImage(fileName: String) throws {
        let safeName = URL(filePath: fileName).lastPathComponent
        _ = files.withLock { $0.removeValue(forKey: safeName) }
    }

    public func totalAllocatedBytes() throws -> Int64 {
        files.withLock { dict in
            dict.values.reduce(into: Int64(0)) { partial, item in
                partial += Int64(item.count)
            }
        }
    }

    public func removeAllImages() throws {
        files.withLock { $0.removeAll() }
    }
}
