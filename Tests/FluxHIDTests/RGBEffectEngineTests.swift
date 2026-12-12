// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

final class RGBEffectEngineTests: XCTestCase {
    func testSolidColorAndBrightnessScaling() {
        let config = RGBConfig(effect: .solid, primaryColorHex: "#FF0064", brightnessPercent: 50)
        let frame = RGBEffectEngine.generateFrame(config: config, zoneCount: 4, phase: 0.0)
        XCTAssertEqual(frame.count, 4)
        XCTAssertEqual(frame[0].r, 128)
        XCTAssertEqual(frame[0].g, 0)
        XCTAssertEqual(frame[0].b, 50)
    }

    func testOffModeProducesZeroes() {
        let config = RGBConfig(effect: .off, primaryColorHex: "#FFFFFF", brightnessPercent: 100)
        let frame = RGBEffectEngine.generateFrame(config: config, zoneCount: 6, phase: 0.5)
        XCTAssertTrue(frame.allSatisfy { $0.r == 0 && $0.g == 0 && $0.b == 0 })
    }

    func testRainbowWaveProducesDistinctColorsAcrossZones() {
        let config = RGBConfig(effect: .rainbowWave, brightnessPercent: 100)
        let frame = RGBEffectEngine.generateFrame(config: config, zoneCount: 8, phase: 0.0)
        XCTAssertEqual(frame.count, 8)
        XCTAssertNotEqual(frame[0].r, frame[4].r)
    }

    func testBatteryStatusColorZones() {
        let config = RGBConfig(effect: .batteryStatus, brightnessPercent: 100)
        let high = RGBEffectEngine.generateFrame(config: config, zoneCount: 1, phase: 0, batteryPercent: 85)[0]
        XCTAssertGreaterThan(high.g, high.r)

        let mid = RGBEffectEngine.generateFrame(config: config, zoneCount: 1, phase: 0, batteryPercent: 40)[0]
        XCTAssertEqual(mid.r, 255)
        XCTAssertGreaterThan(mid.g, 150)

        let low = RGBEffectEngine.generateFrame(config: config, zoneCount: 1, phase: 0, batteryPercent: 10)[0]
        XCTAssertEqual(low.r, 255)
        XCTAssertLessThan(low.g, 60)
    }
}
