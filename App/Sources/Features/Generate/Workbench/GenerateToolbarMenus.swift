import NovelCore
import SwiftUI

/// 生成页顶栏服务与余额菜单叶子视图：隔离 `subscription` 与 `isGenerating` 变化，避免整页重绘。
struct GenerateServerMenu: View {
    let model: GenerateModel
    let onOpenServerManagement: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            ForEach(model.settings.profiles) { profile in
                Toggle(
                    isOn: Binding(
                        get: { profile.id == model.settings.activeServerID },
                        set: { _ in model.selectServer(profile.id) }
                    )
                ) {
                    Text(profile.name)
                    if let subtitle = serverMenuSubtitle(for: profile) {
                        Text(subtitle)
                    }
                    Image(
                        systemName: profile.kind == .official ? AppSymbols.serverOfficial : AppSymbols.serverCustom
                    )
                }
            }

            Divider()

            Button("管理服务…", systemImage: AppSymbols.settings, action: onOpenServerManagement)
        } label: {
            serverChipLabel
        }
        .menuOrder(.fixed)
        .disabled(model.isGenerating)
        .opacity(model.isGenerating ? 0.4 : 1.0)
        .accessibilityLabel(serverAccessibilityLabel)
        .accessibilityIdentifier(AccessibilityID.Generate.serverMenu)
    }

    private func serverMenuSubtitle(for profile: ServerProfile) -> String? {
        guard profile.id == model.settings.activeServerID, let subscription = model.settings.subscription else {
            return nil
        }
        let anlasText = subscription.totalAnlas.formatted()
        if let usagePercent = subscription.signedUsagePercent {
            return "\(anlasText) · V5 \(usagePercent)%"
        }
        return anlasText
    }

    private var serverChipLabel: some View {
        let symbolName = model.settings.isOfficialSelected ? AppSymbols.serverOfficial : AppSymbols.serverCustom
        return HStack(spacing: 5) {
            if let subscription = model.settings.subscription {
                if let usagePercent = subscription.signedUsagePercent,
                    let progress = subscription.usage?.clampedPercent
                {
                    QuotaRingView(
                        signedPercent: usagePercent,
                        clampedPercent: progress,
                        style: .compact
                    )
                } else {
                    Image(systemName: symbolName)
                        .font(.caption.weight(model.settings.isOfficialSelected ? .bold : .semibold))
                        .foregroundStyle(Color.primary)
                }

                Text(subscription.totalAnlas.formatted())
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .animation(
                        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.22),
                        value: subscription.totalAnlas
                    )
            } else {
                Image(systemName: symbolName)
                    .font(.caption.weight(model.settings.isOfficialSelected ? .bold : .semibold))
                    .foregroundStyle(Color.primary)

                if model.settings.isOfficialSelected {
                    Text("官方")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Text(compactCustomServerName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }

            Image(systemName: AppSymbols.chevronDown)
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color(.secondaryLabel))
        }
    }

    private var compactCustomServerName: String {
        let name = model.settings.activeProfile.name
        guard name.count > 8 else { return name }
        return "\(name.prefix(7))…"
    }

    private var serverAccessibilityLabel: String {
        let serviceName =
            model.settings.isOfficialSelected
            ? String(localized: "NovelAI 官方")
            : model.settings.activeProfile.name
        if let subscription = model.settings.subscription {
            let anlasText = subscription.totalAnlas.formatted()
            if let usagePercent = subscription.signedUsagePercent {
                return String(localized: "当前服务 \(serviceName)，剩余 \(anlasText) 点，V5 额度 \(usagePercent)%，切换服务")
            }
            return String(localized: "当前服务 \(serviceName)，剩余 \(anlasText) 点，切换服务")
        }
        return String(localized: "当前服务 \(serviceName)，切换服务")
    }
}

