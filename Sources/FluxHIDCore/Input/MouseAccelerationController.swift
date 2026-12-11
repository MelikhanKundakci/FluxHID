import CoreFoundation
import Foundation
import IOKit

/// Controls macOS pointer linear mode (mouse acceleration disable) and sensitivity safely.
public enum MouseAccelerationController {
    private static let linearKey = "com.apple.mouse.linear" as CFString
    private static let scalingKey = "com.apple.mouse.scaling" as CFString

    public static func apply(disableAcceleration: Bool, sensitivity: Double) {
        let clampedSens = min(3.0, max(0.2, sensitivity))

        CFPreferencesSetValue(
            linearKey,
            disableAcceleration ? kCFBooleanTrue : kCFBooleanFalse,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        CFPreferencesSetValue(
            scalingKey,
            NSNumber(value: clampedSens),
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        applyIOHIDPointerAcceleration(disableAcceleration ? -1.0 : clampedSens)
    }

    public static func isLinearMouseEnabled() -> Bool {
        guard let value = CFPreferencesCopyValue(
            linearKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? Bool else {
            return false
        }
        return value
    }

    private static func applyIOHIDPointerAcceleration(_ acceleration: Double) {
        let matching = IOServiceMatching("IOHIDSystem")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }

        var connect: io_connect_t = 0
        let openResult = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
        guard openResult == KERN_SUCCESS else { return }
        defer { IOServiceClose(connect) }

        var param = Int32(acceleration * 65536.0)
        let key = "HIDMouseAcceleration" as CFString
        _ = IOHIDSetParameter(connect, key, &param, IOByteCount(MemoryLayout<Int32>.size))
    }
}
