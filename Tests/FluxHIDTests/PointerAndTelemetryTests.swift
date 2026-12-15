// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

// MARK: - Fakes
//
// These tests must never touch the real pointer preferences: the keys live
// in the *global* domain and are shared by the whole session.

final class FakePointerPreferences: PointerPreferencesStore, @unchecked Sendable {
    var linear: Bool?
    var scaling: Double?
    private(set) var runtimeAcceleration: [Double] = []
    private(set) var flushCount = 0

    init(linear: Bool? = nil, scaling: Double? = nil) {
        self.linear = linear
        self.scaling = scaling
    }

    func readLinear() -> Bool? { linear }
    func readScaling() -> Double? { scaling }
    func writeLinear(_ value: Bool?) { linear = value }
    func writeScaling(_ value: Double?) { scaling = value }
    func applyRuntimeAcceleration(_ value: Double) { runtimeAcceleration.append(value) }
    func flush() { flushCount += 1 }
}

final class FakePointerJournal: PointerSettingsJournal, @unchecked Sendable {
    var originals: PointerSettingsSnapshot?
    var written: PointerSettingsSnapshot?

    func loadOriginals() -> PointerSettingsSnapshot? { originals }
    func loadWritten() -> PointerSettingsSnapshot? { written }
    func save(originals: PointerSettingsSnapshot?, written: PointerSettingsSnapshot?) {
        self.originals = originals
        self.written = written
    }
}

final class PointerSettingsHygieneTests: XCTestCase {
    private func environment(
        linear: Bool? = false,
        scaling: Double? = 2.0
    ) -> (PointerControlEnvironment, FakePointerPreferences, FakePointerJournal) {
        let store = FakePointerPreferences(linear: linear, scaling: scaling)
        let journal = FakePointerJournal()
        return (PointerControlEnvironment(store: store, journal: journal), store, journal)
    }

    func testApplySnapshotsOriginalsBeforeWriting() {
        let (env, store, journal) = environment(linear: false, scaling: 2.0)

        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)

