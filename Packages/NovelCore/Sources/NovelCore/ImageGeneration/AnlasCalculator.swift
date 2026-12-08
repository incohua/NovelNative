import Foundation

/// 本地 Anlas 费用估算器（对照 NovelAI 网页端计费公式与 Opus 免费额度规则）。
public enum AnlasCalculator {
    /// Opus 订阅单张免费的最大像素面积（1024 × 1024）。
    public static let opusFreeMaxArea = 1_048_576
    /// Opus 订阅单张免费的最大步数。
    public static let opusFreeMaxSteps = 28
    /// 每条尚未预编码的 Vibe 首次调用 `/ai/encode-vibe` 的固定编码费（Anlas）。
    public static let vibeEncodingUnitCost = 2
    /// Multivibe 超过 4 张后，第 5 张起每张额外计收的推理加费（Anlas / 张）。
    public static let vibeOverageUnitCost = 2

    /// 根据生成参数和是否 Opus 会员，预估本次生成消耗的 Anlas 数量（仅供参考）。
    /// - Parameters:
    ///   - uncachedVibeCount: 本次生图需要新调用 `/ai/encode-vibe` 的未缓存 Vibe 数量；已预编码项传 `0`。
    ///   - activeVibeCount: 实际参与本次推理的 Vibe 总数（为 `nil` 时按 `params.vibeReferences.count` 计算），超过 4 张起每张对每张样本加收 2 Anlas。
    ///   - isV5QuotaDepleted: V5 订阅免费用量配额是否已耗尽（为 `true` 时 V5 家族退回全额计费）。
    public static func estimateCost(
        for params: ImageGenerationParams,
        isOpus: Bool,
        uncachedVibeCount: Int = 0,
        activeVibeCount: Int? = nil,
        isV5QuotaDepleted: Bool = false
    ) -> Int {
        let isInfill = params.img2img?.maskData != nil
        let effectiveModel = ImageGenerationRequest.resolveEffectiveModel(for: params)
        let chargeableDirectorRefCount = chargeableDirectorReferenceCount(
            for: params,
            effectiveModel: effectiveModel,
            isInfill: isInfill
        )

        let (width, height) = params.resolution.dimensions
        let pricingPixels: Int
        if let img = params.img2img,
            img.upscaledEnhance,
            MaxEnhanceGeometry.canApplyMaxEnhance(
                model: effectiveModel,
                inputWidth: width,
                inputHeight: height,
                isInfill: isInfill
            ),
            let maxGeometry = MaxEnhanceGeometry.resolve(inputWidth: width, inputHeight: height)
        {
            pricingPixels = maxGeometry.pricingSize.pixels
        } else {
            pricingPixels = width * height
        }
        let rawArea = max(pricingPixels, 65_536)
        let steps = effectiveModel.isV5Medium ? 14 : params.steps
        let stepFactor = effectiveModel.isV5Medium ? (1.0 / 1.06521739) : 1.0

        let area = Double(rawArea)
        let base = ceil(2.951823174884865e-6 * area + 5.753298233447344e-7 * area * Double(steps) * stepFactor)

        let strengthFactor = params.img2img?.strength ?? 1.0
        let perImageCost = max(Int(ceil(base * strengthFactor)), 2)

        let sampleCount = max(1, params.sampleCount)
        let isV5FreeBlocked = effectiveModel.isV5Family && isV5QuotaDepleted
        let isOpusFreeEligible = isOpus && !isV5FreeBlocked && rawArea <= opusFreeMaxArea && steps <= opusFreeMaxSteps
        let billableSamples = isOpusFreeEligible ? max(sampleCount - 1, 0) : sampleCount

        let baseTotal = perImageCost * billableSamples
        // V4.5 与 V5 精准参考每张按生成张数加收 5 Anlas（保留基础生成的 Opus 首张免费优惠）
        let referenceSurcharge = 5 * chargeableDirectorRefCount * sampleCount
        let vibeSurcharge = vibeEncodingSurcharge(
            effectiveModel: effectiveModel,
            activeDirectorRefCount: chargeableDirectorRefCount,
            uncachedVibeCount: uncachedVibeCount
        )
        let vibeOverage = vibeOverageSurcharge(
            effectiveModel: effectiveModel,
            activeDirectorRefCount: chargeableDirectorRefCount,
            activeVibeCount: activeVibeCount ?? params.vibeReferences.count,
            sampleCount: sampleCount
        )

        return baseTotal + referenceSurcharge + vibeSurcharge + vibeOverage
    }

