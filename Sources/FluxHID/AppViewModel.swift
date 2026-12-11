import AppKit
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

    // Single writable truth. didSet still drives engine pushes in 4c-1;
    // Phase 4c-2 replaces it with an explicit commit(old:) diff.
    @Published var settings: AppSettings {
        didSet {
            profileStore.apply(settings)
            handleSettingsDidChange()
        }
    }

    // Input mirrors (forwarded)
    var hasAccessibilityPermission: Bool { inputStore.hasAccessibilityPermission }
    var isEventTapActive: Bool { inputStore.isEventTapActive }
    var blockedChatterCount: Int { inputStore.blockedChatterCount }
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

    private let settingsStore = SettingsStore()
    private let hidManager = FluxHIDManager()
    private let inputInterceptor: InputInterceptor
    private let backgroundQueue = DispatchQueue(label: "dev.fluxhid.app.bg", qos: .utility)

    private var monitorTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    private var frontAppObserver: NSObjectProtocol?
    private var preSniperDPI: Int?
    private var lowBatteryAlertedIDs: Set<String> = []
    private var lastAppliedMouseAccel: Bool?
    private var lastAppliedMouseSens: Double?
    private var isCheckingICUE = false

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

    var activeProfile: DeviceProfile {
        get { settings.activeProfile }
        set { settings.activeProfile = newValue }
    }

    var mice: [PeripheralState] { deviceStore.mice }
    var keyboards: [PeripheralState] { deviceStore.keyboards }
    var dongles: [PeripheralState] { deviceStore.dongles }
    var primaryMouse: PeripheralState? { deviceStore.primaryMouse }
    var primaryKeyboard: PeripheralState? { deviceStore.primaryKeyboard }
    var controllableDevices: [PeripheralState] { deviceStore.controllableDevices }
    var rgbDevices: [PeripheralState] { deviceStore.rgbDevices }
    var batteryDevices: [PeripheralState] { deviceStore.batteryDevices }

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

        inputInterceptor.onMouseButtonObserved = { [weak self] buttonNumber in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastObservedMouseButton = buttonNumber
                if self.isCapturingMouseButton {
                    let btn = Int(buttonNumber)
                    if btn >= 5 {
                        self.addExtraMouseButton(btn)
                    }
                    self.stopMouseButtonCapture()
                }
            }
        }

        hidManager.onVendorButtonEvent = { [weak self] event in
            DispatchQueue.main.async {
                self?.handleVendorButtonEvent(event)
            }
        }
    }

    private func startServices() {
        hidManager.start(pollIntervalSeconds: settings.pollIntervalSeconds)
        _ = inputInterceptor.start()
        applyMouseAccelerationIfChanged(
            disableAccel: activeProfile.disableMouseAcceleration,
            sensitivity: activeProfile.mouseSensitivity
        )
        refreshSystemStatus()

        monitorTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAccessibilityQuick()
                self?.refreshICUEAsync()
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

        if let obs = frontAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            frontAppObserver = nil
        }
        hidManager.restoreHardwareModeAllSync()
        inputInterceptor.stop()
        hidManager.stop()
    }

    func refreshSystemStatus() {
        refreshAccessibilityQuick()
        refreshICUEAsync()
    }

    private func refreshAccessibilityQuick() {
        let trusted = InputInterceptor.hasAccessibilityPermission
        if trusted != hasAccessibilityPermission {
            inputStore.setAccessibilityPermission(trusted)
        }
        if trusted && !isEventTapActive {
            _ = inputInterceptor.start()
        }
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
        settings.activeProfileID = profile.id
        applyHardwareProfileSettings(profile)
        deviceStore.appendEvent(
            ConnectionEvent(deviceName: profile.name, kind: .info, detail: tr("log.profileActivated"))
        )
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

    private func handleSniperMode(active: Bool) {
        guard let mouse = primaryMouse else { return }
        if active {
            if preSniperDPI == nil {
                preSniperDPI = mouse.dpiX ?? activeProfile.dpiStages.first?.dpiX ?? 1600
            }
            hidManager.setDPI(device: mouse, dpiX: activeProfile.sniperDPI)
        } else if let restore = preSniperDPI {
            preSniperDPI = nil
            hidManager.setDPI(device: mouse, dpiX: restore)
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

    func copyDiagnosticsDumpToClipboard() {
        let report = DiagnosticsFormatter.markdownReport(
            devices: devices,
            hubWarnings: hubWarnings,
            icueStatus: icueStatus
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

    func selectDPIStage(index: Int, for device: PeripheralState) {
        guard index >= 0 && index < activeProfile.dpiStages.count else { return }
        hidManager.setDPIStage(device: device, stageIndex: index, stage: activeProfile.dpiStages[index])
    }

    func setPollingRate(_ rate: PollingRate, for device: PeripheralState) {
        var profile = activeProfile
        profile.preferredPollingRate = rate
        activeProfile = profile
        hidManager.setPollingRate(device: device, rate: rate)
    }

    func setSleepTimeout(minutes: Int, for device: PeripheralState) {
        hidManager.setSleepTimeout(device: device, minutes: minutes)
    }

    func setAngleSnapping(_ enabled: Bool, for device: PeripheralState) {
        var profile = activeProfile
        profile.angleSnapping = enabled
        activeProfile = profile
        hidManager.setAngleSnapping(device: device, enabled: enabled)
    }

    func applyRGB(_ config: RGBConfig, to targets: [PeripheralState]? = nil) {
        var profile = activeProfile
        profile.rgb = config
        activeProfile = profile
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
        var profile = activeProfile
        if let ms {
            profile.perKeyDebounceMs[keyCode] = ms
        } else {
            profile.perKeyDebounceMs.removeValue(forKey: keyCode)
        }
        activeProfile = profile
    }

    func addKeyRemap(from: UInt16, to: UInt16) {
        guard from != to else { return }
        var profile = activeProfile
        if let existingIdx = profile.keyRemaps.firstIndex(where: { $0.fromKeyCode == from }) {
            profile.keyRemaps[existingIdx] = KeyRemapRule(id: profile.keyRemaps[existingIdx].id, fromKeyCode: from, toKeyCode: to, isEnabled: true)
        } else {
            profile.keyRemaps.append(KeyRemapRule(fromKeyCode: from, toKeyCode: to))
        }
        activeProfile = profile
    }

    func toggleKeyRemap(id: UUID, enabled: Bool) {
        var profile = activeProfile
        if let idx = profile.keyRemaps.firstIndex(where: { $0.id == id }) {
            profile.keyRemaps[idx].isEnabled = enabled
            activeProfile = profile
        }
    }

    func removeKeyRemap(id: UUID) {
        var profile = activeProfile
        profile.keyRemaps.removeAll { $0.id == id }
        activeProfile = profile
    }

    func clearKeyRemaps() {
        var profile = activeProfile
        profile.keyRemaps.removeAll()
        activeProfile = profile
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
        var profile = activeProfile
        if profile.extraMouseButtons[buttonNumber] == nil {
            profile.setBinding(MouseButtonBinding(action: .passthrough), forMouseButton: buttonNumber)
            activeProfile = profile
        }
    }

    func setMouseButtonBinding(_ binding: MouseButtonBinding, for buttonNumber: Int) {
        var profile = activeProfile
        profile.setBinding(binding, forMouseButton: buttonNumber)
        activeProfile = profile
    }

    func removeExtraMouseButton(_ buttonNumber: Int) {
        var profile = activeProfile
        profile.removeExtraMouseButton(buttonNumber)
        activeProfile = profile
    }

    func setVendorButtonBinding(_ binding: MouseButtonBinding, for key: String) {
        var profile = activeProfile
        profile.vendorButtonBindings[key] = binding
        activeProfile = profile
    }

    func removeVendorButtonBinding(for key: String) {
        var profile = activeProfile
        profile.vendorButtonBindings.removeValue(forKey: key)
        activeProfile = profile
    }

    private func handleVendorButtonEvent(_ event: VendorButtonEvent) {
        if event.isPressed {
            lastObservedVendorButton = event
            if isCapturingMouseButton {
                var profile = activeProfile
                if profile.vendorButtonBindings[event.buttonKey] == nil {
                    profile.vendorButtonBindings[event.buttonKey] = MouseButtonBinding(action: .passthrough)
                    activeProfile = profile
                }
                stopMouseButtonCapture()
                return
            }

            let binding = activeProfile.vendorButtonBindings[event.buttonKey] ?? MouseButtonBinding(action: .passthrough)
            if let macroID = binding.macroID, let macro = settings.macros.first(where: { $0.id == macroID }) {
                MacroRunner.run(macro)
            } else if binding.action == .sniperDPI {
                handleSniperMode(active: true)
            } else if binding.action != .passthrough {
                InputInterceptor.triggerAction(binding.action)
            }
        } else if activeProfile.vendorButtonBindings[event.buttonKey]?.action == .sniperDPI {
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

    func testRunMacro(_ macro: MacroDefinition) {
        MacroRunner.run(macro)
    }

    func deleteMacro(id: UUID) {
        settings.macros.removeAll { $0.id == id }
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
            sniperDPI: profile.sniperDPI,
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
            antiChatterEnabled: profile.antiChatterEnabled,
            debounceThresholdMs: profile.debounceThresholdMs,
            perKeyDebounceMs: profile.perKeyDebounceMs,
            swapCommandOption: profile.swapCommandOption,
            capsLockToEscape: profile.capsLockToEscape,
            keyRemaps: profile.keyRemaps,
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
                sniperDPI: imported.sniperDPI,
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
                antiChatterEnabled: imported.antiChatterEnabled,
                debounceThresholdMs: imported.debounceThresholdMs,
                perKeyDebounceMs: imported.perKeyDebounceMs,
                swapCommandOption: imported.swapCommandOption,
                capsLockToEscape: imported.capsLockToEscape,
                keyRemaps: imported.keyRemaps,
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
    }

    private func applyHardwareProfileSettings(_ profile: DeviceProfile) {
        if let mouse = primaryMouse, let firstStage = profile.dpiStages.first {
            hidManager.setDPIStage(device: mouse, stageIndex: 0, stage: firstStage)
            hidManager.setPollingRate(device: mouse, rate: profile.preferredPollingRate)
        }
        hidManager.applyRGBConfig(profile.rgb, to: nil)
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

    private func handleSettingsDidChange() {
        let profile = settings.activeProfile
        hidManager.logLanguage = settings.language
        inputInterceptor.updateProfile(profile, macros: settings.macros)
        hidManager.updatePollInterval(settings.pollIntervalSeconds)
        applyMouseAccelerationIfChanged(
            disableAccel: profile.disableMouseAcceleration,
            sensitivity: profile.mouseSensitivity
        )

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
}
