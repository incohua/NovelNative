import NovelCore
import SwiftUI

/// 非阻塞生成队列管理半屏面板：展示当前生成任务与排队列表，支持单条取消、停止当前与全部停止。
struct GenerateQueueSheet: View {
    @Bindable var model: GenerateModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDismissingAfterStop = false

    private var listAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.22)
    }

    var body: some View {
        NavigationStack {
            Group {
                if !model.queue.isActive && !model.phase.isGenerating && !isDismissingAfterStop {
                    ContentUnavailableView {
                        Label("当前无生成任务", systemImage: AppSymbols.queued)
                    }
                    .transition(.opacity)
                } else {
                    List {
                        if let activeJob = model.queue.activeJob {
                            Section("进行中") {
                                activeJobRow(activeJob)
                            }
                        } else if model.phase.isGenerating || isDismissingAfterStop {
                            Section("进行中") {
                                processingFallbackRow
                            }
                        }

                        if !model.queue.queuedJobs.isEmpty {
                            Section("排队中 (\(model.queue.queuedJobs.count.formatted()))") {
                                ForEach(model.queue.queuedJobs) { job in
                                    queuedJobRow(job)
                                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                            Button("取消", systemImage: AppSymbols.close, role: .destructive) {
                                                withAnimation(listAnimation) {
                                                    model.cancelQueuedJob(id: job.id)
                                                }
                                            }
                                        }
                                }
                            }
                        }

                        Section {
                            Button(role: .destructive) {
                                isDismissingAfterStop = true
                                model.stopGeneration()
                                dismiss()
                            } label: {
                                Label("全部停止", systemImage: AppSymbols.stopSquare)
                            }
                            .accessibilityIdentifier(AccessibilityID.Generate.queueStopAllButton)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(listAnimation, value: model.queue.isActive || model.phase.isGenerating)
            .navigationTitle("生成队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: model.isGenerating) { _, isGenerating in
            if !isGenerating && !model.queue.isActive {
                isDismissingAfterStop = true
                dismiss()
            }
        }
    }

    private func activeJobRow(_ job: GenerationQueueJob) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)

            VStack(alignment: .leading, spacing: 4) {
                Text(job.promptPreview)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if let badge = job.recipeBadgeText {
                        Label(
                            badge,
                            systemImage: job.isComparison ? AppSymbols.compare : AppSymbols.stylePreset
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Text(activeCountText(for: job))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button("停止", role: .destructive) {
                withAnimation(listAnimation) {
                    model.stopCurrentGeneration()
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.Generate.stopButton)
        }
        .padding(.vertical, 2)
    }

    private var processingFallbackRow: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)

            Text("正在处理图像")
                .font(.subheadline.weight(.medium))

            Spacer(minLength: 8)

            Button("停止", role: .destructive) {
                model.stopGeneration()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .accessibilityIdentifier(AccessibilityID.Generate.stopButton)
        }
        .padding(.vertical, 2)
    }

    private func queuedJobRow(_ job: GenerationQueueJob) -> some View {
        HStack(spacing: 12) {
            Image(systemName: job.isComparison ? AppSymbols.compare : AppSymbols.queued)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 4) {
                Text(job.promptPreview)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if let badge = job.recipeBadgeText {
                        Text(badge)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text(job.isComparison ? "A/B 对比" : "\(job.expectedImageCount.formatted()) 张")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button("取消排队", systemImage: AppSymbols.close) {
                withAnimation(listAnimation) {
                    model.cancelQueuedJob(id: job.id)
                }
            }
            .labelStyle(.iconOnly)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private func activeCountText(for job: GenerationQueueJob) -> String {
        let completed = min(model.queue.activeJobCompletedImages, job.expectedImageCount)
        if job.isComparison {
            return "\(completed.formatted())/2"
        }
        if job.expectedImageCount > 1 {
            return "\(completed.formatted())/\(job.expectedImageCount.formatted())"
        }
        return NovelParameterLabels.modelTitle(job.model)
    }
}

#if DEBUG
    #Preview {
        GenerateQueueSheet(model: GenerateModel.preview())
    }
#endif
