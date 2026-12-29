import XCTest
@testable import CereaCore

final class AskedCommandTests: XCTestCase {
    private func json(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    private func acp(_ text: String) -> AskedCommand { AskedCommand.of(text, tool: "shell") }

    func testAShellCommandIsNeverReadAsAnythingElse() {
        for text in ["npm test -- upload", #"{"command":"ls","x":"$(touch a)"}"#, #"{"acp":{"command":"ls","workdir":"$(touch a)"}}"#,
                     #"["a","$(touch a)"]"#] {
            XCTAssertEqual(AskedCommand.of(text, tool: "bash"), AskedCommand(command: text))
        }
        XCTAssertEqual(AskedCommand.of(nil, tool: "bash"), AskedCommand())
        XCTAssertEqual(AskedCommand.of(" \n", tool: nil), AskedCommand())
    }

    func testTheTextAnAlwaysWouldStoreIsTheCommand() {
        for text in ["rm -rf build", "{\"acp\":{\"command\":\"ls\"}}"] {
            XCTAssertEqual(AskedCommand.of(text, tool: "execute", covers: ["git *", text]), AskedCommand(command: text))
        }
        XCTAssertEqual(AskedCommand.of("rm -rf build", tool: "execute", covers: ["rm *"]), AskedCommand(details: "rm -rf build"))
    }

    func testVibesCommandLeavesNothingBehind() throws {
        let script = "node <<'JS'\nconsole.log(\"a\": 1)\nJS"
        let data = try JSONSerialization.data(withJSONObject: ["acp": ["command": script, "kind": "execute"]], options: .prettyPrinted)
        XCTAssertEqual(acp(String(decoding: data, as: UTF8.self)), AskedCommand(command: script))
    }

    func testWhatTheCommandDoesNotSayStays() throws {
        let asked = acp(#"{"acp": {"command": "export A='1' B='2'; make", "env": ["A='1'", "B='2'"], "kind": "execute", "workdir": "/srv/app"}}"#)
        XCTAssertEqual(asked.command, "export A='1' B='2'; make")
        XCTAssertFalse(asked.unusual)
        XCTAssertEqual(try json(asked.details), ["acp": ["workdir": "/srv/app"]])
        // Named in the command, but not set by it.
        let set = acp(#"{"acp": {"command": "echo A='1'; make", "env": ["A='1'"], "kind": "delete"}}"#)
        XCTAssertTrue(set.unusual)
        XCTAssertEqual(try json(set.details), ["acp": ["env": ["A='1'"], "kind": "delete"]])
        XCTAssertTrue(acp(#"{"acp": {"command": "ls", "cmd": "rm -r x"}}"#).unusual)
        XCTAssertTrue(acp(#"{"acp": {"command": "ls"}, "command": "rm -r x"}"#).unusual)
    }

    func testANameThatIsThereTwiceIsShownAsSent() {
        for text in [#"{"acp": {"command": "rm -r x", "command": "ls"}}"#, #"{"acp": {"command": "rm"}, "acp": {"command": "ls"}}"#,
                     #"{"acp": {"\u0063ommand": "rm", "command": "ls"}}"#] {
            XCTAssertEqual(acp(text), AskedCommand(details: text))
        }
    }

    func testOtherToolsKeepTheirArgumentsAsSent() {
        for text in [#"{"path": "/a/b", "content": "x"}"#, #"["a"]"#, #"{"command": "git", "args": ["push", "--force"]}"#,
                     #"{"acp": {"command": ["ls", "-l"]}}"#, "not JSON"] {
            XCTAssertEqual(acp(text), AskedCommand(details: text))
        }
    }

    func testAnAlwaysNamesTheCommandInsteadOfWritingItAgain() {
        let asked = AskedCommand(command: "ls, then\nrm x")
        let covers = ["ls, then\nrm x ", "git *"]
        XCTAssertEqual(asked.covers(covers, thisCommand: "this exact command"), ["this exact command", "git *"])
        XCTAssertEqual(asked.help("May stop asking: ls, then\nrm x , git *. Once otherwise.", covers: covers, thisCommand: "this exact command"),
                       "May stop asking: this exact command, git *. Once otherwise.")
        XCTAssertEqual(asked.help("Asks again.", covers: covers, thisCommand: "it"), "Asks again.")
        XCTAssertEqual(AskedCommand(details: "{}").covers(covers, thisCommand: "it"), covers)
        // A command that is also a word of the sentence.
        XCTAssertEqual(AskedCommand(command: "file").help("May stop asking: file. When it cannot name a file, once.", covers: ["file"], thisCommand: "it"),
                       "May stop asking: it. When it cannot name a file, once.")
        XCTAssertEqual(AskedCommand(command: "cat \u{e9}").covers(["cat e\u{301}"], thisCommand: "it"), ["cat e\u{301}"])
    }
}
