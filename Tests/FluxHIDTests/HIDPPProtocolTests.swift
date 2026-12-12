// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

final class HIDPPProtocolTests: XCTestCase {
    func testBuildsShortAndLongRequests() {
        let short = HIDPPProtocol.buildRequest(
            deviceIndex: 0xFF, featureIndex: 0x00, functionID: 0, softwareID: 3,
            parameters: [0x00, 0x00]
        )
        XCTAssertEqual(short[0], HIDPPProtocol.shortReportID)
        XCTAssertEqual(short.count, 7)
        XCTAssertEqual(short[3], 0x03) // function 0 high nibble | swID 3

        let long = HIDPPProtocol.buildRequest(
            deviceIndex: 1, featureIndex: 0x05, functionID: 1, softwareID: 2,
            parameters: Array(repeating: 0xAA, count: 10)
        )
        XCTAssertEqual(long[0], HIDPPProtocol.longReportID)
        XCTAssertEqual(long.count, 20)
        XCTAssertEqual(long[3], 0x12)
    }

    func testParsesWithAndWithoutReportID() {
        let packet = HIDPPProtocol.buildRequest(
            deviceIndex: 0xFF, featureIndex: 0x04, functionID: 1, softwareID: 7
        )
        let withID = HIDPPProtocol.parse(packet)
        let withoutID = HIDPPProtocol.parse(Array(packet.dropFirst()))
        XCTAssertEqual(withID, withoutID)
        XCTAssertEqual(withoutID?.deviceIndex, 0xFF)
        XCTAssertEqual(withoutID?.featureIndex, 0x04)
        XCTAssertEqual(withoutID?.functionID, 1)
        XCTAssertEqual(withoutID?.softwareID, 7)
        XCTAssertEqual(withoutID?.isNotification, false)
    }

    func testNotificationDetection() {
        let notification = HIDPPProtocol.buildRequest(
            deviceIndex: 1, featureIndex: 0x00, functionID: 0, softwareID: 0
        )
        XCTAssertEqual(HIDPPProtocol.parse(notification)?.isNotification, true)
    }

    func testFeatureIndexFromRootResponse() {
        let found = HIDPPProtocol.Message(deviceIndex: 1, featureIndex: 0, functionID: 0, softwareID: 2, parameters: [0x04, 0x00, 0x00])
        XCTAssertEqual(HIDPPProtocol.featureIndex(fromRootResponse: found), 0x04)
        let missing = HIDPPProtocol.Message(deviceIndex: 1, featureIndex: 0, functionID: 0, softwareID: 2, parameters: [0x00, 0x00, 0x00])
        XCTAssertNil(HIDPPProtocol.featureIndex(fromRootResponse: missing))
    }

    func testUnifiedBatteryParsing() {
        let message = HIDPPProtocol.Message(deviceIndex: 1, featureIndex: 4, functionID: 1, softwareID: 2, parameters: [73, 0, 1])
        XCTAssertEqual(HIDPPProtocol.parseUnifiedBattery(message), .init(percent: 73, statusCode: 0))
        let invalid = HIDPPProtocol.Message(deviceIndex: 1, featureIndex: 4, functionID: 1, softwareID: 2, parameters: [200, 0, 0])
        XCTAssertNil(HIDPPProtocol.parseUnifiedBattery(invalid))
    }

    func testLegacyBatteryParsing() {
        let message = HIDPPProtocol.Message(deviceIndex: 2, featureIndex: 5, functionID: 0, softwareID: 1, parameters: [46, 45, 2, 1])
        XCTAssertEqual(HIDPPProtocol.parseLegacyBattery(message), .init(percent: 46, statusCode: 2))
    }

