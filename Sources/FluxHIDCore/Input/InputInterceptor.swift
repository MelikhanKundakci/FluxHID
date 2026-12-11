import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import os.lock

/// Clean-room builder for macOS native navigation swipe `CGEvent` sequences.
///
/// NOTE (Phase 4b decision): production navigation goes through
/// `SmartNavigationDispatcher` (tagged ⌘←/⌘→ or layout ⌘Ö/⌘Ä shortcuts);
/// this swipe builder is retained as test-only surface (constants +
/// `NSEvent` field checks in `DriverAndDiagnosticsTests`). Do not wire it
/// into `performMouseButtonAction` without revisiting the v1.0.1/v1.0.2
/// navigation fixes.
public enum NavigationSwipeEventBuilder {
    public enum Direction: Int64, Sendable {
        /// Horizontal swipe to the left (triggers Backward navigation in macOS apps).
        case back = 4
        /// Horizontal swipe to the right (triggers Forward navigation in macOS apps).
        case forward = 8
    }

    public enum Phase: Int64, Sendable {
        case none = 0
        case began = 1
        case ended = 4
    }

    public static let fieldSEventType = CGEventField(rawValue: 55)!
    public static let fieldGestureHIDType = CGEventField(rawValue: 110)!
    public static let fieldGestureSwipeValue = CGEventField(rawValue: 115)!
    public static let fieldGesturePhase = CGEventField(rawValue: 132)!

    public static let cgsGestureEventType: Int64 = 29
    public static let ioHIDNavigationSwipeType: Int64 = 16

    public static func makeSwipeEvent(direction: Direction, phase: Phase) -> CGEvent? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(source: source) else {
            return nil
        }
        event.setIntegerValueField(fieldSEventType, value: cgsGestureEventType)
        event.setIntegerValueField(fieldGestureHIDType, value: ioHIDNavigationSwipeType)
        event.setIntegerValueField(fieldGestureSwipeValue, value: direction.rawValue)
        event.setIntegerValueField(fieldGesturePhase, value: phase.rawValue)
        return event
    }
}

/// Layout-independent Back/Forward navigation dispatcher using tagged synthetic keyboard shortcuts.
public enum SmartNavigationDispatcher {
    private static let chromiumOrFirefoxBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.brave.Browser",
        "company.thebrowser.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi"
    ]

    public static func navigate(direction: NavigationSwipeEventBuilder.Direction) {
        let frontBundleID: String? = runOnMainThread {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }

        if let ownBundleID = Bundle.main.bundleIdentifier, frontBundleID == ownBundleID {
            return
        }

        if let bundleID = frontBundleID, chromiumOrFirefoxBundleIDs.contains(bundleID) {
            let arrowKeyCode: CGKeyCode = (direction == .back) ? 123 : 124
            postShortcut(keyCode: arrowKeyCode, flags: .maskCommand)
            return
        }

        let keyCode = resolveLayoutBackForwardKeyCode(direction: direction)
        postShortcut(keyCode: keyCode, flags: .maskCommand)
    }

    private static func runOnMainThread<T>(_ work: () -> T) -> T {
        if Thread.isMainThread {
            return work()
        }
        return DispatchQueue.main.sync(execute: work)
    }

    /// Resolves the active keyboard layout's virtual keycode for Back/Forward (`⌘Ö`/`⌘Ä` on DE QWERTZ, `⌘[`/`⌘]` on US/EN).
    public static func resolveLayoutBackForwardKeyCode(direction: NavigationSwipeEventBuilder.Direction) -> CGKeyCode {
        runOnMainThread {
            if let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
               let rawData = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) {
                let layoutData = unsafeBitCast(rawData, to: CFData.self)
                if let bytePtr = CFDataGetBytePtr(layoutData) {
                    let kbType = UInt32(LMGetKbdType())
                    return bytePtr.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                        if translateKeyCode(41, layout: layout, kbType: kbType) == "ö",
                           translateKeyCode(39, layout: layout, kbType: kbType) == "ä" {
                            return (direction == .back) ? 41 : 39
                        }

                        let targetChar = (direction == .back) ? "[" : "]"
                        for code: UInt16 in 0...50 {
                            if translateKeyCode(code, layout: layout, kbType: kbType) == targetChar {
                                return CGKeyCode(code)
                            }
                        }
                        return (direction == .back) ? 33 : 30
                    }
                }
            }
            return (direction == .back) ? 33 : 30
        }
    }

    private static func translateKeyCode(
        _ keyCode: UInt16,
        layout: UnsafePointer<UCKeyboardLayout>,
        kbType: UInt32
    ) -> String {
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = UCKeyTranslate(
            layout,
            keyCode,
            UInt16(kUCKeyActionDisplay),
            0,
            kbType,
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            chars.count,
            &length,
            &chars
        )
        guard status == noErr, length > 0 else { return "" }
        return String(utf16CodeUnits: chars, count: length).lowercased()
    }

    private static func postShortcut(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: InputInterceptor.syntheticEventTag)
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Native `CGEventTap` engine providing Anti-Chatter, custom key remapping, mouse scroll/buttons, Sniper DPI, and macros.
public final class InputInterceptor: @unchecked Sendable {
    /// Marker stored in `.eventSourceUserData` so FluxHID never remaps or swaps its own synthetic shortcuts/macros.
    public static let syntheticEventTag: Int64 = 0x464C5558
    public struct StatsSnapshot: Sendable {
        public let isTapActive: Bool
        public let hasAccessibilityPermission: Bool
        public let blockedCount: Int
        public let recentChatterEvents: [ChatterEvent]
        public let keyStats: [KeyChatterStat]
    }

