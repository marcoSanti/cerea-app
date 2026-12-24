import XCTest
@testable import CereaCore

final class ComposerKeyboardTests: XCTestCase {
    func testAtLaunchWhatTheWindowChoseIsTakenOver() {
        let keyboard = ComposerKeyboard()
        XCTAssertTrue(keyboard.takesOnAppearing(free: false))
        XCTAssertTrue(keyboard.takesAfterMove)
    }

    func testAfterAKeyOrClickTheUsersChoiceStays() {
        var keyboard = ComposerKeyboard()
        keyboard.userActed()
        XCTAssertFalse(keyboard.takesOnAppearing(free: false))
        XCTAssertFalse(keyboard.takesAfterMove)
        XCTAssertTrue(keyboard.takesOnAppearing(free: true))
    }

    func testSearchRenameAndSidebarKeepIt() {
        var keyboard = ComposerKeyboard()
        keyboard.wentElsewhere()
        XCTAssertFalse(keyboard.takesOnAppearing(free: false))
        XCTAssertFalse(keyboard.takesOnAppearing(free: true))
        XCTAssertFalse(keyboard.takesAfterMove)
    }

    func testAskingTakesItUntilTaken() {
        var keyboard = ComposerKeyboard()
        keyboard.wentElsewhere()
        keyboard.asked()
        XCTAssertTrue(keyboard.takesOnAppearing(free: false))
        XCTAssertTrue(keyboard.takesAfterMove)
        keyboard.userActed()
        XCTAssertFalse(keyboard.takesAfterMove)
        keyboard.asked()
        keyboard.taken()
        XCTAssertFalse(keyboard.takesAfterMove)
    }

    func testAReplacedFieldHandsItOn() {
        var keyboard = ComposerKeyboard()
        keyboard.userActed()
        keyboard.fieldLeft(focused: false)
        XCTAssertFalse(keyboard.takesOnAppearing(free: false))
        keyboard.fieldLeft(focused: true)
        XCTAssertTrue(keyboard.takesOnAppearing(free: false))
        XCTAssertTrue(keyboard.takesAfterMove)
    }

    func testAFieldLeavingAfterASidebarClickHandsNothingOn() {
        var keyboard = ComposerKeyboard()
        keyboard.userActed()
        keyboard.wentElsewhere()
        keyboard.fieldLeft(focused: true)
        XCTAssertFalse(keyboard.takesOnAppearing(free: false))
    }

    func testANewScreenStartsOver() {
        var keyboard = ComposerKeyboard()
        keyboard.wentElsewhere()
        keyboard.screenAppeared()
        XCTAssertEqual(keyboard, ComposerKeyboard())
    }
}
