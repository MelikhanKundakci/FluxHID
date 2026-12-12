// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import AppKit
import XCTest

private final class MockVendorDriver: PeripheralDriver, @unchecked Sendable {
    let driverID = "dev.fluxhid.driver.mock"
    let displayName = "Mock Vendor"
    let supportedVendorIDs: Set<UInt16> = [0x1234]
    let supportedUsagePages: Set<UInt32> = [0xFF00]

    func matches(vendorID: UInt16, productID: UInt16) -> Bool {
        vendorID == 0x1234
    }

    func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        KnownHIDDevice(vid: vendorID, pid: productID, name: "Mock Mouse", kind: .mouse, supportsDPI: true)
    }
}

final class DriverAndDiagnosticsTests: XCTestCase {
    func testDriverRegistryAndCustomDriverRegistration() {
        let registry = DriverRegistry()
        XCTAssertTrue(registry.allSupportedVendorIDs.contains(0x1B1C))

        let mock = MockVendorDriver()
        registry.register(mock)
        registry.register(mock) // Idempotent duplicate registration
        XCTAssertEqual(registry.registeredDrivers().count, 3)
        XCTAssertTrue(registry.allSupportedVendorIDs.contains(0x1234))

        let described = registry.describeDevice(vendorID: 0x1234, productID: 0xC08B, fallbackName: nil)
        XCTAssertEqual(described.name, "Mock Mouse")
        XCTAssertEqual(described.kind, .mouse)
    }

    func testUsagePageMatchingAndCriteria() {
        // Phase 5a: supportedUsagePages is actually consulted now.
        let registry = DriverRegistry()
        let corsairPageDriver = registry.driver(forVendorID: corsairVendorID, productID: 0x2B32, usagePage: bragiUsagePage)
        XCTAssertNotNil(corsairPageDriver)
        XCTAssertEqual(corsairPageDriver?.driverID, "dev.fluxhid.driver.corsair-bragi")

        // Unknown page for a known VID must not claim the endpoint.
        let unknownPageDriver = registry.driver(forVendorID: corsairVendorID, productID: 0x2B32, usagePage: 0xFF43)
        XCTAssertNil(unknownPageDriver)

        // Criteria cover Corsair pages; Mock (0xFF00) adds its own when registered.
        let criteriaBefore = registry.allMatchingCriteria
        XCTAssertTrue(criteriaBefore.contains { $0.vendorID == corsairVendorID && $0.usagePage == bragiUsagePage })
        registry.register(MockVendorDriver())
        XCTAssertTrue(registry.allMatchingCriteria.contains { $0.vendorID == 0x1234 && $0.usagePage == 0xFF00 })

        let mock = MockVendorDriver()
        XCTAssertTrue(mock.claimsControlEndpoint(usagePage: 0xFF00, usage: 1) == false, "Mock must not claim Bragi control page")
        XCTAssertTrue(CorsairBragiDriver().claimsControlEndpoint(usagePage: bragiUsagePage, usage: 1))
    }

    func testCatalogKeyedByVIDPIDNoCrossVendorCollision() {
        // A Logitech VID with a Corsair PID must NOT resolve to the Corsair
        // catalog entry (the old PID-only dictionary would collide).
        let corsairEntry = KnownHIDDevice.lookup(vid: corsairVendorID, pid: 0x2B32)
        XCTAssertEqual(corsairEntry.name, "CORSAIR IRONCLAW RGB WIRELESS SE")

        let alien = KnownHIDDevice.lookup(vid: 0x046D, pid: 0x2B32, fallbackName: "Some Logitech Mouse")
        XCTAssertNotEqual(alien.name, corsairEntry.name)
        XCTAssertEqual(alien.vid, 0x046D)
        XCTAssertEqual(alien.kind, .mouse) // name heuristic fallback still works
    }

