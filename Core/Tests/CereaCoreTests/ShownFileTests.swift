#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class PageBundlerTests: XCTestCase {
    func testAReferenceStaysInThePagesFolder() {
        func at(_ ref: String, _ file: String = "site/index.html") -> PageBundler.Reference {
            PageBundler.resolve(ref, in: file, root: "site")
        }
        XCTAssertEqual(at("app.js"), .local("site/app.js"))
        XCTAssertEqual(at("./css/a%20b.css?v=1#x"), .local("site/css/a b.css"))
        XCTAssertEqual(at("../img/x.png", "site/css/a.css"), .local("site/img/x.png"))
        XCTAssertEqual(at("../secret.txt"), .outside("../secret.txt"))
        XCTAssertEqual(at("%2e%2e/secret.txt"), .outside("%2e%2e/secret.txt"))
        XCTAssertEqual(at("a/..%2f..%2fx"), .outside("a/..%2f..%2fx"))
        XCTAssertEqual(at("a\\..\\x"), .outside("a\\..\\x"))
        XCTAssertEqual(at("/etc/passwd"), .external("/etc/passwd"))
        XCTAssertEqual(at("//host/x.js"), .external("//host/x.js"))
        XCTAssertEqual(at("file:///etc/passwd"), .external("file:///etc/passwd"))
        XCTAssertEqual(at("#top"), .ignore)
        XCTAssertEqual(at("data:image/png;base64,AA"), .ignore)
    }

    func testNamesThatHoldSecrets() {
        for path in ["a/.env", "a/.env.local", "a/key.pem", "a/id_rsa", "a/.ssh/x.png", "a/secrets.yaml",
                     "a/.aws/credentials", "a/.npmrc"] {
            XCTAssertTrue(PageBundler.isSecret(path), path)
        }
        for path in ["a/.env.example", "a/environment.js", "a/keys.css"] {
            XCTAssertFalse(PageBundler.isSecret(path), path)
        }
    }

    func testAPageGetsItsFilesAndNothingElse() async {
        let files: [String: String] = [
            "site/a.css": "@import \"b.css\"; body{background:url(i.png)}",
            "site/b.css": "p{color:red}",
            "site/i.png": "PNG",
            "site/app.js": "console.log('</script>')",
            "site/logo.svg": "<svg/>",
        ]
        let asked = Asked()
        let page = """
        <!-- <img src="not-a-ref.png"> -->
        <link rel="stylesheet" href="a.css">
        <img src="logo.svg" srcset="logo.svg 2x, https://example.com/x.png 3x">
        <script src="app.js" defer></script>
        <script src="https://cdn.jsdelivr.net/x.js"></script>
        <script src="https://example.com/y.js"></script>
        <img src="../up.png"><img src=".env"><img src="gone.png">
        <script>var t = "<img src='in-script.png'>"</script>
        """
        let out = await PageBundler.bundle(page, path: "site/index.html") { path, _ in
            asked.add(path)
            guard let text = files[path] else { throw APIError(status: 404, code: Open(.not_found)) }
            return Data(text.utf8)
        }
        XCTAssertEqual(out.sources, ["site/a.css", "site/b.css", "site/i.png", "site/logo.svg", "site/app.js"])
        XCTAssertEqual(asked.all.sorted(), (out.sources + ["site/gone.png"]).sorted())
        XCTAssertTrue(out.html.contains("p{color:red}"))
        XCTAssertTrue(out.html.contains("url(\"data:image/png;base64,UE5H\")"))
        XCTAssertTrue(out.html.contains("src=\"data:image/svg+xml;base64,"))
        XCTAssertTrue(out.html.contains("type=\"module\">console.log('<\\/script>')</script>"))
        XCTAssertTrue(out.html.contains("<!-- <img src=\"not-a-ref.png\"> -->"))
        XCTAssertEqual(Set(out.notLoaded.map(\.ref)),
                       ["https://example.com/x.png", "https://example.com/y.js", "../up.png", "site/.env", "site/gone.png"])
    }

    func testTooMuchIsLeftOut() async {
        let out = await PageBundler.bundle("<img src=a.png><img src=b.png>", path: "index.html") { path, room in
            if path == "b.png" { throw PageBundler.ReadProblem.tooLarge }
            return Data(count: 10)
        }
        XCTAssertEqual(out.sources, ["a.png"])
        XCTAssertEqual(out.notLoaded, [PageBundler.NotLoaded(ref: "b.png", reason: .limit)])
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var all: [String] = []
        func add(_ path: String) { lock.lock(); all.append(path); lock.unlock() }
    }
}

final class PresentedFileTests: XCTestCase {
    func testOnlyAWellFormedRecordIsAFile() {
        func record(_ path: String) -> JSONValue {
            .object(["kind": .string("markdown"), "path": .string(path), "size": .int(3), "revision": .string("r")])
        }
        XCTAssertNotNil(PresentedFile.of(record("docs/a.md"), callID: "c"))
        XCTAssertNil(PresentedFile.of(record("../a.md"), callID: "c"))
        XCTAssertNil(PresentedFile.of(record("/etc/a.md"), callID: "c"))
    }