    /// 按客户端逐张串行请求（每次 `n_samples = 1`）预估总消耗点数（Opus 免费额度对每张独立生效；未缓存 Vibe 编码费整批只收一次）。
    public static func estimateSequentialCost(
        for params: ImageGenerationParams,
        isOpus: Bool,
        uncachedVibeCount: Int = 0,
        activeVibeCount: Int? = nil,
        isV5QuotaDepleted: Bool = false
    ) -> Int {
        let sampleCount = max(1, params.sampleCount)
        var single = params
        single.sampleCount = 1
        let isInfill = params.img2img?.maskData != nil
        let effectiveModel = ImageGenerationRequest.resolveEffectiveModel(for: params)
        let activeDirectorCount = chargeableDirectorReferenceCount(
            for: params,
            effectiveModel: effectiveModel,
            isInfill: isInfill
        )
        let vibeSurcharge = vibeEncodingSurcharge(
            effectiveModel: effectiveModel,
            activeDirectorRefCount: activeDirectorCount,
            uncachedVibeCount: uncachedVibeCount
        )
        return estimateCost(
            for: single,
            isOpus: isOpus,
            uncachedVibeCount: 0,
            activeVibeCount: activeVibeCount,
            isV5QuotaDepleted: isV5QuotaDepleted
        ) * sampleCount + vibeSurcharge
    }

    /// 估算 Director Tools（`/ai/augment-image`）单次操作消耗的 Anlas（仅供参考）。
    ///
    /// 官方规则：`bg-removal` 即使在 Opus 下也永不免费（约 `3 × base + 5`）；其余工具在 Opus 且面积不超过 1024×1024 时免费。
    public static func estimateDirectorToolCost(
        kind: DirectorToolKind,
        width: Int,
        height: Int,
        isOpus: Bool
    ) -> Int {
        let rawArea = max(max(1, width) * max(1, height), 65_536)
        let area = Double(rawArea)
        let base = max(
            Int(ceil(2.951823174884865e-6 * area + 5.753298233447344e-7 * area * 28.0)),
            2
        )
        if kind == .backgroundRemoval {
            return 3 * base + 5
        }
        if isOpus && rawArea <= opusFreeMaxArea {
            return 0
        }
        return base
    }

    /// 估算 V5 独立 2x 超分（`/ai/upscale`）消耗的 Anlas（仅供参考）。
    public static func estimateUpscaleCost(
        width: Int,
        height: Int,
        isOpus: Bool
    ) -> Int {
        let rawArea = max(max(1, width) * max(1, height), 65_536)
        if isOpus && rawArea <= 409_600 {
            return 0
        }
        switch rawArea {
        case ...262_144: return 1
        case ...409_600: return 2
        case ...524_288: return 3
        case ...1_048_576: return 5
        default: return 7
        }
    }

    private static func chargeableDirectorReferenceCount(
        for params: ImageGenerationParams,
        effectiveModel: NovelImageModel,
        isInfill: Bool
    ) -> Int {
        let allowsDirectorRefs = !isInfill || !params.model.isV5Family
        guard allowsDirectorRefs, !effectiveModel.isV5Medium else {
            return 0
        }
        let enabledCount = params.directorReferences.filter { ref in
            ref.isEnabled && ref.kind.resolved(for: effectiveModel) != nil
        }.count
        return min(enabledCount, DirectorReference.maxCount)
    }

    private static func vibeEncodingSurcharge(
        effectiveModel: NovelImageModel,
        activeDirectorRefCount: Int,
        uncachedVibeCount: Int
    ) -> Int {
        guard !effectiveModel.isV5Family,
            activeDirectorRefCount == 0
        else {
            return 0
        }
        return vibeEncodingUnitCost * max(0, uncachedVibeCount)
    }

    /// 官方 Multivibe 推理超额加费：仅 V4.5 生效且无精准参考时，超过 4 张起每多 1 张对每张生成样本加收 2 Anlas（上限 16 张）。
    private static func vibeOverageSurcharge(
        effectiveModel: NovelImageModel,
        activeDirectorRefCount: Int,
        activeVibeCount: Int,
        sampleCount: Int
    ) -> Int {
        guard !effectiveModel.isV5Family, activeDirectorRefCount == 0 else {
            return 0
        }
        let cappedCount = min(max(0, activeVibeCount), VibeReference.maxCount)
        let overageCount = max(0, cappedCount - VibeReference.freeReferenceCount)
        return vibeOverageUnitCost * overageCount * max(1, sampleCount)
    }
}
