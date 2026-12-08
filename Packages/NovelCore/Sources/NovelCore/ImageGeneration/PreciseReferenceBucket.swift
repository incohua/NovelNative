import Foundation

/// NovelAI 官方精准参考画布选桶与缩放计算（V5 97 档比例桶 + V4.5 三画布黑边规范）。
public enum PreciseReferenceBucket {
    /// NovelAI 官方 V5 精准参考 97 档比例桶尺寸表（严格保持官方发布顺序与像素值）。
    public static let v5Buckets: [(width: Int, height: Int)] = [
        (256, 4_096), (256, 4_032), (256, 3_968), (256, 3_904), (256, 3_840), (256, 3_776),
        (256, 3_712), (256, 3_648), (256, 3_584), (256, 3_520), (256, 3_456), (256, 3_392),
        (256, 3_328), (320, 3_264), (320, 3_200), (320, 3_136), (320, 3_072), (320, 3_008),
        (320, 2_944), (320, 2_880), (320, 2_816), (320, 2_752), (384, 2_688), (384, 2_624),
        (384, 2_560), (384, 2_496), (384, 2_432), (384, 2_368), (448, 2_304), (448, 2_240),
        (448, 2_176), (448, 2_112), (512, 2_048), (512, 1_984), (512, 1_920), (512, 1_856),
        (576, 1_792), (576, 1_728), (576, 1_664), (640, 1_600), (640, 1_536), (704, 1_472),
        (704, 1_408), (768, 1_344), (768, 1_280), (832, 1_216), (896, 1_152), (960, 1_088),
        (1_024, 1_024),
        (1_088, 960), (1_152, 896), (1_216, 832), (1_280, 768), (1_344, 768), (1_408, 704),
        (1_472, 704), (1_536, 640), (1_600, 640), (1_664, 576), (1_728, 576), (1_792, 576),
        (1_856, 512), (1_920, 512), (1_984, 512), (2_048, 512), (2_112, 448), (2_176, 448),
        (2_240, 448), (2_304, 448), (2_368, 384), (2_432, 384), (2_496, 384), (2_560, 384),
        (2_624, 384), (2_688, 384), (2_752, 320), (2_816, 320), (2_880, 320), (2_944, 320),
        (3_008, 320), (3_072, 320), (3_136, 320), (3_200, 320), (3_264, 320), (3_328, 256),
        (3_392, 256), (3_456, 256), (3_520, 256), (3_584, 256), (3_648, 256), (3_712, 256),
        (3_776, 256), (3_840, 256), (3_904, 256), (3_968, 256), (4_032, 256), (4_096, 256),
    ]

    /// 按官方对数宽高比绝对差选出最接近的 V5 精准参考比例桶尺寸。
    public static func v5TargetSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else {
            return (1_024, 1_024)
        }
        let targetLogRatio = log(Double(width) / Double(height))
        var best = v5Buckets[0]
        var bestDiff = abs(targetLogRatio - log(Double(best.width) / Double(best.height)))
        for bucket in v5Buckets.dropFirst() {
            let diff = abs(targetLogRatio - log(Double(bucket.width) / Double(bucket.height)))
            if diff < bestDiff {
                bestDiff = diff
                best = bucket
            }
        }
        return best
    }

    /// 计算将原图按等比覆盖（Aspect-Fill / Cover）缩放以完全填满目标桶尺寸后的整数像素尺寸。
    public static func coverScaleSize(
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int
    ) -> (width: Int, height: Int) {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return (max(1, targetWidth), max(1, targetHeight))
        }
        let lhs = Int64(targetWidth) * Int64(sourceHeight)
        let rhs = Int64(targetHeight) * Int64(sourceWidth)
        if lhs >= rhs {
            let numerator = Int64(sourceHeight) * Int64(targetWidth) + Int64(sourceWidth) / 2
            let scaledHeight = Int(numerator / Int64(sourceWidth))
            return (targetWidth, max(targetHeight, scaledHeight))
        } else {
            let numerator = Int64(sourceWidth) * Int64(targetHeight) + Int64(sourceHeight) / 2
            let scaledWidth = Int(numerator / Int64(sourceHeight))
            return (max(targetWidth, scaledWidth), targetHeight)
        }
    }

    /// 按 V4.5 官方精确参考画布契约选择最接近的画布（`1024×1536` / `1536×1024` / `1472×1472`）。
    public static func v45CanvasSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else {
            return (1_472, 1_472)
        }
        let aspect = Double(width) / Double(height)
        if aspect < 0.85 {
            return (1_024, 1_536)
        } else if aspect > 1.18 {
            return (1_536, 1_024)
        } else {
            return (1_472, 1_472)
        }
    }
}
