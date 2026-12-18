import NovelCore
import SwiftUI

/// AI 大模型配置列表页面：支持新增、切换、编辑与删除 OpenAI 兼容服务端配置。
struct LLMSettingsView: View {
    @Bindable var model: LLMSettingsModel

    private var visionProfileBinding: Binding<UUID?> {
        Binding(
            get: { model.visionProfileID },
            set: { newID in
                model.selectVisionProfile(newID)
            }
        )
    }

    var body: some View {
        List {
            Section {
                ForEach(model.profiles) { profile in
                    profileRow(for: profile)
                }

                Button(action: model.presentAddProfile) {
                    Label("添加 AI 模型", systemImage: AppSymbols.add)
                }
            }

            if !model.profiles.isEmpty {
                Section("看图反推") {
                    Picker(selection: visionProfileBinding) {
                        Text("跟随当前模型")
                            .tag(UUID?.none)
                        ForEach(model.profiles) { profile in
                            Text(profile.name)
                                .tag(Optional(profile.id))
                        }
                    } label: {
                        Label("视觉模型", systemImage: AppSymbols.img2Prompt)
                    }
                }
            }
        }
        .navigationTitle("AI 模型")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $model.activeDraft) { draft in
            LLMProfileEditorSheet(model: model, draft: draft)
        }
    }

    private func profileRow(for profile: LLMProfile) -> some View {
        let isSelected = profile.id == model.activeProfileID
        return HStack(spacing: 12) {
            Button {
                handleProfileTap(profile)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .foregroundStyle(.primary)
                        Text(profile.modelID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: AppSymbols.copied)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button {
                model.presentEditor(for: profile)
            } label: {
                Image(systemName: AppSymbols.edit)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑 \(profile.name)")
        }
    }

    private func handleProfileTap(_ profile: LLMProfile) {
        if profile.id == model.activeProfileID {
            model.presentEditor(for: profile)
        } else {
            model.selectProfile(profile.id)
        }
    }
}

#if DEBUG
    #Preview {
        let profile = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let dependencies = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [profile.id: "sk-preview"]),
            llmProfiles: InMemoryLLMProfileStore(profiles: [profile], activeProfileID: profile.id)
        )
        let model = LLMSettingsModel.preview(dependencies: dependencies)
        model.load()
        return NavigationStack {
            LLMSettingsView(model: model)
        }
    }
#endif
