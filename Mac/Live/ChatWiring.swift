import CereaCore
import Foundation

@MainActor
enum ChatWiring {
    static func actions(_ engine: ChatEngine) -> ChatActions {
        var actions = ChatActions()
        actions.appSession = { engine.appSession($0) }
        actions.wholeArtifact = { await engine.wholeArtifact($0) }
        actions.wholeTool = { await engine.wholeTool(message: $0, tool: $1).map { ToolWhole(arguments: $0.arguments, result: $0.result) } }
        actions.continueReply = { engine.continueReply($0, saying: $1) }
        actions.retryModel = { engine.retry($0, model: $1) }
        actions.retryEffort = { engine.retry($0, effort: $1) }
        actions.cost = { await engine.cost(of: $0) }
        actions.setAsks = { engine.setAsks($0) }
        actions.setNewChatsAsk = { engine.setNewChatsAsk($0) }
        actions.setWebSearch = { engine.setWebSearch($0) }
        actions.setKnowledge = { engine.setKnowledge($0) }
        actions.browserComputers = { await engine.browserComputers() }
        actions.openBrowser = { await engine.openBrowser(on: $0, address: $1) }
        actions.knowledgeChoices = { await engine.knowledgeChoices() }
        actions.defaultEffort = { engine.defaultEffort() }
        actions.transcribe = { await engine.transcribe($0, type: $1, chat: $2) }
        actions.sendBare = { engine.sendBare($0) }
        actions.export = { await engine.export(includeToolCalls: $0) }
        actions.wake = { await engine.wake($0) }
        return actions
    }
}
