import Foundation

/// Whether Vibe's Mistral sign-in is in the login keychain.
public enum MistralSignIn: Equatable, Sendable {
    case found, notFound, unknown
}

/// What the "This computer" screens show about coding agents, engines and coding tools.
public struct ComputerCoding: Equatable, Sendable {
    /// What this Mac lets coding agents do, chosen when they are switched on.
    public struct Options: Equatable, Sendable {
        public enum Billing: Equatable, Sendable {
            /// The user's default billing group.
            case defaultGroup
            case group(String)
        }

        /// `opencode`, `goose` or `vibe`.
        public var engine = "opencode"
        public var billing = Billing.defaultGroup
        public var terminals = true
        public var files = true
        public var saveFiles = false
        public var projectConfig = false
        /// Agents may open any folder. Never the choice to begin with.
        public var anyFolder = false
        /// The folders agents may open, when not any.
        public var folders: [String] = []
        /// The engine's own providers beside the server's (opencode, Vibe). Their models are listed.
        public var ownProviders = false
        /// opencode's free models, and on a Vibe only what the user allowed outside the app.
        public var freeModels = false
        /// Vibe's web search stays off although its own providers are kept.
        public var noVibeSearch = false

        public init() {}

        /// Another engine: no choice it does not show comes with it.
        public mutating func choose(engine new: String) {
            if new == engine { return }
            engine = new
            ownProviders = false
            freeModels = false
            noVibeSearch = false
            if new != "opencode" { projectConfig = false }
        }

        /// The choices as the engine takes them. Only a project's setup or opencode's own
        /// providers can be kept, not both.
        public var fitted: Options {
            var out = self
            switch engine {
            case "vibe":
                out.projectConfig = false
            case "goose":
                out.ownProviders = false
                out.projectConfig = false
                out.noVibeSearch = false
            default:
                if projectConfig { out.ownProviders = false }
                out.noVibeSearch = false
            }
            return out
        }

        /// A choice that can be made: a folder unless any is allowed, a group name when one is billed.
        public var isComplete: Bool {
            if !anyFolder && folders.isEmpty { return false }
            if case .group(let name) = billing, name.trimmingCharacters(in: .whitespaces).isEmpty { return false }
            return true
        }
    }

    /// Whether this Mac's coding agents may be used, as the server has it.
    public enum Confirmation: Equatable, Sendable {
        /// The server has not said yet.
        case unknown
        /// The user has to confirm this computer in the web interface.
        case waiting
        case confirmed
        /// Switched off for this computer on the server.
        case switchedOff
    }

    public enum Switching: Equatable, Sendable {
        /// The engine is downloaded and installed; its last line.
        case installing(engine: String, line: String)
        /// galopin waits for the sign-in in the browser.
        case signingIn
        case finishing
    }

    public struct Engine: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var installed: Bool
        /// Cerea installs and updates it (goose, Vibe).
        public var installable: Bool
        /// Installing or updating now: its last line.
        public var working: String?
        /// What the last install said when it worked.
        public var note: String?
        /// Where the user has their own goose or Vibe, while Cerea's copy is missing: it is not used here.
        public var elsewhere: String?

        public init(id: String, name: String, installed: Bool, installable: Bool, working: String? = nil,
                    note: String? = nil, elsewhere: String? = nil) {
            self.id = id; self.name = name; self.installed = installed; self.installable = installable
            self.working = working; self.note = note; self.elsewhere = elsewhere
        }
    }

    public struct Tool: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var installed: Bool
        /// Typing its name goes through Cerea (once the folder of commands is on PATH).
        public var byDefault: Bool

        public init(id: String, name: String, installed: Bool, byDefault: Bool) {
            self.id = id; self.name = name; self.installed = installed; self.byDefault = byDefault
        }
    }

    /// The account may use coding agents; nil while the server has not said.
    public var allowed: Bool?
    /// The connection was made by this app, so it can be made again with or without coding agents.
    public var changeable = false
    public var switching: Switching?
    /// Set: before coding agents are switched again, the user confirms that the browser is signed
    /// in to this account.
    public var signInFirst: String?
    public var confirmation = Confirmation.unknown
    /// The form's starting values: what was chosen before, or the usual ones.
    public var options = Options()
    public var engines: [Engine] = []
    public var tools: [Tool] = []
    /// Whether this pairing's Vibe uses the user's own Mistral plan; nil for another engine.
    public var ownPlan: Bool?
    /// The plan was switched, but the connection started without rewriting Vibe's config.
    public var planIncomplete = false
    /// Looked at only while the plan is on.
    public var mistral = MistralSignIn.unknown
    /// The app's copy of Vibe is there to sign in with.
    public var canSignIn = false
    /// The sign-in was found after the connection started without one.
    public var restartForSignIn = false
    /// The folder to put first on PATH for the tools set up.
    public var shimDirectory = ""
    /// The page where a computer with coding agents is confirmed.
    public var confirmationURL: URL?

    public init() {}

    /// The name of an engine or a tool.
    public static func name(_ id: String) -> String {
        switch id {
        case "vibe": "Vibe"
        case "claude": "Claude Code"
        default: id
        }
    }

    public static let engineIDs = ["opencode", "goose", "vibe"]
    public static let toolIDs = ["opencode", "goose", "vibe", "claude"]
}
