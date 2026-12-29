import XCTest
@testable import CereaCore

final class ModelPickingTests: XCTestCase {
    private let many = (1...14).map { "m\($0)" }

    func testAShortCatalogueIsListedWholeWithTheChosenAndRecentFirst() {
        XCTAssertEqual(ModelPicking.shortList(["a", "b", "c", "d"], current: "c", recent: ["d", "gone", "c"]),
                       ["c", "d", "a", "b"])
    }

    func testALongOneShowsAtMostSixOfChosenAndRecent() {
        XCTAssertEqual(ModelPicking.shortList(many, current: "m9", recent: []), ["m9"])
        XCTAssertEqual(ModelPicking.shortList(many, current: "m9",
                                              recent: ["m1", "m2", "m9", "m3", "m4", "m5", "m6", "m7"]),
                       ["m9", "m1", "m2", "m3", "m4", "m5"])
        XCTAssertEqual(ModelPicking.shortList(many, current: nil, recent: []), [])
    }

    func testEveryWordOfASearchMustBeThere() {
        let fields = ["org/swift-mini", "Swift Mini", "A small quick modèle"]
        XCTAssertTrue(ModelPicking.matches("", in: fields))
        XCTAssertTrue(ModelPicking.matches("mini MODELE", in: fields))
        XCTAssertFalse(ModelPicking.matches("mini large", in: fields))
    }

    func testAPickGoesToTheFrontOnce() {
        XCTAssertEqual(ModelPicking.withRecent(["a", "b"], "b"), ["b", "a"])
        XCTAssertEqual(ModelPicking.withRecent(["1", "2", "3", "4", "5", "6"], "7"), ["7", "1", "2", "3", "4", "5"])
    }
}