        XCTAssertEqual(store.linear, true)
        XCTAssertEqual(store.scaling, 1.0)
        XCTAssertEqual(store.runtimeAcceleration, [-1.0], "Acceleration off must reach IOHIDSystem live")
        XCTAssertEqual(journal.originals, PointerSettingsSnapshot(linear: false, scaling: 2.0))
        XCTAssertEqual(journal.written, PointerSettingsSnapshot(linear: true, scaling: 1.0))
    }

    func testSecondApplyKeepsTheFirstOriginals() {
        let (env, _, journal) = environment(linear: false, scaling: 2.0)

        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)
        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.5, in: env)

        XCTAssertEqual(
            journal.originals,
            PointerSettingsSnapshot(linear: false, scaling: 2.0),
            "Re-applying must not snapshot FluxHID's own values as originals"
        )
        XCTAssertEqual(journal.written, PointerSettingsSnapshot(linear: true, scaling: 1.5))
    }

    func testRestorePutsOriginalsBack() {
        let (env, store, journal) = environment(linear: false, scaling: 2.0)
        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)

        let restored = MouseAccelerationController.restoreOriginals(in: env)

        XCTAssertTrue(restored)
        XCTAssertEqual(store.linear, false)
        XCTAssertEqual(store.scaling, 2.0)
        XCTAssertEqual(store.runtimeAcceleration.last, 2.0)
        XCTAssertNil(journal.originals, "Ownership must be released after restoring")
        XCTAssertNil(journal.written)
    }

    func testRestoreRemovesKeysThatDidNotExistBefore() {
        let (env, store, _) = environment(linear: nil, scaling: nil)
        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)
        XCTAssertEqual(store.linear, true)

        XCTAssertTrue(MouseAccelerationController.restoreOriginals(in: env))
        XCTAssertNil(store.linear, "A key that was absent before must be removed, not set to false")
        XCTAssertNil(store.scaling)
    }

    func testRestoreDoesNotClobberAUserChange() {
        let (env, store, journal) = environment(linear: false, scaling: 2.0)
        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)
        // The user adjusts the pointer speed in System Settings while we run.
        store.scaling = 3.0

        let restored = MouseAccelerationController.restoreOriginals(in: env)

        XCTAssertFalse(restored, "Their choice wins over our snapshot")
        XCTAssertEqual(store.scaling, 3.0)
        XCTAssertNil(journal.originals)
    }

    func testRestoreOrResetFallsBackToRemovingTheOverride() {
        // Legacy state: keys were written by an older build that stored no
        // originals; only removing the keys can clean that up.
        let (env, store, _) = environment(linear: true, scaling: 1.0)

        let restoredOriginals = MouseAccelerationController.restoreOrReset(in: env)

        XCTAssertFalse(restoredOriginals)
        XCTAssertNil(store.linear)
        XCTAssertNil(store.scaling)
        XCTAssertEqual(store.runtimeAcceleration.last, 1.0)
    }

    func testStatusReportsOwnership() {
        let (env, store, _) = environment(linear: false, scaling: 2.0)

        XCTAssertFalse(MouseAccelerationController.status(in: env).isOwnedByFluxHID)

        MouseAccelerationController.apply(disableAcceleration: true, sensitivity: 1.0, in: env)
        let owned = MouseAccelerationController.status(in: env)
        XCTAssertTrue(owned.isOwnedByFluxHID)
        XCTAssertEqual(owned.originals, PointerSettingsSnapshot(linear: false, scaling: 2.0))
        XCTAssertEqual(owned.current, PointerSettingsSnapshot(linear: true, scaling: 1.0))
        XCTAssertTrue(owned.canRestoreOriginals)

        store.linear = false
        XCTAssertFalse(MouseAccelerationController.status(in: env).isOwnedByFluxHID)
    }

    func testOwnershipDetectionIgnoresTinyFloatDrift() {
        let written = PointerSettingsSnapshot(linear: true, scaling: 1.5)
        XCTAssertTrue(
            MouseAccelerationController.isOwned(
                current: PointerSettingsSnapshot(linear: true, scaling: 1.5000001),
                written: written
            )
        )
        XCTAssertFalse(
            MouseAccelerationController.isOwned(
                current: PointerSettingsSnapshot(linear: true, scaling: 1.6),
                written: written
            )
        )
        XCTAssertFalse(
            MouseAccelerationController.isOwned(
                current: PointerSettingsSnapshot(linear: true, scaling: nil),
                written: written
            ),
            "A removed scaling key was changed by someone else"
        )
    }
}

// MARK: - Tap telemetry

final class TapTelemetryTests: XCTestCase {
    func testAverageAndPercentiles() {
        var tracker = TapLatencyTracker()
        for value in 1...100 {
            tracker.record(Double(value))
        }

        XCTAssertEqual(tracker.count, 100)
        XCTAssertEqual(tracker.averageMicros, 50.5, accuracy: 0.001)
        XCTAssertEqual(tracker.percentileMicros(0.99), 99, accuracy: 0.001)
        // Rank = round((n - 1) * p) = round(49.5) = 50 → value 51.
        XCTAssertEqual(tracker.percentileMicros(0.5), 51, accuracy: 0.001)
        XCTAssertEqual(tracker.maxMicros, 100)
    }

    func testRingBufferKeepsOnlyTheLatestWindow() {
        var tracker = TapLatencyTracker()
        let capacity = TapLatencyTracker.capacity
        for value in 1...(capacity + 50) {
            tracker.record(Double(value))
        }

        XCTAssertEqual(tracker.count, capacity + 50, "Total count keeps growing")
        // The oldest 50 samples were evicted, so the window starts at 51.
        XCTAssertEqual(tracker.averageMicros, Double(51 + capacity + 50) / 2.0, accuracy: 0.5)
        XCTAssertEqual(tracker.maxMicros, Double(capacity + 50))
    }

