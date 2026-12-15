// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

/// Hardware-free tests for the two policies that reduce wireless HID
/// traffic: the adaptive DPI-sync cadence and the battery read TTL.
final class PowerPollingTests: XCTestCase {
    // MARK: - PollingCadence

    private let cadence = PollingCadence()

    func testForegroundActiveUsesFiveSeconds() {
        XCTAssertEqual(
            cadence.interval(isAppActive: true, secondsSinceUserInput: 0, isDisplayAwake: true),
            5
        )
        XCTAssertEqual(
            cadence.interval(isAppActive: true, secondsSinceUserInput: 60, isDisplayAwake: true),
            5
        )
        XCTAssertEqual(
            cadence.mode(isAppActive: true, secondsSinceUserInput: 0, isDisplayAwake: true),
            .foregroundActive
        )
    }

    func testBackgroundActiveUsesTwentySeconds() {
        XCTAssertEqual(
            cadence.interval(isAppActive: false, secondsSinceUserInput: 10, isDisplayAwake: true),
            20
        )
        // Frontmost but past the 60 s attention window: still around, so the
        // slow cadence applies instead of the fast one.
        XCTAssertEqual(
            cadence.interval(isAppActive: true, secondsSinceUserInput: 61, isDisplayAwake: true),
            20
        )
        // Exactly at the suspend threshold is not yet "idle > 120 s".
        XCTAssertEqual(
            cadence.interval(isAppActive: true, secondsSinceUserInput: 120, isDisplayAwake: true),
            20
        )
    }

    func testIdleBeyondSuspendThresholdSuspendsPolling() {
        XCTAssertNil(cadence.interval(isAppActive: true, secondsSinceUserInput: 120.5, isDisplayAwake: true))
        XCTAssertNil(cadence.interval(isAppActive: false, secondsSinceUserInput: 600, isDisplayAwake: true))
        XCTAssertEqual(
            cadence.mode(isAppActive: false, secondsSinceUserInput: 600, isDisplayAwake: true),
            .suspended
        )
    }

    func testDisplayAsleepAlwaysSuspends() {
        XCTAssertNil(cadence.interval(isAppActive: true, secondsSinceUserInput: 0, isDisplayAwake: false))
        XCTAssertEqual(
            cadence.mode(isAppActive: true, secondsSinceUserInput: 0, isDisplayAwake: false),
            .suspended
        )
    }

    func testUnavailableIdleMeasurementSuspends() {
        // Infinity/NaN means "cannot measure": never keep a radio awake on a
        // guess.
        XCTAssertNil(cadence.interval(isAppActive: true, secondsSinceUserInput: .infinity, isDisplayAwake: true))
        XCTAssertNil(cadence.interval(isAppActive: true, secondsSinceUserInput: .nan, isDisplayAwake: true))
    }

    func testNegativeIdleMeasurementIsClampedToActive() {
        XCTAssertEqual(
            cadence.interval(isAppActive: true, secondsSinceUserInput: -1, isDisplayAwake: true),
            5
        )
    }

    func testCadenceIntervalsAreInjectable() {
        let custom = PollingCadence(
            foregroundInterval: 2,
            backgroundInterval: 7,
            foregroundWindow: 30,
            suspendAfter: 45
        )
        XCTAssertEqual(custom.interval(isAppActive: true, secondsSinceUserInput: 30, isDisplayAwake: true), 2)
        XCTAssertEqual(custom.interval(isAppActive: true, secondsSinceUserInput: 31, isDisplayAwake: true), 7)
        XCTAssertEqual(custom.interval(isAppActive: false, secondsSinceUserInput: 45, isDisplayAwake: true), 7)
        XCTAssertNil(custom.interval(isAppActive: false, secondsSinceUserInput: 46, isDisplayAwake: true))
    }

    func testDefaultCadenceNumbers() {
        XCTAssertEqual(cadence.foregroundInterval, 5)
        XCTAssertEqual(cadence.backgroundInterval, 20)
        XCTAssertEqual(cadence.foregroundWindow, 60)
        XCTAssertEqual(cadence.suspendAfter, 120)
    }

    // MARK: - BatteryReadCache

    private let deviceID = "2B07:20120000:1"