    public var onStatsUpdated: ((StatsSnapshot) -> Void)?
    public var onSniperModeChanged: ((Bool) -> Void)?
    /// Called on the main queue for actions that need app-level profile
    /// state (DPI up/down/cycle across the configured stages).
    public var onDPIStageAction: ((MouseButtonAction) -> Void)?
    /// Called on the main queue for profile cycling bindings.
    public var onProfileCycleAction: ((Bool) -> Void)?
    public var onMouseButtonObserved: ((Int64) -> Void)?

    private static let actionQueue = DispatchQueue(label: "dev.fluxhid.input.actions", qos: .userInteractive)

    /// Startup/reconnect grace window: phantom side-button reports from a
    /// device that is re-enumerating must not navigate the frontmost app.
    private var mouseButtonGuardUntil: CFAbsoluteTime = 0
    /// Phantom reports arrive in bursts (same button, many events within a
    /// second). Allow normal clicking but clamp bursts.
    private struct MouseBurstState {
        var lastDown: CFAbsoluteTime = 0
        var countInWindow: Int = 0
        var blockedUntil: CFAbsoluteTime = 0
    }
    private var mouseBurstStates: [Int64: MouseBurstState] = [:]
    private var burstProtection: MouseBurstProtection = .balanced

    private var lock = os_unfair_lock_s()
    private var profile: DeviceProfile
    private var macrosByID: [UUID: MacroDefinition] = [:]
    private let chatterFilter: KeyChatterFilter
    private var isCapturingMouseButton = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isStarted = false

    public init(profile: DeviceProfile = DeviceProfile(), macros: [MacroDefinition] = []) {
        self.profile = profile
        self.macrosByID = Dictionary(uniqueKeysWithValues: macros.map { ($0.id, $0) })
        self.chatterFilter = KeyChatterFilter(
            isEnabled: profile.antiChatterEnabled,
            defaultThresholdMs: profile.debounceThresholdMs,
            perKeyThresholdMs: profile.perKeyDebounceMs
        )
    }

    deinit {
        stop()
    }

    // MARK: - Permissions

