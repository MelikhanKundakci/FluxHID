// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

final class AccessoryBatteryTests: XCTestCase {
    private let sources: [AccessoryBatteryReader.AccessorySource] = [
        .init(name: "K65 PLUS BLE1", identifier: "AF7ED38E-B2EB-16D5-511E-0E37E915582B", percent: 73),
        .init(name: "IRONCLAW WL SE", identifier: "D8AAB52E-3B99-361E-A737-BF37ADD10D63", percent: 46),
        .init(name: "AirPods Pro", identifier: nil, percent: 80)
    ]

    func testMatchesByIdentifierCaseInsensitively() {
        let percent = AccessoryBatteryReader.batteryPercent(
            identifier: "af7ed38e-b2eb-16d5-511e-0e37e915582b",
            name: nil,
            in: sources
        )
        XCTAssertEqual(percent, 73)
    }

    func testFallsBackToNormalizedName() {
        let percent = AccessoryBatteryReader.batteryPercent(
            identifier: nil,
            name: "  ironclaw   WL SE ",
            in: sources
        )
        XCTAssertEqual(percent, 46)
    }

    func testReturnsNilForUnknownDevice() {
        XCTAssertNil(AccessoryBatteryReader.batteryPercent(identifier: "nope", name: "Unknown", in: sources))
        XCTAssertNil(AccessoryBatteryReader.batteryPercent(identifier: nil, name: nil, in: sources))
    }

    func testNormalizeCollapsesWhitespaceAndCase() {
        XCTAssertEqual(AccessoryBatteryReader.normalize("  K65   PLUS BLE1 "), "k65 plus ble1")
    }
}
