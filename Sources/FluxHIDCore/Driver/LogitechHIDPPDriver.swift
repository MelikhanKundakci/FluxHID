// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Logitech HID++ 2.0 driver (Bolt/Unifying receivers and directly paired
/// devices). Discovery/telemetry lives in `LogitechSession`; this type is
/// the identification + endpoint-claim seam.
public final class LogitechHIDPPDriver: PeripheralDriver, @unchecked Sendable {
    public static let identifier = "dev.fluxhid.driver.logitech-hidpp"
    public static let logitechVendorID: UInt16 = 0x046D

    public let driverID = LogitechHIDPPDriver.identifier
    public let displayName = "Logitech HID++ 2.0"
    public let supportedVendorIDs: Set<UInt16> = [LogitechHIDPPDriver.logitechVendorID]
    /// HID++ short/long reports use vendor pages 0xFF00 / 0xFF43.
    public let supportedUsagePages: Set<UInt32> = [0xFF00, 0xFF43]

    public init() {}

    public var matchingCriteria: [DriverMatchingCriteria] {
        supportedUsagePages.sorted().map {
            DriverMatchingCriteria(vendorID: LogitechHIDPPDriver.logitechVendorID, usagePage: $0)
        }
    }

    public func matches(vendorID: UInt16, productID: UInt16) -> Bool {
        vendorID == LogitechHIDPPDriver.logitechVendorID
    }

    public func matches(vendorID: UInt16, productID: UInt16, usagePage: UInt32) -> Bool {
        vendorID == LogitechHIDPPDriver.logitechVendorID && supportedUsagePages.contains(usagePage)
    }

    public func claimsControlEndpoint(usagePage: UInt32, usage: UInt32) -> Bool {
        supportedUsagePages.contains(usagePage)
    }

    public func describeDevice(vendorID: UInt16, productID: UInt16, fallbackName: String?) -> KnownHIDDevice {
        KnownHIDDevice.lookup(vid: vendorID, pid: productID, fallbackName: fallbackName)
    }
}
