import Foundation

/// NovelAI 官方 Enhance 快捷强度档位（Magnitude 1–5 映射对应的 Strength 与 Noise 组合）。
public enum EnhanceMagnitude: Int, Codable, CaseIterable, Hashable, Sendable {
    case level1 = 1
    case level2 = 2
    case level3 = 3
    case level4 = 4
    case level5 = 5

    /// 对应的重绘强度（`strength`）。
    public var strength: Double {
        switch self {
        case .level1: return 0.20
        case .level2: return 0.40
        case .level3: return 0.50
        case .level4: return 0.60
        case .level5: return 0.70
        }
    }

    /// 对应的附加噪声（`noise`）。
    public var noise: Double {
        switch self {
        case .level1, .level2, .level3, .level4:
            return 0.0
        case .level5:
            return 0.10
        }
    }
}

/// Enhance 放大倍率选项。
public enum EnhanceScaleOption: String, Codable, CaseIterable, Hashable, Sendable {
    /// 保持原图尺寸。
    case original
    /// 等比放大至约 1.5x（对齐 64 像素网格并限制在 3,145,728 像素内）。
    case scale15x
    /// V5 专属 Max✨ Enhance（`upscaled_enhance: true`，服务端最高 2x 放大至 3,145,728 像素）。
    case v5MaxEnhance
}

/// NovelAI V5 Max✨ Enhance（`upscaled_enhance: true`）几何解析器（严格对齐官方前端输出与 32 像素计费尺寸公式）。
public struct MaxEnhanceGeometry: Equatable, Sendable {
    /// 官方 Max✨ Enhance 输出像素上限（3,145,728 = 3 MiP）。
    public static let maxOutputPixels = 3_145_728
    /// 官方允许触发 Max✨ Enhance 的最大输入总像素（`< 0.8 × 3,145,728`）。
    public static let maxInputPixels = 2_516_582

    public struct PixelSize: Equatable, Hashable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        public var pixels: Int {
            max(0, width) * max(0, height)
        }
    }

    /// 线上传输的输入尺寸（原图画布尺寸）。
    public var inputSize: PixelSize
    /// 服务端预计返回的放大后像素尺寸（最高 2x，不超过 3,145,728 像素）。
    public var outputSize: PixelSize
    /// 本地 Anlas 计费使用的 32 像素对齐目标画布尺寸。
    public var pricingSize: PixelSize

    public init(inputSize: PixelSize, outputSize: PixelSize, pricingSize: PixelSize) {
        self.inputSize = inputSize
        self.outputSize = outputSize
        self.pricingSize = pricingSize
    }

    /// 判断当前模型、输入尺寸与操作模式是否允许开启 V5 Max✨ Enhance。
    public static func canApplyMaxEnhance(
        model: NovelImageModel,
        inputWidth: Int,
        inputHeight: Int,
        isInfill: Bool
    ) -> Bool {
        guard model.isV5Family, !isInfill, inputWidth > 0, inputHeight > 0 else {
            return false
        }
        let (pixels, overflow) = inputWidth.multipliedReportingOverflow(by: inputHeight)
        guard !overflow, pixels < maxInputPixels else {
            return false
        }
        return resolve(inputWidth: inputWidth, inputHeight: inputHeight) != nil
    }

    /// 按官方 V5 Max✨ Enhance 公式分别计算预期输出尺寸与 32 像素对齐计费尺寸。
    public static func resolve(inputWidth: Int, inputHeight: Int) -> MaxEnhanceGeometry? {
        guard inputWidth > 0, inputHeight > 0 else { return nil }
        let (inputPixels, overflow) = inputWidth.multipliedReportingOverflow(by: inputHeight)
        guard !overflow, inputPixels > 0 else { return nil }

        let scale = min(sqrt(Double(maxOutputPixels) / Double(inputPixels)), 2.0)
        let outputW = Int(floor(Double(inputWidth) * scale))
        let outputH = Int(floor(Double(inputHeight) * scale))
        guard outputW > 0, outputH > 0 else { return nil }

        let baseW = (inputWidth / 16) * 32
        let baseH = (inputHeight / 16) * 32
        let (basePixels, baseOverflow) = baseW.multipliedReportingOverflow(by: baseH)
        guard !baseOverflow, basePixels > 0 else { return nil }

        let quoteScale = min(sqrt(Double(maxOutputPixels) / Double(basePixels)), 1.0)
        let scaledW = Double(baseW) * quoteScale / 32.0
        let scaledH = Double(baseH) * quoteScale / 32.0

        var pricingW = Int(scaledW.rounded()) * 32
        var pricingH = Int(scaledH.rounded()) * 32
        if pricingW * pricingH > maxOutputPixels {
            pricingW = Int(floor(scaledW)) * 32
            pricingH = Int(floor(scaledH)) * 32
        }
        guard pricingW >= 32, pricingH >= 32 else { return nil }

        return MaxEnhanceGeometry(
            inputSize: PixelSize(width: inputWidth, height: inputHeight),
            outputSize: PixelSize(width: outputW, height: outputH),
            pricingSize: PixelSize(width: pricingW, height: pricingH)
        )
    }

    /// 计算传统 1.5x Enhance 目标分辨率（对齐 64 像素网格并确保总像素不超过 3,145,728）。
    public static func scaled15xResolution(inputWidth: Int, inputHeight: Int) -> PixelSize {
        let safeW = max(64, inputWidth)
        let safeH = max(64, inputHeight)
        let maxScale = sqrt(Double(maxOutputPixels) / Double(safeW * safeH))
        let factor = min(1.5, maxScale)
        var targetW = max(64, Int(((Double(safeW) * factor) / 64.0).rounded()) * 64)
        var targetH = max(64, Int(((Double(safeH) * factor) / 64.0).rounded()) * 64)
        if targetW * targetH > maxOutputPixels {
            targetW = max(64, Int(floor((Double(safeW) * factor) / 64.0)) * 64)
            targetH = max(64, Int(floor((Double(safeH) * factor) / 64.0)) * 64)
        }
        return PixelSize(width: targetW, height: targetH)
    }
}
