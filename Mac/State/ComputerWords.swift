import CereaCore
import Foundation

/// The words and colours for this computer's state, shared by Settings and the menu.
enum ComputerWords {
    enum Tone { case good, busy, warn, bad, idle }

    static func status(_ run: ComputerState.Run) -> (words: String, tone: Tone) {
        switch run {
        case .off: (L("Stopped"), .idle)
        case .starting: (L("Starting…"), .busy)
        case .running(let online):
            online ? (L("Connected"), Tone.good) : (L("Waiting for your server"), Tone.warn)
        case .heldByAnother: (L("In use by another app"), .warn)
        case .failed: (L("Stopped after a problem"), .bad)
        }
    }

    /// The menu's line about this computer. Nil while there is nothing to say.
    static func menuLine(_ state: ComputerState) -> String? {
        let words: String
        switch state.phase {
        case .checking, .unavailable, .notAllowed: return nil
        case .notConnected: words = L("Not connected")
        case .signingIn: words = L("Waiting for your browser")
        case .connected(let run): words = status(run).words
        }
        return L("This Mac: \(words)")
    }

    /// Words from elsewhere, without the name of the program inside. The log keeps them as they are.
    /// Paths and addresses (words with a "/") stay as they are, or they would point nowhere.
    static func plain(_ text: String) -> String {
        var out = ""
        var done = text.startIndex
        while let found = text.range(of: "galopin", options: .caseInsensitive, range: done..<text.endIndex) {
            out += text[done..<found.lowerBound]
            done = found.upperBound
            let head = text[..<found.lowerBound]
            let start = head.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
            let end = text[found.upperBound...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            if text[start..<end].contains("/") {
                out += text[found]
                continue
            }
            // What is said before it, without an opening quote or bracket.
            var before = head
            while let last = before.last, " \t\"'(“‘".contains(last) { before = before.dropLast() }
            let previous = before.split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
            if ["a", "an", "the", "this", "that", "another", "no", "its", "your", "each", "any", "one"].contains(previous) {
                out += L("connection")
            } else if before.last.map({ ".!?\n".contains($0) }) ?? true {
                out += L("The connection")
            } else {
                out += L("the connection")
            }
        }
        return out + text[done...]
    }

    /// What Vibe's own Mistral plan means, on the switch for it.
    static var ownPlan: String {
        L("Mistral's models appear next to your server's. They are billed to your own Mistral account, and your server doesn't track them. Vibe can also search the web when it is signed in to Mistral, unless you disable that: searches are billed to your Mistral account even when a session uses your server's models. For your personal use: don't share the account.")
    }

    /// The question about what an earlier setup left, asked once.
    static func leftovers(_ found: ComputerState.Leftovers) -> (title: String, detail: String) {
        if found.connector {
            let detail = L("The Cerea connector app is retired: Cerea does its work now. Removing it stops it and moves it to the Trash.")
            return (L("Remove the old Cerea connector?"),
                    found.service ? detail + " " + L("The background service it installed is removed too.") : detail)
        }
        return (L("Remove the old background service?"),
                L("Cerea now connects this Mac itself while it is open, so the background service isn't needed. If you set it up in Terminal for something else, keep it."))
    }

    /// What went wrong, and what to do about it.
    static func problem(_ problem: ComputerState.Problem) -> (title: String, detail: String) {
        switch problem {
        case .offline:
            (L("Your server can't be reached."), L("Check your internet connection, then try again."))
        case .signInAgain:
            (L("Sign in again to make this change."),
             L("For your security, this needs a sign-in from the last 7 days."))
        case .pairingFailed(let why):
            (L("This Mac couldn't be connected."), words(why, or: L("Try again.")))
        case .listedTwice(let why):
            (L("This Mac is still listed twice"), plain(why))
        case .twinUnlisted:
            (L("Nothing was removed"), L("Your server no longer lists the other connection."))
        case .takeOverFailed(let why):
            (L("The existing connection couldn't be used."),
             words(why, or: L("Something started it again. Quit the other app, then try again.")))
        case .removed:
            (L("This Mac was removed from your server."),
             L("Connect it again to use its folders and connectors in chats."))
        case .otherAccount:
            (L("Your server doesn't list this Mac for your account."),
             L("Connect this Mac to add it."))
        case .noLink:
            (L("This Mac can't stay connected to your server."),
             L("Your network may block the connection. Cerea keeps trying. If it goes on, ask whoever runs your server."))
        case .folder(let why):
            (L("The folder couldn't be changed."), words(why, or: L("Try again.")))
        case .connector(let why):
            (L("Couldn't change the connector."), words(why, or: L("Try again.")))
        case .agents(let why):
            (L("Coding agents weren't changed."), words(why, or: L("Try again.")))
        case .engine(let why):
            (L("The engine wasn't installed."), words(why, or: L("Try again.")))
        case .tool(let why):
            (L("The coding tool couldn't be set up."), words(why, or: L("Try again.")))
        case .leftovers(let why):
            (L("The old setup wasn't removed."), words(why, or: L("Try again.")))
        case .other:
            (L("Something went wrong."), L("Try again."))
        }
    }

    private static func words(_ text: String, or other: String) -> String {
        text.isEmpty ? other : plain(text)
    }
}
