import NovelCore
import SwiftUI

/// V4.5（5×5 离散网格，最多 6 位）与 V5（自由拖拽画布，最多 22 位）统一多角色编辑面板，
/// 采用原生 `Form` 分组样式，支持角色顺序调整、行内 `|` 语法一键导入与本地词库联想。
struct MultiCharacterSheet: View {
    private enum FocusedField: Hashable {
        case positive(UUID)
        case negative(UUID)

        var characterID: UUID {
            switch self {
            case .positive(let id), .negative(let id):
                return id
            }
        }

        var isPositive: Bool {
            if case .positive = self {
                return true
            }
            return false
        }
    }

    @Bindable var model: GenerateModel
    @State private var draft: MultiCharacterDraft
    @State private var pendingBasePromptAfterInlineImport: String?
    @State private var suggestions: [TagSuggestion] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var selectedDetent: PresentationDetent = .medium
    @State private var reorderFeedbackCount = 0
    @Namespace private var gridNamespace
    @FocusState private var focusedField: FocusedField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var suggestionAnimation: Animation {
        .easeOut(duration: 0.15)
    }

    private var autoPositionsBinding: Binding<Bool> {
        Binding(
            get: { draft.autoPositions },
            set: { newValue in
                withAnimation(transitionAnimation) {
                    draft.autoPositions = newValue
                }
            }
        )
    }

    private var canvasAspectRatio: Double {
        let dims = model.selectedResolution.dimensions
        guard dims.width > 0, dims.height > 0 else { return 2.0 / 3.0 }
        return Double(dims.width) / Double(dims.height)
    }

    private var inlineCharacterParseResult: InlineCharacterPromptParser.ParsedInlinePrompt? {
        guard pendingBasePromptAfterInlineImport == nil else { return nil }
        return InlineCharacterPromptParser.parse(model.positivePrompt)
    }

