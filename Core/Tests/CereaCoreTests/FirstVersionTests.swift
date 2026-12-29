#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif
@testable import CereaCore

private func certificate(_ state: LiveState) -> LiveCertificate? {
    if case .setup(let setup) = state.phase { return setup.certificate } else { return nil }
}

private func problem(_ state: LiveState) -> LiveSetupProblem? {
    if case .setup(let setup) = state.phase { return setup.problem } else { return nil }
}

private func notSent(_ message: LiveMessage) -> Bool {
    message.blocks.contains { if case .notSent = $0 { true } else { false } }
}

@MainActor
final class CertificateChoiceTests: LiveFixCase {
    private var trust: ServerTrust { ServerTrust.shared(directory: dir + "/sign-in") }

    /// "Change Server…": a mistyped address and Cancel keep the trust; it goes once the old server is left.
    func testAnotherAddressKeepsTheTrustUntilTheOldSignInHasEnded() async throws {
        await signIn()
        let first = fake!, port = first.port
        try trust.trust(host: "127.0.0.1", port: port, fingerprint: "aa")
        engine.changeServer()
        engine.submitServer("http://127.0.0.1:9")
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
        await until { problem($0) == .unreachable }
        engine.cancelSetup()
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")

        let other = try FakeCerea(clock: TestClock())
        defer { other.stop() }
        other.set { $0.keepAlive = true; $0.routes = { [chats] in chats.handle($0) } }
        fake = other
        engine.changeServer()
        engine.submitServer(other.issuer)
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa", "needed to sign out of the old server")
        await until { $0.phase == .signedIn && $0.account.server == other.issuer }
        await eventually { self.trust.pin(host: "127.0.0.1", port: port) == nil }
        XCTAssertEqual(first.liveSignIns, 0, "signed out before the trust went")
        fake = first
    }

    /// Another server, with the trust in the one now used.
    private func other() throws -> FakeCerea {
        let other = try FakeCerea(clock: TestClock())
        other.set { $0.keepAlive = true; $0.routes = { [chats] in chats.handle($0) } }
        return other
    }

    /// Each launch of the app has its own session.
    private func ownSessions(unreachable: @escaping () -> String? = { nil }) {
        configure = { env in
            env.session = { address, store in
                if address == unreachable() { throw SignInError.unavailable(retryAfter: nil) }
                return try SignInSession(server: SignInDiscovery.serverAddress(address), store: store, now: { Date() })
            }
        }
        make()
    }

    func testAQuitBeforeTheOldSignOutEndsStillForgetsTheCertificate() async throws {
        ownSessions()
        await signIn()
        let first = fake!, port = first.port
        try trust.trust(host: "127.0.0.1", port: port, fingerprint: "aa")
        let second = try other()
        defer { second.stop(); fake = first }
        let gate = DispatchSemaphore(value: 0)
        fake = second
        await withCheckedContinuation { (arrived: CheckedContinuation<Void, Never>) in
            first.set { $0.holdPath = "/auth/revoke"; $0.hold = gate; $0.held = { arrived.resume() } }
            engine.changeServer()
            engine.submitServer(second.issuer)
        }
        await until { $0.phase == .signedIn && $0.account.server == second.issuer }
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
        first.set { $0.hold = nil; $0.held = nil }
        // "Quit" here: the next launch.
        engine.suspend()
        make()
        engine.start()
        await eventually { self.preferences.values["leaving"] == nil }
        await roundTrip()
        XCTAssertNil(trust.pin(host: "127.0.0.1", port: port))
        gate.signal()
    }

    /// A sign-out to be tried again needs the certificate; it goes once one has got through.
    func testTheTrustStaysWhileTheOldSignOutIsStillToBeDone() async throws {
        var down: String?
        ownSessions(unreachable: { down })
        await signIn()
        let first = fake!, port = first.port
        try trust.trust(host: "127.0.0.1", port: port, fingerprint: "aa")
        let second = try other()
        defer { second.stop(); fake = first }
        fake = second
        engine.changeServer()
        down = first.issuer
        engine.submitServer(second.issuer)
        await until { $0.phase == .signedIn && $0.account.server == second.issuer }
        await roundTrip()
        XCTAssertEqual(preferences.values["leaving"], first.issuer)
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
        down = nil
        engine.suspend()
        make()
        engine.start()
        await eventually { self.preferences.values["leaving"] == nil }
        await roundTrip()
        XCTAssertNil(trust.pin(host: "127.0.0.1", port: port))
    }

