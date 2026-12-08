/// 校验第三方服务地址时的错误。
public enum ServerProfileError: Error, Equatable, Sendable {
    case emptyName
    case invalidURL
    case insecureScheme
}
