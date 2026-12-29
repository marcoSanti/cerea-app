import XCTest
@testable import CereaCore

final class ChoicesTests: EngineTestCase {
    func testApprovalAndKnowledgeOfAChatAreSaved() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        XCTAssertTrue(engine.state.composer.choices.asks)
        engine.setAsks(false)
        XCTAssertFalse(engine.state.composer.choices.asks)
        engine.setKnowledge([.init(id: "kb1", name: "Notes")])
        XCTAssertEqual(engine.state.composer.choices.knowledge.map(\.name), ["Notes"])
    }

    func testChoicesBeforeTheFirstMessageWaitForTheChat() async throws {
        await signIn()
        engine.open(nil)
        engine.setAsks(false)
        XCTAssertFalse(engine.state.composer.choices.asks)
        engine.defaultEffort()
        XCTAssertFalse(engine.state.composer.choices.effortChosen)
    }
}
