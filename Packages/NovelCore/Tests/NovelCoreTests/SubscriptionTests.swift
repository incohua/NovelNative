import Foundation
import Synchronization
import Testing

@testable import NovelCore

private final class SubscriptionStubHTTPClient: HTTPClient {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private let requests = Mutex<[URLRequest]>([])

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    var lastRequest: URLRequest? { requests.withLock { $0.last } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withLock { $0.append(request) }
        let (data, status) = try handler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }
}

struct SubscriptionTests {
    @Test("解码官方 Opus 订阅与 Anlas 余额 Fixture")
    func decodesOpusSubscriptionFixture() async throws {
        let url = try #require(Bundle.module.url(forResource: "subscription_opus", withExtension: "json"))
        let data = try Data(contentsOf: url)

        let http = SubscriptionStubHTTPClient { _ in (data, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let subscription = try await client.fetchSubscription()
        #expect(subscription.tier == 3)
        #expect(subscription.active == true)
        #expect(subscription.isOpus == true)
        #expect(subscription.totalAnlas == 10000)
        #expect(subscription.signedUsagePercent == 100)
        #expect(subscription.usage?.clampedPercent == 100)
        #expect(http.lastRequest?.httpMethod == "GET")
        #expect(http.lastRequest?.url?.absoluteString == "https://image.novelai.net/user/subscription")
    }

    @Test("解码兼容官方协议的第三方中转订阅与实时浮点 V5 百分比（含 /v1 入口）")
    func decodesRelaySubscriptionWithUsagePercent() async throws {
        let payload = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1799221653,
              "trainingStepsLeft": {
                "fixedTrainingStepsLeft": 2500,
                "purchasedTrainingSteps": 0
              },
              "perks": {
                "imageGeneration": true,
                "unlimitedImageGeneration": true,
                "unlimitedImageGenerationLimits": [
                  { "resolution": 1048576, "maxPrompts": 1 }
                ]
              },
              "usage": {
                "percent": 24.98114338308571,
                "isNegative": false,
                "timeUntilNextPercent": 31552
              }
            }
            """
        let relay = try ServerProfile.custom(name: "共享网关", baseURLString: "https://relay.example.com")
        let openAIRelay = try ServerProfile.custom(name: "OpenAI 兼容", baseURLString: "https://relay.example.com/v1")
        #expect(ServerProfile.official.supportsSubscriptionQuery)
        #expect(relay.supportsSubscriptionQuery)
        #expect(openAIRelay.supportsSubscriptionQuery)

        let http = SubscriptionStubHTTPClient { _ in (Data(payload.utf8), 200) }
        let client = APIClient(server: relay, token: "sk-relay-test", http: http)

        let subscription = try await client.fetchSubscription()
        #expect(subscription.tier == 3)
        #expect(subscription.isOpus == true)
        #expect(subscription.totalAnlas == 2500)
        #expect(subscription.signedUsagePercent == 25)
        #expect(abs((subscription.usage?.clampedPercent ?? 0) - 24.98114338308571) < 0.0001)
        #expect(http.lastRequest?.url?.absoluteString == "https://relay.example.com/user/subscription")

        let v1Client = APIClient(server: openAIRelay, token: "sk-relay-test", http: http)
        let v1Subscription = try await v1Client.fetchSubscription()
        #expect(v1Subscription.totalAnlas == 2500)
        #expect(http.lastRequest?.url?.absoluteString == "https://relay.example.com/v1/user/subscription")
    }

    @Test("V5 周期额度负值、极小正值与越界百分比规范化")
    func usagePercentNormalization() throws {
        let negativeJSON = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1799221653,
              "trainingStepsLeft": { "fixedTrainingStepsLeft": 100, "purchasedTrainingSteps": 0 },
              "usage": { "percent": 12.4, "isNegative": true }
            }
            """
        let negative = try JSONDecoder().decode(UserSubscription.self, from: Data(negativeJSON.utf8))
        #expect(negative.signedUsagePercent == -12)
        #expect(negative.usage?.clampedPercent == 0)

        let tinyPositiveJSON = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1799221653,
              "trainingStepsLeft": { "fixedTrainingStepsLeft": 100, "purchasedTrainingSteps": 0 },
              "usage": { "percent": 0.4, "isNegative": false }
            }
            """
        let tinyPositive = try JSONDecoder().decode(UserSubscription.self, from: Data(tinyPositiveJSON.utf8))
        #expect(tinyPositive.signedUsagePercent == 1)
        #expect(abs((tinyPositive.usage?.clampedPercent ?? 0) - 0.4) < 0.0001)

        let overflowJSON = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1799221653,
              "trainingStepsLeft": { "fixedTrainingStepsLeft": 100, "purchasedTrainingSteps": 0 },
              "usage": { "percent": 140.5, "isNegative": false }
            }
            """
        let overflow = try JSONDecoder().decode(UserSubscription.self, from: Data(overflowJSON.utf8))
        #expect(overflow.signedUsagePercent == 141)
        #expect(overflow.usage?.clampedPercent == 100)

        let noUsageJSON = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1799221653,
              "trainingStepsLeft": { "fixedTrainingStepsLeft": 100, "purchasedTrainingSteps": 0 }
            }
            """
        let noUsage = try JSONDecoder().decode(UserSubscription.self, from: Data(noUsageJSON.utf8))
        #expect(noUsage.signedUsagePercent == nil)
        #expect(noUsage.usage?.clampedPercent == nil)
    }

    @Test("第三方服务端缺少订阅端点时抛出 http(404)")
    func missingSubscriptionEndpointMapsToHTTP404() async throws {
        let relay = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com")
        let client = APIClient(
            server: relay,
            token: "pst-test",
            http: SubscriptionStubHTTPClient { _ in (Data(), 404) }
        )

        await #expect(throws: APIError.http(status: 404, message: nil)) {
            _ = try await client.fetchSubscription()
        }
    }

    @Test("异构订阅响应兼容浮点整数、缺省字段与极端大百分比防溢出，且拒绝完全无关 JSON")
    func tolerantDecodingAndOverflowSafety() throws {
        let heterogeneousJSON = """
            {
              "tier": 3.0,
              "expiresAt": 1799221653.5,
              "trainingStepsLeft": { "fixedTrainingStepsLeft": 1500.4, "purchasedTrainingSteps": "250" },
              "perks": { "maxPriorityActions": 1000.0, "unlimitedMaxPriority": true },
              "usage": { "percent": 1e30, "isNegative": false }
            }
            """
        let decoded = try JSONDecoder().decode(UserSubscription.self, from: Data(heterogeneousJSON.utf8))
        #expect(decoded.tier == 3)
        #expect(decoded.active == true)
        #expect(decoded.totalAnlas == 1750)
        #expect(decoded.perks?.maxPriorityActions == 1000)
        // 极端大浮点必须钳制而不触发 Swift Int 转换崩溃
        #expect(decoded.signedUsagePercent == 10_000)
        #expect(decoded.usage?.clampedPercent == 100)

        let unrelatedJSON = Data(#"{"ok":true,"version":"1.0"}"#.utf8)
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(UserSubscription.self, from: unrelatedJSON)
        }
    }
}
