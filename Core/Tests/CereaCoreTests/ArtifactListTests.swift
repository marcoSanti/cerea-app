#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class ArtifactListTests: EngineTestCase {
    private let asked = Asked()

    private func serve() {
        fake.set { [chats, asked] server in
            server.routes = { r in
                if r.route == "/artifacts" {
                    asked.add(r.query)
                    if r.query["q"] == "plan" {
                        return .json(#"{"items":[{"kind":"artifact","name":"plan","identifier":"plan","type":"markdown","versionCount":3,"conversationId":"a"}]}"#)
                    }
                    return .json(#"{"items":[{"kind":"agent","name":"x.png","identifier":"/x.png","type":"image/png","agent":{"artifactId":"g","computerId":"c","sessionId":"s"}}]}"#)
                }
                if r.method == "DELETE", r.route == "/conversations/a/artifacts/older-versions" {
                    return .json(#"{"deleted":2,"keptShared":0,"freedFiles":0}"#)
                }
                return chats.handle(r)
            }
        }
    }

    func testSearchingAsksTheServerAndOnlyChatArtifactsArePruned() async throws {
        serve()
        await signIn()
        let model = ArtifactsModel(engine.pages!, projectID: nil)
        await model.load()
        XCTAssertEqual(asked.last?["projectId"], "none")
        let agent = try XCTUnwrap(model.list.items.first)
        XCTAssertFalse(agent.savable)
        XCTAssertFalse(model.canPrune(agent))
        model.input = " plan "
        await model.search()
        XCTAssertEqual(asked.last?["q"], "plan")
        let plan = try XCTUnwrap(model.list.items.first)
        XCTAssertEqual(plan.fileName, "plan.md")
        await model.prune(plan)
        XCTAssertEqual(model.pruned, .init(id: plan.id, deleted: 2, keptShared: 0))
    }

    func testAnAgentsFileIsFetchedFromTheCopyTheServerKeeps() async throws {
        fake.set { [chats] server in
            server.routes = { r in
                if r.route == "/artifacts" {
                    return .json(#"{"items":[{"kind":"agent","name":"out/chart.png","identifier":"/out/chart.png","type":"image/png","versionId":"v2","agent":{"artifactId":"g","computerId":"c","sessionId":"s"}}]}"#)
                }
                if r.route == "/agents/artifacts/g/versions/v2/content" {
                    return FakeCerea.Reply(headers: ["Content-Type: application/octet-stream"], body: Data("png".utf8))
                }
                return chats.handle(r)
            }
        }
        await signIn()
        let model = ArtifactsModel(engine.pages!, projectID: nil)
        await model.load()
        let item = try XCTUnwrap(model.list.items.first)
        XCTAssertTrue(item.savable)
        XCTAssertEqual(item.fileName, "chart.png")
        let url = await model.fetch(item)
        XCTAssertEqual(url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }, "png")
    }
}
#endif
