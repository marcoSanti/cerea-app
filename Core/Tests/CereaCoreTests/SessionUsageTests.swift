#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class SessionUsageTests: APITestCase {
    func testQuotasWithoutFiguresAreShownAndBareFiguresAreNot() async {
        routes { r in
            r.route == "/usage" ? .json(#"{"sections":[{"title":"Quotas","entries":["#
                + #"{"label":"Own","used":1,"limit":2,"unit":"EUR"},"#
                + #"{"label":"Together","unit":"EUR","noFigures":true},"#
                + #"{"label":"Group","unit":"EUR","unknown":true}]},"#
                + #"{"title":"Spending","entries":[{"label":"Month","used":3,"unit":"EUR"}]}]}"#) : nil
        }
        let context = PageContext(client: client, engine: nil)
        context.features["usage"] = true
        let model = SessionUsageModel(context, ref: AgentRef(computer: "c1", agent: "s1"))
        await model.load()
        XCTAssertEqual(model.quotas.map(\.title), ["Quotas"])
        XCTAssertEqual(model.quotas.first?.entries.map(\.label), ["Own", "Together", "Group"])
    }
}
#endif
