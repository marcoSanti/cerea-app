import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Folders, files, git, terminals, cloud environments and the calls on one session. As the other
/// agent calls they need a sign-in of the last 7 days, and those that change something on a
/// computer can answer `computer_did_not_answer`: it may have been done.
extension CereaClient {
    private static func of(_ computer: String, _ workspace: String) -> [(String, String?)] {
        [("computerId", computer), ("workspaceId", workspace)]
    }
    private static func session(_ ref: AgentRef) -> [String: JSONValue] {
        ["computerId": .string(ref.computer), "agentId": .string(ref.agent)]
    }
    private static func session(_ ref: AgentRef) -> [(String, String?)] {
        [("computerId", ref.computer), ("agentId", ref.agent)]
    }
    private static func at(_ computer: String, _ workspace: String) -> [String: JSONValue] {
        ["computerId": .string(computer), "workspaceId": .string(workspace)]
    }

    private func send(_ method: String, _ path: [String], _ body: [String: JSONValue],
                      timeout: TimeInterval = CereaClient.computerWait) async throws {
        try await perform(Call(method: method, path: path, body: try Self.json(body), timeout: timeout))
    }
    private func ask<T: Decodable>(_ method: String, _ path: [String], _ body: [String: JSONValue],
                                   timeout: TimeInterval = CereaClient.computerWait) async throws -> T {
        try await decode(Call(method: method, path: path, body: try Self.json(body), timeout: timeout))
    }
    private func read<T: Decodable>(_ path: [String], _ query: [(String, String?)],
                                    timeout: TimeInterval = CereaClient.computerWait) async throws -> T {
        try await decode(Call(path: path, query: query, timeout: timeout))
    }
    private func drop(_ path: [String], _ query: [(String, String?)]) async throws {
        try await perform(Call(method: "DELETE", path: path, query: query, timeout: Self.computerWait))
    }

    // MARK: Folders

    public func openFolder(computer: String, path: String, title: String? = nil) async throws -> CodeWorkspace {
        var body: [String: JSONValue] = ["computerId": .string(computer), "path": .string(path)]
        if let title, !title.isEmpty { body["title"] = .string(title) }
        return try await ask("POST", ["workspaces"], body)
    }

    public func addWorktree(computer: String, from: String, branch: String, base: String?,
                            title: String? = nil) async throws -> CodeWorkspace {
        var worktree: [String: JSONValue] = ["from": .string(from), "branch": .string(branch)]
        if let base, !base.isEmpty { worktree["base"] = .string(base) }
        var body: [String: JSONValue] = ["computerId": .string(computer), "worktree": .object(worktree)]
        if let title, !title.isEmpty { body["title"] = .string(title) }
        return try await ask("POST", ["workspaces"], body)
    }

    public func renameFolder(computer: String, workspace: String, to name: String) async throws {
        try await send("PATCH", ["workspaces"], Self.at(computer, workspace).merging(["name": .string(name)]) { a, _ in a })
    }

    public func removeFolder(computer: String, workspace: String, removeWorktree: Bool = false,
                             force: Bool = false) async throws {
        try await drop(["workspaces"], Self.of(computer, workspace)
                       + [("removeWorktree", removeWorktree ? "true" : nil), ("force", force ? "true" : nil)])
    }

    public func folderSuggestions(computer: String, prefix: String) async throws -> [CodeFolderSuggestion] {
        struct Answer: Decodable { @Lossy var items: [CodeFolderSuggestion] }
        let answer: Answer = try await read(["workspaces", "folders"], [("computerId", computer), ("prefix", prefix)])
        return answer.items
    }

