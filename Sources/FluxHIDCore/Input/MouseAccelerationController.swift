// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@preconcurrency import CoreFoundation
import Foundation
import IOKit

/// Controls macOS pointer linear mode (mouse acceleration disable) and sensitivity safely.
public enum MouseAccelerationController {
    // CFString keys are immutable constants; isolated as nonisolated(unsafe)
    // so the type stays Swift-6-clean without copying strings per call.
    private nonisolated(unsafe) static let linearKey = "com.apple.mouse.linear" as CFString
    private nonisolated(unsafe) static let scalingKey = "com.apple.mouse.scaling" as CFString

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
        // IOHIDSetParameter is deprecated since macOS 10.12 but remains the
        // only public way to set HIDMouseAcceleration live without a
        // logout; kept deliberately, scoped to this bridge.
        _ = IOHIDSetParameter(connect, key, &param, IOByteCount(MemoryLayout<Int32>.size))
    }
}
