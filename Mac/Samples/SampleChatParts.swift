#if DEBUG
import CereaCore
import Foundation

/// Sample chats for tool rows, formulas, helpers, details and failures.
extension Samples {
    private static func decoded<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func said(_ id: String, _ text: String) -> MessageState {
        MessageState(id: id, role: .user, blocks: [.markdown(text)], time: ago(0.2))
    }

    private static func answered(_ id: String, _ blocks: [BlockState]) -> MessageState {
        MessageState(id: id, role: .assistant, blocks: blocks, time: ago(0.2), model: "GPT-OSS 120B")
    }

    /// Buttons that are only shown where something can answer them.
    static var chatActions: ChatActions {
        var actions = ChatActions()
        actions.appSession = { McpAppSession.sample($0) }
        actions.continueReply = { _, _ in }
        actions.retryModel = { _, _ in }
        actions.retryEffort = { _, _ in }
        actions.defaultEffort = {}
        actions.transcribe = { _, _, _ in nil }
        actions.export = { _ in nil }
        actions.knowledgeChoices = { [.init(id: "k1", name: "Contracts"), .init(id: "k2", name: "Lab notes")] }
        return actions
    }

    private static func tool(_ id: String, _ name: String, _ words: ToolWords, _ object: String,
                             state: RunState = .done) -> ToolCallState {
        var call = ToolCallState(id: id, name: name, state: state)
        call.step = ToolStep(words: words, object: object)
        return call
    }

    static var toolWords: TranscriptState {
        var search = tool("w1", "web_search", .webSearch, "usage quotas for a shared model gateway")
        search.hits = [
            SearchHit(title: "Layered usage limits", url: URL(string: "https://docs.example.org/limits")!,
                      snippet: "Per user, per team and a global ceiling, each on its own window."),
            SearchHit(title: "Quotas that people understand", url: URL(string: "https://blog.example.net/quotas")!),
        ]
        search.startsOpen = true
        var code = tool("w4", "execute_code", .runCode, "", state: .running)
        code.progress = LiveProgress(done: 3, total: 8, lines: ["reading contract.pdf", "page 3 of 8"])
        code.nested = [tool("n1", "read_file", .readFile, "contract.pdf"),
                       tool("n2", "search_files", .searchFiles, "retry")]
        var writing = tool("w5", "create_artifact", .createArtifact, "", state: .running)
        writing.step = nil
        writing.writingBytes = 12_600
        return TranscriptState(messages: [
            said("tw-u", "Find how others set quotas, then check our contract."),
            answered("tw-a", [
                .reasoning(ReasoningState(text: "Search first, then read the file.", seconds: 4)),
                .tool(search),
                // As the app folds a reply: the marker a model writes becomes a link.
                .markdown(Citations.replaced(in: "Most gateways use three layers【https://docs.example.org/limits】. I am checking the contract.")),
                .tool(tool("w2", "read_file", .readFile, "contract.pdf")),
                .tool(tool("w3", "fetch_url", .webRead, "docs.example.org", state: .failed)),
                .tool(code),
                .tool(writing),
            ]),
        ])
    }

