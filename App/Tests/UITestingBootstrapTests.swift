#if DEBUG
    import Foundation
    import NovelCore
    import Testing

    @testable import NovelNative

    @MainActor
    struct UITestingBootstrapTests {
        @Test("默认无测试启动参数时返回 nil，不干扰生产启动")
        func returnsNilWithoutTestingArguments() {
            let dependencies = UITestingBootstrap.makeDependenciesIfRequested(
                arguments: ["NovelNative"],
                environment: [:]
            )
            #expect(dependencies == nil)
        }

        @Test("传入 CLI 标志或 Maestro 键值对参数时启用离线测试依赖并预置假 Token")
        func enablesMockDependenciesWithPreconfiguredToken() throws {
            let viaFlag = try #require(
                UITestingBootstrap.makeDependenciesIfRequested(
                    arguments: ["NovelNative", "--ui-testing-mock"],
                    environment: [:]
                )
            )
            #expect(!viaFlag.isLive)
            #expect(try viaFlag.credentials.token(for: ServerProfile.official.id) == UITestingBootstrap.mockToken)

            let viaMaestroArgs = try #require(
                UITestingBootstrap.makeDependenciesIfRequested(
                    arguments: ["NovelNative", "-uiTestingMock", "true"],
                    environment: [:]
                )
            )
            #expect(!viaMaestroArgs.isLive)
            let app = AppModel(dependencies: viaMaestroArgs)
            #expect(!app.isOnboardingPresented)
        }

        @Test("叠加引导模式参数时清空凭证以弹出首次引导页")
        func onboardingFlagClearsTokenAndPresentsOnboarding() throws {
            let dependencies = try #require(
                UITestingBootstrap.makeDependenciesIfRequested(
                    arguments: [
                        "NovelNative",
                        "-uiTestingMock", "true",
                        "-uiTestingOnboarding", "true",
                    ],
                    environment: [:]
                )
            )
            let token = try dependencies.credentials.token(for: ServerProfile.official.id)
            #expect(token == nil)

            let app = AppModel(dependencies: dependencies)
            #expect(app.isOnboardingPresented)
        }

        @Test("离线测试依赖支持默认流式生图、产出合法 256x384 PNG 并自动写入图库")
        func mockDependenciesCompleteStreamingGenerationAndIngestGallery() async throws {
            let dependencies = try #require(
                UITestingBootstrap.makeDependenciesIfRequested(
                    arguments: ["NovelNative", "--ui-testing-mock"],
                    environment: [:]
                )
            )
            let app = AppModel(dependencies: dependencies)
            app.settings.streamingEnabled = true
            app.generate.params.prompt = "1girl, silver hair"

            app.generate.startGeneration()
            for _ in 0..<80 {
                if case .completed = app.generate.phase {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }

            let selectedImage = try #require(app.generate.phase.selectedImage)
            let dimensions = try #require(DataImageView.pixelDimensions(from: selectedImage.data))
            #expect(dimensions.width == 256)
            #expect(dimensions.height == 384)
            #expect(app.gallery.records.count == 1)
            #expect(app.gallery.records.first?.prompt == "1girl, silver hair")
        }
    }
#endif
