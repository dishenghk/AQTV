import XCTest
@testable import AQTV

final class QuarkSignerTests: XCTestCase {
    func testSignatureGeneration() {
        let sig = QuarkSigner.sign(
            method: "GET",
            pathname: "/oauth/authorize",
            deviceID: "0123456789abcdef0123456789abcdef",
            signKey: "test_sign_key_for_unit_tests",
            nowMillis: 1700000000000
        )

        XCTAssertEqual(sig.timestamp, "1700000000000")
        XCTAssertEqual(sig.reqID.count, 32)
        XCTAssertEqual(sig.xPanToken.count, 64)

        let expectedToken = QuarkSigner.sha256Hex("GET&/oauth/authorize&1700000000000&test_sign_key_for_unit_tests")
        XCTAssertEqual(sig.xPanToken, expectedToken)

        let expectedReqID = QuarkSigner.md5Hex("0123456789abcdef0123456789abcdef1700000000000")
        XCTAssertEqual(sig.reqID, expectedReqID)
    }

    func testGenerateDeviceIDLength() {
        let id = QuarkSigner.generateDeviceID()
        XCTAssertEqual(id.count, 32)
    }
}