    func testDiagnosticsMarkdownReportAnonymizesSerials() {
        let mouse = PeripheralState(
            id: "2B32:1",
            dongleKey: "2B00:20120000",
            name: "CORSAIR IRONCLAW RGB WIRELESS SE",
            vid: 0x1B1C,
            pid: 0x2B32,
            kind: .mouse,
            protocolKind: .bragi,
            capabilities: DeviceCapabilities(supportsBattery: true, supportsDPI: true, ledZoneCount: 6),
            childId: 1,
            locationID: 0x20120000,
            serialNumber: "SECRET_SERIAL_12345",
            batteryPercent: 48,
            pollingRate: .hz1000,
            dpiX: 1500,
            firmwareVersion: "v7.7.22"
        )

        let report = DiagnosticsFormatter.markdownReport(devices: [mouse], hubWarnings: [], icueStatus: ICUEStatus())
        XCTAssertTrue(report.contains("0x2B32"))
        XCTAssertTrue(report.contains("v7.7.22"))
        XCTAssertTrue(report.contains("Bragi HID"))
        XCTAssertFalse(report.contains("SECRET_SERIAL_12345"))
    }

    func testNativeSwipeDefaultsAndLabels() {
        let profile = DeviceProfile()
        XCTAssertEqual(profile.sideButtonBack.action, .nativeSwipeBack)
        XCTAssertEqual(profile.sideButtonForward.action, .nativeSwipeForward)

        let enLabel = MouseButtonAction.nativeSwipeBack.displayName(in: .english)
        let deLabel = MouseButtonAction.nativeSwipeBack.displayName(in: .german)
        XCTAssertTrue(enLabel.contains("Navigate Back"))
        XCTAssertTrue(deLabel.contains("Zurück navigieren"))
        XCTAssertFalse(enLabel.contains("SaneSideButtons"))
        XCTAssertFalse(deLabel.contains("SaneSideButtons"))
        XCTAssertEqual(MouseButtonAction.browserBack.displayName(in: .english), "Shortcut Back (⌘←)")
    }

    func testNavigationSwipeEventBuilderConstants() {
        XCTAssertEqual(NavigationSwipeEventBuilder.cgsGestureEventType, 29)
        XCTAssertEqual(NavigationSwipeEventBuilder.ioHIDNavigationSwipeType, 16)
        XCTAssertEqual(NavigationSwipeEventBuilder.Direction.back.rawValue, 4)
        XCTAssertEqual(NavigationSwipeEventBuilder.Direction.forward.rawValue, 8)
        XCTAssertEqual(NavigationSwipeEventBuilder.Phase.began.rawValue, 1)
        XCTAssertEqual(NavigationSwipeEventBuilder.Phase.ended.rawValue, 4)

        if let backCG = NavigationSwipeEventBuilder.makeSwipeEvent(direction: .back, phase: .began),
           let backNS = NSEvent(cgEvent: backCG) {
            XCTAssertEqual(backNS.type, .swipe)
            XCTAssertEqual(backNS.deltaX, 1.0)
            XCTAssertEqual(backNS.deltaY, 0.0)
        }
        if let fwdCG = NavigationSwipeEventBuilder.makeSwipeEvent(direction: .forward, phase: .ended),
           let fwdNS = NSEvent(cgEvent: fwdCG) {
            XCTAssertEqual(fwdNS.type, .swipe)
            XCTAssertEqual(fwdNS.deltaX, -1.0)
            XCTAssertEqual(fwdNS.deltaY, 0.0)
        }
    }

