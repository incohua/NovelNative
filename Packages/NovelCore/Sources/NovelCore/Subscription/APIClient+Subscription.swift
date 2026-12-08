import Foundation

extension APIClient {
    /// 调用 `/user/subscription` 获取当前订阅等级、Anlas 余额与 V5 周期额度（官方服务及兼容该端点的 NovelAI 协议中转支持）。
    public func fetchSubscription() async throws(APIError) -> UserSubscription {
        let data = try await send(
            "user/subscription",
            method: "GET",
            accept: "application/json"
        )
        do {
            return try JSONDecoder().decode(UserSubscription.self, from: data)
        } catch {
            Log.network.notice("订阅响应解析失败")
            throw .invalidResponse
        }
    }
}