    public static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    public static var currentBundlePath: String {
        Bundle.main.bundleURL.path
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public static func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - Lifecycle & Configuration

    @discardableResult
    public func start() -> Bool {
        os_unfair_lock_lock(&lock)
        if isStarted, eventTap != nil {
            os_unfair_lock_unlock(&lock)
            return true
        }
        os_unfair_lock_unlock(&lock)

        guard Self.hasAccessibilityPermission else {
            notifyStatsChanged()
            return false
        }

        let eventMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)

        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: InputInterceptor.eventTapCallback,
            userInfo: context
        ) else {
            notifyStatsChanged()
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        os_unfair_lock_lock(&lock)
        eventTap = tap
        runLoopSource = source
        isStarted = true
        mouseButtonGuardUntil = CFAbsoluteTimeGetCurrent() + 3.0
        os_unfair_lock_unlock(&lock)

        notifyStatsChanged()
        return true
    }

    public func stop() {
        os_unfair_lock_lock(&lock)
        let tap = eventTap
        let source = runLoopSource
        eventTap = nil
        runLoopSource = nil
        isStarted = false
        os_unfair_lock_unlock(&lock)

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        notifyStatsChanged()
    }

    public var isMouseButtonGuardActive: Bool {
        os_unfair_lock_lock(&lock)
        let active = CFAbsoluteTimeGetCurrent() < mouseButtonGuardUntil
        os_unfair_lock_unlock(&lock)
        return active
    }

    /// Extends the startup/reconnect guard (e.g. when a device is re-added).
    public func setBurstProtection(_ protection: MouseBurstProtection) {
        os_unfair_lock_lock(&lock)
        burstProtection = protection
        os_unfair_lock_unlock(&lock)
    }

    public func suppressMouseButtons(for seconds: TimeInterval) {
        os_unfair_lock_lock(&lock)
        mouseButtonGuardUntil = max(mouseButtonGuardUntil, CFAbsoluteTimeGetCurrent() + seconds)
        os_unfair_lock_unlock(&lock)
    }

    public func setMouseButtonCaptureMode(_ enabled: Bool) {
        os_unfair_lock_lock(&lock)
        isCapturingMouseButton = enabled
        os_unfair_lock_unlock(&lock)
    }

    public static func triggerAction(_ action: MouseButtonAction) {
        actionQueue.async {
            performMouseButtonAction(action)
        }
    }

    public func pushSnapshot(_ newProfile: DeviceProfile, macros: [MacroDefinition]) {
        os_unfair_lock_lock(&lock)
        profile = newProfile
        macrosByID = Dictionary(uniqueKeysWithValues: macros.map { ($0.id, $0) })
        chatterFilter.isEnabled = newProfile.antiChatterEnabled
        chatterFilter.defaultThresholdMs = newProfile.debounceThresholdMs
        chatterFilter.perKeyThresholdMs = newProfile.perKeyDebounceMs
        os_unfair_lock_unlock(&lock)
        notifyStatsChanged()
    }

    public func resetChatterStats() {
        os_unfair_lock_lock(&lock)
        chatterFilter.resetStats()
        os_unfair_lock_unlock(&lock)
        notifyStatsChanged()
    }

    public func currentSnapshot() -> StatsSnapshot {
        os_unfair_lock_lock(&lock)
        let snapshot = StatsSnapshot(
            isTapActive: isStarted && eventTap != nil,
            hasAccessibilityPermission: Self.hasAccessibilityPermission,
            blockedCount: chatterFilter.blockedCount,
            recentChatterEvents: chatterFilter.recentEvents,
            keyStats: chatterFilter.keyStats.values.sorted { $0.blockedCount > $1.blockedCount }
        )
        os_unfair_lock_unlock(&lock)
        return snapshot
    }

    // MARK: - Event Callback (SPI for characterization tests, Phase 3/4b)
    //
    // Tests drive the same `handleEvent` entry point the tap callback
    // uses (snapshot → InputDecisionEngine → apply → dispatch), so the
    // pinned behaviour covers the production path end-to-end without a
    // real CGEventTap (which needs Accessibility permission).

