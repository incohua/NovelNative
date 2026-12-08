import Foundation

/// 集中管理应用元数据、版本号展示与开源项目外部链接。
enum AppMetadata {
    static let licenseName = "PolyForm Noncommercial 1.0.0"

    // swift-format-ignore: NeverForceUnwrap
    static let repositoryURL = URL(string: "https://github.com/incohua/novelnative")!
    // swift-format-ignore: NeverForceUnwrap
    static let issuesURL = URL(string: "https://github.com/incohua/novelnative/issues")!
    // swift-format-ignore: NeverForceUnwrap
    static let newIssueURL = URL(string: "https://github.com/incohua/novelnative/issues/new")!
    // swift-format-ignore: NeverForceUnwrap
    static let discussionsURL = URL(string: "https://github.com/incohua/novelnative/discussions")!
    // swift-format-ignore: NeverForceUnwrap
    static let altStoreSourceURL = URL(
        string: "https://github.com/incohua/novelnative/releases/latest/download/source.json"
    )!
    // swift-format-ignore: NeverForceUnwrap
    static let novelAITermsURL = URL(string: "https://novelai.net/terms")!

    static var appName: String {
        appName(in: .main)
    }

    static var marketingVersion: String {
        marketingVersion(in: .main)
    }

    static var buildNumber: String {
        buildNumber(in: .main)
    }

    static var versionDisplay: String {
        versionDisplay(in: .main)
    }

    static var copyableVersionText: String {
        copyableVersionText(in: .main)
    }

    static var buildChannelLabel: String? {
        #if DEBUG
            return "Debug"
        #else
            return nil
        #endif
    }

    static func appName(in bundle: Bundle) -> String {
        if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
            !displayName.isEmpty
        {
            return displayName
        }
        return "NovelNative"
    }

    static func marketingVersion(in bundle: Bundle) -> String {
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            !version.isEmpty
        {
            return version
        }
        return "0.1.0"
    }

    static func buildNumber(in bundle: Bundle) -> String {
        if let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            !build.isEmpty
        {
            return build
        }
        return "1"
    }

    static func versionDisplay(in bundle: Bundle) -> String {
        "\(marketingVersion(in: bundle)) (\(buildNumber(in: bundle)))"
    }

    static func copyableVersionText(in bundle: Bundle) -> String {
        if let channel = buildChannelLabel {
            return "\(appName(in: bundle)) \(versionDisplay(in: bundle)) [\(channel)]"
        }
        return "\(appName(in: bundle)) \(versionDisplay(in: bundle))"
    }
}
