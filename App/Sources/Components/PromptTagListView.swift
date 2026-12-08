import NovelCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 可复用的提示词双语标签芯片流：点任意芯片弹出编辑浮层，支持行内修改文本、实时中文译文预览、权重步进、重置、临时禁用、删除与长按拖拽排序。
struct PromptTagListView: View {
    let prompt: String
    let placeholder: String
    let weightStyle: PromptWeightStyle
    let tagCatalog: any TagCatalogQuerying
    let onUpdateTag: (Int, String) -> Void
    let onAdjustWeight: (Int, Int) -> Void
    let onResetWeight: (Int) -> Void
    let onToggleDisabled: (Int) -> Void
    let onRemoveTag: (Int) -> Void
    let onMoveTag: (Int, Int) -> Void
    var onPopoverPresentedChange: ((Bool) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTagID: IdentifiedPromptTag.ID?
    @State private var draggedTagID: IdentifiedPromptTag.ID?
    @State private var translations: [String: String] = [:]
    @State private var weightStepFeedbackCount = 0
    @State private var resetFeedbackCount = 0
    @State private var toggleDisabledFeedbackCount = 0
    @State private var deleteFeedbackCount = 0
    @State private var moveFeedbackCount = 0

    private var chipAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var chipTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .scale(scale: 0.88).combined(with: .opacity)
    }