    /// Another server typed after the sign-in ended: the user did not choose to leave the first one.
    func testAServerNotLeftByChoiceKeepsItsTrust() async throws {
        await signIn()
        let first = fake!, port = first.port
        try trust.trust(host: "127.0.0.1", port: port, fingerprint: "aa")
        first.endAll()
        engine.reload()
        await until { problem($0) == .signInEnded }
        let second = try other()
        defer { second.stop(); fake = first }
        fake = second
        engine.submitServer(second.issuer)
        await until { $0.phase == .signedIn && $0.account.server == second.issuer }
        await eventually { self.preferences.values["leaving"] == nil }
        await roundTrip()
        XCTAssertEqual(trust.pin(host: "127.0.0.1", port: port), "aa")
    }

    /// A server with a trusted certificate of its own that is down is not said to be untrusted.
    func testATrustedServerThatIsDownIsNotCalledUntrusted() async throws {
        configure = { $0.diagnose = { _ in .badCertificate } }
        make()
        engine.submitServer("http://127.0.0.1:9")
        await until { problem($0) == .badCertificate }
        try trust.trust(host: "127.0.0.1", port: 9, fingerprint: "aa")
        engine.submitServer("http://127.0.0.1:9")
        await until { problem($0) == .unreachable }
    }

    func testTheReasonForARefusalReachesTheScreen() async throws {
        await signIn()
        trust.evaluate(host: "127.0.0.1", port: fake.port, systemAccepts: false, fingerprint: "aa", fault: .expired)
        await until { certificate($0) != nil }
        XCTAssertEqual(certificate(engine.state)?.fault, .expired)
    }
}

final class CertificateFaultTests: XCTestCase {
    func testTheSystemsCodes() {
        XCTAssertEqual(ServerTrust.Fault(code: -67843), .unknownIssuer)
        XCTAssertEqual(ServerTrust.Fault(code: -25318), .unknownIssuer)
        XCTAssertEqual(ServerTrust.Fault(code: -67818), .expired)
        XCTAssertEqual(ServerTrust.Fault(code: -67819), .notYetValid)
        XCTAssertEqual(ServerTrust.Fault(code: -67602), .otherName)
        XCTAssertEqual(ServerTrust.Fault(code: -1), .other)
        #if canImport(Security)
        XCTAssertEqual(errSecNotTrusted, -67843)
        XCTAssertEqual(errSecCreateChainFailed, -25318)
        XCTAssertEqual(errSecCertificateExpired, -67818)
        XCTAssertEqual(errSecCertificateNotValidYet, -67819)
        XCTAssertEqual(errSecHostNameMismatch, -67602)
        #endif
    }
}

