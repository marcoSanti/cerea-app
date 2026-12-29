#if DEBUG
import CereaCore
import Foundation

// Sample agent sessions, with the hard cases: every state a computer and a turn can be in, and one
// session large enough to show whether the screens stay quick.

enum SampleAgents {
    static let laptop = "c-laptop", server = "c-server", cloud = "c-cloud", old = "c-old"

    static let working = AgentRef(computer: laptop, agent: "s-working")
    static let approval = AgentRef(computer: laptop, agent: "s-approval")
    static let retrying = AgentRef(computer: laptop, agent: "s-retrying")
    static let failed = AgentRef(computer: laptop, agent: "s-failed")
    static let away = AgentRef(computer: server, agent: "s-away")
    static let sub = AgentRef(computer: laptop, agent: "s-sub")
    static let delegated = AgentRef(computer: laptop, agent: "s-delegated")
    static let stress = AgentRef(computer: laptop, agent: "s-stress")

    private static func ago(_ hours: Double) -> Date { Date().addingTimeInterval(-hours * 3600) }

    static var computers: [AgentComputer] {
        var failing = AgentComputer(id: server, name: "build-server", status: .offline,
                                    folders: [AgentFolder(id: "w-ci", name: "ci-scripts", path: "/srv/work/ci-scripts")])
        failing.failed = true
        failing.lastSeen = ago(49)
        return [
            AgentComputer(id: laptop, name: "Ada's laptop", status: .online, folders: [
                AgentFolder(id: "w-app", name: "shop-app", path: "/Users/ada/code/shop-app", branch: "main"),
                AgentFolder(id: "w-site", name: "website", path: "/Users/ada/code/website",
                            branch: "translate-the-help-pages-and-the-order-emails"),
            ]),
            failing,
            AgentComputer(id: cloud, name: "cloud-small", status: .unconfirmed, cloud: true),
            AgentComputer(id: old, name: "old-desktop", status: .expired),
        ]
    }

    /// A computer for connectors only, and a browser.
    static var others: [AgentComputer] {
        let tools = AgentComputer(id: "c-tools", name: "lab-workstation-with-a-very-long-host-name", status: .offline)
        var browser = AgentComputer(id: "c-browser", name: "Ada's browser", status: .online)
        browser.browser = true
        return [tools, browser]
    }

    static var rows: [AgentRow] {
        func row(_ ref: AgentRef, _ title: String, _ hours: Double, _ mark: AgentRow.Mark = .none,
                 folder: String = "w-app", chat: String? = nil) -> AgentRow {
            let computer = ref.computer == server ? "build-server" : "Ada's laptop"
            let name = folder == "w-app" ? "shop-app" : folder == "w-site" ? "website" : "ci-scripts"
            return AgentRow(id: ref, title: title, computer: computer, folder: name, folderID: folder,
                            updated: ago(hours), mark: mark, chatID: chat)
        }
        return [
            row(working, "Add a discount field to the checkout", 0.1, .working),
            row(approval, "Upgrade the payment library", 0.4, .needsYou),
            row(delegated, "Fix the flaky upload test", 0.6, .working, chat: "delegated"),
            row(retrying, "Translate the help pages", 2, .working, folder: "w-site"),
            row(failed, "Rename the order events everywhere they are sent and received, including the old clients", 26, .failed),
            row(away, "Nightly build takes twice as long", 50, folder: "w-ci"),
        ]
    }

    static var agents: AgentsViewState {
        var out = AgentsViewState()
        out.phase = .ready
        out.computers = computers
        out.others = others
        out.sessions = rows
        out.subagents = [
            AgentSubRow(id: sub, title: "Find where the total is computed", folderID: "w-app", parent: working),
            AgentSubRow(id: AgentRef(computer: laptop, agent: "s-sub2"), title: "Write tests for expired codes",
                        folderID: "w-app", parent: working, mark: .working),
            AgentSubRow(id: AgentRef(computer: laptop, agent: "s-sub3"), title: "Check the server's list",
                        folderID: "w-app", parent: working),
        ]
        out.chatMarks = ["delegated": .working]
        return out
    }

