import AVFoundation
import CereaCore
import SwiftUI

/// Text in, an audio file out.
struct SpeechToolView: View {
    let store: MacStore
    let context: PageContext
    let status: ToolStatus.Speech

    private var model: SpeechModel {
        store.resourceView.model(context, "tool.speech") { SpeechModel($0) }
    }

    var body: some View {
        let model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let limit = status.maxChars.formatted()
                ToolIntro(text: L("Turn text into speech. Choose a voice and speaking speed, then play or save the audio."),
                          limits: status.available ? L("Up to \(limit) characters per request.") : "")
                if status.available {
                    form(model)
                } else {
                    ToolUnavailable(
                        title: L("Text to speech is not set up"),
                        detail: status.reachable
                            ? L("No speech model is set up for you.")
                            : L("The speech service could not be reached just now. Try again in a moment."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .task(id: ObjectIdentifier(model)) { if status.available { await model.start(status) } }
    }

    private func form(_ model: SpeechModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            ResourceFormField(title: L("Text to speak")) {
                ResourceTextArea(label: L("Text to speak"), text: $model.text, height: 130)
            }
            if model.text.count > status.maxChars {
                let typed = model.text.count.formatted()
                Label(L("The text has \(typed) characters: only the first part is read."), systemImage: "exclamationmark.triangle")
                    .textFont(12).foregroundStyle(Color.danger)
            }
            fields(model)
            if model.speedValue == nil {
                Label(L("Speaking speed must be between 0.25 and 4."), systemImage: "exclamationmark.triangle")
                    .textFont(12).foregroundStyle(Color.danger)
            }
            HStack(spacing: 8) {
                Button(L("Create Audio")) { model.run(maxCharacters: status.maxChars) }
                    .buttonStyle(AppButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canRun)
                if model.busy {
                    ProgressView().controlSize(.small)
                    Text(L("Creating audio…")).textFont(12).foregroundStyle(Color.inkMuted)
                    Button(L("Cancel")) { model.cancel() }.buttonStyle(AppButtonStyle())
                }
            }
            ProblemLine(problem: model.problem)
            if let audio = model.audio { result(audio) }
        }
    }

    private func fields(_ model: SpeechModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            if status.modelIds.count > 1 {
                ResourceFormField(title: L("Speech model")) {
                    Picker(L("Speech model"), selection: Binding(
                        get: { model.model }, set: { new in Task { await model.choose(model: new) } })) {
                        ForEach(status.modelIds, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            ResourceFormField(title: L("Voice"), help: voiceHelp(model)) {
                if model.voices.isEmpty {
                    TextField(L("Default voice"), text: $model.voice).textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260).accessibilityLabel(L("Voice"))
                } else {
                    Picker(L("Voice"), selection: $model.voice) {
                        ForEach(model.voices) { Text(verbatim: $0.label).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            ResourceFormField(title: L("Speaking speed"), help: L("1 is normal speed. Choose between 0.25 and 4.")) {
                TextField("1", text: $model.speed).textFieldStyle(.roundedBorder).frame(width: 80)
                    .accessibilityLabel(L("Speaking speed"))
            }
            ResourceFormField(title: L("Audio format")) {
                Picker(L("Audio format"), selection: $model.format) {
                    Text(verbatim: "MP3").tag(SpeechModel.Format.mp3)
                    Text(verbatim: "WAV").tag(SpeechModel.Format.wav)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        .disabled(model.busy)
    }

    private func voiceHelp(_ model: SpeechModel) -> String? {
        if model.voicesLoading { return L("Loading voices…") }
        if model.voicesFailed { return L("The voice list could not be loaded. Enter a voice ID, or leave empty for the default voice.") }
        return model.voices.isEmpty ? L("Leave empty for the default voice") : nil
    }

    private func result(_ audio: SpeechModel.Audio) -> some View {
        let used = audio.model, speed = audio.speed.formatted(), voice = audio.voice
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("Your audio")).textFont(13, .semibold).accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                AudioBar(data: audio.data)
                Button(L("Save Audio…")) { store.actions.saveData(audio.name, audio.data) }.buttonStyle(AppButtonStyle())
            }
            Text(verbatim: voice.isEmpty ? L("Model: \(used) · Default voice · Speed: \(speed)")
                    : L("Model: \(used) · Voice: \(voice) · Speed: \(speed)"))
                .textFont(11).foregroundStyle(Color.inkMuted)
        }
    }
}

/// Plays audio held in memory: play and pause, where it is, and how long it lasts.
struct AudioBar: View {
    let data: Data
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var at = 0.0

    var body: some View {
        HStack(spacing: 8) {
            Button { toggle() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
            }
            .buttonStyle(AppButtonStyle())
            .accessibilityLabel(playing ? L("Pause") : L("Play"))
            .disabled(player == nil)
            Slider(value: Binding(get: { at }, set: { seek($0) }), in: 0...max(player?.duration ?? 0, 0.1))
                .frame(minWidth: 140)
                .accessibilityLabel(L("Audio of your text"))
            Text(verbatim: toolDuration(at) + " / " + toolDuration(player?.duration ?? 0))
                .textFont(11).monospacedDigit().foregroundStyle(Color.inkMuted)
        }
        .padding(8)
        .card(radius: Radius.md)
        .task(id: data) {
            player?.stop()
            player = nil
            playing = false
            at = 0
            let made = await Self.prepare(data)
            // Newer audio has come meanwhile: this player is not for it.
            guard !Task.isCancelled else { return }
            player = made?.player
        }
        .task(id: playing) {
            while playing && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let player else { return }
                at = player.currentTime
                if !player.isPlaying { playing = false; at = 0 }
            }
        }
        .onDisappear { player?.stop() }
    }

    private struct Prepared: @unchecked Sendable {
        let player: AVAudioPlayer
    }

    /// Made away from the main thread: the first start of the sound system can take very long.
    private nonisolated static func prepare(_ data: Data) async -> Prepared? {
        await withCheckedContinuation { (waiting: CheckedContinuation<Prepared?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let player = try? AVAudioPlayer(data: data)
                player?.prepareToPlay()
                waiting.resume(returning: player.map { Prepared(player: $0) })
            }
        }
    }

    private func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause(); playing = false } else { playing = player.play() }
    }

    private func seek(_ value: Double) {
        at = value
        player?.currentTime = value
    }
}
