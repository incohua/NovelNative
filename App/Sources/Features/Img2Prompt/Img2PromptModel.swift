import Foundation
import NovelCore
import Observation

/// AI 看图反推独立子域状态机：
/// 负责单次后台图片压缩缓存、多模态视觉反推（支持模板与模型切换自动取消旧任务防竞态）、
/// 本地词库 O(1) 批量校准及标签挑词汇总输出。
@MainActor
@Observable
final class Img2PromptModel {
    typealias ImageNormalizer = @Sendable (Data, Int) async -> Data?

    enum Phase: Equatable {
        case idle
        case preparingImage
        case analyzing(runID: UUID)
        case calibrating(runID: UUID)
        case ready([Img2PromptTagCandidate])
        case failed(message: String, kind: FailureKind)

        var isRunning: Bool {
            switch self {
            case .preparingImage, .analyzing, .calibrating:
                return true
            case .idle, .ready, .failed:
                return false
            }
        }

        var isFailed: Bool {
            if case .failed = self {
                return true
            }
            return false
        }
    }

    enum FailureKind: Equatable {
        case unconfiguredLLM
        case visionNotSupported
        case general
    }

    nonisolated static let maxImagePixelDimension = 1_024

    private(set) var phase: Phase = .idle
    private(set) var selectedProfileID: UUID?
    private(set) var selectedPresetID: UUID?
    private(set) var selectedTagIDs: Set<UUID> = []
    private(set) var normalizedImageData: Data?

    /// 尚未规整的原始待处理图片字节；压缩完成后立即释放，避免未压缩大原图常驻内存。
    private var pendingSourceImageData: Data?
    private let llm: LLMSettingsModel
    private let tagCatalog: any TagCatalogQuerying
    private let imageNormalizer: ImageNormalizer
    private var activeRunID: UUID?
    private var analysisTask: Task<Void, Never>?

    init(
        sourceImageData: Data,
        isPreNormalized: Bool = false,
        llm: LLMSettingsModel,
        tagCatalog: any TagCatalogQuerying,
        imageNormalizer: @escaping ImageNormalizer = { data, maxDimension in
            await ReferenceImageNormalizer.normalizePickedImageData(
                data,
                maxPixelDimension: maxDimension
            )
        }
    ) {
        if isPreNormalized && !sourceImageData.isEmpty {
            self.normalizedImageData = sourceImageData
            self.pendingSourceImageData = nil
        } else {
            self.normalizedImageData = nil
            self.pendingSourceImageData = sourceImageData.isEmpty ? nil : sourceImageData
        }
        self.llm = llm
        self.tagCatalog = tagCatalog
        self.imageNormalizer = imageNormalizer
        self.selectedProfileID = llm.resolvedVisionProfile?.id
    }

    var hasPendingRawSourceImage: Bool {
        pendingSourceImageData != nil
    }

    var availableProfiles: [LLMProfile] {
        llm.profiles
    }

    var activeProfile: LLMProfile? {
        if let selectedProfileID,
            let matched = llm.profiles.first(where: { $0.id == selectedProfileID })
        {
            return matched
        }
        return llm.resolvedVisionProfile
    }

    var img2PromptPresets: [AIPromptPreset] {
        llm.img2PromptPresets
    }

    var activePreset: AIPromptPreset? {
        guard let selectedPresetID else { return nil }
        return llm.img2PromptPresets.first { $0.id == selectedPresetID }
    }

    var activeTemplateTitle: String {
        activePreset?.name ?? String(localized: "默认 Danbooru")
    }

    var activeSystemPrompt: String {
        if let activePreset {
            return activePreset.systemPrompt
        }
        return llm.effectiveSystemPrompt(for: .img2Prompt)
    }

    var candidates: [Img2PromptTagCandidate] {
        if case .ready(let list) = phase {
            return list
        }
        return []
    }

    var selectedCandidates: [Img2PromptTagCandidate] {
        candidates.filter { selectedTagIDs.contains($0.id) }
    }

