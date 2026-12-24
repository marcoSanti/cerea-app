import Foundation

/// The names an app gives itself, cleaned to the server's rules (`authorizeRequest.ts`): at most 64
/// code points, at least one letter or digit, nothing invisible, blank-drawn or bidirectional, at
/// most three combining marks in a row.
public enum SignInName {
    public static let maximum = 64

    public static func clean(_ name: String, fallback: String = "Cerea") -> String {
        var out: [Unicode.Scalar] = []
        var marks = 0
        for scalar in name.unicodeScalars {
            var s = scalar
            if s.properties.isWhitespace || isBlank(s) { s = " " }
            if isUnshowable(s) { continue }
            switch s.properties.generalCategory {
            case .nonspacingMark, .enclosingMark:
                marks += 1
                if marks > 3 { continue }
            default: marks = 0
            }
            if s == " ", out.last == " " || out.isEmpty { continue }
            out.append(s)
            if out.count == maximum { break }
        }
        while out.last == " " { out.removeLast() }
        guard out.contains(where: saysSomething) else { return fallback }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: out)
        return String(text)
    }

    private static func isUnshowable(_ s: Unicode.Scalar) -> Bool {
        if s.properties.isDefaultIgnorableCodePoint { return true }
        switch s.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    private static func isBlank(_ s: Unicode.Scalar) -> Bool {
        s.properties.generalCategory == .spaceSeparator
            || [0x2800, 0x13441, 0x13442, 0x1D159, 0xFFFC, 0x16FE4].contains(s.value)
    }

    private static func saysSomething(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }
}

/// RFC 7636, S256.
enum PKCE {
    /// 256 bits, base64url: 43 characters. `SystemRandomNumberGenerator` is the system's secure source.
    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func challenge(_ verifier: String) -> String {
        let hex = Array(Digest256.hex(of: Data(verifier.utf8)))
        return base64URL(Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0...$0 + 1]), radix: 16)! }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// One sign-in under way. The app opens `url` in the user's browser.
public struct SignInAttempt: Redacted, Sendable {
    public let url: URL
    public let redirectURI: String
    public let state: String
    let verifier: String
    let clientID: String
    let deviceName: String
    let discovery: SignInDiscovery
    /// Set when this renews a sign-in: the same one must come back.
    let renewing: String?

    init(discovery: SignInDiscovery, redirectURI: String, clientID: String, deviceName: String,
         maxAge: Int?, renewing: String?) throws {
        self.discovery = discovery
        self.redirectURI = redirectURI
        self.clientID = clientID
        self.deviceName = deviceName
        self.renewing = renewing
        state = PKCE.random()
        verifier = PKCE.random()
        var values = [
            ("response_type", "code"), ("client_id", clientID), ("device_name", deviceName),
            ("redirect_uri", redirectURI), ("state", state),
            ("code_challenge", PKCE.challenge(verifier)), ("code_challenge_method", "S256"),
        ]
        if let maxAge { values.append(("max_age", String(max(0, maxAge)))) }
        if let renewing { values.append(("sign_in_id", renewing)) }
        guard var c = URLComponents(url: discovery.authorize, resolvingAgainstBaseURL: true) else { throw SignInError.unsafeAddress }
        c.percentEncodedQuery = FormEncoding.encode(values)
        guard let url = c.url else { throw SignInError.unsafeAddress }
        self.url = url
    }

    /// The code in what came back, after `state`, then `iss`, then `error`.
    func code(from answer: SignInReturn) throws -> String {
        guard answer.values["state"] == state else { throw SignInError.wrongState }
        guard let iss = answer.values["iss"], Data(iss.utf8) == Data(discovery.issuer.utf8) else {
            throw SignInError.wrongIssuer
        }
        if let error = answer.values["error"] {
            if error == "access_denied" { throw SignInError.cancelled }
            // The sign-in to renew has ended or is another user's. The description is only compared.
            if renewing != nil, error == "invalid_request", answer.values["error_description"] == "unknown_sign_in_id" {
                throw SignInError.renewalNotPossible
            }
            // Only an OAuth-like word is repeated.
            let plain = error.count <= 40 && error.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") }
            throw SignInError.refused(plain ? error : "unknown")
        }
        guard let code = answer.values["code"], !code.isEmpty else { throw SignInError.badResponse(status: 0) }
        return code
    }
}

/// The query that came back on the return address. It holds the code.
public struct SignInReturn: Redacted, Sendable {
    let values: [String: String]

    init?(query: String) {
        guard let values = FormEncoding.decode(query) else { return nil }
        self.values = values
    }

    /// A private-scheme return address, as iOS hands it to the app (`org.example.app:/callback?…`).
    /// Nil when it is not `redirectURI` with a query. The scheme must have a dot.
    public init?(url: URL, redirectURI: String) {
        let text = url.absoluteString
        guard Self.isPrivateScheme(redirectURI), !text.contains("#"), let mark = text.firstIndex(of: "?") else { return nil }
        let head = String(text[..<mark])
        guard let colon = head.firstIndex(of: ":"), let ownColon = redirectURI.firstIndex(of: ":"),
              head[..<colon].lowercased() == redirectURI[..<ownColon].lowercased(),
              head[colon...] == redirectURI[ownColon...] else { return nil }
        self.init(query: String(text[text.index(after: mark)...]))
    }

    public static func isPrivateScheme(_ redirectURI: String) -> Bool {
        redirectURI.range(of: #"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+:[^?#\s]*$"#, options: .regularExpression) != nil
    }
}
