import SwiftUI

/// 可搜索的远端可用 AI 模型 ID 选择面板。
struct LLMModelPickerSheet: View {
    let models: [String]
    let selectedModelID: String
    let onSelect: (String) -> Void

    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss

    private var filteredModels: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return models }
        return models.filter { $0.localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredModels.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ForEach(filteredModels, id: \.self) { modelID in
                        Button {
                            onSelect(modelID)
                            dismiss()
                        } label: {
                            HStack {
                                Text(modelID)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if modelID == selectedModelID {
                                    Image(systemName: AppSymbols.copied)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "筛选模型 ID"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
        .presentationSizing(.form)
    }
}

#Preview {
    LLMModelPickerSheet(
        models: ["deepseek-chat", "deepseek-reasoner", "gpt-4o-mini", "gemini-2.5-flash"],
        selectedModelID: "deepseek-chat",
        onSelect: { _ in }
    )
}
