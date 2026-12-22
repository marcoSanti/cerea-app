import Foundation
import CryptoKit
import Security

/// A self-signed (or private-CA) server certificate the user chose to trust, pinned by the SHA-256
/// of the leaf certificate, per host:port. A different certificate on the same host is refused.
struct UntrustedCertificate: LocalizedError {
    let hostKey: String
    let fingerprint: String
    var errorDescription: String? { "\(hostKey) uses a certificate that is not issued by a trusted authority." }
}

enum CertPins {
    private static let key = "certPins.v1"

    static func hostKey(_ host: String, _ port: Int?) -> String { "\(host.lowercased()):\(port ?? 443)" }

    static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }
    static func pin(_ hostKey: String, _ fp: String) {
        var d = all(); d[hostKey] = fp
        UserDefaults.standard.set(d, forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    enum Verdict { case useDefault, accept, untrusted(String), reject }

    /// Decides a server-trust challenge. `useDefault` means the system already trusts it.
    static func evaluate(_ trust: SecTrust, host: String, port: Int?) -> Verdict {
        if SecTrustEvaluateWithError(trust, nil) { return .useDefault }
        guard let fp = fingerprint(of: trust) else { return .reject }
        // A pinned host with a different certificate (Caddy re-issues its own every few hours) asks again.
        if let pinned = all()[hostKey(host, port)], pinned == fp { return .accept }
        return .untrusted(fp)
    }
}
