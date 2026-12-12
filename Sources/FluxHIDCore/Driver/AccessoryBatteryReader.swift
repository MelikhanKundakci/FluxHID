// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import IOKit
import IOKit.ps

/// Reads accessory battery percentages from macOS' accessory power sources
/// (`pmset -g accps`), the same source the macOS battery widget uses.
///
/// The public `IOPSCopyPowerSourcesInfo()` only returns the internal
/// battery/UPS. The underlying symbol `IOPSCopyPowerSourcesByType(4)`
/// (`kIOPSSourceForAccessories`) also returns Bluetooth accessories —
/// including Corsair BLE keyboards/mice, whose battery is not exposed via
/// HID or IOBluetooth to third-party apps. It is an undocumented IOKit
/// symbol (used by `pmset`), so the call is fully guarded: if the symbol or
/// data shape ever changes, this reader simply returns no results.
public enum AccessoryBatteryReader {
    public struct AccessorySource: Equatable, Sendable {
        public let name: String
        public let identifier: String?
        public let percent: Int
        public let transport: String?
        public let category: String?

        public init(name: String, identifier: String?, percent: Int, transport: String? = nil, category: String? = nil) {
            self.name = name
            self.identifier = identifier
            self.percent = percent
            self.transport = transport
            self.category = category
        }
    }

    private typealias CopyPowerSourcesByTypeFn = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    /// `kIOPSSourceForAccessories` (what `pmset -g accps` queries).
    private static let accessorySourceType: Int32 = 4

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var sources: [AccessorySource] = []
        private var timestamp: Date = .distantPast
        private let ttl: TimeInterval = 2.0

        func cached() -> [AccessorySource]? {
            lock.lock()
            defer { lock.unlock() }
            guard Date().timeIntervalSince(timestamp) < ttl else { return nil }
            return sources
        }

        func store(_ fresh: [AccessorySource]) {
            lock.lock()
            defer { lock.unlock() }
            sources = fresh
            timestamp = Date()
        }
    }

    private static let cache = CacheBox()

    /// All accessory power sources reported by macOS (2 s cache; probes ask
    /// once per device in a cycle).
    public static func accessorySources() -> [AccessorySource] {
        if let cached = cache.cached() { return cached }
        let fresh = queryAccessorySources()
        cache.store(fresh)
        return fresh
    }

    private static func queryAccessorySources() -> [AccessorySource] {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPSCopyPowerSourcesByType") else {
            return []
        }
        let fn = unsafeBitCast(symbol, to: CopyPowerSourcesByTypeFn.self)
        guard let snapshot = fn(accessorySourceType)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }
        var sources: [AccessorySource] = []
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(snapshot, item)?.takeUnretainedValue() as? [String: Any],
                  let percent = description["Current Capacity"] as? Int,
                  (1...100).contains(percent) else { continue }
            let name = description["Name"] as? String ?? "Unknown Device"
            let identifier = (description["Accessory Identifier"] as? String)
                ?? (description["Accessory ID"] as? String)
                ?? (description["Group Identifier"] as? String)
            sources.append(
                AccessorySource(
                    name: name,
                    identifier: identifier,
                    percent: percent,
                    transport: description["Transport Type"] as? String,
                    category: description["Accessory Category"] as? String
                )
            )
        }
        return sources
    }

    /// Finds the battery for a device by registry identifier (preferred) or
    /// by product name (fallback).
    public static func batteryPercent(
        identifier: String?,
        name: String?,
        in sources: [AccessorySource]
    ) -> Int? {
        if let identifier, !identifier.isEmpty {
            if let match = sources.first(where: { $0.identifier?.caseInsensitiveCompare(identifier) == .orderedSame }) {
                return match.percent
            }
        }
        guard let name, !name.isEmpty else { return nil }
        let normalized = normalize(name)
        return sources.first { normalize($0.name) == normalized }?.percent
    }

    /// Registry `PhysicalDeviceUniqueID` for the device behind a group,
    /// mirroring the identifier macOS uses for accessory power sources.
    public static func registryIdentifier(for device: IOHIDDevice) -> String? {
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return registryString(service: service, key: "PhysicalDeviceUniqueID")
    }

    static func registryString(service: io_service_t, key: String) -> String? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// Case/whitespace-insensitive name comparison helper (testable).
    static func normalize(_ name: String) -> String {
        name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
