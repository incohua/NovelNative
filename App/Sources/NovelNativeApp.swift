import SwiftData
import SwiftUI

@main
struct NovelNativeApp: App {
    @UIApplicationDelegateAdaptor(NovelNativeAppDelegate.self) private var appDelegate
    @State private var app = AppModel(dependencies: Self.makeInitialDependencies())

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
        }
        .modelContainer(app.modelContainer)
    }

    private static func makeInitialDependencies() -> AppDependencies {
        #if DEBUG
            if let mock = UITestingBootstrap.makeDependenciesIfRequested() {
                return mock
            }
        #endif
        return .live()
    }
}
