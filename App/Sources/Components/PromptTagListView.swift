import NovelCore
import SwiftUI
import UIKit

/// 可复用的提示词双语标签芯片流：点任意芯片弹出编辑浮层，支持行内修改文本、实时中文译文预览、权重步进、重置、临时禁用、删除与长按拖拽排序。
struct PromptTagListView: View {
    let prompt: String
    let placeholder: String
    let weightStyle: PromptWeightStyle
    let tagCatalog: any TagCatalogQuerying
    var isEmbeddedInForm = false
    var contentInsets: UIEdgeInsets = .zero
    let onUpdateTag: (Int, String) -> Void
    let onAdjustWeight: (Int, Int) -> Void
    let onResetWeight: (Int) -> Void
    let onToggleDisabled: (Int) -> Void
    let onRemoveTag: (Int) -> Void
    let onMoveTag: (Int, Int) -> Void
    var onPopoverPresentedChange: ((Bool) -> Void)?

    @State private var translations: [String: String] = [:]

    var body: some View {
        let tokens = PromptTagParser.parse(prompt)
        let identifiedTokens = Self.identify(tokens)
        let lookupKeys = tokens.map(\.text)
        let renderItems = identifiedTokens.map { item -> PromptTagChipRenderItem in
            let token = item.token
            let badge = Self.badgeText(for: token.emphasis)
            let normalizedKey = GRDBTagCatalogRepository.normalizeCanonicalTag(token.text)
            let rawTranslation = translations[normalizedKey]
            let translation = (rawTranslation?.isEmpty == false && rawTranslation != token.text) ? rawTranslation : nil
            return PromptTagChipRenderItem(
                identified: item,
                translation: translation,
                badge: badge,
                accessibilityLabel: Self.accessibilityLabel(
                    for: token.text,
                    translation: translation,
                    badge: badge,
                    isDisabled: token.isDisabled
                )
            )
        }

        Group {
            if renderItems.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(.placeholderText))
                    .frame(maxWidth: .infinity, maxHeight: isEmbeddedInForm ? nil : .infinity, alignment: .topLeading)
                    .padding(
                        EdgeInsets(
                            top: contentInsets.top,
                            leading: contentInsets.left,
                            bottom: contentInsets.bottom,
                            trailing: contentInsets.right
                        )
                    )
                    .transition(.opacity)
            } else {
                PromptTagCollectionView(
                    items: renderItems,
                    weightStyle: weightStyle,
                    tagCatalog: tagCatalog,
                    isEmbeddedInForm: isEmbeddedInForm,
                    contentInsets: contentInsets,
                    onUpdateTag: onUpdateTag,
                    onAdjustWeight: onAdjustWeight,
                    onResetWeight: onResetWeight,
                    onToggleDisabled: onToggleDisabled,
                    onRemoveTag: onRemoveTag,
                    onMoveTag: onMoveTag,
                    onPopoverPresentedChange: onPopoverPresentedChange
                )
                .frame(maxWidth: .infinity, maxHeight: isEmbeddedInForm ? nil : .infinity, alignment: .topLeading)
            }
        }
        .task(id: lookupKeys) {
            guard !lookupKeys.isEmpty else {
                translations = [:]
                return
            }
            let lookedUp = await tagCatalog.lookupTranslations(for: lookupKeys)
            guard !Task.isCancelled else { return }
            translations = lookedUp
        }
        .onDisappear {
            onPopoverPresentedChange?(false)
        }
    }

    static func normalizedIdentityKey(for text: String) -> String {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? text : normalized
    }

    static func identify(_ tokens: [PromptTagToken]) -> [IdentifiedPromptTag] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(tokens.count)
        return tokens.enumerated().map { index, token in
            let key = normalizedIdentityKey(for: token.text)
            let occurrence = counts[key, default: 0]
            counts[key] = occurrence + 1
            return IdentifiedPromptTag(
                id: IdentifiedPromptTag.ID(key: key, occurrence: occurrence),
                index: index,
                token: token
            )
        }
    }

    /// 计算将 `fromIndex` 拖拽移动到 `toIndex` 后该词条的新身份（处理同名重复标签跨过同类项时 `occurrence` 的递增/递减）。
    static func reorderedIdentity(
        in items: [IdentifiedPromptTag],
        movingFrom fromIndex: Int,
        to toIndex: Int
    ) -> IdentifiedPromptTag.ID? {
        guard items.indices.contains(fromIndex), items.indices.contains(toIndex) else {
            return nil
        }
        var keys = items.map(\.id.key)
        let movedKey = keys.remove(at: fromIndex)
        keys.insert(movedKey, at: toIndex)
        let occurrence = keys[..<toIndex].reduce(into: 0) { count, key in
            if key == movedKey {
                count += 1
            }
        }
        return IdentifiedPromptTag.ID(key: movedKey, occurrence: occurrence)
    }

    static func accessibilityLabel(
        for text: String,
        translation: String?,
        badge: String?,
        isDisabled: Bool = false
    ) -> String {
        var parts = [text]
        if let translation {
            parts.append(translation)
        }
        if let badge {
            parts.append(String(localized: "权重 \(badge)"))
        }
        if isDisabled {
            parts.append(String(localized: "已临时禁用"))
        }
        return parts.joined(separator: "，")
    }

    private static func badgeText(for emphasis: PromptEmphasis) -> String? {
        switch emphasis {
        case .none:
            return nil
        case .numeric(let weight):
            return "\(weight)"
        case .brackets(let layers):
            return layers > 0 ? "+\(layers)" : "−\(-layers)"
        }
    }
}