    func testInvalidSamplesAreIgnored() {
        var tracker = TapLatencyTracker()
        tracker.record(-1)
        tracker.record(.nan)
        tracker.record(.infinity)

        XCTAssertEqual(tracker.count, 0)
        XCTAssertEqual(tracker.averageMicros, 0)
        XCTAssertEqual(tracker.maxMicros, 0)
    }

    func testResetClearsEverything() {
        var tracker = TapLatencyTracker()
        tracker.record(42)
        tracker.reset()

        XCTAssertEqual(tracker.count, 0)
        XCTAssertEqual(tracker.averageMicros, 0)
        XCTAssertEqual(tracker.maxMicros, 0)
    }
}

// MARK: - Sleep timeout persistence

final class SleepTimeoutPersistenceTests: XCTestCase {
    func testSleepTimeoutSurvivesCoding() throws {
        var profile = DeviceProfile(name: "Sleep")
        profile.setSleepTimeoutMinutes(30, forKey: "2B07:00100000")

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)

        XCTAssertEqual(decoded.sleepTimeoutMinutes(forKey: "2B07:00100000"), 30)
        XCTAssertNil(decoded.sleepTimeoutMinutes(forKey: "other"))
        XCTAssertNil(decoded.sleepTimeoutMinutes(forKey: nil))
    }

    func testSleepTimeoutCanBeCleared() {
        var profile = DeviceProfile()
        profile.setSleepTimeoutMinutes(15, forKey: "k")
        profile.setSleepTimeoutMinutes(nil, forKey: "k")
        XCTAssertNil(profile.sleepTimeoutMinutes(forKey: "k"))
    }

    func testSleepTimeoutSanitizesToFirmwareRange() {
        var profile = DeviceProfile()
        profile.setSleepTimeoutMinutes(999, forKey: "high")
        profile.setSleepTimeoutMinutes(-5, forKey: "low")

        profile.sanitize()

        XCTAssertEqual(profile.sleepTimeoutMinutes(forKey: "high"), 120)
        XCTAssertEqual(profile.sleepTimeoutMinutes(forKey: "low"), 0)
    }

    func testProfilesWithoutTheKeyStillDecode() throws {
        // Older settings.json files have no sleep-timeout map at all.
        let legacy = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Legacy"}"#
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.deviceSleepTimeoutMinutes.isEmpty)
        XCTAssertNil(decoded.sleepTimeoutMinutes(forKey: "k"))
    }
}

// MARK: - Profile ↔ hardware sync (cold start)

final class DeviceProfileSyncTests: XCTestCase {
    private func mouse(
        dpiX: Int?,
        dpiY: Int?,
        stage: Int? = 0,
        supportsDPI: Bool = true,
        pollingRate: PollingRate? = nil
    ) -> PeripheralState {
        PeripheralState(
            id: "2B00:0001:1",
            dongleKey: "2B00:0001",
            name: "Test Mouse",
            vid: 0x1B1C,
            pid: 0x2B00,
            kind: .mouse,
            capabilities: DeviceCapabilities(supportsDPI: supportsDPI, supportsPollingRate: true),
            childId: 1,
            locationID: 1,
            pollingRate: pollingRate,
            dpiX: dpiX,
            dpiY: dpiY,
            activeDpiStage: stage
        )
    }

    private let stages = [
        DPIStageConfig(name: "Low", dpiX: 800),
        DPIStageConfig(name: "High", dpiX: 1600)
    ]

