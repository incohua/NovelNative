import NovelCore
import SwiftUI

/// 设置主页（D1）：单源 `NavigationStack`，Regular 宽居中收敛至舒适阅读宽度，改一处双端自动同步。
struct SettingsView: View {
    @Bindable var model: SettingsModel
    @State private var navigationPath: [SettingsDestination] = []
    @State private var containerWidth: CGFloat = 0
    @State private var isConfirmingClearStorage = false
    @State private var clearStorageFeedbackCount = 0
    @FocusState private var isTimeoutFieldFocused: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRegularLayout: Bool {
        horizontalSizeClass == .regular
    }

    private var regularHorizontalMargin: CGFloat? {
        guard isRegularLayout, containerWidth > 760 else { return nil }
        return max(20, ((containerWidth - 720) / 2).rounded())
    }

    private var displayedErrorMessage: String? {
        model.activeEditorDraft == nil ? model.errorMessage : nil
    }

    private var showsSubscriptionRow: Bool {
        model.hasSubscriptionMetrics
    }

    private var timeoutStepperBinding: Binding<Int> {
        Binding(
            get: { model.requestTimeoutSeconds },
            set: { newValue in
                isTimeoutFieldFocused = false
                withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                    model.requestTimeoutSeconds = newValue
                }
            }
        )
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                Section("账户与服务") {
                    if showsSubscriptionRow {
                        subscriptionRow
                            .transition(.opacity)
                    }

                    ForEach(model.profiles) { profile in
                        serverRow(for: profile)
                    }

                    Button(action: presentAddServer) {
                        Label("添加服务器", systemImage: AppSymbols.add)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.serverSection)

                Section("生成偏好") {
                    Toggle(isOn: $model.streamingEnabled) {
                        Label("流式预览", systemImage: AppSymbols.streaming)
                    }

                    Picker(selection: $model.defaultOutputFormat) {
                        Text("PNG").tag(ImageOutputFormat.png)
                        Text("WebP").tag(ImageOutputFormat.webp)
                    } label: {
                        Label("输出格式", systemImage: AppSymbols.photo)
                    }

                    timeoutRow

                    NavigationLink(value: SettingsDestination.localUpscaleModels) {
                        LabeledContent {
                            Text(model.localUpscaleModels.summary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } label: {
                            Label("本地放大模型", systemImage: AppSymbols.upscale)
                        }
                    }
                }

                Section("提示词与 AI") {
                    NavigationLink(value: SettingsDestination.llmSettings) {
                        LabeledContent {
                            Text(model.llm.activeProfile?.name ?? String(localized: "未配置"))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } label: {
                            Label("AI 模型", systemImage: AppSymbols.llmModel)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.llmSection)

                    NavigationLink(value: SettingsDestination.aiPromptSettings) {
                        LabeledContent {
                            Text(model.llm.promptCustomizationSummary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } label: {
                            Label("AI 指令", systemImage: AppSymbols.aiPrompts)
                        }
                    }

                    NavigationLink(value: SettingsDestination.translationSettings) {
                        LabeledContent {
                            Text(model.translation.strategySummary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } label: {
                            Label("翻译引擎", systemImage: AppSymbols.translate)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.translationSection)

                    NavigationLink(value: SettingsDestination.catalogSettings) {
                        LabeledContent {
                            Text(model.catalogPacks.summary)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } label: {
                            Label("词库与预测", systemImage: AppSymbols.catalog)
                        }
                    }
                }

                Section("存储与关于") {
                    Button(action: promptClearStorage) {
                        HStack {
                            Label {
                                Text("存储空间")
                                    .foregroundStyle(Color.primary)
                            } icon: {
                                Image(systemName: AppSymbols.storage)
                                    .foregroundStyle(.tint)
                            }
                            Spacer()
                            Text(model.storageBytes, format: .byteCount(style: .file))
                                .foregroundStyle(Color(.secondaryLabel))
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                .animation(
                                    AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                                    value: model.storageBytes
                                )
                        }
                    }
                    .disabled(model.storageBytes == 0)

                    NavigationLink(value: SettingsDestination.about) {
                        LabeledContent {
                            Text(AppMetadata.versionDisplay)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        } label: {
                            Label("关于 NovelNative", systemImage: AppSymbols.info)
                        }
                    }
                }

                if let message = displayedErrorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                }
            }
            .contentMargins(.horizontal, regularHorizontalMargin, for: .scrollContent)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: showsSubscriptionRow)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: displayedErrorMessage)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.subscription)
            .navigationTitle("设置")
            .toolbarTitleDisplayMode(isRegularLayout ? .large : .inlineLarge)
            .appRootInlineLargeHeader()
            .navigationDestination(for: SettingsDestination.self) { destination in
                destinationView(for: destination)
                    .settingsRegularContentWidth()
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        isTimeoutFieldFocused = false
                    }
                }
            }
        }
        .environment(\.settingsRegularHorizontalMargin, regularHorizontalMargin)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            containerWidth = width
        }
        .alert("清空本地缓存作品？", isPresented: $isConfirmingClearStorage) {
            Button("清空", role: .destructive, action: clearStorage)
            Button("取消", role: .cancel) {}
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: clearStorageFeedbackCount)
        .sheet(item: $model.activeEditorDraft) { draft in
            ServerEditorSheet(model: model, draft: draft)
        }
        .onAppear {
            consumePendingDestinationIfNeeded()
        }
        .onChange(of: model.pendingSettingsDestination) { _, _ in
            consumePendingDestinationIfNeeded()
        }
        .task {
            model.reloadStorageUsage()
            await model.catalogPacks.refreshStatuses()
            if model.supportsSubscriptionForActiveProfile
                && model.subscription == nil
                && model.hasConfiguredActiveToken
            {
                await model.refreshSubscription(silent: !model.isOfficialSelected)
            }
        }
    }

    private func consumePendingDestinationIfNeeded() {
        guard let destination = model.pendingSettingsDestination else { return }
        navigationPath = [destination]
        model.pendingSettingsDestination = nil
    }

    @ViewBuilder
    private func destinationView(for destination: SettingsDestination) -> some View {
        switch destination {
        case .llmSettings:
            LLMSettingsView(model: model.llm)
        case .aiPromptSettings:
            AIPromptSettingsView(model: model.llm)
        case .translationSettings:
            TranslationSettingsView(model: model.translation)
        case .catalogSettings:
            CatalogSettingsView(model: model.catalogPacks)
        case .localUpscaleModels:
            LocalUpscaleModelsSettingsView(model: model.localUpscaleModels)
        case .about:
            AboutView(activeProfile: model.activeProfile)
        }
    }

    private var timeoutRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                timeoutLabel
                Spacer(minLength: 4)
                timeoutControls
            }

            VStack(alignment: .leading, spacing: 8) {
                timeoutLabel
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    timeoutControls
                }
            }
        }
    }

    private var timeoutLabel: some View {
        Label {
            Text("请求超时")
        } icon: {
            Image(systemName: AppSymbols.timeout)
                .foregroundStyle(.tint)
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var timeoutControls: some View {
        HStack(spacing: 6) {
            TextField(
                "秒",
                value: $model.requestTimeoutSeconds,
                format: .number
            )
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
            .animation(
                AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18),
                value: model.requestTimeoutSeconds
            )
            .focused($isTimeoutFieldFocused)
            .frame(width: 44)

            Text("秒")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()

            Stepper(
                "请求超时",
                value: timeoutStepperBinding,
                in: SettingsModel.minTimeoutSeconds...SettingsModel.maxTimeoutSeconds,
                step: 15
            )
            .labelsHidden()
            .fixedSize()
        }
    }

    @ViewBuilder
    private var subscriptionRow: some View {
        if let subscription = model.subscription,
            let usagePercent = subscription.signedUsagePercent,
            let progress = subscription.usage?.clampedPercent
        {
            HStack(spacing: 14) {
                QuotaRingView(
                    signedPercent: usagePercent,
                    clampedPercent: progress,
                    style: .large
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(subscription.totalAnlas.formatted())
                            .font(.title2.bold())
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                            .animation(
                                AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                                value: subscription.totalAnlas
                            )
                        Text("Anlas")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    HStack(spacing: 6) {
                        if subscription.isOpus {
                            Text("Opus")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: .capsule)
                                .transition(.opacity)
                        }

                        Text(activeServiceShortName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if let usageDetail = Self.compactUsageDetail(for: subscription.usage) {
                            Text(usageDetail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if model.hasConfiguredActiveToken {
                    refreshSubscriptionButton
                }
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 8) {
                Image(systemName: model.isOfficialSelected ? AppSymbols.serverOfficial : AppSymbols.serverCustom)
                    .font(.title3)
                    .foregroundStyle(.tint)
                if let subscription = model.subscription {
                    Text(subscription.totalAnlas.formatted())
                        .font(.title2.bold())
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .animation(
                            AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                            value: subscription.totalAnlas
                        )
                    Text("Anlas")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    if subscription.isOpus {
                        Text("Opus")
                            .font(.caption.bold())
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: .capsule)
                            .transition(.opacity)
                    }
                } else if model.hasConfiguredActiveToken {
                    Text("—")
                        .font(.title2.bold())
                    Text("Anlas")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Button("配置 Token") {
                        isTimeoutFieldFocused = false
                        model.presentEditor(for: model.activeProfile)
                    }
                    .font(.body.weight(.medium))
                }

                Spacer(minLength: 4)

                if model.hasConfiguredActiveToken {
                    refreshSubscriptionButton
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var activeServiceShortName: String {
        model.isOfficialSelected ? "NovelAI Official" : model.activeProfile.name
    }

    private static func compactUsageDetail(for usage: UserSubscription.UsageStatus?) -> String? {
        guard let usage else { return nil }
        var parts: [String] = []
        if let purchased = usage.purchasedPercent, purchased.isFinite, purchased > 0 {
            parts.append("+\(Int(purchased.rounded()))%")
        }
        if let seconds = usage.timeUntilNextPercent, seconds.isFinite, seconds > 0 {
            let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
            if totalMinutes >= 60 {
                let hours = totalMinutes / 60
                let remMinutes = totalMinutes % 60
                let text = remMinutes > 0 ? "\(hours)h\(remMinutes)m" : "\(hours)h"
                parts.append("+1% · \(text)")
            } else {
                parts.append("+1% · \(totalMinutes)m")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var refreshSubscriptionButton: some View {
        Button("刷新余额", systemImage: AppSymbols.refresh, action: triggerRefreshSubscription)
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .disabled(model.isRefreshingSubscription)
    }

    private func serverRow(for profile: ServerProfile) -> some View {
        let isSelected = profile.id == model.activeServerID
        let displayName = profile.kind == .official ? "NovelAI Official" : profile.name
        let symbolName = profile.kind == .official ? AppSymbols.serverOfficial : AppSymbols.serverCustom
        return HStack(spacing: 12) {
            Button(action: { handleServerTap(profile) }) {
                HStack {
                    Label {
                        Text(displayName)
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: symbolName)
                            .foregroundStyle(.tint)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: AppSymbols.copied)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                isTimeoutFieldFocused = false
                model.presentEditor(for: profile)
            } label: {
                Image(systemName: AppSymbols.edit)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑 \(displayName)")
        }
    }

    private func presentAddServer() {
        isTimeoutFieldFocused = false
        model.presentAddServer()
    }

    private func handleServerTap(_ profile: ServerProfile) {
        isTimeoutFieldFocused = false
        if profile.id == model.activeServerID {
            model.presentEditor(for: profile)
        } else {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                model.selectServer(profile.id)
            }
            if !model.hasConfiguredActiveToken {
                model.presentEditor(for: profile)
            } else if profile.supportsSubscriptionQuery {
                Task {
                    await model.refreshSubscription(silent: profile.kind != .official)
                }
            }
        }
    }

    private func triggerRefreshSubscription() {
        Task {
            await model.refreshSubscription()
        }
    }

    private func promptClearStorage() {
        isTimeoutFieldFocused = false
        if model.storageBytes > 0 {
            isConfirmingClearStorage = true
        }
    }

    private func clearStorage() {
        clearStorageFeedbackCount += 1
        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
            model.clearGalleryStorage()
        }
    }
}

private struct SettingsRegularHorizontalMarginKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var settingsRegularHorizontalMargin: CGFloat? {
        get { self[SettingsRegularHorizontalMarginKey.self] }
        set { self[SettingsRegularHorizontalMarginKey.self] = newValue }
    }
}

private struct SettingsRegularContentWidthModifier: ViewModifier {
    @Environment(\.settingsRegularHorizontalMargin) private var margin

    func body(content: Content) -> some View {
        content.contentMargins(.horizontal, margin, for: .scrollContent)
    }
}

extension View {
    /// 设置链路子页在 iPad Regular 宽下统一收敛至 720pt 阅读宽度。
    func settingsRegularContentWidth() -> some View {
        modifier(SettingsRegularContentWidthModifier())
    }
}

#if DEBUG
    #Preview {
        let dependencies = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-preview"])
        )
        let model = SettingsModel.preview(dependencies: dependencies)
        model.load()
        return SettingsView(model: model)
    }
#endif
