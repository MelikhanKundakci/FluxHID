// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
    private var soleDeviceKey: String?
    /// Authoritative physical button state, installed by the HID manager.
    public var physicalButtonState: ((Int64) -> PhysicalButtonState)?

    private init() {}

    public func record(deviceKey: String) {
        lock.lock()
        lastDeviceKey = deviceKey
        lastTimestamp = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    /// Installed by the manager: the key of the only attached mouse, or
    /// `nil` when several are connected.
    ///
    /// With a single mouse there is nothing to disambiguate, so per-device
    /// bindings must not stop applying just because the mouse has been idle
    /// for a moment (the old 350 ms window did exactly that).
    public func setSoleDeviceKey(_ key: String?) {
        lock.lock()
        soleDeviceKey = key
        lock.unlock()
    }

    /// Device key of the mouse that reported input within `maxAge`, falling
    /// back to the only attached mouse when nothing moved recently.
    public func recentDeviceKey(maxAge: TimeInterval = 1.0) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let key = lastDeviceKey, CFAbsoluteTimeGetCurrent() - lastTimestamp <= maxAge {
            return key
        }
        return soleDeviceKey
    }
}
