// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@testable import FluxHIDCore
import XCTest

final class BragiProtocolTests: XCTestCase {
    func testBuildGetPropertyPacketLengthAndStandardFraming() {
        let pkt = BragiProtocol.buildGetProperty(
            childId: 2,
            property: BragiProtocol.Property.batteryLevel,
            framing: .standard
        )
        XCTAssertEqual(pkt.count, 64)
        XCTAssertEqual(pkt[0], 0x08 | 0x02)
        XCTAssertEqual(pkt[1], BragiProtocol.Command.get)
        XCTAssertEqual(pkt[2], BragiProtocol.Property.batteryLevel)
        XCTAssertEqual(pkt[3], 0x00)
        XCTAssertTrue(pkt[4...].allSatisfy { $0 == 0 })
    }

    func testBuildSetPropertyPacketZeroPrefixedFraming() {
        let pkt = BragiProtocol.buildSetProperty(
            childId: 1,
            property: BragiProtocol.Property.dpiX,
            value: 1600,
            framing: .prefixedZero
        )
        XCTAssertEqual(pkt.count, 64)
        XCTAssertEqual(pkt[0], 0x00)
        XCTAssertEqual(pkt[1], 0x08 | 0x01)
        XCTAssertEqual(pkt[2], BragiProtocol.Command.set)
        XCTAssertEqual(pkt[3], BragiProtocol.Property.dpiX)
        XCTAssertEqual(pkt[4], 0x00)
        XCTAssertEqual(pkt[5], UInt8(1600 & 0xFF))
        XCTAssertEqual(pkt[6], UInt8((1600 >> 8) & 0xFF))
    }

    func testBuildSetDPIColorPacket() {
        let pkt = BragiProtocol.buildSetDPIColor(childId: 1, stageIndex: 1, red: 0x11, green: 0x22, blue: 0x33)
        XCTAssertEqual(pkt.count, 64)
        XCTAssertEqual(pkt[0], 0x09)
        XCTAssertEqual(pkt[1], BragiProtocol.Command.set)
        XCTAssertEqual(pkt[2], BragiProtocol.Property.dpi1Color)
        XCTAssertEqual(pkt[4], 0x11)
        XCTAssertEqual(pkt[5], 0x22)
        XCTAssertEqual(pkt[6], 0x33)
    }

    func testParsePropertyResponseSuccess24BitLittleEndian() {
        var response = [UInt8](repeating: 0, count: 64)
        response[0] = 0x08
        response[1] = BragiProtocol.Command.get
        response[2] = 0x00
        response[3] = 0x34
        response[4] = 0x12
        response[5] = 0x01

        let parsed = BragiProtocol.parsePropertyResponse(response, expectedCommand: BragiProtocol.Command.get, framing: .standard)
        XCTAssertEqual(parsed, .success(0x011234))
    }

    func testParseProbeHandleSize() {
        var response = [UInt8](repeating: 0, count: 64)
        response[0] = 0x08
        response[1] = BragiProtocol.Command.probeHandle
        response[2] = 0x00
        response[5] = 0x12 // 0x0112 = 274 bytes
        response[6] = 0x01
        XCTAssertEqual(BragiProtocol.parseProbeHandleSize(response), .success(274))
    }

    func testPlanarAndAltInterleavedLightingPackets() {
        let colors: [(r: UInt8, g: UInt8, b: UInt8)] = [(255, 10, 20), (1, 200, 30)]

        let planar = BragiProtocol.buildLightingPackets(childId: 1, colors: colors, layout: .planarRGB)
        XCTAssertEqual(planar.count, 1)
        XCTAssertEqual(planar[0].count, 64)
        XCTAssertEqual(planar[0][1], BragiProtocol.Command.writeData)
        XCTAssertEqual(planar[0][3], 6) // 2 zones * 3 bytes
        // R0, R1, G0, G1, B0, B1
        XCTAssertEqual(Array(planar[0][7..<13]), [255, 1, 10, 200, 20, 30])

        let alt = BragiProtocol.buildLightingPackets(childId: 1, colors: colors, layout: .altInterleavedRGB)
        XCTAssertEqual(alt[0][3], 8) // 2-byte [0x12, 0x00] + 6 bytes
        XCTAssertEqual(Array(alt[0][7..<15]), [0x12, 0x00, 255, 10, 20, 1, 200, 30])
    }