    @_spi(Testing)
    public func handleEventForTesting(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        handleEvent(type: type, event: event)
    }

    @_spi(Testing)
    public func handleKeyboardEventForTesting(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        handleEvent(type: type, event: event)
    }

    @_spi(Testing)
    public func handleFlagsChangedForTesting(event: CGEvent) -> Unmanaged<CGEvent>? {
        handleEvent(type: .flagsChanged, event: event)
    }

    @_spi(Testing)
    public func handleScrollEventForTesting(event: CGEvent) -> Unmanaged<CGEvent>? {
        handleEvent(type: .scrollWheel, event: event)
    }

    @_spi(Testing)
    public func handleOtherMouseEventForTesting(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        handleEvent(type: type, event: event)
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let interceptor = Unmanaged<InputInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
        return interceptor.handleEvent(type: type, event: event)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            os_unfair_lock_lock(&lock)
            let tap = eventTap
            os_unfair_lock_unlock(&lock)
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        // Thin adapter (Phase 4b): snapshot under lock, decide synchronously
        // in InputDecisionEngine, apply the decision to the live event,
        // dispatch side effects off-tap. Nothing here may block or hop.
        os_unfair_lock_lock(&lock)
        let snapshot = InputDecisionEngine.Snapshot(
            profile: profile,
            macrosByID: macrosByID,
            isCapturingMouseButton: isCapturingMouseButton,
            activeMouseDeviceKey: MouseButtonPressTracker.shared.recentDeviceKey()
        )
        os_unfair_lock_unlock(&lock)

        let mouseButton = event.getIntegerValueField(.mouseEventButtonNumber)
        if type == .otherMouseDown || type == .otherMouseUp {
            os_unfair_lock_lock(&lock)
            let guarded = CFAbsoluteTimeGetCurrent() < mouseButtonGuardUntil
            os_unfair_lock_unlock(&lock)
            if guarded {
                if NavDebugLog.isEnabled {
                    NavDebugLog.log("guard swallowed button=\(mouseButton)")
                }
                return nil
            }
            if type == .otherMouseDown {
                os_unfair_lock_lock(&lock)
                let protection = burstProtection
                os_unfair_lock_unlock(&lock)
                if protection != .off {
                    let now = CFAbsoluteTimeGetCurrent()
                    var state = mouseBurstStates[mouseButton] ?? MouseBurstState()
                    if now < state.blockedUntil {
                        mouseBurstStates[mouseButton] = state
                        if NavDebugLog.isEnabled {
                            NavDebugLog.log("burst suppressed button=\(mouseButton)")
                        }
                        return nil
                    }
                    if now - state.lastDown < 1.2 {
                        state.countInWindow += 1
                    } else {
                        state.countInWindow = 1
                    }
                    state.lastDown = now
                    if state.countInWindow > protection.maxPressesInWindow {
                        state.blockedUntil = now + protection.lockSeconds
                        state.countInWindow = 0
                        mouseBurstStates[mouseButton] = state
                        if NavDebugLog.isEnabled {
                            NavDebugLog.log("burst blocked button=\(mouseButton) level=\(protection.rawValue)")
                        }
                        return nil
                    }
                    mouseBurstStates[mouseButton] = state
                }
            }
        }
        if NavDebugLog.isEnabled,
           type == .otherMouseDown || type == .otherMouseUp || type == .leftMouseDown || type == .rightMouseDown {
            let device = MouseButtonPressTracker.shared.recentDeviceKey() ?? "nil"
            let clickState = event.getIntegerValueField(.mouseEventClickState)
            NavDebugLog.log("tap event type=\(type.rawValue) button=\(mouseButton) device=\(device) clicks=\(clickState)")
        }
        let (effects, decision) = InputDecisionEngine.decide(type: type, event: event, snapshot: snapshot, chatter: chatterFilter)
        dispatchSideEffects(effects)

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .passAndMutate(let keyCode, let flags):
            if let keyCode {
                event.setIntegerValueField(.keyboardEventKeycode, value: Int64(keyCode))
            }
            if let flags {
                event.flags = flags
            }
            return Unmanaged.passUnretained(event)
        case .passAndMutateScroll(let deltaY, let deltaX):
            if let deltaY {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: deltaY)
            }
            if let deltaX {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: deltaX)
            }
            return Unmanaged.passUnretained(event)
        case .swallow:
            return nil
        }
    }

    /// Executes decision side effects off the tap callback. Keyboard
    /// chatter stats flush here (previously recorded inline in evaluate).
    private func dispatchSideEffects(_ effects: [InputDecisionEngine.SideEffect]) {
        for effect in effects {
            switch effect {
            case .chatterBlocked:
                chatterFilter.flushPendingBlocks()
                DispatchQueue.main.async { [weak self] in
                    self?.notifyStatsChanged()
                }
            case .postShortcut(let keyCode):
                Self.actionQueue.async {
                    Self.sendKeyShortcut(keyCode: keyCode, flags: [])
                }
            case .runMacro(let macro):
                MacroRunner.run(macro)
            case .sniperMode(let active):
                DispatchQueue.main.async { [weak self] in
                    self?.onSniperModeChanged?(active)
                }
            case .observeMouseButton(let buttonNumber):
                DispatchQueue.main.async { [weak self] in
                    self?.onMouseButtonObserved?(buttonNumber)
                }
            case .sendShortcut(let shortcut):
                Self.actionQueue.async {
                    Self.sendRecordedShortcut(shortcut)
                }
            case .openTarget(let target):
                Self.actionQueue.async {
                    Self.openTarget(target)
                }
            case .performAction(let action):
                switch action {
                case .dpiUp, .dpiDown, .dpiCycle:
                    DispatchQueue.main.async { [weak self] in
                        self?.onDPIStageAction?(action)
                    }
                case .nextProfile, .previousProfile:
                    DispatchQueue.main.async { [weak self] in
                        self?.onProfileCycleAction?(action == .nextProfile)
                    }
                default:
                    Self.actionQueue.async {
                        Self.performMouseButtonAction(action)
                    }
                }
            }
        }
    }

    private func notifyStatsChanged() {
        let snap = currentSnapshot()
        if Thread.isMainThread {
            onStatsUpdated?(snap)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onStatsUpdated?(snap)
            }
        }
    }

    // MARK: - Synthetic Actions

    private static func performMouseButtonAction(_ action: MouseButtonAction) {
        if NavDebugLog.isEnabled {
            NavDebugLog.log("perform action \(action.rawValue)")
        }
        switch action {
        case .passthrough, .sniperDPI, .dpiUp, .dpiDown, .dpiCycle,
             .nextProfile, .previousProfile, .customShortcut, .openTarget:
            break
        case .nativeSwipeBack:
            performNativeNavigationSwipe(direction: .back)
        case .nativeSwipeForward:
            performNativeNavigationSwipe(direction: .forward)
        case .browserBack:
            // Layout-independent Command + Left Arrow
            sendKeyShortcut(keyCode: 123, flags: .maskCommand)
        case .browserForward:
            // Layout-independent Command + Right Arrow
            sendKeyShortcut(keyCode: 124, flags: .maskCommand)
        case .missionControl:
            sendKeyShortcut(keyCode: 126, flags: .maskControl)
        case .appExpose:
            sendKeyShortcut(keyCode: 125, flags: .maskControl)
        case .spaceLeft:
            sendKeyShortcut(keyCode: 123, flags: .maskControl)
        case .spaceRight:
            sendKeyShortcut(keyCode: 124, flags: .maskControl)
        case .copy:
            sendKeyShortcut(keyCode: 8, flags: .maskCommand)
        case .paste:
            sendKeyShortcut(keyCode: 9, flags: .maskCommand)
        case .playPause:
            postMediaKey(16)
        case .mute:
            postMediaKey(7)
        case .showDesktop:
            sendKeyShortcut(keyCode: 103, flags: .maskSecondaryFn)
        case .launchpad:
            let url = URL(fileURLWithPath: "/System/Applications/Launchpad.app")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .spotlight:
            sendKeyShortcut(keyCode: 49, flags: .maskCommand)
        case .screenshotArea:
            sendKeyShortcut(keyCode: 21, flags: [.maskCommand, .maskShift])
        case .screenshotFull:
            sendKeyShortcut(keyCode: 20, flags: [.maskCommand, .maskShift])
        case .screenshotOptions:
            sendKeyShortcut(keyCode: 23, flags: [.maskCommand, .maskShift])
        case .lockScreen:
            sendKeyShortcut(keyCode: 12, flags: [.maskControl, .maskCommand])
        case .volumeUp:
            postMediaKey(0)
        case .volumeDown:
            postMediaKey(1)
        case .nextTrack:
            postMediaKey(17)
        case .previousTrack:
            postMediaKey(18)
        case .brightnessUp:
            postMediaKey(2)
        case .brightnessDown:
            postMediaKey(3)
        case .closeWindow:
            sendKeyShortcut(keyCode: 13, flags: .maskCommand)
        case .quitApp:
            sendKeyShortcut(keyCode: 12, flags: .maskCommand)
        case .fullscreen:
            sendKeyShortcut(keyCode: 3, flags: [.maskControl, .maskCommand])
        case .switchWindow:
            sendKeyShortcut(keyCode: 50, flags: .maskCommand)
        case .newTab:
            sendKeyShortcut(keyCode: 17, flags: .maskCommand)
        case .reopenTab:
            sendKeyShortcut(keyCode: 17, flags: [.maskCommand, .maskShift])
        case .cut:
            sendKeyShortcut(keyCode: 7, flags: .maskCommand)
        case .selectAll:
            sendKeyShortcut(keyCode: 0, flags: .maskCommand)
        case .undo:
            sendKeyShortcut(keyCode: 6, flags: .maskCommand)
        case .redo:
            sendKeyShortcut(keyCode: 6, flags: [.maskCommand, .maskShift])
        }
    }

    private static func performNativeNavigationSwipe(direction: NavigationSwipeEventBuilder.Direction) {
        SmartNavigationDispatcher.navigate(direction: direction)
    }

    /// Executes a full binding (used by vendor buttons that bypass the tap).
    public static func triggerBinding(_ binding: MouseButtonBinding) {
        actionQueue.async {
            switch binding.action {
            case .customShortcut:
                if let shortcut = binding.shortcut { sendRecordedShortcut(shortcut) }
            case .openTarget:
                if let target = binding.openTarget, !target.isEmpty { openTarget(target) }
            default:
                performMouseButtonAction(binding.action)
            }
        }
    }

    private static func sendRecordedShortcut(_ shortcut: KeyShortcut) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: false) else {
            return
        }
        let flags = CGEventFlags(rawValue: shortcut.modifiers)
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func openTarget(_ target: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), url.scheme != nil {
            NSWorkspace.shared.open(url)
            return
        }
        let path = (trimmed as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        let appPath = "/Applications/\(trimmed).app"
        if FileManager.default.fileExists(atPath: appPath) {
            NSWorkspace.shared.open(URL(fileURLWithPath: appPath))
        }
    }

    private static func sendKeyShortcut(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
        // Arrow-key based system shortcuts (Mission Control, App Exposé,
        // Spaces) are registered with the Fn flag; without it the synthetic
        // event matches nothing or the wrong command.
        var effectiveFlags = flags
        if [123, 124, 125, 126].contains(Int(keyCode)) {
            effectiveFlags.insert(.maskSecondaryFn)
        }
        down.flags = effectiveFlags
        up.flags = effectiveFlags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func postMediaKey(_ key: Int32) {
        func send(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0x0A00 : 0x0B00)
            let data1 = Int((key << 16) | ((down ? 0x0A : 0x0B) << 8))
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        send(down: true)
        send(down: false)
    }
}
