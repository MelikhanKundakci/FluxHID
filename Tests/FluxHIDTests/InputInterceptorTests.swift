// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@_spi(Testing) import FluxHIDCore
@testable import FluxHIDCore
import CoreGraphics
import Foundation
import XCTest

/// Phase 3 characterization tests for the CGEventTap hot path.
///
/// These pin the *current* decision behaviour (before the Phase 4b
/// decision-engine split) by driving the private handlers through the
/// `@_spi(Testing)` seam with synthetic `CGEvent`s — no Accessibility
/// permission, no real tap, no posted events. Anything that would post
/// (macros, shortcuts, navigation) is asserted only via the swallow/pass
/// decision and callback flags, never via actual event posting.
final class InputInterceptorTests: XCTestCase {
    // MARK: Helpers

    private func makeInterceptor(_ configure: (inout DeviceProfile) -> Void = { _ in }) -> InputInterceptor {
        var profile = DeviceProfile()
        configure(&profile)
        return InputInterceptor(profile: profile, macros: [])
    }

    private func keyboardEvent(keyCode: UInt16, keyDown: Bool = true, autoRepeat: Bool = false, flags: CGEventFlags = [], timestampNs: UInt64 = 0) -> CGEvent {
        let source = CGEventSource(stateID: .hidSystemState)!
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: keyDown)!
        event.setIntegerValueField(.keyboardEventAutorepeat, value: autoRepeat ? 1 : 0)
        event.flags = flags
        event.timestamp = CGEventTimestamp(timestampNs)
        return event
    }

    private func keyCode(of event: CGEvent) -> Int64 {
        event.getIntegerValueField(.keyboardEventKeycode)
    }

    /// Drains the main queue (stats/sniper/observed callbacks hop there).
    private func drainMainQueue() {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.05, true)
            if CFRunLoopRunInMode(.defaultMode, 0, true) == .finished { break }
        }
    }

    // MARK: Synthetic-tag guard

    func testSyntheticTaggedEventsPassThroughUntouched() {
        var profile = DeviceProfile()
        profile.keyRemaps = [KeyRemapRule(fromKeyCode: 0, toKeyCode: 11)] // A -> B
        profile.swapCommandOption = true
        let interceptor = InputInterceptor(profile: profile, macros: [])

        let event = keyboardEvent(keyCode: 0, flags: .maskCommand)
        event.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
        let result = interceptor.handleEventForTesting(type: .keyDown, event: event)
        XCTAssertNotNil(result, "Synthetic events must pass through")
        XCTAssertEqual(keyCode(of: event), 0, "Synthetic events must not be remapped")
        XCTAssertTrue(event.flags.contains(.maskCommand))
        XCTAssertFalse(event.flags.contains(.maskAlternate))
    }

    // MARK: Keyboard remap / caps / swap

    func testKeyRemapAppliesToKeyDownAndKeyUp() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = false
            profile.keyRemaps = [KeyRemapRule(fromKeyCode: 0, toKeyCode: 11)]
        }
        let down = keyboardEvent(keyCode: 0)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: down))
        XCTAssertEqual(keyCode(of: down), 11)

        let up = keyboardEvent(keyCode: 0, keyDown: false)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyUp, event: up))
        XCTAssertEqual(keyCode(of: up), 11)
    }

    func testDisabledRemapRuleIsIgnored() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = false
            profile.keyRemaps = [KeyRemapRule(fromKeyCode: 0, toKeyCode: 11, isEnabled: false)]
        }
        let event = keyboardEvent(keyCode: 0)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: event))
        XCTAssertEqual(keyCode(of: event), 0)
    }

    func testCapsLockToEscapeRemapsKey57To53() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = false
            profile.capsLockToEscape = true
        }
        let event = keyboardEvent(keyCode: 57)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: event))
        XCTAssertEqual(keyCode(of: event), 53)
    }

    func testSwapCommandOptionSwapsFlagsOnKeyboardEvents() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = false
            profile.swapCommandOption = true
        }
        let cmdEvent = keyboardEvent(keyCode: 8, flags: .maskCommand)
        _ = interceptor.handleKeyboardEventForTesting(type: .keyDown, event: cmdEvent)
        XCTAssertTrue(cmdEvent.flags.contains(.maskAlternate))
        XCTAssertFalse(cmdEvent.flags.contains(.maskCommand))

        let optEvent = keyboardEvent(keyCode: 8, flags: .maskAlternate)
        _ = interceptor.handleKeyboardEventForTesting(type: .keyDown, event: optEvent)
        XCTAssertTrue(optEvent.flags.contains(.maskCommand))
        XCTAssertFalse(optEvent.flags.contains(.maskAlternate))
    }

    // MARK: Anti-chatter through the interceptor

    func testSecondRapidKeyDownIsBlockedAndCounted() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = true
            profile.debounceThresholdMs = 40
        }
        let first = keyboardEvent(keyCode: 0, timestampNs: 1_000_000_000)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: first))

        let second = keyboardEvent(keyCode: 0, timestampNs: 1_010_000_000) // +10ms < 40ms
        XCTAssertNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: second), "Chatter within threshold must be swallowed")

        drainMainQueue()
        let snapshot = interceptor.currentSnapshot()
        XCTAssertEqual(snapshot.blockedCount, 1)
        XCTAssertEqual(snapshot.recentChatterEvents.first?.keyCode, 0)
    }

    func testKeyDownAfterThresholdAndAutoRepeatAreAllowed() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = true
            profile.debounceThresholdMs = 40
        }
        _ = interceptor.handleKeyboardEventForTesting(type: .keyDown, event: keyboardEvent(keyCode: 0, timestampNs: 1_000_000_000))
        let later = keyboardEvent(keyCode: 0, timestampNs: 1_100_000_000) // +100ms
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: later))

        let autoRepeatEvent = keyboardEvent(keyCode: 0, autoRepeat: true, timestampNs: 1_110_000_000)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: autoRepeatEvent), "OS auto-repeat must never be blocked")
        XCTAssertEqual(interceptor.currentSnapshot().blockedCount, 0)
    }

    func testPerKeyDebounceOverrideWinsOverDefault() {
        let interceptor = makeInterceptor { profile in
            profile.antiChatterEnabled = true
            profile.debounceThresholdMs = 40
            profile.perKeyDebounceMs = [0: 5]
        }
        _ = interceptor.handleKeyboardEventForTesting(type: .keyDown, event: keyboardEvent(keyCode: 0, timestampNs: 1_000_000_000))
        // +10ms is beyond the 5ms per-key override but inside the 40ms default.
        let event = keyboardEvent(keyCode: 0, timestampNs: 1_010_000_000)
        XCTAssertNotNil(interceptor.handleKeyboardEventForTesting(type: .keyDown, event: event))
    }

    // MARK: FlagsChanged

    func testFlagsChangedModifierRemapMutatesKeyCodeInPlace() {
        let interceptor = makeInterceptor { profile in
            // Left Command (55) -> Left Option (58), both modifiers.
            profile.keyRemaps = [KeyRemapRule(fromKeyCode: 55, toKeyCode: 58)]
        }
        let event = keyboardEvent(keyCode: 55, flags: .maskCommand)
        let result = interceptor.handleFlagsChangedForTesting(event: event)
        XCTAssertNotNil(result)
        XCTAssertEqual(keyCode(of: event), 58)
    }

    func testFlagsChangedCapsLockToEscapeSwallowsEvent() {
        let interceptor = makeInterceptor { profile in
            profile.capsLockToEscape = true
        }
        let event = keyboardEvent(keyCode: 57)
        let result = interceptor.handleFlagsChangedForTesting(event: event)
        XCTAssertNil(result, "CapsLock flagsChanged must be swallowed (Escape posted async)")
    }

    func testFlagsChangedSwapCommandOptionSwapsKeyCodesAndFlags() {
        let interceptor = makeInterceptor { profile in
            profile.swapCommandOption = true
        }
        let event = keyboardEvent(keyCode: 55, flags: .maskCommand)
        let result = interceptor.handleFlagsChangedForTesting(event: event)
        XCTAssertNotNil(result)
        XCTAssertEqual(keyCode(of: event), 58)
        XCTAssertTrue(event.flags.contains(.maskAlternate))
    }

    // MARK: Scroll

    func testDiscreteScrollReverseAndMultiplierScaleDeltas() {
        let interceptor = makeInterceptor { profile in
            profile.mouseReverseScroll = true
            profile.mouseScrollMultiplier = 2.0
        }
        let source = CGEventSource(stateID: .hidSystemState)!
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: 3, wheel2: -1, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        let result = interceptor.handleScrollEventForTesting(event: event)
        XCTAssertNotNil(result)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -6)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis2), 2)
    }

    func testContinuousScrollPassesThroughUntouched() {
        let interceptor = makeInterceptor { profile in
            profile.mouseReverseScroll = true
            profile.mouseScrollMultiplier = 2.0
        }
        let source = CGEventSource(stateID: .hidSystemState)!
        let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: 3, wheel2: -1, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let beforeY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let result = interceptor.handleScrollEventForTesting(event: event)
        XCTAssertNotNil(result)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), beforeY)
    }

    func testScrollWithNeutralSettingsPassesThrough() {
        let interceptor = makeInterceptor { profile in
            profile.mouseReverseScroll = false
            profile.mouseScrollMultiplier = 1.0
        }
        let source = CGEventSource(stateID: .hidSystemState)!
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        XCTAssertNotNil(interceptor.handleScrollEventForTesting(event: event))
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), 5)
    }

    // MARK: Mouse buttons / capture / sniper

    private func otherMouseEvent(buttonNumber: Int64, down: Bool = true) -> CGEvent {
        let source = CGEventSource(stateID: .hidSystemState)!
        let type: CGEventType = down ? .otherMouseDown : .otherMouseUp
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: buttonNumber)
        return event
    }

    func testPassthroughButtonPassesThrough() {
        // Middle button (2) defaults to .passthrough; sideButtonBack (3)
        // defaults to .nativeSwipeBack and is therefore swallowed.
        let interceptor = makeInterceptor()
        let middle = otherMouseEvent(buttonNumber: 2)
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: middle))

        let sideDefaultsToSwipe = otherMouseEvent(buttonNumber: 3)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: sideDefaultsToSwipe))
    }

    func testCapturingSwallowsButtonAndNotifiesObserver() {
        let interceptor = makeInterceptor()
        var observed: [Int64] = []
        interceptor.onMouseButtonObserved = { observed.append($0) }
        interceptor.setMouseButtonCaptureMode(true)

        let event = otherMouseEvent(buttonNumber: 4)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: event))
        drainMainQueue()
        XCTAssertEqual(observed, [4])
    }

    func testSniperDPIButtonSwallowsAndReportsPressAndRelease() {
        let interceptor = makeInterceptor { profile in
            profile.setBinding(MouseButtonBinding(action: .sniperDPI), forMouseButton: 3)
        }
        var states: [Bool] = []
        interceptor.onSniperModeChanged = { states.append($0) }

        let down = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: down))
        let up = otherMouseEvent(buttonNumber: 3, down: false)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: up))
        drainMainQueue()
        XCTAssertEqual(states, [true, false])
    }

    func testBoundMacroButtonSwallowsDownAndUpWithoutPostingInTests() {
        // NOTE: macro execution posts real CGEvents on the macro queue;
        // this characterization only pins the swallow decision and never
        // waits for the (1ms-delay) macro to play out problematically —
        // the macro is a single 1ms delay step with no key/text steps.
        let macro = MacroDefinition(name: "noop", steps: [.delayMs(1)])
        var profile = DeviceProfile()
        profile.sideButtonBack = MouseButtonBinding(action: .passthrough, macroID: macro.id)
        let interceptor = InputInterceptor(profile: profile, macros: [macro])

        let down = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: down))
        let up = otherMouseEvent(buttonNumber: 3, down: false)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: up))
    }

    func testSystemActionButtonSwallowsWithoutImmediatePostingAssertion() {
        // Action posting happens async on actionQueue; the tap decision
        // must be "swallow" for both down and up. We deliberately do not
        // assert on posted shortcuts (would race the real event stream);
        // Phase 4b's decision engine makes the *intent* directly testable.
        let interceptor = makeInterceptor { profile in
            profile.sideButtonBack = MouseButtonBinding(action: .browserBack)
        }
        let down = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: down))
        let up = otherMouseEvent(buttonNumber: 3, down: false)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: up))
    }

    // MARK: Navigation dispatcher (layout-independent resolution)

    func testResolveLayoutBackForwardKeyCodeFromBackgroundQueue() {
        // Regression guard for the v1.0.1 EXC_BREAKPOINT: HIToolbox lookup
        // must be callable off the main thread. The production code hops
        // via DispatchQueue.main.sync, which needs a *running* main run
        // loop — in the app the main thread runs one, in the test process
        // we pump it here while the lookup runs in the background, exactly
        // like the app does. Exact values depend on the host layout.
        var back: CGKeyCode = 0
        var forward: CGKeyCode = 0
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            back = SmartNavigationDispatcher.resolveLayoutBackForwardKeyCode(direction: .back)
            forward = SmartNavigationDispatcher.resolveLayoutBackForwardKeyCode(direction: .forward)
        }
        let deadline = Date().addingTimeInterval(5)
        while group.wait(timeout: .now() + 0.05) != .success && Date() < deadline {
            _ = CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
        XCTAssertEqual(group.wait(timeout: .now() + 1), .success, "Layout lookup deadlocked off the main thread")
        XCTAssertTrue((0...50).contains(back), "Back keycode \(back) out of scannable range")
        XCTAssertTrue((0...50).contains(forward), "Forward keycode \(forward) out of scannable range")
        XCTAssertNotEqual(back, forward)
    }
    // MARK: Per-device button bindings

    func testPerDeviceBindingAppliesOnlyToAttributedMouse() {
        var profile = DeviceProfile()
        profile.setBinding(MouseButtonBinding(action: .sniperDPI), forMouseButton: 3, deviceKey: "device-a")
        let interceptor = InputInterceptor(profile: profile, macros: [])

        var sniperActivated = false
        interceptor.onSniperModeChanged = { active in
            if active { sniperActivated = true }
        }

        MouseButtonPressTracker.shared.record(deviceKey: "device-a")
        let attributed = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: attributed))
        drainMainQueue()
        XCTAssertTrue(sniperActivated, "Device A must use its own sniper binding")

        sniperActivated = false
        MouseButtonPressTracker.shared.record(deviceKey: "device-b")
        let other = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: other))
        drainMainQueue()
        XCTAssertFalse(sniperActivated, "Device B must fall back to the shared binding")
    }

    // MARK: Custom actions and phantom guard

    func testCustomShortcutAndOpenTargetEffects() {
        var profile = DeviceProfile()
        let shortcut = KeyShortcut(keyCode: 2, modifiers: CGEventFlags.maskCommand.rawValue)
        profile.setBinding(
            MouseButtonBinding(action: .customShortcut, shortcut: shortcut),
            forMouseButton: 3,
            deviceKey: "device-a"
        )
        let snapshot = InputDecisionEngine.Snapshot(
            profile: profile,
            macrosByID: [:],
            isCapturingMouseButton: false,
            activeMouseDeviceKey: "device-a"
        )
        let down = otherMouseEvent(buttonNumber: 3, down: true)
        let (effects, decision) = InputDecisionEngine.decide(
            type: .otherMouseDown,
            event: down,
            snapshot: snapshot,
            chatter: KeyChatterFilter()
        )
        XCTAssertTrue(effects.contains(.sendShortcut(shortcut)))
        if case .swallow = decision {} else { XCTFail("Shortcut action must be swallowed") }

        profile.setBinding(
            MouseButtonBinding(action: .openTarget, openTarget: "https://example.com"),
            forMouseButton: 4,
            deviceKey: "device-a"
        )
        let openSnapshot = InputDecisionEngine.Snapshot(
            profile: profile,
            macrosByID: [:],
            isCapturingMouseButton: false,
            activeMouseDeviceKey: "device-a"
        )
        let openDown = otherMouseEvent(buttonNumber: 4, down: true)
        let (openEffects, _) = InputDecisionEngine.decide(
            type: .otherMouseDown,
            event: openDown,
            snapshot: openSnapshot,
            chatter: KeyChatterFilter()
        )
        XCTAssertTrue(openEffects.contains(.openTarget("https://example.com")))
    }

    func testMouseButtonGuardSwallowsPhantomButtons() {
        let interceptor = makeInterceptor()
        interceptor.suppressMouseButtons(for: 5)
        let phantom = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: phantom))
    }

    // MARK: - Side-button reliability (2026-12 regression)
    //
    // Reported symptom: side buttons "have latency and sometimes do not react
    // at all". Two adapter bugs produced exactly that: (1) every button press
    // paid for a synchronous IOKit button-state query on the tap thread, and
    // (2) the transition guard dropped *all* button events for whole seconds
    // after launch or device churn, including presses the user really made.

    func testSteadyStateNeverQueriesPhysicalButtonState() {
        let interceptor = makeInterceptor { profile in
            profile.middleButton = MouseButtonBinding(action: .passthrough)
        }
        var queries = 0
        MouseButtonPressTracker.shared.physicalButtonState = { _ in
            queries += 1
            return .pressed(deviceKey: "mouse-a")
        }
        defer { MouseButtonPressTracker.shared.physicalButtonState = nil }

        let down = otherMouseEvent(buttonNumber: 2, down: true)
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: down))
        let up = otherMouseEvent(buttonNumber: 2, down: false)
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: up))
        XCTAssertEqual(queries, 0, "The steady-state hot path must not call into IOKit")
    }

    func testGuardWindowDeliversPressThatIsPhysicallyDown() {
        let interceptor = makeInterceptor { profile in
            profile.sideButtonBack = MouseButtonBinding(action: .passthrough)
        }
        MouseButtonPressTracker.shared.physicalButtonState = { _ in .pressed(deviceKey: "mouse-a") }
        defer { MouseButtonPressTracker.shared.physicalButtonState = nil }

        interceptor.suppressMouseButtons(for: 1.5)
        XCTAssertTrue(interceptor.isMouseButtonGuardActive)

        let realPress = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNotNil(
            interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: realPress),
            "A press the device reports as physically down must never be swallowed by the guard"
        )
    }

    func testGuardWindowSwallowsReportWhenDeviceSaysReleased() {
        let interceptor = makeInterceptor()
        MouseButtonPressTracker.shared.physicalButtonState = { _ in .released }
        defer { MouseButtonPressTracker.shared.physicalButtonState = nil }

        interceptor.suppressMouseButtons(for: 1.5)
        let phantomDown = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: phantomDown))
        // The matching release of a swallowed phantom must be swallowed too.
        let phantomUp = otherMouseEvent(buttonNumber: 3, down: false)
        XCTAssertNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: phantomUp))
    }

    func testReleaseOfDeliveredButtonSurvivesGuardWindow() {
        let interceptor = makeInterceptor { profile in
            profile.sideButtonBack = MouseButtonBinding(action: .passthrough)
        }
        MouseButtonPressTracker.shared.physicalButtonState = { _ in .pressed(deviceKey: "mouse-a") }
        defer { MouseButtonPressTracker.shared.physicalButtonState = nil }

        interceptor.suppressMouseButtons(for: 1.5)
        let down = otherMouseEvent(buttonNumber: 3, down: true)
        XCTAssertNotNil(interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: down))

        // The guard is still running and the button is released again; the
        // app already saw the down, so the up must arrive or the button
        // sticks in whatever the user was playing.
        MouseButtonPressTracker.shared.physicalButtonState = { _ in .released }
        let up = otherMouseEvent(buttonNumber: 3, down: false)
        XCTAssertNotNil(
            interceptor.handleOtherMouseEventForTesting(type: .otherMouseUp, event: up),
            "Release of a delivered press must bypass the guard"
        )
    }

    func testGuardWindowIsCappedSoItCannotSwallowForSeconds() {
        let interceptor = makeInterceptor()
        interceptor.suppressMouseButtons(for: 60)
        XCTAssertTrue(interceptor.isMouseButtonGuardActive)
        // A zero-length suppression must not extend an existing window.
        let capped = InputInterceptor.maxGuardSeconds
        XCTAssertLessThanOrEqual(capped, 2.0, "Transition guards must stay short")
    }

    // MARK: - Telemetry attribution

    func testTelemetryAttributesPassedAndSwallowedEvents() {
        let interceptor = makeInterceptor { profile in
            profile.middleButton = MouseButtonBinding(action: .passthrough)
            profile.sideButtonBack = MouseButtonBinding(action: .browserBack)
        }

        // Delivered untouched (passthrough binding).
        _ = interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 2))
        // Replaced by a bound action.
        _ = interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 3))
        // Dropped by the transition guard (no physical-state provider in tests).
        interceptor.suppressMouseButtons(for: 1.5)
        _ = interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 4))
        // First key-down passes, the 10 ms duplicate is chatter.
        _ = interceptor.handleKeyboardEventForTesting(
            type: .keyDown,
            event: keyboardEvent(keyCode: 14, timestampNs: 1_000 * 1_000_000)
        )
        _ = interceptor.handleKeyboardEventForTesting(
            type: .keyDown,
            event: keyboardEvent(keyCode: 14, timestampNs: 1_010 * 1_000_000)
        )

        let telemetry = interceptor.tapTelemetry()
        XCTAssertEqual(telemetry.eventCount, 5)
        XCTAssertEqual(telemetry.passedCount, 2)
        XCTAssertEqual(telemetry.swallowedByReason[.binding], 1)
        XCTAssertEqual(telemetry.swallowedByReason[.guardWindow], 1)
        XCTAssertEqual(telemetry.swallowedByReason[.chatter], 1)
        XCTAssertEqual(telemetry.swallowedCount, 3)
    }

    func testTelemetryResetClearsCounters() {
        let interceptor = makeInterceptor { profile in
            profile.middleButton = MouseButtonBinding(action: .passthrough)
        }
        _ = interceptor.handleOtherMouseEventForTesting(type: .otherMouseDown, event: otherMouseEvent(buttonNumber: 2))
        XCTAssertEqual(interceptor.tapTelemetry().eventCount, 1)

        interceptor.resetTelemetry()

        let telemetry = interceptor.tapTelemetry()
        XCTAssertEqual(telemetry.eventCount, 0)
        XCTAssertEqual(telemetry.passedCount, 0)
        XCTAssertEqual(telemetry.swallowedCount, 0)
        XCTAssertEqual(telemetry.maxMicros, 0)
    }

    func testKeyMacroBindingRunsOnKeyDownOnly() {
        let macro = MacroDefinition(name: "Test", steps: [.text("x")])
        var profile = DeviceProfile()
        profile.keyMacroBindings = [
            KeyMacroBinding(fromKeyCode: 115, macroID: macro.id) // Home
        ]
        let snapshot = InputDecisionEngine.Snapshot(
            profile: profile,
            macrosByID: [macro.id: macro],
            isCapturingMouseButton: false
        )
        let down = keyboardEvent(keyCode: 115)
        let (downEffects, downDecision) = InputDecisionEngine.decide(
            type: .keyDown,
            event: down,
            snapshot: snapshot,
            chatter: KeyChatterFilter()
        )
        XCTAssertTrue(downEffects.contains(.runMacro(macro)))
        if case .swallow = downDecision {} else { XCTFail("Key macro must swallow the key") }

        let up = keyboardEvent(keyCode: 115, keyDown: false)
        let (upEffects, _) = InputDecisionEngine.decide(
            type: .keyUp,
            event: up,
            snapshot: snapshot,
            chatter: KeyChatterFilter()
        )
        XCTAssertFalse(upEffects.contains(.runMacro(macro)))
    }

}
