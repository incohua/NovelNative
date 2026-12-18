import SwiftUI

/// 编辑时临时输入自然语言改写要求的半屏弹窗（支持最近 5 条快捷复用，执行后沿用原编辑框粒子动画与单步撤销）。
struct CustomAIInstructionSheet: View {
    let recentInstructions: [String]
    let onClearRecent: (() -> Void)?
    let onExecute: (String) -> Void

    @State private var instruction = ""
    @State private var selectedDetent: PresentationDetent = .medium
    @FocusState private var isInputFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedInstruction: String {
        instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canExecute: Bool {
        !trimmedInstruction.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "例如：把背景改成雨夜霓虹、保留构图换水手服…",
                        text: $instruction,
                        axis: .vertical
                    )
                    .lineLimit(3...8)
                    .focused($isInputFocused)
                }

                if !recentInstructions.isEmpty {
                    Section {
                        FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                            ForEach(recentInstructions, id: \.self) { item in
                                Button {
                                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                                        instruction = item
                                    }
                                    isInputFocused = true
                                } label: {
                                    Text(item)
                                        .font(.footnote)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color(.tertiarySystemFill), in: .capsule)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        HStack {
                            Text("最近使用")
                            Spacer()
                            if let onClearRecent {
                                Button("清空", action: onClearRecent)
                                    .font(.caption)
                                    .textCase(nil)
                                    .contentShape(Rectangle().inset(by: -10))
                            }
                        }
                    }
                }
            }
            .navigationTitle("自定义指令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("执行", action: execute)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canExecute)
                }
            }
            .task {
                // 等待半屏弹窗转场稳定后再拉起焦点，避免与键盘动画首帧碰撞挤压输入区。
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled else { return }
                isInputFocused = true
            }
            .onChange(of: isInputFocused) { _, focused in
                if focused {
                    selectedDetent = .large
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private func execute() {
        let trimmed = trimmedInstruction
        guard !trimmed.isEmpty else { return }
        isInputFocused = false
        dismiss()
        onExecute(trimmed)
    }
}

#if DEBUG
    #Preview {
        CustomAIInstructionSheet(
            recentInstructions: [
                "把背景改成雨夜东京霓虹",
                "保留人物与构图，转为厚涂油画光影",
                "去掉背景杂物，聚焦半身特写",
            ],
            onClearRecent: {},
            onExecute: { _ in }
        )
    }
#endif