    static var waitingCard: ChatSessionState {
        ChatSessionState(state: .needsYou, asks: [.approval(ApprovalState(
            id: "s-delegated/a1", title: "Run a command", askedBy: "bash", notes: [], facts: [], risks: [],
            message: nil, asked: AskedCommand(
                command: "node <<'JS'\n" + (1...30).map { "console.log(\($0))\n" }.joined() + "JS",
                details: "{\n  \"acp\": {\n    \"workdir\": \"/Users/ada/code/shop-app\"\n  }\n}"),
            url: nil, picture: nil,
            actions: [ActionState(id: "0", label: "Allow Once", help: nil, role: .primary),
                      ActionState(id: "1", label: "Deny", help: nil, role: .deny)],
            expires: nil, status: .open))])
    }

    static let models = [
        ModelState(id: "large", name: "GPT-OSS 120B", efforts: ["low", "medium", "high"]),
        ModelState(id: "small", name: "Qwen 3 Coder 30B"),
    ]

    private static func user(_ id: String, _ text: String, _ hours: Double = 0.3) -> MessageState {
        MessageState(id: id, role: .user, blocks: [.markdown(text)], time: ago(hours))
    }

    private static func reply(_ id: String, _ blocks: [BlockState], streaming: Bool = false) -> MessageState {
        MessageState(id: id, role: .assistant, blocks: blocks, time: ago(0.2), model: "GPT-OSS 120B", streaming: streaming)
    }

    private static func tool(_ id: String, _ name: String, _ summary: String, _ state: RunState = .done,
                             result: String? = nil) -> BlockState {
        .tool(ToolCallState(id: id, name: name, state: state, summary: summary,
                            arguments: "{\n  \"path\": \"src/checkout.ts\"\n}", result: result))
    }

    static var plan: [AgentPlanItem] {
        [AgentPlanItem(text: "Read how the total is computed", state: .done),
         AgentPlanItem(text: "Add the field to the form", state: .running),
         AgentPlanItem(text: "Check the code with the server's list", state: .pending),
         AgentPlanItem(text: "Write tests for expired and unknown codes", state: .pending),
         AgentPlanItem(text: "Change the old coupon screen", state: .cancelled)]
    }

    private static func base(_ ref: AgentRef) -> SessionState {
        var out = SessionState(ref: ref)
        let row = rows.first { $0.id == ref }
        out.title = row?.title ?? ""
        out.computer = row?.computer ?? "Ada's laptop"
        out.workspaceID = "w-app"
        out.folder = row?.folder ?? "shop-app"
        out.chatID = row?.chatID
        out.permissions = .ask
        out.models = models
        out.modelID = "large"
        out.effort = "medium"
        out.contextUsed = 0.42
        out.transcript = TranscriptState(messages: [
            user("u1", "Add a discount code field to the checkout. The server already knows the codes."),
            reply("a1", [.markdown("I'll start with how the total is computed."),
                         tool("t1", "read", "src/checkout.ts", result: "export function total(cart: Cart) {\n  return cart.items.reduce((sum, item) => sum + item.price, 0);\n}")]),
        ])
        return out
    }

