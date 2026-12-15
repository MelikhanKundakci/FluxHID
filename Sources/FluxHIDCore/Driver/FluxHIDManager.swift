// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Darwin
import Foundation
import IOKit.hid

/// Classification of detected vendor background processes.
public enum ICUEProcessCategory: Equatable, Sendable {
    case ignored
    case activeHIDConflict
    case rootBackgroundService
    case driverKitExtension
}

/// Information about a running iCUE application or background service.
public struct ICUEProcessInfo: Equatable, Sendable {
    public let pid: Int32
    public let user: String
    public let name: String
    public let bundleIdentifier: String?

    public init(pid: Int32, user: String = "", name: String, bundleIdentifier: String? = nil) {
        self.pid = pid
        self.user = user
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }

    public var displayLabel: String {
        user.isEmpty ? "\(name) (PID \(pid))" : "\(name) (PID \(pid), \(user))"
    }
}

/// 3-tier vendor process status: user-level HID conflicts, root services, and DriverKit extensions.
public struct ICUEStatus: Equatable, Sendable {
    public let activeHIDConflicts: [ICUEProcessInfo]
    public let rootBackgroundServices: [ICUEProcessInfo]
    public let systemExtensions: [String]

    public init(
        activeHIDConflicts: [ICUEProcessInfo] = [],
        rootBackgroundServices: [ICUEProcessInfo] = [],
        systemExtensions: [String] = []
    ) {
        self.activeHIDConflicts = activeHIDConflicts
        self.rootBackgroundServices = rootBackgroundServices
        self.systemExtensions = systemExtensions
    }

    public var hasKillableConflicts: Bool {
        !activeHIDConflicts.isEmpty || !rootBackgroundServices.isEmpty
    }
}

/// Pure, unit-testable filter ensuring FluxHID never classifies or terminates itself.
public enum ICUEProcessFilter {
    public static func isOwnApp(
        pid: Int32,
        name: String,
        bundleIdentifier: String?,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        if pid == currentPID {
            return true
        }
        if let bundle = bundleIdentifier?.lowercased(), bundle.hasPrefix("dev.fluxhid") {
            return true
        }
        let lower = name.lowercased()
        if lower.contains("fluxhid") || lower.contains("fluxhid-probe") {
            return true
        }
        return false
    }

    public static func classify(
        pid: Int32,
        user: String = NSUserName(),
        name: String,
        bundleIdentifier: String?,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> ICUEProcessCategory {
        guard !isOwnApp(pid: pid, name: name, bundleIdentifier: bundleIdentifier, currentPID: currentPID) else {
            return .ignored
        }

        let lowerName = name.lowercased()
        let lowerBundle = (bundleIdentifier ?? "").lowercased()
        let lowerUser = user.lowercased()

        let isVendorProcess =
            lowerBundle.hasPrefix("com.corsair") ||
            lowerName.contains("icue") ||
            lowerName.contains("cuellaccess") ||
            lowerName.contains("corsair.cue") ||
            lowerName.contains("corsairservice") ||
            lowerName.contains("corsair.")

        guard isVendorProcess else {
            return .ignored
        }

        if lowerUser == "_driverkit" || lowerName.contains(".dext") || lowerName.contains("virtualhiddevicedriver") || lowerBundle.contains("virtualhiddevicedriver") {
            return .driverKitExtension
        }

        if lowerUser == "root" {
            return .rootBackgroundService
        }

        return .activeHIDConflict
    }
}

/// Edge-triggered vendor HID button event reported asynchronously over Bragi Usage 2 reports.
public struct VendorButtonEvent: Sendable, Equatable {
    public let buttonKey: String
    public let displayName: String
    public let deviceName: String
    public let bitIndex: Int
    public let isPressed: Bool
    /// Receiver/device group key so bindings can be scoped per device.
    public let groupKey: String

    public init(buttonKey: String, displayName: String, deviceName: String, bitIndex: Int, isPressed: Bool, groupKey: String = "") {
        self.buttonKey = buttonKey
        self.displayName = displayName
        self.deviceName = deviceName
        self.bitIndex = bitIndex
        self.isPressed = isPressed
        self.groupKey = groupKey
    }
}

/// Lock-guarded language value so log strings created off the main thread
/// use the language chosen in the app layer.
private final class LanguageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: AppLanguage

    init(_ value: AppLanguage) { _value = value }

    var value: AppLanguage {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _value = newValue
        }
    }
}

/// Watches a standard mouse interface so the CGEventTap can attribute a
/// button event to the physical device that produced it.
private final class MouseInputMonitor: @unchecked Sendable {
    let groupKey: String
    private let device: IOHIDDevice
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 128)
    private var lastRecord: CFAbsoluteTime = 0
    private var buttonElements: [Int: IOHIDElement] = [:]

    init(device: IOHIDDevice, groupKey: String) {
        self.device = device
        self.groupKey = groupKey
    }

    func start() -> Bool {
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            return false
        }
        loadButtonElements()
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 128, { context, _, _, _, _, _, length in
            guard let context, length > 0 else { return }
            let monitor = Unmanaged<MouseInputMonitor>.fromOpaque(context).takeUnretainedValue()
            let now = CFAbsoluteTimeGetCurrent()
            guard now - monitor.lastRecord >= 0.05 else { return }
            monitor.lastRecord = now
            MouseButtonPressTracker.shared.record(deviceKey: monitor.groupKey)
        }, context)
        return true
    }

    private func loadButtonElements() {
        guard let elements = IOHIDDeviceCopyMatchingElements(
            device,
            [kIOHIDElementUsagePageKey: 0x09] as CFDictionary,
            0
        ) as? [IOHIDElement] else { return }
        for element in elements {
            let type = IOHIDElementGetType(element)
            guard type == kIOHIDElementTypeInput_Button || type == kIOHIDElementTypeInput_Misc else { continue }
            let usage = Int(IOHIDElementGetUsage(element))
            guard usage >= 1 else { continue }
            buttonElements[usage] = element
        }
    }

    /// `buttonNumber` is the CGEvent button number (0-based); HID usages are 1-based.
    func isButtonPressed(buttonNumber: Int64) -> Bool? {
        guard let element = buttonElements[Int(buttonNumber) + 1] else { return nil }
        let pointer = UnsafeMutablePointer<Unmanaged<IOHIDValue>>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard IOHIDDeviceGetValue(device, element, pointer) == kIOReturnSuccess else { return nil }
        return IOHIDValueGetIntegerValue(pointer.pointee.takeUnretainedValue()) != 0
    }

    func stop() {
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit {
        buffer.deallocate()
    }
}

/// Native IOKit HID manager for discovering and controlling Bragi, Legacy NXP, and Standard HID peripherals.
public final class FluxHIDManager: @unchecked Sendable {
    public var onDevicesChanged: (([PeripheralState]) -> Void)?
    public var onEventLogged: ((ConnectionEvent) -> Void)?
    public var onHubWarningsChanged: (([USBHubWarning]) -> Void)?
    public var onVendorButtonEvent: ((VendorButtonEvent) -> Void)?
    /// Called shortly before a device mode switch (software/hardware); the
    /// firmware can emit phantom button reports around that transition.
    public var onSuppressMouseButtons: ((TimeInterval) -> Void)?
    /// Fired when the diverted thumbwheel reports a single tap.
    public var onThumbwheelTap: ((String) -> Void)?

    private var hidThread: Thread?
    private var runLoop: CFRunLoop?
    private var hidManager: IOHIDManager?

    private let channelsLock = NSLock()
    private var channels: [String: any HIDChannelProtocol] = [:]
    private var logitechChannels: [String: HIDPPChannel] = [:]
    private var logitechSessions: [String: LogitechSession] = [:]
    private var passiveDescriptors: [String: HIDDeviceDescriptor] = [:]
    /// Strong IOHIDDevice refs per groupKey for read-only system telemetry
    /// (Bluetooth battery that macOS exposes but Bragi does not answer).
    private var groupKeyDevices: [String: IOHIDDevice] = [:]
    /// Stable interface identity (`groupKey:page:usage`). Pointer identity
    /// is not stable across `IOHIDManagerCopyDevices` calls, which made the
    /// periodic re-enumeration re-open receivers (USB churn).
    private var knownInterfaces: Set<String> = []
    private var mouseMonitors: [String: MouseInputMonitor] = [:]
    private var deviceToGroupKey: [UnsafeMutableRawPointer: (key: String, isBragi: Bool)] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var dpiSyncTimer: DispatchSourceTimer?
    private var fastDPIProbeWorkItem: DispatchWorkItem?
    private var fastLogitechProbeWorkItem: DispatchWorkItem?
    private var rgbTimer: DispatchSourceTimer?
    private let workQueue = DispatchQueue(label: "dev.fluxhid.hid.work", qos: .utility)
    /// Logitech HID++ probes run on their own queue: Bolt receivers answer
    /// with several seconds of latency, which must never block Bragi I/O.
    private let logitechQueue = DispatchQueue(label: "dev.fluxhid.logitech.work", qos: .utility)
    private var logitechProbeTimer: DispatchSourceTimer?
    private var logitechDeviceCache: [String: [LogitechSession.DeviceInfo]] = [:]

    private var currentPollInterval: Int = 30
    private var currentDevices: [PeripheralState] = []
    /// Battery properties (`batteryLevel`/`batteryStatus`) are cached per
    /// device: re-reading them on every poll wakes a wireless device's radio
    /// for a value that changes once an hour at most.
    private var batteryCache: BatteryReadCache
    /// Adaptive cadence for the DPI-sync poll (injectable for tests).
    private let dpiSyncCadence: PollingCadence
    /// Coalesces probes triggered by device notifications so status chatter
    /// cannot turn into a probe storm (injectable for tests).
    private var probeGate: NotificationProbeGate
    /// Last interval the DPI-sync timer was armed with; `nil` = suspended.
    /// Written on `workQueue`, observable for diagnostics/tests.
    private(set) var currentDPISyncInterval: TimeInterval?
    /// `true` while the display is asleep (screen lock/saver). Reads and
    /// writes happen on different queues, so it is `channelsLock`-guarded.
    private var displayIsAsleep = false
    /// Software-mode keep-alive and DPI sync stop after this much idleness.
    private static let idleSuspendSeconds: TimeInterval = 300
    /// While suspended, the DPI timer only re-checks activity this often and
    /// performs no HID traffic.
    private static let suspendedRecheckSeconds: TimeInterval = 30
    private var readOnlyPollingDeviceIDs: Set<String> = []
    private var lastVendorButtonMasks: [String: UInt32] = [:]
    /// Devices the app currently drives in software mode (DPI writes and RGB
    /// only stick there). Kept alive periodically.
    private var softwareModeDeviceIDs: Set<String> = []
    private var bragiKeepAliveTimer: DispatchSourceTimer?
    /// Set while keep-alive is suspended for idleness, so the first allowed
    /// tick can re-assert the software-mode state the firmware dropped.
    private var keepAliveWasSuspended = false
    /// Coalesces the post-wake full probe + RGB re-apply (see
    /// `scheduleWakeRefresh`). Access is confined to `workQueue`.
    private var wakeRefreshWorkItem: DispatchWorkItem?
    private var smartShiftSyncTimer: DispatchSourceTimer?
    private var thumbwheelDesired: [String: Bool] = [:]
    private var thumbwheelApplied: [String: Bool] = [:]
    private var activeRGBConfig: RGBConfig = RGBConfig()
    private var rgbPhase: Double = 0.0
    private var isStarted = false

    /// Language for localized log strings; set by the app layer when the user
    /// switches language (defaults to English, matching previous behavior).
    public var logLanguage: AppLanguage = .english {
        didSet {
            _logLanguageBox.value = logLanguage
        }
    }

    // Manager callbacks fire on the HID thread / work queue, so the language
    // used for log strings is handed over through this lock-guarded box.
    private let _logLanguageBox = LanguageBox(.english)

