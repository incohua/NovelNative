import NovelCore

/// 生成页画布异常状态机：将错误文案与「点数不足」标记绑定生命周期，避免残留脏状态。
enum GenerateErrorState: Equatable, Sendable {
    case general(message: String)
    case insufficientCredits(message: String)

    var message: String {
        switch self {
        case .general(let message), .insufficientCredits(let message):
            message
        }
    }

    var isInsufficientCredits: Bool {
        if case .insufficientCredits = self { return true }
        return false
    }

    static func from(_ error: APIError) -> GenerateErrorState {
        let message = APIErrorMessage.message(for: error)
        if case .insufficientCredits = error {
            return .insufficientCredits(message: message)
        }
        return .general(message: message)
    }
}
