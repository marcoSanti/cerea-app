import XCTest
@testable import CereaCore

final class Digest256Tests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(Digest256.portable(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(Digest256.portable(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(Digest256.portable(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(Digest256.hex(of: Data("abc".utf8)), Digest256.portable(Data("abc".utf8)))
    }
}
