// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import FluxHIDCore
import Foundation

/// Phase 4c-1: derived projections of the single writable truth
/// (`FluxHIDStore.settings`). Stores own no engine references and never
/// write to each other — data flows down as snapshots from the
/// coordinator and up as callbacks. See docs/ARCHITECTURE.md §2/§5.

@MainActor
final class DeviceStore: ObservableObject {
    @Published private(set) var devices: [PeripheralState] = []
    @Published private(set) var hubWarnings: [USBHubWarning] = []
    @Published private(set) var icueStatus: ICUEStatus = ICUEStatus()
    @Published private(set) var connectionEvents: [ConnectionEvent] = []
    @Published private(set) var lowBatteryBannerDevice: String?

    func apply(devices: [PeripheralState]) { self.devices = devices }
    func apply(hubWarnings: [USBHubWarning]) { self.hubWarnings = hubWarnings }
    func apply(icueStatus: ICUEStatus) { self.icueStatus = icueStatus }
    func appendEvent(_ event: ConnectionEvent) {
        connectionEvents.insert(event, at: 0)
        if connectionEvents.count > 100 {
            connectionEvents.removeLast(connectionEvents.count - 100)
        }
    }
    func setLowBatteryBanner(_ value: String?) { lowBatteryBannerDevice = value }
    func clearEvents() { connectionEvents.removeAll() }

    var mice: [PeripheralState] { devices.filter { $0.kind == .mouse } }
    var keyboards: [PeripheralState] { devices.filter { $0.kind == .keyboard } }
    var dongles: [PeripheralState] { devices.filter { $0.kind == .dongle } }
    var primaryMouse: PeripheralState? { mice.first }
    var primaryKeyboard: PeripheralState? { keyboards.first }
    var controllableDevices: [PeripheralState] { devices.filter { $0.kind != .dongle } }
    var rgbDevices: [PeripheralState] {
        controllableDevices.filter { $0.capabilities.supportsBrightness || $0.capabilities.supportsRGB }
    }
    var batteryDevices: [PeripheralState] {
        controllableDevices.filter { $0.batteryPercent != nil }
    }
}

@MainActor
final class ProfileStore: ObservableObject {
    /// Read-only projection of the coordinator's settings. Mutations go
    /// through `FluxHIDStore` methods (commit-diff routing, Phase 4c-2).
    @Published private(set) var settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    func apply(_ updated: AppSettings) { settings = updated }

    var activeProfile: DeviceProfile { settings.activeProfile }
}

@MainActor
final class InputStore: ObservableObject {
    @Published private(set) var hasAccessibilityPermission: Bool = InputInterceptor.hasAccessibilityPermission
    @Published private(set) var isEventTapActive: Bool = false
    @Published private(set) var blockedChatterCount: Int = 0
    @Published private(set) var recentChatterEvents: [ChatterEvent] = []
    @Published private(set) var keyStats: [KeyChatterStat] = []
    @Published var lastObservedMouseButton: Int64?
    @Published var lastObservedVendorButton: VendorButtonEvent?
    @Published var isCapturingMouseButton: Bool = false

    func apply(snapshot: InputInterceptor.StatsSnapshot) {
        hasAccessibilityPermission = snapshot.hasAccessibilityPermission
        isEventTapActive = snapshot.isTapActive
        blockedChatterCount = snapshot.blockedCount
        recentChatterEvents = snapshot.recentChatterEvents
        keyStats = snapshot.keyStats
    }

    func setAccessibilityPermission(_ value: Bool) {
        hasAccessibilityPermission = value
    }
}
