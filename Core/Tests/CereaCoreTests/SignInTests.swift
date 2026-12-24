import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// The parts that need no server.
final class SignInPartsTests: XCTestCase {
    private let server = URL(string: "https://c.example/chat")!

    func testPKCEMatchesTheExampleOfRFC7636() {
        XCTAssertEqual(PKCE.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let values = (0..<50).map { _ in PKCE.random() }
        XCTAssertEqual(Set(values).count, 50)
        XCTAssertTrue(values.allSatisfy { $0.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil })
    }

    func testNamesAreCleanedToTheServersRules() {
        XCTAssertEqual(SignInName.clean("  Cerea\nfor\u{00A0}Mac  "), "Cerea for Mac")
        XCTAssertEqual(SignInName.clean("a\u{202E}b\u{200B}c\u{0007}\u{E000}\u{3164}d"), "abcd")
        XCTAssertEqual(SignInName.clean("a\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}"), "a\u{0301}\u{0301}\u{0301}")
        XCTAssertEqual(SignInName.clean("x\u{2800}y\u{FFFC}z"), "x y z")
        XCTAssertEqual(SignInName.clean(String(repeating: "a", count: 80)).unicodeScalars.count, 64)
        XCTAssertEqual(SignInName.clean(String(repeating: "a", count: 63) + " b").unicodeScalars.count, 63)
        for nothing in ["", "   ", "...", "★", "\u{202E}"] { XCTAssertEqual(SignInName.clean(nothing), "Cerea") }
        for good in ["Ada’s laptop", "मेरा फ़ोन हूँ", "アプリ", "42"] { XCTAssertEqual(SignInName.clean(good), good) }
    }

    func testDiscoveryAddressesStayOnTheServer() throws {
        for (path, want) in [("/chat/api/v3", "https://c.example/chat/api/v3"),
                             ("app-sign-in", "https://c.example/chat/app-sign-in"),
                             ("/other", "https://c.example/other")] {
            XCTAssertEqual(try SignInDiscovery.resolve(path, server: server).absoluteString, want)
        }
        for bad in ["", "//evil.example/x", "https://evil.example/x", "http://c.example/x", "javascript:alert(1)",
                    "/\\evil.example", "\\\\evil.example", "/\t/evil.example", " //evil.example", "/x#y"] {
            XCTAssertThrowsError(try SignInDiscovery.resolve(bad, server: server), bad) {
                XCTAssertEqual($0 as? SignInError, .unsafeAddress)
            }
        }
    }

    func testDiscoveryWithoutSignInOrWithoutThePublicAPI() {
        let closed = #"{"apiBasePath":"/api/v3","issuer":"https://c.example","signIn":{"available":false}}"#
        XCTAssertThrowsError(try SignInDiscovery.parse(Data(closed.utf8), server: server)) {
            XCTAssertEqual($0 as? SignInError, .signInUnavailable)
        }
        XCTAssertThrowsError(try SignInDiscovery.parse(Data("<html>".utf8), server: server)) {
            XCTAssertEqual($0 as? SignInError, .noPublicAPI)
        }
    }

    func testTheIssuerMustBeTheAddressAsked() throws {
        func parse(_ issuer: String, server: URL) throws {
            let body = #"{"apiBasePath":"/chat/api/v3","issuer":"\#(issuer)","signIn":{"available":true,"authorize":"a","token":"t","revoke":"r"}}"#
            _ = try SignInDiscovery.parse(Data(body.utf8), server: server)
        }
        XCTAssertNoThrow(try parse("https://c.example/chat", server: server))
        XCTAssertNoThrow(try parse("https://xn--bcher-kva.example",
                                   server: SignInDiscovery.serverAddress("b\u{fc}cher.example")))
        // Exactly equal to the address asked, which is normalised; the issuer is not.
        for respelled in ["https://c.example/chat/", "https://C.Example/chat", "HTTPS://c.example/chat",
                          "https://c.example:443/chat"] {
            XCTAssertThrowsError(try parse(respelled, server: server), respelled) {
                XCTAssertEqual($0 as? SignInError, .issuerMismatch)
            }
        }
        for other in ["https://c.example", "https://c.example/Chat", "https://c.example/chat/x", "https://c.example:8443/chat",
                      "https://evil.example/chat", "https://c.example@evil.example/chat", "http://c.example/chat", "i", ""] {
            XCTAssertThrowsError(try parse(other, server: server), other) {
                XCTAssertEqual($0 as? SignInError, .issuerMismatch)
            }
        }
    }

    private func attempt(redirect: String = "org.cerea.app:/callback", maxAge: Int? = nil,
                         renewing: String? = nil) throws -> SignInAttempt {
        let found = SignInDiscovery(name: "c", issuer: "https://c.example/chat", apiBase: server,
                                    authorize: URL(string: "https://c.example/chat/app-sign-in")!, token: server, revoke: server)
        return try SignInAttempt(discovery: found, redirectURI: redirect, clientID: "A & B+=", deviceName: "é 1",
                                 maxAge: maxAge, renewing: renewing)
    }

    func testASchemeInCapitalsAndAnInternationalName() throws {
        XCTAssertEqual(try Discovery.normalize("HTTPS://c.example/Chat").absoluteString, "https://c.example/Chat")
        XCTAssertEqual(try Discovery.normalize("Http://localhost:3000").absoluteString, "http://localhost:3000")
        XCTAssertThrowsError(try Discovery.normalize("HTTP://c.example"))
        let punycode = "https://xn--bcher-kva.example"
        XCTAssertEqual(try Discovery.normalize("https://B\u{dc}CHER.example").absoluteString.lowercased(), punycode)
    }

    /// As `serverAddress` in the server's `tests/native-client.ts`.
    func testTheAddressAsTyped() throws {
        for (typed, asked) in [
            (" C.Example ", "https://c.example"),
            ("c.example:443/Chat//?x=1#y", "https://c.example/Chat"),
            ("HTTPS://C.EXAMPLE:443/chat/", "https://c.example/chat"),
            ("localhost:5311", "https://localhost:5311"),
            ("127.0.0.1/chat", "https://127.0.0.1/chat"),
            ("http://LocalHost:80/chat", "http://localhost/chat"),
            ("https://B\u{dc}CHER.example", "https://xn--bcher-kva.example"),
            ("XN--BCHER-KVA.example", "https://xn--bcher-kva.example"),
        ] {
            XCTAssertEqual(try SignInDiscovery.serverAddress(typed).absoluteString, asked, typed)
        }
        for refused in ["", "  ", "http://c.example", "ftp://c.example", "https://a@c.example"] {
            XCTAssertThrowsError(try SignInDiscovery.serverAddress(refused), refused)
        }
    }

    func testTheAuthorizeAddress() throws {
        let a = try attempt(maxAge: 600, renewing: "0123456789abcdef01234567")
        let query = try XCTUnwrap(URLComponents(url: a.url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        XCTAssertTrue(query.contains("client_id=A%20%26%20B%2B%3D&"))
        XCTAssertEqual(FormEncoding.decode(query), [
            "response_type": "code", "client_id": "A & B+=", "device_name": "é 1", "redirect_uri": "org.cerea.app:/callback",
            "state": a.state, "code_challenge": PKCE.challenge(a.verifier), "code_challenge_method": "S256",
            "max_age": "600", "sign_in_id": "0123456789abcdef01234567",
        ])
        XCTAssertNotEqual(a.state, a.verifier)
    }

    func testStateThenIssuerThenErrorThenCode() throws {
        let a = try attempt()
        func check(_ values: [(String, String)]) -> SignInError? {
            do { _ = try a.code(from: XCTUnwrap(SignInReturn(query: FormEncoding.encode(values)))); return nil }
            catch { return error as? SignInError }
        }
        let good = [("state", a.state), ("iss", "https://c.example/chat")]
        XCTAssertNil(check(good + [("code", "c")]))
        XCTAssertEqual(check([("state", "other"), ("iss", "x"), ("error", "access_denied")]), .wrongState)
        XCTAssertEqual(check([("iss", "https://c.example/chat"), ("code", "c")]), .wrongState)
        for iss in ["https://c.example/chat/", "https://C.example/chat", "https://evil.example"] {
            XCTAssertEqual(check([("state", a.state), ("iss", iss), ("error", "access_denied")]), .wrongIssuer)
        }
        XCTAssertEqual(check([("state", a.state), ("code", "c")]), .wrongIssuer)
        XCTAssertEqual(check(good + [("error", "access_denied"), ("code", "c")]), .cancelled)
        XCTAssertEqual(check(good + [("error", "server_error")]), .refused("server_error"))
        XCTAssertEqual(check(good + [("error", "<b>bad")]), .refused("unknown"))
        XCTAssertNotNil(check(good))
    }

    func testOnlyARenewalsUnknownSignInCannotBeRenewed() throws {
        let renewal = try attempt(renewing: "0123456789abcdef01234567"), new = try attempt()
        func check(_ a: SignInAttempt, _ values: [(String, String)], state: String? = nil,
                   iss: String = "https://c.example/chat") -> SignInError? {
            let query = FormEncoding.encode([("state", state ?? a.state), ("iss", iss)] + values)
            do { _ = try a.code(from: XCTUnwrap(SignInReturn(query: query))); return nil }
            catch { return error as? SignInError }
        }
        let pair = [("error", "invalid_request"), ("error_description", "unknown_sign_in_id")]
        XCTAssertEqual(check(renewal, pair), .renewalNotPossible)
        XCTAssertEqual(check(renewal, pair, state: "other"), .wrongState)
        XCTAssertEqual(check(renewal, pair, iss: "https://evil.example"), .wrongIssuer)
        XCTAssertEqual(check(new, pair), .refused("invalid_request"))
        XCTAssertEqual(check(renewal, [pair[0]]), .refused("invalid_request"))
        XCTAssertEqual(check(renewal, [pair[0], ("error_description", "unknown_sign_in_id SECRET")]), .refused("invalid_request"))
        XCTAssertEqual(check(renewal, [("error", "server_error"), pair[1]]), .refused("server_error"))
    }

    func testTheDescriptionOfAnErrorIsReadOnce() {
        let own = "org.cerea.app:/callback"
        let query = "error=invalid_request&error_description=unknown_sign_in_id&state=s"
        let got = SignInReturn(url: URL(string: "\(own)?\(query)")!, redirectURI: own)
        XCTAssertEqual(got?.values["error_description"], "unknown_sign_in_id")
        XCTAssertNil(SignInReturn(url: URL(string: "\(own)?\(query)&error_description=x")!, redirectURI: own))
        XCTAssertNil(SignInReturn(query: "\(query)&error_description=x"))
    }

    func testAPrivateSchemeReturnAddress() throws {
        let own = "org.cerea.app:/callback"
        let got = SignInReturn(url: URL(string: "org.cerea.app:/callback?state=s&iss=https%3A%2F%2Fc.example&code=c")!, redirectURI: own)
        XCTAssertEqual(got?.values, ["state": "s", "iss": "https://c.example", "code": "c"])
        XCTAssertNotNil(SignInReturn(url: URL(string: "ORG.Cerea.App:/callback?code=c")!, redirectURI: own))
        for bad in ["org.cerea.app:/other?code=c", "org.cerea.other:/callback?code=c", "org.cerea.app:/callback",
                    "org.cerea.app:/callback?code=c#f", "org.cerea.app:/callback?code=a&code=b", "org.cerea.app://callback?code=c"] {
            XCTAssertNil(SignInReturn(url: URL(string: bad)!, redirectURI: own), bad)
        }
        XCTAssertFalse(SignInReturn.isPrivateScheme("cerea:/callback"))
        XCTAssertNil(SignInReturn(url: URL(string: "cerea:/callback?code=c")!, redirectURI: "cerea:/callback"))
    }

    func testDescriptionsAndReflectionShowNoSecret() throws {
        let entry = SignInEntry(accessToken: "AT-SECRET", refreshToken: "RT-SECRET", expiresAt: Date(), refreshAt: Date(),
                                signInID: "id", clientID: "a", deviceName: "d")
        let a = try attempt()
        let back = try XCTUnwrap(SignInReturn(query: "code=CODE-SECRET&state=s"))
        for value in [entry as Any, a, back, [entry], Optional(a) as Any] {
            var text = "\(value) \(String(describing: value)) \(String(reflecting: value))"
            dump(value, to: &text)
            for secret in ["SECRET", a.verifier, a.state] { XCTAssertFalse(text.contains(secret), text) }
        }
    }

    private final class MemoryKeychain: KeychainStorage, @unchecked Sendable {
        let lock = NSLock()
        var items: [String: Data] = [:]
        var failReads = false
        var failWrites = false

        func read(service: String, account: String) throws -> Data? {
            lock.lock(); defer { lock.unlock() }
            if failReads { throw SignInError.storage("keychain read error") }
            return items["\(service)\n\(account)"]
        }

        func write(_ data: Data?, service: String, account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if failWrites { throw SignInError.storage("keychain write error") }
            items["\(service)\n\(account)"] = data
        }
    }

    func testKeychainTokenStoreKeepsSecretsOffDiskAndMigratesLegacyFile() throws {
        let dir = NSTemporaryDirectory() + "cerea-kc-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let keychain = MemoryKeychain()
        let entry = SignInEntry(accessToken: "AT-KC", refreshToken: "RT-KC", expiresAt: Date(timeIntervalSince1970: 1000),
                                refreshAt: Date(timeIntervalSince1970: 900), signInID: "s1", clientID: "a", deviceName: "d")
        let store = TokenStore(directory: dir, keychainService: "org.cerea.test", keychain: keychain)
        try store.set(entry, for: "https://c.example")
        XCTAssertEqual(try store.entry("https://c.example"), entry)
        // Nothing written as plaintext tokens.json on disk.
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/tokens.json"))

        try store.move("https://c.example", to: "leaving https://c.example")
        XCTAssertNil(try store.entry("https://c.example"))
        XCTAssertEqual(try store.entry("leaving https://c.example"), entry)

        try store.set(nil, for: "leaving https://c.example")
        XCTAssertTrue(keychain.items.isEmpty, "removing the last entry deletes the keychain item")

        // Legacy plaintext tokens.json is migrated into Keychain and unlinked on first read.
        let fileStore = TokenStore(directory: dir)
        try fileStore.set(entry, for: "https://legacy.example")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/tokens.json"))
        XCTAssertEqual(try store.entry("https://legacy.example"), entry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/tokens.json"))
        XCTAssertFalse(keychain.items.isEmpty)

        // Keychain failures surface as SignInError.storage.
        keychain.failWrites = true
        XCTAssertThrowsError(try store.set(entry, for: "https://c.example")) {
            guard case .storage = $0 as? SignInError else { return XCTFail("\($0)") }
        }
    }
}
