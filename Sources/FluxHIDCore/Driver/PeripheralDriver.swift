// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// IOKit matching criteria for one driver: vendor + usage page (+ optional usage).
/// Built into matching dictionaries by the manager (Phase 5a: `supportedUsagePages`
/// is now actually consulted).
public struct DriverMatchingCriteria: Hashable, Sendable {
    public var vendorID: UInt16
    public var usagePage: UInt32
    public var usage: UInt32?

    public init(vendorID: UInt16, usagePage: UInt32, usage: UInt32? = nil) {
        self.vendorID = vendorID
        self.usagePage = usagePage
        self.usage = usage
    }
}

/// Extensible hardware driver contract allowing FluxHID to support additional peripheral brands cleanly.
///
/// Identification only (Phase 5a): transport/probe/codec live in a session
/// class per vendor (pattern: `BragiSession`). Capability methods are
/// deliberately NOT defined here — they are derived in Phase 7 from the
/// real Bragi + HID++ pair (Rule of Three).
public protocol PeripheralDriver: AnyObject, Sendable {
    var driverID: String { get }
    var displayName: String { get }
    var supportedVendorIDs: Set<UInt16> { get }
    var supportedUsagePages: Set<UInt32> { get }
    /// IOKit matching criteria (VID + usage page [+ usage]) for discovery.
    var matchingCriteria: [DriverMatchingCriteria] { get }

    func matches(vendorID: UInt16, productID: UInt16) -> Bool
    func matches(vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> Bool
    /// Whether this driver claims control of the endpoint (Usage 1 command
    /// interface) vs. merely naming it. Default: Bragi page only.
    func claimsControlEndpoint(usagePage: UInt32, usage: UInt32) -> Bool
    func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice
}

extension PeripheralDriver {
    public func matches(vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> Bool {
        matches(vendorID: vendorID, productID: productID) && supportedUsagePages.contains(usagePage)
    }

    public func claimsControlEndpoint(usagePage: UInt32, usage: UInt32) -> Bool {
        usagePage == bragiUsagePage
    }

    public var matchingCriteria: [DriverMatchingCriteria] {
        supportedVendorIDs.sorted().flatMap { vid in
            supportedUsagePages.sorted().map { DriverMatchingCriteria(vendorID: vid, usagePage: $0) }
        }
    }
}

/// Built-in Corsair Bragi (`0xFF42`), K65 PLUS (`0x6D60`), and Legacy NXP (`0xFFC2`/`0xFF00`) driver descriptor.
public final class CorsairBragiDriver: PeripheralDriver, @unchecked Sendable {
    public let driverID = "dev.fluxhid.driver.corsair-bragi"
    public let displayName = "Corsair Bragi / Legacy HID"
    public let supportedVendorIDs: Set<UInt16> = [corsairVendorID]
    public let supportedUsagePages: Set<UInt32> = [bragiUsagePage, 0xFFC2, 0xFF00]

    public init() {}

    public var matchingCriteria: [DriverMatchingCriteria] {
        supportedUsagePages.sorted().map { DriverMatchingCriteria(vendorID: corsairVendorID, usagePage: $0) }
    }

    public func matches(vendorID: UInt16, productID: UInt16) -> Bool {
        vendorID == corsairVendorID
    }

    public func matches(vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> Bool {
        vendorID == corsairVendorID && supportedUsagePages.contains(usagePage)
    }

    public func claimsControlEndpoint(usagePage: UInt32, usage: UInt32) -> Bool {
        usagePage == bragiUsagePage
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        KnownHIDDevice.lookup(vid: vendorID, pid: productID, fallbackName: fallbackName)
    }
}

/// Thread-safe registry of active `PeripheralDriver` implementations.
public final class DriverRegistry: @unchecked Sendable {
    public static let shared = DriverRegistry()

    private let lock = NSLock()
    private var drivers: [PeripheralDriver]

    public init(drivers: [PeripheralDriver] = [CorsairBragiDriver(), LogitechHIDPPDriver()]) {
        self.drivers = drivers
    }

    public func register(_ driver: PeripheralDriver) {
        lock.lock()
        defer { lock.unlock() }
        if !drivers.contains(where: { $0.driverID == driver.driverID }) {
            drivers.append(driver)
        }
    }

    public func registeredDrivers() -> [PeripheralDriver] {
        lock.lock()
        defer { lock.unlock() }
        return drivers
    }

    public var allSupportedVendorIDs: [UInt16] {
        lock.lock()
        defer { lock.unlock() }
        var vids = Set<UInt16>()
        for driver in drivers {
            vids.formUnion(driver.supportedVendorIDs)
        }
        return vids.sorted()
    }

    /// Union of matching criteria across all registered drivers (Phase 5a).
    public var allMatchingCriteria: [DriverMatchingCriteria] {
        lock.lock()
        defer { lock.unlock() }
        var criteria = Set<DriverMatchingCriteria>()
        for driver in drivers {
            criteria.formUnion(driver.matchingCriteria)
        }
        return criteria.sorted { ($0.vendorID, $0.usagePage) < ($1.vendorID, $1.usagePage) }
    }

    public func driver(forVendorID vendorID: UInt16, productID: UInt16) -> PeripheralDriver? {
        lock.lock()
        defer { lock.unlock() }
        return drivers.first { $0.matches(vendorID: vendorID, productID: productID) }
    }

    public func driver(forVendorID vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> PeripheralDriver? {
        lock.lock()
        defer { lock.unlock() }
        return drivers.first { $0.matches(vendorID: vendorID, productID: productID, usagePage: usagePage) }
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        if let drv = driver(forVendorID: vendorID, productID: productID) {
            return drv.describeDevice(vendorID: vendorID, productID: productID, fallbackName: fallbackName)
        }
        return KnownHIDDevice.lookup(vid: vendorID, pid: productID, fallbackName: fallbackName)
    }
}
