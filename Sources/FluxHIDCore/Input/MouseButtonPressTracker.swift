import Foundation

/// Remembers which mouse last produced a HID input report. A CGEventTap
/// cannot identify the source device, so the interceptor uses this recent
/// activity to pick that device's button bindings.
public final class MouseButtonPressTracker: @unchecked Sendable {
    public static let shared = MouseButtonPressTracker()

    private let lock = NSLock()
    private var lastDeviceKey: String?
    private var lastTimestamp: CFAbsoluteTime = 0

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