/// Certificates made for these tests, signed by one authority made for them.
private enum Made {
    static let authority = "MIIC7TCCAdWgAwIBAgIBATANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1DZXJlYSB0ZXN0IENBMB4XDTIwMDEwMTAwMDAwMFoXDTQwMDEwMTAwMDAwMFowGDEWMBQGA1UEAwwNQ2VyZWEgdGVzdCBDQTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBALfdF7Z6memLcplfSgceTf9o9+DNvkox2zowl7q9XfL4+2GfzhZzwFROVxOPqb13qY2XrVHV57usqdr59y1oTyAGJVl1KNm4C2BM0kQuk1YUFrsTejLN1TW4unZOeG0TY1luIHu66n/ikvbCJJ/Y+Mgidn+tKmxoDWg72I7cV0TxCb1W+g6GoYd8VuOP3KGJ29xKadaWiE4lxnpY4H79LnZ/hShollCTWFGyo9qQBN7N/prMlLp6hi/y3j0D4QIw3T4nZznv00h45+W3osB0c12Y4CBA2hOELUNojVcmYfKe1hatJ64oR8KDXrhiO5VJf+PCIaSrpohPz/LE7jZxLY8CAwEAAaNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFOTXYc+TQMhkUWQESB0birkv8YteMA0GCSqGSIb3DQEBCwUAA4IBAQCbSujbSNWpk19qex9mWhQuz2CfuMJdsRSdrw/oSqIlwT9lHCuM7bngmIxT9LQlw/kUZAvPZfCN/vmpY/whhyW1WXLzAPXu0H+1+N1PrDbKRZv4dxO4/yUirYasKIksVahawwr6nsZwFuRaHGlwVhDeAfauviCGphiH/qAmSUAy6oeZiJ5Cespg+OGI9UFyaY8gud7OIhGEc5Dj6qREsMJhE2vVW1+5aZ40y9+0J3cAg4e4WHfIp6igHR3vjD6RTLbVoggeMF2tIsCS7Q9gUDpH1/uSWIfvN+iUhX6GpJTTN4RgdyzRMgucq2eNGNflKofV50u/SX3X+Ikj5ItQignp"
    static let good = "MIIDBTCCAe2gAwIBAgIBAjANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1DZXJlYSB0ZXN0IENBMB4XDTI2MDEwMTAwMDAwMFoXDTI3MDEwMTAwMDAwMFowFTETMBEGA1UEAwwKY2VyZWEudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBALOVSb5vUgu8A4KIJ1KVWBzDctlncQMvtJmfUa5p348zsCaoywYWC8anqom3kL9ZKDbXf+f1KbjFTvDZlJs+a8r2aRM0oDdjO32iJbG2TvnrQzP298Bk4Xlpw9q/+qVPn6oC7XYuFN6ZOuW3rUwTIMPT7m9f1tmr3apF3X0tB1vwi6Aqy8v0xK4UuwdeMtGV7nxLXMxIMWPaGDI2UUXkM+ilN58YUy3TeWeHm7ToaNbbODiH1vNWZWTMqKY3yUZzGg/kCpfwiCaufAOQbIf3Lcd+tuZitNYXJSOTigmSJJIRhL1J+ZCstJclIICAvldm1V1zVFOqm4l4e2gD0SVKLssCAwEAAaNdMFswDAYDVR0TAQH/BAIwADAVBgNVHREEDjAMggpjZXJlYS50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMB8GA1UdIwQYMBaAFOTXYc+TQMhkUWQESB0birkv8YteMA0GCSqGSIb3DQEBCwUAA4IBAQA6/Jo68+C3wIUnYoa81IWTSLcbgzt8JoD79ni4ZyeSumzy+xjzt8ZJGbOMnMZRffSIkB0Gt2Ou3olh2/TZTyIwtIaUVtGV7/gbNpgCA+abgghFq2NJXN2HoSe6rAToK62I7mbgUW+XTAIBRxZud0JF+cL/C9EFVZ0uVRXWwDltbIndlK7mShSwMt1/x9+8bvGQ/XWjOXW1kviPcngMqECFR9jtHD3hAxKRER1onHteXwS6AkdnocmDE3WEptlMdsoAC0ayA+OOX1THxcabaaTOUp14TaXMA+Spe8tl3scS7ctWwuNKCMqcXsh0agVCy+Twpc6xIPgDFoC/LpV91E+R"
    static let expired = "MIIDBTCCAe2gAwIBAgIBAzANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1DZXJlYSB0ZXN0IENBMB4XDTI0MDEwMTAwMDAwMFoXDTI0MTIwMTAwMDAwMFowFTETMBEGA1UEAwwKY2VyZWEudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBANQuxjbk2GKCGXCjJ92fhv+WgYSscTQSLsM65q6QRjKw639PfL/3uSIrraAwhQrOlWGH2RE07M/c0HgsM2RzbbOgZDVfd07Xy+CTccegKkManCGsCMFYetwpK7RMGQO2CqOlQngRcSpW1TJkozwjGyDfVVeDBkaV24Y9iKTPeMCFoasT3n8KzU8mvLoF7wYJ1mW5oaKKPtFGUOa1aQkVXENTiLHiv7iG5/4G4Y7eMaulP9a4HxmOoPuiB6xfpLzkVIonA+zUpeO05Pj1EOzfae2fbrWkbrMjUrwi8MuAgTgwPhh0/aepIrc1jO5mnjZrT7omW+rDGZucjmbQ+N93wmcCAwEAAaNdMFswDAYDVR0TAQH/BAIwADAVBgNVHREEDjAMggpjZXJlYS50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMB8GA1UdIwQYMBaAFOTXYc+TQMhkUWQESB0birkv8YteMA0GCSqGSIb3DQEBCwUAA4IBAQCsImCiNAPXWgHc9gOcT/jgJY/dKn/om2367lZqGlwhESEZrQpYcqiTO0Dpa5Aq883HBSGV1Ty9EcHAdstmZXIOCP0MUfw+oyaws4pYghSS2HDy28NGhplbXFrNb28bk+f0BKfLvwOH8XGBK6bn+Acq97JO8xYGWGCYETqCOYm88BNGmJ23bkXVjA7gSODCUZhsuNfuFESsI6WiZ8ChZY1TGlzTz2Euva2+xdya3+MfqAn7T4Dmc15vIQK4kLERSt+x/9yC8rv8fUE2X6cqiQ7ye9suQgKOIh0nvXw0NmNysTI4FiYPC5wrhNVuBVyWTHQbcst6ZHXlrE84srIPkmVy"
    static let notYet = "MIIDBTCCAe2gAwIBAgIBBDANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1DZXJlYSB0ZXN0IENBMB4XDTI4MDEwMTAwMDAwMFoXDTI4MTIwMTAwMDAwMFowFTETMBEGA1UEAwwKY2VyZWEudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAMog3tI/VRPGgZA08YYKw3oSYRm7xAdsXJVbEw0if/f2wVuLopTLXh/97VVyafBgiWQYyxslw6/pQ2ePcq/yArXrEHmxGYq7GhEHg2JecpHQXiN3HzqAlj+zqwt1R0ipjLEMfO5FEjdN3ukbd7l1PqeHC1kVfxlsYTZ931tAX6pCc8U8hs111k0MTHITo70woHhT8ajzlSCAIZ6QTuUhbzod+u+ajMtCkESMVFDyH+aMjd0T6II5kqJqECoZkTTi3Uq2SXW4hya1bS7RqncxvVchvb73WIb56G34BDvQQ8hsmpqQ/rtKMZaZyvSBSfW1pa95LxCQK1JGbfyf/bixy7UCAwEAAaNdMFswDAYDVR0TAQH/BAIwADAVBgNVHREEDjAMggpjZXJlYS50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMB8GA1UdIwQYMBaAFOTXYc+TQMhkUWQESB0birkv8YteMA0GCSqGSIb3DQEBCwUAA4IBAQCkavhMFVW4SsLY/TOGCEG/RkDnE8Q74mv+/7e113rxccEwlncd7ZvbuXD8CiMZ3+kHD+z74GKfl+lptwrh+y8ldpJNwIdhmPLO5UEQpR8qphmJOfslFcPQUaSEc3Zh6CEowNLVDwAgLFQd/ODhW+f9x1xs52Hb9f+++ICMsHFtB0Zkw6T4ZcLjFdw8HWm2TVEQWZ5E3JusaCJCG6bBEffVaxwmd6B3CrTV3H9jkrqFv5MdmfY/EIGdV0v2bb2YqAyCDNpAAOCR35UZ+gH5B+IA4ZPJoM4T6Wp+b1kPEWj+rROeABbuxDptFsvXDKgI2Y0MhS0aMpgU4e2vkasDvs3d"
    static let otherName = "MIIDBTCCAe2gAwIBAgIBBTANBgkqhkiG9w0BAQsFADAYMRYwFAYDVQQDDA1DZXJlYSB0ZXN0IENBMB4XDTI2MDEwMTAwMDAwMFoXDTI3MDEwMTAwMDAwMFowFTETMBEGA1UEAwwKb3RoZXIudGVzdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBAKkgUNoaoNhMMZjZjeIotl+aZRgNjarJ19o7cqcNuPJfgkKLmj8M96WYS24GAn7J09k/7/9n0hiczgvjIbK+BPLxhzlptLIZ/dSWHZ61QUsoC9fbPgcpnXPswsZ38pZGkO8f2/svk73/AmFdHVPG7kBNj8lvGyjRbrNrEGzpowQsvummKCs6TTLZevtRlg6fZhGQoZiEYsBcP0DglQ8rNAi6CSyMj6fSeygk+CwePlIiSFrIKAzx33DbJsIV199q1wK/xidmNWKrCsAMhx8EW2g2oVYty7khDKuGA9JRsHSRQPjt8/Rhze+/UHFAxODkrh1jHyQQqr2WQ/9AiPFLaKECAwEAAaNdMFswDAYDVR0TAQH/BAIwADAVBgNVHREEDjAMggpvdGhlci50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMB8GA1UdIwQYMBaAFOTXYc+TQMhkUWQESB0birkv8YteMA0GCSqGSIb3DQEBCwUAA4IBAQAZ/qmxNUj0q67qVqjPMnEE72rtkVigl4Mlq7NX3oNIfYbw1x/kpQgr2+vO+g0w2U8yyzMXf1wC6QDFOd/cBc3T4y+69awTuMg94w54bojywVytbE0QlHjHqztz8X/SLOhvxhWSbjY31Awr5KOr8xZIGL0J+b59GU7WTQicCd+LxdSO+wMzo437Fe+YQzlfmp+hn3h854d2IU1wunfrfoxjbSAf6jzW3Bhpaflic6x1lPyWsuNv5M3zSLAHr8MNW4z9HuReoVfZG1h+Nl9Zr7KWKYr8ycfzuBLj8DFSEWnkTt7BolnK2De/wgDgAfDhMpc5dfFEN/0HDBUiIA4q5+9r"
}

