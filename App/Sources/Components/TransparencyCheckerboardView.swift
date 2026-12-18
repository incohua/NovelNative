import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Synchronization
import UIKit

/// 图像真实透明像素检测器（带 `Mutex` 并发安全缓存与 LSB 隐写免疫阈值）：
/// NovelAI V5 即使未开启透明背景也常返回带 `stealth_pngcomp` 隐写（alpha 为 254/255）的 RGBA PNG，
/// 因此仅当采样像素存在明显透明/半透明区域（alpha < 240）时才判定为透明图像，避免普通成图误显棋盘格。
nonisolated enum ImageTransparencyDetector {
    private struct CacheState {
        var values: [String: Bool] = [:]
        var insertionOrder: [String] = []
    }

    private static let cache = Mutex<CacheState>(CacheState())
    private static let maxCacheEntries = 512
    private static let sampleDimension = 32
    private static let alphaThreshold: UInt8 = 240

    /// 仅读取 O(1) 内存缓存，命中时避免主线程重复采样或异步派发。
    static func cachedTransparency(for key: String) -> Bool? {
        cache.withLock { $0.values[key] }
    }

    /// 供已解码 `UIImage` 生成稳定缓存键。
    static func cacheKey(for image: UIImage) -> String? {
        guard let cgImage = image.cgImage else { return nil }
        return "cg-\(ObjectIdentifier(cgImage).hashValue)-\(cgImage.width)x\(cgImage.height)"
    }

    /// 后台异步检测已解码 `CGImage` 是否包含真实透明像素（无 alpha 通道时 O(1) 直接返回，避免阻塞主线程）。
    @concurrent
    static func detectMeaningfulTransparency(in cgImage: CGImage, cacheKey: String) async -> Bool {
        if let cached = cachedResult(for: cacheKey) {
            return cached
        }
        let result = hasMeaningfulTransparency(in: cgImage)
        storeResult(result, for: cacheKey)
        return result
    }

    /// 检查编码字节（PNG / WebP 等）是否包含真实透明像素，使用指纹缓存避免主线程重复解码。
    static func hasMeaningfulTransparency(in data: Data, cacheKey: String? = nil) -> Bool {
        guard !data.isEmpty else { return false }
        let key = cacheKey ?? DataImageView.fingerprint(for: data)
        if let cached = cachedResult(for: key) {
            return cached
        }

        let result = detectInEncodedData(data)
        storeResult(result, for: key)
        return result
    }

    /// 检查已解码的 `UIImage` 是否包含真实透明像素；可选传入稳定缓存键避免重复绘制 32×32 alpha 采样图。
    static func hasMeaningfulTransparency(in image: UIImage, cacheKey: String? = nil) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let key = cacheKey ?? "cg-\(ObjectIdentifier(cgImage).hashValue)-\(cgImage.width)x\(cgImage.height)"
        if let cached = cachedResult(for: key) {
            return cached
        }
        let result = hasMeaningfulTransparency(in: cgImage)
        storeResult(result, for: key)
        return result
    }

    private static func cachedResult(for key: String) -> Bool? {
        cache.withLock { $0.values[key] }
    }

    private static func storeResult(_ value: Bool, for key: String) {
        cache.withLock { state in
            if state.values[key] == nil {
                if state.values.count >= maxCacheEntries {
                    // 淘汰最旧的一半条目而非一次性清空全部 512 项，消除满载惊群重算
                    let evictCount = min(state.insertionOrder.count, maxCacheEntries / 2)
                    for evictedKey in state.insertionOrder.prefix(evictCount) {
                        state.values.removeValue(forKey: evictedKey)
                    }
                    state.insertionOrder.removeFirst(evictCount)
                }
                state.insertionOrder.append(key)
            }
            state.values[key] = value
        }
    }

    /// 检查 `CGImage` 是否包含真实透明像素（无 alpha 通道时 O(1) 返回 `false`，否则绘制到 32×32 alpha-only 缓冲扫描）。
    static func hasMeaningfulTransparency(in cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        guard cgImage.width > 0, cgImage.height > 0 else { return false }

        let width = min(cgImage.width, sampleDimension)
        let height = min(cgImage.height, sampleDimension)
        var alphaBytes = [UInt8](repeating: 0, count: width * height)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
        guard
            let context = CGContext(
                data: &alphaBytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: nil,
                bitmapInfo: bitmapInfo
            )
        else {
            return false
        }

        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return alphaBytes.contains { $0 < alphaThreshold }
    }

    private static func detectInEncodedData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let hasAlpha = (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue,
            !hasAlpha
        {
            return false
        }
        guard let cgImage = DataImageView.decodeCGImage(from: data, maxPixelSize: 48) else {
            return false
        }
        return hasMeaningfulTransparency(in: cgImage)
    }
}

/// 轻柔自适应浅/深色模式的透明棋盘格底纹（SwiftUI 版本）。
struct TransparencyCheckerboardView: View {
    var tileSize: CGFloat = 10

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let lightSquare = colorScheme == .dark ? Color(white: 0.21) : Color(white: 0.95)
        let darkSquare = colorScheme == .dark ? Color(white: 0.15) : Color(white: 0.87)

        Canvas(opaque: true, rendersAsynchronously: true) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(lightSquare))
            let step = max(4, tileSize)
            let cols = Int(ceil(size.width / step))
            let rows = Int(ceil(size.height / step))
            var darkPath = Path()
            for row in 0..<rows {
                let colStart = row.isMultiple(of: 2) ? 1 : 0
                var col = colStart
                while col < cols {
                    darkPath.addRect(
                        CGRect(
                            x: CGFloat(col) * step,
                            y: CGFloat(row) * step,
                            width: step,
                            height: step
                        )
                    )
                    col += 2
                }
            }
            context.fill(darkPath, with: .color(darkSquare))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 自适应浅/深色模式的 UIKit 平铺棋盘格 `UIColor`（直接赋给 `UIImageView.backgroundColor`，自动随缩放与转场严丝合缝）。
@MainActor
enum TransparencyCheckerboardPattern {
    private static let lightPatternColor = makePatternColor(
        light: UIColor(white: 0.95, alpha: 1.0),
        dark: UIColor(white: 0.87, alpha: 1.0)
    )
    private static let darkPatternColor = makePatternColor(
        light: UIColor(white: 0.21, alpha: 1.0),
        dark: UIColor(white: 0.15, alpha: 1.0)
    )

    static let adaptiveColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? darkPatternColor : lightPatternColor
    }

    static let darkLightboxColor = darkPatternColor

    private static func makePatternColor(light: UIColor, dark: UIColor, tileSize: CGFloat = 10) -> UIColor {
        let side = tileSize * 2
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let tile = renderer.image { context in
            light.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            dark.setFill()
            context.fill(CGRect(x: tileSize, y: 0, width: tileSize, height: tileSize))
            context.fill(CGRect(x: 0, y: tileSize, width: tileSize, height: tileSize))
        }
        return UIColor(patternImage: tile)
    }
}

#if DEBUG
    #Preview("浅色") {
        TransparencyCheckerboardView()
            .frame(width: 240, height: 180)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .padding()
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        TransparencyCheckerboardView()
            .frame(width: 240, height: 180)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .padding()
            .preferredColorScheme(.dark)
    }
#endif
