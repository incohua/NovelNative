import NovelCore
import UIKit

/// 系统应用代理：接收 `nsurlsessiond` 后台传输唤醒事件并转发至 `BackgroundURLSessionTransport`。
@MainActor
final class NovelNativeAppDelegate: NSObject, UIApplicationDelegate {
    private var pendingHandlers: [UUID: () -> Void] = [:]

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MetricKitDiagnosticsCollector.shared.start()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Log.network.debug("收到后台 URLSession 事件回调")
        let token = UUID()
        pendingHandlers[token] = completionHandler
        BackgroundURLSessionTransport.shared.registerBackgroundEventsCompletionHandler(
            { [weak self] in
                guard let handler = self?.pendingHandlers.removeValue(forKey: token) else {
                    return
                }
                handler()
            },
            forIdentifier: identifier
        )
    }
}
