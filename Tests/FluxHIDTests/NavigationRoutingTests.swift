// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@_spi(Testing) import FluxHIDCore
import AppKit
import CoreGraphics
import XCTest

/// Regression tests for the 2026-12 side-button navigation breakage:
/// after the 4b/4c refactors the interceptor could sit on a stale
/// profile (no snapshot push), so Back/Forward bindings never fired
/// while Passthrough buttons leaked through (heard as "3"/"1").
final class NavigationRoutingTests: XCTestCase {
    private func otherMouseEvent(buttonNumber: Int64, down: Bool = true) -> CGEvent {
        let source = CGEventSource(stateID: .hidSystemState)!
        let type: CGEventType = down ? .otherMouseDown : .otherMouseUp
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: buttonNumber)
        return event
    }

    func testInterceptorReceivesBindingsViaPushSnapshot() {
        // Start from a profile where side buttons are Passthrough, then
        // pushSnapshot a profile where they navigate — the interceptor
        // must follow the NEW snapshot (this is the activate/edit path).
        var passthrough = DeviceProfile()
        passthrough.sideButtonBack = MouseButtonBinding(action: .passthrough)
        passthrough.sideButtonForward = MouseButtonBinding(action: .passthrough)
        let interceptor = InputInterceptor(profile: passthrough, macros: [])

        // Before push: passthrough leaks through. Its release is delivered
        // too (2026-12 pairing fix: a delivered press always gets its
        // release, otherwise apps are left with a stuck button), which also
        // closes the pair before the profile swap below.
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 3)))
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: otherMouseEvent(buttonNumber: 3, down: false)))

        var navigating = DeviceProfile()
        navigating.sideButtonBack = MouseButtonBinding(action: .nativeSwipeBack)
        navigating.sideButtonForward = MouseButtonBinding(action: .nativeSwipeForward)
        interceptor.pushSnapshot(navigating, macros: [])

        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 3)), "Back must be swallowed + navigate after push")
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 4)), "Forward must be swallowed + navigate after push")
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: otherMouseEvent(buttonNumber: 3, down: false)))
    }

    func testDefaultProfileNavigatesOnSideButtons() {
        let interceptor = InputInterceptor(profile: DeviceProfile(), macros: [])
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 3)))
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 4)))
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 2)))
    }
}