nonisolated struct IdentifiedPromptTag: Identifiable, Equatable, Sendable {
    nonisolated struct ID: Hashable, Sendable {
        let key: String
        let occurrence: Int
    }

    let id: ID
    let index: Int
    let token: PromptTagToken
}

struct TagEditPopoverView: View {
    let token: PromptTagToken
    let weightStyle: PromptWeightStyle
    let tagCatalog: any TagCatalogQuerying
    let onCommitText: (String) -> Void
    let onAdjustWeight: (Int) -> Void
    let onResetWeight: () -> Void
    let onToggleDisabled: () -> Void
    let onDelete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var editingText: String
    @State private var liveTranslation: String?
    @State private var didFinish = false

    private var popoverAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    init(
        token: PromptTagToken,
        weightStyle: PromptWeightStyle,
        tagCatalog: any TagCatalogQuerying,
        initialTranslation: String?,
        onCommitText: @escaping (String) -> Void,
        onAdjustWeight: @escaping (Int) -> Void,
        onResetWeight: @escaping () -> Void,
        onToggleDisabled: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.token = token
        self.weightStyle = weightStyle
        self.tagCatalog = tagCatalog
        self.onCommitText = onCommitText
        self.onAdjustWeight = onAdjustWeight
        self.onResetWeight = onResetWeight
        self.onToggleDisabled = onToggleDisabled
        self.onDelete = onDelete
        _editingText = State(initialValue: token.text)
        _liveTranslation = State(initialValue: initialTranslation)
    }

