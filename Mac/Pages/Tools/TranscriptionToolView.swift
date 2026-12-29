import CereaCore
import SwiftUI
import UniformTypeIdentifiers

/// A recording in, its transcript out.
struct TranscriptionToolView: View {
    let store: MacStore
    let context: PageContext
    let status: ToolStatus.Transcription

    private var model: ToolRunModel {
        store.resourceView.model(context, "tool.transcription") { ToolRunModel($0, tool: .transcription) }
    }

    private static let languages = ["en", "it", "fr", "de", "es", "pt", "nl", "pl", "ro", "sv", "da", "nb", "fi",
                                    "cs", "el", "hu", "tr", "ru", "uk", "ar", "he", "hi", "zh", "ja", "ko"]

    private static func name(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    private var types: [UTType] {
        let endings = ["mp3", "m4a", "wav", "ogg", "opus", "flac", "webm", "mp4", "mov", "m4v", "3gp", "mkv"]
        return [UTType.audio, .movie] + endings.compactMap { UTType(filenameExtension: $0) }
    }

    var body: some View {
        let model = model
        let mb = String(status.maxBytes / 1_048_576)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ToolIntro(text: L("Turn a recording into text. Choose an audio or video file, or record one, then copy or save the transcript."),
                          limits: status.available
                            ? L("Up to \(mb) MB per file: MP3, M4A, WAV, OGG/Opus, FLAC and WebM audio, and MP4, MOV, M4V, 3GP, WebM and MKV video.")
                            : "")
                if status.available {
                    runner(model)
                } else {
                    ToolUnavailable(
                        title: status.reachable ? L("Transcription is not set up") : L("Transcription cannot be reached"),
                        detail: status.reachable
                            ? L("No transcription model is available to you.")
                            : L("The transcription service could not be reached just now. Try again in a moment."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
    }

    private func runner(_ model: ToolRunModel) -> some View {
        ToolRunnerView(store: store, model: model, types: types, maxBytes: status.maxBytes,
                       dropWords: L("Drop a recording here"), submit: L("Transcribe"),
                       resultTitle: L("Transcript"), endings: ["txt"],
                       kept: L("Kept until you delete it. Each entry keeps your recording and its transcripts."),
                       defaultModel: status.defaultModelId, models: status.modelIds, records: true) {
            options(model)
        } notes: { result in
            if let language = result.language {
                let name = Self.name(language)
                Text(L("Language: \(name)"))
            }
            if let seconds = result.durationSeconds, seconds > 0 {
                let length = toolDuration(seconds)
                Text(L("Length: \(length)"))
            }
            if let used = result.model { Text(L("Model: \(used)")) }
        }
    }

    private func options(_ model: ToolRunModel) -> some View {
        @Bindable var model = model
        let names = Self.languages.map { (code: $0, label: Self.name($0)) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return VStack(alignment: .leading, spacing: 10) {
            ResourceFormField(title: L("Language"),
                              help: L("Choose the language when you know it: the transcript is more accurate.")) {
                Picker(L("Language"), selection: $model.language) {
                    Text(L("Detect automatically")).tag("")
                    ForEach(names, id: \.code) { Text(verbatim: $0.label).tag($0.code) }
                }
                .labelsHidden().fixedSize()
            }
            if status.modelIds.count > 1 {
                ResourceFormField(title: L("Model")) {
                    Picker(L("Model"), selection: $model.model) {
                        Text(L("Default (\(status.defaultModelId ?? ""))")).tag("")
                        ForEach(status.modelIds, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
        }
    }
}
