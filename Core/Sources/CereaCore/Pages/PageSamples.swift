#if DEBUG && (os(macOS) || os(Linux))
import Foundation

/// For pictures of pages: a context with no server behind it, and models filled with made-up data
/// that they then never read again.
extension PageContext {
    public static func sample(features: [String: Bool] = [:], revision: Int = 2) -> PageContext? {
        let store = TokenStore(directory: NSTemporaryDirectory() + "cerea-pictures")
        guard let session = try? SignInSession.shared(typed: "https://chat.example.invalid", store: store) else { return nil }
        let context = PageContext(client: CereaClient(session: session), engine: nil)
        context.features = features
        context.revision = revision
        return context
    }

    /// A page context without a server, for the app's pictures: `answer` gets the method, the path
    /// below the API's base and the query, and returns the status and the JSON.
    public static func sample(features: [String: Bool], limits: Me.Limits? = nil, revision: Int = 2,
                              webPages: Me.WebPages = Me.WebPages(),
                              answer: @escaping @Sendable (String, String, [String: String]) -> (status: Int, body: String))
        -> PageContext? {
        guard let address = URL(string: "https://chat.example.org"),
              let session = try? SignInSession.shared(server: address,
                                                      store: TokenStore(directory: NSTemporaryDirectory() + "cerea-sample"))
        else { return nil }
        var client = CereaClient(session: session)
        client.stand = answer
        let context = PageContext(client: client, engine: nil)
        context.features = features
        context.limits = limits
        context.webPages = webPages
        context.revision = revision
        return context
    }
}
#endif