    init(model: GenerateModel) {
        self.model = model
        var initial = MultiCharacterDraft(
            characters: model.params.characterPrompts,
            autoPositions: model.params.autoCharacterPositions,
            model: model.selectedModel
        )
        if initial.characters.isEmpty {
            initial.addCharacter()
        }
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let parsed = inlineCharacterParseResult {
                    Section {
                        Button {
                            importFromInlinePrompt(parsed)
                        } label: {
                            Label(
                                "从「|」导入 \(parsed.characterPrompts.count.formatted()) 位角色",
                                systemImage: AppSymbols.characters
                            )
                        }
                    }
                }

                Section("站位") {
                    Toggle("自动站位", isOn: autoPositionsBinding)
                        .accessibilityIdentifier(AccessibilityID.MultiCharacter.autoPositionsToggle)

                    if !draft.autoPositions {
                        if draft.usesFreeformCoordinates {
                            FreeformCharacterCanvasView(
                                characters: Array(draft.characters.prefix(draft.maxCharacters)),
                                selectedCharacterID: draft.selectedCharacterID,
                                aspectRatio: canvasAspectRatio,
                                isDisabled: false,
                                onSelect: { id in
                                    selectCharacter(id: id)
                                },
                                onMove: { id, x, y in
                                    draft.assignFreeformPosition(id: id, x: x, y: y)
                                }
                            )
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .transition(.opacity)
                        } else {
                            VStack(spacing: 5) {
                                ForEach(0..<5, id: \.self) { row in
                                    HStack(spacing: 5) {
                                        ForEach(0..<5, id: \.self) { column in
                                            gridCellButton(column: column, row: row)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .transition(.opacity)
                        }
                    }
                }

                ForEach(Array(draft.characters.enumerated()), id: \.element.id) { index, character in
                    characterSection(index: index, characterID: character.id)
                }

                if draft.canAddCharacter {
                    Section {
                        Button(action: addCharacterSlot) {
                            HStack {
                                Label("添加角色", systemImage: AppSymbols.add)
                                Spacer()
                                FormAttachmentCountLabel(
                                    current: draft.characters.count,
                                    maximum: draft.maxCharacters
                                )
                            }
                        }
                        .accessibilityIdentifier(AccessibilityID.MultiCharacter.addCharacterButton)
                    }
                }
            }
            .navigationTitle("多角色")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: reorderFeedbackCount)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PromptSuggestionFloatingBar(
                    suggestions: suggestions,
                    onSelect: applyFocusedSuggestion,
                    isVisible: focusedField != nil && !suggestions.isEmpty
                )
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: closeWithoutSaving)
                        .accessibilityIdentifier(AccessibilityID.MultiCharacter.cancelButton)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: commitChanges)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(AccessibilityID.MultiCharacter.doneButton)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedField = nil
                    }
                }
            }
            .onChange(of: focusedField) { _, newValue in
                if let newValue {
                    if selectedDetent != .large {
                        selectedDetent = .large
                    }
                    withAnimation(transitionAnimation) {
                        draft.selectedCharacterID = newValue.characterID
                    }
                    scheduleFocusedSuggestions()
                } else {
                    suggestionTask?.cancel()
                    suggestionTask = nil
                    withAnimation(suggestionAnimation) {
                        suggestions = []
                    }
                }
            }
            .onChange(of: focusedFieldText) { _, _ in
                scheduleFocusedSuggestions()
            }
            .onDisappear {
                suggestionTask?.cancel()
                suggestionTask = nil
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private var focusedFieldText: String {
        guard let focusedField,
            let index = draft.characters.firstIndex(where: { $0.id == focusedField.characterID })
        else {
            return ""
        }
        return focusedField.isPositive
            ? draft.characters[index].prompt
            : draft.characters[index].negativePrompt
    }

    private func gridCellButton(column: Int, row: Int) -> some View {
        let activeCharacters = Array(draft.characters.prefix(draft.maxCharacters))
        let occupantIndex = activeCharacters.firstIndex { item in
            let cell = MultiCharacterDraft.gridCell(for: item.center)
            return cell.column == column && cell.row == row
        }
        let isSelectedOccupant: Bool = {
            guard let occupantIndex else { return false }
            return activeCharacters[occupantIndex].id == draft.selectedCharacterID
        }()

        return Button {
            assignGridPosition(column: column, row: row)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        occupantIndex != nil && !isSelectedOccupant
                            ? Color(.secondarySystemFill)
                            : Color(.tertiarySystemFill)
                    )

                if isSelectedOccupant {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor)
                        .matchedGeometryEffect(
                            id: reduceMotion
                                ? AnyHashable("slot-\(column)-\(row)")
                                : AnyHashable("selected-character-slot"),
                            in: gridNamespace
                        )
                }

                if let occupantIndex {
                    Text((occupantIndex + 1).formatted())
                        .font(.subheadline.bold())
                        .foregroundStyle(isSelectedOccupant ? .white : .primary)
                }
            }
            .frame(maxWidth: 44, minHeight: 42)
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .disabled(draft.autoPositions)
        .accessibilityLabel(gridCellAccessibilityLabel(column: column, row: row))
        .accessibilityValue(
            occupantIndex.map { String(localized: "角色 \(($0 + 1).formatted())") }
                ?? String(localized: "空位")
        )
        .accessibilityAddTraits(isSelectedOccupant ? .isSelected : [])
    }

    private func gridCellAccessibilityLabel(column: Int, row: Int) -> String {
        let letters = ["A", "B", "C", "D", "E"]
        let code = "\(letters[min(max(column, 0), 4)])\(row + 1)"
        return String(localized: "网格 \(code)，第 \((row + 1).formatted()) 行第 \((column + 1).formatted()) 列")
    }

    @ViewBuilder
    private func characterSection(index: Int, characterID: UUID) -> some View {
        if let itemIndex = draft.characters.firstIndex(where: { $0.id == characterID }) {
            let isSelected = draft.selectedCharacterID == characterID
            let isOverLimit = draft.isOverModelLimit(at: index)
            let posLabel = draft.positionLabel(for: draft.characters[itemIndex].center)

            Section {
                HStack(spacing: 8) {
                    Button {
                        selectCharacter(id: characterID)
                    } label: {
                        HStack(spacing: 8) {
                            Text((index + 1).formatted())
                                .font(.caption.bold())
                                .monospacedDigit()
                                .foregroundStyle(isSelected && !isOverLimit ? .white : .primary)
                                .frame(width: 22, height: 22)
                                .background(
                                    isSelected && !isOverLimit ? Color.accentColor : Color(.tertiarySystemFill),
                                    in: .circle
                                )

                            Text("角色 \((index + 1).formatted())")
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)

                            if isOverLimit {
                                Text("超出上限")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(Color.orange.opacity(0.14), in: .capsule)
                            } else if !draft.autoPositions {
                                Text(posLabel)
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                                    .background(Color(.tertiarySystemFill), in: .capsule)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if draft.characters.count > 1 {
                        Menu {
                            Button("上移", systemImage: AppSymbols.chevronUp) {
                                moveCharacter(id: characterID, by: -1)
                            }
                            .disabled(index == 0)

                            Button("下移", systemImage: AppSymbols.chevronDown) {
                                moveCharacter(id: characterID, by: 1)
                            }
                            .disabled(index >= draft.characters.count - 1)

                            Divider()

                            Button("删除角色", systemImage: AppSymbols.delete, role: .destructive) {
                                removeCharacter(id: characterID)
                            }
                        } label: {
                            Image(systemName: AppSymbols.more)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(.secondaryLabel))
                                .frame(width: 28, height: 28)
                                .background(Color(.tertiarySystemFill), in: .circle)
                                .contentShape(Circle().inset(by: -8))
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle().inset(by: -8))
                        .menuOrder(.fixed)
                        .accessibilityLabel("更多角色操作")
                    } else {
                        FormAttachmentRemoveButton(accessibilityLabel: "删除角色") {
                            removeCharacter(id: characterID)
                        }
                    }
                }

                TextField("角色提示词", text: characterPromptBinding(for: characterID), axis: .vertical)
                    .lineLimit(2...6)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .positive(characterID))

                TextField("负向提示词", text: characterNegativePromptBinding(for: characterID), axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .negative(characterID))
            }
            .opacity(isOverLimit ? 0.58 : 1.0)
        }
    }

    private func characterPromptBinding(for characterID: UUID) -> Binding<String> {
        Binding(
            get: {
                guard let idx = draft.characters.firstIndex(where: { $0.id == characterID }) else {
                    return ""
                }
                return draft.characters[idx].prompt
            },
            set: { newValue in
                guard let idx = draft.characters.firstIndex(where: { $0.id == characterID }) else {
                    return
                }
                draft.characters[idx].prompt = newValue
            }
        )
    }

    private func characterNegativePromptBinding(for characterID: UUID) -> Binding<String> {
        Binding(
            get: {
                guard let idx = draft.characters.firstIndex(where: { $0.id == characterID }) else {
                    return ""
                }
                return draft.characters[idx].negativePrompt
            },
            set: { newValue in
                guard let idx = draft.characters.firstIndex(where: { $0.id == characterID }) else {
                    return
                }
                draft.characters[idx].negativePrompt = newValue
            }
        )
    }

    private func scheduleFocusedSuggestions() {
        suggestionTask?.cancel()
        guard let focusedField else {
            withAnimation(suggestionAnimation) {
                suggestions = []
            }
            return
        }
        let text = focusedFieldText
        let allowPrediction = focusedField.isPositive
        suggestionTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let items = await model.suggestAuxiliaryTags(for: text, allowPrediction: allowPrediction)
            guard !Task.isCancelled else { return }
            withAnimation(suggestionAnimation) {
                suggestions = items
            }
        }
    }

    private func applyFocusedSuggestion(_ item: TagSuggestion) {
        guard let focusedField,
            let index = draft.characters.firstIndex(where: { $0.id == focusedField.characterID })
        else {
            return
        }
        if focusedField.isPositive {
            draft.characters[index].prompt = PromptTagHelper.replacingTrailingFragment(
                in: draft.characters[index].prompt,
                with: item.insertionTag
            )
        } else {
            draft.characters[index].negativePrompt = PromptTagHelper.replacingTrailingFragment(
                in: draft.characters[index].negativePrompt,
                with: item.insertionTag
            )
        }
        scheduleFocusedSuggestions()
    }

    private func importFromInlinePrompt(_ parsed: InlineCharacterPromptParser.ParsedInlinePrompt) {
        withAnimation(transitionAnimation) {
            if draft.characters.count == 1,
                draft.characters[0].prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                draft.characters[0].negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                draft.characters = []
            }
            let remainingCapacity = max(0, draft.maxCharacters - draft.characters.count)
            let importedSlice = Array(parsed.characterPrompts.prefix(remainingCapacity))
            let overflowSlice = Array(parsed.characterPrompts.dropFirst(importedSlice.count))
            draft.importInlineCharacters(importedSlice)
            // 仅暂存待写回的基础提示词，点「完成」再提交；超上限的角色段保留在原文本中防静默丢失
            if overflowSlice.isEmpty {
                pendingBasePromptAfterInlineImport = parsed.basePrompt
            } else {
                let prefix = parsed.basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                let tail = overflowSlice.joined(separator: " | ")
                pendingBasePromptAfterInlineImport = prefix.isEmpty ? tail : "\(prefix) | \(tail)"
            }
        }
    }

    private func assignGridPosition(column: Int, row: Int) {
        withAnimation(transitionAnimation) {
            draft.assignGridPosition(column: column, row: row)
        }
    }

    private func selectCharacter(id characterID: UUID) {
        withAnimation(transitionAnimation) {
            draft.selectedCharacterID = characterID
        }
    }

    private func moveCharacter(id characterID: UUID, by offset: Int) {
        withAnimation(transitionAnimation) {
            if draft.moveCharacter(id: characterID, by: offset) {
                reorderFeedbackCount += 1
            }
        }
    }

    private func addCharacterSlot() {
        withAnimation(transitionAnimation) {
            draft.addCharacter()
        }
    }

    private func removeCharacter(id characterID: UUID) {
        if focusedField?.characterID == characterID {
            focusedField = nil
        }
        withAnimation(transitionAnimation) {
            draft.removeCharacter(id: characterID)
        }
    }

    private func closeWithoutSaving() {
        focusedField = nil
        dismiss()
    }

    private func commitChanges() {
        focusedField = nil
        let cleaned = draft.characters.filter {
            !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let pendingBasePromptAfterInlineImport {
            model.positivePrompt = pendingBasePromptAfterInlineImport
        }
        model.params.characterPrompts = cleaned
        model.params.autoCharacterPositions = draft.autoPositions
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let generate = GenerateModel.preview()
        generate.params.model = .v5Full
        generate.params.characterPrompts = [
            CharacterPrompt(prompt: "girl, silver hair, white dress", center: PromptCoordinates(x: 0.28, y: 0.45)),
            CharacterPrompt(prompt: "girl, long black hair, red ribbon", center: PromptCoordinates(x: 0.72, y: 0.56)),
        ]
        return MultiCharacterSheet(model: generate)
    }
#endif
