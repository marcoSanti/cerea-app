#if DEBUG
import CereaCore
import SwiftUI

/// The later parts of the chat.
extension PictureRunner {
    private static func reply(_ blocks: [BlockState]) -> (MacStore) -> Void {
        { store in
            store.select("markdown")
            store.transcript = TranscriptState(messages: [
                MessageState(id: "u", role: .user, blocks: [.markdown("Show me.")]),
                MessageState(id: "a", role: .assistant, blocks: blocks),
            ], chat: "markdown")
        }
    }

    static let chatPartShots: [Shot] = [
        Shot(name: "260-find", settle: 1.6, prepare: { store in
            store.select("markdown")
            store.find.open()
            store.find.text = "the"
        }),
        Shot(name: "261-find-nothing", both: false, settle: 1.4, prepare: { store in
            store.select("markdown")
            store.find.open()
            store.find.text = "zebra crossing"
        }),
        Shot(name: "262-project-and-instructions", prepare: { store in
            store.select("markdown")
            if let i = store.sidebar.chats.firstIndex(where: { $0.id == "markdown" }),
               let project = store.sidebar.projects.first {
                store.sidebar.chats[i].projectID = project.id
            }
            store.transcript.instructions = "You are a careful assistant. Answer in plain words."
        }),
        Shot(name: "263-instructions", both: false, settle: 1.4, sheet: true, prepare: { store in
            store.select("markdown")
            store.transcript.instructions = "You are a careful assistant. Answer in plain words."
            store.instructionsShown = true
        }),
        Shot(name: "264-in-this-chat-closed-panel", both: false, prepare: { store in
            store.select("markdown")
            store.present(.list)
        }),
        Shot(name: "370-in-this-chat-work", prepare: { store in
            store.select("markdown")
            store.agents = SampleAgents.agents
            func session(_ ref: AgentRef, _ title: String, _ computer: String, _ folder: String) -> ChatStartedSession {
                ChatStartedSession(ref: ref, title: title, computer: computer, folder: folder)
            }
            store.sampleChatWork = Samples.chatWork
            store.transcript.sessions = [
                session(SampleAgents.approval, "Upgrade the payment library", "Ada's laptop", "shop-app"),
                session(SampleAgents.working, "Add a discount field to the checkout", "Ada's laptop", "shop-app"),
                session(SampleAgents.away, "Nightly build takes twice as long", "build-server", "ci-scripts"),
            ]
            store.transcript.work = LiveChatWork(working: 1)
            store.agents.chatSessions = [
                SampleAgents.approval: ChatSessionState(state: .needsYou),
                SampleAgents.working: ChatSessionState(state: .working),
                SampleAgents.away: ChatSessionState(state: .offline, finished: true),
            ]
            store.present(.list)
        }),
        Shot(name: "265-code-file-and-diagram", settle: 1.6, prepare: reply([.markdown("""
        ```markdown title=report.md
        # Weekly report

        All three deliveries arrived.
        ```

        ```html
        <!doctype html>
        <h1>Hello</h1>
        ```

        ```mermaid
        graph LR; Order-->Pack; Pack-->Ship
        ```
        """)])),
        Shot(name: "266-made-picture", settle: 1.6, prepare: reply([.images([
            ImageState(id: "made", name: "lighthouse.png", data: Samples.picture(.systemTeal, .systemIndigo),
                       available: true, prompt: "A lighthouse at dusk",
                       revisedPrompt: "A white lighthouse on a rocky coast at dusk, warm light, calm sea"),
        ])])),
        Shot(name: "267-questions-and-form", settle: 1.6, prepare: { store in
            store.select("markdown")
            var forms = Samples.forms
            forms.chat = "markdown"
            store.transcript = forms
        }),
        Shot(name: "268-notes-and-removed-model", settle: 1.6, prepare: { store in
            reply([.note(.reviewing),
                   .note(.retrying(attempt: 2, reason: "The provider is overloaded", next: Date().addingTimeInterval(40)))])(store)
            store.transcript.messages[0].origin = "schedule"
            store.composer.modelGone = true
        }),
        Shot(name: "310-waiting", settle: 1.6, prepare: { store in
            reply([.markdown("Working through the figures")])(store)
            store.composer.streaming = true
            store.composer.canQueue = true
            store.composer.waiting = [
                LiveWaiting(id: "q1", text: "Also compare it with last year, and say where the two differ most in a short table."),
                LiveWaiting(id: "q2", text: "", files: 2),
            ]
            store.drafts[store.selection] = "One more thing"
        }),
        Shot(name: "311-waiting-unsent", settle: 1.6, prepare: { store in
            reply([.markdown("Working through the figures")])(store)
            store.composer.streaming = true
            store.composer.canQueue = true
            store.composer.waiting = [
                LiveWaiting(id: "q1", text: "Use euros throughout", busy: true),
                LiveWaiting(id: "q2", text: "And round to thousands", unconfirmed: true),
            ]
        }),
        Shot(name: "312-tool-page", settle: 3, prepare: { store in
            if let app = McpAppSession.sampleApp(asks: false) {
                reply([.markdown("The forecast:"), .app(app)])(store)
            }
        }),
        Shot(name: "313-tool-page-asks", settle: 3, prepare: { store in
            if let app = McpAppSession.sampleApp(asks: true) {
                reply([.app(app)])(store)
            }
        }),
        Shot(name: "269-needs-you", settle: 1.6, sheet: true, prepare: { store in
            store.select("markdown")
            var ask = LiveAsk(id: "w1", title: "Delete the old report?")
            ask.facts = [["File", "report-2025.md"]]
            ask.actions = [LiveAction(id: "0", label: "Deny", role: .deny),
                           LiveAction(id: "1", label: "Allow Once", role: .primary)]
            var other = ask
            other.id = "w2"
            other.title = "Run the test suite?"
            other.facts = [["Command", "swift test"]]
            store.sampleWaiting = [
                WaitingItem(id: "w1", place: .chat("markdown"), title: "Tidy up the shared folder", computer: nil, card: ask),
                WaitingItem(id: "w2", place: .session(AgentRef(computer: "d", agent: "s")), title: "Upgrade the payment library",
                            computer: "build-box", card: other),
            ]
            store.waitingShown = true
        }),
    ]
}
#endif
