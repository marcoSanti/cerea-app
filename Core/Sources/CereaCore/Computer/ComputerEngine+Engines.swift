#if os(macOS) || os(Linux)
import Foundation

/// The coding engines: which are there, and installing goose and Vibe with `galopin engine install`.
extension ComputerEngine {
    func findProgram(_ name: String) -> String? {
        ProgramSearch.find(name, in: ProgramSearch.directories(path: env.processEnvironment["PATH"],
                                                              more: env.toolDirectories, without: [shimsDirectory]))
    }

    /// galopin's own copy of goose or Vibe, beside the galopin the app runs: the only one a
    /// paired computer runs.
    func ownCopy(_ engine: String) -> String? {
        let bin = env.supportDirectory + "/bin"
        let path = engine == "goose" ? bin + "/galopin-goose/goose"
            : engine == "vibe" ? bin + "/galopin-vibe/venv/bin/python" : nil
        return path.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    func readEngines() {
        coding.engines = ComputerCoding.engineIDs.map { id in
            let own = GalopinArguments.ownEngines.contains(id)
            let before = coding.engines.first { $0.id == id }
            let program = own ? ownCopy(id) : findProgram(id)
            let (version, known) = program.map { self.version(id, program: $0) } ?? (nil, true)
            return .init(id: id, name: ComputerCoding.name(id), installed: program != nil, installable: own,
                         working: before?.working, note: before?.note,
                         elsewhere: own && program == nil ? findProgram(id) : nil, version: version,
                         update: own && known ? program.flatMap { update(id, program: $0, version: version) } : nil)
        }
    }

    /// What is installed, and whether that is known yet: an engine that has to be asked answers later.
    private func version(_ engine: String, program: String) -> (String?, known: Bool) {
        if engine == "vibe" { return (EngineVersions.vibe(python: program), true) }
        guard let stamp = EngineVersions.stamp(program) else { return (nil, true) }
        if let asked = engineVersions[stamp] { return (asked, true) }
        guard engineVersionsAsked.insert(stamp).inserted else { return (nil, false) }
        let environment = withToolDirectories(env.processEnvironment)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await offMain { EngineVersions.ask(program, environment: environment) }
            engineVersions[stamp] = .some(found)
            guard !closed else { return }
            readEngines()
            changed()
        }
        return (nil, false)
    }

    /// The version Cerea would install instead; nil when the one that is there is that one. A copy that
    /// doesn't say its version can be installed again.
    private func update(_ engine: String, program: String, version: String?) -> String? {
        let pins = EnginePins.read(besides: env.bundledNode)
        guard let pinned = pins?.version(engine) else { return "" }
        if version != pinned { return pinned }
        if engine == "vibe", let lock = pins?.vibeLock, let built = EngineVersions.vibeLock(python: program), built != lock {
            return pinned
        }
        return nil
    }

    /// Runs `galopin engine install`, telling its last line. Returns why it failed, in words for
    /// the user; nil when it worked or was stopped.
    func install(_ engine: String) async -> String? {
        guard let binaries, engineInstall == nil else { return nil }
        let mine = epoch
        let home = GalopinHome(support: env.supportDirectory)
        let link = EngineLines { [weak self] line in
            Task { @MainActor [weak self] in self?.installing(engine, line: line, epoch: mine) }
        }
        let installer = GalopinClient(executable: binaries.galopin, home: home,
                                      environment: withToolDirectories(home.environment(base: env.processEnvironment,
                                                                                        nodeBinDirectory: binaries.node)),
                                      onLine: { [log] line in log?.add(line); link.received(line) })
        engineInstall = installer
        installing(engine, line: "", epoch: mine)
        let result = await offMain {
            installer.exec(GalopinArguments.engineInstall(engine), timeout: 1800)
        }
        guard mine == epoch else { return nil }
        let stopped = installer.isShutDown
        if engineInstall === installer { engineInstall = nil }
        readEngines()
        finished(engine, note: !stopped && result.code == 0 ? link.last : nil)
        readEngines()
        if stopped || result.code == 0 { return nil }
        return "\(ComputerCoding.name(engine)) could not be installed. " + log.redact(Self.installFailure(result))
    }

    /// galopin's own words, or what they come to.
    static func installFailure(_ result: RunResult) -> String {
        if result.timedOut { return "It took more than half an hour and was stopped." }
        let said = result.failureReason
        let lower = said.lowercased()
        if lower.contains("needs uv") {
            return "Mistral Vibe needs the program uv. Install it from docs.astral.sh/uv, then try again."
        }
        // Vibe's own parts are published for Apple silicon only (seen on an Intel Mac, 2026-12-27).
        if lower.contains("no solution found") && lower.contains("no usable wheels") {
            return "Mistral Vibe has no version for this Mac's processor. Choose opencode or goose."
        }
        if lower.contains("no space left") { return "There is not enough free space on this Mac." }
        if lower.contains("checksum mismatch") { return "The download did not match what was expected, so it was not installed. Try again." }
        if lower.contains("could not download") || lower.contains("download stalled") || lower.contains("no such host")
            || lower.contains("connection refused") || lower.contains("network is unreachable") {
            return "The download did not work. Check your internet connection, then try again."
        }
        return said
    }

    private func installing(_ engine: String, line: String, epoch mine: Int) {
        guard mine == epoch, engineInstall != nil, let i = coding.engines.firstIndex(where: { $0.id == engine }) else { return }
        coding.engines[i].working = line
        coding.engines[i].note = nil
        if case .installing = coding.switching { coding.switching = .installing(engine: engine, line: line) }
        if takeOverInstall != nil { takeOverInstall = .init(engine: engine, line: line) }
        changed()
    }

    private func finished(_ engine: String, note: String?) {
        guard let i = coding.engines.firstIndex(where: { $0.id == engine }) else { return }
        coding.engines[i].working = nil
        coding.engines[i].note = note
        changed()
    }

    public func installEngine(_ id: String) {
        guard GalopinArguments.ownEngines.contains(id), engineInstall == nil, coding.switching == nil, connected != nil else { return }
        problem = nil
        let mine = epoch
        Task { @MainActor [weak self] in
            guard let self else { return }
            let failure = await install(id)
            // Asked again, also where the file stayed the same.
            engineVersions = [:]; engineVersionsAsked = []
            readEngines()
            guard mine == epoch else { return }
            if let failure { problem = .engine(failure) }
            // Coding agents that stopped for want of this engine are tried again.
            if failure == nil, case .failed = run { start() }
            changed()
        }
    }

    public func stopEngineInstall() {
        engineStops += 1
        endInstall()
        changed()
    }
}

/// The last line of an install, without the "$ galopin …" line of the command itself.
private final class EngineLines: @unchecked Sendable {
    private let lock = NSLock()
    private var line = ""
    private let tell: @Sendable (String) -> Void

    init(_ tell: @escaping @Sendable (String) -> Void) { self.tell = tell }

    var last: String? { lock.lock(); defer { lock.unlock() }; return line.isEmpty ? nil : line }

    func received(_ new: String) {
        if new.hasPrefix("$ ") { return }
        lock.lock(); line = new; lock.unlock()
        tell(new)
    }
}
#endif
