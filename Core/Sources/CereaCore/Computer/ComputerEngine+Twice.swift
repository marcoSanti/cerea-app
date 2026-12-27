#if os(macOS) || os(Linux)
import Foundation

/// A pairing another app made on this Mac.
struct OtherPairing: Sendable {
    var directory: String
    var codingAgents: Bool
    var inUse: Bool
    var machine: String
    var engine: String?
}

/// This Mac listed twice: beside the app's own pairing there is another for the same server and
/// account. The user keeps one.
extension ComputerEngine {
    struct Twin {
        var other: OtherPairing
        /// What the screens say of it, worked out when it was looked at.
        var offer: ComputerState.ExistingPairing
        /// The server has forgotten it: only its sign-in file is left to set aside.
        var removed = false
        /// The server was asked to forget it; the answer may have been lost.
        var removalAttempted = false
    }

    static func machineHash(_ machine: String) -> String { Digest256.hex(of: Data(machine.utf8)) }

    var listedTwice: ComputerState.ListedTwice? {
        guard let twin, let record = connected, !record.takenOver, record.replacing == nil else { return nil }
        return .init(other: twin.offer, later: record.keptBoth == Self.machineHash(twin.other.machine))
    }

    /// Once after connecting (or after the launch), with the list just read.
    func lookForTwin(listedAs machines: Set<String>) async {
        guard !lookedForTwin, let record = connected, !record.takenOver, !record.unverified,
              record.replacing == nil, let ours = machineID else { return }
        lookedForTwin = true
        let mine = epoch
        let found = await otherPairings(listedAs: machines).filter { $0.machine != ours }
        guard mine == epoch, connected?.directory == record.directory else { return }
        twin = (found.first { $0.inUse } ?? found.first).map { Twin(other: $0, offer: offer($0)) }
        changed()
    }

    /// The other one's files may be gone, or its galopin started or stopped, since it was found.
    func checkTwin() {
        guard var found = twin, !found.removed, let server else { return }
        let file = found.other.directory + "/credentials.json"
        if Pairing.check(credentialsFile: file, server: server) == .ok, !Pairing.revoked(credentialsFile: file),
           Pairing.machineID(credentialsFile: file) == found.other.machine {
            found.other.inUse = InstanceLock.holder(credentialsFile: file) != nil
            found.offer = offer(found.other)
            twin = found
        } else {
            twin = nil
        }
    }

    public func keepBothForNow() {
        guard let twin else { return }
        update { $0.keptBoth = Self.machineHash(twin.other.machine) }
        changed()
    }

    public func keepThisConnection() {
        guard twin != nil, connected?.takenOver == false, !takingOver else { return }
        problem = nil
        enqueue { [weak self] in await self?.removeTwin() }
    }

    func refuseTwice(_ why: String) {
        problem = .listedTwice(why)
        changed()
    }

    private func removeTwin() async {
        let mine = epoch
        guard let found = twin, let record = connected, !record.takenOver, let server, let api = account?.client else { return }
        let other = found.other
        let file = other.directory + "/credentials.json"
        var forgotten = found.removed
        if !forgotten {
            guard Pairing.check(credentialsFile: file, server: server) == .ok,
                  Pairing.machineID(credentialsFile: file) == other.machine, other.machine != machineID else {
                twin = nil
                return refuseTwice("The other connection has changed, so nothing was removed.")
            }
            let machines = await listedMachines()
            guard mine == epoch else { return }
            guard let machines else { return refuseTwice("Your server can't be reached, so nothing was changed.") }
            if !machines.contains(other.machine) {
                guard found.removalAttempted else {
                    twin = nil
                    problem = .twinUnlisted
                    return changed()
                }
                // The removal tried before took effect.
                forgotten = true
                twin?.removed = true
            }
        }
        // The server's entry goes only once nothing runs it.
        guard await stopTwin(file) else { return }
        guard mine == epoch else { return }
        if !forgotten {
            do {
                let all = try await pages { try await api.computers(cursor: $0) }
                for entry in all where entry.machineId == other.machine {
                    guard mine == epoch else { return }
                    twin?.removalAttempted = true
                    do { try await api.remove(computer: entry.id) } catch let error as APIError where error.status == 404 {}
                }
            } catch {
                guard mine == epoch else { return }
                note(error)
                return refuseTwice("The other connection was stopped, but your server still lists it. Try again.")
            }
            guard mine == epoch else { return }
            twin?.removed = true
        }
        // As a disconnect does with another app's: only its sign-in.
        do {
            if FileManager.default.fileExists(atPath: file) { try rename(aside: file) }
        } catch {
            return refuseTwice("Your server forgot the other connection, but its sign-in on this Mac could not be set aside. Try again.")
        }
        twin = nil
        update { $0.keptBoth = nil }
        changed()
    }

