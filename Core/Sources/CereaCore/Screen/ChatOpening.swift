/// What the pane shows for the chosen chat. Never another chat's messages under its title, and no
/// sign of loading for a chat that is there within a moment: it would only flash by.
public enum ChatOpening: Equatable, Sendable {
    case transcript, failed, loading
    /// Nothing yet: the pane is empty and the message box stays.
    case held

    /// How long a chat may take before the pane says that it is loading.
    public static let grace: Duration = .milliseconds(150)

    /// `shown`: the chat what is at hand is of, `ready` or `failed`. `waited`: the grace is over.
    public static func of(chosen: String?, shown: String?, ready: Bool, failed: Bool, waited: Bool) -> ChatOpening {
        if chosen == shown {
            if ready { return .transcript }
            if failed { return .failed }
        }
        return waited ? .loading : .held
    }
}
