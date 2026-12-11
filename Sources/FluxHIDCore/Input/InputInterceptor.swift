import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import os.lock

/// Clean-room builder for macOS native navigation swipe `CGEvent` sequences.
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

/// Layout-independent Back/Forward navigation dispatcher using Accessibility menu actions with keyboard fallback.
public enum SmartNavigationDispatcher {
    private static let priorityMenuTitles: Set<String> = [
        "history", "verlauf", "go", "gehe zu", "view", "darstellung", "navigate", "navigieren"
    ]

    private static let backItemTitles: Set<String> = [
        "back", "zurück", "go back", "navigate back", "back in history", "eine seite zurück"
    ]

    private static let forwardItemTitles: Set<String> = [
        "forward", "vorwärts", "go forward", "navigate forward", "forward in history", "eine seite vor"
    ]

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
        let frontInfo: (bundleID: String?, pid: pid_t?) = runOnMainThread {
            let app = NSWorkspace.shared.frontmostApplication
            return (app?.bundleIdentifier, app?.processIdentifier)
        }

        if let ownBundleID = Bundle.main.bundleIdentifier, frontInfo.bundleID == ownBundleID {
            return
        }

        if let pid = frontInfo.pid, triggerAXNavigationMenuItem(pid: pid, direction: direction) {
            return
        }

        if let bundleID = frontInfo.bundleID, chromiumOrFirefoxBundleIDs.contains(bundleID) {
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

    private static func triggerAXNavigationMenuItem(
        pid: pid_t,
        direction: NavigationSwipeEventBuilder.Direction
    ) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarRef else {
            return false
        }
        let menuBar = unsafeBitCast(menuBarRef, to: AXUIElement.self)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topItems = childrenRef as? [AXUIElement] else {
            return false
        }

        let orderedMenus = topItems.sorted { lhs, rhs in
            let lhsTitle = (axStringAttribute(lhs, attribute: kAXTitleAttribute) ?? "").lowercased()
            let rhsTitle = (axStringAttribute(rhs, attribute: kAXTitleAttribute) ?? "").lowercased()
            let lhsPriority = priorityMenuTitles.contains(lhsTitle)
            let rhsPriority = priorityMenuTitles.contains(rhsTitle)
            if lhsPriority != rhsPriority {
                return lhsPriority
            }
            return false
        }

        let targetTitles = (direction == .back) ? backItemTitles : forwardItemTitles
        for barItem in orderedMenus {
            let barTitle = (axStringAttribute(barItem, attribute: kAXTitleAttribute) ?? "").lowercased()
            if barTitle == "apple" || barTitle.isEmpty {
                continue
            }
            if let match = findMenuItem(in: barItem, matching: targetTitles, depth: 0) {
                if axBoolAttribute(match, attribute: kAXEnabledAttribute) ?? true {
                    _ = AXUIElementPerformAction(match, kAXPressAction as CFString)
                }
                return true
            }
        }
        return false
    }

    private static func findMenuItem(in element: AXUIElement, matching titles: Set<String>, depth: Int) -> AXUIElement? {
        guard depth < 3 else { return nil }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }

        for child in children {
            let role = axStringAttribute(child, attribute: kAXRoleAttribute)
            if role == kAXMenuItemRole as String {
                let title = (axStringAttribute(child, attribute: kAXTitleAttribute) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if titles.contains(title) {
                    return child
                }
            }
            if role == kAXMenuRole as String || role == kAXMenuBarItemRole as String {
                if let nested = findMenuItem(in: child, matching: titles, depth: depth + 1) {
                    return nested
                }
            }
        }
        return nil
    }

    private static func axStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func axBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return (value as? NSNumber)?.boolValue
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
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Native `CGEventTap` engine providing Anti-Chatter, custom key remapping, mouse scroll/buttons, Sniper DPI, and macros.
public final class InputInterceptor: @unchecked Sendable {
    public struct StatsSnapshot: Sendable {
        public let isTapActive: Bool
        public let hasAccessibilityPermission: Bool
        public let blockedCount: Int
        public let recentChatterEvents: [ChatterEvent]
        public let keyStats: [KeyChatterStat]
    }

    public var onStatsUpdated: ((StatsSnapshot) -> Void)?
    public var onSniperModeChanged: ((Bool) -> Void)?
    public var onMouseButtonObserved: ((Int64) -> Void)?

    private static let actionQueue = DispatchQueue(label: "dev.fluxhid.input.actions", qos: .userInteractive)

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

