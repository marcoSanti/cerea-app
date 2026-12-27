#if os(macOS) || os(Linux)
import Foundation

/// Coding tools on this computer: one opened through Cerea in a terminal (`galopin launch`), or set
/// up so that typing its name goes through Cerea (`galopin setup --default`). Both use the pairing
/// with coding agents, whose model gateway they are billed by.
extension ComputerEngine {
    func readTools() {
        let credentials = connected.map { $0.directory + "/credentials.json" }
        coding.tools = ComputerCoding.toolIDs.map { id in
            // Only a command of this pairing counts as set up.
            let shim = (try? String(contentsOfFile: shimsDirectory + "/" + id, encoding: .utf8)) ?? ""
            return .init(id: id, name: ComputerCoding.name(id),
                         installed: findProgram(id) != nil || (GalopinArguments.ownEngines.contains(id) && ownCopy(id) != nil),
                         byDefault: credentials.map { shim.contains("--creds " + Self.quoted($0)) } ?? false)
        }
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public func launchTool(_ id: String, folder: String) {
        guard ComputerCoding.toolIDs.contains(id), codingAgents, let record = connected, let binaries else { return }
        problem = nil
        var isDirectory: ObjCBool = false
        guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            problem = .tool("The folder is not there.")
            return changed()
        }
        let script = try? launchScript(id, folder: folder, record: record, node: binaries.node, galopin: binaries.galopin)
        if let script, env.openTerminal?(script) == true {
            // Said by the terminal that opened.
        } else {
            problem = .tool("Terminal couldn't be opened.")
        }
        changed()
    }

    /// No tokens: galopin reads them from its own file.
    private func launchScript(_ id: String, folder: String, record: ComputerChoices.Record, node: String,
                              galopin: String) throws -> URL {
        try terminalScript(id, """
        export CEREA_DESKTOP_APP=1
        export GALOPIN_INSTALL_DIR=\(Self.quoted(env.supportDirectory + "/shims"))
        export GALOPIN_NODE_DIR=\(Self.quoted(node))
        export PATH="$PATH":\(Self.quoted(node))
        cd \(Self.quoted(folder)) || exit 1
        exec \(Self.quoted(galopin)) launch \(id) --creds \(Self.quoted(record.directory + "/credentials.json"))
        """)
    }

    /// A script a terminal runs once; it takes itself away first.
    private func terminalScript(_ name: String, _ body: String) throws -> URL {
        let directory = env.supportDirectory + "/launch"
        try StableCopy.ensurePrivateDirectory(directory)
        // Left by a terminal that never ran them. A newer one may still be on its way there.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where name.hasSuffix(".command") {
            let path = directory + "/" + name
            let written = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
            if let written, Date().timeIntervalSince(written) < 60 { continue }
            try? FileManager.default.removeItem(atPath: path)
        }
        let path = directory + "/" + name + "-" + UUID().uuidString.prefix(8) + ".command"
        let script = "#!/bin/sh\nunlink \(Self.quoted(path))\n" + body + "\n"
        guard FileManager.default.createFile(atPath: path, contents: Data(script.utf8),
                                             attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return URL(fileURLWithPath: path)
    }

    /// What `venv/bin/vibe` does, without its scripts' interpreter lines: with an older uv they
    /// name the folder the environment was built in, which is gone. The app server is told apart.
    static let vibeStart = "import sys; from vibe.cli.launcher import exec_rust_cli; "
        + "exec_rust_cli(sys.argv[1:], app_server_cmd=[sys.executable, \"-I\", sys.prefix + \"/bin/vibe-app-server\"])"

    /// Vibe's own sign-in, with the app's copy: galopin has none.
    public func signInToMistral() {
        guard connected != nil, coding.ownPlan == true, hasVibeSignIn else {
            return
        }
        problem = nil
        // -I: nothing in the terminal's folder or environment is imported in Vibe's place.
        let script = try? terminalScript("mistral-sign-in",
                                         "exec \(Self.quoted(vibeVenv + "/bin/python")) -I -c \(Self.quoted(Self.vibeStart)) --setup")
        if let script, env.openTerminal?(script) == true {
            // Said by the terminal that opened.
        } else {
            problem = .tool("Terminal couldn't be opened.")
        }
        changed()
    }

    public func setToolDefault(_ id: String, _ on: Bool) {
        guard ComputerCoding.toolIDs.contains(id), connected != nil, codingAgents || !on else { return }
        problem = nil
        enqueue { [weak self] in await self?.setUp(id, on) }
    }

    private func setUp(_ id: String, _ on: Bool) async {
        let mine = epoch
        guard let record = connected, let client = client(for: record) else { return }
        let arguments = ["setup", id, on ? "--default" : "--remove"]
        let result = await offMain { client.exec(arguments, timeout: 60) }
        guard mine == epoch else { return }
        if result.code != 0 {
            problem = .tool(log.redact(result.failureReason))
        } else if on && !useOwnPairing(id, credentials: record.directory + "/credentials.json") {
            // Without it the command would use another pairing: not left in place.
            _ = await offMain { client.exec(["setup", id, "--remove"], timeout: 60) }
            guard mine == epoch else { return }
            problem = .tool("The command could not be written.")
        }
        readTools()
    }

    /// galopin writes the commands for its own default folder; this app's pairing is elsewhere.
    private func useOwnPairing(_ id: String, credentials: String) -> Bool {
        let files = [env.supportDirectory + "/shims/" + id + "-galopin", shimsDirectory + "/" + id]
        for file in files {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return false }
            let plain = "' launch \(id) -- "
            guard text.contains(plain) else { return false }
            let ours = text.replacingOccurrences(of: plain, with: "' launch \(id) --creds \(Self.quoted(credentials)) -- ")
            // In place: the file keeps its permissions.
            guard (try? ours.write(toFile: file, atomically: false, encoding: .utf8)) != nil else { return false }
        }
        return true
    }

    /// The same for a pairing that is let go: its file may be gone already, so the commands are
    /// found by its path, and removing them needs none.
    func removeToolDefaultsLater(of record: ComputerChoices.Record) {
        guard let binaries else { return }
        let named = "--creds " + Self.quoted(record.directory + "/credentials.json")
        let set = ComputerCoding.toolIDs.filter {
            (try? String(contentsOfFile: shimsDirectory + "/" + $0, encoding: .utf8))?.contains(named) == true
        }
        guard !set.isEmpty else { return }
        let home = home(record.directory, takenOver: record.takenOver)
        let remover = GalopinClient(executable: binaries.galopin, home: home,
                                    environment: withToolDirectories(home.environment(base: env.processEnvironment,
                                                                                      nodeBinDirectory: binaries.node)),
                                    onLine: { [log] line in log?.add(line) })
        enqueue(busy: false) { [weak self] in
            guard let self else { return }
            _ = await offMain { set.map { remover.exec(["setup", $0, "--remove"], timeout: 60) } }
            readTools()
        }
    }

    /// The commands set up for this pairing go when it can no longer serve them.
    func removeToolDefaults() async {
        readTools()
        let set = coding.tools.filter(\.byDefault).map(\.id)
        guard !set.isEmpty, let record = connected, let client = client(for: record) else { return }
        _ = await offMain { set.map { client.exec(["setup", $0, "--remove"], timeout: 60) } }
        readTools()
    }
}
#endif
