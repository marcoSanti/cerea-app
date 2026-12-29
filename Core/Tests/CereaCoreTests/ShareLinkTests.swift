#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class ShareLinkTests: APITestCase {
    private let sent = Asked()

    private nonisolated static func link(audience: String = "signed_in", version: Int = 1, expires: String? = nil) -> String {
        var link: [String: Any] = ["id": "s1", "title": "Plan", "type": "markdown", "artifactId": "plan", "version": version,
                                   "conversationId": "a", "source": "conversation", "audience": audience, "status": "active",
                                   "views": 0]
        if let expires { link["expiresAt"] = expires }
        return object(link)
    }

    private func model() -> ShareLinkModel {
        ShareLinkModel(PageContext(client: client, engine: nil), target: ShareTarget(
            .artifact(conversation: "a", identifier: "plan", version: 2, latest: 2), title: "Plan"))
    }

    private func serve(existing: String? = nil) {
        routes { [sent] r in
            if r.route == "/shares", r.method == "GET" {
                return .json(#"{"enabled":true,"items":[\#(existing ?? "")]}"#)
            }
            guard r.route.hasPrefix("/shares") else { return nil }
            sent.add(["method": r.method, "route": r.route, "body": r.body])
            if r.method == "DELETE" { return FakeCerea.Reply(status: 204) }
            return .json(#"{"share":\#(Self.link()),"url":"/s/token123","onAppOrigin":true}"#, status: r.method == "POST" ? 201 : 200)
        }
    }

    func testALinkIsMadeWithTheChosenAudienceAndEndAndItsAddressIsWhole() async throws {
        serve()
        let model = model()
        await model.load()
        XCTAssertNil(model.existing)
        await model.setAudience("anyone")
        await model.setExpiry(nil)
        XCTAssertNil(sent.last)
        await model.create()
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data((sent.last?["body"] ?? "").utf8)) as? [String: Any])
        XCTAssertEqual(body["kind"] as? String, "artifact")
        XCTAssertEqual(body["identifier"] as? String, "plan")
        XCTAssertEqual(body["version"] as? Int, 2)
        XCTAssertEqual(body["audience"] as? String, "anyone")
        XCTAssertTrue(body["expiryDays"] is NSNull)
        XCTAssertEqual(model.address?.path.hasSuffix("/s/token123"), true)
        XCTAssertEqual(model.address?.host, client.session.server.host)
        XCTAssertEqual(model.existing?.id, "s1")
    }

    func testAnExistingLinkIsManagedNotMadeAgain() async throws {
        serve(existing: Self.link(version: 1))
        let model = model()
        await model.load()
        XCTAssertEqual(model.existing?.id, "s1")
        XCTAssertTrue(model.behind)
        XCTAssertEqual(model.otherVersion, 1)
        await model.create()
        XCTAssertNil(sent.last)
        await model.updateToLatest()
        XCTAssertEqual(sent.last?["method"], "PATCH")
        XCTAssertEqual(sent.last?["body"], #"{"toLatest":true}"#)
        XCTAssertEqual(model.note, .updated)
        await model.setExpiry(nil)
        XCTAssertEqual(sent.last?["body"], #"{"expiryDays":null}"#)
        await model.revoke()
        XCTAssertEqual(sent.last?["method"], "DELETE")
        XCTAssertNil(model.existing)
        XCTAssertNil(model.address)
        XCTAssertEqual(model.note, .revoked)
    }

    func testTheShownEndIsTheNearestPeriodStillAhead() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = model()
        for (days, shown) in [(2.0, 7), (20.0, 30), (80.0, 90)] {
            let ends = ISO8601DateFormatter().string(from: now.addingTimeInterval(days * 86_400))
            let link = try JSONDecoder().decode(SharedLink.self, from: Data(Self.link(expires: ends).utf8))
            model.fill(existing: link)
            XCTAssertEqual(model.shownExpiry(now: now), shown)
        }
        model.fill(existing: try JSONDecoder().decode(SharedLink.self, from: Data(Self.link().utf8)))
        XCTAssertNil(model.shownExpiry(now: now))
    }

    func testWhereSharingIsOffNoLinkIsMade() async throws {
        routes { r in r.route == "/shares" ? .json(#"{"enabled":false,"items":[]}"#) : nil }
        let model = model()
        await model.load()
        XCTAssertFalse(model.enabled)
        await model.create()
        XCTAssertNil(model.existing)
    }
}
#endif
