import NovelCore
import UIKit

/// 封装 `UIApplication.beginBackgroundTask` 的短中期后台保活守卫（支持闭包注入单测）。
///
/// 系统到期回调仅释放后台任务句柄避免看门狗强杀，绝不取消正在进行的生图任务。
@MainActor
final class BackgroundExecutionGuard {
    typealias BeginHandler =
        @MainActor (String, @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    typealias EndHandler = @MainActor (UIBackgroundTaskIdentifier) -> Void

    private let beginHandler: BeginHandler
    private let endHandler: EndHandler
    private var activeTaskID: UIBackgroundTaskIdentifier = .invalid
    private var activeToken: UUID?

    init(
        beginHandler: @escaping BeginHandler,
        endHandler: @escaping EndHandler
    ) {
        self.beginHandler = beginHandler
        self.endHandler = endHandler
    }

    static func live() -> BackgroundExecutionGuard {
        BackgroundExecutionGuard(
            beginHandler: { name, expiration in
                UIApplication.shared.beginBackgroundTask(withName: name) {
                    expiration()
                }
            },
            endHandler: { taskID in
                UIApplication.shared.endBackgroundTask(taskID)
            }
        )
    }

    /// 无副作用实现，供预览与无需系统保活的隔离环境使用。
    static func noop() -> BackgroundExecutionGuard {
        BackgroundExecutionGuard(
            beginHandler: { _, _ in .invalid },
            endHandler: { _ in }
        )
    }

    var isActive: Bool {
        activeTaskID != .invalid
    }

    func begin(name: String) {
        end()
        let token = UUID()
        activeToken = token
        let taskID = beginHandler(name) { [weak self] in
            self?.handleExpiration(for: token)
        }
        if activeToken == token {
            if taskID == .invalid {
                activeToken = nil
            } else {
                activeTaskID = taskID
                Log.network.debug("已申请后台保活任务")
            }
        } else if taskID != .invalid {
            endHandler(taskID)
        }
    }

    func end() {
        activeToken = nil
        let taskID = activeTaskID
        guard taskID != .invalid else { return }
        activeTaskID = .invalid
        endHandler(taskID)
    }

    private func handleExpiration(for token: UUID) {
        guard activeToken == token else { return }
        Log.network.notice("系统后台保活窗口即将到期，仅释放任务句柄并保持后台传输")
        end()
    }
}
