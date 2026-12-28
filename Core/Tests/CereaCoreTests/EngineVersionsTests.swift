#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// "Update" is offered only for a goose or Vibe that is not the one galopin installs.
final class EngineVersionsTests: XCTestCase {
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "engines-" + UUID().uuidString
        try write(#"{"goose":"1.63.0","vibe":"3.2.9","vibeLock":"abc"}"#, "app/engine-pins.json")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func write(_ text: String, _ path: String, mode: Int = 0o600) throws {
        let file = URL(fileURLWithPath: root + "/" + path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    private func goose(_ says: String) throws {
        try write("#!/bin/sh\necho asked >> '\(root)/asked'\n\(says)\n", "support/bin/galopin-goose/goose", mode: 0o700)
    }

    private func vibe(_ version: String, lock: String?) throws {
        let venv = "support/bin/galopin-vibe/venv"
        try? FileManager.default.removeItem(atPath: root + "/" + venv)
        try write("x", venv + "/bin/python", mode: 0o700)
        try write("x", venv + "/lib/python3.12/site-packages/mistral_vibe-\(version).dist-info/METADATA")
        if let lock { try write(lock + "\n", venv + "/.galopin-lock-sha256") }
    }

    @MainActor private func engine() -> ComputerEngine {
        ComputerEngine(environment: ComputerEnvironment(
            bundledGalopin: root + "/app/galopin", bundledNode: root + "/app/node", supportDirectory: root + "/support",
            homeDirectory: root + "/home", processEnvironment: ["PATH": "/usr/bin:/bin", "HOME": root + "/home"],
            isMac: false, openBrowser: { _ in }))
    }

    @MainActor private func read(_ id: String, _ e: ComputerEngine) async throws -> ComputerCoding.Engine {
        e.readEngines()
        for _ in 0..<500 where e.engineVersionsAsked.count != e.engineVersions.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return try XCTUnwrap(e.coding.engines.first { $0.id == id })
    }

    @MainActor func testGooseIsAskedOnceAndOffersOnlyAnotherVersion() async throws {
        let e = engine()
        try goose("echo ' 1.63.0'")
        e.readEngines()
        XCTAssertNil(e.coding.engines.first { $0.id == "goose" }?.update, "nothing is offered before it is known")
        var goose = try await read("goose", e)
        XCTAssertEqual(goose.version, "1.63.0")
        XCTAssertNil(goose.update)
        goose = try await read("goose", e)
        XCTAssertEqual(try String(contentsOfFile: root + "/asked", encoding: .utf8), "asked\n")
        try self.goose("echo 'goose 1.9.0'")
        goose = try await read("goose", e)
        XCTAssertEqual(goose.version, "1.9.0")
        XCTAssertEqual(goose.update, "1.63.0")
        // One that doesn't run can be installed again.
        try self.goose("exit 1 # broken")
        goose = try await read("goose", e)
        XCTAssertNil(goose.version)
        XCTAssertEqual(goose.update, "1.63.0")
    }

    @MainActor func testVibeIsReadFromItsPackageAndItsLock() async throws {
        let e = engine()
        for (version, lock, update) in [("3.2.9", "abc", nil), ("3.2.9", nil, nil), ("3.2.9", "old", "3.2.9"),
                                        ("3.1.3", "abc", "3.2.9")] as [(String, String?, String?)] {
            try vibe(version, lock: lock)
            let vibe = try await read("vibe", e)
            XCTAssertTrue(vibe.installed)
            XCTAssertEqual(vibe.version, version)
            XCTAssertEqual(vibe.update, update, "\(version) \(lock ?? "none")")
        }
    }

    @MainActor func testWithoutPinsAnUpdateStaysPossible() async throws {
        try FileManager.default.removeItem(atPath: root + "/app/engine-pins.json")
        try vibe("3.2.9", lock: "abc")
        let vibe = try await read("vibe", engine())
        XCTAssertEqual(vibe.update, "")
    }
}
#endif
