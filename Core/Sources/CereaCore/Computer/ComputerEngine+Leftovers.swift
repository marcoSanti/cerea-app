#if os(macOS) || os(Linux)
import Foundation

/// What earlier ways of running this computer left behind: galopin installed as a background
/// service, and the retired connector app. This app runs galopin itself, so the user is asked once
/// whether to remove them; nothing is touched without that answer.
extension ComputerEngine {
    private var serviceFile: String {
        if env.isMac { return env.homeDirectory + "/Library/LaunchAgents/org.cerea.galopin.plist" }
        let config = env.processEnvironment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        return (config ?? env.homeDirectory + "/.config") + "/systemd/user/galopin.service"
    }

    private var connectorPlist: String { env.homeDirectory + "/Library/LaunchAgents/org.cerea.connector.plist" }

    /// The connector's LaunchAgent and app, as far as they are here.
    private var connectorFiles: [String] {
        guard env.isMac else { return [] }
        return ([connectorPlist] + env.applicationDirectories.map { $0 + "/Cerea connector.app" })
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    func readLeftovers() {
        let service = FileManager.default.fileExists(atPath: serviceFile)
        let connector = !choices.connectorAnswered && !connectorFiles.isEmpty
        // Removing the connector removes the service it installed, so both are named.
        let found = ComputerState.Leftovers(service: service && (!choices.serviceAnswered || connector),
                                            connector: connector)
        leftovers = found.service || found.connector ? found : nil
    }

    public func answerLeftovers(remove: Bool) {
        guard let found = leftovers else { return }
        problem = nil
        guard remove else {
            if found.service { choices.serviceAnswered = true }
            if found.connector { choices.connectorAnswered = true }
            leftovers = nil
            save()
            return changed()
        }
        enqueue { [weak self] in await self?.removeLeftovers(found) }
    }

    private func removeLeftovers(_ found: ComputerState.Leftovers) async {
        guard let binaries else { return }
        let base = env.processEnvironment
        var why = ""
        if found.connector {
            let (launchctl, target) = (env.launchctl, "gui/\(getuid())/org.cerea.connector")
            let stopped = await offMain {
                Command.run(executable: launchctl, arguments: ["bootout", target], environment: base, timeout: 10)
            }
            // "Not loaded" means there is nothing to stop.
            let loaded = stopped.output.range(of: "could not find service|no such process|not loaded|boot-out failed: 113",
                                              options: [.regularExpression, .caseInsensitive]) == nil
            if stopped.code != 0, loaded {
                why = "The connector app couldn't be stopped."
            } else {
                try? FileManager.default.removeItem(atPath: connectorPlist)
                for path in env.applicationDirectories.map({ $0 + "/Cerea connector.app" })
                where FileManager.default.fileExists(atPath: path) {
                    if env.trash?(URL(fileURLWithPath: path)) != true { why = "The connector app couldn't be moved to the Trash." }
                }
            }
        }
        if found.service, FileManager.default.fileExists(atPath: serviceFile) {
            let galopin = binaries.galopin
            let result = await offMain {
                Command.run(executable: galopin, arguments: ["service", "uninstall"], environment: base, timeout: 60)
            }
            if result.code != 0 || FileManager.default.fileExists(atPath: serviceFile) {
                why = result.failureReason.isEmpty ? "The background service is still there." : log.redact(result.failureReason)
            }
        }
        // Only what is gone counts as answered: the rest is offered again.
        if found.service, !FileManager.default.fileExists(atPath: serviceFile) { choices.serviceAnswered = true }
        if found.connector, connectorFiles.isEmpty { choices.connectorAnswered = true }
        save()
        readLeftovers()
        if !why.isEmpty { problem = .leftovers(why) }
        // The service's galopin may have kept this app's from the pairing.
        if connected != nil { await startIfWanted() }
    }
}
#endif
