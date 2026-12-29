#if DEBUG
import CereaCore
import Foundation

/// A server's answers for the pictures of the screens about code.
enum SampleCode {
    static let folder = "w-app"

    @MainActor static func context() -> PageContext? {
        PageContext.sample(features: SamplePages.features) { method, path, query in
            if method == "POST" && path == "terminals/ticket" { return (200, #"{"ticket":"sample"}"#) }
            guard method == "GET" else { return (204, "") }
            if path == "workspaces/files" && query["path"] == "src" { return (200, source) }
            if let body = answers[path] { return (200, body) }
            return (404, #"{"code":"not_found","detail":""}"#)
        }
    }

    private static func json(_ value: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self)
    }

    private static func entry(_ path: String, _ type: String = "file", ignored: Bool = false) -> [String: Any] {
        ["name": String(path.split(separator: "/").last ?? ""), "path": path, "type": type, "ignored": ignored]
    }

    static let before = "export function total(cart: Cart) {\n  return cart.items.reduce((sum, item) => sum + item.price, 0);\n}\n"
    static let after = """
    export function total(cart: Cart, code?: DiscountCode) {
      const sum = cart.items.reduce((sum, item) => sum + item.price, 0);
      // A code never takes the total below zero.
      return Math.max(sum - (code?.amount ?? 0), 0);
    }

    """

    private static let source = json(["path": "src", "entries": [
        entry("src/checkout.ts"), entry("src/cart.ts"),
        entry("src/a-module-with-a-name-that-is-long-enough-to-be-cut-in-the-middle.ts"),
    ]])

    private static let answers: [String: String] = [
        "workspaces/files": json(["path": "", "entries": [
            entry("src", "directory"), entry("test", "directory"), entry("node_modules", "directory", ignored: true),
            entry(".env"), entry("package.json"), entry("README.md"),
        ]]),
        "workspaces/files/status": json(["isGitRepo": true, "entries": [["path": "src/checkout.ts", "x": ".", "y": "M"]]]),
        "workspaces/files/content": json(["path": "src/checkout.ts", "revision": "r1", "kind": "text", "eof": true,
                                          "size": after.utf8.count, "length": after.utf8.count, "content": after]),
        "workspaces/files/search": json(["matches": [
            ["path": "src/checkout.ts", "line": 1, "text": "export function total(cart: Cart, code?: DiscountCode) {"],
            ["path": "src/cart.ts", "line": 12, "text": "// total() is computed in checkout.ts"],
        ]]),
        "workspaces/git": json(["branch": "discount-codes", "changes": [
            ["path": "src/checkout.ts", "unstaged": "modified"], ["path": "test/checkout.test.ts", "staged": "added"],
            ["path": "docs/codes.md", "origPath": "docs/coupons.md", "staged": "renamed"],
        ]]),
        "workspaces/git/branches": json(["current": "discount-codes", "branches": [
            ["name": "discount-codes", "current": true], ["name": "main"],
        ]]),
        "workspaces/git/diff": json(["path": "src/checkout.ts", "before": before, "after": after]),
        "workspaces/folders": json(["items": [
            ["path": "/Users/ada/code/shop-app", "name": "shop-app", "isGitRepo": true],
            ["path": "/Users/ada/code/website", "name": "website", "isGitRepo": true],
        ]]),
        "agents/profiles": json(["defaultProfile": "careful", "profiles": [
            ["name": "fast", "modelId": "example/swift-mini"], ["name": "careful", "modelId": "example/careful"],
        ]]),
        "agents/engines": json(["items": [["id": "opencode"]]]),
        "agents/engines/models": json(["items": [["id": "example/swift-mini", "label": "Swift Mini", "efforts": []],
                                                 ["id": "example/careful", "label": "Careful", "efforts": []]]]),
        "agents/review-marks": json(["items": [], "nextCursor": NSNull()]),
        "agents/artifacts": json(["items": [["id": "a1", "path": "reports/discount-codes.md", "versions": [
            ["id": "v1", "size": 2300, "createdAt": "2026-01-02T10:00:00Z"],
        ]]], "nextCursor": NSNull(), "computerName": "Ada's laptop"]),
        "agents/rules": json(["permissions": "ask", "rules": [
            ["permission": "bash", "pattern": "npm test", "action": "allow", "source": "session"],
        ], "exceptions": [["id": "e1", "permission": "edit", "patterns": ["src/**"]]]]),
        "agents/session-connectors": json(["options": [
            ["key": "connector:tracker", "name": "Issue tracker", "summary": "Read and file issues"],
            ["key": "connector:wiki", "name": "Wiki", "unavailable": "Sign in first"],
        ], "selected": ["connector:tracker"]]),
        "terminals": json(["items": [["id": "t1", "name": "zsh", "state": "running"],
                                     ["id": "t2", "name": "tests", "state": "exited", "exitCode": 1]], "nextCursor": NSNull()]),
        "cloud-environments": json(["enabled": true, "limit": 3, "used": 2, "hostAvailable": true,
                                    "gatewayAccess": ["available": true], "environments": [
            ["id": "c1", "name": "cloud-small", "state": "ready",
             "machine": ["limits": ["memoryMb": 4096, "cpus": 2], "diskMb": 1800, "idleStopMinutes": 30]],
            ["id": "c2", "name": "batch", "state": "stopped", "stopped": "idle"],
        ]]),
    ]
}

/// A terminal that says a few lines and stays open.
struct SampleTerminalDialer: TerminalDialer {
    func open(_ url: URL) async -> any TerminalSocket { SampleTerminalSocket() }
}

private actor SampleTerminalState {
    var said = false
    func first() -> Bool { defer { said = true }; return !said }
}

private final class SampleTerminalSocket: TerminalSocket {
    private let state = SampleTerminalState()

    func send(_ message: TerminalMessage) async throws {}

    func receive() async throws -> TerminalMessage {
        if await state.first() {
            let prompt = "\u{1b}[1;32mada@laptop\u{1b}[0m:\u{1b}[1;34m~/code/shop-app\u{1b}[0m$ "
            let blue = "\u{1b}[1;34m", green = "\u{1b}[32m", faint = "\u{1b}[2m", plain = "\u{1b}[0m"
            let lines = [
                prompt + "ls",
                "\(blue)node_modules\(plain)  package.json  README.md  \(blue)src\(plain)  \(blue)test\(plain)",
                prompt + "npm test",
                "",
                "> shop-app@1.4.0 test",
                "> vitest run",
                "",
                "  \(green)✓\(plain) totals a cart without a code \(faint)(3 ms)\(plain)",
                "  \(green)✓\(plain) takes the code off the total \(faint)(1 ms)\(plain)",
                "  \(green)✓\(plain) never goes below zero \(faint)(1 ms)\(plain)",
                "",
                " Test Files  \u{1b}[1;32m1 passed\(plain) (1)",
                "      Tests  \u{1b}[1;32m3 passed\(plain) (3)",
                "",
                prompt,
            ]
            let text = lines.joined(separator: "\r\n")
            var frame: [UInt8] = [1, 1, UInt8(ascii: "b")]
            frame += [UInt8](repeating: 0, count: 8)
            frame += Array(text.utf8)
            return .bytes(Data(frame))
        }
        try await Task.sleep(nanoseconds: 600_000_000_000)
        throw TerminalClosed()
    }

    func close() {}
}
#endif