    private func entry(
        percent: Int? = 88,
        status: BatteryStatus = .discharging,
        supportsBattery: Bool = true,
        capturedAt: TimeInterval
    ) -> BatteryReadCache.Entry {
        BatteryReadCache.Entry(
            percent: percent,
            status: status,
            supportsBattery: supportsBattery,
            capturedAt: capturedAt
        )
    }

    func testMissWithoutEntry() {
        let cache = BatteryReadCache()
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 1_000))
    }

    func testFreshEntryKeepsKnownBatteryValues() throws {
        var cache = BatteryReadCache()
        cache.store(entry(capturedAt: 1_000), for: deviceID)

        let fresh = try XCTUnwrap(cache.cachedEntry(for: deviceID, now: 1_299))
        XCTAssertEqual(fresh.percent, 88)
        XCTAssertEqual(fresh.status, .discharging)
        XCTAssertTrue(fresh.supportsBattery)
    }

    func testEntryExpiresAfterDefaultTTL() {
        var cache = BatteryReadCache()
        cache.store(entry(capturedAt: 1_000), for: deviceID)
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 1_299))
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 1_300))
    }

    func testChargingEntryUsesChargingTTL() {
        var cache = BatteryReadCache()
        cache.store(entry(status: .charging, capturedAt: 1_000), for: deviceID)
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 1_029))
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 1_030))
    }

    func testChargingHintShortensTTLBeforeCachedStatusUpdates() {
        var cache = BatteryReadCache()
        // Cached entry still says "discharging" (e.g. the status read failed
        // once) but the last known state was charging: re-read after 30 s.
        cache.store(entry(status: .discharging, capturedAt: 1_000), for: deviceID)
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 1_029, chargingHint: true))
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 1_030, chargingHint: true))
        // Without the hint the 300 s TTL still applies.
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 1_030))
    }

    func testTTLsAreInjectable() {
        var cache = BatteryReadCache(ttl: 10, chargingTTL: 2)
        cache.store(entry(status: .full, capturedAt: 500), for: deviceID)
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 509))
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 510))

        cache.store(entry(status: .charging, capturedAt: 500), for: deviceID)
        XCTAssertNotNil(cache.cachedEntry(for: deviceID, now: 501))
        XCTAssertNil(cache.cachedEntry(for: deviceID, now: 502))
    }

    func testDefaultTTLNumbers() {
        let cache = BatteryReadCache()
        XCTAssertEqual(cache.ttl, 300)
        XCTAssertEqual(cache.chargingTTL, 30)
    }

    func testStoreReplacesEntryAndRetainsOnlyAttachedDevices() {
        var cache = BatteryReadCache()
        cache.store(entry(percent: 40, capturedAt: 100), for: "A")
        cache.store(entry(percent: 41, capturedAt: 200), for: "A")
        cache.store(entry(percent: 90, capturedAt: 100), for: "B")

        XCTAssertEqual(cache.entry(for: "A")?.percent, 41)

        cache.retain(deviceIDs: ["A"])
        XCTAssertNotNil(cache.entry(for: "A"))
        XCTAssertNil(cache.entry(for: "B"))

        cache.removeEntry(for: "A")
        XCTAssertNil(cache.entry(for: "A"))

        cache.store(entry(capturedAt: 300), for: "C")
        cache.removeAll()
        XCTAssertNil(cache.entry(for: "C"))
    }

    // MARK: - K65 PLUS Wireless identity

    func testK65PlusWirelessPIDs() {
        // Verified hardware IDs: keyboard (2.4 GHz / wired), the receiver
        // this Mac enumerates as 0x2B07, and the Bluetooth identity.
        XCTAssertTrue(KnownHIDDevice.isK65PlusWireless(pid: 0x2B10))
        XCTAssertTrue(KnownHIDDevice.isK65PlusWireless(pid: 0x2B11))
        XCTAssertTrue(KnownHIDDevice.isK65PlusWireless(pid: 0x2B07))
        XCTAssertTrue(KnownHIDDevice.isK65PlusWireless(pid: 0x1BEE))

        XCTAssertFalse(KnownHIDDevice.isK65PlusWireless(pid: 0x2B00))
        XCTAssertFalse(KnownHIDDevice.isK65PlusWireless(pid: 0x2B32))
        XCTAssertFalse(KnownHIDDevice.isK65PlusWireless(pid: 0x1B65))
    }

    func testK65PlusWirelessPIDsAreInCatalog() {
        let receiver = KnownHIDDevice.lookup(pid: 0x2B07)
        XCTAssertEqual(receiver.kind, .dongle)
        XCTAssertFalse(receiver.supportsLighting)

        let bluetooth = KnownHIDDevice.lookup(pid: 0x1BEE)
        XCTAssertEqual(bluetooth.kind, .keyboard)
        XCTAssertEqual(bluetooth.vid, corsairVendorID)

        let wireless = KnownHIDDevice.lookup(pid: 0x2B10)
        XCTAssertEqual(wireless.kind, .keyboard)
        XCTAssertTrue(wireless.supportsLighting)
    }

    // MARK: - NotificationProbeGate

    private let groupKey = "2B07:20120000"

    func testFullProbeGateCollapsesNotificationBurstToSingleProbe() {
        var gate = NotificationProbeGate()
        var accepted = 0
        // 25 notifications within 100 ms.
        for step in 0..<25 {
            if gate.shouldFullProbe(groupKey: groupKey, now: 10_000 + Double(step) * 0.004) {
                accepted += 1
            }
        }
        XCTAssertEqual(accepted, 1)
    }

    func testFullProbeGateRefusesWithinThirtySecondWindow() {
        var gate = NotificationProbeGate()
        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 1_000))
        XCTAssertFalse(gate.shouldFullProbe(groupKey: groupKey, now: 1_001))
        XCTAssertFalse(gate.shouldFullProbe(groupKey: groupKey, now: 1_029))
        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 1_030))
    }

    func testProbeWindowsArePerGroupKey() {
        var gate = NotificationProbeGate()
        XCTAssertTrue(gate.shouldFullProbe(groupKey: "A", now: 1_000))
        XCTAssertTrue(gate.shouldFullProbe(groupKey: "B", now: 1_000))
        XCTAssertFalse(gate.shouldFullProbe(groupKey: "A", now: 1_001))

        XCTAssertTrue(gate.shouldFastProbe(groupKey: "A", now: 1_000))
        XCTAssertTrue(gate.shouldFastProbe(groupKey: "B", now: 1_000))
        XCTAssertFalse(gate.shouldFastProbe(groupKey: "A", now: 1_000.5))
    }

    func testFastProbeGateThrottlesNotificationReports() {
        var gate = NotificationProbeGate()
        var accepted = 0
        for step in 0..<50 {
            if gate.shouldFastProbe(groupKey: groupKey, now: 500 + Double(step) * 0.002) {
                accepted += 1
            }
        }
        XCTAssertEqual(accepted, 1)
        XCTAssertFalse(gate.shouldFastProbe(groupKey: groupKey, now: 500.9))
        XCTAssertTrue(gate.shouldFastProbe(groupKey: groupKey, now: 501))
    }

    func testProbeGateIntervalsAreInjectable() {
        var gate = NotificationProbeGate(fullProbeInterval: 5, fastProbeInterval: 0.5)
        XCTAssertEqual(gate.fullProbeInterval, 5)
        XCTAssertEqual(gate.fastProbeInterval, 0.5)

        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 100))
        XCTAssertFalse(gate.shouldFullProbe(groupKey: groupKey, now: 104.9))
        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 105))

        XCTAssertTrue(gate.shouldFastProbe(groupKey: groupKey, now: 100))
        XCTAssertFalse(gate.shouldFastProbe(groupKey: groupKey, now: 100.4))
        XCTAssertTrue(gate.shouldFastProbe(groupKey: groupKey, now: 100.5))
    }

    func testProbeGateForgetsDisconnectedGroups() {
        var gate = NotificationProbeGate()
        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 100))
        XCTAssertFalse(gate.shouldFullProbe(groupKey: groupKey, now: 101))

        gate.forget(groupKey: groupKey)
        XCTAssertTrue(gate.shouldFullProbe(groupKey: groupKey, now: 102))

        gate.removeAll()
        XCTAssertTrue(gate.shouldFastProbe(groupKey: groupKey, now: 103))
    }

    func testProbeGateDefaultWindows() {
        let gate = NotificationProbeGate()
        XCTAssertEqual(gate.fullProbeInterval, 30)
        XCTAssertEqual(gate.fastProbeInterval, 1)
    }
}
