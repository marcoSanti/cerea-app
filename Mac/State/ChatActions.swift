import CereaCore
import Foundation

/// A call's input and output as the server keeps them.
struct ToolWhole: Equatable {
    var arguments: String?
    var result: String?
}

/// What the screens inside a chat ask for, besides `MacActions`. `Mac/Live/ChatWiring.swift` fills it.
struct ChatActions {
    /// Nil: tools' pages aren't shown.
    var appSession: @MainActor (_ app: LiveApp) -> McpAppSession? = { _ in nil }
    /// The text of an artifact's version that builds on a deleted one. Nil: not offered.
    var wholeArtifact: (@MainActor (_ identifier: String) async -> String?)? = nil
    var wholeTool: @MainActor (_ message: String, _ tool: String) async -> ToolWhole? = { _, _ in nil }
    /// Nil: not offered.
    var continueReply: (@MainActor (_ message: String, _ words: String) -> Void)? = nil
    var retryModel: (@MainActor (_ message: String, _ model: String) -> Void)? = nil
    var retryEffort: (@MainActor (_ message: String, _ level: String) -> Void)? = nil
    var cost: (@MainActor (_ message: String) async -> MessageCost?)? = nil

    /// Nil: a chat cannot be saved here.
    var export: (@MainActor (_ includeToolCalls: Bool) async -> ChatExport?)? = nil

    /// Ends the wait of a waiting reply; false when that did not work.
    var wake: (@MainActor (_ message: String) async -> Bool)? = nil

    // The message box.
    var setAsks: @MainActor (Bool) -> Void = { _ in }
    var setNewChatsAsk: @MainActor (Bool) -> Void = { _ in }
    var setWebSearch: @MainActor (Bool) -> Void = { _ in }
    var setKnowledge: @MainActor ([LiveChoices.Base]) -> Void = { _ in }
    var browserComputers: @MainActor () async -> [BrowserChoice] = { [] }
    var openBrowser: @MainActor (_ computer: String, _ address: String) async -> String? = { _, _ in nil }
    var knowledgeChoices: @MainActor () async -> [LiveChoices.Base]? = { nil }
    var defaultEffort: (@MainActor () -> Void)? = nil
    /// `chat`: the one spoken for, nil for a new chat.
    var transcribe: (@MainActor (_ file: URL, _ type: String, _ chat: String?) async -> String?)? = nil
    /// Sends words the app wrote; the files the user is adding stay for their next message.
    var sendBare: @MainActor (String) -> Bool = { _ in false }
}
