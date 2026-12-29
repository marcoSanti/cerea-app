#if DEBUG
import CereaCore
import SwiftUI

/// The Tools and the schedules: pictures 190 to 209.
extension PictureRunner {
    private static func tool(_ page: ToolPage, unavailable: Bool = false, empty: Bool = false,
                             _ then: @escaping @MainActor (MacStore, PageContext) -> Void = { _, _ in }) -> (MacStore) -> Void {
        { store in
            guard let context = SampleTools.context(unavailable: unavailable, empty: empty) else { return }
            store.pages = context
            store.page = .tools(page)
            then(store, context)
        }
    }

    @MainActor private static func runner(_ store: MacStore, _ context: PageContext, _ tool: ToolRunKind) -> ToolRunModel {
        store.resourceView.model(context, "tool." + tool.rawValue) { ToolRunModel($0, tool: tool) }
    }

    /// The schedule form, filled: nothing is read.
    @MainActor private static func form(_ store: MacStore, _ context: PageContext, _ draft: ScheduleDraft) {
        let model = store.schedules(context)
        model.new(draft)
        model.editor?.fill(
            chatModels: [.init(id: "example/swift-large", name: "Swift Large")], mayAllow: true,
            access: SampleTools.decoded(ScheduleAccess.self, #"{"required":true,"granted":false,"active":false}"#),
            computers: [.init(id: "m1", name: "Workstation", online: true)],
            workspaces: [.init(id: "w1", name: "river-model")], modes: [.init(id: "plan", name: "Plan")],
            preview: SampleTools.decoded(SchedulePreview.self,
                                         #"{"next":["2026-05-05T06:30:00Z","2026-05-06T06:30:00Z","2026-05-07T06:30:00Z"]}"#))
    }

    private static var chatDraft: ScheduleDraft {
        var draft = ScheduleDraft(chat: "c1", title: "Planning the week")
        draft.name = "Morning briefing"
        draft.prompt = "Summarise what changed since yesterday."
        draft.repeats = .weekdays
        draft.timezone = "Europe/Rome"
        return draft
    }

    private static var agentDraft: ScheduleDraft {
        var draft = ScheduleDraft(kind: .agent)
        draft.computer = "m1"
        draft.workspace = "w1"
        draft.repeats = .weekly
        draft.timezone = "UTC"
        return draft
    }

    static let toolShots: [Shot] = [
        Shot(name: "190-extraction", prepare: tool(.extraction)),
        Shot(name: "191-extraction-result", prepare: tool(.extraction) { store, context in
            runner(store, context, .extraction).fill(
                source: .init(name: "River sediments, field report 2026.pdf", size: 2_483_000, runID: "r1"),
                result: SampleTools.document())
        }),
        Shot(name: "192-extraction-uploading", both: false, prepare: tool(.extraction) { store, context in
            runner(store, context, .extraction).fill(source: .init(name: "report.pdf", size: 2_483_000),
                                                     stage: .uploading(0.45))
        }),
        Shot(name: "192-extraction-failed", both: false, prepare: tool(.extraction, empty: true) { store, context in
            runner(store, context, .extraction).fill(source: .init(name: "report.pdf", size: 2_483_000),
                                                     problem: .tooManyRuns)
        }),
        Shot(name: "193-transcription", prepare: tool(.transcription)),
        Shot(name: "194-transcript", prepare: tool(.transcription) { store, context in
            runner(store, context, .transcription).fill(
                source: .init(name: "Weekly meeting.m4a", size: 6_400_000, runID: "t1"), result: SampleTools.transcript())
        }),
        Shot(name: "195-speech", prepare: tool(.speech) { store, context in
            let model = store.resourceView.model(context, "tool.speech") { SpeechModel($0) }
            model.text = "Welcome to the river sediments project."
            model.fill(audio: SpeechModel.Audio(data: SampleTools.sound, name: "speech.wav", model: "example/speak",
                                                voice: "anna", speed: 1))
        }),
        Shot(name: "196-tools-not-set-up", both: false, prepare: tool(.extraction, unavailable: true)),
        Shot(name: "197-schedules", prepare: tool(.schedules)),
        Shot(name: "198-schedules-empty", both: false, prepare: tool(.schedules, empty: true)),
        Shot(name: "199-schedule-history", prepare: tool(.schedules) { store, context in
            store.schedules(context).showHistory("s1")
        }),
        Shot(name: "200-schedule-form-chat", prepare: tool(.schedules) { store, context in
            form(store, context, chatDraft)
        }),
        Shot(name: "201-schedule-form-agent", prepare: tool(.schedules) { store, context in
            form(store, context, agentDraft)
        }),
        Shot(name: "202-schedules-sign-in", both: false, prepare: tool(.schedules) { store, context in
            store.schedules(context).fill([], needsSignIn: true)
        }),
    ]
}
#endif