/// 1 June 2026.
private let june2026 = Date(timeIntervalSince1970: 1_780_272_000)

final class CertificateDateTests: XCTestCase {
    private func first(_ base64: String) throws -> Date? {
        ServerTrust.notBefore(der: try XCTUnwrap(Data(base64Encoded: base64)))
    }

    func testTheFirstDayIsReadFromTheCertificate() throws {
        XCTAssertEqual(try first(Made.good), Date(timeIntervalSince1970: 1_767_225_600))     // 1 January 2026
        XCTAssertEqual(try first(Made.notYet), Date(timeIntervalSince1970: 1_830_297_600))   // 1 January 2028
        XCTAssertNil(ServerTrust.notBefore(der: Data([0x30, 0x84, 0xff])))
        XCTAssertNil(ServerTrust.notBefore(der: Data()))
    }

    func testExpiredFromTheSystemIsNotYetValidWhenItsFirstDayIsAhead() throws {
        XCTAssertEqual(ServerTrust.Fault(code: -67818, notBefore: try first(Made.notYet), now: june2026), .notYetValid)
        XCTAssertEqual(ServerTrust.Fault(code: -67818, notBefore: try first(Made.expired), now: june2026), .expired)
    }
}

#if canImport(Security)
/// The system's own check on certificates made for this test, at one fixed date, so that each has one
/// fault only.
final class SystemRefusalTests: XCTestCase {
    private func certificate(_ base64: String) throws -> SecCertificate {
        try XCTUnwrap(SecCertificateCreateWithData(nil, XCTUnwrap(Data(base64Encoded: base64)) as CFData))
    }

