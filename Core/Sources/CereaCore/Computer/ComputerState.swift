import Foundation

/// What the "This computer" screens show. The engine (`ComputerEngine`) makes it, the app draws it.
public struct ComputerState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Looking for pairings and asking the server.
        case checking
        /// This app has no galopin inside (a development build), or it can't be run.
        case unavailable
        /// The server does not offer connectors on users' computers, or not to this user.
        case notAllowed
        /// Not connected. `existing`: a pairing with this server that another app made here.
        case notConnected(existing: ExistingPairing?)
        /// galopin waits for the sign-in in the browser.
        case signingIn
        /// Connected before; galopin is off, starting, running or kept from running.
        case connected(Run)
    }

    public struct Leftovers: Equatable, Sendable {
        /// galopin installed as a background service.
        public var service: Bool
        /// The retired connector app, or its login entry.
        public var connector: Bool

        public init(service: Bool, connector: Bool) { self.service = service; self.connector = connector }
    }

    public enum Run: Equatable, Sendable {
        case off
        case starting
        /// galopin runs; `online`: the server says it is connected.
        case running(online: Bool)
        /// Another galopin holds this pairing (the Electron app's, a terminal's, a service's).
        case heldByAnother(pid: Int32?)
        /// It stopped again and again; the last line it said.
        case failed(String)
    }

    /// Made by the Electron app or the command line, for the server signed in to.
    public struct ExistingPairing: Equatable, Sendable {
        /// It also runs coding agents, which go on working when it is taken over.
        public var codingAgents: Bool
        /// Its galopin runs now, so it has to be stopped first.
        public var inUse: Bool
        /// `goose` or `vibe`, when its coding agents need an engine this app has no copy of yet:
        /// installed first when the pairing is taken over.
        public var engine: String?
        /// Its coding agents use opencode, which this app can't find on this Mac.
        public var opencodeMissing: Bool
        public init(codingAgents: Bool, inUse: Bool, engine: String? = nil, opencodeMissing: Bool = false) {
            self.codingAgents = codingAgents; self.inUse = inUse; self.engine = engine
            self.opencodeMissing = opencodeMissing
        }
    }

    /// Another pairing on this Mac for the same server and account, beside this app's own: the
    /// server lists this Mac twice.
    public struct ListedTwice: Equatable, Sendable {
        public var other: ExistingPairing
        /// The user chose "Not Now" for it: only a small way back is shown.
        public var later: Bool
        public init(other: ExistingPairing, later: Bool = false) { self.other = other; self.later = later }
    }

    /// The engine being installed before a pairing is taken over, and the last line of the install.
    public struct TakeOverInstall: Equatable, Sendable {
        public var engine: String
        public var line: String
        public init(engine: String, line: String) { self.engine = engine; self.line = line }
    }

    public struct Folder: Equatable, Sendable, Identifiable {
        public var path: String
        public var write: Bool
        public var missing: Bool
        public var id: String { path }
        public init(path: String, write: Bool, missing: Bool) { self.path = path; self.write = write; self.missing = missing }
    }

    public struct Connector: Equatable, Sendable, Identifiable {
        public enum Status: Equatable, Sendable {
            case ready
            case signInNeeded
            case signingIn
            /// The server's or galopin's words, already for the user.
            case failed(String)
        }
        public var id: String
        public var name: String
        public var summary: String
        public var enabled: Bool
        public var status: Status
        public var changing: Bool
        public init(id: String, name: String, summary: String = "", enabled: Bool, status: Status, changing: Bool = false) {
            self.id = id; self.name = name; self.summary = summary; self.enabled = enabled; self.status = status
            self.changing = changing
        }
    }

    public enum Problem: Equatable, Sendable {
        case offline
        /// The server asks for a sign-in from the last 7 days before this.
        case signInAgain
        case pairingFailed(String)
        case takeOverFailed(String)
        /// One of this Mac's two entries could not be removed.
        case listedTwice(String)
        /// The second entry was gone from the server's list before anything was removed here.
        case twinUnlisted
        /// This computer was removed or revoked on the server. The phase is `notConnected`: connect again.
        case removed
        /// The server does not list the pairing (another app's, or one just made) for this account.
        case otherAccount
        /// The server answers this app, but galopin gets no lasting connection to it.
        case noLink
        case folder(String)
        case connector(String)
        /// Coding agents could not be switched on or off; the connection stays as it was.
        case agents(String)
        case engine(String)
        case tool(String)
        /// An old background service or connector app could not be removed.
        case leftovers(String)
        case other
    }

    public var phase: Phase = .checking
    /// The name the server shows for this computer.
    public var name = ""
    /// The id of this Mac's computer, once the server lists it.
    public var machineID: String? = nil
    public var folders: [Folder] = []
    /// The list is empty because the folders are set aside until the server has confirmed a change.
    public var foldersHeld = false
    /// Shared folders are on in chats. They are turned on with the first folder added in this app.
    public var foldersOn = false
    /// The connectors of the connectors file; the built-in folders and browser ones are left out.
    public var connectors: [Connector] = []
    /// This pairing also runs coding agents.
    public var codingAgents = false
    public var coding = ComputerCoding()
    public var takeOverInstall: TakeOverInstall? = nil
    public var listedTwice: ListedTwice? = nil
    public var version = ""
    /// Left by an earlier way of running this computer, and not yet asked about.
    public var leftovers: Leftovers? = nil
    /// The last lines galopin wrote, without secrets.
    public var log: [String] = []
    public var problem: Problem? = nil
    /// Something is under way: the buttons wait.
    public var busy = false
    /// Busy only because the server has yet to list a new pairing: Stop and Disconnect don't wait.
    public var confirming = false

    public init() {}
}