    public func codeWorkspaces(computer: String) async throws -> [CodeWorkspace] {
        var out: [CodeWorkspace] = [], cursor: String?
        for _ in 0..<20 {
            let page: Page<CodeWorkspace> = try await read(["workspaces"], [("computerId", computer), ("cursor", cursor), ("limit", "200")])
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    // MARK: Files

    public func files(computer: String, workspace: String, path: String, ignored: Bool) async throws -> CodeFileList {
        try await read(["workspaces", "files"], Self.of(computer, workspace)
                       + [("path", path.isEmpty ? nil : path), ("ignored", ignored ? "true" : nil)])
    }

    public func fileContent(computer: String, workspace: String, path: String, offset: Int = 0,
                            length: Int? = nil) async throws -> CodeFileContent {
        try await read(["workspaces", "files", "content"], Self.of(computer, workspace)
                       + [("path", path), ("offset", offset > 0 ? String(offset) : nil), ("length", length.map(String.init))])
    }

    public func fileDetail(computer: String, workspace: String, path: String) async throws -> CodeFileEntry {
        struct Answer: Decodable { var entry: CodeFileEntry }
        let answer: Answer = try await read(["workspaces", "files", "detail"], Self.of(computer, workspace) + [("path", path)])
        return answer.entry
    }

    /// Written only if the file is still at `baseRevision` (nil: it must not exist).
    public func saveFile(computer: String, workspace: String, path: String, content: String,
                         baseRevision: String?) async throws -> CodeFileEntry {
        struct Answer: Decodable { var entry: CodeFileEntry }
        var body = Self.at(computer, workspace)
        body["path"] = .string(path)
        body["content"] = .string(content)
        body["baseRevision"] = baseRevision.map(JSONValue.string) ?? .null
        let answer: Answer = try await ask("PUT", ["workspaces", "files", "content"], body)
        return answer.entry
    }

    /// A raster picture, to be shown; the server hands over up to 8 MiB.
    public func workspaceImage(computer: String, workspace: String, path: String) async throws -> Data {
        try await perform(Call(path: ["workspaces", "files", "download"], query: Self.of(computer, workspace)
                               + [("path", path), ("as", "image")], timeout: 300)).0
    }

    public func deleteFile(computer: String, workspace: String, path: String, baseRevision: String) async throws {
        try await drop(["workspaces", "files", "content"], Self.of(computer, workspace)
                       + [("path", path), ("baseRevision", baseRevision)])
    }

    public func fileStatus(computer: String, workspace: String) async throws -> CodeFileStatus {
        try await read(["workspaces", "files", "status"], Self.of(computer, workspace))
    }

    public func searchFiles(computer: String, workspace: String, names: Bool, query: String, glob: String = "",
                            regex: Bool = false, caseSensitive: Bool = false) async throws -> CodeSearchResult {
        try await read(["workspaces", "files", "search"], Self.of(computer, workspace) + [
            ("in", names ? "names" : "contents"), ("q", query), ("glob", glob.isEmpty ? nil : glob),
            ("regex", regex ? "true" : nil), ("caseSensitive", caseSensitive ? "true" : nil), ("limit", "200"),
        ])
    }

    #if os(macOS) || os(Linux)
    /// Where the bytes of a file, or a folder as a zip, come from.
    func agentArtifacts(_ ref: AgentRef, cursor: String?) async throws -> CodeAgentArtifacts {
        try await read(["agents", "artifacts"], [("computerId", ref.computer), ("sessionId", ref.agent),
                                                 ("cursor", cursor)])
    }
    #endif

    func downloadCall(computer: String, workspace: String, path: String, zip: Bool) -> Call {
        Call(path: ["workspaces", "files", "download"], query: Self.of(computer, workspace)
             + [("path", path), ("as", zip ? "zip" : "file")], timeout: 3600)
    }

    public func startFileUpload(computer: String, workspace: String, directory: String, path: String, size: Int,
                                overwrite: Bool) async throws -> String {
        struct Answer: Decodable { var uploadId: String }
        var body = Self.at(computer, workspace)
        body["dir"] = .string(directory.isEmpty ? "." : directory)
        body["path"] = .string(path)
        body["size"] = .int(size)
        body["mkdirs"] = .bool(true)
        if overwrite { body["overwrite"] = .bool(true) }
        let answer: Answer = try await ask("POST", ["workspaces", "uploads"], body)
        return answer.uploadId
    }

    public func sendFilePiece(computer: String, workspace: String, upload: String, offset: Int, bytes: Data) async throws {
        try await perform(Call(method: "PATCH", path: ["workspaces", "uploads"], query: Self.of(computer, workspace)
                               + [("uploadId", upload), ("offset", String(offset))], body: bytes,
                               headers: ["Content-Type": "application/octet-stream"], timeout: 300))
    }

    public func finishFileUpload(computer: String, workspace: String, upload: String) async throws {
        var body = Self.at(computer, workspace)
        body["uploadId"] = .string(upload)
        try await send("POST", ["workspaces", "uploads", "finish"], body, timeout: 300)
    }

    public func dropFileUpload(computer: String, workspace: String, upload: String) async throws {
        try await drop(["workspaces", "uploads"], Self.of(computer, workspace) + [("uploadId", upload)])
    }

    // MARK: Git

    public func gitState(computer: String, workspace: String) async throws -> CodeGitState {
        try await read(["workspaces", "git"], Self.of(computer, workspace))
    }

    public func gitDiff(computer: String, workspace: String, path: String, staged: Bool) async throws -> CodeGitDiff {
        try await read(["workspaces", "git", "diff"], Self.of(computer, workspace)
                       + [("path", path), ("staged", staged ? "true" : "false")])
    }

    public func gitStage(computer: String, workspace: String, paths: [String], staged: Bool) async throws {
        var body = Self.at(computer, workspace)
        body["paths"] = .array(paths.map(JSONValue.string))
        body["staged"] = .bool(staged)
        try await send("POST", ["workspaces", "git", "stage"], body)
    }

    public func gitCommit(computer: String, workspace: String, message: String) async throws -> CodeCommit {
        var body = Self.at(computer, workspace)
        body["message"] = .string(message)
        return try await ask("POST", ["workspaces", "git", "commit"], body, timeout: 150)
    }

    public func gitBranches(computer: String, workspace: String) async throws -> CodeBranches {
        try await read(["workspaces", "git", "branches"], Self.of(computer, workspace))
    }

    public func gitBranch(computer: String, workspace: String, create: Bool, name: String) async throws -> CodeBranches {
        var body = Self.at(computer, workspace)
        body["action"] = .string(create ? "create" : "switch")
        body["name"] = .string(name)
        return try await ask("POST", ["workspaces", "git", "branches"], body)
    }

    // MARK: Terminals

    public func terminals(computer: String, workspace: String) async throws -> [CodeTerminal] {
        var out: [CodeTerminal] = [], cursor: String?
        for _ in 0..<10 {
            let page: Page<CodeTerminal> = try await read(["terminals"], Self.of(computer, workspace) + [("cursor", cursor), ("limit", "100")])
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    public func startTerminal(computer: String, workspace: String, columns: Int, rows: Int) async throws -> CodeTerminal {
        var body = Self.at(computer, workspace)
        body["cols"] = .int(columns)
        body["rows"] = .int(rows)
        return try await ask("POST", ["terminals"], body)
    }

    public func renameTerminal(computer: String, terminal: String, to name: String) async throws {
        try await send("PATCH", ["terminals"], ["computerId": .string(computer), "terminalId": .string(terminal),
                                                "name": .string(name)])
    }

    public func endTerminal(computer: String, terminal: String, force: Bool = false) async throws {
        try await drop(["terminals"], [("computerId", computer), ("terminalId", terminal), ("force", force ? "true" : nil)])
    }

    public func terminalTicket(computer: String, terminal: String) async throws -> String {
        struct Answer: Decodable { var ticket: String }
        let answer: Answer = try await ask("POST", ["terminals", "ticket"],
                                           ["computerId": .string(computer), "terminalId": .string(terminal)], timeout: 30)
        return answer.ticket
    }

    /// The WebSocket of a ticket: the server's own address with `ws` or `wss`. It carries no token;
    /// the ticket is the pass.
    public func terminalSocket(ticket: String, from: UInt64?) async throws -> URL {
        #if DEBUG
        // Pictures have no server to ask for its API, and their stand-in terminal reads no address.
        if stand != nil { return session.server }
        #endif
        let request = try await self.request(Call(path: ["terminals", "connect"], query: [
            ("ticket", ticket), ("from", from.map { String($0) }),
        ]))
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SignInError.unsafeAddress
        }
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        guard let out = parts.url else { throw SignInError.unsafeAddress }
        return out
    }

    // MARK: Cloud environments

    public func cloudEnvironments() async throws -> CodeCloudList {
        try await read(["cloud-environments"], [], timeout: 60)
    }

    public func createCloudEnvironment(name: String) async throws -> CodeCloudEnvironment {
        try await ask("POST", ["cloud-environments"], name.isEmpty ? [:] : ["name": .string(name)], timeout: 600)
    }

    public func renameCloudEnvironment(_ id: String, to name: String) async throws {
        try await send("PATCH", ["cloud-environments"], ["environmentId": .string(id), "name": .string(name)])
    }

    public func deleteCloudEnvironment(_ id: String) async throws {
        try await drop(["cloud-environments"], [("environmentId", id)])
    }

    public func startCloudEnvironment(_ id: String) async throws {
        try await send("POST", ["cloud-environments", "start"], ["environmentId": .string(id)], timeout: 300)
    }

    public func stopCloudEnvironment(_ id: String) async throws {
        try await send("POST", ["cloud-environments", "stop"], ["environmentId": .string(id)], timeout: 300)
    }

    // MARK: One session

    public func compactAgent(_ ref: AgentRef) async throws {
        try await send("POST", ["agents", "compact"], Self.session(ref))
    }

    /// Back to just before `message`; nil takes that back.
    public func revertAgent(_ ref: AgentRef, message: String?) async throws {
        var body: [String: JSONValue] = Self.session(ref)
        body["messageId"] = message.map(JSONValue.string) ?? .null
        try await send("POST", ["agents", "revert"], body)
    }

    public func handoffAgent(_ ref: AgentRef, prompt: String, target: String?, workspace: String?, mode: String?,
                             model: String?, upto: String?, native: Bool) async throws -> CodeHandoff {
        var body: [String: JSONValue] = Self.session(ref)
        body["prompt"] = .string(prompt)
        body["carry"] = .bool(true)
        if let target, target != ref.computer { body["targetComputerId"] = .string(target) }
        if let workspace { body["workspaceId"] = .string(workspace) }
        if let mode { body["modeId"] = .string(mode) }
        if let model { body["modelId"] = .string(model) }
        if let upto { body["uptoMessageId"] = .string(upto) }
        if native { body["native"] = .bool(true) }
        return try await ask("POST", ["agents", "handoff"], body, timeout: 180)
    }

    public func agentUsage(_ ref: AgentRef) async throws -> CodeUsage {
        try await read(["agents", "usage"], Self.session(ref), timeout: 60)
    }

    public func agentRules(_ ref: AgentRef) async throws -> CodeRules {
        try await read(["agents", "rules"], Self.session(ref))
    }

    public func removeAgentRule(_ ref: AgentRef, rule: String) async throws {
        try await drop(["agents", "rules"], Self.session(ref) + [("ruleId", rule)])
    }

    public func reviewerStatus() async throws -> CodeReviewerStatus {
        try await read(["agents", "auto-approval", "status"], [], timeout: 60)
    }

    public func sessionConnectors(_ ref: AgentRef) async throws -> CodeSessionConnectors {
        try await read(["agents", "session-connectors"], Self.session(ref))
    }

    public func setSessionConnectors(_ ref: AgentRef, keys: [String]) async throws -> [String] {
        struct Answer: Decodable { @Lossy var selected: [String] }
        var body: [String: JSONValue] = Self.session(ref)
        body["keys"] = .array(keys.map(JSONValue.string))
        let answer: Answer = try await ask("PUT", ["agents", "session-connectors"], body)
        return answer.selected
    }

    public func reviewMarks(_ ref: AgentRef, turn: String) async throws -> [CodeReviewMark] {
        var out: [CodeReviewMark] = [], cursor: String?
        for _ in 0..<10 {
            let page: Page<CodeReviewMark> = try await read(["agents", "review-marks"],
                                                            Self.session(ref) + [("turn", turn), ("cursor", cursor), ("limit", "200")])
            out += page.items
            cursor = page.nextCursor
            if cursor == nil { break }
        }
        return out
    }

    public func saveReviewMark(_ ref: AgentRef, turn: String, _ mark: CodeReviewMark) async throws {
        var body: [String: JSONValue] = Self.session(ref)
        body["turn"] = .string(turn)
        body["path"] = .string(mark.path)
        body["pair"] = .string(mark.pair)
        body["kept"] = .bool(mark.kept)
        body["deleted"] = .bool(mark.deleted)
        body["keptHunks"] = .array(mark.keptHunks.map(JSONValue.string))
        body["reverted"] = .array(mark.reverted.map(JSONValue.string))
        try await send("PUT", ["agents", "review-marks"], body)
    }

    public func turnChanges(_ ref: AgentRef, scope: String, message: String?) async throws -> AgentChangesRecord {
        try await read(["agents", "changes"], Self.session(ref) + [("scope", scope), ("messageId", message)])
    }
}
