/// 服务器连接测试状态（D2）。
enum ServerConnectionTestResult: Equatable {
    case idle
    case testing
    case succeeded(milliseconds: Int)
    case failed(message: String)
}
