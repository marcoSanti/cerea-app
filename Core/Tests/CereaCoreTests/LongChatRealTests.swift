#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// What opening a long chat costs, against a real Cerea: only through `scripts/real-server/run.mjs`
/// with the filter `LongChatReal`, best built with `-c release`. It prints; it asserts no time.
/// `CEREA_LONG_DUMP` names a folder to keep the first page in.
final class LongChatRealTests: XCTestCase {
    private struct Seed: Decodable { var heavy: String }

    func testWhatOpeningALongChatCosts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["CEREA_API_SERVER"].flatMap(URL.init(string:)),
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("run through scripts/real-server/run.mjs")
        }
        var ask = URLRequest(url: control.appendingPathComponent("realData"))
        ask.httpMethod = "POST"
        ask.timeoutInterval = 300
        let seed = try JSONDecoder().decode(Seed.self, from: try await URLSession.shared.data(for: ask).0)
        let dir = NSTemporaryDirectory() + "cerea-long-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let session = try SignInSession.shared(server: address, store: TokenStore(directory: dir))
        let listener = try LoopbackReturn()
        defer { listener.cancel() }
        let attempt = try await session.start(appName: "Cerea core test", deviceName: "Test computer",
                                              redirectURI: listener.redirectURI)
        listener.expect(state: attempt.state)
        let browser = Process()
        browser.executableURL = URL(fileURLWithPath: environment["CEREA_SIGNIN_BROWSER"] ?? "")
        browser.arguments = [attempt.url.absoluteString, "allow"]
        try browser.run()
        try await session.finish(attempt, try await listener.result())
        browser.waitUntilExit()
        let client = CereaClient(session: session)

        _ = try await client.conversation(seed.heavy)
        for limit in [100, 40, 20, 16, 12] {
            var times: [Double] = []
            var data = Data()
            for _ in 0..<7 {
                let call = CereaClient.Call(path: ["conversations", seed.heavy, "messages"], query: [("limit", String(limit))])
                let start = Date()
                data = try await client.perform(call).0
                times.append(Date().timeIntervalSince(start) * 1000)
            }
            times.sort()
            let decode = try median { _ = try decodeJSON(Page<Message>.self, from: data) }
            let page = try decodeJSON(Page<Message>.self, from: data)
            print(String(format: "LONG limit %3d: %2d messages, %7d bytes, request %6.1f ms, decode %6.2f ms",
                         limit, page.items.count, data.count, times[3], decode))
            if let folder = environment["CEREA_LONG_DUMP"] {
                try data.write(to: URL(fileURLWithPath: "\(folder)/page\(limit).json"))
            }
            try shown(page.items, limit: limit)
        }
    }

    /// The work done with a page before it is on screen, apart from drawing.
    private func shown(_ messages: [Message], limit: Int) throws {
        var tree = MessageTree()
        let folding = try median { tree = MessageTree(messages) }
        let path = tree.defaultLeaf().map { tree.path(to: $0).messages } ?? []
        var items = ChatItems()
        let artifacts = try median {
            var fold = ChatItems()
            for message in path { fold.apply(message) }
            items = fold
        }
        var builder = TranscriptBuilder()
        var built: [LiveMessage] = []
        let cold = try median { built = builder.build(tree: tree, path: path).messages }
        builder.cache = TranscriptCache()
        _ = builder.build(tree: tree, path: path)
        let warm = try median { _ = builder.build(tree: tree, path: path) }
        let texts = built.flatMap(\.blocks).compactMap { if case .markdown(let text) = $0 { text } else { nil } }
        let markdown = try median { for text in texts { _ = MarkdownGroup.group(MarkdownBlock.parse(text)) } }
        let others = try median { _ = ChatItems.identifiers(in: tree.all, outside: Set(path.map(\.id))) }
        let copy = built
        let compare = try median { XCTAssertTrue(copy == builder.build(tree: tree, path: path).messages) }
        var start = TranscriptWindow.start(before: built.count, weight: TranscriptWindow.opening) { i in
            built[i].blocks.reduce(0) { sum, block in
                if case .markdown(let text) = block { return sum + text.utf8.count }
                return sum + 200
            }
        }
        start = max(0, start)
        for (name, shown) in [("all", ArraySlice(built)), ("laid out", built[start...])] {
            let texts = shown.flatMap(\.blocks).compactMap { if case .markdown(let text) = $0 { text } else { nil } }
            var cells = 0, code: [(String, String)] = []
            let parse = try median {
                cells = 0
                code = []
                for text in texts {
                    for block in MarkdownBlock.parse(text) {
                        if case .table(let rows) = block { cells += rows.reduce(0) { $0 + $1.count } }
                        else if case .code(let language, let source) = block { code.append((language, source)) }
                        else { cells += 1 }
                    }
                }
            }
            let colour = try median { for (language, source) in code { _ = SyntaxColors.spans(source, language: language) } }
            print("LONG limit \(limit): \(name): \(shown.count) messages, \(texts.reduce(0) { $0 + $1.utf8.count }) bytes of markdown, "
                  + "\(cells) pieces of inline text, parse \(parse) ms, \(code.count) code blocks coloured in \(colour) ms")
        }
        print(String(format: "LONG limit %3d: tree %.2f ms, artifacts %d in %.1f ms, shown cold %.1f ms, "
                     + "again %.2f ms, with compare %.2f ms, markdown %d texts %d bytes %.1f ms, elsewhere %.2f ms",
                     limit, folding, items.artifacts.artifacts.count, artifacts, cold, warm, compare, texts.count,
                     texts.reduce(0) { $0 + $1.utf8.count }, markdown, others))
    }

    private func median(_ work: () throws -> Void) rethrows -> Double {
        var times: [Double] = []
        for _ in 0..<7 {
            let start = Date()
            try work()
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        return times.sorted()[3]
    }
}
#endif
