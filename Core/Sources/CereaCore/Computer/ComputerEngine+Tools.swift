#if os(macOS) || os(Linux)
import Foundation

/// Coding tools on this computer, opened through Cerea in a terminal (`galopin launch`), with the
/// pairing that has coding agents and whose model gateway they are billed by. The user's own
/// commands are never replaced.
extension ComputerEngine {
    func readTools() {
        coding.tools = ComputerCoding.toolIDs.map { id in
            .init(id: id, name: ComputerCoding.name(id),
                  installed: findProgram(id) != nil || (GalopinArguments.ownEngines.contains(id) && ownCopy(id) != nil))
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

    /// Vibe's own sign-in, with the app's copy: galopin has none.
    public func signInToMistral() {
        guard connected != nil, coding.ownPlan == true, hasVibeSignIn else {
            return
        }
        problem = nil
        let script = try? terminalScript("mistral-sign-in", "exec \(Self.quoted(vibeProgram)) --setup")
        if let script, env.openTerminal?(script) == true {
            // Said by the terminal that opened.
        } else {
            problem = .tool("Terminal couldn't be opened.")
        }
        changed()
    }

    /// Earlier builds could put a command of the same name before `claude` or `opencode`
    /// ("Always use Cerea"). They are gone from the app's own folder at the next start, whichever
    /// pairing they were for, so the names run the user's own programs again.
    static func removeOldCommands(support: String) {
        let shims = support + "/shims"
        for id in ComputerCoding.toolIDs {
            for file in ["\(shims)/\(id)-galopin", "\(shims)/galopin-shims/\(id)"] {
                // Only what `galopin setup` wrote.
                guard let text = try? String(contentsOfFile: file, encoding: .utf8),
                      text.contains("# galopin-setup: \(id)") else { continue }
                try? FileManager.default.removeItem(atPath: file)
            }
        }
        // Only when empty.
        rmdir(shims + "/galopin-shims")
    }
}
#endif
