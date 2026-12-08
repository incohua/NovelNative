import NovelCore
import SwiftUI

/// 提示词编辑态键盘上方中英联想与共现预测胶囊栏（支持一键展开为多行流式滚动面板，退出编辑或无候选时自动收起）。
struct GenerateKeyboardAccessoryView: View {
    @Bindable var model: GenerateModel
    var maxExpandedHeight: CGFloat = 200

    @State private var isExpanded = false
    @State private var isStripVisible: Bool
    @State private var displayedSuggestions: [TagSuggestion]
    @State private var displayedOfferStatus: CooccurrenceDataPackStatus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: GenerateModel, maxExpandedHeight: CGFloat = 200) {
        self.model = model
        self.maxExpandedHeight = maxExpandedHeight
        let initialHasContent = !model.tagSuggestions.isEmpty || model.showsCooccurrenceDownloadOffer
        _isStripVisible = State(initialValue: initialHasContent)
        _displayedSuggestions = State(initialValue: model.tagSuggestions)
        _displayedOfferStatus = State(
            initialValue: model.showsCooccurrenceDownloadOffer ? model.cooccurrencePackStatus : nil
        )
    }

    private var hasContent: Bool {
        !model.tagSuggestions.isEmpty || model.showsCooccurrenceDownloadOffer
    }

    private var visibilityAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    var body: some View {
        PromptSuggestionFloatingBar(
            suggestions: displayedSuggestions,
            cooccurrenceOfferStatus: displayedOfferStatus,
            onSelect: model.applyTagSuggestion,
            onTapCooccurrenceOffer: model.handleCooccurrenceOfferTap,
            isExpanded: $isExpanded,
            maxExpandedHeight: maxExpandedHeight,
            maxWidth: 640,
            isVisible: isStripVisible
        )
        .onAppear {
            syncAccessoryState(animated: false)
        }
        .onChange(of: model.isPromptEditing) { _, isEditing in
            if !isEditing {
                isExpanded = false
            }
        }
        .onChange(of: model.tagSuggestions) { _, _ in
            syncAccessoryState()
        }
        .onChange(of: model.showsCooccurrenceDownloadOffer) { _, _ in
            syncAccessoryState()
        }
        .onChange(of: model.cooccurrencePackStatus) { _, _ in
            syncAccessoryState()
        }
        .onDisappear {
            isExpanded = false
        }
    }

    private func syncAccessoryState(animated: Bool = true) {
        if hasContent {
            let nextSuggestions = model.tagSuggestions
            let nextOfferStatus = model.showsCooccurrenceDownloadOffer ? model.cooccurrencePackStatus : nil
            let shouldCollapse = nextSuggestions.isEmpty && isExpanded
            guard
                !isStripVisible
                    || displayedSuggestions != nextSuggestions
                    || displayedOfferStatus != nextOfferStatus
                    || shouldCollapse
            else {
                return
            }
            let update = {
                displayedSuggestions = nextSuggestions
                displayedOfferStatus = nextOfferStatus
                if shouldCollapse {
                    isExpanded = false
                }
                isStripVisible = true
            }
            if animated {
                withAnimation(visibilityAnimation, update)
            } else {
                update()
            }
        } else if isStripVisible {
            let update = {
                isStripVisible = false
                isExpanded = false
            }
            if animated {
                withAnimation(visibilityAnimation, update)
            } else {
                update()
            }
        }
    }
}

#if DEBUG
    #Preview {
        GenerateKeyboardAccessoryView(model: GenerateModel.preview())
            .padding(.vertical)
            .background(Color(.systemGroupedBackground))
    }
#endif