    func testNoWriteWhenDeviceAlreadyMatches() {
        XCTAssertNil(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 800, dpiY: 800), stages: stages))
        XCTAssertNil(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 1600, dpiY: 1600, stage: 1), stages: stages))
    }

    func testWriteWhenDeviceDiffers() {
        // Device sits on stage 1 but with its own DPI → profile must be re-asserted.
        XCTAssertEqual(
            DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 2400, dpiY: 2400, stage: 1), stages: stages),
            1
        )
    }

    func testIgnoresDevicesWithoutDPI() {
        XCTAssertNil(
            DeviceProfileSync.dpiStageToReassert(
                device: mouse(dpiX: 800, dpiY: 800, supportsDPI: false),
                stages: stages
            )
        )
        XCTAssertNil(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: nil, dpiY: nil), stages: stages))
        XCTAssertNil(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 800, dpiY: 800), stages: []))
    }

    func testOutOfRangeStageIsClamped() {
        XCTAssertEqual(
            DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 400, dpiY: 400, stage: 9), stages: stages),
            1
        )
        // No stage reported at all: assume the first one.
        XCTAssertEqual(
            DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 400, dpiY: 400, stage: nil), stages: stages),
            0
        )
    }

    func testUnlinkedXYUsesPerAxisValues() {
        let unlinked = [
            DPIStageConfig(name: "Wide", dpiX: 800, dpiY: 1200, linkXY: false)
        ]
        XCTAssertNil(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 800, dpiY: 1200), stages: unlinked))
        XCTAssertEqual(DeviceProfileSync.dpiStageToReassert(device: mouse(dpiX: 800, dpiY: 800), stages: unlinked), 0)
    }

    func testPollingRateMismatch() {
        XCTAssertFalse(DeviceProfileSync.pollingRateMismatch(deviceRate: nil, preferred: .hz1000))
        XCTAssertFalse(DeviceProfileSync.pollingRateMismatch(deviceRate: .hz1000, preferred: .hz1000))
        XCTAssertTrue(DeviceProfileSync.pollingRateMismatch(deviceRate: .hz125, preferred: .hz1000))
        XCTAssertTrue(DeviceProfileSync.pollingRateMismatch(deviceRate: .hz1000, preferred: .hz500))
    }
}

// MARK: - Mouse attribution fallback

final class MouseAttributionFallbackTests: XCTestCase {
    override func tearDown() {
        MouseButtonPressTracker.shared.setSoleDeviceKey(nil)
        super.tearDown()
    }

    func testSoleMouseIsUsedWhenNothingMovedRecently() {
        MouseButtonPressTracker.shared.setSoleDeviceKey("mouse-a")
        // maxAge 0 disables the "recent activity" branch.
        XCTAssertEqual(MouseButtonPressTracker.shared.recentDeviceKey(maxAge: 0), "mouse-a")
    }

    func testRecentActivityWinsOverTheSoleMouse() {
        MouseButtonPressTracker.shared.setSoleDeviceKey("mouse-a")
        MouseButtonPressTracker.shared.record(deviceKey: "mouse-b")
        XCTAssertEqual(MouseButtonPressTracker.shared.recentDeviceKey(), "mouse-b")
    }

    func testNoFallbackWhenTheSoleKeyIsUnknown() {
        MouseButtonPressTracker.shared.setSoleDeviceKey(nil)
        XCTAssertNil(MouseButtonPressTracker.shared.recentDeviceKey(maxAge: 0))
    }
}

// MARK: - Battery trend

