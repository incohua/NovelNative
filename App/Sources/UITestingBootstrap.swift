#if DEBUG
    import Foundation
    import NovelCore
    import Synchronization
    import UIKit

    /// 仅在 Debug 构建生效的 UI 自动化测试引导器。
    /// 通过启动参数或环境变量注入离线全内存依赖与本地可解码 PNG 桩，避免测试触碰钥匙串、真实网络与生产图库。
    enum UITestingBootstrap {
        static let mockFlag = "--ui-testing-mock"
        static let mockOption = "-uiTestingMock"
        static let mockEnvKey = "UI_TESTING_MOCK"

        static let onboardingFlag = "--ui-testing-onboarding"
        static let onboardingOption = "-uiTestingOnboarding"
        static let onboardingEnvKey = "UI_TESTING_ONBOARDING"

        /// 让 Mock 生图依次返回不同宽高比的样张，用于核对图库原比例网格；不传则所有样张尺寸一致。
        static let variedSizesFlag = "--ui-testing-varied-sizes"

        static let mockToken = "pst-uitest-mock"

        static func makeDependenciesIfRequested(
            arguments: [String] = ProcessInfo.processInfo.arguments,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> AppDependencies? {
            guard isMockRequested(arguments: arguments, environment: environment) else {
                return nil
            }

            let needsOnboarding = isOnboardingRequested(arguments: arguments, environment: environment)
            let credentials: InMemoryCredentialStore
            if needsOnboarding {
                credentials = InMemoryCredentialStore()
            } else {
                credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: mockToken])
            }

            return AppDependencies.preview(
                credentials: credentials,
                servers: InMemoryServerProfileStore(),
                http: UITestingMockHTTPClient(
                    samples: SamplePNGSequence(
                        variants: arguments.contains(variedSizesFlag)
                            ? makeVariedSamplePNGData() : [makeSamplePNGData()]
                    )
                ),
                imageFiles: InMemoryImageFileStore(),
                tagCatalog: AppDependencies.makeLiveTagCatalog(),
                cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: true),
                modelContainer: AppDependencies.makeModelContainer(inMemory: true)
            )
        }

        static func isMockRequested(
            arguments: [String],
            environment: [String: String]
        ) -> Bool {
            if arguments.contains(mockFlag) || environment[mockEnvKey] == "1" {
                return true
            }
            return booleanValue(forOption: mockOption, in: arguments) == true
        }

        static func isOnboardingRequested(
            arguments: [String],
            environment: [String: String]
        ) -> Bool {
            if arguments.contains(onboardingFlag) || environment[onboardingEnvKey] == "1" {
                return true
            }
            return booleanValue(forOption: onboardingOption, in: arguments) == true
        }

        private static func booleanValue(forOption option: String, in arguments: [String]) -> Bool? {
            guard let index = arguments.firstIndex(of: option),
                arguments.indices.contains(index + 1)
            else {
                return nil
            }
            switch arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes":
                return true
            case "0", "false", "no":
                return false
            default:
                return nil
            }
        }

        /// 竖图 2:3、横图 3:2、方图、超长竖图、超宽横图循环，配色各异并画出对角线便于肉眼核对裁切。
        private static func makeVariedSamplePNGData() -> [Data] {
            let specs: [(CGSize, UIColor)] = [
                (CGSize(width: 256, height: 384), .systemIndigo),
                (CGSize(width: 384, height: 256), .systemOrange),
                (CGSize(width: 320, height: 320), .systemGreen),
                (CGSize(width: 192, height: 480), .systemPink),
                (CGSize(width: 480, height: 192), .systemTeal),
            ]
            return specs.map { size, color in
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                    color.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    UIColor.white.setStroke()
                    context.cgContext.setLineWidth(6)
                    context.cgContext.stroke(CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3))
                    context.cgContext.move(to: .zero)
                    context.cgContext.addLine(to: CGPoint(x: size.width, y: size.height))
                    context.cgContext.strokePath()
                }
            }
        }

        private static func makeSamplePNGData() -> Data {
            let size = CGSize(width: 256, height: 384)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            return renderer.pngData { context in
                UIColor.systemIndigo.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 32, y: 48, width: 192, height: 288))
            }
        }
    }

    /// 按调用顺序循环返回样张 PNG；只有一个样张时等价于固定样张。
    private nonisolated final class SamplePNGSequence: Sendable {
        private let variants: [Data]
        private let nextIndex = Mutex(0)

        init(variants: [Data]) {
            self.variants = variants
        }

        func next() -> Data {
            let index = nextIndex.withLock { value in
                defer { value += 1 }
                return value
            }
            return variants[index % variants.count]
        }
    }

    private nonisolated struct UITestingMockHTTPClient: HTTPClient {
        let samples: SamplePNGSequence

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url ?? ServerProfile.official.baseURL
            let path = url.path()

            if path.contains("user/subscription") {
                let body = Data(
                    """
                    {"tier":3,"active":true,"expiresAt":1900000000,"trainingStepsLeft":{"fixedTrainingStepsLeft":8888,"purchasedTrainingSteps":1112},"usage":{"percent":24.98,"isNegative":false,"timeUntilNextPercent":31552}}
                    """.utf8
                )
                return (body, try makeResponse(url: url, statusCode: 200))
            }

            if path.contains("ai/suggest-tags") {
                return (Data(#"{"tags":[]}"#.utf8), try makeResponse(url: url, statusCode: 200))
            }

            if path.contains("ai/encode-vibe") {
                return (Data("mock-vibe".utf8), try makeResponse(url: url, statusCode: 200))
            }

            if request.httpBody == Data("{}".utf8) {
                return (
                    Data(#"{"message":"validation error"}"#.utf8),
                    try makeResponse(url: url, statusCode: 400)
                )
            }

            if path.contains("ai/generate-image-stream") {
                try await Task.sleep(for: .milliseconds(80))
                let count = requestedSampleCount(from: request.httpBody)
                var sseLines: [String] = []
                sseLines.reserveCapacity(count)
                for index in 0..<count {
                    let base64 = samples.next().base64EncodedString()
                    let frame =
                        #"data: {"event_type":"final","samp_ix":\#(index),"step_ix":28,"gen_id":1,"image":"\#(base64)"}"#
                    sseLines.append("\(frame)\n\n")
                }
                let payload = Data(sseLines.joined().utf8)
                let response = try makeResponse(
                    url: url,
                    statusCode: 200,
                    headers: ["Content-Type": "text/event-stream"]
                )
                return (payload, response)
            }

            if path.contains("ai/generate-image") || path.contains("ai/augment-image")
                || path.contains("ai/upscale")
            {
                try await Task.sleep(for: .milliseconds(80))
                let count = requestedSampleCount(from: request.httpBody)
                let items = (0..<count).map {
                    MockJSONImagesResponse.Item(image: samples.next().base64EncodedString(), index: $0)
                }
                let payload = try JSONEncoder().encode(MockJSONImagesResponse(images: items))
                return (payload, try makeResponse(url: url, statusCode: 200))
            }

            return (Data(), try makeResponse(url: url, statusCode: 404))
        }

        private func requestedSampleCount(from body: Data?) -> Int {
            guard let body,
                let decoded = try? JSONDecoder().decode(MockGenerationRequestBody.self, from: body),
                let rawCount = decoded.parameters?.nSamples
            else {
                return 1
            }
            return min(max(rawCount, 1), 4)
        }

        private func makeResponse(
            url: URL,
            statusCode: Int,
            headers: [String: String]? = nil
        ) throws -> HTTPURLResponse {
            guard
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: nil,
                    headerFields: headers
                )
            else {
                throw APIError.invalidResponse
            }
            return response
        }
    }

    private nonisolated struct MockGenerationRequestBody: Decodable {
        struct Parameters: Decodable {
            var nSamples: Int?

            enum CodingKeys: String, CodingKey {
                case nSamples = "n_samples"
            }
        }

        var parameters: Parameters?
    }

    private nonisolated struct MockJSONImagesResponse: Encodable {
        struct Item: Encodable {
            var image: String
            var index: Int
        }

        var images: [Item]
    }
#endif
