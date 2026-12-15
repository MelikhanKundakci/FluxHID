// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Combine
import FluxHIDCore
import Foundation
import ServiceManagement
import SwiftUI
@preconcurrency import UserNotifications

@MainActor
final class AppViewModel: ObservableObject {
    // Phase 4c-1: coordinator + derived projections (see FluxHIDStores.swift).
    // Views keep using this facade; stores own the published mirrors.
    let deviceStore: DeviceStore
    let profileStore: ProfileStore
    let inputStore: InputStore

    // Device mirrors (forwarded; writes go through deviceStore.apply* in callbacks)
    var devices: [PeripheralState] { deviceStore.devices }
    var hubWarnings: [USBHubWarning] { deviceStore.hubWarnings }
    var icueStatus: ICUEStatus { deviceStore.icueStatus }
    var connectionEvents: [ConnectionEvent] { deviceStore.connectionEvents }
    var lowBatteryBannerDevice: String? { deviceStore.lowBatteryBannerDevice }

    /// In-memory battery history for the drain-rate estimate.
    func batterySamples(for device: PeripheralState) -> [BatterySample] {
        deviceStore.batterySamples(for: device)
    }

    // Single writable truth. didSet captures the previous value and routes
    // through commit(old:) (Phase 4c-2): the diff decides which engines
    // actually need a push, instead of the old firehose.
    /// Menu-bar quick-select target when several DPI-capable mice exist.
    @Published var selectedDPIMouseID: String?
    /// Name of the mouse FluxHID attributed the last standard button press
    /// to (shown in the Mouse tab for verification).
    @Published var lastObservedMouseDeviceName: String?
    /// Pointer acceleration/sensitivity state, refreshed with the telemetry
    /// (reading the global preference domain on every SwiftUI render would
    /// be wasteful).
    @Published private(set) var pointerStatus: PointerSettingsStatus?

    @Published var settings: AppSettings {
        didSet {
            profileStore.apply(settings)
            commit(old: oldValue)
        }
    }

    // Input mirrors (forwarded)
    var hasAccessibilityPermission: Bool { inputStore.hasAccessibilityPermission }
    var isEventTapActive: Bool { inputStore.isEventTapActive }
    var blockedChatterCount: Int { inputStore.blockedChatterCount }
    var tapTelemetry: TapTelemetry { inputStore.telemetry }
    var recentChatterEvents: [ChatterEvent] { inputStore.recentChatterEvents }
    var keyStats: [KeyChatterStat] { inputStore.keyStats }
    var lastObservedMouseButton: Int64? {
        get { inputStore.lastObservedMouseButton }
        set { inputStore.lastObservedMouseButton = newValue }
    }
    var lastObservedVendorButton: VendorButtonEvent? {
        get { inputStore.lastObservedVendorButton }
        set { inputStore.lastObservedVendorButton = newValue }
    }
    var isCapturingMouseButton: Bool {
        get { inputStore.isCapturingMouseButton }
        set { inputStore.isCapturingMouseButton = newValue }
    }

    @Published var testTypingText: String = ""
    @Published var statusBannerMessage: String?

#if !APP_STORE
    /// Update check (daily auto-check + manual). Owned here so views badge it.
    let updateService = UpdateService()
    @Published private(set) var availableUpdateVersion: String?
#endif

    private let settingsStore = SettingsStore()
    private let hidManager = FluxHIDManager()
    private let inputInterceptor: InputInterceptor
    private let backgroundQueue = DispatchQueue(label: "dev.fluxhid.app.bg", qos: .utility)

    private var monitorTimer: Timer?
    private var tapRetryWorkItem: DispatchWorkItem?
    private var saveWorkItem: DispatchWorkItem?
    private var frontAppObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var didLogMissingPermission = false
    private var preSniperDPIs: [String: Int] = [:]
    private var lowBatteryAlertedIDs: Set<String> = []
    private var lastAppliedMouseAccel: Bool?
    private var lastAppliedMouseSens: Double?
    /// Device ids whose firmware sleep timeout was already pushed this
    /// session (pruned to attached devices on every device update).
    private var appliedSleepTimeoutKeys: Set<String> = []
    /// Devices whose active-profile settings were already re-asserted after
    /// this launch (pruned to attached devices, so a reconnect re-applies).
    private var profileSyncedDeviceIDs: Set<String> = []
    private var isCheckingICUE = false
    private var lastICUECheck: Date = .distantPast
    private var updateCancellables = Set<AnyCancellable>()

    init() {
        let loaded = settingsStore.load()
        self.deviceStore = DeviceStore()
        self.profileStore = ProfileStore(settings: loaded)
        self.inputStore = InputStore()
        self.settings = loaded
        self.inputInterceptor = InputInterceptor(profile: loaded.activeProfile, macros: loaded.macros)
        hidManager.logLanguage = loaded.language

        setupCallbacks()
        startServices()
        // Stores own the device/input mirrors; without forwarding their
        // objectWillChange the views (DPI readout, menu-bar battery) freeze
        // even though the data updates. This was the 2026-12 "DPI does not
        // update" regression after the store split.
        deviceStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &updateCancellables)
        inputStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &updateCancellables)
#if !APP_STORE
        updateService.checkOnLaunchIfDue()
        updateService.$availableUpdate
            .sink { [weak self] info in
                self?.availableUpdateVersion = info?.version
            }
            .store(in: &updateCancellables)