    func testDeviceNameChunkDecoding() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 6, functionID: 1, softwareID: 2,
            parameters: Array("MX Master 3S".utf8) + [0, 0, 0]
        )
        XCTAssertEqual(HIDPPProtocol.parseDeviceNameChunk(message), "MX Master 3S")
    }

    func testLogitechDriverClaimAndMatching() {
        let driver = LogitechHIDPPDriver()
        XCTAssertTrue(driver.matches(vendorID: 0x046D, productID: 0xC548))
        XCTAssertTrue(driver.claimsControlEndpoint(usagePage: 0xFF00, usage: 1))
        XCTAssertTrue(driver.claimsControlEndpoint(usagePage: 0xFF43, usage: 1))
        XCTAssertFalse(driver.claimsControlEndpoint(usagePage: 0xFF42, usage: 1))

        let registry = DriverRegistry()
        XCTAssertNotNil(registry.driver(forVendorID: 0x046D, productID: 0xB034, usagePage: 0xFF00))
        XCTAssertNil(registry.driver(forVendorID: 0x1B1C, productID: 0x2B32, usagePage: 0xFF43))
    }
    // MARK: - Adjustable DPI (0x2201)

    func testAdjustableDPIParseBigEndian() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 2, softwareID: 4,
            parameters: [0x00, 0x0B, 0xB8, 0x00] // 3000
        )
        XCTAssertEqual(HIDPPProtocol.parseAdjustableDPI(message), 3000)
    }

    func testAdjustableDPIParametersBigEndianAndClamped() {
        XCTAssertEqual(HIDPPProtocol.adjustableDPIParameters(dpi: 1500), [0x00, 0x05, 0xDC])
        XCTAssertEqual(HIDPPProtocol.adjustableDPIParameters(dpi: 50), [0x00, 0x00, 0x64])
        XCTAssertEqual(HIDPPProtocol.adjustableDPIParameters(dpi: 99_999), [0x00, 0x75, 0x30])
    }

    func testAdjustableDPIParserejectsOutOfRange() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 2, softwareID: 4,
            parameters: [0x00, 0x00, 0x00]
        )
        XCTAssertNil(HIDPPProtocol.parseAdjustableDPI(message))
    }

    // MARK: - Backlight (0x1982)

    func testBacklightInfoPercentAndLevelMapping() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x05, functionID: 2, softwareID: 6,
            parameters: [5, 3, 5, 0]
        )
        let info = HIDPPProtocol.parseBacklightInfo(message)
        XCTAssertEqual(info?.levelCount, 5)
        XCTAssertEqual(info?.level, 3)
        XCTAssertEqual(info?.percent, 75)
        XCTAssertEqual(info?.level(forPercent: 50), 2)
        XCTAssertEqual(info?.level(forPercent: 0), 0)
        XCTAssertEqual(info?.level(forPercent: 100), 4)
    }

    func testBacklightConfigPreservesOptionsDurationsAndEffect() {
        var config = [UInt8](repeating: 0, count: 16)
        config[0] = 1
        config[1] = 0x05 // options low bits
        config[6] = 0x0A; config[7] = 0x00
        config[8] = 0x0B; config[9] = 0x00
        config[10] = 0x0C; config[11] = 0x00
        config[12] = 0x0D; config[13] = 0x00
        let params = HIDPPProtocol.backlightConfigParameters(config: config, level: 2, levelCount: 5)
        XCTAssertEqual(params.count, 16)
        XCTAssertEqual(params[0], 1)
        XCTAssertEqual(params[1], 0x05 | (3 << 3))
        XCTAssertEqual(params[2], 0xFF)
        XCTAssertEqual(params[3], 2)
        XCTAssertEqual(Array(params[4...11]), [0x0A, 0, 0x0B, 0, 0x0C, 0, 0x0D, 0])
    }

    func testBacklightConfigTurnsOffAtLevelZero() {
        let params = HIDPPProtocol.backlightConfigParameters(
            config: [UInt8](repeating: 0, count: 16), level: 0, levelCount: 5
        )
        XCTAssertEqual(params[0], 0)
        XCTAssertEqual(params[3], 0)
    }

    // MARK: - Report rate (0x8060)

    func testReportRateMillisecondsToHertz() {
        XCTAssertEqual(HIDPPProtocol.reportRateHz(fromMilliseconds: 1), 1000)
        XCTAssertEqual(HIDPPProtocol.reportRateHz(fromMilliseconds: 2), 500)
        XCTAssertEqual(HIDPPProtocol.reportRateHz(fromMilliseconds: 4), 250)
        XCTAssertEqual(HIDPPProtocol.reportRateHz(fromMilliseconds: 8), 125)
        XCTAssertNil(HIDPPProtocol.reportRateHz(fromMilliseconds: 3))
        XCTAssertNil(HIDPPProtocol.reportRateHz(fromMilliseconds: 0))
        XCTAssertNil(HIDPPProtocol.reportRateHz(fromMilliseconds: nil))
    }

    func testReportRateHertzToMilliseconds() {
        XCTAssertEqual(HIDPPProtocol.reportRateMilliseconds(forHz: 1000), 1)
        XCTAssertEqual(HIDPPProtocol.reportRateMilliseconds(forHz: 500), 2)
        XCTAssertEqual(HIDPPProtocol.reportRateMilliseconds(forHz: 250), 4)
        XCTAssertEqual(HIDPPProtocol.reportRateMilliseconds(forHz: 125), 8)
        XCTAssertNil(HIDPPProtocol.reportRateMilliseconds(forHz: 144))
    }

    func testReportRateListBitmap() {
        let list: UInt8 = 0b0000_1010 // 2 ms and 4 ms
        XCTAssertFalse(HIDPPProtocol.supportsReportRate(list, milliseconds: 1))
        XCTAssertTrue(HIDPPProtocol.supportsReportRate(list, milliseconds: 2))
        XCTAssertTrue(HIDPPProtocol.supportsReportRate(list, milliseconds: 4))
        XCTAssertFalse(HIDPPProtocol.supportsReportRate(list, milliseconds: 8))
        XCTAssertFalse(HIDPPProtocol.supportsReportRate(nil, milliseconds: 2))
    }

    // MARK: - DPI list (0x2201 fn 1)

    func testDPIListLiterals() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 1, softwareID: 7,
            parameters: [0x00, 0x01, 0x90, 0x03, 0x20, 0x00, 0x00]
        )
        XCTAssertEqual(HIDPPProtocol.parseDPIList(message), [400, 800])
    }

    func testDPIListExpandsRangeMarker() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 1, softwareID: 7,
            parameters: [0x00, 0x01, 0x90, 0xE0, 0x32, 0x1F, 0x40, 0x00, 0x00]
        )
        let values = HIDPPProtocol.parseDPIList(message)
        XCTAssertEqual(values?.first, 400)
        XCTAssertEqual(values?.last, 8000)
        XCTAssertEqual(values?.count, 153)
        XCTAssertTrue(values?.contains(450) == true)
    }

    func testDPIListIgnoresTrailingMarkerWithoutEnd() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 1, softwareID: 7,
            parameters: [0x00, 0x01, 0x90, 0xE0, 0x32, 0x00, 0x00]
        )
        XCTAssertEqual(HIDPPProtocol.parseDPIList(message), [400])
    }

    func testDPIListRejectsEmptyPayload() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x03, functionID: 1, softwareID: 7,
            parameters: [0x00, 0x00, 0x00]
        )
        XCTAssertNil(HIDPPProtocol.parseDPIList(message))
    }

    // MARK: - Feature set (0x0001)

    func testFeatureSetCount() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x04, functionID: 0, softwareID: 3,
            parameters: [12, 0, 0]
        )
        XCTAssertEqual(HIDPPProtocol.parseFeatureSetCount(message), 12)
        let empty = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x04, functionID: 0, softwareID: 3,
            parameters: []
        )
        XCTAssertNil(HIDPPProtocol.parseFeatureSetCount(empty))
    }

    func testFeatureSetEntryIsBigEndianWithVersion() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x04, functionID: 1, softwareID: 4,
            parameters: [0x10, 0x04, 0x00, 0x03, 0x00]
        )
        let entry = HIDPPProtocol.parseFeatureSetEntry(message)
        XCTAssertEqual(entry?.id, 0x1004)
        XCTAssertEqual(entry?.version, 3)
    }

    func testFeatureSetEntryRejectsShortPayload() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x04, functionID: 1, softwareID: 4,
            parameters: [0x10]
        )
        XCTAssertNil(HIDPPProtocol.parseFeatureSetEntry(message))
    }

    // MARK: - SmartShift / device info / extended report rate

    func testSmartShiftEnhancedStatus() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x09, functionID: 1, softwareID: 2,
            parameters: [2, 16, 40]
        )
        let status = HIDPPProtocol.parseSmartShiftEnhancedStatus(message)
        XCTAssertEqual(status?.mode, 2)
        XCTAssertEqual(status?.threshold, 16)
        XCTAssertEqual(status?.torque, 40)
        XCTAssertEqual(status?.supportsTorque, true)
    }

    func testLegacySmartShiftStatusHasNoTorque() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x09, functionID: 0, softwareID: 2,
            parameters: [1, 20, 20]
        )
        let status = HIDPPProtocol.parseSmartShiftStatus(message)
        XCTAssertEqual(status?.mode, 1)
        XCTAssertEqual(status?.threshold, 20)
        XCTAssertNil(status?.torque)
        XCTAssertEqual(status?.supportsTorque, false)
    }

    func testDeviceIdentityAndFirmwareParsing() {
        var info = [UInt8](repeating: 0, count: 16)
        info[0] = 2 // entity count
        info[7] = 0xC5; info[8] = 0x48 // model 0xC548
        let identity = HIDPPProtocol.parseDeviceIdentity(
            HIDPPProtocol.Message(deviceIndex: 1, featureIndex: 0x05, functionID: 0, softwareID: 1, parameters: info)
        )
        XCTAssertEqual(identity?.entityCount, 2)
        XCTAssertEqual(identity?.modelID, "0xC548")

        let firmware = HIDPPProtocol.parseFirmwareEntity(
            HIDPPProtocol.Message(
                deviceIndex: 1, featureIndex: 0x05, functionID: 1, softwareID: 1,
                parameters: [0x00] + Array("MPM".utf8) + [0x01, 0x12, 0x00, 0x07, 0, 0]
            )
        )
        XCTAssertEqual(firmware, "MPM1.12.7")
    }

    func testExtendedReportRateMasks() {
        XCTAssertEqual(
            HIDPPProtocol.extendedReportRateHz(fromMaskByte: 0b0000_1111),
            [125, 250, 500, 1000]
        )
        XCTAssertEqual(HIDPPProtocol.extendedReportRateDiscriminant(forHz: 2000), 4)
        XCTAssertEqual(HIDPPProtocol.extendedReportRateHz(fromDiscriminant: 3), 1000)
        XCTAssertNil(HIDPPProtocol.extendedReportRateHz(fromDiscriminant: 9))
    }

    // MARK: - Thumbwheel (0x2150)

    func testThumbwheelInfoParsing() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x0A, functionID: 0, softwareID: 3,
            parameters: [0x00, 0x48, 0x00, 0x90, 0x00, 0x0F, 0x00, 0x00]
        )
        let info = HIDPPProtocol.parseThumbwheelInfo(message)
        XCTAssertEqual(info?.nativeResolution, 72)
        XCTAssertEqual(info?.divertedResolution, 144)
        XCTAssertEqual(info?.capabilities, 15)
    }

    func testThumbwheelStatusAndParameters() {
        let status = HIDPPProtocol.parseThumbwheelStatus(
            HIDPPProtocol.Message(
                deviceIndex: 1, featureIndex: 0x0A, functionID: 1, softwareID: 3,
                parameters: [1, 1]
            )
        )
        XCTAssertEqual(status?.diverted, true)
        XCTAssertEqual(status?.inverted, true)
        XCTAssertEqual(
            HIDPPProtocol.thumbwheelReportingParameters(diverted: true, inverted: false),
            [1, 0, 0]
        )
    }

    func testThumbwheelEventParsing() {
        let message = HIDPPProtocol.Message(
            deviceIndex: 1, featureIndex: 0x0A, functionID: 0, softwareID: 0,
            parameters: [0xFF, 0xF6, 0x00, 0x10, 0x02, 0x0A]
        )
        let event = HIDPPProtocol.parseThumbwheelEvent(message)
        XCTAssertEqual(event?.rotation, -10)
        XCTAssertEqual(event?.touch, true)
        XCTAssertEqual(event?.singleTap, true)
        XCTAssertEqual(event?.rotationStatus, 2)
    }

}

