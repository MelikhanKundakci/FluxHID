// Copyright (c) 2026 Melikhan Kundakci
// SPDX-License-Identifier: MPL-2.0
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Errors returned while framing, exchanging, or parsing Bragi HID packets.
public enum BragiError: Error, Equatable, Sendable {
    case invalidPacketLength(Int)
    case commandMismatch(expected: UInt8, actual: UInt8)
    case notSupported
    case deviceError(UInt8)
    case timeout
    case transportError(String)
}

/// Wire-level framing offset for Bragi HID reports.
public enum BragiFraming: String, Codable, Sendable, CaseIterable {
    case standard
    case prefixedZero

    public var offset: Int {
        switch self {
        case .standard: return 0
        case .prefixedZero: return 1
        }
    }
}

/// Pure-Swift encoder and decoder for the Corsair Bragi HID protocol.
public enum BragiProtocol {
    public static let packetSize = 64
    public static let magic: UInt8 = 0x08

    // MARK: - Commands
    public enum Command {
        public static let set: UInt8 = 0x01
        public static let get: UInt8 = 0x02
        public static let closeHandle: UInt8 = 0x05
        public static let writeData: UInt8 = 0x06
        public static let continueWrite: UInt8 = 0x07
        public static let readData: UInt8 = 0x08
        public static let probeHandle: UInt8 = 0x09
        public static let openHandle: UInt8 = 0x0D
        public static let ping: UInt8 = 0x12
    }

    // MARK: - Properties
    public enum Property {
        public static let pollRate: UInt8 = 0x01
        public static let brightness: UInt8 = 0x02
        public static let mode: UInt8 = 0x03
        public static let angleSnap: UInt8 = 0x07
        public static let sleepMode: UInt8 = 0x0E
        public static let batteryLevel: UInt8 = 0x0F
        public static let batteryStatus: UInt8 = 0x10
        public static let vid: UInt8 = 0x11
        public static let pid: UInt8 = 0x12
        public static let appVersion: UInt8 = 0x13
        public static let bootloaderVersion: UInt8 = 0x14
        public static let radioAppVersion: UInt8 = 0x15
        public static let radioBootloaderVersion: UInt8 = 0x16
        public static let dpiIndex: UInt8 = 0x1E
        public static let dpiMask: UInt8 = 0x1F
        public static let dpiX: UInt8 = 0x21
        public static let dpiY: UInt8 = 0x22
        public static let dpi0Color: UInt8 = 0x2F
        public static let dpi1Color: UInt8 = 0x30
        public static let dpi2Color: UInt8 = 0x31
        public static let subdeviceBitfield: UInt8 = 0x36
        public static let hwLayout: UInt8 = 0x41
        public static let brightnessCoarse: UInt8 = 0x44
    }

    // MARK: - Resources & Handles
    public enum Resource {
        public static let lighting: UInt16 = 0x0001
        public static let lightingMonochrome: UInt16 = 0x0010
        public static let altLighting: UInt16 = 0x0022
        public static let lightingExtra: UInt16 = 0x002E
        public static let k65PlusLighting: UInt16 = 0x6D60
    }

    public enum Handle {
        public static let lighting: UInt8 = 0x00
        public static let generic: UInt8 = 0x01
    }

    // MARK: - Errors & Notifications
    public static let errorNotSupported: UInt8 = 0x05
    public static let notificationInputPrefix: UInt8 = 0x01
    public static let notificationButtonEvent: UInt8 = 0x02
    public static let notificationConnectionStatus: UInt8 = 0x36

    // MARK: - Packet Builders

    public static func buildGetProperty(
        childId: UInt8 = 0,
        property: UInt8,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.get
        pkt[off + 2] = property
        pkt[off + 3] = 0x00
        return pkt
    }

    public static func buildSetProperty(
        childId: UInt8 = 0,
        property: UInt8,
        value: UInt16,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.set
        pkt[off + 2] = property
        pkt[off + 3] = 0x00
        pkt[off + 4] = UInt8(value & 0xFF)
        pkt[off + 5] = UInt8((value >> 8) & 0xFF)
        return pkt
    }

