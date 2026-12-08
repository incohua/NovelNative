import Foundation
import NovelCore
import UIKit

/// 构造预填环境信息的 GitHub Issue 链接，严格遵守零敏感信息原则（仅带粗粒度服务端枚举，绝不含地址、Token 或提示词）。
enum FeedbackURLBuilder {
    enum EndpointType: String, Equatable, Sendable {
        case officialNovelAI = "Official NovelAI"
        case customNovelAI = "Custom (NovelAI-compatible)"
        case customOpenAIImages = "Custom (OpenAI Images)"
        case other = "Other"

        init(profile: ServerProfile) {
            switch profile.kind {
            case .official:
                self = .officialNovelAI
            case .custom:
                switch profile.apiStyle {
                case .novelAI:
                    self = .customNovelAI
                case .openAIImages:
                    self = .customOpenAIImages
                }
            }
        }
    }

    enum BuildChannel: String, Equatable, Sendable {
        case githubReleaseIPA = "GitHub Release / IPA"
        case altStoreSideStore = "AltStore / SideStore"
        case debugXcode = "Debug / Xcode"
        case other = "Other"

        static var current: BuildChannel {
            #if DEBUG
                return .debugXcode
            #else
                return .githubReleaseIPA
            #endif
        }
    }

    struct Environment: Equatable, Sendable {
        var appVersion: String
        var iosVersion: String
        var deviceIdentifier: String
        var channel: BuildChannel
        var endpointType: EndpointType

        @MainActor
        static func current(for profile: ServerProfile) -> Environment {
            Environment(
                appVersion: AppMetadata.versionDisplay,
                iosVersion: UIDevice.current.systemVersion,
                deviceIdentifier: FeedbackURLBuilder.currentDeviceIdentifier(),
                channel: .current,
                endpointType: EndpointType(profile: profile)
            )
        }
    }

    @MainActor
    static func bugReportURL(for profile: ServerProfile) -> URL {
        bugReportURL(environment: .current(for: profile))
    }

    static func bugReportURL(environment: Environment) -> URL {
        var components = URLComponents(url: AppMetadata.newIssueURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "app-version", value: environment.appVersion),
            URLQueryItem(name: "ios-version", value: environment.iosVersion),
            URLQueryItem(name: "device", value: environment.deviceIdentifier),
            URLQueryItem(name: "channel", value: environment.channel.rawValue),
            URLQueryItem(name: "endpoint-type", value: environment.endpointType.rawValue),
        ]
        return components?.url ?? AppMetadata.issuesURL
    }

    static func featureRequestURL() -> URL {
        var components = URLComponents(url: AppMetadata.newIssueURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "template", value: "feature_request.yml")
        ]
        return components?.url ?? AppMetadata.issuesURL
    }

    @MainActor
    static func currentDeviceIdentifier() -> String {
        if let simulatorModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"],
            !simulatorModel.isEmpty
        {
            return simulatorModel
        }
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineBytes = withUnsafeBytes(of: systemInfo.machine) { rawBuffer in
            rawBuffer.prefix { $0 != 0 }
        }
        if let identifier = String(bytes: machineBytes, encoding: .utf8), !identifier.isEmpty {
            return identifier
        }
        return UIDevice.current.model
    }
}