    var body: some View {
        let weightDisplayText = weightText(for: token.emphasis)
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("标签", text: $editingText)
                    .font(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
                    .onSubmit {
                        didFinish = true
                        commitEditedText(allowDeleteIfEmpty: true)
                        withAnimation(popoverAnimation) {
                            dismiss()
                        }
                    }

                if let liveTranslation, !liveTranslation.isEmpty {
                    Text(liveTranslation)
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(2)
                        .padding(.horizontal, 2)
                        .transition(.opacity)
                }
            }

            Stepper {
                Text(weightDisplayText)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(popoverAnimation, value: weightDisplayText)
            } onIncrement: {
                onAdjustWeight(1)
            } onDecrement: {
                onAdjustWeight(-1)
            }
            .accessibilityLabel("权重")

            HStack(spacing: 8) {
                Button {
                    onResetWeight()
                } label: {
                    Image(systemName: AppSymbols.undo)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(token.emphasis == .none ? Color(.tertiaryLabel) : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(AppPressButtonStyle.chip)
                .disabled(token.emphasis == .none)
                .accessibilityLabel("重置权重")

                Button {
                    onToggleDisabled()
                } label: {
                    Image(systemName: token.isDisabled ? AppSymbols.eye : AppSymbols.eyeSlash)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(token.isDisabled ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            token.isDisabled ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                            in: .capsule
                        )
                        .contentShape(.capsule)
                }
                .buttonStyle(AppPressButtonStyle.chip)
                .accessibilityLabel(token.isDisabled ? "启用标签" : "临时禁用")

                Button(role: .destructive) {
                    didFinish = true
                    onDelete()
                } label: {
                    Image(systemName: AppSymbols.delete)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.red)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Color.red.opacity(0.14), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(AppPressButtonStyle.chip)
                .accessibilityLabel("删除标签")
            }
        }
        .padding(16)
        .frame(width: 260)
        .task(id: editingText) {
            let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                withAnimation(popoverAnimation) {
                    liveTranslation = nil
                }
                return
            }
            let lookedUp = await tagCatalog.lookupTranslations(for: [trimmed])
            guard !Task.isCancelled else { return }
            let key = GRDBTagCatalogRepository.normalizeCanonicalTag(trimmed)
            let candidate = lookedUp[key]
            let nextTranslation = (candidate?.isEmpty == false && candidate != trimmed) ? candidate : nil
            withAnimation(popoverAnimation) {
                liveTranslation = nextTranslation
            }
        }
        .onDisappear {
            guard !didFinish else { return }
            commitEditedText(allowDeleteIfEmpty: true)
        }
    }

    private func commitEditedText(allowDeleteIfEmpty: Bool) {
        let trimmed = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard allowDeleteIfEmpty else { return }
            didFinish = true
            onCommitText("")
            return
        }
        guard trimmed != token.text else { return }
        onCommitText(trimmed)
    }

    private func weightText(for emphasis: PromptEmphasis) -> String {
        switch emphasis {
        case .numeric(let weight):
            return "\(weight)"
        case .brackets(let layers):
            if case .numeric = weightStyle {
                let converted = (pow(1.05, Double(layers)) * 10).rounded() / 10
                return converted.formatted(.number.precision(.fractionLength(1)))
            }
            return layers > 0
                ? String(localized: "+\(layers) 层")
                : String(localized: "−\(-layers) 层")
        case .none:
            if case .brackets = weightStyle {
                return String(localized: "0 层")
            }
            return "1.0"
        }
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var prompt = "1girl, 1.2::silver hair::, /*serafuku*/, blue eyes"
        PromptTagListView(
            prompt: prompt,
            placeholder: "输入画面描述或中文标签…",
            weightStyle: .numeric(allowsNegative: true),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            onUpdateTag: { index, newText in
                if let updated = PromptTagEditor.replacingText(prompt, tokenAt: index, with: newText) {
                    prompt = updated
                }
            },
            onAdjustWeight: { index, step in
                if let updated = PromptTagEditor.adjusting(
                    prompt,
                    tokenAt: index,
                    step: step,
                    style: .numeric(allowsNegative: true)
                ) {
                    prompt = updated
                }
            },
            onResetWeight: { index in
                if let updated = PromptTagEditor.resettingWeight(prompt, tokenAt: index) {
                    prompt = updated
                }
            },
            onToggleDisabled: { index in
                if let updated = PromptTagEditor.togglingDisabled(prompt, tokenAt: index) {
                    prompt = updated
                }
            },
            onRemoveTag: { index in
                if let updated = PromptTagEditor.removing(prompt, tokenAt: index) {
                    prompt = updated
                }
            },
            onMoveTag: { fromIndex, toIndex in
                if let updated = PromptTagEditor.moving(prompt, tokenAt: fromIndex, to: toIndex) {
                    prompt = updated
                }
            }
        )
        .padding()
    }
#endif
