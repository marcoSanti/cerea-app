#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class ModelsPageTests: APITestCase {
    private var page: ModelsPageModel!

    override func setUp() async throws {
        try await super.setUp()
        routes { r in
            switch (r.method, r.route) {
            case ("GET", "/models"):
                return .json(#"{"items":[{"id":"a/small","name":"Small","description":"Quick answers","abilities":{"tools":true,"images":false,"reasoning":false}},{"id":"b","name":"Big","abilities":{"tools":false,"images":true,"reasoning":true}}]}"#)
            case ("GET", "/settings"): return .json(#"{"defaultModelId":"b","toolOverrides":{"b":true}}"#)
            case ("GET", "/custom-models"):
                return .json(#"{"items":[{"id":"custom:1","name":"Menu","baseModelId":"gone","systemPrompt":"Plan"}]}"#)
            case ("POST", "/custom-models"):
                if r.body.contains("Menu") {
                    return .json(#"{"code":"invalid_request","detail":"Taken.","fields":["body.name"]}"#, status: 400)
                }
                return .json(#"{"id":"custom:2","name":"Chef","baseModelId":"b","systemPrompt":"Cook"}"#, status: 201)
            case ("DELETE", "/custom-models/custom:1"), ("DELETE", "/custom-models/custom%3A1"):
                return FakeCerea.Reply(status: 204)
            default: return nil
            }
        }
        page = ModelsPageModel(PageContext(client: client, engine: nil))
        await page.load()
    }

    func testSearchAbilitiesAndAGoneBaseModel() throws {
        XCTAssertEqual(page.shown.map(\.id), ["a/small", "b"])
        page.search = "quick SMALL"
        XCTAssertEqual(page.shown.map(\.id), ["a/small"])
        let small = try XCTUnwrap(page.model("a/small")), big = try XCTUnwrap(page.model("b"))
        // Files in a side panel follow the tools unless the user said otherwise.
        XCTAssertTrue(page.may(.artifacts, small))
        XCTAssertFalse(page.may(.artifacts, big))
        XCTAssertTrue(page.may(.tools, big))
        XCTAssertEqual(page.override(.tools, of: big), true)
        XCTAssertNil(page.base(of: page.assistants[0]))
    }

    func testARefusedNameIsSaidAtTheFieldAndTheFormKeepsWhatWasTyped() async throws {
        let form = ResourceForm(page.context, CustomModelDraft(baseModelID: "b"))
        form.value.name = "Menu"
        form.value.instructions = "Cook"
        let first = await form.save { try await CustomModelDraft(page.save($0, id: nil)) }
        XCTAssertFalse(first)
        XCTAssertTrue(form.refused("name"))
        XCTAssertEqual(form.failure?.problem, .server("Taken."))
        XCTAssertTrue(form.dirty)
        form.value.name = "Chef"
        XCTAssertNil(form.failure)
        let second = await form.save { try await CustomModelDraft(page.save($0, id: nil)) }
        XCTAssertTrue(second)
        XCTAssertFalse(form.dirty)
        XCTAssertEqual(page.assistants.map(\.name), ["Chef", "Menu"])
    }

    func testDiscardAndDelete() async throws {
        let form = ResourceForm(page.context, CustomModelDraft(page.assistants[0]))
        form.value.name = "Other"
        form.discard()
        XCTAssertEqual(form.value.name, "Menu")
        await page.delete("custom:1")
        XCTAssertNil(page.problem)
        XCTAssertTrue(page.assistants.isEmpty)
    }
}
#endif
