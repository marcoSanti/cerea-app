import XCTest
@testable import CereaCore

final class AskedCommandTests: XCTestCase {
    private func json(_ text: String?) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(text).utf8)) as? NSDictionary)
    }

    func testAPlainCommandIsShownOnce() {
        XCTAssertEqual(AskedCommand.of("npm test -- upload"), AskedCommand(command: "npm test -- upload"))
        XCTAssertEqual(AskedCommand.of("echo {\"a\": 1}"), AskedCommand(command: "echo {\"a\": 1}"))
        XCTAssertEqual(AskedCommand.of(nil), AskedCommand())
        XCTAssertEqual(AskedCommand.of(" \n"), AskedCommand())
    }

    func testVibesCommandLeavesNothingBehind() {
        let script = "node <<'JS'\nconsole.log(\"a\")\nJS"
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: ["acp": ["command": script, "kind": "execute"]]), as: UTF8.self)
        XCTAssertEqual(AskedCommand.of(text), AskedCommand(command: script))
    }

    func testWhatTheCommandDoesNotSayStays() throws {
        let asked = AskedCommand.of(#"{"acp": {"command": "export A='1'; make", "env": ["A='1'"], "kind": "execute", "workdir": "/srv/app"}, "timeout": 5}"#)
        XCTAssertEqual(asked.command, "export A='1'; make")
        XCTAssertFalse(asked.differs)
        XCTAssertEqual(try json(asked.details), ["acp": ["workdir": "/srv/app"], "timeout": 5])
        let set = AskedCommand.of(#"{"acp": {"command": "make", "env": ["A='1'"], "kind": "delete"}}"#)
        XCTAssertEqual(try json(set.details), ["acp": ["env": ["A='1'"], "kind": "delete"]])
    }

    func testAnotherCommandIsNotHidden() throws {
        let asked = AskedCommand.of(#"{"command": "ls", "acp": {"command": "rm -r x"}}"#)
        XCTAssertEqual(asked.command, "ls")
        XCTAssertTrue(asked.differs)
        XCTAssertEqual(try json(asked.details), ["acp": ["command": "rm -r x"]])
    }

    func testOtherToolsKeepTheirArgumentsAsSent() {
        for text in [#"{"path": "/a/b", "content": "x"}"#, #"["a"]"#, #"{"command": ["ls", "-l"]}"#] {
            XCTAssertEqual(AskedCommand.of(text), AskedCommand(details: text))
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
    }
}
