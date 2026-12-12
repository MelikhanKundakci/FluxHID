// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import IOKit
import IOKit.hid

/// Best-effort battery read from macOS itself, for devices that macOS shows
/// a battery for (Bluetooth HID) but that do not answer the vendor protocol.
///
/// Read-only sources, in order:
/// 1. `BatteryPercent` directly on the IOHIDDevice.
/// 2. `BatteryPercent` in the I/O Registry (device service + parents) —
///    where macOS mirrors Bluetooth device battery (System Settings value).
/// 3. Standard HID battery element (Usage Page `0x06`, Usage `0x20`
///    "Battery Strength"), the same element macOS itself reads.
///
/// Never opens, writes, or otherwise touches the device.
public enum SystemBatteryReader {
    public static func batteryPercent(for device: IOHIDDevice) -> Int? {
        if let direct = directPropertyPercent(device) { return direct }
        if let registry = registryPercent(device) { return registry }
        if let element = elementPercent(device) { return element }
        return nil
    }

    // MARK: - 1. Direct device property

    private static func directPropertyPercent(_ device: IOHIDDevice) -> Int? {
        guard let number = IOHIDDeviceGetProperty(device, "BatteryPercent" as CFString) as? NSNumber else {
            return nil
        }
        let percent = number.intValue
        return (1...100).contains(percent) ? percent : nil
    }

    // MARK: - 2. I/O Registry (service + parents)

    private static func registryPercent(_ device: IOHIDDevice) -> Int? {
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return registryBatteryPercent(service: service)
    }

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

    // MARK: - 3. Standard HID battery element

    private static func elementPercent(_ device: IOHIDDevice) -> Int? {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else {
            return nil
        }
        for element in elements where IOHIDElementGetUsagePage(element) == 0x06 && IOHIDElementGetUsage(element) == 0x20 {
            var value = Unmanaged.passUnretained(IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, 0) as IOHIDValue)
            guard IOHIDDeviceGetValue(device, element, &value) == kIOReturnSuccess else { continue }
            let percent = IOHIDValueGetIntegerValue(value.takeUnretainedValue())
            if (1...100).contains(percent) { return percent }
        }
        return nil
    }
}