    public static func buildSetProperty32(
        childId: UInt8 = 0,
        property: UInt8,
        value: UInt32,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.set
        pkt[off + 2] = property
        pkt[off + 3] = 0x00
        pkt[off + 4] = UInt8(value & 0xFF)
        pkt[off + 5] = UInt8((value >> 8) & 0xFF)
        pkt[off + 6] = UInt8((value >> 16) & 0xFF)
        pkt[off + 7] = UInt8((value >> 24) & 0xFF)
        return pkt
    }

    public static func buildSetDPIColor(
        childId: UInt8 = 0,
        stageIndex: Int,
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let clampedStage = min(2, max(0, stageIndex))
        let prop = Property.dpi0Color + UInt8(clampedStage)
        let rgbVal = UInt32(red) | (UInt32(green) << 8) | (UInt32(blue) << 16)
        return buildSetProperty32(childId: childId, property: prop, value: rgbVal, framing: framing, packetSize: packetSize)
    }

    public static func buildPing(
        childId: UInt8 = 0,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.ping
        return pkt
    }

    public static func buildOpenHandle(
        childId: UInt8 = 0,
        handle: UInt8 = Handle.lighting,
        resource: UInt16 = Resource.lighting,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.openHandle
        pkt[off + 2] = handle
        pkt[off + 3] = UInt8(resource & 0xFF)
        pkt[off + 4] = UInt8((resource >> 8) & 0xFF)
        return pkt
    }

    public static func buildCloseHandle(
        childId: UInt8 = 0,
        handle: UInt8 = Handle.lighting,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.closeHandle
        pkt[off + 2] = 0x01
        pkt[off + 3] = handle
        return pkt
    }

