import AppKit
import CereaCore
import LocalAuthentication
import Security
import ServiceManagement

/// What the app asks of the engine behind "This Computer", beside what the screens ask.
@MainActor
protocol ComputerHost: ComputerActions {
    /// The app quits: stops what runs for this computer, and returns when it has stopped.
    func shutdownInBackground() async
    /// The Mac goes to sleep.
    func suspend()
    func resume()
    /// The network came back or is another one.
    func networkChanged()
}

extension ComputerEngine: ComputerHost {}

/// What only AppKit can do for "This Computer".
@MainActor
enum ComputerHosting {
    static func add(to environment: inout ComputerEnvironment) {
        // A `.command` file opens in Terminal: no permission to control another app is needed.
        environment.openTerminal = { NSWorkspace.shared.open($0) }
        environment.trash = { (try? FileManager.default.trashItem(at: $0, resultingItemURL: nil)) != nil }
        environment.applicationDirectories = ["/Applications", environment.homeDirectory + "/Applications"]
        environment.mistralSignIn = { ComputerHosting.mistralSignIn() }
    }

    /// Whether Vibe is signed in to Mistral: with its account (one entry under
    /// `ai.mistral.vibe.oidc`, whose account name is Vibe's business), or with an API key under its
    /// name or the older one, which Vibe moves over when it reads it. Only the item's attributes are
    /// asked for, never the secret, and no dialog is shown: a keychain that would need one can't be
    /// read.
    private nonisolated static func mistralSignIn() -> MistralSignIn {
        let context = LAContext()
        context.interactionNotAllowed = true
        var unknown = false
        for (service, account) in [("ai.mistral.vibe.oidc", nil), ("ai.mistral.vibe", "MISTRAL_API_KEY"),
                                   ("vibe", "MISTRAL_API_KEY")] as [(String, String?)] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecUseAuthenticationContext as String: context,
            ]
            if let account { query[kSecAttrAccount as String] = account }
            var found: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &found)
            if status == errSecSuccess { return .found }
            if status != errSecItemNotFound { unknown = true }
        }
        return unknown ? .unknown : .notFound
    }
}

/// "Start Cerea when you log in", kept by macOS and not by the app.
@MainActor
enum LoginItem {
    static var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    /// What is true afterwards, and whether macOS refused the change.
    static func set(_ on: Bool) -> (state: LoginItemState, refused: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            // macOS can refuse with an error and still list the app, waiting for the user.
            let now = state
            return (now, (now == .off) == on)
        }
        return (state, false)
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Whether macOS opened the app because the user logged in. Only right while the app is
    /// still launching.
    static var openedTheApp: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
