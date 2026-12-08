import Foundation
import NovelCore

/// 服务器编辑 Sheet（D2）的草稿数据。
struct ServerEditorDraft: Equatable, Identifiable {
    let id: UUID
    let kind: ServerProfile.Kind
    let isNewCustomServer: Bool
    var apiStyle: ServerAPIStyle
    var name: String
    var baseURLString: String
    var token: String

    static func official(existingToken: String) -> ServerEditorDraft {
        ServerEditorDraft(
            id: ServerProfile.official.id,
            kind: .official,
            isNewCustomServer: false,
            apiStyle: .novelAI,
            name: "NovelAI Official",
            baseURLString: ServerProfile.official.baseURL.absoluteString,
            token: existingToken
        )
    }

    static func existingCustom(_ profile: ServerProfile, existingToken: String) -> ServerEditorDraft {
        ServerEditorDraft(
            id: profile.id,
            kind: .custom,
            isNewCustomServer: false,
            apiStyle: profile.apiStyle,
            name: profile.name,
            baseURLString: profile.baseURL.absoluteString,
            token: existingToken
        )
    }

    static func newCustom() -> ServerEditorDraft {
        ServerEditorDraft(
            id: UUID(),
            kind: .custom,
            isNewCustomServer: true,
            apiStyle: .novelAI,
            name: "",
            baseURLString: "https://",
            token: ""
        )
    }
}