    func testModifierKeyCodeClassificationAndBackwardsCompatibleProfileDecode() throws {
        XCTAssertTrue(KeyChatterFilter.isModifierKeyCode(57))
        XCTAssertTrue(KeyChatterFilter.isModifierKeyCode(55))
        XCTAssertFalse(KeyChatterFilter.isModifierKeyCode(53))
        XCTAssertFalse(KeyChatterFilter.isModifierKeyCode(0))

        let legacyProfileJSON = """
        {
          "name": "Legacy",
          "antiChatterEnabled": true,
          "debounceThresholdMs": 40,
          "sideButtonBack": { "action": "nativeSwipeBack" },
          "sideButtonForward": { "action": "nativeSwipeForward" },
          "middleButton": { "action": "passthrough" },
          "extraButton5": { "action": "sniperDPI" }
        }
        """.data(using: .utf8)!
        let decoded = try SettingsStore.decodeProfile(from: legacyProfileJSON)
        XCTAssertEqual(decoded.name, "Legacy")
        XCTAssertEqual(decoded.extraButton5, MouseButtonBinding(action: .sniperDPI))
        XCTAssertEqual(decoded.binding(forMouseButton: 5), MouseButtonBinding(action: .sniperDPI))
        XCTAssertEqual(decoded.sideButtonBack.action, .nativeSwipeBack)
    }

    func testDynamicMultiButtonMouseAndVendorButtonRoundTrip() throws {
        var profile = DeviceProfile(name: "MMO")
        for btn in 5...11 {
            profile.setBinding(MouseButtonBinding(action: btn % 2 == 0 ? .copy : .paste), forMouseButton: btn)
        }
        profile.vendorButtonBindings["BRAGI:2B32:6"] = MouseButtonBinding(action: .missionControl)
        XCTAssertEqual(profile.configuredExtraButtonNumbers, [5, 6, 7, 8, 9, 10, 11])

        let encoded = try SettingsStore.encodeProfile(profile)
        let decoded = try SettingsStore.decodeProfile(from: encoded)
        XCTAssertEqual(decoded.binding(forMouseButton: 10), MouseButtonBinding(action: .copy))
        XCTAssertEqual(decoded.binding(forMouseButton: 11), MouseButtonBinding(action: .paste))
        XCTAssertEqual(decoded.vendorButtonBindings["BRAGI:2B32:6"], MouseButtonBinding(action: .missionControl))

        decoded.configuredExtraButtonNumbers.forEach { _ in }
        profile.removeExtraMouseButton(10)
        XCTAssertEqual(profile.binding(forMouseButton: 10), MouseButtonBinding(action: .passthrough))
    }

    func testBragiParseButtonEventNotification() {
        let standardReport: [UInt8] = [0x01, 0x02, 0x40, 0x01, 0x00, 0x00]
        let parsed = BragiProtocol.parseButtonEventNotification(standardReport)
        XCTAssertEqual(parsed?.childId, 0)
        XCTAssertEqual(parsed?.bitmask, 0x00000140)

        let zeroPrefixed: [UInt8] = [0x00, 0x03, 0x02, 0x08, 0x00, 0x00, 0x00]
        let parsedZero = BragiProtocol.parseButtonEventNotification(zeroPrefixed)
        XCTAssertEqual(parsedZero?.childId, 3)
        XCTAssertEqual(parsedZero?.bitmask, 0x00000008)

        let connectionNote: [UInt8] = [0x01, 0x36, 0x02, 0x00, 0x00, 0x00]
        XCTAssertNil(BragiProtocol.parseButtonEventNotification(connectionNote))
    }

    func testResolveLayoutBackForwardKeyCodeSafeFromBackgroundQueue() {
        let exp = expectation(description: "Background queue layout resolution completes on main thread safely")
        var resolvedCode: CGKeyCode = 0
        DispatchQueue.global(qos: .userInitiated).async {
            resolvedCode = SmartNavigationDispatcher.resolveLayoutBackForwardKeyCode(direction: .back)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 3.0)
        XCTAssertTrue([33, 41].contains(resolvedCode))
    }

    func testSyntheticEventTagConstantAndMarkerPreservation() {
        XCTAssertEqual(InputInterceptor.syntheticEventTag, 0x464C5558)
        if let source = CGEventSource(stateID: .hidSystemState),
           let keyEvent = CGEvent(keyboardEventSource: source, virtualKey: 41, keyDown: true) {
            keyEvent.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
            XCTAssertEqual(keyEvent.getIntegerValueField(.eventSourceUserData), InputInterceptor.syntheticEventTag)
        }
    }
}
