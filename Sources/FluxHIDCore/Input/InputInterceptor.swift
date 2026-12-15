// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import os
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

    /// Frontmost app + layout key codes, resolved off the tap thread.
    ///
    /// `navigate(direction:)` used to call `NSWorkspace.frontmostApplication`
    /// and scan the active keyboard layout *for every side-button press*,
    /// hopping to the main queue (`DispatchQueue.main.sync`) to do it. Once
    /// the event tap moved off the main run loop that hop became a hard
    /// stall on the input thread — and the layout scan (~100
    /// `UCKeyTranslate` calls) was millisecond-class work per click.
    /// Both values now live in this cache, refreshed whenever the frontmost
    /// app, the app's own activation, or the input source changes.
    private struct Context: Sendable {
        var frontBundleID: String?
        var backKeyCode: CGKeyCode = 33
        var forwardKeyCode: CGKeyCode = 30
        var isReady = false
    }

    private static let context = OSAllocatedUnfairLock<Context>(initialState: Context())

    /// Tokens for the observers installed by `prepare()`; kept alive so the
    /// cache keeps tracking app/layout switches for the app's lifetime.
    private final class ObserverBag: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []
    }
    private static let observerBag = ObserverBag()
    private static let prepareLock = NSLock()
    /// Guarded by `prepareLock`.
    private nonisolated(unsafe) static var isPrepared = false

    /// Installs the cache and its observers. Must run on the main thread
    /// (AppKit/TIS); any other caller is bounced there asynchronously.
    public static func prepare() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { prepare() }
            return
        }
        prepareLock.lock()
        let alreadyPrepared = isPrepared
        isPrepared = true
        prepareLock.unlock()
        guard !alreadyPrepared else {
            refreshContext()
            return
        }

        refreshContext()

        observerBag.tokens.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in refreshContext() }
        )
        observerBag.tokens.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { note in
                let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .bundleIdentifier
                context.withLock { ctx in
                    ctx.frontBundleID = bundleID ?? ctx.frontBundleID
                    ctx.isReady = true
                }
            }
        )
        observerBag.tokens.append(
            DistributedNotificationCenter.default.addObserver(
                // Posted when the user switches input source (e.g. DE ↔ US):
                // the cached Back/Forward key codes are layout-dependent.
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil,
                queue: .main
            ) { _ in refreshContext() }
        )
    }

    /// Re-reads frontmost app + layout key codes. Main thread only.
    public static func refreshContext() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { refreshContext() }
            return
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let back = resolveLayoutBackForwardKeyCode(direction: .back)
        let forward = resolveLayoutBackForwardKeyCode(direction: .forward)
        context.withLock { ctx in
            ctx.frontBundleID = front
            ctx.backKeyCode = back
            ctx.forwardKeyCode = forward
            ctx.isReady = true
        }
    }

    /// Hot path: never blocks, never hops queues.
    public static func navigate(direction: NavigationSwipeEventBuilder.Direction) {
        let ctx = context.withLock { $0 }

        if let ownBundleID = Bundle.main.bundleIdentifier, ctx.frontBundleID == ownBundleID {
            return
        }

        guard ctx.isReady else {
            // Tap became active before the first cache refresh: fall back to
            // the layout-independent arrow shortcut and warm the cache.
            DispatchQueue.main.async { refreshContext() }
            postShortcut(keyCode: (direction == .back) ? 123 : 124, flags: .maskCommand)
            return
        }

        if let bundleID = ctx.frontBundleID, chromiumOrFirefoxBundleIDs.contains(bundleID) {
            let arrowKeyCode: CGKeyCode = (direction == .back) ? 123 : 124
            postShortcut(keyCode: arrowKeyCode, flags: .maskCommand)
            return
        }

        let keyCode = (direction == .back) ? ctx.backKeyCode : ctx.forwardKeyCode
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
    private var phantomButtons: Set<Int64> = []
    /// Buttons whose *down* event was delivered to the system (passthrough).
    /// Their up must be delivered too, even if a transition guard starts
    /// meanwhile — otherwise apps are left with a stuck button.
    private var deliveredMouseButtons: Set<Int64> = []
    private var lock = os_unfair_lock_s()
    private var profile: DeviceProfile
    private var macrosByID: [UUID: MacroDefinition] = [:]
    private let chatterFilter: KeyChatterFilter
    private var isCapturingMouseButton = false
    private var lastChatterFlush: CFAbsoluteTime = 0

    // MARK: Telemetry (Diagnostics) — all guarded by `lock`
    private var latencyTracker = TapLatencyTracker()
    private var totalEventCount = 0
    private var passedEventCount = 0
    private var swallowCounts: [TapSwallowReason: Int] = [:]
    private var rateWindowStart: CFAbsoluteTime = 0
    private var rateWindowEvents = 0
    private var eventsPerSecond: Double = 0
    /// Outcome of one tap callback, used for the Diagnostics counters.
    private enum EventOutcome {
        case passed
        case swallowed(TapSwallowReason)
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var isStarted = false

    /// Grace window length after the tap starts. Kept short: during the
    /// window presses are *verified* against the physical button state
    /// instead of being dropped blindly, so a longer window only risks a
    /// delayed click, never a lost one.
    static let startupGuardSeconds: TimeInterval = 1.5
    /// Hard cap for `suppressMouseButtons(for:)`.
    static let maxGuardSeconds: TimeInterval = 2.0

    /// CF objects handed to the tap thread (`Thread(block:)` is `@Sendable`;
    /// CoreFoundation ports are not, so they travel in this box).
    private final class TapResources: @unchecked Sendable {
        let tap: CFMachPort
        let ready = DispatchSemaphore(value: 0)
        init(tap: CFMachPort) { self.tap = tap }
    }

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

        // Navigation bindings need the frontmost app and the active layout's
        // Back/Forward key codes. Resolve them once here (main thread) so the
        // tap never has to touch AppKit/TIS or hop queues per press.
        SmartNavigationDispatcher.prepare()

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

        // Dedicated run loop for the tap (regression fix, 2026-12): the tap
        // used to live on the main run loop, which made every keystroke and
        // side-button press wait for SwiftUI rendering, HID callbacks, and
        // whatever other main-thread work was in flight. That showed up as
        // laggy/missing input and let macOS disable the tap on timeout.
        let resources = TapResources(tap: tap)
        let thread = Thread { [weak self] in
            let runLoop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, resources.tap, 0)
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: resources.tap, enable: true)

            if let self {
                os_unfair_lock_lock(&self.lock)
                self.eventTap = resources.tap
                self.runLoopSource = source
                self.tapRunLoop = runLoop
                self.isStarted = true
                self.mouseButtonGuardUntil = CFAbsoluteTimeGetCurrent() + Self.startupGuardSeconds
                os_unfair_lock_unlock(&self.lock)
                self.notifyStatsChanged()
            }
            resources.ready.signal()

            // `stop()` may have invalidated the port before this thread got
            // to run (start → immediate stop); the run loop would then spin
            // forever on a dead source, so only run it while the port lives.
            if CFMachPortIsValid(resources.tap) {
                CFRunLoopRun()
            }

            // Teardown after `stop()` broke the loop.
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        thread.name = "dev.fluxhid.eventtap"
        thread.qualityOfService = .userInteractive

        os_unfair_lock_lock(&lock)
        tapThread = thread
        os_unfair_lock_unlock(&lock)

        thread.start()
        _ = resources.ready.wait(timeout: .now() + 2.0)
        return true
    }

    public func stop() {
        os_unfair_lock_lock(&lock)
        let tap = eventTap
        let runLoop = tapRunLoop
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        isStarted = false
        os_unfair_lock_unlock(&lock)

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            // Invalidate before the thread exits so no further callbacks can
            // reach this interceptor once `stop()` returns.
            CFMachPortInvalidate(tap)
        }
        if let runLoop {
            // Perform the stop *on* the tap run loop: `CFRunLoopStop` issued
            // before the loop starts running would be lost and leak the
            // thread, while a queued block is always executed.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
        }
        notifyStatsChanged()
    }

    public var isMouseButtonGuardActive: Bool {
        os_unfair_lock_lock(&lock)
        let active = CFAbsoluteTimeGetCurrent() < mouseButtonGuardUntil
        os_unfair_lock_unlock(&lock)
        return active
    }

    public func suppressMouseButtons(for seconds: TimeInterval) {
        os_unfair_lock_lock(&lock)
        // Capped: every caller used to be able to stack windows (2.5–3 s at
        // launch, repeated on device churn), and everything inside a window
        // was dropped. Phantom reports arrive in the first few hundred
        // milliseconds of a transition, so a long window buys nothing.
        let clamped = min(max(0, seconds), Self.maxGuardSeconds)
        mouseButtonGuardUntil = max(mouseButtonGuardUntil, CFAbsoluteTimeGetCurrent() + clamped)
        os_unfair_lock_unlock(&lock)
    }

    public func setMouseButtonCaptureMode(_ enabled: Bool) {
        os_unfair_lock_lock(&lock)
        isCapturingMouseButton = enabled
        os_unfair_lock_unlock(&lock)
    }

    // MARK: - Telemetry

    /// Live throughput/latency of the tap callback. Polled by Diagnostics
    /// every few seconds; safe to call from any thread.
    public func tapTelemetry() -> TapTelemetry {
        os_unfair_lock_lock(&lock)
        let now = CFAbsoluteTimeGetCurrent()
        if rateWindowStart == 0 {
            rateWindowStart = now
        } else {
            let elapsed = now - rateWindowStart
            if elapsed >= 1 {
                eventsPerSecond = Double(rateWindowEvents) / elapsed
                rateWindowEvents = 0
                rateWindowStart = now
            }
        }
        let telemetry = TapTelemetry(
            eventCount: totalEventCount,
            passedCount: passedEventCount,
            swallowedByReason: swallowCounts,
            averageMicros: latencyTracker.averageMicros,
            p99Micros: latencyTracker.percentileMicros(0.99),
            maxMicros: latencyTracker.maxMicros,
            eventsPerSecond: eventsPerSecond
        )
        os_unfair_lock_unlock(&lock)
        return telemetry
    }

    public func resetTelemetry() {
        os_unfair_lock_lock(&lock)
        latencyTracker.reset()
        totalEventCount = 0
        passedEventCount = 0
        swallowCounts.removeAll()
        rateWindowStart = 0
        rateWindowEvents = 0
        eventsPerSecond = 0
        os_unfair_lock_unlock(&lock)
    }

    /// Number of processed events since the tap started. Unlike
    /// `tapTelemetry()` this does not rotate the rate window, so a self-test
    /// can poll it cheaply from the UI.
    public func processedEventCount() -> Int {
        os_unfair_lock_lock(&lock)
        let count = totalEventCount
        os_unfair_lock_unlock(&lock)
        return count
    }

    private func recordOutcome(_ outcome: EventOutcome) {
        os_unfair_lock_lock(&lock)
        totalEventCount += 1
        rateWindowEvents += 1
        switch outcome {
        case .passed:
            passedEventCount += 1
        case .swallowed(let reason):
            swallowCounts[reason, default: 0] += 1
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Called by the tap callback with its own duration (µs).
    func recordLatency(micros: Double) {
        os_unfair_lock_lock(&lock)
        latencyTracker.record(micros)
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
        // The tap now runs on its own thread with no run loop of the main
        // thread's autorelease machinery behind it; drain per callback so a
        // long gaming session cannot accumulate autoreleased objects.
        let started = DispatchTime.now().uptimeNanoseconds
        let result = autoreleasepool {
            interceptor.handleEvent(type: type, event: event)
        }
        // Own cost on the input path is input latency; measured so
        // Diagnostics can show it instead of guessing.
        let elapsedMicros = Double(DispatchTime.now().uptimeNanoseconds - started) / 1000.0
        interceptor.recordLatency(micros: elapsedMicros)
        return result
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
            recordOutcome(.passed)
            return Unmanaged.passUnretained(event)
        }

        let mouseButton = event.getIntegerValueField(.mouseEventButtonNumber)
        var resolvedMouseKey: String?
        let isOtherMouseEvent = type == .otherMouseDown || type == .otherMouseUp
        var forceDeliver = false
        if isOtherMouseEvent {
            if type == .otherMouseUp {
                os_unfair_lock_lock(&lock)
                forceDeliver = deliveredMouseButtons.remove(mouseButton) != nil
                os_unfair_lock_unlock(&lock)
                if forceDeliver {
                    // The matching down was handed to the system; this up is
                    // the only thing keeping the button from sticking, so it
                    // bypasses the transition guard and the binding decision.
                    recordOutcome(.passed)
                    return Unmanaged.passUnretained(event)
                }
            }
            if isMouseButtonGuardActive {
                // Transition window (mode switch, re-enumeration, profile
                // change): the firmware can emit button reports nobody
                // pressed, so *only here* is the authoritative IOKit button
                // state worth its cost. A press that is physically down wins
                // and executes normally — the old code dropped every button
                // in this window, which is how real side-button clicks went
                // missing.
                guard let provider = MouseButtonPressTracker.shared.physicalButtonState else {
                    recordOutcome(.swallowed(.guardWindow))
                    return nil
                }
                switch provider(mouseButton) {
                case .pressed(let deviceKey):
                    resolvedMouseKey = deviceKey
                    phantomButtons.remove(mouseButton)
                case .released:
                    // Device reports no physically pressed button: phantom.
                    phantomButtons.insert(mouseButton)
                    recordOutcome(.swallowed(.guardWindow))
                    return nil
                case .unavailable:
                    recordOutcome(.swallowed(.guardWindow))
                    return nil
                }
            } else if type == .otherMouseUp, phantomButtons.remove(mouseButton) != nil {
                // Release of a swallowed phantom press: keep the pair
                // balanced so no app is left with a stuck button.
                recordOutcome(.swallowed(.guardWindow))
                return nil
            }
        }

        // Thin adapter (Phase 4b): snapshot under lock, decide synchronously
        // in InputDecisionEngine, apply the decision to the live event, then
        // run the side effects (cheap `CGEvent` posts inline, everything that
        // needs AppKit/other processes on its own queue).
        os_unfair_lock_lock(&lock)
        let snapshot = InputDecisionEngine.Snapshot(
            profile: profile,
            macrosByID: macrosByID,
            isCapturingMouseButton: isCapturingMouseButton,
            activeMouseDeviceKey: resolvedMouseKey ?? MouseButtonPressTracker.shared.recentDeviceKey()
        )
        os_unfair_lock_unlock(&lock)

        let (effects, decision) = InputDecisionEngine.decide(type: type, event: event, snapshot: snapshot, chatter: chatterFilter)
        dispatchSideEffects(effects)

        switch decision {
        case .passThrough:
            if isOtherMouseEvent, type == .otherMouseDown {
                os_unfair_lock_lock(&lock)
                deliveredMouseButtons.insert(mouseButton)
                os_unfair_lock_unlock(&lock)
            }
            recordOutcome(.passed)
            return Unmanaged.passUnretained(event)
        case .passAndMutate(let keyCode, let flags):
            if let keyCode {
                event.setIntegerValueField(.keyboardEventKeycode, value: Int64(keyCode))
            }
            if let flags {
                event.flags = flags
            }
            recordOutcome(.passed)
            return Unmanaged.passUnretained(event)
        case .passAndMutateScroll(let deltaY, let deltaX):
            if let deltaY {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: deltaY)
            }
            if let deltaX {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: deltaX)
            }
            recordOutcome(.passed)
            return Unmanaged.passUnretained(event)
        case .swallow(let effect):
            if case .chatterBlocked = effect {
                recordOutcome(.swallowed(.chatter))
            } else {
                recordOutcome(.swallowed(.binding))
            }
            return nil
        }
    }

    /// Executes decision side effects off the tap callback. Keyboard
    /// chatter stats flush here (previously recorded inline in evaluate).
    ///
    /// Cheap effects (synthetic `CGEvent` posts — regular shortcuts, recorded
    /// shortcuts, Back/Forward navigation) now run *inline*: the extra
    /// `DispatchQueue.async` hop the old code inserted in front of every side
    /// button press was one of the sources of the reported click latency, and
    /// it could be arbitrarily delayed while the action queue was busy.
    /// Anything that touches AppKit, other processes, or waits (media keys
    /// use `NSEvent`, macros sleep, Launchpad launches) stays off-tap.
    private func dispatchSideEffects(_ effects: [InputDecisionEngine.SideEffect]) {
        for effect in effects {
            switch effect {
            case .chatterBlocked:
                scheduleChatterStatsFlush()
            case .postShortcut(let keyCode):
                Self.sendKeyShortcut(keyCode: keyCode, flags: [])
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
                Self.sendRecordedShortcut(shortcut)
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
                    if Self.isInlineSafeAction(action) {
                        Self.performMouseButtonAction(action)
                    } else {
                        Self.actionQueue.async {
                            Self.performMouseButtonAction(action)
                        }
                    }
                }
            }
        }
    }

    /// System actions that only post synthetic `CGEvent`s / media keys and
    /// therefore may run on the tap thread.
    private static func isInlineSafeAction(_ action: MouseButtonAction) -> Bool {
        switch action {
        // Media keys are posted through `NSEvent` (AppKit, main thread).
        case .playPause, .mute, .volumeUp, .volumeDown, .nextTrack, .previousTrack,
             .brightnessUp, .brightnessDown:
            return false
        // Launches an external app.
        case .launchpad:
            return false
        // Handled elsewhere / not resolved on this path.
        case .passthrough, .sniperDPI, .dpiUp, .dpiDown, .dpiCycle,
             .nextProfile, .previousProfile, .customShortcut, .openTarget:
            return false
        default:
            return true
        }
    }

    /// Queues a chatter-stats flush on the main queue, at most every 100 ms.
    /// A chattering keyboard can block dozens of key-downs per second and the
    /// flush allocates stat/event records — work that must not happen on the
    /// input thread.
    private func scheduleChatterStatsFlush() {
        os_unfair_lock_lock(&lock)
        let now = CFAbsoluteTimeGetCurrent()
        let due = now - lastChatterFlush >= 0.1
        if due { lastChatterFlush = now }
        os_unfair_lock_unlock(&lock)
        guard due else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.chatterFilter.flushPendingBlocks()
            self.notifyStatsChanged()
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
