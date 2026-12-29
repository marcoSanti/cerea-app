#if DEBUG
import Foundation

/// For the app's `--opening` run, which times the opening of a chat. Debug builds only.
public enum OpeningHooks {
    /// Told when the answer to a read of messages has arrived, and when it has been decoded. Set
    /// once, before anything is read.
    nonisolated(unsafe) public static var mark: (@Sendable (String) -> Void)?
    /// No chat but the one shown is kept, so that the next one is read anew.
    nonisolated(unsafe) public static var keepsNoChats = false
}
#endif
