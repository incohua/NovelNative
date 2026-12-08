import Foundation

/// SwiftUI 预览和测试用：任何请求都立即以「未联网」失败，保证不访问真实网络。
public struct OfflineHTTPClient: HTTPClient {
    public init() {}

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.notConnectedToInternet)
    }

    public func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse)
    {
        throw URLError(.notConnectedToInternet)
    }
}
