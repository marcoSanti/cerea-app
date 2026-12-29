import Foundation

/// The mcp.json this app writes: one harmless connector, the reference filesystem server limited to
/// one folder. galopin reads `mcpServers.<name>` with `command` and `args` (agent/internal/mcpconn).
public enum ConnectorsFile {
    public static let name = "cerea-trial-files"
    /// Official package of github.com/modelcontextprotocol/servers. Its own dependencies are
    /// resolved by npm at run time: only this version is pinned. Needs Node 24 or newer.
    public static let package = "@modelcontextprotocol/server-filesystem@2.5.0"

    public static func contents(folder: String) throws -> Data {
        let file: [String: Any] = ["mcpServers": [name: ["command": "npx", "args": ["-y", package, folder]] as [String: Any]]]
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public static func write(to path: String, folder: String) throws {
        try contents(folder: folder).write(to: URL(fileURLWithPath: path), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    /// The tool count from `galopin connectors test`'s last lines (`18 tool(s) offered: …`).
    public static func toolCount(output: String) -> Int? {
        for line in output.split(whereSeparator: \.isNewline) {
            if let r = line.range(of: " tool(s) offered:") { return Int(line[..<r.lowerBound]) }
        }
        return nil
    }
}
