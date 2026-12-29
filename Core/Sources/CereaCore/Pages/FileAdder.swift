#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Files on their way into a list of the server: each is uploaded, read by the server and then added
/// by the call given. One at a time, each with its own outcome.
@MainActor
@Observable
public final class FileAdder {
    public enum Failure: Equatable, Sendable {
        case folder
        case tooLarge(Int)
        case unreadable
        case tooMany(Int)
        case server(LiveProblem)
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id: Int
        public let name: String
        public var sent = 0
        public var size = 0
        public var failure: Failure?
        public init(id: Int, name: String, size: Int = 0, sent: Int = 0, failure: Failure? = nil) {
            self.id = id; self.name = name; self.size = size; self.sent = sent; self.failure = failure
        }
    }

    /// Those waiting, being sent, and refused. One that was added leaves.
    public private(set) var items: [Item] = []
    public var working: Bool { task != nil }

    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let add: @MainActor (_ uploadID: String) async -> LiveProblem?
    @ObservationIgnored private var queue: [(id: Int, file: URL)] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var pacing = Pacing.real

    /// `add` puts the upload where it belongs and says why it could not.
    public init(_ context: PageContext, add: @escaping @MainActor (_ uploadID: String) async -> LiveProblem?) {
        self.context = context
        self.add = add
    }

    /// `room` is how many more the list takes, `maxBytes` the largest file; nil when not said.
    public func take(_ files: [URL], maxBytes: Int?, room: Int?) {
        // What was refused before is read.
        items.removeAll { $0.failure != nil }
        var left = room.map { $0 - items.count }
        for file in files {
            next += 1
            var item = Item(id: next, name: file.lastPathComponent)
            let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                item.failure = .folder
            } else if let size = values?.fileSize {
                item.size = size
                if let maxBytes, size > maxBytes { item.failure = .tooLarge(maxBytes) }
                else if let room, let now = left, now <= 0 { item.failure = .tooMany(room) }
            } else {
                item.failure = .unreadable
            }
            if item.failure == nil {
                left = left.map { $0 - 1 }
                queue.append((item.id, file))
            }
            items.append(item)
        }
        run()
    }

    public func dismiss(_ id: Int) {
        items.removeAll { $0.id == id && $0.failure != nil }
    }

    /// Stops what is waiting and being sent.
    public func cancel() {
        task?.cancel()
        task = nil
        queue = []
        items.removeAll { $0.failure == nil }
    }

    /// Waits until all are done.
    public func finished() async { await task?.value }

    private func run() {
        guard task == nil, !queue.isEmpty else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let (id, file) = self.queue.removeFirst()
                await self.send(id, file)
            }
            if !Task.isCancelled { self?.task = nil }
        }
    }

    private func change(_ id: Int, _ edit: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[index])
    }

    private func send(_ id: Int, _ file: URL) async {
        let client = context.client
        let pacing = pacing
        let name = file.lastPathComponent
        let progress: @Sendable (Int, Int) -> Void = { [weak self] sent, _ in
            Task { @MainActor in self?.change(id) { $0.sent = max($0.sent, sent) } }
        }
        let answer = await context.attempt {
            var upload = try await client.upload(file: file, name: name, type: FileKind.mime(of: name),
                                                 pacing: pacing, progress: progress)
            // A document is read on the server before it can be added.
            var waits = 0
            while upload.state.known == .processing || upload.state.known == .uploading {
                guard waits < 600 else { throw APIError(status: 0, code: Open(.unavailable)) }
                try await pacing.sleep(min(0.2 * Double(waits + 1), 1))
                upload = try await client.upload(upload.id)
                waits += 1
            }
            return upload
        }
        guard !Task.isCancelled else { return }
        switch answer {
        case .success(let upload):
            guard upload.state.known == .ready else {
                return change(id) { $0.failure = .server(upload.error.map { .server($0.detail) } ?? .other) }
            }
            if let problem = await add(upload.id) { change(id) { $0.failure = .server(problem) } }
            else { items.removeAll { $0.id == id } }
        case .failure(let problem): change(id) { $0.failure = .server(problem) }
        case nil: break
        }
    }

    #if DEBUG
    public func fill(_ items: [Item]) { self.items = items }
    #endif
}
#endif
