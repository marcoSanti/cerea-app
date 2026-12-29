#if os(macOS) || os(Linux)
import Foundation

/// The goose and Vibe that the bundled galopin installs. `scripts/bundle-deps.sh` writes them down from
/// the same commit of Cerea, beside Node.
struct EnginePins: Codable, Equatable, Sendable {
    var goose: String?
    var vibe: String?
    /// The SHA-256 of Vibe's lock: galopin installs again when it moved under the same version.
    var vibeLock: String?

    static func read(besides node: String?) -> EnginePins? {
        guard let node else { return nil }
        let file = URL(fileURLWithPath: node).deletingLastPathComponent().appendingPathComponent("engine-pins.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(EnginePins.self, from: $0) }
    }

    func version(_ engine: String) -> String? { engine == "goose" ? goose : engine == "vibe" ? vibe : nil }
}

/// Which version of an engine is installed, asked of the engine once for each file.
enum EngineVersions {
    /// Another file, or the same one written again, is asked again.
    static func stamp(_ program: String) -> String? {
        let path = URL(fileURLWithPath: program).resolvingSymlinksInPath().path
        guard let of = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let changed = (of[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(program)\n\(path)\n\(changed)\n\((of[.size] as? NSNumber)?.int64Value ?? 0)"
    }

    /// Blocks, for as long as galopin would: macOS looks through a new program first. The last word of `--version`, as galopin reads it; nil when it doesn't run.
    static func ask(_ program: String, environment: [String: String]) -> String? {
        let said = Command.run(executable: program, arguments: ["--version"], environment: environment, timeout: 120)
        guard said.code == 0, let last = said.output.split(whereSeparator: \.isWhitespace).last,
              last.first?.isNumber == true || last.first == "v" else { return nil }
        return String(last.first == "v" ? last.dropFirst() : last)
    }

    /// Of the package in Vibe's venv: running it takes a second or more.
    static func vibe(python: String) -> String? {
        let lib = venv(python).appendingPathComponent("lib")
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(atPath: lib.path)) ?? [] where folder.hasPrefix("python") {
            let packages = lib.appendingPathComponent(folder + "/site-packages").path
            for name in (try? files.contentsOfDirectory(atPath: packages)) ?? []
            where name.hasPrefix("mistral_vibe-") && name.hasSuffix(".dist-info") {
                return String(name.dropFirst("mistral_vibe-".count).dropLast(".dist-info".count))
            }
        }
        return nil
    }

    /// The lock that Vibe was built from; nil from an older galopin.
    static func vibeLock(python: String) -> String? {
        (try? String(contentsOf: venv(python).appendingPathComponent(".galopin-lock-sha256"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func venv(_ python: String) -> URL {
        URL(fileURLWithPath: python).deletingLastPathComponent().deletingLastPathComponent()
    }
}
#endif