/// What the user can do there. Each returns at once; the state says what came of it.
@MainActor
public protocol ComputerActions: AnyObject {
    /// The screen is shown: read everything again.
    func refresh()
    /// Pairs this computer: the browser opens for the sign-in.
    func connect()
    /// Stops waiting for the browser, or the install before a take-over.
    func cancelConnect()
    /// Uses the pairing another app made here. `stopOther`: the user agreed to stop its galopin.
    func takeOver(stopOther: Bool)
    /// Listed twice: removes the other connection, on this Mac and on the server.
    func keepThisConnection()
    /// Listed twice: uses the other connection, and removes this app's own once that one is up.
    func useOtherConnection()
    /// Listed twice: not asked again for this other connection.
    func keepBothForNow()
    func start()
    func stop()
    /// Stops galopin, removes this computer from the server and forgets the pairing.
    func disconnect()
    func addFolder(_ path: String, write: Bool)
    func setFolder(_ path: String, write: Bool)
    func removeFolder(_ path: String)
    func setFoldersOn(_ on: Bool)
    func setConnector(_ id: String, enabled: Bool)
    func signInConnector(_ id: String)
    /// Stops waiting for the browser.
    func cancelConnectorSignIn(_ id: String)
    /// Makes the connectors file when there is none, and returns its path for the user's editor.
    func connectorsFile() -> String?
    func dismissProblem()

    /// Connects again with coding agents, as chosen: the browser opens for the sign-in.
    func enableAgents(_ options: ComputerCoding.Options)
    /// Connects again for folders and connectors only.
    func disableAgents()
    /// The user says the browser is signed in to the account signed in here (`coding.signInFirst`).
    func confirmBrowserSignIn()
    /// Confirms this computer for coding agents, or opens the page that does.
    func confirmThisMac()
    /// Stops switching coding agents; the connection stays as it was.
    func cancelAgents()
    func installEngine(_ id: String)
    func stopEngineInstall()
    /// Vibe's own Mistral plan beside the server's models. Restarts the connection.
    func setOwnPlan(_ on: Bool)
    /// Vibe's web search, with its own plan. Restarts the connection.
    func setVibeSearch(_ on: Bool)
    /// Stops the connection and starts it again; one the user stopped stays stopped.
    func restartConnection()
    /// Opens Terminal with Vibe's own sign-in.
    func signInToMistral()
    /// Opens Terminal in `folder` with the tool, set up to use Cerea.
    func launchTool(_ id: String, folder: String)
    /// The answer to the one question about what an earlier setup left.
    func answerLeftovers(remove: Bool)
}