    /// Seconds since *any* user input (`~0` = `kCGAnyInputEventType`).
    ///
    /// Background polls are paused while the Mac is idle: they can wake
    /// sleeping Bragi devices and, with two co-located 2.4 GHz receivers,
    /// provoke repeated keyboard reconnects. Non-finite measurements are
    /// treated as "idle forever" so a broken measurement never keeps a radio
    /// awake.
    private func secondsSinceUserInput() -> TimeInterval {
        let seconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        return seconds.isFinite ? seconds : .infinity
    }

    private func trLog(_ key: String, _ args: CVarArg...) -> String {
        let format = L10n.tr(key, lang: _logLanguageBox.value)
        return String(format: format, arguments: args)
    }
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var screensSleepObserver: NSObjectProtocol?
    private var screensWakeObserver: NSObjectProtocol?

    /// Driver registry (Phase 5a): injectable for tests; defaults to shared.
    public let registry: DriverRegistry

    public init(
        registry: DriverRegistry = .shared,
        batteryCacheTTL: TimeInterval = 300,
        chargingBatteryCacheTTL: TimeInterval = 30,
        dpiSyncCadence: PollingCadence = PollingCadence(),
        notificationProbeGate: NotificationProbeGate = NotificationProbeGate()
    ) {
        self.registry = registry
        self.batteryCache = BatteryReadCache(ttl: batteryCacheTTL, chargingTTL: chargingBatteryCacheTTL)
        self.dpiSyncCadence = dpiSyncCadence
        self.probeGate = notificationProbeGate
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    public func start(pollIntervalSeconds: Int = 30) {
        guard !isStarted else { return }
        isStarted = true
        currentPollInterval = max(5, pollIntervalSeconds)

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.runHIDLoop(ready: ready)
        }
        thread.name = "dev.fluxhid.iohid"
        thread.qualityOfService = .userInitiated
        hidThread = thread
        thread.start()
        _ = ready.wait(timeout: .now() + 2.0)

        MouseButtonPressTracker.shared.physicalButtonState = { [weak self] buttonNumber in
            guard let self else { return .unavailable }
            self.channelsLock.lock()
            let monitors = Array(self.mouseMonitors.values)
            self.channelsLock.unlock()
            var sawElement = false
            for monitor in monitors {
                guard let pressed = monitor.isButtonPressed(buttonNumber: buttonNumber) else { continue }
                sawElement = true
                if pressed { return .pressed(deviceKey: monitor.groupKey) }
            }
            return sawElement ? .released : .unavailable
        }
        startPollingTimer(intervalSeconds: currentPollInterval)
        startMouseDPISyncTimer()
        startBragiKeepAliveTimer()
        startSmartShiftSyncTimer()
        startLogitechProbeTimer()
        registerPowerObservers()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        pollTimer?.cancel()
        pollTimer = nil
        logitechProbeTimer?.cancel()
        logitechProbeTimer = nil
        dpiSyncTimer?.cancel()
        dpiSyncTimer = nil
        bragiKeepAliveTimer?.cancel()
        bragiKeepAliveTimer = nil
        smartShiftSyncTimer?.cancel()
        smartShiftSyncTimer = nil
        fastDPIProbeWorkItem?.cancel()
        fastDPIProbeWorkItem = nil
        wakeRefreshWorkItem?.cancel()
        wakeRefreshWorkItem = nil
        rgbTimer?.cancel()
        rgbTimer = nil

        let center = NSWorkspace.shared.notificationCenter
        if let obs = sleepObserver { center.removeObserver(obs) }
        if let obs = wakeObserver { center.removeObserver(obs) }
        if let obs = screensSleepObserver { center.removeObserver(obs) }
        if let obs = screensWakeObserver { center.removeObserver(obs) }
        sleepObserver = nil
        wakeObserver = nil
        screensSleepObserver = nil
        screensWakeObserver = nil

        if let rl = runLoop {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                if let mgr = self?.hidManager {
                    IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
                    IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
                }
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        }

        channelsLock.lock()
        channels.removeAll()
        knownInterfaces.removeAll()
        let monitors = mouseMonitors.values
        mouseMonitors.removeAll()
        monitors.forEach { $0.stop() }
        logitechChannels.values.forEach { $0.detachAll() }
        logitechChannels.removeAll()
        logitechSessions.removeAll()
        passiveDescriptors.removeAll()
        groupKeyDevices.removeAll()
        deviceToGroupKey.removeAll()
        displayIsAsleep = false
        batteryCache.removeAll()
        probeGate.removeAll()
        currentDPISyncInterval = nil
        channelsLock.unlock()

        hidManager = nil
        runLoop = nil
        MouseButtonPressTracker.shared.setSoleDeviceKey(nil)
        hidThread = nil
    }

    public func updatePollInterval(_ seconds: Int) {
        let clamped = max(5, min(300, seconds))
        guard clamped != currentPollInterval else { return }
        currentPollInterval = clamped
        if isStarted {
            startPollingTimer(intervalSeconds: clamped)
        }
    }

    public func refreshAll() {
        workQueue.async { [weak self] in
            self?.probeAllChannels(fullMetadata: true)
        }
        scheduleMatchedDeviceReenumeration()
    }