    var body: some View {
        let tokens = PromptTagParser.parse(prompt)
        let identifiedTokens = Self.identify(tokens)
        let lookupKeys = tokens.map(\.text)
        Group {
            if identifiedTokens.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(.placeholderText))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            } else {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(identifiedTokens) { item in
                        tagChip(item, in: tokens, items: identifiedTokens)
                            .transition(chipTransition)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .animation(chipAnimation, value: identifiedTokens)
        .sensoryFeedback(.impact(weight: .light), trigger: weightStepFeedbackCount)
        .sensoryFeedback(.selection, trigger: resetFeedbackCount)
        .sensoryFeedback(.selection, trigger: toggleDisabledFeedbackCount)
        .sensoryFeedback(.impact(weight: .light), trigger: deleteFeedbackCount)
        .sensoryFeedback(.selection, trigger: moveFeedbackCount)
        .task(id: lookupKeys) {
            guard !lookupKeys.isEmpty else {
                translations = [:]
                return
            }
            let lookedUp = await tagCatalog.lookupTranslations(for: lookupKeys)
            guard !Task.isCancelled else { return }
            translations = lookedUp
        }
        .onChange(of: identifiedTokens) { _, newItems in
            if let selectedTagID, !newItems.contains(where: { $0.id == selectedTagID }) {
                self.selectedTagID = nil
            }
            if let draggedTagID, !newItems.contains(where: { $0.id == draggedTagID }) {
                self.draggedTagID = nil
            }
        }
        .onChange(of: selectedTagID) { _, newValue in
            onPopoverPresentedChange?(newValue != nil)
        }
        .onDisappear {
            if selectedTagID != nil {
                selectedTagID = nil
            }
            if draggedTagID != nil {
                draggedTagID = nil
            }
            onPopoverPresentedChange?(false)
        }
    }

    private func tagChip(
        _ item: IdentifiedPromptTag,
        in tokens: [PromptTagToken],
        items: [IdentifiedPromptTag]
    ) -> some View {
        let token = item.token
        let index = item.index
        let isDisabled = token.isDisabled
        let badge = Self.badgeText(for: token.emphasis)
        let normalizedKey = GRDBTagCatalogRepository.normalizeCanonicalTag(token.text)
        let rawTranslation = translations[normalizedKey]
        let translation = (rawTranslation?.isEmpty == false && rawTranslation != token.text) ? rawTranslation : nil
        return Button {
            draggedTagID = nil
            // 先收起软键盘，避免键盘挤压屏幕下半区把锚定浮层顶偏
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            withAnimation(chipAnimation) {
                selectedTagID = item.id
            }
        } label: {
            HStack(spacing: 5) {
                if isDisabled {
                    Image(systemName: AppSymbols.eyeSlash)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                Text(token.text)
                    .font(.subheadline)
                    .foregroundStyle(isDisabled ? Color(.secondaryLabel) : Color.primary)
                    .strikethrough(isDisabled, color: Color(.tertiaryLabel))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let translation {
                    Text(translation)
                        .font(.caption)
                        .foregroundStyle(isDisabled ? Color(.tertiaryLabel) : Color(.secondaryLabel))
                        .strikethrough(isDisabled, color: Color(.tertiaryLabel))
                        .lineLimit(1)
                }
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .foregroundStyle(isDisabled ? Color(.tertiaryLabel) : Self.tint(for: token.emphasis))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                isDisabled ? Color(.quaternarySystemFill) : Self.fill(for: token.emphasis),
                in: .capsule
            )
            .overlay {
                if isDisabled {
                    Capsule()
                        .strokeBorder(Color(.separator), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(PromptTagChipButtonStyle(reduceMotion: reduceMotion))
        .opacity(draggedTagID == item.id ? 0.45 : 1)
        .geometryGroup()
        .contentShape(.dragPreview, .capsule)
        .onDrag {
            if selectedTagID != nil {
                selectedTagID = nil
            }
            draggedTagID = item.id
            return NSItemProvider(object: token.text as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: PromptTagDropDelegate(
                targetItem: item,
                items: items,
                draggedTagID: $draggedTagID,
                onMove: { fromIndex, toIndex in
                    moveFeedbackCount += 1
                    withAnimation(chipAnimation) {
                        onMoveTag(fromIndex, toIndex)
                    }
                }
            )
        )
        .accessibilityLabel(
            Self.accessibilityLabel(
                for: token.text,
                translation: translation,
                badge: badge,
                isDisabled: isDisabled
            )
        )
        .popover(
            isPresented: Binding(
                get: { selectedTagID == item.id },
                set: { isPresented in
                    if !isPresented, selectedTagID == item.id {
                        withAnimation(chipAnimation) {
                            selectedTagID = nil
                        }
                    }
                }
            )
        ) {
            TagEditPopoverView(
                token: token,
                weightStyle: weightStyle,
                tagCatalog: tagCatalog,
                initialTranslation: translation,
                onCommitText: { updatedText in
                    withAnimation(chipAnimation) {
                        if selectedTagID == item.id {
                            selectedTagID = nil
                        }
                        onUpdateTag(index, updatedText)
                    }
                },
                onAdjustWeight: { step in
                    weightStepFeedbackCount += 1
                    withAnimation(chipAnimation) {
                        onAdjustWeight(index, step)
                    }
                },
                onResetWeight: {
                    resetFeedbackCount += 1
                    withAnimation(chipAnimation) {
                        onResetWeight(index)
                    }
                },
                onToggleDisabled: {
                    toggleDisabledFeedbackCount += 1
                    withAnimation(chipAnimation) {
                        onToggleDisabled(index)
                    }
                },
                onDelete: {
                    deleteFeedbackCount += 1
                    withAnimation(chipAnimation) {
                        selectedTagID = nil
                        onRemoveTag(index)
                    }
                }
            )
            .presentationCompactAdaptation(.popover)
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

    private static func tint(for emphasis: PromptEmphasis) -> Color {
        switch direction(of: emphasis) {
        case .stronger: return Color.accentColor
        case .negative: return Color.red
        case .weaker, .neutral: return Color(.secondaryLabel)
        }
    }

    private static func fill(for emphasis: PromptEmphasis) -> Color {
        switch direction(of: emphasis) {
        case .stronger: return Color.accentColor.opacity(0.16)
        case .negative: return Color.red.opacity(0.14)
        case .weaker, .neutral: return Color(.tertiarySystemFill)
        }
    }

    private enum Direction {
        case neutral, stronger, weaker, negative
    }

    private static func direction(of emphasis: PromptEmphasis) -> Direction {
        switch emphasis {
        case .none:
            return .neutral
        case .brackets(let layers):
            return layers > 0 ? .stronger : .weaker
        case .numeric(let weight):
            if weight < 0 { return .negative }
            return weight > 1 ? .stronger : .weaker
        }
    }
}

struct IdentifiedPromptTag: Identifiable, Equatable {
    struct ID: Hashable {
        let key: String
        let occurrence: Int
    }

    let id: ID
    let index: Int
    let token: PromptTagToken
}

private struct PromptTagDropDelegate: DropDelegate {
    let targetItem: IdentifiedPromptTag
    let items: [IdentifiedPromptTag]
    @Binding var draggedTagID: IdentifiedPromptTag.ID?
    let onMove: (Int, Int) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedTagID, draggedTagID != targetItem.id else { return }
        guard let fromIndex = items.firstIndex(where: { $0.id == draggedTagID }) else { return }
        let toIndex = targetItem.index
        guard fromIndex != toIndex else { return }
        self.draggedTagID = PromptTagListView.reorderedIdentity(
            in: items,
            movingFrom: fromIndex,
            to: toIndex
        )
        onMove(fromIndex, toIndex)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedTagID = nil
        return true
    }
}

private struct TagEditPopoverView: View {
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
                    .contentTransition(reduceMotion ? .opacity : .numericText())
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
                .buttonStyle(PromptTagChipButtonStyle(reduceMotion: reduceMotion))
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
                .buttonStyle(PromptTagChipButtonStyle(reduceMotion: reduceMotion))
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
                .buttonStyle(PromptTagChipButtonStyle(reduceMotion: reduceMotion))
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

private struct PromptTagChipButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.94 : 1.0))
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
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
