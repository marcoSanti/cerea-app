#if os(macOS) || os(Linux)
import Foundation
import Observation

/// Files being added to something: each is uploaded, then handed to what takes it. One at a time,
/// with progress; one that fails says why and can be tried again.
@MainActor
@Observable
public final class ResourceUploadQueue {
    public struct Item: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case waiting, uploading, adding
            case failed(LiveProblem)
            /// Larger than the most that is taken.
            case tooLarge
            case unreadable
        }
        public var id: UUID
        public var file: URL
        public var name: String
        public var size: Int
        public var sent = 0
        public var state = State.waiting

        public var fraction: Double { size > 0 ? min(1, Double(sent) / Double(size)) : 0 }
        public var failed: Bool {
            switch state {
            case .failed, .tooLarge, .unreadable: true
            case .waiting, .uploading, .adding: false
            }
        }
    }

    public private(set) var items: [Item] = []
    /// The most a file may be, in bytes. Nil: the server decides.
    public var limit: Int?
    @ObservationIgnored private let context: PageContext
    @ObservationIgnored private let take: @Sendable (_ upload: String, _ name: String) async throws -> Void
    @ObservationIgnored private var taken: @MainActor () async -> Void
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private let pacing: Pacing

    /// `take` adds an upload to its place; `added` runs after each one that was.
    public init(_ context: PageContext, pacing: Pacing = .real, take: @escaping @Sendable (String, String) async throws -> Void,
                added: @escaping @MainActor () async -> Void) {
        self.context = context; self.pacing = pacing; self.take = take; taken = added
    }

    public var active: Bool { items.contains { !$0.failed } }

    public func add(_ files: [URL]) {
        for file in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? nil
            var item = Item(id: UUID(), file: file, name: file.lastPathComponent, size: size ?? 0)
            if size == nil { item.state = .unreadable }
            else if let limit, item.size > limit { item.state = .tooLarge }
            items.append(item)
        }
        start()
    }

    public func retry(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .failed = items[i].state else { return }
        items[i].state = .waiting
        items[i].sent = 0
        start()
    }

    public func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let running = items[i].state == .uploading || items[i].state == .adding
        items.remove(at: i)
        if running {
            working?.cancel()
            working = nil
            start()
        }
    }

    public func stop() {
        working?.cancel()
        working = nil
        items.removeAll()
    }

    private func start() {
        guard working == nil, items.contains(where: { $0.state == .waiting }) else { return }
        working = Task { [weak self] in
            while !Task.isCancelled, let self, let item = items.first(where: { $0.state == .waiting }) {
                await send(item)
            }
            if !Task.isCancelled { self?.working = nil }
        }
    }

    private func change(_ id: UUID, _ edit: (inout Item) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { edit(&items[i]) }
    }

    private func send(_ item: Item) async {
        let id = item.id, file = item.file, name = item.name
        change(id) { $0.state = .uploading }
        let client = context.client, take = take, pacing = pacing
        let report: @Sendable (Int, Int) -> Void = { [weak self] sent, _ in
            Task { @MainActor in self?.change(id) { $0.sent = sent } }
        }
        let adding: @Sendable () async -> Void = { [weak self] in
            await MainActor.run { self?.change(id) { $0.state = .adding } }
        }
        let answer = await context.attempt {
            var upload = try await client.upload(file: file, name: name, type: FileKind.mime(of: name),
                                                 pacing: pacing, progress: report)
            await adding()
            // A document is read on the server before it can be used.
            var waits = 0
            while upload.state.known == .processing || upload.state.known == .uploading {
                guard waits < 600 else { throw APIError(status: 0, code: Open(.unavailable)) }
                try await pacing.sleep(min(0.2 * Double(waits + 1), 1))
                upload = try await client.upload(upload.id)
                waits += 1
            }
            if let failure = upload.error { throw APIError(status: 422, code: Open(.invalid_request), detail: failure.detail) }
            try await take(upload.id, name)
        }
        guard !Task.isCancelled, let answer else {
            // Signed out, or taken off the list.
            items.removeAll { $0.id == id }
            return
        }
        switch answer {
        case .success:
            items.removeAll { $0.id == id }
            await taken()
        case .failure(let problem):
            change(id) { $0.state = .failed(problem) }
        }
    }
}
#endif