    var selectedDisplayTags: [String] {
        selectedCandidates.map(\.displayTag)
    }

    var composedPromptString: String {
        Img2PromptTagCalibrator.joinSelectedTags(selectedCandidates)
    }

    var hasCatalogMatchedCandidates: Bool {
        candidates.contains(where: \.isCatalogMatched)
    }

    var hasUnmatchedCandidates: Bool {
        candidates.contains { !$0.isCatalogMatched }
    }

    var isAllSelected: Bool {
        !candidates.isEmpty && selectedTagIDs.count == candidates.count
    }

    var isCatalogMatchedOnlySelected: Bool {
        let matchedIDs = Set(candidates.filter(\.isCatalogMatched).map(\.id))
        return !matchedIDs.isEmpty && selectedTagIDs == matchedIDs
    }

    var isRunning: Bool {
        phase.isRunning
    }

    var canApply: Bool {
        !selectedCandidates.isEmpty && !isRunning
    }

    var displayThumbnailData: Data {
        if let normalizedImageData, !normalizedImageData.isEmpty {
            return normalizedImageData
        }
        return pendingSourceImageData ?? Data()
    }

    func startIfNeeded() {
        guard phase == .idle else { return }
        startAnalysis()
    }

    func retry() {
        startAnalysis()
    }

    func selectProfile(_ profileID: UUID) {
        guard llm.profiles.contains(where: { $0.id == profileID }) else { return }
        if selectedProfileID == profileID && !phase.isFailed && phase != .idle {
            return
        }
        selectedProfileID = profileID
        startAnalysis()
    }

    func selectPreset(_ presetID: UUID?) {
        if let presetID, !llm.img2PromptPresets.contains(where: { $0.id == presetID }) {
            return
        }
        if selectedPresetID == presetID && !phase.isFailed && phase != .idle {
            return
        }
        selectedPresetID = presetID
        startAnalysis()
    }

    func toggleTag(_ id: UUID) {
        if selectedTagIDs.contains(id) {
            selectedTagIDs.remove(id)
        } else if candidates.contains(where: { $0.id == id }) {
            selectedTagIDs.insert(id)
        }
    }

    func selectAll() {
        selectedTagIDs = Set(candidates.map(\.id))
    }

    func selectCatalogMatchedOnly() {
        selectedTagIDs = Set(candidates.filter(\.isCatalogMatched).map(\.id))
    }

    func clearSelection() {
        selectedTagIDs.removeAll()
    }

    func cancel() {
        activeRunID = nil
        analysisTask?.cancel()
        analysisTask = nil
        if phase.isRunning {
            phase = .idle
        }
    }

    /// 将反推确认后的标签按「替换」或「去重追加」规则合并进目标提示词。
    static func mergedPrompt(existing: String, incoming: String, replace: Bool) -> String {
        let trimmedIncoming = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedIncoming.isEmpty else { return existing }

        let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if replace || trimmedExisting.isEmpty {
            return trimmedIncoming
        }

        let existingTokens = PromptTagHelper.splitTokens(from: existing)
        var existingKeys = Set(
            existingTokens.map { GRDBTagCatalogRepository.normalizeCanonicalTag($0) }
                .filter { !$0.isEmpty }
        )

        var appendedTokens: [String] = []
        for token in PromptTagHelper.splitTokens(from: trimmedIncoming) {
            let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedToken.isEmpty else { continue }
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(trimmedToken)
            let dedupKey = key.isEmpty ? trimmedToken.lowercased() : key
            if existingKeys.insert(dedupKey).inserted {
                appendedTokens.append(trimmedToken)
            }
        }

        guard !appendedTokens.isEmpty else { return existing }

        var base = trimmedExisting
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        let suffix = appendedTokens.joined(separator: ", ")
        return base.isEmpty ? suffix : "\(base), \(suffix)"
    }

