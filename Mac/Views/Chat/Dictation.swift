import AppKit
import AVFoundation
import CereaCore
import SwiftUI

/// Speaking a message: recorded on this Mac, written down by the server. The microphone is asked
/// for when the user first presses the button, and the recording is deleted afterwards.
@MainActor
@Observable
final class Dictation {
    enum Phase: Equatable { case idle, asking, recording, writing }

    private(set) var phase = Phase.idle
    private(set) var seconds = 0
    /// The last levels, 0 to 1, for the wave.
    private(set) var levels: [Double] = []
    var problem: String?

    var busy: Bool { phase != .idle }

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var finish: (@MainActor (URL, String) async -> Void)?
    @ObservationIgnored private var writing: Task<Void, Never>?
    /// Which try this is: an answer to a try that was given up changes nothing.
    @ObservationIgnored private var round = 0
    /// Recordings that are being made or written down, which the sweep leaves alone.
    private static var inUse: Set<URL> = []

    /// Removes recordings left behind, as by a quit while one was made.
    static func sweep() {
        Recordings.sweep(FileManager.default.temporaryDirectory, keeping: inUse)
    }

    /// Longer than this is written down as it is.
    private static let limit = 15 * 60

    nonisolated init() {}

    func start(then finish: @escaping @MainActor (URL, String) async -> Void) {
        guard phase == .idle else { return }
        problem = nil
        self.finish = finish
        round += 1
        Self.sweep()
        let refused = L("Cerea may not use the microphone. Allow it in System Settings, under Privacy & Security.")
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: record()
        case .notDetermined:
            // The system's question, on the first press; nothing says "Listening" before the answer.
            phase = .asking
            let asked = round
            Task { @MainActor in
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                guard asked == round, phase == .asking else { return }
                if allowed { record() } else { phase = .idle; problem = refused }
            }
        default: problem = refused
        }
    }

    private func record() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let prepared = try? AVAudioRecorder(url: file, settings: settings)
        prepared?.isMeteringEnabled = true
        guard let made = prepared, made.record() else {
            try? FileManager.default.removeItem(at: file)
            phase = .idle
            problem = L("The recording could not be started. Check that a microphone is connected.")
            return
        }
        recorder = made
        Self.inUse.insert(file)
        seconds = 0
        levels = []
        phase = .recording
        ticking = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard phase == .recording, let recorder else { return }
        recorder.updateMeters()
        let power = Double(recorder.averagePower(forChannel: 0))
        levels = (levels + [max(0, min(1, (power + 50) / 50))]).suffix(40)
        seconds = Int(recorder.currentTime)
        if seconds >= Self.limit { done() }
    }

    func done() {
        guard phase == .recording, let recorder else { return }
        ticking?.cancel()
        let file = recorder.url
        self.recorder = nil
        phase = .writing
        let asked = round, finish = finish
        writing = Task { @MainActor in
            // A moment more: the last word is still on its way from the microphone when Done is pressed.
            try? await Task.sleep(for: .milliseconds(300))
            recorder.stop()
            if !Task.isCancelled { await finish?(file, "audio/mp4") }
            try? FileManager.default.removeItem(at: file)
            Self.inUse.remove(file)
            if asked == round { phase = .idle }
        }
    }

    /// Gives up while the microphone is, or is about to be, open. What is being written down goes on.
    func stopListening() {
        if phase == .recording || phase == .asking { cancel() }
    }

    func cancel() {
        round += 1
        ticking?.cancel()
        writing?.cancel()
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            Self.inUse.remove(recorder.url)
        }
        recorder = nil
        finish = nil
        phase = .idle
    }
}

/// The message box's row while speaking.
struct DictationBar: View {
    let dictation: Dictation

    var body: some View {
        DictationRow(levels: dictation.levels, seconds: dictation.seconds, writing: dictation.phase == .writing,
                     asking: dictation.phase == .asking, cancel: { dictation.cancel() }, done: { dictation.done() })
            .stopsDictation(dictation)
    }
}

extension View {
    /// Closes the microphone when what speaks into it goes: the view, or the window, which stays
    /// alive on the Mac when it is closed.
    @MainActor func stopsDictation(_ dictation: Dictation) -> some View {
        onDisappear { dictation.stopListening() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if (note.object as? NSWindow)?.identifier?.rawValue.hasPrefix(MacDelegate.mainWindow) == true {
                    dictation.stopListening()
                }
            }
    }
}

struct DictationRow: View {
    let levels: [Double]
    let seconds: Int
    var writing = false
    /// The system is asking whether the microphone may be used.
    var asking = false
    /// The same row records for the Tools, in other words.
    var listening = L("Listening")
    var finish = L("Stop Dictation")
    var working = L("Writing down what you said…")
    let cancel: () -> Void
    let done: () -> Void

    private var time: String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    var body: some View {
        HStack(spacing: 8) {
            if writing || asking {
                ProgressView().controlSize(.small)
                Text(verbatim: asking ? L("Waiting for permission to use the microphone…") : working)
                    .textFont(12).foregroundStyle(Color.inkMuted)
                Spacer(minLength: 8)
            } else {
                Circle().fill(Color.danger).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(verbatim: listening).textFont(12).foregroundStyle(Color.inkMuted)
                Text(verbatim: time).textFont(12).monospacedDigit().foregroundStyle(Color.inkFaint)
                // Over an empty space, which gives way: the newest bars keep the right edge, and a
                // narrow window shows fewer of them instead of growing wider than itself.
                Color.clear.frame(height: 22)
                    .overlay(alignment: .trailing) {
                        HStack(alignment: .center, spacing: 2) {
                            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                                Capsule().fill(Color.inkFaint).frame(width: 2, height: 3 + 17 * level)
                            }
                        }
                        .fixedSize()
                    }
                    .clipped()
                    .accessibilityHidden(true)
            }
            Button(L("Cancel"), action: cancel).buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                .fixedSize()
            if !writing && !asking {
                Button(finish, action: done).buttonStyle(AppButtonStyle(kind: .primary)).fixedSize()
            }
        }
        .frame(minHeight: 30)
    }
}