    static func session(_ ref: AgentRef) -> SessionState {
        var out = base(ref)
        switch ref {
        case working:
            out.turn = .running
            out.plan = plan
            out.queued = [AgentQueued(id: "q1", text: "Also show what was taken off, under the total."),
                          AgentQueued(id: "q2", text: "Use this wording.", files: 2)]
            out.transcript.messages.append(reply("a2", [
                .subAgent(SubAgentState(id: sub.agent, title: "Find every place that shows a total", state: .done,
                                        steps: [ToolCallState(id: "s1", name: "grep", state: .done, summary: "total(")],
                                        report: "Three places: the cart, the checkout and the receipt email.")),
                tool("t2", "edit", "src/checkout.ts"),
                .shown(PresentedFile(callID: "sh1", path: "docs/totals.md", kind: "markdown", title: "Where totals are shown",
                                     note: "The three places, with what each one rounds.", size: 1840, revision: "1")),
                tool("t3", "bash", "npm test", .running),
            ], streaming: true))
        case approval:
            out.turn = .waiting
            out.contextUsed = 0.91
            out.transcript.messages.append(reply("a2", [
                .approval(ApprovalState(id: "g1", title: "Run this command?", askedBy: "Ada's laptop",
                                        facts: [FactState(label: "Folder", value: "/Users/ada/code/shop-app")],
                                        risks: [RiskState("Changes files"), RiskState("Internet")],
                                        message: "Upgrade the payment library to its newest version",
                                        asked: AskedCommand(command: "npm install paylib@latest --save-exact"),
                                        actions: [ActionState(id: "deny", label: "Deny", role: .deny),
                                                  ActionState(id: "once", label: "Allow once", role: .primary),
                                                  ActionState(id: "always", label: "Always allow (this session)")])),
            ]))
        case retrying:
            out.turn = .retrying(attempt: 3, message: "The model is overloaded.")
            out.permissions = .auto
        case failed:
            out.turn = .failed("The provider refused the request: the context window is full.")
            out.permissions = .allow
            out.contextUsed = 1
        case away:
            out.link = .offline
            out.folder = "ci-scripts"
        case sub:
            out.parent = working
            out.title = "Find every place that shows a total"
            out.permissions = nil
            out.models = []
            out.contextUsed = nil
            out.transcript.messages = [
                user("su1", "Find every place that shows a total and list them."),
                reply("sa1", [tool("st1", "grep", "total(", result: "src/cart.ts:14\nsrc/checkout.ts:3\nsrc/email/receipt.ts:40"),
                              .markdown("Three places: the cart, the checkout and the receipt email.")]),
            ]
        case stress:
            out = stressSession()
        default:
            break
        }
        return out
    }

    // MARK: Changes