    public static func buildProbeHandle(
        childId: UInt8 = 0,
        handle: UInt8 = Handle.lighting,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [UInt8] {
        let size = max(64, packetSize)
        var pkt = [UInt8](repeating: 0, count: size)
        let off = framing.offset
        pkt[off + 0] = magic | (childId & 0x07)
        pkt[off + 1] = Command.probeHandle
        pkt[off + 2] = handle
        return pkt
    }

    public static func parseProbeHandleSize(
        _ report: [UInt8],
        framing: BragiFraming = .standard
    ) -> Result<UInt32, BragiError> {
        let off = framing.offset
        guard report.count >= off + 9 else {
            return .failure(.invalidPacketLength(report.count))
        }
        guard report[off + 1] == Command.probeHandle else {
            return .failure(.commandMismatch(expected: Command.probeHandle, actual: report[off + 1]))
        }
        let status = report[off + 2]
        if status != 0 {
            return .failure(status == errorNotSupported ? .notSupported : .deviceError(status))
        }
        let len = UInt32(report[off + 5])
            | (UInt32(report[off + 6]) << 8)
            | (UInt32(report[off + 7]) << 16)
            | (UInt32(report[off + 8]) << 24)
        return .success(len)
    }

    /// Builds chunked `BRAGI_WRITE_DATA` + `BRAGI_CONTINUE_WRITE` packets for planar (`0x01`) or alt interleaved (`0x22`) RGB.
    public static func buildLightingPackets(
        childId: UInt8 = 0,
        handle: UInt8 = Handle.lighting,
        colors: [(r: UInt8, g: UInt8, b: UInt8)],
        layout: BragiLightingLayout,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [[UInt8]] {
        let size = max(64, packetSize)
        let zoneCount = max(1, colors.count)
        var payload = [UInt8]()

        switch layout {
        case .planarRGB:
            // Planar RRR...GGG...BBB...
            payload.reserveCapacity(zoneCount * 3)
            for c in colors { payload.append(c.r) }
            for c in colors { payload.append(c.g) }
            for c in colors { payload.append(c.b) }
        case .altInterleavedRGB:
            // Alternate lighting uses 2-byte header [0x12, 0x00] + RGB triplets
            payload.reserveCapacity(2 + zoneCount * 3)
            payload.append(0x12)
            payload.append(0x00)
            for c in colors {
                payload.append(c.r)
                payload.append(c.g)
                payload.append(c.b)
            }
        case .k65PlusWireless:
            let first = colors.first ?? (0, 212, 255)
            let hex = String(format: "#%02X%02X%02X", first.r, first.g, first.b)
            return buildK65PlusWirelessLightingPackets(
                childId: childId,
                config: RGBConfig(effect: .solid, primaryColorHex: hex),
                framing: framing,
                packetSize: size
            )
        }

        let off = framing.offset
        let firstHeaderLen = off + 7
        let continueHeaderLen = off + 3
        let dataLen = UInt32(payload.count)

        var packets: [[UInt8]] = []
        var cursor = 0

        var first = [UInt8](repeating: 0, count: size)
        first[off + 0] = magic | (childId & 0x07)
        first[off + 1] = Command.writeData
        first[off + 2] = handle
        first[off + 3] = UInt8(dataLen & 0xFF)
        first[off + 4] = UInt8((dataLen >> 8) & 0xFF)
        first[off + 5] = UInt8((dataLen >> 16) & 0xFF)
        first[off + 6] = UInt8((dataLen >> 24) & 0xFF)

        let firstCopyCount = min(payload.count, size - firstHeaderLen)
        for i in 0..<firstCopyCount {
            first[firstHeaderLen + i] = payload[cursor + i]
        }
        cursor += firstCopyCount
        packets.append(first)

        while cursor < payload.count {
            var cont = [UInt8](repeating: 0, count: size)
            cont[off + 0] = magic | (childId & 0x07)
            cont[off + 1] = Command.continueWrite
            cont[off + 2] = handle
            let chunkCount = min(payload.count - cursor, size - continueHeaderLen)
            for i in 0..<chunkCount {
                cont[continueHeaderLen + i] = payload[cursor + i]
            }
            cursor += chunkCount
            packets.append(cont)
        }

        return packets
    }

    /// Builds chunked K65 PLUS Wireless (`0x6D60`) lighting packets matching the keyboard's hardware RGB protocol.
    public static func buildK65PlusWirelessLightingPackets(
        childId: UInt8 = 1,
        config: RGBConfig,
        batteryPercent: Int? = nil,
        framing: BragiFraming = .standard,
        packetSize: Int = packetSize
    ) -> [[UInt8]] {
        let size = max(64, packetSize)
        let speedByte: UInt8
        if config.speed < 0.7 {
            speedByte = 0x03 // Slow
        } else if config.speed > 1.3 {
            speedByte = 0x05 // Fast
        } else {
            speedByte = 0x04 // Medium
        }

        let dataTypeSetColor: [UInt8]
        var data: [UInt8]

        switch config.effect {
        case .solid:
            let rgb = parseHexColor(config.primaryColorHex)
            dataTypeSetColor = [0x7E, 0x20, 0x01]
            data = [UInt8](repeating: 0, count: 93)
            data[3] = 0x01
            data[4] = 0xFF
            data[5] = rgb.b
            data[6] = rgb.g
            data[7] = rgb.r

        case .batteryStatus:
            let color = RGBEffectEngine.generateFrame(
                config: RGBConfig(effect: .batteryStatus, brightnessPercent: 100),
                zoneCount: 1,
                phase: 0,
                batteryPercent: batteryPercent
            )[0]
            dataTypeSetColor = [0x7E, 0x20, 0x01]
            data = [UInt8](repeating: 0, count: 93)
            data[3] = 0x01
            data[4] = 0xFF
            data[5] = color.b
            data[6] = color.g
            data[7] = color.r

        case .off:
            dataTypeSetColor = [0x7E, 0x20, 0x01]
            data = [UInt8](repeating: 0, count: 93)
            data[3] = 0x01
            data[4] = 0xFF

        case .rainbowWave:
            dataTypeSetColor = [0x4C, 0xB9, 0x00, speedByte, 0x04]
            data = [UInt8](repeating: 0, count: 89)

        case .breathing:
            dataTypeSetColor = [0x4F, 0xAD, 0x02, speedByte]
            data = [UInt8](repeating: 0, count: 89)

        case .colorCycle:
            dataTypeSetColor = [0xFA, 0xA5, 0x02, speedByte]
            data = [UInt8](repeating: 0, count: 89)

        case .hardware:
            dataTypeSetColor = [0x22, 0x00, 0x03, 0x04]
            data = [UInt8](repeating: 0, count: 93)
            data[2] = 0x01
            data[3] = 0xFF
            data[4] = 0xFF
            data[5] = 0xFF
            data[6] = 0xFF
        }

        // Combined buffer: [lenLo, lenHi, 0x00, 0x00] + dataTypeSetColor + data
        let dataLen = UInt16(data.count)
        var buffer = [UInt8]()
        buffer.reserveCapacity(4 + dataTypeSetColor.count + data.count)
        buffer.append(UInt8(dataLen & 0xFF))
        buffer.append(UInt8((dataLen >> 8) & 0xFF))
        buffer.append(0x00)
        buffer.append(0x00)
        buffer.append(contentsOf: dataTypeSetColor)
        buffer.append(contentsOf: data)

        let off = framing.offset
        let headerLen = off + 3 // [magic|child, cmd, 0x01]
        let maxChunkPayload = min(61, size - headerLen)

        var packets: [[UInt8]] = []
        var cursor = 0
        var chunkIndex = 0
        while cursor < buffer.count {
            var pkt = [UInt8](repeating: 0, count: size)
            pkt[off + 0] = magic | (childId & 0x07)
            pkt[off + 1] = chunkIndex == 0 ? Command.writeData : Command.continueWrite
            pkt[off + 2] = 0x01
            let copyCount = min(maxChunkPayload, buffer.count - cursor)
            for i in 0..<copyCount {
                pkt[headerLen + i] = buffer[cursor + i]
            }
            cursor += copyCount
            chunkIndex += 1
            packets.append(pkt)
        }
        return packets
    }

    // MARK: - Response Decoders

    public static func parsePropertyResponse(
        _ report: [UInt8],
        expectedCommand: UInt8 = Command.get,
        framing: BragiFraming = .standard
    ) -> Result<UInt32, BragiError> {
        let off = framing.offset
        guard report.count >= off + 6 else {
            return .failure(.invalidPacketLength(report.count))
        }

        let cmdEcho = report[off + 1]
        guard cmdEcho == expectedCommand else {
            return .failure(.commandMismatch(expected: expectedCommand, actual: cmdEcho))
        }

        let status = report[off + 2]
        if status != 0 {
            if status == errorNotSupported {
                return .failure(.notSupported)
            }
            return .failure(.deviceError(status))
        }

        let value = UInt32(report[off + 3])
            | (UInt32(report[off + 4]) << 8)
            | (UInt32(report[off + 5]) << 16)
        return .success(value)
    }

    public static func parseSubdeviceBitfield(_ bitfield: UInt32) -> [UInt8] {
        var result: [UInt8] = []
        for i in 1..<8 {
            if ((bitfield >> i) & 1) == 1 {
                result.append(UInt8(i))
            }
        }
        return result
    }

    public static func parseBatteryPercent(_ rawValue: UInt32) -> Int {
        if rawValue == 0 {
            return 0
        }
        let normalized = rawValue > 100 ? Int(rawValue / 10) : Int(rawValue)
        return min(100, max(0, normalized))
    }

    public static func formatFirmwareVersion(_ raw: UInt32) -> String {
        let major = raw & 0xFF
        let minor = (raw >> 8) & 0xFF
        let patch = (raw >> 16) & 0xFF
        return "v\(major).\(minor).\(patch)"
    }

    public static func isConnectionStatusNotification(_ report: [UInt8]) -> Bool {
        guard report.count >= 3 else { return false }
        if report[0] == notificationInputPrefix && report[1] == notificationConnectionStatus {
            return true
        }
        if report.count >= 4 && report[0] == 0x00 && report[1] == notificationInputPrefix && report[2] == notificationConnectionStatus {
            return true
        }
        return false
    }

    /// Parses Bragi Usage 2 async vendor button/key state reports into `(childId, 32-bit bitmask)`.
    public static func parseButtonEventNotification(_ report: [UInt8]) -> (childId: UInt8, bitmask: UInt32)? {
        if report.count >= 7 && report[0] == 0x00 && (report[1] == notificationInputPrefix || report[1] <= 0x07) && report[1] != 0 && report[2] == notificationButtonEvent {
            let child = report[1] == notificationInputPrefix ? UInt8(0) : (report[1] & 0x07)
            let mask = UInt32(report[3])
                | (UInt32(report[4]) << 8)
                | (UInt32(report[5]) << 16)
                | (UInt32(report[6]) << 24)
            return (child, mask)
        }
        guard report.count >= 6,
              (report[0] == notificationInputPrefix || (report[0] >= 0x01 && report[0] <= 0x07)),
              report[1] == notificationButtonEvent else {
            return nil
        }
        let child = report[0] == notificationInputPrefix ? UInt8(0) : (report[0] & 0x07)
        let mask = UInt32(report[2])
            | (UInt32(report[3]) << 8)
            | (UInt32(report[4]) << 16)
            | (UInt32(report[5]) << 24)
        return (child, mask)
    }

    public static func parseHexColor(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return (0, 212, 255)
        }
        return (
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        )
    }
}

/// Pure-Swift generator for per-zone RGB frames across all supported lighting effects.
public enum RGBEffectEngine {
    public static func generateFrame(
        config: RGBConfig,
        zoneCount: Int,
        phase: Double,
        batteryPercent: Int? = nil
    ) -> [(r: UInt8, g: UInt8, b: UInt8)] {
        let count = max(1, zoneCount)
        let brightness = min(1.0, max(0.0, Double(config.brightnessPercent) / 100.0))

        switch config.effect {
        case .off:
            return Array(repeating: (0, 0, 0), count: count)

        case .hardware:
            // Hardware mode delegates rendering to device onboard memory.
            let c = scale(BragiProtocol.parseHexColor(config.primaryColorHex), factor: brightness)
            return Array(repeating: c, count: count)

        case .solid:
            let c = scale(BragiProtocol.parseHexColor(config.primaryColorHex), factor: brightness)
            return Array(repeating: c, count: count)

        case .rainbowWave:
            return (0..<count).map { index in
                let offset = Double(index) / Double(max(1, count))
                let hue = (phase + offset).truncatingRemainder(dividingBy: 1.0)
                let normalizedHue = hue < 0 ? hue + 1.0 : hue
                return scale(hsvToRGB(h: normalizedHue, s: 1.0, v: 1.0), factor: brightness)
            }

        case .breathing:
            // Smooth sine pulse between 0.08 and 1.0
            let wave = 0.54 + 0.46 * sin(phase * 2.0 * .pi)
            let primary = BragiProtocol.parseHexColor(config.primaryColorHex)
            let c = scale(primary, factor: brightness * wave)
            return Array(repeating: c, count: count)

        case .colorCycle:
            let normalizedHue = phase.truncatingRemainder(dividingBy: 1.0)
            let hue = normalizedHue < 0 ? normalizedHue + 1.0 : normalizedHue
            let c = scale(hsvToRGB(h: hue, s: 1.0, v: 1.0), factor: brightness)
            return Array(repeating: c, count: count)

        case .batteryStatus:
            let pct = batteryPercent ?? 100
            let base: (r: UInt8, g: UInt8, b: UInt8)
            if pct >= 60 {
                base = (0, 230, 118)   // Green
            } else if pct >= 25 {
                base = (255, 196, 0)   // Amber
            } else {
                base = (255, 45, 45)   // Red
            }
            let c = scale(base, factor: brightness)
            return Array(repeating: c, count: count)
        }
    }