/// 生成页顶栏模型与数据集模式菜单叶子视图：隔离 `selectedModel`、`datasetMode` 与 `isMediumEffort` 观察订阅。
struct GenerateModelMenu: View {
    @Bindable var model: GenerateModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var subtleControlAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2)
    }

    var body: some View {
        Menu {
            ForEach(NovelParameterLabels.primaryModels, id: \.rawIdentifier) { candidate in
                modelMenuButton(for: candidate)
            }

            Picker("模式", selection: $model.datasetMode) {
                Label("Anime", systemImage: AppSymbols.animeMode).tag(PromptDatasetMode.standard)
                Label("Furry", systemImage: AppSymbols.furryMode).tag(PromptDatasetMode.furry)
                Label("Background", systemImage: AppSymbols.backgroundMode).tag(PromptDatasetMode.background)
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(NovelParameterLabels.modelTitle(model.selectedModel))
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                if let badgeTitle = combinedModelBadgeTitle {
                    modeChip(badgeTitle)
                }
                Image(systemName: AppSymbols.chevronDown)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(.secondaryLabel))
            }
            .animation(subtleControlAnimation, value: combinedModelBadgeTitle)
        }
        .menuOrder(.fixed)
        .accessibilityLabel(modelAccessibilityLabel)
        .accessibilityIdentifier(AccessibilityID.Generate.modelMenu)
    }

    private var combinedModelBadgeTitle: String? {
        var parts: [String] = []
        if model.isMediumEffort {
            parts.append("Medium")
        }
        switch model.datasetMode {
        case .standard:
            break
        case .furry:
            parts.append("Furry")
        case .background:
            parts.append("BG")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var modelAccessibilityLabel: String {
        let title = NovelParameterLabels.fullModelTitle(
            model.selectedModel,
            datasetMode: model.datasetMode
        )
        return String(localized: "模型 \(title)")
    }

    private func modeChip(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14), in: .capsule)
            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
    }

    private func modelMenuButton(for candidate: NovelImageModel) -> some View {
        let symbolName = candidate.isV5Family ? AppSymbols.sparkleSingle : AppSymbols.sparkles

        return Toggle(
            isOn: Binding(
                get: { candidate == model.selectedModel.pickerRepresentative },
                set: { _ in model.selectModel(candidate) }
            )
        ) {
            Label(NovelParameterLabels.modelTitle(candidate), systemImage: symbolName)
        }
    }
}

/// 顶栏分享当前成图按钮叶子视图。
struct GenerateShareToolbarButton: View {
    let model: GenerateModel

    var body: some View {
        if let selectedImage = model.phase.selectedImage {
            let shareItem = GeneratedImageShareItem(
                image: selectedImage,
                fallbackFormat: model.outputFormat
            )
            ShareLink(item: shareItem, preview: SharePreview("NovelNative")) {
                Label("分享", systemImage: AppSymbols.share)
            }
            .accessibilityIdentifier(AccessibilityID.Generate.shareButton)
        }
    }
}

/// 顶栏「更多」操作菜单叶子视图。
struct GenerateMoreActionsMenuButton: View {
    let model: GenerateModel
    let onOpenEnhance: () -> Void
    let onOpenInpaint: () -> Void
    let onOpenSketchCanvas: () -> Void
    let onGenerateVariations: () -> Void
    let onOpenRefine: () -> Void
    var onLocalUpscale: (() -> Void)? = nil
    var onSaveStylePreset: (() -> Void)? = nil
    var onImg2Prompt: (() -> Void)? = nil
    let onSaveToPhotos: () -> Void

    var body: some View {
        Menu("更多", systemImage: AppSymbols.more) {
            GenerateArtworkMenuContent(
                model: model,
                onOpenEnhance: onOpenEnhance,
                onOpenInpaint: onOpenInpaint,
                onOpenSketchCanvas: onOpenSketchCanvas,
                onGenerateVariations: onGenerateVariations,
                onOpenRefine: onOpenRefine,
                onLocalUpscale: onLocalUpscale,
                onSaveStylePreset: onSaveStylePreset,
                onImg2Prompt: onImg2Prompt,
                onSaveToPhotos: onSaveToPhotos
            )
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier(AccessibilityID.Generate.moreActionsMenu)
    }
}

#if DEBUG
    #Preview("浅色") {
        let model = GenerateModel.preview()
        NavigationStack {
            Color(.systemGroupedBackground)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        GenerateServerMenu(model: model, onOpenServerManagement: {})
                    }
                    ToolbarItem(placement: .principal) {
                        GenerateModelMenu(model: model)
                    }
                }
        }
        .preferredColorScheme(.light)
    }

    #Preview("深色") {
        let model = GenerateModel.preview()
        NavigationStack {
            Color(.systemGroupedBackground)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        GenerateServerMenu(model: model, onOpenServerManagement: {})
                    }
                    ToolbarItem(placement: .principal) {
                        GenerateModelMenu(model: model)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
#endif
