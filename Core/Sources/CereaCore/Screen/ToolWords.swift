import Foundation

/// What a call of one of Cerea's own tools did, as the web's `toolStep` reads it. The app words it.
/// Only calls the server marks as its own are read so: a connector may offer any of these names.
public enum ToolWords: String, Equatable, Sendable, CaseIterable {
    case searchFiles, readFile, changeFile, writeFile, runCode, webSearch, webRead, searchChats, searchKnowledge, look
    case createDocument, convertDocument, extractText, transcribe, createImage, createArtifact, changeArtifact, readArtifact
    case updatePlan, askUser, delegate, research, loadSkill, remember, forget, saveNote, removeNote
    case addKnowledge, updateKnowledge, listKnowledge, schedule
    case agentList, agentStart, agentSend, agentRead, agentStop, agentDelete
    case taskStart, taskRead, taskList, taskCancel, taskSend
    case helpersList, helpersArchive, helpersRestore, helpersDelete
    /// The assistant made a connector's tools available: a line, not work the user asked for.
    case loadTools
}

public struct ToolStep: Equatable, Sendable {
    public var words: ToolWords
    /// What it was about: a file's name, a query, a host. Empty when the call does not say.
    public var object: String = ""
    /// The whole path or address when `object` shows part of it.
    public var title: String? = nil

    public init(words: ToolWords, object: String = "", title: String? = nil) {
        self.words = words; self.object = object; self.title = title
    }
}

public enum ToolSteps {
    /// Nil for a tool without words: it keeps its name.
    public static func step(name: String, parameters: [String: JSONValue]) -> ToolStep? {
        func text(_ keys: String...) -> String {
            for key in keys {
                if let value = parameters[key]?.string, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
            return ""
        }
        func object(_ words: ToolWords, _ keys: String...) -> ToolStep {
            var found = ""
            for key in keys where found.isEmpty { found = text(key) }
            return ToolStep(words: words, object: line(found))
        }
        func file(_ words: ToolWords, _ keys: [String] = ["filePath", "file_path", "filepath", "path", "file"]) -> ToolStep {
            var found = ""
            for key in keys where found.isEmpty { found = text(key) }
            let path = line(found, max: 300)
            let last = line(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "")
            return ToolStep(words: words, object: last, title: !last.isEmpty && last != path ? path : nil)
        }
        func page() -> ToolStep {
            let given = text("url").trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = given.contains(":") ? given : "https://" + given
            guard !given.isEmpty, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = url.host(), !host.isEmpty else { return ToolStep(words: .webRead) }
            return ToolStep(words: .webRead, object: line(host), title: line(raw, max: 300))
        }

        switch name {
        case "web_search": return object(.webSearch, "query")
        case "web_fetch", "web_fetch_structured": return page()
        case "search_past_chats": return object(.searchChats, "query")
        case "search_knowledge": return object(.searchKnowledge, "query")
        case "doc_read", "doc_outline": return file(.readFile)
        case "doc_edit": return file(.changeFile)
        case "doc_create", "doc_create_from_template": return file(.createDocument, ["file_name"])
        case "convert_document": return file(.convertDocument, ["file"])
        case "doc_extract": return file(.extractText, ["file"])
        case "transcribe": return file(.transcribe, ["file"])
        case "look_doc", "view_image": return file(.look, ["file"])
        case "generate_image": return ToolStep(words: .createImage)
        case "artifact":
            switch parameters["command"]?.string {
            case "create": return ToolStep(words: .createArtifact)
            case "update", "rewrite": return ToolStep(words: .changeArtifact)
            case "view", "read": return ToolStep(words: .readArtifact)
            default: return nil
            }
        case "execute_code": return ToolStep(words: .runCode)
        case "update_plan": return ToolStep(words: .updatePlan)
        case "ask_user_question": return ToolStep(words: .askUser)
        case "delegate": return object(.delegate, "title")
        case "research": return ToolStep(words: .research)
        case "load_skill": return object(.loadSkill, "name")
        case "load_skill_file": return file(.readFile, ["path", "file"])
        case "remember": return ToolStep(words: .remember)
        case "forget": return ToolStep(words: .forget)
        case "remember_for_project": return ToolStep(words: .saveNote)
        case "forget_for_project": return ToolStep(words: .removeNote)
        case "add_knowledge_file": return ToolStep(words: .addKnowledge)
        case "replace_knowledge_file": return ToolStep(words: .updateKnowledge)
        case "list_knowledge_files": return ToolStep(words: .listKnowledge)
        case "schedule": return object(.schedule, "name")
        case "agent_sessions": return ToolStep(words: .agentList)
        case "agent_start": return object(.agentStart, "title")
        case "agent_send": return ToolStep(words: .agentSend)
        case "agent_read": return ToolStep(words: .agentRead)
        case "agent_stop": return ToolStep(words: .agentStop)
        case "agent_delete": return ToolStep(words: .agentDelete)
        case "task_start": return object(.taskStart, "title")
        case "task_read": return ToolStep(words: .taskRead)
        case "tasks": return ToolStep(words: .taskList)
        case "task_cancel": return ToolStep(words: .taskCancel)
        case "task_send": return ToolStep(words: .taskSend)
        case "helpers":
            switch parameters["action"]?.string {
            case "list": return ToolStep(words: .helpersList)
            case "archive": return ToolStep(words: .helpersArchive)
            case "restore": return ToolStep(words: .helpersRestore)
            case "delete": return ToolStep(words: .helpersDelete)
            default: return nil
            }
        case "load_tools":
            let asked: [String]
            if let list = parameters["connectors"]?.array {
                asked = list.compactMap(\.string)
            } else if let joined = parameters["connectors"]?.string {
                // An array argument is stored as JSON text.
                if joined.hasPrefix("["), let list = try? JSONDecoder().decode([String].self, from: Data(joined.utf8)) {
                    asked = list
                } else {
                    asked = joined.components(separatedBy: ",")
                }
            } else {
                asked = []
            }
            let names = asked.map { line($0) }.filter { !$0.isEmpty }.joined(separator: ", ")
            return names.isEmpty ? nil : ToolStep(words: .loadTools, object: names)
        default: return nil
        }
    }

    /// One line of plain text, without control and direction characters, clipped.
    public static func line(_ value: String, max: Int = 60) -> String {
        var out = ""
        var space = false
        for scalar in value.unicodeScalars.prefix(2000) {
            let category = scalar.properties.generalCategory
            if category == .control || category == .format || scalar.properties.isWhitespace { space = true; continue }
            if space && !out.isEmpty { out.append(" ") }
            space = false
            out.unicodeScalars.append(scalar)
        }
        return out.count > max ? String(out.prefix(max - 1)) + "…" : out
    }
}