    private func fault(_ leaf: String, trusted: Bool = true) throws -> ServerTrust.Fault? {
        var made: SecTrust?
        let policy = SecPolicyCreateSSL(true, "cerea.test" as CFString)
        XCTAssertEqual(SecTrustCreateWithCertificates([try certificate(leaf), try certificate(Made.authority)] as CFArray,
                                                      policy, &made), errSecSuccess)
        let trust = try XCTUnwrap(made)
        SecTrustSetAnchorCertificates(trust, (trusted ? [try certificate(Made.authority)] : []) as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        SecTrustSetNetworkFetchAllowed(trust, false)
        SecTrustSetVerifyDate(trust, june2026 as CFDate)
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return nil }
        let code = try CFErrorGetCode(XCTUnwrap(error))
        print("certificate refused with \(code)")
        let der = try XCTUnwrap(Data(base64Encoded: leaf))
        return ServerTrust.Fault(code: code, notBefore: ServerTrust.notBefore(der: der), now: june2026)
    }

    func testEachFaultIsNamed() throws {
        XCTAssertNil(try fault(Made.good))
        XCTAssertEqual(try fault(Made.good, trusted: false), .unknownIssuer)
        XCTAssertEqual(try fault(Made.expired), .expired)
        XCTAssertEqual(try fault(Made.notYet), .notYetValid)
        XCTAssertEqual(try fault(Made.otherName), .otherName)
    }
}
#endif