    public func updateProfile(_ newProfile: DeviceProfile, macros: [MacroDefinition]) {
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

    // MARK: - Event Callback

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

        switch type {
        case .keyDown, .keyUp:
            return handleKeyboardEvent(type: type, event: event)
        case .flagsChanged:
            return handleFlagsChanged(event: event)
        case .scrollWheel:
            return handleScrollEvent(event: event)
        case .otherMouseDown, .otherMouseUp:
            return handleOtherMouseEvent(type: type, event: event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleKeyboardEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let timestampNs = UInt64(event.timestamp)
        let isKeyDown = (type == .keyDown)

        os_unfair_lock_lock(&lock)
        let currentProfile = profile
        let decision = chatterFilter.evaluate(
            keyCode: keyCode,
            timestampNs: timestampNs,
            isAutoRepeat: isAutoRepeat,
            isKeyDown: isKeyDown
        )
        os_unfair_lock_unlock(&lock)

        if case .block = decision {
            DispatchQueue.main.async { [weak self] in
                self?.notifyStatsChanged()
            }
            return nil
        }

        // Custom user key remaps
        if let rule = currentProfile.keyRemaps.first(where: { $0.isEnabled && $0.fromKeyCode == keyCode }) {
            event.setIntegerValueField(.keyboardEventKeycode, value: Int64(rule.toKeyCode))
        } else if currentProfile.capsLockToEscape && keyCode == 57 {
            event.setIntegerValueField(.keyboardEventKeycode, value: 53)
        }

        if currentProfile.swapCommandOption {
            event.flags = swapCmdAndOptionFlags(event.flags)
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))

        os_unfair_lock_lock(&lock)
        let currentProfile = profile
        os_unfair_lock_unlock(&lock)

        if let rule = currentProfile.keyRemaps.first(where: { $0.isEnabled && $0.fromKeyCode == keyCode }) {
            if KeyChatterFilter.isModifierKeyCode(rule.toKeyCode) {
                event.setIntegerValueField(.keyboardEventKeycode, value: Int64(rule.toKeyCode))
            } else {
                if isModifierPressEdge(keyCode: keyCode, flags: event.flags) {
                    let targetKey = CGKeyCode(rule.toKeyCode)
                    Self.actionQueue.async {
                        Self.sendKeyShortcut(keyCode: targetKey, flags: [])
                    }
                }
                return nil
            }
        } else if currentProfile.capsLockToEscape && keyCode == 57 {
            Self.actionQueue.async {
                Self.sendKeyShortcut(keyCode: 53, flags: [])
            }
            return nil
        }

        if currentProfile.swapCommandOption {
            let currentCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            switch currentCode {
            case 55: event.setIntegerValueField(.keyboardEventKeycode, value: 58)
            case 58: event.setIntegerValueField(.keyboardEventKeycode, value: 55)
            case 54: event.setIntegerValueField(.keyboardEventKeycode, value: 61)
            case 61: event.setIntegerValueField(.keyboardEventKeycode, value: 54)
            default: break
            }
            event.flags = swapCmdAndOptionFlags(event.flags)
        }

        return Unmanaged.passUnretained(event)
    }

    private func isModifierPressEdge(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case 54, 55: return flags.contains(.maskCommand)
        case 58, 61: return flags.contains(.maskAlternate)
        case 59, 62: return flags.contains(.maskControl)
        case 56, 60: return flags.contains(.maskShift)
        case 63: return flags.contains(.maskSecondaryFn)
        case 57: return true
        default: return true
        }
    }

    private func swapCmdAndOptionFlags(_ flags: CGEventFlags) -> CGEventFlags {
        var updated = flags
        let hasCmd = flags.contains(.maskCommand)
        let hasOpt = flags.contains(.maskAlternate)
        updated.remove(.maskCommand)
        updated.remove(.maskAlternate)
        if hasCmd { updated.insert(.maskAlternate) }
        if hasOpt { updated.insert(.maskCommand) }
        return updated
    }

    private func handleScrollEvent(event: CGEvent) -> Unmanaged<CGEvent>? {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        guard isContinuous == 0 else {
            return Unmanaged.passUnretained(event)
        }

        os_unfair_lock_lock(&lock)
        let reverse = profile.mouseReverseScroll
        let multiplier = profile.mouseScrollMultiplier
        os_unfair_lock_unlock(&lock)

        guard reverse || abs(multiplier - 1.0) > 0.05 else {
            return Unmanaged.passUnretained(event)
        }

        let sign: Double = reverse ? -1.0 : 1.0
        let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let deltaX = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)

        if deltaY != 0 {
            let scaledY = Int64((Double(deltaY) * sign * multiplier).rounded())
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: scaledY == 0 ? (deltaY > 0 ? Int64(sign) : Int64(-sign)) : scaledY)
        }
        if deltaX != 0 {
            let scaledX = Int64((Double(deltaX) * sign * multiplier).rounded())
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: scaledX == 0 ? (deltaX > 0 ? Int64(sign) : Int64(-sign)) : scaledX)
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleOtherMouseEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)

        if type == .otherMouseDown {
            DispatchQueue.main.async { [weak self] in
                self?.onMouseButtonObserved?(buttonNumber)
            }
        }

        os_unfair_lock_lock(&lock)
        let capturing = isCapturingMouseButton
        let binding = profile.binding(forMouseButton: Int(buttonNumber))
        let macro = binding.macroID.flatMap { macrosByID[$0] }
        os_unfair_lock_unlock(&lock)

        if capturing {
            return nil
        }

        if let macro {
            if type == .otherMouseDown {
                MacroRunner.run(macro)
            }
            return nil
        }

        guard binding.action != .passthrough else {
            return Unmanaged.passUnretained(event)
        }

        if binding.action == .sniperDPI {
            let active = (type == .otherMouseDown)
            DispatchQueue.main.async { [weak self] in
                self?.onSniperModeChanged?(active)
            }
            return nil
        }

        if type == .otherMouseDown {
            let action = binding.action
            Self.actionQueue.async {
                Self.performMouseButtonAction(action)
            }
        }
        return nil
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
        switch action {
        case .passthrough, .sniperDPI:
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
        }
    }

    private static func performNativeNavigationSwipe(direction: NavigationSwipeEventBuilder.Direction) {
        SmartNavigationDispatcher.navigate(direction: direction)
    }

    private static func sendKeyShortcut(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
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
