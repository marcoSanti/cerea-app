#if os(macOS) || os(Linux)
import Foundation
import Observation

/// What the three tools can do now.
@MainActor
@Observable
public final class ToolStatusModel {
    public private(set) var status: ToolStatus?
    public private(set) var phase = ListPhase.loading
    @ObservationIgnored private let context: PageContext

    public init(_ context: PageContext) { self.context = context }

    public func load() async {
        if status == nil { phase = .loading }
        switch await context.attempt({ try await context.client.toolStatus() }) {
        case .success(let found): status = found; phase = .loaded
        case .failure(let problem): if status == nil { phase = .failed(problem) }
        case nil: break
        }
    }
}

/// Extraction and transcription: one file, sent with the tool's options, and the text that comes
/// back. A run is kept by the server in the tool's history; opening one there makes its stored file
/// the file worked on, so other options need no second upload.
@MainActor
@Observable
public final class ToolRunModel {
    public struct Source: Equatable, Sendable {
        public var name: String
        public var size: Int
        public var file: URL?
        public var runID: String?
        /// A file the app made itself (a recording): removed when it is let go.
        public var temporary = false
        public init(name: String, size: Int, file: URL? = nil, runID: String? = nil, temporary: Bool = false) {
            self.name = name; self.size = size; self.file = file; self.runID = runID; self.temporary = temporary
        }
    }

    public enum Stage: Equatable, Sendable {
        case idle
        /// The fraction of the file that is on the server.
        case uploading(Double)
        case working
    }

    public enum Problem: Equatable, Sendable {
        case tooLarge(Int)
        case unreadable
        case folder
        /// The stored result of a history entry can't be read; running it again makes a new one.
        case noStoredResult
        /// The server runs three at a time.
        case tooManyRuns
        case server(LiveProblem)
    }

    /// The longest text put on screen; copy and save take all of it.
    public static let shownCharacters = 200_000

    public let tool: ToolRunKind
    public private(set) var source: Source?
    public private(set) var stage = Stage.idle
    public private(set) var result: ToolResult?
    public private(set) var problem: Problem?
    /// An entry being read from the history.
    public private(set) var opening: String?
    public private(set) var deleteFailed: LiveProblem?

    // Extraction
    public var pages = ""
    public var reader = ""
    // Transcription
    public var language = ""
    public var model = ""

    public let history: ListModel<ToolRun>

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The upload of the file above, kept so that a failed run is sent again without it.
    @ObservationIgnored private var upload: String?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored var pacing = Pacing.real

    public init(_ context: PageContext, tool: ToolRunKind) {
        self.context = context
        self.tool = tool
        let client = context.client
        history = ListModel(context) { try await client.toolRuns(tool, cursor: $0) }
    }

    public var busy: Bool { stage != .idle }
    public var canRun: Bool { source != nil && !busy }
    /// Whether a page range means anything for the file worked on.
    public var isPDF: Bool {
        guard let source else { return true }
        return source.name.lowercased().hasSuffix(".pdf")
    }
    /// The text as it is put on screen.
    public var shownText: String { String((result?.text ?? "").prefix(Self.shownCharacters)) }
    public var textIsCut: Bool { (result?.text.utf8.count ?? 0) > Self.shownCharacters && shownText != result?.text }

