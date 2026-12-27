#if os(macOS) || os(Linux)
import Foundation

/// One Mac is one entry on the server. `galopin enroll` in Terminal works on this app's pairing:
/// it takes the lock while the user signs in and leaves the pairing made again, which is read and
/// checked here before it is run.
extension ComputerEngine {
    /// How often the lock is looked at while another galopin holds it.
    static let lockLook: TimeInterval = 3

    /// While another holds the pairing, and the user hasn't stopped the connection, the lock is
    /// looked at, and the connection started when it is free. Ended by any other state of `run`.
    func watchLock() {
        guard case .heldByAnother = run, !closed else {
            lockWatch?.cancel()
            lockWatch = nil
            return
        }
        guard lockWatch == nil else { return }
        let pacing = env.pacing
        lockWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let tries = self?.lockTries else { return }
                // A start refused although the lock looked free waits longer each time.
                do { try await pacing.sleep(Self.lockLook * Double(1 << min(tries, 4))) } catch { return }
                guard let self, !Task.isCancelled, let record, !record.off else { return }
                if InstanceLock.holder(credentialsFile: record.directory + "/credentials.json") != nil {
                    lockTries = 0
                    continue
                }
                lockTries += 1
                lockWatch = nil
                enqueue(busy: false) { [weak self] in await self?.startAgain() }
                return
            }
        }
    }

    /// The lock came free, or the pairing changed under a galopin about to be restarted.
    func startAgain() async {
        let mine = epoch
        guard record?.off == false else { return }
        // Another server's pairing now, or none.
        if connected == nil {
            run = .off
            return await check()
        }
        await startIfWanted()
        guard mine == epoch else { return }
        await readServer()
        watch()
    }

    /// Before galopin is started on the app's own pairing. A pairing made again elsewhere is read
    /// again, checked to be this account's, and given the engine it names. False: don't start.
    func pairingReady(_ client: GalopinClient, since: Int) async -> Bool {
        guard let record = connected, !record.takenOver else { return true }
        let directory = record.directory
        let shape = PairingStamp.shape(directory), digest = PairingStamp.digest(directory)
        guard let seen = record.seen else {
            readDigest = digest
            update { $0.seen = shape }
            return true
        }
        let remade = seen != shape
        // galopin writes the file again when it renews its tokens: only the account is asked then.
        guard remade || (readDigest != nil && readDigest != digest) else {
            readDigest = digest
            return true
        }
        let mine = epoch
        readPairing()
        readCoding()
        let file = directory + "/credentials.json"
        let elsewhere = await signedInElsewhere(file)
        guard mine == epoch, since == stops, self.client === client, connected?.directory == directory else { return false }
        if elsewhere {
            forgetOtherAccounts()
            return false
        }
        if remade {
            // Whose it is, the server shows: until then it shares no folder, as a new pairing.
            do { try PairingBackup.holdSharesForPairing(directory) } catch {
                problem = .other
                run = .off
                return false
            }
            update { $0.unverified = true }
            coding.confirmation = .unknown
            unlistedSince = nil
            link.reset()
            await readFolders()
            guard mine == epoch, since == stops, self.client === client else { return false }
            if codingAgents, let engine = missingEngine(Pairing.Credentials.read(file)?.engine) {
                guard await installBeforeStart(engine, since: since) else { return false }
                guard self.client === client else { return false }
            }
        }
        readDigest = PairingStamp.digest(directory)
        update { $0.seen = shape }
        changed()
        return true
    }

    /// The folder holds another account's sign-in: set aside, as after a connection signed in as
    /// someone else.
    private func forgetOtherAccounts() {
        guard let record = connected else { return }
        poll?.cancel()
        retire()
        run = .off
        var failed = false
        do {
            try setAsideCredentials(record)
            try PairingBackup.releaseShares(record.directory)
        } catch { failed = true }
        drop()
        existing = nil
        checked = true
        problem = failed ? .other : .otherAccount
        changed()
    }

    /// Installs the engine a pairing names before it is started, with its progress shown.
    private func installBeforeStart(_ engine: String, since: Int) async -> Bool {
        let name = ComputerCoding.name(engine)
        if engineInstall != nil {
            run = .failed("An engine is being installed. The connection starts when \(name) is installed.")
            return false
        }
        let mine = epoch
        run = .starting
        installingForStart = true
        readEngines()
        changed()
        let failure = await install(engine)
        guard mine == epoch else { return false }
        installingForStart = false
        guard since == stops else { return false }
        if failure == nil, ownCopy(engine) != nil { return true }
        let why = failure ?? "\(name) is not installed. Install it under Coding engines."
        if failure != nil { problem = .engine(why) }
        run = .failed(why)
        changed()
        return false
    }
}

/// What tells that a pairing was made again.
enum PairingStamp {
    /// What names it, without its tokens (a hash).
    static func shape(_ directory: String) -> String {
        let file = directory + "/credentials.json"
        let c = Pairing.Credentials.read(file)
        let parts = [c?.cerea, c?.issuer, c?.clientID, c?.mode, c?.engine, Pairing.machineID(credentialsFile: file)]
        return Digest256.hex(of: Data(parts.map { $0 ?? "" }.joined(separator: "\n").utf8))
    }

    /// The files as they are, tokens included (a hash, kept in memory only).
    static func digest(_ directory: String) -> String {
        var data = (try? Data(contentsOf: URL(fileURLWithPath: directory + "/credentials.json"))) ?? Data()
        data.append(Data((Pairing.machineID(credentialsFile: directory + "/credentials.json") ?? "").utf8))
        return Digest256.hex(of: data)
    }
}
#endif