    func startAnalysis() {
        analysisTask?.cancel()
        let runID = UUID()
        activeRunID = runID

        let hasCachedImage = normalizedImageData.map { !$0.isEmpty } ?? false
        let hasPendingRawImage = pendingSourceImageData.map { !$0.isEmpty } ?? false
        guard hasCachedImage || hasPendingRawImage else {
            phase = .failed(
                message: APIErrorMessage.message(forLLMError: .emptyImageData),
                kind: .general
            )
            return
        }

        let preferredProfileID = selectedProfileID
        guard llm.activeVisionCredentials(preferredProfileID: preferredProfileID) != nil else {
            phase = .failed(
                message: String(localized: "尚未配置可用的 AI 模型，请先前往设置添加"),
                kind: .unconfiguredLLM
            )
            return
        }

        let systemPrompt = activeSystemPrompt
        phase = hasCachedImage ? .analyzing(runID: runID) : .preparingImage
        analysisTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runAnalysisPipeline(
                runID: runID,
                preferredProfileID: preferredProfileID,
                systemPrompt: systemPrompt
            )
        }
    }

    private func runAnalysisPipeline(
        runID: UUID,
        preferredProfileID: UUID?,
        systemPrompt: String
    ) async {
        // 1. 压缩并缓存待上传图像（<= 1024px），完成后立即释放原始大图引用；切模板/切模型重跑直接复用零重复转码
        let preparedData: Data
        if let cached = normalizedImageData, !cached.isEmpty {
            preparedData = cached
        } else if let rawSource = pendingSourceImageData, !rawSource.isEmpty {
            phase = .preparingImage
            let normalized = await imageNormalizer(rawSource, Self.maxImagePixelDimension)
            guard !Task.isCancelled, activeRunID == runID else { return }
            guard let normalized, !normalized.isEmpty else {
                phase = .failed(
                    message: APIErrorMessage.message(forLLMError: .emptyImageData),
                    kind: .general
                )
                analysisTask = nil
                return
            }
            normalizedImageData = normalized
            pendingSourceImageData = nil
            preparedData = normalized
        } else {
            phase = .failed(
                message: APIErrorMessage.message(forLLMError: .emptyImageData),
                kind: .general
            )
            analysisTask = nil
            return
        }

        // 2. 多模态 LLM 视觉反推
        phase = .analyzing(runID: runID)
        let rawPrompt: String
        do {
            rawPrompt = try await llm.reversePrompt(
                from: LLMImageInput(data: preparedData, detail: .auto),
                preferredProfileID: preferredProfileID,
                systemPrompt: systemPrompt
            )
        } catch let error {
            guard !Task.isCancelled, activeRunID == runID else { return }
            switch error {
            case .cancelled:
                break
            case .missingAPIKey, .missingModel:
                phase = .failed(
                    message: APIErrorMessage.message(forLLMError: error),
                    kind: .unconfiguredLLM
                )
            case .visionNotSupported:
                phase = .failed(
                    message: APIErrorMessage.message(forLLMError: error),
                    kind: .visionNotSupported
                )
            default:
                phase = .failed(
                    message: APIErrorMessage.message(forLLMError: error),
                    kind: .general
                )
            }
            analysisTask = nil
            return
        }

        // 3. 本地词库 O(1) 批量校准与中文释义装配
        guard !Task.isCancelled, activeRunID == runID else { return }
        phase = .calibrating(runID: runID)
        let calibrated = await Img2PromptTagCalibrator.calibrate(
            rawPrompt: rawPrompt,
            using: tagCatalog
        )
        guard !Task.isCancelled, activeRunID == runID else { return }

        if calibrated.isEmpty {
            phase = .failed(
                message: String(localized: "模型未返回可识别的标签，请重试或切换模型"),
                kind: .general
            )
        } else {
            selectedTagIDs = Set(calibrated.map(\.id))
            phase = .ready(calibrated)
        }
        analysisTask = nil
    }
}
