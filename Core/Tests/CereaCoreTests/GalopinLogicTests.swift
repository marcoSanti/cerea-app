import XCTest
@testable import CereaCore

final class GalopinLogicTests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(Digest256.portable(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(Digest256.portable(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(Digest256.portable(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(Digest256.hex(of: Data("abc".utf8)), Digest256.portable(Data("abc".utf8)))
    }

    func testEnrolmentPassesTheSignInSettings() {
        let args = GalopinArguments.enroll(address: "https://c.example", options: .init(agent: false), home: "/h",
                                           issuer: "https://id.other/realm", clientID: "c", gateway: "https://g.example")
        XCTAssertEqual(args, ["enroll", "--cerea", "https://c.example", "--issuer", "https://id.other/realm",
                              "--client-id", "c", "--connectors-only"])
        let agent = GalopinArguments.enroll(address: "https://c.example", options: .init(agent: true), home: "/h",
                                            issuer: "i", clientID: "c", gateway: "https://g.example")
        XCTAssertEqual(Array(agent.suffix(3)), ["--gateway", "https://g.example", "--allow-file-write"])
    }

    func testALockRefusalIsKnownWithOrWithoutAPID() {
        let line = "error: another galopin is already running with this pairing. Stop it first"
        XCTAssertTrue(LockHolder.refused(line: line))
        XCTAssertNil(LockHolder.pid(fromLine: line))
        XCTAssertFalse(LockHolder.refused(line: "galopin: link stopped"))
    }

    func testEnrollArguments() {
        XCTAssertEqual(GalopinArguments.enroll(address: "https://c.example/chat", options: .init(agent: false, flow: .loopback), home: "/h"),
                       ["enroll", "--cerea", "https://c.example/chat", "--connectors-only", "--loopback"])
        let agent = GalopinArguments.PairOptions(agent: true, engine: "goose", group: "g1", noTerminal: true,
                                                 workspaceRoots: ["~/Documents/CereaTrial"])
        XCTAssertEqual(GalopinArguments.enroll(address: "https://c.example", options: agent, replace: true, home: "/h"),
                       ["enroll", "--cerea", "https://c.example", "--yes", "--engine", "goose", "--group", "g1", "--no-terminal",
                        "--allow-file-write", "--workspace-root", "/h/Documents/CereaTrial"])
    }

    func testCredentialsArgumentPosition() {
        let c = "/d/credentials.json"
        let with = { GalopinArguments.withCredentials($0, c) }
        XCTAssertEqual(with(["run"]), ["run", "--creds", c])
        XCTAssertEqual(with(["enroll", "--cerea", "x"]), ["enroll", "--creds", c, "--cerea", "x"])
        XCTAssertEqual(with(["connectors", "test", "n"]), ["connectors", "test", "n", "--creds", c])
        XCTAssertEqual(with(["connectors", "list"]), ["connectors", "list", "--creds", c])
        XCTAssertEqual(with(["auth", "login"]), ["auth", "login", "--creds", c])
        XCTAssertEqual(with(["service", "install"]), ["service", "install", "--", "--creds", c])
        XCTAssertEqual(with(["service", "status"]), ["service", "status"])
        XCTAssertEqual(with(["engine", "install", "goose"]), ["engine", "install", "goose"])
        XCTAssertEqual(with(["version"]), ["version"])
        XCTAssertEqual(GalopinArguments.withCredentials(["run"], nil), ["run"])
    }

    func testLineSplitter() {
        var s = LineSplitter(limit: 8)
        XCTAssertEqual(s.feed(Data("ab".utf8)), [])
        XCTAssertEqual(s.feed(Data("c\r\n\nde\n".utf8)), ["abc", "de"])
        XCTAssertEqual(s.feed(Data("0123456789".utf8)), ["01234567"])
        XCTAssertEqual(s.finish(), ["89"])
        XCTAssertEqual(s.finish(), [])
    }

    func testLockHolder() {
        XCTAssertEqual(LockHolder.pid(fromLine: "error: another galopin is already running with this pairing (PID 4321). Stop it first"), 4321)
        XCTAssertNil(LockHolder.pid(fromLine: "another galopin is already running with this pairing. Stop it first"))
        XCTAssertNil(LockHolder.pid(fromLine: "connectors: 1 server(s)"))
    }

    func testProcessScan() {
        let text = """
          100     1   501 Sun Nov 29 10:00:00 2026 /Users/a b/Library/Application Support/x/bin/galopin run --creds /tmp/c
          101   100   501 Sun Nov  9 10:00:01 2026 /usr/local/bin/galopin serve
          102     1   501 Mon Nov 30 10:00:00 2026 galopin --creds /tmp/y run
          103     1   501 Mon Nov 30 10:00:00 2026 galopin launch claude -- -p "run the tests"
          104     1   501 Mon Nov 30 10:00:00 2026 claude-galopin run
          105     1   502 Mon Nov 30 10:00:00 2026 galopin run
        """
        let rows = ProcessScan.parse(text)
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows[0].started, "Sun Nov 29 10:00:00 2026")
        XCTAssertEqual(rows[1].started, "Sun Nov 9 10:00:01 2026")
        XCTAssertTrue(rows[0].command.hasPrefix("/Users/a b/"))
        XCTAssertEqual(ProcessScan.otherGalopins(rows, excluding: [], uid: 501).map(\.pid), [100, 101, 102])
        XCTAssertEqual(ProcessScan.otherGalopins(rows, excluding: [100], uid: 501).map(\.pid), [102])
        XCTAssertTrue(ProcessScan.isStillTheSame(rows, rows[2], uid: 501))
        var reused = rows[2]
        reused.started = "Tue Dec 1 09:00:00 2026"
        XCTAssertFalse(ProcessScan.isStillTheSame(rows, reused, uid: 501))
    }

    private let server = Pairing.Server(address: "https://c.example/chat", origin: "https://c.example",
                                        identityProvider: "https://id.example", issuer: "https://id.example/realm", clientID: "cli")

    func testPairingCheck() {
        typealias C = Pairing.Credentials
        XCTAssertEqual(Pairing.check(nil, server: server), .none)
        XCTAssertEqual(Pairing.check(C(cerea: "https://c.example:443/chat", issuer: "https://id.example/realm"), server: server), .ok)
        XCTAssertEqual(Pairing.check(C(cerea: "https://other.example", issuer: "https://id.example/realm"), server: server),
                       .other(address: "https://other.example"))
        XCTAssertNotEqual(Pairing.check(C(cerea: "https://c.example", issuer: "https://evil.example"), server: server), .ok)
        XCTAssertEqual(Pairing.check(C(issuer: "https://id.example/realm/", clientID: "cli"), server: server), .ok)
        XCTAssertNotEqual(Pairing.check(C(issuer: "https://id.example/other", clientID: "cli"), server: server), .ok)
        XCTAssertNotEqual(Pairing.check(C(issuer: "https://id.example/realm"), server: server), .ok)
    }

    func testServerAddressAndEnrollFacts() {
        XCTAssertEqual(ServerProbe.normalize(" chat.example.org/ "), "https://chat.example.org")
        XCTAssertEqual(ServerProbe.normalize("https://a.example/chat/?x=1#y"), "https://a.example/chat")
        XCTAssertEqual(ServerProbe.normalize("http://localhost:5173"), "http://localhost:5173")
        XCTAssertNil(ServerProbe.normalize("http://a.example"))
        XCTAssertNil(ServerProbe.normalize("https://u:p@a.example"))
        XCTAssertNil(ServerProbe.normalize("ftp://a.example"))
        XCTAssertEqual(ServerProbe.candidates("https://a.example"), ["https://a.example", "https://a.example/chat"])
        XCTAssertEqual(ServerProbe.candidates("https://a.example/x"), ["https://a.example/x"])
        let json = Data(#"{"issuer":"https://id.example/realms/r","clientId":"cli","gateway":"https://g.example"}"#.utf8)
        let s = ServerProbe.server(address: "https://a.example/chat", enrollJSON: json)
        XCTAssertEqual(s?.origin, "https://a.example")
        XCTAssertEqual(s?.identityProvider, "https://id.example")
        XCTAssertNil(ServerProbe.server(address: "https://a.example", enrollJSON: Data(#"{"issuer":"http://id.example","clientId":"c"}"#.utf8)))
    }

    func testSignInURL() {
        let ok = "authorize-url: https://id.example/auth?client_id=x&redirect_uri=http%3A%2F%2F127.0.0.1%3A5000%2Fcallback"
        XCTAssertNotNil(ServerProbe.signInURL(line: ok, identityProvider: "https://id.example"))
        XCTAssertNil(ServerProbe.signInURL(line: ok, identityProvider: "https://other.example"))
        let away = "authorize-url: https://id.example/auth?redirect_uri=https%3A%2F%2Fevil.example%2Fcb"
        XCTAssertNil(ServerProbe.signInURL(line: away, identityProvider: "https://id.example"))
    }

    func testConnectorsFile() throws {
        let data = try ConnectorsFile.contents(folder: "/tmp/x y")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let server = try XCTUnwrap((o["mcpServers"] as? [String: Any])?[ConnectorsFile.name] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, "npx")
        XCTAssertEqual(server["args"] as? [String], ["-y", ConnectorsFile.package, "/tmp/x y"])
        XCTAssertEqual(ConnectorsFile.toolCount(output: "a: b\n18 tool(s) offered: read_file\n"), 18)
        XCTAssertNil(ConnectorsFile.toolCount(output: "nothing"))
    }

    func testEnvironment() {
        let home = GalopinHome(support: "/s")
        let env = home.environment(base: ["PATH": "/usr/bin", "GALOPIN_MCP_CONFIG": "/x", "HOME": "/h"], nodeBinDirectory: "/s/node/bin")
        XCTAssertNil(env["GALOPIN_MCP_CONFIG"])
        XCTAssertEqual(env["CEREA_DESKTOP_APP"], "1")
        XCTAssertEqual(env["PATH"], "/s/node/bin:/usr/bin")
        XCTAssertEqual(env["GALOPIN_NODE_DIR"], "/s/node/bin")
        XCTAssertEqual(env["GALOPIN_INSTALL_DIR"], "/s/shims")
        XCTAssertEqual(env["HOME"], "/h")
    }
}
