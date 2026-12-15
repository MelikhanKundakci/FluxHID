// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
        // Phase 4b: evaluate() only enqueues; stats materialize on flush
        // (the interceptor flushes off-tap). Pin both halves of the contract.
        XCTAssertEqual(filter.pendingBlockCount, 1)
        XCTAssertEqual(filter.blockedCount, 0)
        filter.flushPendingBlocks()
        XCTAssertEqual(filter.blockedCount, 1)
        XCTAssertEqual(filter.recentEvents.first?.keyCode, 14)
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

    // MARK: - Ghost duplicates that land after the release
    //
    // Regression (2026-12): the filter only remembered the previous key-*down*,
    // so the most common chatter shape — down, up, down in a few
    // milliseconds — slipped through whenever the first down was older than
    // the threshold. That is exactly the "ghost keystroke" the keyboard
    // still produced with anti-chatter enabled.

    func testBlocksDuplicateDownThatFollowsARelease() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)

        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_010 * ms, isAutoRepeat: false, isKeyDown: false), .allow)

        let ghost = filter.evaluate(keyCode: 14, timestampNs: 1_015 * ms, isAutoRepeat: false, isKeyDown: true)
        if case .block(let interval) = ghost {
            XCTAssertEqual(interval, 5.0, accuracy: 0.01)
        } else {
            XCTFail("Expected down→up→down within 5ms to be blocked as chatter")
        }
        XCTAssertEqual(filter.pendingBlockCount, 1)
    }

    func testAllowsDeliberateRepressAfterBounceWindow() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)

        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_010 * ms, isAutoRepeat: false, isKeyDown: false), .allow)
        // 50 ms after the release: slower than the 30 ms bounce window, so a
        // fast (but deliberate) second press must survive.
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_060 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.blockedCount, 0)
    }

    func testBounceWindowStaysTightWhenDoubleDownThresholdIsWide() {
        // A generous double-down threshold must not turn into a 120 ms
        // blackhole for real re-presses after a release.
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 120.0)

        XCTAssertEqual(filter.evaluate(keyCode: 0, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 0, timestampNs: 1_100 * ms, isAutoRepeat: false, isKeyDown: false), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 0, timestampNs: 1_200 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.blockedCount, 0)
    }

    func testReleaseEventsAreNeverBlocked() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        // Rapid up/down/up must never swallow a release: a missing key-up is
        // what leaves characters stuck in an application.
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_001 * ms, isAutoRepeat: false, isKeyDown: false), .allow)
        _ = filter.evaluate(keyCode: 14, timestampNs: 1_002 * ms, isAutoRepeat: false, isKeyDown: true)
        XCTAssertEqual(filter.evaluate(keyCode: 14, timestampNs: 1_003 * ms, isAutoRepeat: false, isKeyDown: false), .allow)
    }

    func testAutoRepeatDoesNotMoveTheBounceAnchor() {
        let filter = KeyChatterFilter(isEnabled: true, defaultThresholdMs: 40.0)
        XCTAssertEqual(filter.evaluate(keyCode: 49, timestampNs: 1_000 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        // Holding the key: repeats are ignored, so the anchor stays the down.
        for offset in stride(from: 40, through: 400, by: 40) {
            XCTAssertEqual(
                filter.evaluate(keyCode: 49, timestampNs: (1_000 + UInt64(offset)) * ms, isAutoRepeat: true, isKeyDown: true),
                .allow
            )
        }
        XCTAssertEqual(filter.evaluate(keyCode: 49, timestampNs: 1_500 * ms, isAutoRepeat: false, isKeyDown: false), .allow)
        XCTAssertEqual(filter.evaluate(keyCode: 49, timestampNs: 1_600 * ms, isAutoRepeat: false, isKeyDown: true), .allow)
        XCTAssertEqual(filter.blockedCount, 0)
    }
}
