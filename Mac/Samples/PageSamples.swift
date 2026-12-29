#if DEBUG
import CereaCore
import Foundation

/// What the pages show in pictures. Set by a picture before the page appears.
@MainActor
enum PageSamples {
    static var chats: ((ChatsModel) -> Void)? = nil

    static var projects: ((ProjectsModel) -> Void)? = nil
    static var project: ((ProjectModel) -> Void)? = nil
    static var projectParts: ((ProjectFilesModel, ProjectNotesModel, PastChatsModel) -> Void)? = nil
    static var projectTab: ProjectTab? = nil
    static var artifacts: ((ArtifactsModel) -> Void)? = nil

    static func artifactList() -> [ArtifactItem] {
        decode(#"""
        [{"kind":"artifact","name":"Capacity dashboard","identifier":"dash","type":"html","versionCount":3,
          "conversationId":"c0","conversationTitle":"Explain our retry policy","updatedAt":"2026-01-05T10:00:00Z"},
         {"kind":"file","name":"a-very-long-file-name-of-the-quarterly-capacity-review-with-all-the-figures.xlsx","identifier":"q.xlsx",
          "type":"application/vnd.ms-excel","size":48200,"fileId":"f","versionId":"v","conversationId":"c1",
          "conversationTitle":"Quota policy recommendation","updatedAt":"2026-01-02T10:00:00Z"}]
        """#) ?? []
    }

    static func context() -> PageContext? {
        PageContext.sample(features: ["knowledge": true, "memory": true, "webSearch": true])
    }

    private static func decode<T: Decodable>(_ json: String) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    static func projectList() -> [Project] {
        decode(#"""
        [{"id":"p-infra","name":"Infrastructure","description":"Runbooks, incidents and everything we decided about the platform.",
          "role":"owner","shared":true,"conversationCount":12,"knowledgeBaseIds":["k1","k2"],"indexPastChats":true},
         {"id":"p-launch","name":"Launch","role":"member","shared":true,"conversationCount":1},
         {"id":"p-long","name":"A grant application with a very long name that has to wrap onto a second line in a narrow window",
          "description":"","role":"owner","conversationCount":0}]
        """#) ?? []
    }

    static func projectDetail(owner: Bool = true) -> ProjectDetail? {
        let may = owner ? "true" : "false"
        return decode(#"""
        {"id":"p-infra","name":"Infrastructure","description":"Runbooks, incidents and everything we decided about the platform.",
         "instructions":"Answer in British English.\nQuote the runbook where it applies.","retrievalLimit":6,"indexPastChats":true,
         "knowledgeBaseIds":["k1","gone"],"shared":true,"role":"\#(owner ? "owner" : "member")","othersCount":3,
         "members":[{"kind":"group","principal":"platform"},{"kind":"user","principal":"sam@example.org"}],
         "permissions":{"change":\#(may),"delete":\#(may),"share":\#(may),"addFiles":true,"addNotes":true,"reindex":\#(may)}}
        """#)
    }

    static func knowledgeBases() -> [LinkableKnowledgeBase] {
        decode(#"[{"id":"k1","name":"Runbooks","owned":true},{"id":"k2","name":"Post-mortems","owned":true}]"#) ?? []
    }

    static func fillParts(_ files: ProjectFilesModel, _ notes: ProjectNotesModel, _ past: PastChatsModel) {
        if let page: ProjectFiles = decode(#"""
        {"usedChars":52000,"maxPinnedChars":60000,"maxFiles":20,"maxFileBytes":20971520,"items":[
         {"id":"f1","name":"Incident runbook.pdf","status":"ready","size":482000,"chars":52000,"pinned":true,"hasText":true,"mine":true,"canManage":true},
         {"id":"f2","name":"A file with a very long name that goes on and on about the quarterly capacity review.docx","status":"pending","size":1200000,"addedBy":"Sam","canManage":true},
         {"id":"f3","name":"scan.pdf","status":"failed","size":9400000,"error":"No text could be read from it.","addedBy":"Sam","canManage":true}]}
        """#) {
            files.fill(page, adding: [FileAdder.Item(id: 1, name: "diagram.png", size: 100, sent: 40),
                                      FileAdder.Item(id: 2, name: "archive", failure: .folder)])
        }
        if let page: ProjectNotes = decode(#"""
        {"maxNotes":100,"maxNoteChars":2000,"maxPromptChars":8000,"items":[
         {"id":"n1","text":"Deploys go through the release branch; staging is reset every Monday.","source":"user","mine":true,"canManage":true},
         {"id":"n2","text":"The queue is drained before a failover.","source":"model","author":"Sam","canManage":false}]}
        """#) { notes.fill(page) }
        if let index: PastChatsIndex = decode(#"""
        {"state":"indexed","indexed":12,"indexing":0,"failed":0,"canManage":true,"embeddingModelChosen":false,
         "embeddingModelIds":["embed-small","embed-large"],"defaultEmbeddingModelId":"embed-small"}
        """#) { past.fill(index) }
    }

    static func rows(_ json: String) -> [ConversationSummary] {
        (try? JSONDecoder().decode([ConversationSummary].self, from: Data(json.utf8))) ?? []
    }

    private static func date(_ hours: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-hours * 3600))
    }

    static func chatRows(found: Bool = false, archived: Bool = false) -> [ConversationSummary] {
        let snippet = found
            ? #","snippet":{"text":"…we agreed to retry the upload three times before giving up","spans":[{"start":18,"end":23}],"from":"assistant","messageId":"m-a1"}"#
            : ""
        let gone = archived ? #","archivedAt":"\#(date(200))""# : ""
        let titles = ["Explain our retry policy", "Quota policy recommendation",
                      "A very long chat title that goes on and on about the retry policy, the backoff schedule, the queue depth and everything else we discussed on Tuesday",
                      "ترجمة إعلان الإطلاق", "Release notes outline", "Weekly status email"]
        let items = titles.enumerated().map { index, title in
            let project = index == 0 ? #","projectId":"p-infra""# : index == 4 ? #","projectId":"p-launch""# : ""
            let unread = index == 5 ? #","unread":true"# : ""
            let model = index == 3 ? "removed-model" : "oss"
            return #"{"id":"c\#(index)","title":"\#(title)","model":"\#(model)","lastActivityAt":"\#(date(Double(index * index * 9 + 1)))"\#(project)\#(unread)\#(gone)\#(snippet)}"#
        }
        return rows("[" + items.joined(separator: ",") + "]")
    }
}
#endif