#endif
    }

    // MARK: - Localization Helpers

    func tr(_ key: String) -> String {
        L10n.tr(key, lang: settings.language)
    }

    func tr(_ key: String, _ args: CVarArg...) -> String {
        let format = L10n.tr(key, lang: settings.language)
        return String(format: format, arguments: args)
    }

    // MARK: - Computed Properties

    /// Read-only view of the active profile. Mutations go through
    /// `mutateActiveProfile(_:)` (Phase 4c-2) so `commit(old:)` sees a
    /// proper old→new diff; direct `viewModel.activeProfile.x =` writes
    /// from views are forbidden (they bypassed hardware routing).
    var activeProfile: DeviceProfile {
        settings.activeProfile
    }

    /// Single entry point for active-profile edits. The closure mutates a
    /// copy; assignment triggers `commit(old:)` diff routing. Navigation
    /// fix (2026-12-11): also push the snapshot unconditionally — relying
    /// solely on the didSet diff missed mutations that don't round-trip
    /// through `settings` assignment cleanly (e.g. `profiles[i].x =`),
    /// leaving the interceptor on a stale profile (dead side buttons).
    func mutateActiveProfile(_ edit: (inout DeviceProfile) -> Void) {
        var updated = settings.activeProfile
        edit(&updated)
        settings.activeProfile = updated
        inputInterceptor.pushSnapshot(settings.activeProfile, macros: settings.macros)
    }

    var mice: [PeripheralState] { deviceStore.mice }
    var keyboards: [PeripheralState] { deviceStore.keyboards }
    var dongles: [PeripheralState] { deviceStore.dongles }
    var primaryMouse: PeripheralState? { deviceStore.primaryMouse }

    var dpiMice: [PeripheralState] {
        deviceStore.mice.filter { $0.capabilities.supportsDPI }
    }

    /// Mouse targeted by the menu-bar quick select. The stored key is the
    /// stable `profileKey`, so re-enumeration does not reset the selection.
    var selectedDPIMouse: PeripheralState? {
        if let key = selectedDPIMouseID, let found = dpiMice.first(where: { $0.profileKey == key }) {
            return found
        }
        return dpiMice.first
    }

    /// First mouse that actually exposes DPI controls (menu-bar quick select,
    /// sniper). Kept for callers that do not need an explicit selection.
    var dpiCapableMouse: PeripheralState? {
        selectedDPIMouse
    }
    var primaryKeyboard: PeripheralState? { deviceStore.primaryKeyboard }
    var controllableDevices: [PeripheralState] { deviceStore.controllableDevices }
    var rgbDevices: [PeripheralState] { deviceStore.rgbDevices }
    var batteryDevices: [PeripheralState] { deviceStore.batteryDevices }

    /// App logo for the menu bar (falls back to the status symbol when the
    /// icon is unavailable, e.g. `swift run` without a bundle). The icon is
    /// cropped to its opaque bounds so no white/transparent margin shows.
    var menuBarIcon: NSImage? {
        guard let base = NSImage(named: NSImage.applicationIconName) else { return nil }
        let trimmed = Self.trimmedIcon(base) ?? base
        trimmed.size = NSSize(width: 18, height: 18)
        trimmed.isTemplate = false
        return trimmed
    }

    private static func trimmedIcon(_ image: NSImage) -> NSImage? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cg = rep.cgImage else { return nil }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                if pixels[(y * width + x) * 4 + 3] > 8 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let inset: CGFloat = 1
        let rect = CGRect(
            x: max(0, CGFloat(minX) - inset),
            y: max(0, CGFloat(minY) - inset),
            width: min(CGFloat(width), CGFloat(maxX - minX + 1) + inset * 2),
            height: min(CGFloat(height), CGFloat(maxY - minY + 1) + inset * 2)
        )
        guard let cropped = cg.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: rect.width, height: rect.height))
    }

    var menuBarSymbol: String {
        if !icueStatus.activeHIDConflicts.isEmpty || !hubWarnings.isEmpty {
            return "exclamationmark.triangle.fill"
        }
        return "bolt.shield.fill"
    }

    var menuBarTextBadge: String? {
        MenuBarBatteryDisplay.formatLabel(
            mode: settings.menuBarBatteryDisplay,
            selectedIDs: settings.menuBarSelectedDeviceIDs,
            devices: devices
        )
    }

    // MARK: - Lifecycle

    private func setupCallbacks() {
        hidManager.onDevicesChanged = { [weak self] updated in
            DispatchQueue.main.async {
                guard let self else { return }
                self.deviceStore.apply(devices: updated)
                self.deviceStore.recordBatterySamples(for: updated)
                let ids = Set(updated.map(\.id))
                if !self.knownDeviceIDs.isEmpty && !ids.subtracting(self.knownDeviceIDs).isEmpty {
                    self.inputInterceptor.suppressMouseButtons(for: 2.5)
                }
                self.knownDeviceIDs = ids
                self.appliedSleepTimeoutKeys.formIntersection(ids)
                self.profileSyncedDeviceIDs.formIntersection(ids)
                self.migrateLegacyVendorBindings(for: updated)
                self.syncThumbwheel(for: updated)
                self.flushPendingHardwareIfNeeded()
                self.applyStoredSleepTimeouts(for: updated)
                self.syncActiveProfileOnAttach(for: updated)
                self.ensureDefaultMenuBarSelection(for: updated)
                self.checkLowBattery(devices: updated)
            }
        }
        hidManager.onHubWarningsChanged = { [weak self] warnings in
            DispatchQueue.main.async {
                self?.deviceStore.apply(hubWarnings: warnings)
            }
        }
        hidManager.onEventLogged = { [weak self] event in
            DispatchQueue.main.async {
                self?.deviceStore.appendEvent(event)
            }
        }

        inputInterceptor.onStatsUpdated = { [weak self] snap in
            DispatchQueue.main.async {
                self?.inputStore.apply(snapshot: snap)
            }
        }

        inputInterceptor.onSniperModeChanged = { [weak self] active in
            DispatchQueue.main.async {
                self?.handleSniperMode(active: active)
            }
        }

        inputInterceptor.onDPIStageAction = { [weak self] action in
            self?.applyDPIStageAction(action)
        }

        inputInterceptor.onProfileCycleAction = { [weak self] forward in
            self?.cycleProfile(forward: forward)
        }

        inputInterceptor.onMouseButtonObserved = { [weak self] buttonNumber in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastObservedMouseButton = buttonNumber
                let trackerKey = MouseButtonPressTracker.shared.recentDeviceKey()
                self.lastObservedMouseDeviceName = self.mice
                    .first { $0.dongleKey == trackerKey }?.name
                if self.isCapturingMouseButton {
                    let btn = Int(buttonNumber)
                    if btn >= 5 {
                        self.addExtraMouseButton(btn, deviceKey: MouseButtonPressTracker.shared.recentDeviceKey())
                    }
                    self.stopMouseButtonCapture()
                }
            }
        }

        hidManager.onSuppressMouseButtons = { [weak self] duration in
            self?.inputInterceptor.suppressMouseButtons(for: duration)
        }
        hidManager.onThumbwheelTap = { [weak self] deviceKey in
            self?.handleThumbwheelTap(deviceKey: deviceKey)
        }
        hidManager.onVendorButtonEvent = { [weak self] event in
            DispatchQueue.main.async {
                self?.handleVendorButtonEvent(event)
            }
        }
    }

    private func startServices() {
        // Seed and start the tap before any HID interface is opened: mode
        // switches and interface opens can make devices emit phantom button
        // reports, which must be swallowed by the startup guard.
        inputInterceptor.pushSnapshot(settings.activeProfile, macros: settings.macros)
        _ = inputInterceptor.start()
        hidManager.start(pollIntervalSeconds: settings.pollIntervalSeconds)
        // Fast initial retries when Accessibility is granted shortly after
        // launch (macOS sometimes delivers the grant with delay); the slow
        // 12s monitor below remains as the safety net, not the primary path.
        tapRetryWorkItem?.cancel()
        let retry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if InputInterceptor.hasAccessibilityPermission && !self.isEventTapActive {
                _ = self.inputInterceptor.start()
            }
        }
        tapRetryWorkItem = retry
        backgroundQueue.asyncAfter(deadline: .now() + 0.5, execute: retry)
        let retry2 = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if InputInterceptor.hasAccessibilityPermission && !self.isEventTapActive {
                _ = self.inputInterceptor.start()
            }
        }
        backgroundQueue.asyncAfter(deadline: .now() + 2.0, execute: retry2)
        applyMouseAccelerationIfChanged(
            disableAccel: activeProfile.disableMouseAcceleration,
            sensitivity: activeProfile.mouseSensitivity
        )
        refreshSystemStatus()
        refreshDiagnostics()
        reconcileLaunchAtLoginOnLaunch()

        monitorTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAccessibilityQuick()
                // Scanning the process table (`/bin/ps`) every 5 s was pure
                // background churn while gaming; the iCUE conflict status
                // cannot change faster than this.
                self?.refreshICUEAsyncIfDue()
                self?.refreshDiagnostics()
            }
        }

        // Returning from System Settings (granting Accessibility) must
        // activate the tap immediately, not after the next timer tick.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAccessibilityQuick()
                self?.refreshLaunchAtLoginStatus()
            }
        }

        frontAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else { return }
            Task { @MainActor in
                self?.handleFrontAppChanged(bundleID: bundleID)
            }
        }
    }

    func shutdownCleanly() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        saveWorkItem?.cancel()
        try? settingsStore.save(settings)

        // The pointer keys live in the global preference domain and would
        // outlive the app (they survive reboots). Put the user's originals
        // back while we still can — that is the whole point of snapshotting.
        _ = MouseAccelerationController.restoreOriginals()

        if let obs = frontAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            frontAppObserver = nil
        }
        if let obs = activationObserver {
            NotificationCenter.default.removeObserver(obs)
            activationObserver = nil
        }
        // Keep the tap alive while the device leaves software mode: the
        // firmware can emit phantom button reports on that transition.
        inputInterceptor.suppressMouseButtons(for: 3.0)
        hidManager.restoreHardwareModeAndWait()
        // Firmware may emit the phantom reports a little after the mode
        // write; keep the guarded tap alive for a short grace period.
        if Thread.isMainThread {
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        }
        inputInterceptor.stop()
        hidManager.stop()
    }

    func refreshSystemStatus() {
        refreshAccessibilityQuick()
        refreshICUEAsyncIfDue(force: true)
    }

    private func refreshAccessibilityQuick() {
        let trusted = InputInterceptor.hasAccessibilityPermission
        if trusted != hasAccessibilityPermission {
            inputStore.setAccessibilityPermission(trusted)
        }
        if trusted && !isEventTapActive {
            _ = inputInterceptor.start()
            if isEventTapActive {
                didLogMissingPermission = false
            }
        }
        if !trusted && !didLogMissingPermission {
            didLogMissingPermission = true
            deviceStore.appendEvent(
                ConnectionEvent(
                    deviceName: "Input",
                    kind: .timeout,
                    detail: tr("log.tapPermissionMissing")
                )
            )
        }
    }

    /// Rate limits the process-table scan behind the iCUE conflict badge.
    private func refreshICUEAsyncIfDue(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastICUECheck) >= 60 else { return }
        lastICUECheck = Date()
        refreshICUEAsync()
    }

    private func refreshICUEAsync() {
        guard !isCheckingICUE else { return }
        isCheckingICUE = true
        backgroundQueue.async { [weak self] in
            let status = FluxHIDManager.detectICUEStatus()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCheckingICUE = false
                if status != self.icueStatus {
                    self.deviceStore.apply(icueStatus: status)
                    if !status.activeHIDConflicts.isEmpty {
                        let names = status.activeHIDConflicts.map(\.displayLabel).joined(separator: ", ")
                        self.deviceStore.appendEvent(
                            ConnectionEvent(deviceName: "iCUE", kind: .icueConflict, detail: names)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Profile & Battery Handling

    func activateProfile(_ profile: DeviceProfile) {
        let changed = settings.activeProfileID != profile.id
        settings.activeProfileID = profile.id
        // Navigation fix: always push the new active profile to the
        // interceptor first (don't rely on commit diff catching the ID
        // change — see mutateActiveProfile note).
        inputInterceptor.pushSnapshot(settings.activeProfile, macros: settings.macros)
        pushDesiredHardware(profile, force: true)
        applyStoredSleepTimeouts(for: devices, force: true)
        deviceStore.appendEvent(
            ConnectionEvent(deviceName: profile.name, kind: .info, detail: tr("log.profileActivated"))
        )
        if changed {
            ProfileSwitchBanner.show(text: tr("profile.switched", profile.name))
        }
    }

    private func cycleProfile(forward: Bool) {
        let profiles = settings.profiles
        guard profiles.count > 1,
              let index = profiles.firstIndex(where: { $0.id == settings.activeProfileID }) else {
            return
        }
        let offset = forward ? 1 : -1
        let next = profiles[(index + offset + profiles.count) % profiles.count]
        activateProfile(next)
    }

    private func handleFrontAppChanged(bundleID: String) {
        guard settings.autoSwitchProfiles else { return }
        if let matched = settings.profiles.first(where: {
            guard let linked = $0.linkedAppBundleID, !linked.isEmpty else { return false }
            return linked.caseInsensitiveCompare(bundleID) == .orderedSame
        }), matched.id != settings.activeProfileID {
            activateProfile(matched)
        }
    }

    /// Steps every DPI-capable mouse through the profile's five stages
    /// (a CGEventTap cannot tell which physical mouse fired the button).
    private func applyDPIStageAction(_ action: MouseButtonAction) {
        let targets = mice.filter { $0.isConnected && $0.capabilities.supportsDPI }
        guard !targets.isEmpty else { return }
        let direction: DPIStepDirection
        switch action {
        case .dpiUp: direction = .up
        case .dpiDown: direction = .down
        case .dpiCycle: direction = .cycle
        default: return
        }

        for mouse in targets {
            let stages = dpiStages(for: mouse).map(\.dpiX)
            guard let next = DPIStepper.next(current: mouse.dpiX, stages: stages, direction: direction) else {
                continue
            }
            hidManager.setDPI(device: mouse, dpiX: next)
        }
    }

    private func handleSniperMode(active: Bool) {
        // A CGEventTap cannot tell which physical mouse produced a button
        // event, so apply the sniper DPI to every DPI-capable mouse and
        // restore each one individually.
        let targets = mice.filter { $0.isConnected && $0.capabilities.supportsDPI }
        if active {
            for mouse in targets where preSniperDPIs[mouse.id] == nil {
                preSniperDPIs[mouse.id] = mouse.dpiX ?? dpiStages(for: mouse).first?.dpiX ?? 1600
            }
            for mouse in targets {
                hidManager.setDPI(device: mouse, dpiX: sniperDPI(for: mouse))
            }
        } else {
            for mouse in targets {
                if let restore = preSniperDPIs[mouse.id] {
                    hidManager.setDPI(device: mouse, dpiX: restore)
                }
            }
            preSniperDPIs.removeAll()
        }
    }

    private func ensureDefaultMenuBarSelection(for devices: [PeripheralState]) {
        guard settings.menuBarSelectedDeviceIDs.isEmpty else { return }
        let ids = devices.filter { $0.kind != .dongle && $0.batteryPercent != nil }.map(\.id)
        if !ids.isEmpty {
            settings.menuBarSelectedDeviceIDs = ids
        }
    }

    func toggleMenuBarDevice(id: String) {
        if let idx = settings.menuBarSelectedDeviceIDs.firstIndex(of: id) {
            settings.menuBarSelectedDeviceIDs.remove(at: idx)
        } else {
            settings.menuBarSelectedDeviceIDs.append(id)
        }
    }

    private func checkLowBattery(devices: [PeripheralState]) {
        guard settings.lowBatteryAlertsEnabled else {
            deviceStore.setLowBatteryBanner(nil)
            return
        }
        for dev in devices where dev.kind != .dongle {
            guard let bat = dev.batteryPercent else { continue }
            if bat <= settings.lowBatteryAlertThreshold && dev.batteryStatus != .charging {
                deviceStore.setLowBatteryBanner("\(dev.name) (\(bat)%)")
                if !lowBatteryAlertedIDs.contains(dev.id) {
                    lowBatteryAlertedIDs.insert(dev.id)
                    deviceStore.appendEvent(
                        ConnectionEvent(deviceName: dev.name, kind: .info, detail: tr("log.lowBattery", bat))
                    )
                    sendLowBatteryNotification(deviceName: dev.name, percent: bat)
                }
            } else if bat > settings.lowBatteryAlertThreshold + 5 {
                lowBatteryAlertedIDs.remove(dev.id)
                if lowBatteryBannerDevice?.hasPrefix(dev.name) == true {
                    deviceStore.setLowBatteryBanner(nil)
                }
            }
        }
    }

    // MARK: - Actions

    func rescanDevices() {
        hidManager.refreshAll()
        refreshSystemStatus()
    }

    func clearEvents() {
        deviceStore.clearEvents()
    }

    /// Plain-text export of the connection/event log for bug reports.
    func eventLogText() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let lines = connectionEvents.reversed().map { event in
            "\(formatter.string(from: event.timestamp)) [\(event.kind.rawValue)] \(event.deviceName): \(event.detail)"
        }
        return lines.joined(separator: "\n")
    }

    func copyEventLogToClipboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(eventLogText(), forType: .string)
    }

    func copyDiagnosticsDumpToClipboard() {
        let report = DiagnosticsFormatter.markdownReport(
            devices: devices,
            hubWarnings: hubWarnings,
            icueStatus: icueStatus,
            inputTelemetry: inputInterceptor.tapTelemetry(),
            pointerStatus: MouseAccelerationController.status()
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    private func sendLowBatteryNotification(deviceName: String, percent: Int) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let language = settings.language
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "FluxHID"
            content.body = L10n.tr("log.lowBatteryBody", lang: language, deviceName, percent)
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "dev.fluxhid.lowbat.\(deviceName)",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    func stopUserICUE() {
        backgroundQueue.async { [weak self] in
            _ = FluxHIDManager.terminateUserICUEProcesses()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self?.rescanDevices()
            }
        }
    }

    func stopRootICUEServices() {
        let result = FluxHIDManager.terminateRootICUEServicesWithAdminPrompt(language: settings.language)
        if !result.success, let msg = result.errorMessage {
            statusBannerMessage = msg
        } else {
            statusBannerMessage = nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.rescanDevices()
        }
    }

    func openAccessibilitySettings() {
        InputInterceptor.openAccessibilitySettings()
    }

    func revealAppInFinder() {
        InputInterceptor.revealAppInFinder()
    }

    func relaunchApp() {
        InputInterceptor.relaunchApp()
    }

    func setDPI(dpiX: Int, dpiY: Int? = nil, for device: PeripheralState) {
        hidManager.setDPI(device: device, dpiX: dpiX, dpiY: dpiY)
    }

    /// DPI stages for a specific device (own override or the profile set).
    func sniperDPI(for device: PeripheralState) -> Int {
        activeProfile.sniperDPI(forKey: device.profileKey)
    }

    func setSniperDPI(_ value: Int, for device: PeripheralState) {
        mutateActiveProfile { $0.setSniperDPI(value, forKey: device.profileKey) }
    }

    func dpiStages(for device: PeripheralState) -> [DPIStageConfig] {
        activeProfile.dpiStages(forKey: device.profileKey)
    }

    func updateDPIStage(for device: PeripheralState, index: Int, _ edit: (inout DPIStageConfig) -> Void) {
        var stages = dpiStages(for: device)
        guard stages.indices.contains(index) else { return }
        edit(&stages[index])
        mutateActiveProfile { $0.setDPIStages(stages, forKey: device.profileKey) }
    }

    /// Index of the stage matching the live DPI; used for highlighting.
    func currentStageIndex(for device: PeripheralState) -> Int? {
        let stages = dpiStages(for: device)
        if let stage = device.activeDpiStage, stages.indices.contains(Int(stage)) {
            return Int(stage)
        }
        guard let dpi = device.dpiX else { return nil }
        return stages.firstIndex { $0.dpiX == dpi }
    }

    func selectDPIStage(index: Int, for device: PeripheralState) {
        let stages = dpiStages(for: device)
        guard stages.indices.contains(index) else { return }
        let stage = stages[index]
        // Apply the concrete DPI as well: some devices ignore "select stage"
        // (HID++ has no onboard stage list) and Logitech only exposes setDPI.
        hidManager.setDPI(device: device, dpiX: stage.dpiX)
        if device.protocolKind == .bragi {
            hidManager.setDPIStage(device: device, stageIndex: index, stage: stage)
        }
    }

    func setSmartShift(mode: SmartShiftMode?, threshold: Int?, torque: Int?, for device: PeripheralState) {
        hidManager.setSmartShift(device: device, mode: mode, threshold: threshold, torque: torque)
    }

    func setDeviceBrightness(_ percent: Int, for device: PeripheralState) {
        hidManager.setBrightness(device: device, percent: percent)
    }

    func setPollingRate(_ rate: PollingRate, for device: PeripheralState) {
        mutateActiveProfile { $0.preferredPollingRate = rate }
        hidManager.setPollingRate(device: device, rate: rate)
    }

    func setSleepTimeout(minutes: Int, for device: PeripheralState) {
        // Persist per device: the firmware value is the only battery setting
        // that lives in the device itself, and without this it reverted to
        // the firmware default on every restart.
        mutateActiveProfile { $0.setSleepTimeoutMinutes(minutes, forKey: device.profileKey) }
        appliedSleepTimeoutKeys.insert(device.id)
        hidManager.setSleepTimeout(device: device, minutes: minutes)
    }

    /// Persisted sleep timeout for the picker (`nil` = never configured).
    func sleepTimeoutMinutes(for device: PeripheralState) -> Int? {
        activeProfile.sleepTimeoutMinutes(forKey: device.profileKey)
    }

    /// Pushes the stored firmware sleep timeout once per device, and again
    /// after a profile switch. Devices drop the value when they power-cycle,
    /// so a reconnect re-applies it (`appliedSleepTimeoutKeys` is pruned to
    /// the currently attached ids).
    private func applyStoredSleepTimeouts(for devices: [PeripheralState], force: Bool = false) {
        for device in devices where device.capabilities.supportsSleepTimer {
            guard force || !appliedSleepTimeoutKeys.contains(device.id) else { continue }
            guard let minutes = activeProfile.sleepTimeoutMinutes(forKey: device.profileKey) else { continue }
            appliedSleepTimeoutKeys.insert(device.id)
            hidManager.setSleepTimeout(device: device, minutes: minutes)
        }
    }

    /// Re-asserts the active profile on the hardware right after launch.
    ///
    /// Until now the profile reached the devices only when the user switched
    /// or edited it, so after a restart the UI claimed "solid #00C0E8 at
    /// 100 %" while the keyboard still showed whatever its firmware had.
    /// Only *real* mismatches are written (no DPI write, no mode switch when
    /// the device already matches), and the polling rate is deliberately
    /// left alone — it is a battery decision that Diagnostics/Mouse surface
    /// instead of overriding.
    private func syncActiveProfileOnAttach(for devices: [PeripheralState]) {
        for device in devices where device.kind != .dongle {
            guard !profileSyncedDeviceIDs.contains(device.id) else { continue }
            let supportsLighting = device.capabilities.supportsRGB || device.capabilities.supportsBrightness
            let supportsDPI = device.capabilities.supportsDPI
            guard supportsLighting || supportsDPI else { continue }

            var details: [String] = []
            if supportsLighting, activeProfile.rgb.effect != .hardware {
                hidManager.applyRGBConfig(activeProfile.rgb, to: [device])
                details.append(activeProfile.rgb.effect.displayName(in: settings.language))
            }
            if supportsDPI {
                let stages = activeProfile.dpiStages(forKey: device.profileKey)
                if let index = DeviceProfileSync.dpiStageToReassert(device: device, stages: stages),
                   index < stages.count {
                    hidManager.setDPIStage(device: device, stageIndex: index, stage: stages[index])
                    details.append("DPI \(stages[index].dpiX)")
                }
            }
            profileSyncedDeviceIDs.insert(device.id)
            guard !details.isEmpty else { continue }
            deviceStore.appendEvent(
                ConnectionEvent(
                    deviceName: device.name,
                    kind: .info,
                    detail: tr("log.profileReapplied", details.joined(separator: ", "))
                )
            )
        }
    }

    func setAngleSnapping(_ enabled: Bool, for device: PeripheralState) {
        mutateActiveProfile { $0.angleSnapping = enabled }
        hidManager.setAngleSnapping(device: device, enabled: enabled)
    }

    func applyRGB(_ config: RGBConfig, to targets: [PeripheralState]? = nil) {
        mutateActiveProfile { $0.rgb = config }
        hidManager.applyRGBConfig(config, to: targets)
    }

    func setBrightnessAll(_ percent: Int) {
        var config = activeProfile.rgb
        config.brightnessPercent = percent
        applyRGB(config, to: nil)
    }

    func resetChatterStats() {
        inputInterceptor.resetChatterStats()
    }

    func setPerKeyDebounce(keyCode: UInt16, ms: Double?) {
        mutateActiveProfile { profile in
            if let ms {
                profile.perKeyDebounceMs[keyCode] = ms
            } else {
                profile.perKeyDebounceMs.removeValue(forKey: keyCode)
            }
        }
    }

    func addKeyMacroBinding(from keyCode: UInt16, macroID: UUID?) {
        guard let macroID else { return }
        mutateActiveProfile { profile in
            profile.keyMacroBindings.removeAll { $0.fromKeyCode == keyCode }
            profile.keyMacroBindings.append(
                KeyMacroBinding(fromKeyCode: keyCode, macroID: macroID)
            )
        }
    }

    func removeKeyMacroBinding(id: UUID) {
        mutateActiveProfile { $0.keyMacroBindings.removeAll { $0.id == id } }
    }

    func setKeyMacroBindingEnabled(id: UUID, enabled: Bool) {
        mutateActiveProfile { profile in
            if let index = profile.keyMacroBindings.firstIndex(where: { $0.id == id }) {
                profile.keyMacroBindings[index].isEnabled = enabled
            }
        }
    }

    func addKeyRemap(from: UInt16, to: UInt16) {
        guard from != to else { return }
        mutateActiveProfile { profile in
            if let existingIdx = profile.keyRemaps.firstIndex(where: { $0.fromKeyCode == from }) {
                profile.keyRemaps[existingIdx] = KeyRemapRule(id: profile.keyRemaps[existingIdx].id, fromKeyCode: from, toKeyCode: to, isEnabled: true)
            } else {
                profile.keyRemaps.append(KeyRemapRule(fromKeyCode: from, toKeyCode: to))
            }
        }
    }

    func toggleKeyRemap(id: UUID, enabled: Bool) {
        mutateActiveProfile { profile in
            if let idx = profile.keyRemaps.firstIndex(where: { $0.id == id }) {
                profile.keyRemaps[idx].isEnabled = enabled
            }
        }
    }

    func removeKeyRemap(id: UUID) {
        mutateActiveProfile { $0.keyRemaps.removeAll { $0.id == id } }
    }

    func clearKeyRemaps() {
        mutateActiveProfile { $0.keyRemaps.removeAll() }
    }

    func startMouseButtonCapture() {
        isCapturingMouseButton = true
        inputInterceptor.setMouseButtonCaptureMode(true)
    }

    func stopMouseButtonCapture() {
        isCapturingMouseButton = false
        inputInterceptor.setMouseButtonCaptureMode(false)
    }

    func addExtraMouseButton(_ buttonNumber: Int) {
        guard buttonNumber >= 5 && buttonNumber <= 31 else { return }
        mutateActiveProfile { profile in
            if profile.extraMouseButtons[buttonNumber] == nil {
                profile.setBinding(MouseButtonBinding(action: .passthrough), forMouseButton: buttonNumber)
            }
        }
    }

    func addExtraMouseButton(_ buttonNumber: Int, deviceKey: String?) {
        guard let deviceKey else {
            addExtraMouseButton(buttonNumber)
            return
        }
        mutateActiveProfile { $0.addExtraMouseButton(buttonNumber, deviceKey: deviceKey) }
    }

    func setMouseButtonBinding(_ binding: MouseButtonBinding, for buttonNumber: Int) {
        mutateActiveProfile { $0.setBinding(binding, forMouseButton: buttonNumber) }
    }

    /// Per-device override; the shared binding stays as fallback.
    func setMouseButtonBinding(_ binding: MouseButtonBinding, for buttonNumber: Int, deviceKey: String) {
        mutateActiveProfile { $0.setBinding(binding, forMouseButton: buttonNumber, deviceKey: deviceKey) }
    }

    /// Lets games see the raw side buttons (mouse4/mouse5) instead of the
    /// Back/Forward mapping FluxHID installs. Apps that understand the raw
    /// buttons keep working; browsers simply get no navigation from them.
    func passSideButtonsThroughToGames(for mouse: PeripheralState?) {
        let passthrough = MouseButtonBinding(action: .passthrough)
        mutateActiveProfile { profile in
            if let key = mouse?.dongleKey {
                for buttonNumber in [3, 4] {
                    profile.setBinding(passthrough, forMouseButton: buttonNumber, deviceKey: key)
                }
            } else {
                profile.sideButtonBack = passthrough
                profile.sideButtonForward = passthrough
            }
        }
        deviceStore.appendEvent(
            ConnectionEvent(deviceName: mouse?.name ?? "Mouse", kind: .info, detail: tr("log.sideButtonsPassthrough"))
        )
    }

    func removeExtraMouseButton(_ buttonNumber: Int) {
        mutateActiveProfile { $0.removeExtraMouseButton(buttonNumber) }
    }

    func removeExtraMouseButton(_ buttonNumber: Int, deviceKey: String?) {
        mutateActiveProfile { $0.removeExtraMouseButton(buttonNumber, deviceKey: deviceKey) }
    }

    func setVendorButtonBinding(_ binding: MouseButtonBinding, for key: String) {
        mutateActiveProfile { $0.vendorButtonBindings[key] = binding }
    }

    func setVendorButtonBinding(_ binding: MouseButtonBinding, for key: String, deviceKey: String) {
        mutateActiveProfile { $0.setVendorBinding(binding, for: key, deviceKey: deviceKey) }
    }

    func removeVendorButtonBinding(for key: String) {
        mutateActiveProfile { $0.vendorButtonBindings.removeValue(forKey: key) }
    }

    func removeVendorButtonBinding(for key: String, deviceKey: String?) {
        mutateActiveProfile { $0.removeVendorBinding(for: key, deviceKey: deviceKey) }
    }

    func thumbwheelEnabled(for device: PeripheralState) -> Bool {
        activeProfile.thumbwheelEnabled(forKey: device.dongleKey)
    }

    func setThumbwheelEnabled(_ enabled: Bool, for device: PeripheralState) {
        mutateActiveProfile { $0.setThumbwheelEnabled(enabled, forKey: device.dongleKey) }
        hidManager.setThumbwheelDiverted(device: device, enabled: enabled)
    }

    func thumbwheelBinding(for device: PeripheralState) -> MouseButtonBinding {
        activeProfile.thumbwheelTapBinding(forKey: device.dongleKey)
    }

    func setThumbwheelBinding(_ binding: MouseButtonBinding, for device: PeripheralState) {
        mutateActiveProfile { $0.setThumbwheelTapBinding(binding, forKey: device.dongleKey) }
    }

    private func syncThumbwheel(for devices: [PeripheralState]) {
        for device in devices where device.capabilities.supportsThumbwheel {
            hidManager.setThumbwheelDiverted(
                device: device,
                enabled: activeProfile.thumbwheelEnabled(forKey: device.dongleKey)
            )
        }
    }

    private func handleThumbwheelTap(deviceKey: String) {
        let binding = activeProfile.thumbwheelTapBinding(forKey: deviceKey)
        if let macroID = binding.macroID, let macro = settings.macros.first(where: { $0.id == macroID }) {
            MacroRunner.run(macro)
        } else if binding.action == .customShortcut || binding.action == .openTarget {
            InputInterceptor.triggerBinding(binding)
        } else if binding.action != .passthrough {
            InputInterceptor.triggerAction(binding.action)
        }
    }

    /// Vendor keys relevant to the selected device (keys embed the device PID).
    /// Extra buttons shown for a device: its own explicit set; legacy
    /// profile-wide buttons only belong to the first mouse.
    func configuredExtraButtons(for device: PeripheralState?) -> [Int] {
        guard let device else { return activeProfile.configuredExtraButtonNumbers }
        let key = device.dongleKey
        if let explicit = activeProfile.deviceExtraButtons[key] {
            var numbers = Set(explicit)
            if let bindings = activeProfile.deviceMouseBindings[key] {
                numbers.formUnion(bindings.keys.filter { $0 >= 5 })
            }
            return numbers.sorted()
        }
        guard device.id == mice.first?.id else { return [] }
        return activeProfile.configuredExtraButtonNumbers
    }

    func vendorKeys(for device: PeripheralState?) -> [String] {
        let deviceKey = device?.dongleKey
        var keys = Set(activeProfile.vendorButtonBindings.keys)
        if let deviceKey, let overrides = activeProfile.deviceVendorButtonBindings[deviceKey] {
            keys.formUnion(overrides.keys)
        }
        guard let device else { return keys.sorted() }
        let pid = String(format: "%04X", device.pid)
        return keys.filter { $0.contains(pid) }.sorted()
    }

    func vendorBinding(for key: String, device: PeripheralState?) -> MouseButtonBinding {
        activeProfile.vendorBinding(for: key, deviceKey: device?.dongleKey)
    }

    /// Copies legacy profile-wide vendor bindings into the matching device
    /// once, so subsequent edits stay device-scoped.
    private func migrateLegacyVendorBindings(for devices: [PeripheralState]) {
        let candidates = devices.filter { $0.kind != .dongle && !migratedVendorDeviceKeys.contains($0.dongleKey) }
        guard !candidates.isEmpty else { return }
        var changed = false
        var profile = activeProfile
        for device in candidates {
            let pid = String(format: "%04X", device.pid)
            for (key, binding) in profile.vendorButtonBindings where key.contains(pid) {
                if profile.deviceVendorButtonBindings[device.dongleKey]?[key] == nil {
                    profile.setVendorBinding(binding, for: key, deviceKey: device.dongleKey)
                    changed = true
                }
            }
            migratedVendorDeviceKeys.insert(device.dongleKey)
        }
        if changed {
            settings.activeProfile = profile
            inputInterceptor.pushSnapshot(profile, macros: settings.macros)
        }
    }

    private func handleVendorButtonEvent(_ event: VendorButtonEvent) {
        if inputInterceptor.isMouseButtonGuardActive {
            return
        }
        if event.isPressed {
            lastObservedVendorButton = event
            if isCapturingMouseButton {
                mutateActiveProfile { profile in
                    if profile.deviceVendorButtonBindings[event.groupKey]?[event.buttonKey] == nil {
                        profile.setVendorBinding(
                            MouseButtonBinding(action: .passthrough),
                            for: event.buttonKey,
                            deviceKey: event.groupKey
                        )
                    }
                }
                stopMouseButtonCapture()
                return
            }

            let binding = activeProfile.vendorBinding(for: event.buttonKey, deviceKey: event.groupKey)
            if let macroID = binding.macroID, let macro = settings.macros.first(where: { $0.id == macroID }) {
                MacroRunner.run(macro)
            } else if binding.action == .sniperDPI {
                handleSniperMode(active: true)
            } else if [.dpiUp, .dpiDown, .dpiCycle].contains(binding.action) {
                applyDPIStageAction(binding.action)
            } else if binding.action == .nextProfile || binding.action == .previousProfile {
                cycleProfile(forward: binding.action == .nextProfile)
            } else if binding.action == .customShortcut || binding.action == .openTarget {
                InputInterceptor.triggerBinding(binding)
            } else if binding.action != .passthrough {
                InputInterceptor.triggerAction(binding.action)
            }
        } else if activeProfile.vendorBinding(for: event.buttonKey, deviceKey: event.groupKey).action == .sniperDPI {
            handleSniperMode(active: false)
        }
    }

    func addMacro(name: String, text: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var macro = MacroDefinition(name: trimmed)
        if !text.isEmpty {
            macro.steps.append(.text(text))
        }
        settings.macros.append(macro)
    }

    func addMacroStep(macroID: UUID, step: MacroStep) {
        guard let index = settings.macros.firstIndex(where: { $0.id == macroID }) else { return }
        settings.macros[index].steps.append(step)
    }

    func updateMacroStep(macroID: UUID, stepID: UUID, _ edit: (inout MacroStep) -> Void) {
        guard let macroIndex = settings.macros.firstIndex(where: { $0.id == macroID }),
              let stepIndex = settings.macros[macroIndex].steps.firstIndex(where: { $0.id == stepID }) else {
            return
        }
        edit(&settings.macros[macroIndex].steps[stepIndex])
    }

    func removeMacroStep(macroID: UUID, stepID: UUID) {
        guard let macroIndex = settings.macros.firstIndex(where: { $0.id == macroID }) else { return }
        settings.macros[macroIndex].steps.removeAll { $0.id == stepID }
    }

    func moveMacroStep(macroID: UUID, stepID: UUID, offset: Int) {
        guard let macroIndex = settings.macros.firstIndex(where: { $0.id == macroID }),
              let stepIndex = settings.macros[macroIndex].steps.firstIndex(where: { $0.id == stepID }) else {
            return
        }
        let target = stepIndex + offset
        guard settings.macros[macroIndex].steps.indices.contains(target) else { return }
        settings.macros[macroIndex].steps.swapAt(stepIndex, target)
    }

    func testRunMacro(_ macro: MacroDefinition) {
        ProfileSwitchBanner.show(text: tr("macro.testCountdown"), duration: 2.2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            MacroRunner.run(macro)
        }
    }

    func duplicateMacro(id: UUID) {
        guard let source = settings.macros.first(where: { $0.id == id }) else { return }
        var copy = MacroDefinition(name: "\(source.name) Copy")
        copy.steps = source.steps.map { step in
            MacroStep(
                kind: step.kind,
                text: step.text,
                keyCode: step.keyCode,
                modifiersRaw: step.modifiersRaw,
                delayMs: step.delayMs
            )
        }
        settings.macros.append(copy)
    }

    func deleteMacro(id: UUID) {
        settings.macros.removeAll { $0.id == id }
        for i in settings.profiles.indices {
            settings.profiles[i].keyMacroBindings.removeAll { $0.macroID == id }
            for (key, binding) in settings.profiles[i].deviceThumbwheelTapBindings where binding.macroID == id {
                settings.profiles[i].deviceThumbwheelTapBindings[key] = MouseButtonBinding(action: .passthrough)
            }
        }
        for i in settings.profiles.indices {
            if settings.profiles[i].sideButtonBack.macroID == id {
                settings.profiles[i].sideButtonBack = MouseButtonBinding(action: .nativeSwipeBack)
            }
            if settings.profiles[i].sideButtonForward.macroID == id {
                settings.profiles[i].sideButtonForward = MouseButtonBinding(action: .nativeSwipeForward)
            }
            if settings.profiles[i].middleButton.macroID == id {
                settings.profiles[i].middleButton = MouseButtonBinding(action: .passthrough)
            }
            if settings.profiles[i].extraButton5.macroID == id {
                settings.profiles[i].extraButton5 = MouseButtonBinding(action: .passthrough)
            }
            for (btn, binding) in settings.profiles[i].extraMouseButtons where binding.macroID == id {
                settings.profiles[i].extraMouseButtons[btn] = MouseButtonBinding(action: .passthrough)
            }
            for (key, binding) in settings.profiles[i].vendorButtonBindings where binding.macroID == id {
                settings.profiles[i].vendorButtonBindings[key] = MouseButtonBinding(action: .passthrough)
            }
        }
    }

    func createProfile(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var created = DeviceProfile(name: trimmed)
        created.sanitize()
        settings.profiles.append(created)
        activateProfile(created)
    }

    func duplicateProfile(_ profile: DeviceProfile) {
        let copy = DeviceProfile(
            name: "\(profile.name) \(tr("log.profileCopySuffix"))",
            linkedAppBundleID: nil,
            dpiStages: profile.dpiStages.map { DPIStageConfig(name: $0.name, dpiX: $0.dpiX, dpiY: $0.dpiY, linkXY: $0.linkXY, colorHex: $0.colorHex) },
            deviceDPIStages: profile.deviceDPIStages,
            sniperDPI: profile.sniperDPI,
            deviceSniperDPI: profile.deviceSniperDPI,
            preferredPollingRate: profile.preferredPollingRate,
            angleSnapping: profile.angleSnapping,
            disableMouseAcceleration: profile.disableMouseAcceleration,
            mouseSensitivity: profile.mouseSensitivity,
            mouseReverseScroll: profile.mouseReverseScroll,
            mouseScrollMultiplier: profile.mouseScrollMultiplier,
            sideButtonBack: profile.sideButtonBack,
            sideButtonForward: profile.sideButtonForward,
            middleButton: profile.middleButton,
            extraButton5: profile.extraButton5,
            extraMouseButtons: profile.extraMouseButtons,
            vendorButtonBindings: profile.vendorButtonBindings,
            deviceMouseBindings: profile.deviceMouseBindings,
            deviceExtraButtons: profile.deviceExtraButtons,
            deviceVendorButtonBindings: profile.deviceVendorButtonBindings,
            deviceThumbwheelEnabled: profile.deviceThumbwheelEnabled,
            deviceThumbwheelTapBindings: profile.deviceThumbwheelTapBindings,
            antiChatterEnabled: profile.antiChatterEnabled,
            debounceThresholdMs: profile.debounceThresholdMs,
            perKeyDebounceMs: profile.perKeyDebounceMs,
            swapCommandOption: profile.swapCommandOption,
            capsLockToEscape: profile.capsLockToEscape,
            keyRemaps: profile.keyRemaps,
            keyMacroBindings: profile.keyMacroBindings,
            rgb: profile.rgb
        )
        settings.profiles.append(copy)
        activateProfile(copy)
    }

    func deleteProfile(id: UUID) {
        guard settings.profiles.count > 1 else { return }
        settings.profiles.removeAll { $0.id == id }
        if settings.activeProfileID == id, let first = settings.profiles.first {
            activateProfile(first)
        }
    }

    func updateProfile(id: UUID, _ update: (inout DeviceProfile) -> Void) {
        guard let idx = settings.profiles.firstIndex(where: { $0.id == id }) else { return }
        var updated = settings.profiles[idx]
        update(&updated)
        settings.profiles[idx] = updated
        // Navigation fix: editing the ACTIVE profile must reach the
        // interceptor immediately (didSet diff alone was unreliable for
        // in-place array-element writes).
        if settings.profiles[idx].id == settings.activeProfileID {
            inputInterceptor.pushSnapshot(settings.activeProfile, macros: settings.macros)
        }
    }

    func exportProfileJSON(_ profile: DeviceProfile) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(profile.name).fluxprofile.json"
        if panel.runModal() == .OK, let url = panel.url {
            if let data = try? SettingsStore.encodeProfile(profile) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func importProfileJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url),
           let imported = try? SettingsStore.decodeProfile(from: data) {
            let renamed = DeviceProfile(
                name: imported.name,
                linkedAppBundleID: imported.linkedAppBundleID,
                dpiStages: imported.dpiStages,
                deviceDPIStages: imported.deviceDPIStages,
                sniperDPI: imported.sniperDPI,
                deviceSniperDPI: imported.deviceSniperDPI,
                preferredPollingRate: imported.preferredPollingRate,
                angleSnapping: imported.angleSnapping,
                disableMouseAcceleration: imported.disableMouseAcceleration,
                mouseSensitivity: imported.mouseSensitivity,
                mouseReverseScroll: imported.mouseReverseScroll,
                mouseScrollMultiplier: imported.mouseScrollMultiplier,
                sideButtonBack: imported.sideButtonBack,
                sideButtonForward: imported.sideButtonForward,
                middleButton: imported.middleButton,
                extraButton5: imported.extraButton5,
                extraMouseButtons: imported.extraMouseButtons,
                vendorButtonBindings: imported.vendorButtonBindings,
                deviceMouseBindings: imported.deviceMouseBindings,
                deviceExtraButtons: imported.deviceExtraButtons,
                deviceVendorButtonBindings: imported.deviceVendorButtonBindings,
                deviceThumbwheelEnabled: imported.deviceThumbwheelEnabled,
                deviceThumbwheelTapBindings: imported.deviceThumbwheelTapBindings,
                antiChatterEnabled: imported.antiChatterEnabled,
                debounceThresholdMs: imported.debounceThresholdMs,
                perKeyDebounceMs: imported.perKeyDebounceMs,
                swapCommandOption: imported.swapCommandOption,
                capsLockToEscape: imported.capsLockToEscape,
                keyRemaps: imported.keyRemaps,
                keyMacroBindings: imported.keyMacroBindings,
                rgb: imported.rgb
            )
            settings.profiles.append(renamed)
            activateProfile(renamed)
        }
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            deviceStore.appendEvent(
                ConnectionEvent(deviceName: "Autostart", kind: .info, detail: error.localizedDescription)
            )
        }
        refreshLaunchAtLoginStatus()
    }

    // MARK: - Login item truth
    //
    // The toggle used to reflect only the stored preference. macOS can
    // require approval (or the user can disable the login item in System
    // Settings), in which case the driver silently does not start after a
    // reboot — side buttons revert to Back/Forward and the profile is never
    // applied. So the UI reads the real status, not the wish.

    /// Live state of the login item (`SMAppService`).
    @Published private(set) var launchAtLoginStatus: SMAppService.Status = SMAppService.mainApp.status

    var isLaunchAtLoginActive: Bool { launchAtLoginStatus == .enabled }

    /// Desired-but-not-effective: macOS wants the user to approve it.
    var launchAtLoginNeedsApproval: Bool {
        settings.launchAtLogin && launchAtLoginStatus != .enabled
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLoginStatus = SMAppService.mainApp.status
    }

    /// Called once after launch so an ineffective login item is visible in
    /// the event log instead of only in System Settings.
    private func reconcileLaunchAtLoginOnLaunch() {
        refreshLaunchAtLoginStatus()
        guard settings.launchAtLogin, launchAtLoginStatus != .enabled else { return }
        deviceStore.appendEvent(
            ConnectionEvent(
                deviceName: "Autostart",
                kind: .timeout,
                detail: launchAtLoginStatus == .requiresApproval
                    ? tr("log.launchAtLoginNeedsApproval")
                    : tr("log.launchAtLoginInactive")
            )
        )
    }

    func openLoginItemsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Emergency exit from software mode: if lighting or vendor buttons are
    /// stuck (typically after a force-quit while a device was host-driven),
    /// hand the device back to its firmware.
    func restoreHardwareModes() {
        hidManager.restoreHardwareModeAllSync()
        deviceStore.appendEvent(
            ConnectionEvent(deviceName: "Lighting", kind: .info, detail: tr("log.hardwareRestored"))
        )
    }


    private func applyMouseAccelerationIfChanged(disableAccel: Bool, sensitivity: Double) {
        guard lastAppliedMouseAccel != disableAccel || lastAppliedMouseSens != sensitivity else {
            return
        }
        lastAppliedMouseAccel = disableAccel
        lastAppliedMouseSens = sensitivity
        backgroundQueue.async {
            MouseAccelerationController.apply(disableAcceleration: disableAccel, sensitivity: sensitivity)
        }
    }

    // MARK: - Pointer settings hygiene
    //
    // The acceleration/sensitivity keys live in the *global* preference
    // domain, so they outlive the app. The controller snapshots the values
    // it replaces; these accessors expose that state and let the user undo
    // it (Diagnostics) without digging in System Settings.

    /// Pulls tap throughput/latency and the pointer-settings snapshot for
    /// Diagnostics. Called from the 5 s monitor so the numbers stay live
    /// without extra timers.
    func refreshDiagnostics() {
        inputStore.apply(telemetry: inputInterceptor.tapTelemetry())
        pointerStatus = MouseAccelerationController.status()
    }

    // MARK: - Input self-test

    enum InputSelfTestState: Equatable {
        case idle
        case running(started: Date)
        case passed(elapsedMs: Double, averageMicros: Double)
        case failedNoTap
        case failedNoEvent
    }

    @Published private(set) var inputSelfTest: InputSelfTestState = .idle
    private var inputSelfTestTimer: Timer?
    private var inputSelfTestBaseline = 0
    private static let inputSelfTestTimeout: TimeInterval = 10

    /// End-to-end check of the input path: asks the user to press a key and
    /// verifies that the event actually reached the tap. Turns "it sometimes
    /// does not work" into something measurable.
    func startInputSelfTest() {
        inputSelfTestTimer?.invalidate()
        inputSelfTestTimer = nil
        guard isEventTapActive else {
            inputSelfTest = .failedNoTap
            return
        }
        inputSelfTestBaseline = inputInterceptor.processedEventCount()
        inputSelfTest = .running(started: Date())
        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickInputSelfTest() }
        }
        inputSelfTestTimer = timer
    }

    func cancelInputSelfTest() {
        inputSelfTestTimer?.invalidate()
        inputSelfTestTimer = nil
        if case .running = inputSelfTest {
            inputSelfTest = .idle
        }
    }

    private func tickInputSelfTest() {
        guard case .running(let started) = inputSelfTest else {
            inputSelfTestTimer?.invalidate()
            inputSelfTestTimer = nil
            return
        }
        let elapsed = Date().timeIntervalSince(started)
        if inputInterceptor.processedEventCount() > inputSelfTestBaseline {
            inputSelfTestTimer?.invalidate()
            inputSelfTestTimer = nil
            let telemetry = inputInterceptor.tapTelemetry()
            inputSelfTest = .passed(elapsedMs: elapsed * 1000, averageMicros: telemetry.averageMicros)
            deviceStore.appendEvent(
                ConnectionEvent(
                    deviceName: "Input",
                    kind: .info,
                    detail: tr("log.selfTestPassed", Int(elapsed * 1000))
                )
            )
            return
        }
        if elapsed >= Self.inputSelfTestTimeout {
            inputSelfTestTimer?.invalidate()
            inputSelfTestTimer = nil
            inputSelfTest = .failedNoEvent
            deviceStore.appendEvent(
                ConnectionEvent(deviceName: "Input", kind: .timeout, detail: tr("log.selfTestFailed"))
            )
        }
    }

    /// Restores the snapshotted originals, or removes FluxHID's override when
    /// the originals predate the snapshot support.
    func restorePointerSettings() {
        performPointerReset { MouseAccelerationController.restoreOrReset() }
    }

    /// Removes FluxHID's override entirely, so macOS falls back to its own
    /// defaults. The right button for systems whose originals were already
    /// overwritten by an older build (nothing was snapshotted back then).
    func resetPointerSettingsToSystemDefaults() {
        performPointerReset { MouseAccelerationController.resetToSystemDefaults(); return false }
    }

    private func performPointerReset(_ work: @escaping () -> Bool) {
        backgroundQueue.async { [weak self] in
            let restoredOriginals = work()
            DispatchQueue.main.async {
                guard let self else { return }
                self.deviceStore.appendEvent(
                    ConnectionEvent(
                        deviceName: "Pointer",
                        kind: .info,
                        detail: restoredOriginals
                            ? self.tr("diag.pointerRestored")
                            : self.tr("diag.pointerReset")
                    )
                )
                self.lastAppliedMouseAccel = nil
                self.lastAppliedMouseSens = nil
                self.refreshDiagnostics()
            }
        }
    }

    /// Desired hardware state pushed to the manager when a mouse appears.
    /// Set on every profile activation/edit; flushed from
    /// `onDevicesChanged` (bugfix 4c-2 #1: previously a profile activated
    /// with no mouse connected was silently dropped).
    private var pendingHardwareProfile: DeviceProfile?
    private var knownDeviceIDs: Set<String> = []
    private var migratedVendorDeviceKeys: Set<String> = []

    /// Explicit commit-diff routing (Phase 4c-2). Replaces the old
    /// didSet firehose (full snapshot push on *any* change):
    /// - input-relevant fields (active profile fields incl. chatter/
    ///   remaps/bindings/scroll/accel, or macros) -> snapshot push
    /// - hardware-relevant edit of the *active* profile -> immediate
    ///   push if a mouse is present, else pendingDesiredHardware flush
    /// - globals (language/poll interval) -> only their consumers
    /// Saving is debounced exactly as before.
    private func commit(old: AppSettings) {
        let new = settings
        if new == old { return }

        let profile = new.activeProfile
        let oldProfile = old.activeProfile

        if new.language != old.language {
            hidManager.logLanguage = new.language
        }
        if new.pollIntervalSeconds != old.pollIntervalSeconds {
            hidManager.updatePollInterval(new.pollIntervalSeconds)
        }

        let inputChanged =
            new.activeProfileID != old.activeProfileID ||
            profile.antiChatterEnabled != oldProfile.antiChatterEnabled ||
            profile.debounceThresholdMs != oldProfile.debounceThresholdMs ||
            profile.perKeyDebounceMs != oldProfile.perKeyDebounceMs ||
            profile.keyRemaps != oldProfile.keyRemaps ||
            profile.swapCommandOption != oldProfile.swapCommandOption ||
            profile.capsLockToEscape != oldProfile.capsLockToEscape ||
            profile.sideButtonBack != oldProfile.sideButtonBack ||
            profile.sideButtonForward != oldProfile.sideButtonForward ||
            profile.middleButton != oldProfile.middleButton ||
            profile.extraButton5 != oldProfile.extraButton5 ||
            profile.extraMouseButtons != oldProfile.extraMouseButtons ||
            profile.vendorButtonBindings != oldProfile.vendorButtonBindings ||
            profile.mouseReverseScroll != oldProfile.mouseReverseScroll ||
            profile.mouseScrollMultiplier != oldProfile.mouseScrollMultiplier ||
            profile.disableMouseAcceleration != oldProfile.disableMouseAcceleration ||
            profile.mouseSensitivity != oldProfile.mouseSensitivity ||
            profile.sniperDPI != oldProfile.sniperDPI ||
            new.macros != old.macros

        if inputChanged {
            inputInterceptor.pushSnapshot(profile, macros: new.macros)
        }

        // Mouse-acceleration side effect stays deduped by its own cache.
        if profile.disableMouseAcceleration != oldProfile.disableMouseAcceleration ||
            profile.mouseSensitivity != oldProfile.mouseSensitivity {
            applyMouseAccelerationIfChanged(
                disableAccel: profile.disableMouseAcceleration,
                sensitivity: profile.mouseSensitivity
            )
        }

        // Hardware-relevant edits of the active profile go to the manager.
        // (activateProfile applies directly; this covers slider/picker edits.
        // DPI stages intentionally only persist until "Apply"/stage
        // selection, matching the previous MouseView behaviour.)
        let hardwareChanged =
            new.activeProfileID != old.activeProfileID ||
            profile.preferredPollingRate != oldProfile.preferredPollingRate ||
            profile.angleSnapping != oldProfile.angleSnapping ||
            profile.rgb != oldProfile.rgb
        if hardwareChanged {
            pushDesiredHardware(profile, force: new.activeProfileID != old.activeProfileID)
        }

        // Debounce JSON persistence on background queue for zero UI hitching
        let snapshot = settings
        let store = settingsStore
        saveWorkItem?.cancel()
        let item = DispatchWorkItem {
            try? store.save(snapshot)
        }
        saveWorkItem = item
        backgroundQueue.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    /// Pushes desired hardware settings to the manager now if a primary
    /// mouse exists, otherwise remembers them as pending (flushed when a
    /// mouse appears — bugfix 4c-2 #1). Includes angle snapping
    /// (bugfix 4c-2 #2: previously skipped on profile switch).
    private func pushDesiredHardware(_ profile: DeviceProfile, force: Bool = false) {
        // Mode switches (hardware → software) can make the device emit
        // phantom button reports; swallow them while applying.
        inputInterceptor.suppressMouseButtons(for: 1.5)
        pendingHardwareProfile = profile
        guard let mouse = primaryMouse else { return }
        // Re-assert the stage the mouse is actually on. Forcing stage 0 here
        // meant an app-linked profile switch reset the user's sensitivity
        // mid-session (the profile is supposed to *describe* the device, not
        // yank it back to the first stage).
        let stages = profile.dpiStages(forKey: mouse.profileKey)
        if !stages.isEmpty {
            let stageIndex = min(max(0, mouse.activeDpiStage ?? 0), stages.count - 1)
            hidManager.setDPIStage(device: mouse, stageIndex: stageIndex, stage: stages[stageIndex])
        }
        hidManager.setPollingRate(device: mouse, rate: profile.preferredPollingRate)
        hidManager.setAngleSnapping(device: mouse, enabled: profile.angleSnapping)
        hidManager.applyRGBConfig(profile.rgb, to: nil)
        pendingHardwareProfile = nil
    }

    /// Flushes a pending desired-hardware push once a mouse is present.
    private func flushPendingHardwareIfNeeded() {
        guard let pending = pendingHardwareProfile, primaryMouse != nil else { return }
        pushDesiredHardware(pending, force: true)
    }
}
