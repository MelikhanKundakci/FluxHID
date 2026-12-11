@testable import FluxHIDCore
import XCTest

final class KeyChatterFilterTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    func testBlocksRapidDuplicateKeyDownWithinThreshold() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)

        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)

        let bounce = filter.evaluate(keyCode: 14, timestampNs: 1_018 * ms, isAutoRepeat: false, isKeyDown: true)
        if case .block(let interval) = bounce {
            XCTAssertEqual(interval, 18.0, accuracy: 0.01)
        } else {
            XCTFail("Expected bounce within 18ms to be blocked")
        }
        XCTAssertEqual(filter.blockedCount, 1)
    }

    func testAllowsKeyDownAfterThreshold() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_050 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.blockedCount, 0)
    }

    func testNeverBlocksOSAutoRepeat() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)
        XCTAssertEqual(filter.evaluate(keyCode: 49, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 49, timestampNs: 1_010 * ms, isAutoRepeat: true, isKeyDown: true), .allow)
        XCTAssertEqual(filter.blockedCount, 0)
    }

    func testPerKeyOverrideTakesPrecedence() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0, perKeyThresholdMs: [0: 80.0])
        XCTAssertEqual(filter.evaluate(keyCode: 0, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        let second = filter.evaluate(keyCode: 0, timestampNs: 1_060 * ms, isAutoRepeat: false, isKeyDown: true)
        if case .block(let interval) = second {
            XCTAssertEqual(interval, 60.0, accuracy: 0.01)
        } else {
            XCTFail("Expected per-key 80ms override to block 60ms press")
        }
    }
}