@MainActor
final class FirstVersionTests: LiveFixCase {
    /// A change in one chat does not leave another waiting for its own for ever.
    func testAModelChangeThatFailedInOneChatDoesNotStopItSending() async throws {
        await signIn()
        await openA()
        chats.patchFailures = 1
        let gate = await held("patch") { self.engine.selectModel("m1") }
        engine.open("b")
        await until { Self.texts($0).first == "about bananas" }
        engine.selectModel("m1")
        await eventually { self.count("PATCH /conversations/b") == 1 }
        gate.signal()
        await until { $0.notice != nil }
        engine.open("a")
        await until { Self.texts($0).first == "about apples" }
        XCTAssertTrue(engine.send("still here"))
        await replied()
        XCTAssertEqual(chats.posts.count, 1)
    }

    /// Only the message being written is built again.
    func testOnlyTheGrowingMessageIsBuiltAgain() async throws {
        chats.add("l", title: "Long", turns: (0..<20).map { ("question \($0)", "answer \($0)") })
        chats.holdReplies = true
        await signIn()
        engine.open("l")
        await until { $0.transcript.messages.count == 40 }
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        await roundTrip()
        let cache = engine.account!.chats["l"]!.built
        _ = engine.state
        let before = cache.built.count
        for _ in 0..<3 { _ = engine.state }
        let reply = engine.state.transcript.messages.last!.id
        XCTAssertEqual(Array(cache.built.dropFirst(before)), Array(repeating: reply, count: 4))
        chats.release(all: true)
        await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(Self.texts(engine.state).count, 42)
    }

    /// "Try Again" on what was not sent waits for the reply being written, not for the network.
    func testTryAgainIsOfferedAsDisabledWhileAReplyIsWritten() async throws {
        await signIn()
        await openA()
        chats.refuse = (500, "internal")
        engine.send("lost one")
        await until { $0.transcript.messages.last.map(notSent) == true }
        XCTAssertEqual(engine.state.transcript.messages.last?.retryBlocked, false)
        chats.holdReplies = true
        engine.send("second")
        await until { $0.composer.streaming }
        XCTAssertEqual(engine.state.transcript.messages.last.map(notSent), true)
        XCTAssertEqual(engine.state.transcript.messages.last?.retryBlocked, true)
        chats.release(all: true)
        await until { !$0.composer.streaming }
        XCTAssertEqual(engine.state.transcript.messages.last?.retryBlocked, false)
        engine.setNetwork(up: false)
        XCTAssertEqual(engine.state.transcript.messages.last?.retryBlocked, false)
    }

    /// A reply read again while its follower is away keeps what was shown of it.
    func testAPageReadAgainDoesNotTakeTheShownPlaceBack() async throws {
        await signIn()
        await openA()
        chats.holdReplies = true
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        let chat = engine.account!.chats["a"]!
        let reply = engine.state.transcript.messages.last!.id
        engine.open("b")
        // Read while not followed: the server's copy is from the start of the reply.
        let read = await engine.account!.read(chat)
        XCTAssertEqual(read, .done)
        XCTAssertEqual(chat.tree[reply]?.eventNumber, 2)
    }

