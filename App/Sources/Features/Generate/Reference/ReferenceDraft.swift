import Foundation
import NovelCore

/// 单张精准参考图槽位状态（支持最多 16 张自由混搭，V5 与 V4.5 共享同一编辑器模型）。
nonisolated struct PreciseReferenceItem: Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var sourceImageData: Data
    var filename: String?
    var category: DirectorReference.BaseCategory
    var prefersSameOutfit: Bool
    var strength: Double
    var fidelity: Double
    var informationExtracted: Double
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        sourceImageData: Data,
        filename: String? = nil,
        category: DirectorReference.BaseCategory = .characterAndStyle,
        prefersSameOutfit: Bool? = nil,
        strength: Double = 1.0,
        fidelity: Double = 1.0,
        informationExtracted: Double = 1.0,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.sourceImageData = sourceImageData
        self.filename = filename
        self.category = category
        self.prefersSameOutfit = prefersSameOutfit ?? category.defaultPrefersSameOutfit
        self.strength = strength.isFinite ? strength : 1.0
        self.fidelity = fidelity.isFinite ? fidelity : 1.0
        self.informationExtracted = informationExtracted.isFinite ? min(max(informationExtracted, 0.0), 1.0) : 1.0
        self.isEnabled = isEnabled
    }

    func toDirectorReference(for model: NovelImageModel) -> DirectorReference {
        let kind = DirectorReference.Kind.resolved(
            category: category,
            prefersSameOutfit: prefersSameOutfit,
            for: model
        )
        return DirectorReference(
            imageData: sourceImageData,
            kind: kind,
            strength: strength,
            fidelity: fidelity,
            informationExtracted: informationExtracted,
            isEnabled: isEnabled
        )
    }

    func toDocumentEntry(for model: NovelImageModel, index: Int) -> PreciseReferenceEntry {
        let ref = toDirectorReference(for: model)
        let resolvedName = filename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFilename = (resolvedName.flatMap { $0.isEmpty ? nil : $0 }) ?? "reference_\(index + 1).png"
        return PreciseReferenceEntry(
            filename: safeFilename,
            enabled: isEnabled,
            reference: ref
        )
    }

    static func fromDocumentEntry(_ entry: PreciseReferenceEntry) -> PreciseReferenceItem {
        let ref = entry.reference
        return PreciseReferenceItem(
            sourceImageData: ref.imageData,
            filename: entry.filename,
            category: ref.kind.baseCategory,
            prefersSameOutfit: ref.kind.prefersSameOutfit,
            strength: ref.strength,
            fidelity: ref.fidelity,
            informationExtracted: ref.informationExtracted,
            isEnabled: entry.enabled
        )
    }
}

/// 参考图综合草稿状态（由 `GenerateModel` 持久持有，解耦「底图 img2img/重绘」与「参考图 Vibe/精准参考」）。
nonisolated struct ReferenceDraft: Equatable, Sendable {
    var mode: ReferenceMode = .vibe
    var img2imgSourceData: Data?
    var img2imgMaskData: Data?
    var img2imgStrength = 0.70
    var img2imgNoise = 0.0
    var img2imgColorCorrect = true

    var vibeItems: [VibeSourceItem] = []
    /// 多 Vibe（≥ 2 张）参考强度自动归一化开关。
    var normalizeVibeStrength = false

    /// 最多 16 张精准参考图（自由混搭角色 / 角色与画风 / 画风 / V5 服装）。
    var preciseItems: [PreciseReferenceItem] = []

    init(
        mode: ReferenceMode = .vibe,
        img2imgSourceData: Data? = nil,
        img2imgMaskData: Data? = nil,
        img2imgStrength: Double = 0.70,
        img2imgNoise: Double = 0.0,
        img2imgColorCorrect: Bool = true,
        vibeItems: [VibeSourceItem] = [],
        normalizeVibeStrength: Bool = false,
        preciseItems: [PreciseReferenceItem] = [],
        characterSourceData: Data? = nil,
        includeCharacterStyle: Bool = false,
        characterStrength: Double = 1.0,
        characterFidelity: Double = 1.0
    ) {
        self.mode = mode
        self.img2imgSourceData = img2imgSourceData
        self.img2imgMaskData = img2imgMaskData
        self.img2imgStrength = img2imgStrength
        self.img2imgNoise = img2imgNoise
        self.img2imgColorCorrect = img2imgColorCorrect
        self.vibeItems = vibeItems
        self.normalizeVibeStrength = normalizeVibeStrength
        if !preciseItems.isEmpty {
            self.preciseItems = preciseItems
        } else if let characterSourceData {
            let category: DirectorReference.BaseCategory = includeCharacterStyle ? .characterAndStyle : .character
            self.preciseItems = [
                PreciseReferenceItem(
                    sourceImageData: characterSourceData,
                    category: category,
                    strength: characterStrength,
                    fidelity: characterFidelity
                )
            ]
        } else {
            self.preciseItems = []
        }
    }

    /// 向后兼容首张精准参考图源字节访问器。
    var characterSourceData: Data? {
        get { preciseItems.first?.sourceImageData }
        set {
            if let newValue {
                if preciseItems.isEmpty {
                    preciseItems = [PreciseReferenceItem(sourceImageData: newValue, category: .character)]
                } else {
                    preciseItems[0].sourceImageData = newValue
                }
            } else {
                preciseItems.removeAll()
            }
        }
    }

    var hasEnabledPreciseReferences: Bool {
        preciseItems.contains(where: \.isEnabled)
    }

    var enabledPreciseReferenceCount: Int {
        preciseItems.filter(\.isEnabled).count
    }

    var hasActiveReference: Bool {
        img2imgSourceData != nil || !vibeItems.isEmpty || hasEnabledPreciseReferences
    }
}
