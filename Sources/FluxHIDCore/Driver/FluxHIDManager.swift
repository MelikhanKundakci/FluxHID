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

    public init(buttonKey: String, displayName: String, deviceName: String, bitIndex: Int, isPressed: Bool) {
        self.buttonKey = buttonKey
        self.displayName = displayName
        self.deviceName = deviceName
        self.bitIndex = bitIndex
        self.isPressed = isPressed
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

/// Native IOKit HID manager for discovering and controlling Bragi, Legacy NXP, and Standard HID peripherals.
public final class FluxHIDManager: @unchecked Sendable {
    public var onDevicesChanged: (([PeripheralState]) -> Void)?
    public var onEventLogged: ((ConnectionEvent) -> Void)?
    public var onHubWarningsChanged: (([USBHubWarning]) -> Void)?
    public var onVendorButtonEvent: ((VendorButtonEvent) -> Void)?

    private var hidThread: Thread?
    private var runLoop: CFRunLoop?
    private var hidManager: IOHIDManager?

    private let channelsLock = NSLock()
    private var channels: [String: any HIDChannelProtocol] = [:]
    private var passiveDescriptors: [String: HIDDeviceDescriptor] = [:]
    private var deviceToGroupKey: [UnsafeMutableRawPointer: (key: String, isBragi: Bool)] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var dpiSyncTimer: DispatchSourceTimer?
    private var fastDPIProbeWorkItem: DispatchWorkItem?
    private var rgbTimer: DispatchSourceTimer?
    private let workQueue = DispatchQueue(label: "dev.fluxhid.hid.work", qos: .utility)

    private var currentPollInterval: Int = 30
    private var currentDevices: [PeripheralState] = []
    private var readOnlyPollingDeviceIDs: Set<String> = []
    private var lastVendorButtonMasks: [String: UInt32] = [:]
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

    private func trLog(_ key: String, _ args: CVarArg...) -> String {
        L10n.tr(key, lang: _logLanguageBox.value, args)
    }
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    public init() {}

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

        startPollingTimer(intervalSeconds: currentPollInterval)
        startMouseDPISyncTimer()
        registerPowerObservers()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false

        pollTimer?.cancel()
        pollTimer = nil
        dpiSyncTimer?.cancel()
        dpiSyncTimer = nil
        fastDPIProbeWorkItem?.cancel()
        fastDPIProbeWorkItem = nil
        rgbTimer?.cancel()
        rgbTimer = nil

        let center = NSWorkspace.shared.notificationCenter
        if let obs = sleepObserver { center.removeObserver(obs) }
        if let obs = wakeObserver { center.removeObserver(obs) }
        sleepObserver = nil
        wakeObserver = nil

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
        passiveDescriptors.removeAll()
        deviceToGroupKey.removeAll()
        channelsLock.unlock()

        hidManager = nil
        runLoop = nil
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
    }

    // MARK: - Hardware Commands

    public func setDPI(device: PeripheralState, dpiX: Int, dpiY: Int? = nil) {
        guard device.protocolKind == .bragi else { return }
        let clampedX = UInt16(min(18000, max(200, dpiX)))
        let clampedY = UInt16(min(18000, max(200, dpiY ?? dpiX)))
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.dpiX, value: clampedX, framing: framing)
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.dpiY, value: clampedY, framing: framing)
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setDPIStage(device: PeripheralState, stageIndex: Int, stage: DPIStageConfig) {
        guard device.protocolKind == .bragi else { return }
        let clampedStage = UInt16(min(5, max(0, stageIndex)))
        let x = UInt16(min(18000, max(200, stage.dpiX)))
        let y = UInt16(min(18000, max(200, stage.linkXY ? stage.dpiX : stage.dpiY)))
        let rgb = BragiProtocol.parseHexColor(stage.colorHex)

        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.dpiIndex, value: clampedStage, framing: framing)
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.dpiX, value: x, framing: framing)
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.dpiY, value: y, framing: framing)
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

    public func setPollingRate(device: PeripheralState, rate: PollingRate) {
        guard device.protocolKind == .bragi else { return }
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            let ok = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.pollRate, value: rate.rawValue, framing: framing)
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
        guard device.protocolKind == .bragi else { return }
        let clamped = UInt16(min(120, max(0, minutes)))
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.sleepMode, value: clamped, framing: framing)
            self.logEvent(deviceName: device.name, kind: .info, detail: clamped == 0 ? self.trLog("log.sleepTimerOff") : self.trLog("log.sleepTimerMin", Int(clamped)))
        }
    }

    public func setAngleSnapping(device: PeripheralState, enabled: Bool) {
        guard device.protocolKind == .bragi else { return }
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.angleSnap, value: enabled ? 1 : 0, framing: framing)
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setBrightness(device: PeripheralState, percent: Int) {
        guard device.protocolKind == .bragi else { return }
        let clamped = min(100, max(0, percent))
        let bragiValue = UInt16(clamped * 10)
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            let ok = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.brightness, value: bragiValue, framing: framing)
            if !ok {
                let coarse = UInt16(min(3, max(0, (clamped + 16) / 33)))
                _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.brightnessCoarse, value: coarse, framing: framing)
            }
            self.probeAllChannels(fullMetadata: false)
        }
    }

    public func setDeviceMode(device: PeripheralState, mode: DeviceMode) {
        guard device.protocolKind == .bragi else { return }
        workQueue.async { [weak self] in
            guard let self, let channel = self.channel(for: device.dongleKey) else { return }
            let framing = channel.detectedFraming ?? .standard
            _ = self.setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.mode, value: mode.rawValue, framing: framing)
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
                    _ = self.setProperty(channel: channel, childId: dev.childId, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
                    _ = self.setProperty(channel: channel, childId: dev.childId, property: BragiProtocol.Property.brightness, value: UInt16(config.brightnessPercent * 10), framing: framing)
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

    /// Sends K65 PLUS Wireless (`0x6D60`) lighting over handle `0x01` while keeping the keyboard in Hardware Mode.
    @discardableResult
    public func applyK65PlusWirelessLighting(config: RGBConfig, to device: PeripheralState) -> [String] {
        guard let channel = channel(for: device.dongleKey) else { return [trLog("log.noChannel")] }
        let framing = channel.detectedFraming ?? .standard
        let pktSize = channel.commandPacketSize
        let child = device.childId
        var trace: [String] = []

        // 1. Always keep Hardware Mode active on K65 PLUS Wireless
        let modeOK = setProperty(channel: channel, childId: child, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
        trace.append("setHardwareMode=\(modeOK)")

        // 2. Close handle 0x01 cleanly in case a previous transfer left it open
        let closePkt = BragiProtocol.buildCloseHandle(childId: child, handle: BragiProtocol.Handle.generic, framing: framing, packetSize: pktSize)
        _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)

        // 3. Open handle 0x01 with resource 0x6D60
        let openPkt = BragiProtocol.buildOpenHandle(
            childId: child,
            handle: BragiProtocol.Handle.generic,
            resource: BragiProtocol.Resource.k65PlusLighting,
            framing: framing,
            packetSize: pktSize
        )
        let openRes = channel.exchange(packet: openPkt, expectedCommand: BragiProtocol.Command.openHandle, offset: framing.offset, timeout: 0.4)
        if case .success((let resp, _)) = openRes {
            trace.append(String(format: "open(0x6D60)=[cmd:0x%02X,st:0x%02X]", resp[1], resp[2]))
        } else {
            trace.append("open(0x6D60)=err")
        }
        Thread.sleep(forTimeInterval: 0.05)

        // 4. Probe handle 0x01
        let probePkt = BragiProtocol.buildProbeHandle(childId: child, handle: BragiProtocol.Handle.generic, framing: framing, packetSize: pktSize)
        let probeRes = channel.exchange(packet: probePkt, expectedCommand: BragiProtocol.Command.probeHandle, offset: framing.offset, timeout: 0.4)
        if case .success((let resp, _)) = probeRes {
            trace.append(String(format: "probe=[cmd:0x%02X,st:0x%02X]", resp[1], resp[2]))
        }

        // 5. Write chunked color/effect packets with ACK per packet
        let chunks = BragiProtocol.buildK65PlusWirelessLightingPackets(
            childId: child,
            config: config,
            batteryPercent: device.batteryPercent,
            framing: framing,
            packetSize: pktSize
        )
        for (i, pkt) in chunks.enumerated() {
            let res = channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.4)
            if case .success((let resp, _)) = res {
                trace.append(String(format: "chunk%d=[cmd:0x%02X,st:0x%02X]", i, resp[1], resp[2]))
            } else {
                trace.append("chunk\(i)=err")
            }
        }

        // 6. Close handle 0x01 and apply brightness + Hardware Mode
        _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)
        _ = setProperty(channel: channel, childId: child, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
        let bright = config.effect == .off ? 0 : UInt16(min(1000, max(0, config.brightnessPercent * 10)))
        let brightOK = setProperty(channel: channel, childId: child, property: BragiProtocol.Property.brightness, value: bright, framing: framing)
        trace.append("brightness(\(bright))=\(brightOK)")
        return trace
    }

    private func ensureSoftwareLightingOpen(for device: PeripheralState) {
        guard let channel = channel(for: device.dongleKey) else { return }
        let framing = channel.detectedFraming ?? .standard
        let pktSize = channel.commandPacketSize

        _ = setProperty(channel: channel, childId: device.childId, property: BragiProtocol.Property.mode, value: DeviceMode.software.rawValue, framing: framing)

        if channel.lightingLayout(forChild: device.childId) == nil {
            let openPlanar = BragiProtocol.buildOpenHandle(
                childId: device.childId,
                handle: BragiProtocol.Handle.lighting,
                resource: BragiProtocol.Resource.lighting,
                framing: framing,
                packetSize: pktSize
            )
            var planarOK = false
            if case .success((let resp, _)) = channel.exchange(packet: openPlanar, expectedCommand: nil, offset: 0, timeout: 0.35) {
                switch BragiProtocol.parsePropertyResponse(resp, expectedCommand: BragiProtocol.Command.openHandle, framing: framing) {
                case .success:
                    planarOK = true
                case .failure(.deviceError(0x03)):
                    let closePkt = BragiProtocol.buildCloseHandle(childId: device.childId, handle: BragiProtocol.Handle.lighting, framing: framing, packetSize: pktSize)
                    _ = channel.exchange(packet: closePkt, expectedCommand: nil, offset: 0, timeout: 0.25)
                    if case .success((let retryResp, _)) = channel.exchange(packet: openPlanar, expectedCommand: nil, offset: 0, timeout: 0.35),
                       case .success = BragiProtocol.parsePropertyResponse(retryResp, expectedCommand: BragiProtocol.Command.openHandle, framing: framing) {
                        planarOK = true
                    }
                default:
                    break
                }
            }

            if planarOK {
                channel.setLightingLayout(.planarRGB, forChild: device.childId)
            } else {
                let openAlt = BragiProtocol.buildOpenHandle(
                    childId: device.childId,
                    handle: BragiProtocol.Handle.lighting,
                    resource: BragiProtocol.Resource.altLighting,
                    framing: framing,
                    packetSize: pktSize
                )
                _ = channel.exchange(packet: openAlt, expectedCommand: nil, offset: 0, timeout: 0.35)
                channel.setLightingLayout(.altInterleavedRGB, forChild: device.childId)
            }

            // Probe actual handle size so zone count matches real hardware
            let probePkt = BragiProtocol.buildProbeHandle(childId: device.childId, handle: BragiProtocol.Handle.lighting, framing: framing, packetSize: pktSize)
            if case .success((let probeResp, _)) = channel.exchange(packet: probePkt, expectedCommand: nil, offset: 0, timeout: 0.35),
               case .success(let byteLen) = BragiProtocol.parseProbeHandleSize(probeResp, framing: framing),
               byteLen >= 3 {
                let inferredZones = Int(byteLen) / 3
                if inferredZones > 0 && inferredZones <= 300 {
                    channel.setProbedZoneCount(inferredZones, forChild: device.childId)
                }
            }
        }
    }

    private func renderAndSendRGBFrame(config: RGBConfig, targets: [PeripheralState]) {
        for dev in targets {
            guard let channel = channel(for: dev.dongleKey) else { continue }
            let framing = channel.detectedFraming ?? .standard
            let layout = channel.lightingLayout(forChild: dev.childId) ?? .planarRGB
            let zones = channel.probedZoneCount(forChild: dev.childId) ?? dev.capabilities.ledZoneCount
            let colors = RGBEffectEngine.generateFrame(
                config: config,
                zoneCount: zones,
                phase: rgbPhase,
                batteryPercent: dev.batteryPercent
            )
            let packets = BragiProtocol.buildLightingPackets(
                childId: dev.childId,
                handle: BragiProtocol.Handle.lighting,
                colors: colors,
                layout: layout,
                framing: framing,
                packetSize: channel.commandPacketSize
            )
            if packets.count == 1 {
                _ = channel.sendFireAndForget(packet: packets[0])
            } else {
                for pkt in packets {
                    _ = channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.15)
                }
            }
        }
    }

    /// Restores all attached Bragi devices to Hardware Mode cleanly before app exit or macOS sleep.
    public func restoreHardwareModeAllSync() {
        rgbTimer?.cancel()
        rgbTimer = nil

        channelsLock.lock()
        let snapshot = currentDevices
        channelsLock.unlock()

        for device in snapshot where device.kind != .dongle && device.protocolKind == .bragi {
            guard let channel = channel(for: device.dongleKey) else { continue }
            let framing = channel.detectedFraming ?? .standard
            let pkt = BragiProtocol.buildSetProperty(
                childId: device.childId,
                property: BragiProtocol.Property.mode,
                value: DeviceMode.hardware.rawValue,
                framing: framing,
                packetSize: channel.commandPacketSize
            )
            _ = channel.sendFireAndForget(packet: pkt)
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
            self.workQueue.asyncAfter(deadline: .now() + 1.5) {
                self.probeAllChannels(fullMetadata: true)
                if self.activeRGBConfig.effect != .hardware {
                    self.applyRGBConfig(self.activeRGBConfig)
                }
            }
        }
    }

    private func runHIDLoop(ready: DispatchSemaphore) {
        guard let rl = CFRunLoopGetCurrent() else {
            ready.signal()
            return
        }
        runLoop = rl

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = mgr

        let vendorDictionaries = DriverRegistry.shared.allSupportedVendorIDs.map { vid in
            [kIOHIDVendorIDKey: Int(vid)] as CFDictionary
        }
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
            self?.probeAllChannels(fullMetadata: false)
        }
        timer.resume()
        pollTimer = timer
    }

    private func startMouseDPISyncTimer() {
        dpiSyncTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.probeMouseDPIOnly(targetGroupKey: nil)
        }
        timer.resume()
        dpiSyncTimer = timer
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
            let newX = getProperty(channel: channel, childId: dev.childId, property: BragiProtocol.Property.dpiX, framing: framing).map { Int($0.value) }
            let newY = getProperty(channel: channel, childId: dev.childId, property: BragiProtocol.Property.dpiY, framing: framing).map { Int($0.value) }
            let newStage = getProperty(channel: channel, childId: dev.childId, property: BragiProtocol.Property.dpiIndex, framing: framing).map { Int($0.value) }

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

        guard desc.primaryUsagePage == bragiUsagePage else {
            let isPassiveRelevant = legacyNXPUsagePages.contains(desc.primaryUsagePage)
                || (desc.primaryUsagePage == 0x01 && (desc.primaryUsage == 2 || desc.primaryUsage == 6))
            if isPassiveRelevant {
                channelsLock.lock()
                if passiveDescriptors[groupKey] == nil || legacyNXPUsagePages.contains(desc.primaryUsagePage) {
                    passiveDescriptors[groupKey] = desc
                }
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
            return
        }

        channelsLock.lock()
        let channel = channels[groupKey] ?? BragiDeviceChannel(groupKey: groupKey)
        channel.onAsyncConnectionChange = { [weak self] _ in
            self?.workQueue.async {
                self?.probeAllChannels(fullMetadata: true)
            }
        }
        channel.onAnyNotifyReport = { [weak self] key in
            self?.scheduleFastMouseDPIProbe(groupKey: key)
        }
        channel.onVendorButtonMask = { [weak self] key, childId, bitmask in
            self?.handleVendorButtonMask(groupKey: key, childId: childId, bitmask: bitmask)
        }
        channel.attachEndpoint(endpoint)
        channels[groupKey] = channel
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

        channelsLock.lock()
        let entry = deviceToGroupKey.removeValue(forKey: ptr)
        var removedName: String?
        if let entry {
            if entry.isBragi, let channel = channels[entry.key] {
                removedName = channel.primaryDescriptor?.productName
                if channel.detachDevice(device) {
                    channels.removeValue(forKey: entry.key)
                }
            } else if !entry.isBragi {
                let stillHasOtherPassive = deviceToGroupKey.values.contains { $0.key == entry.key && !$0.isBragi }
                if !stillHasOtherPassive {
                    removedName = passiveDescriptors.removeValue(forKey: entry.key)?.productName
                }
            }
        }
        channelsLock.unlock()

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
            let known = DriverRegistry.shared.describeDevice(vendorID: desc.vendorID, productID: desc.productID, fallbackName: desc.productName)
            let framing = ensureFraming(for: channel)

            let bitfieldRes = getProperty(channel: channel, childId: 0, property: BragiProtocol.Property.subdeviceBitfield, framing: framing)
                ?? getProperty(channel: channel, childId: 0, property: BragiProtocol.Property.subdeviceBitfield, framing: framing)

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
                    firmwareVersion: fullMetadata ? readFirmware(channel: channel, childId: 0, framing: framing) : donglePrev?.firmwareVersion,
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

        for (groupKey, desc) in passiveList where !activeGroupKeys.contains(groupKey) {
            let known = DriverRegistry.shared.describeDevice(vendorID: desc.vendorID, productID: desc.productID, fallbackName: desc.productName)
            var inferredKind = known.kind
            if inferredKind == .unknown {
                if desc.primaryUsage == 2 { inferredKind = .mouse }
                else if desc.primaryUsage == 6 { inferredKind = .keyboard }
            }
            let proto: HIDProtocolKind = legacyNXPUsagePages.contains(desc.primaryUsagePage) ? .legacyNXP : .standardHID
            discovered.append(
                PeripheralState(
                    id: "\(groupKey):0",
                    dongleKey: groupKey,
                    name: known.name,
                    vid: desc.vendorID,
                    pid: desc.productID,
                    kind: inferredKind,
                    protocolKind: proto,
                    capabilities: DeviceCapabilities(ledZoneCount: 0),
                    childId: 0,
                    locationID: desc.locationID,
                    serialNumber: desc.serialNumber,
                    isConnected: true,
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

        let warnings = detectUSBHubWarnings(from: discovered)

        channelsLock.lock()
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
        let vidRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.vid, framing: framing)
        let pidRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.pid, framing: framing)

        let vid = UInt16(truncatingIfNeeded: vidRes?.value ?? UInt32(dongleDesc.vendorID))
        let pid = UInt16(truncatingIfNeeded: pidRes?.value ?? UInt32(dongleDesc.productID))

        if childId > 0 && (vid == 0xFFFF || pid == 0xFFFF || (vidRes == nil && pidRes == nil)) {
            return nil
        }

        var known = DriverRegistry.shared.describeDevice(vendorID: vid, productID: pid, fallbackName: childId == 0 ? dongleDesc.productName : nil)
        let batLevelRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.batteryLevel, framing: framing)
        let batStatusRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.batteryStatus, framing: framing)
        let pollRateRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.pollRate, framing: framing)
        let brightnessRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.brightness, framing: framing)
        var modeRes = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.mode, framing: framing)

        // K65 PLUS Wireless disables its LEDs if left in Software Mode; auto-restore Hardware Mode on connect.
        let isK65Plus = KnownHIDDevice.isK65PlusWireless(pid: pid)
        if isK65Plus && modeRes?.value == UInt32(DeviceMode.software.rawValue) {
            _ = setProperty(channel: channel, childId: childId, property: BragiProtocol.Property.mode, value: DeviceMode.hardware.rawValue, framing: framing)
            modeRes = (UInt32(DeviceMode.hardware.rawValue), modeRes?.latencyMs ?? 0)
        }

        var dpiX = previous?.dpiX
        var dpiY = previous?.dpiY
        var dpiStage = previous?.activeDpiStage
        var angleSnap = previous?.angleSnapping

        if known.supportsDPI || known.kind == .mouse || known.kind == .unknown {
            if let x = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.dpiX, framing: framing) {
                dpiX = Int(x.value)
                if known.kind == .unknown {
                    known = KnownHIDDevice(vid: vid, pid: pid, name: known.name, kind: .mouse, supportsDPI: true, supportsLighting: true, ledZoneCount: 6)
                }
            }
            if let y = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.dpiY, framing: framing) {
                dpiY = Int(y.value)
            }
            if let idx = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.dpiIndex, framing: framing) {
                dpiStage = Int(idx.value)
            }
            if let snap = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.angleSnap, framing: framing) {
                angleSnap = snap.value != 0
            }
        }

        let fw = fullMetadata ? readFirmware(channel: channel, childId: childId, framing: framing) : previous?.firmwareVersion
        let radioFw = fullMetadata ? readRadioFirmware(channel: channel, childId: childId, framing: framing) : previous?.radioFirmwareVersion
        let latency = batLevelRes?.latencyMs ?? pidRes?.latencyMs ?? previous?.lastLatencyMs

        let deviceID = "\(dongleDesc.groupKey):\(childId)"
        channelsLock.lock()
        let isReadOnlyPoll = readOnlyPollingDeviceIDs.contains(deviceID) || (isK65Plus && childId > 0)
        channelsLock.unlock()

        let supportsDPI = (dpiX != nil) || known.supportsDPI
        let capabilities = DeviceCapabilities(
            supportsBattery: batLevelRes != nil || previous?.capabilities.supportsBattery == true,
            supportsDPI: supportsDPI,
            supportsPollingRate: pollRateRes != nil || previous?.capabilities.supportsPollingRate == true,
            pollingRateReadOnly: isReadOnlyPoll,
            supportsAngleSnapping: angleSnap != nil || previous?.capabilities.supportsAngleSnapping == true,
            supportsBrightness: brightnessRes != nil || known.supportsLighting,
            supportsRGB: known.supportsLighting,
            supportsSubdevices: false,
            supportsSleepTimer: isK65Plus || known.kind == .mouse,
            ledZoneCount: channel.probedZoneCount(forChild: childId) ?? known.ledZoneCount
        )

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
            batteryPercent: batLevelRes.map { BragiProtocol.parseBatteryPercent($0.value) } ?? previous?.batteryPercent,
            batteryStatus: batStatusRes.map { BatteryStatus(bragiRaw: $0.value) } ?? previous?.batteryStatus ?? .unknown,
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

    private func ensureFraming(for channel: any HIDChannelProtocol) -> BragiFraming {
        if let existing = channel.detectedFraming {
            return existing
        }
        let pktSize = channel.commandPacketSize
        for candidate in [BragiFraming.standard, BragiFraming.prefixedZero] {
            let pkt = BragiProtocol.buildGetProperty(childId: 0, property: BragiProtocol.Property.vid, framing: candidate, packetSize: pktSize)
            if case .success((let report, _)) = channel.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: candidate.offset, timeout: 0.7),
               case .success(let vidVal) = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get, framing: candidate),
               vidVal == UInt32(corsairVendorID) {
                channel.detectedFraming = candidate
                return candidate
            }
        }
        channel.detectedFraming = .standard
        return .standard
    }

    private func getProperty(
        channel: any HIDChannelProtocol,
        childId: UInt8,
        property: UInt8,
        framing: BragiFraming
    ) -> (value: UInt32, latencyMs: Double)? {
        let pkt = BragiProtocol.buildGetProperty(
            childId: childId,
            property: property,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        switch channel.exchange(packet: pkt, expectedCommand: BragiProtocol.Command.get, offset: framing.offset, timeout: 0.45) {
        case .success((let report, let latency)):
            switch BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.get, framing: framing) {
            case .success(let val):
                return (val, latency)
            case .failure:
                return nil
            }
        case .failure:
            return nil
        }
    }

    @discardableResult
    private func setProperty(
        channel: any HIDChannelProtocol,
        childId: UInt8,
        property: UInt8,
        value: UInt16,
        framing: BragiFraming
    ) -> Bool {
        let pkt = BragiProtocol.buildSetProperty(
            childId: childId,
            property: property,
            value: value,
            framing: framing,
            packetSize: channel.commandPacketSize
        )
        switch channel.exchange(packet: pkt, expectedCommand: nil, offset: 0, timeout: 0.4) {
        case .success((let report, _)):
            if case .success = BragiProtocol.parsePropertyResponse(report, expectedCommand: BragiProtocol.Command.set, framing: framing) {
                return true
            }
            return false
        case .failure:
            return false
        }
    }

    private func readFirmware(channel: any HIDChannelProtocol, childId: UInt8, framing: BragiFraming) -> String? {
        guard let res = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.appVersion, framing: framing) else {
            return nil
        }
        return BragiProtocol.formatFirmwareVersion(res.value)
    }

    private func readRadioFirmware(channel: any HIDChannelProtocol, childId: UInt8, framing: BragiFraming) -> String? {
        guard let res = getProperty(channel: channel, childId: childId, property: BragiProtocol.Property.radioAppVersion, framing: framing) else {
            return nil
        }
        return BragiProtocol.formatFirmwareVersion(res.value)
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

    private func handleVendorButtonMask(groupKey: String, childId: UInt8, bitmask: UInt32) {
        let maskKey = "\(groupKey):\(childId)"
        channelsLock.lock()
        let previousMask = lastVendorButtonMasks[maskKey] ?? 0
        lastVendorButtonMasks[maskKey] = bitmask
        let devicesSnapshot = currentDevices
        let channelDesc = channels[groupKey]?.primaryDescriptor
        channelsLock.unlock()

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
                isPressed: isPressed
            )
            onVendorButtonEvent?(event)
        }
    }

    private func logEvent(deviceName: String, kind: ConnectionEvent.Kind, detail: String) {
        onEventLogged?(ConnectionEvent(deviceName: deviceName, kind: kind, detail: detail))
    }
}
