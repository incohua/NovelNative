import Foundation

/// 对应 OpenAPI `user.SubscriptionResponse`，描述官方账号订阅等级与 Anlas 余额。
public struct UserSubscription: Codable, Equatable, Sendable {
    /// 对应 OpenAPI `user.SubscriptionPerks`。
    public struct Perks: Codable, Equatable, Sendable {
        public var maxPriorityActions: Int?
        public var startPriority: Int?
        public var contextTokens: Int?
        public var unlimitedMaxPriority: Bool?
        public var moduleTrainingSteps: Int?

        public init(
            maxPriorityActions: Int? = nil,
            startPriority: Int? = nil,
            contextTokens: Int? = nil,
            unlimitedMaxPriority: Bool? = nil,
            moduleTrainingSteps: Int? = nil
        ) {
            self.maxPriorityActions = maxPriorityActions
            self.startPriority = startPriority
            self.contextTokens = contextTokens
            self.unlimitedMaxPriority = unlimitedMaxPriority
            self.moduleTrainingSteps = moduleTrainingSteps
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            maxPriorityActions = container.decodeLossyInt(forKey: .maxPriorityActions)
            startPriority = container.decodeLossyInt(forKey: .startPriority)
            contextTokens = container.decodeLossyInt(forKey: .contextTokens)
            unlimitedMaxPriority = try? container.decodeIfPresent(Bool.self, forKey: .unlimitedMaxPriority)
            moduleTrainingSteps = container.decodeLossyInt(forKey: .moduleTrainingSteps)
        }
    }

    /// 对应 OpenAPI `user.TrainingStepsLeft`。
    public struct TrainingStepsLeft: Codable, Equatable, Sendable {
        public var fixedTrainingStepsLeft: Int
        public var purchasedTrainingSteps: Int

        public init(fixedTrainingStepsLeft: Int = 0, purchasedTrainingSteps: Int = 0) {
            self.fixedTrainingStepsLeft = fixedTrainingStepsLeft
            self.purchasedTrainingSteps = purchasedTrainingSteps
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fixedTrainingStepsLeft = container.decodeLossyInt(forKey: .fixedTrainingStepsLeft) ?? 0
            purchasedTrainingSteps = container.decodeLossyInt(forKey: .purchasedTrainingSteps) ?? 0
        }

        public var total: Int {
            fixedTrainingStepsLeft + purchasedTrainingSteps
        }
    }

    /// 对应 OpenAPI `usagelimit.Status`（部分网关与实时恢复态会返回浮点百分比与浮点倒计时）。
    public struct UsageStatus: Codable, Equatable, Sendable {
        public var isNegative: Bool?
        public var percent: Double?
        public var purchasedPercent: Double?
        public var timeUntilNextPercent: Double?

        public init(
            isNegative: Bool? = nil,
            percent: Double? = nil,
            purchasedPercent: Double? = nil,
            timeUntilNextPercent: Double? = nil
        ) {
            self.isNegative = isNegative
            self.percent = percent
            self.purchasedPercent = purchasedPercent
            self.timeUntilNextPercent = timeUntilNextPercent
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isNegative = try? container.decodeIfPresent(Bool.self, forKey: .isNegative)
            percent = container.decodeLossyFiniteDouble(forKey: .percent)
            purchasedPercent = container.decodeLossyFiniteDouble(forKey: .purchasedPercent)
            timeUntilNextPercent = container.decodeLossyFiniteDouble(forKey: .timeUntilNextPercent)
        }

        /// 带符号的原始剩余百分比（`isNegative == true` 时为负值；过滤非有限浮点）。
        public var signedPercentValue: Double? {
            guard let percent, percent.isFinite else { return nil }
            return isNegative == true ? -abs(percent) : percent
        }

        /// 钳制在 `0...100` 区间内的剩余百分比，供容量环精确绘制弧长；负额状态归 `0`。
        public var clampedPercent: Double? {
            guard let signed = signedPercentValue else { return nil }
            return min(max(signed, 0), 100)
        }
    }

    public var tier: Int
    public var active: Bool
    public var expiresAt: Int
    public var isGracePeriod: Bool?
    public var perks: Perks?
    public var trainingStepsLeft: TrainingStepsLeft
    public var usage: UsageStatus?

    public init(
        tier: Int,
        active: Bool,
        expiresAt: Int,
        isGracePeriod: Bool? = nil,
        perks: Perks? = nil,
        trainingStepsLeft: TrainingStepsLeft,
        usage: UsageStatus? = nil
    ) {
        self.tier = tier
        self.active = active
        self.expiresAt = expiresAt
        self.isGracePeriod = isGracePeriod
        self.perks = perks
        self.trainingStepsLeft = trainingStepsLeft
        self.usage = usage
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let hasKnownField =
            container.contains(.tier)
            || container.contains(.active)
            || container.contains(.trainingStepsLeft)
            || container.contains(.usage)
            || container.contains(.perks)
        guard hasKnownField else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: container.codingPath, debugDescription: "缺少任何订阅响应字段")
            )
        }
        tier = container.decodeLossyInt(forKey: .tier) ?? 0
        active = (try? container.decodeIfPresent(Bool.self, forKey: .active)) ?? (tier > 0)
        expiresAt = container.decodeLossyInt(forKey: .expiresAt) ?? 0
        isGracePeriod = try? container.decodeIfPresent(Bool.self, forKey: .isGracePeriod)
        perks = try? container.decodeIfPresent(Perks.self, forKey: .perks)
        trainingStepsLeft =
            (try? container.decodeIfPresent(TrainingStepsLeft.self, forKey: .trainingStepsLeft))
            ?? TrainingStepsLeft()
        usage = try? container.decodeIfPresent(UsageStatus.self, forKey: .usage)
    }

    /// 当前总可用 Anlas（周期赠送 + 购买）。
    public var totalAnlas: Int {
        trainingStepsLeft.total
    }

    /// 是否为生效中的 Opus 订阅（tier >= 3，享受小尺寸/28步内免费生图）。
    public var isOpus: Bool {
        active && tier >= 3
    }

    /// 带符号的 V5 周期额度剩余百分比整数展示值（保留原始小数四舍五入；极小正值不误显示为 0，并对极端超大值钳制防溢出）。
    public var signedUsagePercent: Int? {
        guard let signed = usage?.signedPercentValue, signed.isFinite else { return nil }
        let clamped = min(max(signed, -10_000), 10_000)
        if clamped > 0, clamped < 1 {
            return 1
        }
        return Int(clamped.rounded())
    }
}

extension KeyedDecodingContainer {
    fileprivate func decodeLossyInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let doubleValue = try? decodeIfPresent(Double.self, forKey: key), doubleValue.isFinite {
            let clamped = min(max(doubleValue, Double(Int.min / 2)), Double(Int.max / 2))
            return Int(clamped.rounded())
        }
        if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let intVal = Int(trimmed) {
                return intVal
            }
            if let doubleVal = Double(trimmed), doubleVal.isFinite {
                let clamped = min(max(doubleVal, Double(Int.min / 2)), Double(Int.max / 2))
                return Int(clamped.rounded())
            }
        }
        return nil
    }

    fileprivate func decodeLossyFiniteDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return value
        }
        if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(intValue)
        }
        if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let doubleVal = Double(trimmed), doubleVal.isFinite {
                return doubleVal
            }
        }
        return nil
    }
}