    /// Stops the other one's galopin, and sees that it stays stopped. False, and why said, when not.
    private func stopTwin(_ file: String) async -> Bool {
        guard InstanceLock.holder(credentialsFile: file) != nil else { return true }
        let mine = epoch
        let processes = env.processes
        let ended = await offMain { InstanceLock.stopHolder(credentialsFile: file, processes: processes) }
        guard mine == epoch else { return false }
        guard ended else {
            refuseTwice("The other app's connection could not be stopped, so nothing was removed. Quit that app, then try again.")
            return false
        }
        // Its app, or a background service, may start it again.
        try? await env.pacing.sleep(env.settle)
        guard mine == epoch else { return false }
        guard InstanceLock.holder(credentialsFile: file) == nil else {
            // The question about the background service is asked again, where there is one.
            choices.serviceAnswered = false
            save()
            readLeftovers()
            refuseTwice("The other connection started again, so nothing was removed. Quit the app that runs it, or remove its background service, then try again.")
            return false
        }
        return true
    }

    public func useOtherConnection() {
        guard twin?.removed == false, connected?.takenOver == false, !takingOver, coding.switching == nil else { return }
        problem = nil
        takingOver = true
        let asked = (cancels: cancels, stops: stops)
        enqueue { [weak self] in
            guard let self else { return }
            let mine = epoch
            await switchToTwin(asked: asked)
            guard mine == epoch else { return }
            takingOver = false
            takeOverInstall = nil
        }
    }

    private func switchToTwin(asked: (cancels: Int, stops: Int)) async {
        let mine = epoch
        guard let found = twin?.other, let old = connected, !old.takenOver, let server, allowed != false else { return }
        if old.proving != nil || old.switching != nil || old.unverified {
            return refuseTwice("Your server hasn't confirmed the last change yet. Try again when this Mac is connected.")
        }
        let directory = found.directory
        let file = directory + "/credentials.json"
        func stillThere() async -> Bool {
            guard Pairing.check(credentialsFile: file, server: server) == .ok, !Pairing.revoked(credentialsFile: file),
                  Pairing.machineID(credentialsFile: file) == found.machine else { return false }
            return await listedMachines()?.contains(found.machine) == true
        }
        let there = await stillThere()
        guard mine == epoch, asked.cancels == cancels else { return }
        guard there else { return refuseTwice("The other connection can't be checked with your server now, so nothing was changed.") }
        let credentials = Pairing.Credentials.read(file)
        if credentials?.mode != "connectors", let engine = missingEngine(credentials?.engine) {
            guard await installBeforeTakeOver(engine, asked: asked) else { return }
            // Minutes have passed.
            let still = await stillThere()
            guard mine == epoch, asked.cancels == cancels, still else { return }
        }
        guard await stopTwin(file), mine == epoch, asked.cancels == cancels, connected?.directory == old.directory else { return }
        await removeToolDefaults()
        await halt()
        guard mine == epoch, connected?.directory == old.directory else { return }
        var record = ComputerChoices.Record(directory: directory, takenOver: true, server: .init(server))
        record.off = old.off || asked.stops != stops
        record.replacing = old.directory
        choices.accounts[owner] = record
        save()
        twin = nil
        computer = nil; files = nil; listed = []; folders = []
        coding.confirmation = .unknown
        unlinked = nil
        link.reset()
        readPairing()
        readCoding()
        await readFolders()
        guard mine == epoch else { return }
        await startIfWanted()
        guard mine == epoch else { return }
        await readServer()
        watch()
    }

    /// The app's own entry goes once the other one is up here.
    func finishReplacing() async {
        guard record?.replacing != nil, case .running = run, link.isUp, computer?.online == true else { return }
        _ = await removeReplaced()
    }

    /// Removes the pairing being replaced, on the server and then here. False, and why said, when
    /// it could not: tried again at the next look.
    func removeReplaced() async -> Bool {
        if let underWay = replacedRemoval { return await underWay.value }
        guard connected?.replacing != nil else { return true }
        let mine = epoch
        let task = Task { @MainActor [weak self] in
            let done = await self?.removeReplacedNow() ?? false
            if self?.epoch == mine { self?.replacedRemoval = nil }
            return done
        }
        replacedRemoval = task
        return await task.value
    }

    private func removeReplacedNow() async -> Bool {
        let mine = epoch
        guard let record = connected, let old = record.replacing, let api = account?.client else { return true }
        let file = old + "/credentials.json"
        // Another galopin holds it (an enroll in Terminal): nothing is removed under it.
        guard InstanceLock.holder(credentialsFile: file) == nil else { return false }
        let kept = "Your server still lists this app's earlier connection. It is removed at the next try."
        if let id = Pairing.machineID(credentialsFile: file), id != machineID {
            do {
                let all = try await pages { try await api.computers(cursor: $0) }
                for entry in all where entry.machineId == id {
                    do { try await api.remove(computer: entry.id) } catch let error as APIError where error.status == 404 {}
                }
            } catch {
                guard mine == epoch else { return false }
                note(error)
                refuseTwice(kept)
                return false
            }
        }
        guard mine == epoch, self.record?.replacing == old else { return false }
        do {
            if FileManager.default.fileExists(atPath: old) { try rename(aside: old) }
        } catch {
            refuseTwice("This app's earlier connection could not be set aside on this Mac.")
            return false
        }
        update { $0.replacing = nil }
        if problem == .listedTwice(kept) { problem = nil }
        changed()
        return true
    }
}
#endif