    private static func scale(_ rgb: (r: UInt8, g: UInt8, b: UInt8), factor: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
        (
            UInt8(min(255, max(0, Int((Double(rgb.r) * factor).rounded())))),
            UInt8(min(255, max(0, Int((Double(rgb.g) * factor).rounded())))),
            UInt8(min(255, max(0, Int((Double(rgb.b) * factor).rounded()))))
        )
    }

    public static func hsvToRGB(h: Double, s: Double, v: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = Int(floor(h * 6.0))
        let f = h * 6.0 - Double(i)
        let p = v * (1.0 - s)
        let q = v * (1.0 - f * s)
        let t = v * (1.0 - (1.0 - f) * s)

        let (rf, gf, bf): (Double, Double, Double)
        switch i % 6 {
        case 0: (rf, gf, bf) = (v, t, p)
        case 1: (rf, gf, bf) = (q, v, p)
        case 2: (rf, gf, bf) = (p, v, t)
        case 3: (rf, gf, bf) = (p, q, v)
        case 4: (rf, gf, bf) = (t, p, v)
        default: (rf, gf, bf) = (v, p, q)
        }
        return (
            UInt8(min(255, max(0, Int((rf * 255.0).rounded())))),
            UInt8(min(255, max(0, Int((gf * 255.0).rounded())))),
            UInt8(min(255, max(0, Int((bf * 255.0).rounded()))))
        )
    }
}
