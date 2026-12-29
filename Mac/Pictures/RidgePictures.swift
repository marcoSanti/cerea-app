#if DEBUG
import CereaCore
import SwiftUI

/// The working ridge: pictures 230 to 235. Each holds it at one time, so it is the same each run.
extension PictureRunner {
    private static func working(_ blocks: [BlockState], at seconds: Double = 1.1, still: Bool = false) -> (MacStore) -> Void {
        { store in
            store.select("markdown")
            store.transcript = TranscriptState(messages: [
                MessageState(id: "w-u", role: .user, blocks: [.markdown("Draft the launch announcement.")]),
                MessageState(id: "w-a", role: .assistant, blocks: blocks, streaming: true),
            ], chat: "markdown")
            store.composer.streaming = true
            store.sampleRidge = seconds
            store.sampleStill = still
        }
    }

    static let ridgeShots: [Shot] = [
        // Half drawn, after words that have stopped coming.
        Shot(name: "230-ridge", both: false, prepare: working([.markdown("I'll write the announcement now.")], at: 0.5)),
        // Nothing has arrived yet.
        Shot(name: "231-ridge-waiting", prepare: working([])),
        Shot(name: "232-ridge-reduced-motion", both: false,
             prepare: working([.markdown("I'll write the announcement now.")], at: 0.5, still: true)),
        // A session: after a step that has finished.
        Shot(name: "233-ridge-session", prepare: session(SampleAgents.working) { store in
            guard let last = store.agentSession?.transcript.messages.indices.last else { return }
            store.agentSession?.transcript.messages[last].blocks = [
                .tool(ToolCallState(id: "r1", name: "bash", state: .done, summary: "npm test")),
            ]
            store.sampleRidge = 1.1
        }),
        // Waiting for the user: no ridge.
        Shot(name: "234-ridge-approval-none", both: false, prepare: working([
            .approval(ApprovalState(id: "r-ask", title: "Run this command?", actions: [])),
        ])),
    ]
}
#endif
