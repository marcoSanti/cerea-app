import XCTest
@testable import CereaCore

final class AppLinkTests: XCTestCase {
    private let server = URL(string: "https://chat.example.org/chat")!

    private func parse(_ text: String) -> Result<AppLink, AppLink.Problem> {
        AppLink.parse(URL(string: text)!, server: server)
    }

    func testLinksOfTheSignedInServerOnly() {
        XCTAssertEqual(parse("cerea://chat.example.org/chat/conversation/abc"), .success(.chat("abc", artifact: nil)))
        XCTAssertEqual(parse("cerea://CHAT.example.org:443/chat/projects/p1"), .success(.project("p1")))
        XCTAssertEqual(parse("cerea://other.example.org/chat/conversation/abc"), .failure(.otherServer))
        XCTAssertEqual(parse("cerea://chat.example.org:8443/chat/conversation/abc"), .failure(.otherServer))
        XCTAssertEqual(parse("cerea://chat.example.org/conversation/abc"), .failure(.otherServer))
        XCTAssertEqual(parse("https://chat.example.org/chat/conversation/abc"), .failure(.unknown))
        XCTAssertEqual(parse("cerea://u@chat.example.org/chat/"), .failure(.unknown))
        XCTAssertEqual(parse("cerea://chat.example.org/chat/settings/application"), .failure(.unknown))
        XCTAssertEqual(parse("cerea://chat.example.org/chat/conversation/%2E%2E"), .failure(.unknown))
    }

    func testEveryKindComesBackFromItsWebAddress() throws {
        let links: [AppLink] = [.chat("c1", artifact: "plan"), .project("p1"), .model("vendor/name"),
                                .resources(.memory), .resources(.knowledge, item: "kb1"), .assistant("custom:9"),
                                .chat("c1", artifact: nil, leaf: "m2"), .model("vendor/name", prompt: "a + b"),
                                .newChat(prompt: "1+1", model: "vendor/name"), .session(computer: "d1", agent: "a1"),
                                .newChat(prompt: "Say hello & goodbye")]
        for link in links {
            let web = try XCTUnwrap(link.webURL(server: server))
            XCTAssertEqual(web.scheme, "https")
            let own = try XCTUnwrap(URL(string: "cerea" + web.absoluteString.dropFirst("https".count)))
            XCTAssertEqual(AppLink.parse(own, server: server), .success(link))
        }
    }

    func testTextIsCutAndCleaned() {
        XCTAssertEqual(parse("cerea://chat.example.org/chat/?q=a%00b%1Bc"), .success(.newChat(prompt: "abc")))
        XCTAssertEqual(parse("cerea://chat.example.org/chat"), .success(.newChat(prompt: nil)))
    }

    private func link(_ rest: String) -> Result<AppLink, AppLink.Problem> {
        parse("cerea://chat.example.org/chat" + rest)
    }

    func testBranchModelAndFirstText() {
        XCTAssertEqual(link("/conversation/c1?leafId=m7"), .success(.chat("c1", artifact: nil, leaf: "m7")))
        XCTAssertEqual(link("/?model=vendor%2Fname&q=hello+world"),
                       .success(.newChat(prompt: "hello world", model: "vendor/name")))
        XCTAssertEqual(link("/?model=m1"), .success(.newChat(prompt: nil, model: "m1")))
        // As in the web interface, the model wins over where the link points.
        XCTAssertEqual(link("/conversation/c1?model=m1"), .success(.newChat(prompt: nil, model: "m1")))
        XCTAssertEqual(link("/models/vendor/name"), .success(.model("vendor/name")))
        XCTAssertEqual(link("/models/m1?prompt=a%2Bb"), .success(.model("m1", prompt: "a+b")))
        XCTAssertEqual(link("/models/m1?q=go"), .success(.model("m1", prompt: "go")))
    }

    func testOneItemOfResources() {
        XCTAssertEqual(link("/resources?tab=kb&id=b1"), .success(.resources(.knowledge, item: "b1")))
        XCTAssertEqual(link("/resources?tab=skills&id=s1"), .success(.resources(.skills, item: "s1")))
        XCTAssertEqual(link("/resources?tab=models&id=vendor%2Fname"), .success(.resources(.models, item: "vendor/name")))
        XCTAssertEqual(link("/resources?tab=models&custom=c9"), .success(.assistant("c9")))
        // Connectors and agents have no view of one item.
        XCTAssertEqual(link("/resources?tab=mcp&id=x"), .success(.resources(.connectors)))
        XCTAssertEqual(link("/resources?tab=agents&id=x"), .success(.resources(.agents)))
        XCTAssertEqual(link("/resources"), .success(.resources(.models)))
        XCTAssertEqual(link("/resources?tab=nothing"), .success(.resources(.models)))
        XCTAssertEqual(link("/resources?tab=local&id=x"), .success(.resources(.connectors)))
        XCTAssertEqual(link("/resources?tab=custom&id=c9"), .success(.assistant("c9")))
    }
}