    /// An older page does not take the shown place back either.
    func testAnEarlierPageKeepsWhatIsNewer() async throws {
        await signIn()
        await openA()
        chats.holdReplies = true
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        let chat = engine.account!.chats["a"]!
        let reply = engine.state.transcript.messages.last!.id
        chat.cursor = "older"
        engine.loadEarlier()
        await eventually { !chat.loadingEarlier }
        XCTAssertNil(chat.cursor, "the page was read")
        XCTAssertEqual(chat.tree[reply]?.eventNumber, 2)
        XCTAssertEqual(texts.last, "Hello ")
    }

    /// The pause a follower gives a replay (0.5 s) does not pass at once, as it otherwise does in
    /// these tests: with it over, half a replay is shown.
    private func replaysAreWaitedFor() {
        pacing = TestPacing(holds: { $0 > 40 || $0 == 0.5 })
        make()
    }

    /// Nor does the page of another version, which has the reply as it was when it began.
    func testAnotherVersionsPageKeepsWhatIsNewer() async throws {
        replaysAreWaitedFor()
        chats.put(.init(id: "a-other", parent: "a-u0", role: "assistant", text: "another answer", status: "done", unlisted: true), in: "a")
        await signIn()
        await openA()
        chats.holdReplies = true
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        let chat = engine.account!.chats["a"]!
        let reply = engine.state.transcript.messages.last!.id
        engine.showBranch("a-a0", 1)
        await until { Self.texts($0).last == "another answer" }
        XCTAssertEqual(chat.tree[reply]?.eventNumber, 2)
        XCTAssertEqual(chat.tree[reply]?.parts.map(\.text), ["Hello "])
    }

    /// The read that follows a send may end while the other version is on its way. The reply is
    /// then followed again, and what that replays from the start is not shown until it has caught up.
    func testAReplayNotYetCaughtUpTakesNothingAway() async throws {
        replaysAreWaitedFor()
        chats.put(.init(id: "a-other", parent: "a-u0", role: "assistant", text: "another answer", status: "done", unlisted: true), in: "a")
        await signIn()
        await openA()
        chats.holdReplies = true
        var refresh: DispatchSemaphore!
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            refresh = chats.hold("messages") { c.resume() }
            engine.send("go")
        }
        await until { Self.texts($0).last == "Hello " }
        let chat = engine.account!.chats["a"]!
        let reply = engine.state.transcript.messages.last!.id
        var leaf: DispatchSemaphore!
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            leaf = chats.hold("leaf") { c.resume() }
            engine.showBranch("a-a0", 1)
        }
        XCTAssertNil(chat.followers[reply])
        fake.set { [chats] in
            $0.routes = { r in
                guard r.path.contains("/events?after") else { return chats.handle(r) }
                return eventStream { out in
                    out.write("event: partReset\ndata: {\"from\":0}\n\n")
                    out.write("event: partStart\ndata: {\"index\":0,\"part\":{\"type\":\"text\",\"id\":\"p0\"}}\n\n")
                    out.waitForHangUp()
                }
            }
        }
        refresh.signal()
        while chat.followers[reply] == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        // The half replay has arrived.
        try await Task.sleep(nanoseconds: 100_000_000)
        leaf.signal()
        await until { Self.texts($0).last == "another answer" }
        XCTAssertEqual(chat.tree[reply]?.parts.map(\.text), ["Hello "])
    }
}

final class FoldTests: XCTestCase {
    func testWhatTheUserOpenedStaysAndTheRestStartsAsItWould() {
        var folds = Folds()
        XCTAssertFalse(folds["m1/tool", otherwise: false])
        XCTAssertTrue(folds["m1/reasoning", otherwise: true])
        folds["m1/tool", otherwise: false] = true
        folds["m1/reasoning", otherwise: true] = false
        XCTAssertTrue(folds["m1/tool", otherwise: false])
        XCTAssertFalse(folds["m1/reasoning", otherwise: true])
    }
}
#endif