    func testK65PlusWirelessLightingPackets() {
        let solid = BragiProtocol.buildK65PlusWirelessLightingPackets(
            childId: 1,
            config: RGBConfig(effect: .solid, primaryColorHex: "#112233")
        )
        XCTAssertEqual(solid.count, 2)
        XCTAssertEqual(solid[0][0], 0x09) // 0x08 | 1
        XCTAssertEqual(solid[0][1], BragiProtocol.Command.writeData)
        XCTAssertEqual(solid[0][2], 0x01)
        // [lenLo=93, lenHi=0, 0, 0, 0x7e, 0x20, 0x01, 0, 0, 0, 0x01, 0xff, B=0x33, G=0x22, R=0x11]
        XCTAssertEqual(solid[0][3], 93)
        XCTAssertEqual(solid[0][4], 0)
        XCTAssertEqual(Array(solid[0][7..<10]), [0x7E, 0x20, 0x01])
        XCTAssertEqual(Array(solid[0][13..<18]), [0x01, 0xFF, 0x33, 0x22, 0x11])
        XCTAssertEqual(solid[1][0], 0x09)
        XCTAssertEqual(solid[1][1], BragiProtocol.Command.continueWrite)
        XCTAssertEqual(solid[1][2], 0x01)

        let rainbow = BragiProtocol.buildK65PlusWirelessLightingPackets(
            childId: 1,
            config: RGBConfig(effect: .rainbowWave, speed: 1.5)
        )
        XCTAssertEqual(rainbow[0][3], 89)
        XCTAssertEqual(Array(rainbow[0][7..<12]), [0x4C, 0xB9, 0x00, 0x05, 0x04])

        let hardware = BragiProtocol.buildK65PlusWirelessLightingPackets(
            childId: 1,
            config: RGBConfig(effect: .hardware)
        )
        XCTAssertEqual(hardware[0][3], 93)
        XCTAssertEqual(Array(hardware[0][7..<11]), [0x22, 0x00, 0x03, 0x04])
        XCTAssertEqual(Array(hardware[0][13..<18]), [0x01, 0xFF, 0xFF, 0xFF, 0xFF])
    }

    func testJumbo1024BytePacketAndChunking() {
        let jumbo = BragiProtocol.buildGetProperty(childId: 0, property: BragiProtocol.Property.vid, framing: .standard, packetSize: 1024)
        XCTAssertEqual(jumbo.count, 1024)
        XCTAssertEqual(jumbo[0], 0x08)

        let colors = Array(repeating: (r: UInt8(0), g: UInt8(212), b: UInt8(255)), count: 30)
        let chunked = BragiProtocol.buildLightingPackets(childId: 1, colors: colors, layout: .altInterleavedRGB, packetSize: 64)
        XCTAssertGreaterThan(chunked.count, 1)
        XCTAssertEqual(chunked[0][1], BragiProtocol.Command.writeData)
        XCTAssertEqual(chunked[1][1], BragiProtocol.Command.continueWrite)
    }

    func testParseSubdeviceBitfieldAndBattery() {
        XCTAssertEqual(BragiProtocol.parseSubdeviceBitfield(0x02), [1])
        XCTAssertEqual(BragiProtocol.parseSubdeviceBitfield(0x06), [1, 2])
        XCTAssertEqual(BragiProtocol.parseBatteryPercent(850), 85)
        XCTAssertEqual(BragiProtocol.parseBatteryPercent(1000), 100)
        XCTAssertEqual(BragiProtocol.parseBatteryPercent(0), 0)
    }

    func testExpandedCatalogAndHubGrouping() {
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x1B7C).kind, .keyboard)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x1B99).kind, .mouse)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x1B9B).kind, .accessory)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x0A34).kind, .accessory)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x1BA6).kind, .dongle)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x2B32).kind, .mouse)
        XCTAssertEqual(KnownHIDDevice.lookup(pid: 0x2B11).kind, .keyboard)

        let dev1 = PeripheralState(id: "1", dongleKey: "A", name: "R1", vid: 0x1B1C, pid: 0x2B00, kind: .dongle, childId: 0, locationID: 0x20120000)
        let dev2 = PeripheralState(id: "2", dongleKey: "B", name: "R2", vid: 0x1B1C, pid: 0x2B07, kind: .dongle, childId: 0, locationID: 0x20130000)
        XCTAssertEqual(dev1.usbHubGroup, dev2.usbHubGroup)
        XCTAssertEqual(dev1.usbHubGroup, 0x20100000)
    }

    func testICUEProcessFilterNeverMatchesSelfAndSeparatesThreeTiers() {
        let myPID: Int32 = 4242
        XCTAssertTrue(ICUEProcessFilter.isOwnApp(pid: myPID, name: "Any", bundleIdentifier: nil, currentPID: myPID))
        XCTAssertTrue(ICUEProcessFilter.isOwnApp(pid: 100, name: "FluxHID", bundleIdentifier: "dev.fluxhid.app", currentPID: myPID))
        XCTAssertTrue(ICUEProcessFilter.isOwnApp(pid: 101, name: "fluxhid-probe", bundleIdentifier: nil, currentPID: myPID))
        XCTAssertEqual(
            ICUEProcessFilter.classify(pid: 100, user: "melo", name: "FluxHID", bundleIdentifier: "dev.fluxhid.app", currentPID: myPID),
            .ignored
        )

        XCTAssertEqual(
            ICUEProcessFilter.classify(pid: 200, user: "melo", name: "iCUE", bundleIdentifier: "com.corsair.cue.5", currentPID: myPID),
            .activeHIDConflict
        )
        XCTAssertEqual(
            ICUEProcessFilter.classify(
                pid: 201,
                user: "root",
                name: "/Applications/Corsair iCUE5 Software/iCUE.app/Contents/Services/iCUEUpdateService",
                bundleIdentifier: nil,
                currentPID: myPID
            ),
            .rootBackgroundService
        )
        XCTAssertEqual(
            ICUEProcessFilter.classify(
                pid: 202,
                user: "_driverkit",
                name: "/Library/SystemExtensions/123/com.corsair.cue.main.VirtualHIDDeviceDriver.dext/com.corsair.cue.main.VirtualHIDDeviceDriver",
                bundleIdentifier: nil,
                currentPID: myPID
            ),
            .driverKitExtension
        )
    }
}
