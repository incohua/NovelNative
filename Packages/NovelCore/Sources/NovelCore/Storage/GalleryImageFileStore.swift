import Foundation

/// 读写本地生成或精修后的原图文件，避免把图像二进制存入 UserDefaults 或 SwiftData 普通字段。
public protocol GalleryImageFileStore: Sendable {
    /// 将图像字节按指定文件名写入存储目录，返回落地 URL。
    @discardableResult
    func saveImageData(_ data: Data, fileName: String) throws -> URL

    /// 按文件名读取图像原始字节。
    func loadImageData(fileName: String) throws -> Data

    /// 删除指定文件名的图像文件（若已不存在则静默成功）。
    func deleteImage(fileName: String) throws

    /// 统计当前图库目录已占用的总字节数。
    func totalAllocatedBytes() throws -> Int64

    /// 返回已落盘原图的本地文件 URL（用于 ImageIO/Nuke 内存映射零拷贝下采样；内存实现返回 nil）。
    func imageFileURL(fileName: String) -> URL?

    /// 按文件名推导预期的本地文件 URL，不触发磁盘存在性检查（内存实现返回 nil）。
    func expectedImageFileURL(fileName: String) -> URL?

    /// 删除图库目录下的全部图像文件。
    func removeAllImages() throws
}

extension GalleryImageFileStore {
    public func imageFileURL(fileName: String) -> URL? {
        nil
    }

    public func expectedImageFileURL(fileName: String) -> URL? {
        nil
    }
}
