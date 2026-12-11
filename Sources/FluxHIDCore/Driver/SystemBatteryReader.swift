import Foundation
import IOKit
import IOKit.hid

/// Best-effort battery read from macOS itself, for devices that macOS shows
/// a battery for (Bluetooth HID) but that do not answer the vendor protocol.
///
/// Read-only sources:
/// 1. `BatteryPercent` directly on the IOHIDDevice.
/// 2. `BatteryPercent` in the I/O Registry of the device's service and its
///    parents (where macOS mirrors Bluetooth device battery — the same
///    value System Settings shows).
///
/// Never opens, writes, or otherwise touches the device.
public enum SystemBatteryReader {
    public static func batteryPercent(for device: IOHIDDevice) -> Int? {
        if let direct = IOHIDDeviceGetProperty(device, "BatteryPercent" as CFString) as? NSNumber {
            let percent = direct.intValue
            if (1...100).contains(percent) { return percent }
        }
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return registryBatteryPercent(service: service)
    }

    /// Registry lookup (service + parents).
    static func registryBatteryPercent(service: io_service_t) -> Int? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let property = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            "BatteryPercent" as CFString,
            kCFAllocatorDefault,
            options
        ) else {
            return nil
        }
        guard let number = property as? NSNumber else { return nil }
        let percent = number.intValue
        return (1...100).contains(percent) ? percent : nil
    }
}
