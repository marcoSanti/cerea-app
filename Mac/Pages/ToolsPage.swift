import CereaCore
import SwiftUI

/// Tools, as in the web interface: one page with each tool side by side.
struct ToolsPage: View {
    @Bindable var store: MacStore
    let context: PageContext
    let tool: ToolPage

    private var statuses: ToolStatusModel {
        store.resourceView.model(context, "tools") { ToolStatusModel($0) }
    }

    var body: some View {
        PageFrame(title: L("Tools"), width: Metrics.settingsPage, stacksActions: true) {
            picker
        } content: {
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch tool {
        case .schedules: SchedulesToolView(store: store, context: context)
        case .extraction: withStatus { ExtractionToolView(store: store, context: context, status: $0.extraction) }
        case .transcription:
            withStatus { TranscriptionToolView(store: store, context: context, status: $0.transcription) }
        case .speech: withStatus { SpeechToolView(store: store, context: context, status: $0.speech) }
        }
    }

    private func withStatus<Content: View>(@ViewBuilder _ content: @escaping (ToolStatus) -> Content) -> some View {
        let statuses = statuses
        return Group {
            if let status = statuses.status {
                content(status)
            } else {
                ListStates(phase: statuses.phase, empty: false, nothing: "",
                           retry: { Task { await statuses.load() } }) { EmptyView() }
            }
        }
        // Also when coming back: what an administrator changed is seen.
        .task(id: ObjectIdentifier(statuses)) { await statuses.load() }
    }

    private var picker: some View {
        Picker(L("Tool"), selection: Binding(get: { tool }, set: { store.page = .tools($0) })) {
            ForEach(ToolPage.allCases.filter { store.can(.tools($0)) }, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

extension ToolPage {
    /// The web interface's word for it.
    var title: String {
        switch self {
        case .schedules: L("Schedules")
        case .extraction: L("Extraction")
        case .transcription: L("Transcription")
        case .speech: L("Speech")
        }
    }

    @MainActor func available(_ context: PageContext) -> Bool {
        switch self {
        case .schedules: context.revision >= 2 && (context.has("schedules") || context.has("agentSchedules"))
        case .extraction, .transcription, .speech: context.revision >= 2
        }
    }
}