    /// The name a saved copy takes: the file's, with another ending.
    public func saveName(_ ending: String) -> String {
        let name = result?.name ?? source?.name ?? ""
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "result" : base) + "." + ending
    }

    /// A file picked, dropped or recorded. Refused before anything is sent when it is too large.
    public func choose(_ file: URL, maxBytes: Int?, temporary: Bool = false) {
        guard !busy else { return }
        clear()
        let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { problem = .folder }
        else if let size = values?.fileSize {
            if let maxBytes, size > maxBytes { problem = .tooLarge(maxBytes) }
            else { source = Source(name: file.lastPathComponent, size: size, file: file, temporary: temporary); return }
        } else {
            problem = .unreadable
        }
        if temporary { try? FileManager.default.removeItem(at: file) }
    }

    /// Lets go of the file and the result. The history stays.
    public func clear() {
        cancel()
        drop()
        source = nil
        result = nil
        problem = nil
        opening = nil
        turn += 1
    }

    private func drop() {
        if let upload {
            let client = context.client
            Task { try? await client.cancelUpload(upload) }
        }
        upload = nil
        if let source, source.temporary, let file = source.file { try? FileManager.default.removeItem(at: file) }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        stage = .idle
    }

    /// Waits until the run is done.
    public func finished() async { await task?.value }

    public func run() {
        guard canRun, let source else { return }
        problem = nil
        result = nil
        turn += 1
        let turn = turn
        stage = source.runID == nil && upload == nil ? .uploading(0) : .working
        task = Task { [weak self] in await self?.send(source, turn) }
    }

    private func current(_ turn: Int) -> Bool { turn == self.turn && !Task.isCancelled }

    private func send(_ source: Source, _ turn: Int) async {
        let what: ToolSource
        if let runID = source.runID {
            what = .run(runID)
        } else if let upload {
            what = .upload(upload)
        } else if let file = source.file {
            guard let made = await sendFile(file, source.name, turn) else { return }
            upload = made
            what = .upload(made)
        } else {
            stage = .idle
            return
        }
        stage = .working
        let client = context.client
        let answer = await context.attempt { [tool, pages = isPDF ? pages : "", reader, language, model] in
            switch tool {
            case .extraction:
                return try await client.extract(what, pages: pages.trimmingCharacters(in: .whitespaces), reader: reader)
            case .transcription:
                return try await client.transcribeRecording(what, language: language, model: model)
            }
        }
        guard current(turn) else { return }
        stage = .idle
        task = nil
        switch answer {
        case .success(let found):
            result = found
            if let run = found.run {
                // The file now lives in its entry: that is what is worked on.
                if source.temporary, let file = source.file { try? FileManager.default.removeItem(at: file) }
                upload = nil
                self.source = Source(name: run.name, size: run.size, file: nil, runID: run.id)
                history.items = [run] + history.items.filter { $0.id != run.id }
            }
        case .failure(let failure):
            problem = failure == .rateLimited ? .tooManyRuns : .server(failure)
            // An upload the server let go of is sent anew next time.
            if failure == .gone { upload = nil }
        case nil: break
        }
    }

    private func sendFile(_ file: URL, _ name: String, _ turn: Int) async -> String? {
        let client = context.client, pacing = pacing
        let purpose = tool == .transcription ? "recording" : nil
        let progress: @Sendable (Int, Int) -> Void = { [weak self] sent, total in
            Task { @MainActor in
                guard let self, self.current(turn), case .uploading(let before) = self.stage, total > 0 else { return }
                self.stage = .uploading(max(before, Double(sent) / Double(total)))
            }
        }
        let answer = await context.attempt {
            var upload = try await client.upload(file: file, name: name, type: FileKind.mime(of: name),
                                                 pacing: pacing, purpose: purpose, progress: progress)
            var waits = 0
            while upload.state.known == .processing || upload.state.known == .uploading {
                guard waits < 600 else { throw APIError(status: 0, code: Open(.unavailable)) }
                try await pacing.sleep(min(0.2 * Double(waits + 1), 1))
                upload = try await client.upload(upload.id)
                waits += 1
            }
            return upload
        }
        guard current(turn) else {
            // Stopped while it arrived: it is not left on the server.
            if case .success(let upload)? = answer { Task { try? await client.cancelUpload(upload.id) } }
            return nil
        }
        switch answer {
        case .success(let upload) where upload.state.known == .ready:
            return upload.id
        case .success(let upload):
            problem = .server(upload.error.map { .server($0.detail) } ?? .other)
        case .failure(let failure):
            problem = .server(failure)
        case nil: break
        }
        stage = .idle
        task = nil
        return nil
    }

    /// Shows a kept run again and takes over its options.
    public func open(_ run: ToolRun, defaultModel: String? = nil, models: [String] = []) async {
        guard !busy else { return }
        clear()
        let turn = turn
        opening = run.id
        let client = context.client
        let answer = await context.attempt { try await client.toolRun(run.id) }
        guard turn == self.turn else { return }
        opening = nil
        switch answer {
        case .success(let detail):
            source = Source(name: detail.run.name, size: detail.run.size, file: nil, runID: detail.run.id)
            result = detail.result
            if detail.result == nil { problem = .noStoredResult }
            let key = detail.result?.key ?? detail.run.results.last?.key
            if let options = detail.run.results.first(where: { $0.key == key })?.options {
                switch tool {
                case .extraction:
                    pages = options.pages ?? ""
                    reader = options.model ?? ""
                case .transcription:
                    language = options.language ?? ""
                    let used = options.model ?? ""
                    model = models.contains(used) && used != defaultModel ? used : ""
                }
            }
        case .failure(let failure):
            problem = .server(failure)
            if failure == .gone { history.items.removeAll { $0.id == run.id } }
        case nil: break
        }
    }

    public func delete(_ run: ToolRun) async {
        deleteFailed = nil
        let client = context.client
        let answer = await context.attempt { try await client.deleteToolRun(run.id) }
        switch answer {
        case .success, .failure(.gone):
            history.items.removeAll { $0.id == run.id }
            if source?.runID == run.id {
                source = nil
                result = nil
                problem = nil
            }
        case .failure(let failure): deleteFailed = failure
        case nil: break
        }
    }

    #if DEBUG
    /// Filled by hand, for pictures.
    public func fill(source: Source?, stage: Stage = .idle, result: ToolResult? = nil, problem: Problem? = nil) {
        self.source = source
        self.stage = stage
        self.result = result
        self.problem = problem
    }
    #endif
}

