import XCTest
@testable import CereaCore

/// Every shape of the contract (`scripts/gen-api-fixtures.py`) decodes, and no property of it is
/// left without a field.
final class APIContractTests: XCTestCase {
    private func fixtures() throws -> [String: [String: JSONValue]] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/api-examples.json")
        return try JSONDecoder().decode([String: [String: JSONValue]].self, from: Data(contentsOf: file))
    }

    private struct Titled: Decodable { var title: String }
    private struct Deleted: Decodable { var deleted: Int }
    private struct Heard: Decodable { var text: String }
    private struct Updates: Decodable { @Lossy var updates: [ReplyUpdate] }
    private struct Discovery: Decodable { var name: String }

    private static func read<T: Decodable>(_ type: T.Type) -> (Data) throws -> Any {
        { try JSONDecoder().decode(T.self, from: $0) }
    }

    /// Not read by the client: its sign-in or nothing handles them.
    private let unused: Set<String> = [
        "DELETE /api/v3/conversations", "GET /api/v3/discovery",
        // Stream events read by name in `ReplyFold`.
        "Event_streamMessageEvents_end", "Event_streamMessageEvents_events_expired", "Event_streamMessageEvents_partDelta",
        "Event_streamMessageEvents_partEnd", "Event_streamMessageEvents_partReset", "Event_streamMessageEvents_partStart",
        "Event_streamMessageEvents_partEdit",
        // Computers, connector settings and code runs: no screen needs them.
        "Computer", "ConnectorDetail", "GET /api/v3/computers", "POST /api/v3/computers/upgrade",
        "GET /api/v3/browser/computers", "POST /api/v3/browser/open", "PUT /api/v3/browser/default",
        "POST /api/v3/connectors/sign-in", "POST /api/v3/conversations/{id}/code-runs/{executionId}/paused",
        // Feed events the app ignores.
        "Event_streamEvents_computer", "Event_streamEvents_connector",
    ]

    /// Properties the app has no use for.
    private let unread = [
        "web", "plan", "systemPrompt", "rootMessageId", "projectDefaults", "deletedSubAgents", "archivedSubAgents",
        "reply.serverNow", "ReplyState.serverNow", "parts[].separate", "Part.separate", "PartStart.separate",
        "stats.contextTokens", "files[].extractionReason", "files[].readerModel", "files[].readerFallback",
        "files[].language", "items[].detail", "items[].computer",
    ]

    private var shapes: [String: (Data) throws -> Any] {
        var out: [String: (Data) throws -> Any] = [
            "BackgroundTask": Self.read(BackgroundTask.self), "Connector": Self.read(Connector.self),
            "Conversation": Self.read(Conversation.self), "ConversationFile": Self.read(ConversationFile.self),
            "CustomModel": Self.read(CustomModel.self), "Settings": Self.read(Settings.self),
            "Message": Self.read(Message.self), "Part": Self.read(MessagePart.self), "PartStart": Self.read(MessagePart.self),
            "Update": Self.read(ReplyUpdate.self), "Upload": Self.read(Upload.self),
            "ReplyState": Self.read(ConversationReply.self),
            "SentMessage": Self.read(SentMessage.self),
            // A new chat as answered: a conversation, with the messages it starts with.
            "CreatedConversation": Self.read(Conversation.self),
            "Event_streamMessageEvents_draft": Self.read(ReplyDraft.self),
            "POST /api/v3/conversations/{id}/code-runs/{executionId}": Self.read(CodeRunAnswered.self),
            "POST /api/v3/conversations/{id}/messages/{messageId}/stop": Self.read(Acknowledged.self),
            "POST /api/v3/conversations/{id}/messages/{messageId}/wake": Self.read(Acknowledged.self),
            "Problem": { data in APIError.from(status: 400, data: data, retryAfter: nil) },
            "GET /api/v3/me": Self.read(Me.self),
            "GET /api/v3/approvals": Self.read(Page<Approval>.self),
            "GET /api/v3/billing-accounts": Self.read(Page<BillingAccount>.self),
            "GET /api/v3/connectors": Self.read(Page<Connector>.self),
            "GET /api/v3/conversations": Self.read(Page<ConversationSummary>.self),
            "GET /api/v3/conversations/{id}/files": Self.read(Page<ConversationFile>.self),
            "GET /api/v3/conversations/{id}/messages": Self.read(Page<Message>.self),
            "GET /api/v3/conversations/{id}/messages/{messageId}/cost": Self.read(MessageCost.self),
            "GET /api/v3/conversations/{id}/messages/{messageId}/tool-updates": Self.read(Updates.self),
            "GET /api/v3/conversations/{id}/subagents": Self.read(Page<SubAgent>.self),
            "GET /api/v3/conversations/{id}/subagents/{uuid}": Self.read(SubAgentDetail.self),
            "GET /api/v3/conversations/{id}/tasks": Self.read(Page<BackgroundTask>.self),
            "GET /api/v3/conversations/{id}/tasks/{taskId}": Self.read(TaskDetail.self),
            "GET /api/v3/custom-models": Self.read(Page<CustomModel>.self),
            "GET /api/v3/document-readers": Self.read(Page<DocumentReader>.self),
            "GET /api/v3/models": Self.read(Page<ChatModel>.self),
            "GET /api/v3/projects": Self.read(Page<Project>.self),
            "POST /api/v3/conversations/{id}/approvals/{approvalId}": Self.read(ApprovalAnswered.self),
            "POST /api/v3/conversations/{id}/title": Self.read(Titled.self),
            "POST /api/v3/transcriptions": Self.read(Heard.self),
            "Event_streamEvents_approval": Self.read(FeedApproval.self),
            "Event_streamEvents_conversation": Self.read(FeedEventShape.self),
            "Event_streamEvents_reply": Self.read(FeedReply.self),
            "Event_streamEvents_schedule_run": Self.read(ScheduleRun.self),
            "Event_streamEvents_snapshot": Self.read(FeedSnapshot.self),
            "Event_streamEvents_task": Self.read(FeedTask.self),
        ]
        // Every other stream event is an update.
        // Drafts are no longer events of their own, though a message can still hold one.
        for name in ["artifactDraft", "toolDraft"] {
            out["payload \(name)"] = Self.payloadShape(name)
        }
        for name in ["agentSession", "backgroundTask", "browse", "codeExecution", "elicitation", "file",
                     "compaction", "finalAnswer", "memory", "plan", "reasoning", "routerMetadata", "status", "subAgent", "title", "tool",
                     "turnState", "turnStats"] {
            out["Event_streamMessageEvents_\(name)"] = Self.read(ReplyUpdate.self)
            out["payload \(name)"] = Self.payloadShape(name)
        }
        return out
    }

    private static func payloadShape(_ name: String) -> (Data) throws -> Any {
        { data in
            let update = try JSONDecoder().decode(ReplyUpdate.self, from: data)
            XCTAssertNotNil(update.type.known, name)
            return try XCTUnwrap(payload(update), "the \(name) payload does not fit")
        }
    }

    private struct FeedEventShape: Decodable { var conversationId: String; var change: Open<ConversationChange> }

    private static func payload(_ u: ReplyUpdate) -> Any? {
        let all: [Any?] = [u.statusUpdate, u.titleUpdate, u.tool, u.file, u.finalAnswer, u.reasoningStatus, u.routerMetadata,
                           u.turnStats, u.elicitation, u.plan, u.subAgent, u.browse, u.memory, u.turnState, u.backgroundTask,
                           u.codeExecution, u.agentSession, u.compaction, u.artifactDraft, u.toolDraft]
        return all.compactMap { $0 }.first
    }

    /// Walks the example beside what was decoded from it: a key with no property, a list item that
    /// was dropped or an optional that stayed empty is named.
    private func missing(_ json: JSONValue, _ value: Any, _ path: String, into found: inout Set<String>) {
        // An update's payload is kept as it came, under its kind's name (checked on its own).
        if value is JSONValue || value is [String: JSONValue] || value is ReplyUpdate { return }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let inner = mirror.children.first?.value else {
                if json != .null { found.insert("\(path) is nil") }
                return
            }
            return missing(json, inner, path, into: &found)
        }
        // `Open` is its string.
        if mirror.children.count == 1, mirror.children.first?.label == "raw" { return }
        switch json {
        case .array(let items):
            let decoded = mirror.children.map(\.value)
            if decoded.count != items.count { found.insert("\(path) has \(decoded.count) of \(items.count)") }
            for (item, child) in zip(items, decoded) { missing(item, child, path + "[]", into: &found) }
        case .object(let object):
            if mirror.displayStyle == .dictionary { return }
            var children: [String: Any] = [:]
            for case (let label?, let child) in mirror.children {
                if label.hasPrefix("_") {
                    children[String(label.dropFirst())] = Mirror(reflecting: child).children.first!.value
                } else {
                    children[label] = child
                }
            }
            for (key, child) in object {
                // `SentMessage` spells `messageId` as `messageID`.
                if let property = children[key] ?? children.first(where: { $0.key.lowercased() == key.lowercased() })?.value {
                    missing(child, property, "\(path).\(key)", into: &found)
                }
                else { found.insert("\(path).\(key) has no property") }
            }
        default: break
        }
    }

    func testEveryShapeDecodesWholeAndWithOnlyWhatIsRequired() throws {
        let fixtures = try fixtures()
        let shapes = shapes
        XCTAssertEqual(Set(fixtures.keys).subtracting(shapes.keys).subtracting(unused), [], "shapes with no type")
        for (name, decode) in shapes {
            let examples = try XCTUnwrap(fixtures[name], "no example of \(name)")
            for (variant, example) in examples {
                do {
                    let value = try decode(try JSONEncoder().encode(example))
                    // The raw payload of an update is under its kind's name, and `pad` is noise.
                    if name.hasPrefix("payload ") || name == "Problem" || name == "Update"
                        || name == "CreatedConversation" || name.hasPrefix("Event_streamMessageEvents_") { continue }
                    var found: Set<String> = []
                    missing(example, value, name, into: &found)
                    found = found.filter { line in
                        !unread.contains { line.hasSuffix(" has no property") && ("." + line).contains("." + $0 + " ") }
                    }
                    XCTAssertEqual(found, [], "\(name) \(variant)")
                } catch {
                    XCTFail("\(name) \(variant): \(error)")
                }
            }
        }
    }

    func testUpdatePayloadsKeepEveryProperty() throws {
        var found: Set<String> = []
        for (name, examples) in try fixtures() where name.hasPrefix("payload ") {
            let kind = String(name.dropFirst("payload ".count))
            let full = try XCTUnwrap(examples["full"])
            let update = try JSONDecoder().decode(ReplyUpdate.self, from: JSONEncoder().encode(full))
            let payload = try XCTUnwrap(Self.payload(update), name)
            missing(try XCTUnwrap(full[kind]), payload, kind, into: &found)
        }
        XCTAssertEqual(found.filter { !$0.hasSuffix("stats.contextTokens has no property") }, [])
    }

    func testUnknownThingsNeverFailAndABadItemDoesNotLoseTheList() throws {
        let page = try JSONDecoder().decode(Page<Message>.self, from: Data("""
            {"items":[{"id":"a","role":"narrator","status":"dozing","new":{"x":1},
                       "parts":[{"type":"hologram","id":"p0","text":"t","complete":true},{"oops":1}],
                       "updates":[{"type":"teleport","subtype":"go","id":"u","afterPart":1,"teleport":{"to":"x"}},
                                  {"type":"tool","id":"t","afterPart":0,"tool":{"uuid":5}}],
                       "children":[],"files":[]},
                      {"no":"id"}, 7],
             "nextCursor":null,"total":3}
            """.utf8))
        XCTAssertEqual(page.items.map(\.id), ["a"])
        let message = page.items[0]
        XCTAssertNil(message.role.known)
        XCTAssertEqual(message.role.raw, "narrator")
        XCTAssertEqual(message.parts.count, 1)
        XCTAssertEqual(message.updates.count, 2)
        XCTAssertNil(message.updates[0].type.known)
        XCTAssertEqual(message.updates[0].payload["to"], .string("x"))
        XCTAssertNil(message.updates[1].tool)
    }

    func testAnErrorNeverQuotesTheServersText() {
        let error = APIError.from(status: 409, data: Data(#"{"code":"conflict","detail":"SECRET title","requestId":"r1"}"#.utf8),
                                  retryAfter: 3)
        XCTAssertEqual(error.detail, "SECRET title")
        XCTAssertEqual(error.retryAfter, 3)
        for text in ["\(error)", String(reflecting: error), error.localizedDescription, "\([error])"] {
            XCTAssertFalse(text.contains("SECRET"), text)
        }
        var dumped = ""
        dump(error, to: &dumped)
        XCTAssertFalse(dumped.contains("SECRET"))
        let proxy = APIError.from(status: 502, data: Data("<html>".utf8), retryAfter: nil)
        XCTAssertEqual(proxy.code, Open(.unavailable))
    }

    #if os(macOS) || os(Linux)
    func testTheServersOwnUpstreamFailureIsNotShownAsNoConnection() {
        let own = APIError.from(status: 502, data: Data(#"{"code":"upstream_error","detail":"The document service failed."}"#.utf8),
                                retryAfter: nil)
        XCTAssertEqual(ChatEngine.problem(of: own), .server("The document service failed."))
        let proxy = APIError.from(status: 502, data: Data("<html>".utf8), retryAfter: nil)
        XCTAssertEqual(ChatEngine.problem(of: proxy), .offline)
    }
    #endif
}