final class BatteryTrendTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func samples(_ values: [(hours: Double, percent: Int)]) -> [BatterySample] {
        values.map { BatterySample(timestamp: start.addingTimeInterval($0.hours * 3600), percent: $0.percent) }
    }

    func testDetectsDrainRate() {
        let trend = samples([(0, 100), (1, 96), (2, 92)])
        XCTAssertEqual(BatteryTrend.drainPercentPerHour(samples: trend) ?? 0, 4.0, accuracy: 0.001)
        XCTAssertEqual(BatteryTrend.analyze(trend)?.direction, .draining)
    }

    func testIgnoresChargingSegments() {
        let trend = samples([(0, 80), (1, 84), (2, 90)])
        XCTAssertNil(BatteryTrend.drainPercentPerHour(samples: trend))
        XCTAssertEqual(BatteryTrend.analyze(trend)?.direction, .charging)
    }

    func testFlatBatteryIsNotADrain() {
        let trend = samples([(0, 90), (1, 90), (3, 90)])
        XCTAssertNil(BatteryTrend.drainPercentPerHour(samples: trend))
        XCTAssertEqual(BatteryTrend.analyze(trend)?.direction, .flat)
    }

    func testNeedsEnoughSpanAndSamples() {
        XCTAssertNil(BatteryTrend.analyze([]))
        XCTAssertNil(BatteryTrend.analyze(samples([(0, 90)])))
        // Two samples one minute apart: pure noise.
        XCTAssertNil(BatteryTrend.analyze(samples([(0, 90), (1.0 / 60.0, 89)])))
    }

    func testUnsortedSamplesAreHandled() {
        let trend = samples([(2, 92), (0, 100), (1, 96)])
        XCTAssertEqual(BatteryTrend.drainPercentPerHour(samples: trend) ?? 0, 4.0, accuracy: 0.001)
    }

    func testRemainingHours() {
        XCTAssertEqual(
            BatteryTrend.estimatedRemainingHours(currentPercent: 92, drainPercentPerHour: 4) ?? 0,
            23,
            accuracy: 0.001
        )
        XCTAssertNil(BatteryTrend.estimatedRemainingHours(currentPercent: 92, drainPercentPerHour: 0.05))
        XCTAssertNil(BatteryTrend.estimatedRemainingHours(currentPercent: 0, drainPercentPerHour: 4))
    }
}

// MARK: - Menu-bar-only setting

final class MenuBarOnlySettingTests: XCTestCase {
    func testRoundTrip() throws {
        var settings = AppSettings()
        settings.menuBarOnly = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertTrue(decoded.menuBarOnly)
    }

    func testDefaultsToDockIcon() {
        XCTAssertFalse(AppSettings().menuBarOnly)
    }

    func testLegacySettingsWithoutTheKeyDecode() throws {
        let legacy = #"{"language":"en","profiles":[],"lowBatteryAlertsEnabled":true}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))
        XCTAssertFalse(decoded.menuBarOnly)
    }
}

// MARK: - Diagnostics dump

final class DiagnosticsDumpTests: XCTestCase {
    func testReportIncludesInputAndPointerSections() {
        let telemetry = TapTelemetry(
            eventCount: 120,
            passedCount: 110,
            swallowedByReason: [.chatter: 6, .guardWindow: 3, .binding: 1],
            averageMicros: 120,
            p99Micros: 480,
            maxMicros: 1200,
            eventsPerSecond: 15
        )
        let status = PointerSettingsStatus(
            current: PointerSettingsSnapshot(linear: true, scaling: 1.0),
            originals: PointerSettingsSnapshot(linear: false, scaling: 2.0),
            isOwnedByFluxHID: true
        )

        let report = DiagnosticsFormatter.markdownReport(
            devices: [],
            hubWarnings: [],
            icueStatus: ICUEStatus(),
            appVersion: "test",
            inputTelemetry: telemetry,
            pointerStatus: status
        )

        XCTAssertTrue(report.contains("#### Input Path"))
        XCTAssertTrue(report.contains("p99 480 µs"))
        XCTAssertTrue(report.contains("chatter: 6, guard/phantom: 3, binding: 1"))
        XCTAssertTrue(report.contains("#### Pointer Settings"))
        XCTAssertTrue(report.contains("acceleration off (linear)"))
        XCTAssertTrue(report.contains("scaling 2.00"))
        XCTAssertTrue(report.contains("Written by FluxHID: yes"))
    }

    func testReportWithoutOptionalSectionsStaysUnchanged() {
        let report = DiagnosticsFormatter.markdownReport(
            devices: [],
            hubWarnings: [],
            icueStatus: ICUEStatus(),
            appVersion: "test"
        )
        XCTAssertFalse(report.contains("#### Input Path"))
        XCTAssertFalse(report.contains("#### Pointer Settings"))
    }
}