    /// A server passes the computer's `view` on as the `kind`; a computer's own record has both.
    func testEveryKindIsAFileInEitherShape() {
        func kind(_ kind: String, view: String? = nil, path: String = "out/a.bin", size: Int = 3) -> String? {
            var record: [String: JSONValue] = ["kind": .string(kind), "path": .string(path), "size": .int(size),
                                               "revision": .string("r"), "mime": .string("text/plain; charset=utf-8")]
            if let view { record["view"] = .string(view) }
            return PresentedFile.of(.object(record), callID: "c")?.kind
        }
        for each in ["html", "svg", "markdown", "csv", "image", "pdf", "file", "mermaid", "react", "code", "slides"] {
            XCTAssertEqual(kind(each), each)
        }
        for each in ["mermaid", "react", "code", "slides"] {
            XCTAssertEqual(kind("file", view: each), each)
        }
        XCTAssertEqual(kind("code", path: "notes.txt"), "code")
        XCTAssertEqual(kind("file", path: "notes.txt"), "code")
        XCTAssertEqual(kind("html", view: "holograms"), "html")
        XCTAssertNil(kind("holograms"))
    }
}

@MainActor
final class ShownFileTests: APITestCase {
    private let state = Server()

    private final class Server: @unchecked Sendable {
        let lock = NSLock()
        var versions = 0
        var bodies: [String] = []
        var refuseEdit = false
        var uncopyable = false
        func with<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    }

    private func model(kind: String = "markdown", path: String = "notes.md") -> ShownFileModel {
        let state = state
        routes { r in
            state.with {
                func listed() -> String {
                    let versions = (0..<state.versions).map {
                        #"{"id":"v\#($0)","size":5,"type":"text/markdown","author":"agent","callIds":["c1"],"files":[]}"#
                    }
                    return #"{"id":"f1","path":"\#(path)","versions":[\#(versions.joined(separator: ","))]}"#
                }
                if r.method == "POST" { state.bodies.append(r.body) }
                switch (r.method, r.route) {
                case ("GET", "/agents/artifacts"):
                    return .json(#"{"items":[\#(state.versions > 0 ? listed() : "")],"computerName":"Desk"}"#)
                case ("POST", "/agents/artifacts"):
                    if state.uncopyable { return .json(#"{"copied":false,"reason":"cap"}"#) }
                    state.versions = 1
                    return .json(#"{"copied":true,"artifact":\#(listed())}"#)
                case ("GET", let route) where route.hasPrefix("/agents/artifacts/f1/versions/"):
                    return .json("hello")
                case ("GET", "/workspaces/files/content"):
                    return .json(#"{"path":"\#(path)","kind":"text","size":4,"eof":true,"content":"live"}"#)
                case ("POST", "/agents/artifacts/f1/versions"):
                    if state.refuseEdit { return .json(#"{"code":"file_changed","detail":"Moved on."}"#, status: 409) }
                    state.versions += 1
                    return .json(#"{"saved":true,"artifact":\#(listed())}"#)
                default: return nil
                }
            }
        }
        let file = PresentedFile(callID: "c1", path: path, kind: kind, title: nil, note: nil, size: 5, revision: "r")
        return ShownFileModel(PageContext(client: client, engine: nil), ref: AgentRef(computer: "d1", agent: "s1"),
                              workspace: "w1", file: file)
    }

    func testACopyIsMadeReadEditedAndShared() async throws {
        let model = model()
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.text, "hello")
        XCTAssertNil(model.note)
        XCTAssertFalse(model.canEdit(writable: false))
        model.edit(writable: true)
        model.draft = "changed"
        XCTAssertTrue(model.dirty)
        state.with { state.refuseEdit = true }
        var saved = await model.saveDraft()
        XCTAssertFalse(saved)
        XCTAssertEqual(model.saveProblem, .fileChanged)
        XCTAssertEqual(model.draft, "changed")
        state.with { state.refuseEdit = false }
        saved = await model.saveDraft()
        XCTAssertTrue(saved)
        XCTAssertNil(model.draft)
        XCTAssertEqual(model.text, "changed")
        XCTAssertEqual(model.versions.count, 2)
        XCTAssertTrue(state.with { state.bodies.last?.contains(#""baseVersionId":"v0""#) == true })
        XCTAssertTrue(model.canShare)
        XCTAssertFalse(model.unshowable)
    }

    func testBytesThatAreNoTextAreSaidNotToBeShowable() async {
        let state = state
        state.uncopyable = true
        let model = model()
        routes { r in
            switch (r.method, r.route) {
            case ("GET", "/agents/artifacts"): return .json(#"{"items":[],"computerName":"Desk"}"#)
            case ("POST", "/agents/artifacts"): return .json(#"{"copied":false,"reason":"cap"}"#)
            default:
                return .json(#"{"path":"notes.md","kind":"text","size":2,"eof":true,"encoding":"base64","content":"//4="}"#)
            }
        }
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertNil(model.text)
        XCTAssertTrue(model.unshowable)
    }

    func testAFileTheServerDoesNotKeepIsReadFromTheComputer() async {
        state.uncopyable = true
        let model = model()
        await model.load()
        XCTAssertEqual(model.text, "live")
        XCTAssertEqual(model.note, .notKept("cap"))
        XCTAssertFalse(model.canShare)
        XCTAssertFalse(model.canEdit(writable: true))
    }
}
#endif