    private static func hunk(_ start: Int, _ text: String) -> AgentHunk {
        var old = start, new = start
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> AgentHunk.Line in
            let mark = raw.first ?? " "
            let rest = String(raw.dropFirst())
            switch mark {
            case "+": defer { new += 1 }; return AgentHunk.Line(kind: .added, old: nil, new: new, text: rest)
            case "-": defer { old += 1 }; return AgentHunk.Line(kind: .removed, old: old, new: nil, text: rest)
            default: defer { old += 1; new += 1 }; return AgentHunk.Line(kind: .same, old: old, new: new, text: rest)
            }
        }
        return AgentHunk(lines: lines)
    }

    /// Both sides of a change, as a computer sends them, from its hunks: the review cuts its own
    /// differences out of these. What lies between two hunks is blank lines.
    private static func sides(_ change: AgentFileChange) -> AgentFileChange {
        var old: [String] = [], new: [String] = []
        for hunk in change.hunks {
            let start = hunk.lines.first?.old ?? hunk.lines.first?.new ?? 1
            while old.count < start - 1 {
                old.append("")
                new.append("")
            }
            for line in hunk.lines {
                if line.kind != .added { old.append(line.text) }
                if line.kind != .removed { new.append(line.text) }
            }
        }
        var out = change
        out.oldText = old.map { $0 + "\n" }.joined()
        out.newText = new.map { $0 + "\n" }.joined()
        return out
    }

    static var changes: AgentChanges {
        var out = AgentChanges()
        out.phase = .ready
        out.files = [
            AgentFileChange(path: "src/checkout.ts", kind: .modified, added: 6, removed: 1, hunks: [
                hunk(1, " import { Cart } from \"./cart\";\n+import { discount } from \"./discount\";\n \n export function total(cart: Cart) {\n-  return cart.items.reduce((sum, item) => sum + item.price, 0);\n+  // Never below zero.\n+  const sum = cart.items.reduce((sum, item) => sum + item.price, 0);\n+  return Math.max(0, sum - discount(cart.code));\n }"),
                hunk(40, " function render(cart: Cart) {\n+  field(\"code\", { label: \"Discount code\", value: cart.code ?? \"\", maxLength: 24, placeholder: \"For example SUMMER-10, from the newsletter\" });\n   show(total(cart));\n+}"),
            ]),
            AgentFileChange(path: "src/discount.ts", kind: .added, added: 4, removed: 0, hunks: [
                hunk(1, "+const codes: Record<string, number> = { \"SUMMER-10\": 10 };\n+export function discount(code?: string) {\n+  return codes[code ?? \"\"] ?? 0;\n+}"),
            ]),
            AgentFileChange(path: "assets/screens/checkout-before-the-change.png", kind: .deleted, hidden: .binary),
            AgentFileChange(path: "data/all-orders.json", kind: .modified, hidden: .large, added: 9000, removed: 8000),
            AgentFileChange(path: ".env", kind: .modified, hidden: .protected),
        ]
        out.files = out.files.map { sides($0) }
        return out
    }

    /// A command from the repository, with a long line.
    static let command = AgentCommandConfirm(
        id: "command", name: "release", arguments: "2.4.0", fromProject: true, runsShell: true,
        shell: ["git log --oneline $(git describe --tags --abbrev=0)..HEAD",
                "npm version $1 && npm run build && npm run test -- --coverage --reporter=verbose "
                    + "&& ./scripts/publish.sh --channel stable --notify releases@example.org"],
        files: ["CHANGELOG.md", "scripts/publish.sh"])

    // MARK: A new session

    static var start: AgentStart {
        var out = AgentStart()
        out.computer = laptop
        out.folder = "w-app"
        out.engines = [AgentChoice(id: "opencode", name: "OpenCode"), AgentChoice(id: "other", name: "Goose")]
        out.engine = "opencode"
        out.models = models.map { AgentChoice(id: $0.id, name: $0.name) }
        out.model = "large"
        return out
    }

    // MARK: Stress

    /// 3,000 messages, tool calls with 200 KB of output.
    static func stressSession() -> SessionState {
        var out = base(stress)
        out.title = "A very long session"
        let line = "2026-12-24T10:00:00Z INFO worker 7 handled request 00000000 in 12 ms, status 200, cache miss\n"
        let output = String(repeating: line, count: 200_000 / line.utf8.count + 1)
        var messages: [MessageState] = []
        messages.reserveCapacity(3000)
        for i in 0..<1500 {
            messages.append(user("stress-u\(i)", "Step \(i): look at the log and say what changed."))
            var blocks: [BlockState] = [.markdown("Step \(i). The worker answers in the usual time.\n\n```ts\nconst step = \(i);\n```")]
            // Now and then a large output, the last one in sight at the end.
            if i % 100 == 99 { blocks.insert(tool("stress-t\(i)", "bash", "cat worker.log", result: output), at: 0) }
            messages.append(reply("stress-a\(i)", blocks))
        }
        out.transcript = TranscriptState(messages: messages)
        out.plan = plan
        return out
    }

    /// A diff of 256 KB over a few files.
    static var stressChanges: AgentChanges {
        var out = AgentChanges()
        out.phase = .ready
        out.truncated = true
        out.files = (1...4).map { n in
            var lines: [AgentHunk.Line] = []
            var bytes = 0, i = 1
            while bytes < 64_000 {
                let text = "export const value\(i) = { id: \(i), name: \"item \(i)\", price: \(i % 97), stock: true };"
                bytes += text.utf8.count + 1
                lines.append(AgentHunk.Line(kind: i % 3 == 0 ? .removed : i % 3 == 1 ? .added : .same,
                                            old: i % 3 == 1 ? nil : i, new: i % 3 == 0 ? nil : i, text: text))
                i += 1
            }
            let third = lines.count / 3
            return AgentFileChange(path: "src/generated/catalogue-\(n).ts", kind: .modified, added: third,
                                   removed: third, hunks: [AgentHunk(lines: lines)])
        }
        out.files = out.files.map { sides($0) }
        return out
    }
}
#endif