/// Text read aloud. Nothing is kept by the server.
@MainActor
@Observable
public final class SpeechModel {
    public struct Audio: Equatable, Sendable {
        public var data: Data
        public var name: String
        /// What it was made with; the fields may have changed since.
        public var model: String
        public var voice: String
        public var speed: Double
        public init(data: Data, name: String, model: String, voice: String, speed: Double) {
            self.data = data; self.name = name; self.model = model; self.voice = voice; self.speed = speed
        }
    }
    public enum Format: String, CaseIterable, Sendable { case mp3, wav }

    public var text = ""
    public private(set) var model = ""
    /// Empty: the provider's own voice.
    public var voice = ""
    public var speed = "1"
    public var format = Format.mp3
    public private(set) var voices: [SpeechVoices.Voice] = []
    public private(set) var voicesLoading = false
    public private(set) var voicesFailed = false
    public private(set) var busy = false
    public private(set) var audio: Audio?
    public private(set) var problem: LiveProblem?

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var voicesRead = 0
    @ObservationIgnored private var turn = 0

    public init(_ context: PageContext) { self.context = context }

    public var speedValue: Double? {
        guard let value = Double(speed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value >= 0.25, value <= 4 else { return nil }
        return value
    }

    public var canRun: Bool {
        !busy && !model.isEmpty && speedValue != nil && !text.allSatisfy(\.isWhitespace)
    }

    /// The model first chosen, once the status is known.
    public func start(_ status: ToolStatus.Speech) async {
        guard model.isEmpty || !status.modelIds.contains(model) else { return }
        await choose(model: status.defaultModelId ?? status.modelIds.first ?? "")
    }

    /// Only the voices of the model chosen last count.
    public func choose(model new: String) async {
        model = new
        voicesRead += 1
        let read = voicesRead
        voices = []
        voice = ""
        voicesFailed = false
        guard !new.isEmpty else { voicesLoading = false; return }
        voicesLoading = true
        let client = context.client
        let answer = await context.attempt { try await client.voices(model: new) }
        guard read == voicesRead else { return }
        voicesLoading = false
        switch answer {
        case .success(let found):
            voices = found.voices
            voice = (found.voices.first { $0.id == found.defaultVoice } ?? found.voices.first)?.id ?? ""
        case .failure: voicesFailed = true
        case nil: break
        }
    }

    public func run(maxCharacters: Int?) {
        guard canRun, let speed = speedValue else { return }
        busy = true
        problem = nil
        audio = nil
        turn += 1
        let turn = turn
        let client = context.client
        let input = maxCharacters.map { String(text.prefix($0)) } ?? text
        let (model, voice, format) = (model, voice.trimmingCharacters(in: .whitespaces), format)
        task = Task { [weak self] in
            guard let self else { return }
            let answer = await context.attempt {
                try await client.speech(input, model: model, voice: voice, speed: speed, format: format.rawValue)
            }
            guard turn == self.turn, !Task.isCancelled else { return }
            busy = false
            task = nil
            switch answer {
            case .success(let data):
                audio = Audio(data: data, name: "speech." + format.rawValue, model: model, voice: voice, speed: speed)
            case .failure(let failure): problem = failure
            case nil: break
            }
        }
    }

    public func cancel() {
        turn += 1
        task?.cancel()
        task = nil
        busy = false
    }

    public func finished() async { await task?.value }

    #if DEBUG
    public func fill(audio: Audio?, busy: Bool = false, problem: LiveProblem? = nil) {
        self.audio = audio; self.busy = busy; self.problem = problem
    }
    #endif
}
#endif
