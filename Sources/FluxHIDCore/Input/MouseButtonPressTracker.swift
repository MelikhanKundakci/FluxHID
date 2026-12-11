import Foundation

/// Remembers which mouse last produced a HID input report. A CGEventTap
/// cannot identify the source device, so the interceptor uses this recent
/// activity to pick that device's button bindings.
public enum PhysicalButtonState: Sendable {
    case pressed(deviceKey: String)
    case released
    /// No mouse exposes HID button elements (cannot judge).
    case unavailable
}

public final class MouseButtonPressTracker: @unchecked Sendable {
    public static let shared = MouseButtonPressTracker()

    private let lock = NSLock()
    private var lastDeviceKey: String?
    private var lastTimestamp: CFAbsoluteTime = 0
    /// Authoritative physical button state, installed by the HID manager.
    public var physicalButtonState: ((Int64) -> PhysicalButtonState)?

    private init() {}

    public func record(deviceKey: String) {
        lock.lock()
        lastDeviceKey = deviceKey
        lastTimestamp = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    /// Device key of the mouse that reported input within `maxAge`.
    public func recentDeviceKey(maxAge: TimeInterval = 0.35) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let key = lastDeviceKey, CFAbsoluteTimeGetCurrent() - lastTimestamp <= maxAge else {
            return nil
        }
        return key
    }
}