    /// Re-enumerates devices currently matched by IOHIDManager and feeds any
    /// interface we did not see yet into `handleDeviceMatched`. IOKit
    /// occasionally misses match callbacks for Bluetooth devices that are
    /// paired/connected after launch (device only appeared after an app
    /// restart); this recovers them on Rescan and on every poll tick.
    private func scheduleMatchedDeviceReenumeration() {
        guard let rl = runLoop else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.enumerateMatchedDevices()
        }
        CFRunLoopWakeUp(rl)
    }

    private func enumerateMatchedDevices() {
        guard let mgr = hidManager,
              let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else { return }
        // handleDeviceMatched dedupes by stable interface identity; pointer
        // identity from CopyDevices differs from the match callback.
        for device in devices {
            handleDeviceMatched(device)
        }
    }

    // MARK: - Hardware Commands

    public func setDPI(device: PeripheralState, dpiX: Int, dpiY: Int? = nil) {
        guard device.capabilities.supportsDPI else { return }
        if device.protocolKind == .hidpp {
            // HID++ writes are serialized on the Logitech queue; the device
            // may need a wake-up (adaptive timeout inside the session).
            let targetDPI = min(device.dpiMax ?? 30000, max(device.dpiMin ?? 100, dpiX))
            logitechQueue.async { [weak self] in
                guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
                let applied = session.setDPI(deviceIndex: device.childId, dpi: targetDPI)
                if applied {
                    session.noteDPIWritten(deviceIndex: device.childId, dpi: targetDPI)
                    self.applyDPIToState(groupKey: device.dongleKey, childId: device.childId, dpi: targetDPI)
                    self.logEvent(deviceName: device.name, kind: .info, detail: "HID++ DPI \(targetDPI)")
                    self.scheduleLogitechSessionProbe(groupKey: device.dongleKey)
                }
            }
            return
        }
        let minDPI = device.dpiMin ?? 200
        let maxDPI = device.dpiMax ?? 18000
        let clampedX = UInt16(min(maxDPI, max(minDPI, dpiX)))
        let clampedY = UInt16(min(maxDPI, max(minDPI, dpiY ?? dpiX)))
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            self.onSuppressMouseButtons?(1.5)
            // Hardware mode acknowledges DPI writes but keeps its onboard
            // value; Corsair only applies them in software mode.
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.mode, value: DeviceMode.software.rawValue, framing: framing)
            self.markSoftwareMode(device)
            let x = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.dpiX, value: clampedX, framing: framing)
            let y = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.dpiY, value: clampedY, framing: framing)
            if x != nil || y != nil {
                self.applyDPIToState(groupKey: device.dongleKey, childId: device.childId, dpi: Int(clampedX))
                self.logEvent(deviceName: device.name, kind: .info, detail: "DPI \(clampedX)")
            } else {
                self.logEvent(deviceName: device.name, kind: .timeout, detail: "DPI write failed")
            }
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setDPIStage(device: PeripheralState, stageIndex: Int, stage: DPIStageConfig) {
        guard device.capabilities.supportsDPI else { return }
        if device.protocolKind == .hidpp {
            logitechQueue.async { [weak self] in
                guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
                if session.setDPI(deviceIndex: device.childId, dpi: stage.dpiX) {
                    session.noteDPIWritten(deviceIndex: device.childId, dpi: stage.dpiX)
                    self.applyDPIToState(groupKey: device.dongleKey, childId: device.childId, dpi: stage.dpiX)
                    self.scheduleLogitechSessionProbe(groupKey: device.dongleKey)
                }
            }
            return
        }
        let clampedStage = UInt16(min(5, max(0, stageIndex)))
        let minDPI = device.dpiMin ?? 200
        let maxDPI = device.dpiMax ?? 18000
        let x = UInt16(min(maxDPI, max(minDPI, stage.dpiX)))
        let y = UInt16(min(maxDPI, max(minDPI, stage.linkXY ? stage.dpiX : stage.dpiY)))
        let rgb = BragiProtocol.parseHexColor(stage.colorHex)

        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            self.onSuppressMouseButtons?(1.5)
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.mode, value: DeviceMode.software.rawValue, framing: framing)
            self.markSoftwareMode(device)
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.dpiIndex, value: clampedStage, framing: framing)
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.dpiX, value: x, framing: framing)
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.dpiY, value: y, framing: framing)
            if stageIndex <= 2 {
                let colorPkt = BragiProtocol.buildSetDPIColor(
                    childId: device.childId,
                    stageIndex: stageIndex,
                    red: rgb.r,
                    green: rgb.g,
                    blue: rgb.b,
                    framing: framing,
                    packetSize: channel.commandPacketSize
                )
                _ = channel.exchange(packet: colorPkt, expectedCommand: nil, offset: 0, timeout: 0.3)
            }
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setSmartShift(device: PeripheralState, mode: SmartShiftMode?, threshold: Int?, torque: Int?) {
        guard device.protocolKind == .hidpp else { return }
        logitechQueue.async { [weak self] in
            guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
            let applied = session.setSmartShift(
                deviceIndex: device.childId,
                mode: mode,
                threshold: threshold,
                torque: torque
            )
            if let status = applied {
                self.applySmartShiftToState(
                    groupKey: device.dongleKey,
                    childId: device.childId,
                    status: status
                )
                self.logEvent(deviceName: device.name, kind: .info, detail: "SmartShift updated")
            } else {
                self.logEvent(deviceName: device.name, kind: .timeout, detail: "SmartShift write failed")
            }
        }
    }

    public func setPollingRate(device: PeripheralState, rate: PollingRate) {
        guard device.capabilities.supportsPollingRate || device.capabilities.supportsDPI else { return }
        if device.protocolKind == .hidpp {
            logitechQueue.async { [weak self] in
                guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
                let applied = session.setReportRate(deviceIndex: device.childId, hz: rate.hz)
                self.logEvent(
                    deviceName: device.name,
                    kind: applied ? .info : .timeout,
                    detail: "HID++ report rate \(rate.shortLabel)"
                )
                self.scheduleLogitechSessionProbe(groupKey: device.dongleKey)
            }
            return
        }
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            let ok = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.pollRate, value: rate.rawValue, framing: framing)
            if ok {
                self.logEvent(deviceName: device.name, kind: .info, detail: self.trLog("log.pollRate", rate.shortLabel))
            } else {
                self.channelsLock.lock()
                self.readOnlyPollingDeviceIDs.insert(device.id)
                self.channelsLock.unlock()
                self.logEvent(deviceName: device.name, kind: .info, detail: self.trLog("log.pollRateLocked"))
            }
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setSleepTimeout(device: PeripheralState, minutes: Int) {
        guard device.capabilities.supportsSleepTimer || device.capabilities.supportsDPI else { return }
        let clamped = UInt16(min(120, max(0, minutes)))
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.sleepMode, value: clamped, framing: framing)
            self.logEvent(deviceName: device.name, kind: .info, detail: clamped == 0 ? self.trLog("log.sleepTimerOff") : self.trLog("log.sleepTimerMin", Int(clamped)))
        }
    }

    public func setAngleSnapping(device: PeripheralState, enabled: Bool) {
        guard device.capabilities.supportsAngleSnapping || device.capabilities.supportsDPI else { return }
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.angleSnap, value: enabled ? 1 : 0, framing: framing)
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setBrightness(device: PeripheralState, percent: Int) {
        guard device.capabilities.supportsBrightness || device.capabilities.supportsRGB else { return }
        let clamped = min(100, max(0, percent))
        if device.protocolKind == .hidpp {
            logitechQueue.async { [weak self] in
                guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
                _ = session.setBacklight(deviceIndex: device.childId, percent: clamped)
                self.scheduleLogitechSessionProbe(groupKey: device.dongleKey)
            }
            return
        }
        let bragiValue = UInt16(clamped * 10)
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            let ok = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.brightness, value: bragiValue, framing: framing)
            if !ok {
                let coarse = UInt16(min(3, max(0, (clamped + 16) / 33)))
                _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.brightnessCoarse, value: coarse, framing: framing)
            }
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setDeviceMode(device: PeripheralState, mode: DeviceMode) {
        guard device.protocolKind == .bragi else { return } // DeviceMode is a Bragi wire concept (see ARCHITECTURE)
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = session(for: channel).setProperty(childId: device.childId, property: BragiProtocol.Property.mode, value: mode.rawValue, framing: framing)
            self.logEvent(deviceName: device.name, kind: .info, detail: self.trLog(mode == .hardware ? "log.modeHardware" : "log.modeSoftware"))
            self.probeAllChannels(fullMetadata: false)
        }
    }

    /// Applies an `RGBConfig` to either a specific device or all controllable RGB devices (`targets == nil`).
    public func applyRGBConfig(_ config: RGBConfig, to targets: [PeripheralState]? = nil) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.activeRGBConfig = config
            self.rgbTimer?.cancel()
            self.rgbTimer = nil

            let resolvedTargets = (targets ?? self.snapshotDevices()).filter {
                $0.kind != .dongle && $0.protocolKind == .bragi && ($0.capabilities.supportsRGB || $0.capabilities.supportsBrightness)
            }

            let k65Targets = resolvedTargets.filter { KnownHIDDevice.isK65PlusWireless(pid: $0.pid) }
            let standardTargets = resolvedTargets.filter { !KnownHIDDevice.isK65PlusWireless(pid: $0.pid) }

            // K65 PLUS Wireless uses its own Hardware Mode 0x6D60 lighting protocol (always stays in Hardware Mode!)
            for dev in k65Targets {
                self.applyK65PlusWirelessLighting(config: config, to: dev)
            }

            if config.effect == .hardware {
                for dev in standardTargets {
                    guard let channel = self.channel(for: dev.dongleKey) else { continue }
                    let framing = channel.detectedFraming ?? .standard
                    _ = session(for: channel).setProperty(childId: dev.childId, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
                    _ = session(for: channel).setProperty(childId: dev.childId, property: BragiProtocol.Property.brightness, value: UInt16(config.brightnessPercent * 10), framing: framing)
                }
                self.probeAllChannels(fullMetadata: false)
                return
            }

            guard !standardTargets.isEmpty else {
                self.probeAllChannels(fullMetadata: false)
                return
            }

            // Prepare Software RGB handle on standard Bragi targets (e.g., mice)
            for dev in standardTargets {
                self.ensureSoftwareLightingOpen(for: dev)
            }

            self.renderAndSendRGBFrame(config: config, targets: standardTargets)

            if config.effect.isAnimated {
                let timer = DispatchSource.makeTimerSource(queue: self.workQueue)
                timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(80))
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.rgbPhase = (self.rgbPhase + 0.025 * config.speed).truncatingRemainder(dividingBy: 1.0)
                    let currentTargets = (targets ?? self.snapshotDevices()).filter {
                        $0.kind != .dongle && $0.protocolKind == .bragi
                            && !KnownHIDDevice.isK65PlusWireless(pid: $0.pid)
                            && ($0.capabilities.supportsRGB || $0.capabilities.supportsBrightness)
                    }
                    self.renderAndSendRGBFrame(config: self.activeRGBConfig, targets: currentTargets)
                }
                timer.resume()
                self.rgbTimer = timer
            }
        }
    }

    /// Sends K65 PLUS Wireless (`0x6D60`) lighting. DISPATCHES onto the
    /// serial work queue (Phase 4a): previously this ran synchronously on
    /// the caller thread and could interleave inside a running transaction.
    /// The trace is collected asynchronously; for CLI use see
    /// `applyK65PlusWirelessLightingBlocking`.
    @discardableResult
    public func applyK65PlusWirelessLighting(config: RGBConfig, to device: PeripheralState) -> [String] {
        // Fire-and-forget on the serial queue; the trace is only meaningful
        // via the blocking variant (kept for API compatibility).
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            _ = self.session(for: channel).applyK65PlusWirelessLighting(config: config, to: device)
        }
        return []
    }

    /// Synchronous variant for CLI tools (`fluxhid-probe`): blocks until the
    /// queued lighting sequence completes and returns its trace.
    @discardableResult
    public func applyK65PlusWirelessLightingBlocking(config: RGBConfig, to device: PeripheralState) -> [String] {
        final class TraceBox: @unchecked Sendable {
            var value: [String] = []
            private let lock = NSLock()
            func set(_ v: [String]) { lock.lock(); value = v; lock.unlock() }
            func get() -> [String] { lock.lock(); defer { lock.unlock() }; return value }
        }
        let box = TraceBox()
        box.set([trLog("log.noChannel")])
        let sem = DispatchSemaphore(value: 0)
        workQueue.async { [weak self] in
            defer { sem.signal() }
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            box.set(self.session(for: channel).applyK65PlusWirelessLighting(config: config, to: device))
        }
        _ = sem.wait(timeout: .now() + 30)
        return box.get()
    }

    private func ensureSoftwareLightingOpen(for device: PeripheralState) {
        guard let channel = channel(for: device.dongleKey) else { return }
        onSuppressMouseButtons?(1.5)
        session(for: channel).ensureSoftwareLightingOpen(for: device)
        markSoftwareMode(device)
    }

    private func renderAndSendRGBFrame(config: RGBConfig, targets: [PeripheralState]) {
        for dev in targets {
            guard let channel = channel(for: dev.dongleKey) else { continue }
            session(for: channel).renderRGBFrame(config: config, phase: rgbPhase, device: dev)
        }
    }

    /// Restores all attached Bragi devices to Hardware Mode cleanly before
    /// app exit or macOS sleep. DISPATCHES onto the serial work queue
    /// (Phase 4a) so it can no longer interleave inside a running RGB/DPI
    /// sequence; cancellation of the RGB timer is queue-confined too.
    public func restoreHardwareModeAllSync() {
        workQueue.async { [weak self] in
            self?.restoreHardwareModeOnQueue()
        }
    }

    /// Waits until the hardware-mode restore finished. Used during app
    /// termination so the event tap can stay active and swallow phantom
    /// button reports emitted by the mode switch.
    public func restoreHardwareModeAndWait(timeout: TimeInterval = 1.5) {
        let semaphore = DispatchSemaphore(value: 0)
        workQueue.async { [weak self] in
            self?.restoreHardwareModeOnQueue()
            semaphore.signal()
        }
        if Thread.isMainThread {
            // Pump the main run loop so the active CGEventTap can still
            // swallow phantom button reports while we wait.
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if semaphore.wait(timeout: .now()) == .success { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        } else {
            _ = semaphore.wait(timeout: .now() + timeout)
        }
    }

    private func restoreHardwareModeOnQueue() {
        rgbTimer?.cancel()
        rgbTimer = nil
        channelsLock.lock()
        softwareModeDeviceIDs.removeAll()
        let snapshot = currentDevices
        let logitechDevices = snapshot.filter {
            $0.protocolKind == .hidpp && $0.capabilities.supportsThumbwheel
        }
        let sessions = logitechSessions
        thumbwheelApplied.removeAll()
        channelsLock.unlock()

        if !logitechDevices.isEmpty {
            logitechQueue.sync {
                for device in logitechDevices {
                    sessions[device.dongleKey]?.restoreThumbwheel(deviceIndex: device.childId)
                }
            }
        }

        for device in snapshot where device.kind != .dongle && device.protocolKind == .bragi {
            guard let channel = channel(for: device.dongleKey) else { continue }
            session(for: channel).restoreHardwareMode(device: device)
        }
    }

    // MARK: - Synchronous CLI Probe

    public static func runOneShotProbe() -> (devices: [PeripheralState], hubWarnings: [USBHubWarning], iCUEStatus: ICUEStatus) {
        let manager = FluxHIDManager()
        let semaphore = DispatchSemaphore(value: 0)
        var latestDevices: [PeripheralState] = []
        var latestWarnings: [USBHubWarning] = []

        manager.onDevicesChanged = { devices in
            latestDevices = devices
            semaphore.signal()
        }
        manager.onHubWarningsChanged = { warnings in
            latestWarnings = warnings
        }

        manager.start(pollIntervalSeconds: 60)
        _ = semaphore.wait(timeout: .now() + 2.5)
        Thread.sleep(forTimeInterval: 0.45)
        let devices = manager.snapshotDevices()
        let warnings = manager.detectUSBHubWarnings(from: devices)
        let status = detectICUEStatus()
        manager.stop()

        return (devices.isEmpty ? latestDevices : devices, warnings.isEmpty ? latestWarnings : warnings, status)
    }

    // MARK: - 3-Tier iCUE Detection & Termination

    public static func detectICUEStatus() -> ICUEStatus {
        var userConflictsByPID: [Int32: ICUEProcessInfo] = [:]
        var rootServicesByPID: [Int32: ICUEProcessInfo] = [:]
        var driverExts: Set<String> = []
        let myPID = ProcessInfo.processInfo.processIdentifier
        let myUser = NSUserName()

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            let name = app.localizedName ?? app.bundleIdentifier ?? "App"
            let bundle = app.bundleIdentifier
            switch ICUEProcessFilter.classify(pid: pid, user: myUser, name: name, bundleIdentifier: bundle, currentPID: myPID) {
            case .activeHIDConflict:
                userConflictsByPID[pid] = ICUEProcessInfo(pid: pid, user: myUser, name: name, bundleIdentifier: bundle)
            case .rootBackgroundService:
                rootServicesByPID[pid] = ICUEProcessInfo(pid: pid, user: "root", name: name, bundleIdentifier: bundle)
            case .driverKitExtension:
                driverExts.insert("\(name) (PID \(pid))")
            case .ignored:
                break
            }
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "user=,pid=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        if (try? task.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if let output = String(data: data, encoding: .utf8) {
                for line in output.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    let parts = trimmed.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
                    guard parts.count == 3, let pid = Int32(parts[1]) else { continue }
                    let user = String(parts[0])
                    let fullComm = String(parts[2])
                    let shortName = URL(fileURLWithPath: fullComm).lastPathComponent

                    switch ICUEProcessFilter.classify(pid: pid, user: user, name: fullComm, bundleIdentifier: nil, currentPID: myPID) {
                    case .activeHIDConflict:
                        if userConflictsByPID[pid] == nil {
                            userConflictsByPID[pid] = ICUEProcessInfo(pid: pid, user: user, name: shortName, bundleIdentifier: nil)
                        }
                    case .rootBackgroundService:
                        if rootServicesByPID[pid] == nil {
                            rootServicesByPID[pid] = ICUEProcessInfo(pid: pid, user: user, name: shortName, bundleIdentifier: nil)
                        }
                    case .driverKitExtension:
                        driverExts.insert("\(shortName) (PID \(pid))")
                    case .ignored:
                        break
                    }
                }
            }
        }

        return ICUEStatus(
            activeHIDConflicts: userConflictsByPID.values.sorted { $0.name < $1.name },
            rootBackgroundServices: rootServicesByPID.values.sorted { $0.name < $1.name },
            systemExtensions: driverExts.sorted()
        )
    }

    /// Terminates user-owned iCUE processes without touching FluxHID itself.
    @discardableResult
    public static func terminateUserICUEProcesses() -> Bool {
        var terminatedAny = false
        let myPID = ProcessInfo.processInfo.processIdentifier
        let myUser = NSUserName()
        let status = detectICUEStatus()

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            let name = app.localizedName ?? app.bundleIdentifier ?? ""
            guard ICUEProcessFilter.classify(pid: pid, user: myUser, name: name, bundleIdentifier: app.bundleIdentifier, currentPID: myPID) == .activeHIDConflict else {
                continue
            }
            if app.terminate() || app.forceTerminate() {
                terminatedAny = true
            }
        }

        for proc in status.activeHIDConflicts {
            guard proc.pid != myPID, proc.pid > 1 else { continue }
            if Darwin.kill(proc.pid, SIGTERM) == 0 {
                terminatedAny = true
            }
        }

        return terminatedAny
    }

    /// Stops root-owned iCUE background services via native macOS Administrator authorization prompt.
    @discardableResult
    public static func terminateRootICUEServicesWithAdminPrompt(language: AppLanguage = .english) -> (success: Bool, errorMessage: String?) {
        let status = detectICUEStatus()
        let pids = status.rootBackgroundServices.map { String($0.pid) }.joined(separator: " ")
        let shellCmd: String
        if pids.isEmpty {
            shellCmd = "pkill -f 'iCUEUpdateService|CueLLAccessService' 2>/dev/null || true"
        } else {
            shellCmd = "kill -TERM \(pids) 2>/dev/null || true"
        }

        let escaped = shellCmd.replacingOccurrences(of: "\"", with: "\\\"")
        let appleScriptSource = "do shell script \"\(escaped)\" with administrator privileges"
        var errorDict: NSDictionary?
        if let script = NSAppleScript(source: appleScriptSource) {
            _ = script.executeAndReturnError(&errorDict)
            if let errorDict {
                let msg = (errorDict[NSAppleScript.errorMessage] as? String) ?? L10n.tr("log.authorizationCancelled", lang: language)
                return (false, msg)
            }
            return (true, nil)
        }
        return (false, L10n.tr("log.unableToCreateAppleScript", lang: language))
    }

    public func snapshotDevices() -> [PeripheralState] {
        channelsLock.lock()
        defer { channelsLock.unlock() }
        return currentDevices
    }

    // MARK: - Private IOKit RunLoop

    private func registerPowerObservers() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.restoreHardwareModeAllSync()
        }
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.workQueue.async { [weak self] in
                self?.handleDisplayWake()
            }
            self.workQueue.async { [weak self] in
                self?.scheduleWakeRefresh()
            }
        }
        // Display sleep is far more frequent than system sleep (screen lock,
        // screen saver) and is exactly when software-mode keep-alive/RGB
        // traffic kept wireless devices from entering their own sleep.
        screensSleepObserver = center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.workQueue.async { [weak self] in
                self?.handleDisplaySleep()
            }
        }
        screensWakeObserver = center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.workQueue.async { [weak self] in
                self?.handleDisplayWake()
            }
        }
    }

    /// Display off: no one can use the devices, so every periodic HID timer
    /// stops and Bragi devices leave software mode (which otherwise blocks
    /// their firmware sleep). Runs on `workQueue`.
    private func handleDisplaySleep() {
        channelsLock.lock()
        let alreadyAsleep = displayIsAsleep
        displayIsAsleep = true
        channelsLock.unlock()
        guard isStarted, !alreadyAsleep else { return }
        suspendPollingTimers()
        logEvent(
            deviceName: "FluxHID",
            kind: .info,
            detail: "Display asleep — HID polling suspended, hardware mode restored"
        )
        restoreHardwareModeOnQueue()
    }

    /// Display/system awake: restart the suspended timers and re-apply the
    /// user's state (RGB, thumbwheel diversion). Duplicate wake
    /// notifications only cost an idempotent timer restart.
    private func handleDisplayWake() {
        channelsLock.lock()
        let wasAsleep = displayIsAsleep
        displayIsAsleep = false
        channelsLock.unlock()
        guard isStarted else { return }
        resumePollingTimers()
        restoreThumbwheelDivertedState()
        guard wasAsleep else { return }
        logEvent(
            deviceName: "FluxHID",
            kind: .info,
            detail: "Display awake — HID polling resumed"
        )
        scheduleWakeRefresh()
    }

    /// Coalesced post-wake refresh. System wake and display wake both arrive
    /// (in either order); running a full probe *and* a software-lighting
    /// re-apply twice means two firmware mode switches immediately after
    /// wake — exactly when the user starts typing again. One trailing work
    /// item keeps it to a single probe per wake.
    private func scheduleWakeRefresh() {
        wakeRefreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isStarted else { return }
            self.probeAllChannels(fullMetadata: true)
            if self.activeRGBConfig.effect != .hardware {
                self.applyRGBConfig(self.activeRGBConfig)
            }
        }
        wakeRefreshWorkItem = item
        workQueue.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    /// Cancels every periodic HID timer while the display is off. Timer
    /// state stays confined to `workQueue`, like the `start*Timer` methods.
    private func suspendPollingTimers() {
        pollTimer?.cancel()
        pollTimer = nil
        logitechProbeTimer?.cancel()
        logitechProbeTimer = nil
        dpiSyncTimer?.cancel()
        dpiSyncTimer = nil
        bragiKeepAliveTimer?.cancel()
        bragiKeepAliveTimer = nil
        smartShiftSyncTimer?.cancel()
        smartShiftSyncTimer = nil
        currentDPISyncInterval = nil
    }

    private func resumePollingTimers() {
        guard isStarted else { return }
        startPollingTimer(intervalSeconds: currentPollInterval)
        startMouseDPISyncTimer()
        startBragiKeepAliveTimer()
        startSmartShiftSyncTimer()
        startLogitechProbeTimer()
    }

    /// `restoreHardwareModeOnQueue()` clears the applied thumbwheel state
    /// (Logitech has no software mode, so it just un-diverts). Re-assert
    /// what the user configured once the machine is awake again so display
    /// sleep does not silently drop the feature.
    private func restoreThumbwheelDivertedState() {
        channelsLock.lock()
        let desired = thumbwheelDesired
        let devices = currentDevices
        channelsLock.unlock()
        guard !desired.isEmpty else { return }
        for device in devices
        where desired[device.id] == true && device.protocolKind == .hidpp && device.capabilities.supportsThumbwheel {
            setThumbwheelDiverted(device: device, enabled: true)
        }
    }

    /// IOKit matching dictionaries — VID-wide on purpose (regression fix
    /// 2026-12-11): matching by usage page as well *hid* endpoints that
    /// IOKit only surfaces under their concrete page/usage during
    /// Bluetooth pairing and Dongle↔BT reconnects, so devices appeared
    /// missing until restart and live DPI sync never reached them.
    /// Page/usage filtering now happens in `handleDeviceMatched` via the
    /// registry claim check; discovery stays as permissive as v1.0.3.
    /// Read-only battery from macOS (Bluetooth/passive devices) for a group.
    /// Prefers accessory power sources (`pmset -g accps`), which include
    /// Corsair BLE devices; falls back to IORegistry/HID element reads.
    private func batteryPercentFromSystem(groupKey: String) -> Int? {
        channelsLock.lock()
        let device = groupKeyDevices[groupKey]
        let passiveName = passiveDescriptors[groupKey]?.productName
        channelsLock.unlock()
        guard let device else { return nil }

        let identifier = AccessoryBatteryReader.registryIdentifier(for: device)
        let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? passiveName
        if let percent = AccessoryBatteryReader.batteryPercent(
            identifier: identifier,
            name: name,
            in: AccessoryBatteryReader.accessorySources()
        ) {
            return percent
        }
        return SystemBatteryReader.batteryPercent(for: device)
    }

    private func registryMatchingDictionaries() -> [CFDictionary] {
        registry.allSupportedVendorIDs.map { [kIOHIDVendorIDKey: Int($0)] as CFDictionary }
    }

    private func runHIDLoop(ready: DispatchSemaphore) {
        guard let rl = CFRunLoopGetCurrent() else {
            ready.signal()
            return
        }
        runLoop = rl

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = mgr

        let vendorDictionaries = registryMatchingDictionaries()
        IOHIDManagerSetDeviceMatchingMultiple(mgr, vendorDictionaries as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, FluxHIDManager.deviceMatchedCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, FluxHIDManager.deviceRemovedCallback, context)
        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

        ready.signal()
        CFRunLoopRun()
    }

    private func startPollingTimer(intervalSeconds: Int) {
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + .seconds(intervalSeconds), repeating: .seconds(intervalSeconds))
        timer.setEventHandler { [weak self] in
            guard let self, self.secondsSinceUserInput() < 300 else { return }
            self.probeAllChannels(fullMetadata: false)
            self.scheduleMatchedDeviceReenumeration()
        }
        timer.resume()
        pollTimer = timer
    }

    private func startLogitechProbeTimer() {
        logitechProbeTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: logitechQueue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(120))
        timer.setEventHandler { [weak self] in
            guard let self, self.secondsSinceUserInput() < 300 else { return }
            self.probeLogitechSessions()
        }
        timer.resume()
        logitechProbeTimer = timer
    }

    /// Slow-path Logitech probe on its own queue; results are cached and the
    /// normal device snapshot is rebuilt afterwards (fast).
    private var logitechProbeInFlight = false

    private func probeLogitechSessions() {
        channelsLock.lock()
        let sessions = Array(logitechSessions.values)
        let busy = logitechProbeInFlight
        if !busy { logitechProbeInFlight = true }
        channelsLock.unlock()
        guard !sessions.isEmpty, !busy else { return }
        defer {
            channelsLock.lock()
            logitechProbeInFlight = false
            channelsLock.unlock()
        }

        var cache: [String: [LogitechSession.DeviceInfo]] = [:]
        for session in sessions {
            cache[session.descriptor.groupKey] = session.probe()
            for (index, ids) in session.drainFeatureLogs() {
                let text = ids.map { String(format: "0x%04X", $0) }.joined(separator: " ")
                self.logEvent(
                    deviceName: session.descriptor.productName,
                    kind: .info,
                    detail: "HID++ device \(index) features: \(text)"
                )
            }
        }
        channelsLock.lock()
        logitechDeviceCache = cache
        channelsLock.unlock()
        workQueue.async { [weak self] in
            self?.probeAllChannels(fullMetadata: false)
        }
    }

    private var logitechFastProbeItems: [String: DispatchWorkItem] = [:]
    private var lastLogitechFastProbe: [String: CFAbsoluteTime] = [:]

    /// A HID++ notification means the paired device just woke up / changed
    /// state. Re-probe the session (debounced, at most every 5 s) so DPI,
    /// backlight and battery changes show up without waiting for the 20 s
    /// poll. All state stays confined to `logitechQueue`.
    /// Backlight changes made on the keyboard (Fn keys) arrive as HID++
    /// notifications with the new level; apply them without waiting for a
    /// probe, so the GUI tracks the hardware immediately.
    private func handleLogitechNotification(groupKey: String, message: HIDPPProtocol.Message) {
        guard let session = logitechSession(for: groupKey) else { return }

        if let update = session.thumbwheelUpdate(from: message) {
            if update.event.rotation != 0 {
                postThumbwheelScroll(update.event.rotation)
            }
            if update.event.singleTap {
                DispatchQueue.main.async { [weak self] in
                    self?.onThumbwheelTap?(groupKey)
                }
            }
            return
        }

        guard let update = session.backlightUpdate(from: message) else { return }
        workQueue.async { [weak self] in
            self?.applyLogitechBrightnessToState(
                groupKey: groupKey,
                childId: update.deviceIndex,
                percent: update.percent
            )
        }
    }

    private func postThumbwheelScroll(_ rotation: Int) {
        let delta = max(-20, min(20, rotation))
        guard delta != 0,
              let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 2,
                wheel1: 0,
                wheel2: Int32(delta),
                wheel3: 0
              ) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
        event.post(tap: .cghidEventTap)
    }

    /// Enables/disables HID++ thumbwheel diversion for one Logitech mouse.
    public func setThumbwheelDiverted(device: PeripheralState, enabled: Bool) {
        guard device.protocolKind == .hidpp, device.capabilities.supportsThumbwheel else { return }
        let stateKey = device.id
        channelsLock.lock()
        thumbwheelDesired[stateKey] = enabled
        let applied = thumbwheelApplied[stateKey]
        channelsLock.unlock()
        guard applied != enabled else { return }
        logitechQueue.async { [weak self] in
            guard let self, let session = self.logitechSession(for: device.dongleKey) else { return }
            let ok = session.setThumbwheelDiverted(deviceIndex: device.childId, diverted: enabled)
            if ok {
                self.channelsLock.lock()
                self.thumbwheelApplied[stateKey] = enabled
                self.channelsLock.unlock()
                self.logEvent(
                    deviceName: device.name,
                    kind: .info,
                    detail: "Thumbwheel \(enabled ? "diverted" : "native")"
                )
            }
        }
    }

    private func applyLogitechBrightnessToState(groupKey: String, childId: UInt8, percent: Int) {
        channelsLock.lock()
        var snapshot = currentDevices
        var changed = false
        for index in snapshot.indices
        where snapshot[index].dongleKey == groupKey && snapshot[index].childId == childId {
            if snapshot[index].brightnessPercent != percent {
                snapshot[index].brightnessPercent = percent
                changed = true
            }
        }
        if changed { currentDevices = snapshot }
        channelsLock.unlock()
        if changed { onDevicesChanged?(snapshot) }
    }

    /// Optimistic UI update after a DPI write; the debounced
    /// session probe verifies it later without blocking rapid cycling.
    private func applyDPIToState(groupKey: String, childId: UInt8, dpi: Int) {
        channelsLock.lock()
        var snapshot = currentDevices
        var changed = false
        for index in snapshot.indices
        where snapshot[index].dongleKey == groupKey && snapshot[index].childId == childId {
            if snapshot[index].dpiX != dpi { snapshot[index].dpiX = dpi; changed = true }
            if snapshot[index].dpiY != dpi { snapshot[index].dpiY = dpi; changed = true }
        }
        if changed { currentDevices = snapshot }
        channelsLock.unlock()
        if changed { onDevicesChanged?(snapshot) }
    }

    private func scheduleLogitechSessionProbe(groupKey: String) {
        logitechQueue.async { [weak self] in
            guard let self else { return }
            self.logitechFastProbeItems[groupKey]?.cancel()
            let now = CFAbsoluteTimeGetCurrent()
            if let last = self.lastLogitechFastProbe[groupKey], now - last < 10 { return }
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lastLogitechFastProbe[groupKey] = CFAbsoluteTimeGetCurrent()
                self.probeLogitechSessions()
            }
            self.logitechFastProbeItems[groupKey] = item
            self.logitechQueue.asyncAfter(deadline: .now() + 1.0, execute: item)
        }
    }

    private func scheduleLogitechSlowProbe() {
        logitechQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.probeLogitechSessions()
        }
    }

    private func startBragiKeepAliveTimer() {
        bragiKeepAliveTimer?.cancel()
        keepAliveWasSuspended = false
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // Keep-alive packets exist for hands-on use (vendor buttons need
            // software mode); while the user is idle or the display is off
            // they only stop the wireless device from sleeping.
            guard self.isKeepAliveAllowed() else {
                self.keepAliveWasSuspended = true
                return
            }
            if self.keepAliveWasSuspended {
                self.keepAliveWasSuspended = false
                self.resumeAfterIdleSuspension()
            }
            self.channelsLock.lock()
            let ids = self.softwareModeDeviceIDs
            let devices = self.currentDevices
            self.channelsLock.unlock()
            for device in devices where ids.contains(device.id) && device.protocolKind == .bragi {
                guard let channel = self.channel(for: device.dongleKey) else { continue }
                let framing = channel.detectedFraming ?? .standard
                self.session(for: channel).keepAlive(childId: device.childId, framing: framing)
            }
        }
        timer.resume()
        bragiKeepAliveTimer = timer
    }

    /// Keep-alive is suspended while the display is asleep or the user has
    /// been idle for more than 300 s; both imply no vendor-button use.
    private func isKeepAliveAllowed() -> Bool {
        channelsLock.lock()
        let displayAsleep = displayIsAsleep
        channelsLock.unlock()
        guard !displayAsleep else { return false }
        return secondsSinceUserInput() <= Self.idleSuspendSeconds
    }

    /// Keep-alive was silent long enough for the firmware to fall back to
    /// hardware mode (that is exactly what makes the device sleep). Re-apply
    /// what the user configured before pings resume: software mode for
    /// vendor buttons and the active software lighting, which a hardware
    /// mode fallback repaints with the onboard effect.
    private func resumeAfterIdleSuspension() {
        channelsLock.lock()
        let ids = softwareModeDeviceIDs
        let devices = currentDevices
        channelsLock.unlock()
        let tracked = devices.filter { ids.contains($0.id) && $0.protocolKind == .bragi }
        guard !tracked.isEmpty else { return }
        if activeRGBConfig.effect != .hardware {
            // Restrict to the devices that were in software mode: hardware-
            // mode targets (e.g. K65) must not be re-programmed.
            applyRGBConfig(activeRGBConfig, to: tracked)
        }
        for device in tracked {
            guard let channel = channel(for: device.dongleKey) else { continue }
            let framing = channel.detectedFraming ?? .standard
            _ = session(for: channel).setProperty(
                childId: device.childId,
                property: BragiProtocol.Property.mode,
                value: DeviceMode.software.rawValue,
                framing: framing
            )
        }
    }

    private func markSoftwareMode(_ device: PeripheralState) {
        channelsLock.lock()
        softwareModeDeviceIDs.insert(device.id)
        channelsLock.unlock()
    }

    /// Corsair mice only deliver their extra/vendor buttons while the host
    /// drives them in software mode; hardware mode keeps those buttons
    /// firmware-local (DPI/profile) and sends no button events.
    private func ensureSoftwareModeForBragiMice(_ devices: [PeripheralState]) {
        for device in devices where device.kind == .mouse && device.protocolKind == .bragi {
            channelsLock.lock()
            let alreadyManaged = softwareModeDeviceIDs.contains(device.id)
            channelsLock.unlock()
            guard !alreadyManaged, let channel = channel(for: device.dongleKey) else { continue }
            onSuppressMouseButtons?(2.0)
            let framing = channel.detectedFraming ?? .standard
            _ = session(for: channel).setProperty(
                childId: device.childId,
                property: BragiProtocol.Property.mode,
                value: DeviceMode.software.rawValue,
                framing: framing
            )
            markSoftwareMode(device)
            logEvent(
                deviceName: device.name,
                kind: .info,
                detail: "Software mode (vendor buttons)"
            )
        }
    }

    private func startSmartShiftSyncTimer() {
        smartShiftSyncTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: logitechQueue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // SmartShift is a preference nobody changes while away from the
            // keyboard; polling it every few seconds only woke the mouse's
            // radio.
            guard self.secondsSinceUserInput() <= 120 else { return }
            self.channelsLock.lock()
            let devices = self.currentDevices.filter {
                $0.protocolKind == .hidpp && $0.capabilities.supportsSmartShift
            }
            let sessions = self.logitechSessions
            self.channelsLock.unlock()
            for device in devices {
                guard let session = sessions[device.dongleKey], session.isPollingAwake else { continue }
                if let status = session.pollSmartShift(deviceIndex: device.childId) {
                    self.applySmartShiftToState(
                        groupKey: device.dongleKey,
                        childId: device.childId,
                        status: status
                    )
                }
            }
        }
        timer.resume()
        smartShiftSyncTimer = timer
    }

    private func applySmartShiftToState(
        groupKey: String,
        childId: UInt8,
        status: HIDPPProtocol.SmartShiftStatus
    ) {
        channelsLock.lock()
        var snapshot = currentDevices
        var changed = false
        let mode = SmartShiftMode(rawValue: status.mode)
        for index in snapshot.indices
        where snapshot[index].dongleKey == groupKey && snapshot[index].childId == childId {
            if snapshot[index].smartShiftMode != mode { snapshot[index].smartShiftMode = mode; changed = true }
            if snapshot[index].smartShiftThreshold != status.threshold {
                snapshot[index].smartShiftThreshold = status.threshold
                changed = true
            }
            if snapshot[index].smartShiftTorque != status.torque {
                snapshot[index].smartShiftTorque = status.torque
                changed = true
            }
        }
        if changed { currentDevices = snapshot }
        channelsLock.unlock()
        if changed { onDevicesChanged?(snapshot) }
    }

    private func startMouseDPISyncTimer() {
        dpiSyncTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.setEventHandler { [weak self] in
            guard let self, let currentTimer = self.dpiSyncTimer else { return }
            self.tickMouseDPISync(timer: currentTimer)
        }
        applyDPISyncCadence(currentCadenceInterval(), to: timer)
        timer.resume()
        dpiSyncTimer = timer
    }

    /// Re-arms `timer` for the current cadence. While suspended the timer
    /// wakes only to re-check activity (`suspendedRecheckSeconds`) and does
    /// no HID traffic, so it never holds a radio awake.
    private func applyDPISyncCadence(_ interval: TimeInterval?, to timer: DispatchSourceTimer) {
        currentDPISyncInterval = interval
        let next = interval ?? Self.suspendedRecheckSeconds
        timer.schedule(deadline: .now() + next, repeating: next)
    }

    private func tickMouseDPISync(timer: DispatchSourceTimer) {
        let interval = currentCadenceInterval()
        if interval != currentDPISyncInterval {
            applyDPISyncCadence(interval, to: timer)
        }
        guard interval != nil else { return }
        probeMouseDPIOnly(targetGroupKey: nil)
    }

    /// Adaptive DPI-sync interval for the current state; `nil` = suspended.
    /// Both signals are safe off the main thread: `NSApp` must not be
    /// touched from the HID queue, but `NSWorkspace.frontmostApplication`
    /// and CoreGraphics' session event timestamps are.
    private func currentCadenceInterval() -> TimeInterval? {
        channelsLock.lock()
        let displayAsleep = displayIsAsleep
        channelsLock.unlock()
        return dpiSyncCadence.interval(
            isAppActive: Self.isAppFrontmost(),
            secondsSinceUserInput: self.secondsSinceUserInput(),
            isDisplayAwake: !displayAsleep
        )
    }

    private static func isAppFrontmost() -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        return frontmost.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    private func scheduleFastMouseDPIProbe(groupKey: String) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.fastDPIProbeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.probeMouseDPIOnly(targetGroupKey: groupKey)
            }
            self.fastDPIProbeWorkItem = item
            self.workQueue.asyncAfter(deadline: .now() + 0.1, execute: item)
        }
    }

    private func probeMouseDPIOnly(targetGroupKey: String?) {
        channelsLock.lock()
        var snapshot = currentDevices
        let channelMap = channels
        channelsLock.unlock()

        var didChange = false
        for i in snapshot.indices {
            let dev = snapshot[i]
            guard dev.protocolKind == .bragi,
                  dev.kind == .mouse,
                  dev.capabilities.supportsDPI,
                  targetGroupKey == nil || dev.dongleKey == targetGroupKey,
                  let channel = channelMap[dev.dongleKey] else {
                continue
            }

            let framing = channel.detectedFraming ?? .standard
            let newX = session(for: channel).getProperty(childId: dev.childId, property: BragiProtocol.Property.dpiX, framing: framing).map { Int($0.value) }
            let newY = session(for: channel).getProperty(childId: dev.childId, property: BragiProtocol.Property.dpiY, framing: framing).map { Int($0.value) }
            let newStage = session(for: channel).getProperty(childId: dev.childId, property: BragiProtocol.Property.dpiIndex, framing: framing).map { Int($0.value) }

            if let x = newX, x != snapshot[i].dpiX {
                snapshot[i].dpiX = x
                didChange = true
            }
            if let y = newY, y != snapshot[i].dpiY {
                snapshot[i].dpiY = y
                didChange = true
            }
            if let stage = newStage, stage != snapshot[i].activeDpiStage {
                snapshot[i].activeDpiStage = stage
                didChange = true
            }
        }

        if didChange {
            channelsLock.lock()
            currentDevices = snapshot
            channelsLock.unlock()
            onDevicesChanged?(snapshot)
        }
    }

    private static let deviceMatchedCallback: IOHIDDeviceCallback = { context, result, _, device in
        guard result == kIOReturnSuccess, let context else { return }
        let manager = Unmanaged<FluxHIDManager>.fromOpaque(context).takeUnretainedValue()
        manager.handleDeviceMatched(device)
    }

    private static let deviceRemovedCallback: IOHIDDeviceCallback = { context, result, _, device in
        guard result == kIOReturnSuccess, let context else { return }
        let manager = Unmanaged<FluxHIDManager>.fromOpaque(context).takeUnretainedValue()
        manager.handleDeviceRemoved(device)
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        let desc = HIDInterfaceEndpoint.readDescriptor(from: device)
        let ptr = Unmanaged.passUnretained(device).toOpaque()
        let groupKey = desc.groupKey

        // Hot-plug diagnostics: log every newly seen interface once, so a
        // Bluetooth switch that "needs an app restart" can be diagnosed
        // from the event log (match arriving? claimed or passive?).
        // Dedupe by a stable interface identity; pointer identity differs
        // between callbacks and IOHIDManagerCopyDevices snapshots.
        let interfaceKey = "\(groupKey):p\(desc.primaryUsagePage):u\(desc.primaryUsage)"
        channelsLock.lock()
        let isNewInterface = !knownInterfaces.contains(interfaceKey)
        if isNewInterface { knownInterfaces.insert(interfaceKey) }
        channelsLock.unlock()
        guard isNewInterface else { return }
        if isNewInterface {
            logEvent(
                deviceName: desc.productName,
                kind: .info,
                detail: String(
                    format: "HID match: VID 0x%04X PID 0x%04X page 0x%04X usage %u (out %d B)",
                    desc.vendorID, desc.productID, desc.primaryUsagePage, desc.primaryUsage, desc.maxOutputReportSize
                )
            )
        }

        if desc.primaryUsagePage == 0x01, desc.primaryUsage == 2 {
            channelsLock.lock()
            let hasMonitor = mouseMonitors[interfaceKey] != nil
            channelsLock.unlock()
            if !hasMonitor {
                let monitor = MouseInputMonitor(device: device, groupKey: groupKey)
                if monitor.start() {
                    channelsLock.lock()
                    mouseMonitors[interfaceKey] = monitor
                    channelsLock.unlock()
                }
            }
        }

        // Bragi devices deliver vendor button notifications on the Usage 2
        // interface (0 output reports). It was previously treated as passive,
        // so the extra buttons never reached the app.
        if desc.vendorID == corsairVendorID, desc.primaryUsagePage == bragiUsagePage, desc.primaryUsage == 2 {
            let endpoint = HIDInterfaceEndpoint(device: device, descriptor: desc)
            let notifyOpen = endpoint.open()
            if notifyOpen == kIOReturnSuccess {
                channelsLock.lock()
                let channel = (channels[groupKey] as? BragiDeviceChannel) ?? BragiDeviceChannel(groupKey: groupKey)
                configureBragiChannelCallbacks(channel, groupKey: groupKey)
                channel.attachEndpoint(endpoint)
                channels[groupKey] = channel
                groupKeyDevices[groupKey] = device
                deviceToGroupKey[ptr] = (groupKey, true)
                channelsLock.unlock()
                logEvent(
                    deviceName: desc.productName,
                    kind: .info,
                    detail: "Bragi notification interface (usage 2)"
                )
            }
            return
        }

        let claimingDriver = registry.driver(forVendorID: desc.vendorID, productID: desc.productID, usagePage: desc.primaryUsagePage)
        let claimsControl = claimingDriver?.claimsControlEndpoint(usagePage: desc.primaryUsagePage, usage: desc.primaryUsage) ?? false
        // Best-effort Bluetooth (Phase 6): Corsair Bragi devices paired over
        // Bluetooth often expose no 0xFF42 *control* claim via the registry
        // path above, so they only landed in the passive list (kind known,
        // battery/DPI never probed). If VID+page say Corsair Bragi, open and
        // probe directly like wired/dongle — battery then shows if the
        // device answers. Failure falls back to passive (see below).
        if claimingDriver?.driverID == LogitechHIDPPDriver.identifier, claimsControl {
            let endpoint = HIDInterfaceEndpoint(device: device, descriptor: desc)
            let openResult = endpoint.open()
            if openResult == kIOReturnSuccess {
                channelsLock.lock()
                let channel = logitechChannels[groupKey] ?? HIDPPChannel(groupKey: groupKey)
                channel.onAnyReport = { [weak self] in
                    self?.scheduleLogitechSessionProbe(groupKey: groupKey)
                }
                channel.onNotification = { [weak self] message in
                    self?.handleLogitechNotification(groupKey: groupKey, message: message)
                }
                channel.attachEndpoint(endpoint)
                logitechChannels[groupKey] = channel
                logitechSessions[groupKey] = LogitechSession(channel: channel, descriptor: desc)
                groupKeyDevices[groupKey] = device
                deviceToGroupKey[ptr] = (groupKey, false)
                channelsLock.unlock()
                logEvent(
                    deviceName: desc.productName,
                    kind: .connected,
                    detail: String(format: "Logitech HID++ interface (page 0x%04X)", desc.primaryUsagePage)
                )
                scheduleLogitechSlowProbe()
                return
            }
        }

        let isCorsairBragiBluetoothCandidate =
            desc.vendorID == corsairVendorID && desc.primaryUsagePage == bragiUsagePage
        if !claimsControl, isNewInterface {
            logEvent(
                deviceName: desc.productName,
                kind: .info,
                detail: isCorsairBragiBluetoothCandidate ? "Bragi BT candidate → probing" : "Passive interface (no vendor claim)"
            )
        }
        guard claimsControl || isCorsairBragiBluetoothCandidate else {
            let isPassiveRelevant = legacyNXPUsagePages.contains(desc.primaryUsagePage)
                || (desc.primaryUsagePage == 0x01 && (desc.primaryUsage == 2 || desc.primaryUsage == 6))
                || claimingDriver != nil
            if isPassiveRelevant {
                channelsLock.lock()
                if passiveDescriptors[groupKey] == nil || legacyNXPUsagePages.contains(desc.primaryUsagePage) {
                    passiveDescriptors[groupKey] = desc
                }
                groupKeyDevices[groupKey] = device
                deviceToGroupKey[ptr] = (groupKey, false)
                channelsLock.unlock()

                workQueue.async { [weak self] in
                    self?.probeAllChannels(fullMetadata: false)
                }
            }
            return
        }

        let endpoint = HIDInterfaceEndpoint(device: device, descriptor: desc)
        let openResult = endpoint.open()

        if openResult != kIOReturnSuccess {
            logEvent(
                deviceName: desc.productName,
                kind: .timeout,
                detail: trLog("log.openFailed", openResult)
            )
            // Best-effort fallback: keep the device visible passively
            // instead of dropping it (Bluetooth claim rejected by macOS).
            channelsLock.lock()
            if passiveDescriptors[groupKey] == nil {
                passiveDescriptors[groupKey] = desc
            }
            groupKeyDevices[groupKey] = device
            deviceToGroupKey[ptr] = (groupKey, false)
            channelsLock.unlock()
            workQueue.async { [weak self] in
                self?.probeAllChannels(fullMetadata: false)
            }
            return
        }

        channelsLock.lock()
        let channel = (channels[groupKey] as? BragiDeviceChannel) ?? BragiDeviceChannel(groupKey: groupKey)
        configureBragiChannelCallbacks(channel, groupKey: groupKey)
        channel.attachEndpoint(endpoint)
        channels[groupKey] = channel
        groupKeyDevices[groupKey] = device
        deviceToGroupKey[ptr] = (groupKey, true)
        channelsLock.unlock()

        if desc.primaryUsage == 1 || desc.maxOutputReportSize >= 64 {
            logEvent(
                deviceName: desc.productName,
                kind: .connected,
                detail: trLog("log.connected", Int(desc.productID), Int(desc.locationID))
            )
            workQueue.async { [weak self] in
                self?.probeAllChannels(fullMetadata: true)
            }
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let ptr = Unmanaged.passUnretained(device).toOpaque()
        let removedDesc = HIDInterfaceEndpoint.readDescriptor(from: device)
        let removedInterfaceKey = "\(removedDesc.groupKey):p\(removedDesc.primaryUsagePage):u\(removedDesc.primaryUsage)"

        channelsLock.lock()
        let entry = deviceToGroupKey.removeValue(forKey: ptr)
        if let entry {
            probeGate.forget(groupKey: entry.key)
        }
        var removedName: String?
        if let entry {
            if entry.isBragi, let channel = channels[entry.key] {
                removedName = channel.primaryDescriptor?.productName
                if channel.detachDevice(device) {
                    channels.removeValue(forKey: entry.key)
                }
            } else if !entry.isBragi {
                if let channel = logitechChannels[entry.key], channel.detachDevice(device) {
                    logitechChannels.removeValue(forKey: entry.key)
                    logitechSessions.removeValue(forKey: entry.key)
                    logitechDeviceCache.removeValue(forKey: entry.key)
                    thumbwheelApplied = thumbwheelApplied.filter { !$0.key.hasPrefix("\(entry.key):") }
                    thumbwheelDesired = thumbwheelDesired.filter { !$0.key.hasPrefix("\(entry.key):") }
                    groupKeyDevices.removeValue(forKey: entry.key)
                    removedName = channel.groupKey
                }
                let stillHasOtherPassive = deviceToGroupKey.values.contains { $0.key == entry.key && !$0.isBragi }
                if !stillHasOtherPassive {
                    if let name = passiveDescriptors.removeValue(forKey: entry.key)?.productName, removedName == nil {
                        removedName = name
                    }
                    groupKeyDevices.removeValue(forKey: entry.key)
                }
            }
        }
        knownInterfaces.remove(removedInterfaceKey)
        let removedMonitor = mouseMonitors.removeValue(forKey: removedInterfaceKey)
        channelsLock.unlock()
        removedMonitor?.stop()

        if let removedName {
            logEvent(deviceName: removedName, kind: .disconnected, detail: trLog("log.disconnected"))
        }
        workQueue.async { [weak self] in
            self?.probeAllChannels(fullMetadata: false)
        }
    }

    // MARK: - Bragi & Universal Probing

    private func channel(for groupKey: String) -> (any HIDChannelProtocol)? {
        channelsLock.lock()
        defer { channelsLock.unlock() }
        return channels[groupKey]
    }

    /// Bragi transaction session for a channel (Phase 4a). Sessions are
    /// stateless wrappers — safe to create per call; all state lives in
    /// the shared channel object.
    private func session(for channel: any HIDChannelProtocol) -> BragiSession {
        BragiSession(channel: channel)
    }

    /// HID++ battery status codes: 0 discharging, 1 charging, 2 full, 3 error.
    private static func batteryStatus(fromHIDPP code: Int?) -> BatteryStatus {
        switch code {
        case 1: return .charging
        case 2: return .full
        case 0: return .discharging
        default: return .unknown
        }
    }

    private func logitechSession(for groupKey: String) -> LogitechSession? {
        channelsLock.lock()
        defer { channelsLock.unlock() }
        return logitechSessions[groupKey]
    }

    private func scheduleLogitechProbe(groupKey: String) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.fastLogitechProbeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.probeAllChannels(fullMetadata: false)
            }
            self.fastLogitechProbeWorkItem = item
            self.workQueue.asyncAfter(deadline: .now() + 0.1, execute: item)
        }
    }

    private func probeAllChannels(fullMetadata: Bool) {
        channelsLock.lock()
        let channelList: [any HIDChannelProtocol] = Array(channels.values)
        let passiveList = passiveDescriptors
        let previousStates = Dictionary(uniqueKeysWithValues: currentDevices.map { ($0.id, $0) })
        channelsLock.unlock()

        var discovered: [PeripheralState] = []
        var activeGroupKeys = Set<String>()

        for channel in channelList {
            guard let desc = channel.primaryDescriptor, channel.hasCommandEndpoint else { continue }
            activeGroupKeys.insert(desc.groupKey)
            let known = registry.describeDevice(vendorID: desc.vendorID, productID: desc.productID, fallbackName: desc.productName)
            let framing = session(for: channel).ensureFraming()

            let bitfieldRes = session(for: channel).getProperty(childId: 0, property: BragiProtocol.Property.subdeviceBitfield, framing: framing)
                ?? session(for: channel).getProperty(childId: 0, property: BragiProtocol.Property.subdeviceBitfield, framing: framing)

            if let bitfieldRes {
                let childIDs = BragiProtocol.parseSubdeviceBitfield(bitfieldRes.value)
                let dongleId = "\(desc.groupKey):0"
                let donglePrev = previousStates[dongleId]

                let dongleState = PeripheralState(
                    id: dongleId,
                    dongleKey: desc.groupKey,
                    name: known.name,
                    vid: desc.vendorID,
                    pid: desc.productID,
                    kind: .dongle,
                    protocolKind: .bragi,
                    capabilities: DeviceCapabilities(supportsSubdevices: true, ledZoneCount: 0),
                    childId: 0,
                    locationID: desc.locationID,
                    serialNumber: desc.serialNumber,
                    isConnected: true,
                    firmwareVersion: fullMetadata ? session(for: channel).readFirmware(childId: 0, framing: framing) : donglePrev?.firmwareVersion,
                    lastLatencyMs: bitfieldRes.latencyMs,
                    packetErrors: donglePrev?.packetErrors ?? 0,
                    lastSeen: Date()
                )
                discovered.append(dongleState)

                for childId in childIDs {
                    if let childState = probeEndpointDevice(
                        channel: channel,
                        dongleDesc: desc,
                        childId: childId,
                        framing: framing,
                        fullMetadata: fullMetadata,
                        previous: previousStates["\(desc.groupKey):\(childId)"]
                    ) {
                        discovered.append(childState)
                    }
                }
            } else if known.kind == .dongle {
                let dongleId = "\(desc.groupKey):0"
                let donglePrev = previousStates[dongleId]
                discovered.append(
                    PeripheralState(
                        id: dongleId,
                        dongleKey: desc.groupKey,
                        name: known.name,
                        vid: desc.vendorID,
                        pid: desc.productID,
                        kind: .dongle,
                        protocolKind: .bragi,
                        capabilities: DeviceCapabilities(supportsSubdevices: true, ledZoneCount: 0),
                        childId: 0,
                        locationID: desc.locationID,
                        serialNumber: desc.serialNumber,
                        isConnected: true,
                        firmwareVersion: donglePrev?.firmwareVersion,
                        packetErrors: donglePrev?.packetErrors ?? 0,
                        lastSeen: Date()
                    )
                )
            } else {
                let deviceId = "\(desc.groupKey):0"
                if let directState = probeEndpointDevice(
                    channel: channel,
                    dongleDesc: desc,
                    childId: 0,
                    framing: framing,
                    fullMetadata: fullMetadata,
                    previous: previousStates[deviceId]
                ) {
                    discovered.append(directState)
                } else {
                    discovered.append(
                        PeripheralState(
                            id: deviceId,
                            dongleKey: desc.groupKey,
                            name: known.name,
                            vid: desc.vendorID,
                            pid: desc.productID,
                            kind: known.kind,
                            protocolKind: .bragi,
                            capabilities: DeviceCapabilities(
                                supportsDPI: known.supportsDPI,
                                supportsBrightness: known.supportsLighting,
                                supportsRGB: known.supportsLighting,
                                ledZoneCount: known.ledZoneCount
                            ),
                            childId: 0,
                            locationID: desc.locationID,
                            serialNumber: desc.serialNumber,
                            isConnected: true,
                            packetErrors: (previousStates[deviceId]?.packetErrors ?? 0) + 1,
                            lastSeen: Date()
                        )
                    )
                }
            }
        }

        // Logitech HID++ devices (Bolt/Unifying receivers and direct pairs).
        channelsLock.lock()
        let logitechSessionsSnapshot = logitechSessions
        let logitechCacheSnapshot = logitechDeviceCache
        channelsLock.unlock()

        for (groupKey, session) in logitechSessionsSnapshot {
            let infos = logitechCacheSnapshot[groupKey] ?? []
            guard !infos.isEmpty || session.isReceiverLike else { continue }
            activeGroupKeys.insert(groupKey)
            let descriptor = session.descriptor
            let known = registry.describeDevice(vendorID: descriptor.vendorID, productID: descriptor.productID, fallbackName: descriptor.productName)

            if session.isReceiverLike {
                discovered.append(
                    PeripheralState(
                        id: "\(groupKey):receiver",
                        dongleKey: groupKey,
                        name: known.name,
                        vid: descriptor.vendorID,
                        pid: descriptor.productID,
                        kind: .dongle,
                        protocolKind: .hidpp,
                        capabilities: DeviceCapabilities(ledZoneCount: 0),
                        childId: 0,
                        locationID: descriptor.locationID,
                        serialNumber: descriptor.serialNumber,
                        isConnected: true,
                        lastSeen: Date()
                    )
                )
            }

            for info in infos {
                // Only surface devices with real telemetry; a nameless,
                // batteryless index is noise (Bolt HID++ queries pending).
                guard info.name != nil || info.batteryPercent != nil else { continue }
                let fallbackName = info.kind == .keyboard ? "Logitech Keyboard" : (info.kind == .mouse ? "Logitech Mouse" : "Logitech Device")
                discovered.append(
                    PeripheralState(
                        id: "\(groupKey):hi\(info.index)",
                        dongleKey: groupKey,
                        name: info.name ?? fallbackName,
                        vid: descriptor.vendorID,
                        pid: descriptor.productID,
                        kind: info.kind,
                        protocolKind: .hidpp,
                        capabilities: DeviceCapabilities(
                            supportsBattery: info.batteryPercent != nil,
                            supportsDPI: info.kind == .mouse,
                            supportsPollingRate: info.pollingRate != nil,
                            supportsBrightness: info.brightnessPercent != nil,
                            supportsSmartShift: info.supportsSmartShift,
                            supportsTunableTorque: info.supportsTunableTorque,
                            supportsThumbwheel: info.supportsThumbwheel,
                            ledZoneCount: 0
                        ),
                        childId: info.index,
                        locationID: descriptor.locationID,
                        serialNumber: descriptor.serialNumber,
                        isConnected: true,
                        batteryPercent: info.batteryPercent,
                        batteryStatus: Self.batteryStatus(fromHIDPP: info.batteryStatusCode),
                        pollingRate: info.pollingRate.flatMap { PollingRate(hz: $0) },
                        brightnessPercent: info.brightnessPercent,
                        dpiX: info.dpi,
                        dpiY: info.dpi,
                        dpiMin: info.dpiMin,
                        dpiMax: info.dpiMax,
                        firmwareVersion: info.firmware,
                        modelID: info.modelID,
                        smartShiftMode: info.smartShiftMode,
                        smartShiftThreshold: info.smartShiftThreshold,
                        smartShiftTorque: info.smartShiftTorque,
                        lastSeen: Date()
                    )
                )
            }
        }

        for (groupKey, desc) in passiveList where !activeGroupKeys.contains(groupKey) {
            let known = registry.describeDevice(vendorID: desc.vendorID, productID: desc.productID, fallbackName: desc.productName)
            var inferredKind = known.kind
            if inferredKind == .unknown {
                if desc.primaryUsage == 2 { inferredKind = .mouse }
                else if desc.primaryUsage == 6 { inferredKind = .keyboard }
            }
            let proto: HIDProtocolKind = legacyNXPUsagePages.contains(desc.primaryUsagePage) ? .legacyNXP : .standardHID
            // Passive devices don't speak the vendor protocol, but macOS
            // often exposes their battery (Bluetooth): read it read-only so
            // the menu bar / UI matches System Settings.
            let systemBattery = batteryPercentFromSystem(groupKey: groupKey)
            discovered.append(
                PeripheralState(
                    id: "\(groupKey):0",
                    dongleKey: groupKey,
                    name: known.name,
                    vid: desc.vendorID,
                    pid: desc.productID,
                    kind: inferredKind,
                    protocolKind: proto,
                    capabilities: DeviceCapabilities(
                        supportsBattery: systemBattery != nil,
                        ledZoneCount: 0
                    ),
                    childId: 0,
                    locationID: desc.locationID,
                    serialNumber: desc.serialNumber,
                    isConnected: true,
                    batteryPercent: systemBattery,
                    lastSeen: Date()
                )
            )
        }

        discovered.sort { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
            return lhs.name < rhs.name
        }

        ensureSoftwareModeForBragiMice(discovered)

        let warnings = detectUSBHubWarnings(from: discovered)

        // With exactly one mouse attached there is nothing to attribute: let
        // the tracker fall back to it, so per-device bindings keep working
        // after the mouse has been idle instead of expiring after 350 ms.
        let mouseKeys = Set(discovered.filter { $0.kind == .mouse }.map(\.dongleKey))
        MouseButtonPressTracker.shared.setSoleDeviceKey(mouseKeys.count == 1 ? mouseKeys.first : nil)

        channelsLock.lock()
        batteryCache.retain(deviceIDs: Set(discovered.map(\.id)))
        currentDevices = discovered
        channelsLock.unlock()

        onDevicesChanged?(discovered)
        onHubWarningsChanged?(warnings)
    }

    private func probeEndpointDevice(
        channel: any HIDChannelProtocol,
        dongleDesc: HIDDeviceDescriptor,
        childId: UInt8,
        framing: BragiFraming,
        fullMetadata: Bool,
        previous: PeripheralState?
    ) -> PeripheralState? {
        let vidRes = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.vid, framing: framing)
        let pidRes = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.pid, framing: framing)

        let vid = UInt16(truncatingIfNeeded: vidRes?.value ?? UInt32(dongleDesc.vendorID))
        let pid = UInt16(truncatingIfNeeded: pidRes?.value ?? UInt32(dongleDesc.productID))

        if childId > 0 && (vid == 0xFFFF || pid == 0xFFFF || (vidRes == nil && pidRes == nil)) {
            return nil
        }

        let deviceID = "\(dongleDesc.groupKey):\(childId)"
        // Battery is re-read only once its TTL expired (300 s, 30 s while
        // charging). Those two GETs are the most expensive part of a poll on
        // a wireless device, while a cached entry keeps the known value.
        let batteryReadAt = CFAbsoluteTimeGetCurrent()
        channelsLock.lock()
        let cachedBattery = batteryCache.cachedEntry(
            for: deviceID,
            now: batteryReadAt,
            chargingHint: previous?.batteryStatus == .charging
        )
        channelsLock.unlock()
        let reusesBatteryCache = cachedBattery != nil

        var known = registry.describeDevice(vendorID: vid, productID: pid, fallbackName: childId == 0 ? dongleDesc.productName : nil)
        let batLevelRes = reusesBatteryCache ? nil : session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.batteryLevel, framing: framing)
        let batStatusRes = reusesBatteryCache ? nil : session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.batteryStatus, framing: framing)
        let pollRateRes = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.pollRate, framing: framing)
        let brightnessRes = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.brightness, framing: framing)
        var modeRes = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.mode, framing: framing)

        // K65 PLUS Wireless disables its LEDs if left in Software Mode; auto-restore Hardware Mode on connect.
        let isK65Plus = KnownHIDDevice.isK65PlusWireless(pid: pid)
        if isK65Plus && modeRes?.value == UInt32(DeviceMode.software.rawValue) {
            _ = session(for: channel).setProperty(childId: childId, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
            modeRes = (UInt32(DeviceMode.hardware.rawValue), modeRes?.latencyMs ?? 0)
        }

        var dpiX = previous?.dpiX
        var dpiY = previous?.dpiY
        var dpiStage = previous?.activeDpiStage
        var angleSnap = previous?.angleSnapping

        // DPI values are refreshed by the dedicated sync timer (5–20 s) for
        // Bragi mice, on top of the notification-triggered fast probe, so the
        // periodic metadata pass does not need four more transactions on the
        // same radio. Full probes (connect/wake) still read them, and a device
        // of unknown kind needs the read to find out what it is.
        let readsDPIValues = fullMetadata || known.kind == .unknown
        if readsDPIValues, known.supportsDPI || known.kind == .mouse {
            if let x = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.dpiX, framing: framing) {
                dpiX = Int(x.value)
                if known.kind == .unknown {
                    known = KnownHIDDevice(vid: vid, pid: pid, name: known.name, kind: .mouse, supportsDPI: true, supportsLighting: true, ledZoneCount: 6)
                }
            }
            if let y = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.dpiY, framing: framing) {
                dpiY = Int(y.value)
            }
            if let idx = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.dpiIndex, framing: framing) {
                dpiStage = Int(idx.value)
            }
            if let snap = session(for: channel).getProperty(childId: childId, property: BragiProtocol.Property.angleSnap, framing: framing) {
                angleSnap = snap.value != 0
            }
        }

        let fw = fullMetadata ? session(for: channel).readFirmware(childId: childId, framing: framing) : previous?.firmwareVersion
        let radioFw = fullMetadata ? session(for: channel).readRadioFirmware(childId: childId, framing: framing) : previous?.radioFirmwareVersion
        let latency = batLevelRes?.latencyMs ?? pidRes?.latencyMs ?? previous?.lastLatencyMs

        channelsLock.lock()
        let isReadOnlyPoll = readOnlyPollingDeviceIDs.contains(deviceID) || (isK65Plus && childId > 0)
        channelsLock.unlock()

        // Honesty gate (Bluetooth): a device that is opened but never
        // answers the Bragi protocol must not advertise DPI/RGB controls
        // that silently do nothing. One successful property read is enough
        // to trust the catalog capabilities.
        let bragiResponsive =
            vidRes != nil || pidRes != nil || batLevelRes != nil ||
            batStatusRes != nil || pollRateRes != nil || brightnessRes != nil || modeRes != nil
        // macOS accessory battery is the fallback only when neither a fresh
        // Bragi read nor the cache can supply a percentage.
        let systemBattery = batLevelRes == nil && cachedBattery?.percent == nil
            ? batteryPercentFromSystem(groupKey: dongleDesc.groupKey)
            : nil
        let batteryPercent = batLevelRes.map { BragiProtocol.parseBatteryPercent($0.value) }
            ?? cachedBattery?.percent
            ?? previous?.batteryPercent
            ?? systemBattery
        let batteryStatus = batStatusRes.map { BatteryStatus(bragiRaw: $0.value) }
            ?? cachedBattery?.status
            ?? previous?.batteryStatus
            ?? .unknown

        let supportsDPI = bragiResponsive && ((dpiX != nil) || known.supportsDPI)
        let capabilities = DeviceCapabilities(
            supportsBattery: batLevelRes != nil
                || cachedBattery?.supportsBattery == true
                || systemBattery != nil
                || previous?.capabilities.supportsBattery == true,
            supportsDPI: supportsDPI,
            supportsPollingRate: bragiResponsive && (pollRateRes != nil || previous?.capabilities.supportsPollingRate == true),
            pollingRateReadOnly: isReadOnlyPoll,
            supportsAngleSnapping: bragiResponsive && (angleSnap != nil || previous?.capabilities.supportsAngleSnapping == true),
            supportsBrightness: bragiResponsive && (brightnessRes != nil || known.supportsLighting),
            supportsRGB: bragiResponsive && known.supportsLighting,
            supportsSubdevices: false,
            supportsSleepTimer: bragiResponsive && (isK65Plus || known.kind == .mouse),
            ledZoneCount: channel.probedZoneCount(forChild: childId) ?? known.ledZoneCount
        )

        if batLevelRes != nil || batStatusRes != nil {
            let entry = BatteryReadCache.Entry(
                percent: batteryPercent,
                status: batteryStatus,
                supportsBattery: capabilities.supportsBattery,
                capturedAt: batteryReadAt
            )
            channelsLock.lock()
            batteryCache.store(entry, for: deviceID)
            channelsLock.unlock()
        }

        return PeripheralState(
            id: deviceID,
            dongleKey: dongleDesc.groupKey,
            name: known.name,
            vid: vid,
            pid: pid,
            kind: known.kind,
            protocolKind: .bragi,
            capabilities: capabilities,
            childId: childId,
            locationID: dongleDesc.locationID,
            serialNumber: dongleDesc.serialNumber,
            isConnected: true,
            batteryPercent: batteryPercent,
            batteryStatus: batteryStatus,
            pollingRate: pollRateRes.flatMap { PollingRate(rawValue: UInt16(truncatingIfNeeded: $0.value)) } ?? previous?.pollingRate,
            brightnessPercent: brightnessRes.map { min(100, max(0, Int($0.value / 10))) } ?? previous?.brightnessPercent,
            dpiX: dpiX,
            dpiY: dpiY,
            activeDpiStage: dpiStage,
            angleSnapping: angleSnap,
            mode: modeRes.flatMap { DeviceMode(rawValue: UInt16(truncatingIfNeeded: $0.value)) } ?? previous?.mode,
            firmwareVersion: fw,
            radioFirmwareVersion: radioFw,
            lastLatencyMs: latency,
            packetErrors: previous?.packetErrors ?? 0,
            lastSeen: Date()
        )
    }

    public func detectUSBHubWarnings(from devices: [PeripheralState]) -> [USBHubWarning] {
        var uniqueReceivers: [String: PeripheralState] = [:]
        for dev in devices where dev.locationID != 0 && dev.kind == .dongle {
            if uniqueReceivers[dev.dongleKey] == nil {
                uniqueReceivers[dev.dongleKey] = dev
            }
        }
        let grouped = Dictionary(grouping: uniqueReceivers.values) { $0.usbHubGroup }
        var warnings: [USBHubWarning] = []
        for (hubGroup, list) in grouped where list.count >= 2 {
            warnings.append(
                USBHubWarning(
                    hubGroupHex: String(format: "0x%08X", hubGroup),
                    receivers: list.map(\.name),
                    locationIDs: list.map(\.locationHex)
                )
            )
        }
        return warnings
    }

    private func configureBragiChannelCallbacks(_ channel: BragiDeviceChannel, groupKey: String) {
        channel.onAsyncConnectionChange = { [weak self] key in
            self?.handleAsyncConnectionChange(groupKey: key)
        }
        channel.onAnyNotifyReport = { [weak self] key in
            self?.handleAnyNotifyReport(groupKey: key)
        }
        channel.onVendorButtonMask = { [weak self] key, childId, bitmask in
            self?.handleVendorButtonMask(groupKey: key, childId: childId, bitmask: bitmask)
        }
    }

    /// A connection-status notification is a "device just woke/slept" hint.
    /// Rebooting a full-metadata probe for *all* groups on every one of them
    /// wakes the device again and can emit the next notification, so the
    /// probe is coalesced (one per group per 30 s) and skipped entirely while
    /// the display is asleep or the user is in the suspended/idle state.
    private func handleAsyncConnectionChange(groupKey: String) {
        guard isNotificationProbeAllowed() else { return }
        let now = CFAbsoluteTimeGetCurrent()
        channelsLock.lock()
        let accepted = probeGate.shouldFullProbe(groupKey: groupKey, now: now)
        channelsLock.unlock()
        guard accepted else { return }
        // Trailing schedule: a burst of notifications collapses into exactly
        // one probe, half a second after it settles.
        workQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.isNotificationProbeAllowed() else { return }
            self.probeAllChannels(fullMetadata: true)
        }
    }

    /// Notification reports are not only mouse activity (vendor buttons,
    /// status chatter, …); each one used to schedule a DPI-only probe. Keep
    /// live DPI updates but at most one probe per second per group.
    private func handleAnyNotifyReport(groupKey: String) {
        guard isNotificationProbeAllowed() else { return }
        let now = CFAbsoluteTimeGetCurrent()
        channelsLock.lock()
        let accepted = probeGate.shouldFastProbe(groupKey: groupKey, now: now)
        channelsLock.unlock()
        guard accepted else { return }
        scheduleFastMouseDPIProbe(groupKey: groupKey)
    }

    /// Notifications are pointless to probe while nobody can see the result,
    /// and probing is exactly what keeps a sleeping wireless device awake.
    private func isNotificationProbeAllowed() -> Bool {
        channelsLock.lock()
        let displayAsleep = displayIsAsleep
        channelsLock.unlock()
        guard !displayAsleep else { return false }
        return secondsSinceUserInput() <= dpiSyncCadence.suspendAfter
    }

    private func handleVendorButtonMask(groupKey: String, childId: UInt8, bitmask: UInt32) {
        let maskKey = "\(groupKey):\(childId)"
        channelsLock.lock()
        let previousMask = lastVendorButtonMasks[maskKey]
        lastVendorButtonMasks[maskKey] = bitmask
        let devicesSnapshot = currentDevices
        let channelDesc = channels[groupKey]?.primaryDescriptor
        channelsLock.unlock()

        // The first report after (re)connect only establishes a baseline:
        // devices commonly report a nonzero idle mask, which previously
        // fired every set bit as a "pressed" event (spurious Back actions
        // on every app restart).
        guard let previousMask else { return }
        let changedBits = bitmask ^ previousMask
        guard changedBits != 0 else { return }

        let targetDevice = devicesSnapshot.first(where: { $0.dongleKey == groupKey && $0.childId == childId && $0.kind != .dongle })
            ?? devicesSnapshot.first(where: { $0.dongleKey == groupKey && $0.kind == .mouse })
            ?? devicesSnapshot.first(where: { $0.dongleKey == groupKey })

        let pidHex = targetDevice.map { String(format: "%04X", $0.pid) }
            ?? channelDesc.map { String(format: "%04X", $0.productID) }
            ?? "1B1C"
        let deviceName = targetDevice?.name ?? channelDesc?.productName ?? trLog("log.bragiDevice")

        for bit in 0..<32 where ((changedBits >> bit) & 1) == 1 {
            let isPressed = ((bitmask >> bit) & 1) == 1
            let buttonKey = "BRAGI:\(pidHex):\(bit)"
            let label = trLog("log.hwButton", deviceName, bit + 1)
            let event = VendorButtonEvent(
                buttonKey: buttonKey,
                displayName: label,
                deviceName: deviceName,
                bitIndex: bit,
                isPressed: isPressed,
                groupKey: groupKey
            )
            onVendorButtonEvent?(event)
        }
    }

    private func logEvent(deviceName: String, kind: ConnectionEvent.Kind, detail: String) {
        onEventLogged?(ConnectionEvent(deviceName: deviceName, kind: kind, detail: detail))
    }
}