    static var formulas: TranscriptState {
        TranscriptState(messages: [
            said("f-u", "Show the quadratic formula, a sum, a matrix and a reaction."),
            answered("f-a", [.markdown(#"""
            The roots of $ax^2+bx+c=0$ are

            $$x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}$$

            and the sum of the first $n$ squares is $\sum_{k=1}^{n} k^2 = \frac{n(n+1)(2n+1)}{6}$.

            \[ \int_0^{\infty} e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}, \qquad A = \begin{pmatrix} a & b \\ c & d \end{pmatrix} \]

            Burning methane: $\ce{CH4 + 2O2 -> CO2 + 2H2O}$. It costs $5 to run and $10 to store.

            Something too unusual stays as written: $$\unknowncommand{x}$$

            ```mermaid
            graph TD; A[Ask] --> B[Answer]
            ```
            """#)]),
        ])
    }

    static var helpers: TranscriptState {
        var read = SubAgentState(id: "s1", title: "Read the three contracts", state: .running,
                                 steps: [tool("st1", "read_file", .readFile, "contract-a.pdf"),
                                         tool("st2", "read_file", .readFile, "contract-b.pdf", state: .running)])
        read.phase = .working
        read.model = "qwen3-coder"
        read.activity = "Reading contract-b.pdf"
        var research = SubAgentState(id: "s2", title: "Research retry policies", state: .done, steps: [])
        research.kind = .research
        research.phase = .done
        research.model = "gpt-oss-120b"
        research.answer = "Most vendors retry **three times** with exponential backoff."
        research.startsOpen = true
        var browse = SubAgentState(id: "s3", title: "Check the status page", state: .failed, steps: [])
        browse.kind = .browse
        browse.phase = .stopped
        browse.failure = "The page asked for a sign-in."
        var plan = TaskCardState(id: "p1", title: "Compare the contracts in `~/contracts/2026`", state: .running)
        plan.kind = .plan
        plan.steps = [LiveStep(label: "Read the contracts", state: .done), LiveStep(label: "List differences", state: .running),
                      LiveStep(label: "Ask legal", state: .skipped), LiveStep(label: "Write the summary", state: .pending)]
        var task = TaskCardState(id: "k1", title: "Index last year's tickets", state: .done, detail: "214 tickets read")
        task.result = "214 tickets, 31 about timeouts."
        task.followUp = true
        var blocks: [BlockState] = [.task(plan), .subAgent(read), .subAgent(research), .subAgent(browse), .task(task)]
        if let memory = decoded(MemoryUpdate.self, #"{"uuid":"m1","action":"remembered","text":"Prefers short summaries","memoryId":"x"}"#) {
            blocks.append(.memory(memory))
        }
        blocks.append(.compaction(running: false, summary: "The user compares three contracts."))
        blocks.append(.markdown("I will write the summary when the helper is done."))
        blocks.append(.waiting(until: Date().addingTimeInterval(245), reason: "the other helper"))
        return TranscriptState(messages: [said("h-u", "Compare our contracts."), answered("h-a", blocks)])
    }

    static var sampleWork: WorkTranscriptState {
        let entries = [
            #"{"kind":"asked","text":"Read the three contracts and list how retries differ."}"#,
            #"{"kind":"call","id":"c1","tool":"read_file","builtin":true,"args":"{\"path\":\"contract-a.pdf\"}","outcome":"ok","result":"12 pages"}"#,
            #"{"kind":"call","id":"c2","tool":"web_search","builtin":true,"args":"{\"query\":\"retry backoff\"}","outcome":"refused"}"#,
            #"{"kind":"wrote","text":"Contract A retries **twice**, contract B five times."}"#,
        ].compactMap { decoded(TranscriptEntry.self, $0) }
        return WorkTranscriptState(title: "Read the three contracts", model: "qwen3-coder", state: "running",
                                   entries: entries, loading: false)
    }

    /// What "In This Chat" lists of a chat at work: helpers and tasks, one of each finished.
    static var chatWork: ChatWorkList {
        let helpers = [
            #"{"uuid":"w1","messageId":"a","title":"Read the three contracts","model":"qwen3-coder","kind":"delegate","status":"running"}"#,
            #"{"uuid":"w2","messageId":"a","title":"Research retry policies","model":"gpt-oss-120b","kind":"research","status":"done"}"#,
        ].compactMap { decoded(SubAgent.self, $0) }
        let tasks = [
            #"{"id":"t1","conversationId":"markdown","title":"Index last year's tickets","state":"interrupted"}"#,
            #"{"id":"t2","conversationId":"markdown","title":"Check the order totals","state":"done"}"#,
        ].compactMap { decoded(CereaCore.BackgroundTask.self, $0) }
        return ChatWorkList(subAgents: helpers, tasks: tasks)
    }

    static var details: TranscriptState {
        var asked = said("de-u", (1...30).map { "Line \($0) of a long list of requirements." }.joined(separator: "\n"))
        asked.dictated = true
        var reply = answered("de-a", [.markdown("Noted. All thirty are covered.")])
        reply.route = decoded(Route.self, #"{"route":"coding","model":"vendor/qwen3-coder","provider":"local"}"#)
        reply.stats = decoded(TurnStats.self, #"{"model":"qwen3-coder","inputTokens":4210,"outputTokens":318}"#)
        return TranscriptState(messages: [asked, reply])
    }

    static var refused: TranscriptState {
        TranscriptState(messages: [
            said("re-u", "Summarise the meeting."),
            answered("re-a", [.markdown("The meeting covered"), .failure(FailureState(reason: "402 Insufficient balance"))]),
        ])
    }

    static var composerChoices: LiveChoices {
        var choices = LiveChoices()
        choices.asks = false
        choices.reviewer = true
        choices.webSearch = true
        choices.knowledgeOffered = true
        choices.knowledge = [.init(id: "k1", name: "Contracts"), .init(id: "k2", name: "Lab notes")]
        choices.effortChosen = true
        choices.canTranscribe = true
        choices.canAudio = true
        choices.canImage = true
        return choices
    }
}
#endif
